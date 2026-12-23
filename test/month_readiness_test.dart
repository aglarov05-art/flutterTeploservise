import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/billing_screen.dart';
import 'package:teploservice_flutter/screens/month_readiness_screen.dart';
import 'package:teploservice_flutter/screens/resource_rules_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/month_readiness.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/retry_interceptor.dart';

import 'offline/fake_adapter.dart';

class _Permissions extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.accountCreate: true,
      PermissionKey.accountRead: true,
      PermissionKey.meterRead: true,
      PermissionKey.scopeAllObjects: true,
      PermissionKey.boilerHouseRead: true,
    },
  );
}

const path = '/api/v1/payment-documents/month-readiness';
const totals = {
  'opening': '2.30',
  'charged': '1.00',
  'paid': '4',
  'recalc': '0',
  'closing': '-0.69',
  'difference': '0.01',
};
const sample = {
  'documents': 2,
  'active_accounts': 2,
  'meters_checked': true,
  'counts': {'error': 1, 'warning': 1},
  'totals': totals,
  'carry': {
    'before': '12',
    'after': '-0.69',
    'create': 1,
    'update': 1,
    'imported': 0,
  },
  'houses': {'2': 'Мира 2'},
  'services': {},
  'issues': [
    {
      'account_id': 3,
      'account_number': 'А001',
      'location_id': 2,
      'severity': 'warning',
      'code': 'meter_tariff',
      'message': 'Нет тарифа',
      'meter_id': 7,
      'serial': 'АБ195',
    },
    {
      'account_id': 4,
      'account_number': 'А002',
      'location_id': 2,
      'severity': 'error',
      'code': 'balance',
      'document_id': 7,
      'message': 'Расхождение на 0,01 ₽',
    },
  ],
  'balances': [
    {'service': 'heating', 'location_id': 2, ...totals},
  ],
  'volumes': [
    {
      'resource': 'heat',
      'unit': 'Гкал',
      'location_id': 2,
      'house': '7',
      'individual': '5',
      'date_from': '2025-12-24',
      'date_to': '2026-01-23',
      'difference': '2',
    },
  ],
  'plants': [],
};

void main() {
  late FakeAdapter api;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    api = FakeAdapter()
      ..on(
        'GET',
        path,
        (options) => FakeReply(200, {
          ...sample,
          ...options.queryParameters,
          if (options.queryParameters['include_heat'] == true)
            'plants': [
              {
                'address': 'Полевая 5',
                'boiler_id': 8,
                'houses': 1,
                'covered': 1,
                'difference': '1.5',
                'generated': '8.5',
                'metered': '7',
              },
            ],
        }),
      )
      ..on(
        'GET',
        '/api/v1/tariffs/billing-periods',
        (_) => const FakeReply(200, []),
      )
      ..on(
        'GET',
        '/api/v1/tariffs/resource-rules',
        (_) => const FakeReply(200, []),
      )
      ..on(
        'GET',
        '/api/v1/extra-services/',
        (_) => const FakeReply(200, {'items': []}),
      );
  });

  Future<void> start(WidgetTester t, Widget page) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 800);
    addTearDown(t.view.reset);
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final dio = fakeDio(api);
    addTearDown(dio.close);
    addTearDown(db.close);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          dioProvider.overrideWithValue(dio),
          isOfflineProvider.overrideWithValue(false),
          permissionStateProvider.overrideWith(_Permissions.new),
        ],
        child: MaterialApp(home: page),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  test('Только свежий отчёт от сервера по тому же дому и месяцу', () async {
    final dio = fakeDio(api);
    addTearDown(dio.close);
    final month = DateTime(2026, 1, 16);
    final data = await MonthReadiness.load(dio, month, 2, heat: true);
    final req = api.requests.single;
    expect(req.queryParameters, {
      'location_id': 2,
      'period_date': '2026-01-01',
    });
    expect(req.extra[offlineNoStoreExtraKey], true);
    expect(req.extra[offlineSkipFallbackExtraKey], true);
    expect(data.projection, contains('12,00 ₽ → -0,69 ₽'));
    api.on(
      'GET',
      path,
      (_) => const FakeReply(200, {
        ...sample,
        'period_date': '2026-01-01',
        'location_id': 9,
      }),
    );
    await expectLater(
      MonthReadiness.load(dio, month, 2),
      throwsFormatException,
    );
  });

  testWidgets(
    'Проблемы по приоритету, поиск, переход к тарифам и повторная сверка',
    (t) async {
      await start(
        t,
        MonthReadinessScreen(
          month: DateTime(2026, 1),
          locationId: 2,
          scope: 'Дом',
        ),
      );
      final error = find.textContaining('Расхождение на');
      final warning = find.textContaining('Нет тарифа');
      expect(t.getTopLeft(error).dy, lessThan(t.getTopLeft(warning).dy));
      await t.enterText(find.byType(TextField), 'аб195');
      await t.pumpAndSettle();
      expect(error, findsNothing);
      await tap(t, warning);
      expect(find.byType(ResourceRulesScreen), findsOneWidget);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(api.requests.where((r) => r.uri.path == path), hasLength(2));
      expect(api.requests.every((r) => r.method == 'GET'), true);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Перед закрытием видны входящие остатки, можно открыть проверку без записи',
    (t) async {
      await start(t, const BillingScreen());
      await tap(t, find.textContaining('Закрыть период ('));
      expect(api.requests.last.queryParameters['summary_only'], true);
      expect(find.textContaining('12,00 ₽ → -0,69 ₽'), findsOneWidget);
      await tap(t, find.text('Открыть проверку'));
      expect(find.byType(MonthReadinessScreen), findsOneWidget);
      await tap(t, find.text('Сальдо'));
      expect(find.textContaining('Расхождение 0,01 ₽'), findsWidgets);
      await tap(t, find.text('Объёмы'));
      expect(
        find.textContaining('Период ОДПУ 24.12.2025 – 23.01.2026'),
        findsOneWidget,
      );
      expect(find.textContaining('Разница 2 Гкал'), findsOneWidget);
      await tap(t, find.text('Сверить с котельными'));
      expect(api.requests.last.queryParameters['include_heat'], true);
      expect(find.textContaining('Разница 1,5 Гкал'), findsOneWidget);
      expect(api.requests.every((r) => r.method == 'GET'), true);
      expect(t.takeException(), isNull);
    },
  );
}
