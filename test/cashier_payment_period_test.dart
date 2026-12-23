import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/cashier_detail_models.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/offline_edit_permission.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/cashier_detail/cashier_operation_panel.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';

const _actor = OutboxActorScope(organizationId: 7, userId: 11);
const _header = 'Оплачено от 10.2026 по 11.2026 включительно';

class _CashierApi {
  final dio = Dio();
  final previews = <Map<String, dynamic>>[];
  final payments = <RequestOptions>[];
  List<Map<String, dynamic>> coverage = const [];
  bool offline = false;
  double? rounding;

  _CashierApi() {
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (req, handler) {
          final body = req.data as Map<String, dynamic>;
          if (req.path.endsWith('/preview-operation')) {
            previews.add(body);
            handler.resolve(
              Response(
                requestOptions: req,
                data: {
                  'operation': body['operation'],
                  'doc_id': 77,
                  'period_display_header': _header,
                  'covered_periods': coverage,
                  'period_from': body['period_from'] ?? '2026-10-01',
                  'period_to': body['period_to'] ?? '2026-11-01',
                  'rounding_delta': rounding,
                  if (body['auto_writeoff_rounding'] == true &&
                      rounding != null)
                    'services_diff': [
                      {
                        'field': 'recalc',
                        'label': 'ТО',
                        'old_debt_end': rounding,
                        'new_debt_end': 0,
                      },
                    ],
                  'totals_diff': {
                    'new_debt_end': body['auto_writeoff_rounding'] == true
                        ? 0
                        : rounding,
                  },
                },
              ),
            );
          } else {
            payments.add(req);
            if (offline) {
              handler.reject(
                DioException(
                  requestOptions: req,
                  type: DioExceptionType.connectionError,
                ),
              );
            } else {
              handler.resolve(
                Response(requestOptions: req, data: {'status': 'ok'}),
              );
            }
          }
        },
      ),
    );
  }
}

CashierDocumentDetails _details({bool gap = false}) =>
    CashierDocumentDetails.fromJson({
      'id': 77,
      'period_date': '2026-12-01',
      'estimated_period_from': '2026-10-01',
      'debt_breakdown': [
        {'kind': 'period', 'period_date': '2026-12-01', 'amount': 3017.45},
        if (!gap)
          {'kind': 'period', 'period_date': '2026-11-01', 'amount': 3017.45},
        {'kind': 'period', 'period_date': '2026-10-01', 'amount': 2938.85},
      ],
      'services': [
        {
          'key': 'maintenance',
          'label': 'ТО',
          'charged': 2860.25,
          'debt_end': 8580.75,
        },
        {
          'key': 'odn_electricity',
          'label': 'ОДН',
          'charged': 157.20,
          'debt_end': 393.00,
        },
      ],
      'totals': {'charged': 3017.45, 'debt_end': 8973.75},
    });

Future<_CashierApi> _panel(
  WidgetTester tester, {
  CashierPaySubMode mode = CashierPaySubMode.smart,
  OfflineOutboxRepository? repo,
  bool gap = false,
}) async {
  final api = _CashierApi();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        dioProvider.overrideWithValue(api.dio),
        isOfflineProvider.overrideWithValue(false),
        outboxActorScopeProvider.overrideWithValue(_actor),
        if (repo != null) ...[
          canEditOfflineProvider.overrideWithValue(true),
          offlineOutboxRepositoryProvider.overrideWithValue(repo),
        ],
      ],
      child: MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SizedBox(
              width: 370,
              child: CashierOperationPanel(
                details: _details(gap: gap),
                initialPaySubMode: mode,
                canCreate: true,
                canUpdate: true,
                onOperationSuccess: () {},
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return api;
}

Finder _key(String key) => find.byKey(Key(key));
Future<void> _tap(WidgetTester tester, String key) async {
  final target = _key(key);
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _amount(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextField).first, text);
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'Предпросмотр скрывает только отмеченный сервером хвост округления',
    (tester) async {
      final api = await _panel(tester);
      api.coverage = [
        {'period_label': 'Октябрь', 'covered': 3017.45, 'status': 'full'},
        {'period_label': 'Ноябрь', 'covered': 0.04, 'status': 'partial'},
        {
          'period_label': 'Декабрь',
          'covered': 0.04,
          'status': 'partial',
          'rounding_only': true,
        },
      ];
      await _amount(tester, '3017,53');
      expect(find.textContaining('Октябрь:'), findsOneWidget);
      expect(find.text('Ноябрь: 0,04\u00A0₽ (част.)'), findsOneWidget);
      expect(find.textContaining('Декабрь:'), findsNothing);
    },
  );

  testWidgets(
    'Авто показывает строку чека дословно и не фиксирует рассчитанные месяцы',
    (tester) async {
      final api = await _panel(tester);
      await _amount(tester, '6034,90');
      expect(find.text(_header), findsOneWidget);
      expect(find.text('От 10.2026'), findsOneWidget);
      expect(find.text('По 11.2026'), findsOneWidget);
      expect(_key('cashier_rounding_switch'), findsNothing);
      await _tap(tester, 'cashier_sheet_submit_btn');
      expect(api.payments.single.path, '/payment-documents/77/pay-auto');
      for (final body in [api.previews.single, api.payments.single.data]) {
        expect(body, isNot(contains('period_from')));
        expect(body, isNot(contains('period_to')));
        expect(body['auto_writeoff_rounding'], isFalse);
      }
      expect(api.payments.single.data['total_amount'], 6034.90);
    },
  );

  testWidgets(
    'Чипы суммируют остатки, сохраняют ручной ввод, кнопка Авто снимает фиксацию',
    (tester) async {
      final api = await _panel(tester);
      for (final (n, amount) in [(1, 2938.85), (2, 5956.30), (3, 8973.75)]) {
        await _tap(tester, 'cashier_period_${n}m');
        expect(api.previews.last['amount'], amount);
        expect(api.previews.last['period_from'], '2026-10-01');
        expect(api.previews.last['period_to'], '2026-${9 + n}-01');
      }
      await _amount(tester, '6034,90');
      await _tap(tester, 'cashier_period_2m');
      expect(api.previews.last['amount'], 6034.90);
      expect(api.previews.last['period_to'], '2026-11-01');
      await _tap(tester, 'cashier_period_reset');
      expect(api.previews.last, isNot(contains('period_from')));
      expect(api.previews.last, isNot(contains('period_to')));
      expect(api.previews.last['amount'], 6034.90);
    },
  );

  testWidgets('Чипы исключают уже оплаченный месяц между долгами', (
    tester,
  ) async {
    await _panel(tester, gap: true);
    expect(_key('cashier_period_1m'), findsOneWidget);
    expect(_key('cashier_period_2m'), findsNothing);
    expect(_key('cashier_period_3m'), findsNothing);
  });

  for (final mode in [CashierPaySubMode.byService, CashierPaySubMode.manual]) {
    testWidgets(
      'Ручной период декабрь–январь передаётся в preview и pay (${mode.name})',
      (tester) async {
        final api = await _panel(tester, mode: mode);
        await _amount(tester, '5720,50');
        await _tap(tester, 'cashier_period_from');
        await _tap(tester, 'month_picker_m_12');
        expect(api.previews.last['period_to'], '2026-12-01');
        await _tap(tester, 'cashier_period_to');
        await _tap(tester, 'month_picker_next_year');
        await _tap(tester, 'month_picker_m_1');
        await _tap(tester, 'cashier_sheet_submit_btn');
        expect(api.payments.single.path, '/payment-documents/77/pay');
        expect(api.payments.single.data['paid_maintenance'], 5720.50);
        for (final body in [api.previews.last, api.payments.single.data]) {
          expect(body['period_from'], '2026-12-01');
          expect(body['period_to'], '2027-01-01');
        }
      },
    );
  }

  testWidgets(
    'Списание доступно только для копеек и сбрасывается при изменении суммы',
    (tester) async {
      final api = await _panel(tester);
      api.rounding = 0.50;
      await _amount(tester, '8973.25');
      expect(find.textContaining('+0,50\u00A0₽ до 0,00\u00A0₽'), findsOneWidget);
      await _tap(tester, 'cashier_rounding_switch');
      expect(api.previews.last['auto_writeoff_rounding'], isTrue);
      expect(find.text('Округление · ТО'), findsOneWidget);
      api.rounding = 0.51;
      await _amount(tester, '8973.24');
      expect(api.previews.last['auto_writeoff_rounding'], isFalse);
      expect(_key('cashier_rounding_switch'), findsNothing);
    },
  );

  testWidgets(
    'Согласие на списание снимается, когда сервер перестаёт предлагать округление',
    (tester) async {
      final api = await _panel(tester);
      api.rounding = 0.02;
      await _amount(tester, '8973.73');
      api.rounding = null;
      await _tap(tester, 'cashier_rounding_switch');
      expect(_key('cashier_rounding_switch'), findsNothing);
      expect(api.previews.last['auto_writeoff_rounding'], isFalse);
      await _tap(tester, 'cashier_sheet_submit_btn');
      expect(api.payments.single.data['auto_writeoff_rounding'], isFalse);
    },
  );

  testWidgets(
    'Повтор из офлайн-очереди сохраняет диапазон, списание и ключ операции',
    (tester) async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = OfflineOutboxRepository(db);
      final api = await _panel(tester, repo: repo);
      api.rounding = -0.22;
      await _amount(tester, '8973.97');
      await _tap(tester, 'cashier_period_3m');
      expect(find.textContaining('−0,22\u00A0₽ до 0,00\u00A0₽'), findsOneWidget);
      await _tap(tester, 'cashier_rounding_switch');
      expect(api.previews.last['auto_writeoff_rounding'], isTrue);
      api.offline = true;
      await _tap(tester, 'cashier_sheet_submit_btn');
      final initial = api.payments.single;
      expect(initial.data['period_from'], '2026-10-01');
      expect(initial.data['period_to'], '2026-12-01');
      expect(initial.data['auto_writeoff_rounding'], isTrue);
      final queued = await tester.runAsync(
        () => repo.getDuePending(
          organizationId: _actor.organizationId,
          userId: _actor.userId,
          ignoreSchedule: true,
        ),
      );
      expect(queued, hasLength(1));
      expect(queued!.single.idempotencyKey, initial.headers['Idempotency-Key']);
      // A transport failure defers automatic retries. Check both sides
      // of the scheduled instant without sleeping or guessing the jitter.
      final next = queued.single.nextRetryAt!;
      Future<List<int>?> dueAt(DateTime now) => tester.runAsync(() async {
        final due = await repo.getDuePending(
          organizationId: _actor.organizationId,
          userId: _actor.userId,
          now: now,
        );
        return due.map((row) => row.id).toList();
      });
      expect(await dueAt(next.subtract(const Duration(seconds: 1))), isEmpty);
      expect(await dueAt(next), [queued.single.id]);
      api.offline = false;
      final sync = OutboxSyncService(
        repository: repo,
        dio: api.dio,
        actorScope: () => _actor,
        isServerUnreachable: () => api.offline,
      );
      addTearDown(sync.dispose);
      expect(await tester.runAsync(sync.syncNow), 1);
      expect(api.payments.length, 2);
      expect(api.payments.last.data, initial.data);
      expect(
        api.payments.last.headers['Idempotency-Key'],
        initial.headers['Idempotency-Key'],
      );
    },
  );
}
