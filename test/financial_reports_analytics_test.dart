import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/screens/benefits_screen.dart';
import 'package:teploservice_flutter/screens/reports/report_export.dart';
import 'package:teploservice_flutter/screens/reports/report_models.dart';
import 'package:teploservice_flutter/screens/reports/report_sections/report_sections.dart';
import 'package:teploservice_flutter/screens/reports/report_utils.dart';
import 'package:teploservice_flutter/screens/reports_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';

void main() {
  Widget wrap(Widget child) {
    return MaterialApp(
      theme: AppTheme.darkTheme,
      home: Scaffold(body: SingleChildScrollView(child: child)),
    );
  }

  testWidgets('DynamicsSection показывает честную текущую собираемость, охват и хроников вместо 238%',
      (tester) async {
    await tester.pumpWidget(
      wrap(
        const DynamicsSection(
          periods: [
            {
              'period': '2026-07-01',
              'period_label': 'Июль 2026',
              'count': 4,
              'total_charged': 4000.0,
              'total_paid': 9500.0,
              'total_recalc': 0.0,
              'total_debt': 11500.0,
              'gross_debt': 12500.0,
              'debt_delta': -5500.0,
              'collection_current': 62.5,
              'cashflow_ratio': 237.5,
              'paid_accounts': 3,
              'unpaid_accounts': 1,
              'payers_share': 75.0,
              'paid_current': 2500.0,
              'paid_old_debt': 6000.0,
              'paid_advance': 1000.0,
              'repeat_payers': 1,
              'returned_payers': 2,
              'chronic_debtors_count': 1,
              'chronic_debt_sum': 7000.0,
              'chronic_debt_share': 56.0,
            },
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Июль 2026'), findsOneWidget);
    expect(find.textContaining('Тек. сбор: 62.5%'), findsOneWidget);
    expect(find.textContaining('Платили: 3/4 (75%)'), findsOneWidget);
    expect(find.textContaining('Поступ./Нач.: 238%'), findsOneWidget);
    expect(find.textContaining('Хронический долг · 1 ЛС'), findsOneWidget);
    expect(find.textContaining('пост. 1 · верн. 2'), findsOneWidget);
  });

  testWidgets('SummarySection отображает баланс, текущую собираемость, охват и хроников',
      (tester) async {
    await tester.pumpWidget(
      wrap(
        const SummarySection(
          data: {
            'unique_accounts': 4,
            'debt_start': 17000.0,
            'total_charged': 4000.0,
            'total_recalc': 0.0,
            'total_paid': 9500.0,
            'total_debt': 11500.0,
            'gross_debt': 12500.0,
            'total_overpayment': 1000.0,
            'debt_delta': -5500.0,
            'debtors_count': 2,
            'overpaid_count': 1,
            'paid_accounts': 3,
            'unpaid_accounts': 1,
            'payers_share': 75.0,
            'paid_current': 2500.0,
            'paid_old_debt': 6000.0,
            'paid_advance': 1000.0,
            'collection_current': 62.5,
            'cashflow_ratio': 237.5,
            'chronic_debtors_count': 1,
            'chronic_debt_sum': 7000.0,
            'chronic_debt_share': 56.0,
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('62.5%'), findsOneWidget);
    expect(find.text('75.0%'), findsOneWidget);
    expect(find.text('237.5%'), findsOneWidget);
    expect(find.textContaining('3 из 4 ЛС платили'), findsOneWidget);
    expect(find.textContaining('Хронический долг · 1 ЛС'), findsOneWidget);
  });

  testWidgets('DebtAgingSection отображает Парето, сроки неоплаты и сегменты дисциплины',
      (tester) async {
    await tester.pumpWidget(
      wrap(
        const DebtAgingSection(
          data: {
            'total_accounts': 4,
            'total_debtors': 2,
            'gross_debt': 12500.0,
            'chronic_debtors_count': 1,
            'chronic_debt_sum': 7000.0,
            'chronic_debt_share': 56.0,
            'pareto': {
              'top10_count': 1,
              'top10_debt': 7000.0,
              'top10_share_pct': 56.0,
            },
            'aging_groups': [
              {
                'key': 'paying_partial',
                'label': 'Гасят частями',
                'hint': 'Внесли оплату в периоде',
                'count': 1,
                'total': 5500.0,
                'share_of_debt': 44.0,
              },
              {
                'key': 'never_paid',
                'label': 'Никогда не платили',
                'hint': 'Ни одной оплаты за всю историю',
                'count': 1,
                'total': 7000.0,
                'share_of_debt': 56.0,
              },
            ],
            'discipline_segments': [
              {
                'key': 'regular',
                'label': 'Без долга / аванс',
                'count': 2,
                'share_of_accounts': 50.0,
                'debt': 0.0,
              },
              {
                'key': 'hardcore',
                'label': 'Безнадёжные (12+ / никогда)',
                'count': 1,
                'share_of_accounts': 25.0,
                'debt': 7000.0,
              },
            ],
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Концентрация (Парето): топ-10% должников (1 ЛС)'), findsOneWidget);
    expect(find.text('Никогда не платили'), findsOneWidget);
    expect(find.text('Гасят частями'), findsOneWidget);
    expect(find.text('Без долга / аванс'), findsOneWidget);
  });

  testWidgets('TopDebtorsSection и BestPayersSection показывают реальную дисциплину',
      (tester) async {
    await tester.pumpWidget(
      wrap(
        const Column(
          children: [
            TopDebtorsSection(
              items: [
                {
                  'fio': 'Хроников Х.Х.',
                  'address': 'ул. Тест, кв. 3',
                  'account_number': 'LS-3',
                  'total_debt_end': 7000.0,
                  'total_charged': 1000.0,
                  'total_paid': 0.0,
                  'unpaid_streak': 7,
                  'never_paid': true,
                  'debt_in_months': 7.0,
                  'last_paid_label': 'Нет оплат',
                  'aging_bucket': 'never_paid',
                },
              ],
            ),
            BestPayersSection(
              items: [
                {
                  'fio': 'Регуляров Р.Р.',
                  'location_name': 'ул. Тест, 1',
                  'address': 'кв. 1',
                  'account_number': 'LS-1',
                  'total_paid': 1000.0,
                  'total_paid_all_time': 7000.0,
                  'total_debt_end': 0.0,
                  'paid_months': 7,
                  'total_months': 7,
                  'regularity_pct': 100.0,
                },
              ],
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Никогда не платил'), findsOneWidget);
    expect(find.textContaining('7.0 мес. начисл.'), findsOneWidget);
    expect(find.textContaining('Посл. оплата: Нет оплат'), findsOneWidget);
    expect(find.text('100%'), findsOneWidget);
    expect(find.text('7/7 мес.'), findsOneWidget);
  });

  testWidgets('ExecutiveInsightsCard объясняет >100% приток, хроников и Парето простым языком',
      (tester) async {
    await tester.pumpWidget(
      wrap(
        const ExecutiveInsightsCard(
          reportResult: {
            'summary': {
              'unique_accounts': 10,
              'paid_accounts': 4,
              'payers_share': 40.0,
              'collection_current': 45.0,
              'cashflow_ratio': 210.0,
              'paid_old_debt': 12000.0,
              'paid_advance': 3000.0,
              'debt_delta': -5000.0,
              'chronic_debtors_count': 4,
              'chronic_debt_sum': 80000.0,
              'chronic_debt_share': 68.0,
            },
            'debt_aging': {
              'pareto': {
                'top10_count': 1,
                'top10_debt': 55000.0,
                'top10_share_pct': 52.0,
              },
            },
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Коротко о главном'), findsOneWidget);
    expect(find.textContaining('Приток к начислениям 210%'), findsOneWidget);
    expect(find.textContaining('4 ЛС с хроническим долгом приходится 68% долга'), findsOneWidget);
    expect(find.textContaining('топ-10% самых крупных должников'), findsOneWidget);
  });

  testWidgets('showFinanceGlossarySheet открывает словарь терминов «Как читать отчёты»',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
          body: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () => showFinanceGlossarySheet(ctx),
              child: const Text('Словарь'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Словарь'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Текущая собираемость'), findsOneWidget);
    expect(find.textContaining('Охват плательщиков'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.textContaining('Валовой долг vs Чистое сальдо'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.textContaining('Валовой долг vs Чистое сальдо'), findsOneWidget);
  });

  testWidgets('PaymentsSection, OverpaymentsSection и RecalcSection показывают честные расшифровки',
      (tester) async {
    await tester.pumpWidget(
      wrap(
        const Column(
          children: [
            PaymentsSection(
              items: [
                {
                  'fio': 'Авансов А.А.',
                  'address': 'ул. Тест, кв. 2',
                  'account_number': 'LS-2',
                  'total_debt_start': 6000.0,
                  'total_charged': 1000.0,
                  'total_paid': 8000.0,
                  'total_debt_end': -1000.0,
                },
              ],
            ),
            OverpaymentsSection(
              items: [
                {
                  'fio': 'Авансов А.А.',
                  'address': 'ул. Тест, кв. 2',
                  'account_number': 'LS-2',
                  'total_charged': 1000.0,
                  'total_debt_end': -3000.0,
                },
              ],
            ),
            RecalcSection(
              items: [
                {
                  'label': 'Отопление',
                  'charged': 10000.0,
                  'recalc': -2000.0,
                  'recalc_ratio': 20.0,
                  'is_anomaly': true,
                },
                {
                  'label': 'ГВС',
                  'charged': 5000.0,
                  'recalc': 500.0,
                  'recalc_ratio': 10.0,
                  'is_anomaly': false,
                },
              ],
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Крупнейшие оплаты периода'), findsOneWidget);
    expect(find.text('долг + аванс'), findsOneWidget);
    expect(find.text('≈ 3.0 мес. вперёд'), findsOneWidget);
    expect(find.text('Анализ перерасчётов'), findsOneWidget);
    expect(find.textContaining('Снято/скидки'), findsOneWidget);
    expect(find.textContaining('Выше 10% от начислений'), findsOneWidget);
  });

  test('pickDefaultReportPeriod работает с реальным ключом period и fallback period_date', () {
    // Реальный контракт бэкенда /tariffs/billing-periods: ключ "period"
    final backendPeriods = [
      {'period': '2026-12-01', 'is_closed': false, 'total_paid': 0.0},
      {'period': '2026-11-01', 'is_closed': true, 'total_paid': 150000.0},
      {'period': '2026-10-01', 'is_closed': true, 'total_paid': 140000.0},
    ];
    expect(pickDefaultReportPeriod(backendPeriods), '2026-11-01');

    // Совместимость с ключом "period_date"
    final legacyPeriods = [
      {'period_date': '2026-12-01', 'is_closed': false, 'total_paid': 0.0},
      {'period_date': '2026-11-01', 'is_closed': true, 'total_paid': 150000.0},
    ];
    expect(pickDefaultReportPeriod(legacyPeriods), '2026-11-01');

    // Если в открытом месяце уже пошли реальные оплаты — оставляем его!
    final activeOpen = [
      {'period': '2026-12-01', 'is_closed': false, 'total_paid': 5000.0},
      {'period': '2026-11-01', 'is_closed': true, 'total_paid': 150000.0},
    ];
    expect(pickDefaultReportPeriod(activeOpen), '2026-12-01');
  });

  test('classifyReceiptStatus покрывает все 6 статусов, включая partial и recalc (+/−)', () {
    // 1. Отрицательное сальдо -> overpaid
    expect(classifyReceiptStatus({'total_debt_end': -150.0, 'total_paid': 0.0}), 'overpaid');
    // 2. Закрыто за счёт аванса (paid == 0, debt_end == 0) -> paid (не unpaid!)
    expect(classifyReceiptStatus({'total_debt_end': 0.0, 'total_paid': 0.0, 'total_charged': 500.0}), 'paid');
    // 3. Оплатил текущий месяц полностью, но остался старый долг -> paid_with_debt
    expect(
      classifyReceiptStatus({
        'total_debt_start': 3000.0,
        'total_charged': 1000.0,
        'total_paid': 1000.0,
        'total_debt_end': 3000.0,
      }),
      'paid_with_debt',
    );
    // 3b. Отрицательный перерасчёт уменьшает netCharge (1000 - 400 = 600) -> paid_with_debt
    expect(
      classifyReceiptStatus({
        'total_debt_start': 3000.0,
        'total_charged': 1000.0,
        'total_recalc': -400.0,
        'total_paid': 600.0,
        'total_debt_end': 3000.0,
      }),
      'paid_with_debt',
    );
    // 4. Частичная оплата (paid < charged + recalc) -> partial
    expect(
      classifyReceiptStatus({
        'total_debt_start': 1000.0,
        'total_charged': 1000.0,
        'total_recalc': 0.0,
        'total_paid': 400.0,
        'total_debt_end': 1600.0,
      }),
      'partial',
    );
    // 4b. Положительный перерасчёт (доначисление 500 -> netCharge 1500, paid 1000) -> partial
    expect(
      classifyReceiptStatus({
        'total_debt_start': 2000.0,
        'total_charged': 1000.0,
        'total_recalc': 500.0,
        'total_paid': 1000.0,
        'total_debt_end': 2500.0,
      }),
      'partial',
    );
    // 5. Открытый месяц, без просрочки (debt_start == 0, paid == 0) -> open_current
    expect(
      classifyReceiptStatus(
        {'total_debt_start': 0.0, 'total_charged': 800.0, 'total_paid': 0.0, 'total_debt_end': 800.0},
        isOpenPeriod: true,
      ),
      'open_current',
    );
    // 6. Обычная просрочка -> unpaid
    expect(
      classifyReceiptStatus(
        {'total_debt_start': 2000.0, 'total_charged': 800.0, 'total_paid': 0.0, 'total_debt_end': 2800.0},
        isOpenPeriod: true,
      ),
      'unpaid',
    );

    // Проверка подписей статусов
    expect(receiptStatusLabel('overpaid'), 'Аванс');
    expect(receiptStatusLabel('paid'), 'Без долга (0 ₽)');
    expect(receiptStatusLabel('paid_with_debt'), 'Тек. опл., есть долг');
    expect(receiptStatusLabel('partial'), 'Частично');
    expect(receiptStatusLabel('open_current'), 'Выставлен счёт');
    expect(receiptStatusLabel('unpaid'), 'Просрочен');
  });

  test('aggregateTurnoverDocsRange сворачивает диапазон месяцев и считает точную корр. сальдо', () {
    final agg = aggregateTurnoverDocsRange([
      {
        'id': 101,
        'account_id': 10,
        'account_number': 'LS-10',
        'fio': 'Иванов И.И.',
        'period_date': '2026-10-01',
        'total_debt_start': 1000.0,
        'total_charged': 500.0,
        'total_recalc': 0.0,
        'total_paid': 200.0,
        'total_debt_end': 1300.0,
      },
      {
        'id': 202,
        'account_id': 10,
        'account_number': 'LS-10',
        'fio': 'Иванов И.И.',
        'period_date': '2026-11-01',
        // Скачок входящего сальдо +50.25 ₽ между месяцами
        'total_debt_start': 1350.25,
        'total_charged': 500.0,
        'total_recalc': -100.0,
        'total_paid': 300.0,
        'total_debt_end': 1450.25,
      },
    ]);

    expect(agg.length, 1);
    final row = agg.first;
    expect(row['id'], 202);
    expect(row['total_debt_start'], 1000.0);
    expect(row['total_charged'], 1000.0);
    expect(row['total_recalc'], -100.0);
    expect(row['total_paid'], 500.0);
    expect(row['total_debt_end'], 1450.25);
    // 1000 + 1000 - 100 - 500 = 1400 -> 1450.25 - 1400 = +50.25
    expect(row['balance_adjustment'], 50.25);
  });

  test('defaultSections не дублирует summary вместе с collection_summary', () {
    final defs = defaultSections();
    expect(defs['summary'], isFalse);
    expect(defs['collection_summary'], isTrue);
    expect(defs['debt_aging'], isTrue);
    expect(defs['top_debtors'], isTrue);
  });

  test('ReportExporter.exportCsvBytes добавляет UTF-8 BOM, экранирует ; и включает каналы + СИД', () async {
    final bytes = await ReportExporter.exportCsvBytes(
      periodLabel: 'Март 2025 — Ноябрь 2026',
      locationName: 'Все дома',
      reportResult: {
        'summary': {
          'chronic_debtors_count': 1,
          'chronic_debt_sum': 300,
        },
        'collection_summary': {
          'unique_accounts': 218,
          'charged': 4049408.40,
          'paid': 2526212.55,
          'chronic_debt_share': 75,
          'balance_adjustment': 50233.47,
          'court_ready_count': 42,
          'court_ready_sum': 1800000.0,
          'sid_over_36m_count': 15,
          'sid_over_36m_sum': 250000.0,
          'channels_reconciliation': {
            'cashier_total': 4248.0,
            'xls_registry_total': 2521964.55,
            'unattributed_diff': 0.0,
          },
        },
        'top_debtors': [
          {
            'fio': 'Иванов; "Семья"',
            'address': 'д. 35, кв. 1',
            'account_number': '00103500100',
            'oldest_unpaid_label': 'фев 2020',
            'unpaid_streak': 21,
            'never_paid': true,
            'last_paid_label': 'Нет оплат',
            'sid_over_36m_debt': 12500.50,
            'court_order_ready': true,
            'total_debt_end': 55000.0,
          },
        ],
        'payments_register': {
          'rows': [
            {
              'date': '2026-11-26',
              'time': '12:00',
              'channel_label': 'Реестр XLS/банк',
              'account_number': '00103500100',
              'fio': 'Петров П.П.',
              'service': 'Техобслуживание',
              'period_from': '2026-11-01',
              'amount': 4248.0,
              'cashier': 'Реестр (BD9GISTO11.Xls)',
            },
          ],
        },
      },
    );

    // Проверяем UTF-8 BOM
    expect(bytes.length, greaterThan(3));
    expect(bytes[0], 0xEF);
    expect(bytes[1], 0xBB);
    expect(bytes[2], 0xBF);

    final csvText = utf8.decode(bytes.sublist(3));
    expect(csvText, contains('ЛС с хроническим долгом;1'));
    expect(csvText, contains('Хронический долг;300'));
    expect(csvText, contains('Доля хронического долга, %;75'));
    expect(csvText, isNot(contains('Хронических (6+ мес.)')));
    expect(csvText, contains('Корр. сальдо;50233.47'));
    expect(csvText, contains('Канал: Реестры XLS/банк;2521964.55'));
    expect(csvText, contains('"Иванов; ""Семья"""'));
    expect(csvText, contains('фев 2020'));
    expect(csvText, contains('Реестр XLS/банк'));
  });

  testWidgets('CollectionSummarySection и DebtAgingSection отображают сверку каналов, суд. приказ и СИД',
      (tester) async {
    await tester.pumpWidget(
      wrap(
        const Column(
          children: [
            CollectionSummarySection(
              data: {
                'unique_accounts': 218,
                'charged': 4049408.40,
                'paid': 2526212.55,
                'gross_debt': 3027352.47,
                'balance_adjustment': 50233.47,
                'accounts_with_adjustment_count': 12,
                'court_ready_count': 42,
                'court_ready_sum': 1800000.0,
                'sid_over_36m_count': 15,
                'sid_over_36m_sum': 250000.0,
                'channels_reconciliation': {
                  'pd_total_paid': 2526212.55,
                  'cashier_total': 4248.0,
                  'xls_registry_total': 2521964.55,
                  'xls_registry_count': 563,
                  'unattributed_diff': 0.0,
                },
              },
            ),
            DebtAgingSection(
              data: {
                'total_accounts': 218,
                'total_debtors': 110,
                'gross_debt': 3027352.47,
                'is_open_period': true,
                'overdue_debt_total': 2825404.47,
                'current_accrual_due_total': 201948.00,
                'court_ready_count': 42,
                'court_ready_sum': 1800000.0,
                'sid_over_36m_count': 15,
                'sid_over_36m_sum': 250000.0,
                'aging_groups': [
                  {
                    'key': '12_plus',
                    'label': '12+ месяцев',
                    'hint': 'Кандидаты в суд',
                    'count': 42,
                    'total': 1800000.0,
                    'share_of_debt': 60.0,
                  },
                ],
              },
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Сверка каналов поступлений'), findsOneWidget);
    expect(find.textContaining('Реестры XLS/банк (563 плат.)'), findsOneWidget);
    expect(find.textContaining('Корр. стыка сальдо (12 ЛС)'), findsOneWidget);
    expect(find.textContaining('Готово на судебный приказ: 42 ЛС'), findsOneWidget);
    expect(find.textContaining('Риск сгорания по СИД (>36 мес.): 15 ЛС'), findsOneWidget);
    expect(find.textContaining('Открытый период: просроченный долг'), findsOneWidget);
  });

  Dio createMockReportsDio({
    List<Map<String, dynamic>>? recordedRequests,
  }) {
    final dio = Dio();
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          recordedRequests?.add({
            'path': options.path,
            'query': Map<String, dynamic>.from(options.queryParameters),
          });
          if (options.path == '/tariffs/billing-periods') {
            return handler.resolve(Response(
              requestOptions: options,
              statusCode: 200,
              data: [
                {'period': '2026-12-01', 'is_closed': false, 'total_paid': 0.0, 'total_charged': 200000.0},
                {'period': '2026-11-01', 'is_closed': true, 'total_paid': 185000.0, 'total_charged': 200000.0},
                {'period': '2026-10-01', 'is_closed': true, 'total_paid': 175000.0, 'total_charged': 200000.0},
              ],
            ));
          }
          if (options.path == '/benefits/summary') {
            return handler.resolve(Response(
              requestOptions: options,
              statusCode: 200,
              data: {
                'total_people': 0,
                'avg_discount_percent': 0.0,
                'total_estimated_discount_rub': 0.0,
                'by_category': [],
                'items': [],
              },
            ));
          }
          if (options.path == '/benefits/categories' || options.path == '/benefits/') {
            return handler.resolve(Response(
              requestOptions: options,
              statusCode: 200,
              data: [],
            ));
          }
          if (options.path == '/payment-documents/reports/monthly-dynamics') {
            return handler.resolve(Response(
              requestOptions: options,
              statusCode: 200,
              data: [
                {
                  'period': '2026-11-01',
                  'period_label': 'Ноябрь 2026',
                  'is_open_period': false,
                  'count': 10,
                  'total_debt_start': 5000.0,
                  'total_charged': 10000.50,
                  'total_recalc': 0.0,
                  'total_paid': 9000.25,
                  'total_debt': 6000.25,
                  'gross_debt': 6000.25,
                  'debt_delta': 1000.25,
                  'collection_current': 90.0,
                  'cashflow_ratio': 90.0,
                  'paid_accounts': 9,
                  'unpaid_accounts': 1,
                  'payers_share': 90.0,
                  'paid_current': 9000.25,
                  'paid_old_debt': 0.0,
                  'paid_advance': 0.0,
                },
              ],
            ));
          }
          if (options.path == '/payment-documents/reports/debtors') {
            return handler.resolve(Response(
              requestOptions: options,
              statusCode: 200,
              data: {
                'period': '2026-11-01',
                'is_open_period': false,
                'only_overdue': true,
                'summary': {
                  'gross_debt': 125432.50,
                  'overdue_debt_total': 125432.50,
                  'court_ready_count': 4,
                  'court_ready_sum': 98765.43,
                  'sid_over_36m_count': 2,
                  'sid_over_36m_sum': 12345.67,
                  'chronic_debtors_count': 3,
                  'chronic_debt_sum': 80000.0,
                  'chronic_debt_share': 63.8,
                  'aging_groups': [],
                },
                'items': [
                  {
                    'id': 55,
                    'account_id': 101,
                    'fio': 'Должников Д.Д.',
                    'address': 'ул. Мира, д. 1, кв. 5',
                    'account_number': '001001005',
                    'total_debt_end': 55432.50,
                    'overdue_debt': 55432.50,
                    'total_charged': 2500.0,
                    'total_paid': 1500.0,
                    'unpaid_streak': 14,
                    'never_paid': false,
                    'oldest_unpaid_label': 'фев 2020',
                    'oldest_debt_age_months': 70,
                    'sid_over_36m_debt': 12345.67,
                    'court_order_ready': true,
                    'token_payment': false,
                    'last_paid_label': 'Сентябрь 2025',
                    'aging_bucket': '12_plus',
                  },
                ],
              },
            ));
          }
          if (options.path == '/payment-documents/reports/debt-aging') {
            return handler.resolve(Response(
              requestOptions: options,
              statusCode: 200,
              data: {
                'period': '2026-11-01',
                'total_accounts': 50,
                'total_debtors': 20,
                'gross_debt': 150000.00,
                'court_min_debt': 5000.0,
                'court_min_months': 3,
                'court_ready_count': 4,
                'court_ready_sum': 98765.43,
                'sid_over_36m_count': 2,
                'sid_over_36m_sum': 12345.67,
                'aging_groups': [
                  {
                    'key': 'paying_partial',
                    'label': 'Гасят частями',
                    'hint': 'Есть оплата в этом периоде',
                    'count': 5,
                    'total': 25000.00,
                    'share_of_debt': 16.7,
                  },
                  {
                    'key': '1_2',
                    'label': '1–2 мес. без оплаты',
                    'hint': 'Свежая просрочка',
                    'count': 4,
                    'total': 18000.00,
                    'share_of_debt': 12.0,
                  },
                  {
                    'key': '3_5',
                    'label': '3–5 мес. без оплаты',
                    'hint': 'Досудебная претензия',
                    'count': 3,
                    'total': 22000.00,
                    'share_of_debt': 14.7,
                  },
                  {
                    'key': '6_11',
                    'label': '6–11 мес. без оплаты',
                    'hint': 'Хронический долг',
                    'count': 3,
                    'total': 30000.00,
                    'share_of_debt': 20.0,
                  },
                  {
                    'key': '12_plus',
                    'label': '12+ мес. без оплаты',
                    'hint': 'Кандидаты в суд',
                    'count': 5,
                    'total': 55000.00,
                    'share_of_debt': 36.6,
                  },
                ],
                'discipline_segments': const [],
              },
            ));
          }
          if (options.path == '/payment-documents/reports/payments-register') {
            return handler.resolve(Response(
              requestOptions: options,
              statusCode: 200,
              data: {
                'total': 1500.25,
                'count': 1,
                'truncated': false,
                'by_channel': {
                  'cashier': {'amount': 1500.25},
                  'xls_registry': {'amount': 0.0},
                },
                'rows': [
                  {
                    'id': 901,
                    'doc_id': 55,
                    'account_id': 101,
                    'account_number': '001001005',
                    'fio': 'Должников Д.Д.',
                    'address': 'ул. Мира, д. 1, кв. 5',
                    'amount': 1500.25,
                    'date': '2026-11-18',
                    'channel': 'cashier',
                    'channel_label': 'Касса',
                    'service': 'Техобслуживание',
                    'period_from': '2026-11-01',
                  },
                ],
              },
            ));
          }
          if (options.path == '/payment-documents/') {
            return handler.resolve(Response(
              requestOptions: options,
              statusCode: 200,
              data: {
                'items': [
                  {
                    'id': 77,
                    'account_id': 7,
                    'fio': 'Сверкин С.С.',
                    'address': 'ул. Садовая, д. 3, кв. 9',
                    'account_number': '003009',
                    'period_date': '2026-11-01',
                    'total_debt_start': 1000.0,
                    'total_charged': 500.0,
                    'total_recalc': 0.0,
                    'total_paid': 500.0,
                    'total_debt_end': 1050.50,
                  },
                ],
              },
            ));
          }
          if (options.path == '/payment-documents/reports/turnover') {
            return handler.resolve(Response(
              requestOptions: options,
              statusCode: 200,
              data: {
                'period': '2026-11-01',
                'total': {
                  'unique_accounts': 1,
                  'debt_start': 1000.0,
                  'charged': 500.0,
                  'recalc': 0.0,
                  'paid': 500.0,
                  'debt_end': 1050.50,
                  'balance_adjustment': 50.50,
                  'accounts_with_adjustment_count': 1,
                  'collection_current': 100.0,
                },
                'by_service': {},
                'adjustment_accounts': [
                  {
                    'doc_id': 77,
                    'account_id': 7,
                    'account_number': '003009',
                    'fio': 'Сверкин С.С.',
                    'address': 'ул. Садовая, д. 3, кв. 9',
                    'adjustment': 50.50,
                    'months': [
                      {
                        'period': '2026-11-01',
                        'period_label': 'Ноябрь 2026',
                        'delta': 50.50,
                        'kind': 'inter_month',
                      },
                    ],
                  },
                ],
              },
            ));
          }
          return handler.resolve(Response(requestOptions: options, statusCode: 200, data: {}));
        },
      ),
    );
    return dio;
  }

  testWidgets('ReportsScreen: умный дефолт с ключом period, баннер «Переключить» и режим Диапазон',
      (tester) async {
    final requests = <Map<String, dynamic>>[];
    final mockDio = createMockReportsDio(recordedRequests: requests);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [dioProvider.overrideWithValue(mockDio)],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const ReportsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // По умолчанию выбран закрытый Ноябрь 2026, показан баннер с кнопкой «Переключить»
    expect(find.text('Ноябрь 2026'), findsOneWidget);
    expect(
      find.text('Показан закрытый период Ноябрь 2026 · Открытый Декабрь 2026 (только начислено)'),
      findsOneWidget,
    );
    expect(find.text('Переключить'), findsOneWidget);

    // 1-клик переключение на открытый период
    await tester.tap(find.text('Переключить'));
    await tester.pumpAndSettle();
    expect(find.text('Декабрь 2026'), findsOneWidget);
    expect(find.text('Открыт'), findsOneWidget);

    // Переключаем в режим «Диапазон» -> появляются поля От / До и Помесячная динамика шлёт period_from/period_to
    await tester.tap(find.text('Диапазон'));
    await tester.pumpAndSettle();
    expect(find.text('От'), findsOneWidget);
    expect(find.text('До'), findsOneWidget);

    await tester.tap(find.text('Помесячная динамика'));
    await tester.pumpAndSettle();

    final monthlyReq = requests.lastWhere((r) => r['path'] == '/payment-documents/reports/monthly-dynamics');
    expect(monthlyReq['query']['period_from'], '2026-10-01');
    expect(monthlyReq['query']['period_to'], '2026-11-01');
    // Деньги в Помесячной динамике — с копейками!
    expect(find.textContaining('10\u00A0000.50 ₽'), findsOneWidget);
  });

  testWidgets('ReportsScreen: empty state «Статистика льгот» имеет кнопку «Добавить льготу» -> BenefitsScreen',
      (tester) async {
    final mockDio = createMockReportsDio();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [dioProvider.overrideWithValue(mockDio)],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const ReportsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.drag(find.byType(ListView).first, const Offset(0, -450));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Статистика льгот'));
    await tester.pumpAndSettle();

    expect(find.text('Льготники не заведены'), findsOneWidget);
    expect(find.text('Добавить льготу'), findsOneWidget);

    await tester.ensureVisible(find.text('Добавить льготу'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Добавить льготу'));
    await tester.pumpAndSettle();
    expect(find.byType(BenefitsScreen), findsOneWidget);
  });

  testWidgets('ReportsScreen: «Список неплательщиков» показывает блок СИД/Суд с копейками и слайдеры порогов',
      (tester) async {
    final mockDio = createMockReportsDio();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [dioProvider.overrideWithValue(mockDio)],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const ReportsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Список неплательщиков'));
    await tester.pumpAndSettle();

    expect(find.text('Судебный конвейер и риск потери денег (СИД 3 года)'), findsOneWidget);
    expect(find.textContaining('Можно подать на судебный приказ сегодня: 4 ЛС на 98\u00A0765.43 ₽'), findsOneWidget);
    expect(find.textContaining('Внимание: долг старше 3 лет (риск списания по СИД): 2 ЛС на 12\u00A0345.67 ₽'), findsOneWidget);
    expect(find.byType(Slider), findsNWidgets(2));
  });

  testWidgets('ReportsScreen: «Оборотная ведомость» раскрывает расхождения сальдо с адресом и месяцами',
      (tester) async {
    final mockDio = createMockReportsDio();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [dioProvider.overrideWithValue(mockDio)],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const ReportsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Оборотная ведомость'));
    await tester.pumpAndSettle();

    expect(find.text('Корр. сальдо'), findsOneWidget);
    expect(find.textContaining('Показать 1 Л/С с расхождением сальдо'), findsOneWidget);

    await tester.tap(find.textContaining('Показать 1 Л/С с расхождением сальдо'));
    await tester.pumpAndSettle();

    expect(find.text('ул. Садовая, д. 3, кв. 9'), findsOneWidget);
    expect(find.textContaining('Месяцы: Ноябрь 2026 (+50.50 ₽)'), findsOneWidget);
  });

  testWidgets('ReportsScreen: «Старение долгов и дисциплина» кликабельные строки открывают жильцов и их платежи',
      (tester) async {
    final requests = <Map<String, dynamic>>[];
    final mockDio = createMockReportsDio(recordedRequests: requests);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [dioProvider.overrideWithValue(mockDio)],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const ReportsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.drag(find.byType(ListView).first, const Offset(0, -350));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Старение долгов и дисциплина'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Старение долгов и дисциплина'));
    await tester.pumpAndSettle();

    // Видимые подсказки кликабельности и все 5 корзин
    expect(find.text('Нажмите для просмотра платежей'), findsOneWidget);
    expect(find.text('Гасят частями'), findsOneWidget);
    expect(find.text('1–2 мес. без оплаты'), findsOneWidget);
    expect(find.text('3–5 мес. без оплаты'), findsOneWidget);
    expect(find.text('6–11 мес. без оплаты'), findsOneWidget);
    expect(find.text('12+ мес. без оплаты'), findsOneWidget);

    // Клик по «Гасят частями» -> открывается шторка с жильцами и платежами выбранных
    await tester.ensureVisible(find.text('Гасят частями'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Гасят частями'));
    await tester.pumpAndSettle();

    final debtorsReq = requests.lastWhere((r) => r['path'] == '/payment-documents/reports/debtors');
    expect(debtorsReq['query']['aging_bucket'], 'paying_partial');

    expect(find.text('Должников Д.Д.'), findsOneWidget);
    expect(find.text('Платежи жильца'), findsOneWidget);

    await tester.tap(find.text('Платежи жильца'));
    await tester.pumpAndSettle();

    final payReq = requests.lastWhere((r) => r['path'] == '/payment-documents/reports/payments-register');
    expect(payReq['query']['account_ids'], '101');
    expect(find.text('+1\u00A0500.25 ₽'), findsOneWidget);
  });
}
