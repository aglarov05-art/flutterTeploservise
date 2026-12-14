import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/address_matcher_models.dart';
import 'package:teploservice_flutter/services/address_matcher_service.dart';

import 'offline/fake_adapter.dart';

void main() {
  const stamp = '2026-12-14T03:04:05.001234+00:00';
  const rowPath = '/api/v1/address-matcher/sessions/sample/rows/7';
  const rulePath = '/api/v1/address-matcher/rules/abbreviations';
  late FakeAdapter adapter;
  late AddressMatcherService service;

  setUp(() {
    adapter = FakeAdapter();
    final dio = fakeDio(adapter);
    addTearDown(() => dio.close(force: true));
    service = AddressMatcherService(dio);
  });

  test('При конфликте правка строки не повторяется без версии', () async {
    final row = MatcherRowItem.fromJson({'row_index': 7, 'updated_at': stamp});
    adapter.on(
      'PATCH',
      rowPath,
      (request) => FakeReply(409, {'code': 'conflict'}),
    );
    await expectLater(
      service.patchRow(
        sessionId: 'sample',
        rowIndex: row.rowIndex,
        ifUnmodifiedSince: row.updatedAt,
        action: 'SKIPPED',
      ),
      throwsA(
        isA<DioException>().having(
          (e) => e.response?.statusCode,
          'status',
          409,
        ),
      ),
    );
    expect(adapter.requests.single.headers['If-Unmodified-Since'], stamp);
  });

  test(
    'Словарь передаёт точную метку только для существующей версии',
    () async {
      final rule = CustomAbbreviation.fromJson({
        'abbr': 'пер',
        'expansion': 'переулок',
        'updated_at': stamp,
      });
      adapter.on('PUT', rulePath, (_) => FakeReply(200, {}));
      await service.upsertAbbreviation(
        rule.abbr,
        'переезд',
        ifUnmodifiedSince: rule.updatedAt,
      );
      await service.upsertAbbreviation('пр', 'проезд');
      expect(adapter.requests.first.headers['If-Unmodified-Since'], stamp);
      expect(
        adapter.requests.last.headers,
        isNot(contains('If-Unmodified-Since')),
      );
    },
  );

  test('Клиент работает с данными старого сервера без метки', () async {
    final row = MatcherRowItem.fromJson({'row_index': 7});
    adapter.on('PATCH', rowPath, (_) => FakeReply(200, {}));
    await service.patchRow(
      sessionId: 'sample',
      rowIndex: row.rowIndex,
      ifUnmodifiedSince: row.updatedAt,
      action: 'SKIPPED',
    );
    expect(
      adapter.requests.single.headers,
      isNot(contains('If-Unmodified-Since')),
    );
  });
}
