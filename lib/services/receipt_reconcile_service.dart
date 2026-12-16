import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/receipt_reconcile_models.dart';
import 'base_api_service.dart';

/// Riverpod-провайдер API-сервиса сверки по чекам и диагностики аномалий.
final receiptReconcileServiceProvider = Provider<ReceiptReconcileService>((ref) {
  final dio = ref.watch(dioProvider);
  return ReceiptReconcileService(dio);
});

/// Клиентский сервис `/api/v1/receipt-reconcile/*` (100% Web-safe: строго `Uint8List`).
class ReceiptReconcileService {
  final Dio _dio;

  ReceiptReconcileService(this._dio);

  Options _concurrencyOptions(
    String? ifUnmodifiedSince, {
    Duration? sendTimeout,
    Duration? receiveTimeout,
    ResponseType? responseType,
  }) {
    final headers = <String, dynamic>{};
    if (ifUnmodifiedSince != null && ifUnmodifiedSince.isNotEmpty) {
      headers['If-Unmodified-Since'] = ifUnmodifiedSince;
    }
    return Options(
      headers: headers.isEmpty ? null : headers,
      sendTimeout: sendTimeout,
      receiveTimeout: receiveTimeout,
      responseType: responseType,
    );
  }

  /// `GET /api/v1/receipt-reconcile/diagnostics` — диагностика 5 классов аномалий организации.
  Future<OrgDiagnosticsReport> getDiagnostics({
    int? locationId,
    String? periodDate,
    String? anomalyType,
  }) async {
    final params = <String, dynamic>{
      'location_id': ?locationId,
      if (periodDate != null && periodDate.trim().isNotEmpty)
        'period_date': periodDate.trim(),
      if (anomalyType != null && anomalyType.trim().isNotEmpty)
        'anomaly_type': anomalyType.trim(),
    };
    final resp = await _dio.get(
      '/receipt-reconcile/diagnostics',
      queryParameters: params,
    );
    return OrgDiagnosticsReport.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  /// `POST /api/v1/receipt-reconcile/scan` — загрузка и OCR/QR-распознавание 1..N сканов.
  /// Работает строго через `MultipartFile.fromBytes` (100% совместимо с Web, Desktop, Mobile).
  Future<ReceiptScanResponse> scanReceipts({
    required List<({Uint8List bytes, String filename})> files,
    int? accountId,
    String? note,
    ProgressCallback? onSendProgress,
  }) async {
    final formData = FormData();
    if (accountId != null) {
      formData.fields.add(MapEntry('account_id', accountId.toString()));
    }
    if (note != null && note.trim().isNotEmpty) {
      formData.fields.add(MapEntry('note', note.trim()));
    }
    for (final file in files) {
      formData.files.add(
        MapEntry(
          'files',
          MultipartFile.fromBytes(file.bytes, filename: file.filename),
        ),
      );
    }

    final resp = await _dio.post(
      '/receipt-reconcile/scan',
      data: formData,
      onSendProgress: onSendProgress,
      options: Options(
        sendTimeout: const Duration(seconds: 180),
        receiveTimeout: const Duration(seconds: 180),
      ),
    );
    return ReceiptScanResponse.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  /// `GET /api/v1/receipt-reconcile/batches` — список пакетов сверки организации.
  Future<ReceiptReconcileBatchListResponse> getBatches({
    String? status,
    int limit = 30,
    int offset = 0,
  }) async {
    final params = <String, dynamic>{
      'limit': limit,
      'offset': offset,
      if (status != null && status.trim().isNotEmpty) 'status': status.trim(),
    };
    final resp = await _dio.get(
      '/receipt-reconcile/batches',
      queryParameters: params,
    );
    return ReceiptReconcileBatchListResponse.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  /// `GET /api/v1/receipt-reconcile/items` — список элементов сверки с фильтрами.
  Future<ReceiptReconcileItemListResponse> getItems({
    int? batchId,
    int? accountId,
    String? status,
    int limit = 50,
    int offset = 0,
  }) async {
    final params = <String, dynamic>{
      'limit': limit,
      'offset': offset,
      'batch_id': ?batchId,
      'account_id': ?accountId,
      if (status != null && status.trim().isNotEmpty) 'status': status.trim(),
    };
    final resp = await _dio.get(
      '/receipt-reconcile/items',
      queryParameters: params,
    );
    return ReceiptReconcileItemListResponse.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  /// `GET /api/v1/receipt-reconcile/items/{item_id}` — детальная карточка элемента сверки.
  Future<ReceiptReconcileItemModel> getItem(int itemId) async {
    final resp = await _dio.get('/receipt-reconcile/items/$itemId');
    return ReceiptReconcileItemModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  /// `POST /api/v1/receipt-reconcile/items/{item_id}/preview` — пересчёт Diff-превью с правками.
  Future<ReceiptPreviewResponse> previewItem(
    int itemId, {
    Map<String, dynamic>? editedPayload,
    String? roundingMode,
  }) async {
    final body = <String, dynamic>{
      'edited_payload': ?editedPayload,
      if (roundingMode != null && roundingMode.isNotEmpty)
        'rounding_mode': roundingMode,
    };
    final resp = await _dio.post(
      '/receipt-reconcile/items/$itemId/preview',
      data: body,
    );
    return ReceiptPreviewResponse.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  /// `POST /api/v1/receipt-reconcile/items/{item_id}/apply` — атомарное применение сверки.
  /// Передаёт заголовок `If-Unmodified-Since` для защиты от гонки (`409 Conflict`).
  Future<ReceiptApplyResponse> applyItem(
    int itemId, {
    Map<String, dynamic>? editedPayload,
    String? roundingMode,
    String? ifUnmodifiedSince,
  }) async {
    final body = <String, dynamic>{
      'edited_payload': ?editedPayload,
      if (roundingMode != null && roundingMode.isNotEmpty)
        'rounding_mode': roundingMode,
    };
    final resp = await _dio.post(
      '/receipt-reconcile/items/$itemId/apply',
      data: body.isEmpty ? null : body,
      options: _concurrencyOptions(
        ifUnmodifiedSince,
        receiveTimeout: const Duration(seconds: 90),
      ),
    );
    return ReceiptApplyResponse.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  /// `POST /api/v1/receipt-reconcile/batches/{batch_id}/apply` — пакетное применение готовых чеков.
  Future<ReceiptBatchApplyResponse> applyBatch(int batchId) async {
    final resp = await _dio.post(
      '/receipt-reconcile/batches/$batchId/apply',
      options: Options(receiveTimeout: const Duration(seconds: 180)),
    );
    return ReceiptBatchApplyResponse.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  /// `POST /api/v1/receipt-reconcile/items/{item_id}/undo` — атомарный откат сверки.
  /// Передаёт `If-Unmodified-Since` для защиты от конфликта (`409 Conflict`).
  Future<ReceiptUndoResponse> undoItem(
    int itemId, {
    String? ifUnmodifiedSince,
    String? reason,
  }) async {
    final resp = await _dio.post(
      '/receipt-reconcile/items/$itemId/undo',
      data: reason == null || reason.trim().isEmpty ? null : {'reason': reason.trim()},
      options: _concurrencyOptions(
        ifUnmodifiedSince,
        receiveTimeout: const Duration(seconds: 90),
      ),
    );
    return ReceiptUndoResponse.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  /// `GET /api/v1/receipt-reconcile/items/{item_id}/file` — скачивание приватного скана чека.
  Future<ReceiptFileDownload> downloadItemFile(
    int itemId, {
    bool inline = true,
    String? fallbackFilename,
    String? fallbackMimeType,
  }) async {
    final resp = await _dio.get<List<int>>(
      '/receipt-reconcile/items/$itemId/file',
      queryParameters: {'inline': inline},
      options: Options(
        responseType: ResponseType.bytes,
        receiveTimeout: const Duration(seconds: 90),
      ),
    );
    final rawBytes = resp.data ?? const <int>[];
    final bytes =
        rawBytes is Uint8List ? rawBytes : Uint8List.fromList(rawBytes);

    final contentDisp = resp.headers.value('content-disposition');
    final parsedName = parseFilenameFromContentDisposition(contentDisp) ??
        fallbackFilename ??
        'receipt_$itemId.jpg';

    final rawContentType = resp.headers.value('content-type');
    final cleanMime = (rawContentType != null && rawContentType.isNotEmpty)
        ? rawContentType.split(';').first.trim().toLowerCase()
        : (fallbackMimeType ?? 'image/jpeg');

    return ReceiptFileDownload(
      bytes: bytes,
      filename: parsedName,
      mimeType: cleanMime,
    );
  }

  /// `POST /api/v1/receipt-reconcile/org-period-shift/preview` — dry-run сдвига периода (ADMIN).
  Future<OrgPeriodShiftPreview> previewOrgPeriodShift({
    required String fromPeriodDate,
    required String toPeriodDate,
    int? locationId,
    bool deactivateBundledTariffs = false,
    bool rebuildBackfill = true,
  }) async {
    final resp = await _dio.post(
      '/receipt-reconcile/org-period-shift/preview',
      data: {
        'from_period_date': fromPeriodDate,
        'to_period_date': toPeriodDate,
        'location_id': ?locationId,
        'deactivate_bundled_tariffs': deactivateBundledTariffs,
        'rebuild_backfill': rebuildBackfill,
      },
    );
    return OrgPeriodShiftPreview.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  /// `POST /api/v1/receipt-reconcile/org-period-shift/apply` — атомарный сдвиг периода по confirm_token (ADMIN).
  Future<OrgPeriodShiftResult> applyOrgPeriodShift({
    required String fromPeriodDate,
    required String toPeriodDate,
    required String confirmToken,
    int? locationId,
    bool deactivateBundledTariffs = false,
    bool rebuildBackfill = true,
  }) async {
    final resp = await _dio.post(
      '/receipt-reconcile/org-period-shift/apply',
      data: {
        'from_period_date': fromPeriodDate,
        'to_period_date': toPeriodDate,
        'confirm_token': confirmToken,
        'location_id': ?locationId,
        'deactivate_bundled_tariffs': deactivateBundledTariffs,
        'rebuild_backfill': rebuildBackfill,
      },
      options: Options(receiveTimeout: const Duration(seconds: 180)),
    );
    return OrgPeriodShiftResult.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  /// Извлекает имя файла из RFC 5987 (`filename*=UTF-8''...`) или `filename="..."`.
  static String? parseFilenameFromContentDisposition(String? header) {
    if (header == null || header.trim().isEmpty) return null;
    final starMatch = RegExp(
      r"filename\*\s*=\s*(?:UTF-8|utf-8)''([^;\r\n]+)",
      caseSensitive: false,
    ).firstMatch(header);
    if (starMatch != null) {
      final encoded = starMatch.group(1)?.trim();
      if (encoded != null && encoded.isNotEmpty) {
        try {
          return Uri.decodeComponent(encoded);
        } catch (_) {
          return encoded;
        }
      }
    }
    final plainMatch = RegExp(
      r'filename\s*=\s*"([^"]+)"|filename\s*=\s*([^;\r\n]+)',
      caseSensitive: false,
    ).firstMatch(header);
    if (plainMatch != null) {
      final raw = (plainMatch.group(1) ?? plainMatch.group(2))?.trim();
      if (raw != null && raw.isNotEmpty) return raw;
    }
    return null;
  }

  /// Возвращает понятный текст ошибки API (включая detail из 400/403/409).
  static String extractErrorMessage(Object error) {
    if (error is DioException) {
      final data = error.response?.data;
      if (data is Map) {
        final detail = data['detail'];
        if (detail is String && detail.trim().isNotEmpty) {
          return detail.trim();
        }
        if (detail is Map && detail['message'] is String) {
          return (detail['message'] as String).trim();
        }
        if (data['message'] is String &&
            (data['message'] as String).trim().isNotEmpty) {
          return (data['message'] as String).trim();
        }
      } else if (data is String && data.trim().isNotEmpty) {
        return data.trim();
      }
      if (error.message != null && error.message!.trim().isNotEmpty) {
        return error.message!.trim();
      }
    }
    return '$error';
  }

  /// Проверяет, является ли ошибка HTTP `409 Conflict`.
  static bool isConflictError(Object error) {
    return error is DioException && error.response?.statusCode == 409;
  }
}
