import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/models/organization_models.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/map_providers.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/offline_billing.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';

SavedLocationResponse _house(int id, {int? boiler, bool manual = false}) =>
    SavedLocationResponse(
      id: id,
      name: 'Дом $id',
      boilerHouseId: boiler,
      isOffBalance: manual,
      offBalanceManual: manual,
      offBalanceReason: manual ? 'Снесён' : null,
      offBalanceSince: manual ? '2025-01-01' : null,
      latitude: 42.98,
      longitude: 47.5,
      createdAt: '2025-01-01T00:00:00Z',
    );

void main() {
  late AppDatabase db;
  late ProviderContainer scope;
  late OfflineCacheStore store;
  late SyncRepository repo;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    scope = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        isOfflineProvider.overrideWithValue(true),
      ],
    );
    scope
        .read(currentOrganizationFunctionProvider.notifier)
        .set(OrganizationFunction.rso);
    store = scope.read(offlineCacheStoreProvider);
    repo = scope.read(syncRepositoryProvider);
    await db
        .into(db.boilerHouses)
        .insert(
          const BoilerHousesCompanion(
            backendId: Value(7),
            name: Value('Котельная'),
          ),
        );
    await repo.upsertSavedLocations([
      _house(1), // Старый кэш, до переноса в снятые.
      _house(2, boiler: 7),
      _house(3, boiler: 7, manual: true),
      _house(4, manual: true),
    ]);
  });
  tearDown(() async {
    scope.dispose();
    await db.close();
  });

  Future<void> expectMap(Set<int> ids) async {
    final ready = Completer<void>();
    final sub = scope.listen(mapDataProvider, (_, state) {
      if (!ready.isCompleted &&
          !state.isLoading &&
          state.locations.length == ids.length &&
          state.locations.every((l) => ids.contains(l.id))) {
        ready.complete();
      }
    }, fireImmediately: true);
    try {
      await ready.future.timeout(const Duration(seconds: 5));
      expect(
        scope.read(filteredMapDataProvider).locations.map((l) => l.id),
        unorderedEquals(ids),
      );
    } finally {
      sub.close();
    }
  }

  Future<dynamic> local(String path, [Map<String, String> query = const {}]) =>
      OfflineResolver.resolve(store, path, query);

  Future<void> warmBilling() async {
    await store.putRecords(OfflineCollections.account, [
      for (final id in [1, 2, 3])
        OfflineRecord('$id', {
          'id': id, 'location_id': id, 'fio': 'Житель $id',
          'is_off_balance': id == 2, // Снимки ЛС и ПД старше снимка домов.
        }, parentId: id),
    ]);
    await store.putRecords(OfflineCollections.paymentDocument, [
      for (final id in [1, 2, 3])
        OfflineRecord('${100 + id}', {
          'id': 100 + id,
          'account_id': id,
          'period_date': '2026-01-01',
          'is_off_balance': id == 2,
          'total_debt_end': id * 10,
        }, parentId: id),
    ]);
    await store.markWarmed('payment_documents_full');
  }

  test('Расчёт без справочника домов учитывает статус из снимка ЛС', () async {
    await store.putRecords(OfflineCollections.account, [
      for (final id in [50, 51, 52, 53])
        OfflineRecord('$id', {
          'id': id,
          'location_id': id,
          if (id != 53) 'is_off_balance': id == 51,
          'boiler_house_id': id == 52 ? null : 7,
        }, parentId: id),
    ]);
    final billing = OfflineBilling(store);
    final preview = await billing.preview(DateTime(2026, 1), null, {
      'heating',
    }, copyPrevious: false);
    expect(preview.accounts, 1);
    final single = await billing.preview(DateTime(2026, 1), 51, {
      'heating',
    }, copyPrevious: false);
    expect(single.accounts, 0);
  });

  test('Снятый дом скрыт и при неполной загрузке справочника ПД', () async {
    await store.putRecords(OfflineCollections.paymentDocument, [
      const OfflineRecord('101', {
        'id': 101,
        'location_id': 1,
        'period_date': '2026-01-01',
      }),
    ]);
    expect(await local('/payment-documents/locations'), isEmpty);
    expect(await local('/payment-documents/periods'), isEmpty);
    expect(
      (await local('/payment-documents/locations', {
        'off_balance': 'only',
      })).single['id'],
      1,
    );
  });

  test(
    'Только у РСО непривязанные дома автоматически снимаются с баланса',
    () async {
      expect(_house(8, boiler: 0).isOffBalanceFor(isRsoOnly: true), isTrue);
      expect(_house(8, boiler: 0).isOffBalanceFor(isRsoOnly: false), isFalse);
      await expectMap({2});
      scope.read(mapSearchQueryProvider.notifier).update('Дом 1');
      expect(scope.read(filteredMapDataProvider).locations, isEmpty);
      scope.read(mapSearchQueryProvider.notifier).update('');
      scope
          .read(currentOrganizationFunctionProvider.notifier)
          .set(OrganizationFunction.both);
      await expectMap({1, 2});
      scope
          .read(currentOrganizationFunctionProvider.notifier)
          .set(OrganizationFunction.uk);
      await expectMap({1, 2});
      store = scope.read(offlineCacheStoreProvider);
      expect(await local('/locations/count'), 2);
      scope
          .read(currentOrganizationFunctionProvider.notifier)
          .set(OrganizationFunction.rso);
      await expectMap({2});
      repo = scope.read(syncRepositoryProvider);
      await repo.upsertSavedLocations([_house(1, boiler: 7)]);
      await expectMap({1, 2});
      await repo.upsertSavedLocations([_house(2)]);
      await expectMap({1});
    },
  );

  test(
    'Смена режима снимает только устаревшую метку auto_no_boiler, включая ЛС и ПД',
    () async {
      await warmBilling();
      await repo.upsertSavedLocations([
        SavedLocationResponse.fromJson({
          ..._house(1).toJson(),
          'is_off_balance': true,
          'off_balance_reason': noBoilerBalanceReason,
          'off_balance_since': '2026-01-01',
        }),
        SavedLocationResponse.fromJson({
          ..._house(2).toJson(),
          'off_balance_manual': true,
        }),
        SavedLocationResponse.fromJson({
          ..._house(3).toJson(),
          'is_off_balance': true,
          'off_balance_reason': 'auto_zero_charges',
        }),
      ]);
      for (final mode in [
        OrganizationFunction.rso,
        OrganizationFunction.both,
        OrganizationFunction.uk,
        OrganizationFunction.rso,
      ]) {
        scope.read(currentOrganizationFunctionProvider.notifier).set(mode);
        store = scope.read(offlineCacheStoreProvider);
        final ids = mode.isRsoOnly ? {2} : {1, 2};
        await expectMap(ids);
        final house = await local('/locations/1');
        expect(house['is_off_balance'], mode.isRsoOnly);
        expect(
          house['off_balance_reason'],
          mode.isRsoOnly ? noBoilerBalanceReason : null,
        );
        expect(
          house['off_balance_since'],
          mode.isRsoOnly ? '2026-01-01' : null,
        );
        expect((await local('/locations/2'))['off_balance_manual'], isTrue);
        expect(
          (await local('/locations/3'))['off_balance_reason'],
          'auto_zero_charges',
        );
        expect((await local('/locations/4'))['off_balance_reason'], 'Снесён');
        expect(await local('/accounts/count'), ids.length);
        expect((await local('/payment-documents'))['total'], ids.length);
        expect(
          (await local('/archives/summary'))['total_documents'],
          ids.length,
        );
      }
    },
  );

  test(
    'Снятые доступны до пагинации, ручная причина и дата сохраняются',
    () async {
      expect((await local('/locations', {'limit': '1'})).single['id'], 2);
      expect(await local('/locations/count', {'off_balance': 'only'}), 3);
      expect(await local('/locations/count', {'off_balance': 'all'}), 4);
      expect(await local('/locations', {'unassigned_only': 'true'}), isEmpty);
      final rows =
          await local('/locations', {
                'off_balance': 'only',
                'unassigned_only': 'true',
              })
              as List;
      expect(rows.first['off_balance_reason'], noBoilerBalanceReason);
      expect(rows.first['off_balance_manual'], isFalse);
      expect(rows.last['off_balance_reason'], 'Снесён');
      expect(rows.last['off_balance_since'], '2025-01-01');
      expect(rows.last['off_balance_manual'], isTrue);
      expect((await local('/locations/1'))['is_off_balance'], isTrue);
      expect((await repo.watchAllLocations().first), hasLength(4));
    },
  );

  test(
    'ЛС, ПД, архив и отчёты читают текущий статус дома, точечный долг остаётся доступен',
    () async {
      await warmBilling();
      const only = {'off_balance': 'only'};
      expect((await local('/accounts')).single['id'], 2);
      expect((await local('/accounts', {'search': 'Житель 1'})), isEmpty);
      expect(
        (await local('/accounts', {
          ...only,
          'search': 'Житель 1',
        })).single['id'],
        1,
      );
      expect(await local('/accounts/count', only), 2);
      expect((await local('/accounts', {'location_id': '1'})).single['id'], 1);
      expect(
        (await local('/payment-documents'))['items'].single['account_id'],
        2,
      );
      expect((await local('/payment-documents', only))['total'], 2);
      expect(
        (await local('/payment-documents', {
          'account_id': '1',
        }))['items'].single['total_debt_end'],
        10,
      );
      expect((await local('/payment-documents/locations')).single['id'], 2);
      expect((await local('/archives/summary'))['total_documents'], 1);
      expect((await local('/archives/summary', only))['total_documents'], 2);
      final summary = await local('/locations/off-balance/summary');
      expect(summary['houses_count'], 3);
      expect(summary['accounts_count'], 2);
      expect(summary['docs_count'], 2);
      expect(summary['gross_debt'], 40);
      expect(
        (await local('/payment-documents/reports/turnover'))['total_matched'],
        1,
      );
      await repo.upsertSavedLocations([_house(1, boiler: 7)]);
      expect(await local('/accounts/count'), 2);
      expect((await local('/payment-documents'))['total'], 2);
      expect(
        (await local('/locations/off-balance/summary'))['houses_count'],
        2,
      );
      expect(
        (await local('/payment-documents/reports/turnover'))['total_matched'],
        2,
      );
    },
  );
}
