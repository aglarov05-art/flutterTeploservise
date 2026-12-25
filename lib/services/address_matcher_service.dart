import 'package:universal_io/universal_io.dart';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/address_matcher_models.dart';
import '../utils/safe_filename.dart';
import 'base_api_service.dart';
import 'offline_cache_interceptor.dart';
import 'retry_interceptor.dart';

final addressMatcherServiceProvider = Provider<AddressMatcherService>((ref) {
  return AddressMatcherService(ref.watch(dioProvider));
});

/// Сервер ответил на запуск, но не подтвердил согласованные условия.
class PulseScopeNotConfirmed implements Exception {
  const PulseScopeNotConfirmed();
}

/// Клиент REST API модуля «Сравнение адресов» (/api/v1/address-matcher).
class AddressMatcherService {
  final Dio _dio;

  AddressMatcherService(this._dio);

  Future<MatcherTemplatesSummary> getTemplatesAndServerSummary() async {
    final resp = await _dio.get('/address-matcher/templates');
    return MatcherTemplatesSummary.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<InspectedFileInfo> uploadFile({
    String? filePath,
    List<int>? bytes,
    required String filename,
    void Function(int sent, int total)? onProgress,
  }) async {
    final MultipartFile multipart;
    if (filePath != null && filePath.isNotEmpty) {
      multipart = await MultipartFile.fromFile(filePath, filename: filename);
    } else if (bytes != null) {
      multipart = MultipartFile.fromBytes(bytes, filename: filename);
    } else {
      throw ArgumentError('Не передан файл для загрузки');
    }

    final form = FormData.fromMap({'file': multipart});
    final resp = await _dio.post(
      '/address-matcher/files/upload',
      data: form,
      onSendProgress: onProgress,
      options: Options(
        sendTimeout: const Duration(minutes: 5),
        receiveTimeout: const Duration(minutes: 5),
      ),
    );
    return InspectedFileInfo.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<InspectedFileInfo> inspectTemplate(String templateKey) async {
    final resp = await _dio.post(
      '/address-matcher/files/inspect-template',
      data: {'template_key': templateKey},
    );
    return InspectedFileInfo.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<ServerDbPreview> previewServerDb({
    String scope = 'all',
    int? boilerHouseId,
    String entity = 'houses',
  }) async {
    final resp = await _dio.get(
      '/address-matcher/server-db/preview',
      queryParameters: {
        'scope': scope,
        'entity': entity,
        'boiler_house_id': ?boilerHouseId,
      },
    );
    return ServerDbPreview.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<String> startComparison({
    required MatcherSideState source,
    required MatcherSideState reference,
    required Map<String, dynamic> config,
  }) async {
    final resp = await _dio.post(
      '/address-matcher/sessions/start',
      data: {
        'source': source.toApiJson(),
        'reference': reference.toApiJson(),
        'config': config,
      },
      options: Options(receiveTimeout: const Duration(minutes: 2)),
    );
    final data = (resp.data as Map).cast<String, dynamic>();
    return data['session_id'] as String;
  }

  Future<String> rerunSession({
    required String sessionId,
    required String matchMode,
  }) async {
    final resp = await _dio.post(
      '/address-matcher/sessions/$sessionId/rerun',
      data: {'match_mode': matchMode},
      options: Options(receiveTimeout: const Duration(minutes: 2)),
    );
    final data = (resp.data as Map).cast<String, dynamic>();
    return data['session_id'] as String;
  }

  Future<List<MatcherSessionInfo>> listSessions({int limit = 15}) async {
    final resp = await _dio.get(
      '/address-matcher/sessions',
      queryParameters: {'limit': limit},
      options: Options(extra: const {offlineNoStoreExtraKey: true}),
    );
    final data = (resp.data as Map).cast<String, dynamic>();
    return ((data['sessions'] as List?) ?? const [])
        .map((e) =>
            MatcherSessionInfo.fromJson((e as Map).cast<String, dynamic>()))
        .toList();
  }

  Future<MatcherSessionInfo> getSessionStatus(String sessionId) async {
    // Устаревший running скрывает завершение. Повторами управляет экран,
    // чтобы не умножать их на общие повторы Dio.
    final resp = await _dio.get(
      '/address-matcher/sessions/$sessionId/status',
      options: Options(
        receiveTimeout: const Duration(seconds: 12),
        extra: const {offlineNoStoreExtraKey: true, retrySkipExtraKey: true},
      ),
    );
    return MatcherSessionInfo.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<void> cancelSession(String sessionId) async {
    await _dio.post('/address-matcher/sessions/$sessionId/cancel');
  }

  Future<MatcherStats> reclassify({
    required String sessionId,
    required double autoThreshold,
    required double reviewThreshold,
    required double minMargin,
  }) async {
    final resp = await _dio.post(
      '/address-matcher/sessions/$sessionId/reclassify',
      data: {
        'auto_threshold': autoThreshold,
        'review_threshold': reviewThreshold,
        'min_margin': minMargin,
      },
    );
    final data = (resp.data as Map).cast<String, dynamic>();
    return MatcherStats.fromJson(
      (data['stats'] as Map?)?.cast<String, dynamic>() ?? const {},
    );
  }

  Future<MatcherItemsPage> getItems({
    required String sessionId,
    String status = 'all',
    String query = '',
    int offset = 0,
    int limit = 50,
    bool groupByStreet = false,
  }) async {
    final resp = await _dio.get(
      '/address-matcher/sessions/$sessionId/rows',
      queryParameters: {
        'status': status,
        if (query.isNotEmpty) 'q': query,
        'offset': offset,
        'limit': limit,
        if (groupByStreet) 'group_by_street': true,
      },
    );
    return MatcherItemsPage.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<Map<String, dynamic>> patchRow({
    required String sessionId,
    required int rowIndex,
    required String action,
    String? ifUnmodifiedSince,
    int? refIndex,
    String? customText,
    String? comment,
    bool applyToStreet = false,
    bool pulseConfirmation = false,
  }) async {
    final resp = await _dio.patch(
      '/address-matcher/sessions/$sessionId/rows/$rowIndex',
      options: Options(headers: {'If-Unmodified-Since': ?ifUnmodifiedSince}),
      data: {
        'action': action,
        'ref_index': ?refIndex,
        'custom_text': ?customText,
        'comment': ?comment,
        'apply_to_street': applyToStreet,
        if (pulseConfirmation) 'pulse_confirmation': true,
      },
    );
    return (resp.data as Map).cast<String, dynamic>();
  }

  Future<Map<String, dynamic>> bulkUpdateRows({
    required String sessionId,
    required List<int> rowIds,
    required String action,
    String? comment,
    bool saveStreetRule = true,
  }) async {
    final resp = await _dio.post(
      '/address-matcher/sessions/$sessionId/rows/bulk',
      data: {
        'row_ids': rowIds,
        'action': action,
        if (comment != null && comment.isNotEmpty) 'comment': comment,
        'save_street_rule': saveStreetRule,
      },
    );
    return (resp.data as Map).cast<String, dynamic>();
  }

  Future<Map<String, dynamic>> requeryRow({
    required String sessionId,
    required int rowIndex,
    required String queryText,
  }) async {
    final resp = await _dio.post(
      '/address-matcher/sessions/$sessionId/rows/$rowIndex/requery',
      data: {'query_text': queryText},
    );
    return (resp.data as Map).cast<String, dynamic>();
  }

  Future<Map<String, dynamic>> decideItem({
    required String sessionId,
    required int rowIndex,
    required String action, // 'select' | 'not_found' | 'skip'
    int? refIndex,
    bool applyToStreet = false,
  }) async {
    final mappedAction = const {
          'select': 'PICK_CANDIDATE',
          'not_found': 'MARK_NOT_FOUND',
          'skip': 'SKIPPED',
        }[action] ??
        action;
    return patchRow(
      sessionId: sessionId,
      rowIndex: rowIndex,
      action: mappedAction,
      refIndex: refIndex,
      applyToStreet: applyToStreet,
    );
  }

  Future<Map<String, dynamic>> undoDecision(String sessionId) async {
    final resp = await _dio.post('/address-matcher/sessions/$sessionId/undo');
    return (resp.data as Map).cast<String, dynamic>();
  }

  Future<Map<String, dynamic>> redoDecision(String sessionId) async {
    final resp = await _dio.post('/address-matcher/sessions/$sessionId/redo');
    return (resp.data as Map).cast<String, dynamic>();
  }

  Future<List<MatcherReferenceItem>> searchReference({
    required String sessionId,
    required String query,
    int limit = 30,
  }) async {
    final resp = await _dio.get(
      '/address-matcher/sessions/$sessionId/reference-search',
      queryParameters: {'q': query, 'limit': limit},
    );
    final data = (resp.data as Map).cast<String, dynamic>();
    return ((data['items'] as List?) ?? const [])
        .map((e) =>
            MatcherReferenceItem.fromJson((e as Map).cast<String, dynamic>()))
        .toList();
  }

  Future<MatcherUnmatchedReferencePage> getUnmatchedReference({
    required String sessionId,
    String query = '',
    int offset = 0,
    int limit = 50,
  }) async {
    final resp = await _dio.get(
      '/address-matcher/sessions/$sessionId/unmatched-reference',
      queryParameters: {
        if (query.isNotEmpty) 'q': query,
        'offset': offset,
        'limit': limit,
      },
    );
    return MatcherUnmatchedReferencePage.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Map<String, dynamic> _pulseParameters(
    String scope, int threshold, List<int>? rowIds,
  ) {
    if (scope == 'unresolved') {
      if (rowIds != null) {
        throw ArgumentError('Для проверки спорных и ненайденных не нужны номера строк');
      }
      return {'scope': 'unresolved'};
    }
    // Пустая или потерянная выборка не расширяет проверку до реестра.
    if (rowIds == null) {
      if (scope != 'below_100' && scope != 'disputed') {
        throw ArgumentError('Неизвестный режим или отсутствует выборка Pulse AI');
      }
      return {'scope': 'below_100', 'pulse_threshold': threshold};
    }
    final selected = rowIds.toSet();
    if (selected.isEmpty || selected.length > maxPulseSelectedRows ||
        selected.any((i) => i < 0 || i > 2147483647)) {
      throw ArgumentError('Некорректная выборка строк Pulse AI');
    }
    return {'row_ids': selected.toList()};
  }

  Future<EnrichmentEstimate> estimateEnrichment({
    required String sessionId,
    required String provider, // 'llm' | 'dadata' | 'pulse'
    String scope = 'disputed', // 'disputed' | 'below_100' | 'selected' | 'unresolved'
    int pulseThreshold = 100,
    List<int>? rowIds,
    String dadataMode = 'clean',
    String? llmBaseUrl,
    String? llmModel,
    int? llmBatchSize,
    int? maxApiCalls,
  }) async {
    final resp = await _dio.get(
      '/address-matcher/sessions/$sessionId/enrichment-estimate',
      options: Options(listFormat: ListFormat.multi),
      queryParameters: {
        'provider': provider,
        if (provider == 'pulse')
          ..._pulseParameters(scope, pulseThreshold, rowIds)
        else ...{
          'scope': scope,
          'dadata_mode': dadataMode,
          if (llmBaseUrl != null && llmBaseUrl.isNotEmpty)
            'llm_base_url': llmBaseUrl,
          if (llmModel != null && llmModel.isNotEmpty) 'llm_model': llmModel,
          'llm_batch_size': ?llmBatchSize,
        },
        'max_api_calls': ?maxApiCalls,
      },
    );
    return EnrichmentEstimate.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<Map<String, dynamic>> getLlmStatus() async {
    final resp = await _dio.get('/address-matcher/llm/status');
    return (resp.data as Map).cast<String, dynamic>();
  }

  Future<Map<String, dynamic>> testLlmConnection({
    String? llmBaseUrl,
    String? llmApiKey,
    String? llmModel,
  }) async {
    final resp = await _dio.post(
      '/address-matcher/llm/test',
      data: {
        if (llmBaseUrl != null && llmBaseUrl.isNotEmpty)
          'llm_base_url': llmBaseUrl,
        if (llmApiKey != null && llmApiKey.isNotEmpty) 'llm_api_key': llmApiKey,
        if (llmModel != null && llmModel.isNotEmpty) 'llm_model': llmModel,
      },
    );
    return (resp.data as Map).cast<String, dynamic>();
  }

  Future<Map<String, dynamic>> testDaDataConnection({
    String? dadataApiKey,
    String? dadataSecretKey,
    String dadataMode = 'clean',
  }) async {
    final resp = await _dio.post(
      '/address-matcher/dadata/test',
      data: {
        if (dadataApiKey != null && dadataApiKey.isNotEmpty)
          'dadata_api_key': dadataApiKey,
        if (dadataSecretKey != null && dadataSecretKey.isNotEmpty)
          'dadata_secret_key': dadataSecretKey,
        'dadata_mode': dadataMode,
      },
    );
    return (resp.data as Map).cast<String, dynamic>();
  }

  Future<void> startEnrichment({
    required String sessionId,
    required String provider,
    String scope = 'disputed',
    int pulseThreshold = 100,
    List<int>? rowIds,
    String? llmApiKey,
    String? llmBaseUrl,
    String? llmModel,
    int? llmBatchSize,
    String? dadataApiKey,
    String? dadataSecretKey,
    String? dadataMode,
    int? maxApiCalls,
  }) async {
    final response = await _dio.post(
      '/address-matcher/sessions/$sessionId/enrich',
      data: {
        'provider': provider,
        'confirmed': true,
        if (provider == 'pulse')
          ..._pulseParameters(scope, pulseThreshold, rowIds)
        else ...{
          'scope': scope,
          if (llmApiKey != null && llmApiKey.isNotEmpty) 'llm_api_key': llmApiKey,
          if (llmBaseUrl != null && llmBaseUrl.isNotEmpty)
            'llm_base_url': llmBaseUrl,
          if (llmModel != null && llmModel.isNotEmpty) 'llm_model': llmModel,
          'llm_batch_size': ?llmBatchSize,
          if (dadataApiKey != null && dadataApiKey.isNotEmpty)
            'dadata_api_key': dadataApiKey,
          'dadata_secret_key': ?dadataSecretKey,
          'dadata_mode': ?dadataMode,
        },
        'max_api_calls': ?maxApiCalls,
      },
    );
    if (provider == 'pulse' && scope == 'unresolved') {
      final ack = response.data;
      if (ack is! Map ||
          ack['provider'] != 'pulse' ||
          ack['scope'] != scope ||
          ack['row_ids'] != null) {
        throw const PulseScopeNotConfirmed();
      }
    }
  }

  Future<ExportSchemaData> getExportSchema(String sessionId) async {
    final resp = await _dio.get(
      '/address-matcher/sessions/$sessionId/export-schema',
    );
    return ExportSchemaData.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<ExportSchemaData> attachServerDbToSession(String sessionId) async {
    final resp = await _dio.post(
      '/address-matcher/sessions/$sessionId/attach-server-db',
    );
    return ExportSchemaData.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<({Uint8List bytes, String fileName})> exportXlsxWithConfigBytes({
    required String sessionId,
    required ExportConfigPayload config,
    void Function(int received, int total)? onReceiveProgress,
  }) async {
    final resp = await _dio.post<List<int>>(
      '/address-matcher/sessions/$sessionId/export.xlsx',
      data: config.toJson(),
      onReceiveProgress: onReceiveProgress,
      options: Options(
        responseType: ResponseType.bytes,
        sendTimeout: const Duration(minutes: 1),
        // Минимум 180 сек (300 сек) для генерации и скачивания больших отчётов
        receiveTimeout: const Duration(minutes: 5),
      ),
    );
    final name = safeFileName(
      _fileNameFrom(resp.headers) ??
          'comparison_result_${fileTimeStamp()}.xlsx',
      fallback: 'comparison_result_${fileTimeStamp()}.xlsx',
    );
    return (bytes: Uint8List.fromList(resp.data ?? const []), fileName: name);
  }

  Future<File> exportXlsxWithConfig({
    required String sessionId,
    required ExportConfigPayload config,
    void Function(int received, int total)? onReceiveProgress,
  }) async {
    final res = await exportXlsxWithConfigBytes(
      sessionId: sessionId,
      config: config,
      onReceiveProgress: onReceiveProgress,
    );
    final dir = await getTemporaryDirectory();
    await dir.create(recursive: true);
    final file = File(p.join(dir.path, res.fileName));
    await file.writeAsBytes(res.bytes);
    return file;
  }

  Future<({Uint8List bytes, String fileName})> exportXlsxBytes({
    required String sessionId,
    required bool colorHighlight,
    required bool includeSummary,
    bool? includeUnmatchedReference,
    List<String>? onlyStatuses,
    void Function(int received, int total)? onReceiveProgress,
  }) async {
    final resp = await _dio.get<List<int>>(
      '/address-matcher/sessions/$sessionId/export.xlsx',
      queryParameters: {
        'color_highlight': colorHighlight,
        'include_summary': includeSummary,
        'include_unmatched_reference': ?includeUnmatchedReference,
        if (onlyStatuses != null && onlyStatuses.isNotEmpty)
          'only_statuses': onlyStatuses.join(','),
      },
      onReceiveProgress: onReceiveProgress,
      options: Options(
        responseType: ResponseType.bytes,
        sendTimeout: const Duration(minutes: 1),
        // Минимум 180 сек (300 сек) для генерации и скачивания больших отчётов
        receiveTimeout: const Duration(minutes: 5),
      ),
    );
    final name = safeFileName(
      _fileNameFrom(resp.headers) ??
          'comparison_result_${fileTimeStamp()}.xlsx',
      fallback: 'comparison_result_${fileTimeStamp()}.xlsx',
    );
    return (bytes: Uint8List.fromList(resp.data ?? const []), fileName: name);
  }

  Future<File> exportXlsx({
    required String sessionId,
    required bool colorHighlight,
    required bool includeSummary,
    bool? includeUnmatchedReference,
    List<String>? onlyStatuses,
    void Function(int received, int total)? onReceiveProgress,
  }) async {
    final res = await exportXlsxBytes(
      sessionId: sessionId,
      colorHighlight: colorHighlight,
      includeSummary: includeSummary,
      includeUnmatchedReference: includeUnmatchedReference,
      onlyStatuses: onlyStatuses,
      onReceiveProgress: onReceiveProgress,
    );
    final dir = await getTemporaryDirectory();
    await dir.create(recursive: true);
    final file = File(p.join(dir.path, res.fileName));
    await file.writeAsBytes(res.bytes);
    return file;
  }

  Future<MatcherRulesData> getRules() async {
    final resp = await _dio.get('/address-matcher/rules');
    return MatcherRulesData.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<void> upsertAbbreviation(
    String abbr,
    String expansion, {
    String? ifUnmodifiedSince,
  }) async {
    await _dio.put(
      '/address-matcher/rules/abbreviations',
      options: Options(headers: {'If-Unmodified-Since': ?ifUnmodifiedSince}),
      data: {'abbr': abbr, 'expansion': expansion},
    );
  }

  Future<void> deleteAbbreviation(String abbr) async {
    await _dio.delete(
      '/address-matcher/rules/abbreviations/${Uri.encodeComponent(abbr)}',
    );
  }

  Future<void> deleteStreetRule(int ruleId) async {
    await _dio.delete('/address-matcher/rules/streets/$ruleId');
  }

  String? _fileNameFrom(Headers headers) {
    final raw = headers.value('content-disposition');
    if (raw == null) return null;
    final ext = RegExp(r"filename\*=UTF-8''([^;]+)", caseSensitive: false)
        .firstMatch(raw);
    if (ext != null) {
      try {
        return Uri.decodeComponent(ext.group(1)!.trim());
      } catch (_) {}
    }
    final plain = RegExp(r'filename="?([^";]+)"?').firstMatch(raw);
    return plain?.group(1)?.trim();
  }
}
