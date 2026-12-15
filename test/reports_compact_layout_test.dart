import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/screens/reports/custom_report_screen.dart';
import 'package:teploservice_flutter/screens/reports/payments_register_screen.dart';
import 'package:teploservice_flutter/screens/reports_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';

const _phone = Size(320, 568);
const _short = Size(568, 300);

Future<void> _open(
  WidgetTester tester,
  Widget screen, {
  Size size = _phone,
  ThemeData? theme,
  Map<String, Object> responses = const {},
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final dio = Dio();
  addTearDown(dio.close);
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        final path = options.path.split('/').last;
        final start = options.queryParameters['offset'] as int? ?? 0;
        final row = {
          'id': start + 1,
          'account_number': '12345678',
          'period_date': '2026-12-01',
          'fio': 'Абонент ${start + 1}',
          'total_charged': 123.45,
          'total_debt_end': 123.45,
          'receipt_status': 'unpaid',
        };
        final Object data =
            responses[path] ??
            switch (path) {
              'billing-periods' => [
                {'period': '2026-12-01', 'is_closed': true},
                {'period': '2025-11-01', 'is_closed': true},
              ],
              'turnover' => {
                'total_matched': 2,
                'accounts': [row],
                'total': {'unique_accounts': 2, 'charged': 246.9},
                'by_service': {
                  'heating': {'charged': 246.9, 'label': 'Отопление'},
                },
              },
              'receipts' || 'debtors' => {
                'total_matched': 2,
                'items': [row],
                'totals': {'total_charged': 246.9},
              },
              'payments-register' => {'count': 0, 'rows': [], 'total': 0},
              'monthly-dynamics' => [
                {'period': '2026-12-01', 'is_open_period': true},
              ],
              'summary' => {'items': []},
              _ => [],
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
      child: MaterialApp(
        theme: theme ?? AppTheme.darkTheme,
        home: const SizedBox(),
        initialRoute: '/screen',
        routes: {'/screen': (_) => screen},
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

void main() {
  for (final type in ['debtors', 'house_summary', 'monthly']) {
    testWidgets('Хронический долг при частичной оплате на ширине 320 · $type', (
      tester,
    ) async {
      const summary = {
        'chronic_debtors_count': 1,
        'chronic_debt_sum': 300,
        'chronic_debt_share': 75,
        'gross_debt': 400,
        'total_accounts': 2,
        'paid_accounts': 2,
      };
      await _open(
        tester,
        ReportsScreen(initialReportType: type),
        responses: {
          'debtors': {
            'total_matched': 1,
            'summary': summary,
            'items': [
              {
                'fio': 'Учебный счёт',
                'total_paid': 50,
                'total_debt_end': 300,
                'token_payment': true,
                'unpaid_streak': 6,
              },
            ],
          },
          'collection-analytics': {
            'totals': summary,
            'houses': [
              {...summary, 'name': 'Учебный дом'},
            ],
          },
          'monthly-dynamics': [
            {...summary, 'period': '2026-12-01'},
          ],
        },
      );
      final label = switch (type) {
        'debtors' => 'С хроническим долгом',
        'house_summary' => 'Хронический долг · 1 ЛС · 75% долга',
        _ => 'Доля хронического долга',
      };
      final text = find.text(label);
      if (type == 'house_summary') {
        await tester.dragFrom(const Offset(310, 420), const Offset(0, -315));
        await tester.pumpAndSettle();
      }
      await tester.ensureVisible(text);
      await tester.pumpAndSettle();
      expect(
        tester.renderObject<RenderParagraph>(text).didExceedMaxLines,
        isFalse,
      );
      expect(find.textContaining('75% долга'), findsWidgets);
      expect(find.textContaining('Без оплат 6'), findsNothing);
      expect(find.textContaining('Без оплаты 6'), findsNothing);
      if (type == 'debtors') {
        await tester.dragFrom(const Offset(310, 420), const Offset(0, -315));
        await tester.pumpAndSettle();
        expect(find.text('Частичная оплата'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('На телефоне видны оба года и режим снятых с баланса', (
    tester,
  ) async {
    await _open(tester, const ReportsScreen());
    await tester.tap(find.text('Диапазон'));
    await tester.pumpAndSettle();
    for (final text in [
      'Ноябрь 2025',
      'Декабрь 2026',
      'Исключить снятые с баланса',
    ]) {
      final label = find.text(text);
      expect(
        tester.renderObject<RenderParagraph>(label).didExceedMaxLines,
        isFalse,
        reason: text,
      );
      expect(label.hitTestable(), findsOneWidget);
    }
    await tester.ensureVisible(find.text('Оборотная ведомость'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Оборотная ведомость'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Ноябрь 2025 — Декабрь 2026'), findsOneWidget);
  });

  for (final type in ['turnover', 'receipts']) {
    testWidgets(
      '$type — в 568×300 доступны запись, следующая страница и фильтры',
      (tester) async {
        await _open(
          tester,
          ReportsScreen(initialReportType: type),
          size: _short,
        );
        final row = find.textContaining('Абонент 1');
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        expect(row.hitTestable(), findsOneWidget);
        await tester.ensureVisible(find.text('Загрузить ещё'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Загрузить ещё'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Абонент 2'), findsOneWidget);
        await tester.dragFrom(const Offset(310, 220), const Offset(0, -250));
        await tester.pumpAndSettle();
        expect(find.text('Показано 2 из 2').hitTestable(), findsOneWidget);
        await tester.dragFrom(const Offset(310, 120), const Offset(0, 420));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('report_filters')));
        await tester.pumpAndSettle();
        expect(find.text('Диапазон'), findsOneWidget);
        await tester.ensureVisible(find.text('Диапазон'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Диапазон'));
        await tester.pumpAndSettle();
        expect(find.text('Декабрь 2026'), findsOneWidget);
        expect(find.text('Ноябрь 2025'), findsOneWidget);
      },
      variant: TargetPlatformVariant({
        TargetPlatform.macOS,
        TargetPlatform.android,
      }),
    );
  }

  for (final theme in [AppTheme.lightTheme, AppTheme.darkTheme]) {
    for (final (type, labels) in const [
      ('debtors', ['С хроническим долгом', 'Можно подать на судебный приказ']),
      ('monthly', ['Ср. тек. сбор', 'Ср. охват ЛС', 'Δ долга за период']),
      ('house_summary', ['Охват ЛС', 'Сальдо на конец', 'Валовой долг']),
      ('benefit_stats', ['Все дома · Исключить снятые с баланса']),
    ]) {
      testWidgets('Контраст пояснений — $type, ${theme.brightness}', (
        tester,
      ) async {
        await _open(
          tester,
          ReportsScreen(initialReportType: type),
          size: const Size(360, 740),
          theme: theme,
          responses: const {
            'collection-analytics': {
              'totals': {'total_accounts': 2, 'paid_accounts': 1},
              'houses': [
                {'name': 'Мира 42'},
              ],
            },
          },
        );
        final bg = theme.colorScheme.surfaceContainerHighest;
        for (final label in labels) {
          final finder = find.textContaining(label);
          expect(finder, findsWidgets);
          for (final element in finder.evaluate()) {
            final paragraph = element.renderObject! as RenderParagraph;
            final color = paragraph.text.style!.color!;
            final fg = Color.alphaBlend(color, bg);
            final a = fg.computeLuminance() + .05;
            final b = bg.computeLuminance() + .05;
            expect(
              a > b ? a / b : b / a,
              greaterThanOrEqualTo(4.5),
              reason: label,
            );
          }
        }
        expect(find.textContaining(RegExp(r'• (\d+) \1 ')), findsNothing);
      });
    }
  }

  testWidgets('Одна кнопка назад возвращает на ту же позицию в каталоге', (
    tester,
  ) async {
    await _open(tester, const ReportsScreen());
    final receipts = find.text('Реестр квитанций');
    await tester.scrollUntilVisible(
      receipts,
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    final y = tester.getCenter(receipts).dy;
    await tester.tap(receipts);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('К списку отчётов'));
    await tester.pumpAndSettle();
    expect(tester.getCenter(receipts).dy, closeTo(y, 1));
  });

  testWidgets('Реестр оплат показывает область расчёта до раскрытия настроек', (
    tester,
  ) async {
    await _open(
      tester,
      const PaymentsRegisterScreen(initialPeriod: '2026-12-01'),
    );
    expect(
      find.textContaining('Исключить снятые с баланса').hitTestable(),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('payments_register_filters')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Снятые с баланса дома'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(CheckedPopupMenuItem<String>, 'Только снятые'),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Только снятые с баланса'), findsWidgets);
  });

  testWidgets('Готовые шаблоны конструктора не обрезаются по горизонтали', (
    tester,
  ) async {
    await _open(tester, const CustomReportScreen());
    for (final title in ['Кассиру', 'Директору', 'Контроль кассы', 'Сброс']) {
      final rect = tester.getRect(find.text(title).first);
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(320));
    }
  });

  testWidgets('Сводки не подменяют все дома одним и согласуют число периодов', (
    tester,
  ) async {
    await _open(
      tester,
      const ReportsScreen(initialReportType: 'benefit_stats'),
    );
    expect(find.textContaining('Для выбранного дома'), findsNothing);
    expect(find.text('Нет активных льгот'), findsOneWidget);
    expect(find.text('Все дома · Исключить снятые с баланса'), findsWidgets);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    final monthly = find.text('Помесячная динамика');
    await tester.scrollUntilVisible(
      monthly,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(monthly);
    await tester.pumpAndSettle();
    expect(find.textContaining('• 1 период · закрыто 0'), findsOneWidget);
  });
}
