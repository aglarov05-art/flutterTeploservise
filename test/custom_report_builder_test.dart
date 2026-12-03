import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/screens/reports/report_export.dart';
import 'package:teploservice_flutter/screens/reports/report_fetchers.dart';
import 'package:teploservice_flutter/screens/reports/report_sections/report_sections.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';

class _TestFetchHost with ReportFetchers {
  @override
  String? periodFrom;
  @override
  String? periodTo;
  @override
  int? selectedLocationId;
  @override
  int topN;
  @override
  double debtThreshold;
  @override
  String paymentSource;
  @override
  double courtMinDebt;
  @override
  int courtMinMonths;
  @override
  bool onlyOverdue;
  @override
  Map<String, dynamic> reportResult = {};

  _TestFetchHost({
    this.periodFrom = '2025-12-01',
    this.periodTo = '2026-11-01',
    this.selectedLocationId,
    this.topN = 10,
    this.debtThreshold = 0,
    this.paymentSource = 'all',
    this.courtMinDebt = 5000.0,
    this.courtMinMonths = 3,
    this.onlyOverdue = true,
  });
}

class _RecordedCall {
  final String path;
  final Map<String, dynamic> queryParameters;
  _RecordedCall(this.path, this.queryParameters);
}

Dio _mockDio(Map<String, dynamic> responses, List<_RecordedCall> calls) {
  final dio = Dio(BaseOptions(baseUrl: 'http://localhost'));
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        calls.add(
          _RecordedCall(
            options.path,
            Map<String, dynamic>.from(options.queryParameters),
          ),
        );
        final payload = responses[options.path];
        handler.resolve(
          Response(
            requestOptions: options,
            statusCode: 200,
            data: payload ?? <String, dynamic>{},
          ),
        );
      },
    ),
  );
  return dio;
}

void main() {
  Widget wrap(Widget child) {
    return MaterialApp(
      theme: AppTheme.darkTheme,
      home: Scaffold(body: SingleChildScrollView(child: child)),
    );
  }

  group('ReportFetchers — кэш overview, отсутствие утечек и параметры', () {
    test('summary + collection_summary бьют сервер ОДИН раз в любом порядке', () async {
      final calls = <_RecordedCall>[];
      final dio = _mockDio({
        '/payment-documents/reports/collection-summary': {
          'unique_accounts': 120,
          'charged': 500000.55,
          'paid': 420000.10,
          'channels_reconciliation': {
            'pd_total_paid': 420000.10,
            'cashier_total': 20000.10,
            'xls_registry_total': 400000.00,
            'unattributed_diff': 0.0,
          },
        },
      }, calls);

      // Порядок 1: summary -> collection_summary (как в defaultSections!)
      final host1 = _TestFetchHost();
      await host1.fetchSection(dio, 'summary');
      await host1.fetchSection(dio, 'collection_summary');
      expect(calls.length, 1);
      expect(calls.first.path, '/payment-documents/reports/collection-summary');
      expect(host1.reportResult['summary'], isA<Map>());
      expect(host1.reportResult['collection_summary'], isA<Map>());
      expect(
        (host1.reportResult['summary'] as Map)['channels_reconciliation'],
        isA<Map>(),
      );

      // Порядок 2: collection_summary -> summary
      calls.clear();
      final host2 = _TestFetchHost();
      await host2.fetchSection(dio, 'collection_summary');
      await host2.fetchSection(dio, 'summary');
      expect(calls.length, 1);
      expect(host2.reportResult['summary'], isA<Map>());
      expect(host2.reportResult['collection_summary'], isA<Map>());

      // После clearReportCaches делается свежий запрос
      host2.clearReportCaches();
      await host2.fetchSection(dio, 'summary');
      expect(calls.length, 2);
    });

    test('производные секции НЕ протекают в reportResult невыбранными родителями', () async {
      final calls = <_RecordedCall>[];
      final dio = _mockDio({
        '/payment-documents/reports/monthly-dynamics': [
          {
            'period': '2026-11-01',
            'period_label': 'Ноя 2026',
            'total_charged': 10000.0,
            'total_paid': 9000.0,
            'collection_current': 90.0,
            'payers_share': 80.0,
            'gross_debt': 5000.0,
            'debt_delta': -1000.0,
          },
          {
            'period': '2026-10-01',
            'period_label': 'Окт 2026',
            'total_charged': 10000.0,
            'total_paid': 8000.0,
            'collection_current': 80.0,
            'payers_share': 70.0,
            'gross_debt': 6000.0,
            'debt_delta': 500.0,
          },
        ],
        '/payment-documents/reports/by-services': [
          {
            'key': 'heating',
            'label': 'Отопление',
            'charged': 10000.0,
            'recalc': -1500.0,
            'paid': 8000.0,
            'debt': 500.0,
          },
        ],
        '/payment-documents/reports/top-locations': [
          {
            'id': 1,
            'name': 'ул. Ленина, 10',
            'unique_accounts': 50,
            'total_charged': 50000.0,
            'total_paid': 45000.0,
            'gross_debt': 12000.0,
            'debtors_count': 10,
            'collection_current': 90.0,
            'payers_share': 85.0,
            'chronic_debt_share': 20.0,
          },
        ],
      }, calls);

      final host = _TestFetchHost();
      await host.fetchSection(dio, 'payment_trend');
      await host.fetchSection(dio, 'recalc_analysis');
      await host.fetchSection(dio, 'location_comparison');

      expect(host.reportResult.containsKey('payment_trend'), isTrue);
      expect(host.reportResult.containsKey('recalc_analysis'), isTrue);
      expect(host.reportResult.containsKey('location_comparison'), isTrue);

      // Родители НЕ должны попасть в reportResult!
      expect(host.reportResult.containsKey('monthly_dynamics'), isFalse);
      expect(host.reportResult.containsKey('by_services'), isFalse);
      expect(host.reportResult.containsKey('top_houses'), isFalse);

      // Но лежат в auxData и не бьют сервер повторно, если родителя потом всё же запросят
      expect(host.auxData['monthly_dynamics'], isA<List>());
      expect(host.auxData['by_services'], isA<List>());
      expect(host.auxData['top_houses'], isA<List>());
      expect(calls.length, 3);

      await host.fetchSection(dio, 'by_services');
      expect(calls.length, 3); // взято из auxData без нового HTTP-запроса
      expect(host.reportResult.containsKey('by_services'), isTrue);
    });

    test('передаёт пороги суда, source и period_from/period_to и ограничивает best-payers <= 200', () async {
      final calls = <_RecordedCall>[];
      final dio = _mockDio({
        '/payment-documents/reports/debtors': {'items': []},
        '/payment-documents/reports/debt-aging': {'aging_groups': []},
        '/payment-documents/reports/payments-register': {'rows': []},
        '/payment-documents/reports/payment-structure': {'buckets': []},
        '/payment-documents/reports/top-payments': [],
        '/payment-documents/reports/best-payers': [],
      }, calls);

      final host = _TestFetchHost(
        periodFrom: '2026-01-01',
        periodTo: '2026-11-01',
        selectedLocationId: 7,
        topN: 350,
        debtThreshold: 500.0,
        paymentSource: 'xls',
        courtMinDebt: 15000.0,
        courtMinMonths: 6,
        onlyOverdue: false,
      );

      await host.fetchSection(dio, 'top_debtors');
      await host.fetchSection(dio, 'debt_aging');
      await host.fetchSection(dio, 'payments_register');
      await host.fetchSection(dio, 'payment_structure');
      await host.fetchSection(dio, 'last_payments');
      await host.fetchSection(dio, 'best_payers');

      final debtorsCall = calls.firstWhere((c) => c.path.endsWith('/debtors'));
      expect(debtorsCall.queryParameters['min_debt'], 500.0);
      expect(debtorsCall.queryParameters['court_min_debt'], 15000.0);
      expect(debtorsCall.queryParameters['court_min_months'], 6);
      expect(debtorsCall.queryParameters['only_overdue'], false);

      final agingCall = calls.firstWhere((c) => c.path.endsWith('/debt-aging'));
      expect(agingCall.queryParameters['court_min_debt'], 15000.0);
      expect(agingCall.queryParameters['court_min_months'], 6);
      expect(agingCall.queryParameters['only_overdue'], false);

      final regCall = calls.firstWhere((c) => c.path.endsWith('/payments-register'));
      expect(regCall.queryParameters['period_from'], '2026-01-01');
      expect(regCall.queryParameters['period_to'], '2026-11-01');
      expect(regCall.queryParameters['source'], 'xls');

      final structCall = calls.firstWhere((c) => c.path.endsWith('/payment-structure'));
      expect(structCall.queryParameters['period_from'], '2026-01-01');
      expect(structCall.queryParameters['period_to'], '2026-11-01');
      expect(structCall.queryParameters['source'], 'xls');

      final topPayCall = calls.firstWhere((c) => c.path.endsWith('/top-payments'));
      expect(topPayCall.queryParameters['source'], 'xls');

      final bestCall = calls.firstWhere((c) => c.path.endsWith('/best-payers'));
      expect(bestCall.queryParameters['limit'], 200);
    });
  });

  group('ReportExporter.exportCsvBytes — все 18 секций, экранирование и selectedSections', () {
    Map<String, dynamic> buildAll18SectionsPayload() => {
      'summary': {
        'unique_accounts': 10,
        'debt_start': 1000.0,
        'total_charged': 500.0,
        'total_recalc': -50.0,
        'balance_adjustment': 12.34,
        'accounts_with_adjustment_count': 2,
        'total_paid': 450.0,
        'total_debt': 1012.34,
        'gross_debt': 1100.0,
        'overdue_debt': 900.0,
        'current_accrual_due': 200.0,
        'is_open_period': true,
        'court_ready_count': 3,
        'court_ready_sum': 25000.50,
        'sid_over_36m_count': 1,
        'sid_over_36m_sum': 7500.25,
        'channels_reconciliation': {
          'pd_total_paid': 450.0,
          'cashier_total': 150.0,
          'xls_registry_total': 250.0,
          'manual_corrections_total': 50.0,
          'unattributed_diff': 0.0,
        },
      },
      'collection_summary': {
        'unique_accounts': 10,
        'debt_start': 1000.0,
        'charged': 500.0,
        'recalc': -50.0,
        'paid': 450.0,
        'balance_adjustment': 12.34,
        'channels_reconciliation': {
          'pd_total_paid': 450.0,
          'cashier_total': 150.0,
          'xls_registry_total': 250.0,
          'manual_corrections_total': 50.0,
          'unattributed_diff': 0.0,
        },
      },
      'top_houses': [
        {'name': 'Дом; "А"\nкорп.1', 'unique_accounts': 10, 'total_charged': 500.0, 'total_paid': 400.0, 'gross_debt': 100.55},
      ],
      'top_debtors': [
        {
          'fio': 'Должников; "Пётр"',
          'address': 'д.1; кв.2',
          'account_number': 'LS-01',
          'oldest_unpaid_label': 'янв 2021',
          'oldest_debt_age_months': 48,
          'unpaid_streak': 2,
          'never_paid': false,
          'token_payment': true,
          'last_paid_label': 'ноя 2026',
          'overdue_debt': 18500.40,
          'sid_over_36m_debt': 4200.10,
          'court_order_ready': true,
          'total_debt_end': 19000.40,
        },
      ],
      'last_payments': [
        {
          'fio': 'Оплатов; "Иван"',
          'location_name': 'Дом; 1',
          'address': 'кв. "5"',
          'account_number': 'LS-02',
          'period_date': '2026-11-01',
          'payment_date': '2026-11-15',
          'total_paid': 3200.55,
          'paid_current': 1200.00,
          'paid_old_debt': 1500.55,
          'paid_advance': 500.00,
          'total_debt_end': -500.00,
        },
      ],
      'monthly_dynamics': [
        {
          'period': '2026-11-01',
          'period_label': 'Ноя; 2026',
          'is_open_period': true,
          'count': 10,
          'total_debt_start': 1000.0,
          'total_charged': 500.25,
          'total_recalc': -10.50,
          'balance_adjustment': 5.15,
          'total_paid': 400.75,
          'total_debt': 1094.15,
          'debt_delta': 94.15,
        },
      ],
      'by_services': [
        {'label': 'Услуга; "Доп"', 'debt_start': 100.0, 'charged': 200.50, 'recalc': -20.0, 'balance_adjustment': 1.25, 'paid': 180.0, 'debt': 101.75},
      ],
      'overpayments': [
        {'fio': 'Авансов; "А"', 'location_name': 'Дом; 2', 'address': 'кв. 3', 'account_number': 'LS-03', 'total_debt_end': -99.996},
      ],
      'best_payers': [
        {'fio': 'Лучший; "Б"', 'location_name': 'Дом; 3', 'address': 'кв. 4', 'account_number': 'LS-04', 'total_paid_all_time': 12345.67, 'paid_months': 12, 'total_months': 12, 'regularity_pct': 100.0},
      ],
      'payment_trend': [
        {'period_label': 'Ноя; 2026', 'collection': 85.5, 'delta': 2.3, 'payers_share': 78.1, 'debt_delta': -1234.56},
      ],
      'recalc_analysis': [
        {'label': 'Перерасчёт; "Тест"', 'charged': 1000.0, 'recalc': -250.55, 'recalc_ratio': 25.1, 'is_anomaly': true},
      ],
      'debt_aging': {
        'court_ready_count': 4,
        'court_ready_sum': 40000.80,
        'sid_over_36m_count': 2,
        'sid_over_36m_sum': 9500.20,
        'is_open_period': true,
        'overdue_debt_total': 50000.00,
        'current_accrual_due_total': 1000.00,
        'token_payers_count': 1,
        'aging_groups': [
          {'label': 'Группа; "12+"', 'count': 4, 'total': 40000.80, 'share_of_debt': 80.0},
        ],
        'discipline_segments': [
          {'label': 'Сегмент; "Хроник"', 'count': 4, 'share_of_accounts': 40.0, 'debt': 40000.80},
        ],
      },
      'debt_distribution': {
        'groups': [
          {'label': 'Группа; "5k+"', 'count': 3, 'total': 15000.25},
        ],
        'zero_balance_count': 5,
        'overpaid_count': 2,
        'overpaid_total': 600.40,
      },
      'location_comparison': [
        {'name': 'Сравн; "Дом"', 'count': 20, 'collection': 82.4, 'payers_share': 75.0, 'avg_debt': 1234.56, 'debtors_pct': 30.0, 'chronic_debt_share': 45.0},
      ],
      'cashier_shift': {
        'date': '2026-11-30',
        'total': 5000.50,
        'operations': 5,
        'accounts': 4,
        'average': 1000.10,
        'undone': 1,
        'xls_registry_total': 2500.25,
        'xls_registry_count': 2,
        'by_service': [
          {'label': 'Смена; "Услуга"', 'amount': 5000.50, 'count': 5},
        ],
        'by_cashier': [
          {'cashier': 'Кассир; "К"', 'amount': 5000.50, 'count': 5, 'undone': 1},
        ],
      },
      'cashier_performance': [
        {'cashier': 'Кассир; "Проф"', 'amount': 12000.90, 'count': 10, 'accounts': 8, 'average': 1200.09, 'undone': 0},
      ],
      'payment_structure': {
        'source': 'all',
        'by_channel': {
          'cashier': {'amount': 1000.0, 'count': 2},
          'xls_registry': {'amount': 2000.0, 'count': 3},
        },
        'buckets': [
          {'label': 'Назначение; "Текущее"', 'amount': 3000.0, 'share': 100.0, 'count': 5},
        ],
      },
      'payments_register': {
        'source': 'all',
        'rows': [
          {
            'date': '2026-11-20',
            'time': '10:30',
            'channel_label': 'Реестр XLS/банк',
            'account_number': 'LS-05',
            'fio': 'Реестров; "Р"',
            'service': 'Услуга; "X"',
            'period_from': '2026-11-01',
            'amount': 99.996,
            'cashier': 'Реестр; "2BD9"',
          },
        ],
      },
    };

    test('UTF-8 BOM, корректное экранирование ; и " во ВСЕХ 18 секциях, копейки и новые поля', () async {
      final bytes = await ReportExporter.exportCsvBytes(
        periodLabel: 'Янв; 2026 — Ноя 2026',
        locationName: 'Дом; "Тест"',
        reportResult: buildAll18SectionsPayload(),
      );

      expect(bytes[0], 0xEF);
      expect(bytes[1], 0xBB);
      expect(bytes[2], 0xBF);

      final text = utf8.decode(bytes.sublist(3));
      // Экранирование хедера и всех секций
      expect(text, contains('"Янв; 2026 — Ноя 2026"'));
      expect(text, contains('"Дом; ""Тест"""'));
      expect(text, contains('"Дом; ""А""\nкорп.1"'));
      expect(text, contains('"Должников; ""Пётр"""'));
      expect(text, contains('"Оплатов; ""Иван"""'));
      expect(text, contains('"Ноя; 2026"'));
      expect(text, contains('"Услуга; ""Доп"""'));
      expect(text, contains('"Авансов; ""А"""'));
      expect(text, contains('"Лучший; ""Б"""'));
      expect(text, contains('"Перерасчёт; ""Тест"""'));
      expect(text, contains('"Группа; ""12+"""'));
      expect(text, contains('"Сегмент; ""Хроник"""'));
      expect(text, contains('"Группа; ""5k+"""'));
      expect(text, contains('"Сравн; ""Дом"""'));
      expect(text, contains('"Смена; ""Услуга"""'));
      expect(text, contains('"Кассир; ""К"""'));
      expect(text, contains('"Кассир; ""Проф"""'));
      expect(text, contains('"Назначение; ""Текущее"""'));
      expect(text, contains('"Реестров; ""Р"""'));

      // Исправленные поля: oldest_debt_age_months (48, не unpaid_streak=2), pd_total_paid, manual_corrections, динамический заголовок payment_structure, округление 99.996 -> 100.00
      expect(text, contains(';янв 2021;48;нет;ДА;'));
      expect(text, contains('Канал: Поступило в ПД всего;450.0'));
      expect(text, contains('Канал: Ручные правки;50.0'));
      expect(text, contains('=== СТРУКТУРА ПОСТУПЛЕНИЙ (Все поступления (Касса + Реестр XLS)) ==='));
      expect(text, isNot(contains('СТРУКТУРА ПОСТУПЛЕНИЙ (КАССА)')));
      expect(text, contains(';100.00;')); // 99.996 -> 100.00
      expect(text, contains('Нулевой баланс;5;0.00'));
      expect(text, contains('Переплаты (авансы);2;600.40'));
    });

    test('selectedSections строго фильтрует выгружаемые секции без утечек', () async {
      final bytes = await ReportExporter.exportCsvBytes(
        periodLabel: 'Ноя 2026',
        locationName: 'Все дома',
        reportResult: buildAll18SectionsPayload(),
        selectedSections: {'recalc_analysis', 'location_comparison'},
      );
      final text = utf8.decode(bytes.sublist(3));
      expect(text, contains('=== ПЕРЕРАСЧЁТЫ ==='));
      expect(text, contains('=== СРАВНЕНИЕ ДОМОВ ==='));
      // Невыбранные секции отсутствуют
      expect(text, isNot(contains('=== ПО УСЛУГАМ ===')));
      expect(text, isNot(contains('=== ТОП ДОМОВ ===')));
      expect(text, isNot(contains('=== ОБЩАЯ СВОДКА ===')));
      expect(text, isNot(contains('=== СОБИРАЕМОСТЬ (ДЕТАЛЬНО) ===')));
    });
  });

  group('Виджеты секций — юрист, бухгалтер, клики и копейки', () {
    testWidgets('DebtAgingSection показывает блок СИД/суд, пороги, token_payers и вызывает onBucketTap / onSegmentTap',
        (tester) async {
      String? tappedBucket;
      String? tappedSegment;

      await tester.pumpWidget(
        wrap(
          DebtAgingSection(
            data: const {
              'total_accounts': 100,
              'total_debtors': 40,
              'gross_debt': 500000.996,
              'court_min_debt': 10000.0,
              'court_min_months': 4,
              'court_ready_count': 12,
              'court_ready_sum': 320000.50,
              'sid_over_36m_count': 5,
              'sid_over_36m_sum': 95000.75,
              'token_payers_count': 3,
              'aging_groups': [
                {
                  'key': '12_plus',
                  'label': '12+ месяцев',
                  'hint': 'Кандидаты в суд',
                  'count': 12,
                  'total': 320000.50,
                  'share_of_debt': 64.0,
                },
              ],
              'discipline_segments': [
                {
                  'key': 'chronic',
                  'label': 'Хроники (6–11 мес.)',
                  'count': 8,
                  'share_of_accounts': 8.0,
                  'debt': 80000.25,
                },
              ],
            },
            onBucketTap: (k, l) => tappedBucket = '$k:$l',
            onSegmentTap: (k, l) => tappedSegment = '$k:$l',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Судебный конвейер и риск потери денег (СИД 3 года)'), findsOneWidget);
      expect(find.textContaining('долг ≥ 10\u00A0000.00 ₽ и просрочка ≥ 4 мес.'), findsOneWidget);
      expect(find.textContaining('Готово на судебный приказ: 12 ЛС — 320\u00A0000.50 ₽'), findsOneWidget);
      expect(find.textContaining('Риск сгорания по СИД (>36 мес.): 5 ЛС — 95\u00A0000.75 ₽'), findsOneWidget);
      expect(find.textContaining('Символические оплаты (долг растёт): 3 ЛС'), findsOneWidget);
      expect(find.textContaining('500\u00A0001.00 ₽'), findsOneWidget); // 500000.996 -> 500 001.00
      expect(find.text('Нажмите для просмотра платежей'), findsOneWidget);
      expect(find.text('Платежи'), findsAtLeastNWidgets(2));

      await tester.tap(find.text('12+ месяцев'));
      await tester.pumpAndSettle();
      expect(tappedBucket, '12_plus:12+ месяцев');

      await tester.tap(find.text('Хроники (6–11 мес.)'));
      await tester.pumpAndSettle();
      expect(tappedSegment, 'chronic:Хроники (6–11 мес.)');
    });

    testWidgets('CollectionSummarySection показывает сверку с pd_total_paid, ручными правками, раскрываемый balance_adjustment и корректно форматирует 99.996 -> 100.00 ₽',
        (tester) async {
      Map<String, dynamic>? tappedAdjAccount;

      await tester.pumpWidget(
        wrap(
          CollectionSummarySection(
            data: const {
              'unique_accounts': 20,
              'charged': 99.996,
              'paid': 2526212.55,
              'gross_debt': 10000.00,
              'balance_adjustment': 502.35,
              'accounts_with_adjustment_count': 1,
              'adjustment_accounts': [
                {
                  'doc_id': 777,
                  'account_id': 55,
                  'account_number': 'LS-777',
                  'fio': 'Разрывов Р.Р.',
                  'address': 'ул. Мира, д. 5, кв. 12',
                  'adjustment': 502.35,
                  'months': [
                    {
                      'period': '2026-06-01',
                      'period_label': 'Июн 2026',
                      'delta': 502.35,
                      'kind': 'inter_month',
                    },
                  ],
                },
              ],
              'channels_reconciliation': {
                'pd_total_paid': 2526212.55,
                'cashier_total': 4248.00,
                'cashier_count': 14,
                'xls_registry_total': 2520964.55,
                'xls_registry_count': 563,
                'manual_corrections_total': 1000.00,
                'manual_corrections_count': 2,
                'unattributed_diff': 0.0,
              },
            },
            onPersonTap: (acc) => tappedAdjAccount = acc,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Проверка округления 99.996 -> 100.00 ₽ (без бага "99,100 ₽"!)
      expect(find.text('100.00 ₽'), findsOneWidget);
      expect(find.textContaining('99,100'), findsNothing);

      // Сверка каналов оплат
      expect(find.text('Сверка каналов поступлений'), findsOneWidget);
      expect(find.text('Поступило в ПД всего'), findsOneWidget);
      expect(find.text('Касса Pulse (14 оп.)'), findsOneWidget);
      expect(find.text('Реестры XLS/банк (563 плат.)'), findsOneWidget);
      expect(find.text('Ручные правки (2 оп.)'), findsOneWidget);
      expect(find.text('Сходится'), findsOneWidget);

      // Раскрываемый список разрывов сальдо
      expect(find.text('Корр. стыка сальдо (1 ЛС)'), findsOneWidget);
      expect(find.text('Разрывов Р.Р.'), findsNothing);
      await tester.tap(find.text('Корр. стыка сальдо (1 ЛС)'));
      await tester.pumpAndSettle();

      expect(find.text('Разрывов Р.Р.'), findsOneWidget);
      expect(find.textContaining('ул. Мира, д. 5, кв. 12'), findsOneWidget);
      expect(find.textContaining('Июн 2026: +502.35 ₽ (стык)'), findsOneWidget);

      await tester.tap(find.text('Разрывов Р.Р.'));
      await tester.pumpAndSettle();
      expect(tappedAdjAccount?['doc_id'], 777);
    });

    testWidgets('PaymentsRegisterSection фильтрует поиск, кликается по doc_id и переключает источник',
        (tester) async {
      Map<String, dynamic>? tappedRow;
      String? newSource;

      await tester.pumpWidget(
        wrap(
          PaymentsRegisterSection(
            data: const {
              'source': 'all',
              'total': 3500.50,
              'count': 2,
              'rows': [
                {
                  'id': -99,
                  'doc_id': 405,
                  'channel': 'xls_registry',
                  'channel_label': 'Реестр XLS/банк',
                  'date': '2026-11-15',
                  'account_number': 'LS-405',
                  'fio': 'Сидоров С.С.',
                  'address': 'д. 10, кв. 1',
                  'service': 'Отопление',
                  'amount': 2000.50,
                  'cashier': 'Реестр (2BD9)',
                },
                {
                  'id': 88,
                  'doc_id': 406,
                  'channel': 'cashier',
                  'channel_label': 'Касса',
                  'date': '2026-11-16',
                  'account_number': 'LS-406',
                  'fio': 'Петрова П.П.',
                  'address': 'д. 10, кв. 2',
                  'service': 'Отопление',
                  'amount': 1500.00,
                  'cashier': 'Кассир 1',
                },
              ],
            },
            searchQuery: 'Сидоров',
            activeSource: 'all',
            onPersonTap: (r) => tappedRow = r,
            onSourceChanged: (s) => newSource = s,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Поиск отфильтровал Петрову
      expect(find.textContaining('Сидоров С.С.'), findsOneWidget);
      expect(find.textContaining('Петрова П.П.'), findsNothing);

      // Клик передаёт строку с doc_id = 405 (не id = -99)
      await tester.tap(find.textContaining('Сидоров С.С.'));
      await tester.pumpAndSettle();
      expect(tappedRow?['doc_id'], 405);

      // Inline-переключатель источника
      await tester.tap(find.text('Касса'));
      await tester.pumpAndSettle();
      expect(newSource, 'cashier');
    });

    testWidgets('PaymentStructureSection показывает by_channel и переключатель источника',
        (tester) async {
      String? changedSrc;
      await tester.pumpWidget(
        wrap(
          PaymentStructureSection(
            data: const {
              'source': 'all',
              'total': 5000.0,
              'by_channel': {
                'cashier': {'amount': 1000.0, 'count': 2},
                'xls_registry': {'amount': 4000.0, 'count': 6},
              },
              'buckets': [
                {'key': 'current', 'label': 'Текущие начисления', 'amount': 5000.0, 'share': 100.0, 'count': 8},
              ],
            },
            activeSource: 'all',
            onSourceChanged: (s) => changedSrc = s,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Касса: 1\u00A0000.00 ₽ (2)'), findsOneWidget);
      expect(find.textContaining('XLS/банк: 4\u00A0000.00 ₽ (6)'), findsOneWidget);

      await tester.tap(find.text('Реестр XLS'));
      await tester.pumpAndSettle();
      expect(changedSrc, 'xls');
    });

    testWidgets('ExecutiveInsightsCard показывает СИД >36м, суд, разрыв сальдо и открытый период с копейками',
        (tester) async {
      await tester.pumpWidget(
        wrap(
          const ExecutiveInsightsCard(
            reportResult: {
              'collection_summary': {
                'unique_accounts': 10,
                'paid_accounts': 5,
                'payers_share': 50.0,
                'collection_current': 60.0,
                'is_open_period': true,
                'overdue_debt': 12345.67,
                'current_accrual_due': 2345.89,
                'balance_adjustment': 450.25,
                'accounts_with_adjustment_count': 3,
                'court_ready_count': 4,
                'court_ready_sum': 98000.10,
                'sid_over_36m_count': 2,
                'sid_over_36m_sum': 15500.40,
              },
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Открытый расчётный период'), findsOneWidget);
      expect(find.textContaining('12\u00A0345.67 ₽'), findsOneWidget);
      expect(find.textContaining('разрыв стыка сальдо на +450.25 ₽'), findsOneWidget);
      expect(find.textContaining('Готово на судебный приказ: 4 ЛС на сумму 98\u00A0000.10 ₽'), findsOneWidget);
      expect(find.textContaining('Риск сгорания по СИД (>36 мес.): 2 ЛС — 15\u00A0500.40 ₽'), findsOneWidget);
    });

    testWidgets('ExecutiveInsightsCard и CSV сохраняют ±0.01 ₽ и взаимогасящиеся расхождения сальдо',
        (tester) async {
      await tester.pumpWidget(
        wrap(
          const ExecutiveInsightsCard(
            reportResult: {
              'collection_summary': {
                'unique_accounts': 2,
                'balance_adjustment': 0.01,
                'accounts_with_adjustment_count': 1,
              },
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('разрыв стыка сальдо на +0.01 ₽'), findsOneWidget);

      final csvBytes = await ReportExporter.exportCsvBytes(
        periodLabel: 'Ноя 2026',
        locationName: 'Все дома',
        reportResult: {
          'summary': {
            'unique_accounts': 2,
            'balance_adjustment': 0.0,
            'accounts_with_adjustment_count': 2,
          },
          'collection_summary': {
            'unique_accounts': 2,
            'balance_adjustment': 0.0,
            'accounts_with_adjustment_count': 2,
          },
        },
      );
      final csv = utf8.decode(csvBytes.sublist(3));
      expect(csv, contains('Корр. сальдо;0.0'));
      expect(csv, contains('ЛС с корр. сальдо;2'));
    });

    testWidgets('AgingBucketPaymentsSheet показывает жильцов корзины и платежи конкретных выбранных жильцов',
        (tester) async {
      final paymentQueries = <Map<String, dynamic>>[];
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (options.path == '/payment-documents/reports/debtors') {
              return handler.resolve(Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'is_open_period': false,
                  'items': [
                    {
                      'id': 501,
                      'account_id': 11,
                      'account_number': '001011',
                      'fio': 'Частичный И.И.',
                      'address': 'ул. Ленина, д. 1, кв. 11',
                      'total_debt_end': 3500.50,
                      'overdue_debt': 3500.50,
                      'total_paid': 1200.00,
                      'last_paid_label': 'Ноябрь 2026',
                      'oldest_unpaid_label': 'Авг 2026',
                    },
                    {
                      'id': 502,
                      'account_id': 22,
                      'account_number': '001022',
                      'fio': 'Соседов П.П.',
                      'address': 'ул. Ленина, д. 1, кв. 22',
                      'total_debt_end': 4200.00,
                      'overdue_debt': 4200.00,
                      'total_paid': 800.00,
                      'last_paid_label': 'Ноябрь 2026',
                      'oldest_unpaid_label': 'Сен 2026',
                    },
                  ],
                },
              ));
            }
            if (options.path == '/payment-documents/reports/payments-register') {
              paymentQueries.add(Map<String, dynamic>.from(options.queryParameters));
              final idsStr = options.queryParameters['account_ids']?.toString() ?? '';
              final allItems = [
                {
                  'id': 1,
                  'doc_id': 501,
                  'account_id': 11,
                  'account_number': '001011',
                  'fio': 'Частичный И.И.',
                  'address': 'ул. Ленина, д. 1, кв. 11',
                  'amount': 1200.00,
                  'date': '2026-11-15',
                  'channel': 'cashier',
                  'channel_label': 'Касса',
                  'service': 'Техобслуживание',
                  'period_from': '2026-11-01',
                },
                {
                  'id': -2,
                  'doc_id': 502,
                  'account_id': 22,
                  'account_number': '001022',
                  'fio': 'Соседов П.П.',
                  'address': 'ул. Ленина, д. 1, кв. 22',
                  'amount': 800.00,
                  'date': '2026-11-10',
                  'channel': 'xls_registry',
                  'channel_label': 'Реестр XLS/банк',
                  'service': 'Техобслуживание',
                  'period_from': '2026-11-01',
                },
              ];
              final allowed = idsStr.split(',').where((e) => e.isNotEmpty).map(int.parse).toSet();
              final filtered = allItems.where((it) => allowed.contains(it['account_id'])).toList();
              final total = filtered.fold<double>(0, (s, it) => s + (it['amount'] as num).toDouble());
              return handler.resolve(Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'total': total,
                  'count': filtered.length,
                  'truncated': false,
                  'by_channel': {
                    'cashier': {'amount': filtered.where((e) => e['channel'] == 'cashier').fold<double>(0, (s, e) => s + (e['amount'] as num).toDouble())},
                    'xls_registry': {'amount': filtered.where((e) => e['channel'] == 'xls_registry').fold<double>(0, (s, e) => s + (e['amount'] as num).toDouble())},
                  },
                  'rows': filtered,
                },
              ));
            }
            return handler.resolve(Response(requestOptions: options, statusCode: 200, data: {}));
          },
        ),
      );

      int? openedDocId;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: Scaffold(
              body: AgingBucketPaymentsSheet(
                dio: dio,
                title: 'Гасят частями',
                agingBucket: 'paying_partial',
                periodDate: '2026-11-01',
                onOpenAccountDoc: (id) => openedDocId = id,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Показаны оба жильца корзины и прелоаднуты их платежи (2)
      expect(find.text('Жильцы (2)'), findsOneWidget);
      expect(find.text('Платежи (2)'), findsOneWidget);
      expect(find.text('Частичный И.И.'), findsOneWidget);
      expect(find.text('Соседов П.П.'), findsOneWidget);
      expect(paymentQueries.first['account_ids'], '11,22');

      // Клик на кнопку «Платежи жильца» у первого жильца -> запрос только для account_ids=11
      await tester.tap(find.text('Платежи жильца').first);
      await tester.pumpAndSettle();

      expect(paymentQueries.last['account_ids'], '11');
      expect(find.text('+1\u00A0200.00 ₽'), findsOneWidget);
      expect(find.text('+800.00 ₽'), findsNothing);

      // Клик по платежу открывает карточку ЛС (docId=501)
      await tester.tap(find.text('+1\u00A0200.00 ₽'));
      await tester.pumpAndSettle();
      expect(openedDocId, 501);
    });
  });
}
