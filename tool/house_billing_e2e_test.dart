// Запуск после генерации обезличенного набора ответов FastAPI:
// flutter test --no-pub --dart-define=TEPLO_HOUSE_E2E=/tmp/teplo-house-e2e.json \
//   --dart-define=TEPLO_HOUSE_OUT=/tmp/teplo-house-pdf tool/house_billing_e2e_test.dart
// Вызовы Dio локальные. Для проверки печатного текста и QR внешним сканером
// каждая квитанция занимает первый сектор своего листа.
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/cashier_detail_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/cashier_detail/cashier_header_kpi.dart';
import 'package:teploservice_flutter/screens/cashier_detail/cashier_meters_card.dart';
import 'package:teploservice_flutter/screens/cashier_detail_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/receipt_pdf_generator.dart';
import 'package:teploservice_flutter/services/resource_billing_service.dart';
import 'package:teploservice_flutter/utils/meter_number.dart';
import 'package:teploservice_flutter/widgets/charge_breakdown.dart';
import 'package:teploservice_flutter/widgets/meters/meter_reading_sheet.dart';

import '../test/offline/fake_adapter.dart';

const _source = String.fromEnvironment('TEPLO_HOUSE_E2E');
const _output = String.fromEnvironment('TEPLO_HOUSE_OUT');
const _base = '/api/v1';
const _charge = '$_base/tariffs/mass-charge';
const _roles = {
  'regular',
  'late',
  'expired',
  'owners',
  'split1',
  'split2',
  'shop',
};

class _Operator extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.accountCreate: true,
      PermissionKey.accountRead: true,
      PermissionKey.meterReadings: true,
      PermissionKey.meterRead: true,
    },
  );
}

MeterNumber _number(Object? n) => MeterNumber.parse(n.toString());

void _checkAmounts(
  BillingRow expected,
  Object? opening,
  Object? charged,
  Object? recalc,
  Object? paid,
  Object? closing,
) {
  final amounts = {
    'opening': _number(opening),
    'charged': _number(charged),
    'recalc': _number(recalc),
    'paid': _number(paid),
    'closing': _number(closing),
  };
  for (final item in amounts.entries) {
    expect(item.value, _number(expected[item.key]), reason: item.key);
  }
  expect(
    _number(opening) + _number(charged) + _number(recalc) - _number(paid),
    _number(closing),
  );
}

void _checkSnapshot(BillingRow snapshot, BillingRow expected) {
  expect(snapshot['mode'], expected['mode']);
  expect(snapshot['formula'], expected['formula']);
  expect(_number(snapshot['amount']), _number(expected['charged']));
  for (final key in ['volume', 'rate']) {
    expect(_number(snapshot[key]), _number(expected[key]), reason: key);
  }
}

void _checkReceipt(
  ReceiptDataModel data,
  BillingRow account, {
  bool offline = false,
}) {
  final expected = account['expected'] as BillingRow;
  final services = expected['services'] as BillingRow;
  expect(data.docId, account['document_id']);
  expect(data.services.map((s) => s.key), unorderedEquals(services.keys));
  _checkAmounts(
    expected,
    data.totalDebtStart,
    data.totalCharged,
    data.totalRecalc,
    data.totalPaid,
    _number(data.totalDebt) - _number(data.overpayment),
  );
  for (final s in data.services) {
    final ref = services[s.key] as BillingRow;
    _checkAmounts(ref, s.debtStart, s.charged, s.recalc, s.paid, s.debtEnd);
    _checkSnapshot(s.breakdown!, ref);
    expect(s.summary, isNotEmpty);
  }
  final due = _number(expected['due']);
  expect(_number(data.totalDebt), due);
  if (offline) return;
  if (due.isZero) {
    expect(data.qrBytesBase64, isNull);
    expect(data.qrString, isNull);
  } else {
    // Поля Sum и PersAcc идентичны в CP1251 и UTF-8.
    final payload = latin1.decode(base64Decode(data.qrBytesBase64!)).split('|');
    final cents = due.scaled ~/ BigInt.from(100000);
    expect(payload.where((part) => part.startsWith('Sum=')), ['Sum=$cents']);
    expect(payload.where((part) => part.startsWith('PersAcc=')), [
      'PersAcc=${data.accountNumber}',
    ]);
    expect(_number(data.qrAmount), due);
  }
}

Future<FakeAdapter> _cashier(
  WidgetTester t,
  BillingRow details, {
  BillingRow? flow,
}) async {
  t.view.physicalSize = const Size(1440, 1100);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  final bus = RealtimeEventBus();
  addTearDown(db.close);
  addTearDown(bus.dispose);
  final id = details['id'] as int;
  final accountId = details['account_id'] as int;
  final path = '$_base/payment-documents/$id';
  var applied = false;
  final api = FakeAdapter()
    ..on(
      'GET',
      '$path/details',
      (_) => FakeReply(200, applied ? flow!['after'] : details),
    )
    ..on(
      'GET',
      '$_base/import/xls-details/$accountId',
      (_) => const FakeReply(200, []),
    )
    ..on(
      'GET',
      '$path/operations',
      (_) => FakeReply(200, {'doc_id': id, 'operations': []}),
    );
  if (flow != null) {
    final meter = flow['value']['meter_id'];
    api
      ..on(
        'GET',
        '$_base/meters/by-account/$accountId',
        (_) => FakeReply(200, flow['meters']),
      )
      ..on(
        'GET',
        '$_base/meters/$meter/values',
        (_) => FakeReply(200, flow['history']),
      )
      ..on(
        'POST',
        '$_base/meters/$meter/values',
        (_) => FakeReply(201, flow['value']),
      )
      ..on('POST', '$_charge/preview', (_) => FakeReply(200, flow['preview']))
      ..on('POST', _charge, (_) {
        applied = true;
        return FakeReply(200, flow['result']);
      });
  }
  final dio = fakeDio(api);
  addTearDown(dio.close);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        dioProvider.overrideWithValue(dio),
        realtimeEventBusProvider.overrideWithValue(bus),
        isOfflineProvider.overrideWithValue(false),
        outboxActorScopeProvider.overrideWithValue(
          const OutboxActorScope(organizationId: 1, userId: 1),
        ),
        outboxSyncActivityProvider.overrideWith(
          (_) => const Stream<OutboxSyncActivity>.empty(),
        ),
        permissionStateProvider.overrideWith(_Operator.new),
      ],
      child: MaterialApp(home: CashierDetailScreen(docId: id)),
    ),
  );
  await t.pumpAndSettle();
  expect(find.byType(CashierHeaderKpi), findsOneWidget);
  return api;
}

Future<void> _tap(WidgetTester t, Finder target) async {
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target);
  await t.pumpAndSettle();
}

void _checkHeader(WidgetTester t, BillingRow expected) {
  final header = find.byType(CashierHeaderKpi);
  final totals = t.widget<CashierHeaderKpi>(header).details.totals;
  _checkAmounts(
    expected,
    totals.debtStart,
    totals.charged,
    totals.recalc,
    totals.paid,
    totals.debtEnd,
  );
  final advance = _number(expected['closing']).isNegative;
  expect(
    find.descendant(
      of: header,
      matching: find.text(advance ? 'Переплата (аванс)' : 'Итого к оплате'),
    ),
    findsOneWidget,
  );
  final value = t
      .widget<Text>(find.byKey(const Key('cashier_debt_badge_amount')))
      .data!;
  expect(
    _number(value.replaceAll('₽', '')),
    advance ? -_number(expected['closing']) : _number(expected['closing']),
  );
  final visible = t
      .widgetList<Text>(
        find.descendant(of: header, matching: find.byType(Text)),
      )
      .map((w) => w.data ?? '')
      .where((text) => text.endsWith('₽'))
      .map((text) => text.replaceAll('₽', '').replaceAll('−', '-'))
      .map(MeterNumber.tryParse)
      .whereType<MeterNumber>()
      .toList();
  for (final key in ['opening', 'charged', 'recalc', 'paid']) {
    final n = _number(expected[key]);
    expect(
      visible.remove(key == 'opening' && n.isNegative ? -n : n),
      isTrue,
      reason: 'KPI $key',
    );
  }
}

Future<void> _checkCashier(WidgetTester t, BillingRow account) async {
  final expected = account['expected'] as BillingRow;
  final services = expected['services'] as BillingRow;
  await _cashier(t, account['cashier']);
  _checkHeader(t, expected);
  final header = find.byType(CashierHeaderKpi);
  final details = t.widget<CashierHeaderKpi>(header).details;
  expect(details.id, account['document_id']);
  expect(details.accountId, account['account_id']);
  _checkReceipt(
    ReceiptDataModel.fromLocalDetails(details),
    account,
    offline: true,
  );
  await _tap(t, find.descendant(of: header, matching: find.text('Начислено')));
  expect(find.text('Расчёт начислений'), findsOneWidget);
  expect(find.byType(ChargeBreakdownCard), findsNWidgets(services.length));
  for (final service in services.entries) {
    final ref = service.value as BillingRow;
    final card = find.byWidgetPredicate(
      (w) => w is ChargeBreakdownCard && w.line['service'] == service.key,
    );
    _checkSnapshot(t.widget<ChargeBreakdownCard>(card).line, ref);
    expect(
      find.descendant(of: card, matching: find.text(ref['formula'])),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: card,
        matching: find.text(billingNumber(ref['charged'], money: true)),
      ),
      findsOneWidget,
    );
    if (!_number(ref['recalc']).isZero) {
      expect(
        find.descendant(
          of: card,
          matching: find.text(
            'Перерасчёт ${billingNumber(ref['recalc'], money: true)}',
          ),
        ),
        findsOneWidget,
      );
    }
  }
  await _tap(t, find.text('Закрыть'));
  await t.pumpWidget(const SizedBox.shrink());
  await t.pump(Duration.zero);
}

Future<void> _enterReading(WidgetTester t, BillingRow flow) async {
  final value = flow['value'] as BillingRow;
  final before = flow['before'] as BillingRow;
  final after = flow['after'] as BillingRow;
  final preview = flow['preview'] as BillingRow;
  final api = await _cashier(t, before, flow: flow);
  expect(find.byType(CashierMetersCard), findsOneWidget);
  await _tap(
    t,
    find.byKey(Key('cashier_meter_add_reading_${value['meter_id']}')),
  );
  final sheet = find.byType(MeterReadingSheet);
  expect(sheet, findsOneWidget);
  final date = DateTime.parse(value['reading_date']);
  await _tap(
    t,
    find.descendant(
      of: sheet,
      matching: find.byIcon(Icons.calendar_today_rounded),
    ),
  );
  final picker = find.byType(DatePickerDialog);
  await _tap(
    t,
    find.descendant(of: picker, matching: find.byIcon(Icons.edit_outlined)),
  );
  await t.enterText(
    find.descendant(of: picker, matching: find.byType(TextField)),
    '${date.month}/${date.day}/${date.year}',
  );
  await _tap(t, find.text('OK'));
  await t.enterText(
    find.byKey(const Key('meter_reading_t1_field')),
    flow['input'].toString().replaceAll('.', ','),
  );
  await t.pumpAndSettle();
  expect(find.byKey(const Key('meter_reading_error_banner')), findsNothing);
  expect(
    find.descendant(
      of: sheet,
      matching: find.textContaining('${billingNumber(value['delta_t1'])} м³'),
    ),
    findsWidgets,
  );
  await _tap(t, find.byKey(const Key('meter_reading_submit_btn')));
  final records = api.requests.where((r) => r.method == 'POST');
  final reading = records.singleWhere((r) => r.path.endsWith('/values'));
  expect(reading.data['source'], 'cashier');
  expect(reading.data['resource'], 'hot_water');
  expect(reading.data['meter_resource_id'], value['meter_resource_id']);
  expect(reading.data['reading_date'], value['reading_date']);
  expect(_number(reading.data['value_t1']), _number(value['value_t1']));
  expect(reading.headers['Idempotency-Key'], isNotEmpty);
  final command = {
    'resource_only': true,
    'resource': 'hot_water',
    'account_id': before['account_id'],
    'period_date': before['period_date'],
  };
  expect(records.singleWhere((r) => r.path.endsWith('/preview')).data, command);
  expect(records.where((r) => r.path.endsWith('/mass-charge')), isEmpty);
  expect(
    find.text(billingNumber(preview['payable_exact'], money: true)),
    findsWidgets,
  );
  for (final line in billingRows(preview['lines'])) {
    expect(line['account_id'], before['account_id']);
    expect(find.text(line['formula']), findsWidgets);
  }
  await _tap(t, find.text('Обновить начисление ЛС'));
  final post = records.singleWhere((r) => r.path.endsWith('/mass-charge'));
  expect(post.data, {...command, 'preview_revision': preview['revision']});
  expect(post.headers['Idempotency-Key'], isNotEmpty);
  expect(api.calls.where((c) => c.endsWith('/details')), hasLength(2));
  final result = t
      .widget<CashierHeaderKpi>(find.byType(CashierHeaderKpi))
      .details;
  expect(_number(result.totals.charged), _number(after['totals']['charged']));
  expect(_number(result.totals.debtEnd), _number(after['totals']['debt_end']));
  for (final line in billingRows(preview['lines'])) {
    expect(
      result.raw['charge_breakdown'][line['service']]['formula'],
      line['formula'],
    );
  }
  await t.pumpWidget(const SizedBox.shrink());
  await t.pump(Duration.zero);
}

Future<void> _printMonth(BillingRow month) async {
  final receipts = <ReceiptDataModel>[];
  final period = month['period'].toString().substring(0, 7);
  for (final account in billingRows(month['accounts'])) {
    final receipt = ReceiptDataModel.fromJson(account['receipt']);
    final batch = ReceiptDataModel.fromJson({
      'org': month['org'],
      ...account['batch_receipt'] as BillingRow,
    });
    _checkReceipt(receipt, account);
    _checkReceipt(batch, account);
    expect(batch.accountNumber, receipt.accountNumber);
    receipts.add(batch);
    for (final size in [1, 4, 8]) {
      final pdf = await ReceiptPdfGenerator.generateBatch(
        [batch],
        template: 'epd43',
        perPage: size,
      );
      expect(pdf, isNotNull);
      expect(ascii.decode(pdf!.sublist(0, 5)), '%PDF-');
      if (_output.isNotEmpty) {
        final file = File(
          '$_output/staff-$period-${account['role']}-$size.pdf',
        );
        await file.writeAsBytes(pdf);
      }
    }
  }
  // Неполные и полные листы с разными адресатами, включая границу страниц.
  for (final size in [4, 8]) {
    final pdf = await ReceiptPdfGenerator.generateBatch(
      [...receipts, receipts.first],
      template: 'epd43',
      perPage: size,
    );
    expect(pdf, isNotNull);
    if (_output.isNotEmpty) {
      await File('$_output/staff-$period-grid-$size.pdf').writeAsBytes(pdf!);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (_source.isEmpty) {
    throw ArgumentError('Укажите --dart-define=TEPLO_HOUSE_E2E=<файл>');
  }
  final months = billingRows(
    jsonDecode(File(_source).readAsStringSync())['months'],
  );
  if (_output.isNotEmpty) Directory(_output).createSync(recursive: true);
  test('Пять расчётных периодов и семь счетов ежемесячно', () {
    expect(months.map((m) => m['period']).toSet(), hasLength(5));
    for (final month in months) {
      expect(
        billingRows(month['accounts']).map((a) => a['role']),
        unorderedEquals(_roles),
      );
    }
  });
  for (final month in months) {
    final period = month['period'];
    final accounts = billingRows(month['accounts']);
    test(
      '$period · Квитанции из двух API, суммы и QR · 1/4/8 на А4',
      () => _printMonth(month),
    );
    for (final account in accounts) {
      testWidgets(
        '$period · Касса · ${account['role']}',
        (t) => _checkCashier(t, account),
      );
    }
    testWidgets(
      '$period · Ввод ГВС в кассе и подтверждение начисления',
      (t) => _enterReading(
        t,
        accounts.singleWhere((a) => a['role'] == 'regular')['cashier_flow'],
      ),
    );
  }
}
