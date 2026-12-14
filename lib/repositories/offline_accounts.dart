import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/location_models.dart';
import '../services/offline_cache_store.dart';
import 'sync_repository.dart';

final offlineAccountsProvider = Provider<OfflineAccounts>((ref) {
  return OfflineAccounts(
    ref.watch(syncRepositoryProvider),
    ref.watch(offlineCacheStoreProvider),
  );
});

/// Признак записи лицевого счёта с неотправленной правкой (в JSON кэша).
const offlinePendingField = '_offline_pending';

/// OFFLINE (фаза 3.5): лицевые счета без сети.
///
/// Счета живут в офлайн-кэше как JSON сервера (экраны работают с `Map`),
/// поэтому правка применяется к этому JSON — список и карточка сразу
/// показывают новое — и ставится в очередь для SyncWorker.
class OfflineAccounts {
  final SyncRepository _repo;
  final OfflineCacheStore _store;

  OfflineAccounts(this._repo, this._store);

  /// Создание. Возвращает временный (отрицательный) id.
  Future<int> create(AccountCreate account, {String? locationName}) => _repo.transaction(() async {
    final tempId = SyncRepository.newTempId();
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final payload = account.toJson();
    await _store.putRecords(OfflineCollections.account, [
      OfflineRecord(
        '$tempId',
        <String, dynamic>{
          ...payload,
          'id': tempId,
          'location_name': ?locationName,
          'created_at': nowIso,
          'updated_at': nowIso,
          offlinePendingField: true,
        },
        parentId: account.locationId,
      ),
    ]);
    await _repo.enqueueChange(
      entityType: 'account',
      entityId: tempId,
      actionType: 'create',
      payload: payload,
    );
    return tempId;
  });

  Future<void> update(int id, AccountUpdate update) => _repo.transaction(() async {
    final changes = update.toJson();
    // Версия с сервера, поверх которой правим (до наложения правки).
    final row = await _store.getRecord(OfflineCollections.account, '$id');
    final base = id > 0 ? (row?['updated_at'] ?? row?['created_at']) : null;
    await _store.mergeRecord(OfflineCollections.account, '$id', <String, dynamic>{
      ...changes,
      offlinePendingField: true,
    });
    // Счёт создан без сети и ещё не отправлен — правка вливается в создание.
    if (await _repo.mergeIntoPendingCreate('account', id, changes)) return;
    await _repo.enqueueChange(
      entityType: 'account',
      entityId: id,
      actionType: 'update',
      payload: changes,
      baseVersion: base?.toString(),
    );
  });

  Future<void> delete(int id) async {
    await _store.deleteRecord(OfflineCollections.account, '$id');
    // Неотправленные правки удалённого счёта больше не нужны, а созданный
    // без сети счёт на сервере и не появлялся.
    await _repo.dropPendingFor('account', id);
    if (id > 0) {
      await _repo.enqueueChange(
        entityType: 'account',
        entityId: id,
        actionType: 'delete',
        payload: const {},
      );
    }
  }
}
