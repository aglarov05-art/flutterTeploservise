import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/api_models.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/models/user_role.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/incident_providers.dart';
import 'package:teploservice_flutter/providers/map_providers.dart';
import 'package:teploservice_flutter/providers/map_tile_provider.dart';
import 'package:teploservice_flutter/providers/pending_count_provider.dart';
import 'package:teploservice_flutter/providers/theme_provider.dart';
import 'package:teploservice_flutter/providers/user_presence_provider.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/map_screen.dart';
import 'package:teploservice_flutter/screens/reports/payments_register_screen.dart';
import 'package:teploservice_flutter/screens/reports/report_pages.dart';
import 'package:teploservice_flutter/screens/reports/report_scope.dart';
import 'package:teploservice_flutter/screens/reports_screen.dart';
import 'package:teploservice_flutter/screens/settings_screen.dart';
import 'package:teploservice_flutter/services/auth_service.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/chat_read_service.dart';
import 'package:teploservice_flutter/services/incident_schedule_manager.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/sync_worker.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';
import 'package:teploservice_flutter/widgets/map_floating_menu.dart';

class _Permissions extends PermissionStateNotifier {
  _Permissions(this.key);
  final String? key;

  @override
  PermissionSnapshot build() => PermissionSnapshot(
    isLoaded: true,
    permissions: {?key: true, PermissionKey.heatingNetworkWrite: false},
  );
}

class _Auth extends Fake implements AuthService {
  @override
  Future<APIUserResponse> getCurrentUser() async => APIUserResponse(
    id: 1,
    username: 'operator',
    email: 'operator@example.test',
    lastName: 'Тест',
    firstName: 'Оператор',
    role: UserRole.admin,
    isActive: true,
    createdAt: '2026-01-01T00:00:00Z',
  );
}

class _Theme extends ThemeController {
  @override
  ThemePreference build() => ThemePreference.dark;
}

class _MapData extends MapData {
  @override
  MapDataState build() => MapDataState();
}

class _UnreadCounts extends UnreadCountsNotifier {
  @override
  Map<int, int> build() => const {};
  @override
  Future<void> fetchAll() async {}
}

class _Presence extends UsersNotifier {
  @override
  UsersState build() => UsersState();
}

class _Schedule extends Fake implements IncidentScheduleManager {}

Widget _menuApp(String? key, Widget home) => ProviderScope(
  overrides: [
    isOfflineProvider.overrideWithValue(true),
    permissionStateProvider.overrideWith(() => _Permissions(key)),
    authServiceProvider.overrideWithValue(_Auth()),
    outboxActiveItemsProvider.overrideWith((_) => Stream.value(const [])),
    pendingCountsProvider.overrideWith(
      (_) => Stream.value(const PendingCounts()),
    ),
    themeControllerProvider.overrideWith(_Theme.new),
    mapDataProvider.overrideWith(_MapData.new),
    allIncidentsProvider.overrideWith(
      (_) => Stream.value(const <IncidentResponse>[]),
    ),
    unreadCountsProvider.overrideWith(_UnreadCounts.new),
    usersWithPresenceProvider.overrideWith(_Presence.new),
    syncActivityProvider.overrideWith(
      (_) => Stream.value(const SyncActivity(isSyncing: false)),
    ),
    incidentScheduleManagerProvider.overrideWithValue(_Schedule()),
    resolvedMapTileSourceProvider.overrideWithValue(
      const MapTileConfig(
        urlTemplate: 'https://example.invalid/{z}/{x}/{y}.png',
        maxNativeZoom: 0,
      ),
    ),
  ],
  child: MaterialApp(theme: AppTheme.darkTheme, home: home),
);

class _Reports {
  _Reports({this.count = 201, this.amountAdjustment = 0, this.legacy = false}) {
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requests.add(options);
          handler.resolve(
            Response(
              requestOptions: options,
              data: _reply(options),
              statusCode: 200,
            ),
          );
        },
      ),
    );
  }

  final dio = Dio();
  final requests = <RequestOptions>[];
  final int count;
  final bool legacy;
  final double amountAdjustment;

  Widget app(Widget screen) => ProviderScope(
    overrides: [dioProvider.overrideWithValue(dio)],
    child: MaterialApp(theme: AppTheme.darkTheme, home: screen),
  );

  dynamic _reply(RequestOptions request) {
    final params = request.queryParameters;
    final endpoint = request.path.split('/').last;
    if (endpoint == 'billing-periods') {
      return [
        {'period': '2026-11-01', 'is_closed': true},
        {'period': '2026-10-01', 'is_closed': true},
      ];
    }
    if (endpoint == 'filters') {
      return {'locations': <ReportRow>[], 'boiler_houses': <ReportRow>[]};
    }
    if (endpoint == 'summary') {
      return {
        if (!legacy) 'total_people': 3,
        'items': [
          {
            'fio': 'Абонент',
            'beneficiaries_count': 3,
            'discount_percent': 50,
            'estimated_discount_rub': 100,
          },
        ],
      };
    }
    if (endpoint == 'monthly-dynamics') {
      return [
        {
          'period': '2026-11-01',
          'count': 2,
          'total_debt_start': 70,
          'total_debt': 20,
          'total_charged': 100,
          'total_recalc': -50,
          'paid_current': 100,
          'total_paid': 100,
          'collection_current': 100,
          'opening_gap': 20,
          if (!legacy) 'collection_denominator': 100,
          if (!legacy)
            'interval_totals': {
              'total_debt_start': 0,
              'total_debt_end': 70,
              'total_charged': 200,
              'total_recalc': -50,
              'total_paid': 100,
              'balance_adjustment': 20,
            },
        },
        {
          'period': '2026-10-01',
          'count': 3,
          'total_debt_start': 0,
          'total_debt': 100, // В ноябре выбыл Л/С с сальдо 50 ₽.
          'total_charged': 100,
          'opening_gap': 10, // Стык до начала интервала исключается.
          if (!legacy) 'collection_denominator': 100,
        },
      ];
    }
    if (endpoint == 'collection-analytics') {
      return {
        'houses': [
          {
            'location_id': 0,
            'is_unassigned': true,
            'name': 'Без привязки к дому',
            'total_accounts': 1,
          },
        ],
        'totals': {'total_accounts': 1},
      };
    }
    if (endpoint == '0') return {'accounts': <ReportRow>[]};
    if (endpoint == 'export-standard-xlsx') return <int>[80, 75];
    final first = (params['offset'] ?? params['skip'] ?? 0) as int;
    final size = min(count - first, params['limit'] as int? ?? 200);
    final rows = List<ReportRow>.generate(
      size,
      (i) => {
        'id': i + first + 1,
        'account_id': i + first + 1,
        'period_date': '2026-11-01',
        'account_number': '№${i + first + 1}',
        'fio': 'Абонент ${i + first + 1}',
        'total_charged': 1.01,
        'total_debt_end': 1.01,
        'receipt_status': 'unpaid',
        'amount': 1.01,
        'period_label': 'Октябрь — Ноябрь 2026',
      },
    );
    if (endpoint == 'payments-register') {
      return {
        'rows': rows,
        'count': count,
        'total': count * 1.01 + amountAdjustment,
        'has_more': first + size < count,
      };
    }
    return {
      'total_matched': count,
      if (endpoint == 'turnover') ...{
        'accounts': rows,
        'total': {
          'unique_accounts': count,
          'charged': count * 1.01,
          'debt_end': count * 1.01,
        },
        'by_service': {
          'heating': {'label': 'Отопление', 'charged': count * 1.01},
        },
      } else ...{
        'items': rows,
        'status_counts': {'unpaid': count},
        'totals': {
          'total_charged': count * 1.01,
          'total_debt_end': count * 1.01,
        },
      },
    };
  }
}

bool Function() _trackSave(WidgetTester tester) {
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  var prepared = false;
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
    call,
  ) async {
    prepared = call.method == 'getTemporaryDirectory';
    return null; // Не открываем системное окно сохранения в тесте.
  });
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      null,
    ),
  );
  return () => prepared;
}

void main() {
  for (final key in [
    null,
    PermissionKey.reportRead,
    PermissionKey.accountRead,
    PermissionKey.analyticsRead,
  ]) {
    testWidgets('Настройки и меню карты фильтруют отчёты при праве $key', (
      tester,
    ) async {
      await tester.pumpWidget(
        _menuApp(key, const SettingsScreen(standaloneCategoryId: 'analytics')),
      );
      await tester.pumpAndSettle();
      for (final title in ['Реестры и отчёты', 'Конструктор отчётов']) {
        expect(find.text(title), key == null ? findsNothing : findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(_menuApp(key, const MapScreen()));
      await tester.pumpAndSettle();
      final menu = tester.widget<MapFloatingMenu>(find.byType(MapFloatingMenu));
      final reports = menu.entries.where((e) => e.label == 'Отчёты');
      if (key == null) {
        expect(reports, isEmpty);
      } else {
        expect(reports.single.children.map((e) => e.label), [
          if (key == PermissionKey.reportRead) 'По инцидентам',
          'Реестры и отчёты',
          'Конструктор отчётов',
        ]);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  test('Параметры расчётного периода и объекта сохраняют Л/С без дома', () {
    const scope = ReportScope(locationId: 0, offBalance: 'all');
    expect(ReportScope.fromJson(scope.toJson()).query, {
      'location_id': 0,
      'off_balance': 'all',
    });
    expect(
      reportDateSuffix({
        'period_from': '2026-02-01',
        'period_to': '2026-11-01',
        'date_from': '2025-01-01',
        'date_to': '2025-12-31',
      }),
      '2026-02-01_to_2026-11-01',
    );
  });

  for (final type in ['turnover', 'receipts', 'debtors', 'payments-register']) {
    test('PDF $type выгружает 2001 строку с теми же фильтрами', () async {
      final api = _Reports(count: 2001);
      final payments = type == 'payments-register';
      final result = await ReportPages(api.dio, type, {
        'location_id': 0,
        'off_balance': 'all',
        if (payments) 'group_by_tx': true,
      }).forPdf();
      final rows = result['docs'] as List<ReportRow>;
      expect(rows.length, 2001);
      expect(rows.last['id'], 2001);
      if (payments) expect(result['printed_total'], 2021.01);
      expect(
        api.requests.map(
          (q) => q.queryParameters[payments ? 'skip' : 'offset'],
        ),
        [0, 1000, 2000],
      );
      for (final q in api.requests) {
        expect(q.queryParameters['location_id'], 0);
        expect(q.queryParameters['off_balance'], 'all');
        if (payments) expect(q.queryParameters['group_by_tx'], true);
        if (type == 'turnover') {
          expect(q.queryParameters['include_accounts'], true);
        }
      }
    });
  }

  test('Контрольная сумма реестра отклоняет расхождение в копейку', () async {
    final api = _Reports(amountAdjustment: .01);
    await expectLater(
      ReportPages(api.dio, 'payments-register', {}).forPdf(),
      throwsStateError,
    );
  });

  testWidgets(
    'Срез должников показывает итоги всей выборки и догружает остаток',
    (tester) async {
      final api = _Reports();
      await tester.pumpWidget(
        api.app(const ReportsScreen(initialReportType: 'debtors')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Срез на конец периода'), findsOneWidget);
      expect(find.textContaining('201 должник'), findsOneWidget);
      expect(find.text('Показано 200 из 201'), findsOneWidget);
      await tester.tap(find.text('Загрузить ещё'));
      await tester.pumpAndSettle();
      expect(api.requests.last.queryParameters['offset'], 200);
      expect(find.text('Показано 201 из 201'), findsOneWidget);
      expect(find.text('Загрузить ещё'), findsNothing);
    },
  );

  testWidgets(
    'Квитанции отправляют диапазон, объект, баланс и поиск в Excel и на экран',
    (tester) async {
      final api = _Reports();
      await tester.pumpWidget(
        api.app(const ReportsScreen(initialReportType: 'receipts')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Диапазон'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Все дома'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Без привязки к дому'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Снятые с баланса дома'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<String>, 'Все'),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Абонент');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.text('Показано 200 из 201'), findsOneWidget);
      expect(find.text('203.01 ₽'), findsWidgets);
      expect(find.text('Просрочен (201)'), findsOneWidget);
      await tester.tap(find.text('Просрочен (201)'));
      await tester.pumpAndSettle();
      final prepared = _trackSave(tester);
      await tester.tap(find.byTooltip('Экспорт в Excel (XLSX)'));
      await tester.pumpAndSettle();
      expect(prepared(), isTrue);
      expect(api.requests.last.path, endsWith('/reports/export-standard-xlsx'));
      expect(api.requests.last.queryParameters['report_type'], 'receipts');
      for (final request in api.requests.reversed.take(2)) {
        final params = request.queryParameters;
        expect(params['period_from'], '2026-10-01');
        expect(params['period_to'], '2026-11-01');
        expect(params['location_id'], 0);
        expect(params['off_balance'], 'all');
        expect(params['search'], 'Абонент');
        expect(params['receipt_status'], 'unpaid');
      }
    },
  );

  testWidgets('Телефон показывает статус и суммы квитанции без обрезки', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = _Reports(count: 1);
    await tester.pumpWidget(
      api.app(const ReportsScreen(initialReportType: 'receipts')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Просрочен'), findsOneWidget);
    expect(find.text('1.01 ₽'), findsWidgets);
    expect(find.text('Показано 1 из 1'), findsOneWidget);
  });

  testWidgets('Сводка открывает детализацию отсутствующей привязки по ID 0', (
    tester,
  ) async {
    final api = _Reports();
    await tester.pumpWidget(
      api.app(const ReportsScreen(initialReportType: 'house_summary')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Без привязки к дому'));
    await tester.pumpAndSettle();
    expect(api.requests.last.path, endsWith('/collection-analytics/0'));
    expect(api.requests.last.queryParameters['off_balance'], 'exclude');
  });

  for (final legacy in [false, true]) {
    testWidgets(
      'Взвешенный сбор, стыки месяцев и выбывшие Л/С, старый API $legacy',
      (tester) async {
        final api = _Reports(legacy: legacy);
        final prepared = _trackSave(tester);
        await tester.pumpWidget(
          api.app(const ReportsScreen(initialReportType: 'monthly')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Диапазон'));
        await tester.pumpAndSettle();
        expect(find.text('50.0%'), findsWidgets);
        expect(find.text('+70.00 ₽'), findsOneWidget);
        await tester.tap(find.byTooltip('Экспорт в PDF'));
        await tester.pumpAndSettle();
        expect(prepared(), isTrue);
      },
    );

    testWidgets('Три льготника в одной записи, старый API $legacy', (
      tester,
    ) async {
      final api = _Reports(legacy: legacy);
      final prepared = _trackSave(tester);
      await tester.pumpWidget(
        api.app(const ReportsScreen(initialReportType: 'benefit_stats')),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Всего: 3 льготников'), findsOneWidget);
      expect(find.text('Записи о льготах (1)'), findsOneWidget);
      expect(find.textContaining('3 чел.'), findsWidgets);
      await tester.tap(find.byTooltip('Экспорт в PDF'));
      await tester.pumpAndSettle();
      expect(prepared(), isTrue);
    });
  }

  testWidgets('PDF оборотки с несколькими блоками таблицы печатает все Л/С', (
    tester,
  ) async {
    final api = _Reports(count: 251);
    final prepared = _trackSave(tester);
    await tester.pumpWidget(
      api.app(const ReportsScreen(initialReportType: 'turnover')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Показано 200 из 251'), findsOneWidget);
    await tester.tap(find.byTooltip('Экспорт в PDF'));
    await tester.pumpAndSettle();
    expect(api.requests.last.queryParameters['include_accounts'], true);
    expect(api.requests.last.queryParameters['limit'], greaterThan(250));
    expect(prepared(), isTrue);
    expect(find.text('Показано 200 из 251'), findsOneWidget);
  });

  testWidgets(
    'Кнопка PDF реестра запрашивает все страницы и доходит до сохранения',
    (tester) async {
      final api = _Reports(count: 1001);
      final prepared = _trackSave(tester);
      await tester.pumpWidget(
        api.app(
          const PaymentsRegisterScreen(
            initialRangeMode: true,
            initialPeriodFrom: '2026-10-01',
            initialPeriodTo: '2026-11-01',
            initialLocationId: 0,
            initialOffBalance: 'all',
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Расч. месяц'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Экспорт в PDF'));
      await tester.pumpAndSettle();
      expect(api.requests.last.queryParameters['skip'], 1000);
      expect(api.requests.last.queryParameters['group_by_tx'], true);
      expect(api.requests.last.queryParameters['period_from'], '2026-10-01');
      expect(api.requests.last.queryParameters['period_to'], '2026-11-01');
      expect(api.requests.last.queryParameters['location_id'], 0);
      expect(api.requests.last.queryParameters['off_balance'], 'all');
      expect(prepared(), isTrue);
    },
  );
}
