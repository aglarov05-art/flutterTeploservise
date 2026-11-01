import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/utils/network_errors.dart';
import 'package:teploservice_flutter/utils/offline_write.dart';

DioException _dio(DioExceptionType type, {int? status, Object? error}) {
  final options = RequestOptions(path: '/x');
  return DioException(
    requestOptions: options,
    type: type,
    error: error,
    response: status == null ? null : Response(requestOptions: options, statusCode: status),
  );
}

void main() {
  group('isNetworkError — сервер не ответил', () {
    test('нет соединения и таймауты', () {
      expect(isNetworkError(_dio(DioExceptionType.connectionError)), isTrue);
      expect(isNetworkError(_dio(DioExceptionType.connectionTimeout)), isTrue);
      expect(isNetworkError(_dio(DioExceptionType.receiveTimeout)), isTrue);
      expect(isNetworkError(const SocketException('x')), isTrue);
    });

    test('502/503/504 от прокси — тоже недоступность', () {
      for (final s in [502, 503, 504]) {
        expect(isNetworkError(_dio(DioExceptionType.badResponse, status: s)), isTrue, reason: '$s');
      }
    });

    test('отказ сервера — НЕ сетевая ошибка (иначе 401 маскировался бы кэшем)', () {
      for (final s in [400, 401, 403, 404, 409, 422, 500]) {
        expect(isNetworkError(_dio(DioExceptionType.badResponse, status: s)), isFalse, reason: '$s');
      }
    });
  });

  group('wasNotDelivered — можно ли молча уйти в очередь', () {
    test('соединение не установлено — запрос точно не выполнен', () {
      expect(wasNotDelivered(_dio(DioExceptionType.connectionError)), isTrue);
      expect(wasNotDelivered(_dio(DioExceptionType.connectionTimeout)), isTrue);
      expect(wasNotDelivered(_dio(DioExceptionType.unknown, error: const SocketException('x'))), isTrue);
    });

    test('ответ не дошёл — сервер мог выполнить, повтор дал бы дубль', () {
      expect(wasNotDelivered(_dio(DioExceptionType.receiveTimeout)), isFalse);
      expect(wasNotDelivered(_dio(DioExceptionType.badResponse, status: 504)), isFalse);
    });
  });

  test('isPermanentError: 4xx окончательны, 500 и 401 — нет', () {
    for (final s in [400, 403, 404, 409, 410, 422]) {
      expect(isPermanentError(_dio(DioExceptionType.badResponse, status: s)), isTrue, reason: '$s');
    }
    expect(isPermanentError(_dio(DioExceptionType.badResponse, status: 500)), isFalse);
    expect(isPermanentError(_dio(DioExceptionType.badResponse, status: 401)), isFalse);
  });

  group('offlineAwareWrite', () {
    test('без сети и с правом — сразу в очередь, без запроса', () async {
      var online = 0, offline = 0;
      final r = await offlineAwareWrite(
        isOffline: true,
        canEditOffline: true,
        online: () async => online++,
        offline: () async => offline++,
      );
      expect(r, WriteOutcome.queued);
      expect((online, offline), (0, 1));
    });

    test('без сети и без права — отказ', () async {
      expect(
        () => offlineAwareWrite(
          isOffline: true,
          canEditOffline: false,
          online: () async {},
          offline: () async {},
        ),
        throwsA(isA<OfflineWriteNotPermitted>()),
      );
    });

    test('связь пропала при отправке — уходит в очередь', () async {
      var offline = 0;
      final r = await offlineAwareWrite(
        isOffline: false,
        canEditOffline: true,
        online: () async => throw _dio(DioExceptionType.connectionError),
        offline: () async => offline++,
      );
      expect(r, WriteOutcome.queued);
      expect(offline, 1);
    });

    test('отказ сервера в очередь не прячется', () async {
      expect(
        () => offlineAwareWrite(
          isOffline: false,
          canEditOffline: true,
          online: () async => throw _dio(DioExceptionType.badResponse, status: 422),
          offline: () async => fail('не должно вызываться'),
        ),
        throwsA(isA<DioException>()),
      );
    });

    test('без права работать без сети обрыв связи — обычная ошибка', () async {
      expect(
        () => offlineAwareWrite(
          isOffline: false,
          canEditOffline: false,
          online: () async => throw _dio(DioExceptionType.connectionError),
          offline: () async => fail('не должно вызываться'),
        ),
        throwsA(isA<DioException>()),
      );
    });
  });
}
