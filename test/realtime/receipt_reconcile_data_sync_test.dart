import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/data_sync_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/services/sync_service.dart';

class _StubDeviceIdService extends DeviceIdService {
  _StubDeviceIdService() : super(SecureStorageService());

  @override
  Future<String> getDeviceId() async => 'reconcile-sync-test-device';
}

final _testRefProvider = Provider<Ref>((ref) => ref);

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

  test(
    'DataSyncService handles receipt_reconcile WS events: updates CachedRecords, invalidates 6+ HTTP prefixes, publishes typed event with parentId=accountId',
    () async {
      final bus = container.read(realtimeEventBusProvider);
      final cacheStore = container.read(offlineCacheStoreProvider);
      final repo = container.read(syncRepositoryProvider);
      final stubDevice = _StubDeviceIdService();
      final rt = RealtimeService(SecureStorageService(), stubDevice);
      final dataSync = DataSyncService(
        container.read(_testRefProvider),
        repo,
        rt,
        stubDevice,
      );

      const httpPaths = [
        '/receipt-reconcile/items',
        '/payment-documents/',
        '/accounts/',
        '/activity-monitor/',
        '/action-logs/',
        '/legal-cases/',
      ];
      for (final p in httpPaths) {
        await cacheStore.putHttp('GET:$p', p, '{"cached":true}', 200);
        expect(await cacheStore.getHttp('GET:$p'), isNotNull);
      }

      final events = <RealtimeDomainEvent>[];
      final sub = bus.all.listen(events.add);

      // 1) Событие: применена сверка по чеку #55 для ЛС #120
      final ok = await dataSync.processAction({
        'id': 9501,
        'entity_type': 'receipt_reconcile',
        'action_type': 'update',
        'entity_id': '55',
        'organization_id': 7,
        'entity_data': {
          'id': 55,
          'batch_id': 12,
          'account_id': 120,
          'target_doc_id': 501,
          'status': 'applied',
          'scenario': 'new_payment_or_advance',
          'rounding_mode': 'advance',
          'recognized_total_paid': 5297.82,
          'updated_at': '2026-12-04T13:00:00Z',
        },
      });
      await Future<void>.delayed(Duration.zero);

      expect(ok, isTrue);
      expect(await repo.getSyncCursor(SyncService.cursorKey), 9501);

      final cached = await cacheStore.getRecord(
        OfflineCollections.receiptReconcile,
        '55',
      );
      expect(cached, isNotNull);
      expect(cached!['status'], 'applied');
      expect(cached['account_id'], 120);

      for (final p in httpPaths) {
        expect(
          await cacheStore.getHttp('GET:$p'),
          isNull,
          reason:
              'HTTP cache prefix $p must be invalidated on receipt_reconcile event',
        );
      }

      expect(events.length, 1);
      expect(events.single.entityType, 'receipt_reconcile');
      expect(events.single.entityIdInt, 55);
      expect(events.single.parentType, 'account');
      expect(events.single.parentId, 120);

      // 2) Событие: delete удаляет запись из CachedRecords('receipt_reconcile')
      await dataSync.processAction({
        'id': 9502,
        'entity_type': 'receipt_reconcile',
        'action_type': 'delete',
        'entity_id': '55',
        'parent_type': 'account',
        'parent_id': 120,
        'organization_id': 7,
      });
      await Future<void>.delayed(Duration.zero);

      expect(
        await cacheStore.getRecord(OfflineCollections.receiptReconcile, '55'),
        isNull,
      );
      expect(events.length, 2);
      expect(events.last.action, RealtimeAction.delete);

      await sub.cancel();
      dataSync.dispose();
      rt.dispose();
    },
  );
}
