import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/api_models.dart';
import '../models/user_role.dart';
import 'tenant_service.dart';
import '../database/offline_identity.dart';
import '../utils/constants.dart';
import '../utils/app_logger.dart';

/// Кэш профиля текущего пользователя (GET /users/me).
///
/// OFFLINE: без него `currentUserProvider` падал при отсутствии сети,
/// `canEditOfflineProvider` получал `null` и возвращал false — то есть
/// offline-запись запрещалась ровно тогда, когда она нужна. Профиль
/// сохраняется при каждом успешном ответе сервера и отдаётся, когда
/// сервер недоступен.
///
/// Привязан к сессии: очищается при выходе и перед новым входом, чтобы
/// следующий пользователь на этом устройстве не получил чужой профиль
/// (а с ним — чужое право работать без сети).
class UserCacheService {
  static APIUserResponse? _current;
  static APIUserResponse? get current => _current;
  static const _serverKey = 'cached_user_server_v1';

  static Future<void> preload() async {
    final prefs = await SharedPreferences.getInstance();
    if (!prefs.containsKey('offline_legacy_server')) {
      await prefs.setString('offline_legacy_server', OfflineIdentityNotifier.serverKey(AppConstants.baseUrl));
    }
    _current = await getCachedUser();
  }

  static const _cacheKey = 'cached_current_user_v1';
  static const _savedAtKey = 'cached_current_user_saved_at_v1';

  static Future<void> saveUser(APIUserResponse user) async {
    _current = user;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_serverKey, OfflineIdentityNotifier.serverKey(AppConstants.baseUrl));
      await prefs.setString(_cacheKey, jsonEncode(user.toJson()));
      await prefs.setString(_savedAtKey, DateTime.now().toIso8601String());
    } catch (e) {
      logDebug('⚠️ [UserCache] save failed: $e');
    }
  }

  static Future<APIUserResponse?> getCachedUser() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final server = prefs.getString(_serverKey);
      if (server != null && server != OfflineIdentityNotifier.serverKey(AppConstants.baseUrl)) return null;
      final raw = prefs.getString(_cacheKey);
      if (raw == null) return null;
      return APIUserResponse.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (e) {
      logDebug('⚠️ [UserCache] read failed: $e');
      return null;
    }
  }

  /// Когда профиль последний раз подтверждался сервером.
  static Future<DateTime?> getSavedAt() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_savedAtKey);
      return raw == null ? null : DateTime.tryParse(raw);
    } catch (_) {
      return null;
    }
  }

  static Future<void> clear() async {
    _current = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_cacheKey);
      await prefs.remove(_serverKey);
      await prefs.remove(_savedAtKey);
    } catch (_) {}
  }

  static bool canUseOfflineRead(APIUserResponse? user) =>
      user != null && user.isActive && user.isBlocked != true && user.isDeleted != true;

  static bool hasOfflineAccess(APIUserResponse? user) =>
      canUseOfflineRead(user) &&
      (TenantService.isSuperadmin || user!.role == UserRole.admin || user.canEditOffline);
}
