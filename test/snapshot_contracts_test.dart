import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/account_dossier_360_models.dart';
import 'package:teploservice_flutter/models/cashier_detail_models.dart'
    show CashierServiceRow;
import 'package:teploservice_flutter/models/gis_details_models.dart';
import 'package:teploservice_flutter/models/legal_case_models.dart';
import 'package:teploservice_flutter/models/receipt_reconcile_models.dart';
import 'package:teploservice_flutter/models/resident_dossier_models.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/boiler_house_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/incident_service.dart';
import 'package:teploservice_flutter/services/location_service.dart';
import 'package:teploservice_flutter/services/management_company_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/announcement_service.dart';
import 'package:teploservice_flutter/services/meter_service.dart';
import 'package:teploservice_flutter/services/snapshot_pagination.dart';
import 'package:teploservice_flutter/services/whatsapp_broadcast_service.dart';
import 'package:teploservice_flutter/utils/api_json.dart';

class _Device extends Fake implements DeviceIdService {}

Map<String, dynamic> _row(int id) => {
  'id': id,
  'name': 'Дом $id',
  'address': 'Котельная $id',
  'title': 'Инцидент $id',
  'latitude': 42.9,
  'longitude': 47.5,
  'created_at': '2026-01-01T00:00:00Z',
};

Map<String, dynamic> _company(int id, {bool legacy = false}) => {
  'id': 'company-$id',
  'name': 'УК $id',
  if (!legacy) 'cursor_id': id * 3,
  'created_at': '2026-01-01T00:00:00Z',
};

void main() {
  test('Числа Decimal и локализованные суммы из шести наборов моделей', () {
    final json = <String, dynamic>{
      'id': '8.00',
      'account_id': '21',
      'charged': '123.45',
      'paid': 42,
      'area': '47.50',
      'claimed_principal': '1 234,50',
      'paid_amount': '1\u00a0234,50',
    };
    expect(GisRoom.fromJson(json).accountId, 21);
    expect(GisRoom.fromJson(json).area, 47.5);
    expect(Account360MonthRow.fromJson(json).charged, 123.45);
    expect(Account360MonthRow.fromJson(json).paid, 42);
    expect(DossierAccountBrief.fromJson(json).id, 8);
    expect(ReceiptServiceLine.fromJson(json).paidAmount, 1234.5);
    expect(LegalCaseSummary.fromJson(json).claimedPrincipal, 1234.5);
    expect(CashierServiceRow.fromJson(json).charged, 123.45);
  });

  test(
    'Мусор и бесконечности не превращаются в суммы, дробные ID не округляются',
    () {
      for (final value in [
        null,
        false,
        'NaN',
        'Infinity',
        double.infinity,
        double.nan,
        'x',
      ]) {
        expect(asDoubleOrNull(value), isNull);
        expect(asIntOrNull(value), isNull);
      }
      expect(asIntOrNull('123.45'), isNull);
      expect(asIntOrNull(3.1), isNull);
      expect(
        () => GisRoom.fromJson({'account_id': '1.5'}),
        throwsFormatException,
      );
    },
  );

  group('Сквозная пагинация', () {
    late AppDatabase db;
    late SyncRepository repo;
    late OfflineCacheStore store;
    late Dio dio;
    late List<Map<String, dynamic>> calls;
    late List<dynamic> Function(RequestOptions) reply;
    late bool fromCache;

    setUp(() {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      repo = SyncRepository(db);
      store = OfflineCacheStore(db);
      calls = [];
      fromCache = false;
      dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (request, handler) {
              calls.add(request.queryParameters);
              final page = reply(request);
              handler.resolve(
                Response<dynamic>(
                  requestOptions: request,
                  data: page,
                  extra: {offlineCacheExtraKey: fromCache},
                ),
              );
            },
          ),
        );
    });
    tearDown(() async {
      dio.close();
      await db.close();
    });

    for (final path in ['locations', 'incidents', 'boiler-houses']) {
      test(
        '$path использует последний id при пропусках и удалении на первом листе',
        () async {
          final limit = path == 'incidents' ? 1000 : 500;
          final server = List.generate(
            limit + 1,
            (index) => _row((index + 1) * 2),
          );
          reply = (request) {
            if (calls.length == 2) server.removeAt(0);
            final after = request.queryParameters['after_id'] as int;
            return server
                .where((row) => row['id'] > after)
                .take(limit)
                .toList();
          };
          final rows = switch (path) {
            'locations' => (await LocationService(
              dio,
              repo,
            ).getAllSavedLocations()).map((e) => e.id),
            'incidents' => (await IncidentService(
              dio,
              repo,
              _Device(),
            ).getAllIncidents()).map((e) => e.id),
            _ => (await BoilerHouseService(
              dio,
              repo,
            ).getAllBoilerHouses()).map((e) => e.id),
          };
          expect(rows.length, limit + 1);
          expect(rows.last, (limit + 1) * 2);
          expect(calls.map((query) => query['after_id']), [0, limit * 2]);
          expect(calls.map((query) => query['skip']), [0, limit]);
          if (path == 'locations') expect(calls.last['off_balance'], 'all');
        },
      );
    }

    for (final offline in [true, false]) {
      test(
        'Устаревшая/повторная страница не вызывает reconcile, offline=$offline',
        () async {
          final service = LocationService(dio, repo);
          reply = (_) => [_row(5555)];
          await service.getAllSavedLocations();
          reply = (_) {
            if (calls.length == 2) {
              return List.generate(500, (i) => _row(i + 1));
            }
            fromCache = offline;
            return [_row(1)];
          };
          await expectLater(
            service.getAllSavedLocations(forceRefresh: true),
            offline ? throwsStateError : throwsFormatException,
          );
          expect((await repo.watchAllLocations().first).single.id, 5555);
        },
      );
    }

    for (final source in ['broadcast', 'announcement', 'meter', 'boiler']) {
      test(
        'Справочник для выбора: $source, 1001 строка и активный дом без котельной',
        () async {
          final houses = List.generate(1001, (i) => _row(2 * i + 2));
          reply = (request) {
            final q = request.queryParameters;
            final after = q['after_id'] as int;
            return houses
                .where((row) => row['id'] > after)
                .take(q['limit'] as int)
                .toList();
          };
          final rows = await switch (source) {
            'broadcast' => WhatsappBroadcastService(dio).fetchLocations(),
            'announcement' => AnnouncementService(dio).fetchLocations(),
            'meter' => MeterService(dio).listLocations(),
            _ => WhatsappBroadcastService(dio).fetchBoilerHouses(),
          };
          expect(calls.map((q) => q['after_id']), [0, 1000, 2000]);
          expect(calls.map((q) => q['skip']), [0, 500, 1000]);
          expect(rows.last['id'], 2002);
          expect(rows, hasLength(1001));
          for (final q in calls) {
            expect(q['limit'], 500);
            expect(q.containsKey('assigned_only'), isFalse);
            expect(q['off_balance'], source == 'boiler' ? null : 'exclude');
          }
        },
      );
    }

    for (final cached in [false, true]) {
      test(
        'Массовое начисление выбирает только активные дома с котельной на каждой странице, offline=$cached',
        () async {
          fromCache = cached;
          final houses = List.generate(501, (i) => _row(i + 1));
          reply = (request) => houses
              .skip(request.queryParameters['skip'] as int)
              .take(500)
              .toList();
          final rows = await readDirectoryRows(dio, '/locations/', assignedOnly: true);
          expect(rows, hasLength(501));
          expect(calls, hasLength(2));
          for (final query in calls) {
            expect(query['off_balance'], 'exclude');
            expect(query['assigned_only'], true);
          }
        },
      );
    }

    test(
      'В офлайн-справочнике сортировка по имени не обязана совпадать с id',
      () async {
        fromCache = true;
        final houses = List.generate(501, (i) => _row(501 - i));
        reply = (request) => houses
            .skip(request.queryParameters['skip'] as int)
            .take(500)
            .toList();
        final rows = await readDirectoryRows(dio, '/locations/');
        expect(rows, hasLength(501));
        expect(rows.last['id'], 1);
        expect(calls.last.containsKey('after_id'), isFalse);
      },
    );

    test(
      'При смене источника исключена склейка офлайн и серверных страниц',
      () async {
        reply = (request) {
          fromCache = calls.length > 1;
          return fromCache
              ? [_row(1001)]
              : List.generate(500, (i) => _row(i + 1));
        };
        await expectLater(
          readDirectoryRows(dio, '/locations/'),
          throwsStateError,
        );
      },
    );

    test(
      'Закрытый экран останавливает пагинацию на текущей странице',
      () async {
        reply = (request) => List.generate(500, (i) => _row(i + 1));
        await expectLater(
          readDirectoryRows(dio, '/locations/', isCurrent: () => false),
          throwsStateError,
        );
        expect(calls, hasLength(1));
      },
    );

    for (final legacy in [true, false]) {
      test(
        '1001 УК и полная замена локального справочника, legacy=$legacy',
        () async {
          final service = ManagementCompanyService(dio, store);
          await store.putRecords(OfflineCollections.managementCompany, [
            OfflineRecord('old', _company(99)),
          ]);
          final server = List.generate(
            1001,
            (i) => _company(i + 1, legacy: legacy),
          );
          reply = (request) {
            final q = request.queryParameters;
            return server
                .skip(q['skip'] as int)
                .take(q['limit'] as int)
                .toList();
          };
          final companies = await service.getAllManagementCompanies();
          expect(companies.length, 1001);
          expect(companies.last.id, 'company-1001');
          expect(
            calls.map((q) => q['after_id']),
            legacy ? [0, null, null] : [0, 1500, 3000],
          );
          expect(calls.map((q) => q['skip']), [0, 500, 1000]);
          expect(
            await store.getRecords(OfflineCollections.managementCompany),
            hasLength(1001),
          );
          expect(
            await store.getRecord(OfflineCollections.managementCompany, 'old'),
            isNull,
          );
        },
      );
    }

    test('Повтор страницы УК не подменяет полный справочник', () async {
      final service = ManagementCompanyService(dio, store);
      await store.putRecords(OfflineCollections.managementCompany, [
        OfflineRecord('old', _company(99)),
      ]);
      reply = (_) => List.generate(500, (i) => _company(i + 1, legacy: true));
      await expectLater(
        service.getAllManagementCompanies(),
        throwsFormatException,
      );
      expect(
        (await store.getRecords(
          OfflineCollections.managementCompany,
        )).single['id'],
        'company-99',
      );
    });

    test(
      'Офлайн-справочник УК свыше 500 строк приходит целиком одним запросом',
      () async {
        fromCache = true;
        reply = (_) => List.generate(700, (i) => _company(i + 1));
        expect(
          await ManagementCompanyService(
            dio,
            store,
          ).getAllManagementCompanies(),
          hasLength(700),
        );
        expect(calls.length, 1);
      },
    );
  });
}
