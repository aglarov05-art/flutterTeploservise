import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/legal_case_models.dart';
import 'base_api_service.dart';

/// Riverpod-провайдер API-сервиса судебно-претензионной воронки.
final legalCaseServiceProvider = Provider<LegalCaseService>((ref) {
  final dio = ref.watch(dioProvider);
  return LegalCaseService(dio);
});

/// Клиентский сервис `/api/v1/legal-cases` (100% совместим с Flutter Web: строго `Uint8List`).
class LegalCaseService {
  final Dio _dio;

  LegalCaseService(this._dio);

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

  /// `GET /api/v1/legal-cases/` — список дел с фильтрами и счётчиками воронки.
  Future<LegalCaseListResponse> getLegalCases({
    LegalCaseStage? stage,
    LegalRecoveryStatus? recoveryStatus,
    bool activeCourtDecisionOnly = false,
    int? locationId,
    String? search,
    int skip = 0,
    int limit = 200,
  }) async {
    final params = <String, dynamic>{
      'skip': skip,
      'limit': limit,
      if (stage != null) 'stage': stage.apiValue,
      if (recoveryStatus != null) 'recovery_status': recoveryStatus.apiValue,
      if (activeCourtDecisionOnly) 'active_court_decision_only': true,
      'location_id': ?locationId,
      if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
    };
    final resp = await _dio.get('/legal-cases/', queryParameters: params);
    final map = Map<String, dynamic>.from(resp.data as Map);
    return LegalCaseListResponse.fromJson(map);
  }

  /// `GET /api/v1/legal-cases/account/{account_id}` — карточка дела и история этапов.
  Future<LegalCaseDetail> getAccountLegalCase(int accountId) async {
    final resp = await _dio.get('/legal-cases/account/$accountId');
    final map = Map<String, dynamic>.from(resp.data as Map);
    return LegalCaseDetail.fromJson(map);
  }

  /// `PUT /api/v1/legal-cases/account/{account_id}` — смена этапа или статуса взыскания.
  /// Передаёт `If-Unmodified-Since` для `409 Conflict` / `LiveConflictGuard`.
  Future<LegalCaseDetail> updateAccountLegalCase(
    int accountId,
    Map<String, dynamic> payload, {
    String? ifUnmodifiedSince,
  }) async {
    final resp = await _dio.put(
      '/legal-cases/account/$accountId',
      data: payload,
      options: _concurrencyOptions(ifUnmodifiedSince),
    );
    final map = Map<String, dynamic>.from(resp.data as Map);
    return LegalCaseDetail.fromJson(map);
  }

  /// `POST /api/v1/legal-cases/account/{account_id}/new-cycle` — новый цикл взыскания (`cycle_number += 1`).
  Future<LegalCaseDetail> startNewCycle(
    int accountId, {
    Map<String, dynamic>? payload,
    String? ifUnmodifiedSince,
  }) async {
    final resp = await _dio.post(
      '/legal-cases/account/$accountId/new-cycle',
      data: payload ?? const <String, dynamic>{},
      options: _concurrencyOptions(ifUnmodifiedSince),
    );
    final map = Map<String, dynamic>.from(resp.data as Map);
    return LegalCaseDetail.fromJson(map);
  }

  /// `POST /api/v1/legal-cases/account/{account_id}/decision-file` — загрузка/замена файла решения суда.
  /// Работает строго через `MultipartFile.fromBytes` (совместимость с Web, Desktop, Mobile).
  Future<LegalCaseDetail> uploadDecisionFile(
    int accountId, {
    required Uint8List bytes,
    required String filename,
    ProgressCallback? onSendProgress,
    String? ifUnmodifiedSince,
  }) async {
    final formData = FormData.fromMap({
      'file': MultipartFile.fromBytes(bytes, filename: filename),
    });
    final resp = await _dio.post(
      '/legal-cases/account/$accountId/decision-file',
      data: formData,
      onSendProgress: onSendProgress,
      options: _concurrencyOptions(
        ifUnmodifiedSince,
        sendTimeout: const Duration(seconds: 120),
        receiveTimeout: const Duration(seconds: 90),
      ),
    );
    final map = Map<String, dynamic>.from(resp.data as Map);
    return LegalCaseDetail.fromJson(map);
  }

  /// `GET /api/v1/legal-cases/account/{account_id}/decision-file` — скачивание файла активного цикла.
  Future<LegalDecisionFileDownload> downloadDecisionFile(
    int accountId, {
    bool inline = false,
    String? fallbackFilename,
    String? fallbackMimeType,
  }) async {
    final resp = await _dio.get<List<int>>(
      '/legal-cases/account/$accountId/decision-file',
      queryParameters: {if (inline) 'inline': true},
      options: Options(
        responseType: ResponseType.bytes,
        receiveTimeout: const Duration(seconds: 90),
      ),
    );
    return _parseDownloadResponse(
      resp,
      fallbackFilename: fallbackFilename ?? 'court_decision_$accountId.pdf',
      fallbackMimeType: fallbackMimeType,
    );
  }

  /// `GET /api/v1/legal-cases/account/{account_id}/events/{event_id}/decision-file` —
  /// скачивание архивного файла решения суда из прошлого цикла.
  Future<LegalDecisionFileDownload> downloadEventArchivedDecisionFile(
    int eventId, {
    required int accountId,
    bool inline = false,
    String? fallbackFilename,
    String? fallbackMimeType,
  }) async {
    final resp = await _dio.get<List<int>>(
      '/legal-cases/account/$accountId/events/$eventId/decision-file',
      queryParameters: {if (inline) 'inline': true},
      options: Options(
        responseType: ResponseType.bytes,
        receiveTimeout: const Duration(seconds: 90),
      ),
    );
    return _parseDownloadResponse(
      resp,
      fallbackFilename: fallbackFilename ?? 'court_decision_archive_$eventId.pdf',
      fallbackMimeType: fallbackMimeType,
    );
  }

  /// `DELETE /api/v1/legal-cases/account/{account_id}/decision-file` — удаление файла активного цикла.
  Future<LegalCaseDetail> deleteDecisionFile(
    int accountId, {
    String? ifUnmodifiedSince,
  }) async {
    final resp = await _dio.delete(
      '/legal-cases/account/$accountId/decision-file',
      options: _concurrencyOptions(ifUnmodifiedSince),
    );
    final map = Map<String, dynamic>.from(resp.data as Map);
    return LegalCaseDetail.fromJson(map);
  }

  /// `POST /api/v1/legal-cases/bulk-stage` — массовая отметка Этапа 1 («Отправлено досудебное»).
  Future<Map<String, dynamic>> bulkMarkStage(
    List<int> accountIds, {
    String? pretrialSentDate,
    String? note,
  }) async {
    final resp = await _dio.post(
      '/legal-cases/bulk-stage',
      data: {
        'account_ids': accountIds,
        if (pretrialSentDate != null && pretrialSentDate.isNotEmpty)
          'pretrial_sent_date': pretrialSentDate,
        if (note != null && note.isNotEmpty) 'note': note,
      },
    );
    return Map<String, dynamic>.from(resp.data as Map);
  }

  LegalDecisionFileDownload _parseDownloadResponse(
    Response<List<int>> resp, {
    required String fallbackFilename,
    String? fallbackMimeType,
  }) {
    final rawBytes = resp.data ?? const <int>[];
    final bytes = rawBytes is Uint8List ? rawBytes : Uint8List.fromList(rawBytes);

    final contentDisp = resp.headers.value('content-disposition');
    final parsedName = parseFilenameFromContentDisposition(contentDisp) ?? fallbackFilename;

    final rawContentType = resp.headers.value('content-type');
    final cleanMime = (rawContentType != null && rawContentType.isNotEmpty)
        ? rawContentType.split(';').first.trim().toLowerCase()
        : (fallbackMimeType ?? 'application/octet-stream');

    return LegalDecisionFileDownload(
      bytes: bytes,
      filename: parsedName,
      mimeType: cleanMime,
    );
  }

  /// Извлекает имя файла из заголовка RFC 5987 (`filename*=UTF-8''...`) или `filename="..."`.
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
}
