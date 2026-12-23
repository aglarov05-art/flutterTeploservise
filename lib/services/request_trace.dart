import 'package:dio/dio.dart';
import 'package:uuid/uuid.dart';

const requestIdHeader = 'X-Request-ID';
final _allowed = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$');

/// Replays keep the original ID. An idempotency key has a different lifetime.
class RequestTraceInterceptor extends Interceptor {
  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final existing = options.headers[requestIdHeader];
    if (existing is! String || !_allowed.hasMatch(existing)) {
      options.headers[requestIdHeader] = const Uuid().v4();
    }
    handler.next(options);
  }
}

/// Never include server exception details or unvalidated content in the UI.
String? serverErrorWithReference(Object error) {
  if (error is! DioException || error.response?.statusCode != 500) return null;
  final response = error.response!;
  final body = response.data;
  final headers = response.headers[requestIdHeader];
  for (final id in [
    if (headers != null && headers.length == 1) headers.single,
    if (body is Map) body['request_id'],
    error.requestOptions.headers[requestIdHeader],
  ]) {
    if (id is String && _allowed.hasMatch(id)) {
      return 'Временная ошибка сервера. Код для поддержки — $id';
    }
  }
  return 'Временная ошибка сервера. Попробуйте ещё раз';
}
