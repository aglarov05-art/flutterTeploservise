import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../database/database.dart';
import '../models/incident_models.dart';
import '../repositories/offline_outbox_repository.dart';
import '../repositories/sync_repository.dart';
import '../utils/app_logger.dart';
import '../utils/error_message_mapper.dart';
import '../utils/network_errors.dart';
import '../providers/connectivity_provider.dart';
import 'base_api_service.dart';
import 'offline_cache_interceptor.dart';

/// Состояние работы фонового синхронизатора `OutboxSyncService`.
class OutboxSyncActivity {
  final bool isSyncing;
  final int lastSyncedCount;
  final DateTime? lastCompletedAt;

  const OutboxSyncActivity({
    this.isSyncing = false,
    this.lastSyncedCount = 0,
    this.lastCompletedAt,
  });
}

final outboxSyncServiceProvider = Provider<OutboxSyncService>((ref) {
  final service = OutboxSyncService(
    repository: ref.watch(offlineOutboxRepositoryProvider),
    dio: ref.watch(dioProvider),
    actorScope: () => ref.read(outboxActorScopeProvider),
    isServerUnreachable: () => ref.read(isOfflineProvider),
    syncRepository: ref.watch(syncRepositoryProvider),
  );
  ref.onDispose(service.dispose);
  return service;
});

final outboxSyncActivityProvider = StreamProvider<OutboxSyncActivity>((ref) {
  return ref.watch(outboxSyncServiceProvider).activity;
});

/// Фоновый синхронизатор офлайн-очереди кассы (`offline_outbox`).
///
/// Гарантии:
/// - Отправка строго в порядке FIFO (`client_created_at ASC`).
/// - Постоянный `Idempotency-Key` на каждой попытке (100% защита от дублей).
/// - Защита от Poison Pill: бизнес-ошибка `400/403/404/422` переводит конкретную
///   запись в `failed_needs_review` с понятной русской причиной, а остальные
///   независимые записи продолжают отправляться!
/// - Никогда молча не удаляет несинхронизированные платежи.
class OutboxSyncService {
  final OfflineOutboxRepository _repository;
  final Dio _dio;
  final OutboxActorScope Function() _actorScope;
  final bool Function() _isServerUnreachable;
  final SyncRepository? _syncRepository;

  static const periodicInterval = Duration(seconds: 30);
  static const maxServer500Retries = 10;

  bool _isSyncing = false;
  bool _rerunRequested = false;
  bool _disposed = false;
  Timer? _timer;
  final _activityController = StreamController<OutboxSyncActivity>.broadcast();

  OutboxSyncService({
    required OfflineOutboxRepository repository,
    required Dio dio,
    required OutboxActorScope Function() actorScope,
    required bool Function() isServerUnreachable,
    SyncRepository? syncRepository,
  })  : _repository = repository,
        _dio = dio,
        _actorScope = actorScope,
        _isServerUnreachable = isServerUnreachable,
        _syncRepository = syncRepository;

  Stream<OutboxSyncActivity> get activity => _activityController.stream;

  void start() {
    logDebug('🚀 [OutboxSync] Starting...');
    _repository.resetStuckSyncing().catchError((Object e) {
      logDebug('⚠️ [OutboxSync] resetStuckSyncing failed: $e');
      return 0;
    });

    _timer?.cancel();
    _timer = Timer.periodic(periodicInterval, (_) {
      if (!_isServerUnreachable()) {
        syncPending();
      }
    });

    syncPending();
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  void dispose() {
    _disposed = true;
    stop();
    if (!_activityController.isClosed) {
      _activityController.close();
    }
  }

  void _emitActivity(OutboxSyncActivity event) {
    if (_disposed || _activityController.isClosed) return;
    _activityController.add(event);
  }

  /// Немедленная отправка (кнопка «Отправить сейчас» или возврат связи).
  Future<int> syncNow() => syncPending(ignoreSchedule: true, bypassOfflineCheck: true);

  /// Обрабатывает все готовые к отправке записи в порядке FIFO.
  /// Возвращает число успешно синхронизированных за этот проход записей.
  Future<int> syncPending({
    bool ignoreSchedule = false,
    bool bypassOfflineCheck = false,
  }) async {
    if (_disposed) return 0;
    if (_isSyncing) {
      _rerunRequested = true;
      return 0;
    }
    if (!bypassOfflineCheck && _isServerUnreachable()) {
      return 0;
    }

    _isSyncing = true;
    var syncedCount = 0;

    try {
      do {
        _rerunRequested = false;
        final scope = _actorScope();
        final items = await _repository.getDuePending(
          organizationId: scope.organizationId,
          userId: scope.userId,
          ignoreSchedule: ignoreSchedule,
        );
        if (items.isEmpty) break;

        logDebug('🔄 [OutboxSync] Processing ${items.length} cashier outbox items');
        _emitActivity(
          OutboxSyncActivity(isSyncing: true, lastSyncedCount: syncedCount),
        );

        for (final listed in items) {
          final item = await _repository.getById(listed.id);
          if (item == null || item.status != OutboxStatus.pending) continue;

          final outcome = await _sendOne(item, bypassOffline: bypassOfflineCheck);
          if (outcome == _OutboxOutcome.synced) {
            syncedCount++;
          } else if (outcome == _OutboxOutcome.networkDown) {
            // Связь пропала — останавливаем текущий проход, не сжигая попытки.
            _rerunRequested = false;
            break;
          }
          // При Poison Pill (_OutboxOutcome.failedNeedsReview) или
          // временной задержке (deferred) — ПРОДОЛЖАЕМ остальные записи!
        }
      } while (_rerunRequested);
    } catch (e) {
      logDebug('❌ [OutboxSync] Loop error: $e');
    } finally {
      _isSyncing = false;
      _emitActivity(
        OutboxSyncActivity(
          isSyncing: false,
          lastSyncedCount: syncedCount,
          lastCompletedAt: DateTime.now(),
        ),
      );
    }

    return syncedCount;
  }

  Future<_OutboxOutcome> _sendOne(
    OfflineOutboxDb item, {
    required bool bypassOffline,
  }) async {
    try {
      await _repository.markSyncing(item.id);

      final payload = OfflineOutboxRepository.decodePayload(item);
      if (item.operationType == OutboxOperationType.incidentChatMessage) {
        return await _sendChatMessage(item, payload, bypassOffline: bypassOffline);
      }

      await _dio.request<dynamic>(
        item.endpoint,
        data: payload,
        options: Options(
          method: item.method,
          headers: {
            'Idempotency-Key': item.idempotencyKey,
          },
          extra: {
            if (bypassOffline) offlineBypassExtraKey: true,
          },
        ),
      );

      await _repository.markSynced(item.id);
      logDebug(
        '✅ [OutboxSync] Synced #${item.id} (${item.operationType}) key=${item.idempotencyKey}',
      );
      return _OutboxOutcome.synced;
    } catch (e) {
      return _handleFailure(item, e);
    }
  }

  /// Отправка отложенного сообщения чата инцидента (текст или фото/файл).
  ///
  /// 1. Передаёт постоянный `Idempotency-Key` и `client_message_id` (0 дублей).
  /// 2. После ответа сервера сразу кладёт реальный комментарий в Drift,
  ///    удаляет постоянную локальную копию вложения и помечает запись `synced`.
  Future<_OutboxOutcome> _sendChatMessage(
    OfflineOutboxDb item,
    Map<String, dynamic> payload, {
    required bool bypassOffline,
  }) async {
    final localPath = payload['local_file_path'] as String?;
    final text = (payload['text'] as String?) ?? '';
    final clientMsgId =
        (payload['client_message_id'] as String?) ?? item.idempotencyKey;
    final attachmentName = payload['attachment_name'] as String?;

    final Response<dynamic> resp;
    if (localPath != null && localPath.isNotEmpty) {
      final file = File(localPath);
      if (!await file.exists()) {
        await _repository.markFailedNeedsReview(
          item.id,
          retryCount: item.retryCount + 1,
          lastErrorRu: 'Локальный файл вложения не найден на устройстве',
        );
        return _OutboxOutcome.failedNeedsReview;
      }
      final fileName = attachmentName ??
          localPath.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).last;
      final formData = FormData.fromMap({
        'file': await MultipartFile.fromFile(localPath, filename: fileName),
        'text': text,
        'client_message_id': clientMsgId,
      });
      resp = await _dio.request<dynamic>(
        item.endpoint,
        data: formData,
        options: Options(
          method: 'POST',
          headers: {'Idempotency-Key': item.idempotencyKey},
          extra: {if (bypassOffline) offlineBypassExtraKey: true},
        ),
      );
    } else {
      resp = await _dio.request<dynamic>(
        item.endpoint,
        data: {
          'text': text,
          'client_message_id': clientMsgId,
        },
        options: Options(
          method: 'POST',
          headers: {'Idempotency-Key': item.idempotencyKey},
          extra: {if (bypassOffline) offlineBypassExtraKey: true},
        ),
      );
    }

    if (resp.data is Map) {
      try {
        final real = IncidentComment.fromJson(
          Map<String, dynamic>.from(resp.data as Map),
        );
        await _syncRepository?.upsertComments(real.incidentId, [real]);
      } catch (e) {
        logDebug('⚠️ [OutboxSync] Failed to persist sent chat comment locally: $e');
      }
    }

    if (localPath != null && localPath.isNotEmpty) {
      try {
        final file = File(localPath);
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }

    await _repository.markSynced(item.id);
    logDebug(
      '✅ [OutboxSync] Synced chat #${item.id} key=${item.idempotencyKey}',
    );
    return _OutboxOutcome.synced;
  }

  Future<_OutboxOutcome> _handleFailure(OfflineOutboxDb item, Object error) async {
    final status = error is DioException ? error.response?.statusCode : null;
    final messageRu = ErrorMessageMapper.map(error);
    logDebug('⚠️ [OutboxSync] Item #${item.id} failed (HTTP $status): $messageRu');

    // 1. Нет сети / таймаут / 502-504 / 408 → оставляем в pending без перевода в ошибку.
    if (isNetworkError(error) || status == 408) {
      await _repository.markPendingRetry(
        item.id,
        retryCount: item.retryCount,
        lastErrorRu: messageRu,
      );
      return _OutboxOutcome.networkDown;
    }

    // 2. 401 — сессия требует обновления, когда сеть стабильна; запись не теряем.
    if (status == 401) {
      await _repository.markPendingRetry(
        item.id,
        retryCount: item.retryCount,
        lastErrorRu: messageRu,
      );
      return _OutboxOutcome.networkDown;
    }

    // 3. 409 с Retry-After — на сервере ещё выполняется предыдущая попытка с тем же ключом.
    if (status == 409 && error is DioException) {
      final retryAfter = error.response?.headers.value('retry-after');
      if (retryAfter != null && retryAfter.trim().isNotEmpty) {
        final sec = (int.tryParse(retryAfter.trim()) ?? 2).clamp(1, 30);
        await _repository.markPendingRetry(
          item.id,
          retryCount: item.retryCount,
          lastErrorRu: 'Операция уже обрабатывается сервером, проверим через $sec с',
          nextRetryAt: DateTime.now().toUtc().add(Duration(seconds: sec)),
        );
        return _OutboxOutcome.deferred;
      }
    }

    final nextRetryCount = item.retryCount + 1;

    // 4. Poison Pill: бизнес-ошибка сервера (400 / 403 / 404 / 422 / 409 без Retry-After)
    // → переводим в failed_needs_review и НЕ блокируем остальные записи очереди!
    if (status == 400 ||
        status == 403 ||
        status == 404 ||
        status == 409 ||
        status == 422 ||
        error is FormatException) {
      await _repository.markFailedNeedsReview(
        item.id,
        retryCount: nextRetryCount,
        lastErrorRu: messageRu,
      );
      return _OutboxOutcome.failedNeedsReview;
    }

    // 5. Временная ошибка 500 — отложенный повтор с экспоненциальной паузой.
    if (nextRetryCount >= maxServer500Retries) {
      await _repository.markFailedNeedsReview(
        item.id,
        retryCount: nextRetryCount,
        lastErrorRu: messageRu,
      );
      return _OutboxOutcome.failedNeedsReview;
    }

    final backoffSeconds = min(pow(2, nextRetryCount).toInt(), 300);
    await _repository.markPendingRetry(
      item.id,
      retryCount: nextRetryCount,
      lastErrorRu: messageRu,
      nextRetryAt: DateTime.now().toUtc().add(Duration(seconds: backoffSeconds)),
    );
    return _OutboxOutcome.deferred;
  }
}

enum _OutboxOutcome { synced, networkDown, deferred, failedNeedsReview }
