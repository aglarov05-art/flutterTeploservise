import 'dart:convert';
import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../database/database.dart';
import '../utils/app_logger.dart';

final offlineCacheStoreProvider = Provider<OfflineCacheStore>((ref) {
  return OfflineCacheStore(ref.watch(databaseProvider));
});

/// Коллекции предзагруженных записей ([CachedRecords.collection]).
class OfflineCollections {
  static const account = 'account';
  static const paymentDocument = 'payment_document';
  static const managementCompany = 'management_company';
  static const user = 'user';
  static const orgRequisites = 'org_requisites';
  static const tariff = 'tariff';
  static const extraService = 'extra_service';
  static const cashierShift = 'cashier_shift';
  static const benefit = 'benefit';
  static const subsidy = 'subsidy';
  static const debtNotice = 'debt_notice';
  static const paymentPromise = 'payment_promise';
  static const meterReading = 'meter_reading';
  static const meter = 'meter';
  static const meterValue = 'meter_value';
  static const resident = 'resident';
  static const residentAnnouncement = 'resident_announcement';
  static const gisExecutor = 'gis_executor';
  static const houseDocument = 'house_document';
  static const legalCase = 'legal_case';
  static const receiptReconcile = 'receipt_reconcile';
}

/// Запись для [OfflineCacheStore.putRecords].
class OfflineRecord {
  final String id;
  final int? parentId;
  final Map<String, dynamic> json;

  const OfflineRecord(this.id, this.json, {this.parentId});
}

/// Хранилище данных для работы без сети.
///
/// Два слоя:
/// - **HTTP-кэш** — ответ каждого успешного GET по ключу запроса.
///   Покрывает любой экран, который хоть раз открывался онлайн.
/// - **Записи** — предзагруженные целиком коллекции (лицевые счета,
///   платёжные документы, УК, пользователи). Из них собираются ответы на
///   запросы, которых в HTTP-кэше нет: например, список счетов дома,
///   который пользователь ни разу не открывал. См. [OfflineResolver].
class OfflineCacheStore {
  final AppDatabase _db;

  OfflineCacheStore(this._db);

  /// Предел числа ответов в HTTP-кэше: при превышении удаляются самые
  /// старые. Ключи с параметрами поиска размножаются быстро.
  static const maxHttpEntries = 3000;

  /// Ответы старше этого удаляются при очистке — на них уже не стоит
  /// полагаться даже без сети.
  static const httpEntryTtl = Duration(days: 30);

  // ---------------------------------------------------------------------
  // HTTP-кэш
  // ---------------------------------------------------------------------

  /// [body] — уже сериализованный JSON ответа.
  Future<void> putHttp(String key, String path, String body, int statusCode) async {
    try {
      await _db.into(_db.httpCacheEntries).insertOnConflictUpdate(
            HttpCacheEntriesCompanion.insert(
              cacheKey: key,
              path: path,
              body: body,
              statusCode: Value(statusCode),
              savedAt: DateTime.now(),
            ),
          );
    } catch (e) {
      logDebug('⚠️ [OfflineCache] HTTP save failed for $path: $e');
    }
  }

  Future<HttpCacheEntryDb?> getHttp(String key) async {
    try {
      return await (_db.select(_db.httpCacheEntries)
            ..where((t) => t.cacheKey.equals(key)))
          .getSingleOrNull();
    } catch (e) {
      logDebug('⚠️ [OfflineCache] HTTP read failed: $e');
      return null;
    }
  }

  /// Удаляет HTTP-кэш по префиксу пути (например `/tariffs`, `/payment-documents`).
  /// Вызывается при получении WS-события, чтобы кэш GET-ответов не отдавал устаревшие данные.
  Future<void> invalidateHttpByPathPrefix(String pathPrefix) async {
    try {
      await (_db.delete(_db.httpCacheEntries)
            ..where((t) => t.path.like('$pathPrefix%')))
          .go();
    } catch (e) {
      logDebug('⚠️ [OfflineCache] HTTP invalidate failed for $pathPrefix: $e');
    }
  }

  /// Реактивный поток записей коллекции из Drift (`CachedRecords`).
  Stream<List<Map<String, dynamic>>> watchRecords(
    String collection, {
    int? parentId,
  }) {
    final q = _db.select(_db.cachedRecords)
      ..where((t) => t.collection.equals(collection));
    if (parentId != null) {
      q.where((t) => t.parentId.equals(parentId));
    }
    return q.watch().map((rows) => [
          for (final r in rows) ?_decode(r.body),
        ]);
  }

  /// Удаляет устаревшие ответы и держит кэш в пределах [maxHttpEntries].
  Future<void> pruneHttp() async {
    try {
      final cutoff = DateTime.now().subtract(httpEntryTtl);
      await (_db.delete(_db.httpCacheEntries)
            ..where((t) => t.savedAt.isSmallerThanValue(cutoff)))
          .go();
      await _db.customStatement(
        'DELETE FROM ${_db.httpCacheEntries.actualTableName} '
        'WHERE cache_key NOT IN ('
        'SELECT cache_key FROM ${_db.httpCacheEntries.actualTableName} '
        'ORDER BY saved_at DESC LIMIT $maxHttpEntries)',
      );
    } catch (e) {
      logDebug('⚠️ [OfflineCache] prune failed: $e');
    }
  }

  // ---------------------------------------------------------------------
  // Предзагруженные записи
  // ---------------------------------------------------------------------

  Future<void> putRecords(String collection, List<OfflineRecord> records) async {
    if (records.isEmpty) return;
    final now = DateTime.now();
    await _db.batch((batch) {
      for (final r in records) {
        batch.insert(
          _db.cachedRecords,
          CachedRecordsCompanion.insert(
            collection: collection,
            recordId: r.id,
            parentId: Value(r.parentId),
            body: jsonEncode(r.json),
            savedAt: now,
          ),
          mode: InsertMode.insertOrReplace,
        );
      }
    });
  }

  /// Полная замена коллекции (или её части с данным [parentId]) свежими
  /// данными с сервера — так уходят записи, удалённые на сервере.
  Future<void> replaceRecords(
    String collection,
    List<OfflineRecord> records, {
    int? parentId,
    DateTime? olderThan,
  }) async {
    await _db.transaction(() async {
      final del = _db.delete(_db.cachedRecords)
        ..where((t) => t.collection.equals(collection))
        // Записи, созданные без сети (временный отрицательный id), на
        // сервере ещё нет — серверная выборка их не содержит, но удалять
        // их нельзя.
        ..where((t) => t.recordId.like('-%').not());
      if (parentId != null) del.where((t) => t.parentId.equals(parentId));
      if (olderThan != null) del.where((t) => t.savedAt.isSmallerThanValue(olderThan));
      await del.go();
      await putRecords(collection, records);
    });
  }

  /// Правка записи без сети: поля из [changes] поверх сохранённого JSON.
  /// Возвращает обновлённую запись (null — записи в кэше нет).
  Future<Map<String, dynamic>?> mergeRecord(
    String collection,
    String id,
    Map<String, dynamic> changes,
  ) async {
    final row = await (_db.select(_db.cachedRecords)
          ..where((t) => t.collection.equals(collection) & t.recordId.equals(id)))
        .getSingleOrNull();
    if (row == null) return null;
    final json = _decode(row.body) ?? <String, dynamic>{};
    json.addAll(changes);
    await putRecords(collection, [OfflineRecord(id, json, parentId: row.parentId)]);
    return json;
  }

  Future<void> deleteRecord(String collection, String id) async {
    await (_db.delete(_db.cachedRecords)
          ..where((t) => t.collection.equals(collection) & t.recordId.equals(id)))
        .go();
  }

  Future<Map<String, dynamic>?> getRecord(String collection, String id) async {
    final row = await (_db.select(_db.cachedRecords)
          ..where((t) => t.collection.equals(collection) & t.recordId.equals(id)))
        .getSingleOrNull();
    return row == null ? null : _decode(row.body);
  }

  Future<List<Map<String, dynamic>>> getRecords(
    String collection, {
    int? parentId,
    Iterable<int>? parentIds,
  }) async {
    final q = _db.select(_db.cachedRecords)
      ..where((t) => t.collection.equals(collection));
    if (parentId != null) q.where((t) => t.parentId.equals(parentId));
    if (parentIds != null) q.where((t) => t.parentId.isIn(parentIds));
    final rows = await q.get();
    return [
      for (final r in rows) ?_decode(r.body),
    ];
  }

  /// Число записей с сервера (без созданных без сети) — для сверки с
  /// /sync/status.
  Future<int> countServerRecords(String collection) async {
    final count = _db.cachedRecords.recordId.count();
    final row = await (_db.selectOnly(_db.cachedRecords)
          ..addColumns([count])
          ..where(_db.cachedRecords.collection.equals(collection) &
              _db.cachedRecords.recordId.like('-%').not()))
        .getSingle();
    return row.read(count) ?? 0;
  }

  Future<bool> hasCollection(String collection) async {
    final row = await (_db.select(_db.cachedRecords)
          ..where((t) => t.collection.equals(collection))
          ..limit(1))
        .getSingleOrNull();
    return row != null;
  }

  /// Возвращает время сохранения записи в коллекции (для бейджа актуальности).
  Future<DateTime?> collectionSavedAt(String collection, {String? recordId}) async {
    final q = _db.select(_db.cachedRecords)
      ..where((t) => t.collection.equals(collection));
    if (recordId != null) {
      q.where((t) => t.recordId.equals(recordId));
    }
    q
      ..orderBy([(t) => OrderingTerm.desc(t.savedAt)])
      ..limit(1);
    final row = await q.getSingleOrNull();
    return row?.savedAt;
  }

  /// Возвращает кэшированные реквизиты организации по умолчанию (для офлайн-чеков и QR).
  Future<Map<String, dynamic>?> getDefaultOrgRequisites() async {
    final direct = await getRecord(OfflineCollections.orgRequisites, 'default');
    if (direct != null && (direct['org_name']?.toString().isNotEmpty ?? false)) {
      return direct;
    }
    final all = await getRecords(OfflineCollections.orgRequisites);
    if (all.isEmpty) return null;
    for (final r in all) {
      if (r['is_default'] == 1 || r['is_default'] == true) return r;
    }
    return all.first;
  }

  /// Дома из Drift в JSON-формате API (для экранов, которые вызывают `GET /locations/`
  /// напрямую, и для построения списка домов в «Платёжных документах» офлайн).
  Future<List<Map<String, dynamic>>> getSavedLocationsAsApiJson({
    String? query,
    bool assignedOnly = false,
    bool unassignedOnly = false,
  }) async {
    final rows = await _db.select(_db.savedLocations).get();
    final q = (query ?? '').trim().toLowerCase();
    final result = <Map<String, dynamic>>[];
    for (final loc in rows) {
      final id = loc.backendId;
      if (id == null || id == 0 || loc.isStub) continue;
      if (assignedOnly && loc.boilerHouseId == null) continue;
      if (unassignedOnly && loc.boilerHouseId != null) continue;
      final name = loc.name ?? '';
      if (q.isNotEmpty && !name.toLowerCase().contains(q)) continue;
      final fallbackTs = (loc.updatedAt ?? DateTime.now().toUtc()).toIso8601String();
      result.add(<String, dynamic>{
        'id': id,
        'location_u_u_i_d': loc.locationUUID,
        'location_uuid': loc.locationUUID,
        'name': name,
        'latitude': loc.latitude ?? 0.0,
        'longitude': loc.longitude ?? 0.0,
        'floors': loc.floors,
        'rooms': loc.rooms,
        'total_area': loc.totalArea,
        'residents_count': loc.residentsCount,
        'year_built': loc.yearBuilt,
        'boiler_house_id': loc.boilerHouseId,
        'management_company_id': loc.managementCompany,
        'management_company_name': loc.managementCompanyName,
        'accounts_count': loc.accounts,
        'provides_heating': loc.providesHeating,
        'provides_hot_water': loc.providesHotWater,
        'tariff': loc.tariff,
        'fias_house_guid': loc.fiasHouseGuid,
        'fias_a_o_guid': loc.fiasAOGuid,
        'fias_ao_guid': loc.fiasAOGuid,
        'created_at': fallbackTs,
        'updated_at': loc.updatedAt?.toIso8601String(),
      });
    }
    result.sort((a, b) =>
        '${a['name'] ?? ''}'.toLowerCase().compareTo('${b['name'] ?? ''}'.toLowerCase()));
    return result;
  }

  /// Котельные из Drift в JSON-формате API (для прямых `GET /boiler-houses/` офлайн).
  Future<List<Map<String, dynamic>>> getBoilerHousesAsApiJson() async {
    final rows = await _db.select(_db.boilerHouses).get();
    final result = <Map<String, dynamic>>[];
    for (final bh in rows) {
      if (bh.backendId == 0) continue;
      final fallbackTs = (bh.updatedAt ?? DateTime.now().toUtc()).toIso8601String();
      result.add(<String, dynamic>{
        'id': bh.backendId,
        'boiler_house_u_u_i_d': bh.boilerHouseUUID,
        'boiler_house_uuid': bh.boilerHouseUUID,
        'address': bh.name ?? '',
        'latitude': bh.latitude ?? 0.0,
        'longitude': bh.longitude ?? 0.0,
        'site_number': bh.siteNumber,
        'site_manager': bh.siteManager,
        'site_manager_id': bh.siteManagerId,
        'total_boilers_count': bh.totalBoilersCount,
        'created_at': fallbackTs,
        'updated_at': bh.updatedAt?.toIso8601String(),
      });
    }
    result.sort((a, b) =>
        '${a['address'] ?? ''}'.toLowerCase().compareTo('${b['address'] ?? ''}'.toLowerCase()));
    return result;
  }

  // ---------------------------------------------------------------------
  // Свежесть предзагрузки (SyncMetadata, ключ `offline:<имя>`)
  // ---------------------------------------------------------------------

  Future<void> markWarmed(String name) async {
    await _db.into(_db.syncMetadata).insertOnConflictUpdate(
          SyncMetadataCompanion.insert(
            syncKey: 'offline:$name',
            lastQueriedAt: Value(DateTime.now()),
          ),
        );
  }

  Future<DateTime?> warmedAt(String name) async {
    final row = await (_db.select(_db.syncMetadata)
          ..where((t) => t.syncKey.equals('offline:$name')))
        .getSingleOrNull();
    return row?.lastQueriedAt;
  }

  Stream<DateTime?> watchWarmedAt(String name) {
    return (_db.select(_db.syncMetadata)
          ..where((t) => t.syncKey.equals('offline:$name')))
        .watchSingleOrNull()
        .map((row) => row?.lastQueriedAt);
  }

  /// Кэш собран с правами конкретного пользователя. Если на устройстве
  /// вошёл другой (в той же организации — тот же файл БД), чужие данные
  /// удаляются до того, как он сможет увидеть их без сети.
  Future<void> ensureOwner(int userId) async {
    try {
      final row = await (_db.select(_db.syncMetadata)
            ..where((t) => t.syncKey.equals(_ownerKey)))
          .getSingleOrNull();
      if (row?.lastActionId == userId) return;
      if (row != null) {
        logDebug('🔐 [OfflineCache] Owner changed ${row.lastActionId} → $userId, clearing');
        await clearAll();
      }
      await _db.into(_db.syncMetadata).insertOnConflictUpdate(
            SyncMetadataCompanion.insert(
              syncKey: _ownerKey,
              lastActionId: Value(userId),
              lastQueriedAt: Value(DateTime.now()),
            ),
          );
    } catch (e) {
      logDebug('⚠️ [OfflineCache] owner check failed: $e');
    }
  }

  static const _ownerKey = 'offline_owner';

  /// Удаляет всё офлайн-содержимое — при выходе и перед входом другого
  /// пользователя: кэш собран с ЕГО правами, следующему он не положен.
  Future<void> clearAll() async {
    try {
      await _db.delete(_db.httpCacheEntries).go();
      await _db.delete(_db.cachedRecords).go();
      await (_db.delete(_db.syncMetadata)..where((t) => t.syncKey.like('offline:%'))).go();
    } catch (e) {
      logDebug('⚠️ [OfflineCache] clear failed: $e');
    }
  }

  static Map<String, dynamic>? _decode(String body) {
    try {
      final v = jsonDecode(body);
      return v is Map<String, dynamic> ? v : null;
    } catch (_) {
      return null;
    }
  }
}
