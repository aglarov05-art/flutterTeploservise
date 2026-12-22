import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/gis_pretrial_models.dart';
import '../models/incident_models.dart';
import '../repositories/sync_repository.dart';
import 'base_api_service.dart';
import 'offline_cache_interceptor.dart';
import 'snapshot_pagination.dart';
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
    var haveLastComment = true;
    final incidents = await readServerSnapshot(
      _dio,
      '/incidents/',
      limit: 1000,
      checkCurrent: checkCurrent,
      decode: (raw) {
        if (!raw.containsKey('last_comment')) haveLastComment = false;
        return IncidentResponse.fromJson(raw);
      },
    );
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
    _syncRepository.invalidateSnapshot('incident');
    _allIncidentsFlight.invalidate();
    // The queue must commit the row, dependencies and acknowledgement together.
    if (!isOfflineReplay) await _syncRepository.upsertIncidents([res]);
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
    final response = await _dio.put(
      '/incidents/$id',
      data: update.toJson(),
      options: offlineWriteOptions(
        idempotencyKey: idempotencyKey,
        ifUnmodifiedSince: ifUnmodifiedSince,
      ),
    );
    final incident = IncidentResponse.fromJson(response.data);
    if (incident.id != id) throw const FormatException('Unexpected incident id');
    _syncRepository.invalidateSnapshot('incident');
    _allIncidentsFlight.invalidate();
    if (!isOfflineReplay) await _syncRepository.upsertIncidents([incident]);
    return incident;
  }

  /// В офлайне показываем только сохранённый снимок из Drift. Для проверки
  /// долга и получателя всегда нужен свежий ответ сервера.
  Future<T> _readGisPretrial<T>(
    int incidentId,
    Map<String, dynamic>? query, {
    bool pdf = false,
    int? attachmentId,
  }) async {
    final options = Options(
      responseType: pdf ? ResponseType.bytes : ResponseType.json,
      extra: const {offlineNoStoreExtraKey: true},
    );
    final response = attachmentId != null
        ? await _dio.get<T>(
            '/incidents/$incidentId/attachments/$attachmentId/file',
            queryParameters: query,
            options: options,
          )
        : await _dio.get<T>(
            '/incidents/$incidentId/gis-pretrial/${pdf ? 'pdf-preview' : 'preview'}',
            queryParameters: query,
            options: options,
          );
    if (response.extra[offlineCacheExtraKey] == true || response.data == null) {
      throw StateError('Для проверки задолженности требуется связь с сервером');
    }
    return response.data!;
  }

  Map<String, dynamic> _pretrialQuery(DateTime? deadline, bool breakdown) => {
    if (deadline != null) 'deadline': deadline.toIso8601String().split('T').first,
    'include_breakdown': breakdown,
  };

  Future<GisPretrialPreview> getGisPretrialPreview(
    int incidentId, {
    DateTime? deadline,
    bool includeBreakdown = true,
  }) async {
    final data = await _readGisPretrial<Map<String, dynamic>>(
      incidentId,
      _pretrialQuery(deadline, includeBreakdown),
    );
    return GisPretrialPreview.fromJson(data);
  }

  Future<List<GisPretrialAccount>> searchGisPretrialAccounts(
    int incidentId,
    String search,
  ) async {
    final data = await _readGisPretrial<Map<String, dynamic>>(incidentId, {
      'search': search.trim(),
    });
    return [
      for (final item in data['candidates'] as List? ?? const [])
        GisPretrialAccount.fromJson(item as Map<String, dynamic>),
    ];
  }

  Future<Uint8List> downloadGisPretrialPdfPreview(
    int incidentId, {
    DateTime? deadline,
    bool includeBreakdown = true,
  }) => _readGisPdf(
    incidentId,
    query: _pretrialQuery(deadline, includeBreakdown),
  );

  Future<Uint8List> downloadGisPretrialAttachment(
    int incidentId,
    int attachmentId,
    String? expectedSha256,
  ) async {
    if (expectedSha256 == null || expectedSha256.isEmpty) {
      throw StateError('Обновите карточку для проверки документа');
    }
    final bytes = await _readGisPdf(incidentId, attachmentId: attachmentId);
    if (sha256.convert(bytes).toString() != expectedSha256) {
      throw const FormatException('Контрольная сумма PDF не совпадает с сохранённой');
    }
    return bytes;
  }

  Future<Uint8List> _readGisPdf(
    int incidentId, {
    Map<String, dynamic>? query,
    int? attachmentId,
  }) async {
    try {
      final bytes = await _readGisPretrial<List<int>>(
        incidentId,
        query,
        attachmentId: attachmentId,
        pdf: true,
      );
      if (bytes.length < 5 || String.fromCharCodes(bytes, 0, 5) != '%PDF-') {
        throw const FormatException('Сервер не вернул PDF уведомления');
      }
      return bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    } on DioException catch (e) {
      // Пояснение ошибки API при запросе PDF тоже приходит как байты.
      final body = e.response?.data;
      if (body is List<int> && body.length < 65536) {
        try {
          final details = jsonDecode(utf8.decode(body));
          if (details is Map) {
            throw e.copyWith(
              response: Response<dynamic>(
                requestOptions: e.requestOptions,
                statusCode: e.response?.statusCode,
                data: details,
              ),
            );
          }
        } on FormatException {
          // Для не-JSON ответа сохраняем исходную ошибку.
        }
      }
      rethrow;
    }
  }

  Future<IncidentResponse> linkIncidentAccount(
    int incidentId,
    int? accountId, {
    String? ifUnmodifiedSince,
  }) => updateIncident(
    incidentId,
    IncidentUpdate(accountId: accountId, clearAccount: accountId == null),
    ifUnmodifiedSince: ifUnmodifiedSince,
  );

  /// Только подтверждённое пользователем событие. Переходы не ставим
  /// в офлайн-очередь и не выводим из статуса самого обращения.
  Future<IncidentResponse> confirmGisPretrial(
    int incidentId, {
    required String status,
    required DateTime eventDate,
    required String evidence,
    required String pdfSha256,
    required int debtNoticeId,
    String? ifUnmodifiedSince,
  }) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/incidents/$incidentId/gis-pretrial/confirm',
      data: {
        'status': status,
        'event_date': eventDate.toIso8601String().split('T').first,
        'evidence': evidence.trim(),
        'pdf_sha256': pdfSha256,
        'debt_notice_id': debtNoticeId,
      },
      options: Options(
        headers: {'If-Unmodified-Since': ?ifUnmodifiedSince},
        extra: const {offlineBypassExtraKey: true, offlineNoStoreExtraKey: true},
      ),
    );
    if (response.extra[offlineCacheExtraKey] == true || response.data == null) {
      throw StateError('Подтверждение требует связи с сервером');
    }
    final updated = IncidentResponse.fromJson(response.data!);
    if (updated.id != incidentId ||
        updated.gisAnswerPretrialDebtNoticeId != debtNoticeId ||
        updated.gisAnswerPretrialPdfSha256 != pdfSha256 ||
        updated.gisAnswerPretrialStatus != status) {
      throw const FormatException('Обновите карточку и проверьте статус уведомления');
    }
    _allIncidentsFlight.invalidate();
    await _syncRepository.upsertIncidents([updated]);
    return updated;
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
    String? startedAt,
  }) async {
    final payload = <String, dynamic>{
      'status': 'open',
      'started_at': startedAt ?? DateTime.now().toUtc().toIso8601String(),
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
    if (incident.id != id) throw const FormatException('Unexpected incident id');
    _syncRepository.invalidateSnapshot('incident');
    _allIncidentsFlight.invalidate();
    if (!isOfflineReplay) await _syncRepository.upsertIncidents([incident]);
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
    _syncRepository.invalidateSnapshot('incident');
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
        _syncRepository.invalidateSnapshot('incident');
        _allIncidentsFlight.invalidate();
        await _syncRepository.upsertIncidentPhotos(incidentId, [photoInfo]);
        debugPrint('[Service] Local DB updated with new photo (id=${photoInfo.id})');

        // 2. Дополнительно: перечитываем весь инцидент с бэкенда, чтобы
        //    получить актуальный список photos со всеми полями (url, thumbnail).
        //    Это гарантирует синхронизацию локальной БД с committed-состоянием сервера.
        try {
          final fullIncident = await getIncident(incidentId, requireServer: true);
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

  Future<void> deleteIncidentPhoto(int incidentId, int photoId, {String? idempotencyKey}) async {
    try {
      final deviceId = await _deviceIdService.getDeviceId();
      await _dio.delete(
        '/incidents/$incidentId/photos/$photoId',
        queryParameters: {'device_id': deviceId},
        options: offlineWriteOptions(idempotencyKey: idempotencyKey),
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
    _syncRepository.invalidateSnapshot('incident');
    _allIncidentsFlight.invalidate();
    await _syncRepository.deleteIncidentPhoto(photoId);
  }
}
