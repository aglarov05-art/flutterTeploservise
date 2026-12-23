import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/action_log_models.dart';
import 'package:teploservice_flutter/models/cashier_detail_models.dart';
import 'package:teploservice_flutter/models/import_policy_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/models/receipt_reconcile_models.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/audit_finance_screen.dart';
import 'package:teploservice_flutter/screens/cashier_detail/cashier_unified_history.dart';
import 'package:teploservice_flutter/screens/cashier_detail_screen.dart';
import 'package:teploservice_flutter/screens/import_center/import_center_screen.dart';
import 'package:teploservice_flutter/screens/payment_documents_screen.dart';
import 'package:teploservice_flutter/screens/receipt_diagnostics_screen.dart';
import 'package:teploservice_flutter/services/action_log_service.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/receipt_reconcile_service.dart';
import 'package:teploservice_flutter/services/server_reachability_service.dart';
import 'package:teploservice_flutter/utils/upload_file.dart';

class _StaticReachNotifier extends ServerReachabilityNotifier {
  @override
  ServerReachability build() => ServerReachability.reachable;
}

class _FakeActionLogService extends Fake implements ActionLogService {
  int getLogsCalls = 0;
  String? lastEntityType;

  @override
  Future<void> requestFlush() async {}

  @override
  Future<List<ActionLogUser>> getActionLogUsers() async => [
        ActionLogUser(id: 1, username: 'operator', fullName: 'Оператор Сверки'),
      ];

  @override
  Future<List<ActionLogEntry>> getActionLogs({
    int limit = 50,
    int offset = 0,
    int? userId,
    String? entityType,
    String? actionType,
    DateTime? dateFrom,
    DateTime? dateTo,
    String? search,
  }) async {
    getLogsCalls++;
    lastEntityType = entityType;
    return [
      ActionLogEntry.fromJson({
        'id': 901,
        'user_id': 1,
        'user_name': 'Оператор Сверки',
        'action_type': 'reconcile_apply',
        'entity_type': 'receipt_reconcile',
        'entity_id': '55',
        'timestamp': '2026-12-04T12:00:00Z',
      }),
    ];
  }
}

class _FixedPermissions extends PermissionStateNotifier {
  final PermissionSnapshot _snap;
  _FixedPermissions(this._snap);
  @override
  PermissionSnapshot build() => _snap;
}

class _DynamicDioAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;
  final List<RequestOptions> requests = [];

  _DynamicDioAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (requestStream != null) {
      await requestStream.drain<void>();
    }
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonResp(Object body, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(body),
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['application/json; charset=utf-8'],
    },
  );
}

class _FakeDiagnosticsService extends ReceiptReconcileService {
  _FakeDiagnosticsService(this.report) : super(Dio());

  OrgDiagnosticsReport report;
  int diagnosticsCalls = 0;
  String? lastShiftConfirmToken;
  String? lastShiftFrom;
  String? lastShiftTo;

  @override
  Future<OrgDiagnosticsReport> getDiagnostics({
    int? locationId,
    String? periodDate,
    String? anomalyType,
  }) async {
    diagnosticsCalls++;
    return report;
  }

  @override
  Future<OrgPeriodShiftPreview> previewOrgPeriodShift({
    required String fromPeriodDate,
    required String toPeriodDate,
    int? locationId,
    bool deactivateBundledTariffs = false,
    bool rebuildBackfill = true,
  }) async {
    return OrgPeriodShiftPreview(
      organizationId: 7,
      locationId: locationId,
      fromPeriodDate: fromPeriodDate,
      toPeriodDate: toPeriodDate,
      fromPeriodLabel: 'Декабрь 2026',
      toPeriodLabel: 'Ноябрь 2026',
      canApply: true,
      sourceDocsCount: 165,
      affectedAccountsCount: 165,
      conflictsCount: 0,
      backfillDocsToRemoveCount: 180,
      xlsDetailsToShiftCount: 165,
      cashierOpsCount: 14,
      bundledTariffs: const [
        {'tariff_id': 11, 'service': 'maintenance', 'rate': 38.39},
      ],
      bundledTariffIds: const [11],
      deactivateBundledTariffs: deactivateBundledTariffs,
      rebuildBackfill: rebuildBackfill,
      confirmToken: 'hmac_confirm_token_phase6_9876543210',
    );
  }

  @override
  Future<OrgPeriodShiftResult> applyOrgPeriodShift({
    required String fromPeriodDate,
    required String toPeriodDate,
    required String confirmToken,
    int? locationId,
    bool deactivateBundledTariffs = false,
    bool rebuildBackfill = true,
  }) async {
    lastShiftFrom = fromPeriodDate;
    lastShiftTo = toPeriodDate;
    lastShiftConfirmToken = confirmToken;
    return OrgPeriodShiftResult(
      status: 'applied',
      organizationId: 7,
      locationId: locationId,
      fromPeriodDate: fromPeriodDate,
      toPeriodDate: toPeriodDate,
      shiftedDocsCount: 165,
      affectedAccountsCount: 165,
      deletedOldBackfillCount: 180,
      xlsShiftedCount: 165,
      deactivatedTariffIds: const [11],
    );
  }
}

CashierDocumentDetails _buildSampleCashierDetails({
  bool withReceiptScan = true,
}) {
  return CashierDocumentDetails.fromJson({
    'id': 77,
    'account_id': 120,
    'account_number': '236128В1200',
    'fio': 'Тестова А. К.',
    'address': 'ул. Солнечная, д. 128В, кв. 120',
    'period_date': '2026-12-01',
    'document_status': 'paid',
    'is_latest_period': true,
    'latest_doc_id': 77,
    'latest_period_date': '2026-12-01',
    'penalties_summary': {'count': 0, 'total': 0.0, 'items': []},
    'undo_available': false,
    'redo_available': false,
    'services': [
      {
        'key': 'maintenance',
        'label': 'Техобслуживание',
        'debt_start': 0.0,
        'charged': 2510.91,
        'paid': 5021.82,
        'recalc': 0.0,
        'debt_end': -2510.91,
      },
      {
        'key': 'odn_electricity',
        'label': 'ОДН Электричество',
        'debt_start': 0.0,
        'charged': 138.00,
        'paid': 276.00,
        'recalc': 0.0,
        'debt_end': -138.00,
      },
    ],
    'totals': {
      'debt_start': 0.0,
      'charged': 2648.91,
      'paid': 5297.82,
      'recalc': 0.0,
      'debt_end': -2648.91,
    },
    'advance': {'available': 2648.91, 'applied_now': 0.0},
    'period_history': [],
    'ledger': [
      {
        'kind': 'payment',
        'date': '2026-12-04',
        'label': 'Оплата по чеку #55001122',
        'detail': 'ТО: Декабрь 2026 — Январь 2027 · ОДН Эл.: Декабрь 2026 — Январь 2027',
        'amount': -5297.82,
        'balance_after': -2648.91,
        'doc_id': 77,
        'period_date': '2026-12-01',
        'source': 'cashier',
        'operation_id': 901,
        'tx_group_id': 'tx-reconcile-120',
        if (withReceiptScan) 'reconcile_item_id': 55,
        'has_receipt_scan': withReceiptScan,
      },
    ],
  });
}

OrgDiagnosticsReport _sampleDiagnostics() {
  return OrgDiagnosticsReport.fromJson({
    'organization_id': 7,
    'checked_accounts_count': 165,
    'checked_documents_count': 330,
    'total_anomalies': 7,
    'total_all_anomalies': 7,
    'affected_accounts_count': 6,
    'summary': {
      'period_shift_import': 1,
      'bundled_tariff_odn_doubling': 1,
      'service_months_mismatch': 1,
      'false_overpayment_or_advance': 1,
      'balance_formula_mismatch': 1,
      'declared_period_mismatch': 1,
      'single_service_advance_dump': 1,
    },
    'tariff_anomalies': [
      {
        'tariff_id': 11,
        'service': 'maintenance',
        'rate': 38.39,
        'explanation': '36.39 + 2.00 ОДН склеены в одном тарифе.',
      },
    ],
    'items': [
      {
        'anomaly_type': 'period_shift_import',
        'label': 'Сдвиг периода при импорте',
        'severity': 'high',
        'account_id': 71,
        'account_number': '236128В0710',
        'fio': 'Тестов А. А.',
        'address': 'ул. Солнечная, д. 128В, кв. 71',
        'location_id': 3,
        'location_name': 'ул. Солнечная, д. 128В',
        'payment_document_id': 301,
        'period_date': '2026-12-01',
        'explanation': 'Файл baosna1126 загружен в Декабрь 2026.',
      },
      {
        'anomaly_type': 'bundled_tariff_odn_doubling',
        'label': 'Удвоение ОДН (тариф-матрёшка)',
        'severity': 'high',
        'account_id': 72,
        'account_number': '236128В0720',
        'fio': 'Тестов Б. Б.',
        'location_id': 3,
        'location_name': 'ул. Солнечная, д. 128В',
        'payment_document_id': 302,
        'period_date': '2026-12-01',
        'explanation': 'Активный тариф 38.39 включает ОДН 2.00.',
      },
      {
        'anomaly_type': 'service_months_mismatch',
        'label': 'Рассинхрон месяцев ТО vs ОДН',
        'severity': 'medium',
        'sub_reason': 'historical_odn_tariff_change',
        'account_id': 108,
        'account_number': '236128В1080',
        'fio': 'Тестова З. Г.',
        'location_id': 3,
        'location_name': 'ул. Солнечная, д. 128В',
        'payment_document_id': 303,
        'period_date': '2026-12-01',
        'explanation': 'Смена исторического тарифа ОДН 1,00 → 2,00 ₽/м².',
      },
      {
        'anomaly_type': 'false_overpayment_or_advance',
        'label': 'Ложная переплата / аванс',
        'severity': 'high',
        'account_id': 109,
        'account_number': '236128В1090',
        'fio': 'Тестов В. В.',
        'location_id': 3,
        'location_name': 'ул. Солнечная, д. 128В',
        'payment_document_id': 304,
        'period_date': '2026-12-01',
        'details': {
          'total_debt_end': 115.00,
          'negative_services': {'maintenance': -0.10},
          'positive_services': {'odn_electricity': 115.10},
        },
        'explanation': 'Отрицательный остаток из-за дыры во входящем долге.',
      },
      {
        'anomaly_type': 'balance_formula_mismatch',
        'label': 'Контроль сальдо',
        'severity': 'high',
        'account_id': 110,
        'period_date': '2026-12-01',
        'details': {
          'services': [
            {
              'service': 'maintenance',
              'expected_end': 127.41,
              'actual_end': 127.40,
              'delta': -0.01,
              'manual_correction_id': 599997,
            },
            {'service': 'heating', 'expected_end': 1.10, 'actual_end': 1.12, 'delta': 0.02},
          ],
        },
      },
      {
        'anomaly_type': 'declared_period_mismatch',
        'label': 'Назначение и зачёт платежа',
        'severity': 'medium',
        'sub_reason': 'declared_start_before_coverage',
        'account_id': 110,
        'account_number': 'Тест-0500',
        'payment_document_id': 306,
        'period_date': '2026-12-01',
        'details': {
          'declared_from': '2026-11-01',
          'declared_to': '2026-12-01',
          'calculated_from': '2026-12-01',
          'calculated_to': '2026-12-01',
          'operation_ids': [701, 702],
          'amount': 2579.8,
          'review_only': true,
        },
        'explanation': 'Ноябрь уже закрыт.',
      },
      {
        'anomaly_type': 'single_service_advance_dump',
        'label': 'Слив аванса в 1 услугу',
        'severity': 'high',
        'sub_reason': 'dumped_into_maintenance',
        'account_id': 120,
        'account_number': '236128В1200',
        'fio': 'Тестова А. К.',
        'location_id': 3,
        'location_name': 'ул. Солнечная, д. 128В',
        'payment_document_id': 305,
        'period_date': '2026-12-01',
        'explanation': 'Весь аванс 5297.82 ₽ ушёл в Техобслуживание.',
      },
    ],
  });
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('CashierUnifiedHistory: кнопка «Скан чека» и поуслуговые периоды', () {
    testWidgets(
      'shows «Скан чека» chip when hasReceiptScan == true and permission granted; hides when false or no permission',
      (tester) async {
        int? openedScanId;
        final detailsWithScan = _buildSampleCashierDetails(withReceiptScan: true);
        final opsPage = CashierOperationsPage.fromJson({
          'doc_id': 77,
          'count': 1,
          'total': 1,
          'limit': 200,
          'offset': 0,
          'truncated': false,
          'operations': [
            {
              'id': 901,
              'operation_type': 'payment',
              'operation_label': 'Оплата',
              'service': 'maintenance',
              'service_label': 'Техобслуживание',
              'tx_group_id': 'tx-reconcile-120',
              'amount': 5021.82,
              'is_undone': false,
              'period_from': '2026-12-01',
              'period_to': '2027-01-01',
              'reconcile_item_id': 55,
              'has_receipt_scan': true,
            },
          ],
        });

        // 1) С правом и hasReceiptScan == true → кнопка видна и вызывает callback
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: CashierUnifiedHistory(
                  details: detailsWithScan,
                  operationsPage: opsPage,
                  operationsLoading: false,
                  xlsDetails: const [],
                  onLoadOperations: () {},
                  onOpenPeriodDoc: (_) {},
                  onOpenReceipt: ({txGroupId, operationId}) {},
                  canReadReceiptScan: true,
                  onOpenReceiptScan: (id) => openedScanId = id,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.textContaining('ТО: Декабрь 2026 — Январь 2027 · ОДН Эл.: Декабрь 2026 — Январь 2027'),
          findsOneWidget,
        );
        final ledgerScanBtn = find.byKey(const Key('ledger_receipt_scan_btn_55'));
        expect(ledgerScanBtn, findsOneWidget);
        await tester.tap(ledgerScanBtn);
        await tester.pumpAndSettle();
        expect(openedScanId, 55);

        // Переходим во вкладку «Журнал кассира» → кнопка «Скан чека» и там!
        openedScanId = null;
        await tester.tap(find.textContaining('Журнал'));
        await tester.pumpAndSettle();
        final journalScanBtn =
            find.byKey(const Key('journal_receipt_scan_btn_55'));
        expect(journalScanBtn, findsOneWidget);
        await tester.tap(journalScanBtn);
        await tester.pumpAndSettle();
        expect(openedScanId, 55);

        // 2) Без права (canReadReceiptScan == false) → скрыта
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: CashierUnifiedHistory(
                  details: detailsWithScan,
                  operationsPage: opsPage,
                  operationsLoading: false,
                  xlsDetails: const [],
                  onLoadOperations: () {},
                  onOpenPeriodDoc: (_) {},
                  onOpenReceipt: ({txGroupId, operationId}) {},
                  canReadReceiptScan: false,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('ledger_receipt_scan_btn_55')), findsNothing);

        // 3) С правом, но hasReceiptScan == false → скрыта
        final detailsNoScan = _buildSampleCashierDetails(withReceiptScan: false);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: CashierUnifiedHistory(
                  details: detailsNoScan,
                  operationsPage: null,
                  operationsLoading: false,
                  xlsDetails: const [],
                  onLoadOperations: () {},
                  onOpenPeriodDoc: (_) {},
                  onOpenReceipt: ({txGroupId, operationId}) {},
                  canReadReceiptScan: true,
                  onOpenReceiptScan: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Скан чека'), findsNothing);
      },
    );
  });

  group('ReceiptDiagnosticsScreen & 2-step org-period-shift', () {
    testWidgets(
      'renders anomaly classes and filters, RBAC hides shift for non-ADMIN, ADMIN runs 2-step preview -> confirm_token -> apply',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fakeSvc = _FakeDiagnosticsService(_sampleDiagnostics());

        // 1) Оператор НЕ ADMIN (даже с receipt_reconcile.apply) -> инструмент сдвига периода скрыт
        await tester.pumpWidget(
          ProviderScope(
            key: const ValueKey('diag_non_admin'),
            overrides: [
              receiptReconcileServiceProvider.overrideWithValue(fakeSvc),
              permissionStateProvider.overrideWith(
                () => _FixedPermissions(
                  const PermissionSnapshot(
                    isLoaded: true,
                    isAdmin: false,
                    permissions: {
                      PermissionKey.receiptReconcileRead: true,
                      PermissionKey.receiptReconcileScan: true,
                      PermissionKey.receiptReconcileApply: true,
                    },
                  ),
                ),
              ),
            ],
            child: const MaterialApp(home: ReceiptDiagnosticsScreen()),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('diag_filter_period_shift_import')), findsOneWidget);
        expect(find.byKey(const Key('diag_filter_bundled_tariff_odn_doubling')), findsOneWidget);
        expect(find.byKey(const Key('diag_filter_service_months_mismatch')), findsOneWidget);
        expect(find.byKey(const Key('diag_filter_false_overpayment_or_advance')), findsOneWidget);
        expect(find.byKey(const Key('diag_filter_single_service_advance_dump')), findsOneWidget);
        expect(find.byKey(const Key('diag_org_period_shift_btn')), findsNothing);
        expect(find.byKey(const Key('diag_period_shift_cta_banner')), findsNothing);

        expect(find.byKey(const Key('diag_filter_balance_formula_mismatch')), findsOneWidget);
        // Старый API не подтверждает даты тарифов и может неверно подписать долг.
        await tester.tap(find.byKey(const Key('diag_filter_false_overpayment_or_advance')));
        await tester.pumpAndSettle();
        expect(find.textContaining('Долг по ЛС'), findsOneWidget);
        expect(find.textContaining('Ложная переплата'), findsNothing);
        expect(find.textContaining('На конец периода 12.2026'), findsOneWidget);
        await tester.tap(find.byKey(const Key('diag_filter_balance_formula_mismatch')));
        await tester.pumpAndSettle();
        expect(find.textContaining('по расчёту'), findsOneWidget);
        expect(find.textContaining('разница'), findsOneWidget);
        final formulaDetails = tester.widget<Text>(find.textContaining('разница')).data!;
        expect(formulaDetails, contains('Ручная корректировка № 599997'));
        expect('Ручная корректировка'.allMatches(formulaDetails), hasLength(1));
        await tester.tap(find.byKey(const Key('diag_filter_declared_period_mismatch')));
        await tester.pumpAndSettle();
        expect(find.text('Период платежа (1)'), findsOneWidget);
        expect(find.text('Назначение и зачёт платежа'), findsOneWidget);
        expect(find.text('Требуется сверка с исходным чеком'), findsOneWidget);
        expect(find.textContaining('Платёж 2 579,80 ₽'), findsOneWidget);
        expect(find.textContaining('В назначении · Ноябрь 2026 — Декабрь 2026'), findsOneWidget);
        expect(find.textContaining('Зачёт по расчёту · Декабрь 2026'), findsOneWidget);
        expect(find.textContaining('Операции № 701, 702'), findsOneWidget);
        expect(find.textContaining('Ноябрь уже закрыт.'), findsOneWidget);
        expect(find.textContaining('declared_start_before_coverage'), findsNothing);
        final periodCard = find.byKey(
          const Key('diag_anomaly_card_declared_period_mismatch_110'),
        );
        expect(periodCard, findsOneWidget);
        expect(
          find.descendant(of: periodCard, matching: find.bySubtype<ButtonStyleButton>()),
          findsNothing,
        );
        await tester.enterText(find.byKey(const Key('diag_search_field')), '701');
        await tester.pumpAndSettle();
        expect(periodCard, findsOneWidget);
        await tester.enterText(find.byKey(const Key('diag_search_field')), '');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('diag_filter_service_months_mismatch')));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Сверьте историю тарифов ОДН'),
          findsOneWidget,
        );
        expect(find.byKey(const Key('diag_anomaly_card_period_shift_import_71')), findsNothing);

        // 2) ADMIN + receipt_reconcile.apply -> 2-шаговый org-period-shift
        await tester.pumpWidget(
          ProviderScope(
            key: const ValueKey('diag_admin'),
            overrides: [
              receiptReconcileServiceProvider.overrideWithValue(fakeSvc),
              permissionStateProvider.overrideWith(
                () => _FixedPermissions(
                  const PermissionSnapshot(
                    isLoaded: true,
                    isAdmin: true,
                    permissions: {
                      PermissionKey.receiptReconcileRead: true,
                      PermissionKey.receiptReconcileScan: true,
                      PermissionKey.receiptReconcileApply: true,
                    },
                  ),
                ),
              ),
            ],
            child: const MaterialApp(home: ReceiptDiagnosticsScreen()),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('diag_org_period_shift_btn')), findsOneWidget);
        expect(find.byKey(const Key('diag_period_shift_cta_banner')), findsOneWidget);

        await tester.tap(find.byKey(const Key('diag_org_period_shift_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('org_period_shift_dialog')), findsOneWidget);

        // До preview кнопка «Применить сдвиг» отключена
        expect(
          tester
              .widget<FilledButton>(find.byKey(const Key('org_shift_apply_btn')))
              .onPressed,
          isNull,
        );

        // Шаг 1: Dry-Run Preview
        await tester.tap(find.byKey(const Key('org_shift_preview_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('org_shift_preview_card')), findsOneWidget);
        expect(find.textContaining('Документов к переносу: 165'), findsOneWidget);

        // Шаг 2: Apply -> showIosConfirmDialog -> подтверждение -> передача confirm_token
        await tester.tap(find.byKey(const Key('org_shift_apply_btn')));
        await tester.pumpAndSettle();
        expect(find.text('Выполнить сдвиг'), findsOneWidget);
        await tester.tap(find.text('Выполнить сдвиг'));
        await tester.pumpAndSettle();

        expect(fakeSvc.lastShiftConfirmToken, 'hmac_confirm_token_phase6_9876543210');
        expect(fakeSvc.lastShiftFrom, '2026-12-01');
        expect(fakeSvc.lastShiftTo, '2026-11-01');
        expect(find.byKey(const Key('org_shift_result_card')), findsOneWidget);
      },
    );
  });

  group('ImportCenterScreen: baosna1126.XLS и 409 IMPORT_PERIOD_MISMATCH', () {
    test('parses baosna1126.XLS -> 2026-11-01', () {
      expect(
        tryParseBaosnaPeriodFromFilename('baosna1126.XLS'),
        DateTime(2026, 11, 1),
      );
      expect(
        tryParseBaosnaPeriodFromFilename('/tmp/baosna_1126.xls'),
        DateTime(2026, 11, 1),
      );
    });

    testWidgets(
      'auto-detects baosna1126.XLS period and handles HTTP 409 IMPORT_PERIOD_MISMATCH with suggested_period switch',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1100);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        int xlsApplyAttempt = 0;
        final submittedPeriods = <String>[];
        final adapter = _DynamicDioAdapter((opts) async {
          if (opts.path == '/import/policy-schema') {
            return _jsonResp({'detail': 'fallback'}, statusCode: 404);
          }
          if (opts.path == '/import/status-overview') {
            return _jsonResp({
              'houses_total': 1,
              'accounts_total': 10,
              'payment_docs_total': 10,
            });
          }
          if (opts.path == '/boiler-houses/') {
            return _jsonResp([]);
          }
          if (opts.path == '/import/xls') {
            final fd = opts.data as FormData;
            final isDry =
                fd.fields.firstWhere((e) => e.key == 'dry_run').value == 'true';
            final periodVal =
                fd.fields.firstWhere((e) => e.key == 'period_date').value;
            if (isDry) {
              return _jsonResp({
                'dry_run': true,
                'scenario': 'billing_xls',
                'created_docs': 10,
                'updated_docs': 0,
              });
            }
            xlsApplyAttempt++;
            submittedPeriods.add(periodVal);
            if (xlsApplyAttempt == 1) {
              return _jsonResp(
                {
                  'detail': {
                    'code': 'IMPORT_PERIOD_MISMATCH',
                    'message':
                        'Выбранный период не совпадает с датами оплат в файле.',
                    'selected_period': periodVal,
                    'suggested_period': '2026-10-01',
                  },
                },
                statusCode: 409,
              );
            }
            return _jsonResp({
              'dry_run': false,
              'scenario': 'billing_xls',
              'created_docs': 10,
              'updated_docs': 0,
            });
          }
          return _jsonResp({});
        });

        final dio = Dio(BaseOptions(baseUrl: 'https://test.local/api/v1'));
        dio.httpClientAdapter = adapter;

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              dioProvider.overrideWithValue(dio),
              permissionStateProvider.overrideWith(
                () => _FixedPermissions(
                  const PermissionSnapshot(
                    isLoaded: true,
                    isAdmin: true,
                    permissions: {
                      PermissionKey.dataImport: true,
                      PermissionKey.accountImport: true,
                      PermissionKey.receiptReconcileRead: true,
                      PermissionKey.receiptReconcileScan: true,
                    },
                  ),
                ),
              ),
            ],
            child: MaterialApp(
              home: ImportCenterScreen(
                initialScenario: ImportScenario.billingXls,
                initialFiles: [
                  UploadFile(
                    name: 'baosna1126.XLS',
                    bytes: Uint8List.fromList([1, 2, 3, 4]),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Входы в сверку и диагностику видны в AppBar
        expect(find.byKey(const Key('import_center_reconcile_btn')), findsOneWidget);
        expect(find.byKey(const Key('import_center_diagnostics_btn')), findsOneWidget);

        // Автоподстановка периода из baosna1126.XLS -> Ноябрь 2026
        expect(find.byKey(const ValueKey('xls_period_auto_badge')), findsOneWidget);
        expect(find.textContaining('Ноябрь 2026'), findsWidgets);

        // Нажимаем Apply -> сервер возвращает 409 IMPORT_PERIOD_MISMATCH -> диалог с 2 опциями
        final applyBtn = find.byKey(const ValueKey('import_center_apply_btn'));
        await tester.scrollUntilVisible(
          applyBtn,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(applyBtn);
        await tester.pumpAndSettle();
        await tester.tap(applyBtn);
        await tester.pumpAndSettle();

        // Если открылся диалог подтверждения — подтверждаем
        final confirmApplyBtn = find.byKey(const ValueKey('import_apply_confirm_btn'));
        if (confirmApplyBtn.evaluate().isNotEmpty) {
          await tester.tap(confirmApplyBtn);
          await tester.pumpAndSettle();
        }

        expect(
          find.byKey(const Key('import_period_mismatch_409_dialog')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('import_409_switch_period_btn')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('import_409_confirm_mismatch_btn')),
          findsOneWidget,
        );

        // Выбираем «Переключить период на Октябрь 2026 и импортировать»
        await tester.tap(find.byKey(const Key('import_409_switch_period_btn')));
        await tester.pumpAndSettle();

        expect(submittedPeriods, ['2026-11-01', '2026-10-01']);
        // Drift освобождает подписки экрана импорта в следующем цикле.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 1));
      },
    );
  });

  group('Real-Time WS receipt_reconcile subscriptions across Phase 6 screens', () {
    testWidgets(
      'CashierDetailScreen reloads silently on receipt_reconcile WS event and shows reconcile AppBar button',
      (tester) async {
        final bus = RealtimeEventBus();
        addTearDown(bus.dispose);

        int detailFetches = 0;
        final adapter = _DynamicDioAdapter((opts) async {
          if (opts.path == '/payment-documents/77/details') {
            detailFetches++;
            return _jsonResp({
              'id': 77,
              'account_id': 120,
              'account_number': '236128В1200',
              'fio': 'Тестова А. К.',
              'address': 'ул. Солнечная, д. 128В, кв. 120',
              'period_date': '2026-12-01',
              'document_status': 'paid',
              'is_latest_period': true,
              'latest_doc_id': 77,
              'latest_period_date': '2026-12-01',
              'penalties_summary': {'count': 0, 'total': 0.0, 'items': []},
              'undo_available': false,
              'redo_available': false,
              'services': [],
              'totals': {
                'debt_start': 0.0,
                'charged': 2648.91,
                'paid': 5297.82,
                'recalc': 0.0,
                'debt_end': -2648.91,
              },
              'advance': {'available': 2648.91, 'applied_now': 0.0},
              'period_history': [],
              'ledger': [],
            });
          }
          if (opts.path == '/payment-documents/77/xls-details') {
            return _jsonResp({'items': []});
          }
          if (opts.path == '/payment-documents/77/operations') {
            return _jsonResp({
              'doc_id': 77,
              'count': 0,
              'total': 0,
              'limit': 200,
              'offset': 0,
              'truncated': false,
              'operations': [],
            });
          }
          return _jsonResp({});
        });

        final dio = Dio(BaseOptions(baseUrl: 'https://test.local/api/v1'));
        dio.httpClientAdapter = adapter;

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              dioProvider.overrideWithValue(dio),
              realtimeEventBusProvider.overrideWithValue(bus),
              isOfflineProvider.overrideWithValue(false),
              serverReachabilityProvider.overrideWith(_StaticReachNotifier.new),
              outboxSummaryProvider.overrideWith(
                (_) => Stream.value(const OutboxSummary()),
              ),
              outboxActiveItemsProvider.overrideWith(
                (_) => Stream.value(const <OfflineOutboxDb>[]),
              ),
              outboxDocItemsProvider(77).overrideWith(
                (_) => Stream.value(const <OfflineOutboxDb>[]),
              ),
              outboxSyncActivityProvider.overrideWith(
                (_) => Stream.value(const OutboxSyncActivity()),
              ),
              permissionStateProvider.overrideWith(
                () => _FixedPermissions(
                  const PermissionSnapshot(
                    isLoaded: true,
                    permissions: {
                      PermissionKey.receiptReconcileRead: true,
                      PermissionKey.receiptReconcileScan: true,
                    },
                  ),
                ),
              ),
            ],
            child: const MaterialApp(home: CashierDetailScreen(docId: 77)),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('cashier_appbar_reconcile_btn')), findsOneWidget);
        final beforeCount = detailFetches;

        bus.publish(
          RealtimeDomainEvent(
            entityType: 'receipt_reconcile',
            action: RealtimeAction.update,
            rawAction: 'update',
            entityId: '55',
            entityIdInt: 55,
            parentType: 'account',
            parentId: 120,
            entityData: const {'id': 55, 'account_id': 120, 'status': 'applied'},
            receivedAt: DateTime.now(),
          ),
        );
        await tester.pump(const Duration(milliseconds: 220));
        await tester.pumpAndSettle();
        expect(detailFetches, greaterThan(beforeCount));

        // Дожидаемся авто-закрытия 5s баннера, чтобы не осталось pending timers
        await tester.pump(const Duration(seconds: 6));
      },
    );

    testWidgets(
      'PaymentDocumentsScreen and AuditFinanceScreen react to receipt_reconcile WS events and expose Phase 6 entry points',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final bus = RealtimeEventBus();
        addTearDown(bus.dispose);

        int pdFetches = 0;
        final adapter = _DynamicDioAdapter((opts) async {
          if (opts.path == '/payment-documents/' ||
              opts.path == '/payment-documents') {
            pdFetches++;
            return _jsonResp({'items': [], 'total': 0, 'skip': 0, 'limit': 100});
          }
          if (opts.path == '/payment-documents/periods' ||
              opts.path == '/payment-documents/locations') {
            return _jsonResp([]);
          }
          if (opts.path == '/payment-documents/statistics') {
            return _jsonResp({
              'total_charged': 0.0,
              'total_paid': 0.0,
              'debtors_count': 0,
              'overpaid_count': 0,
            });
          }
          if (opts.path == '/locations/' || opts.path == '/locations') {
            return _jsonResp([]);
          }
          return _jsonResp({});
        });

        final dio = Dio(BaseOptions(baseUrl: 'https://test.local/api/v1'));
        dio.httpClientAdapter = adapter;

        // 1) PaymentDocumentsScreen
        await tester.pumpWidget(
          ProviderScope(
            key: const ValueKey('pd_ws_scope'),
            overrides: [
              dioProvider.overrideWithValue(dio),
              realtimeEventBusProvider.overrideWithValue(bus),
              isOfflineProvider.overrideWithValue(false),
              serverReachabilityProvider.overrideWith(_StaticReachNotifier.new),
              outboxSummaryProvider.overrideWith(
                (_) => Stream.value(const OutboxSummary()),
              ),
              outboxActiveItemsProvider.overrideWith(
                (_) => Stream.value(const <OfflineOutboxDb>[]),
              ),
              outboxSyncActivityProvider.overrideWith(
                (_) => const Stream.empty(),
              ),
              permissionStateProvider.overrideWith(
                () => _FixedPermissions(
                  const PermissionSnapshot(
                    isLoaded: true,
                    permissions: {
                      PermissionKey.receiptReconcileRead: true,
                      PermissionKey.receiptReconcileScan: true,
                    },
                  ),
                ),
              ),
            ],
            child: const MaterialApp(home: PaymentDocumentsScreen()),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('payment_docs_reconcile_btn')), findsOneWidget);
        expect(find.byKey(const Key('payment_docs_diagnostics_btn')), findsOneWidget);
        final pdBefore = pdFetches;

        bus.publish(
          RealtimeDomainEvent(
            entityType: 'receipt_reconcile',
            action: RealtimeAction.update,
            rawAction: 'update',
            entityId: '55',
            entityIdInt: 55,
            parentType: 'account',
            parentId: 120,
            entityData: const {'id': 55, 'account_id': 120, 'status': 'applied'},
            receivedAt: DateTime.now(),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pumpAndSettle();
        expect(pdFetches, greaterThan(pdBefore));

        // 2) AuditFinanceScreen
        final fakeAuditSvc = _FakeActionLogService();
        await tester.pumpWidget(
          ProviderScope(
            key: const ValueKey('audit_ws_scope'),
            overrides: [
              actionLogServiceProvider.overrideWithValue(fakeAuditSvc),
              realtimeEventBusProvider.overrideWithValue(bus),
            ],
            child: const MaterialApp(home: AuditFinanceScreen()),
          ),
        );
        await tester.pumpAndSettle();

        expect(fakeAuditSvc.lastEntityType, contains('receipt_reconcile'));
        expect(find.text('Сверка по чекам'), findsWidgets);
        final auditBefore = fakeAuditSvc.getLogsCalls;

        bus.publish(
          RealtimeDomainEvent(
            entityType: 'receipt_reconcile',
            action: RealtimeAction.update,
            rawAction: 'reconcile_apply',
            entityId: '55',
            entityIdInt: 55,
            parentType: 'account',
            parentId: 120,
            receivedAt: DateTime.now(),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pumpAndSettle();
        expect(fakeAuditSvc.getLogsCalls, greaterThan(auditBefore));
      },
    );
  });
}
