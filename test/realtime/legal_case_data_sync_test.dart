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
  Future<String> getDeviceId() async => 'legal-sync-test-device';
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
    'DataSyncService handles legal_case WS events: updates CachedRecords, merges into account, invalidates 7 HTTP prefixes, publishes typed event',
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

      // Прогреваем кэш аккаунта и все 7 связанных HTTP-эндпоинтов
      await cacheStore.putRecords(OfflineCollections.account, [
        const OfflineRecord('42', {
          'id': 42,
          'account_number': '100042',
          'fio': 'Магомедов Запир Гамидович',
          'has_court_decision': false,
        }),
      ]);

      const httpPaths = [
        '/legal-cases/',
        '/activity-monitor/',
        '/accounts/',
        '/payment-documents/',
        '/residents/',
        '/debt-notices/',
        '/action-logs/',
      ];
      for (final p in httpPaths) {
        await cacheStore.putHttp('GET:$p', p, '{"cached":true}', 200);
        expect(await cacheStore.getHttp('GET:$p'), isNotNull);
      }

      final events = <RealtimeDomainEvent>[];
      final sub = bus.all.listen(events.add);

      // 1) Событие: выставлено активное судебное решение
      await dataSync.processAction({
        'id': 9101,
        'entity_type': 'legal_case',
        'action_type': 'update',
        'entity_id': '7',
        'parent_type': 'account',
        'parent_id': 42,
        'organization_id': 1,
        'entity_data': {
          'id': 7,
          'account_id': 42,
          'cycle_number': 1,
          'stage': 'court_decision',
          'has_court_decision': true,
          'recovery_status': 'unrecovered',
          'is_active_court_decision': true,
          'is_recovered': false,
          'updated_at': '2026-12-04T11:00:00Z',
        },
      });
      await Future<void>.delayed(Duration.zero);

      expect(await repo.getSyncCursor(SyncService.cursorKey), 9101);

      final cachedLegal = await cacheStore.getRecord(
        OfflineCollections.legalCase,
        '42',
      );
      expect(cachedLegal, isNotNull);
      expect(cachedLegal!['stage'], 'court_decision');
      expect(cachedLegal['is_active_court_decision'], isTrue);

      final cachedAcc = await cacheStore.getRecord(
        OfflineCollections.account,
        '42',
      );
      expect(cachedAcc, isNotNull);
      expect(cachedAcc!['has_court_decision'], isTrue);
      expect(
        (cachedAcc['legal_case'] as Map<String, dynamic>)['stage'],
        'court_decision',
      );

      for (final p in httpPaths) {
        expect(
          await cacheStore.getHttp('GET:$p'),
          isNull,
          reason: 'HTTP cache prefix $p must be invalidated on legal_case event',
        );
      }

      expect(events.length, 1);
      expect(events.single.entityType, 'legal_case');
      expect(events.single.parentType, 'account');
      expect(events.single.parentId, 42);

      // 2) Событие: авто-взыскание после полной оплаты долга -> has_court_decision снимается
      await dataSync.processAction({
        'id': 9102,
        'entity_type': 'legal_case',
        'action_type': 'update',
        'entity_id': '7',
        'parent_type': 'account',
        'parent_id': 42,
        'organization_id': 1,
        'entity_data': {
          'id': 7,
          'account_id': 42,
          'cycle_number': 1,
          'stage': 'court_decision',
          'has_court_decision': true,
          'recovery_status': 'recovered_auto',
          'is_active_court_decision': false,
          'is_recovered': true,
          'updated_at': '2026-12-04T11:05:00Z',
        },
      });
      await Future<void>.delayed(Duration.zero);

      final updatedAcc = await cacheStore.getRecord(
        OfflineCollections.account,
        '42',
      );
      expect(updatedAcc!['has_court_decision'], isFalse);
      expect(
        (updatedAcc['legal_case'] as Map<String, dynamic>)['recovery_status'],
        'recovered_auto',
      );
      expect(events.length, 2);

      await sub.cancel();
      dataSync.dispose();
      rt.dispose();
    },
  );
}
