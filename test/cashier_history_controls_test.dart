import 'package:flutter/cupertino.dart' show CupertinoSlidingSegmentedControl;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/cashier_detail_models.dart';
import 'package:teploservice_flutter/screens/cashier_detail/cashier_unified_history.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';

Finder _segment(String key) => find.byKey(Key('history_tab_$key'));
Finder _filter(String key) => find.byKey(Key('ledger_filter_$key'));

Future<void> _open(
  WidgetTester tester, {
  double width = 320,
  double textScale = 1,
  int count = 6,
  bool dark = false,
  int? journalTotal,
  VoidCallback? onLoad,
}) async {
  tester.view.physicalSize = Size(width, 812);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  const kinds = ['payment', 'charge', 'recalc', 'adjustment'];
  final details = CashierDocumentDetails.fromJson({
    'id': 77,
    'period_date': '2026-12-01',
    'ledger': [
      for (var i = 0; i < count; i++)
        {'kind': kinds[i % kinds.length], 'label': 'Запись $i', 'doc_id': 77},
    ],
    'period_history': [
      for (var i = 0; i < count; i++)
        {'id': i + 1, 'period_date': '2026-12-01'},
    ],
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData.fromView(
            tester.view,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: CashierUnifiedHistory(
              details: details,
              operationsPage: journalTotal == null
                  ? null
                  : CashierOperationsPage.fromJson({
                      'doc_id': 77,
                      'total': journalTotal,
                      'operations': [
                        if (journalTotal > 0) {'id': 1, 'operation_type': 'payment'},
                      ],
                    }),
              operationsLoading: false,
              xlsDetails: const [],
              onLoadOperations: onLoad ?? () {},
              onOpenPeriodDoc: (_) {},
              onOpenReceipt: ({txGroupId, operationId}) {},
              isolateScroll: count > 100,
              maxListHeight: 240,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void _checkSegments(WidgetTester tester) {
  final frame = tester.getRect(find.byKey(const Key('history_tabs')));
  var right = frame.left;
  for (final tab in ['ledger', 'months', 'journal']) {
    final segment = _segment(tab);
    expect(segment.hitTestable(), findsOneWidget);
    final rect = tester.getRect(segment);
    expect(rect.center.dy, closeTo(frame.center.dy, 0.1));
    expect(rect.left, greaterThanOrEqualTo(right));
    expect(rect.right, lessThanOrEqualTo(frame.right));
    right = rect.right;
  }
}

void main() {
  for (final width in [320.0, 390.0]) {
    testWidgets('Вкладки на одной строке и загрузка журнала, $width', (
      tester,
    ) async {
      var loads = 0;
      await _open(
        tester,
        width: width,
        dark: width == 390,
        onLoad: () => loads++,
      );
      _checkSegments(tester);
      final active = tester.widget<ChoiceChip>(_filter('all'));
      final luminance = [
        active.selectedColor!.computeLuminance(),
        active.labelStyle!.color!.computeLuminance(),
      ]..sort();
      final contrast = (luminance.last + 0.05) / (luminance.first + 0.05);
      expect(contrast, greaterThanOrEqualTo(4.5));
      for (final label in ['События · 6', 'Месяцы · 6', 'Журнал']) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.text('Журнал · 0'), findsNothing);
      for (final tab in ['months', 'journal', 'ledger']) {
        await tester.tap(_segment(tab));
        await tester.pumpAndSettle();
        _checkSegments(tester);
        final control = tester.widget<CupertinoSlidingSegmentedControl<String>>(
          find.byKey(const Key('history_tabs')),
        );
        expect(control.groupValue, tab);
        expect(control.thumbColor, active.selectedColor);
        final title = tester.widget<Text>(
          find.descendant(of: _segment(tab), matching: find.byType(Text)),
        );
        expect(title.style!.color, active.labelStyle!.color);
        expect(
          tester.getSemantics(_segment(tab)),
          isSemantics(isSelected: true, isButton: true),
        );
        expect(find.byKey(Key('history_${tab}_list')), findsOneWidget);
        expect(loads, tab == 'months' ? 0 : 1);
      }
    });
  }

  for (final total in [0, 17]) {
    testWidgets('Загруженный журнал показывает общее число операций · $total', (
      tester,
    ) async {
      await _open(
        tester,
        width: total == 0 ? 320 : 420,
        journalTotal: total,
        onLoad: () => fail('Повторная загрузка журнала'),
      );
      _checkSegments(tester);
      expect(find.text('Журнал · $total'), findsOneWidget);
      expect(find.bySemanticsLabel('Журнал кассира ($total)'), findsOneWidget);
      if (total == 0) {
        await tester.tap(_segment('journal'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('history_journal_list')), findsOneWidget);
      }
    });
  }

  testWidgets(
    'Крупный шрифт и длинные счётчики доступны программе чтения экрана',
    (tester) async {
      await _open(tester, textScale: 2, count: 1000);
      _checkSegments(tester);
      expect(find.text('События'), findsOneWidget);
      expect(find.text('Месяцы'), findsOneWidget);
      expect(find.bySemanticsLabel('События (1000)'), findsOneWidget);
      expect(find.bySemanticsLabel('Месяцы (1000)'), findsOneWidget);
      expect(find.bySemanticsLabel('Журнал кассира'), findsOneWidget);
      for (final tab in ['months', 'journal', 'ledger']) {
        await tester.tap(_segment(tab));
        await tester.pumpAndSettle();
        _checkSegments(tester);
        expect(find.byKey(Key('history_${tab}_list')), findsOneWidget);
      }
    },
  );

  testWidgets('Затухание только с прокручиваемых сторон, тёмная тема', (
    tester,
  ) async {
    await _open(tester, width: 375, dark: true);
    final edges = find.byKey(const Key('history_filter_edges'));
    final size = tester.getSize(edges);
    void paintEdges(Canvas canvas) => tester
        .widget<CustomPaint>(edges)
        .foregroundPainter!
        .paint(canvas, size);

    expect(paintEdges, paintsExactlyCountTimes(#drawRect, 1));
    expect(
      paintEdges,
      paints..rect(rect: Rect.fromLTWH(size.width - 24, 0, 24, size.height)),
    );
    await tester.drag(edges, const Offset(-96, 0));
    await tester.pumpAndSettle();
    expect(paintEdges, paintsExactlyCountTimes(#drawRect, 2));
    await tester.drag(edges, const Offset(-750, 0));
    await tester.pumpAndSettle();
    expect(paintEdges, paintsExactlyCountTimes(#drawRect, 1));
    expect(
      paintEdges,
      paints..rect(rect: Rect.fromLTWH(0, 0, 24, size.height)),
    );
  });

  testWidgets('Когда фильтры помещаются целиком, затухания нет', (
    tester,
  ) async {
    await _open(tester, width: 1024);
    final edges = find.byKey(const Key('history_filter_edges'));
    final layer = tester.widget<CustomPaint>(edges);
    expect(
      (Canvas canvas) =>
          layer.foregroundPainter!.paint(canvas, tester.getSize(edges)),
      paintsNothing,
    );
  });

  testWidgets(
    'Одна строка фильтров без галочек, прокрутка и смена выбранного вида',
    (tester) async {
      await _open(tester);
      final row = find.byKey(const PageStorageKey('history_ledger_filters'));
      const kinds = ['all', 'payment', 'charge', 'recalc', 'adjustment'];
      void checkSelection(String selected) {
        for (final key in kinds) {
          final filter = _filter(key);
          final chip = tester.widget<ChoiceChip>(filter);
          expect(chip.showCheckmark, isFalse);
          expect(chip.selected, key == selected);
          expect(tester.getCenter(filter).dy, tester.getCenter(row).dy);
        }
      }

      checkSelection('all');
      expect(_filter('adjustment').hitTestable(), findsNothing);
      await tester.drag(row, const Offset(-500, 0));
      await tester.pumpAndSettle();
      await tester.tap(_filter('adjustment'));
      await tester.pumpAndSettle();
      checkSelection('adjustment');
      expect(find.text('Запись 3'), findsOneWidget);
      expect(find.textContaining('Запись '), findsOneWidget);

      await tester.tap(_segment('journal'));
      await tester.pumpAndSettle();
      await tester.tap(_segment('ledger'));
      await tester.pumpAndSettle();
      checkSelection('adjustment');
      expect(_filter('adjustment').hitTestable(), findsOneWidget);
      await tester.drag(row, const Offset(500, 0));
      await tester.pumpAndSettle();
      await tester.tap(_filter('all'));
      await tester.pumpAndSettle();
      checkSelection('all');
      expect(find.textContaining('Запись '), findsNWidgets(6));
    },
  );
}
