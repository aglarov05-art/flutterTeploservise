import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/screens/tariffs_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/offline_billing.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/utils/tariff_rates.dart';

class _FnAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;
  _FnAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      handler(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(int status, Object body) => ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );

void main() {
  group('tariff_rates helpers', () {
    test('resolveTariffRate returns per-month value, 0 off-season, and flat fallback', () {
      final seasonal = <String, dynamic>{
        'rate': 55.0,
        'monthly_rates': {
          '11': 50,
          '12': 55,
          '1': 60,
          '2': 60,
          '3': 55,
          '4': 50,
        },
      };
      expect(resolveTariffRate(seasonal, 11), 50.0);
      expect(resolveTariffRate(seasonal, 12), 55.0);
      expect(resolveTariffRate(seasonal, 1), 60.0);
      expect(resolveTariffRate(seasonal, 7), 0.0);
      expect(formatTariffHeadline(seasonal), '50 – 60 ₽');

      final flat = <String, dynamic>{'rate': 2.0, 'monthly_rates': null};
      expect(resolveTariffRate(flat, 7), 2.0);
      expect(formatTariffHeadline(flat), '2.00 ₽');
    });
  });

  group('OfflineBilling monthly_rates preview', () {
    late AppDatabase db;
    late OfflineCacheStore store;
    late OfflineBilling billing;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      store = OfflineCacheStore(db);
      billing = OfflineBilling(store);
      await db
          .into(db.boilerHouses)
          .insert(const BoilerHousesCompanion(backendId: Value(1)));
      await db.into(db.savedLocations).insert(
            const SavedLocationsCompanion(
              backendId: Value(10),
              boilerHouseId: Value(1),
              isOffBalance: Value(false),
            ),
          );
      await store.putRecords(OfflineCollections.account, const [
        OfflineRecord('1', {
          'id': 1,
          'location_id': 10,
          'area': 50.0,
          'residents_count': 2,
        }),
      ]);
      await store.putRecords(OfflineCollections.tariff, const [
        OfflineRecord('1', {
          'id': 1,
          'service': 'heating',
          'location_id': 10,
          'unit': 'per_sqm',
          'rate': 55.0,
          'monthly_rates': {
            '11': 50.0,
            '12': 55.0,
            '1': 60.0,
            '2': 60.0,
            '3': 55.0,
            '4': 50.0,
          },
          'effective_from': '2026-11-01',
          'is_active': true,
        }),
      ]);
    });

    tearDown(() => db.close());

    test('calculates month-specific amounts and 0 in summer', () async {
      final nov = await billing.preview(DateTime(2026, 11), 10, {'heating'},
          copyPrevious: false);
      final dec = await billing.preview(DateTime(2026, 12), 10, {'heating'},
          copyPrevious: false);
      final jan = await billing.preview(DateTime(2027, 1), 10, {'heating'},
          copyPrevious: false);
      final jul = await billing.preview(DateTime(2027, 7), 10, {'heating'},
          copyPrevious: false);

      expect(nov.estimatedCents, 250000); // 50 * 50 = 2500.00 ₽
      expect(dec.estimatedCents, 275000); // 50 * 55 = 2750.00 ₽
      expect(jan.estimatedCents, 300000); // 50 * 60 = 3000.00 ₽
      expect(jul.estimatedCents, 0);
    });
  });

  group('TariffsScreen monthly rates UI', () {
    testWidgets('displays monthly chips and submits monthly_rates on create',
        (tester) async {
      Map<String, dynamic>? postedBody;
      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = _FnAdapter((opts) async {
          if (opts.method == 'GET' && opts.path == '/tariffs/') {
            return _json(200, [
              {
                'id': 10,
                'service': 'heating',
                'location_name': 'ТСН Звезда Востока',
                'rate': 55.0,
                'monthly_rates': {
                  '11': 50.0,
                  '12': 55.0,
                  '1': 60.0,
                  '2': 60.0,
                  '3': 55.0,
                  '4': 50.0,
                },
                'unit': 'per_sqm',
                'effective_from': '2026-11-01',
                'is_active': true,
              },
            ]);
          }
          if (opts.method == 'POST' && opts.path == '/tariffs/') {
            postedBody = Map<String, dynamic>.from(opts.data as Map);
            return _json(201, {'id': 11, 'status': 'created'});
          }
          if (opts.path == '/extra-services/') {
            return _json(200, {'items': []});
          }
          return _json(200, {});
        });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [dioProvider.overrideWithValue(dio)],
          child: const MaterialApp(home: TariffsScreen()),
        ),
      );
      await tester.pumpAndSettle();

      // Карточка отображает диапазон, бейдж и чипы месяцев
      expect(find.text('50 – 60 ₽'), findsOneWidget);
      expect(find.text('По месяцам (6)'), findsOneWidget);
      expect(find.text('Янв 60'), findsOneWidget);
      expect(find.text('Ноя 50'), findsOneWidget);
      expect(find.text('Дек 55'), findsOneWidget);

      // Открываем диалог создания и переключаем в режим «По месяцам»
      await tester.tap(find.byTooltip('Новый тариф'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('По месяцам'));
      await tester.pumpAndSettle();

      // Пустое сохранение показывает ошибку
      await tester.tap(find.text('Создать'));
      await tester.pumpAndSettle();
      expect(
        find.text('Укажите ставку больше 0 хотя бы для одного месяца'),
        findsOneWidget,
      );
      expect(postedBody, isNull);

      // Заполняем Ноябрь=50, Декабрь=55, Январь=60
      await tester.enterText(find.byKey(const ValueKey('tariff_month_1')), '60');
      await tester.enterText(find.byKey(const ValueKey('tariff_month_11')), '50');
      await tester.enterText(find.byKey(const ValueKey('tariff_month_12')), '55');
      await tester.pumpAndSettle();

      await tester.tap(find.text('Создать'));
      await tester.pumpAndSettle();

      expect(postedBody, isNotNull);
      expect(postedBody!['monthly_rates'], {
        '1': 60.0,
        '11': 50.0,
        '12': 55.0,
      });
      expect(postedBody!['rate'], 55.0);
    });
  });
}
