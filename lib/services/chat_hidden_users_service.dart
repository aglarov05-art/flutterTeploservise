import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/incident_models.dart';
import '../database/offline_identity.dart';

/// Локальный список скрытых собеседников в чатах инцидентов для текущего
/// аккаунта (App Store Review Guideline 1.2 — блокировка/скрытие UGC).
///
/// Хранит отображение `authorKey -> displayName` в SharedPreferences, не ломая
/// права и рабочий доступ организации.
class ChatHiddenUsersNotifier extends Notifier<Map<String, String>> {
  late Future<void> _initialLoad;
  late OfflineIdentity _owner;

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

  String _storageKey(OfflineIdentity identity) =>
      'chat_hidden_users_v2_${identity.folder}';

  @override
  Map<String, String> build() {
    _owner = ref.watch(offlineIdentityProvider);
    _initialLoad = _load();
    return const {};
  }

  Future<void> reload() => _initialLoad = _load();

  Future<void> _load() async {
    final owner = _owner;
    final session = ref;
    if (owner.user == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!session.mounted) return;
      // Только проверенный владелец прежней БД на исходном сервере
      // получает список v1, где в ключе был один идентификатор сотрудника.
      final raw =
          prefs.getString(_storageKey(owner)) ??
          (owner.suffix.isEmpty
              ? prefs.getString('chat_hidden_users_v1_${owner.user}')
              : null);
      if (raw == null || raw.isEmpty) {
        state = const {};
        return;
      }
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        state = decoded.map((k, v) => MapEntry(k.toString(), v.toString()));
      }
    } catch (_) {
      // Не ломаем UI при недоступности SharedPreferences.
    }
  }

  Future<void> _persist(Map<String, String> next) async {
    final owner = _owner;
    if (owner.user == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_storageKey(owner), jsonEncode(next));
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
    final session = ref;
    await _initialLoad;
    if (!session.mounted) return;
    final next = Map<String, String>.from(state);
    next[authorKey] = displayName.trim().isEmpty
        ? 'Пользователь'
        : displayName.trim();
    state = next;
    await _persist(next);
  }

  Future<void> unhideAuthor(String authorKey) async {
    final session = ref;
    await _initialLoad;
    if (!session.mounted) return;
    if (!state.containsKey(authorKey)) return;
    final next = Map<String, String>.from(state)..remove(authorKey);
    state = next;
    await _persist(next);
  }

  Future<void> clearAll() async {
    final session = ref;
    await _initialLoad;
    if (!session.mounted) return;
    state = const {};
    await _persist(const {});
  }
}

final chatHiddenUsersProvider =
    NotifierProvider<ChatHiddenUsersNotifier, Map<String, String>>(
      ChatHiddenUsersNotifier.new,
    );
