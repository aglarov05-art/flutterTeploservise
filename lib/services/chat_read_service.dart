import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../database/offline_identity.dart';
import '../providers/connectivity_provider.dart';
import '../repositories/sync_repository.dart';
import 'offline_cache_store.dart';
import 'base_api_service.dart';
import 'realtime_event_bus.dart';
import 'realtime_service.dart';

/// Модель непрочитанных комментариев для инцидента
class UnreadCountItem {
  final int incidentId;
  final int unreadCount;
  final int totalComments;
  final int maxCommentId;
  final int lastReadCommentId;

  UnreadCountItem({
    required this.incidentId,
    required this.unreadCount,
    required this.totalComments,
    required this.maxCommentId,
    required this.lastReadCommentId,
  });

  factory UnreadCountItem.fromJson(Map<String, dynamic> json) {
    return UnreadCountItem(
      incidentId: json['incident_id'] as int,
      unreadCount: json['unread_count'] as int,
      totalComments: json['total_comments'] as int,
      maxCommentId: json['max_comment_id'] as int,
      lastReadCommentId: json['last_read_comment_id'] as int,
    );
  }
}

/// Riverpod provider для ChatReadService (API)
final chatReadServiceProvider = Provider<ChatReadService>((ref) {
  final dio = ref.watch(dioProvider);
  ref.listen(isOfflineProvider, (before, offline) {
    if (before == true && !offline) {
      ref.read(unreadCountsProvider.notifier).fetchAll().ignore();
    }
  });
  return ChatReadService(
    dio,
    store: ref.watch(offlineCacheStoreProvider),
    latestSeen: ref.watch(syncRepositoryProvider).getMaxCommentId,
    offline: () => !ref.mounted || ref.read(isOfflineProvider),
  );
});

/// Provider для хранения состояния непрочитанных (Map: incidentId -> unreadCount)
final unreadCountsProvider = NotifierProvider<UnreadCountsNotifier, Map<int, int>>(
  UnreadCountsNotifier.new,
);

class UnreadCountsNotifier extends Notifier<Map<int, int>> {
  /// Счётчик открытых экранов (IncidentDetailScreen / IncidentChatScreen) по incidentId.
  /// Пока инцидент открыт у пользователя, приходящие в него сообщения сразу помечаются
  /// прочитанными и не заставляют карточку мигать после выхода.
  final Map<int, int> _openIncidentRefs = {};

  /// Инциденты, по которым `POST /chat/mark-read` сейчас выполняется на сервере.
  /// Защищает от гонки, когда параллельный `fetchAll()` возвращает старый счётчик.
  final Set<int> _pendingMarkRead = {};

  /// Монотонный счётчик локальных мутаций по каждому инциденту (increment / markAsRead / clear),
  /// чтобы опоздавший ответ `fetchAll()`, стартовавший ДО прихода WS-сообщения или прочтения,
  /// никогда не затирал более свежее состояние (не обрывал мигание и не воскрешал прочитанное).
  int _seq = 0;
  int _sessionEpoch = 0;
  final Map<int, int> _lastLocalMutationSeq = {};
  final Map<int, DateTime> _recentlyReadAt = {};

  @override
  Map<int, int> build() {
    // Два входа могут пройти между кадрами. Сбрасываем состояние сразу
    // при смене сервера, организации или сотрудника, даже без перерисовки.
    ref.listen(offlineIdentityProvider, (before, after) {
      if (before != after) reset();
    });
    final realtime = ref.watch(realtimeServiceProvider);
    final bus = ref.watch(realtimeEventBusProvider);
    final sub = realtime.onChatRead.listen((payload) {
      final rawId = payload['incident_id'];
      final incId = rawId is int ? rawId : int.tryParse(rawId?.toString() ?? '');
      if (incId != null && incId > 0) {
        clearIncident(incId);
      }
    });
    final incSub = bus.onEntity('incident').listen((event) {
      if (event.action == RealtimeAction.delete && event.entityIdInt != null) {
        clearIncident(event.entityIdInt!);
      } else if (event.isBulkReload) {
        fetchAll().ignore();
      }
    });
    ref.onDispose(() {
      sub.cancel();
      incSub.cancel();
    });
    return {};
  }

  bool isIncidentOpen(int incidentId) => (_openIncidentRefs[incidentId] ?? 0) > 0;

  /// Пользователь открыл карточку инцидента или чат: помечаем прочитанным и
  /// запоминаем, что инцидент сейчас просматривается.
  Future<void> enterIncident(int incidentId) async {
    _openIncidentRefs[incidentId] = (_openIncidentRefs[incidentId] ?? 0) + 1;
    await markAsRead(incidentId);
  }

  /// Пользователь закрыл карточку инцидента или чат.
  void leaveIncident(int incidentId) {
    final current = _openIncidentRefs[incidentId] ?? 0;
    if (current <= 1) {
      _openIncidentRefs.remove(incidentId);
    } else {
      _openIncidentRefs[incidentId] = current - 1;
    }
  }

  /// Локально убрать счётчик (например, при завершении или удалении инцидента).
  void clearIncident(int incidentId) {
    _lastLocalMutationSeq[incidentId] = ++_seq;
    _recentlyReadAt[incidentId] = DateTime.now();
    if (state.containsKey(incidentId)) {
      final newState = Map<int, int>.from(state);
      newState.remove(incidentId);
      state = newState;
    }
  }

  /// Сбросить локальное состояние (logout / смена организации).
  void reset() {
    _sessionEpoch++;
    _openIncidentRefs.clear();
    _pendingMarkRead.clear();
    _lastLocalMutationSeq.clear();
    _recentlyReadAt.clear();
    _seq = 0;
    if (state.isNotEmpty) {
      state = {};
    }
  }

  /// Загрузить все счётчики с сервера (с защитой от гонок с WS и markAsRead).
  Future<void> fetchAll() async {
    final epoch = _sessionEpoch;
    final fetchStartSeq = _seq;
    try {
      final service = ref.read(chatReadServiceProvider);
      final items = await service.getUnreadCounts();
      if (!ref.mounted || epoch != _sessionEpoch) return;

      final now = DateTime.now();
      _recentlyReadAt.removeWhere((_, ts) => now.difference(ts).inSeconds >= 5);

      final Map<int, int> serverCounts = {};
      for (final item in items) {
        if (item.unreadCount > 0) {
          serverCounts[item.incidentId] = item.unreadCount;
        }
      }

      final Map<int, int> merged = {};
      final allIds = <int>{...serverCounts.keys, ...state.keys};

      for (final id in allIds) {
        if (isIncidentOpen(id) || _pendingMarkRead.contains(id)) {
          continue;
        }
        final mutatedAfterStart = (_lastLocalMutationSeq[id] ?? 0) > fetchStartSeq;
        final srv = serverCounts[id] ?? 0;
        final loc = state[id] ?? 0;

        if (mutatedAfterStart) {
          // Во время полёта fetchAll() по этому инциденту уже пришло WS-сообщение
          // или сработал markAsRead — сохраняем более свежее локальное состояние.
          if (loc > 0) {
            merged[id] = loc > srv ? loc : srv;
          }
          continue;
        }

        if (_recentlyReadAt.containsKey(id) && loc == 0) {
          // Только что успешно пометили прочитанным — не даём старому ответу воскресить бейдж.
          continue;
        }

        if (srv > 0) {
          merged[id] = srv;
        }
      }

      state = merged;
    } catch (e) {
      // ignore: avoid_print
      print('❌ [ChatRead] Failed to fetch unread counts: $e');
    }
  }

  /// Пометить инцидент как прочитанный
  Future<void> markAsRead(int incidentId) async {
    final epoch = _sessionEpoch;
    _pendingMarkRead.add(incidentId);
    _lastLocalMutationSeq[incidentId] = ++_seq;
    _recentlyReadAt[incidentId] = DateTime.now();

    // Оптимистичное обновление UI
    if (state.containsKey(incidentId)) {
      final newState = Map<int, int>.from(state);
      newState.remove(incidentId);
      state = newState;
    }

    try {
      final service = ref.read(chatReadServiceProvider);
      await service.markAsRead(incidentId);
      if (!ref.mounted || epoch != _sessionEpoch) return;
      _recentlyReadAt[incidentId] = DateTime.now();
    } catch (e) {
      if (!ref.mounted || epoch != _sessionEpoch) return;
      // ignore: avoid_print
      print('❌ [ChatRead] Failed to mark as read: $e');
      _recentlyReadAt.remove(incidentId);
      _pendingMarkRead.remove(incidentId);
      await fetchAll();
      return;
    } finally {
      if (epoch == _sessionEpoch) _pendingMarkRead.remove(incidentId);
    }
  }

  /// Обработка входящего чужого комментария через WebSocket:
  /// если карточка/чат этого инцидента сейчас открыты — сразу помечаем прочитанным;
  /// иначе увеличиваем счётчик непрочитанных (1, 2, ...).
  void handleIncomingComment(int incidentId) {
    if (isIncidentOpen(incidentId)) {
      markAsRead(incidentId);
      return;
    }
    incrementUnread(incidentId);
  }

  /// Увеличить счётчик (при получении нового комментария через WebSocket)
  void incrementUnread(int incidentId) {
    _recentlyReadAt.remove(incidentId);
    _lastLocalMutationSeq[incidentId] = ++_seq;
    final newState = Map<int, int>.from(state);
    newState[incidentId] = (newState[incidentId] ?? 0) + 1;
    state = newState;
  }
}

/// API-сервис для работы с read cursor
class ChatReadService {
  final Dio _dio;

  final OfflineCacheStore? store;
  final Future<int?> Function(int)? latestSeen;
  final bool Function()? offline;

  ChatReadService(this._dio, {this.store, this.latestSeen, this.offline});

  Future<void> _saveRead(int incidentId, int? cursor) async {
    if (cursor == null || cursor <= 0 || store == null) return;
    await store!.putRecords(OfflineCollections.chatReadPending, [
      OfflineRecord('$incidentId:$cursor', {'incident_id': incidentId, 'through': cursor}),
    ]);
  }

  Future<Map<int, int>> _pending() async {
    final cache = store;
    if (cache == null) return const {};
    final rows = await cache.getRecords(OfflineCollections.chatReadPending);
    final pending = <int,int>{};
    for (final row in rows) {
      final id = row['incident_id'] as int;
      final cursor = row['through'] as int;
      if (cursor > (pending[id] ?? 0)) pending[id] = cursor;
    }
    if (offline?.call() == true) return pending;
    for (final id in pending.keys.toList()) {
      if (offline?.call() == true) break;
      try {
        // Нельзя повторять mark-read после сбоя: он захватил бы и сообщения,
        // которые пришли позже. Сервер двигает этот курсор только вперёд.
        final response = await _dio.post('/incidents/$id/chat/read-through/${pending[id]}');
        if (response.data is! Map || response.data['last_read_comment_id'] is! int) continue;
      } on DioException catch (e) {
        if (!const {403,404,410}.contains(e.response?.statusCode)) break;
      }
      for (final row in rows.where((r) => r['incident_id'] == id)) {
        await cache.deleteRecord(OfflineCollections.chatReadPending, "$id:${row['through']}");
      }
      pending.remove(id);
    }
    return pending;
  }

  /// Получить непрочитанные для всех инцидентов
  Future<List<UnreadCountItem>> getUnreadCounts() async {
    final pending = await _pending();
    try {
      final response = await _dio.get('/chat/unread-counts');
      return (response.data as List)
          .map((e) => UnreadCountItem.fromJson(e as Map<String, dynamic>))
          .where((item) => (pending[item.incidentId] ?? -1) < item.maxCommentId)
          .toList();
    } on DioException {
      if (offline?.call() == true) return const [];
      rethrow;
    }
  }

  /// Пометить все комментарии инцидента как прочитанные
  Future<void> markAsRead(int incidentId) async {
    if (incidentId <= 0) return;
    final cursor = await latestSeen?.call(incidentId);
    if (offline?.call() == true) return _saveRead(incidentId, cursor);
    try {
      await _dio.post('/incidents/$incidentId/chat/mark-read');
    } on DioException catch (e) {
      if (e.response != null || cursor == null) rethrow;
      await _saveRead(incidentId, cursor);
    }
  }
}
