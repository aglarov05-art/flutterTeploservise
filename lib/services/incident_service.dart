import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/incident_models.dart';
import '../repositories/sync_repository.dart';
import 'base_api_service.dart';
import 'offline_cache_interceptor.dart';
import 'offline_media_cache.dart';
import 'device_id_service.dart';
import '../utils/offline_write.dart';

final incidentServiceProvider = Provider<IncidentService>((ref) {
  final dio = ref.watch(dioProvider);
  final syncRepository = ref.watch(syncRepositoryProvider);
  final deviceIdService = ref.watch(deviceIdServiceProvider);
  return IncidentService(dio, syncRepository, deviceIdService);
});

typedef _IncidentSnapshot = ({List<IncidentResponse> rows, bool haveLastComment});

class IncidentService {
  final Dio _dio;
  final SyncRepository _syncRepository;
  final DeviceIdService _deviceIdService;

  final SnapshotLoader<_IncidentSnapshot> _allIncidentsFlight;

  IncidentService(this._dio, this._syncRepository, this._deviceIdService)
      : _allIncidentsFlight = SnapshotLoader(_syncRepository, 'incident');

  Future<List<IncidentResponse>> getAllIncidents() async {
    final snapshot = await _allIncidentsFlight.run(
      fetch: _fetchAllIncidents,
      install: (data) async {
        await _syncRepository.upsertIncidents(
          data.rows,
          reconcileLastComments: data.haveLastComment,
        );
        await _syncRepository.reconcileIncidents(data.rows.map((row) => row.id).toList());
      },
    );
    return snapshot.rows;
  }

  Future<_IncidentSnapshot> _fetchAllIncidents(void Function() checkCurrent) async {
    final incidents = <IncidentResponse>[];
    final ids = <int>{};
    const limit = 1000;
    var haveLastComment = true;
    for (var skip = 0; ; skip += limit) {
      final response = await _dio.get('/incidents/', queryParameters: {
        'skip': skip,
        'limit': limit,
      });
      checkCurrent();
      if (response.extra[offlineCacheExtraKey] == true) {
        throw StateError('Offline response is not an authoritative snapshot');
      }
      final batch = response.data as List;
      for (final raw in batch) {
        final incident = IncidentResponse.fromJson(raw);
        if (!ids.add(incident.id)) {
          throw const FormatException('Incident pagination changed during refresh');
        }
        if (!(raw as Map).containsKey('last_comment')) haveLastComment = false;
        incidents.add(incident);
      }
      if (batch.length < limit) break;
    }
    return (rows: incidents, haveLastComment: haveLastComment);
  }

  Future<IncidentResponse> getIncident(int id, {bool requireServer = false}) async {
    final version = _syncRepository.snapshotVersion('incident');
    try {
      final response = await _dio.get('/incidents/$id');
      final incident = IncidentResponse.fromJson(response.data);
      if (incident.id != id) throw const FormatException('Unexpected incident id');
      if (response.extra[offlineCacheExtraKey] == true) {
        if (!requireServer) return incident;
        throw StateError('Offline response is not an authoritative snapshot');
      }
      await _syncRepository.applySnapshotIfCurrent('incident', version,
          () => _syncRepository.upsertIncidents([incident]));
      return incident;
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        await _syncRepository.applySnapshotIfCurrent('incident', version, () async {
          if (!(await _syncRepository.pendingIds('incident')).contains(id)) {
            await _syncRepository.deleteIncident(id);
          }
        });
      }
      rethrow;
    }
  }

  /// [idempotencyKey] — OFFLINE: постоянный ключ отложенного создания.
  /// Повтор с тем же ключом сервер не выполняет второй раз (см.
  /// app/core/idempotency.py на бэкенде).
  Future<IncidentResponse> createIncident(IncidentCreate incident, {String? idempotencyKey}) async {
    // Omitted fields let the API apply its creation defaults. Explicit null
    // is invalid for these lists/booleans and strands older offline drafts.
    // Keep all other fields stable for the original idempotency key.
    final body = incident.toJson()
      ..removeWhere((key, value) => value == null && const {
        'status', 'affected_house_ids', 'affected_house_details',
        'is_temporary_repair', 'boiler_stopped',
      }.contains(key));
    final response = await _dio.post(
      '/incidents/',
      data: body,
      options: offlineWriteOptions(idempotencyKey: idempotencyKey),
    );
    final res = IncidentResponse.fromJson(response.data);
    _allIncidentsFlight.invalidate();
    await _syncRepository.upsertIncidents([res]);
    return res;
  }

  /// [ifUnmodifiedSince] — OFFLINE: версия, поверх которой сделана правка;
  /// если инцидент с тех пор меняли, сервер ответит 409.
  Future<IncidentResponse> updateIncident(
    int id,
    IncidentUpdate update, {
    String? ifUnmodifiedSince,
    String? idempotencyKey,
  }) async {
    final jsonPayload = update.toJson();
    debugPrint('📤 [IncidentService] PUT /incidents/$id payload: $jsonPayload');
    final response = await _dio.put(
      '/incidents/$id',
      data: jsonPayload,
      options: offlineWriteOptions(
        idempotencyKey: idempotencyKey,
        ifUnmodifiedSince: ifUnmodifiedSince,
      ),
    );
    final incident = IncidentResponse.fromJson(response.data);
    _allIncidentsFlight.invalidate();
    await _syncRepository.upsertIncidents([incident]);
    return incident;
  }

  /// Возобновить инцидент: статус→open, startedAt→сейчас,
  /// finishedAt→null (явно), autoResolveOnFinish→false.
  /// КРИТИЧНО: Используем ручной payload вместо IncidentUpdate.toJson(),
  /// потому что includeIfNull:false в генерированном коде пропустит
  /// finished_at=null, и сервер сохранит старое значение.
  Future<IncidentResponse> resumeIncident(
    int id, {
    String? ifUnmodifiedSince,
    String? idempotencyKey,
  }) async {
    final payload = <String, dynamic>{
      'status': 'open',
      'started_at': DateTime.now().toUtc().toIso8601String(),
      'finished_at': null, // Явно null — сервер должен очистить старое значение
      'auto_resolve_on_finish': false,
    };
    debugPrint('📤 [IncidentService] PUT /incidents/$id RESUME payload: $payload');
    final response = await _dio.put(
      '/incidents/$id',
      data: payload,
      options: offlineWriteOptions(
        idempotencyKey: idempotencyKey,
        ifUnmodifiedSince: ifUnmodifiedSince,
      ),
    );
    final incident = IncidentResponse.fromJson(response.data);
    _allIncidentsFlight.invalidate();
    await _syncRepository.upsertIncidents([incident]);
    return incident;
  }

  Future<void> deleteIncident(int id, {String? idempotencyKey}) async {
    try {
      await _dio.delete(
        '/incidents/$id',
        options: offlineWriteOptions(idempotencyKey: idempotencyKey),
      );
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        // Инцидент уже удалён на сервере (например, напрямую из БД).
        // Всё равно удаляем из локальной БД ниже.
        debugPrint('[Service] Incident $id already deleted on server (404), cleaning local DB');
      } else {
        rethrow;
      }
    }
    _allIncidentsFlight.invalidate();
    await _syncRepository.deleteIncident(id);
  }

  Future<List<IncidentResponse>> batchUpdateIncidents(List<IncidentUpdate> updates) async {
    final response = await _dio.post(
      '/incidents/batch-update',
      data: updates.map((e) => e.toJson()).toList(),
    );
    final incidents = (response.data as List)
        .map((e) => IncidentResponse.fromJson(e))
        .toList();
    _allIncidentsFlight.invalidate();
    await _syncRepository.upsertIncidents(incidents);
    return incidents;
  }

  Future<List<IncidentResponse>> batchCreateIncidents(List<IncidentCreate> incidents) async {
    final response = await _dio.post(
      '/incidents/batch-create',
      data: incidents.map((e) => e.toJson()).toList(),
    );
    final resultList = (response.data as List)
        .map((e) => IncidentResponse.fromJson(e))
        .toList();
    _allIncidentsFlight.invalidate();
    await _syncRepository.upsertIncidents(resultList);
    return resultList;
  }

  Future<void> uploadIncidentPhoto(int incidentId, String filePath, {String? idempotencyKey}) async {
    debugPrint('[Service] Uploading photo for incident $incidentId from $filePath');
    final formData = FormData.fromMap({
      'file': await MultipartFile.fromFile(filePath),
    });
    await _uploadIncidentPhotoFormData(incidentId, formData, idempotencyKey: idempotencyKey);
  }

  Future<void> uploadIncidentPhotoBytes(
    int incidentId,
    List<int> bytes, {
    String filename = 'photo.jpg',
    String? idempotencyKey,
  }) async {
    debugPrint('[Service] Uploading photo bytes for incident $incidentId ($filename)');
    final formData = FormData.fromMap({
      'file': MultipartFile.fromBytes(bytes, filename: filename),
    });
    await _uploadIncidentPhotoFormData(incidentId, formData, idempotencyKey: idempotencyKey);
  }

  Future<void> _uploadIncidentPhotoFormData(
    int incidentId,
    FormData formData, {
    String? idempotencyKey,
  }) async {
    try {
      final deviceId = await _deviceIdService.getDeviceId();
      
      final response = await _dio.post(
        '/incidents/$incidentId/photos/',
        data: formData,
        queryParameters: {'device_id': deviceId},
        options: offlineWriteOptions(idempotencyKey: idempotencyKey),
      );
      debugPrint('[Service] Upload response: ${response.statusCode} - ${response.data}');
      
      if (response.statusCode == 200 || response.statusCode == 201) {
        // 1. Немедленно вставляем фото из ответа сервера в локальную БД
        //    чтобы UI загрузчика обновился сразу через Drift stream.
        final photoInfo = PhotoInfo.fromJson(response.data);
        await cacheUploadedMedia(_syncRepository.photoBlobs, response);
        _allIncidentsFlight.invalidate();
        await _syncRepository.upsertIncidentPhotos(incidentId, [photoInfo]);
        debugPrint('[Service] Local DB updated with new photo (id=${photoInfo.id})');

        // 2. Дополнительно: перечитываем весь инцидент с бэкенда, чтобы
        //    получить актуальный список photos со всеми полями (url, thumbnail).
        //    Это гарантирует синхронизацию локальной БД с committed-состоянием сервера.
        try {
          final incidentResponse = await _dio.get('/incidents/$incidentId');
          final fullIncident = IncidentResponse.fromJson(incidentResponse.data);
          _allIncidentsFlight.invalidate();
          await _syncRepository.upsertIncidents([fullIncident]);
          debugPrint('[Service] Full incident re-fetched and synced (photos=${fullIncident.photos?.length ?? 0})');
        } catch (fetchError) {
          // Не критично — фото уже вставлено на шаге 1
          debugPrint('[Service] Failed to re-fetch incident after photo upload: $fetchError');
        }
      }
    } catch (e, stack) {
      debugPrint('[Service] Upload error: $e\n$stack');
      rethrow;
    }
  }

  Future<void> deleteIncidentPhoto(int incidentId, int photoId) async {
    try {
      final deviceId = await _deviceIdService.getDeviceId();
      await _dio.delete(
        '/incidents/$incidentId/photos/$photoId',
        queryParameters: {'device_id': deviceId},
      );
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        // Photo was already deleted on the server (e.g. by another user).
        // We still need to clean up the local DB below.
        debugPrint('[Service] Photo $photoId already deleted on server (404), cleaning local DB');
      } else {
        rethrow;
      }
    }
    _allIncidentsFlight.invalidate();
    await _syncRepository.deleteIncidentPhoto(photoId);
  }
}
