import 'dart:async';
import 'dart:math';
import 'package:dio/dio.dart';
import '../utils/app_logger.dart';
import '../utils/network_errors.dart';

/// Отключает автоматические повторы для конкретного запроса.
const retrySkipExtraKey = 'skip_retry';
const retryConnectTimeoutKey = 'retry_original_connect';
const retryReceiveTimeoutKey = 'retry_original_receive';

/// Внутренний флаг: пока идут активные повторы, OfflineCacheInterceptor
/// не должен подменять промежуточный сбой старым кэшем.
const offlineSkipFallbackExtraKey = 'skip_offline_fallback';

/// Внутренний флаг: OfflineCacheInterceptor мгновенно отклонил запрос,
/// потому что сервер уже подтверждённо offline — повторять 3 раза не нужно.
const offlineShortCircuitExtraKey = 'offline_short_circuit';

/// Умный Retry-интерцептор (Exponential Backoff + Jitter).
///
/// Правила безопасности:
/// - Повторяет до [maxRetries] раз (0.5s → 1.5s → 3.5s + случайный jitter).
/// - Разрешён для ВСЕХ `GET`/`HEAD` запросов.
/// - Разрешён для `POST`/`PUT`/`PATCH`/`DELETE` ТОЛЬКО при наличии
///   заголовка `Idempotency-Key` (гарантия защиты от двойных платежей).
/// - Повторяет ТОЛЬКО на сетевых ошибках, таймаутах, `408`, `502/503/504`
///   и на `409 Conflict` с заголовком `Retry-After` (при наличии `Idempotency-Key`).
/// - НИКОГДА не повторяет бизнес-ошибки `400/401/403/404/422`.
class RetryInterceptor extends Interceptor {
  final Dio _dio;
  final int maxRetries;
  final List<Duration> baseDelays;
  final int maxJitterMs;
  final Future<void> Function(Duration delay) _delay;
  final Random _random;
  final void Function(int attempt)? onRetrying;
  final void Function()? onRecovered;
  final Future<Response?> Function(RequestOptions)? firstFailureCache;

  RetryInterceptor({
    required Dio dio,
    this.maxRetries = 3,
    this.baseDelays = const [
      Duration(milliseconds: 500),
      Duration(milliseconds: 1500),
      Duration(milliseconds: 3500),
    ],
    this.maxJitterMs = 250,
    Future<void> Function(Duration delay)? delayFn,
    Random? random,
    this.onRetrying,
    this.onRecovered,
    this.firstFailureCache,
  })  : _dio = dio,
        _delay = delayFn ?? Future<void>.delayed,
        _random = random ?? Random();

  /// Есть ли у запроса непустой заголовок `Idempotency-Key`.
  static bool hasIdempotencyKey(RequestOptions options) {
    for (final entry in options.headers.entries) {
      if (entry.key.toLowerCase() == 'idempotency-key') {
        final v = entry.value?.toString().trim() ?? '';
        if (v.isNotEmpty) return true;
      }
    }
    return false;
  }

  /// Можно ли безопасно повторять данный запрос.
  static bool canRetryRequest(RequestOptions options) {
    if (options.extra[retrySkipExtraKey] == true) return false;
    final method = options.method.toUpperCase();
    if (method == 'GET' || method == 'HEAD') return true;
    if (method == 'POST' ||
        method == 'PUT' ||
        method == 'PATCH' ||
        method == 'DELETE') {
      return hasIdempotencyKey(options);
    }
    return false;
  }

  /// Является ли ошибка временной (сетевой сбой / 408 / 502-504 / 409+Retry-After).
  static bool isRetryableError(
    DioException err, {
    required bool hasIdempotencyKey,
  }) {
    if (err.requestOptions.extra[offlineShortCircuitExtraKey] == true) {
      return false;
    }
    if (err.type == DioExceptionType.cancel ||
        err.type == DioExceptionType.badCertificate) {
      return false;
    }

    final status = err.response?.statusCode;
    if (status != null) {
      // Никогда не повторяем бизнес-ошибки и ошибки авторизации.
      if (status == 400 ||
          status == 401 ||
          status == 403 ||
          status == 404 ||
          status == 422) {
        return false;
      }
      if (status == 408 || status == 502 || status == 503 || status == 504) {
        return true;
      }
      // 409 от идемпотентного lock на сервере приходит с Retry-After.
      if (status == 409 && hasIdempotencyKey) {
        final retryAfter = err.response?.headers.value('retry-after');
        return retryAfter != null && retryAfter.trim().isNotEmpty;
      }
      return false;
    }

    return isNetworkError(err);
  }

  Duration _delayForAttempt(int attempt, DioException err) {
    final retryAfterHeader = err.response?.headers.value('retry-after');
    if (retryAfterHeader != null) {
      final seconds = int.tryParse(retryAfterHeader.trim());
      if (seconds != null && seconds > 0) {
        return Duration(seconds: seconds.clamp(1, 5));
      }
    }
    final idx = (attempt - 1).clamp(0, baseDelays.length - 1);
    final jitter = maxJitterMs > 0 ? _random.nextInt(maxJitterMs + 1) : 0;
    return baseDelays[idx] + Duration(milliseconds: jitter);
  }

  /// Снимает служебные флаги ретраев перед передачей финальной ошибки дальше
  /// по цепочке интерцепторов.
  ///
  /// КРИТИЧНО: во время промежуточных попыток ставится `offlineSkipFallbackExtraKey = true`,
  /// чтобы `OfflineCacheInterceptor` и `ReachabilityInterceptor` не срабатывали
  /// на полпути. Когда все попытки исчерпаны, этот флаг ОБЯЗАТЕЛЬНО нужно убрать,
  /// иначе `ReachabilityInterceptor` никогда не зафиксирует `unreachable`, а
  /// `OfflineCacheInterceptor` никогда не отдаст сохранённый кэш!
  DioException _finalizeError(DioException error) {
    final cleanedExtra = Map<String, dynamic>.from(error.requestOptions.extra)
      ..remove(offlineSkipFallbackExtraKey)
      ..remove(retrySkipExtraKey);
    return error.copyWith(
      requestOptions: error.requestOptions.copyWith(extra: cleanedExtra),
    );
  }

  @override
  Future<void> onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    final options = err.requestOptions;
    final hasIdem = hasIdempotencyKey(options);

    if (!canRetryRequest(options) ||
        !isRetryableError(err, hasIdempotencyKey: hasIdem)) {
      return handler.next(err);
    }

    if (options.method == 'GET' && firstFailureCache != null && isNetworkError(err)) {
      final cached = await firstFailureCache!(options);
      if (cached != null) return handler.resolve(cached);
    }

    var lastError = err;

    for (var attempt = 1; attempt <= maxRetries; attempt++) {
      onRetrying?.call(attempt);
      final wait = _delayForAttempt(attempt, lastError);
      logDebug(
        '🔁 [Retry] ${options.method} ${options.path} '
        'attempt $attempt/$maxRetries after ${wait.inMilliseconds}ms',
      );
      await _delay(wait);

      final retryExtra = Map<String, dynamic>.from(options.extra)
        ..[retrySkipExtraKey] = true
        ..[offlineSkipFallbackExtraKey] = true;

      final retryData = options.data is FormData
          ? (options.data as FormData).clone()
          : options.data;

      final retryOptions = options.copyWith(
        data: retryData,
        connectTimeout: options.extra[retryConnectTimeoutKey] as Duration?,
        receiveTimeout: options.extra[retryReceiveTimeoutKey] as Duration?,
        extra: retryExtra,
        headers: Map<String, dynamic>.from(options.headers),
      );

      try {
        final response = await _dio.fetch<dynamic>(retryOptions);
        onRecovered?.call();
        return handler.resolve(response);
      } on DioException catch (retryErr) {
        lastError = retryErr;
        if (!isRetryableError(retryErr, hasIdempotencyKey: hasIdem)) {
          return handler.next(_finalizeError(retryErr));
        }
      } catch (_) {
        return handler.next(_finalizeError(lastError));
      }
    }

    return handler.next(_finalizeError(lastError));
  }
}
