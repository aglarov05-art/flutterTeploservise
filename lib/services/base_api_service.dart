import 'dart:async';
import 'request_trace.dart';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'secure_storage_service.dart';
import 'realtime_event_bus.dart';
import 'device_id_service.dart';
import 'server_manager.dart';
import 'server_reachability_service.dart';
import 'offline_auth_vault_service.dart';
import 'offline_cache_interceptor.dart';
import 'offline_cache_store.dart';
import 'offline_mutation_router.dart';
import 'write_receipt.dart';
import 'permission_service.dart';
import 'tenant_service.dart';
import '../models/permission_key.dart';
import '../database/offline_identity.dart';
import 'retry_interceptor.dart';
import 'realtime_transport.dart';
import '../providers/connectivity_provider.dart';
import '../utils/constants.dart';
import '../utils/app_logger.dart';
import '../utils/network_errors.dart';

final dioProvider = Provider<Dio>((ref) {
  // КРИТИЧНО: Наблюдаем за serverStateProvider, чтобы Dio пересоздавался при смене сервера
  final manager = ref.read(serverManagerProvider);
  final currentBaseUrl = ref.watch(serverStateProvider.select(
    (event) => (event.value ?? manager.state).currentBaseUrl,
  ));

  final dio = Dio(
    BaseOptions(
      baseUrl: currentBaseUrl,
      // Дифференцированные таймауты (Resilient Online-First):
      // тяжёлые выгрузки (Excel/PDF) и загрузка файлов передают увеличенные
      // Options(sendTimeout/receiveTimeout) на уровне конкретного вызова.
      connectTimeout: const Duration(seconds: 12),
      sendTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 30),
    ),
  );

  final storageService = ref.watch(secureStorageServiceProvider);
  final eventBus = ref.watch(realtimeEventBusProvider);
  final deviceIdService = ref.watch(deviceIdServiceProvider);
  // read, а не watch: Dio не должен пересоздаваться при каждой смене
  // доступности сервера — нужен только канал для отчёта.
  final reachability = ref.read(serverReachabilityProvider.notifier);
  final refreshCoordinator = ref.watch(tokenRefreshCoordinatorProvider);

  final cache = OfflineCacheInterceptor(
    () => ref.read(offlineCacheStoreProvider),
    () => !ref.mounted || ref.read(isOfflineProvider),
    isActive: () => ref.mounted,
    revalidate: (request) async {
      if (ref.mounted) await dio.fetch<dynamic>(request);
    },
    isUncertain: () => ref.mounted && ref.read(serverReachabilityProvider) != ServerReachability.reachable,
    canRead: (path) {
      if (!ref.mounted || ref.read(offlineIdentityProvider).user == null) return false;
      if (path.startsWith('/backups/') || (path.startsWith('/organizations') && path != '/organizations/current')) {
        return TenantService.isSuperadmin;
      }
      final rights = ref.read(permissionStateProvider);
      if (!rights.isLoaded) return false;
      final scope = path.split('/').skip(1).firstOrNull;
      if (path == '/payment-documents/export/pdf' || path.startsWith('/payment-documents/reports/') || path == '/payment-documents/collection-analytics' || path == '/benefits/summary') return rights.hasReportAccess;
      if (path.startsWith('/archives/export/')) {
        return rights.hasPermission(PermissionKey.dataExport);
      }
      if (const {
        '/heating-network/temporary-repairs',
        '/heating-network/analytics/emergency-segments',
        '/heating-network/analytics/summary-1tep',
        '/heating-network/analytics/loads',
      }.contains(path)) {
        return rights.hasPermission(PermissionKey.incidentRead) ||
            rights.hasPermission(PermissionKey.heatingNetworkRead);
      }
      if (path == '/chat/unread-counts' ||
          RegExp(r'^/incidents/[^/]+/comments(/|$)').hasMatch(path)) {
        return rights.hasPermission(PermissionKey.incidentRead) &&
            rights.hasPermission(PermissionKey.incidentCommentRead);
      }
      if (path.startsWith('/uploads/photos/')) {
        return switch (path.split('/').elementAtOrNull(3)) {
          'incident' => rights.hasPermission(PermissionKey.incidentRead),
          'saved_location' => rights.hasPermission(PermissionKey.savedLocationRead),
          'boiler_house' => rights.hasPermission(PermissionKey.boilerHouseRead),
          _ => false,
        };
      }
      if (path.startsWith('/gis/')) {
        if (path == '/gis/templates') return rights.hasPermission(PermissionKey.dataExport);
        if (path == '/gis/details/catalog') return rights.hasPermission(PermissionKey.savedLocationRead);
        if (path.startsWith('/gis/executors')) return rights.hasPermission(PermissionKey.incidentRead);
        final house = RegExp(r'^/gis/details/(params|entrances|lifts|house-summary)(/|$)').hasMatch(path);
        return rights.hasPermission(house ? PermissionKey.savedLocationRead : PermissionKey.accountRead);
      }
      if (RegExp(r'^/boiler-houses/\d+/(digital-twin|appeals|maintenance/overview|telemetry/(efficiency|trends|commissioning|data-quality))$').hasMatch(path) ||
          scope == 'telemetry') {
        return rights.hasPermission(PermissionKey.boilerHouseRead) || rights.hasPermission(PermissionKey.equipmentRead);
      }
      final permission = switch (scope) {
        'archives' => PermissionKey.reportRead,
        'accounts' || 'payment-documents' || 'benefits' || 'subsidies' ||
        'activity-monitor' || 'receipts' || 'org-requisites' || 'meter-readings' ||
        'tariffs' || 'extra-services' || 'debt-notices' || 'payment-promises' => PermissionKey.accountRead,
        'meters' => PermissionKey.meterRead,
        'locations' || 'house-documents' || 'house-works' || 'work-plans' ||
        'work-reports' => PermissionKey.savedLocationRead,
        'boiler-houses' => PermissionKey.boilerHouseRead,
        'incidents' => PermissionKey.incidentRead,
        'incident-reports' => PermissionKey.reportRead,
        'residents' => PermissionKey.residentRead,
        'resident-dossiers' => PermissionKey.residentDossierRead,
        'announcements' || 'whatsapp' => PermissionKey.announcementRead,
        'legal-cases' => PermissionKey.legalCaseRead,
        'receipt-reconcile' => PermissionKey.receiptReconcileRead,
        'management-companies' => PermissionKey.managementCompanyRead,
        'equipment' => PermissionKey.equipmentRead,
        'heating-network' => PermissionKey.heatingNetworkRead,
        'users' => PermissionKey.userRead,
        'action-logs' => PermissionKey.actionLogRead,
        _ => null,
      };
      return permission == null || rights.hasPermission(permission);
    },
  );

  // Порядок важен:
  // 1. AuthInterceptor — добавляет токен/device_id и обрабатывает 401 refresh.
  // 2. RetryInterceptor — тихие ретраи (до 3 попыток) для GET и запросов с Idempotency-Key.
  // 3. ReachabilityInterceptor — фиксирует подтверждённый успех/сбой после ретраев.
  // 4. OfflineCacheInterceptor — кэширует GET и отдаёт кэш при confirmed offline / финальном сбое.
  dio.interceptors.add(RequestTraceInterceptor());
  dio.interceptors.add(
    AuthInterceptor(
      storageService,
      eventBus,
      deviceIdService,
      refreshCoordinator: refreshCoordinator,
    ),
  );
  dio.interceptors.add(
    RetryInterceptor(
      dio: dio,
      // НЕ показываем жёлтый баннер «Плохая связь» напрямую из ретрая одного запроса:
      // при сбое keep-alive / смене IP VPN или медленном эндпоинте сам интернет жив.
      // На 2+ попытке тихо запускаем `/health/ping` через `reportFailure()` — баннер
      // появится только если сам `/health/ping` подтвердит реальную проблему связи.
      onRetrying: (attempt) {
        if (attempt >= 2) {
          reachability.reportFailure();
        }
      },
      onRecovered: reachability.reportSuccess,
      firstFailureCache: (options) async {
        reachability.reportFailure();
        return cache.lookup(options);
      },
    ),
  );
  dio.interceptors.add(ReachabilityInterceptor(reachability));
  dio.interceptors.add(OfflineMutationInterceptor.fromRef(ref));
  dio.interceptors.add(WriteReceiptInterceptor.fromRef(ref));
  dio.interceptors.add(cache);

  dio.httpClientAdapter = RealtimeAdapter(
    dio.httpClientAdapter, ref.watch(realtimeTransportProvider),
  );
  return dio;
});

/// Сообщает [ServerReachabilityNotifier] об успехах и сетевых сбоях
/// каждого запроса — так offline-режим включается по факту, а не только
/// по пропаже сетевого интерфейса.
class ReachabilityInterceptor extends Interceptor {
  final ServerReachabilityNotifier _reachability;

  ReachabilityInterceptor(this._reachability);

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    if (response.extra[offlineCacheExtraKey] != true) {
      _reachability.reportSuccess();
    }
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    if (err.requestOptions.extra[offlineSkipFallbackExtraKey] == true ||
        err.requestOptions.extra[offlineShortCircuitExtraKey] == true) {
      handler.next(err);
      return;
    }
    if (isNetworkError(err)) {
      _reachability.reportFailure();
    } else if (err.response != null) {
      // 4xx — сервер ответил, значит доступен.
      _reachability.reportSuccess();
    }
    handler.next(err);
  }
}

/// Итог попытки обновить токен.
enum TokenRefreshResult {
  success,

  /// Сервер подтвердил 401 (refresh-токен истёк/отозван) — сессия закончена.
  rejected,

  /// Сервер не ответил / 5xx / таймаут — сессия жива. Выходить НЕЛЬЗЯ.
  networkError,
}

/// Единый координатор обновления пары JWT-токенов для всего клиента
/// (`AuthInterceptor`, `RealtimeService`, `Auth._checkAuth`).
///
/// Сервер ротирует `refresh_token_jti` при каждом `POST /auth/refresh` и
/// отклоняет повторный запрос со старым `refresh_token` кодом `401`.
/// Сериализация всех refresh-запросов через общий `Completer` и сверка
/// `failedAccessToken` с уже обновлённым токеном в хранилище полностью
/// исключают гонки HTTP ↔ WebSocket и ложные разлогины.
final tokenRefreshCoordinatorProvider = Provider<TokenRefreshCoordinator>((ref) {
  final storageService = ref.watch(secureStorageServiceProvider);
  final offlineVault = ref.watch(offlineAuthVaultProvider);
  final coordinator = TokenRefreshCoordinator(
    storageService,
    onTokensRefreshed: (access, refresh) => offlineVault.updateTokens(
      accessToken: access,
      refreshToken: refresh,
    ),
  );
  ref.onDispose(coordinator.invalidateSession);
  return coordinator;
});

class TokenRefreshCoordinator {
  final SecureStorageService _storageService;
  final Dio? _refreshDio;
  final Future<void> Function(String accessToken, String? refreshToken)?
      _onTokensRefreshed;

  Completer<TokenRefreshResult>? _refreshCompleter;

  // Refreshing a token keeps the same session. Logout, server changes and
  // login change this value even when a user logs back into the same account.
  int _generation = 0;
  bool _active = true;
  Future<void>? _clearing;
  int get generation => _generation;
  bool get active => _active;

  void invalidateSession() {
    _generation++;
    _active = false;
    _refreshCompleter = null;
  }

  Future<void> prepareLogin() async {
    invalidateSession();
    await _clearing;
  }

  void activateSession() {
    _generation++;
    _active = true;
    _refreshCompleter = null;
  }

  /// A simultaneous 401 can clear credentials only once. A new login waits
  /// for both storage operations, including deletion of the refresh token.
  Future<bool> rejectSession(int requestGeneration) async {
    if (!_active || requestGeneration != _generation) return false;
    invalidateSession();
    final rejected = _generation;
    final clearing = _clearing = _storageService.clearAuthData();
    try {
      await clearing;
      return rejected == _generation;
    } finally {
      if (identical(_clearing, clearing)) _clearing = null;
    }
  }

  TokenRefreshCoordinator(
    this._storageService, {
    Dio? refreshDio,
    Future<void> Function(String accessToken, String? refreshToken)?
        onTokensRefreshed,
  })  : _refreshDio = refreshDio,
        _onTokensRefreshed = onTokensRefreshed;

  /// Проверяет, истёк ли JWT `accessToken` (или истечёт в ближайшие [leeway]).
  static bool isAccessTokenExpiringSoon(
    String? token, {
    Duration leeway = const Duration(seconds: 60),
  }) {
    if (token == null || token.isEmpty) return true;
    try {
      final parts = token.split('.');
      if (parts.length != 3) return false;
      var payload = parts[1];
      switch (payload.length % 4) {
        case 2:
          payload += '==';
          break;
        case 3:
          payload += '=';
          break;
      }
      final decoded = utf8.decode(base64Url.decode(payload));
      final json = jsonDecode(decoded);
      if (json is! Map) return false;
      final expRaw = json['exp'];
      final expSeconds = expRaw is num ? expRaw.toInt() : int.tryParse('$expRaw');
      if (expSeconds == null) return false;
      final expiresAt =
          DateTime.fromMillisecondsSinceEpoch(expSeconds * 1000, isUtc: true);
      return DateTime.now().toUtc().add(leeway).isAfter(expiresAt);
    } catch (_) {
      return false;
    }
  }

  Future<TokenRefreshResult> refreshToken({
    required String baseUrl,
    String? failedAccessToken,
  }) async {
    if (!_active) return TokenRefreshResult.networkError;
    if (_refreshCompleter != null) {
      return _refreshCompleter!.future;
    }

    // Захватываем очередь до первого await, включая чтение access_token.
    final completer = Completer<TokenRefreshResult>();
    _refreshCompleter = completer;
    bool isCurrent() => identical(_refreshCompleter, completer);
    var result = TokenRefreshResult.networkError;

    try {
      if (failedAccessToken != null && failedAccessToken.isNotEmpty) {
        final currentAccess = await _storageService.getAccessToken();
        if (!isCurrent()) return result;
        if (currentAccess != null &&
            currentAccess.isNotEmpty &&
            currentAccess != failedAccessToken &&
            !isAccessTokenExpiringSoon(
              currentAccess,
              leeway: const Duration(seconds: 5),
            )) {
          result = TokenRefreshResult.success;
          return result;
        }
      }

      final refreshToken = await _storageService.getRefreshToken();
      if (!isCurrent()) return result;
      if (refreshToken == null || refreshToken.isEmpty) {
        result = TokenRefreshResult.rejected;
        return result;
      }

      logDebug('🔄 [TokenRefresh] Refreshing at: $baseUrl${AppConstants.refresh}');

      final dio = _refreshDio ??
          Dio(BaseOptions(
            baseUrl: baseUrl,
            connectTimeout: const Duration(seconds: 8),
            sendTimeout: const Duration(seconds: 15),
            receiveTimeout: const Duration(seconds: 15),
          ));

      final response = await dio.post(
        AppConstants.refresh,
        data: {'refresh_token': refreshToken},
      );
      if (!isCurrent()) return result;

      if (response.statusCode == 200 && response.data is Map) {
        final data = response.data as Map;
        final newAccessToken = data['access_token'] as String?;
        final newRefreshToken = data['refresh_token'] as String?;

        if (newAccessToken == null || newAccessToken.isEmpty ||
            (newRefreshToken != null && newRefreshToken.isEmpty)) {
          return result;
        }
        await _storageService.saveAccessToken(newAccessToken);
        if (!isCurrent()) return result;
        if (newRefreshToken != null) {
          await _storageService.saveRefreshToken(newRefreshToken);
          if (!isCurrent()) return result;
        }
        try {
          await _onTokensRefreshed?.call(newAccessToken, newRefreshToken);
        } catch (_) {
          // Основная пара уже сохранена. Сбой офлайн-кэша не отменяет ротацию.
          logDebug('⚠️ [TokenRefresh] Offline token cache update failed');
        }

        if (!isCurrent()) return result;
        logDebug('🔄 [TokenRefresh] Token refreshed successfully');
        result = TokenRefreshResult.success;
        return result;
      }

      result = response.statusCode == 401
          ? TokenRefreshResult.rejected
          : TokenRefreshResult.networkError;
      return result;
    } catch (e) {
      if (!isCurrent()) return result;
      logDebug('❌ [TokenRefresh] Token refresh failed: $e');
      final status = e is DioException ? e.response?.statusCode : null;
      // Разлогинивать ТОЛЬКО при подтверждённом ответе сервера 401 Unauthorized.
      // Любая сетевая ошибка, таймаут или 5xx сохраняет сессию!
      result = (status == 401)
          ? TokenRefreshResult.rejected
          : TokenRefreshResult.networkError;
      return result;
    } finally {
      completer.complete(result);
      if (isCurrent()) _refreshCompleter = null;
    }
  }
}

class AuthInterceptor extends Interceptor {
  final SecureStorageService _storageService;
  final RealtimeEventBus _eventBus;
  final DeviceIdService _deviceIdService;
  final Dio? _retryDio;
  final TokenRefreshCoordinator _refreshCoordinator;

  AuthInterceptor(
    this._storageService,
    this._eventBus,
    this._deviceIdService, {
    Dio? refreshDio,
    Dio? retryDio,
    TokenRefreshCoordinator? refreshCoordinator,
    Future<void> Function(String accessToken, String? refreshToken)?
        onTokensRefreshed,
  })  : _retryDio = retryDio,
        _refreshCoordinator = refreshCoordinator ??
            TokenRefreshCoordinator(
              _storageService,
              refreshDio: refreshDio,
              onTokensRefreshed: onTokensRefreshed,
            );

  static const _generationKey = 'auth_session_generation';

  bool _sameSession(RequestOptions options) =>
      options.extra[_generationKey] == _refreshCoordinator.generation;

  DioException _cancelled(RequestOptions options) => DioException.requestCancelled(
    requestOptions: options,
    reason: 'Сессия изменилась',
    stackTrace: StackTrace.current,
  );

  Future<void> _rejectSession(RequestOptions options) async {
    final stamp = options.extra[_generationKey];
    if (stamp is int && await _refreshCoordinator.rejectSession(stamp)) {
      _eventBus.fireAppEvent(AppEvent.logout);
    }
  }

  static bool _isPublicOrAuthPath(String path) =>
      path == AppConstants.login ||
      path == AppConstants.refresh ||
      path.startsWith('/public') ||
      path.startsWith('/health');

  Future<Response<dynamic>> _retryWithToken(
    RequestOptions opts, {
    required String baseUrl,
    required String accessToken,
  }) async {
    final deviceId = await _deviceIdService.getDeviceId();
    if (!_sameSession(opts)) throw _cancelled(opts);
    logDebug(
      '🔄 [AuthInterceptor] Retrying ${opts.method} ${opts.path} with fresh token',
    );
    final retryDio = _retryDio ??
        Dio(BaseOptions(
          baseUrl: baseUrl,
          connectTimeout: opts.connectTimeout,
          sendTimeout: opts.sendTimeout,
          receiveTimeout: opts.receiveTimeout,
        ));

    final queryParams = Map<String, dynamic>.from(opts.queryParameters);
    queryParams['device_id'] = deviceId;

    final retryHeaders = Map<String, dynamic>.from(opts.headers);
    retryHeaders['Authorization'] = 'Bearer $accessToken';
    retryHeaders['X-Device-Id'] = deviceId;

    // Dio 5 FormData одноразовая: при повторной отправке после 401
    // клонируем её, иначе бросается StateError ("already been finalized").
    final retryData =
        opts.data is FormData ? (opts.data as FormData).clone() : opts.data;

    final response = await retryDio.request(
      opts.path,
      data: retryData,
      queryParameters: queryParams,
      cancelToken: opts.cancelToken,
      options: Options(
        method: opts.method,
        responseType: opts.responseType,
        contentType: opts.contentType,
        extra: opts.extra,
        headers: retryHeaders,
      ),
    );
    // Both 401 recovery paths resolve in onError. The separate retry client
    // bypasses the original response interceptors and their receipt cleanup.
    await WriteReceiptInterceptor.confirm(opts);
    return response;
  }

  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    // Preserve the original stamp when RetryInterceptor replays a request.
    options.extra[_generationKey] ??= _refreshCoordinator.generation;
    if (!_sameSession(options) ||
        (!_refreshCoordinator.active && !_isPublicOrAuthPath(options.path) &&
            !options.path.startsWith('/auth/'))) {
      return handler.reject(_cancelled(options));
    }
    final isAuthEndpoint =
        options.path == AppConstants.login || options.path == AppConstants.refresh;
    if (!isAuthEndpoint) {
      var token = await _storageService.getAccessToken();
      if (!_sameSession(options)) return handler.reject(_cancelled(options));
      if ((token == null || token.isEmpty) &&
          !_isPublicOrAuthPath(options.path)) {
        // Если access_token отсутствует, но refresh_token цел — тихо восстанавливаем
        // токен ДО отправки запроса (исключает холостые 401 Not authenticated).
        final refresh = await _storageService.getRefreshToken();
        if (!_sameSession(options)) return handler.reject(_cancelled(options));
        if (refresh != null && refresh.isNotEmpty) {
          final baseUrl = options.baseUrl.isNotEmpty
              ? options.baseUrl
              : AppConstants.baseUrl;
          final res = await _refreshCoordinator.refreshToken(baseUrl: baseUrl);
          if (!_sameSession(options)) return handler.reject(_cancelled(options));
          if (res == TokenRefreshResult.success) {
            token = await _storageService.getAccessToken();
            if (!_sameSession(options)) return handler.reject(_cancelled(options));
          }
        }
      }
      if (token != null && token.isNotEmpty) {
        options.headers['Authorization'] = 'Bearer $token';
      }
    }

    final deviceId = await _deviceIdService.getDeviceId();
    if (!_sameSession(options)) return handler.reject(_cancelled(options));
    options.headers['X-Device-Id'] = deviceId;

    // Many backend endpoints require device_id as a query parameter
    final queryParams = Map<String, dynamic>.from(options.queryParameters);
    queryParams['device_id'] = deviceId;
    options.queryParameters = queryParams;

    return handler.next(options);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    if (!_sameSession(response.requestOptions)) {
      return handler.reject(_cancelled(response.requestOptions));
    }
    handler.next(response);
  }

  @override
  Future<void> onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    final options = err.requestOptions;
    if (!_sameSession(options)) return handler.next(_cancelled(options));
    if (!_refreshCoordinator.active) return handler.next(err);

    // 403 permission_denied — сервер отказал по правам. Перечитываем права.
    if (err.response?.statusCode == 403) {
      final detail = err.response?.data;
      final rawDetail = detail is Map ? detail['detail'] : null;
      if (!_isPublicOrAuthPath(options.path) &&
          (rawDetail == 'user_inactive' || rawDetail == 'organization_inactive')) {
        await _rejectSession(options);
        return handler.next(err);
      }
      final isPermissionDenied =
          (rawDetail is String && rawDetail.startsWith('permission_denied')) ||
              (rawDetail is Map && rawDetail['code'] == 'permission_denied');
      if (isPermissionDenied) {
        logDebug(
          '🔐 [AuthInterceptor] 403 $rawDetail — refreshing permissions',
        );
        _eventBus.fireAppEvent(AppEvent.permissionsStale);
      }
      return handler.next(err);
    }

    if (err.response?.statusCode == 401) {
      final path = err.requestOptions.path;

      // Don't refresh for the refresh endpoint itself (avoid infinite loop)
      if (path == AppConstants.refresh) {
        await _rejectSession(options);
        return handler.next(err);
      }

      // Для /auth/login и публичных эндпоинтов 401 — штатный ответ (неверный пароль и т.п.)
      if (_isPublicOrAuthPath(path)) {
        return handler.next(err);
      }

      final baseUrl = err.requestOptions.baseUrl.isNotEmpty
          ? err.requestOptions.baseUrl
          : AppConstants.baseUrl;
      final sentToken = err.requestOptions.headers['Authorization'];

      if (sentToken == null) {
        // Запрос ушёл без Authorization (например, гонка при входе или потеря
        // access_token на диске). Проверяем, появился ли токен или есть ли refresh_token.
        final currentAccess = await _storageService.getAccessToken();
        if (!_sameSession(options)) return handler.next(_cancelled(options));
        if (currentAccess != null &&
            currentAccess.isNotEmpty &&
            !TokenRefreshCoordinator.isAccessTokenExpiringSoon(
              currentAccess,
              leeway: const Duration(seconds: 5),
            )) {
          try {
            final response = await _retryWithToken(
              err.requestOptions,
              baseUrl: baseUrl,
              accessToken: currentAccess,
            );
            if (!_sameSession(options)) return handler.next(_cancelled(options));
            return handler.resolve(response);
          } catch (retryError) {
            if (!_sameSession(options)) return handler.next(_cancelled(options));
            if (retryError is DioException) {
              return handler.next(retryError);
            }
            return handler.next(err);
          }
        }

        final storedRefresh = await _storageService.getRefreshToken();
        if (!_sameSession(options)) return handler.next(_cancelled(options));
        if (storedRefresh == null || storedRefresh.isEmpty) {
          // Токенов в хранилище нет вообще, а защищённый экран ещё открыт:
          // выводим на экран входа вместо вечного «зомби»-состояния с 401.
          logDebug(
            '🔑 [AuthInterceptor] 401 on $path with no stored tokens — firing logout',
          );
          await _rejectSession(options);
          return handler.next(err);
        }
      }

      final sentBearer = sentToken != null &&
              sentToken.toString().startsWith('Bearer ')
          ? sentToken.toString().substring(7).trim()
          : null;

      // Try silent refresh (единая очередь через TokenRefreshCoordinator)
      final refreshResult = await _refreshCoordinator.refreshToken(
        baseUrl: baseUrl,
        failedAccessToken: sentBearer,
      );
      if (!_sameSession(options)) return handler.next(_cancelled(options));
      if (refreshResult == TokenRefreshResult.success) {
        try {
          final newToken = await _storageService.getAccessToken();
          if (!_sameSession(options)) return handler.next(_cancelled(options));
          if (newToken == null || newToken.isEmpty) {
            await _rejectSession(options);
            return handler.next(err);
          }
          final response = await _retryWithToken(
            err.requestOptions,
            baseUrl: baseUrl,
            accessToken: newToken,
          );
          if (!_sameSession(options)) return handler.next(_cancelled(options));
          return handler.resolve(response);
        } catch (retryError) {
          if (!_sameSession(options)) return handler.next(_cancelled(options));
          if (retryError is DioException) {
            logDebug(
              '❌ [AuthInterceptor] Retry ${retryError.response?.statusCode} on $path',
            );
            return handler.next(retryError);
          }
          return handler.next(err);
        }
      } else if (refreshResult == TokenRefreshResult.networkError) {
        // КРИТИЧНО: пропадание сети / таймаут / 5xx при refresh НЕ разлогинивает!
        // Токены остаются, сессия продолжает работать в офлайн-режиме.
        logDebug('⚠️ [AuthInterceptor] Refresh unreachable — keeping session');
        return handler.next(err);
      } else {
        // Подтверждённый 401 от сервера на refresh — сессия действительно отозвана.
        await _rejectSession(options);
        return handler.next(err);
      }
    }
    return handler.next(err);
  }
}
