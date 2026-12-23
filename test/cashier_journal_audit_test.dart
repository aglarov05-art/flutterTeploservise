import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/cashier_detail_models.dart';
import 'package:teploservice_flutter/screens/cashier_detail/cashier_unified_history.dart';

const _payment = {
  'id': 42,
  'operation_type': 'payment',
  'service': 'heating',
  'service_label': 'heating',
  'field_name': 'paid_heating',
  'amount': 950.25,
  'old_value': 50,
  'new_value': 1000.25,
  'old_debt_end': 1500,
  'new_debt_end': 549.75,
  'created_by': 5,
  'created_by_name': 'Вера Иванова',
  'payment_method': 'bank',
  'payment_date': '2026-10-25',
  'created_at': '2026-10-26T14:07:03',
  'period_from': '2026-09-01',
  'period_to': '2026-10-01',
  'tx_group_id': 'internal-group',
};

Future<void> _openJournal(
  WidgetTester tester,
  List<Map<String, dynamic>> rows, {
  void Function({String? txGroupId, int? operationId})? onReceipt,
  ValueChanged<int>? onScan,
}) async {
  tester.view.physicalSize = const Size(360, 840);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: CashierUnifiedHistory(
            details: CashierDocumentDetails.fromJson({
              'id': 77,
              'account_number': '001234',
              'period_date': '2026-10-01',
              'location_name': 'ул. Садовая, дом 8',
              'address': 'ул. Садовая, дом 8, кв. 21А',
              'fio': 'Фамилия жильца',
            }),
            operationsPage: CashierOperationsPage.fromJson({
              'doc_id': 77,
              'operations': rows,
            }),
            operationsLoading: false,
            xlsDetails: const [],
            onLoadOperations: () {},
            onOpenPeriodDoc: (_) {},
            onOpenReceipt: onReceipt ?? ({txGroupId, operationId}) {},
            canReadReceiptScan: onScan != null,
            onOpenReceiptScan: onScan,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final journal = find.byKey(const Key('history_tab_journal'));
  await tester.ensureVisible(journal);
  await tester.tap(journal);
  await tester.pumpAndSettle();
}

Finder _detail(String text) => find.descendant(
  of: find.byType(BottomSheet),
  matching: find.textContaining(text),
);

void main() {
  testWidgets('В журнале открывается платёж, кнопки чека и скана независимы', (
    tester,
  ) async {
    int? scan;
    (String?, int?)? receipt;
    await _openJournal(
      tester,
      [
        {
          ..._payment,
          'client_created_at': '2026-10-25T18:35:12',
          'reconcile_item_id': 203,
          'note': 'За два месяца',
        },
        {
          ..._payment,
          'id': 41,
          'service': 'hot_water',
          'service_label': 'Горячая вода',
          'field_name': 'paid_hot_water',
          'amount': 40,
          'old_value': 0,
          'new_value': 40,
          'old_debt_end': 40,
          'new_debt_end': 0,
        },
      ],
      onReceipt: ({txGroupId, operationId}) =>
          receipt = (txGroupId, operationId),
      onScan: (id) => scan = id,
    );
    expect(find.text('990,25\u00A0₽'), findsOneWidget);
    expect(find.textContaining('Отопление'), findsOneWidget);
    expect(find.textContaining('paid_'), findsNothing);
    expect(find.textContaining('heating'), findsNothing);
    await tester.tap(find.byKey(const Key('journal_receipt_scan_btn_203')));
    await tester.tap(find.byKey(const Key('journal_receipt_btn_42')));
    await tester.pumpAndSettle();
    expect(scan, 203);
    expect(receipt, ('internal-group', 42));
    expect(find.byType(BottomSheet), findsNothing);

    await tester.tap(find.text('Оплата'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    for (final text in [
      '990,25 ₽',
      'Вера Иванова',
      'Садовая',
      '21А',
      '001234',
      'Банк',
      '25.10.2026',
      '14:07:03',
      '18:35:12',
      'За два месяца',
      'Отопление',
      'Горячая вода',
      '1 000,25 ₽',
      '549,75 ₽',
    ]) {
      expect(_detail(text), findsWidgets, reason: text);
    }
    for (final text in [
      'internal-group',
      'paid_',
      'heating',
      'bank',
      'Фамилия жильца',
    ]) {
      expect(find.textContaining(text), findsNothing);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Две отмены одного платежа разделены восстановлением даже в одну секунду',
    (tester) async {
      final undo = {
        ..._payment,
        'operation_type': 'undo',
        'note': 'Отмена операции #42 (payment)',
        'amount': -950.25,
        'old_value': 1000.25,
        'new_value': 50,
        'old_debt_end': 549.75,
        'new_debt_end': 1500,
      };
      await _openJournal(tester, [
        {...undo, 'id': 48},
        {
          ...undo,
          'id': 47,
          'service': 'heating',
          'note': 'Отмена операции #43 (recalc)',
          'field_name': 'recalc_heating',
          'amount': 0.25,
          'old_value': -0.25,
          'new_value': 0,
        },
        {
          ..._payment,
          'id': 46,
          'operation_type': 'redo',
          'note': 'Восстановление операции #42 (payment)',
          'is_undone': true,
        },
        {...undo, 'id': 45, 'is_undone': true},
        {..._payment, 'is_undone': true},
      ]);
      for (final id in [48, 46, 45, 42]) {
        expect(find.byKey(Key('journal_operation_$id')), findsOneWidget);
      }
      expect(find.text('−950,25\u00A0₽'), findsNWidgets(2));
      expect(find.textContaining('(payment)'), findsNothing);
      expect(find.textContaining('recalc'), findsNothing);
      await tester.tap(find.text('Отмена операции').first);
      await tester.pumpAndSettle();
      expect(_detail('Отменена оплата'), findsOneWidget);
      expect(_detail('950,25 ₽'), findsWidgets);
      expect(_detail('1 500,00 ₽'), findsWidgets);
      expect(_detail('Перерасчёт'), findsWidgets);
      expect(_detail('№45'), findsNothing);
      expect(_detail('payment'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Отдельное округление не уменьшает сумму чека и не меняет его номер',
    (tester) async {
      await _openJournal(tester, [
        {
          ..._payment,
          'id': 43,
          'operation_type': 'recalc',
          'note': 'Списание копеек округления при оплате',
          'field_name': 'recalc_heating',
          'amount': -0.25,
          'old_value': 0,
          'new_value': -0.25,
          'old_debt_end': 0.25,
          'new_debt_end': 0,
        },
        {..._payment, 'old_debt_end': 950.5, 'new_debt_end': 0.25},
      ]);
      expect(find.text('950,25\u00A0₽'), findsOneWidget);
      expect(find.textContaining('округление'), findsOneWidget);
      expect(find.byKey(const Key('journal_receipt_btn_42')), findsOneWidget);
      await tester.tap(find.text('Оплата'));
      await tester.pumpAndSettle();
      expect(_detail('Принята оплата · 950,25 ₽'), findsOneWidget);
      expect(_detail('Перерасчёт'), findsWidgets);
      expect(_detail('−0,25 ₽'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );
}
