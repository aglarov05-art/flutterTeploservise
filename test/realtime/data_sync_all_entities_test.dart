import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/data_sync_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/services/sync_service.dart';

class _StubDeviceIdService extends DeviceIdService {
  _StubDeviceIdService() : super(SecureStorageService());

  @override
  Future<String> getDeviceId() async => 'test-device-1';
}

void main() {
  late AppDatabase db;
  late ProviderContainer container;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        deviceIdServiceProvider.overrideWithValue(_StubDeviceIdService()),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  test('Drift v23 has unique SavedLocations.backendId index and atomic in-place upsert', () async {
    final rows = await db
        .customSelect("SELECT name FROM sqlite_master WHERE type = 'index'")
        .get();
    final idxNames = rows.map((r) => r.read<String>('name')).toSet();
    expect(idxNames, contains('saved_locations_backend_id'));

    final repo = container.read(syncRepositoryProvider);
    await repo.upsertSavedLocations([
      SavedLocationResponse(
        id: 100,
        name: 'ул. Мира, 1',
        latitude: 55.1,
        longitude: 37.2,
        createdAt: '2026-01-01T00:00:00Z',
      ),
    ]);

    final firstRow = await (db.select(db.savedLocations)
          ..where((t) => t.backendId.equals(100)))
        .getSingle();

    await repo.upsertSavedLocations([
      SavedLocationResponse(
        id: 100,
        name: 'ул. Мира, 1 (обновлён)',
        latitude: 55.1,
        longitude: 37.2,
        floors: 9,
        createdAt: '2026-01-01T00:00:00Z',
      ),
    ]);

    final allRows = await db.select(db.savedLocations).get();
    expect(allRows.length, 1);
    expect(allRows.single.id, firstRow.id);
    expect(allRows.single.name, 'ул. Мира, 1 (обновлён)');
    expect(allRows.single.floors, 9);
  });

  test('DataSyncService publishes typed events, patches CachedRecords, invalidates HTTP cache, advances unified cursor', () async {
    final bus = container.read(realtimeEventBusProvider);
    final cacheStore = container.read(offlineCacheStoreProvider);
    final repo = container.read(syncRepositoryProvider);

    await cacheStore.putHttp('GET:/tariffs/', '/tariffs/', '[{"id":1,"rate":100}]', 200);
    await cacheStore.putRecords(OfflineCollections.tariff, [
      const OfflineRecord('1', {'id': 1, 'name': 'Отопление', 'rate': 2000.0}),
    ]);
    expect(await cacheStore.getHttp('GET:/tariffs/'), isNotNull);

    final events = <RealtimeDomainEvent>[];
    final sub = bus.all.listen(events.add);

    final stubDevice = _StubDeviceIdService();
    final rt = RealtimeService(SecureStorageService(), stubDevice);
    final dataSync = DataSyncService(
      container.read(_testRefProvider),
      repo,
      rt,
      stubDevice,
    );

    await dataSync.processAction({
      'id': 555,
      'entity_type': 'tariff',
      'action_type': 'update',
      'entity_id': '1',
      'organization_id': 1,
      'entity_data': {'id': 1, 'name': 'Отопление', 'rate': 2750.0},
    });

    await Future<void>.delayed(Duration.zero);

    final cursor = await repo.getSyncCursor(SyncService.cursorKey);
    expect(cursor, 555);

    final cachedTariff = await cacheStore.getRecord(OfflineCollections.tariff, '1');
    expect(cachedTariff, isNotNull);
    expect(cachedTariff!['rate'], 2750.0);

    expect(await cacheStore.getHttp('GET:/tariffs/'), isNull);

    expect(events.length, 1);
    expect(events.single.entityType, 'tariff');
    expect(events.single.action, RealtimeAction.update);
    expect(events.single.entityData?['rate'], 2750.0);

    await dataSync.processAction({
      'id': 556,
      'entity_type': 'saved_location_photo',
      'action_type': 'create',
      'entity_id': '77',
      'parent_id': 100,
      'entity_data': {
        'id': 77,
        'location_id': 100,
        'file_url': '/uploads/houses/77.jpg',
        'created_at': '2026-06-01T00:00:00Z',
      },
    });
    final housePhotos = await repo.watchHousePhotos(100).first;
    expect(housePhotos.length, 1);
    expect(housePhotos.single.id, 77);

    final batchCounts = <int>[];
    final batchSub = dataSync.onBatchApplied.listen(batchCounts.add);
    dataSync.enterBatchMode();
    dataSync.exitBatchMode();
    await Future<void>.delayed(Duration.zero);
    expect(batchCounts, isEmpty);

    await sub.cancel();
    await batchSub.cancel();
    dataSync.dispose();
    rt.dispose();
  });

  test('incident_comment create/update/delete updates lastComment in watchAllIncidents and watchIncidentById', () async {
    final repo = container.read(syncRepositoryProvider);
    final stubDevice = _StubDeviceIdService();
    final rt = RealtimeService(SecureStorageService(), stubDevice);
    final dataSync = DataSyncService(
      container.read(_testRefProvider),
      repo,
      rt,
      stubDevice,
    );

    await repo.upsertIncidents([
      IncidentResponse(
        id: 500,
        title: 'Тестовый инцидент',
        severity: 'high',
        status: IncidentStatus.open,
        startedAt: '2026-06-01T10:00:00Z',
        createdAt: '2026-06-01T10:00:00Z',
      ),
    ]);

    // Create comment
    await dataSync.processAction({
      'id': 601,
      'entity_type': 'incident_comment',
      'action_type': 'create',
      'entity_id': '9001',
      'entity_data': {
        'id': 9001,
        'incident_id': 500,
        'text': 'Первое сообщение',
        'created_at': '2026-06-01T10:05:00Z',
        'is_system_message': true,
      },
    });
    var single = await repo.watchIncidentById(500).first;
    expect(single?.lastComment?.text, 'Первое сообщение');
    var all = await repo.watchAllIncidents().first;
    expect(all.single.lastComment?.text, 'Первое сообщение');

    // Update comment
    await dataSync.processAction({
      'id': 602,
      'entity_type': 'incident_comment',
      'action_type': 'update',
      'entity_id': '9001',
      'entity_data': {
        'id': 9001,
        'incident_id': 500,
        'text': 'Исправленное сообщение',
        'created_at': '2026-06-01T10:05:00Z',
        'is_system_message': true,
      },
    });
    single = await repo.watchIncidentById(500).first;
    expect(single?.lastComment?.text, 'Исправленное сообщение');

    // Delete comment -> lastComment becomes null
    await dataSync.processAction({
      'id': 603,
      'entity_type': 'incident_comment',
      'action_type': 'delete',
      'entity_id': '9001',
    });
    single = await repo.watchIncidentById(500).first;
    expect(single?.lastComment, isNull);

    dataSync.dispose();
    rt.dispose();
  });

  test('OfflineResolver absorbs and resolves /extra-services wrapped {items: [...]} payload', () async {
    final cacheStore = container.read(offlineCacheStoreProvider);

    await OfflineResolver.absorb(
      cacheStore,
      '/extra-services',
      const {},
      {
        'items': [
          {'id': 11, 'name': 'Домофон', 'rate': 75.0},
          {'id': 12, 'name': 'Видеонаблюдение', 'rate': 120.0},
        ],
        'total': 2,
      },
    );

    final resolved = await OfflineResolver.resolve(cacheStore, '/extra-services', const {});
    expect(resolved, isA<Map<String, dynamic>>());
    final map = resolved! as Map<String, dynamic>;
    expect(map['total'], 2);
    expect((map['items'] as List).length, 2);
  });

  test('DataSyncService handles cashier_shift, extra_service_subscriber, gis_pd_* and clearAllDomainCacheTables preserves queues', () async {
    final repo = container.read(syncRepositoryProvider);
    final cacheStore = container.read(offlineCacheStoreProvider);
    final stubDevice = _StubDeviceIdService();
    final rt = RealtimeService(SecureStorageService(), stubDevice);
    final dataSync = DataSyncService(
      container.read(_testRefProvider),
      repo,
      rt,
      stubDevice,
    );

    await cacheStore.putHttp('GET:/extra-services/', '/extra-services/', '{}', 200);
    await cacheStore.putHttp('GET:/gis-details/1', '/gis-details/1', '{}', 200);
    await cacheStore.putHttp('GET:/payment-documents/reports/cashier-shift', '/payment-documents/reports/cashier-shift', '{}', 200);
    await cacheStore.putRecords(OfflineCollections.cashierShift, [
      const OfflineRecord('today', {'id': 'today', 'total_paid': 100.0}),
    ]);

    await dataSync.processAction({
      'id': 701,
      'entity_type': 'extra_service_subscriber',
      'action_type': 'create',
      'entity_id': '10',
    });
    expect(await cacheStore.getHttp('GET:/extra-services/'), isNull);

    await dataSync.processAction({
      'id': 702,
      'entity_type': 'gis_pd_debt',
      'action_type': 'update',
      'entity_id': '20',
    });
    expect(await cacheStore.getHttp('GET:/gis-details/1'), isNull);

    await dataSync.processAction({
      'id': 703,
      'entity_type': 'cashier_shift',
      'action_type': 'update',
      'entity_id': 'today',
      'entity_data': {'id': 'today', 'total_paid': 250.0},
    });
    expect(await cacheStore.getHttp('GET:/payment-documents/reports/cashier-shift'), isNull);
    final shift = await cacheStore.getRecord(OfflineCollections.cashierShift, 'today');
    expect(shift?['total_paid'], 250.0);

    // Seed Drift cache + both offline queues
    await repo.upsertSavedLocations([
      SavedLocationResponse(
        id: 201,
        name: 'ул. Ленина, 5',
        latitude: 55.0,
        longitude: 37.0,
        createdAt: '2026-01-01T00:00:00Z',
      ),
    ]);
    await repo.enqueueChange(
      entityType: 'incident',
      entityId: 500,
      actionType: 'update',
      payload: {'title': 'offline edit'},
    );
    await db.into(db.offlineOutbox).insert(
      OfflineOutboxCompanion.insert(
        idempotencyKey: 'key-preserve-1',
        operationType: 'cashier_payment',
        title: 'Платёж 100 ₽',
        endpoint: '/payment-documents/1/pay',
        payloadJson: '{}',
        clientCreatedAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ),
    );

    await repo.clearAllDomainCacheTables();

    // Server cache cleared
    expect(await db.select(db.savedLocations).get(), isEmpty);
    // Offline queues MUST survive intact
    expect((await db.select(db.pendingChanges).get()).length, 1);
    expect((await db.select(db.offlineOutbox).get()).length, 1);

    dataSync.dispose();
    rt.dispose();
  });
}

final _testRefProvider = Provider<Ref>((ref) => ref);
