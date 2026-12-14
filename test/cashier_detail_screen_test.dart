import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/cashier_detail_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/offline_edit_permission.dart';
import 'package:teploservice_flutter/services/receipt_pdf_generator.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/cashier_detail/cashier_unified_history.dart';
import 'package:teploservice_flutter/screens/cashier_detail_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';
import 'package:teploservice_flutter/widgets/review_common_widgets.dart';

class _StubPermNotifier extends PermissionStateNotifier {
  final PermissionSnapshot _snap;
  _StubPermNotifier(this._snap);
  @override
  PermissionSnapshot build() => _snap;
}

class _MockAdapter implements HttpClientAdapter {
  final Map<String, dynamic Function(RequestOptions)> handlers = {};
  final List<String> calls = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final key = '${options.method} ${options.path}';
    calls.add(key);
    final fn = handlers[key];
    if (fn == null) {
      return ResponseBody.fromString(
        jsonEncode({'detail': 'Not found: $key'}),
        404,
        headers: {
          Headers.contentTypeHeader: ['application/json']
        },
      );
    }
    final data = fn(options);
    return ResponseBody.fromString(
      jsonEncode(data),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json']
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Map<String, dynamic> _sampleDetails({
  bool isLatestPeriod = true,
  double debtEnd = 1500.0,
}) =>
    {
      'id': 77,
      'account_id': 12,
      'account_number': '0077-1',
      'fio': 'Петров Пётр Петрович',
      'address': 'ул. Советская, д. 10, кв. 4',
      'period_date': '2026-09-01',
      'gis_pd_type': 'Долговой',
      'document_status': debtEnd < 0 ? 'overpaid' : (debtEnd > 0 ? 'debt' : 'paid'),
      'is_latest_period': isLatestPeriod,
      'latest_doc_id': 88,
      'latest_period_date': '2026-10-01',
      'penalties_summary': {
        'count': 1,
        'total': 120.50,
        'items': [
          {'id': 1, 'kind': 'Пени', 'reason': 'Просрочка', 'amount': 120.50}
        ],
      },
      'undo_available': true,
      'redo_available': false,
      'last_undoable_summary': {
        'operation_id': 501,
        'tx_group_id': 'grp-1',
        'operation_type': 'payment',
        'type_label': 'Оплата',
        'total_amount': 500.0,
        'services_count': 1,
      },
      'services': [
        {
          'key': 'maintenance',
          'label': 'Техобслуживание',
          'debt_start': 500.0,
          'charged': 1000.0,
          'paid': 0.0,
          'recalc': 0.0,
          'debt_end': debtEnd,
          'is_extra': false,
        },
        {
          'key': 'parking',
          'label': 'Парковка',
          'debt_start': 0.0,
          'charged': 0.0,
          'paid': 0.0,
          'recalc': 0.0,
          'debt_end': 0.0,
          'is_extra': true,
        },
      ],
      'totals': {
        'debt_start': 500.0,
        'charged': 1000.0,
        'paid': 0.0,
        'recalc': 0.0,
        'debt_end': debtEnd,
      },
      'period_history': [
        {
          'id': 77,
          'period_date': '2026-09-01',
          'charged': 1000.0,
          'paid': 0.0,
          'recalc': -200.0,
          'prev_balance': 500.0,
          'balance': 1300.0,
          'computed_balance': 1300.0,
          'is_debt': true,
          'is_overpayment': false,
          'is_current': true,
          'is_first': true,
        }
      ],
      'ledger': [
        {
          'kind': 'charge',
          'date': '2026-09-01',
          'label': 'Начислено за Сентябрь 2026',
          'detail': 'Импорт из Excel',
          'amount': 1000.0,
          'balance_after': 1500.0,
          'doc_id': 77,
          'period_date': '2026-09-01',
          'period_label': 'Сентябрь 2026',
        }
      ],
    };

void main() {
  testWidgets('Desktop Split View (>=960px): archived banner, penalties chip, preview diff & unified history',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    final adapter = _MockAdapter();
    adapter.handlers['GET /payment-documents/77/details'] =
        (_) => _sampleDetails(isLatestPeriod: false);
    adapter.handlers['GET /import/xls-details/12'] = (_) => [];
    adapter.handlers['POST /payment-documents/77/preview-operation'] = (req) => {
          'operation': 'pay_smart',
          'doc_id': 77,
          'period_date': '2026-09-01',
          'period_label': 'Сентябрь 2026',
          'is_archived_period': true,
          'latest_doc_id': 88,
          'latest_period_label': 'Октябрь 2026',
          'can_apply': true,
          'services_diff': [
            {
              'service': 'maintenance',
              'label': 'Техобслуживание',
              'is_extra': false,
              'field': 'paid',
              'field_label': 'Оплачено',
              'old_value': 0.0,
              'new_value': 2000.0,
              'old_debt_end': 1500.0,
              'new_debt_end': -500.0,
              'delta': -2000.0,
              'allocated_amount': 2000.0,
            }
          ],
          'totals_diff': {
            'old_debt_end': 1500.0,
            'new_debt_end': -500.0,
            'delta_debt_end': -2000.0,
            'old_paid': 0.0,
            'new_paid': 2000.0,
            'total_applied': 2000.0,
            'overpayment_amount': 500.0,
            'capped_excess': 0.0,
          },
          'covered_periods': [],
          'affected_future_periods': [
            {
              'doc_id': 88,
              'period_date': '2026-10-01',
              'period_label': 'Октябрь 2026',
              'old_debt_end': 2500.0,
              'new_debt_end': 500.0,
              'delta': -2000.0,
            }
          ],
          'warnings': ['Архивный период: каскад обновит будущие месяцы.'],
        };
    adapter.handlers['GET /payment-documents/77/operations'] = (_) => {
          'doc_id': 77,
          'count': 1,
          'total': 5,
          'limit': 200,
          'offset': 0,
          'truncated': true,
          'operations': [
            {
              'id': 501,
              'operation_type': 'payment',
              'operation_label': '💰 Оплата',
              'service': 'maintenance',
              'service_label': 'Техобслуживание',
              'field_name': 'paid_maintenance',
              'tx_group_id': 'grp-1',
              'amount': 500.0,
              'old_value': 0.0,
              'new_value': 500.0,
              'is_undone': false,
              'created_by_name': 'Иванова И.И.',
              'created_at': '2026-09-15T12:00:00',
            }
          ],
        };

    final dio = Dio(BaseOptions(baseUrl: ''))..httpClientAdapter = adapter;

    await tester.pumpWidget(ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        dioProvider.overrideWithValue(dio),
        isOfflineProvider.overrideWithValue(false),
        outboxActorScopeProvider.overrideWithValue(
          const OutboxActorScope(organizationId: 1, userId: 1),
        ),
        outboxSyncActivityProvider.overrideWith(
          (_) => const Stream<OutboxSyncActivity>.empty(),
        ),
        permissionStateProvider.overrideWith(
          () => _StubPermNotifier(const PermissionSnapshot(
            isLoaded: true,
            permissions: {
              PermissionKey.accountRead: true,
              PermissionKey.accountCreate: true,
              PermissionKey.accountUpdate: true,
            },
          )),
        ),
      ],
      child: const MaterialApp(home: CashierDetailScreen(docId: 77)),
    ));
    await tester.pumpAndSettle();

    // Split View, архивный баннер и чип пеней видны; кнопка delete скрыта (нет account.delete!).
    expect(find.byKey(const Key('cashier_split_view')), findsOneWidget);
    expect(find.byKey(const Key('cashier_archived_period_banner')), findsOneWidget);
    expect(find.byKey(const Key('cashier_penalties_chip')), findsOneWidget);
    expect(find.byIcon(Icons.delete_outline_rounded), findsNothing);

    // Вводим сумму 2000 в «Одной суммой» -> появляется «Было → Стало» + аванс + каскад!
    await tester.enterText(find.byKey(const Key('cashier_smart_amount_field')), '2000');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('cashier_preview_diff_box')), findsOneWidget);
    expect(find.textContaining('В аванс (переплата): 500,00 ₽'), findsOneWidget);
    expect(find.textContaining('Каскад на 1 будущий период'), findsOneWidget);

    // Переключаемся на «Журнал кассира» -> видим автора, кнопку «Чек» и баннер усечения.
    await tester.ensureVisible(find.byKey(const Key('history_tab_journal')));
    await tester.tap(find.byKey(const Key('history_tab_journal')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('cashier_ops_truncated_banner')), findsOneWidget);
    expect(find.textContaining('Иванова И.И.'), findsOneWidget);
    expect(find.byKey(const Key('journal_receipt_btn_501')), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(Duration.zero);
  });

  testWidgets('Read-only user on Mobile (<960px) sees no write actions and overpayment label without minus',
      (tester) async {
    tester.view.physicalSize = const Size(420, 840);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    final adapter = _MockAdapter();
    adapter.handlers['GET /payment-documents/77/details'] =
        (_) => _sampleDetails(isLatestPeriod: true, debtEnd: -350.0);
    adapter.handlers['GET /import/xls-details/12'] = (_) => [];

    final dio = Dio(BaseOptions(baseUrl: ''))..httpClientAdapter = adapter;

    await tester.pumpWidget(ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        dioProvider.overrideWithValue(dio),
        isOfflineProvider.overrideWithValue(false),
        outboxActorScopeProvider.overrideWithValue(
          const OutboxActorScope(organizationId: 1, userId: 1),
        ),
        outboxSyncActivityProvider.overrideWith(
          (_) => const Stream<OutboxSyncActivity>.empty(),
        ),
        permissionStateProvider.overrideWith(
          () => _StubPermNotifier(const PermissionSnapshot(
            isLoaded: true,
            permissions: {PermissionKey.accountRead: true},
          )),
        ),
      ],
      child: const MaterialApp(home: CashierDetailScreen(docId: 77)),
    ));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('cashier_split_view')), findsNothing);
    expect(find.byKey(const Key('cashier_mobile_bottom_bar')), findsNothing);
    expect(find.byIcon(Icons.delete_outline_rounded), findsNothing);
    // Переплата отображается без «−350 ₽»!
    expect(find.text('Переплата (аванс)'), findsOneWidget);
    expect(
      (tester.widget<Text>(find.byKey(const Key('cashier_debt_badge_amount')))).data,
      '350,00 ₽',
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(Duration.zero);
  });

  test('withPendingOutbox updates services, totals & ledger for pay, recalc, charge, correct',
      () {
    final details = CashierDocumentDetails.fromJson(_sampleDetails(debtEnd: 1500.0));
    final now = DateTime(2026, 9, 20, 10, 0);
    OfflineOutboxDb makeOp(int id, String opType, Map<String, dynamic> payload, double amt) {
      return OfflineOutboxDb(
        id: id,
        organizationId: 1,
        userId: 1,
        idempotencyKey: 'tx-$id',
        operationType: opType,
        title: 'Операция $opType',
        endpoint: '/payment-documents/77/$opType',
        method: 'POST',
        payloadJson: jsonEncode(payload),
        status: OutboxStatus.pending,
        retryCount: 0,
        lastErrorRu: null,
        clientCreatedAt: now,
        nextRetryAt: null,
        updatedAt: now,
        docId: 77,
        amount: amt,
        accountNumber: '0077-1',
      );
    }

    final applied = details.withPendingOutbox([
      makeOp(1, OutboxOperationType.cashierPayment, {'paid_maintenance': 500.0}, 500.0),
      makeOp(2, OutboxOperationType.cashierRecalc,
          {'service': 'maintenance', 'amount': -200.0}, -200.0),
      makeOp(3, OutboxOperationType.cashierCharge,
          {'service': 'parking', 'amount': 300.0}, 300.0),
      makeOp(4, OutboxOperationType.cashierCorrection,
          {'service': 'maintenance', 'field': 'debt_end', 'value': 700.0}, 700.0),
    ]);

    final maint = applied.services.firstWhere((s) => s.key == 'maintenance');
    final park = applied.services.firstWhere((s) => s.key == 'parking');
    expect(maint.paid, closeTo(500.0, 0.01));
    expect(maint.recalc, closeTo(-200.0, 0.01));
    expect(maint.debtEnd, closeTo(700.0, 0.01));
    expect(park.charged, closeTo(300.0, 0.01));
    expect(park.debtEnd, closeTo(300.0, 0.01));
    expect(applied.totals.debtEnd, closeTo(1000.0, 0.01));
    expect(applied.ledger.where((e) => e.isPendingLocal).length, 4);
  });

  test('OfflineResolver fallback doc details preserves extra_services and *_extra summary',
      () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final store = OfflineCacheStore(db);

    await store.putRecords(OfflineCollections.paymentDocument, [
      OfflineRecord('901', {
        'id': 901,
        'account_id': 5,
        'period_date': '2026-10-01',
        'charged_maintenance': 1000.0,
        'debt_maintenance_end': 1000.0,
        'charged_extra': 250.0,
        'debt_extra_end': 250.0,
        'total_charged': 1250.0,
        'total_debt_end': 1250.0,
      }),
      OfflineRecord('902', {
        'id': 902,
        'account_id': 6,
        'period_date': '2026-10-01',
        'charged_heating': 800.0,
        'debt_heating_end': 800.0,
        'extra_services': [
          {
            'key': 'parking',
            'label': 'Парковка',
            'debt_start': 0.0,
            'charged': 400.0,
            'paid': 0.0,
            'recalc': 0.0,
            'debt_end': 400.0,
          }
        ],
      }),
    ]);

    final res1 = await OfflineResolver.resolve(
        store, '/payment-documents/901/details', const {}) as Map<String, dynamic>?;
    expect(res1, isNotNull);
    final svcs1 = (res1!['services'] as List).cast<Map<String, dynamic>>();
    expect(svcs1.any((s) => s['key'] == 'extra_summary' && s['is_extra'] == true), isTrue);
    expect((res1['totals'] as Map)['debt_end'], closeTo(1250.0, 0.01));

    final res2 = await OfflineResolver.resolve(
        store, '/payment-documents/902/details', const {}) as Map<String, dynamic>?;
    expect(res2, isNotNull);
    final svcs2 = (res2!['services'] as List).cast<Map<String, dynamic>>();
    expect(svcs2.any((s) => s['key'] == 'parking' && s['is_extra'] == true), isTrue);
    expect((res2['totals'] as Map)['debt_end'], closeTo(1200.0, 0.01));
  });

  test('ReceiptDataModel.fromLocalDetails builds offline receipt with advance, balance & QR', () {
    final details = CashierDocumentDetails.fromJson(_sampleDetails(debtEnd: 1500.0));
    final overpaidMap = _sampleDetails(debtEnd: -500.0);
    (overpaidMap['totals'] as Map<String, dynamic>)['paid'] = 2000.0;
    final overpaid = CashierDocumentDetails.fromJson(overpaidMap);
    final localOverpaid = ReceiptDataModel.fromLocalDetails(overpaid);
    expect(localOverpaid.isOfflinePending, isTrue);
    expect(localOverpaid.overpayment, closeTo(500.0, 0.01));
    expect(localOverpaid.advanceBreakdown?.targetPeriodLabel, 'Октябрь 2026');
    expect(localOverpaid.balanceAfterPayment?.status, 'overpaid');
    expect(localOverpaid.qrString, isNull); // переплата -> QR не генерируем

    final localDebt = ReceiptDataModel.fromLocalDetails(
      details,
      orgRequisites: const {
        'org_name': 'ООО Теплосервис',
        'account_number': '40702810900000000001',
        'bank_name': 'ПАО Сбербанк',
        'bik': '044525225',
        'corr_account': '30101810400000000225',
        'inn': '7701234567',
      },
    );
    expect(localDebt.isOfflinePending, isTrue);
    expect(localDebt.qrString, startsWith('ST00011|'));
    expect(localDebt.qrBytesBase64, isNotEmpty);
  });

  test('CashierUndoSummary.fromJson parses backend operation_label, items_count & services[0].id', () {
    final s = CashierUndoSummary.fromJson({
      'tx_group_id': 'op:40789',
      'operation_type': 'payment',
      'operation_label': 'Оплата',
      'total_amount': 538.31,
      'items_count': 3,
      'services': [
        {'id': 40789, 'service': 'odn_electricity', 'amount': 538.31},
      ],
      'note': 'Касса №1',
    });
    expect(s.operationId, 40789);
    expect(s.txGroupId, 'op:40789');
    expect(s.typeLabel, 'Оплата');
    expect(s.servicesCount, 3);
    expect(s.totalAmount, closeTo(538.31, 0.001));
    expect(s.description, 'Касса №1');
  });

  test('Локальная квитанция А4 собирается при долге и переплате', () async {
    for (final amount in [1500.0, -350.0]) {
      final details = CashierDocumentDetails.fromJson(_sampleDetails(debtEnd: amount));
      final pdf = await ReceiptPdfGenerator.generateLocalInvoice(
        details,
        orgRequisites: {'org_name': 'Теплосеть'},
        hasPendingPayment: amount < 0,
      );
      expect(ascii.decode(pdf.take(5).toList()), '%PDF-');
      expect(pdf.length, greaterThan(5000));
    }
  });

  testWidgets('Service click, hide-zero toggle, date labels, field errorText, no double-minus & offline guards',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 960);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    final adapter = _MockAdapter();
    adapter.handlers['GET /payment-documents/77/details'] =
        (_) => _sampleDetails(isLatestPeriod: true);
    adapter.handlers['GET /import/xls-details/12'] = (_) => [];

    final dio = Dio(BaseOptions(baseUrl: ''))..httpClientAdapter = adapter;

    await tester.pumpWidget(ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        dioProvider.overrideWithValue(dio),
        isOfflineProvider.overrideWithValue(true),
        canEditOfflineProvider.overrideWithValue(true),
        outboxActorScopeProvider.overrideWithValue(
          const OutboxActorScope(organizationId: 1, userId: 1),
        ),
        outboxSyncActivityProvider.overrideWith(
          (_) => const Stream<OutboxSyncActivity>.empty(),
        ),
        permissionStateProvider.overrideWith(
          () => _StubPermNotifier(const PermissionSnapshot(
            isLoaded: true,
            permissions: {
              PermissionKey.accountRead: true,
              PermissionKey.accountCreate: true,
              PermissionKey.accountUpdate: true,
              PermissionKey.accountDelete: true,
            },
          )),
        ),
      ],
      child: const MaterialApp(home: CashierDetailScreen(docId: 77)),
    ));
    await tester.pumpAndSettle();

    // 1. Доступ к загруженным листам ГИС по правам, без запроса на сервер.
    expect(find.byKey(const Key('cashier_smart_offline_banner')), findsOneWidget);
    expect(find.byTooltip('Квитанция PDF по данным устройства'), findsOneWidget);
    final store = OfflineCacheStore(db);
    await store.putRecords('gis_pd_penalty', const [
      OfflineRecord('1', {'id':1,'payment_document_id':77,'kind':'Начисление за просрочку','amount':120.50},parentId:77),
      OfflineRecord('2', {'id':2,'payment_document_id':78,'kind':'Чужое начисление','amount':404},parentId:78),
    ]);
    for (final name in ['gis_pd_debts','gis_pd_energy','gis_pd_requisites']) {
      await store.markWarmed(name);
    }
    final cache = OfflineCacheInterceptor(() => store, () => true);
    dio.interceptors.add(cache);
    await tester.tap(find.byKey(const Key('cashier_appbar_gis_btn')));
    await tester.pumpAndSettle();
    expect(find.text('Дополнительные сведения ПД'), findsOneWidget);
    expect(find.text('Начисление за просрочку'), findsOneWidget);
    expect(find.text('Чужое начисление'), findsNothing);
    expect(find.text('Добавить'), findsWidgets);
    expect(adapter.calls.where((r) => r.contains('/gis/details/pd/')),isEmpty);
    dio.interceptors.remove(cache);
    await tester.pageBack();
    await tester.pumpAndSettle();

    // 2. По умолчанию нулевая доп. услуга «Парковка» скрыта;
    //    тумблер «Показать нулевые (1)» раскрывает её, повторное нажатие скрывает обратно.
    expect(find.byKey(const Key('cashier_service_row_parking')), findsNothing);
    final hideZeroChip = find.byKey(const Key('cashier_hide_zero_services_chip'));
    expect(hideZeroChip, findsOneWidget);
    expect(find.text('Показать нулевые (1)'), findsOneWidget);
    await tester.tap(hideZeroChip);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('cashier_service_row_parking')), findsOneWidget);
    expect(find.text('Скрыть нулевые (1)'), findsOneWidget);
    await tester.tap(hideZeroChip);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('cashier_service_row_parking')), findsNothing);

    // 3. Вкладка «По месяцам»: нет двойного минуса в формуле перерасчёта (-200 -> "− 200,00 ₽"),
    //    показано «Нач.: 500,00 ₽», а «Оплач.: 0,00 ₽» не ярко-зелёное.
    await tester.ensureVisible(find.byKey(const Key('history_tab_months')));
    await tester.tap(find.byKey(const Key('history_tab_months')));
    await tester.pumpAndSettle();
    expect(find.text('Нач.: 500,00 ₽'), findsOneWidget);
    final zeroPaidText = tester.widget<Text>(find.text('Оплач.: 0,00 ₽'));
    expect(zeroPaidText.style?.color, isNot(equals(const Color(0xFF34C759))));
    await tester.tap(find.text('Сентябрь 2026').last);
    await tester.pumpAndSettle();
    final formulaText =
        (tester.widget<Text>(find.byKey(const Key('period_formula_77')))).data ?? '';
    expect(formulaText, contains('500,00 ₽ (нач.)'));
    expect(formulaText, contains('+ 1 000,00 ₽ (начисл.)'));
    expect(formulaText, contains('− 200,00 ₽ (перер.)'));
    expect(formulaText, contains('− 0,00 ₽ (опл.)'));
    expect(RegExp(r'\(нач\.\)').allMatches(formulaText).length, 1);
    expect(formulaText, isNot(contains('− −')));
    expect(formulaText, isNot(contains('− -')));
    expect(formulaText, isNot(contains('+ −')));
    expect(formulaText, isNot(contains('+ -')));

    // 4. Раскрываем нулевые и кликаем по строке услуги — открывается вкладка «По услуге»
    await tester.ensureVisible(hideZeroChip);
    await tester.tap(hideZeroChip);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('cashier_service_row_parking')));
    await tester.tap(find.byKey(const Key('cashier_service_row_parking')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('cashier_service_amount_field')), findsOneWidget);
    expect(find.text('Дата платежа'), findsOneWidget);

    // 5. Переключение на «Корректировка»: подпись «Дата операции» и field errorText при note < 3 симв.
    await tester.ensureVisible(find.byKey(const Key('cashier_mode_correct')));
    await tester.tap(find.byKey(const Key('cashier_mode_correct')));
    await tester.pumpAndSettle();
    expect(find.text('Дата операции'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('cashier_note_field')), '  ab  ');
    await tester.ensureVisible(find.byKey(const Key('cashier_sheet_submit_btn')));
    await tester.tap(find.byKey(const Key('cashier_sheet_submit_btn')));
    await tester.pumpAndSettle();
    final noteField =
        tester.widget<TextField>(find.byKey(const Key('cashier_note_field')));
    expect(noteField.decoration?.errorText, contains('минимум 3 символа'));

    // 6. Переключение на «Перерасчёт»: подпись «Дата операции» и errorText при 0
    await tester.ensureVisible(find.byKey(const Key('cashier_mode_recalc')));
    await tester.tap(find.byKey(const Key('cashier_mode_recalc')));
    await tester.pumpAndSettle();
    expect(find.text('Дата операции'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('cashier_recalc_amount_field')), '0');
    await tester.ensureVisible(find.byKey(const Key('cashier_sheet_submit_btn')));
    await tester.tap(find.byKey(const Key('cashier_sheet_submit_btn')));
    await tester.pumpAndSettle();
    final recalcField =
        tester.widget<TextField>(find.byKey(const Key('cashier_recalc_amount_field')));
    expect(recalcField.decoration?.errorText, contains('отличаться от 0'));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(Duration.zero);
  });

  testWidgets(
      'Desktop (>=960px): scroll isolation prevents history wheel scroll from moving services table or outer parent',
      (tester) async {
    // 1. Стандартный Desktop (1280×900 >= 720px): фиксированная левая колонка без внешнего скролла.
    // 2. Низкое Desktop-окно (1280×640 < 720px): внешний скролл есть, но PointerScrollEvent
    //    в конце списка «События» и в пустом «Журнале кассира (0)» не меняет offset родителя (== 0.0).
    Map<String, dynamic> detailsWithManyEvents() {
      final base = _sampleDetails(isLatestPeriod: true);
      base['ledger'] = [
        for (int i = 1; i <= 20; i++)
          {
            'kind': i.isEven ? 'payment' : 'charge',
            'date': '2026-09-${i.toString().padLeft(2, '0')}',
            'label': i.isEven ? 'Оплата #$i' : 'Начисление #$i',
            'detail': 'Тестовая строка выписки №$i для проверки прокрутки',
            'amount': i.isEven ? -100.0 : 200.0,
            'balance_after': 1000.0 + i * 50.0,
            'doc_id': 77,
            'period_date': '2026-09-01',
            'period_label': 'Сентябрь 2026',
          },
      ];
      return base;
    }

    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    Future<void> pumpAtSize(
      Size size, {
      bool isLatestPeriod = true,
      bool manyServices = false,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;

      final adapter = _MockAdapter();
      adapter.handlers['GET /payment-documents/77/details'] = (_) {
        final d = detailsWithManyEvents();
        d['is_latest_period'] = isLatestPeriod;
        if (manyServices) {
          d['services'] = [
            {
              'key': 'maint',
              'label': 'Техобслуживание',
              'debt_start': 129162.11,
              'charged': 0.0,
              'recalc': 0.0,
              'paid': 0.0,
              'debt_end': 129162.11,
              'is_extra': false,
            },
            {
              'key': 'odn_elec',
              'label': 'ОДН Электричество',
              'debt_start': -4160.64,
              'charged': 0.0,
              'recalc': 0.0,
              'paid': 0.0,
              'debt_end': -4160.64,
              'is_extra': false,
            },
            {
              'key': 'odn_water',
              'label': 'ОДН Вода',
              'debt_start': -1569.41,
              'charged': 0.0,
              'recalc': 0.0,
              'paid': 0.0,
              'debt_end': -1569.41,
              'is_extra': false,
            },
            {
              'key': 'heating',
              'label': 'Отопление',
              'debt_start': 3500.0,
              'charged': 1200.0,
              'recalc': 0.0,
              'paid': 0.0,
              'debt_end': 4700.0,
              'is_extra': false,
            },
          ];
        }
        return d;
      };
      adapter.handlers['GET /import/xls-details/12'] = (_) => [];
      adapter.handlers['GET /payment-documents/77/operations'] = (_) => {
            'doc_id': 77,
            'count': 0,
            'total': 0,
            'limit': 200,
            'offset': 0,
            'truncated': false,
            'operations': <Map<String, dynamic>>[],
          };
      final dio = Dio(BaseOptions(baseUrl: ''))..httpClientAdapter = adapter;

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pumpWidget(ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          dioProvider.overrideWithValue(dio),
          isOfflineProvider.overrideWithValue(false),
          outboxActorScopeProvider.overrideWithValue(
            const OutboxActorScope(organizationId: 1, userId: 1),
          ),
          outboxSyncActivityProvider.overrideWith(
            (_) => const Stream<OutboxSyncActivity>.empty(),
          ),
          permissionStateProvider.overrideWith(
            () => _StubPermNotifier(const PermissionSnapshot(
              isLoaded: true,
              permissions: {
                PermissionKey.accountRead: true,
                PermissionKey.accountCreate: true,
                PermissionKey.accountUpdate: true,
              },
            )),
          ),
        ],
        child: const MaterialApp(home: CashierDetailScreen(docId: 77)),
      ));
      await tester.pumpAndSettle();
    }

    addTearDown(tester.view.reset);

    // ── Кейс A: стандартный экран 1280×900 (без внешнего родительского скролла) ──
    await pumpAtSize(const Size(1280, 900));
    expect(find.byKey(const Key('cashier_fixed_left_column')), findsOneWidget);
    expect(find.byKey(const Key('cashier_left_outer_scroll')), findsNothing);

    final servicesCardFinder = find.byKey(const Key('cashier_services_table_card'));
    final initialServicesTop = tester.getTopLeft(servicesCardFinder).dy;

    final ledgerListFinder = find.byKey(const Key('history_ledger_list'));
    expect(ledgerListFinder, findsOneWidget);
    final ledgerCenter = tester.getCenter(ledgerListFinder);
    final ledgerListWidget = tester.widget<ListView>(ledgerListFinder);
    final ledgerCtrl = ledgerListWidget.controller!;
    expect(ledgerCtrl.position.maxScrollExtent, greaterThan(0));

    // Прокручиваем колесом мыши до самого конца и сверх края вниз, затем обратно вверх.
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(ledgerCenter));
    await tester.pump();
    for (int i = 0; i < 12; i++) {
      await tester.sendEventToBinding(pointer.scroll(const Offset(0, 400)));
      await tester.pump();
    }
    await tester.pumpAndSettle();

    // Список истории дошёл до самого низа, а таблица услуг осталась строго на месте!
    expect(
      ledgerCtrl.offset,
      closeTo(ledgerCtrl.position.maxScrollExtent, 1.0),
    );
    expect(
      tester.getTopLeft(servicesCardFinder).dy,
      closeTo(initialServicesTop, 0.1),
    );

    // ── Кейс A2: Web/ноутбук 1280×720, 1080×760 (карточки услуг <620px),
    // 1024×780 (архивный баннер) и 1280×640 — ВНЕШНЕГО СКРОЛЛА НЕТ,
    // карточки услуг ограничены по высоте и прокручиваются внутри себя,
    // а «Финансовая история и журнал» + «Развернуть» видны на экране без overflow! ──
    await pumpAtSize(const Size(1280, 720), isLatestPeriod: true);
    expect(find.byKey(const Key('cashier_fixed_left_column')), findsOneWidget);
    expect(find.byKey(const Key('cashier_left_outer_scroll')), findsNothing);
    expect(
      tester.getTopLeft(find.byKey(const Key('history_expand_toggle_btn'))).dy,
      lessThan(720.0),
    );

    await pumpAtSize(const Size(1080, 760), isLatestPeriod: true, manyServices: true);
    expect(find.byKey(const Key('cashier_fixed_left_column')), findsOneWidget);
    expect(find.byKey(const Key('cashier_left_outer_scroll')), findsNothing);
    expect(find.byKey(const Key('cashier_services_scroll_area')), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('cashier_services_scroll_area'))).height,
      lessThanOrEqualTo(136.0),
    );
    expect(
      tester.getBottomLeft(find.byKey(const Key('history_expand_toggle_btn'))).dy,
      lessThan(760.0),
    );

    await pumpAtSize(const Size(1024, 780), isLatestPeriod: false, manyServices: true);
    expect(find.byKey(const Key('cashier_fixed_left_column')), findsOneWidget);
    expect(find.byKey(const Key('cashier_left_outer_scroll')), findsNothing);
    expect(find.byKey(const Key('cashier_archived_period_banner')), findsOneWidget);
    expect(
      tester.getBottomLeft(find.byKey(const Key('history_expand_toggle_btn'))).dy,
      lessThan(780.0),
    );

    // ── Кейс A3: кнопка «Развернуть» / «Свернуть» историю на всю высоту ──
    final expandBtn = find.byKey(const Key('history_expand_toggle_btn'));
    expect(expandBtn, findsOneWidget);
    await tester.tap(expandBtn);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('cashier_expanded_history_column')), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('history_ledger_list'))).height,
      greaterThanOrEqualTo(420.0),
    );
    await tester.tap(find.byKey(const Key('history_expand_toggle_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('cashier_expanded_history_column')), findsNothing);
    expect(find.byKey(const Key('cashier_fixed_left_column')), findsOneWidget);

    // Компактное Desktop-окно 1280×640 также остаётся без внешнего скролла и без overflow
    await pumpAtSize(const Size(1280, 640), isLatestPeriod: true);
    expect(find.byKey(const Key('cashier_fixed_left_column')), findsOneWidget);
    expect(find.byKey(const Key('cashier_left_outer_scroll')), findsNothing);
    expect(
      tester.getBottomLeft(find.byKey(const Key('history_expand_toggle_btn'))).dy,
      lessThan(640.0),
    );

    // ── Кейс A4: Телефон (390×844 < 960px) — естественный общий вертикальный скролл СОХРАНЁН ──
    await pumpAtSize(const Size(390, 844), manyServices: true);
    expect(find.byKey(const Key('cashier_split_view')), findsNothing);
    expect(find.byKey(const Key('history_expand_toggle_btn')), findsNothing);
    expect(find.byType(RefreshIndicator), findsOneWidget);
    final mobileScrollFinder = find.descendant(
      of: find.byType(RefreshIndicator),
      matching: find.byType(SingleChildScrollView),
    ).first;
    expect(mobileScrollFinder, findsOneWidget);
    await tester.drag(mobileScrollFinder, const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('cashier_unified_history_card')), findsOneWidget);

    // ── Кейс B: экстремально низкое окно 1280×480 (аварийный fallback-скролл левой колонки) ──
    await pumpAtSize(const Size(1280, 480));
    final outerScrollFinder = find.byKey(const Key('cashier_left_outer_scroll'));
    expect(outerScrollFinder, findsOneWidget);
    final outerCtrl =
        tester.widget<SingleChildScrollView>(outerScrollFinder).controller!;
    expect(outerCtrl.offset, equals(0.0));
    expect(outerCtrl.position.maxScrollExtent, greaterThan(220.0));

    // Прокручиваем родительский скролл так, чтобы список событий истории вошёл
    // в видимую область 480px-окна И у родителя остался свободный ход вверх и вниз.
    final pinnedOuterOffset = (outerCtrl.position.maxScrollExtent * 0.7)
        .clamp(240.0, outerCtrl.position.maxScrollExtent - 30.0);
    outerCtrl.jumpTo(pinnedOuterOffset);
    await tester.pumpAndSettle();
    expect(outerCtrl.offset, closeTo(pinnedOuterOffset, 0.1));

    final lowServicesTop = tester.getTopLeft(servicesCardFinder).dy;
    final lowLedgerFinder = find.byKey(const Key('history_ledger_list'));
    final lowLedgerCtrl = tester.widget<ListView>(lowLedgerFinder).controller!;
    final lowLedgerRect = tester.getRect(lowLedgerFinder);
    expect(lowLedgerRect.top, lessThan(440));
    final visiblePointInHistory = Offset(
      lowLedgerRect.center.dx,
      (lowLedgerRect.top + 24).clamp(60.0, 460.0),
    );
    expect(visiblePointInHistory.dy, lessThan(480));

    final lowPointer = TestPointer(2, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(lowPointer.hover(visiblePointInHistory));
    await tester.pump();

    // Крутим колесо вниз далеко за maxScrollExtent внутреннего списка!
    for (int i = 0; i < 14; i++) {
      await tester.sendEventToBinding(lowPointer.scroll(const Offset(0, 450)));
      await tester.pump();
    }
    await tester.pumpAndSettle();

    // Внутренний список докрутился до конца, а внешний родитель НЕ сдвинулся!
    expect(
      lowLedgerCtrl.offset,
      closeTo(lowLedgerCtrl.position.maxScrollExtent, 1.0),
    );
    expect(outerCtrl.offset, closeTo(pinnedOuterOffset, 0.01));
    expect(
      tester.getTopLeft(servicesCardFinder).dy,
      closeTo(lowServicesTop, 0.1),
    );

    // Крутим колесо обратно далеко вверх за minScrollExtent (0.0) -> родитель всё равно не сдвинулся!
    for (int i = 0; i < 14; i++) {
      await tester.sendEventToBinding(lowPointer.scroll(const Offset(0, -450)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(lowLedgerCtrl.offset, equals(0.0));
    expect(outerCtrl.offset, closeTo(pinnedOuterOffset, 0.01));

    // Переключаемся на пустую вкладку «Журнал кассира (0)» и крутим колесо вниз и вверх:
    // даже пустой список не пропускает скролл во внешний SingleChildScrollView!
    await tester.tap(find.byKey(const Key('history_tab_journal')));
    await tester.pumpAndSettle();
    final outerOffsetOnJournal = outerCtrl.offset;
    final emptyJournalFinder = find.byKey(const Key('history_journal_list'));
    expect(emptyJournalFinder, findsOneWidget);
    final emptyJournalRect = tester.getRect(emptyJournalFinder);
    final emptyPoint = Offset(
      emptyJournalRect.center.dx,
      (emptyJournalRect.top + 16).clamp(60.0, 460.0),
    );
    await tester.sendEventToBinding(lowPointer.hover(emptyPoint));
    await tester.pump();
    for (int i = 0; i < 5; i++) {
      await tester.sendEventToBinding(lowPointer.scroll(const Offset(0, 300)));
      await tester.pump();
    }
    for (int i = 0; i < 5; i++) {
      await tester.sendEventToBinding(lowPointer.scroll(const Offset(0, -300)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(outerCtrl.offset, closeTo(outerOffsetOnJournal, 0.01));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(Duration.zero);
  });

  testWidgets('XLS details card formats BD9GISTO period_start/period_end, payment_date, and opl_vsego',
      (tester) async {
    final details = CashierDocumentDetails.fromJson({
      'id': 77,
      'account_id': 10,
      'period_date': '2026-10-01',
      'account': {'id': 10, 'account_number': '00102700250', 'fio': 'Тест'},
      'services': const [],
      'summary': const {'debt_start': 0, 'charged': 0, 'paid': 0, 'recalc': 0, 'debt_end': 0},
      'ledger': const [],
      'period_coverage': const [],
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: CashierUnifiedHistory(
              details: details,
              operationsPage: null,
              operationsLoading: false,
              xlsDetails: const [
                {
                  'period_start': null,
                  'period_end': '2026-04-01',
                  'payment_date': '2026-10-02',
                  'sumopl': 3515.0,
                  'opl_vsego': 3515.0,
                },
                {
                  'period_start': '2026-07-01',
                  'period_end': '2026-12-01',
                  'payment_date': '2026-10-02',
                  'sumopl': 6163.2,
                  'opl_vsego': 6163.2,
                },
              ],
              onLoadOperations: () {},
              onOpenPeriodDoc: (_) {},
              onOpenReceipt: ({txGroupId, operationId}) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Детализация из XLS (2 записи)'));
    await tester.pumpAndSettle();

    expect(find.text('по Апрель 2026 · Оплата 02.10.2026'), findsOneWidget);
    expect(find.text('3 515,00 ₽'), findsOneWidget);
    expect(find.text('Июль 2026 — Декабрь 2026 · Оплата 02.10.2026'), findsOneWidget);
    expect(find.text('6 163,20 ₽'), findsOneWidget);
  });

  testWidgets(
      'Monthly tab formula uses (нач.) and (начисл.) without double signs for advance and +/- recalc',
      (tester) async {
    final details = CashierDocumentDetails.fromJson({
      'id': 102,
      'account_id': 10,
      'period_date': '2026-06-01',
      'account': {'id': 10, 'account_number': '00102700010', 'fio': 'Тест'},
      'services': const [],
      'summary': const {'debt_start': 0, 'charged': 1030.8, 'paid': 0, 'recalc': 0, 'debt_end': 1030.8},
      'ledger': const [],
      'period_history': const [
        {
          'id': 101,
          'doc_id': 101,
          'period_date': '2026-05-01',
          'prev_balance': -2360.86,
          'charged': 1030.80,
          'recalc': 3391.66,
          'paid': 2061.60,
          'balance': 0.0,
          'is_current': false,
        },
        {
          'id': 102,
          'doc_id': 102,
          'period_date': '2026-06-01',
          'prev_balance': 0.0,
          'charged': 1030.80,
          'recalc': -130.80,
          'paid': -100.0,
          'balance': 1000.0,
          'is_current': true,
        },
      ],
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: CashierUnifiedHistory(
              details: details,
              operationsPage: null,
              operationsLoading: false,
              xlsDetails: const [],
              onLoadOperations: () {},
              onOpenPeriodDoc: (_) {},
              onOpenReceipt: ({txGroupId, operationId}) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('history_tab_months')));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Май 2026'));
    await tester.tap(find.text('Июнь 2026'));
    await tester.pumpAndSettle();

    final mayFormula =
        (tester.widget<Text>(find.byKey(const Key('period_formula_101')))).data ?? '';
    expect(
      mayFormula,
      'Формула: −2 360,86 ₽ (нач.) + 1 030,80 ₽ (начисл.) + 3 391,66 ₽ (перер.) − 2 061,60 ₽ (опл.) = 0,00 ₽',
    );
    expect(RegExp(r'\(нач\.\)').allMatches(mayFormula).length, 1);
    for (final bad in const ['+ −', '+ -', '− −', '− -']) {
      expect(mayFormula, isNot(contains(bad)));
    }

    final junFormula =
        (tester.widget<Text>(find.byKey(const Key('period_formula_102')))).data ?? '';
    expect(
      junFormula,
      'Формула: 0,00 ₽ (нач.) + 1 030,80 ₽ (начисл.) − 130,80 ₽ (перер.) + 100,00 ₽ (опл.) = 1 000,00 ₽',
    );
    for (final bad in const ['+ −', '+ -', '− −', '− -']) {
      expect(junFormula, isNot(contains(bad)));
    }
  });

  testWidgets(
      'Desktop Split View (>=960px): all 5 Cashier Actions mode buttons fit inside right panel and are tappable without horizontal scroll',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    final adapter = _MockAdapter();
    adapter.handlers['GET /payment-documents/77/details'] =
        (_) => _sampleDetails(isLatestPeriod: true);
    adapter.handlers['GET /import/xls-details/12'] = (_) => [];
    adapter.handlers['POST /payment-documents/77/preview-operation'] = (_) => {
          'operation': 'undo',
          'doc_id': 77,
          'can_apply': true,
          'services_diff': const [],
          'totals_diff': {
            'old_debt_end': 1500.0,
            'new_debt_end': 2000.0,
            'delta_debt_end': 500.0,
            'old_paid': 500.0,
            'new_paid': 0.0,
            'total_applied': 500.0,
            'overpayment_amount': 0.0,
            'capped_excess': 0.0,
          },
          'covered_periods': const [],
          'affected_future_periods': const [],
          'warnings': const [],
        };
    final dio = Dio(BaseOptions(baseUrl: ''))..httpClientAdapter = adapter;

    await tester.pumpWidget(ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        dioProvider.overrideWithValue(dio),
        isOfflineProvider.overrideWithValue(false),
        outboxActorScopeProvider.overrideWithValue(
          const OutboxActorScope(organizationId: 1, userId: 1),
        ),
        outboxSyncActivityProvider.overrideWith(
          (_) => const Stream<OutboxSyncActivity>.empty(),
        ),
        permissionStateProvider.overrideWith(
          () => _StubPermNotifier(const PermissionSnapshot(
            isLoaded: true,
            permissions: {
              PermissionKey.accountRead: true,
              PermissionKey.accountCreate: true,
              PermissionKey.accountUpdate: true,
            },
          )),
        ),
      ],
      child: const MaterialApp(home: CashierDetailScreen(docId: 77)),
    ));
    await tester.pumpAndSettle();

    final panelRect =
        tester.getRect(find.byKey(const Key('cashier_operation_panel')));
    const modeKeys = [
      Key('cashier_mode_pay'),
      Key('cashier_mode_recalc'),
      Key('cashier_mode_charge'),
      Key('cashier_mode_correct'),
      Key('cashier_mode_undoRedo'),
    ];
    for (final k in modeKeys) {
      final f = find.byKey(k);
      expect(f, findsOneWidget);
      final r = tester.getRect(f);
      expect(r.left, greaterThanOrEqualTo(panelRect.left - 0.5));
      expect(r.right, lessThanOrEqualTo(panelRect.right + 0.5));
    }

    // Кликаем напрямую по ранее скрытым кнопкам без горизонтальной прокрутки
    await tester.tap(find.byKey(const Key('cashier_mode_correct')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('cashier_correct_value_field')), findsOneWidget);

    await tester.tap(find.byKey(const Key('cashier_mode_undoRedo')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('cashier_undo_redo_target_toggle')),
      findsOneWidget,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(Duration.zero);
  });

  testWidgets(
      'Mobile (375px, all permissions, dark theme): AppBar has no back-button overlap, '
      'overflow menu contains all secondary actions, period card has no text overlap '
      'and active filter chip checkmark matches accent color', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    final details = _sampleDetails(isLatestPeriod: true, debtEnd: -2692.79);
    details['period_date'] = '2026-12-01';
    details['period_history'] = [
      {
        'id': 77,
        'period_date': '2026-12-01',
        'charged': 0.0,
        'paid': 0.0,
        'recalc': 0.0,
        'prev_balance': -2692.79,
        'balance': -2692.79,
        'computed_balance': -2692.79,
        'is_debt': false,
        'is_overpayment': true,
        'is_current': true,
        'is_first': false,
      },
    ];

    final adapter = _MockAdapter();
    adapter.handlers['GET /payment-documents/77/details'] = (_) => details;
    adapter.handlers['GET /import/xls-details/12'] = (_) => [];
    final dio = Dio(BaseOptions(baseUrl: ''))..httpClientAdapter = adapter;

    await tester.pumpWidget(ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        dioProvider.overrideWithValue(dio),
        isOfflineProvider.overrideWithValue(false),
        outboxActorScopeProvider.overrideWithValue(
          const OutboxActorScope(organizationId: 1, userId: 1),
        ),
        outboxSyncActivityProvider.overrideWith(
          (_) => const Stream<OutboxSyncActivity>.empty(),
        ),
        permissionStateProvider.overrideWith(
          () => _StubPermNotifier(const PermissionSnapshot(
            isLoaded: true,
            permissions: {
              PermissionKey.accountRead: true,
              PermissionKey.accountCreate: true,
              PermissionKey.accountUpdate: true,
              PermissionKey.accountDelete: true,
              PermissionKey.legalCaseRead: true,
              PermissionKey.receiptReconcileRead: true,
              PermissionKey.receiptReconcileScan: true,
            },
          )),
        ),
      ],
      child: MaterialApp(
        theme: AppTheme.darkTheme,
        home: Builder(
          builder: (ctx) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => Navigator.push(
                  ctx,
                  MaterialPageRoute(
                    builder: (_) => const CashierDetailScreen(docId: 77),
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    // 1. AppBar: кнопка «Назад», заголовок и кнопки действий не пересекаются.
    final backBtn = find.byType(BackButton);
    final titleFinder = find.text('Карточка документа');
    final pdfBtn = find.byKey(const Key('cashier_appbar_pdf_btn'));
    final moreBtn = find.byKey(const Key('cashier_appbar_more_btn'));

    expect(backBtn, findsOneWidget);
    expect(titleFinder, findsOneWidget);
    expect(pdfBtn, findsOneWidget);
    expect(moreBtn, findsOneWidget);

    final backRect = tester.getRect(backBtn);
    final titleRect = tester.getRect(titleFinder);
    final pdfRect = tester.getRect(pdfBtn);
    final moreRect = tester.getRect(moreBtn);

    expect(backRect.overlaps(pdfRect), isFalse);
    expect(backRect.overlaps(titleRect), isFalse);
    expect(titleRect.overlaps(pdfRect), isFalse);
    expect(titleRect.width, greaterThan(100));
    expect(moreRect.right, lessThanOrEqualTo(375.0));

    // Открываем меню «Ещё» и проверяем наличие всех перенесённых действий.
    await tester.tap(moreBtn);
    await tester.pumpAndSettle();
    expect(find.text('Выдать чек'), findsOneWidget);
    expect(find.text('Сведения для ГИС ЖКХ'), findsOneWidget);
    expect(find.text('Сверить по чеку'), findsOneWidget);
    expect(find.text('Судебно-претензионная работа'), findsOneWidget);
    expect(find.text('Досье и документы жильца'), findsOneWidget);
    expect(find.text('Отправить объявление жильцу'), findsOneWidget);
    expect(find.text('Инструкция'), findsOneWidget);
    expect(find.text('Удалить документ'), findsOneWidget);

    // Закрываем popup menu.
    await tester.tapAt(const Offset(10, 400));
    await tester.pumpAndSettle();

    // 2. Вкладка «По месяцам»: контрастная галочка на выбранном чипе и нет наложения
    //    бейджа «Текущий» с «Переплата 2 692,79 ₽».
    final monthsTab = find.byKey(const Key('history_tab_months'));
    await tester.ensureVisible(monthsTab);
    await tester.tap(monthsTab);
    await tester.pumpAndSettle();

    final monthsChoiceChip = tester.widget<ChoiceChip>(
      find.descendant(of: monthsTab, matching: find.byType(ChoiceChip)),
    );
    expect(monthsChoiceChip.checkmarkColor, AppTheme.successGreen);

    final badgeFinder = find.descendant(
      of: find.byKey(const Key('history_months_list')),
      matching: find.byType(ReviewStatusBadge),
    );
    final overpayLabelFinder = find.descendant(
      of: find.byKey(const Key('history_months_list')),
      matching: find.text('Переплата'),
    );
    final overpayAmountFinder = find.descendant(
      of: find.byKey(const Key('history_months_list')),
      matching: find.text('2 692,79 ₽'),
    );

    expect(badgeFinder, findsOneWidget);
    expect(overpayLabelFinder, findsOneWidget);
    expect(overpayAmountFinder, findsOneWidget);

    final badgeRect = tester.getRect(badgeFinder);
    final overpayLabelRect = tester.getRect(overpayLabelFinder);
    final overpayAmountRect = tester.getRect(overpayAmountFinder);

    expect(badgeRect.overlaps(overpayLabelRect), isFalse);
    expect(badgeRect.overlaps(overpayAmountRect), isFalse);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(Duration.zero);
  });
}
