import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/screens/reports_screen.dart';
import 'package:teploservice_flutter/screens/reports/report_sections/top_debtors_section.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';
import 'package:teploservice_flutter/widgets/resilient_ui.dart';

const row = <String, dynamic>{
  'id': 42,
  'fio': 'Тест кассы',
  'account_number': 'QA',
  'period_date': '2026-12-01',
  'total_charged': 200,
  'total_paid': 50.25,
  'total_debt_end': 149.75,
  'overdue_debt': 0,
  'is_open_period': true,
  'unpaid_streak': 1,
  'never_paid': false,
  'token_payment': true,
  'last_paid_label': 'Декабрь 2026',
};

void main() {
  testWidgets(
    'Текущий долг с оплатой не выдаётся за нулевую задолженность или месяц без оплаты',
    (tester) async {
      tester.view.physicalSize = const Size(720, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final dio = Dio();
      final queries = <bool>[];
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            dynamic data;
            if (options.path.endsWith('billing-periods')) {
              data = [
                {'period': '2026-12-01', 'is_closed': false},
              ];
            } else if (options.path.endsWith('filters')) {
              data = {'locations': [], 'boiler_houses': []};
            } else {
              final only = options.queryParameters['only_overdue'] == true;
              queries.add(only);
              data = {
                'items': <Map<String, dynamic>>[if (!only) row],
                'is_open_period': true,
                'totals': {
                  'total_debt_end': only ? 0 : 149.75,
                  'overdue_debt': 0,
                },
                'total_matched': only ? 0 : 1,
              };
            }
            handler.resolve(
              Response(requestOptions: options, data: data, statusCode: 200),
            );
          },
        ),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [dioProvider.overrideWithValue(dio)],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const ReportsScreen(initialReportType: 'debtors'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Тест кассы'), findsNothing);
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(queries, [true, false]);
      expect(find.text('Тест кассы'), findsOneWidget);
      expect(find.text('149.75 ₽'), findsNWidgets(2));
      expect(find.text('просрочено 0.00 ₽'), findsOneWidget);
      expect(find.text('Частичная оплата'), findsOneWidget);
      expect(find.textContaining('Не платит'), findsNothing);
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(find.text('Тест кассы'), findsNothing);
      expect(queries, [true, false, true]);
    },
  );
  testWidgets(
    'Топ должников учитывает частичное погашение и отличает отсутствие платежей',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: Scaffold(
            body: ListView(
              children: [
                const TopDebtorsSection(
                  items: [
                    row,
                    {'fio': 'Второй', 'never_paid': true, 'total_debt_end': 10},
                  ],
                ),
              ],
            ),
          ),
        ),
      );
      expect(find.text('Частичная оплата'), findsOneWidget);
      expect(find.text('Никогда не платил'), findsOneWidget);
      expect(find.textContaining('Не платит'), findsNothing);
    },
  );
  testWidgets(
    'Источник данных не выдаётся за отсутствие сети, обновление доступно',
    (tester) async {
      int calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: Scaffold(
            body: OfflineFreshnessBadge(
              cachedAt: DateTime(2026, 1, 1, 16, 41),
              onRefresh: () => calls++,
            ),
          ),
        ),
      );
      expect(find.textContaining('16:41'), findsOneWidget);
      expect(find.textContaining('Нет сети'), findsNothing);
      await tester.tap(find.text('Обновить'));
      expect(calls, 1);
    },
  );
}
