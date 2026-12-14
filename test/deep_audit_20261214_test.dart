import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/services/snapshot_pagination.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/utils/api_json.dart';

import 'offline/fake_adapter.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await TenantService.setOrganization(7);
    addTearDown(TenantService.clear);
  });

  for (final path in [
    '/locations/',
    '/boiler-houses/',
    '/incidents/',
    '/management-companies/',
  ]) {
    test('Повторный вход в ту же организацию между страницами $path', () async {
      final adapter = FakeAdapter();
      final dio = fakeDio(adapter);
      addTearDown(() => dio.close(force: true));
      final company = path == '/management-companies/';
      var switched = false;
      dio.interceptors.add(
        InterceptorsWrapper(
          onResponse: (response, next) async {
            if (response.requestOptions.queryParameters['after_id'] == 500) {
              await TenantService.clear();
              await TenantService.setOrganization(7);
              switched = true;
            }
            next.next(response);
          },
        ),
      );
      adapter.on('GET', '/api/v1$path', (request) {
        final last = request.queryParameters['after_id'] as int;
        return FakeReply(
          200,
          List.generate(last == 0 ? 500 : 1, (i) {
            final id = last + i + 1;
            return {
              'id': company ? 'company-$id' : id,
              if (company) 'cursor_id': id,
              'amount': id.isEven ? '1 234,56' : 1234.56,
            };
          }),
        );
      });
      final amounts = <double>[];
      final result = company
          ? readDirectoryRows(dio, path)
          : readServerSnapshot(
              dio,
              path,
              checkCurrent: () {},
              decode: (row) {
                amounts.add(asDoubleOrNull(row['amount'])!);
                return row;
              },
            );
      await expectLater(result, throwsStateError);
      expect(switched, isTrue);
      expect(adapter.requests, hasLength(2));
      if (!company) {
        expect(amounts, hasLength(500));
        expect(amounts, everyElement(1234.56));
      }
    });
  }
}
