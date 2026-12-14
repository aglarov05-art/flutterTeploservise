import 'package:universal_io/universal_io.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/api_models.dart';
import '../models/organization_models.dart';
import 'tenant_service.dart';
import 'server_reachability_service.dart';
import '../database/offline_identity.dart';
import '../providers/user_presence_provider.dart';
import 'auth_service.dart';
import 'base_api_service.dart';
import 'offline_auth_vault_service.dart';
import 'offline_cache_store.dart';
import 'user_cache_service.dart';
import '../utils/constants.dart';
import '../utils/network_errors.dart';

final userServiceProvider = Provider<UserService>((ref) {
  final dio = ref.watch(dioProvider);
  return UserService(dio);
});

class UserService {
  final Dio _dio;

  UserService(this._dio);

  Future<List<APIUserResponse>> getAllUsers() async {
    final response = await _dio.get('/users/');
    final users = (response.data as List)
        .map((e) => APIUserResponse.fromJson(e))
        .toList();
    return users;
  }

  /// Загрузка аватарки пользователя (POST /users/{id}/avatar)
  Future<APIUserResponse> uploadAvatar(int userId, File imageFile) async {
    final fileName = imageFile.path.split('/').last;
    final formData = FormData.fromMap({
      'file': await MultipartFile.fromFile(
        imageFile.path,
        filename: fileName,
      ),
    });
    final response = await _dio.post(
      '/users/$userId/avatar',
      data: formData,
    );
    return APIUserResponse.fromJson(response.data);
  }

  /// Кроссплатформенная загрузка аватарки из байтов (Web + Mobile + Desktop).
  Future<APIUserResponse> uploadAvatarBytes(
    int userId,
    List<int> bytes,
    String fileName,
  ) async {
    final formData = FormData.fromMap({
      'file': MultipartFile.fromBytes(bytes, filename: fileName),
    });
    final response = await _dio.post(
      '/users/$userId/avatar',
      data: formData,
    );
    return APIUserResponse.fromJson(response.data);
  }

  /// Удаление аватарки пользователя (DELETE /users/{id}/avatar)
  Future<APIUserResponse> deleteAvatar(int userId) async {
    final response = await _dio.delete('/users/$userId/avatar');
    return APIUserResponse.fromJson(response.data);
  }

  /// Регистрация нового пользователя (POST /auth/register)
  /// Поддерживает как fullName, так и раздельные firstName/lastName/middleName
  Future<Map<String, dynamic>> registerUser({
    required String username,
    required String email,
    required String password,
    String? fullName,
    String? firstName,
    String? lastName,
    String? middleName,
    String? phoneNumber,
    String? position,
    String? notes,
    String? role,
  }) async {
    final body = <String, dynamic>{
      'username': username,
      'email': email,
      'password': password,
    };
    if (fullName != null && fullName.isNotEmpty) body['full_name'] = fullName;
    if (firstName != null && firstName.isNotEmpty) body['first_name'] = firstName;
    if (lastName != null && lastName.isNotEmpty) body['last_name'] = lastName;
    if (middleName != null && middleName.isNotEmpty) body['middle_name'] = middleName;
    if (phoneNumber != null && phoneNumber.isNotEmpty) body['phone_number'] = phoneNumber;
    if (position != null && position.isNotEmpty) body['position'] = position;
    if (notes != null && notes.isNotEmpty) body['notes'] = notes;
    if (role != null && role.isNotEmpty) body['role'] = role;

    final response = await _dio.post('/auth/register', data: body);
    return response.data as Map<String, dynamic>;
  }

  /// Обновление пользователя администратором (PUT /users/{id})
  Future<APIUserResponse> updateUserByAdmin({
    required int userId,
    String? username,
    String? email,
    String? firstName,
    String? lastName,
    String? middleName,
    String? phoneNumber,
    String? position,
    String? notes,
    String? role,
    bool? isActive,
    bool? isBlocked,
    bool? canEditOffline,
    String? ifUnmodifiedSince,
  }) async {
    final body = <String, dynamic>{};
    if (username != null) body['username'] = username;
    if (email != null) body['email'] = email;
    if (firstName != null) body['first_name'] = firstName;
    if (lastName != null) body['last_name'] = lastName;
    if (middleName != null) body['middle_name'] = middleName;
    if (phoneNumber != null) body['phone_number'] = phoneNumber;
    if (position != null) body['position'] = position;
    if (notes != null) body['notes'] = notes;
    if (role != null) body['role'] = role;
    if (isActive != null) body['is_active'] = isActive;
    if (isBlocked != null) body['is_blocked'] = isBlocked;
    if (canEditOffline != null) body['can_edit_offline'] = canEditOffline;

    final response = await _dio.put(
      '/users/$userId',
      data: body,
      options: (ifUnmodifiedSince != null && ifUnmodifiedSince.isNotEmpty)
          ? Options(headers: {'If-Unmodified-Since': ifUnmodifiedSince})
          : null,
    );
    return APIUserResponse.fromJson(response.data);
  }

  /// Изменение пароля пользователя администратором (POST /users/{id}/change-password)
  Future<void> changeUserPasswordByAdmin({
    required int userId,
    required String newPassword,
  }) async {
    await _dio.post('/users/$userId/change-password', data: {
      'new_password': newPassword,
    });
  }

  /// Изменение собственного пароля текущего пользователя (POST /users/me/change-password)
  Future<void> changeMyPassword({
    required String oldPassword,
    required String newPassword,
  }) async {
    await _dio.post('/users/me/change-password', data: {
      'old_password': oldPassword,
      'new_password': newPassword,
    });
  }

  /// Самостоятельное удаление (деактивация) аккаунта текущим пользователем
  /// (POST /users/me/delete, App Store Review Guideline 5.1.1(v)).
  Future<void> deleteMyAccount({
    required String password,
    String? reason,
  }) async {
    await _dio.post('/users/me/delete', data: {
      'password': password,
      if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
    });
  }

  /// Деактивация пользователя (POST /users/{id}/deactivate)
  Future<void> deactivateUser(int userId) async {
    await _dio.post('/users/$userId/deactivate');
  }

  /// Активация пользователя (POST /users/{id}/activate)
  Future<void> activateUser(int userId) async {
    await _dio.post('/users/$userId/activate');
  }

  /// Блокировка пользователя (POST /users/{id}/block)
  Future<void> blockUser(int userId) async {
    await _dio.post('/users/$userId/block');
  }

  /// Разблокировка пользователя (POST /users/{id}/unblock)
  Future<void> unblockUser(int userId) async {
    await _dio.post('/users/$userId/unblock');
  }

  /// Удаление пользователя (DELETE /users/{id})
  Future<void> deleteUser(int userId) async {
    await _dio.delete('/users/$userId');
  }

  /// Активные геолокации сотрудников за последние 12 часов (GET /users/active)
  Future<List<Map<String, dynamic>>> getActiveUserLocations() async {
    final response = await _dio.get('/users/active');
    return (response.data as List? ?? [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  /// Последняя сохранённая геопозиция сотрудника (GET /users/{id}/latest-location)
  Future<Map<String, dynamic>> getLatestUserLocation(int userId) async {
    final response = await _dio.get('/users/$userId/latest-location');
    return Map<String, dynamic>.from(response.data as Map);
  }

  /// Запросить актуальную геопозицию сотрудника через WS/Push (POST /users/{id}/ping-location)
  Future<Map<String, dynamic>> pingUserLocation(int userId) async {
    final response = await _dio.post('/users/$userId/ping-location');
    return Map<String, dynamic>.from(response.data as Map);
  }

  /// История изменений учётной записи пользователя (GET /users/{id}/activity)
  Future<List<Map<String, dynamic>>> getUserActivity(
    int userId, {
    int skip = 0,
    int limit = 100,
  }) async {
    final response = await _dio.get(
      '/users/$userId/activity',
      queryParameters: {'skip': skip, 'limit': limit},
    );
    return (response.data as List? ?? [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }
}

// Единый реактивный источник списка пользователей — напрямую из usersWithPresenceProvider
// (без дублирующего кэша и лишних GET /users/ на каждое WS-событие).
final usersProvider = Provider<AsyncValue<List<APIUserResponse>>>((ref) {
  final presenceState = ref.watch(usersWithPresenceProvider);
  if (presenceState.isLoading && presenceState.users.isEmpty) {
    return const AsyncValue.loading();
  }
  if (presenceState.error != null && presenceState.users.isEmpty) {
    return AsyncValue.error(presenceState.error!, StackTrace.current);
  }
  return AsyncValue.data(presenceState.users);
});

final usersMapProvider = Provider<AsyncValue<Map<int, APIUserResponse>>>((ref) {
  final usersAsync = ref.watch(usersProvider);
  return usersAsync.whenData((list) => {for (final user in list) user.id: user});
});

/// Текущий пользователь — GET /users/me.
///
/// Единственный источник своего id для UI.
///
/// Раньше в проекте было ДВА провайдера с именем `authProvider`. Тот, что
/// хранил `user`, инициализировался лишь как побочный эффект импорта из
/// incident_providers, поэтому его состояние могло быть пустым: экран чата
/// сравнивал `comment.userId == null` и показывал СВОИ сообщения как чужие —
/// слева, с аватаркой и чужим именем. Дубль удалён, id берём здесь.
///
/// `usersProvider` для этого не годится: он требует права `user.read`,
/// которого у обычного сотрудника нет, а свой профиль доступен всем.
///
/// OFFLINE: профиль кэшируется при каждом успешном ответе. Если сервер не
/// ответил (нет сети, таймаут, 502-504) — отдаём кэш. Без этого
/// `canEditOfflineProvider` терял пользователя и запрещал работу без сети.
/// Отказ сервера (401/403) кэшем НЕ маскируется — пробрасывается дальше.
final currentUserProvider = FutureProvider<APIUserResponse>((ref) async {
  final authService = ref.watch(authServiceProvider);
  final identity = ref.watch(offlineIdentityProvider);
  final session = ref.watch(tokenRefreshCoordinatorProvider);
  final generation = session.generation;
  bool current() => ref.mounted && session.active && generation == session.generation &&
      identity == ref.read(offlineIdentityProvider);
  bool matches(APIUserResponse user) => user.id == identity.user &&
      (user.organizationId == null || user.organizationId == identity.org);
  if (!current()) throw StateError('Сессия завершена');
  final cachedProfile = UserCacheService.current;
  if (cachedProfile != null && matches(cachedProfile) &&
      UserCacheService.canUseOfflineRead(cachedProfile) &&
      ref.read(serverReachabilityProvider) != ServerReachability.reachable) {
    ref.listen(serverReachabilityProvider, (_, next) {
      if (next == ServerReachability.reachable) ref.invalidateSelf();
    });
    return cachedProfile;
  }
  try {
    final user = await authService.getCurrentUser();
    if (!current() || (identity.user != null && !matches(user))) {
      throw StateError('Профиль не принадлежит текущей сессии');
    }
    if (user.organizationFunction != null) {
      final fn = OrganizationFunction.fromApi(user.organizationFunction);
      await TenantService.setOrganizationFunction(fn);
      if (!current()) throw StateError('Сессия изменилась');
      ref.read(currentOrganizationFunctionProvider.notifier).set(fn);
    }
    await UserCacheService.saveUser(user);
    if (!current()) throw StateError('Сессия изменилась');
    // Обновляем профиль (вкл. can_edit_offline) в OfflineAuthVault для офлайн-входа.
    await ref.read(offlineAuthVaultProvider).updateUserProfile(
          serverBaseUrl: AppConstants.baseUrl,
          user: user,
        );
    // Офлайн-кэш другого пользователя этого устройства — удалить.
    if (!current()) throw StateError('Сессия изменилась');
    await ref.read(offlineCacheStoreProvider).ensureOwner(user.id);
    if (!current()) throw StateError('Сессия изменилась');
    return user;
  } catch (e) {
    if (current() && isNetworkError(e)) {
      final cached = await UserCacheService.getCachedUser();
      if (cached != null && matches(cached) && UserCacheService.canUseOfflineRead(cached) && current()) {
        if (cached.organizationFunction != null) {
          final fn = OrganizationFunction.fromApi(cached.organizationFunction);
          await TenantService.setOrganizationFunction(fn);
          if (!current()) throw StateError('Сессия изменилась');
          ref.read(currentOrganizationFunctionProvider.notifier).set(fn);
        }
        return cached;
      }
    }
    rethrow;
  }
});

/// Свой user_id или null, если профиль ещё не загружен.
final currentUserIdProvider = Provider<int?>((ref) {
  return ref.watch(currentUserProvider).value?.id;
});

