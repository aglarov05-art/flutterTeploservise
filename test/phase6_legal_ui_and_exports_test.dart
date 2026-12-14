import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/action_log_models.dart';
import 'package:teploservice_flutter/models/cashier_detail_models.dart';
import 'package:teploservice_flutter/models/legal_case_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/pending_count_provider.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/account_details_screen.dart';
import 'package:teploservice_flutter/screens/accounts_list_screen.dart';
import 'package:teploservice_flutter/screens/action_log_list_screen.dart';
import 'package:teploservice_flutter/screens/audit_finance_screen.dart';
import 'package:teploservice_flutter/screens/cashier_detail/cashier_header_kpi.dart';
import 'package:teploservice_flutter/screens/debt_notices_screen.dart';
import 'package:teploservice_flutter/screens/payment_documents_screen.dart';
import 'package:teploservice_flutter/screens/residents_management_screen.dart';
import 'package:teploservice_flutter/services/action_log_service.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/server_reachability_service.dart';

class _StaticPermissionNotifier extends PermissionStateNotifier {
  final PermissionSnapshot _snapshot;
  _StaticPermissionNotifier(this._snapshot);

  @override
  PermissionSnapshot build() => _snapshot;
}

class _StaticReachabilityNotifier extends ServerReachabilityNotifier {
  @override
  ServerReachability build() => ServerReachability.reachable;
}

class _MockAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) onFetch;
  _MockAdapter(this.onFetch);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      onFetch(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Object data, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(data),
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['application/json; charset=utf-8'],
    },
  );
}

class _FakeActionLogService extends Fake implements ActionLogService {
  List<ActionLogEntry> currentLogs;
  String? lastEntityType;

  _FakeActionLogService(this.currentLogs);

  @override
  Future<void> requestFlush() async {}

  @override
  Future<List<ActionLogUser>> getActionLogUsers() async => [
        ActionLogUser(id: 1, username: 'lawyer1', fullName: 'Юрист Тест'),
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
    lastEntityType = entityType;
    return List<ActionLogEntry>.from(currentLogs);
  }
}

PermissionSnapshot _fullLegalPerms() => const PermissionSnapshot(
      permissions: {
        PermissionKey.legalCaseRead: true,
        PermissionKey.legalCaseUpdate: true,
        PermissionKey.legalCaseUploadDecision: true,
        PermissionKey.accountRead: true,
        PermissionKey.accountUpdate: true,
        PermissionKey.residentRead: true,
        PermissionKey.residentUpdate: true,
      },
      isLoaded: true,
    );

void main() {
  group('PaymentDocuments export helpers (zero hardcodes)', () {
    test('computeDefaultDosudebDeadline adds 15 days across month/year boundaries', () {
      expect(computeDefaultDosudebDeadline('04.12.2026'), '19.12.2026');
      expect(computeDefaultDosudebDeadline('20.12.2026'), '04.01.2027');
      expect(
        computeDefaultDosudebDeadline('', fallbackNow: DateTime(2026, 3, 1)),
        '16.03.2026',
      );
    });

    test('buildOrgRequisitesExportText includes INN, KPP, OGRN, BIK, account, bank, corr', () {
      final text = buildOrgRequisitesExportText({
        'inn': '0572001234',
        'kpp': '057201001',
        'ogrn': '1150572000123',
        'bik': '048209602',
        'account_number': '40702810100000001234',
        'bank_name': 'ДАГЕСТАНСКОЕ ОТДЕЛЕНИЕ №8590 ПАО СБЕРБАНК',
        'corr_account': '30101810400000000602',
      });
      expect(text, contains('ИНН: 0572001234'));
      expect(text, contains('КПП: 057201001'));
      expect(text, contains('ОГРН: 1150572000123'));
      expect(text, contains('БИК: 048209602'));
      expect(text, contains('Р/с: 40702810100000001234'));
      expect(text, contains('Корр/с: 30101810400000000602'));
    });

    test('computeDefaultCourtOrderPeriod closes historical periods on the last day of the month', () {
      final p1 = computeDefaultCourtOrderPeriod(
        selectedPeriodIso: '2026-02-01',
        availablePeriodsIso: const ['2025-05-01', '2026-02-01', '2025-10-01', '2026-03-01'],
        now: DateTime(2026, 4, 8),
      );
      expect(p1.periodFrom, '01.05.2025');
      expect(p1.periodTo, '28.02.2026');

      final leap = computeDefaultCourtOrderPeriod(
        selectedPeriodIso: '2024-02-01',
        availablePeriodsIso: const ['2024-02-01', '2024-03-01'],
        now: DateTime(2024, 3, 9),
      );
      expect(leap.periodFrom, '01.02.2024');
      expect(leap.periodTo, '29.02.2024');
    });

    test('buildPaymentDocumentsQueryParams passes has_court_decision=true when selected', () {
      final params = buildPaymentDocumentsQueryParams(
        sortBy: 'address',
        sortOrder: 'asc',
        hasCourtDecision: true,
      );
      expect(params['has_court_decision'], isTrue);
    });
  });

  group('CashierDocumentDetails & CashierHeaderKpi legal case integration', () {
    testWidgets('parses legalCase, shows active badge + scan chip, removes badge on recovered_auto', (tester) async {
      final raw = <String, dynamic>{
        'id': 501,
        'account_id': 42,
        'account_number': '100042',
        'fio': 'Магомедов Запир Гамидович',
        'address': 'ул. Ленина, д. 10, кв. 5',
        'period_date': '2026-12-01',
        'is_latest_period': true,
        'latest_doc_id': 501,
        'services': const [],
        'totals': {
          'debt_start': 30000.0,
          'charged': 5000.0,
          'paid': 0.0,
          'recalc': 0.0,
          'debt_end': 35000.0,
        },
        'has_court_decision': true,
        'legal_case': {
          'id': 9,
          'account_id': 42,
          'cycle_number': 1,
          'stage': 'court_decision',
          'has_court_decision': true,
          'recovery_status': 'unrecovered',
          'is_active_court_decision': true,
          'is_recovered': false,
          'has_decision_file': true,
          'decision_file_original_name': 'prikaz_42.pdf',
          'decision_file_mime_type': 'application/pdf',
        },
      };

      final details = CashierDocumentDetails.fromJson(raw);
      expect(details.isActiveCourtDecision, isTrue);
      expect(details.legalCase?.hasDecisionFile, isTrue);

      var openLegalTapped = false;
      var previewFileTapped = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: CashierHeaderKpi(
                details: details,
                isWide: true,
                onOpenLegalCase: () => openLegalTapped = true,
                onPreviewDecisionFile: () => previewFileTapped = true,
              ),
            ),
          ),
        ),
      );

      expect(find.text('Есть судебное решение'), findsOneWidget);
      expect(find.text('Скан решения суда'), findsOneWidget);

      await tester.tap(find.text('Есть судебное решение'));
      await tester.tap(find.text('Скан решения суда'));
      expect(openLegalTapped, isTrue);
      expect(previewFileTapped, isTrue);

      // После полной оплаты долга -> recovered_auto: бейдж «Есть судебное решение» мгновенно снимается
      final recovered = details.copyWithLegalCase(
        LegalCaseSummary.fromJson({
          'id': 9,
          'account_id': 42,
          'cycle_number': 1,
          'stage': 'court_decision',
          'has_court_decision': true,
          'recovery_status': 'recovered_auto',
          'is_active_court_decision': false,
          'is_recovered': true,
          'has_decision_file': true,
          'decision_file_original_name': 'prikaz_42.pdf',
          'decision_file_mime_type': 'application/pdf',
        }),
      );
      expect(recovered.isActiveCourtDecision, isFalse);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: CashierHeaderKpi(
                details: recovered,
                isWide: true,
                onOpenLegalCase: () {},
                onPreviewDecisionFile: () {},
              ),
            ),
          ),
        ),
      );

      expect(find.text('Есть судебное решение'), findsNothing);
      expect(find.text('Взыскано (авто)'), findsOneWidget);
      expect(find.text('Взыскано полностью (авто по оплате)'), findsOneWidget);
    });
  });

  group('PaymentDocumentsScreen filter, badge and in-place WS legal_case patch', () {
    testWidgets('patches legal_case recovered_auto in-place without extra HTTP GET', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final bus = RealtimeEventBus();
      addTearDown(bus.dispose);

      var docsFetchCount = 0;
      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'));
      dio.httpClientAdapter = _MockAdapter((options) async {
        if (options.path == '/payment-documents/periods') {
          return _json(['2026-12-01']);
        }
        if (options.path == '/payment-documents/locations') {
          return _json([
            {'id': 1, 'name': 'ул. Ленина, д. 10'},
          ]);
        }
        if (options.path == '/payment-documents/statistics') {
          return _json({
            'debtors_count': 2,
            'total_debt': 45000.0,
            'total_charged': 50000.0,
            'total_paid': 5000.0,
          });
        }
        if (options.path == '/payment-documents/') {
          docsFetchCount++;
          return _json({
            'total': 2,
            'items': [
              {
                'id': 1001,
                'account_id': 201,
                'account_number': '100201',
                'fio': 'Магомедов Запир Гамидович',
                'address': 'ул. Ленина, д. 10, кв. 5',
                'period_date': '2026-12-01',
                'total_debt_end': 32000.0,
                'total_charged': 35000.0,
                'total_paid': 3000.0,
                'total_recalc': 0.0,
                'has_court_decision': true,
                'legal_case': {
                  'id': 21,
                  'account_id': 201,
                  'stage': 'court_decision',
                  'has_court_decision': true,
                  'recovery_status': 'unrecovered',
                  'is_active_court_decision': true,
                  'is_recovered': false,
                },
              },
              {
                'id': 1002,
                'account_id': 202,
                'account_number': '100202',
                'fio': 'Алиев Али Алиевич',
                'address': 'ул. Ленина, д. 10, кв. 6',
                'period_date': '2026-12-01',
                'total_debt_end': 13000.0,
                'total_charged': 15000.0,
                'total_paid': 2000.0,
                'total_recalc': 0.0,
                'has_court_decision': false,
                'legal_case': {
                  'id': 22,
                  'account_id': 202,
                  'stage': 'pretrial_sent',
                  'has_court_decision': false,
                  'recovery_status': 'unrecovered',
                  'is_active_court_decision': false,
                  'is_recovered': false,
                },
              },
            ],
          });
        }
        return _json({}, statusCode: 404);
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
            realtimeEventBusProvider.overrideWithValue(bus),
            serverReachabilityProvider.overrideWith(_StaticReachabilityNotifier.new),
            outboxSummaryProvider.overrideWith((_) => Stream.value(const OutboxSummary())),
            outboxActiveItemsProvider.overrideWith((_) => Stream.value(const [])),
            outboxSyncActivityProvider.overrideWith((_) => const Stream.empty()),
            permissionStateProvider.overrideWith(
              () => _StaticPermissionNotifier(_fullLegalPerms()),
            ),
          ],
          child: const MaterialApp(home: PaymentDocumentsScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(docsFetchCount, 1);
      expect(find.byKey(const ValueKey('pd_filter_court_decision')), findsOneWidget);
      expect(find.text('Есть судебное решение'), findsOneWidget);
      expect(find.text('Досудебное отправлено'), findsOneWidget);

      // WS legal_case -> recovered_auto: in-place без повторного GET /payment-documents/
      bus.publish(
        RealtimeDomainEvent(
          entityType: 'legal_case',
          action: RealtimeAction.update,
          rawAction: 'update',
          entityId: '21',
          parentType: 'account',
          parentId: 201,
          entityData: const {
            'id': 21,
            'account_id': 201,
            'stage': 'court_decision',
            'has_court_decision': true,
            'recovery_status': 'recovered_auto',
            'is_active_court_decision': false,
            'is_recovered': true,
          },
          receivedAt: DateTime.now(),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();

      expect(docsFetchCount, 1);
      expect(find.text('Есть судебное решение'), findsNothing);
      expect(find.text('Досудебное отправлено'), findsOneWidget);
    });
  });

  group('AccountsListScreen filter and in-place WS legal_case patch', () {
    testWidgets('filters by Судебное решение and patches in-place without extra GET', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final bus = RealtimeEventBus();
      addTearDown(bus.dispose);

      var accountsFetchCount = 0;
      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'));
      dio.httpClientAdapter = _MockAdapter((options) async {
        if (options.path == '/accounts/') {
          accountsFetchCount++;
          return _json([
            {
              'id': 301,
              'account_number': '100301',
              'fio': 'Иванов Иван Иванович',
              'address': 'ул. Мира, д. 1, кв. 1',
              'has_court_decision': true,
              'legal_case': {
                'id': 31,
                'account_id': 301,
                'stage': 'court_decision',
                'has_court_decision': true,
                'recovery_status': 'unrecovered',
                'is_active_court_decision': true,
                'is_recovered': false,
              },
            },
            {
              'id': 302,
              'account_number': '100302',
              'fio': 'Петров Пётр Петрович',
              'address': 'ул. Мира, д. 1, кв. 2',
              'has_court_decision': false,
              'legal_case': null,
            },
          ]);
        }
        return _json([]);
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
            realtimeEventBusProvider.overrideWithValue(bus),
            serverReachabilityProvider.overrideWith(_StaticReachabilityNotifier.new),
            syncActivityProvider.overrideWith((_) => const Stream.empty()),
            isOfflineProvider.overrideWithValue(false),
            permissionStateProvider.overrideWith(
              () => _StaticPermissionNotifier(_fullLegalPerms()),
            ),
          ],
          child: const MaterialApp(home: AccountsListScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(accountsFetchCount, 1);
      expect(find.text('Судебное решение · 1'), findsOneWidget);
      expect(find.text('Есть судебное решение'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('accounts_filter_court_decision')));
      await tester.pumpAndSettle();

      expect(find.text('Иванов Иван Иванович'), findsOneWidget);
      expect(find.text('Петров Пётр Петрович'), findsNothing);

      // WS legal_case -> recovered_auto: снимаем фильтр-матч без повторного GET
      bus.publish(
        RealtimeDomainEvent(
          entityType: 'legal_case',
          action: RealtimeAction.update,
          rawAction: 'update',
          entityId: '31',
          parentType: 'account',
          parentId: 301,
          entityData: const {
            'id': 31,
            'account_id': 301,
            'stage': 'court_decision',
            'has_court_decision': true,
            'recovery_status': 'recovered_auto',
            'is_active_court_decision': false,
            'is_recovered': true,
          },
          receivedAt: DateTime.now(),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();

      expect(accountsFetchCount, 1);
      expect(find.text('Судебное решение · 0'), findsOneWidget);
      expect(find.text('Есть судебное решение'), findsNothing);
    });
  });

  group('ResidentsManagementScreen multi-account legal summary & filter', () {
    testWidgets('shows court decision badge, per-account breakdown, and sends has_court_decision filter', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final capturedQueries = <Map<String, dynamic>>[];
      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'));
      dio.httpClientAdapter = _MockAdapter((options) async {
        if (options.path == '/residents') {
          capturedQueries.add(Map<String, dynamic>.from(options.queryParameters));
          return _json([
            {
              'id': 77,
              'username': 'res77',
              'full_name': 'Гаджиев Руслан Ахмедович',
              'is_active': true,
              'is_blocked': false,
              'address': 'ул. Гамидова, д. 5',
              'account_number': '1001',
              'has_court_decision': true,
              'legal_case': {
                'id': 51,
                'account_id': 501,
                'stage': 'court_decision',
                'has_court_decision': true,
                'recovery_status': 'unrecovered',
                'is_active_court_decision': true,
                'is_recovered': false,
              },
              'legal_cases_summary': [
                {
                  'id': 51,
                  'account_id': 501,
                  'account_number': '1001',
                  'stage': 'court_decision',
                  'has_court_decision': true,
                  'recovery_status': 'unrecovered',
                  'is_active_court_decision': true,
                  'is_recovered': false,
                },
                {
                  'id': 52,
                  'account_id': 502,
                  'account_number': '1002',
                  'stage': 'court_filed',
                  'has_court_decision': false,
                  'recovery_status': 'unrecovered',
                  'is_active_court_decision': false,
                  'is_recovered': false,
                },
              ],
            },
          ]);
        }
        return _json([]);
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
            permissionStateProvider.overrideWith(
              () => _StaticPermissionNotifier(_fullLegalPerms()),
            ),
          ],
          child: const MaterialApp(home: ResidentsManagementScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Есть судебное решение'), findsOneWidget);
      expect(find.text('Л/С 1001: Суд. решение'), findsOneWidget);
      expect(find.text('Л/С 1002: В суде'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('residents_filter_court_decision')));
      await tester.pumpAndSettle();

      expect(capturedQueries.last['has_court_decision'], isTrue);
    });
  });

  group('DebtNoticesScreen legal badge, detail sheet button and WS patch', () {
    testWidgets('displays legal badge, opens detail sheet with button, and patches on WS', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final bus = RealtimeEventBus();
      addTearDown(bus.dispose);

      var noticesFetchCount = 0;
      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'));
      dio.httpClientAdapter = _MockAdapter((options) async {
        if (options.path == '/debt-notices/') {
          noticesFetchCount++;
          return _json([
            {
              'id': 801,
              'account_id': 401,
              'account_number': '100401',
              'fio': 'Магомедова Патимат Гамидовна',
              'address': 'ул. Дахадаева, д. 7, кв. 12',
              'notice_type': 'pretrial',
              'notice_type_label': 'Досудебная',
              'status': 'sent',
              'status_label': 'Отправлено',
              'debt_amount': 28500.0,
              'issued_date': '2026-12-01',
              'has_court_decision': true,
              'legal_case': {
                'id': 61,
                'account_id': 401,
                'stage': 'court_decision',
                'has_court_decision': true,
                'recovery_status': 'unrecovered',
                'is_active_court_decision': true,
                'is_recovered': false,
              },
            },
          ]);
        }
        return _json([]);
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
            realtimeEventBusProvider.overrideWithValue(bus),
            permissionStateProvider.overrideWith(
              () => _StaticPermissionNotifier(_fullLegalPerms()),
            ),
          ],
          child: const MaterialApp(home: DebtNoticesScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(noticesFetchCount, 1);
      expect(find.text('Есть судебное решение'), findsOneWidget);

      // Открываем детальный sheet уведомления
      await tester.tap(find.text('Магомедова Патимат Гамидовна'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('debt_notice_open_legal_case_btn')), findsOneWidget);
      expect(find.text('Этапы взыскания / Решение суда'), findsOneWidget);

      // Закрываем detail sheet
      Navigator.of(tester.element(find.byKey(const Key('debt_notice_open_legal_case_btn')))).pop();
      await tester.pumpAndSettle();

      // Шлём WS legal_case -> recovered_auto: in-place без лишнего GET
      bus.publish(
        RealtimeDomainEvent(
          entityType: 'legal_case',
          action: RealtimeAction.update,
          rawAction: 'update',
          entityId: '61',
          parentType: 'account',
          parentId: 401,
          entityData: const {
            'id': 61,
            'account_id': 401,
            'stage': 'court_decision',
            'has_court_decision': true,
            'recovery_status': 'recovered_auto',
            'is_active_court_decision': false,
            'is_recovered': true,
          },
          receivedAt: DateTime.now(),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();

      expect(noticesFetchCount, 1);
      expect(find.text('Есть судебное решение'), findsNothing);
      expect(find.text('Взыскано (авто)'), findsOneWidget);
    });
  });

  group('ActionLogEntry, AuditFinanceScreen & ActionLogListScreen legal_case support', () {
    test('ActionLogEntry labels legal_case entity and all 6 funnel actions', () {
      final actions = {
        'stage_changed': 'Смена этапа',
        'file_uploaded': 'Загрузка решения суда',
        'recovered_manual': 'Взыскано (вручную)',
        'recovered_auto_payment': 'Взыскано (авто по оплате)',
        'reopened_auto_undo': 'Возврат из взысканных',
        'new_cycle_started': 'Новый цикл взыскания',
      };
      for (final e in actions.entries) {
        final entry = ActionLogEntry.fromJson({
          'id': 1,
          'user_id': 1,
          'action_type': e.key,
          'entity_type': 'legal_case',
          'entity_id': 10,
          'timestamp': '2026-12-04T12:00:00Z',
        });
        expect(entry.entityLabel, 'судебного дела');
        expect(entry.actionLabel, e.value);
      }
    });

    testWidgets('AuditFinanceScreen includes legal_case in query and renders Судебная работа badge', (tester) async {
      final fakeSvc = _FakeActionLogService([
        ActionLogEntry.fromJson({
          'id': 901,
          'user_id': 1,
          'user_name': 'Юрист Тест',
          'action_type': 'recovered_auto_payment',
          'entity_type': 'legal_case',
          'entity_id': 15,
          'message': 'Автоматическое взыскание по оплате Л/С 100042',
          'timestamp': '2026-12-04T12:00:00Z',
        }),
      ]);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            actionLogServiceProvider.overrideWithValue(fakeSvc),
          ],
          child: const MaterialApp(home: AuditFinanceScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(fakeSvc.lastEntityType, contains('legal_case'));
      expect(find.text('Судебная работа'), findsOneWidget);
      expect(find.text('Автоматическое взыскание по оплате Л/С 100042'), findsOneWidget);
    });

    testWidgets('ActionLogListScreen prepends live legal_case WS event at top', (tester) async {
      final bus = RealtimeEventBus();
      addTearDown(bus.dispose);

      final fakeSvc = _FakeActionLogService([
        ActionLogEntry.fromJson({
          'id': 100,
          'user_id': 1,
          'user_name': 'Юрист Тест',
          'action_type': 'create',
          'entity_type': 'account',
          'entity_id': 42,
          'message': 'Создан счёт',
          'timestamp': '2026-12-04T11:00:00Z',
        }),
      ]);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            actionLogServiceProvider.overrideWithValue(fakeSvc),
            realtimeEventBusProvider.overrideWithValue(bus),
          ],
          child: const MaterialApp(home: ActionLogListScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Создан счёт'), findsOneWidget);

      // Живая вставка WS legal_case сверху ленты
      bus.publish(
        RealtimeDomainEvent(
          entityType: 'legal_case',
          action: RealtimeAction.update,
          rawAction: 'stage_changed',
          entityId: '15',
          actionLogId: 101,
          userId: 1,
          actorName: 'Юрист Тест',
          receivedAt: DateTime.now(),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Смена этапа судебного дела #15'), findsOneWidget);
      // Дожидаемся дебаунса таймера, чтобы tearDown прошёл чисто без pending timers
      await tester.pump(const Duration(milliseconds: 450));
    });
  });

  group('AccountDetailsScreen legal case tile & decision file preview button', () {
    testWidgets('shows Судебно-претензионная работа tile, file button, and live WS update', (tester) async {
      final bus = RealtimeEventBus();
      addTearDown(bus.dispose);

      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'));
      dio.httpClientAdapter = _MockAdapter((options) async {
        if (options.path.contains('/rooms') || options.path.contains('/bases')) {
          return _json([]);
        }
        if (options.path == '/legal-cases/account/42') {
          return _json({
            'id': 7,
            'account_id': 42,
            'organization_id': 1,
            'cycle_number': 1,
            'stage': 'court_decision',
            'has_court_decision': true,
            'recovery_status': 'unrecovered',
            'is_active_court_decision': true,
            'is_recovered': false,
            'has_decision_file': true,
            'decision_file_original_name': 'prikaz_42.pdf',
            'decision_file_mime_type': 'application/pdf',
            'events': const [],
          });
        }
        return _json([]);
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
            realtimeEventBusProvider.overrideWithValue(bus),
            permissionStateProvider.overrideWith(
              () => _StaticPermissionNotifier(_fullLegalPerms()),
            ),
          ],
          child: const MaterialApp(
            home: AccountDetailsScreen(
              accountId: 42,
              accountTitle: 'Л/С 100042',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('account_details_legal_case_tile')), findsOneWidget);
      expect(find.text('Судебно-претензионная работа'), findsOneWidget);
      expect(find.text('Есть судебное решение'), findsWidgets);
      expect(find.byKey(const Key('account_details_preview_decision_file_btn')), findsOneWidget);
      expect(find.text('prikaz_42.pdf'), findsOneWidget);

      // WS legal_case -> recovered_auto: снимает активный бейдж мгновенно
      bus.publish(
        RealtimeDomainEvent(
          entityType: 'legal_case',
          action: RealtimeAction.update,
          rawAction: 'update',
          entityId: '7',
          parentType: 'account',
          parentId: 42,
          entityData: const {
            'id': 7,
            'account_id': 42,
            'stage': 'court_decision',
            'has_court_decision': true,
            'recovery_status': 'recovered_auto',
            'is_active_court_decision': false,
            'is_recovered': true,
            'has_decision_file': true,
            'decision_file_original_name': 'prikaz_42.pdf',
            'decision_file_mime_type': 'application/pdf',
          },
          receivedAt: DateTime.now(),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();

      expect(find.text('Есть судебное решение'), findsNothing);
      expect(find.text('Взыскано (авто)'), findsOneWidget);
    });
  });
}
