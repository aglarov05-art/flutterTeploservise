import 'dart:async';
import 'dart:convert';
import 'dart:io' show zlib;
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/screens/reports/report_export.dart';
import 'package:teploservice_flutter/screens/reports/custom_report_screen.dart';
import 'package:teploservice_flutter/screens/reports/report_fetchers.dart';
import 'package:teploservice_flutter/screens/reports/report_presets.dart';
import 'package:teploservice_flutter/screens/reports/report_sections/cashier_sections.dart';
import 'package:teploservice_flutter/screens/reports/report_sections/dynamics_section.dart';
import 'package:teploservice_flutter/screens/reports/report_utils.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';

class _Report with ReportFetchers {
  @override
  final String periodFrom = '2024-01-01';
  @override
  final String periodTo = '2024-02-01';
  @override
  final int? selectedLocationId = null;
  @override
  final int topN = 2;
  @override
  final double debtThreshold = 100;
  @override
  final double courtMinDebt = 15300;
  @override
  final int courtMinMonths = 5;
  @override
  final int boilerHouseId = 9;
  @override
  String offBalance = 'only';
  @override
  bool onlyOverdue = false;
  @override
  bool byPaymentDate = false;
  @override
  final Map<String, dynamic> reportResult = {};
}

Dio _dio(Object Function(RequestOptions) respond) {
  final dio = Dio();
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        handler.resolve(
          Response(
            requestOptions: options,
            data: respond(options),
            statusCode: 200,
          ),
        );
      },
    ),
  );
  return dio;
}

// Декодируем текстовые блоки встроенного Roboto через ToUnicode в готовом
// PDF. Проверка видит и потерянную последнюю страницу, и неверное поле.
String _readPdfText(List<int> bytes) {
  final document = latin1.decode(bytes);
  final streams = <String>[];
  for (final match in RegExp(
    r'stream\r?\n(.*?)\r?\nendstream',
    dotAll: true,
  ).allMatches(document)) {
    final raw = match.group(1)!;
    streams.add(
      raw.startsWith('x')
          ? latin1.decode(zlib.decode(latin1.encode(raw)))
          : raw,
    );
  }
  final cmap = <String, String>{};
  for (final line in streams.where((s) => s.contains('beginbfchar'))) {
    for (final match in RegExp(
      r'<([0-9A-F]{4})> <([0-9A-F]{4})>',
    ).allMatches(line)) {
      cmap[match.group(1)!.toLowerCase()] = String.fromCharCode(
        int.parse(match.group(2)!, radix: 16),
      );
    }
  }
  final text = StringBuffer();
  for (final stream in streams.where((s) => s.contains(']TJ'))) {
    for (final textRun in RegExp(r'<([a-fA-F0-9]+)>').allMatches(stream)) {
      final codes = textRun.group(1)!;
      for (var i = 0; i + 4 <= codes.length; i += 4) {
        text.write(cmap[codes.substring(i, i + 4).toLowerCase()] ?? '');
      }
    }
  }
  return text.toString().replaceAll(RegExp(r'\s+'), '');
}

class _Admin extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() =>
      const PermissionSnapshot(isAdmin: true, isLoaded: true);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const interval = {
    'period_count': 2,
    'total_debt_start': 10.01,
    'total_charged': 110,
    'total_recalc': -10,
    'total_paid': 25,
    'balance_adjustment': 0.01,
    'total_debt_end': 85.02,
  };
  const months = <Map<String, dynamic>>[
    {
      'period': '2024-02-01',
      'total_debt_start': -10,
      'total_debt': -10,
      'gross_debt': 5,
      'opening_gap': 0.01,
      'total_charged': 10,
      'collection_denominator': 10,
      'total_paid': 10,
      'paid_current': 10,
      'interval_totals': interval,
    },
    {
      'period': '2024-01-01',
      'total_debt_start': 10.01,
      'total_debt': 85.01,
      'total_charged': 100,
      'total_recalc': -10,
      'collection_denominator': 90,
      'total_paid': 15,
      'paid_current': 10,
      'paid_old_debt': 5,
      'interval_totals': interval,
    },
  ];
  test(
    'Итог динамики учитывает выбывшие ЛС, стык в копейку и веса месяцев',
    () async {
      final result = {'monthly_dynamics': months};
      final total = monthlyIntervalTotals(months)!;
      expect(total['debt_delta'], 75.01);
      expect(total['collection_current'], 20);
      expect(total['cashflow_ratio'], 25);
      expect(monthlyIntervalTotals(months.take(1).toList()), isNull);
      expect(
        monthlyIntervalTotals([
          {'period': '2024-01-01'},
        ]),
        isNull,
      );
      expect(
        reportHighlights(result).last,
        contains('сходится до копейки с учётом корректировки 0.01 ₽'),
      );
      final report = _Report()..computePaymentTrend(months);
      expect(
        report.reportResult['payment_trend'].single['prev_collection'],
        closeTo(11.111, .001),
      );
      final csv = utf8.decode(
        await ReportExporter.exportCsvBytes(
          reportResult: result,
          periodLabel: '2024',
          locationName: 'Все дома',
        ),
      );
      expect(
        csv,
        contains(
          'Итого;;;10.01;110.00;-10.00;0.01;25.00;85.02;20.00;5.00;0.00;20.0;;25.0;75.01;',
        ),
      );
      final pdf = _readPdfText(
        await ReportExporter.exportPdfBytes(
          reportResult: result,
          periodLabel: '2024',
          locationName: 'Все дома',
        ),
      );
      expect(pdf, contains('85.02'));
      expect(pdf, contains('Текущаясобираемость20.0%'));
      expect(pdf, contains('Итого110.00-10.000.0125.0020.0%+75.01'));
    },
  );
  testWidgets('В динамике сальдо отличается от долга без авансов', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SizedBox(
              width: 340,
              child: DynamicsSection(periods: months),
            ),
          ),
        ),
      ),
    );
    expect(
      find.textContaining('Сальдо за период с 10.01 ₽ до 85.02 ₽'),
      findsOneWidget,
    );
    expect(find.textContaining('Текущая собираемость 20.0%'), findsOneWidget);
    expect(
      find.textContaining('Сальдо −10.00 ₽ · валовой долг 5.00 ₽'),
      findsOneWidget,
    );
    expect(find.textContaining('сверки сальдо нужна'), findsNothing);
  });

  test(
    'Обороты берут границы допуслуг из первого и последнего ПД, различают одинаковые названия',
    () {
      final rows = aggregateTurnoverDocsRange([
        {
          'account_id': 1,
          'period_date': '2024-01-01',
          'extra_charges': [
            {
              'code': 'A',
              'name': 'Сервис',
              'debt_start': 5,
              'debt_end': 3,
              'paid': 2,
            },
          ],
        },
        {
          'account_id': 1,
          'period_date': '2024-02-01',
          'extra_charges': [
            {
              'code': 'B',
              'name': 'Сервис',
              'debt_start': 9,
              'charged': 3.14,
              'debt_end': 12.14,
            },
            {
              'code': 'C',
              'name': 'Архив',
              'debt_start': 1,
              'recalc': 0.05,
              'debt_end': 1.05,
            },
          ],
        },
        {
          'account_id': 1,
          'period_date': '2024-03-01',
          'extra_charges': [
            {
              'code': 'B',
              'name': 'Сервис',
              'debt_start': 12.14,
              'charged': 1.01,
              'debt_end': 13.15,
            },
          ],
        },
      ]);
      final extra = (rows.single['extra_charges'] as List).cast<Map>();
      expect(extra.map((row) => row['debt_start']), [5, 0, 0]);
      expect(extra.map((row) => row['debt_end']), [0, 13.15, 0]);
      expect(extra[1]['charged'], 4.15);
      expect(extra.last['recalc'], 0.05);
    },
  );

  test(
    'Кассовые секции переключаются вместе, в том числе на последнюю дату високосного февраля',
    () async {
      final requests = <RequestOptions>[];
      final dio = _dio((options) {
        requests.add(options);
        return {'rows': []};
      });
      final report = _Report();
      for (final byDate in [false, true]) {
        report.byPaymentDate = byDate;
        requests.clear();
        for (final key in ReportFetchers.cashierEndpoints.keys) {
          await report.fetchSection(dio, key);
        }
        expect(requests, hasLength(5));
        for (final options in requests) {
          final params = options.queryParameters;
          expect(params['boiler_house_id'], 9);
          expect(params['off_balance'], 'only');
          expect(params['exclude_backfill'], true);
          expect(params[byDate ? 'date_from' : 'period_from'], '2024-01-01');
          expect(
            params[byDate ? 'date_to' : 'period_to'],
            byDate ? '2024-02-29' : '2024-02-01',
          );
          expect(
            params.containsKey(byDate ? 'period_from' : 'date_from'),
            isFalse,
          );
          expect(params.containsKey('shift_date'), isFalse);
        }
        expect(
          requests
              .firstWhere((r) => r.path.endsWith('/payments-register'))
              .queryParameters['group_by_tx'],
          isTrue,
        );
      }
    },
  );

  test(
    'Пороги и объект участвуют в кэше сводки. Для переплат исключена дозагрузка долгов',
    () async {
      final requests = <RequestOptions>[];
      final dio = _dio((options) {
        requests.add(options);
        return {'items': []};
      });
      final report = _Report();
      await report.fetchSummary(dio);
      await report.fetchCollectionSummary(dio);
      expect(requests, hasLength(1));
      expect(
        requests.single.queryParameters,
        containsPair('court_min_debt', 15300),
      );
      expect(
        requests.single.queryParameters,
        containsPair('court_min_months', 5),
      );
      expect(
        requests.single.queryParameters,
        containsPair('only_overdue', false),
      );
      report.onlyOverdue = true;
      await report.fetchSummary(dio);
      report.offBalance = 'all';
      await report.fetchSummary(dio);
      expect(requests, hasLength(3));
      await report.fetchOverpayments(dio);
      final q = requests.last.queryParameters;
      expect(q['include_backfill'], false);
      expect(q['overpaid_only'], true);
      expect(q['boiler_house_id'], 9);
      expect(q['off_balance'], 'all');
      expect(q['period_from'], q['period_to']);
    },
  );

  test(
    'Сравнение запрашивает все страницы домов без отсечения по долгу и рейтингу',
    () async {
      final calls = <Map<String, dynamic>>[];
      final dio = _dio((options) {
        final q = options.queryParameters;
        calls.add(q);
        final offset = q['offset'] as int? ?? 0;
        return List.generate(
          offset == 500 ? 1 : q['limit'] as int,
          (i) => {
            'location_id': i + offset,
            'name': 'Дом ${i + offset}',
            'gross_debt': 0,
          },
        );
      });
      final report = _Report();
      await report.fetchTopHouses(dio);
      await report.fetchLocationComparison(dio);
      expect(calls.first['min_debt'], 100);
      expect(calls[1].containsKey('min_debt'), isFalse);
      expect(calls[1]['limit'], 500);
      expect(calls[2]['offset'], 500);
      expect(report.reportResult['top_houses'], hasLength(2));
      expect(report.reportResult['location_comparison'], hasLength(501));
    },
  );

  test(
    'Реестр загружает все страницы, сверяет итог и пересчитывает сумму найденных чеков',
    () async {
      final pages = <int>[];
      final dio = _dio((options) {
        final skip = options.queryParameters['skip'] as int;
        pages.add(skip);
        return {
          'count': 2,
          'total': 0.30,
          'rows': [
            {
              'amount': skip == 0 ? 0.1 : 0.2,
              'fio': skip == 0 ? 'Иванов' : 'Петров',
              'channel': skip == 0 ? 'cashier' : 'xls_registry',
            },
          ],
        };
      });
      final report = _Report();
      await report.fetchPaymentsRegister(dio);
      expect(pages, [0, 1]);
      final result = filterReportResults({
        'summary': {'paid': 1},
        ...report.reportResult,
      }, 'петр');
      expect(result.keys, ['payments_register']);
      expect(result['payments_register']['total'], 0.2);
      expect(
        result['payments_register']['by_channel']['xls_registry']['count'],
        1,
      );
      expect(report.reportResult['payments_register']['rows'], hasLength(2));
      await expectLater(
        loadGroupedPayments(
          _dio((_) => {'count': 1, 'rows': [], 'total': 12}),
          {},
        ),
        throwsStateError,
      );
    },
  );

  test(
    'Арифметика сальдо включает корректировку и замечает расхождение в копейку',
    () {
      final result = {
        'debt_start': 1.1,
        'charged': 0.2,
        'recalc': 0.01,
        'paid': 1.2,
        'interval_debt_end': 0.12,
        'balance_adjustment': 0.01,
      };
      expect(balanceCheckLabel(result), contains('сходится до копейки'));
      expect(
        balanceCheckLabel({...result, 'interval_debt_end': 0.11}),
        contains('Расхождение'),
      );
      expect(
        analyticFileName(
          extension: 'xlsx',
          from: '2026-01-01',
          to: '2026-11-01',
        ),
        'analytic_report_2026-01_2026-11_all_houses.xlsx',
      );
    },
  );

  test(
    'CSV защищает текст, сохраняет заданный порядок, период оплаты и сводку дней',
    () async {
      final bytes = await ReportExporter.exportCsvBytes(
        reportResult: {
          'last_payments': [
            {'fio': '=cmd', 'total_debt_end': -500, 'account_number': '-cmd'},
          ],
          'payments_register': {
            'rows': [
              {
                'period_label': 'Июнь — Ноябрь 2026',
                'period_from': '2026-06-01',
                'cashier': '  +cmd',
                'service': '@cmd',
              },
            ],
          },
          'cashier_shift': {
            'by_day': [
              {'date': '2026-06-10', 'total': 12.5, 'operations': 1},
            ],
          },
        },
        periodLabel: '2026',
        locationName: 'Все дома',
        selectedSections: {
          'cashier_shift',
          'payments_register',
          'last_payments',
        },
      );
      final csv = utf8.decode(bytes.sublist(3));
      for (final s in [
        "'=cmd",
        "'-cmd",
        "'  +cmd",
        "'@cmd",
        'Аванс 500.00',
        'Июнь — Ноябрь 2026',
        '2026-06-10;12.50;1',
      ]) {
        expect(csv, contains(s));
      }
      expect(csv, isNot(contains('+500.00')));
      expect(csv, isNot(contains('2026-06-01')));
      expect(
        csv.indexOf('КАССОВАЯ СМЕНА'),
        lessThan(csv.indexOf('РЕЕСТР ПЛАТЕЖЕЙ')),
      );
      expect(
        csv.indexOf('РЕЕСТР ПЛАТЕЖЕЙ'),
        lessThan(csv.indexOf('КРУПНЕЙШИЕ ОПЛАТЫ')),
      );
    },
  );

  final paymentTimes = {
    'total': 4,
    'rows': [
      for (final (label, stamp, time) in [
        ('Касса', DateTime(2026, 12, 15, 16, 50).toUtc().toIso8601String(), '13:50'),
        ('После полуночи', DateTime(2026, 12, 16, 0, 15).toUtc().toIso8601String(), '21:15'),
        ('Старый ответ', null, '13:10'),
        ('Импорт', '2026-12-19T13:00:00Z', null),
      ])
        <String, dynamic>{
          'channel': label == 'Импорт' ? 'xls_registry' : 'cashier',
          'channel_label': label,
          'date': '2026-12-15',
          'created_at': stamp,
          'time': time,
          'amount': 1,
        },
    ],
  };

  testWidgets('Конструктор показывает время записи отдельно от даты оплаты', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: SingleChildScrollView(child: PaymentsRegisterSection(data: paymentTimes))),
    ));
    await tester.pumpAndSettle();
    expect(find.text('15.12.2026 в 16:50'), findsOneWidget);
    expect(find.text('15.12.2026 · запись 16.12.2026 00:15'), findsOneWidget);
    expect(find.text('15.12.2026 · 13:10 (сервер, часовой пояс не указан)'), findsOneWidget);
    expect(find.text('15.12.2026'), findsOneWidget);
  });

  test('Конструктор сохраняет дату оплаты и время записи в PDF и CSV', () async {
    final result = {'payments_register': paymentTimes};
    final csv = utf8.decode(await ReportExporter.exportCsvBytes(
      reportResult: result, periodLabel: 'Декабрь 2026', locationName: 'Учебный дом',
    ));
    expect(csv, contains('2026-12-15;16:50;Касса'));
    expect(csv, contains('2026-12-15;Запись 16.12.2026 00:15;После полуночи'));
    expect(csv, contains('2026-12-15;13:10 (сервер, часовой пояс не указан);Старый ответ'));
    expect(csv, contains('2026-12-15;;Импорт'));
    final pdf = _readPdfText(await ReportExporter.exportPdfBytes(
      reportResult: result, periodLabel: 'Декабрь 2026', locationName: 'Учебный дом',
    ));
    expect(pdf, contains('16:50'));
    expect(pdf, contains('Запись16.12.202600:15'));
    expect(pdf, contains('13:10(сервер,часовойпояснеуказан)'));
    expect(pdf, isNot(contains('13:50')));
  });

  test('PDF печатает расшифрованный период даже после 400-й строки', () async {
    final bytes = await ReportExporter.exportPdfBytes(
      periodLabel: '2026',
      locationName: 'Все дома',
      reportResult: {
        'payments_register': {
          'total': 401.0,
          'count': 401,
          'rows': List.generate(
            401,
            (i) => <String, dynamic>{
              'period_label': i == 400 ? 'Июнь — Ноябрь 2026' : 'Май 2026',
              'period_from': '2026-06-01',
              'amount': 1,
              'account_number': 'ЛС-$i',
            },
          ),
        },
      },
    );
    final text = _readPdfText(bytes);
    expect(text, contains('Короткооглавном'));
    expect(text, contains('Июнь—Ноябрь2026'));
    expect(text, isNot(contains('2026-06-01')));
  });

  testWidgets(
    'Кассовая смена показывает суммы по дням, включая поступления без даты',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: CashierShiftSection(
                data: {
                  'date': null,
                  'total': 20.5,
                  'by_day': [
                    {'date': '2026-11-23', 'total': 20.5},
                    {'date': null, 'xls_registry_total': 35.55},
                  ],
                },
              ),
            ),
          ),
        ),
      );
      expect(find.text('Смены по дням'), findsOneWidget);
      expect(find.text('23.11.2026'), findsOneWidget);
      expect(find.text('Без даты'), findsOneWidget);
      expect(find.text('35.55 ₽'), findsOneWidget);
    },
  );

  testWidgets(
    'Переименование сохраняет изменения шаблона с другого устройства',
    (tester) async {
      final presets = <Map<String, dynamic>>[];
      final writes = <String>[];
      final updates = <Map<String, dynamic>>[];
      final dio = _dio((options) {
        if (options.method == 'GET') return List.of(presets);
        writes.add(options.method);
        if (options.method == 'DELETE') {
          presets.clear();
        } else if (options.method == 'PUT') {
          final payload = options.data as Map<String, dynamic>;
          updates.add(payload);
          presets[0] = {...presets.single, ...payload}..remove('keep_config');
        } else {
          presets.add({
            'id': 3,
            'can_edit': true,
            ...options.data as Map<String, dynamic>,
          });
        }
        return {};
      });
      Map<String, dynamic>? applied;
      final config = <String, dynamic>{
        'sections': ['payments_register', 'debt_aging'],
      };
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
            permissionStateProvider.overrideWith(_Admin.new),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: ReportPresetBar(
                config: config,
                canSave: true,
                onApply: (v) => applied = v,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Сохранить шаблон'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), 'Отчёт отдела');
      await tester.tap(find.text('Общий для организации'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(presets.single['is_shared'], isTrue);
      await tester.tap(find.text('Отчёт отдела'));
      expect(applied, config);
      await tester.tap(find.byTooltip('Настроить шаблон'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Переименовать или изменить'));
      await tester.pumpAndSettle();
      // Пока в Web открыт диалог, с телефона обновили этот же шаблон.
      final phoneConfig = {
        'sections': ['cashier_shift'],
      };
      presets[0] = {
        ...presets.single,
        'is_shared': false,
        'icon': 'calendar',
        'config_json': phoneConfig,
      };
      await tester.enterText(find.byType(TextFormField), 'Итоги отдела');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(updates.single, {'name': 'Итоги отдела', 'keep_config': true});
      expect(presets.single['config_json'], phoneConfig);
      expect(presets.single['is_shared'], isFalse);
      expect(presets.single['icon'], 'calendar');
      expect(find.text('Итоги отдела'), findsOneWidget);
      await tester.tap(find.text('Итоги отдела'));
      expect(applied, phoneConfig);
      await tester.tap(find.byTooltip('Настроить шаблон'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Переименовать или изменить'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Заменить настройки текущими'));
      await tester.tap(find.text('Общий для организации'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(updates.last, {
        'name': 'Итоги отдела',
        'keep_config': false,
        'config_json': config,
        'is_shared': true,
      });
      expect(presets.single['config_json'], config);
      expect(presets.single['icon'], 'calendar');
      await tester.tap(find.byTooltip('Настроить шаблон'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Удалить'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Удалить'));
      await tester.pumpAndSettle();
      expect(writes, ['POST', 'PUT', 'PUT', 'DELETE']);
      expect(presets, isEmpty);
    },
  );
  testWidgets(
    'Конструктор восстанавливает из шаблона порядок, объект и даты. Поздний ответ не меняет источник',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(420, 910));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final requests = <RequestOptions>[];
      final delayed = Completer<void>();
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) async {
            requests.add(options);
            final query = options.queryParameters;
            final source = query['source'];
            if (source == 'cashier') await delayed.future;
            final data = switch (options.path.split('/').last) {
              'billing-periods' => [
                {'period': '2026-11-01', 'is_closed': true},
                {'period': '2026-10-01', 'is_closed': true},
              ],
              'presets' => [
                <String, dynamic>{
                  'id': 2,
                  'is_shared': true,
                  'name': 'Ежедневные чеки',
                  'can_edit': false,
                  'config_json': {
                    'sections': ['payments_register', 'cashier_shift'],
                    'period_from': '2026-10-01',
                    'period_to': '2026-10-01',
                    'boiler_house_id': 5,
                    'off_balance': 'all',
                    'date_basis': 'payment_date',
                  },
                },
              ],
              'payments-register' => <String, dynamic>{
                'total': 40,
                'source': source,
                'rows': [
                  <String, dynamic>{
                    'amount': 40,
                    'fio': 'Платёж $source',
                    'period_label': 'Октябрь 2026',
                  },
                ],
              },
              'cashier-shift' => <String, dynamic>{'total': 40, 'by_day': []},
              _ => <String, dynamic>{},
            };
            handler.resolve(
              Response(requestOptions: options, data: data, statusCode: 200),
            );
          },
        ),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [dioProvider.overrideWithValue(dio)],
          child: const MaterialApp(home: CustomReportScreen()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ежедневные чеки'));
      await tester.pumpAndSettle();
      expect(find.text('2 секц.'), findsOneWidget);
      final generate = find.textContaining('Сгенерировать отчёт');
      await tester.scrollUntilVisible(
        generate,
        430,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(generate);
      await tester.pumpAndSettle();
      final registryCall = requests.firstWhere(
        (r) => r.path.endsWith('/payments-register'),
      );
      expect(registryCall.queryParameters['date_to'], '2026-10-31');
      expect(registryCall.queryParameters['off_balance'], 'all');
      expect(registryCall.queryParameters['boiler_house_id'], 5);
      expect(requests.last.path, endsWith('/cashier-shift'));
      expect(find.textContaining('Платёж all'), findsOneWidget);
      await tester.tap(find.text('Касса'));
      await tester.pump();
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      await tester.tap(find.text('Реестр XLS'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Платёж xls'), findsOneWidget);
      delayed.complete();
      await tester.pumpAndSettle();
      expect(find.textContaining('Платёж xls'), findsOneWidget);
      expect(find.textContaining('Платёж cashier'), findsNothing);
    },
  );
}
