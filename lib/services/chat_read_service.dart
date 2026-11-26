import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'base_api_service.dart';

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
  return ChatReadService(dio);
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

  @override
  Map<int, int> build() => {};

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

  /// Сбросить локальное состояние (logout / смена организации).
  void reset() {
    _openIncidentRefs.clear();
    if (state.isNotEmpty) {
      state = {};
    }
  }

  /// Загрузить все счётчики с сервера
  Future<void> fetchAll() async {
    try {
      final service = ref.read(chatReadServiceProvider);
      final items = await service.getUnreadCounts();

      final Map<int, int> counts = {};
      for (final item in items) {
        if (item.unreadCount > 0 && !isIncidentOpen(item.incidentId)) {
          counts[item.incidentId] = item.unreadCount;
        }
      }
      state = counts;
    } catch (e) {
      // ignore: avoid_print
      print('❌ [ChatRead] Failed to fetch unread counts: $e');
    }
  }

  /// Пометить инцидент как прочитанный
  Future<void> markAsRead(int incidentId) async {
    // Оптимистичное обновление UI
    if (state.containsKey(incidentId)) {
      final newState = Map<int, int>.from(state);
      newState.remove(incidentId);
      state = newState;
    }

    try {
      final service = ref.read(chatReadServiceProvider);
      await service.markAsRead(incidentId);
    } catch (e) {
      // ignore: avoid_print
      print('❌ [ChatRead] Failed to mark as read: $e');
      await fetchAll();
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
    final newState = Map<int, int>.from(state);
    newState[incidentId] = (newState[incidentId] ?? 0) + 1;
    state = newState;
  }
}

/// API-сервис для работы с read cursor
class ChatReadService {
  final Dio _dio;

  ChatReadService(this._dio);

  /// Получить непрочитанные для всех инцидентов
  Future<List<UnreadCountItem>> getUnreadCounts() async {
    final response = await _dio.get('/chat/unread-counts');
    return (response.data as List)
        .map((e) => UnreadCountItem.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// Пометить все комментарии инцидента как прочитанные
  Future<void> markAsRead(int incidentId) async {
    await _dio.post('/incidents/$incidentId/chat/mark-read');
  }
}
