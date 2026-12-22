import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/action_log_models.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/offline_edit_permission.dart';
import 'package:teploservice_flutter/providers/pending_count_provider.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/screens/action_log_list_screen.dart';
import 'package:teploservice_flutter/screens/sync_queue_screen.dart';
import 'package:teploservice_flutter/services/action_log_service.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/location_service.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/sync_worker.dart';
import 'package:teploservice_flutter/widgets/house_selection_dialog.dart';
import 'package:teploservice_flutter/widgets/management_company_selection_dialog.dart';
import 'package:teploservice_flutter/widgets/websocket_diagnostics_sheet.dart';

class _StreamingActionLogService extends Fake implements ActionLogService {
  List<ActionLogEntry> serverRows;
  int fetchCalls = 0;

  _StreamingActionLogService(this.serverRows);

  @override
  Future<void> requestFlush() async {}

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
    fetchCalls++;
    return serverRows.where((e) {
      if (entityType != null && e.entityType != entityType) return false;
      if (actionType != null && e.actionType != actionType) return false;
      if (userId != null && e.userId != userId) return false;
      return true;
    }).toList();
  }

  @override
  Future<List<ActionLogUser>> getActionLogUsers() async => [
        ActionLogUser(id: 10, username: 'operator', fullName: 'Иван Операторов'),
      ];
}

class _OfflineLocationService extends Fake implements LocationService {
  @override
  Future<List<SavedLocationResponse>> searchHouses({
    HouseBuildingKind? houseKind,
    int skip = 0,
    int limit = 100,
    String? q,
    bool unassignedOnly = false,
    HouseDirectorySort? sort,
  }) async {
    throw DioException(
      requestOptions: RequestOptions(path: '/saved-locations/'),
      type: DioExceptionType.connectionError,
    );
  }
}

class _MockMcAdapter implements HttpClientAdapter {
  List<Map<String, dynamic>> companies;
  int calls = 0;

  _MockMcAdapter(this.companies);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls++;
    final json = '[${companies.map((c) => '{"id":"${c['id']}","name":"${c['name']}"}').join(',')}]';
    return ResponseBody.fromString(
      json,
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _FakeSyncRepo extends Fake implements SyncRepository {
  @override
  Stream<List<PendingChangeDb>> watchUnsyncedChanges() =>
      Stream.value(const <PendingChangeDb>[]);
}

void main() {
  group('Phase 6: ActionLogListScreen live streaming', () {
    testWidgets('streams incoming WS event immediately, deduplicates by id, zero build mutations', (
      tester,
    ) async {
      final bus = RealtimeEventBus();
      addTearDown(bus.dispose);

      final service = _StreamingActionLogService([
        ActionLogEntry(
          id: 100,
          userId: 10,
          userName: 'Иван Операторов',
          entityType: 'saved_location',
          actionType: 'update',
          message: 'Обновлён дом ул. Мира 1',
          timestamp: DateTime(2026, 6, 1, 10, 0),
        ),
      ]);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            realtimeEventBusProvider.overrideWithValue(bus),
            actionLogServiceProvider.overrideWithValue(service),
          ],
          child: const MaterialApp(home: ActionLogListScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Обновлён дом ул. Мира 1'), findsOneWidget);

      // Publish live domain event with actionLogId = 101
      final liveEvent = RealtimeDomainEvent.fromActionMap({
        'entity_type': 'incident',
        'action_type': 'create',
        'entity_id': '555',
        'action_log_id': 101,
        'user_id': 10,
        'actor_name': 'Иван Операторов',
        'updated_at': '2026-06-01T10:05:00Z',
      });
      // Update serverRows so debounced silent refresh also returns 101
      service.serverRows = [
        ActionLogEntry(
          id: 101,
          userId: 10,
          userName: 'Иван Операторов',
          entityType: 'incident',
          actionType: 'create',
          entityId: 555,
          message: 'Создание инцидента #555',
          timestamp: DateTime(2026, 6, 1, 10, 5),
        ),
        ...service.serverRows,
      ];

      bus.publish(liveEvent);
      // Duplicate event with same action_log_id must NOT duplicate row
      bus.publish(liveEvent);
      // Pump microtask delivery + widget rebuild frame (still BEFORE 350ms debounce!)
      await tester.pump();
      await tester.pump();

      expect(find.text('Создание инцидента #555'), findsOneWidget);

      // Wait for 350ms debounced silent sync to hydrate and settle
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(find.text('Создание инцидента #555'), findsOneWidget);
      expect(find.text('Обновлён дом ул. Мира 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('Phase 6: WebSocketDiagnosticsSheet live client card', () {
    testWidgets('displays local WS connection state, event/ACK counters and global_sync_cursor', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(420, 1100);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: Scaffold(
              body: WebSocketDiagnosticsSheet(
                cursorLoader: () async => 4242,
                statsLoader: () async => {
                  'summary': {
                    'online_users': 2,
                    'online_devices': 3,
                    'pending_messages': 0,
                    'total_disconnects': 0,
                    'redis_connected': true,
                    'worker_id': 'w-1',
                  },
                  'connections': const [],
                  'reasons_summary': const [],
                  'recent_disconnects': const [],
                },
              ),
            ),
          ),
        ),
      );

      await tester.pumpAndSettle();

      expect(find.text('Локальный клиент WebSocket'), findsOneWidget);
      expect(find.text('Входящих событий'), findsOneWidget);
      expect(find.text('Подтверждено ACK'), findsOneWidget);
      expect(find.text('Курсор синхронизации'), findsOneWidget);
      expect(find.text('#4242'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('Phase 6: SyncQueueScreen shows OfflineOutbox alongside PendingChanges', () {
    testWidgets('renders outbox items and hides contradictory empty banner when outbox is non-empty', (
      tester,
    ) async {
      final outboxItem = OfflineOutboxDb(
        id: 1,
        organizationId: 1,
        userId: 7,
        operationType: OutboxOperationType.cashierPayment,
        idempotencyKey: 'idem-1',
        endpoint: '/payment-documents/101/pay',
        method: 'POST',
        payloadJson: '{}',
        title: 'Оплата ЛС 1001 — 2500 ₽',
        status: OutboxStatus.pending,
        retryCount: 0,
        clientCreatedAt: DateTime(2026, 6, 1, 12, 0),
        updatedAt: DateTime(2026, 6, 1, 12, 0),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            syncRepositoryProvider.overrideWithValue(_FakeSyncRepo()),
            canEditOfflineProvider.overrideWithValue(false),
            isOfflineProvider.overrideWithValue(true),
            pendingCountsProvider.overrideWith((_) => Stream.value(const PendingCounts())),
            outboxActiveItemsProvider.overrideWith((_) => Stream.value([outboxItem])),
            syncActivityProvider.overrideWith((_) => Stream.value(const SyncActivity())),
            outboxSyncActivityProvider.overrideWith((_) => Stream.value(const OutboxSyncActivity())),
          ],
          child: const MaterialApp(home: SyncQueueScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Оплата ЛС 1001 — 2500 ₽'), findsOneWidget);
      // Should reflect combined count (1 item waiting), NOT "Все изменения отправлены"
      expect(find.text('Все изменения отправлены'), findsNothing);
      expect(find.textContaining('Ждут связи: 1 изменение'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('Phase 6: HouseSelectionDialog offline unassignedOnly without 100 cap', () {
    testWidgets('filters unassignedOnly and returns all >100 matching local houses', (
      tester,
    ) async {
      late AppDatabase db;
      await tester.runAsync(() async {
        db = AppDatabase.forTesting(NativeDatabase.memory());
        await db.batch((b) {
          for (int i = 1; i <= 120; i++) {
            b.insert(
              db.savedLocations,
              SavedLocationsCompanion.insert(
                backendId: Value(i),
                name: Value('Дом свободный $i'),
                boilerHouseId: const Value(null),
                isStub: const Value(false),
              ),
            );
          }
          for (int i = 121; i <= 135; i++) {
            b.insert(
              db.savedLocations,
              SavedLocationsCompanion.insert(
                backendId: Value(i),
                name: Value('Дом привязанный $i'),
                boilerHouseId: const Value(77),
                isStub: const Value(false),
              ),
            );
          }
        });
      });

      try {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              databaseProvider.overrideWithValue(db),
              isOfflineProvider.overrideWithValue(true),
              locationServiceProvider.overrideWithValue(_OfflineLocationService()),
            ],
            child: const MaterialApp(
              home: Scaffold(
                body: HouseSelectionDialog(unassignedOnly: true),
              ),
            ),
          ),
        );
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pumpAndSettle();

        // Subtitle must report ALL 120 unassigned houses (NOT capped at 100 and NOT 135!)
        expect(find.text('Без котельной • найдено 120'), findsOneWidget);
        expect(find.text('Дом привязанный 121'), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.runAsync(() => db.close());
      }
    });
  });

  group('Phase 6: ManagementCompanySelectionDialog live realtime', () {
    testWidgets('reloads silently when management_company WS event arrives', (
      tester,
    ) async {
      final bus = RealtimeEventBus();
      addTearDown(bus.dispose);

      final adapter = _MockMcAdapter([
        {'id': 'mc-1', 'name': 'УК Альфа'},
      ]);
      final dio = Dio()..httpClientAdapter = adapter;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            realtimeEventBusProvider.overrideWithValue(bus),
            dioProvider.overrideWithValue(dio),
          ],
          child: const MaterialApp(
            home: Scaffold(body: ManagementCompanySelectionDialog()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('УК Альфа'), findsOneWidget);
      expect(find.text('УК Бета'), findsNothing);

      // Update server response and emit WS event
      adapter.companies = [
        {'id': 'mc-1', 'name': 'УК Альфа'},
        {'id': 'mc-2', 'name': 'УК Бета'},
      ];
      bus.publish(RealtimeDomainEvent.fromActionMap({
        'entity_type': 'management_company',
        'action_type': 'create',
        'entity_id': 'mc-2',
      }));

      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();

      expect(find.text('УК Бета'), findsOneWidget);
      expect(adapter.calls, greaterThanOrEqualTo(2));
      expect(tester.takeException(), isNull);
    });
  });
}
