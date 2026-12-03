import 'dart:async';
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
import 'retry_interceptor.dart';
import '../providers/connectivity_provider.dart';
import '../utils/constants.dart';
import '../utils/app_logger.dart';
import '../utils/network_errors.dart';

final dioProvider = Provider<Dio>((ref) {
  // КРИТИЧНО: Наблюдаем за serverStateProvider, чтобы Dio пересоздавался при смене сервера
  final serverState =
      ref.watch(serverStateProvider).value ?? ref.read(serverManagerProvider).state;
  final currentBaseUrl = serverState.currentBaseUrl;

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

  // Порядок важен:
  // 1. AuthInterceptor — добавляет токен/device_id и обрабатывает 401 refresh.
  // 2. RetryInterceptor — тихие ретраи (до 3 попыток) для GET и запросов с Idempotency-Key.
  // 3. ReachabilityInterceptor — фиксирует подтверждённый успех/сбой после ретраев.
  // 4. OfflineCacheInterceptor — кэширует GET и отдаёт кэш при confirmed offline / финальном сбое.
  final offlineVault = ref.read(offlineAuthVaultProvider);
  dio.interceptors.add(
    AuthInterceptor(
      storageService,
      eventBus,
      deviceIdService,
      onTokensRefreshed: (access, refresh) => offlineVault.updateTokens(
        accessToken: access,
        refreshToken: refresh,
      ),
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
    ),
  );
  dio.interceptors.add(ReachabilityInterceptor(reachability));
  dio.interceptors.add(
    OfflineCacheInterceptor(
      () => ref.read(offlineCacheStoreProvider),
      () => ref.read(isOfflineProvider),
    ),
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
enum _RefreshResult {
  success,

  /// Сервер подтвердил 401 (refresh-токен истёк/отозван) — сессия закончена.
  rejected,

  /// Сервер не ответил / 5xx / таймаут — сессия жива. Выходить НЕЛЬЗЯ.
  networkError,
}

class AuthInterceptor extends Interceptor {
  final SecureStorageService _storageService;
  final RealtimeEventBus _eventBus;
  final DeviceIdService _deviceIdService;
  final Dio? _refreshDio;
  final Dio? _retryDio;
  final Future<void> Function(String accessToken, String? refreshToken)?
      _onTokensRefreshed;

  /// Mutex: if a refresh is already in progress, other 401 handlers wait for it.
  Completer<_RefreshResult>? _refreshCompleter;

  AuthInterceptor(
    this._storageService,
    this._eventBus,
    this._deviceIdService, {
    Dio? refreshDio,
    Dio? retryDio,
    Future<void> Function(String accessToken, String? refreshToken)?
        onTokensRefreshed,
  })  : _refreshDio = refreshDio,
        _retryDio = retryDio,
        _onTokensRefreshed = onTokensRefreshed;

  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    final isAuthEndpoint =
        options.path == AppConstants.login || options.path == AppConstants.refresh;
    if (!isAuthEndpoint) {
      final token = await _storageService.getAccessToken();
      if (token != null) {
        options.headers['Authorization'] = 'Bearer $token';
      }
    }

    final deviceId = await _deviceIdService.getDeviceId();
    options.headers['X-Device-Id'] = deviceId;

    // Many backend endpoints require device_id as a query parameter
    final queryParams = Map<String, dynamic>.from(options.queryParameters);
    queryParams['device_id'] = deviceId;
    options.queryParameters = queryParams;

    return handler.next(options);
  }

  @override
  Future<void> onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    // 403 permission_denied — сервер отказал по правам. Перечитываем права.
    if (err.response?.statusCode == 403) {
      final detail = err.response?.data;
      final isPermissionDenied = detail is Map &&
          detail['detail'] is String &&
          (detail['detail'] as String).startsWith('permission_denied');
      if (isPermissionDenied) {
        logDebug(
          '🔐 [AuthInterceptor] 403 ${detail['detail']} — refreshing permissions',
        );
        _eventBus.fireAppEvent(AppEvent.permissionsStale);
      }
      return handler.next(err);
    }

    if (err.response?.statusCode == 401) {
      // Don't try to refresh if we didn't send a token (unauthenticated request)
      final sentToken = err.requestOptions.headers['Authorization'];
      if (sentToken == null) {
        return handler.next(err);
      }

      // Don't refresh for the refresh endpoint itself (avoid infinite loop)
      if (err.requestOptions.path == AppConstants.refresh) {
        await _storageService.clearAuthData();
        _eventBus.fireAppEvent(AppEvent.logout);
        return handler.next(err);
      }

      // Try silent refresh (единая очередь через Completer)
      final baseUrl = err.requestOptions.baseUrl.isNotEmpty
          ? err.requestOptions.baseUrl
          : AppConstants.baseUrl;
      final refreshResult = await _tryRefreshToken(baseUrl);
      if (refreshResult == _RefreshResult.success) {
        // Retry the original request with the NEW token, сохраняя ВСЕ заголовки
        // (включая Idempotency-Key и If-Unmodified-Since!).
        try {
          final newToken = await _storageService.getAccessToken();
          final deviceId = await _deviceIdService.getDeviceId();
          final opts = err.requestOptions;

          logDebug(
            '🔄 [AuthInterceptor] Retrying ${opts.method} ${opts.path} with new token',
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
          retryHeaders['Authorization'] = 'Bearer $newToken';
          retryHeaders['X-Device-Id'] = deviceId;

          final response = await retryDio.request(
            opts.path,
            data: opts.data,
            queryParameters: queryParams,
            options: Options(
              method: opts.method,
              responseType: opts.responseType,
              contentType: opts.contentType,
              extra: opts.extra,
              headers: retryHeaders,
            ),
          );
          return handler.resolve(response);
        } catch (retryError) {
          if (retryError is DioException) {
            final path = err.requestOptions.path;
            final detail = retryError.response?.data;
            logDebug(
              '❌ [AuthInterceptor] Retry STILL ${retryError.response?.statusCode} on $path — server says: $detail',
            );
            return handler.next(retryError);
          }
          return handler.next(err);
        }
      } else if (refreshResult == _RefreshResult.networkError) {
        // КРИТИЧНО: пропадание сети / таймаут / 5xx при refresh НЕ разлогинивает!
        // Токены остаются, сессия продолжает работать в офлайн-режиме.
        logDebug('⚠️ [AuthInterceptor] Refresh unreachable — keeping session');
        return handler.next(err);
      } else {
        // Подтверждённый 401 от сервера на refresh — сессия действительно отозвана.
        await _storageService.clearAuthData();
        _eventBus.fireAppEvent(AppEvent.logout);
        return handler.next(err);
      }
    }
    return handler.next(err);
  }

  /// Attempts to refresh the access token using the stored refresh token.
  /// Uses a Completer mutex so concurrent 401s trigger only one refresh call.
  Future<_RefreshResult> _tryRefreshToken(String baseUrl) async {
    if (_refreshCompleter != null) {
      return _refreshCompleter!.future;
    }

    final completer = Completer<_RefreshResult>();
    _refreshCompleter = completer;
    var result = _RefreshResult.networkError;

    try {
      final refreshToken = await _storageService.getRefreshToken();
      if (refreshToken == null || refreshToken.isEmpty) {
        result = _RefreshResult.rejected;
        return result;
      }

      logDebug('🔄 [AuthInterceptor] Refreshing at: $baseUrl${AppConstants.refresh}');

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

      if (response.statusCode == 200 && response.data != null) {
        final newAccessToken = response.data['access_token'] as String?;
        final newRefreshToken = response.data['refresh_token'] as String?;

        if (newAccessToken != null) {
          await _storageService.saveAccessToken(newAccessToken);
        }
        if (newRefreshToken != null) {
          await _storageService.saveRefreshToken(newRefreshToken);
        }
        if (newAccessToken != null && _onTokensRefreshed != null) {
          unawaited(_onTokensRefreshed(newAccessToken, newRefreshToken));
        }

        logDebug('🔄 [AuthInterceptor] Token refreshed successfully');
        result = _RefreshResult.success;
        return result;
      }

      result = response.statusCode == 401
          ? _RefreshResult.rejected
          : _RefreshResult.networkError;
      return result;
    } catch (e) {
      logDebug('❌ [AuthInterceptor] Token refresh failed: $e');
      final status = e is DioException ? e.response?.statusCode : null;
      // Разлогинивать ТОЛЬКО при подтверждённом ответе сервера 401 Unauthorized.
      // Любая сетевая ошибка, таймаут или 5xx сохраняет сессию!
      result = (status == 401)
          ? _RefreshResult.rejected
          : _RefreshResult.networkError;
      return result;
    } finally {
      completer.complete(result);
      _refreshCompleter = null;
    }
  }
}
