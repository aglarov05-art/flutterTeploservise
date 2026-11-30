import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:teploservice_flutter/widgets/month_year_picker_dialog.dart';

void main() {
  test('formatMonthYearRu formats Russian month and year', () {
    expect(formatMonthYearRu(DateTime(2026, 1, 1)), 'Январь 2026');
    expect(formatMonthYearRu(DateTime(2026, 10, 1)), 'Октябрь 2026');
    expect(formatMonthYearRu(DateTime(2025, 12, 1)), 'Декабрь 2025');
  });

  testWidgets(
    'showMonthYearPickerDialog picks month without day calendar and switches year',
    (tester) async {
      DateTime? result;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: ElevatedButton(
                  onPressed: () async {
                    result = await showMonthYearPickerDialog(
                      context: ctx,
                      initialDate: DateTime(2026, 11, 1),
                      firstYear: 2020,
                      lastYear: 2035,
                      title: 'Период начислений (месяц)',
                    );
                  },
                  child: const Text('Выбрать'),
                ),
              ),
            ),
          ),
        ),
      );

      // 1) Open dialog: shows months & year, no day numbers
      await tester.tap(find.text('Выбрать'));
      await tester.pumpAndSettle();

      expect(find.text('Период начислений (месяц)'), findsOneWidget);
      expect(find.text('2026'), findsOneWidget);
      expect(find.text('Январь'), findsOneWidget);
      expect(find.text('Октябрь'), findsOneWidget);
      expect(find.text('Декабрь'), findsOneWidget);
      expect(find.text('15'), findsNothing);
      expect(find.text('30'), findsNothing);

      // Tap October -> returns 2026-10-01 immediately
      await tester.tap(find.byKey(const ValueKey('month_picker_m_10')));
      await tester.pumpAndSettle();
      expect(result, DateTime(2026, 10, 1));

      // 2) Re-open, step back a year via arrow, pick March -> 2025-03-01
      await tester.tap(find.text('Выбрать'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('month_picker_prev_year')));
      await tester.pumpAndSettle();
      expect(find.text('2025'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('month_picker_m_3')));
      await tester.pumpAndSettle();
      expect(result, DateTime(2025, 3, 1));

      // 3) Re-open, open year grid, pick 2023, pick August -> 2023-08-01
      await tester.tap(find.text('Выбрать'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('month_picker_year_toggle')));
      await tester.pumpAndSettle();
      final y2023 = find.byKey(const ValueKey('month_picker_y_2023'));
      await tester.ensureVisible(y2023);
      await tester.pumpAndSettle();
      await tester.tap(y2023);
      await tester.pumpAndSettle();
      expect(find.text('2023'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('month_picker_m_8')));
      await tester.pumpAndSettle();
      expect(result, DateTime(2023, 8, 1));
    },
  );
}
