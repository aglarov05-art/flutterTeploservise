import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/services/request_trace.dart';
import 'package:teploservice_flutter/utils/image_cache_budget.dart';
import 'package:teploservice_flutter/utils/error_message_mapper.dart';
import 'package:teploservice_flutter/utils/network_errors.dart';

void main() {
  test('web and mobile image budgets bound both bytes and entry count', () {
    final cache = ImageCache();
    configureImageCache(cache, web: false, platform: TargetPlatform.macOS);
    final desktop = cache.maximumSizeBytes;
    configureImageCache(cache, web: false, platform: TargetPlatform.android);
    expect(cache.maximumSizeBytes, lessThan(desktop));
    configureImageCache(cache, web: true, platform: TargetPlatform.windows);
    expect(cache.maximumSizeBytes, lessThanOrEqualTo(64 << 20));
    final entries = cache.maximumSize;
    for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
      configureImageCache(cache, web: true, platform: platform);
      expect(cache.maximumSizeBytes, lessThanOrEqualTo(32 << 20));
      expect(cache.maximumSize, lessThan(entries));
    }
  });

  test('request IDs survive retries and differ across new requests', () async {
    final dio = Dio()..interceptors.add(RequestTraceInterceptor());
    addTearDown(dio.close);
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          handler.resolve(Response(requestOptions: options, statusCode: 200));
        },
      ),
    );
    final first = (await dio.get('/')).requestOptions;
    final id = first.headers[requestIdHeader];
    expect(id, isA<String>());
    expect(
      (await dio.fetch(first)).requestOptions.headers[requestIdHeader],
      id,
    );
    expect(
      (await dio.get('/')).requestOptions.headers[requestIdHeader],
      isNot(id),
    );
  });

  testWidgets(
    '500 shows a validated support reference without server internals',
    (tester) async {
      final req = RequestOptions(path: '/');
      final response = Response(
        requestOptions: req,
        statusCode: 500,
        data: {'detail': 'private SQL', 'request_id': 'body-123'},
      );
      final error = DioException.badResponse(
        statusCode: 500,
        requestOptions: req,
        response: response,
      );
      expect(serverErrorWithReference(error), contains('body-123'));
      response.headers.set('x-request-id', 'server-456');
      final text = ErrorMessageMapper.map(error);
      expect(humanizeError(error), text);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Text(text))));
      expect(find.textContaining('server-456'), findsOneWidget);
      expect(find.textContaining('private'), findsNothing);
      response.headers.set('x-request-id', 'bad input');
      response.data = {'request_id': 'also invalid'};
      expect(serverErrorWithReference(error), isNot(contains('invalid')));
      response.statusCode = 409;
      expect(serverErrorWithReference(error), isNull);
    },
  );
}
