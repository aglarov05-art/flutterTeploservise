import 'dart:async';
import 'package:latlong2/latlong.dart';
import '../utils/heating_network_geometry.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/location_models.dart';
import '../models/location_directory.dart';
import '../models/incident_models.dart';
import '../repositories/sync_repository.dart';
import '../providers/connectivity_provider.dart';
import '../providers/offline_edit_permission.dart';
import 'background_process_gate.dart';
import 'base_api_service.dart';
import 'offline_cache_service.dart';
import 'realtime_event_bus.dart';
import 'permission_service.dart';
import 'user_cache_service.dart';
import 'offline_cache_interceptor.dart';
import 'snapshot_pagination.dart';
import 'offline_media_cache.dart';
import 'tenant_service.dart';
import '../utils/api_json.dart';
import '../utils/offline_write.dart';

final locationServiceProvider = Provider<LocationService>((ref) {
  final dio = ref.watch(dioProvider);
  final syncRepository = ref.watch(syncRepositoryProvider);
  bool online() => ref.mounted &&
      ref.read(backgroundProcessGateProvider).isBackgroundWorkAllowed &&
      !ref.read(isOfflineProvider);
  final service = LocationService(
    dio,
    syncRepository,
    hasRso: ref.watch(currentOrganizationFunctionProvider).hasRso,
    online: online,
    // Loading a map must not trigger a new /users/me request. Before the
    // profile listener starts, use the same local profile as offline login.
    locationCache: () async {
      if (!online()) return null;
      final allowed = ref.exists(canReadOfflineProvider)
          ? ref.read(canReadOfflineProvider)
          : UserCacheService.canUseOfflineRead(UserCacheService.current);
      if (!allowed) return null;
      await ref.read(permissionStateProvider.notifier).restoreCached();
      if (!online()) return null;
      return ref.read(offlineCacheServiceProvider);
    },
  );
  final events = ref.watch(realtimeEventBusProvider).onEntity('saved_location').listen((event) {
    // Bulk reloads already installed the directory together with the map.
    if (event.entityType != 'saved_location') return;
    if (!event.isBulkReload || (event.changes?['point_reload'] == true &&
        (event.affectedIds?.length ?? 0) <= 12)) {
      service._scheduleCounts();
    }
  });
  ref.onDispose(() {
    events.cancel();
    service._cancelCounts();
  });
  return service;
});

typedef _HouseVersion = ({int count, int ids, String revision});
typedef _MapSnapshot = ({
  LocationDirectory? directory,
  List<SavedLocationResponse>? rows,
  _HouseVersion? version,
  OfflineCacheService? cache,
});

class LocationService {
  final Dio _dio;
  final SyncRepository _syncRepository;
  final bool _hasRso;
  final SnapshotLoader<List<SavedLocationResponse>> _allLocationsFlight;
  final SnapshotLoader<_MapSnapshot> _mapFlight;
  final Future<OfflineCacheService?> Function()? _locationCache;
  final bool Function()? _online;
  Timer? _countTimer;
  int _countGeneration = 0;

  LocationService(
    this._dio,
    this._syncRepository, {
    bool? hasRso,
    Future<OfflineCacheService?> Function()? locationCache,
    bool Function()? online,
    Duration singleFlightTtl = const Duration(seconds: 3),
    DateTime Function()? clock,
  }) : _hasRso = hasRso ?? TenantService.currentOrganizationFunction.hasRso,
       _locationCache = locationCache,
       _online = online,
       _mapFlight = SnapshotLoader(
          _syncRepository,
          'saved_location',
          ttl: singleFlightTtl,
          clock: clock,
        ),
       _allLocationsFlight = SnapshotLoader<List<SavedLocationResponse>>(
          _syncRepository,
          'saved_location',
          ttl: singleFlightTtl,
          clock: clock,
        );

  void invalidateAllLocationsCache() {
    _mapFlight.invalidate();
    _allLocationsFlight.invalidate();
  }

  void _cancelCounts() {
    _countGeneration++;
    _countTimer?.cancel();
  }

  /// A point event changes one row, but not the per-boiler totals.
  /// Coalesce WS bursts and the local edit echoed by the server.
  void _scheduleCounts() {
    if (_online?.call() != true) return;
    _cancelCounts();
    final generation = _countGeneration;
    bool current() => generation == _countGeneration && _online?.call() == true;
    _countTimer = Timer(const Duration(milliseconds: 350), () async {
      try {
        if (!current() || await _syncRepository.watchMapDirectory().first == null || !current()) return;
        final version = _syncRepository.snapshotVersion('saved_location');
        final directory = (await _directoryState(requireServer: true)).directory;
        if (!current()) return;
        if (directory == null) {
          // A now-small organisation must also have its ungeocoded houses.
          await refreshMapLocations(forceRefresh: true);
          return;
        }
        await _syncRepository.applySnapshotIfCurrent('saved_location', version, () async {
          if (current()) await _syncRepository.saveMapDirectory(directory);
        });
      } catch (error) {
        if (current()) debugPrint('[LocationService] Directory counts deferred: $error');
      }
    });
  }

  // MARK: - Saved Location Methods

  Future<int> countSavedLocations({
    bool useCache = true,
    HouseBuildingKind? houseKind,
    String? query,
  }) async {
    final session = TenantService.sessionGeneration;
    final response = await _dio.get('/locations/count', queryParameters: {
      'use_cache': useCache,
      if (query != null && query.trim().isNotEmpty) 'q': query.trim(),
      'gis_house_kind': ?houseKind?.filterCode,
    });
    if (session != TenantService.sessionGeneration) {
      throw StateError('Session changed during house count');
    }
    return parseApiCount(response.data);
  }

  /// Scope this to the picker, not to the current address or page. The
  /// available choices must not disappear as the operator types a query.
  Future<Map<HouseBuildingKind, int>> houseKindCounts({
    int? boilerHouseId,
    bool assignedOnly = false,
    bool unassignedOnly = false,
  }) async {
    final session = TenantService.sessionGeneration;
    try {
      final response = await _dio.get('/locations/count', queryParameters: {
        'with_house_kind_counts': true,
        'boiler_house_id': ?boilerHouseId,
        if (unassignedOnly) 'unassigned_only': true else if (assignedOnly) 'assigned_only': true,
        'off_balance': unassignedOnly && _hasRso ? 'all' : 'exclude',
      }, options: Options(
        // Offline reads must reflect current Drift rows, including local edits.
        extra: const {deferSnapshotSaveKey: true},
        headers: const {'Cache-Control': 'no-store, no-cache'},
      ));
      if (session != TenantService.sessionGeneration) {
        throw StateError('Session changed during house type lookup');
      }
      final data = response.data;
      final counts = data is Map ? data['house_kind_counts'] : null;
      if (counts is! Map) return const {};
      return {
        for (final kind in HouseBuildingKind.values)
          if (counts[kind.filterCode] case int n when n > 0) kind: n,
      };
    } on DioException catch (error) {
      // Older versions do not support counts by house type.
      if (const {404, 422}.contains(error.response?.statusCode)) return const {};
      rethrow;
    }
  }

  Future<LocationDirectory?> directoryCounts({String? query, HouseBuildingKind? houseKind}) async =>
      (await _directoryState(query: query, houseKind: houseKind)).directory;

  Future<({LocationDirectory? directory, _HouseVersion? version})> _directoryState({
    String? query,
    HouseBuildingKind? houseKind,
    bool requireServer = false,
    bool withVersion = false,
    bool totals = true,
  }) async {
    final session = TenantService.sessionGeneration;
    const none = (directory: null, version: null);
    try {
      final response = await _dio.get('/locations/count', queryParameters: {
        'off_balance': 'all',
        if (totals) 'with_boiler_counts': true,
        if (withVersion) ...{'with_revision': true, 'with_delta': true},
        if (query != null && query.isNotEmpty) 'q': query,
        'gis_house_kind': ?houseKind?.filterCode,
      }, options: requireServer ? Options(
        extra: const {offlineNoStoreExtraKey: true},
        headers: const {'Cache-Control': 'no-store, no-cache'},
      ) : null);
      if (session != TenantService.sessionGeneration) {
        throw StateError('Session changed during location count');
      }
      if (requireServer && response.extra[offlineCacheExtraKey] == true) {
        throw StateError('Offline counts are not an authoritative snapshot');
      }
      final data = response.data;
      if (data is! Map) return none;
      // The threshold applies to the whole directory, never to the number
      // of matches. A search can return a single house or no houses at all.
      if (totals && data['supports_map_only'] == true &&
          (query != null || houseKind != null || parseApiCount(data) > LocationDirectory.pageThreshold)) {
        return (directory: LocationDirectory.fromApi(data), version: null);
      }
      if (withVersion && data['supports_delta'] == true) {
        final count = parseApiCount(data);
        final revision = data['revision'];
        final ids = data['ids'];
        if (count > LocationDirectory.pageThreshold || revision is! String || revision.isEmpty ||
            ids is! int || ids < 0) {
          throw const SnapshotSuperseded('saved_location');
        }
        return (directory: null, version: (count: count, ids: ids, revision: revision));
      }
      return none;
    } on DioException catch (error) {
      final status = error.response?.statusCode;
      if (status == 409 && withVersion) throw const SnapshotSuperseded('saved_location');
      if (status == 422 && withVersion && totals) return _directoryState(requireServer: requireServer);
      if (status == 404 || status == 422) return none;
      rethrow;
    }
  }

  Future<bool> _applyDelta(OfflineCacheService? cache) async {
    try {
      return await cache?.tryRefreshLocationDelta() == true;
    } on DioException catch (error) {
      // A server rollback can leave a newer checkpoint on the device.
      // These routes may be absent on the old server. Permission errors
      // and temporary failures must still reach the sync coordinator.
      if (const {404, 410, 422}.contains(error.response?.statusCode)) return false;
      rethrow;
    }
  }

  /// Startup, reconnect and bulk WS recovery share one version-guarded
  /// request. An installed delta includes both map rows and boiler totals.
  Future<void> refreshMapLocations({bool forceRefresh = false}) async {
    _cancelCounts();
    await _mapFlight.run(
      forceRefresh: forceRefresh,
      fetch: (checkCurrent) async {
        final cache = await _locationCache?.call();
        checkCurrent();
        if (await _applyDelta(cache)) {
          return (directory: null, rows: null, version: null, cache: null);
        }
        checkCurrent();
        final (directory: directory, version: version) =
            await _directoryState(requireServer: true, withVersion: cache != null);
        checkCurrent();
        final rows = await readServerSnapshot(
          _dio,
          '/locations/',
          checkCurrent: checkCurrent,
          decode: SavedLocationResponse.fromJson,
          query: {
            'off_balance': 'all', 'compact': true,
            if (directory != null) 'map_only': true,
            if (directory == null && forceRefresh) 'force_refresh': true,
          },
        );
        // The small map is a complete directory. Check both ends of the
        // download before persisting a cursor, including for an empty list.
        if (version != null) {
          checkCurrent();
          if (rows.length != version.count || rows.fold<int>(0, (n, h) => n + h.id) != version.ids ||
              (await _directoryState(requireServer: true, withVersion: true, totals: false)).version != version) {
            throw const SnapshotSuperseded('saved_location');
          }
        }
        return (directory: directory, rows: rows, version: version, cache: cache);
      },
      install: (snapshot) async {
        final rows = snapshot.rows;
        if (rows == null) return;
        await _syncRepository.saveMapDirectory(snapshot.directory);
        await _syncRepository.upsertSavedLocations(rows);
        await _syncRepository.reconcileSavedLocations(
          rows.map((row) => row.id).toList(),
          mapOnly: snapshot.directory != null,
        );
        if (snapshot.version case final version?) {
          await snapshot.cache!.recordSmallLocationSnapshot(
            revision: version.revision, count: version.count, ids: version.ids,
          );
        }
      },
    );
  }

  Future<List<SavedLocationResponse>> getAllSavedLocations({bool forceRefresh = false}) {
    return _allLocationsFlight.run(
      fetch: (checkCurrent) => readServerSnapshot(
        _dio,
        '/locations/',
        checkCurrent: checkCurrent,
        decode: SavedLocationResponse.fromJson,
        query: {
          'compact': true,
          // Reconciliation includes off-balance houses for offline access.
          'off_balance': 'all',
          if (forceRefresh) 'force_refresh': true,
        },
      ),
      install: (rows) async {
        if (rows.length <= LocationDirectory.pageThreshold) {
          await _syncRepository.saveMapDirectory(null);
        }
        await _syncRepository.upsertSavedLocations(rows);
        await _syncRepository.reconcileSavedLocations(rows.map((row) => row.id).toList());
      },
      forceRefresh: forceRefresh,
    );
  }

  /// Bound each page independently, including address searches. The caller
  /// discards stale pages when the user changes organisation, boiler or query.
  Future<List<SavedLocationResponse>> mapHousePage({
    required int? boilerHouseId,
    bool assignedOnly = false,
    HouseBuildingKind? houseKind,
    required String query,
    required int skip,
    required int afterId,
    required int limit,
  }) async {
    final session = TenantService.sessionGeneration;
    final response = await _dio.get('/locations/', queryParameters: {
      'boiler_house_id': ?boilerHouseId,
      if (assignedOnly) 'assigned_only': true,
      'gis_house_kind': ?houseKind?.filterCode,
      if (query.trim().isNotEmpty) 'q': query.trim(),
      'off_balance': 'exclude',
      'compact': true,
      'skip': skip,
      // Ranked pages are not ordered by ID. An ID cursor here would
      // silently drop lower IDs that score below the previous page.
      if (query.trim().isEmpty) 'after_id': afterId,
      'limit': limit,
    });
    if (session != TenantService.sessionGeneration) {
      throw StateError('Session changed during map search');
    }
    final rows = (response.data as List)
        .cast<Map<String, dynamic>>()
        .map(SavedLocationResponse.fromJson)
        .toList();
    if (rows.length > limit || rows.any((row) =>
        (boilerHouseId != null && row.boilerHouseId != boilerHouseId) ||
        (houseKind != null && resolveHouseBuildingKind(row) != houseKind) ||
        row.isOffBalance == true)) {
      throw const FormatException('Invalid map directory page');
    }
    if (response.extra[offlineCacheExtraKey] != true) _rememberRegistryNumbers(rows);
    return rows;
  }

  void _rememberRegistryNumbers(List<SavedLocationResponse> rows) {
    if (!rows.any((row) => row.gisUniqueNumber != null)) return;
    unawaited(_syncRepository.fillMissingRegistryNumbers(rows).catchError((Object error) {
      debugPrint('[LocationService] Registry number cache: $error');
    }));
  }

  Future<List<SavedLocationResponse>> searchHouses({
    int skip = 0,
    int limit = 20,
    String? q,
    bool unassignedOnly = false,
    HouseBuildingKind? houseKind,
    HouseDirectorySort? sort,
  }) async {
    final session = TenantService.sessionGeneration;
    final response = await _dio.get('/locations/', queryParameters: {
      'skip': skip,
      'limit': limit,
      if (q != null && q.trim().isNotEmpty) 'q': q.trim(),
      'unassigned_only': unassignedOnly,
      'gis_house_kind': ?houseKind?.filterCode,
      'house_sort': ?sort?.code,
      // Только при выборе источника для привязки к котельной нужны
      // снятые дома. Фильтруем на сервере до пагинации. Активный дом
      // может быть без котельной даже у РСО после ручного возврата.
      'off_balance': unassignedOnly && _hasRso ? 'all' : 'exclude',
    });
    if (session != TenantService.sessionGeneration) {
      throw StateError('Session changed during house search');
    }
    
    final locations = (response.data as List)
        .map((e) => SavedLocationResponse.fromJson(e))
        .toList();
    if (houseKind != null && locations.any((row) => resolveHouseBuildingKind(row) != houseKind)) {
      throw const FormatException('Invalid house type in search results');
    }
    if (response.extra[offlineCacheExtraKey] != true) _rememberRegistryNumbers(locations);
    return locations;
  }

  Future<SavedLocationResponse> getSavedLocation(int id, {bool requireServer = false}) async {
    final version = _syncRepository.snapshotVersion('saved_location');
    final response = await _dio.get('/locations/$id');
    final result = SavedLocationResponse.fromJson(response.data);
    if (result.id != id) throw const FormatException('Unexpected saved_location id');
    if (response.extra[offlineCacheExtraKey] == true) {
      if (!requireServer) return result;
      throw StateError('Offline response is not an authoritative snapshot');
    }
    await _syncRepository.applySnapshotIfCurrent('saved_location', version,
        () => _syncRepository.upsertSavedLocations([result]));
    return result;
  }

  Future<SavedLocationResponse> getSavedLocationByUUID(String uuid) async {
    final response = await _dio.get('/locations/by-uuid/$uuid');
    return SavedLocationResponse.fromJson(response.data);
  }

  Future<SavedLocationResponse> createSavedLocation(SavedLocationCreate location) async {
    final response = await _dio.post('/locations/', data: location.toJson());
    final result = SavedLocationResponse.fromJson(response.data);
    
    // Cache to local DB so map UI updates immediately on this device
    await _syncRepository.upsertSavedLocations([result]);
    invalidateAllLocationsCache();
    _scheduleCounts();
    
    return result;
  }

  Future<void> _storeBuildingUpdate(
    SavedLocationResponse result, {
    required bool geometryChanged,
    Object? networkVersions,
  }) async {
    await _syncRepository.transaction(() async {
      if (geometryChanged && result.additionalData?[kBoilerBuildingPolygonKey] != null) {
        await _syncRepository.applyBuildingFootprint(
          isHouse: true,
          id: result.id,
          additionalData: result.additionalData!,
          center: LatLng(result.latitude, result.longitude),
          updatedAt: result.updatedAt,
          networkVersions: networkVersions,
        );
        await _syncRepository.acceptBuildingNetworkVersions(networkVersions);
      }
      await _syncRepository.upsertSavedLocations([result]);
    });
  }

  Future<SavedLocationResponse> updateSavedLocation(
    int id,
    SavedLocationUpdate update, {
    String? ifUnmodifiedSince,
    String? idempotencyKey,
  }) async {
    final response = await _dio.put(
      '/locations/$id',
      data: update.toJson(),
      options: offlineWriteOptions(
        idempotencyKey: idempotencyKey,
        ifUnmodifiedSince: ifUnmodifiedSince,
      ),
    );
    final result = SavedLocationResponse.fromJson(response.data);
    
    await _storeBuildingUpdate(
      result,
      geometryChanged: update.additionalData?[kBoilerBuildingPolygonKey] != null,
      networkVersions: response.data['network_versions'],
    );
    invalidateAllLocationsCache();
    _scheduleCounts();
    
    return result;
  }

  /// Автоматически подбирает реальный 3D-контур дома из OSM и сохраняет его на сервере и в Drift.
  Future<SavedLocationResponse> detectLocationBuildingFootprint(
    int locationId, {
    bool force = false,
  }) async {
    final response = await _dio.post(
      '/locations/$locationId/detect-building-footprint',
      queryParameters: {'force': force},
    );
    final updated = SavedLocationResponse.fromJson(
      Map<String, dynamic>.from(response.data as Map),
    );
    await _storeBuildingUpdate(updated, geometryChanged: true);
    invalidateAllLocationsCache();
    return updated;
  }

  /// Меняет только привязку. Состояние баланса и его причину определяет
  /// сервер, чтобы ручное снятие не отменялось при выборе котельной.
  Future<SavedLocationResponse> assignBoilerHouse(
    int id, {
    required int boilerHouseId,
    String? ifUnmodifiedSince,
  }) async {
    final response = await _dio.patch(
      '/locations/$id/boiler-house',
      data: {'boiler_house_id': boilerHouseId},
      options: offlineWriteOptions(ifUnmodifiedSince: ifUnmodifiedSince),
    );
    final result = SavedLocationResponse.fromJson(response.data);
    if (result.id != id || result.boilerHouseId != boilerHouseId) {
      throw const FormatException('Unexpected boiler house assignment');
    }
    await _syncRepository.upsertSavedLocations([result]);
    invalidateAllLocationsCache();
    _scheduleCounts();
    return result;
  }

  /// Переносит дом в «Снятые с баланса» или возвращает на баланс (ручной режим).
  ///
  /// Сразу обновляет локальную БД (Drift) и сбрасывает кэш списка домов, чтобы
  /// главный экран, карта и все списки обновились мгновенно без перезапуска.
  Future<SavedLocationResponse> setOffBalance(
    int id, {
    required bool isOffBalance,
    String? reason,
  }) async {
    final trimmedReason = reason?.trim();
    final response = await _dio.post(
      '/locations/$id/off-balance',
      data: {
        'is_off_balance': isOffBalance,
        if (trimmedReason != null && trimmedReason.isNotEmpty)
          'reason': trimmedReason.length > 60
              ? trimmedReason.substring(0, 60)
              : trimmedReason,
      },
    );
    final result = SavedLocationResponse.fromJson(response.data);
    await _syncRepository.upsertSavedLocations([result]);
    invalidateAllLocationsCache();
    _scheduleCounts();
    return result;
  }

  Future<void> deleteSavedLocation(
    int id, {
    bool force = false,
    String? idempotencyKey,
  }) async {
    try {
      await _dio.delete(
        '/locations/$id',
        queryParameters: {
          'device_id': 'del-${DateTime.now().millisecondsSinceEpoch}',
          if (force) 'force': true,
        },
        options: offlineWriteOptions(idempotencyKey: idempotencyKey),
      );
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        // Дом уже удалён на сервере (например, другим пользователем).
        // Всё равно чистим локальную БД ниже.
        debugPrint('[LocationService] Location $id already deleted on server (404), cleaning local DB');
      } else {
        rethrow;
      }
    }
    // Remove from local DB so map UI updates immediately
    await _syncRepository.deleteSavedLocation(id);
    invalidateAllLocationsCache();
    _scheduleCounts();
  }

  /// Пакетное удаление. Занятые адреса пропускаются — не отменяют пачку.
  Future<Map<String, dynamic>> bulkDeleteLocations(
    List<int> ids, {
    bool force = false,
  }) async {
    final response = await _dio.post('/locations/bulk-delete',
      data: {
        'location_ids': ids,
        'force': force,
      },
      queryParameters: {
        'device_id': 'bulk-${DateTime.now().millisecondsSinceEpoch}',
      },
    );
    final result = response.data as Map<String, dynamic>;

    // Сервер возвращает число удалённых и отдельные списки отказов.
    // При неполном ответе нельзя угадывать, какие дома удалять из кэша.
    final deletedCount = result['deleted'];
    if (deletedCount is int && deletedCount > 0) {
      invalidateAllLocationsCache();
      _scheduleCounts();
      final deletedIds = ids.toSet();
      for (final key in ['skipped', 'errors']) {
        for (final row in result[key] as List? ?? const []) {
          if (!deletedIds.remove(row['id'])) return result;
        }
      }
      if (deletedIds.length == deletedCount) {
        for (final id in deletedIds) {
          await _syncRepository.deleteSavedLocation(id);
        }
      }
    }

    return result;
  }

  /// Удалить все адреса организации, не привязанные ни к одной котельной.
  ///
  /// [dryRun] — только посчитать: сколько адресов без котельной и сколько
  /// из них заняты лицевыми счетами, тарифами, инцидентами или
  /// документами. Это число показывается в подтверждении.
  /// [force] — удалять и занятые тоже.
  Future<Map<String, dynamic>> deleteUnlinkedLocations({
    bool dryRun = false,
    bool force = false,
  }) async {
    final response = await _dio.post(
      '/locations/delete-unlinked',
      data: {'dry_run': dryRun, 'force': force},
    );
    final result = response.data as Map<String, dynamic>;

    if (!dryRun && ((result['deleted'] as num?)?.toInt() ?? 0) > 0) {
      invalidateAllLocationsCache();
      _cancelCounts();
      _syncRepository.invalidateSnapshot('saved_location');
      try {
        if (await _applyDelta(await _locationCache?.call()) || _online?.call() == false) return result;
      } catch (error) {
        // The deletion has committed. A temporary sync failure must not
        // discard the last complete directory or invite another deletion.
        debugPrint('[LocationService] Deleted houses will sync on reconnect: $error');
        return result;
      }
      // Legacy servers do not identify deleted houses individually.
      await _syncRepository.clearSavedLocations();
    }
    return result;
  }

  /// Перенести ЛС и тарифы из [fromLocationId] в [toLocationId].
  Future<Map<String, dynamic>> transferAccounts({
    required int toLocationId,
    required int fromLocationId,
  }) async {
    final response = await _dio.post(
      '/locations/$toLocationId/transfer-accounts',
      data: {'from_location_id': fromLocationId},
    );
    invalidateAllLocationsCache();
    return response.data as Map<String, dynamic>;
  }

  /// Слить два дома: source → target. Source удаляется, target остаётся.
  /// ЛС, тарифы, инциденты, документы переезжают. Пустые поля target
  /// заполняются из source.
  Future<Map<String, dynamic>> mergeLocations({
    required int sourceId,
    required int targetId,
    required String deviceId,
  }) async {
    final response = await _dio.post(
      '/locations/merge',
      data: {'source_id': sourceId, 'target_id': targetId},
      queryParameters: {'device_id': deviceId},
    );
    // Удаляем source из локальной БД.
    await _syncRepository.deleteSavedLocation(sourceId);
    invalidateAllLocationsCache();
    _scheduleCounts();
    return response.data as Map<String, dynamic>;
  }

  Future<PhotoInfo> uploadLocationPhoto(int locationId, String filePath) async {
    final formData = FormData.fromMap({
      'file': await MultipartFile.fromFile(filePath),
    });
    return _uploadLocationPhotoFormData(locationId, formData);
  }

  Future<PhotoInfo> uploadLocationPhotoBytes(
    int locationId,
    List<int> bytes, {
    String filename = 'photo.jpg',
  }) async {
    final formData = FormData.fromMap({
      'file': MultipartFile.fromBytes(bytes, filename: filename),
    });
    return _uploadLocationPhotoFormData(locationId, formData);
  }

  Future<PhotoInfo> _uploadLocationPhotoFormData(
    int locationId,
    FormData formData,
  ) async {
    final response = await _dio.post(
      '/locations/$locationId/photos/',
      data: formData,
    );
    final photo = PhotoInfo.fromJson(response.data);
    if (response.extra['offline_queued'] == true) return photo;
    await cacheUploadedMedia(_syncRepository.photoBlobs, response);
    
    // Немедленно записываем фото в Drift HousePhotos для мгновенного watchHousePhotos
    await _syncRepository.upsertLocationPhotos(locationId, [photo]);
    // Дополнительно синхронизируем карточку дома
    await getSavedLocation(locationId);
    invalidateAllLocationsCache();
    
    return photo;
  }

  Future<void> deleteLocationPhoto(int locationId, int photoId) async {
    await _dio.delete(
      '/locations/$locationId/photos/$photoId',
    );
    
    // Update local DB
    await _syncRepository.deleteLocationPhoto(photoId);
    invalidateAllLocationsCache();
  }

  // MARK: - Account Methods

  Future<int> countAccounts({int? locationId, bool useCache = true}) async {
    final response = await _dio.get('/accounts/count', queryParameters: {
      'location_id': ?locationId,
      'use_cache': useCache,
    });
    return parseApiCount(response.data);
  }

  Future<AccountResponse?> lookupAccount(int locationId, String accountNumber) async {
    try {
      final response = await _dio.get('/accounts/lookup', queryParameters: {
        'location_id': locationId,
        'account_number': accountNumber,
      });
      return AccountResponse.fromJson(response.data);
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        return null;
      }
      rethrow;
    }
  }

  Future<List<AccountResponse>> getAccounts({int? locationId}) async {
    final response = await _dio.get('/accounts/', queryParameters: {
      'location_id': locationId,
    });
    return (response.data as List)
        .map((e) => AccountResponse.fromJson(e))
        .toList();
  }

  Future<AccountResponse> getAccount(int id) async {
    final response = await _dio.get('/accounts/$id');
    return AccountResponse.fromJson(response.data);
  }

  Future<AccountResponse> createAccount(AccountCreate account) async {
    final response = await _dio.post('/accounts/', data: account.toJson());
    return AccountResponse.fromJson(response.data);
  }

  Future<AccountResponse> updateAccount(
    int id,
    AccountUpdate update, {
    String? ifUnmodifiedSince,
    String? idempotencyKey,
  }) async {
    final response = await _dio.put(
      '/accounts/$id',
      data: update.toJson(),
      options: offlineWriteOptions(
        idempotencyKey: idempotencyKey,
        ifUnmodifiedSince: ifUnmodifiedSince,
      ),
    );
    return AccountResponse.fromJson(response.data);
  }

  Future<void> deleteAccount(int id, {String? idempotencyKey}) async {
    await _dio.delete(
      '/accounts/$id',
      options: offlineWriteOptions(idempotencyKey: idempotencyKey),
    );
  }

  // MARK: - Batch Methods

  Future<List<SavedLocationResponse>> batchCreateSavedLocations(List<SavedLocationCreate> locations) async {
    final response = await _dio.post(
      '/locations/batch-create',
      data: locations.map((e) => e.toJson()).toList(),
    );
    final results = (response.data as List)
        .map((e) => SavedLocationResponse.fromJson(e))
        .toList();
    
    // Cache to local DB
    await _syncRepository.upsertSavedLocations(results);
    invalidateAllLocationsCache();
    
    return results;
  }
}
