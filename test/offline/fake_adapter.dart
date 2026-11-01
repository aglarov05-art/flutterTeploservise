import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:dio/dio.dart';

/// Ответ подставного сервера: статус + JSON, либо сетевая ошибка.
class FakeReply {
  final int status;
  final Object? body;
  final bool networkError;

  const FakeReply(this.status, [this.body]) : networkError = false;
  const FakeReply.offline()
      : status = 0,
        body = null,
        networkError = true;
}

/// HttpClientAdapter без сети: отвечает по правилам «метод путь».
///
/// Нужен, чтобы гонять настоящие сервисы и SyncWorker против
/// предсказуемого «сервера» и проверять разбор ответов и ошибок.
class FakeAdapter implements HttpClientAdapter {
  final Map<String, FakeReply Function(RequestOptions)> routes = {};
  final List<String> calls = [];
  final List<RequestOptions> requests = [];

  void on(String method, String path, FakeReply Function(RequestOptions) reply) {
    routes['$method $path'] = reply;
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final key = '${options.method} ${options.uri.path}';
    calls.add(key);
    requests.add(options);
    final handler = routes[key];
    if (handler == null) {
      return ResponseBody.fromString('{"detail":"no route $key"}', 404,
          headers: {Headers.contentTypeHeader: [Headers.jsonContentType]});
    }
    final reply = handler(options);
    if (reply.networkError) {
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.connectionError,
        error: const SocketException('offline'),
      );
    }
    return ResponseBody.fromString(jsonEncode(reply.body), reply.status,
        headers: {Headers.contentTypeHeader: [Headers.jsonContentType]});
  }

  @override
  void close({bool force = false}) {}
}

Dio fakeDio(FakeAdapter adapter) {
  final dio = Dio(BaseOptions(baseUrl: 'https://test.local/api/v1'));
  dio.httpClientAdapter = adapter;
  return dio;
}
