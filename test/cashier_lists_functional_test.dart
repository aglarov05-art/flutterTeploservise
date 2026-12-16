import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/action_log_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/offline_edit_permission.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/audit_finance_screen.dart';
import 'package:teploservice_flutter/screens/off_balance_screen.dart';
import 'package:teploservice_flutter/screens/payment_documents_screen.dart';
import 'package:teploservice_flutter/screens/receipt_reconcile_screen.dart';
import 'package:teploservice_flutter/services/action_log_service.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/server_reachability_service.dart';

class _Permissions extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.accountCreate: true,
      PermissionKey.accountRead: true,
      PermissionKey.receiptReconcileRead: true,
      PermissionKey.receiptReconcileUndo: true,
    },
  );
  void revoke() => state = const PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.accountRead: true,
      PermissionKey.receiptReconcileRead: true,
    },
  );
}

class _Audit extends Fake implements ActionLogService {
  bool delayNext = false;
  late final nextPage = Completer<List<ActionLogEntry>>();
  late final oldPage = Completer<List<ActionLogEntry>>();
  final calls = <(String?, int)>[];
  @override
  Future<void> requestFlush() async {}
  @override
  Future<List<ActionLogUser>> getActionLogUsers() async => [];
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
    calls.add((search, offset));
    if (offset > 0 && calls.length == 2) return oldPage.future;
    if (offset > 0 && delayNext) return nextPage.future;
    return [
      for (int i = 1; i <= (offset == 0 ? 50 : 1); i++)
        ActionLogEntry(
          id: offset + i,
          userId: 2,
          userName: 'Кассир',
          entityType: 'payment_document',
          actionType: 'payment',
          entityId: 7,
          message: '${search ?? "Исходный"} №${offset + i}',
          timestamp: DateTime(2026, 12, 10),
        ),
    ];
  }
}

class _Fixture {
  final requests = <RequestOptions>[];
  final permissions = _Permissions();
  final audit = _Audit();
  final bus = RealtimeEventBus();
  late final holdDoc = Completer<void>();
  String? delayedSearch;
  bool holdCreate = false;
  bool failSecond = false;
  bool wasUndone = false;
  Iterable<RequestOptions> get docs => requests.where(
    (r) => r.path == '/payment-documents/' && r.method == 'GET',
  );
  Iterable<RequestOptions> get writes =>
      requests.where((r) => r.method == 'POST');
  Future<Object> reply(RequestOptions req) async {
    final loc = req.queryParameters['location_id'] ?? 0;
    final query = req.queryParameters['search'] ?? '';
    if (req.path == '/payment-documents/') {
      if (req.method == 'POST') {
        if (holdCreate) await holdDoc.future;
        return {};
      }
      if (query == delayedSearch) await holdDoc.future;
      if (failSecond && query == 'Ошибка') {
        throw DioException(requestOptions: req);
      }
      return {
        'items': [
          {
            'id': 13,
            'account_number': '100$loc',
            'address': 'ПД-$loc-$query',
            'period_date': '2026-09-01',
          },
        ],
        'total': 1,
      };
    }
    return switch (req.path) {
      '/locations/off-balance/summary' => {
        'houses': [
          for (final id in [1, 2])
            {'id': id, 'name': 'Дом $id', 'accounts_count': 1},
        ],
      },
      '/accounts/' => [
        {
          'id': 100 + (loc as int),
          'account_number': '100$loc',
          'address': 'Адрес-$loc',
        },
      ],
      '/payment-documents/periods' => ['2026-09-01', '2026-10-01'],
      '/payment-documents/locations' => [
        {'id': 1, 'name': 'Дом 1'},
      ],
      '/payment-documents/statistics' => {'total_debt': 111.22},
      '/receipt-reconcile/items' => {
        'total': 1,
        'items': [
          {
            'id': 88,
            'batch_id': 9,
            'account_id': 101,
            'ocr_parsed': {'account_number': '1001'},
            'period_from': '2026-09-01',
            'period_to': '2026-10-01',
            'recognized_total_paid': 125.5,
            'status': wasUndone ? 'undone' : 'applied',
            'updated_at': wasUndone
                ? '2026-12-01T10:01:00Z'
                : '2026-12-01T10:00:00Z',
          },
        ],
      },
      '/receipt-reconcile/items/88/undo' => {
        'item': {'id': 88, 'batch_id': 9, 'status': 'undone'},
      },
      _ => [],
    };
  }

  Future<void> open(WidgetTester tester, Widget screen) async {
    tester.view.physicalSize = const Size(1024, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(bus.dispose);
    final dio = Dio();
    addTearDown(dio.close);
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          requests.add(options);
          try {
            final data = await reply(options);
            handler.resolve(
              Response(requestOptions: options, statusCode: 200, data: data),
            );
          } on DioException catch (e) {
            handler.reject(e);
          }
        },
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          permissionStateProvider.overrideWith(() => permissions),
          actionLogServiceProvider.overrideWithValue(audit),
          realtimeEventBusProvider.overrideWithValue(bus),
          isOfflineProvider.overrideWithValue(false),
          canEditOfflineProvider.overrideWithValue(false),
          outboxSummaryProvider.overrideWith(
            (_) => Stream.value(const OutboxSummary()),
          ),
          outboxSyncActivityProvider.overrideWith((_) => const Stream.empty()),
          outboxActiveItemsProvider.overrideWith((_) => Stream.value(const [])),
          serverReachabilityProvider.overrideWith(
            () => ServerReachabilityNotifier(() async => true),
          ),
        ],
        child: MaterialApp(home: screen),
      ),
    );
    await tester.pumpAndSettle();
  }
}

Finder _key(String v) => find.byKey(Key(v));
Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _tab(WidgetTester tester, String tab) =>
    _tap(tester, _key('off_balance_tab_$tab'));

void main() {
  late _Fixture f;
  setUp(() => f = _Fixture());

  testWidgets(
    'Ф15. Поиск на вкладке домов обновляет ранее загруженные документы',
    (tester) async {
      await f.open(tester, const OffBalanceScreen(initialTab: 'documents'));
      expect(find.text('ПД-0-'), findsOneWidget);
      await _tab(tester, 'houses');
      await tester.enterText(find.byType(TextField), 'Дом 2');
      await tester.pumpAndSettle();
      await _tab(tester, 'documents');
      expect(f.docs.last.queryParameters['search'], 'Дом 2');
      expect(find.text('ПД-0-Дом 2'), findsOneWidget);
      expect(find.text('ПД-0-'), findsNothing);
    },
  );
  testWidgets(
    'Ф15. Выбор дома через ЛС обновляет документы, снятие фильтра обновляет ЛС',
    (tester) async {
      await f.open(tester, const OffBalanceScreen(initialTab: 'documents'));
      await _tab(tester, 'houses');
      await _tap(tester, find.text('Лицевые счета (1)').last);
      expect(find.text('Адрес-2'), findsOneWidget);
      await _tab(tester, 'documents');
      expect(find.text('ПД-2-'), findsOneWidget);
      expect(f.docs.last.queryParameters['location_id'], 2);
      tester.widget<InputChip>(find.byType(InputChip)).onDeleted!();
      await tester.pumpAndSettle();
      await _tab(tester, 'accounts');
      expect(find.text('Адрес-0'), findsOneWidget);
    },
  );
  testWidgets(
    'Ф15. Запоздалый документ первого запроса не заменяет более свежий',
    (tester) async {
      f.delayedSearch = 'Старый';
      await f.open(tester, const OffBalanceScreen(initialTab: 'documents'));
      await tester.enterText(find.byType(TextField), 'Старый');
      await tester.pump(const Duration(milliseconds: 330));
      await tester.pump();
      expect(f.docs.last.queryParameters['search'], 'Старый');
      await tester.enterText(find.byType(TextField), 'Новый');
      await tester.pump(const Duration(milliseconds: 330));
      await tester.pumpAndSettle();
      expect(find.text('ПД-0-Новый'), findsOneWidget);
      f.holdDoc.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();
      expect(find.text('ПД-0-Новый'), findsOneWidget);
      expect(find.text('ПД-0-Старый'), findsNothing);
    },
  );
  testWidgets(
    'Ф15. При ошибке нового запроса старый документ не доступен для оплаты',
    (tester) async {
      f.failSecond = true;
      await f.open(tester, const OffBalanceScreen(initialTab: 'documents'));
      await tester.enterText(find.byType(TextField), 'Ошибка');
      await tester.pump(const Duration(milliseconds: 330));
      await tester.pumpAndSettle();
      expect(find.text('ПД-0-'), findsNothing);
      expect(find.text('Повторить'), findsOneWidget);
      f.failSecond = false;
      await _tap(tester, find.text('Повторить'));
      expect(find.text('ПД-0-Ошибка'), findsOneWidget);
    },
  );

  for (final realtime in [false, true]) {
    testWidgets(
      'Ф16. Догрузка после ${realtime ? "фонового обновления" : "изменения поиска"} во время запроса',
      (tester) async {
        await f.open(tester, const AuditFinanceScreen());
        void bottom() {
          final controller = tester
              .widget<ListView>(find.byType(ListView))
              .controller!;
          controller.jumpTo(controller.position.maxScrollExtent);
        }

        bottom();
        await tester.pump();
        expect(f.audit.calls.last, (null, 50));
        if (realtime) {
          f.bus.publish(
            RealtimeDomainEvent(
              entityType: 'payment_document',
              entityId: '7',
              action: RealtimeAction.update,
              rawAction: 'update',
              receivedAt: DateTime.now(),
            ),
          );
        } else {
          await tester.enterText(find.byType(TextField).first, 'Касса');
        }
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump();
        expect(f.audit.calls.length, greaterThanOrEqualTo(3));
        f.audit.oldPage.complete([]);
        await tester.pump();
        bottom();
        await tester.pump();
        await tester.pump();
        expect(f.audit.calls.where((e) => e.$2 == 50), hasLength(2));
        expect(f.audit.calls.last, (realtime ? null : 'Касса', 50));
      },
    );
  }

  testWidgets(
    'Сверка. Отзыв права отката во время подтверждения не вызывает запись',
    (tester) async {
      await f.open(tester, const ReceiptReconcileScreen(initialTabIndex: 1));
      await _tap(tester, _key('reconcile_history_undo_88'));
      f.permissions.revoke();
      await tester.pumpAndSettle();
      await _tap(tester, _key('reconcile_history_undo_confirm_btn'));
      expect(f.writes, isEmpty);
    },
  );

  testWidgets(
    'Создание ПД. Выбранный в списке месяц и счёт соответствуют запросу',
    (tester) async {
      await f.open(
        tester,
        const PaymentDocumentsScreen(accountId: 111, accountNumber: 'ТЕСТ-111'),
      );
      await _tap(tester, find.text('Период'));
      await _tap(tester, find.text('Октябрь 2026').last);
      await _tap(tester, find.byTooltip('Создать платёжный документ'));
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Октябрь 2026'),
        ),
        findsOneWidget,
      );
      await _tap(tester, find.text('Создать'));
      expect(f.writes.single.data['account_id'], 111);
      expect(f.writes.single.data['period_date'], '2026-10-01');
    },
  );
  testWidgets(
    'Создание ПД. Форма показывает номер выбранного счёта и сохраняет именно его',
    (tester) async {
      await f.open(
        tester,
        const PaymentDocumentsScreen(accountId: 111, accountNumber: 'ТЕСТ-111'),
      );
      await _tap(tester, find.byTooltip('Создать платёжный документ'));
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining('ТЕСТ-111'),
        ),
        findsOneWidget,
      );
      await _tap(tester, find.text('Создать'));
      expect(f.writes.single.data['account_id'], 111);
    },
  );
  testWidgets(
    'Создание ПД. Нельзя сменить период или закрыть форму во время сохранения',
    (tester) async {
      f.holdCreate = true;
      await f.open(
        tester,
        const PaymentDocumentsScreen(accountId: 111, accountNumber: 'ТЕСТ-111'),
      );
      await _tap(tester, find.byTooltip('Создать платёжный документ'));
      await tester.tap(find.text('Создать'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      expect(f.writes, hasLength(1));
      final period = find.ancestor(
        of: find.text('Период'),
        matching: find.byType(ListTile),
      );
      expect(tester.widget<ListTile>(period).onTap, isNull);
      await tester.tapAt(const Offset(4, 4));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(AlertDialog), findsOneWidget);
      f.holdDoc.complete();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(f.writes, hasLength(1));
    },
  );

  testWidgets('Ф16. Старый ответ не снимает блокировку новой страницы', (
    tester,
  ) async {
    f.audit.delayNext = true;
    await f.open(tester, const AuditFinanceScreen());
    void bottom() {
      final ctrl = tester.widget<ListView>(find.byType(ListView)).controller!;
      ctrl.jumpTo(0);
      ctrl.jumpTo(ctrl.position.maxScrollExtent);
    }

    bottom();
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, 'Касса');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    bottom();
    await tester.pump();
    expect(f.audit.calls.last, ('Касса', 50));
    f.audit.oldPage.complete([]);
    await tester.pump();
    bottom();
    await tester.pump();
    expect(f.audit.calls.where((c) => c == ('Касса', 50)), hasLength(1));
    f.audit.nextPage.complete([]);
    await tester.pumpAndSettle();
  });
  testWidgets(
    'Сверка. Отменённый в другой кассе чек не откатывается повторно',
    (tester) async {
      await f.open(tester, const ReceiptReconcileScreen(initialTabIndex: 1));
      await _tap(tester, _key('reconcile_history_undo_88'));
      f.wasUndone = true;
      f.bus.publish(
        RealtimeDomainEvent(
          entityType: 'receipt_reconcile',
          entityId: '88',
          action: RealtimeAction.reload,
          rawAction: 'reload',
          receivedAt: DateTime.now(),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(f.requests.where((r) => r.path.endsWith('/items')), hasLength(2));
      await _tap(tester, _key('reconcile_history_undo_confirm_btn'));
      expect(f.writes, isEmpty);
    },
  );
  testWidgets('Сверка. Отмена и подтверждение отката на нужном ЛС и периоде', (
    tester,
  ) async {
    await f.open(tester, const ReceiptReconcileScreen(initialTabIndex: 1));
    await _tap(tester, _key('reconcile_history_undo_88'));
    final dialog = find.byType(AlertDialog);
    expect(
      find.descendant(of: dialog, matching: find.textContaining('1001')),
      findsWidgets,
    );
    for (final detail in ['Сентябрь 2026', 'Октябрь 2026', '125,50 ₽']) {
      expect(
        find.descendant(of: dialog, matching: find.textContaining(detail)),
        findsOneWidget,
      );
    }
    await _tap(tester, find.text('Отмена'));
    expect(f.writes, isEmpty);
    await _tap(tester, _key('reconcile_history_undo_88'));
    await tester.enterText(_key('reconcile_undo_reason'), '  Ошибка в периоде  ');
    await _tap(tester, _key('reconcile_history_undo_confirm_btn'));
    expect(f.writes.single.data, {'reason': 'Ошибка в периоде'});
    expect(f.writes.single.path, '/receipt-reconcile/items/88/undo');
    expect(
      f.writes.single.headers['If-Unmodified-Since'],
      '2026-12-01T10:00:00Z',
    );
    expect(_key('reconcile_history_undo_88'), findsNothing);
  });
  testWidgets('Создание ПД. Если отозвали право, создание отменяется', (
    tester,
  ) async {
    await f.open(tester, const PaymentDocumentsScreen(accountId: 111));
    await _tap(tester, find.byTooltip('Создать платёжный документ'));
    f.permissions.revoke();
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Создать'));
    expect(f.writes, isEmpty);
  });
}
