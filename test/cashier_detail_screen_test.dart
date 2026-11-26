import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/cashier_detail_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';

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
}
