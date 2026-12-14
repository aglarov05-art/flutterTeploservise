import 'package:latlong2/latlong.dart';
import '../utils/heating_network_geometry.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/location_models.dart';
import '../models/incident_models.dart';
import '../repositories/sync_repository.dart';
import 'base_api_service.dart';
import 'offline_cache_interceptor.dart';
import 'offline_media_cache.dart';
import 'tenant_service.dart';
import '../utils/api_json.dart';
import '../utils/offline_write.dart';
import '../utils/single_flight_cache.dart';

final locationServiceProvider = Provider<LocationService>((ref) {
  final dio = ref.watch(dioProvider);
  final syncRepository = ref.watch(syncRepositoryProvider);
  return LocationService(
    dio,
    syncRepository,
    hasRso: ref.watch(currentOrganizationFunctionProvider).hasRso,
  );
});

class LocationService {
  final Dio _dio;
  final SyncRepository _syncRepository;
  final bool _hasRso;
  final SingleFlightCache<List<SavedLocationResponse>> _allLocationsFlight;

  LocationService(
    this._dio,
    this._syncRepository, {
    bool? hasRso,
    Duration singleFlightTtl = const Duration(seconds: 3),
    DateTime Function()? clock,
  }) : _hasRso = hasRso ?? TenantService.currentOrganizationFunction.hasRso,
       _allLocationsFlight = SingleFlightCache<List<SavedLocationResponse>>(
          ttl: singleFlightTtl,
          clock: clock,
        );

  int _lastSnapshotVersion = 0;

  void invalidateAllLocationsCache() => _allLocationsFlight.invalidate();

  // MARK: - Saved Location Methods

  Future<int> countSavedLocations({bool useCache = true}) async {
    final response = await _dio.get('/locations/count', queryParameters: {'use_cache': useCache});
    return parseApiCount(response.data);
  }

  Future<List<SavedLocationResponse>> getAllSavedLocations({bool forceRefresh = false}) {
    final current = _syncRepository.snapshotVersion('saved_location');
    if (_lastSnapshotVersion != current) {
      _allLocationsFlight.invalidate();
      _lastSnapshotVersion = current;
    }
    return _allLocationsFlight.run(
      () async {
        final version = _syncRepository.snapshotVersion('saved_location');
        final allLocations = <SavedLocationResponse>[];
        final ids = <int>{};
        int skip = 0;
        const int limit = 500;

        while (true) {
          final response = await _dio.get('/locations/', queryParameters: {
            'skip': skip,
            'limit': limit,
            // Reconcile сверяет весь справочник. Снятые дома и их данные
            // должны оставаться в Drift для просмотра без сети.
            'off_balance': 'all',
            if (forceRefresh) 'force_refresh': true,
          });
          if (response.extra[offlineCacheExtraKey] == true) {
            throw StateError('Offline page is not an authoritative snapshot');
          }
          final batch = (response.data as List)
              .map((e) => SavedLocationResponse.fromJson(e))
              .toList();
          if (batch.any((row) => !ids.add(row.id))) {
            throw const FormatException('Pagination changed during refresh');
          }
          allLocations.addAll(batch);

          if (batch.length < limit) break; // Last page
          skip += limit;
        }

        await _syncRepository.applySnapshotIfCurrent('saved_location', version, () async {
          // Cache to local DB
          await _syncRepository.upsertSavedLocations(allLocations);

          // Remove local locations that no longer exist on the server
          await _syncRepository.reconcileSavedLocations(allLocations.map((l) => l.id).toList());
        });

        return allLocations;
      },
      forceRefresh: forceRefresh,
    );
  }

  Future<List<SavedLocationResponse>> searchHouses({
    int skip = 0,
    int limit = 20,
    String? q,
    bool unassignedOnly = false,
  }) async {
    final response = await _dio.get('/locations/', queryParameters: {
      'skip': skip,
      'limit': limit,
      if (q != null && q.isNotEmpty) 'q': q,
      'unassigned_only': unassignedOnly,
      // Только при выборе источника для привязки к котельной нужны
      // снятые дома. Фильтруем на сервере до пагинации.
      'off_balance': unassignedOnly && _hasRso ? 'all' : 'exclude',
      if (_hasRso && !unassignedOnly) 'assigned_only': true,
    });
    
    final locations = (response.data as List)
        .map((e) => SavedLocationResponse.fromJson(e))
        .toList();
        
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

    // Чистим из локальной БД удалённые дома.
    final deletedCount = (result['deleted'] as num?)?.toInt() ?? 0;
    if (deletedCount > 0) {
      // Удалённые — это те, которых нет в skipped и errors.
      final skippedIds = ((result['skipped'] as List?) ?? [])
          .map((e) => (e as Map)['id'] as int)
          .toSet();
      final errorIds = ((result['errors'] as List?) ?? [])
          .map((e) => (e as Map)['id'] as int)
          .toSet();
      for (final id in ids) {
        if (!skippedIds.contains(id) && !errorIds.contains(id)) {
          await _syncRepository.deleteSavedLocation(id);
        }
      }
      invalidateAllLocationsCache();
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

    // Локальную базу после массового удаления проще перечитать целиком,
    // чем вычислять, каких именно домов не стало: их могут быть тысячи.
    if (!dryRun && ((result['deleted'] as num?)?.toInt() ?? 0) > 0) {
      await _syncRepository.clearSavedLocations();
      invalidateAllLocationsCache();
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
