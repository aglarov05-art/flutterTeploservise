import 'dart:math' as math;
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';
import '../models/boiler_house_models.dart';
import '../models/incident_models.dart';
import '../repositories/sync_repository.dart';
import '../utils/heating_network_geometry.dart';
import 'base_api_service.dart';
import 'offline_cache_interceptor.dart';
import 'offline_media_cache.dart';
import 'device_id_service.dart';
import '../utils/api_json.dart';
import '../utils/offline_write.dart';
import '../utils/single_flight_cache.dart';

final boilerHouseServiceProvider = Provider<BoilerHouseService>((ref) {
  final dio = ref.watch(dioProvider);
  final syncRepository = ref.watch(syncRepositoryProvider);
  final deviceIdService = ref.watch(deviceIdServiceProvider);
  return BoilerHouseService(dio, syncRepository, deviceIdService);
});

class BoilerHouseService {
  final Dio _dio;
  final SyncRepository _syncRepository;
  final DeviceIdService? _deviceIdService;
  final SingleFlightCache<List<BoilerHouseResponse>> _allBoilerHousesFlight;

  BoilerHouseService(
    this._dio,
    this._syncRepository, [
    this._deviceIdService,
    Duration singleFlightTtl = const Duration(seconds: 3),
    DateTime Function()? clock,
  ]) : _allBoilerHousesFlight = SingleFlightCache<List<BoilerHouseResponse>>(
          ttl: singleFlightTtl,
          clock: clock,
        );

  int _lastSnapshotVersion = 0;

  void invalidateAllBoilerHousesCache() => _allBoilerHousesFlight.invalidate();

  String _resolveMediaUrl(String path) {
    if (path.startsWith('http://') || path.startsWith('https://') || path.startsWith('file:')) {
      return path;
    }
    final root = _dio.options.baseUrl.replaceFirst(RegExp(r'/api/v1/?$'), '');
    if (root.isEmpty) return path;
    return path.startsWith('/') ? '$root$path' : '$root/$path';
  }

  PhotoInfo _normalizePhotoUrls(PhotoInfo p) {
    return PhotoInfo(
      id: p.id,
      url: _resolveMediaUrl(p.url),
      thumbnailUrl: (p.thumbnailUrl != null && p.thumbnailUrl!.isNotEmpty)
          ? _resolveMediaUrl(p.thumbnailUrl!)
          : null,
      createdAt: p.createdAt,
    );
  }

  Future<int> countBoilerHouses({bool useCache = true}) async {
    final response = await _dio.get('/boiler-houses/count', queryParameters: {'use_cache': useCache});
    return parseApiCount(response.data);
  }

  Future<List<BoilerHouseResponse>> getAllBoilerHouses({bool forceRefresh = false}) {
    final current = _syncRepository.snapshotVersion('boiler_house');
    if (_lastSnapshotVersion != current) {
      _allBoilerHousesFlight.invalidate();
      _lastSnapshotVersion = current;
    }
    return _allBoilerHousesFlight.run(
      () async {
        final version = _syncRepository.snapshotVersion('boiler_house');
        final allBhs = <BoilerHouseResponse>[];
        final ids = <int>{};
        int skip = 0;
        const int limit = 500;

        while (true) {
          final response = await _dio.get('/boiler-houses/', queryParameters: {
            'skip': skip,
            'limit': limit,
          });
          if (response.extra[offlineCacheExtraKey] == true) {
            throw StateError('Offline page is not an authoritative snapshot');
          }
          final batch = (response.data as List)
              .map((e) => BoilerHouseResponse.fromJson(e))
              .toList();
          if (batch.any((row) => !ids.add(row.id))) {
            throw const FormatException('Pagination changed during refresh');
          }
          allBhs.addAll(batch);

          if (batch.length < limit) break;
          skip += limit;
        }

        await _syncRepository.applySnapshotIfCurrent('boiler_house', version, () async {
          // Cache to local DB
          await _syncRepository.upsertBoilerHouses(allBhs);

          // Remove local boiler houses that no longer exist on the server
          await _syncRepository.reconcileBoilerHouses(allBhs.map((b) => b.id).toList());
        });

        return allBhs;
      },
      forceRefresh: forceRefresh,
    );
  }

  Future<BoilerHouseResponse> getBoilerHouse(int id, {bool requireServer = false}) async {
    final version = _syncRepository.snapshotVersion('boiler_house');
    final response = await _dio.get('/boiler-houses/$id');
    final result = BoilerHouseResponse.fromJson(response.data);
    if (result.id != id) throw const FormatException('Unexpected boiler_house id');
    if (response.extra[offlineCacheExtraKey] == true) {
      if (!requireServer) return result;
      throw StateError('Offline response is not an authoritative snapshot');
    }
    await _syncRepository.applySnapshotIfCurrent('boiler_house', version,
        () => _syncRepository.upsertBoilerHouses([result]));
    return result;
  }

  Future<BoilerHouseResponse> createBoilerHouse(BoilerHouseCreate boilerHouse, {String? idempotencyKey}) async {
    final response = await _dio.post('/boiler-houses/', data: boilerHouse.toJson(),
        options: offlineWriteOptions(idempotencyKey: idempotencyKey));
    final result = BoilerHouseResponse.fromJson(response.data);
    
    // Cache to local DB so map UI updates immediately on this device
    await _syncRepository.upsertBoilerHouses([result]);
    invalidateAllBoilerHousesCache();
    
    return result;
  }

  Future<void> _storeBuildingUpdate(
    BoilerHouseResponse result, {
    required bool geometryChanged,
    Object? networkVersions,
  }) async {
    await _syncRepository.transaction(() async {
      if (geometryChanged && result.additionalData?[kBoilerBuildingPolygonKey] != null) {
        await _syncRepository.applyBuildingFootprint(
          isHouse: false,
          id: result.id,
          additionalData: result.additionalData!,
          center: LatLng(result.latitude, result.longitude),
          updatedAt: result.updatedAt,
          networkVersions: networkVersions,
        );
        await _syncRepository.acceptBuildingNetworkVersions(networkVersions);
      }
      await _syncRepository.upsertBoilerHouses([result]);
    });
  }

  Future<BoilerHouseResponse> updateBoilerHouse(
    int id,
    BoilerHouseUpdate update, {
    String? ifUnmodifiedSince,
    String? idempotencyKey,
  }) async {
    final response = await _dio.put(
      '/boiler-houses/$id',
      data: update.toJson(),
      options: offlineWriteOptions(
        idempotencyKey: idempotencyKey,
        ifUnmodifiedSince: ifUnmodifiedSince,
      ),
    );
    final result = BoilerHouseResponse.fromJson(response.data);
    
    await _storeBuildingUpdate(
      result,
      geometryChanged: update.additionalData?[kBoilerBuildingPolygonKey] != null,
      networkVersions: response.data['network_versions'],
    );
    invalidateAllBoilerHousesCache();
    
    return result;
  }

  Future<void> deleteBoilerHouse(int id, {String? idempotencyKey}) async {
    try {
      await _dio.delete(
        '/boiler-houses/$id',
        options: offlineWriteOptions(idempotencyKey: idempotencyKey),
      );
    } on DioException catch (e) {
      if (e.response?.statusCode != 404) rethrow;
    }
    // После удаления с этого или другого устройства дома остаются в базе.
    await _syncRepository.deleteBoilerHouseCascade(id);
    invalidateAllBoilerHousesCache();
  }

  /// Массовая смена начальника участка во всех котельных
  Future<ReassignManagerResult> reassignManager({
    required int oldManagerId,
    required int newManagerId,
    String? newSiteNumber,
  }) async {
    final response = await _dio.post('/boiler-houses/reassign-manager', data: {
      'old_manager_id': oldManagerId,
      'new_manager_id': newManagerId,
      'new_site_number': ?newSiteNumber,
    });
    invalidateAllBoilerHousesCache();
    return ReassignManagerResult.fromJson(response.data);
  }

  /// Список фотографий котельной (GET /boiler-houses/{id}/photos/).
  Future<List<PhotoInfo>> getBoilerHousePhotos(int boilerHouseId) async {
    final version = _syncRepository.snapshotVersion('boiler_house');
    final response = await _dio.get('/boiler-houses/$boilerHouseId/photos/');
    final photos = (response.data as List)
        .map((e) => _normalizePhotoUrls(PhotoInfo.fromJson(e as Map<String, dynamic>)))
        .toList();
    if (response.extra[offlineCacheExtraKey] != true) {
      await _syncRepository.applySnapshotIfCurrent('boiler_house', version,
          () => _syncRepository.replaceBoilerPhotos(boilerHouseId, photos));
    }
    return photos;
  }

  /// Загрузить фотографию котельной (POST /boiler-houses/{id}/photos/).
  Future<PhotoInfo> uploadBoilerHousePhoto(
    int boilerHouseId,
    String filePath, {
    String? deviceId,
  }) async {
    final devId = deviceId ?? (await _deviceIdService?.getDeviceId()) ?? 'flutter-client';
    final formData = FormData.fromMap({
      'file': await MultipartFile.fromFile(filePath),
      'device_id': devId,
    });
    return _uploadBoilerHousePhotoFormData(boilerHouseId, formData);
  }

  /// Загрузить фотографию котельной из байтов (для Web).
  Future<PhotoInfo> uploadBoilerHousePhotoBytes(
    int boilerHouseId,
    List<int> bytes, {
    String filename = 'photo.jpg',
    String? deviceId,
  }) async {
    final devId = deviceId ?? (await _deviceIdService?.getDeviceId()) ?? 'flutter-client';
    final formData = FormData.fromMap({
      'file': MultipartFile.fromBytes(bytes, filename: filename),
      'device_id': devId,
    });
    return _uploadBoilerHousePhotoFormData(boilerHouseId, formData);
  }

  Future<PhotoInfo> _uploadBoilerHousePhotoFormData(
    int boilerHouseId,
    FormData formData,
  ) async {
    final response = await _dio.post(
      '/boiler-houses/$boilerHouseId/photos/',
      data: formData,
    );
    if (response.extra['offline_queued'] == true) {
      return PhotoInfo.fromJson(response.data as Map<String,dynamic>);
    }
    await cacheUploadedMedia(_syncRepository.photoBlobs, response);
    final photo = _normalizePhotoUrls(PhotoInfo.fromJson(response.data as Map<String, dynamic>));
    await _syncRepository.upsertBoilerPhotos(boilerHouseId, [photo]);
    invalidateAllBoilerHousesCache();
    return photo;
  }

  /// Удалить фотографию котельной (DELETE /boiler-houses/{id}/photos/{photo_id}).
  Future<void> deleteBoilerHousePhoto(
    int boilerHouseId,
    int photoId, {
    String? deviceId,
  }) async {
    final devId = deviceId ?? (await _deviceIdService?.getDeviceId()) ?? 'flutter-client';
    try {
      await _dio.delete(
        '/boiler-houses/$boilerHouseId/photos/$photoId',
        queryParameters: {'device_id': devId},
      );
    } on DioException catch (e) {
      if (e.response?.statusCode != 404) rethrow;
    }
    await _syncRepository.deleteBoilerPhoto(photoId);
    invalidateAllBoilerHousesCache();
  }

  Future<Map<(bool, int), BuildingFootprintDetectionResult>> detectBuildingFootprintsBatch(
    List<FootprintRequest> items,
  ) async {
    if (items.isEmpty) return const {};
    final pending = await _syncRepository.pendingBuildingEdits();
    final requested = {
      for (final item in items)
        if (!pending.contains((item.isHouse, item.id))) (item.isHouse, item.id): item,
    };
    if (requested.isEmpty) return const {};
    final devId = (await _deviceIdService?.getDeviceId()) ?? 'flutter-client';
    final response = await _dio.post<List<dynamic>>(
      '/boiler-houses/building-footprints-batch',
      queryParameters: {'device_id': devId},
      data: [for (final item in requested.values) item.toJson()],
    );
    final results = <(bool, int), BuildingFootprintDetectionResult>{};
    await _syncRepository.transaction(() async {
      final editing = await _syncRepository.pendingBuildingEdits();
      for (final row in response.data ?? const []) {
        if (row is! Map<String, dynamic> || row['retry'] == true) continue;
        final key = (row['kind'] == 'location', row['id'] as int);
        final item = requested[key];
        if (item == null || editing.contains(key)) continue;
        results[key] = BuildingFootprintDetectionResult.fromJson(row);
        if (row['persisted'] == true && row['additional_data'] is Map<String, dynamic>) {
          await _syncRepository.applyBuildingFootprint(
            isHouse: item.isHouse,
            id: item.id,
            center: LatLng((row['latitude'] as num?)?.toDouble() ?? item.point.latitude,
                (row['longitude'] as num?)?.toDouble() ?? item.point.longitude),
            updatedAt: row['updated_at'] as String?,
            additionalData: row['additional_data'] as Map<String, dynamic>,
          );
        }
      }
    });
    invalidateAllBoilerHousesCache();
    return results;
  }

  /// Определяет реальный контур здания (OSM) по точке на карте.
  /// Сначала запрашивает наш бэкенд (с серверным кэшем), при 404/недоступности
  /// бэкенда — напрямую OpenStreetMap `/api/0.6/map.json` (работает и на Web, и на Desktop/Mobile).
  Future<BuildingFootprintDetectionResult> detectBuildingFootprintAt(
    double latitude,
    double longitude, {
    String? addressHint,
  }) async {
    try {
      final response = await _dio.get(
        '/boiler-houses/building-footprint',
        queryParameters: {
          'lat': latitude,
          'lon': longitude,
          if (addressHint != null && addressHint.trim().isNotEmpty) 'address': addressHint.trim(),
        },
      );
      if (response.data is Map) {
        final parsed = BuildingFootprintDetectionResult.fromJson(
          Map<String, dynamic>.from(response.data as Map),
        );
        if (parsed.found) return parsed;
      }
    } catch (_) {
      // Переходим на прямой запрос к OSM Core API
    }
    return _detectBuildingFootprintDirectOsm(
      latitude,
      longitude,
      addressHint: addressHint,
    );
  }

  Future<BuildingFootprintDetectionResult> _detectBuildingFootprintDirectOsm(
    double latitude,
    double longitude, {
    String? addressHint,
  }) async {
    const dLat = 0.00055;
    final cosLat = math.cos(latitude * math.pi / 180.0).abs().clamp(0.2, 1.0);
    final dLon = dLat / cosLat;
    final bbox =
        '${(longitude - dLon).toStringAsFixed(6)},${(latitude - dLat).toStringAsFixed(6)},'
        '${(longitude + dLon).toStringAsFixed(6)},${(latitude + dLat).toStringAsFixed(6)}';
    final osmDio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 7),
        receiveTimeout: const Duration(seconds: 8),
        headers: const {'Accept': 'application/json'},
      ),
    );
    try {
      final resp = await osmDio.get(
        'https://api.openstreetmap.org/api/0.6/map.json',
        queryParameters: {'bbox': bbox},
      );
      if (resp.data is Map) {
        final match = parseOsmMapBuildingsJson(
          Map<String, dynamic>.from(resp.data as Map),
          LatLng(latitude, longitude),
          addressHint: addressHint,
        );
        if (match != null) {
          return BuildingFootprintDetectionResult(
            found: true,
            polygon: match.polygon,
            heightM: match.heightM,
            areaM2: match.areaM2,
            displayName: match.displayName,
          );
        }
      }
    } catch (_) {}
    return const BuildingFootprintDetectionResult(found: false);
  }

  /// Автоматически подбирает реальный 3D-контур здания из OSM для существующей котельной
  /// и сохраняет его на сервере и в Drift.
  Future<BoilerHouseResponse> detectBoilerHouseBuildingFootprint(
    int boilerHouseId, {
    bool force = false,
    String? deviceId,
  }) async {
    final devId = deviceId ?? (await _deviceIdService?.getDeviceId()) ?? 'flutter-client';
    final response = await _dio.post(
      '/boiler-houses/$boilerHouseId/detect-building-footprint',
      queryParameters: {'force': force, 'device_id': devId},
    );
    final updated = BoilerHouseResponse.fromJson(
      Map<String, dynamic>.from(response.data as Map),
    );
    await _storeBuildingUpdate(updated, geometryChanged: true);
    invalidateAllBoilerHousesCache();
    return updated;
  }
}

class FootprintRequest {
  final bool isHouse;
  final int id;
  final LatLng point;
  final String address;

  const FootprintRequest({required this.isHouse, required this.id, required this.point, required this.address});

  Map<String, dynamic> toJson() => {
    'kind': isHouse ? 'location' : 'boiler_house',
    'id': id,
    'lat': point.latitude,
    'lon': point.longitude,
    'address': address,
  };
}

class BuildingFootprintDetectionResult {
  final bool found;
  final List<LatLng>? polygon;
  final double? heightM;
  final double? areaM2;
  final String? displayName;

  const BuildingFootprintDetectionResult({
    required this.found,
    this.polygon,
    this.heightM,
    this.areaM2,
    this.displayName,
  });

  factory BuildingFootprintDetectionResult.fromJson(Map<String, dynamic> json) {
    final poly = parseBoilerBuildingPolygon({
      kBoilerBuildingPolygonKey: json['polygon'],
    });
    return BuildingFootprintDetectionResult(
      found: json['found'] == true && poly != null && poly.length >= 3,
      polygon: poly,
      heightM: (json['height_m'] as num?)?.toDouble(),
      areaM2: (json['area_m2'] as num?)?.toDouble(),
      displayName: json['display_name'] as String?,
    );
  }
}

class ReassignManagerResult {
  final int updatedCount;
  final List<int>? updatedBoilerHouseIds;
  final String oldManager;
  final String newManager;
  final String? newSiteNumber;
  final String message;

  ReassignManagerResult({
    required this.updatedCount,
    this.updatedBoilerHouseIds,
    required this.oldManager,
    required this.newManager,
    this.newSiteNumber,
    required this.message,
  });

  factory ReassignManagerResult.fromJson(Map<String, dynamic> json) {
    return ReassignManagerResult(
      updatedCount: json['updated_count'] ?? 0,
      updatedBoilerHouseIds: (json['updated_boiler_house_ids'] as List?)?.cast<int>(),
      oldManager: json['old_manager'] ?? '',
      newManager: json['new_manager'] ?? '',
      newSiteNumber: json['new_site_number'],
      message: json['message'] ?? '',
    );
  }
}
