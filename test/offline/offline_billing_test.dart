import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/services/offline_billing.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'fake_adapter.dart';

void main() {
  const actor = OutboxActorScope(userId: 3, organizationId: 10);
  late AppDatabase db;
  late OfflineCacheStore store;
  late OfflineOutboxRepository repo;
  late OfflineBilling billing;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    store = OfflineCacheStore(db);
    repo = OfflineOutboxRepository(db);
    billing = OfflineBilling(store);
    await store.putRecords(OfflineBilling.revisionKey, [
      const OfflineRecord('complete', {'revision': 'test-v1'}),
    ]);
  });
  tearDown(() => db.close());

  test(
    'Preview respects house overrides, effective dates and inactive houses',
    () async {
      await db
          .into(db.boilerHouses)
          .insert(const BoilerHousesCompanion(backendId: Value(12)));
      for (final id in [1, 2, 3]) {
        await db
            .into(db.savedLocations)
            .insert(
              SavedLocationsCompanion(
                backendId: Value(id),
                boilerHouseId: Value(id == 3 ? null : 12),
                isOffBalance: Value(id == 2),
              ),
            );
      }
      await store.putRecords(OfflineCollections.account, [
        for (final id in [1, 2, 3])
          OfflineRecord('$id', {
            'id': id,
            'location_id': id,
            'residents_count': 2,
            'area': 60,
          }),
      ]);
      await store.putRecords(OfflineCollections.tariff, [
        const OfflineRecord('1', {
          'id': 1,
          'service': 'heating',
          'unit': 'per_sqm',
          'rate': 10,
        }),
        const OfflineRecord('2', {
          'id': 2,
          'service': 'heating',
          'unit': 'per_sqm',
          'rate': 2.25,
          'location_id': 1,
        }),
        const OfflineRecord('3', {
          'id': 3,
          'service': 'hot_water',
          'unit': 'per_person',
          'rate': 4.5,
        }),
        const OfflineRecord('4', {
          'id': 4,
          'service': 'heating',
          'unit': 'fixed',
          'rate': 10,
          'location_id': 1,
          'effective_from': '2025-02-01',
        }),
      ]);
      final preview = await billing.preview(DateTime(2025, 1), null, {
        'heating',
        'hot_water',
      }, copyPrevious: false);
      expect(preview.accounts, 1);
      expect(preview.estimatedCents, 14400);
      await store.putRecords(OfflineCollections.paymentDocument, [
        const OfflineRecord('5', {
          'account_id': 1,
          'period_date': '2024-12-01',
          'charged_heating': 19.75,
        }),
      ]);
      final copy = await billing.preview(DateTime(2025, 1), null, {
        'heating',
      }, copyPrevious: true);
      expect(copy.estimatedCents, 1975);
    },
  );

  test(
    'A changed snapshot and unposted payments both prevent deferral',
    () async {
      Future<void> enqueue(String rev) => billing.enqueue(
        repo,
        actor,
        closing: true,
        title: 'Закрытие',
        snapshot: rev,
        body: const {'current_period': '2025-01-01'},
      );
      await expectLater(enqueue('other'), throwsStateError);
      await repo.enqueue(
        organizationId: 10,
        userId: 3,
        operationType: OutboxOperationType.cashierPayment,
        title: 'Платёж',
        endpoint: '/payment',
        payload: const {'amount': 30},
      );
      await expectLater(enqueue('test-v1'), throwsStateError);
      expect(await db.select(db.offlineOutbox).get(), hasLength(1));
    },
  );

  for (final code in [200, 409]) {
    test(
      'The same billing revision and key reach server, outcome $code',
      () async {
        final adapter = FakeAdapter();
        const body = {'period_date': '2025-01-01'};
        await billing.enqueue(
          repo,
          actor,
          closing: false,
          title: 'Начислить',
          snapshot: 'test-v1',
          body: body,
        );
        final entry = (await db.select(db.offlineOutbox).get()).single;
        adapter.on(
          'POST',
          '/api/v1/tariffs/mass-charge',
          (opts) => FakeReply(code, {'detail': 'Данные изменились'}),
        );
        final service = OutboxSyncService(
          repository: repo,
          dio: fakeDio(adapter),
          actorScope: () => actor,
          isServerUnreachable: () => false,
          allowMutation: (payload) => payload['permission'] == 'account.create',
        );
        addTearDown(service.dispose);
        await service.syncNow();
        final request = adapter.requests.single;
        expect(request.headers['Idempotency-Key'], entry.idempotencyKey);
        expect(request.headers['X-Offline-Billing-Revision'], 'test-v1');
        expect(request.data, body);
        final after = await repo.getById(entry.id);
        expect(
          after!.status,
          code == 200 ? OutboxStatus.synced : OutboxStatus.failedNeedsReview,
        );
        await service.syncNow();
        expect(adapter.calls, hasLength(1));
      },
    );
  }
}
