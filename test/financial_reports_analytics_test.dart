import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/screens/reports/report_export.dart';
import 'package:teploservice_flutter/screens/reports/report_models.dart';
import 'package:teploservice_flutter/screens/reports/report_sections/report_sections.dart';
import 'package:teploservice_flutter/screens/reports/report_utils.dart';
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
    expect(find.textContaining('Хроники 6+ мес.: 1 ЛС'), findsOneWidget);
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
    expect(find.textContaining('Хронические должники (6+ мес. без оплаты): 1 ЛС'), findsOneWidget);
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
    expect(find.textContaining('хронических неплательщиков'), findsOneWidget);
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

  test('pickDefaultReportPeriod пропускает открытый месяц с 0 ₽ оплат и выбирает последний закрытый', () {
    final periods = [
      {'period_date': '2026-12-01', 'is_closed': false, 'total_paid': 0.0},
      {'period_date': '2026-11-01', 'is_closed': true, 'total_paid': 150000.0},
      {'period_date': '2026-10-01', 'is_closed': true, 'total_paid': 140000.0},
    ];
    expect(pickDefaultReportPeriod(periods), '2026-11-01');

    // Если в открытом месяце уже пошли реальные оплаты — оставляем его!
    final activeOpen = [
      {'period_date': '2026-12-01', 'is_closed': false, 'total_paid': 5000.0},
      {'period_date': '2026-11-01', 'is_closed': true, 'total_paid': 150000.0},
    ];
    expect(pickDefaultReportPeriod(activeOpen), '2026-12-01');
  });

  test('classifyReceiptStatus корректно различает аванс, оплату с прошлым долгом и открытый счёт', () {
    // Отрицательное сальдо -> overpaid
    expect(classifyReceiptStatus({'total_debt_end': -150.0, 'total_paid': 0.0}), 'overpaid');
    // Закрыто за счёт аванса (paid == 0, debt_end == 0) -> paid (не unpaid!)
    expect(classifyReceiptStatus({'total_debt_end': 0.0, 'total_paid': 0.0, 'total_charged': 500.0}), 'paid');
    // Оплатил текущий месяц полностью, но остался старый долг -> paid_with_debt
    expect(
      classifyReceiptStatus({
        'total_debt_start': 3000.0,
        'total_charged': 1000.0,
        'total_paid': 1000.0,
        'total_debt_end': 3000.0,
      }),
      'paid_with_debt',
    );
    // Открытый месяц, без просрочки (debt_start == 0, paid == 0) -> open_current
    expect(
      classifyReceiptStatus(
        {'total_debt_start': 0.0, 'total_charged': 800.0, 'total_paid': 0.0, 'total_debt_end': 800.0},
        isOpenPeriod: true,
      ),
      'open_current',
    );
    // Обычная просрочка -> unpaid
    expect(
      classifyReceiptStatus(
        {'total_debt_start': 2000.0, 'total_charged': 800.0, 'total_paid': 0.0, 'total_debt_end': 2800.0},
        isOpenPeriod: true,
      ),
      'unpaid',
    );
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
        'collection_summary': {
          'unique_accounts': 218,
          'charged': 4049408.40,
          'paid': 2526212.55,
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
}
