import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/action_log_models.dart';
import 'package:teploservice_flutter/models/cashier_detail_models.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/screens/audit_finance_screen.dart';
import 'package:teploservice_flutter/screens/cashier_detail/cashier_operation_panel.dart';
import 'package:teploservice_flutter/screens/reports/report_sections/aging_bucket_payments_sheet.dart';
import 'package:teploservice_flutter/services/action_log_service.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/cashier_service.dart';
import 'package:teploservice_flutter/services/data_sync_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';

final _testRefProvider = Provider<Ref>((ref) => ref);

class _StubDeviceIdService extends DeviceIdService {
  _StubDeviceIdService() : super(SecureStorageService());

  @override
  Future<String> getDeviceId() async => 'test-device-phase5';
}

class _CapturedRequest {
  final String method;
  final String path;
  final Map<String, dynamic> headers;
  final Map<String, dynamic> query;

  _CapturedRequest(this.method, this.path, this.headers, this.query);
}

class _MockResponse {
  final int statusCode;
  final dynamic body;

  const _MockResponse(this.body, {this.statusCode = 200});
}

class _MockAdapter implements HttpClientAdapter {
  final Map<String, _MockResponse Function(RequestOptions)> handlers = {};
  final List<_CapturedRequest> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(
      _CapturedRequest(
        options.method,
        options.path,
        Map<String, dynamic>.from(options.headers),
        Map<String, dynamic>.from(options.queryParameters),
      ),
    );
    final key = '${options.method} ${options.path}';
    final fn = handlers[key];
    if (fn == null) {
      return ResponseBody.fromString(
        jsonEncode({'detail': 'Not found: $key'}),
        404,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }
    final res = fn(options);
    return ResponseBody.fromString(
      jsonEncode(res.body),
      res.statusCode,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _FakeActionLogService extends Fake implements ActionLogService {
  List<ActionLogEntry> currentLogs;
  int getLogsCalls = 0;
  String? lastEntityType;
  DateTime? lastDateFrom;

  _FakeActionLogService(this.currentLogs);

  @override
  Future<void> requestFlush() async {}

  @override
  Future<List<ActionLogUser>> getActionLogUsers() async => [
        ActionLogUser(id: 1, username: 'cashier1', fullName: 'Иванова Анна'),
      ];

  @override
  Future<List<ActionLogEntry>> getActionLogs({
    int limit = 50,
    int offset = 0,
    int? userId,
    String? entityType,
    String? actionType,
    String? search,
    DateTime? dateFrom,
    DateTime? dateTo,
  }) async {
    getLogsCalls++;
    lastEntityType = entityType;
    lastDateFrom = dateFrom;
    return List<ActionLogEntry>.from(currentLogs);
  }
}

CashierDocumentDetails _buildDetails({
  int id = 77,
  double debtEnd = 1500.0,
  double paid = 0.0,
  String updatedAt = '2026-10-01T10:00:00Z',
}) {
  return CashierDocumentDetails.fromJson({
    'id': id,
    'account_id': 12,
    'account_number': '0077-1',
    'updated_at': updatedAt,
    'fio': 'Петров Пётр Петрович',
    'address': 'ул. Советская, д. 10, кв. 4',
    'period_date': '2026-09-01',
    'document_status': debtEnd > 0 ? 'debt' : 'paid',
    'is_latest_period': true,
    'latest_doc_id': id,
    'latest_period_date': '2026-09-01',
    'penalties_summary': {'count': 0, 'total': 0.0, 'items': []},
    'undo_available': true,
    'redo_available': false,
    'services': [
      {
        'key': 'heating',
        'label': 'Отопление',
        'debt_start': 0.0,
        'charged': 1500.0,
        'paid': paid,
        'recalc': 0.0,
        'debt_end': debtEnd,
        'is_extra': false,
      },
    ],
    'totals': {
      'debt_start': 0.0,
      'charged': 1500.0,
      'paid': paid,
      'recalc': 0.0,
      'debt_end': debtEnd,
    },
    'advance': {'available': 0.0, 'applied_now': 0.0},
    'period_history': [],
    'ledger': [],
  });
}

void main() {
  group('Phase 5: Multi-cashier If-Unmodified-Since & 409 Conflict', () {
    test('CashierDocumentDetails parses updated_at and preserves it in withPendingOutbox', () {
      final d = _buildDetails(updatedAt: '2026-10-01T12:34:56Z');
      expect(d.updatedAt, '2026-10-01T12:34:56Z');

      final pending = [
        OfflineOutboxDb(
          id: 1,
          organizationId: 1,
          userId: 1,
          idempotencyKey: 'tx-1',
          operationType: OutboxOperationType.cashierPayment,
          endpoint: '/payment-documents/77/pay',
          method: 'POST',
          payloadJson: jsonEncode({'paid_heating': 200.0}),
          title: 'Оплата 200 ₽',
          amount: 200.0,
          docId: 77,
          status: OutboxStatus.pending,
          retryCount: 0,
          clientCreatedAt: DateTime(2026, 10, 1, 12, 35),
          updatedAt: DateTime(2026, 10, 1, 12, 35),
        ),
      ];
      final optimistic = d.withPendingOutbox(pending);
      expect(optimistic.updatedAt, '2026-10-01T12:34:56Z');
      expect(optimistic.totals.debtEnd, 1300.0);
    });

    test('CashierService sends If-Unmodified-Since header on all 7 cashier mutations', () async {
      final adapter = _MockAdapter();
      final dio = Dio(BaseOptions(baseUrl: 'https://test.local/api/v1'))
        ..httpClientAdapter = adapter;
      for (final ep in ['pay', 'pay-auto', 'recalc', 'charge', 'correct', 'undo', 'redo']) {
        adapter.handlers['POST /payment-documents/77/$ep'] =
            (_) => const _MockResponse({'status': 'ok'});
      }

      final svc = CashierService(dio);
      const ts = '2026-10-01T12:00:00Z';

      await svc.pay(77, {'paid_heating': 100}, ifUnmodifiedSince: ts);
      await svc.payAuto(77, {'total_amount': 100}, ifUnmodifiedSince: ts);
      await svc.recalc(77, {'service': 'heating', 'amount': -50}, ifUnmodifiedSince: ts);
      await svc.charge(77, {'service': 'heating', 'amount': 50}, ifUnmodifiedSince: ts);
      await svc.correct(77, {'service': 'heating', 'field': 'debt_end', 'value': 10}, ifUnmodifiedSince: ts);
      await svc.undo(77, ifUnmodifiedSince: ts);
      await svc.redo(77, ifUnmodifiedSince: ts);

      expect(adapter.requests.length, 7);
      for (final req in adapter.requests) {
        expect(req.headers['If-Unmodified-Since'], ts, reason: '${req.method} ${req.path}');
        expect(req.headers['Idempotency-Key'], isNotEmpty);
      }
    });

    testWidgets('CashierOperationPanel handles 409 Conflict, live preview recalc, and deleted block',
        (tester) async {
      final adapter = _MockAdapter();
      final dio = Dio(BaseOptions(baseUrl: 'https://test.local/api/v1'))
        ..httpClientAdapter = adapter;
      var previewCalls = 0;
      adapter.handlers['POST /payment-documents/77/preview-operation'] = (_) {
        previewCalls++;
        return const _MockResponse({
          'can_apply': true,
          'total_applied': 500.0,
          'capped_excess': 0.0,
          'old_total_debt': 1500.0,
          'new_total_debt': 1000.0,
          'services': [],
        });
      };
      adapter.handlers['POST /payment-documents/77/pay-auto'] = (_) => const _MockResponse(
            {'detail': 'Conflict: modified by another cashier'},
            statusCode: 409,
          );

      var conflictReloads = 0;
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);

      final detailsNotifier = ValueNotifier<CashierDocumentDetails>(
        _buildDetails(debtEnd: 1500.0, updatedAt: '2026-10-01T10:00:00Z'),
      );
      final deletedNotifier = ValueNotifier<bool>(false);
      addTearDown(detailsNotifier.dispose);
      addTearDown(deletedNotifier.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
            databaseProvider.overrideWithValue(db),
            isOfflineProvider.overrideWithValue(false),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: ValueListenableBuilder<CashierDocumentDetails>(
                  valueListenable: detailsNotifier,
                  builder: (_, details, _) => ValueListenableBuilder<bool>(
                    valueListenable: deletedNotifier,
                    builder: (_, isDeleted, _) => CashierOperationPanel(
                      details: details,
                      canCreate: true,
                      canUpdate: true,
                      isDocumentDeleted: isDeleted,
                      onOperationSuccess: () {},
                      onConflictReload: () => conflictReloads++,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Вводим сумму 500 → получаем первичный preview
      await tester.enterText(find.byType(TextField).first, '500');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(previewCalls, 1);

      // Приходит удалённое WS-обновление баланса с соседней кассы → preview пересчитывается сам
      detailsNotifier.value = _buildDetails(
        debtEnd: 1200.0,
        paid: 300.0,
        updatedAt: '2026-10-01T10:05:00Z',
      );
      await tester.pump();
      await tester.pumpAndSettle();
      expect(previewCalls, greaterThanOrEqualTo(2));

      // Нажимаем «Принять оплату» → сервер отвечает 409 Conflict → вызывается onConflictReload
      final submitFinder = find.byKey(const Key('cashier_sheet_submit_btn'));
      await tester.ensureVisible(submitFinder);
      await tester.pumpAndSettle();
      await tester.tap(submitFinder);
      await tester.pumpAndSettle();
      expect(conflictReloads, 1);
      expect(find.byKey(const Key('cashier_validation_error')), findsOneWidget);
      expect(
        find.textContaining('Документ только что изменил другой кассир'),
        findsOneWidget,
      );
      final payReq = adapter.requests.lastWhere((r) => r.path.endsWith('/pay-auto'));
      expect(payReq.headers['If-Unmodified-Since'], '2026-10-01T10:05:00Z');

      // Блокировка при удалении документа
      deletedNotifier.value = true;
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('cashier_doc_deleted_banner')), findsOneWidget);
      final submitBtn = tester.widget<FilledButton>(
        find.byKey(const Key('cashier_sheet_submit_btn')),
      );
      expect(submitBtn.onPressed, isNull);
    });
  });

  group('Phase 5: AuditFinanceScreen & DataSyncService cache invalidation', () {
    testWidgets('AuditFinanceScreen live-updates on WS events without dropping non-empty list',
        (tester) async {
      final bus = RealtimeEventBus();
      addTearDown(bus.dispose);

      final fakeSvc = _FakeActionLogService([
        ActionLogEntry(
          id: 1,
          userId: 1,
          userName: 'Иванова Анна',
          entityType: 'payment_document',
          actionType: 'payment',
          entityId: 77,
          message: 'Первая оплата 500 ₽',
          timestamp: DateTime(2026, 10, 1, 10, 0),
        ),
      ]);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            actionLogServiceProvider.overrideWithValue(fakeSvc),
            realtimeEventBusProvider.overrideWithValue(bus),
          ],
          child: const MaterialApp(home: AuditFinanceScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Первая оплата 500 ₽'), findsOneWidget);
      // По умолчанию запрашиваются все финансовые сущности (включая tariff/gis_pd_debt/cashier_operation)
      expect(fakeSvc.lastEntityType, contains('payment_document'));
      expect(fakeSvc.lastEntityType, contains('cashier_operation'));
      expect(fakeSvc.lastEntityType, contains('tariff'));
      expect(fakeSvc.lastEntityType, contains('gis_pd_debt'));

      // Новая запись попадает на бэкенд + приходит WS-событие gis_pd_debt
      fakeSvc.currentLogs = [
        ActionLogEntry(
          id: 2,
          userId: 1,
          userName: 'Иванова Анна',
          entityType: 'gis_pd_debt',
          actionType: 'create',
          entityId: 99,
          message: 'Добавлена строка долга ДПД',
          timestamp: DateTime(2026, 10, 1, 10, 1),
        ),
        ...fakeSvc.currentLogs,
      ];

      bus.publish(RealtimeDomainEvent(
        entityType: 'gis_pd_debt',
        action: RealtimeAction.create,
        rawAction: 'create',
        entityId: '99',
        parentId: 77,
        receivedAt: DateTime.now(),
      ));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();

      expect(find.text('Добавлена строка долга ДПД'), findsOneWidget);
      expect(find.text('Первая оплата 500 ₽'), findsOneWidget);
      expect(fakeSvc.getLogsCalls, greaterThanOrEqualTo(2));
    });

    test('DataSyncService invalidates /action-logs, /archives, /receipts HTTP cache on PD/cashier/GIS WS',
        () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      final stubDevice = _StubDeviceIdService();
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          deviceIdServiceProvider.overrideWithValue(stubDevice),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });

      final cacheStore = container.read(offlineCacheStoreProvider);
      final repo = container.read(syncRepositoryProvider);
      final rt = RealtimeService(SecureStorageService(), stubDevice);
      final dataSync = DataSyncService(
        container.read(_testRefProvider),
        repo,
        rt,
        stubDevice,
      );

      await cacheStore.putHttp('GET:/action-logs/?limit=50', '/action-logs/', '[]', 200);
      await cacheStore.putHttp('GET:/archives/periods', '/archives/periods', '[]', 200);
      await cacheStore.putHttp('GET:/receipts/stats', '/receipts/stats', '{}', 200);
      expect(await cacheStore.getHttp('GET:/action-logs/?limit=50'), isNotNull);
      expect(await cacheStore.getHttp('GET:/archives/periods'), isNotNull);
      expect(await cacheStore.getHttp('GET:/receipts/stats'), isNotNull);

      await dataSync.processAction({
        'id': 901,
        'entity_type': 'payment_document',
        'action_type': 'update',
        'entity_id': '77',
        'organization_id': 1,
        'entity_data': {'id': 77, 'account_id': 12},
      });

      expect(await cacheStore.getHttp('GET:/action-logs/?limit=50'), isNull);
      expect(await cacheStore.getHttp('GET:/archives/periods'), isNull);
      expect(await cacheStore.getHttp('GET:/receipts/stats'), isNull);

      // Повторно кладём /action-logs и проверяем инвалидацию от gis_pd_debt
      await cacheStore.putHttp('GET:/action-logs/?limit=50', '/action-logs/', '[]', 200);
      await dataSync.processAction({
        'id': 902,
        'entity_type': 'gis_pd_debt',
        'action_type': 'create',
        'entity_id': '55',
        'parent_id': 77,
        'organization_id': 1,
      });
      expect(await cacheStore.getHttp('GET:/action-logs/?limit=50'), isNull);
    });
  });

  group('Phase 5: AgingBucketPaymentsSheet realtime updates', () {
    testWidgets('AgingBucketPaymentsSheet reloads silently on cashier_operation preserving selected accounts',
        (tester) async {
      final bus = RealtimeEventBus();
      addTearDown(bus.dispose);

      final adapter = _MockAdapter();
      final dio = Dio(BaseOptions(baseUrl: 'https://test.local/api/v1'))
        ..httpClientAdapter = adapter;

      var debtorDebt = 4500.0;
      adapter.handlers['GET /payment-documents/reports/debtors'] = (_) => _MockResponse({
            'is_open_period': false,
            'items': [
              {
                'account_id': 101,
                'doc_id': 701,
                'account_number': '101-А',
                'fio': 'Сидоров И.И.',
                'address': 'ул. Мира, 1, кв. 5',
                'debt_end': debtorDebt,
                'unpaid_months': 4,
              },
              {
                'account_id': 102,
                'doc_id': 702,
                'account_number': '102-Б',
                'fio': 'Кузнецова Е.В.',
                'address': 'ул. Мира, 1, кв. 6',
                'debt_end': 3200.0,
                'unpaid_months': 3,
              },
            ],
          });
      adapter.handlers['GET /payment-documents/reports/payments-register'] = (_) =>
          const _MockResponse({
            'rows': [],
            'total': 0.0,
            'count': 0,
            'by_channel': {
              'cashier': {'amount': 0.0},
              'xls_registry': {'amount': 0.0},
            },
            'truncated': false,
          });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            realtimeEventBusProvider.overrideWithValue(bus),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: AgingBucketPaymentsSheet(
                dio: dio,
                title: '3–6 месяцев',
                agingBucket: '3_6m',
                onOpenAccountDoc: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final initialDebtorsCalls = adapter.requests
          .where((r) => r.path == '/payment-documents/reports/debtors')
          .length;
      expect(initialDebtorsCalls, 1);

      // Снимаем галочку с первого жильца (101) — остаётся выбран только 102
      await tester.tap(find.byType(Checkbox).first);
      await tester.pumpAndSettle();

      // Приходит WS-событие оплаты кассира
      debtorDebt = 2000.0;
      bus.publish(RealtimeDomainEvent(
        entityType: 'cashier_operation',
        action: RealtimeAction.create,
        rawAction: 'create',
        entityId: '501',
        parentId: 701,
        receivedAt: DateTime.now(),
      ));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();

      final afterDebtorsCalls = adapter.requests
          .where((r) => r.path == '/payment-documents/reports/debtors')
          .length;
      expect(afterDebtorsCalls, 2);

      // Последний запрос payments-register должен сохранить выбор пользователя (только account_id=102!)
      final lastPayReq = adapter.requests
          .lastWhere((r) => r.path == '/payment-documents/reports/payments-register');
      expect(lastPayReq.query['account_ids'], '102');
    });
  });
}
