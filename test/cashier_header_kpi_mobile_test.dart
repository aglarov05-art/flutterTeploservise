import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/cashier_detail_models.dart';
import 'package:teploservice_flutter/screens/cashier_detail/cashier_header_kpi.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';

final _balance = find.byKey(const Key('cashier_debt_badge'));
final _amount = find.byKey(const Key('cashier_debt_badge_amount'));
final _phone = find.byKey(const Key('cashier_header_phone_chip'));

Future<void> _pumpHeader(
  WidgetTester tester, {
  double width = 420,
  double scale = 1,
  double debt = 17658.60,
  double? area,
  double pending = 0,
  bool dark = false,
  String? phone,
  VoidCallback? editPhone,
}) async {
  tester.view.physicalSize = Size(width, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final details = CashierDocumentDetails.fromJson({
    'id': 42,
    'account_number': '1234',
    'period_date': '2026-01-01',
    'area': area,
    'phone': phone,
    'totals': {
      'debt_start': 14291.80,
      'charged': 9380.15,
      'paid': 7777.18,
      'recalc': -2111.01,
      'debt_end': debt,
    },
    'penalties_summary': {'count': 2, 'total': 37804.25},
    if (debt < 0) 'advance': {'available': -debt, 'applied_now': 12.34},
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: (dark ? AppTheme.darkTheme : AppTheme.lightTheme)
          .copyWith(platform: TargetPlatform.iOS),
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: CashierHeaderKpi(
            details: details,
            isWide: false,
            pendingPaidSum: pending,
            onEditPhone: editPhone,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

// Учитываем реальную ширину текста после масштабирования FittedBox.
Rect _visibleText(WidgetTester tester, Finder finder) {
  final p = tester.renderObject<RenderParagraph>(finder);
  expect(p.didExceedMaxLines, isFalse);
  return Rect.fromPoints(
    p.localToGlobal(Offset.zero),
    p.localToGlobal(p.size.bottomRight(Offset.zero)),
  );
}

// Фиксируем и неразрывные пробелы, и фактическую строку от цифр до ₽.
Rect _visibleMoney(WidgetTester tester, Finder finder, String value) {
  final rect = _visibleText(tester, finder);
  final p = tester.renderObject<RenderParagraph>(finder);
  final text = p.text.toPlainText();
  expect(text, contains(value));
  final start = text.indexOf(value);
  final boxes = p.getBoxesForSelection(
    TextSelection(baseOffset: start, extentOffset: start + value.length),
  );
  expect(boxes, isNotEmpty);
  for (final box in boxes) {
    expect(box.top, closeTo(boxes.first.top, .5), reason: 'Перенос внутри «$value»');
    final left = p.localToGlobal(Offset(box.left, box.top));
    final right = p.localToGlobal(Offset(box.right, box.top));
    expect(left.dx, greaterThanOrEqualTo(0));
    expect(right.dx, lessThanOrEqualTo(tester.view.physicalSize.width + .01));
  }
  return rect;
}

void _checkContrast(WidgetTester tester, Finder finder) {
  final text = tester.renderObject<RenderParagraph>(finder);
  final parents = find.ancestor(of: finder, matching: find.byType(DecoratedBox));
  final layers = tester.widgetList<DecoratedBox>(parents)
      .map((box) => box.decoration)
      .whereType<BoxDecoration>()
      .map((box) => box.color)
      .whereType<Color>();
  var background = Colors.transparent;
  for (final layer in layers) {
    background = Color.alphaBlend(background, layer);
    if (background.a == 1) break;
  }
  expect(background.a, 1);
  final ink = Color.alphaBlend(text.text.style!.color!, background);
  final values = [ink.computeLuminance(), background.computeLuminance()]..sort();
  expect(
    (values.last + .05) / (values.first + .05),
    greaterThanOrEqualTo(4.5),
    reason: '$finder на фоне $background',
  );
}

Finder _chipValue(String label, String value) => find.descendant(
  of: find.ancestor(of: find.text(label), matching: find.byType(Wrap)).first,
  matching: find.text(value),
);

void main() {
  for (final (debt, caption, value) in [
    (17658.60, 'Итого к оплате', '17\u00A0658,60\u00A0₽'),
    (-350.0, 'Переплата (аванс)', '350,00\u00A0₽'),
    (0.0, 'Итого к оплате', '0\u00A0₽'),
  ]) {
    testWidgets('Касса 420 — «$caption» и $value по краям одной строки', (tester) async {
      await _pumpHeader(tester, debt: debt);
      final row = tester.getRect(_balance);
      final tiles = tester.getRect(
        find.ancestor(of: find.text('На начало'), matching: find.byType(Wrap)),
      );
      expect(row.left, closeTo(tiles.left, 0.5));
      expect(row.right, closeTo(tiles.right, 0.5));
      final label = _visibleText(tester, find.text(caption));
      final amount = _visibleMoney(tester, _amount, value);
      expect(tester.widget<Text>(_amount).data, value);
      expect(label.left - row.left, inInclusiveRange(0, 16));
      expect(row.right - amount.right, inInclusiveRange(0, 16));
      expect(label.center.dy, closeTo(amount.center.dy, 1));
      expect(label.right, lessThan(amount.left));
      expect(amount.height, greaterThan(label.height));
    });
  }

  testWidgets('Касса 320 — крупный текст, аванс и очередь без обрезания', (tester) async {
    await _pumpHeader(tester, width: 320, scale: 1.6, debt: -2962964.39, pending: 25.55);
    final row = tester.getRect(_balance);
    final label = _visibleText(tester, find.text('Переплата (аванс)'));
    const advance = '2\u00A0962\u00A0964,39\u00A0₽';
    const spent = '12,34\u00A0₽';
    final amount = _visibleMoney(tester, _amount, advance);
    final note = _visibleMoney(
      tester,
      find.byKey(const Key('cashier_debt_pending_note')),
      '25,55\u00A0₽',
    );
    expect(tester.widget<Text>(_amount).data, advance);
    expect(label.bottom, lessThan(amount.top));
    expect(amount.left, greaterThan(row.left));
    expect(row.right - amount.right, inInclusiveRange(0, 16));
    expect(note.top, greaterThan(amount.bottom));
    expect(note.bottom, lessThan(row.bottom));
    _visibleMoney(tester, _chipValue('Аванс на счёте', advance), advance);
    _visibleMoney(tester, _chipValue('Зачтён аванс', spent), spent);
  });

  for (final width in [320.0, 375.0, 390.0, 420.0]) {
    testWidgets('Касса $width — суммы в сводке и очереди не переносятся', (tester) async {
      for (final scale in [1.0, 1.6]) {
        await _pumpHeader(tester, width: width, scale: scale, pending: 19650.07);
        _visibleMoney(tester, _amount, '17\u00A0658,60\u00A0₽');
        _visibleMoney(
          tester,
          find.byKey(const Key('cashier_debt_pending_note')),
          '19\u00A0650,07\u00A0₽',
        );
        for (final value in [
          '14\u00A0291,80\u00A0₽',
          '9\u00A0380,15\u00A0₽',
          '7\u00A0777,18\u00A0₽',
          '−2\u00A0111,01\u00A0₽',
          '37\u00A0804,25\u00A0₽',
        ]) {
          _visibleMoney(tester, find.text(value), value);
        }
      }
    });
  }

  for (final dark in [false, true]) {
    testWidgets('Касса — контраст сумм и плашек, тёмная тема $dark', (tester) async {
      for (final debt in [17658.60, -17658.60]) {
        await _pumpHeader(tester, width: 320, dark: dark, debt: debt, pending: 25.55);
        for (final finder in [
          _amount,
          find.byKey(const Key('cashier_debt_pending_note')),
          find.text('14\u00A0291,80\u00A0₽'),
          find.text('9\u00A0380,15\u00A0₽'),
          find.text('7\u00A0777,18\u00A0₽'),
          find.text('−2\u00A0111,01\u00A0₽'),
          find.text('37\u00A0804,25\u00A0₽'),
          if (debt < 0) ...[
            _chipValue('Аванс на счёте', '17\u00A0658,60\u00A0₽'),
            _chipValue('Зачтён аванс', '12,34\u00A0₽'),
          ],
        ]) {
          _checkContrast(tester, finder);
        }
      }
    });
  }

  testWidgets('Касса — телефон с одной иконкой добавления и доступом по правам', (tester) async {
    var edits = 0;
    await _pumpHeader(tester);
    expect(_phone, findsNothing);
    await _pumpHeader(tester, editPhone: () => edits++);
    expect(find.descendant(of: _phone, matching: find.byIcon(Icons.add_call)), findsOneWidget);
    expect(find.text('+ Добавить телефон (WhatsApp)'), findsNothing);
    _visibleText(tester, find.text('Добавить телефон (WhatsApp)'));
    await tester.tap(_phone);
    expect(edits, 1);
    await _pumpHeader(tester, phone: '+79881234567');
    expect(find.text('+7 (988) 123-45-67'), findsOneWidget);
    expect(find.byIcon(Icons.add_call), findsNothing);
  });

  testWidgets('Касса — площадь с запятой без округления и лишнего нуля', (tester) async {
    for (final (area, display) in [
      (87.7, '87,7 м²'),
      (87.76543, '87,76543 м²'),
      (87.0, '87 м²'),
    ]) {
      await _pumpHeader(tester, area: area);
      _visibleText(tester, find.text(display));
    }
    await _pumpHeader(tester);
    expect(find.textContaining('м²'), findsNothing);
  });
}
