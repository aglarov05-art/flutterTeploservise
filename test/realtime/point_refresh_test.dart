import 'dart:async';
import 'package:dio/dio.dart' show InterceptorsWrapper;
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/data_sync_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import '../offline/fake_adapter.dart';

final _ref = Provider<Ref>((ref) => ref);

class _Permissions extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.accountRead: true,
      PermissionKey.equipmentRead: true,
      PermissionKey.managementCompanyRead: true,
      PermissionKey.actionLogRead: true,
      PermissionKey.savedLocationRead: true,
    },
  );
}

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late DataSyncService service;
  late RealtimeService ws;
  late FakeAdapter server;
  late OfflineCacheStore store;
  late SyncRepository repo;
  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    server = FakeAdapter();
    server.on('GET', '/api/v1/sync/status', (request) {
      expect(request.queryParameters['capabilities'], true);
      return const FakeReply(200, {
        'last_action_id': 55,
        'bootstrap_ids': true,
      });
    });
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        dioProvider.overrideWithValue(fakeDio(server)),
        permissionStateProvider.overrideWith(_Permissions.new),
      ],
    );
    final device = DeviceIdService(SecureStorageService());
    ws = RealtimeService(SecureStorageService(), device);
    repo = container.read(syncRepositoryProvider);
    store = container.read(offlineCacheStoreProvider);
    service = DataSyncService(container.read(_ref), repo, ws, device);
  });
  tearDown(() async {
    service.dispose();
    ws.dispose();
    container.dispose();
    await db.close();
  });

  test(
    'one action appends to a bounded window without reloading 5000 rows',
    () async {
      await store.saveRevision('action_logs_recent', {
        'count': 5000,
        'watermark': 'old',
      });
      await store.putRecords('action_log', [
        for (var i = 1; i <= 5000; i++) OfflineRecord('$i', {'id': i}),
      ]);
      server.on('GET', '/api/v1/sync/bootstrap', (req) {
        expect(req.queryParameters['section'], 'action_logs_recent');
        expect(req.queryParameters['ids'], '5001');
        return const FakeReply(200, {
          'ids': [5001],
          'section': 'action_logs_recent',
          'items': [
            {'id': 5001},
          ],
          'has_more': false,
        });
      });
      await service.applyCommittedScopes(
        {'action_log'},
        recovery: false,
        actionHead: 5001,
        entityIds: {
          'action_log': {'5001'},
        },
      );
      expect(server.calls.single, endsWith('/sync/bootstrap'));
      expect(await store.countServerRecords('action_log'), 5000);
      expect(await store.getRecord('action_log', '1'), isNull);
      expect(await store.getRecord('action_log', '5001'), isNotNull);
      expect(await repo.getSyncCursor('realtime:scope:action_log'), isNull);
    },
  );
  test(
    'company label changes without replacing a house or reloading locations',
    () async {
      const uuid = '01234567-89ab-cdef-0123-456789abcdef';
      await db
          .into(db.savedLocations)
          .insert(
            SavedLocationsCompanion.insert(
              backendId: const Value(7),
              managementCompany: const Value(uuid),
              managementCompanyName: const Value('Старое'),
              name: const Value('Черновик'),
            ),
          );
      server.on(
        'GET',
        '/api/v1/management-companies/$uuid',
        (_) => const FakeReply(200, {'id': uuid, 'name': 'Новое'}),
      );
      await service.applyCommittedScopes(
        {'management_company'},
        recovery: false,
        entityIds: {
          'management_company': {uuid.replaceAll('-', '')},
        },
      );
      expect(server.calls, [
        'GET /api/v1/sync/status',
        'GET /api/v1/management-companies/$uuid',
      ]);
      final house = await db.select(db.savedLocations).getSingle();
      expect(house.managementCompanyName, 'Новое');
      expect(house.name, 'Черновик');
    },
  );
  test(
    'document tombstones preserve pending edits and unrelated installed XLS rows',
    () async {
      for (final name in ['payment_documents', 'xls_payment_details']) {
        await store.saveRevision(name, {'count': 2, 'watermark': 'old'});
      }
      await store.putRecords('payment_document', [
        for (var id in [1, 2]) OfflineRecord('$id', {'id': id}),
      ]);
      await db
          .into(db.pendingChanges)
          .insert(
            PendingChangesCompanion.insert(
              actionType: 'update',
              entityType: 'payment_document',
              entityId: const Value(2),
              createdAt: DateTime.now(),
            ),
          );
      server.on('GET', '/api/v1/sync/bootstrap', (req) {
        expect(req.queryParameters['ids'], '1,2');
        return const FakeReply(200, {
          'section': 'payment_documents',
          'ids': [1, 2],
          'items': [],
          'has_more': false,
        });
      });
      await service.applyCommittedScopes(
        {'payment_document'},
        recovery: true,
        entityIds: {
          'payment_document': {'1', '2'},
        },
      );
      expect(server.calls.length, 2);
      expect(await store.getRecord('payment_document', '1'), isNull);
      expect(await store.getRecord('payment_document', '2'), isNotNull);
      expect(await repo.pendingIds('payment_document'), {2});
    },
  );
  test(
    'unconfirmed point snapshot cannot delete a row or advance cursor',
    () async {
      await store.saveRevision('benefits', {'count': 1, 'watermark': 'old'});
      await store.putRecords('benefit', [
        const OfflineRecord('1', {'id': 1}),
      ]);
      server.on(
        'GET',
        '/api/v1/sync/bootstrap',
        (_) => const FakeReply(200, {
          'section': 'benefits',
          'ids': [2],
          'items': [],
          'has_more': false,
        }),
      );
      await expectLater(
        service.applyCommittedScopes(
          {'benefit'},
          recovery: true,
          entityIds: {
            'benefit': {'1'},
          },
        ),
        throwsFormatException,
      );
      expect(await store.getRecord('benefit', '1'), isNotNull);
      expect(await repo.getSyncCursor('realtime:row:benefit:1'), isNull);
    },
  );

  test(
    'point ids reach early and committed meter readers without confusing reading ids',
    () async {
      final bus = container.read(realtimeEventBusProvider);
      final remote = bus.remoteEvents.take(3).toList();
      final applied = bus.all.take(3).toList();
      await service.applyCommittedScopes(
        {'meter', 'meter_value'},
        recovery: false,
        entityIds: {
          'meter': {'9', '18'},
          'meter_value': {'31'},
        },
      );
      await service.applyCommittedScopes({'meter'}, recovery: false);
      final early = await remote;
      final late = await applied;
      expect(early, late);
      expect(early[0].affectsId(18), isTrue);
      expect(early[0].affectsId(31), isFalse);
      expect(early[1].entityIdInt, 31);
      expect(early[1].affectsId(9), isFalse);
      expect(early[1].changes?['affected_meter_ids'], [9, 18]);
      expect(early[2].affectsId(99), isTrue);
      expect(early[2].affectedIds, isNull);
      expect(server.calls, isEmpty);
    },
  );

  test(
    'equipment refresh targets both boilers and the affected unit only',
    () async {
      for (final unit in [7, 8]) {
        await repo.updateSyncCursor('equipment:detail:$unit', 1);
      }
      final component = container
          .read(realtimeEventBusProvider)
          .onEntity('equipment_component')
          .first;
      await service.applyCommittedScopes(
        {'equipment_boiler', 'boiler_equipment_unit', 'equipment_component'},
        recovery: true,
        entityIds: {
          'equipment_boiler': {'10', '20'},
          'boiler_equipment_unit': {'7'},
        },
      );
      final event = await component;
      expect(event.changes?['affected_boiler_house_ids'], [10, 20]);
      expect(event.changes?['affected_unit_ids'], [7]);
      expect(event.affectsId(99), isTrue);
      expect(
        server.calls,
        unorderedEquals([
          'GET /api/v1/sync/status',
          'GET /api/v1/equipment/boiler-houses/10/summary',
          'GET /api/v1/equipment/boiler-houses/20/summary',
          'GET /api/v1/equipment/units/7',
        ]),
      );
      expect(
        await repo.getSyncCursor('realtime:scope:boiler_equipment_unit'),
        isNull,
      );
      expect(
        await repo.getSyncCursor('realtime:row:boiler_equipment_unit:7'),
        55,
      );
    },
  );

  test(
    'broad sections share one manifest and publish only after both parallel reads',
    () async {
      for (final name in ['benefits', 'subsidies']) {
        await store.saveRevision(name, {'count': 1, 'watermark': 'old'});
      }
      server.on('GET', '/api/v1/sync/status', (request) {
        expect(request.queryParameters['cursor_only'], isNull);
        return const FakeReply(200, {
          'last_action_id': 80,
          'bootstrap_ids': true,
          'sections': {
            'benefits': {'count': 0, 'watermark': 'after'},
            'subsidies': {'count': 0, 'watermark': 'after'},
          },
        });
      });
      server.on(
        'GET',
        '/api/v1/sync/bootstrap',
        (req) => FakeReply(200, {
          'section': req.queryParameters['section'],
          'items': [],
          'has_more': false,
        }),
      );
      final entered = Completer<void>();
      final release = Completer<void>();
      final seen = <String>{};
      final late = <RealtimeDomainEvent>[];
      final subscription = container
          .read(realtimeEventBusProvider)
          .all
          .listen(late.add);
      addTearDown(subscription.cancel);
      container
          .read(dioProvider)
          .interceptors
          .add(
            InterceptorsWrapper(
              onRequest: (options, handler) async {
                if (options.path.endsWith('/sync/bootstrap')) {
                  seen.add(options.queryParameters['section'] as String);
                  if (seen.length == 2 && !entered.isCompleted) {
                    entered.complete();
                  }
                  await release.future;
                }
                handler.next(options);
              },
            ),
          );
      final applying = service.applyCommittedScopes({
        'benefit',
        'subsidy',
      }, recovery: false);
      try {
        await entered.future.timeout(const Duration(seconds: 10));
        expect(late, isEmpty);
        expect(await repo.getSyncCursor('realtime:scope:benefit'), isNull);
      } finally {
        release.complete();
        await applying;
      }
      await Future<void>.delayed(Duration.zero);
      expect(seen, {'benefits', 'subsidies'});
      expect(late.map((e) => e.entityType), ['benefit', 'subsidy']);
      expect(server.calls.length, 3);
      expect(await repo.getSyncCursor('realtime:scope:benefit'), 80);
    },
  );
}
