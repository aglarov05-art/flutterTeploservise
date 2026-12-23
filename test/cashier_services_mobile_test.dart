import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/cashier_detail_models.dart';
import 'package:teploservice_flutter/screens/cashier_detail/cashier_services_table.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';
import 'package:teploservice_flutter/widgets/money_label.dart';

const _maintenance = CashierServiceRow(
  key: 'maintenance',
  label: 'Техобслуживание',
  debtStart: 13765.60,
  charged: 3191.40,
  paid: 0,
  recalc: 0,
  debtEnd: 16957,
);

CashierServiceRow _balance(String key, double balance) => CashierServiceRow(
  key: key,
  label: 'Услуга $key',
  debtStart: balance,
  charged: 0,
  paid: 0,
  recalc: 0,
  debtEnd: balance,
);

Finder _row(String key) => find.byKey(Key('cashier_service_row_$key'));
Finder get _toggle => find.byKey(const Key('cashier_hide_zero_services_chip'));
Finder get _arrow => find.byIcon(Icons.chevron_right_rounded);

Future<void> _open(
  WidgetTester tester,
  List<CashierServiceRow> services, {
  double width = 420,
  double scale = 1,
  ValueChanged<CashierServiceRow>? onServiceTap,
  ValueChanged<String>? onChargeTap,
}) async {
  tester.view.physicalSize = Size(width, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.lightTheme,
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData.fromView(
            tester.view,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(12),
            child: CashierServicesTable(
              services: services,
              totals: CashierTotals.fromJson(null),
              onServiceTap: onServiceTap,
              chargeModes: const {'maintenance': 'По нормативу'},
              onChargeTap: onChargeTap,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Finder _metric(String caption, String amount) => find.descendant(
  of: find.ancestor(of: find.text(caption), matching: find.byType(MoneyLabel)),
  matching: find.text(amount),
);

void main() {
  testWidgets('420 px, долг и начисление, переключатель под списком', (
    tester,
  ) async {
    final opened = <String>[];
    final calculations = <String>[];
    await _open(
      tester,
      [_maintenance, for (var i = 1; i <= 4; i++) _balance('$i', 0)],
      onServiceTap: (row) => opened.add(row.key),
      onChargeTap: calculations.add,
    );

    expect(find.text('Техобслуживание'), findsOneWidget);
    final total = find.text('16\u00A0957,00\u00A0₽');
    expect(total, findsOneWidget);
    expect(_metric('Вх. долг:', '13\u00A0765,60\u00A0₽'), findsOneWidget);
    final charge = _metric('Начислено:', '3\u00A0191,40\u00A0₽');
    expect(charge, findsOneWidget);
    expect(_arrow, findsOneWidget);
    expect(
      tester.getTopLeft(_arrow).dx,
      greaterThan(tester.getTopRight(total).dx),
    );
    await _tap(tester, charge);
    expect(calculations, ['maintenance']);
    expect(opened, isEmpty);
    await _tap(tester, _arrow);
    expect(opened, ['maintenance']);
    expect(find.text('Показать нулевые (4)'), findsOneWidget);
    expect(_row('1'), findsNothing);
    expect(
      tester.getTopLeft(_toggle).dy,
      greaterThan(tester.getBottomLeft(_row('maintenance')).dy),
    );

    await _tap(tester, _toggle);
    expect(find.text('Скрыть нулевые (4)'), findsOneWidget);
    expect(_arrow, findsNWidgets(5));
    expect(
      tester.getTopLeft(_toggle).dy,
      greaterThan(tester.getBottomLeft(_row('4')).dy),
    );
    await _tap(tester, _row('4'));
    expect(opened, ['maintenance', '4']);
    await _tap(tester, _toggle);
    expect(_row('4'), findsNothing);
    expect(find.text('Показать нулевые (4)'), findsOneWidget);
  });

  testWidgets('Только чтение, аванс без минуса, расчёт открывается отдельно', (
    tester,
  ) async {
    final calculations = <String>[];
    await _open(tester, [
      _maintenance.copyWith(debtStart: -250, charged: -10, debtEnd: -260),
    ], onChargeTap: calculations.add);
    expect(_metric('Вх. аванс:', '250,00\u00A0₽'), findsOneWidget);
    expect(_metric('Начислено:', '−10,00\u00A0₽'), findsOneWidget);
    expect(_metric('Переплата', '260,00\u00A0₽'), findsOneWidget);
    expect(_arrow, findsNothing);
    expect(tester.widget<InkWell>(_row('maintenance')).onTap, isNull);
    await _tap(tester, find.text('Техобслуживание'));
    expect(calculations, isEmpty);
    await _tap(tester, find.text('По нормативу'));
    expect(calculations, ['maintenance']);
  });

  testWidgets('Полные подписи оплаты и перерасчёта, знак суммы сохранён', (
    tester,
  ) async {
    await _open(tester, [
      _maintenance.copyWith(recalc: -1250, paid: 2000, debtEnd: 13707),
    ]);
    expect(_metric('Перерасчёт:', '−1\u00A0250,00\u00A0₽'), findsOneWidget);
    expect(_metric('Оплачено:', '2\u00A0000,00\u00A0₽'), findsOneWidget);
  });

  testWidgets('320 px и двойной шрифт, длинное название и переплата', (
    tester,
  ) async {
    const service = CashierServiceRow(
      key: 'extra',
      label: 'Техническое обслуживание дополнительного оборудования',
      debtStart: -1234567.89,
      charged: 100,
      paid: 0,
      recalc: 0,
      debtEnd: -1234467.89,
      isExtra: true,
    );
    final opened = <String>[];
    await _open(
      tester,
      [service, _balance('zero', 0)],
      width: 320,
      scale: 2,
      onServiceTap: (row) => opened.add(row.key),
    );
    final title = find.text(service.label);
    final amount = _metric('Переплата', '1\u00A0234\u00A0467,89\u00A0₽');
    expect(find.text('Доп.'), findsOneWidget);
    expect(
      _metric('Вх. аванс:', '1\u00A0234\u00A0567,89\u00A0₽'),
      findsOneWidget,
    );
    for (final (label, sum) in [
      (amount, '1\u00A0234\u00A0467,89\u00A0₽'),
      (
        _metric('Вх. аванс:', '1\u00A0234\u00A0567,89\u00A0₽'),
        '1\u00A0234\u00A0567,89\u00A0₽',
      ),
    ]) {
      final paragraph = tester.renderObject<RenderParagraph>(label);
      final start = paragraph.text.toPlainText().indexOf(sum);
      expect(start, isNonNegative);
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: start + sum.length),
      );
      expect(boxes.map((box) => box.top).toSet(), hasLength(1), reason: sum);
    }
    expect(tester.getRect(title).overlaps(tester.getRect(amount)), isFalse);
    expect(tester.getRect(amount).overlaps(tester.getRect(_arrow)), isFalse);
    await _tap(tester, _arrow);
    expect(opened, ['extra']);
    await _tap(tester, _toggle);
    expect(_row('zero'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Порог половины копейки, без отрицательного нуля', (
    tester,
  ) async {
    await _open(tester, [
      _balance('debt', 0.005),
      _balance('advance', -0.005),
      _balance('tiny', -0.00499).copyWith(charged: -0.00499),
    ]);
    expect(_metric('Вх. долг:', '0,01\u00A0₽'), findsOneWidget);
    expect(_metric('Вх. аванс:', '0,01\u00A0₽'), findsOneWidget);
    expect(find.text('Показать нулевые (1)'), findsOneWidget);
    expect(_row('tiny'), findsNothing);
    await _tap(tester, _toggle);
    expect(_row('tiny'), findsOneWidget);
    expect(_metric('Вх. долг:', '0,00\u00A0₽'), findsOneWidget);
    expect(find.textContaining('−0,00\u00A0₽'), findsNothing);
  });

  testWidgets('Когда все услуги нулевые, список виден без переключателя', (
    tester,
  ) async {
    await _open(tester, [_balance('a', 0), _balance('b', 0)]);
    expect(_row('a'), findsOneWidget);
    expect(_row('b'), findsOneWidget);
    expect(_toggle, findsNothing);
  });

  testWidgets('В широкой таблице переключатель остаётся над строками', (
    tester,
  ) async {
    await _open(tester, [_maintenance, _balance('zero', 0)], width: 980);
    expect(find.text('На начало'), findsOneWidget);
    expect(find.text('Перерасчёт'), findsOneWidget);
    expect(find.text('Оплачено'), findsOneWidget);
    expect(_arrow, findsNothing);
    expect(
      tester.getBottomLeft(_toggle).dy,
      lessThan(tester.getTopLeft(_row('maintenance')).dy),
    );
  });
}
