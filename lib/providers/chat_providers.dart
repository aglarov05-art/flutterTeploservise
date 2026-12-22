import 'dart:async';
import 'dart:developer' as dev;
import 'package:universal_io/universal_io.dart';
import 'dart:typed_data';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:uuid/uuid.dart';
import '../database/offline_identity.dart';
import '../database/database.dart';
import '../models/incident_models.dart';
import '../models/permission_key.dart';
import '../services/permission_service.dart';
import '../repositories/offline_outbox_repository.dart';
import '../repositories/sync_repository.dart';
import '../services/comment_service.dart';
import '../services/outbox_sync_service.dart';
import '../services/realtime_service.dart';
import '../services/server_reachability_service.dart';
import '../services/user_service.dart';
import '../utils/chat_resilience.dart';
import '../utils/network_errors.dart';
import '../utils/offline_write.dart';
import 'connectivity_provider.dart';
import 'offline_edit_permission.dart';

part 'chat_providers.g.dart';

/// Время последней успешной загрузки/догрузки чата инцидента (для бейджа SWR).
final chatFreshnessProvider =
    FutureProvider.autoDispose.family<DateTime?, int>((ref, incidentId) async {
  ref.watch(offlineIdentityProvider);
  if (incidentId <= 0) return null;
  return ref.watch(syncRepositoryProvider).getChatSyncedAt(incidentId);
});

@riverpod
class IncidentChat extends _$IncidentChat {
  static const _uuid = Uuid();

  @override
  Stream<List<IncidentComment>> build(int incidentId) {
    ref.watch(offlineIdentityProvider);
    final syncRepo = ref.watch(syncRepositoryProvider);
    final outboxRepo = ref.watch(offlineOutboxRepositoryProvider);
    final scope = ref.watch(outboxActorScopeProvider);
    final realtime = ref.watch(realtimeServiceProvider);
    ref.onDispose(syncRepo.trackActiveChat(incidentId));

    // При переподключении WebSocket автоматически догружаем пропущенные
    // сообщения через catch-up (?after_id=maxId), не перекачивая всю историю.
    final reconnectSub = realtime.onReconnect.listen((_) {
      catchUp().ignore();
    });

    // При переходе ConnectivityService в online тоже делаем catch-up.
    ref.listen<ConnectionStatus>(effectiveConnectionStatusProvider, (prev, next) {
      if (prev != ConnectionStatus.online && next == ConnectionStatus.online) {
        catchUp().ignore();
      }
    });

    final controller = StreamController<List<IncidentComment>>();
    var serverComments = <IncidentComment>[];
    var pendingOutbox = <OfflineOutboxDb>[];
    var hasServerSnapshot = false;

    void emitMerged() {
      if (controller.isClosed) return;
      final merged = mergeServerAndOutboxComments(
        incidentId: incidentId,
        serverComments: serverComments,
        pendingOutbox: pendingOutbox,
      );
      controller.add(merged);
    }

    final subServer = syncRepo.watchComments(incidentId).listen(
      (list) {
        serverComments = list;
        hasServerSnapshot = true;
        emitMerged();
      },
      onError: (Object e, StackTrace st) {
        if (!controller.isClosed) controller.addError(e, st);
      },
    );

    final subOutbox = outboxRepo
        .watchActiveChatItemsForIncident(
          organizationId: scope.organizationId,
          userId: scope.userId,
          incidentId: incidentId,
        )
        .listen(
      (list) {
        pendingOutbox = list;
        if (hasServerSnapshot || list.isNotEmpty) {
          emitMerged();
        }
      },
      onError: (_) {
        // Не ломаем чтение кэшированного чата из-за сбоя чтения outbox.
      },
    );

    ref.onDispose(() {
      reconnectSub.cancel();
      subServer.cancel();
      subOutbox.cancel();
      controller.close();
    });

    _initialize(incidentId);
    return controller.stream;
  }

  /// Чистая функция объединения серверных сообщений из Drift и оптимистичных
  /// записей из `offline_outbox` с дедупликацией по `client_message_id`.
  static List<IncidentComment> mergeServerAndOutboxComments({
    required int incidentId,
    required List<IncidentComment> serverComments,
    required List<OfflineOutboxDb> pendingOutbox,
  }) {
    if (pendingOutbox.isEmpty) return serverComments;

    final deliveredClientIds = <String>{
      for (final c in serverComments)
        if (c.clientMessageId != null && c.clientMessageId!.isNotEmpty)
          c.clientMessageId!,
    };

    final merged = List<IncidentComment>.from(serverComments);
    for (final item in pendingOutbox) {
      if (deliveredClientIds.contains(item.idempotencyKey)) {
        // Сервер уже доставил (HTTP/WS) и записал в Drift — без дублей и мигания.
        continue;
      }
      final payload = OfflineOutboxRepository.decodePayload(item);
      final text = (payload['text'] as String?) ?? '';
      final localFilePath = payload['local_file_path'] as String?;
      final attachmentName = payload['attachment_name'] as String?;
      final authorName = payload['author_name'] as String?;
      final userId = (payload['user_id'] as int?) ??
          (item.userId > 0 ? item.userId : null);

      merged.add(
        IncidentComment(
          id: -item.id,
          incidentId: incidentId,
          text: text.isNotEmpty
              ? text
              : (attachmentName != null ? '📎 $attachmentName' : ''),
          createdAt: item.clientCreatedAt.toUtc().toIso8601String(),
          userId: userId,
          senderName: authorName,
          clientMessageId: item.idempotencyKey,
          attachmentName: attachmentName,
          localAttachmentPath: localFilePath,
          localOutboxStatus: item.status,
          localOutboxId: item.id,
          localOutboxError: item.lastErrorRu,
        ),
      );
    }

    merged.sort((a, b) {
      final da = DateTime.tryParse(a.createdAt) ?? DateTime.fromMillisecondsSinceEpoch(0);
      final db = DateTime.tryParse(b.createdAt) ?? DateTime.fromMillisecondsSinceEpoch(0);
      return da.compareTo(db);
    });
    return merged;
  }

  Future<void> _initialize(int incidentId) async {
    if (incidentId < 0) return;
    final session = ref;
    try {
      await catchUp(fullIfEmpty: true);
      if (session.mounted && !ref.read(isOfflineProvider)) {
        ref.read(realtimeServiceProvider).connect();
      }
    } catch (e) {
      dev.log('ChatProvider: Initialization failed (using SWR cache): $e', name: 'Chat');
    }
  }

  /// Догоняющая догрузка пропущенных сообщений (`?after_id=maxId`).
  ///
  /// Возвращает количество новых подгруженных сообщений.
  Future<int> catchUp({bool fullIfEmpty = false}) async {
    if (incidentId < 0 || ref.read(isOfflineProvider)) return 0;
    final session = ref;
    try {
      final commentService = ref.read(commentServiceProvider);
      final syncRepo = ref.read(syncRepositoryProvider);

      final version = syncRepo.snapshotVersion('incident_comment');
      // The incident list may contain just one last_comment. It is not a
      // complete chat and must not be used as the initial catch-up cursor.
      final synced = await syncRepo.getChatSyncedAt(incidentId);
      final maxId = synced == null ? null : await syncRepo.getMaxCommentId(incidentId);
      if (!session.mounted) return 0;
      final List<IncidentComment> fetched;
      if (maxId != null && maxId > 0) {
        fetched = await commentService.getComments(incidentId, afterId: maxId);
      } else if (fullIfEmpty || maxId == null) {
        fetched = await commentService.getComments(incidentId);
      } else {
        fetched = const [];
      }

      if (!session.mounted) return 0;
      final saved = await syncRepo.applySnapshotIfCurrent('incident_comment', version, () async {
        if (maxId == null) {
          await syncRepo.replaceChatHistory(incidentId, fetched);
        } else {
          await syncRepo.upsertComments(incidentId, fetched);
          await syncRepo.saveChatSyncedAt(incidentId, DateTime.now());
        }
      });
      if (!saved || !session.mounted) return 0;
      ref.invalidate(chatFreshnessProvider(incidentId));
      return fetched.length;
    } catch (e) {
      dev.log('ChatProvider: catchUp skipped/failed: $e', name: 'Chat');
      return 0;
    }
  }

  /// Отправляет текстовое сообщение и/или фото/файл в чат инцидента.
  ///
  /// - Генерирует стабильный `client_message_id` (UUID) и `Idempotency-Key`.
  /// - При наличии вложения копирует файл в постоянную локальную папку приложения
  ///   (не `/tmp`), чтобы файл не пропал при долгом офлайне.
  /// - При отсутствии сети или сетевом обрыве кладёт запись в `offline_outbox`
  ///   (`operation_type: 'incident_chat_message'`) и сразу рисует Optimistic UI.
  Future<WriteOutcome> sendComment(
    String text, {
    String? attachmentPath,
    Uint8List? attachmentBytes,
    String? attachmentName,
    Directory? permanentAttachmentsDir,
  }) async {
    final trimmed = text.trim();
    final hasFileBytes = attachmentBytes != null && attachmentBytes.isNotEmpty;
    final hasFilePath =
        attachmentPath != null && attachmentPath.trim().isNotEmpty;
    final hasAttachment = hasFileBytes || hasFilePath;
    if (trimmed.isEmpty && !hasAttachment) {
      return WriteOutcome.sent;
    }

    final syncRepo = ref.read(syncRepositoryProvider);
    final me = ref.read(currentUserProvider).value;
    final session = ref;
    final initialScope = ref.read(outboxActorScopeProvider);
    final outboxRepo = ref.read(offlineOutboxRepositoryProvider);
    final allowOffline = initialScope.organizationId > 0 && initialScope.userId > 0 &&
        ref.read(canEditOfflineProvider) &&
        ref.read(permissionStateProvider).hasPermission(PermissionKey.incidentCommentCreate);
    if ((incidentId < 0 || ref.read(isOfflineProvider)) && !allowOffline) {
      throw const OfflineWriteNotPermitted();
    }

    // Инцидент создан без сети (отрицательный tempId): используем зависимую
    // очередь pending_changes, чтобы комментарий ушёл после получения realId.
    if (incidentId < 0 && !hasAttachment) {
      await syncRepo.addCommentOffline(
        incidentId: incidentId,
        text: trimmed.isNotEmpty ? trimmed : '📎 ${attachmentName ?? 'Вложение'}',
        userId: me?.id,
        authorName: me?.fullName ?? me?.username,
        authorAvatarUrl: me?.avatarUrl,
      );
      return WriteOutcome.queued;
    }

    final clientMsgId = _uuid.v4();
    String? permanentFilePath;
    String? resolvedFileName = attachmentName;

    if (hasFileBytes) {
      resolvedFileName ??= 'attachment';
    } else if (hasFilePath) {
      permanentFilePath = await copyChatAttachmentToPermanentStorage(
        attachmentPath,
        baseDir: permanentAttachmentsDir,
      );
      resolvedFileName ??= attachmentPath
          .split(RegExp(r'[/\\]'))
          .where((s) => s.isNotEmpty)
          .last;
    }

    Future<WriteOutcome> enqueueToOutbox() async {
      final scope = initialScope;
      if (!allowOffline) throw const OfflineWriteNotPermitted();
      final preview = trimmed.isNotEmpty
          ? (trimmed.length > 48 ? '${trimmed.substring(0, 48)}…' : trimmed)
          : '📎 ${resolvedFileName ?? 'Файл'}';
      final blobKey = hasFileBytes ? 'chat:$clientMsgId' : null;
      await outboxRepo.transaction(() async {
        if (blobKey != null) {
          await outboxRepo.blobs.put(blobKey, attachmentBytes!,
              name: resolvedFileName, pinned: true);
        }
        await outboxRepo.enqueue(
          organizationId: scope.organizationId,
          userId: scope.userId > 0 ? scope.userId : (me?.id ?? 0),
          idempotencyKey: clientMsgId,
          operationType: OutboxOperationType.incidentChatMessage,
          title: 'Чат #$incidentId: $preview',
          endpoint: hasAttachment
              ? '/incidents/$incidentId/comments/with-attachment'
              : '/incidents/$incidentId/comments/',
          method: 'POST',
          payload: {
            'incident_id': incidentId,
            'text': trimmed,
            'client_message_id': clientMsgId,
            'user_id': ?me?.id,
            'author_name': ?(me?.fullName ?? me?.username),
            'local_file_path': ?permanentFilePath,
            'attachment_name': ?resolvedFileName,
            'attachment_blob': ?blobKey,
          },
          docId: incidentId,
        );
      });
      return WriteOutcome.queued;
    }

    if (!session.mounted) throw StateError('Сессия чата завершена');
    final isOffline = ref.read(isOfflineProvider);
    if (allowOffline || isOffline || incidentId < 0) {
      return enqueueToOutbox();
    }

    final commentService = ref.read(commentServiceProvider);
    try {
      final IncidentComment newComment;
      if (hasFileBytes) {
        newComment = await commentService.postCommentWithAttachmentBytes(
          incidentId,
          bytes: attachmentBytes,
          fileName: resolvedFileName ?? 'attachment',
          text: trimmed,
          idempotencyKey: clientMsgId,
          clientMessageId: clientMsgId,
        );
      } else if (permanentFilePath != null) {
        newComment = await commentService.postCommentWithAttachment(
          incidentId,
          filePath: permanentFilePath,
          text: trimmed,
          fileName: resolvedFileName,
          idempotencyKey: clientMsgId,
          clientMessageId: clientMsgId,
        );
      } else {
        newComment = await commentService.postComment(
          incidentId,
          trimmed,
          idempotencyKey: clientMsgId,
          clientMessageId: clientMsgId,
        );
      }

      await syncRepo.upsertComments(incidentId, [newComment]);
      await syncRepo.saveChatSyncedAt(incidentId, DateTime.now());
      if (session.mounted) ref.invalidate(chatFreshnessProvider(incidentId));

      // Успешно отправлено — локальная временная копия больше не нужна.
      if (permanentFilePath != null) {
        try {
          final f = File(permanentFilePath);
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
      return WriteOutcome.sent;
    } catch (e) {
      // Обрыв сети / таймаут / 502-504 → НЕ теряем текст и файл, ставим в offline_outbox!
      if (isNetworkError(e)) {
        dev.log(
          'ChatProvider: Network error while sending, queued to offline_outbox: $e',
          name: 'Chat',
        );
        return enqueueToOutbox();
      }
      // Бизнес-ошибка сервера (400/403/422) — удаляем локальную копию и пробрасываем.
      if (permanentFilePath != null) {
        try {
          final f = File(permanentFilePath);
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
      dev.log('ChatProvider: Failed to send comment: $e', name: 'Chat');
      rethrow;
    }
  }

  /// Повторная отправка ошибочного сообщения из `offline_outbox`.
  Future<void> retryPendingMessage(int outboxId) async {
    await ref.read(offlineOutboxRepositoryProvider).retryItem(outboxId);
    await ref.read(outboxSyncServiceProvider).syncNow();
  }

  /// Удаление ожидающего/ошибочного сообщения из `offline_outbox` (вместе с локальным файлом).
  Future<void> deletePendingMessage(int outboxId) async {
    await ref.read(offlineOutboxRepositoryProvider).deleteItem(outboxId);
  }

  /// Редактирует текст собственного отправленного комментария и обновляет локальный кэш.
  Future<IncidentComment> editComment(int commentId, String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('Текст сообщения не может быть пустым');
    }
    if (commentId <= 0 || incidentId <= 0) {
      throw StateError('Можно редактировать только отправленные сообщения');
    }
    final session = ref;
    final commentService = ref.read(commentServiceProvider);
    final syncRepo = ref.read(syncRepositoryProvider);
    final updated = await commentService.updateComment(incidentId, commentId, trimmed);
    await syncRepo.upsertComments(incidentId, [updated]);
    await syncRepo.saveChatSyncedAt(incidentId, DateTime.now());
    if (session.mounted) ref.invalidate(chatFreshnessProvider(incidentId));
    return updated;
  }

  /// Удаляет комментарий (локальный из outbox/pending_changes или серверный).
  Future<void> deleteComment(int commentId, {int? outboxId}) async {
    if (outboxId != null) {
      await deletePendingMessage(outboxId);
      return;
    }
    final syncRepo = ref.read(syncRepositoryProvider);
    if (commentId < 0) {
      await syncRepo.discardOfflineComment(commentId);
      return;
    }
    final commentService = ref.read(commentServiceProvider);
    await commentService.deleteComment(incidentId, commentId);
    await syncRepo.deleteComment(commentId);
  }
}
