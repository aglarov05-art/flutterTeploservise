import 'dart:math' as math;
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';
import '../models/boiler_house_models.dart';
import '../models/incident_models.dart';
import '../repositories/sync_repository.dart';
import '../utils/heating_network_geometry.dart';
import 'base_api_service.dart';
import 'device_id_service.dart';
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
    return response.data as int;
  }

  Future<List<BoilerHouseResponse>> getAllBoilerHouses({bool forceRefresh = false}) {
    return _allBoilerHousesFlight.run(
      () async {
        final allBhs = <BoilerHouseResponse>[];
        int skip = 0;
        const int limit = 500;

        while (true) {
          final response = await _dio.get('/boiler-houses/', queryParameters: {
            'skip': skip,
            'limit': limit,
          });
          final batch = (response.data as List)
              .map((e) => BoilerHouseResponse.fromJson(e))
              .toList();
          allBhs.addAll(batch);

          if (batch.length < limit) break;
          skip += limit;
        }

        // Cache to local DB
        await _syncRepository.upsertBoilerHouses(allBhs);

        // Remove local boiler houses that no longer exist on the server
        await _syncRepository.reconcileBoilerHouses(allBhs.map((b) => b.id).toList());

        return allBhs;
      },
      forceRefresh: forceRefresh,
    );
  }

  Future<BoilerHouseResponse> getBoilerHouse(int id) async {
    final response = await _dio.get('/boiler-houses/$id');
    final boilerHouse = BoilerHouseResponse.fromJson(response.data);
    
    // Cache to local DB
    await _syncRepository.upsertBoilerHouses([boilerHouse]);
    
    return boilerHouse;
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
    
    // Cache to local DB so map UI updates immediately on this device
    await _syncRepository.upsertBoilerHouses([result]);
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
      if (e.response?.statusCode == 404) {
        // Котельная уже удалена на сервере (например, с другого устройства)
        // Каскадно удаляем из локального кеша вместе с домами и инцидентами
        await _syncRepository.deleteBoilerHouseCascade(id);
        invalidateAllBoilerHousesCache();
        return;
      }
      rethrow;
    }
    // Успешное удаление — каскадно очищаем локальный кеш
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
    final response = await _dio.get('/boiler-houses/$boilerHouseId/photos/');
    final photos = (response.data as List? ?? [])
        .map((e) => _normalizePhotoUrls(PhotoInfo.fromJson(e as Map<String, dynamic>)))
        .toList();
    await _syncRepository.replaceBoilerPhotos(boilerHouseId, photos);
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
    await _syncRepository.upsertBoilerHouses([updated]);
    invalidateAllBoilerHousesCache();
    return updated;
  }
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
