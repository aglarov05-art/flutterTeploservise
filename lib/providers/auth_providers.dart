import 'dart:async';
import 'dart:convert';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'connectivity_provider.dart';
import '../models/organization_models.dart';
import '../services/auth_service.dart';
import '../services/mobile_push_service.dart';
import '../utils/platform_info.dart';
import '../services/background_process_gate.dart';
import '../services/base_api_service.dart';
import 'map_providers.dart';
import 'user_presence_provider.dart';
import '../services/offline_auth_vault_service.dart';
import '../services/secure_storage_service.dart';
import '../services/permission_service.dart';
import '../services/server_reachability_service.dart';
import '../services/tenant_service.dart';
import '../services/realtime_service.dart';
import '../services/realtime_event_bus.dart';
import '../services/offline_cache_store.dart';
import '../database/offline_identity.dart';
import '../services/user_cache_service.dart';
import '../services/user_service.dart';
import '../utils/constants.dart';
import '../utils/app_logger.dart';
import '../utils/error_message_mapper.dart';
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

  static const Object _unset = Object();

  AuthState copyWith({
    AuthStatus? status,
    Object? errorMessage = _unset,
    bool? isLoading,
    Object? organizationName = _unset,
  }) {
    return AuthState(
      status: status ?? this.status,
      errorMessage: identical(errorMessage, _unset)
          ? this.errorMessage
          : errorMessage as String?,
      isLoading: isLoading ?? this.isLoading,
      organizationName: identical(organizationName, _unset)
          ? this.organizationName
          : organizationName as String?,
    );
  }
}

@riverpod
class Auth extends _$Auth {
  StreamSubscription? _eventSubscription;
  StreamSubscription? _orgEventSubscription;
  Future<void> _transition = Future.value();

  /// Serialize cleanup and activation even when the user submits the next
  /// login while logout is still removing local profile data.
  Future<void> _changeSession(Future<void> Function() change) {
    final pending = _transition.then((_) async {
      if (ref.mounted) await change();
    });
    _transition = pending.catchError((Object _) {});
    return pending;
  }

  void _invalidateSessionViews() {
    ref.invalidate(currentUserProvider);
    ref.invalidate(mapDataProvider);
    ref.invalidate(mapSearchQueryProvider);
    ref.invalidate(mapFilterProvider);
    ref.invalidate(usersWithPresenceProvider);
  }

  void _publishSignedOut() {
    state = AuthState(status: AuthStatus.unauthenticated);
    ref.read(offlineIdentityProvider.notifier).clear();
    ref.read(currentOrganizationProvider.notifier).set(null);
    ref.read(currentOrganizationFunctionProvider.notifier).set(OrganizationFunction.both);
    _invalidateSessionViews();
  }

  @override
  AuthState build() {
    // Слушаем logout / permissionsStale events от AuthInterceptor через RealtimeEventBus
    final eventBus = ref.watch(realtimeEventBusProvider);
    _eventSubscription?.cancel();
    _eventSubscription = eventBus.appEvents.listen((event) {
      if (event == AppEvent.logout) {
        final coordinator = ref.read(tokenRefreshCoordinatorProvider);
        final generation = coordinator.generation;
        if (state.status != AuthStatus.authenticated || coordinator.active) return;
        unawaited(_changeSession(() async {
          if (generation != coordinator.generation || state.status != AuthStatus.authenticated) return;
          await _resetSession('auth_event_logout');
        }));
      } else if (event == AppEvent.permissionsStale) {
        if (state.status != AuthStatus.authenticated) return;
        // Сервер отказал по правам → наш снэпшот устарел. Перечитываем, и
        // UI сам скроет то, чего больше нет (кнопки, пункты меню).
        logDebug('🔐 [Auth] Permissions stale — reloading from server');
        ref.read(permissionStateProvider.notifier).loadFromServer();
      }
    });
    // Мгновенно применяем смену функции/названия организации по WebSocket
    // (если суперадмин или админ организации переключил режим УК / РСО / УК + РСО).
    _orgEventSubscription?.cancel();
    _orgEventSubscription = eventBus.onEntity('organization').listen((event) {
      final currentOrgId = TenantService.currentOrganizationId;
      if (currentOrgId == null || state.status != AuthStatus.authenticated) return;
      final data = event.entityData;
      final incomingOrgId = event.entityIdInt ??
          (data?['id'] is num ? (data!['id'] as num).toInt() : null);
      if (event.action == RealtimeAction.reload) {
        ref.invalidate(currentUserProvider);
        return;
      }
      if (incomingOrgId != null && incomingOrgId != currentOrgId) return;
      if (data != null && data.containsKey('organization_function')) {
        final fn = OrganizationFunction.fromApi(data['organization_function']);
        unawaited(TenantService.setOrganizationFunction(fn));
        ref.read(currentOrganizationFunctionProvider.notifier).set(fn);
        if (data['name'] is String && (data['name'] as String).isNotEmpty) {
          state = state.copyWith(organizationName: data['name'] as String);
        }
        ref.invalidate(currentUserProvider);
      }
    });
    ref.onDispose(() {
      _eventSubscription?.cancel();
      _orgEventSubscription?.cancel();
    });

    unawaited(_checkAuth().catchError((Object error) {
      logDebug('Ошибка запуска сессии: $error');
      if (ref.mounted && state.status == AuthStatus.initial) {
        state = AuthState(status: AuthStatus.unauthenticated,
            errorMessage: 'Не удалось открыть локальные данные. Повторите вход.');
      }
    }));
    return AuthState(status: AuthStatus.initial, isLoading: true);
  }

  /// Переключение сервера не удаляет офлайн-очереди и сохранённые профили.
  Future<void> resetForServerSwitch() => _changeSession(() async {
    await Future.wait([
      _resetSession('server_switch'),
      ref.read(secureStorageServiceProvider).clearAuthData(),
    ]);
  });

  Future<void> _resetSession(String reason) async {
    ref.read(tokenRefreshCoordinatorProvider).invalidateSession();
    final revoke = reason == 'auth_event_logout' || reason == 'startup_refresh_rejected' ||
        reason == 'inactive_user';
    ref.read(backgroundProcessGateProvider).transitionTo(
      BackgroundProcessMode.login,
      reason: reason,
    );
    try {
      ref.read(realtimeServiceProvider).disconnect();
    } catch (_) {
      logDebug('⚠️ [Auth] WebSocket disconnect failed during session reset');
    }
    await Future.wait([
      if (revoke) ref.read(offlineAuthVaultProvider).removeActiveEntry(),
      TenantService.clear(),
      UserCacheService.clear(),
      ref.read(permissionStateProvider.notifier).clear(),
    ]);
    if (ref.mounted) _publishSignedOut();
  }

  Future<bool> _hasNetworkInterface() async {
    try {
      final results = await Connectivity().checkConnectivity();
      return results.any((r) => r != ConnectivityResult.none);
    } catch (_) {
      return true;
    }
  }

  Future<void> _checkAuth() async {
    bool stillChecking() => ref.mounted && state.status == AuthStatus.initial;
    final storage = ref.watch(secureStorageServiceProvider);
    final token = await storage.getAccessToken();
    if (!stillChecking()) return;
    if (token == null) {
      ref.read(tokenRefreshCoordinatorProvider).invalidateSession();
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

    final userId = OfflineIdentityNotifier.subject(token);
    final profile = await UserCacheService.getCachedUser();
    if (!stillChecking()) return;
    final hasProfile = profile != null && profile.id == userId &&
        (profile.organizationId == null || profile.organizationId == TenantService.currentOrganizationId);
    if (profile != null && (!hasProfile || !UserCacheService.canUseOfflineRead(profile))) {
      await UserCacheService.clear();
      if (!stillChecking()) return;
      await ref.read(permissionStateProvider.notifier).clear();
      if (!stillChecking()) return;
      if (hasProfile) {
        await storage.clearAuthData();
        if (stillChecking()) await _resetSession('inactive_user');
        return;
      }
    }
    final reachability = ref.read(serverReachabilityProvider.notifier);
    final network = await _hasNetworkInterface().timeout(
      const Duration(milliseconds: 250), onTimeout: () => true,
    );
    if (!stillChecking()) return;
    if (!network) reachability.handleConnectivityChanged([ConnectivityResult.none]);
    final probe = network && hasProfile ? reachability.probeStartupFast() : null;
    await Future.wait([
      ref.read(offlineIdentityProvider.notifier).activate(userId),
      if (hasProfile) ref.read(permissionStateProvider.notifier).restoreCached(),
    ]);
    if (!stillChecking()) return;
    if (tokenExpired) {
      if (!network || (probe != null && !await probe)) {
        if (!stillChecking()) return;
        state = state.copyWith(
          status: hasProfile ? AuthStatus.authenticated : AuthStatus.unauthenticated,
          isLoading: false,
        );
        if (hasProfile) _onAuthenticated();
        return;
      }
      if (!stillChecking()) return;
      logDebug('⚠️ [Auth] Access token expired — trying refresh...');
      final refreshToken = await storage.getRefreshToken();
      if (!stillChecking()) return;
      if (refreshToken != null && refreshToken.isNotEmpty) {
        final refreshRes = await ref
            .read(tokenRefreshCoordinatorProvider)
            .refreshToken(
              baseUrl: AppConstants.baseUrl,
              failedAccessToken: token,
            );
        if (!stillChecking()) return;
        if (refreshRes == TokenRefreshResult.success) {
          logDebug('✅ [Auth] Token refreshed at startup');
          state = state.copyWith(
            status: AuthStatus.authenticated,
            isLoading: false,
          );
          _onAuthenticated();
          return;
        }
        if (refreshRes == TokenRefreshResult.networkError) {
          // Сетевой сбой / таймаут / 5xx оставляют сессию активной в офлайн-режиме!
          ref.read(serverReachabilityProvider.notifier).reportFailure();
          if (!hasProfile) {
            state = state.copyWith(status: AuthStatus.unauthenticated, isLoading: false);
            return;
          }
          state = state.copyWith(
            status: AuthStatus.authenticated,
            isLoading: false,
          );
          _onAuthenticated();
          return;
        }
      }
      // Refresh не помог (подтверждённый 401 или нет refreshToken онлайн) — очищаем и на логин
      logDebug('❌ [Auth] Forcing re-login');
      await storage.clearAuthData();
      if (stillChecking()) await _resetSession('startup_refresh_rejected');
      return;
    }

    // Токен валиден
    state = state.copyWith(status: AuthStatus.authenticated, isLoading: false);
    _onAuthenticated();
  }

  /// Всё, что нужно для КАЖДОГО пути, который даёт authenticated.
  void _onAuthenticated() {
    if (!ref.read(isOfflineProvider)) _loadPermissions();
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

  /// Офлайн-вход по логину и паролю через защищённый [OfflineAuthVaultService].
  /// Возвращает `null` при успехе или человекочитаемую причину отказа.
  Future<String?> _tryOfflineLogin(String username, String password) async {
    final vault = ref.read(offlineAuthVaultProvider);
    final result = await vault.verifyOfflineLogin(
      serverBaseUrl: AppConstants.baseUrl,
      username: username,
      password: password,
    );

    switch (result.status) {
      case OfflineLoginStatus.noCachedProfile:
        return 'Нет интернета. Для первого входа без сети нужно хотя бы один раз войти с интернетом.';
      case OfflineLoginStatus.invalidCredentials:
        return 'Неверный логин или пароль.';
      case OfflineLoginStatus.offlineNotPermitted:
        return 'Нет интернета. У вашей учётной записи отключён режим работы без интернета.';
      case OfflineLoginStatus.success:
        final entry = result.entry!;
        final user = result.user!;
        final storage = ref.read(secureStorageServiceProvider);

        if (entry.accessToken.isNotEmpty) {
          await storage.saveAccessToken(entry.accessToken);
        }
        if (entry.refreshToken != null && entry.refreshToken!.isNotEmpty) {
          await storage.saveRefreshToken(entry.refreshToken!);
        } else {
          await storage.deleteRefreshToken();
        }

        final offlineOrgFn = OrganizationFunction.fromApi(
          entry.organizationFunction ?? user.organizationFunction,
        );
        await TenantService.setOrganization(
          entry.organizationId,
          isSuperadmin: entry.isSuperadmin,
          organizationFunction: offlineOrgFn,
        );
        await UserCacheService.saveUser(user);
        await ref.read(permissionStateProvider.notifier).clear();
        if (result.permissions != null) {
          await ref
              .read(permissionStateProvider.notifier)
              .restoreSnapshot(result.permissions!);
        }

        ref.read(serverReachabilityProvider.notifier).reportFailure();
        await ref.read(offlineIdentityProvider.notifier).activate(user.id);
        ref.read(tokenRefreshCoordinatorProvider).activateSession();
        ref.read(currentOrganizationProvider.notifier).set(entry.organizationId);
        ref.read(currentOrganizationFunctionProvider.notifier).set(offlineOrgFn);
        _invalidateSessionViews();

        logDebug('📴 [AuthProvider] Offline login succeeded for ${user.username}');
        state = state.copyWith(
          status: AuthStatus.authenticated,
          isLoading: false,
          errorMessage: null,
          organizationName: entry.organizationName,
        );
        return null;
    }
  }

  Future<void> login(String username, String password) =>
      _changeSession(() => _login(username, password));

  Future<void> _login(String username, String password) async {
    if (state.status == AuthStatus.authenticated) return;
    state = AuthState(status: AuthStatus.unauthenticated, isLoading: true);
    await ref.read(tokenRefreshCoordinatorProvider).prepareLogin();

    // При входе на другой сервер статус предыдущего может ещё быть
    // unreachable. Если сеть есть, проверяем выбранный адрес до входа офлайн.
    final offlineNow = ref.read(noNetworkInterfaceProvider) || !(await _hasNetworkInterface()) ||
        (ref.read(serverReachabilityProvider) != ServerReachability.reachable &&
            !await ref.read(serverReachabilityProvider.notifier).probeStartupFast());
    if (offlineNow) {
      final err = await _tryOfflineLogin(username, password);
      if (err != null) {
        state = state.copyWith(
          status: AuthStatus.unauthenticated,
          isLoading: false,
          errorMessage: err,
        );
      }
      return;
    }

    try {
      final authService = ref.read(authServiceProvider);
      final loginResponse = await authService.login(username, password);

      // Профиль и права предыдущего пользователя чистим ТОЛЬКО после того,
      // как сервер подтвердил новый вход (чтобы сетевой сбой не сломал офлайн-вход).
      await UserCacheService.clear();
      await ref.read(permissionStateProvider.notifier).clear();

      // Сохраняем солёный хэш и метаданные сессии для будущего офлайн-входа.
      await ref.read(offlineAuthVaultProvider).saveOnlineLogin(
            serverBaseUrl: AppConstants.baseUrl,
            username: username,
            password: password,
            accessToken: loginResponse.accessToken,
            refreshToken: loginResponse.refreshToken,
            organizationId: loginResponse.organizationId,
            organizationName: loginResponse.organizationName,
            organizationFunction: loginResponse.organizationFunction,
            isSuperadmin: loginResponse.isSuperadmin,
          );

      await ref.read(offlineIdentityProvider.notifier).activate(
          OfflineIdentityNotifier.subject(loginResponse.accessToken));
      ref.read(tokenRefreshCoordinatorProvider).activateSession();
      // Организация и функция сессии в глобальном состоянии: от них зависят
      // локальная БД и видимость РСО/УК разделов.
      ref.read(currentOrganizationProvider.notifier)
          .set(TenantService.currentOrganizationId);
      ref.read(currentOrganizationFunctionProvider.notifier)
          .set(TenantService.currentOrganizationFunction);
      _invalidateSessionViews();
      state = state.copyWith(
        status: AuthStatus.authenticated,
        isLoading: false,
        errorMessage: null,
        organizationName: loginResponse.organizationName,
      );
      _onAuthenticated();
    } catch (e) {
      logDebug('🔥 [AuthProvider] Caught error: $e, type: ${e.runtimeType}');
      String errorMessage;
      if (e is DioException && e.response?.statusCode == 401) {
        errorMessage = 'Неверный логин или пароль.';
      } else if (isNetworkError(e)) {
        final offlineErr = await _tryOfflineLogin(username, password);
        if (offlineErr == null) return;
        errorMessage = offlineErr;
      } else {
        errorMessage = ErrorMessageMapper.map(e);
      }

      state = state.copyWith(
        status: AuthStatus.unauthenticated,
        isLoading: false,
        errorMessage: errorMessage,
      );
    }
  }

  Future<void> logout({bool clearOfflineVault = false}) =>
      _changeSession(() => _logout(clearOfflineVault));

  Future<void> _logout(bool clearOfflineVault) async {
    // >>> LAST GASP: Отправляем финальный pong с GPS ДО очистки токенов
    try {
      final realtimeService = ref.read(realtimeServiceProvider);
      if (realtimeService.isConnected) {
        realtimeService.sendLastPong();
        // Даём WebSocket 500мс на фактическую отправку фрейма
        await Future.delayed(const Duration(milliseconds: 500));
      }
    } catch (_) {
      // RealtimeService может быть не инициализирован — не критично
    }

    // Мгновенно замораживаем все фоновые процессы (WS, прогрев БД, тайлы, presence)
    // ДО очистки локальных данных и токенов.
    ref.read(backgroundProcessGateProvider).transitionTo(
      BackgroundProcessMode.transitioning,
      reason: 'logout',
    );
    if (AppPlatform.isMobile) {
      await ref.read(mobilePushServiceProvider).unregister();
    }
    try {
      ref.read(realtimeServiceProvider).disconnect();
    } catch (_) {}
    
    // Both queues remain in the employee's private database on logout.
    if (clearOfflineVault) {
      await ref.read(offlineAuthVaultProvider).removeActiveEntry();
      await ref.read(offlineCacheStoreProvider).clearAll();
    }

    final authService = ref.read(authServiceProvider);
    ref.read(tokenRefreshCoordinatorProvider).invalidateSession();
    await authService.logout();
    // Переводим UI на экран входа ДО инвалидации провайдеров данных, чтобы
    // ещё смонтированные экраны (MapScreen и др.) не отправляли запросы без токена.
    ref.read(backgroundProcessGateProvider).transitionTo(
      BackgroundProcessMode.login,
      reason: 'logout_complete',
    );
    await Future.wait([
      ref.read(permissionStateProvider.notifier).clear(),
      UserCacheService.clear(),
    ]);
    if (ref.mounted) _publishSignedOut();
  }
}
