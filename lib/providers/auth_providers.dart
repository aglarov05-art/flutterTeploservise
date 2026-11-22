import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import '../services/auth_service.dart';
import 'map_providers.dart';
import 'user_presence_provider.dart';
import '../services/secure_storage_service.dart';
import '../services/permission_service.dart';
import '../services/tenant_service.dart';
import '../services/realtime_service.dart';
import '../services/event_service.dart';
import '../services/offline_cache_store.dart';
import '../repositories/sync_repository.dart';
import '../services/user_cache_service.dart';
import '../services/user_service.dart';
import '../utils/constants.dart';
import '../utils/app_logger.dart';
import '../utils/network_errors.dart';

part 'auth_providers.g.dart';

enum AuthStatus {
  initial,
  authenticated,
  unauthenticated,
}

class AuthState {
  final AuthStatus status;
  final String? errorMessage;
  final bool isLoading;
  final String? organizationName;

  AuthState({
    required this.status,
    this.errorMessage,
    this.isLoading = false,
    this.organizationName,
  });

  AuthState copyWith({
    AuthStatus? status,
    String? errorMessage,
    bool? isLoading,
    String? organizationName,
  }) {
    return AuthState(
      status: status ?? this.status,
      errorMessage: errorMessage ?? this.errorMessage,
      isLoading: isLoading ?? this.isLoading,
      organizationName: organizationName ?? this.organizationName,
    );
  }
}

@riverpod
class Auth extends _$Auth {
  StreamSubscription? _eventSubscription;

  @override
  AuthState build() {
    // Слушаем logout events от AuthInterceptor (при 401 + failed refresh)
    final eventService = ref.watch(eventServiceProvider);
    _eventSubscription?.cancel();
    _eventSubscription = eventService.events.listen((event) {
      if (event == AppEvent.logout) {
        logDebug('🔑 [Auth] Received logout event — redirecting to login');
        // Сессия истекла (401 + неудачный refresh) — права тоже недействительны.
        ref.read(permissionStateProvider.notifier).clear();
        UserCacheService.clear();
        ref.invalidate(currentUserProvider);
        state = AuthState(status: AuthStatus.unauthenticated);
      } else if (event == AppEvent.permissionsStale) {
        // Сервер отказал по правам → наш снэпшот устарел. Перечитываем, и
        // UI сам скроет то, чего больше нет (кнопки, пункты меню).
        logDebug('🔐 [Auth] Permissions stale — reloading from server');
        ref.read(permissionStateProvider.notifier).loadFromServer();
      }
    });
    ref.onDispose(() => _eventSubscription?.cancel());

    _checkAuth();
    return AuthState(status: AuthStatus.initial, isLoading: true);
  }

  Future<void> _checkAuth() async {
    final storage = ref.watch(secureStorageServiceProvider);
    final token = await storage.getAccessToken();
    if (token == null) {
      state = state.copyWith(status: AuthStatus.unauthenticated, isLoading: false);
      return;
    }

    // Проверяем exp claim — не истёк ли access token
    bool tokenExpired = false;
    try {
      final parts = token.split('.');
      if (parts.length == 3) {
        String payload = parts[1];
        switch (payload.length % 4) {
          case 2: payload += '=='; break;
          case 3: payload += '='; break;
        }
        final decoded = utf8.decode(base64Url.decode(payload));
        final json = jsonDecode(decoded) as Map<String, dynamic>;
        final exp = json['exp'] as int?;
        if (exp != null) {
          final expiresAt = DateTime.fromMillisecondsSinceEpoch(exp * 1000, isUtc: true);
          tokenExpired = DateTime.now().toUtc().isAfter(expiresAt);
          logDebug('🔑 [Auth] Token exp: $expiresAt, expired: $tokenExpired');
        }
      }
    } catch (_) {}

    if (tokenExpired) {
      logDebug('⚠️ [Auth] Access token expired — trying refresh...');
      final refreshToken = await storage.getRefreshToken();
      if (refreshToken != null && refreshToken.isNotEmpty) {
        try {
          final dio = Dio(BaseOptions(
            baseUrl: AppConstants.baseUrl,
            connectTimeout: const Duration(seconds: 15),
            receiveTimeout: const Duration(seconds: 15),
          ));
          final response = await dio.post(
            AppConstants.refresh,
            data: {'refresh_token': refreshToken},
          );
          if (response.statusCode == 200 && response.data != null) {
            final newAccess = response.data['access_token'] as String?;
            final newRefresh = response.data['refresh_token'] as String?;
            if (newAccess != null) await storage.saveAccessToken(newAccess);
            if (newRefresh != null) await storage.saveRefreshToken(newRefresh);
            logDebug('✅ [Auth] Token refreshed at startup');
            state = state.copyWith(status: AuthStatus.authenticated, isLoading: false);
            _onAuthenticated();
            return;
          }
        } catch (e) {
          logDebug('❌ [Auth] Refresh failed: $e');
          final status = e is DioException ? e.response?.statusCode : null;
          final serverDidNotAnswer =
              isNetworkError(e) || (status != null && status >= 500);
          if (serverDidNotAnswer) {
            // OFFLINE: сервер не ответил — сессия, возможно, жива. Токены
            // НЕ стираем: при появлении сети AuthInterceptor обновит их сам.
            final cachedUser = await UserCacheService.getCachedUser();
            if (UserCacheService.hasOfflineAccess(cachedUser)) {
              // Пользователю разрешена работа без сети — пускаем на
              // кэшированных данных и правах. Права грузятся из кэша
              // SharedPreferences (PermissionStateNotifier._loadCached).
              logDebug('📴 [Auth] Offline start with cached session (${cachedUser!.username})');
              state = state.copyWith(status: AuthStatus.authenticated, isLoading: false);
              _onAuthenticated();
              return;
            }
            // Без offline-права войти нельзя, но и сессию не уничтожаем:
            // с появлением сети следующий запуск обновит токен без пароля.
            logDebug('📴 [Auth] Server unreachable, no offline access — login screen, tokens kept');
            state = state.copyWith(
              status: AuthStatus.unauthenticated,
              isLoading: false,
              errorMessage: 'Нет связи с сервером. Работа без интернета для вашей учётной записи не разрешена.',
            );
            return;
          }
        }
      }
      // Refresh не помог — очищаем и на логин
      logDebug('❌ [Auth] Forcing re-login');
      await storage.clearAuthData();
      await UserCacheService.clear();
      state = state.copyWith(status: AuthStatus.unauthenticated, isLoading: false);
      return;
    }

    // Токен валиден
    state = state.copyWith(status: AuthStatus.authenticated, isLoading: false);
    _onAuthenticated();
  }

  /// Всё, что нужно для КАЖДОГО пути, который даёт authenticated.
  void _onAuthenticated() {
    _loadPermissions();
    _warmCurrentUser();
  }

  /// Загружает профиль и тем самым кладёт его в UserCacheService.
  ///
  /// OFFLINE: currentUserProvider до этого читался только отдельными
  /// экранами. Если пользователь их не открывал, профиля в кэше не было, и
  /// при пропаже сети право offline-работы определить было не из чего.
  void _warmCurrentUser() {
    ref.read(currentUserProvider.future).ignore();
  }

  /// Загружает права с сервера — для КАЖДОГО пути, который даёт
  /// authenticated: логин, валидный токен при старте, refresh при старте.
  ///
  /// BUGFIX («Ваши права и доступ» — всё «Запрещено»). В проекте два
  /// провайдера с именем `Auth`: этот (`auth_providers.dart`) и
  /// `auth_provider.dart`. UI (main, login, profile, settings) ходит в ЭТОТ, а
  /// `_loadPermissions()` был только в другом — его подтягивал
  /// `incident_providers.dart`, то есть права грузились ПОБОЧНЫМ ЭФФЕКТОМ
  /// инициализации дубля при открытии экрана с инцидентами. Где этот дубль не
  /// успевал инициализироваться, снэпшот прав оставался пустым, и
  /// `hasPermission()` возвращал false для всего — включая админа с 52/52
  /// разрешениями на сервере. Запрос GET /permissions/me при этом вообще не
  /// уходил, поэтому в серверных логах его не было.
  ///
  /// Загрузка прав не должна валить авторизацию: ошибку глотает сам
  /// `PermissionService`, здесь нужен только запуск.
  void _loadPermissions() {
    ref.read(permissionStateProvider.notifier).loadFromServer();
  }

  Future<void> login(String username, String password) async {
    state = state.copyWith(isLoading: true, errorMessage: null);
    try {
      final authService = ref.read(authServiceProvider);
      // Профиль предыдущего пользователя (и его право работать без сети)
      // не должен пережить вход другого человека на этом устройстве.
      await UserCacheService.clear();
      final loginResponse = await authService.login(username, password);
      ref.invalidate(currentUserProvider);
      // Кэш прав один на устройство и не привязан к пользователю. Если
      // предыдущий сеанс завершился некорректно (приложение убили, logout
      // не прошёл), в кэше лежат права ДРУГОГО человека — и новый
      // пользователь на мгновение увидел бы их. Чистим до загрузки своих.
      ref.read(permissionStateProvider.notifier).clear();
      // Организация сессии в глобальном состоянии: от неё зависит провайдер
      // локальной БД (отдельный файл кэша на тенанта).
      ref.read(currentOrganizationProvider.notifier)
          .set(TenantService.currentOrganizationId);
      // Явно сбрасываем данные карты: смена организации меняет файл
      // локальной БД, и прежние дома с котельными относятся к другой
      // компании. Полагаться только на перестроение по цепочке
      // зависимостей ненадёжно — провайдер keepAlive, и при неудачном
      // стечении обстоятельств он оставался с пустым кэшем до
      // перезапуска приложения.
      ref.invalidate(mapDataProvider);
      ref.invalidate(usersWithPresenceProvider);
      state = state.copyWith(
        status: AuthStatus.authenticated,
        isLoading: false,
        organizationName: loginResponse.organizationName,
      );
      _onAuthenticated();
    } catch (e) {
      logDebug('🔥 [AuthProvider] Caught error: $e, type: ${e.runtimeType}');
      String errorMessage = 'Произошла непредвиденная ошибка: $e';
      
      if (e is DioException) {
        if (e.type == DioExceptionType.connectionTimeout || 
            e.type == DioExceptionType.receiveTimeout ||
            e.type == DioExceptionType.connectionError) {
          errorMessage = 'Ошибка сети. Проверьте подключение к интернету.';
        } else if (e.response != null) {
          final statusCode = e.response!.statusCode;
          if (statusCode == 401) {
            errorMessage = 'Неверный логин или пароль.';
          } else if (statusCode == 400) {
            errorMessage = e.response?.data['detail'] ?? 'Неверный запрос.';
          } else if (statusCode != null && statusCode >= 500) {
            errorMessage = 'Ошибка сервера. Пожалуйста, попробуйте позже.';
          } else {
             errorMessage = 'Ошибка: ${e.response?.statusMessage}';
          }
        }
      }

      state = state.copyWith(
        status: AuthStatus.unauthenticated,
        isLoading: false,
        errorMessage: errorMessage,
      );
    }
  }

  Future<void> logout() async {
    // >>> LAST GASP: Отправляем финальный pong с GPS ДО очистки токенов
    try {
      final realtimeService = ref.read(realtimeServiceProvider);
      realtimeService.sendLastPong();
      // Даём WebSocket 500мс на фактическую отправку фрейма
      await Future.delayed(const Duration(milliseconds: 500));
      realtimeService.disconnect();
    } catch (_) {
      // RealtimeService может быть не инициализирован — не критично
    }
    
    // OFFLINE: офлайн-данные собраны с правами вышедшего пользователя, а
    // неотправленные изменения иначе ушли бы на сервер от имени того, кто
    // войдёт следующим. Пользователь предупреждён об этом при выходе
    // (confirmLogout). Чистим ДО authService.logout: он сбрасывает
    // организацию, а с ней — выбор файла БД.
    try {
      await ref.read(offlineCacheStoreProvider).clearAll();
      await ref.read(syncRepositoryProvider).clearPendingQueue();
    } catch (e) {
      logDebug('⚠️ [Auth] Offline data cleanup failed: $e');
    }

    final authService = ref.read(authServiceProvider);
    await authService.logout();
    // Права — часть сессии: без сброса следующий пользователь на этой машине
    // получил бы их из кэша предыдущего.
    ref.read(permissionStateProvider.notifier).clear();
    await UserCacheService.clear();
    ref.invalidate(currentUserProvider);
    ref.read(currentOrganizationProvider.notifier).set(null);
    ref.invalidate(usersWithPresenceProvider);
    state = AuthState(status: AuthStatus.unauthenticated);
  }
}
