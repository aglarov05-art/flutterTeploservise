/// HTTP-клиент модуля приборов учёта (`/api/v1/meters/*`) и обмена с ГИС ЖКХ
/// (`/api/v1/meters/gis/*`).
///
/// Полностью совместим с Web (без IO-библиотек): загрузка файлов идёт через
/// [UploadFile.toMultipartFile], скачивание — через [Uint8List] и [FileExportHelper.exportBytes].
library;

import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:uuid/uuid.dart';

import '../models/action_log_models.dart';
import '../models/meter_models.dart';
import '../utils/offline_write.dart';
import '../utils/safe_filename.dart';
import '../utils/upload_file.dart';
import 'file_export_helper.dart';
import 'snapshot_pagination.dart';
import 'tenant_service.dart';

class MeterApiError {
  final String? code;
  final String message;
  final int? statusCode;

  const MeterApiError({
    this.code,
    required this.message,
    this.statusCode,
  });

  @override
  String toString() => message;
}

/// Извлекает человекочитаемую ошибку и доменный `code` из ответа `/meters/*`.
MeterApiError extractMeterError(Object error) {
  if (error is MeterApiError) return error;
  if (error is DioException) {
    final status = error.response?.statusCode;
    final data = error.response?.data;
    if (data is Map) {
      final detail = data['detail'];
      if (detail is Map) {
        final code = detail['code']?.toString();
        final msg = detail['message']?.toString() ?? detail.toString();
        return MeterApiError(code: code, message: msg, statusCode: status);
      }
      if (detail is String && detail.isNotEmpty) {
        return MeterApiError(message: detail, statusCode: status);
      }
      if (detail is List && detail.isNotEmpty) {
        final first = detail.first;
        if (first is Map && first['msg'] != null) {
          return MeterApiError(
            message: first['msg'].toString(),
            statusCode: status,
          );
        }
      }
    }
    return MeterApiError(
      message: error.message ?? 'Ошибка сети при обращении к серверу',
      statusCode: status,
    );
  }
  return MeterApiError(message: error.toString());
}

/// Извлекает имя файла из заголовка `Content-Disposition` (поддерживает RFC 5987
/// `filename*=UTF-8''...` без учёта регистра — Starlette шлёт `utf-8''`).
String? parseContentDispositionFilename(Headers headers) {
  final raw = headers.value('content-disposition');
  if (raw == null || raw.isEmpty) return null;

  final ext = RegExp(r"filename\*=UTF-8''([^;]+)", caseSensitive: false)
      .firstMatch(raw);
  if (ext != null) {
    try {
      return Uri.decodeComponent(ext.group(1)!.trim());
    } catch (_) {
      // Фоллбек на обычный filename=
    }
  }
  final plain = RegExp(r'filename="?([^";]+)"?').firstMatch(raw);
  return plain?.group(1)?.trim();
}

class MeterService {
  final Dio _dio;
  static const Uuid _uuid = Uuid();

  MeterService(this._dio);

  Options _idempotentOptions({
    String? idempotencyKey,
    Map<String, dynamic>? extraHeaders,
    Duration? receiveTimeout,
    Duration? sendTimeout,
  }) {
    return Options(
      headers: {
        'Idempotency-Key': idempotencyKey ?? _uuid.v4(),
        if (extraHeaders != null) ...extraHeaders,
      },
      receiveTimeout: receiveTimeout,
      sendTimeout: sendTimeout,
    );
  }

  // ─────────────────────────── Реестр, касса, KPI, справочники ───────────────────────────

  Future<List<Map<String, dynamic>>> listLocations() =>
      readDirectoryRows(_dio, '/locations/');

  // The forms use a dropdown only if the entire list fits one page.
  // A selected address outside the page is fetched by ID, never by scanning
  // an organisation's directory. Keep listLocations for full exports.
  static const locationMenuLimit = 150;
  static const bulkMenuLimit = 600;

  Future<List<Map<String, dynamic>>> pickerLocations(Iterable<int> selectedIds, {bool bulk = false}) async {
    final limit = bulk ? bulkMenuLimit : locationMenuLimit;
    final session = TenantService.sessionGeneration;
    void checkSession() {
      if (session != TenantService.sessionGeneration) throw StateError('Session changed during house selection');
    }
    final selected = selectedIds.toSet();
    final data = (await _dio.get('/locations/', queryParameters: {
      'directory': true, 'off_balance': 'exclude', 'skip': 0, 'after_id': 0, 'limit': limit,
    })).data;
    checkSession();
    final page = (data is Map ? data['items'] ?? data['locations'] : data) as List;
    final rows = page.take(limit).map((row) => Map<String, dynamic>.from(row as Map)).toList();
    if (rows.length < limit) return rows;
    selected.removeAll(rows.map((r) => r['id']).whereType<int>());
    for (final id in selected) {
      try {
        final response = await _dio.get('/locations/$id');
        checkSession();
        final row = response.data as Map;
        if (row['id'] != id) throw const FormatException('Unexpected saved_location id');
        if (row['is_off_balance'] != true) rows.add({'id': id, 'name': row['name']});
      } on DioException catch (e) {
        checkSession();
        if (!const {403, 404, 410}.contains(e.response?.statusCode)) rethrow;
      }
    }
    return rows;
  }

  Future<List<Map<String, dynamic>>> listLocationAccounts(int locationId) async {
    const limit = 500;
    final byId = <int, Map<String, dynamic>>{};
    for (var skip = 0; ; skip += limit) {
      final response = await _dio.get<dynamic>(
        '/accounts/',
        queryParameters: {
          'location_id': locationId,
          'skip': skip,
          'limit': limit,
        },
      );
      final data = response.data;
      final page = (data is Map ? data['items'] : data) as List;
      final before = byId.length;
      for (final row in page.whereType<Map>()) {
        final id = (row['id'] as num?)?.toInt();
        if (id != null) byId[id] = Map<String, dynamic>.from(row);
      }
      if (page.length < limit || byId.length == before) break;
    }
    return byId.values.toList();
  }

  Future<MeterListPage> listMeters({
    int? locationId,
    int? accountId,
    String? meterKind,
    String? scope, // ipu | odpu
    String? resource,
    String? status,
    String? verification, // ok | expiring | expired | unknown | due
    bool? hasGisNumber,
    String? gisSyncStatus,
    bool? gisArchivePending,
    bool? gisNeedsAction,
    String? query,
    String sortBy = 'id',
    String sortDir = 'desc',
    int limit = 50,
    int offset = 0,
  }) async {
    final resp = await _dio.get<Map<String, dynamic>>(
      '/meters/',
      queryParameters: {
        'location_id': ?locationId,
        'account_id': ?accountId,
        'meter_kind': ?meterKind,
        'scope': ?scope,
        'resource': ?resource,
        'status': ?status,
        'verification': ?verification,
        'has_gis_number': ?hasGisNumber,
        'gis_sync_status': ?gisSyncStatus,
        'gis_archive_pending': ?gisArchivePending,
        'gis_needs_action': ?gisNeedsAction,
        if (query != null && query.trim().isNotEmpty) 'q': query.trim(),
        'sort_by': sortBy,
        'sort_dir': sortDir,
        'limit': limit,
        'offset': offset,
      },
    );
    return MeterListPage.fromJson(resp.data ?? const {});
  }

  Future<MeterModel> getMeter(int meterId) async {
    final resp = await _dio.get<Map<String, dynamic>>('/meters/$meterId');
    return MeterModel.fromJson(resp.data ?? const {});
  }

  /// Последние записи журнала действий по конкретному ПУ (`GET /action-logs/`).
  Future<List<ActionLogEntry>> listMeterAuditLogs(
    int meterId, {
    int limit = 20,
  }) async {
    final resp = await _dio.get<dynamic>(
      '/action-logs/',
      queryParameters: {
        'entity_type': 'meter',
        'entity_id': meterId,
        'limit': limit,
      },
    );
    final raw = resp.data;
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((m) => ActionLogEntry.fromJson(Map<String, dynamic>.from(m)))
        .toList();
  }

  Future<AccountMetersSummary> getByAccount(
    int accountId, {
    bool includeArchived = false,
  }) async {
    final resp = await _dio.get<Map<String, dynamic>>(
      '/meters/by-account/$accountId',
      queryParameters: {
        if (includeArchived) 'include_archived': true,
      },
    );
    return AccountMetersSummary.fromJson(resp.data ?? const {});
  }

  Future<MeterStatsModel> getStats() async {
    final resp = await _dio.get<Map<String, dynamic>>('/meters/stats');
    return MeterStatsModel.fromJson(resp.data ?? const {});
  }

  Future<MeterListPage> getVerificationDue({
    bool includeExpired = true,
    int? daysAhead,
    int? locationId,
    int limit = 200,
    int offset = 0,
  }) async {
    final resp = await _dio.get<Map<String, dynamic>>(
      '/meters/verification-due',
      queryParameters: {
        'include_expired': includeExpired,
        'days_ahead': ?daysAhead,
        'location_id': ?locationId,
        'limit': limit,
        'offset': offset,
      },
    );
    return MeterListPage.fromJson(resp.data ?? const {});
  }

  Future<Map<String, dynamic>> getCatalog() async {
    final resp = await _dio.get<Map<String, dynamic>>('/meters/catalog');
    return resp.data ?? const {};
  }

  Future<MeterSettingsModel> getSettings() async {
    final resp = await _dio.get<Map<String, dynamic>>('/meters/settings');
    return MeterSettingsModel.fromJson(resp.data ?? const {});
  }

  Future<MeterSettingsModel> updateSettings(
    Map<String, dynamic> payload, {
    String? ifUnmodifiedSince,
  }) async {
    final resp = await _dio.put<Map<String, dynamic>>(
      '/meters/settings',
      options: offlineWriteOptions(ifUnmodifiedSince: ifUnmodifiedSince),
      data: payload,
    );
    return MeterSettingsModel.fromJson(resp.data ?? const {});
  }

  // ─────────────────────────── CRUD и жизненный цикл ПУ ───────────────────────────

  Future<MeterModel> createMeter(
    Map<String, dynamic> payload, {
    String? idempotencyKey,
  }) async {
    final resp = await _dio.post<Map<String, dynamic>>(
      '/meters/',
      data: payload,
      options: _idempotentOptions(idempotencyKey: idempotencyKey),
    );
    return MeterModel.fromJson(resp.data ?? const {});
  }

  Future<MeterModel> updateMeter(
    int meterId,
    Map<String, dynamic> payload, {
    String? ifUnmodifiedSince,
  }) async {
    final resp = await _dio.patch<Map<String, dynamic>>(
      '/meters/$meterId',
      data: payload,
      options: ifUnmodifiedSince != null
          ? Options(headers: {'If-Unmodified-Since': ifUnmodifiedSince})
          : null,
    );
    return MeterModel.fromJson(resp.data ?? const {});
  }

  Future<void> deleteMeter(int meterId) async {
    await _dio.delete<void>('/meters/$meterId');
  }

  Future<MeterVerifyResult> verifyMeter(
    int meterId, {
    required DateTime verificationDate,
    int? verificationIntervalYears,
    List<Map<String, dynamic>>? values,
    String? note,
    String? idempotencyKey,
  }) async {
    final resp = await _dio.post<Map<String, dynamic>>(
      '/meters/$meterId/verify',
      data: {
        'verification_date': MeterUiHelper.toIsoDate(verificationDate),
        'verification_interval_years': ?verificationIntervalYears,
        if (values != null && values.isNotEmpty) 'values': values,
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
      },
      options: _idempotentOptions(idempotencyKey: idempotencyKey),
    );
    return MeterVerifyResult.fromJson(resp.data ?? const {});
  }

  Future<MeterArchiveResult> archiveMeter(
    int meterId, {
    required DateTime archiveDate,
    String archiveReason = 'dismantled',
    List<Map<String, dynamic>>? finalValues,
    String? note,
    String? idempotencyKey,
  }) async {
    final resp = await _dio.post<Map<String, dynamic>>(
      '/meters/$meterId/archive',
      data: {
        'archive_date': MeterUiHelper.toIsoDate(archiveDate),
        'archive_reason': archiveReason,
        if (finalValues != null && finalValues.isNotEmpty)
          'final_values': finalValues,
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
      },
      options: _idempotentOptions(idempotencyKey: idempotencyKey),
    );
    return MeterArchiveResult.fromJson(resp.data ?? const {});
  }

  Future<MeterModel> restoreMeter(
    int meterId, {
    String? idempotencyKey,
  }) async {
    final resp = await _dio.post<Map<String, dynamic>>(
      '/meters/$meterId/restore',
      options: _idempotentOptions(idempotencyKey: idempotencyKey),
    );
    return MeterModel.fromJson(resp.data ?? const {});
  }

  Future<MeterReplaceResult> replaceMeter(
    int meterId,
    Map<String, dynamic> payload, {
    String? idempotencyKey,
  }) async {
    final resp = await _dio.post<Map<String, dynamic>>(
      '/meters/$meterId/replace',
      data: payload,
      options: _idempotentOptions(idempotencyKey: idempotencyKey),
    );
    return MeterReplaceResult.fromJson(resp.data ?? const {});
  }

  // ─────────────────────────── Показания, ведомость, баланс ───────────────────────────

  Future<List<MeterValueModel>> listValues(
    int meterId, {
    int? meterResourceId,
    bool includeInactive = false,
    int limit = 100,
    int offset = 0,
  }) async {
    final resp = await _dio.get<dynamic>(
      '/meters/$meterId/values',
      queryParameters: {
        'meter_resource_id': ?meterResourceId,
        if (includeInactive) 'include_inactive': true,
        'limit': limit,
        'offset': offset,
      },
    );
    final raw = resp.data;
    final list = raw is Map<String, dynamic>
        ? (raw['items'] as List<dynamic>? ?? const [])
        : (raw as List<dynamic>? ?? const []);
    return list
        .whereType<Map<String, dynamic>>()
        .map(MeterValueModel.fromJson)
        .toList();
  }

  Future<MeterValueModel> addValue(
    int meterId, {
    int? meterResourceId,
    String? resource,
    DateTime? period,
    DateTime? readingDate,
    String readingType = 'current',
    required String valueT1,
    String? valueT2,
    String? valueT3,
    bool isRollover = false,
    String? rolloverNote,
    int? digitCapacity,
    String source = 'api',
    String? note,
    String? idempotencyKey,
  }) async {
    final resp = await _dio.post<Map<String, dynamic>>(
      '/meters/$meterId/values',
      data: {
        'meter_resource_id': ?meterResourceId,
        'resource': ?resource,
        if (period != null) 'period': MeterUiHelper.toIsoDate(period),
        if (readingDate != null)
          'reading_date': MeterUiHelper.toIsoDate(readingDate),
        'reading_type': readingType,
        'value_t1': valueT1,
        if (valueT2 != null && valueT2.trim().isNotEmpty) 'value_t2': valueT2,
        if (valueT3 != null && valueT3.trim().isNotEmpty) 'value_t3': valueT3,
        'is_rollover': isRollover,
        if (rolloverNote != null && rolloverNote.trim().isNotEmpty)
          'rollover_note': rolloverNote.trim(),
        'digit_capacity': ?digitCapacity,
        'source': source,
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
      },
      options: _idempotentOptions(idempotencyKey: idempotencyKey),
    );
    return MeterValueModel.fromJson(resp.data ?? const {});
  }

  Future<MeterValuePreview> previewValue({
    required int meterId,
    int? meterResourceId,
    String? resource,
    DateTime? period,
    required DateTime readingDate,
    String readingType = 'current',
    required String valueT1,
    String? valueT2,
    String? valueT3,
    bool isRollover = false,
    int? digitCapacity,
  }) async {
    final resp = await _dio.post<Map<String, dynamic>>(
      '/meters/values/preview',
      data: {
        'meter_id': meterId,
        'meter_resource_id': ?meterResourceId,
        'resource': ?resource,
        if (period != null) 'period': MeterUiHelper.toIsoDate(period),
        'reading_date': MeterUiHelper.toIsoDate(readingDate),
        'reading_type': readingType,
        'value_t1': valueT1,
        if (valueT2 != null && valueT2.trim().isNotEmpty) 'value_t2': valueT2,
        if (valueT3 != null && valueT3.trim().isNotEmpty) 'value_t3': valueT3,
        'is_rollover': isRollover,
        'digit_capacity': ?digitCapacity,
      },
    );
    return MeterValuePreview.fromJson(resp.data ?? const {});
  }

  Future<MeterValueModel> cancelValue(
    int valueId, {
    String? idempotencyKey,
  }) async {
    final resp = await _dio.post<Map<String, dynamic>>(
      '/meters/values/$valueId/cancel',
      options: _idempotentOptions(idempotencyKey: idempotencyKey),
    );
    return MeterValueModel.fromJson(resp.data ?? const {});
  }

  Future<MeterBulkSheet> getBulkSheet({
    required int locationId,
    required DateTime period,
    String scope = 'ipu',
  }) async {
    final resp = await _dio.get<Map<String, dynamic>>(
      '/meters/bulk-sheet',
      queryParameters: {
        'location_id': locationId,
        'period': MeterUiHelper.toIsoDate(period),
        'scope': scope,
      },
    );
    return MeterBulkSheet.fromJson(resp.data ?? const {});
  }

  Future<MeterBulkSaveResult> saveBulkValues({
    required DateTime period,
    required DateTime readingDate,
    String readingType = 'current',
    String source = 'bulk',
    required List<Map<String, dynamic>> items,
    String? idempotencyKey,
  }) async {
    final resp = await _dio.post<Map<String, dynamic>>(
      '/meters/values/bulk',
      data: {
        'period': MeterUiHelper.toIsoDate(period),
        'reading_date': MeterUiHelper.toIsoDate(readingDate),
        'reading_type': readingType,
        'source': source,
        'items': items,
      },
      options: _idempotentOptions(
        idempotencyKey: idempotencyKey,
        receiveTimeout: const Duration(minutes: 2),
      ),
    );
    return MeterBulkSaveResult.fromJson(resp.data ?? const {});
  }

  Future<MeterHouseBalance> getBalance({
    required int locationId,
    required DateTime period,
  }) async {
    final resp = await _dio.get<Map<String, dynamic>>(
      '/meters/balance',
      queryParameters: {
        'location_id': locationId,
        'period': MeterUiHelper.toIsoDate(period),
      },
    );
    return MeterHouseBalance.fromJson(resp.data ?? const {});
  }

  // ─────────────────────────── Обмен с ГИС ЖКХ (/meters/gis/*) ───────────────────────────

  Future<MeterValidationReport> validateGis({
    required String mode, // info | readings_ipu | readings_odpu
    List<int>? locationIds,
    List<int>? meterIds,
    DateTime? period,
    bool includeUnexportedOnly = false,
  }) async {
    final resp = await _dio.post<Map<String, dynamic>>(
      '/meters/gis/validate',
      data: {
        'mode': mode,
        if (locationIds != null && locationIds.isNotEmpty)
          'location_ids': locationIds,
        if (meterIds != null && meterIds.isNotEmpty) 'meter_ids': meterIds,
        if (period != null) 'period': MeterUiHelper.toIsoDate(period),
        'include_unexported_only': includeUnexportedOnly,
      },
      options: Options(receiveTimeout: const Duration(minutes: 2)),
    );
    return MeterValidationReport.fromJson(resp.data ?? const {});
  }

  Future<MeterExportDownloadResult> exportGisInfo({
    List<int>? locationIds,
    List<int>? meterIds,
    bool onlyValid = true,
  }) {
    return _downloadExport(
      '/meters/gis/export/info',
      fallbackName: 'Сведения о ПУ ${fileTimeStamp()}.xlsx',
      query: {
        if (locationIds != null && locationIds.isNotEmpty)
          'location_ids': locationIds,
        if (meterIds != null && meterIds.isNotEmpty) 'meter_ids': meterIds,
        'only_valid': onlyValid,
      },
    );
  }

  Future<MeterExportDownloadResult> exportGisReadingsIpu({
    required DateTime period,
    List<int>? locationIds,
    List<int>? meterIds,
    bool includeUnexportedOnly = false,
    bool onlyValid = true,
  }) {
    return _downloadExport(
      '/meters/gis/export/readings-ipu',
      fallbackName: 'Показания ИПУ ${fileTimeStamp()}.xlsx',
      query: {
        'period': MeterUiHelper.toIsoDate(period),
        if (locationIds != null && locationIds.isNotEmpty)
          'location_ids': locationIds,
        if (meterIds != null && meterIds.isNotEmpty) 'meter_ids': meterIds,
        'include_unexported_only': includeUnexportedOnly,
        'only_valid': onlyValid,
      },
    );
  }

  Future<MeterExportDownloadResult> exportGisReadingsOdpu({
    required DateTime period,
    List<int>? locationIds,
    List<int>? meterIds,
    bool includeUnexportedOnly = false,
    bool onlyValid = true,
  }) {
    return _downloadExport(
      '/meters/gis/export/readings-odpu',
      fallbackName: 'Показания ОДПУ ${fileTimeStamp()}.xlsx',
      query: {
        'period': MeterUiHelper.toIsoDate(period),
        if (locationIds != null && locationIds.isNotEmpty)
          'location_ids': locationIds,
        if (meterIds != null && meterIds.isNotEmpty) 'meter_ids': meterIds,
        'include_unexported_only': includeUnexportedOnly,
        'only_valid': onlyValid,
      },
    );
  }

  Future<MeterExportDownloadResult> downloadGisBlank(String kind) {
    return _downloadExport(
      '/meters/gis/templates/$kind/blank',
      fallbackName: 'Шаблон ПУ $kind.xlsx',
    );
  }

  Future<MeterExportDownloadResult> _downloadExport(
    String path, {
    required String fallbackName,
    Map<String, dynamic>? query,
  }) async {
    final resp = await _dio.get<List<int>>(
      path,
      queryParameters: query,
      options: Options(
        responseType: ResponseType.bytes,
        receiveTimeout: const Duration(minutes: 3),
      ),
    );
    final fallback = resp.headers.value('content-type')?.split(';').first.trim() ==
            'application/zip'
        ? fallbackName.replaceFirst(RegExp(r'\.xlsx$'), '.zip')
        : fallbackName;
    final cleanName = safeFileName(
      parseContentDispositionFilename(resp.headers),
      fallback: fallback,
    );
    final mimeType = resp.headers.value('content-type') ??
        (cleanName.toLowerCase().endsWith('.zip')
            ? 'application/zip'
            : 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
    return MeterExportDownloadResult(
      bytes: Uint8List.fromList(resp.data ?? const []),
      fileName: cleanName,
      mimeType: mimeType,
      batchId: int.tryParse(resp.headers.value('x-export-batch-id') ?? ''),
      rowsCount: int.tryParse(resp.headers.value('x-export-rows') ?? '') ?? 0,
      filesCount: int.tryParse(resp.headers.value('x-export-files') ?? '') ?? 1,
    );
  }

  /// Сохраняет / скачивает выгруженный файл (Web: Blob, Desktop: Save As, Mobile: Share).
  Future<String?> saveExportToDevice(MeterExportDownloadResult result) {
    return FileExportHelper.exportBytes(
      bytes: result.bytes,
      fileName: result.fileName,
      mimeType: result.mimeType,
      subject: result.fileName,
    );
  }

  Future<MeterGisImportReport> importGis({
    required String kind, // info-result | readings-result | export-meters | export-readings | housing-objects
    required UploadFile file,
    bool dryRun = true,
    bool fillEmptyOnly = true,
  }) async {
    final form = FormData.fromMap({
      'file': await file.toMultipartFile(),
      'dry_run': dryRun,
      'fill_empty_only': fillEmptyOnly,
    });
    final resp = await _dio.post<Map<String, dynamic>>(
      '/meters/gis/import/$kind',
      data: form,
      queryParameters: {
        'dry_run': dryRun,
        'fill_empty_only': fillEmptyOnly,
      },
      options: Options(
        sendTimeout: const Duration(minutes: 3),
        receiveTimeout: const Duration(minutes: 3),
      ),
    );
    return MeterGisImportReport.fromJson(resp.data ?? const {});
  }

  Future<List<MeterGisBatchModel>> listGisBatches({
    String? kind,
    int limit = 50,
    int offset = 0,
  }) async {
    final resp = await _dio.get<Map<String, dynamic>>(
      '/meters/gis/batches',
      queryParameters: {
        'kind': ?kind,
        'limit': limit,
        'offset': offset,
      },
    );
    final items = resp.data?['items'] as List<dynamic>? ?? const [];
    return items
        .whereType<Map<String, dynamic>>()
        .map(MeterGisBatchModel.fromJson)
        .toList();
  }

  Future<List<MeterGisManualAction>> listGisManualActions({
    int? locationId,
  }) async {
    final resp = await _dio.get<Map<String, dynamic>>(
      '/meters/gis/manual-actions',
      queryParameters: {
        'location_id': ?locationId,
      },
    );
    final items = resp.data?['items'] as List<dynamic>? ?? const [];
    return items
        .whereType<Map<String, dynamic>>()
        .map(MeterGisManualAction.fromJson)
        .toList();
  }

  Future<List<MeterGisTemplateInfo>> listGisTemplates() async {
    final resp = await _dio.get<List<dynamic>>('/meters/gis/templates');
    return (resp.data ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(MeterGisTemplateInfo.fromJson)
        .toList();
  }
}
