import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/cashier_detail_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/offline_edit_permission.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/account_dossier_360_screen.dart';
import 'package:teploservice_flutter/screens/cashier_detail/cashier_operation_panel.dart';
import 'package:teploservice_flutter/screens/cashier_detail/cashier_unified_history.dart';
import 'package:teploservice_flutter/screens/cashier_detail_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/utils/money_format.dart';

class _Permissions extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.accountCreate: true,
      PermissionKey.accountUpdate: true,
      PermissionKey.accountRead: true,
    },
  );
}

Map<String, dynamic> _details(int doc) => {
  'id': doc,
  'account_id': doc + 100,
  'account_number': 'Л-$doc',
  'period_date': '2026-09-01',
  'updated_at': '2026-09-01T10:00:00Z',
  'document_status': 'debt',
  'is_latest_period': true,
  'services': [
    {'key': 'maintenance', 'label': 'ТО', 'charged': 100, 'debt_end': 100},
    {
      'key': 'heating',
      'label': 'Отопление',
      'charged': 50.35,
      'debt_end': 50.35,
    },
  ],
  'totals': {'debt_end': 150.35, 'charged': 150.35},
  'debt_breakdown': [
    {'kind': 'period', 'period_date': '2026-09-01', 'amount': 150.35},
  ],
};

class _Fixture {
  final requests = <RequestOptions>[];
  final bus = RealtimeEventBus();
  final doc = ValueNotifier(77);
  Iterable<RequestOptions> get previews =>
      requests.where((r) => r.path.endsWith('preview-operation'));
  Iterable<RequestOptions> get writes => requests.where(
    (r) => r.method == 'POST' && !r.path.endsWith('preview-operation'),
  );
  bool cap = false;
  bool pending = false;
  bool timeout = false;
  late final complete = Completer<void>();
  late final opened = <String?>[];
  Future<void> open(
    WidgetTester tester, {
    double width = 1024,
    bool full = false,
    bool sheet = false,
    CashierPaySubMode mode = CashierPaySubMode.smart,
  }) async {
    tester.view.physicalSize = Size(width, 960);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(bus.dispose);
    final dio = Dio();
    addTearDown(dio.close);
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          requests.add(options);
          final isWrite =
              options.method == 'POST' &&
              !options.path.endsWith('preview-operation');
          if (isWrite && pending) await complete.future;
          if (isWrite && timeout) {
            handler.reject(
              DioException(
                requestOptions: options,
                type: DioExceptionType.receiveTimeout,
              ),
            );
            return;
          }
          final data = switch (options.path) {
            '/payment-documents/77/details' => _details(77),
            '/payment-documents/77/operations' => {'operations': []},
            '/import/xls-details/177' => [],
            '/payment-documents/77/preview-operation' => {
              'doc_id': 77,
              'operation': options.data['operation'],
              'can_apply': true,
              'totals_diff': {'new_debt_end': 0},
            },
            '/payment-documents/77/pay-auto' => {
              'status': 'ok',
              'tx_group_id': 'ТХ-77',
              if (cap) ...{'total_paid': 150.35, 'capped_excess': 49.65},
            },
            _ => {},
          };
          handler.resolve(
            Response(requestOptions: options, data: data, statusCode: 200),
          );
        },
      ),
    );
    Widget panel() => SingleChildScrollView(
      child: ValueListenableBuilder<int>(
        valueListenable: doc,
        builder: (_, id, _) => CashierOperationPanel(
          details: CashierDocumentDetails.fromJson(_details(id)),
          canCreate: true,
          canUpdate: true,
          inBottomSheet: sheet,
          initialPaySubMode: mode,
          onOperationSuccess: () {},
          onOpenReceipt: ({txGroupId, operationId}) => opened.add(txGroupId),
        ),
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          isOfflineProvider.overrideWithValue(false),
          canEditOfflineProvider.overrideWithValue(false),
          realtimeEventBusProvider.overrideWithValue(bus),
          permissionStateProvider.overrideWith(_Permissions.new),
          outboxActorScopeProvider.overrideWithValue(
            const OutboxActorScope(organizationId: 1, userId: 2),
          ),
          outboxDocItemsProvider(
            77,
          ).overrideWith((_) => Stream.value(const [])),
          outboxSummaryProvider.overrideWith(
            (_) => Stream.value(const OutboxSummary()),
          ),
          outboxSyncActivityProvider.overrideWith((_) => const Stream.empty()),
        ],
        child: MaterialApp(
          home: full
              ? const CashierDetailScreen(docId: 77)
              : Scaffold(
                  body: sheet
                      ? Builder(
                          builder: (ctx) => TextButton(
                            onPressed: () => showModalBottomSheet<void>(
                              context: ctx,
                              isScrollControlled: true,
                              builder: (_) => panel(),
                            ),
                            child: const Text('Оплатить'),
                          ),
                        )
                      : panel(),
                ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (sheet) await _tap(tester, find.text('Оплатить'));
  }
}

Finder _key(String v) => find.byKey(Key(v));
Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _amount(WidgetTester tester, String value, {int field = 0}) async {
  final charge = _key('cashier_charge_amount_field');
  await tester.enterText(
    charge.evaluate().isNotEmpty
        ? charge
        : find
              .descendant(
                of: find.byType(CashierOperationPanel),
                matching: find.byType(TextField),
              )
              .at(field),
    value,
  );
  await tester.pump(const Duration(milliseconds: 380));
  await tester.pumpAndSettle();
}

void main() {
  late _Fixture f;
  setUp(() => f = _Fixture());
  testWidgets('Ctrl+Enter в кассе использует валидацию и защиту от повторов', (tester) async {
    Future<void> submit() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump(const Duration(milliseconds: 100));
    }

    f.pending = true;
    await f.open(tester);
    await _amount(tester, '4,,9');
    await submit();
    expect(f.writes, isEmpty);
    expect(_key('cashier_validation_error'), findsOneWidget);
    await _amount(tester, '35,40');
    await submit();
    await submit();
    expect(f.writes.single.path, '/payment-documents/77/pay-auto');
    f.complete.complete();
    await tester.pumpAndSettle();
    expect(f.writes, hasLength(1));
  });

  for (final width in [320.0, 960.0]) {
    testWidgets('Порядок расчёта и время на вкладках истории, ширина $width', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 940);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const day = '2026-12-15';
      final details = CashierDocumentDetails.fromJson({
        ..._details(77),
        'period_date': '2026-12-01',
        'totals': {
          'charged': 200,
          'paid': 50.25,
          'recalc': -10.25,
          'debt_end': 139.50,
        },
        'ledger': [
          for (final (kind, label, amount, balance) in [
            ('charge', 'Начисление', 200.0, 200.0),
            ('recalc', 'Перерасчёт', -10.25, 189.75),
            ('payment', 'Оплата', -50.25, 139.50),
          ])
            {
              'kind': kind,
              'label': label,
              'date': day,
              'doc_id': 77,
              'amount': amount,
              'balance_after': balance,
            },
        ],
      });
      final page = CashierOperationsPage.fromJson({
        'doc_id': 77,
        'operations': [
          for (final (id, kind, amount, time) in [
            (3, 'recalc', -10.25, '16:58'),
            (2, 'payment', 50.25, '16:50'),
            (1, 'charge', 200.0, '16:40'),
          ])
            {
              'id': id,
              'operation_type': kind,
              'amount': amount,
              'payment_date': day,
              'created_at': '${day}T$time:00',
            },
        ],
      });
      final history = CashierUnifiedHistory(
        details: details,
        operationsPage: page,
        operationsLoading: false,
        xlsDetails: const [],
        onLoadOperations: () {},
        onOpenPeriodDoc: (_) {},
        onOpenReceipt: ({txGroupId, operationId}) {},
        fillHeight: width >= 720,
        isolateScroll: width >= 720,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: width >= 720
                ? history
                : SingleChildScrollView(child: history),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('начисления → перерасчёты → оплаты'),
        findsOneWidget,
      );
      expect(find.textContaining('«Журнал»'), findsOneWidget);
      final payment = find.textContaining('139,50\u00A0₽');
      final recalc = find.textContaining('189,75\u00A0₽');
      expect(
        tester.getTopLeft(payment).dy,
        lessThan(tester.getTopLeft(recalc).dy),
      );
      await _tap(tester, find.text('Перерасчёты'));
      expect(recalc, findsOneWidget);
      expect(payment, findsNothing);
      expect(
        find.textContaining('начисления → перерасчёты → оплаты'),
        findsOneWidget,
      );
      await _tap(tester, _key('history_tab_journal'));
      expect(
        find.textContaining('начисления → перерасчёты → оплаты'),
        findsNothing,
      );
      expect(
        tester.getTopLeft(find.textContaining('16:58')).dy,
        lessThan(tester.getTopLeft(find.textContaining('16:50')).dy),
      );
      expect(tester.takeException(), isNull);
    });
  }
  for (final width in [719.0, 720.0, 960.0]) {
    testWidgets(
      'Ф13. Досье 360 открывает ЛС 177 из документа 77 на ширине $width',
      (tester) async {
        await f.open(tester, full: true, width: width);
        if (width < 720) {
          await _tap(tester, _key('cashier_appbar_more_btn'));
          await _tap(tester, find.text('Досье 360° (жалобы и оплаты)'));
        } else {
          await _tap(tester, find.byTooltip('Досье 360° (жалобы и оплаты)'));
        }
        expect(
          tester
              .widget<AccountDossier360Screen>(
                find.byType(AccountDossier360Screen),
              )
              .accountId,
          177,
        );
        expect(f.writes, isEmpty);
      },
    );
  }

  testWidgets(
    'Начисление 0 → 123,45. Старая ошибка снимается, своё начисление не выдаётся за внешнее',
    (tester) async {
      await f.open(tester, full: true, width: 600);
      await _tap(tester, find.text('Принять оплату'));
      await _tap(tester, _key('cashier_mode_charge'));
      await _amount(tester, '0');
      await _tap(tester, _key('cashier_sheet_submit_btn'));
      expect(_key('cashier_validation_error'), findsOneWidget);
      expect(f.writes, isEmpty);
      await _amount(tester, '123,45');
      await tester.enterText(_key('cashier_note_field'), 'Исправлен ввод');
      await tester.pumpAndSettle();
      expect(f.previews.last.data['amount'], 123.45);
      expect(_key('cashier_validation_error'), findsNothing);
      await _tap(tester, _key('cashier_sheet_submit_btn'));
      expect(f.writes.single.path, '/payment-documents/77/charge');
      expect(f.writes.single.data['amount'], 123.45);
      expect(f.writes.single.data['note'], 'Исправлен ввод');
      expect(
        find.textContaining('Проверьте сумму перед подтверждением'),
        findsNothing,
      );
      f.bus.publish(
        RealtimeDomainEvent(
          entityType: 'payment_document',
          entityId: '77',
          entityIdInt: 77,
          action: RealtimeAction.update,
          rawAction: 'update',
          receivedAt: DateTime.now(),
        ),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Проверьте сумму перед подтверждением'),
        findsOneWidget,
      );
    },
  );
  testWidgets(
    'Собственное начисление перечитывает документ без ложного предупреждения',
    (tester) async {
      await f.open(tester, full: true, width: 600);
      await _tap(tester, find.text('Принять оплату'));
      await _tap(tester, _key('cashier_mode_charge'));
      await _amount(tester, '123,45');
      await _tap(tester, _key('cashier_sheet_submit_btn'));
      expect(f.writes, hasLength(1));
      expect(
        f.requests.where((r) => r.path.endsWith('/details')),
        hasLength(2),
      );
      expect(
        find.textContaining('Проверьте сумму перед подтверждением'),
        findsNothing,
      );
    },
  );
  testWidgets('Корректировка. Ошибки суммы и причины исчезают независимо', (
    tester,
  ) async {
    await f.open(tester);
    await _tap(tester, _key('cashier_mode_correct'));
    final value = _key('cashier_correct_value_field');
    final note = _key('cashier_note_field');
    await tester.enterText(value, 'bad');
    await tester.enterText(note, 'x');
    await _tap(tester, _key('cashier_sheet_submit_btn'));
    expect(f.writes, isEmpty);
    expect(tester.widget<TextField>(value).decoration!.errorText, isNotNull);
    expect(tester.widget<TextField>(note).decoration!.errorText, isNotNull);
    await tester.enterText(value, '-0,03');
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(value).decoration!.errorText, isNull);
    expect(tester.widget<TextField>(note).decoration!.errorText, isNotNull);
    expect(_key('cashier_validation_error'), findsOneWidget);
    await tester.enterText(note, 'Правка долга');
    await tester.pumpAndSettle();
    expect(_key('cashier_validation_error'), findsNothing);
    await _tap(tester, _key('cashier_sheet_submit_btn'));
    expect(f.writes.single.path, '/payment-documents/77/correct');
    expect(f.writes.single.data['value'], -0.03);
    expect(f.writes.single.data['note'], 'Правка долга');
  });
  testWidgets(
    'Правка текста не прячет ошибку отправки или неопределённый результат',
    (tester) async {
      f.timeout = true;
      await f.open(tester);
      await _amount(tester, '45,05');
      await _tap(tester, _key('cashier_sheet_submit_btn'));
      expect(_key('cashier_validation_error'), findsOneWidget);
      await _amount(tester, '45,06');
      await tester.enterText(_key('cashier_note_field'), 'Проверить');
      await tester.pumpAndSettle();
      expect(_key('cashier_validation_error'), findsOneWidget);
      expect(f.writes, hasLength(1));
    },
  );
  testWidgets(
    'Ручная оплата с опечаткой во второй сумме не проводится частично',
    (tester) async {
      await f.open(tester, mode: CashierPaySubMode.manual);
      await _amount(tester, '25,50');
      await _amount(tester, '4,,9', field: 1);
      await _tap(tester, _key('cashier_sheet_submit_btn'));
      expect(f.writes, isEmpty);
      expect(_key('cashier_validation_error'), findsOneWidget);
      await _amount(tester, '4,90', field: 1);
      expect(_key('cashier_validation_error'), findsNothing);
      await _tap(tester, _key('cashier_sheet_submit_btn'));
      expect(f.writes.single.data['paid_maintenance'], 25.5);
      expect(f.writes.single.data['paid_heating'], 4.9);
    },
  );
  testWidgets(
    'Неполная группировка и лишние доли копеек недопустимы, 1 200,01 принимается',
    (tester) async {
      await f.open(tester);
      for (final value in ['1 2,35', '5.555', '1e3']) {
        await _amount(tester, value);
        await _tap(tester, _key('cashier_sheet_submit_btn'));
        expect(f.writes, isEmpty, reason: value);
      }
      await _amount(tester, '1 200,01');
      await _tap(tester, _key('cashier_sheet_submit_btn'));
      expect(f.writes.single.data['total_amount'], 1200.01);
    },
  );
  testWidgets(
    'При ограничении долгом результат показывает зачисленную сумму и остаток',
    (tester) async {
      f.cap = true;
      await f.open(tester);
      await _amount(tester, '200');
      await _tap(tester, _key('cashier_cap_to_debt_switch'));
      await _tap(tester, _key('cashier_sheet_submit_btn'));
      expect(f.writes.single.data['overpayment_mode'], 'cap_to_debt');
      final snack = find.byType(SnackBar);
      for (final amount in [150.35, 49.65]) {
        expect(
          find.descendant(
            of: snack,
            matching: find.textContaining(formatRubForUi(amount)),
          ),
          findsOneWidget,
        );
      }
    },
  );
  testWidgets(
    'Кнопка «Чек» после закрытия панели открывает конкретную оплату',
    (tester) async {
      await f.open(tester, sheet: true);
      await _amount(tester, '123,45');
      await _tap(tester, _key('cashier_sheet_submit_btn'));
      expect(find.byType(CashierOperationPanel), findsNothing);
      await _tap(tester, find.text('Чек'));
      expect(f.opened, ['ТХ-77']);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'Двойное нажатие во время записи создаёт один запрос и один ключ',
    (tester) async {
      f.pending = true;
      await f.open(tester);
      await _amount(tester, '33,33');
      final submit = _key('cashier_sheet_submit_btn');
      await tester.ensureVisible(submit);
      await tester.tap(submit);
      await tester.tap(submit);
      await tester.pump(const Duration(milliseconds: 100));
      expect(f.writes, hasLength(1));
      expect(
        f.writes.single.headers['Idempotency-Key'],
        f.writes.single.data['client_tx_id'],
      );
      f.complete.complete();
      await tester.pumpAndSettle();
      expect(f.writes, hasLength(1));
    },
  );
  testWidgets(
    'Другой документ с теми же услугами не наследует сумму, период и примечание',
    (tester) async {
      await f.open(tester);
      await _amount(tester, '25');
      await tester.enterText(_key('cashier_note_field'), 'Первый счёт');
      await _tap(tester, _key('cashier_period_1m'));
      f.doc.value = 78;
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(_key('cashier_smart_amount_field'))
            .controller!
            .text,
        isEmpty,
      );
      expect(
        tester.widget<TextField>(_key('cashier_note_field')).controller!.text,
        isEmpty,
      );
      expect(_key('cashier_period_reset'), findsNothing);
      await _tap(tester, _key('cashier_sheet_submit_btn'));
      expect(f.writes, isEmpty);
    },
  );
}
