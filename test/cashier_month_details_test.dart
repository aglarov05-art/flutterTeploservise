import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/cashier_detail_models.dart';
import 'package:teploservice_flutter/screens/cashier_detail/cashier_month_card.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';
import 'package:teploservice_flutter/utils/money_format.dart';

void main() {
  test('Копирование денежных сумм сохраняет знаки, группировку и копейки', () {
    const signed = '−1\u00A0234\u00A0567,89\u00A0₽';
    expect(formatRubForUi(-1234567.89), signed);
    expect(
      formatRubForUi(10500, showSign: true, trimZeroCents: true),
      '+10\u00A0500\u00A0₽',
    );
    expect(parseMoneyInput(signed.replaceAll('₽', '')), -1234567.89);
    expect(formatRub(-1234567.89), '−1 234 567,89 ₽');
  });

  final details = CashierDocumentDetails.fromJson({
    'id': 42,
    'period_date': '2026-12-01',
    'services': [
      {
        'key': 'heat',
        'label': 'Теплоснабжение (отопление и подогрев воды)',
        'charged': 1234567.89,
        'paid': 230000,
        'recalc': -600.05,
      },
      {'key': 'water', 'label': 'Водоснабжение', 'charged': 501.46},
      {'key': 'parking', 'label': 'Парковка'},
    ],
    'period_history': [
      {
        'id': 42,
        'period_date': '2026-12-01',
        'is_current': true,
        'is_debt': true,
        'prev_balance': -102030.49,
        'charged': 1235069.35,
        'paid': 230000,
        'recalc': -600.05,
        'balance': 902439.17,
        'computed_balance': 902438.81,
      },
      {
        'id': 41,
        'period_date': '2026-11-01',
        'is_current': true,
        'balance': -102030.49,
        'is_overpayment': true,
      },
    ],
  });
  Future<void> pump(
    WidgetTester t,
    double width,
    double scale, {
    int index = 0,
    ValueChanged<int>? open,
  }) async {
    t.view.physicalSize = Size(width, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    t.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.pumpWidget(
      MaterialApp(
        theme: width == 320 ? AppTheme.darkTheme : AppTheme.lightTheme,
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(27),
            child: CashierMonthCard(
              period: details.periodHistory[index],
              details: details,
              expanded: true,
              onToggle: () {},
              onOpenPeriodDoc:
                  open ?? (_) => fail('Повторное открытие текущего документа'),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  }

  for (final (width, scale) in [(320.0, 2.0), (375.0, 1.6), (420.0, 1.0)]) {
    testWidgets(
      'Крупные суммы и знаки перерасчётов при ширине $width и масштабе $scale',
      (t) async {
        await pump(t, width, scale);
        for (final label in [
          'Вх. аванс',
          'Перерасчёт',
          'Начислено по услугам',
          'Перерасчёты по услугам',
          'Оплачено по услугам',
          'Водоснабжение',
          'Ручная корректировка сальдо',
          '+0,36\u00A0₽',
          '102\u00A0030,49\u00A0₽',
          '902\u00A0439,17\u00A0₽',
          '1\u00A0234\u00A0567,89\u00A0₽',
        ]) {
          expect(find.text(label), findsOneWidget);
        }
        expect(find.text('−600,05\u00A0₽'), findsNWidgets(2));
        expect(find.text('Парковка'), findsNothing);
        expect(find.text('Открыть документ'), findsNothing);
        final texts = find.byWidgetPredicate(
          (w) => w is Text && (w.data?.contains('₽') ?? false),
        );
        expect(texts, findsNWidgets(10));
        for (final e in texts.evaluate()) {
          final text = (e.widget as Text).data!;
          expect(text, isNot(contains(' ')));
          final p = e.findRenderObject()! as RenderParagraph;
          expect(p.didExceedMaxLines, isFalse);
          final boxes = p.getBoxesForSelection(
            TextSelection(baseOffset: 0, extentOffset: text.length),
          );
          expect(boxes.map((b) => b.top).toSet(), hasLength(1));
          expect(
            p.localToGlobal(Offset(p.size.width, 0)).dx,
            lessThanOrEqualTo(width - 27),
          );
        }
      },
    );
  }

  testWidgets(
    'Другой документ с ошибочной пометкой текущего не получает чужие услуги',
    (t) async {
      int? opened;
      await pump(t, 320, 1.6, index: 1, open: (id) => opened = id);
      expect(find.text('Начислено по услугам'), findsNothing);
      expect(find.text('Водоснабжение'), findsNothing);
      await t.tap(find.text('Открыть документ'));
      expect(opened, 41);
    },
  );
}
