import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/incident_models.dart';
import 'user_cache_service.dart';

/// Локальный список скрытых собеседников в чатах инцидентов для текущего
/// аккаунта (App Store Review Guideline 1.2 — блокировка/скрытие UGC).
///
/// Хранит отображение `authorKey -> displayName` в SharedPreferences, не ломая
/// права и рабочий доступ организации.
class ChatHiddenUsersNotifier extends Notifier<Map<String, String>> {
  static const String _keyPrefix = 'chat_hidden_users_v1_';

  /// Возвращает стабильный ключ автора сообщения (`u:<id>` или `r:<id>`).
  static String? authorKeyForComment(IncidentComment comment) {
    if (comment.userId != null && comment.userId! > 0) {
      return 'u:${comment.userId}';
    }
    if (comment.residentId != null && comment.residentId! > 0) {
      return 'r:${comment.residentId}';
    }
    return null;
  }

  String _storageKey(int? currentUserId) =>
      '$_keyPrefix${currentUserId ?? 0}';

  @override
  Map<String, String> build() {
    _load();
    return const {};
  }

  Future<void> reload() => _load();

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final cachedUser = await UserCacheService.getCachedUser();
      final uid = cachedUser?.id;
      final raw = prefs.getString(_storageKey(uid));
      if (raw == null || raw.isEmpty) {
        state = const {};
        return;
      }
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        state = decoded.map(
          (k, v) => MapEntry(k.toString(), v.toString()),
        );
      }
    } catch (_) {
      // Не ломаем UI при недоступности SharedPreferences.
    }
  }

  Future<void> _persist(Map<String, String> next) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final cachedUser = await UserCacheService.getCachedUser();
      final uid = cachedUser?.id;
      await prefs.setString(_storageKey(uid), jsonEncode(next));
    } catch (_) {}
  }

  bool isHidden(IncidentComment comment) {
    final key = authorKeyForComment(comment);
    return key != null && state.containsKey(key);
  }

  Future<void> hideAuthor({
    required String authorKey,
    required String displayName,
  }) async {
    final next = Map<String, String>.from(state);
    next[authorKey] = displayName.trim().isEmpty ? 'Пользователь' : displayName.trim();
    state = next;
    await _persist(next);
  }

  Future<void> unhideAuthor(String authorKey) async {
    if (!state.containsKey(authorKey)) return;
    final next = Map<String, String>.from(state)..remove(authorKey);
    state = next;
    await _persist(next);
  }

  Future<void> clearAll() async {
    state = const {};
    await _persist(const {});
  }
}

final chatHiddenUsersProvider =
    NotifierProvider<ChatHiddenUsersNotifier, Map<String, String>>(
  ChatHiddenUsersNotifier.new,
);
