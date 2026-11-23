import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'secure_storage_service.dart';
import 'event_service.dart';
import 'device_id_service.dart';
import 'server_manager.dart';
import 'server_reachability_service.dart';
import 'offline_cache_interceptor.dart';
import 'offline_cache_store.dart';
import '../utils/constants.dart';
import '../utils/app_logger.dart';
import '../utils/network_errors.dart';

final dioProvider = Provider<Dio>((ref) {
  // КРИТИЧНО: Наблюдаем за serverStateProvider, чтобы Dio пересоздавался при смене сервера
  final serverState = ref.watch(serverStateProvider).value ?? ref.read(serverManagerProvider).state;
  final currentBaseUrl = serverState.currentBaseUrl;
  
  final dio = Dio(
    BaseOptions(
      baseUrl: currentBaseUrl,
      // OFFLINE: было 60 с. При плохой связи пользователь минуту смотрел
      // на спиннер, прежде чем запрос падал и включалась offline-очередь.
      // Установка соединения на живом сервере занимает доли секунды —
      // 15 с с запасом хватает даже на медленный мобильный интернет.
      // receiveTimeout оставлен большим: тяжёлые выгрузки (Excel, отчёты)
      // законно отвечают долго.
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 60),
    ),
  );

  final storageService = ref.watch(secureStorageServiceProvider);
  final eventService = ref.watch(eventServiceProvider);
  final deviceIdService = ref.watch(deviceIdServiceProvider);
  // read, а не watch: Dio не должен пересоздаваться при каждой смене
  // доступности сервера — нужен только канал для отчёта.
  final reachability = ref.read(serverReachabilityProvider.notifier);

  dio.interceptors.add(ReachabilityInterceptor(reachability));
  dio.interceptors.add(AuthInterceptor(storageService, eventService, deviceIdService));
  // OFFLINE: последним — см. OfflineCacheInterceptor. Хранилище читается
  // при каждом запросе: БД пересоздаётся при смене организации, а Dio — нет.
  dio.interceptors.add(OfflineCacheInterceptor(
    () => ref.read(offlineCacheStoreProvider),
    () => ref.read(serverReachabilityProvider) == ServerReachability.unreachable,
  ));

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
    _reachability.reportSuccess();
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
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

  /// Сервер отказал (refresh-токен истёк/отозван) — сессия закончена.
  rejected,

  /// Сервер не ответил — сессия, возможно, жива. Выходить НЕЛЬЗЯ.
  networkError,
}


class AuthInterceptor extends Interceptor {
  final SecureStorageService _storageService;
  final EventService _eventService;
  final DeviceIdService _deviceIdService;

  /// Mutex: if a refresh is already in progress, other 401 handlers wait for it.
  Completer<_RefreshResult>? _refreshCompleter;

  AuthInterceptor(this._storageService, this._eventService, this._deviceIdService);

  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    final token = await _storageService.getAccessToken();
    if (token != null) {
      options.headers['Authorization'] = 'Bearer $token';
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
    // 403 permission_denied — сервер отказал по правам. Это значит, что
    // локальный снэпшот прав устарел: клиент показал кнопку, которой уже
    // нет. Перечитываем права, чтобы UI пришёл в соответствие с сервером.
    //
    // Нужно потому, что единственным механизмом обновления был WebSocket
    // permission_update: если он не дошёл (сеть, спящий сокет, выход из
    // фона), клиент жил со старыми правами до перелогина.
    if (err.response?.statusCode == 403) {
      final detail = err.response?.data;
      final isPermissionDenied = detail is Map &&
          detail['detail'] is String &&
          (detail['detail'] as String).startsWith('permission_denied');
      if (isPermissionDenied) {
        logDebug('🔐 [AuthInterceptor] 403 ${detail['detail']} — refreshing permissions');
        _eventService.fire(AppEvent.permissionsStale);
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
        _eventService.fire(AppEvent.logout);
        return handler.next(err);
      }

      // Try silent refresh
      final refreshResult = await _tryRefreshToken();
      if (refreshResult == _RefreshResult.success) {
        // Retry the original request with the NEW token
        try {
          final newToken = await _storageService.getAccessToken();
          final deviceId = await _deviceIdService.getDeviceId();
          final opts = err.requestOptions;
          
          // SECURITY: не логируем содержимое токена
          logDebug('🔄 [AuthInterceptor] Retrying ${opts.method} ${opts.path} with new token');

          final retryBaseUrl = opts.baseUrl.isNotEmpty
              ? opts.baseUrl
              : AppConstants.baseUrl;
          final retryDio = Dio(BaseOptions(
            baseUrl: retryBaseUrl,
            connectTimeout: opts.connectTimeout,
            receiveTimeout: opts.receiveTimeout,
          ));
          
          // Собираем query parameters
          final queryParams = Map<String, dynamic>.from(opts.queryParameters);
          queryParams['device_id'] = deviceId;

          final response = await retryDio.request(
            opts.path,
            data: opts.data,
            queryParameters: queryParams,
            options: Options(
              method: opts.method,
              responseType: opts.responseType,
              extra: opts.extra,
              headers: {
                'Authorization': 'Bearer $newToken',
                'X-Device-Id': deviceId,
                'Content-Type': opts.contentType,
              },
            ),
          );
          return handler.resolve(response);
        } catch (retryError) {
          // Retry also failed — log detail for debugging
          if (retryError is DioException) {
            final path = err.requestOptions.path;
            final detail = retryError.response?.data;
            logDebug('❌ [AuthInterceptor] Retry STILL ${retryError.response?.statusCode} on $path — server says: $detail');
            return handler.next(retryError);
          }
          return handler.next(err);
        }
      } else if (refreshResult == _RefreshResult.networkError) {
        // OFFLINE: сервер не ответил на refresh — это НЕ истёкшая сессия.
        // Раньше любой сбой refresh стирал токены и выкидывал на логин:
        // пропал Wi-Fi в момент обновления токена → пользователь без сети
        // терял сессию и не мог войти обратно, пока сеть не вернётся.
        // Токены оставляем — refresh повторится при следующем запросе.
        logDebug('⚠️ [AuthInterceptor] Refresh unreachable — keeping session');
        return handler.next(err);
      } else {
        // Refresh failed — session is truly expired, log out
        await _storageService.clearAuthData();
        _eventService.fire(AppEvent.logout);
        return handler.next(err);
      }
    }
    return handler.next(err);
  }

  /// Attempts to refresh the access token using the stored refresh token.
  /// Различает отказ сервера и недоступность сервера — см. [_RefreshResult].
  /// Uses a Completer mutex so concurrent 401s trigger only one refresh call.
  Future<_RefreshResult> _tryRefreshToken() async {
    // If another request is already refreshing, wait for it
    if (_refreshCompleter != null) {
      return _refreshCompleter!.future;
    }

    final completer = Completer<_RefreshResult>();
    _refreshCompleter = completer;
    var result = _RefreshResult.rejected;

    try {
      final refreshToken = await _storageService.getRefreshToken();
      if (refreshToken == null || refreshToken.isEmpty) {
        result = _RefreshResult.rejected;
        return result;
      }

      final refreshUrl = AppConstants.baseUrl;
      logDebug('🔄 [AuthInterceptor] Refreshing at: $refreshUrl${AppConstants.refresh}');
      
      final dio = Dio(BaseOptions(
        baseUrl: refreshUrl,
        connectTimeout: const Duration(seconds: 15),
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
          // SECURITY: payload токена больше не логируется — содержит
          // session id и claims, по которым можно восстановить сессию.
        }
        if (newRefreshToken != null) {
          await _storageService.saveRefreshToken(newRefreshToken);
        }

        logDebug('🔄 [AuthInterceptor] Token refreshed successfully');
        result = _RefreshResult.success;
        return result;
      }

      result = _RefreshResult.rejected;
      return result;
    } catch (e) {
      logDebug('❌ [AuthInterceptor] Token refresh failed: $e');
      // 5xx при refresh — сбой сервера, а не отзыв сессии.
      final status = e is DioException ? e.response?.statusCode : null;
      result = (isNetworkError(e) || (status != null && status >= 500))
          ? _RefreshResult.networkError
          : _RefreshResult.rejected;
      return result;
    } finally {
      completer.complete(result);
      _refreshCompleter = null;
    }
  }
}
