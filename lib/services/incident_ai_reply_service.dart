import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb, listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../models/ai_analytics.dart';
import '../models/ai_report.dart';
import '../models/incident_ai_reply.dart';
import '../models/location_models.dart' show HouseBuildingKind;
import '../utils/pulse_ai.dart';
import 'base_api_service.dart';
import 'offline_cache_interceptor.dart';
import 'realtime_transport.dart' show httpOnlyExtraKey;
import 'retry_interceptor.dart';
import 'tenant_service.dart';

final incidentAiReplyServiceProvider = Provider<IncidentAiReplyService>(
  (ref) => IncidentAiReplyService(ref.watch(dioProvider)),
);

/// Один и тот же идентификатор может принадлежать инциденту и диалогу.
/// История, проверка Google и закрытие всегда используют путь своего канала.
final class AiReplyTarget {
  AiReplyTarget.incident(int id) : _path = '/incidents/$id';
  AiReplyTarget.whatsapp(int id) : _path = '/whatsapp/dialogs/$id';

  final String _path;
}

/// Однократное предложение сервера открыть черновик ГИС для ручной правки.
/// В виджет и журнал ошибок не передаём содержимое токена.
final class IncidentDraftReview implements Exception {
  IncidentDraftReview._(this._path, this._token, this.message);

  final String _path;
  final String _token;
  final String _requestId = const Uuid().v4();
  final String message;
}

/// Общение только с сервером организации. Получение текста не сохраняет
/// ответ, не отправляет комментарий и не попадает в отложенные операции.
class IncidentAiReplyService {
  const IncidentAiReplyService(this._dio);
  final Dio _dio;

  Options _options({
    String? verificationId,
    String? requestId,
    bool manualWait = false,
    bool draftReview = false,
  }) => Options(
    // В веб-адаптере Dio общий лимит XHR равен connectTimeout + receiveTimeout.
    // На остальных платформах сохраняем лимит установки соединения.
    connectTimeout: manualWait && kIsWeb ? Duration.zero : null,
    receiveTimeout: manualWait ? Duration.zero : const Duration(seconds: 70),
    // Оставляем запрос в HTTP. Данные черновика не должны попадать
    // в журнал команд WebSocket и в локальный кэш приложения.
    headers: {
      'Cache-Control': 'no-store',
      if (manualWait) 'X-AI-Wait': 'manual',
      if (draftReview) 'X-Pulse-Draft-Review': '1',
      'X-AI-Verification': ?verificationId,
      'X-AI-Request-ID': ?requestId,
    },
    extra: const {
      offlineBypassExtraKey: true,
      offlineNoStoreExtraKey: true,
      offlineSkipFallbackExtraKey: true,
      retrySkipExtraKey: true,
    },
  );

  Future<IncidentAiSettings> getProviders(
    CancelToken cancelToken, {
    bool whatsapp = false,
  }) async {
    final path = whatsapp
        ? '/whatsapp/ai/providers'
        : '/incidents/ai/providers';
    Future<Response<Map<String, dynamic>>> fetch() =>
        _dio.get<Map<String, dynamic>>(
          path,
          options: _options()
            ..connectTimeout = const Duration(seconds: 10)
            ..receiveTimeout = const Duration(seconds: 10),
          cancelToken: cancelToken,
        );

    final Response<Map<String, dynamic>> response;
    try {
      response = await fetch();
    } on DioException catch (error) {
      // The settings endpoint is read-only. Do not retry generation, access
      // errors, cancellation, or decoding an invalid settings response.
      if (cancelToken.isCancelled || !_retryableProviderSettings(error)) {
        rethrow;
      }
      return IncidentAiSettings.fromJson((await fetch()).data!);
    }
    return IncidentAiSettings.fromJson(response.data!);
  }

  static final _basic = RegExp(r'^Basic[ \t]+', caseSensitive: false);
  static final _base64Key = RegExp(r'^[a-zA-Z0-9+/]+={0,2}$');

  static String? normalizeGigachatKey(String? value) {
    final key = (value ?? '').trim().replaceFirst(_basic, '');
    if (key.length < 16 || key.length > 512 || !_base64Key.hasMatch(key)) {
      return null;
    }
    try {
      final bytes = base64Decode(base64.normalize(key));
      final colon = bytes.indexOf(0x3a);
      if (colon < 1 ||
          colon == bytes.length - 1 ||
          bytes.any((c) => c < 33 || c > 126)) {
        return null;
      }
      return base64Encode(bytes);
    } on FormatException {
      return null;
    }
  }

  Future<IncidentAiSettings> saveSettings(
    IncidentAiSettings settings,
    CancelToken cancelToken, {
    String? groqApiKey,
    String? gigachatAuthKey,
  }) async {
    // Ключ передаём только при явном изменении. Пустая строка удаляет ключ.
    final body = settings.toJson();
    if (gigachatAuthKey != null) {
      final key = gigachatAuthKey.isEmpty
          ? ''
          : normalizeGigachatKey(gigachatAuthKey);
      if (settings.gigachatKeyConfigured == null || key == null) {
        throw const FormatException();
      }
      body['gigachat_auth_key'] = key;
    }
    if (groqApiKey != null) body['groq_api_key'] = groqApiKey;
    try {
      final response = await _dio.put<Map<String, dynamic>>(
        '/incidents/ai/settings',
        data: body,
        options: _options(),
        cancelToken: cancelToken,
      );
      final updated = IncidentAiSettings.fromJson(response.data!);
      if (gigachatAuthKey != null &&
          updated.gigachatKeyConfigured != gigachatAuthKey.isNotEmpty) {
        throw const FormatException();
      }
      return updated;
    } on DioException catch (error) {
      // Ошибки валидации могут содержать введённые данные.
      if (groqApiKey != null || gigachatAuthKey != null) {
        error.response?.data = null;
      }
      rethrow;
    } finally {
      body.remove('groq_api_key');
      body.remove('gigachat_auth_key');
    }
  }

  Future<IncidentAiDraft> generate({
    required int incidentId,
    required IncidentAiEngine? provider,
    required IncidentAiTone tone,
    required String extraInstruction,
    required bool forceRegenerate,
    required CancelToken cancelToken,
    String? letterRequestId,
    bool aiMode = true,
    bool gis = false,
    void Function(IncidentAiVerificationFrame?)? onVerification,
  }) {
    // Данные карточки и настройки модели берёт сервер. Черновик оператора,
    // реквизиты обращения и текст переписки с устройства не пересылаются.
    return _generate(
      AiReplyTarget.incident(incidentId),
      endpoint: letterRequestId == null
          ? 'ai-draft-reply'
          : 'ai-letter/sessions',
      requestId: letterRequestId,
      draftReview:
          gis &&
          letterRequestId != null &&
          aiMode &&
          tone == IncidentAiTone.official,
      data: {
        if (letterRequestId != null) 'ai_mode': aiMode,
        'provider': provider?.id,
        'model': null,
        'tone': tone.id,
        'extra_instruction': extraInstruction.trim(),
        'source_text': null,
        'force_regenerate': forceRegenerate,
      },
      onVerification: onVerification,
      cancelToken: cancelToken,
    );
  }

  Future<IncidentAiDraft> generateFromNotes({
    required int incidentId,
    required String notes,
    required bool allowUserOverride,
    bool gis = false,
    required String requestId,
    required CancelToken cancelToken,
    required void Function(IncidentAiVerificationFrame?) onVerification,
  }) async {
    final draft = await _generate(
      AiReplyTarget.incident(incidentId),
      endpoint: 'ai-letter/sessions',
      draftReview: gis,
      requestId: requestId,
      data: {
        'provider': allowUserOverride ? IncidentAiEngine.browser.id : null,
        'tone': IncidentAiTone.official.id,
        'ai_mode': true,
        'director_notes': notes.trim(),
      },
      cancelToken: cancelToken,
      onVerification: onVerification,
    );
    final browserFallback =
        draft.providerUsed == IncidentAiEngine.groq.id &&
        draft.fallbackFrom == IncidentAiEngine.browser.id;
    if (draft.letter == null ||
        (draft.providerUsed != IncidentAiEngine.browser.id && !browserFallback)) {
      throw const FormatException();
    }
    return draft;
  }

  Future<IncidentAiDraft> refineLetter({
    required AiReplyTarget target,
    required IncidentAiLetter letter,
    required String instruction,
    required String currentLetterText,
    int? paragraphIndex,
    required bool aiMode,
    bool gis = false,
    required String requestId,
    required CancelToken cancelToken,
    required void Function(IncidentAiVerificationFrame?) onVerification,
  }) async {
    if (!letter.canRefine ||
        (letter.requiresAiMode && !aiMode) ||
        (paragraphIndex != null &&
            (!letter.canRefineParagraph || paragraphIndex < 1))) {
      throw const FormatException();
    }
    final draft = await _generate(
      target,
      endpoint: 'ai-letter/sessions/${letter.id}/refine',
      draftReview:
          gis &&
          aiMode &&
          letter.tone == IncidentAiTone.official &&
          target._path.startsWith('/incidents/'),
      requestId: requestId,
      data: {
        'ai_mode': aiMode,
        'instruction': instruction.trim(),
        'current_letter_text': currentLetterText,
        'paragraph_index': ?paragraphIndex,
        'expected_version': letter.history.last.version,
      },
      cancelToken: cancelToken,
      onVerification: onVerification,
    );
    if (draft.letter?.id != letter.id ||
        draft.letter!.pulseAssistant != letter.pulseAssistant ||
        (letter.draftOnly && !draft.letter!.draftOnly) ||
        draft.letter!.history.length <= letter.history.length) {
      throw const FormatException();
    }
    return draft;
  }

  Future<IncidentAiDraft> openReviewDraft({
    required int incidentId,
    required IncidentDraftReview review,
    required CancelToken cancelToken,
    required void Function(IncidentAiVerificationFrame?) onVerification,
  }) async {
    if (review._path != AiReplyTarget.incident(incidentId)._path) {
      throw const FormatException();
    }
    final body = <String, dynamic>{'token': review._token};
    try {
      final result = await _postAi(
        review._path,
        endpoint: 'ai-letter/sessions/override',
        requestId: review._requestId,
        data: body,
        cancelToken: cancelToken,
        onVerification: onVerification,
      );
      final draft = IncidentAiDraft.fromJson(result);
      if (draft.letter?.draftOnly != true ||
          draft.letter!.pulseAssistant ||
          result['can_refine'] != false) {
        throw const FormatException();
      }
      return draft;
    } on DioException catch (error) {
      // Не показываем возможное эхо поля из ошибки валидации.
      final data = error.response?.data;
      if (data is Map && data['detail'].toString().contains(review._token)) {
        error.response?.data = null;
      }
      rethrow;
    } finally {
      body.clear();
    }
  }

  Future<IncidentAiDraft> getLetter(
    AiReplyTarget target,
    String sessionId,
    CancelToken token,
  ) async {
    final response = await _dio.get<Map<String, dynamic>>(
      '${target._path}/ai-letter/sessions/$sessionId',
      options: _options(),
      cancelToken: token,
    );
    final draft = IncidentAiDraft.fromJson(response.data!);
    if (draft.letter?.id != sessionId) throw const FormatException();
    return draft;
  }

  Future<void> closeLetter(AiReplyTarget target, String sessionId) async {
    try {
      await _dio.post<void>(
        '${target._path}/ai-letter/sessions/$sessionId/close',
        options: _options()..receiveTimeout = const Duration(seconds: 8),
      );
    } on DioException {
      // При потере сети вкладку закроет сервер по TTL.
    }
  }

  Future<IncidentAiDraft> generateWhatsapp({
    required int conversationId,
    required int messageId,
    required IncidentAiEngine? provider,
    required String extraInstruction,
    required bool forceRegenerate,
    required CancelToken cancelToken,
    String? letterRequestId,
    bool aiMode = true,
    bool pulseAssistant = false,
    void Function(IncidentAiVerificationFrame?)? onVerification,
  }) async {
    if (pulseAssistant &&
        (letterRequestId == null ||
            !aiMode ||
            (provider != null && provider != IncidentAiEngine.browser))) {
      throw const FormatException();
    }
    // Текст сообщения и контекст диалога сервер находит по идентификаторам.
    final draft = await _generate(
      AiReplyTarget.whatsapp(conversationId),
      endpoint: letterRequestId == null
          ? 'ai-draft-reply'
          : 'ai-letter/sessions',
      requestId: letterRequestId,
      data: {
        if (letterRequestId != null) 'ai_mode': aiMode,
        if (pulseAssistant) 'pulse_assistant': true,
        'message_id': messageId,
        'provider': provider?.id,
        'extra_instruction': extraInstruction.trim(),
        'force_regenerate': forceRegenerate,
      },
      onVerification: onVerification,
      cancelToken: cancelToken,
    );
    if (pulseAssistant && draft.letter?.pulseAssistant != true) {
      throw const FormatException();
    }
    return draft;
  }

  Future<AiAnalyticsCatalog> analyticsCatalog(
    CancelToken token, {
    bool allOrganizations = false,
  }) async {
    if (allOrganizations && !TenantService.isSuperadmin) {
      throw const FormatException();
    }
    final response = await _dio.get<Map<String, dynamic>>(
      '/ai-reports/catalog',
      queryParameters: {if (allOrganizations) 'all_organizations': true},
      options: _options(),
      cancelToken: token,
    );
    final catalog = AiAnalyticsCatalog.fromJson(response.data!);
    if (catalog.allOrganizations != allOrganizations ||
        (allOrganizations && !catalog.canQueryAllOrganizations)) {
      throw const FormatException();
    }
    return catalog;
  }

  static const _coordinates = '/ai-reports/house-coordinates';

  Future<HouseCoordinateIntent> houseCoordinateIntent(
    String question,
    CancelToken token,
  ) async {
    final text = question.trim();
    if (text.isEmpty || text.runes.length > AssistantTask.limit) {
      throw const FormatException();
    }
    final response = await _dio.post<Map<String, dynamic>>(
      '$_coordinates/intent',
      data: {'question': text},
      // 90 с в очереди, до 60 с в Chromium и 15 с на передачу и проверку прав.
      options: _options()..receiveTimeout = const Duration(seconds: 165),
      cancelToken: token,
    );
    return switch (response.data?['intent']) {
      'house_coordinates' => HouseCoordinateIntent.houseCoordinates,
      'other' => HouseCoordinateIntent.other,
      'clarify' => HouseCoordinateIntent.clarify,
      _ => throw const FormatException(),
    };
  }

  Future<({String defaultCity, HouseCoordinatesJob? job})> houseCoordinates(
    CancelToken token,
  ) async {
    final response = await _dio.get<Map<String, dynamic>>(
      _coordinates,
      options: _options(),
      cancelToken: token,
    );
    final data = response.data!;
    if (!data.containsKey('job')) throw const FormatException();
    final job = data['job'] as Map<String, dynamic>?;
    return (
      defaultCity: data['default_city'] as String? ?? '',
      job: job == null ? null : HouseCoordinatesJob.fromJson(job),
    );
  }

  Future<HouseCoordinatesJob> startHouseCoordinates(
    CancelToken token, {
    required String city,
    required bool overwrite,
  }) async {
    final response = await _dio.post<Map<String, dynamic>>(
      _coordinates,
      data: {'city': city, 'overwrite': overwrite},
      options: _options(),
      cancelToken: token,
    );
    return HouseCoordinatesJob.fromJson(response.data!['job']);
  }

  Future<HouseCoordinatesJob> cancelHouseCoordinates(
    CancelToken token,
    HouseCoordinatesJob job,
  ) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '$_coordinates/${job.id}/cancel',
      options: _options(),
      cancelToken: token,
    );
    return HouseCoordinatesJob.fromJson(response.data!['job']);
  }

  Future<Map<String, dynamic>> analyticsFilters(
    AnalysisType type,
    CancelToken token,
  ) async {
    final response = await _dio.get<Map<String, dynamic>>(
      '/ai-reports/${type.kind}/filters',
      options: _options(),
      cancelToken: token,
    );
    return response.data!;
  }

  Future<AiReportPreview> previewReport(
    String kind,
    Map<String, dynamic> selection,
    CancelToken token, {
    bool planQuery = false,
  }) async {
    final allOrganizations = selection['all_organizations'] == true;
    if (allOrganizations &&
        (planQuery ||
            !TenantService.isSuperadmin ||
            selection['location_id'] != null ||
            selection['boiler_house_id'] != null)) {
      throw const FormatException();
    }
    // Разбор непонятного вопроса может включать ожидание браузера на сервере.
    final topics = selection['topics'];
    final search =
        kind == 'direct' &&
        selection['offset'] == null &&
        topics is List &&
        topics.isEmpty;
    final response = await _dio.post<Map<String, dynamic>>(
      planQuery ? '/ai-reports/query/plan' : '/ai-reports/$kind/preview',
      data: selection,
      options: planQuery || search
          ? (_options()..receiveTimeout = const Duration(seconds: 165))
          : _options(),
      cancelToken: token,
    );
    final data = response.data!;
    // Не показываем ответ старого сервера, который проигнорировал охват.
    if ((data['all_organizations'] == true) != allOrganizations) {
      throw const FormatException();
    }
    if (allOrganizations) return AiReportPreview.fromJson(data);
    // В старых ответах нет функции организации. Фиксируем её при
    // получении сводки, а не при последующем сохранении файла.
    if (data['organization_function'] == null &&
        TenantService.currentOrganizationId != null) {
      return AiReportPreview.fromJson({
        ...data,
        'organization_function':
            TenantService.currentOrganizationFunction.apiValue,
      });
    }
    return AiReportPreview.fromJson(data);
  }

  Future<Uint8List> exportHouses(
    Set<HouseBuildingKind> kinds,
    CancelToken token, {
    ProgressCallback? onProgress,
  }) async {
    if (kinds.isEmpty) throw const FormatException();
    final options = _options()
      ..receiveTimeout = const Duration(minutes: 5)
      ..responseType = ResponseType.bytes;
    options.extra = {...?options.extra, httpOnlyExtraKey: true};
    final response = await _dio.post<List<int>>(
      '/ai-reports/houses/export',
      data: {
        'kinds': [
          for (final kind in HouseBuildingKind.values)
            if (kinds.contains(kind))
              switch (kind) {
                HouseBuildingKind.mkd => 'mkd',
                HouseBuildingKind.privateHouse => 'izhs',
                HouseBuildingKind.block => 'blocked',
                HouseBuildingKind.unknown => 'unknown',
              },
        ],
      },
      options: options,
      cancelToken: token,
      onReceiveProgress: onProgress,
    );
    final bytes = response.data;
    // XLSX — ZIP. Не предлагать сохранить HTML прокси или JSON вместо книги.
    if (bytes == null ||
        bytes.length < 4 ||
        bytes[0] != 0x50 ||
        bytes[1] != 0x4b ||
        bytes[2] != 0x03 ||
        bytes[3] != 0x04) {
      throw const FormatException();
    }
    return bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  }

  Future<Uint8List> exportQuery(
    String planToken,
    String format,
    CancelToken token, {
    int? limit,
  }) => _exportTable('query', {'plan_token': planToken}, format, token, limit);

  Future<Uint8List> exportOrganizations(
    String kind,
    Map<String, dynamic> selection,
    String format,
    CancelToken token, {
    int? limit,
  }) {
    if (!TenantService.isSuperadmin ||
        selection['all_organizations'] != true ||
        selection['location_id'] != null ||
        selection['boiler_house_id'] != null) {
      throw const FormatException();
    }
    return _exportTable(
      'organizations',
      {
        'kind': kind,
        'selection': Map.of(selection)
          ..remove('offset')
          ..remove('continuation'),
      },
      format,
      token,
      limit,
    );
  }

  Future<Uint8List> _exportTable(
    String endpoint,
    Map<String, dynamic> selection,
    String format,
    CancelToken token,
    int? limit,
  ) async {
    if (!const {'csv', 'xlsx'}.contains(format) ||
        (limit != null && (limit < 1 || limit > 100))) {
      throw const FormatException();
    }
    final response = await _dio.post<List<int>>(
      '/ai-reports/$endpoint/export',
      data: {...selection, 'format': format, 'limit': ?limit},
      options: _options()
        ..receiveTimeout = const Duration(minutes: 5)
        ..responseType = ResponseType.bytes,
      cancelToken: token,
    );
    final data = response.data;
    if (data == null || data.isEmpty) throw const FormatException();
    return data is Uint8List ? data : Uint8List.fromList(data);
  }

  Future<void> rateQuery(int logId, int feedback, CancelToken token) async {
    await _dio.post<void>(
      '/ai-reports/query/feedback',
      data: {'log_id': logId, 'feedback': feedback},
      options: _options(),
      cancelToken: token,
    );
  }

  Future<AiReportResult> generateReport({
    required String kind,
    required String snapshot,
    required AiReportStyle style,
    bool forceRegenerate = false,
    String? followUp,
    required CancelToken cancelToken,
    required void Function(IncidentAiVerificationFrame?) onVerification,
  }) async {
    final result = await _postAi(
      '/ai-reports/$kind',
      endpoint: 'generate',
      data: {
        'snapshot': snapshot,
        'style': style.name,
        'follow_up': ?followUp,
        if (forceRegenerate) 'force_regenerate': true,
      },
      cancelToken: cancelToken,
      onVerification: onVerification,
    );
    return AiReportResult.fromJson(result);
  }

  Future<IncidentAiDraft> _generate(
    AiReplyTarget target, {
    required String endpoint,
    bool draftReview = false,
    String? requestId,
    required Map<String, dynamic> data,
    required CancelToken cancelToken,
    required void Function(IncidentAiVerificationFrame?)? onVerification,
  }) async {
    final result = await _postAi(
      target._path,
      endpoint: endpoint,
      draftReview: draftReview,
      requestId: requestId,
      data: data,
      cancelToken: cancelToken,
      onVerification: onVerification,
    );
    return IncidentAiDraft.fromJson(result);
  }

  Future<Map<String, dynamic>> _postAi(
    String path, {
    required String endpoint,
    bool draftReview = false,
    String? requestId,
    required Map<String, dynamic> data,
    required CancelToken cancelToken,
    required void Function(IncidentAiVerificationFrame?)? onVerification,
  }) async {
    final verification = onVerification == null
        ? null
        : _GoogleVerification(this, path, cancelToken, onVerification);
    // В «Авто» и при запрете смены провайдера Google определяется по
    // поддержке проверки, даже если в запросе нет явного google_chromium.
    final manualWait =
        verification != null ||
        requestId != null ||
        data['provider'] == IncidentAiEngine.browser.id;
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '$path/$endpoint',
        data: data,
        options: _options(
          manualWait: manualWait,
          draftReview: draftReview,
          verificationId: verification?.id,
          requestId: requestId,
        ),
        cancelToken: cancelToken,
      );
      // После первых пробелов в потоке HTTP-статус уже нельзя изменить.
      // Восстанавливаем ошибку для обычной обработки прав и конфликтов.
      final result = response.data!;
      final status = result['ai_error_status'];
      if (manualWait &&
          response.statusCode == 200 &&
          status is int &&
          status >= 400 &&
          status < 600) {
        response.statusCode = status;
        response.statusMessage = null;
        throw DioException.badResponse(
          statusCode: status,
          requestOptions: response.requestOptions,
          response: response,
        );
      }
      return result;
    } on DioException catch (error) {
      // Обе формы отказа (HTTP и ai_error_status после heartbeat) проходят
      // одну проверку. Текст сообщения сам по себе не даёт разрешения.
      final response = error.response;
      if (response?.data
          case {
            'code': 'AI_REQUEST_REJECTED',
            'detail': String detail,
            'draft_override_token': String token,
          }
          when draftReview &&
              response?.statusCode == 503 &&
              detail.trim().isNotEmpty &&
              token.trim().isNotEmpty) {
        response?.data = null;
        throw IncidentDraftReview._(
          path,
          token,
          pulseAiMessage(detail.replaceAll(token, '…').trim()),
        );
      }
      rethrow;
    } finally {
      verification?.stop();
    }
  }

  static Object? _errorCode(Response? response) {
    final data = response?.data;
    return (data is Map ? data['code'] : null) ??
        response?.headers.value('X-AI-Error');
  }

  // Старый API возвращал 409 только при смене сообщения жильца.
  // У сессий конфликт версий можно разрешить, обновив историю в редакторе.
  static bool whatsappQuestionChanged(DioException error) =>
      error.response?.statusCode == 409 &&
      (error.requestOptions.path.endsWith('/ai-draft-reply') ||
          _errorCode(error.response) == 'whatsapp_message_changed');

  static bool _isTimeout(Object error) =>
      error is TimeoutException ||
      error is DioException &&
          (error.type == DioExceptionType.connectionTimeout ||
              error.type == DioExceptionType.receiveTimeout ||
              error.type == DioExceptionType.sendTimeout ||
              error.response?.statusCode == 408 ||
              error.response?.statusCode == 504);

  static bool _retryableProviderSettings(DioException error) =>
      _isTimeout(error) ||
      error.type == DioExceptionType.connectionError ||
      error.response?.statusCode == 502 ||
      error.response?.statusCode == 503;

  static String providerSettingsErrorMessage(Object error) {
    if (_isTimeout(error)) {
      return 'Не удалось загрузить настройки ИИ. Генерация ещё не запускалась.';
    }
    return 'Не удалось загрузить настройки ИИ. Генерация ещё не запускалась. ${errorMessage(error)}';
  }

  static String generationErrorMessage(Object error) {
    if (_isTimeout(error)) {
      return 'Истекло время ожидания черновика. Повторите запрос вручную.';
    }
    return errorMessage(error);
  }

  static String errorMessage(Object error) {
    if (error is! DioException) return 'Некорректный ответ сервера.';
    final response = error.response;
    final data = response?.data;
    final detail = data is Map ? data['detail'] : null;
    final code = _errorCode(response);
    if (detail is String &&
        detail.trim().isNotEmpty &&
        !detail.startsWith('permission_denied')) {
      return pulseAiMessage(detail.trim());
    }
    if (code == 'permission_denied' || response?.statusCode == 403) {
      return 'Недостаточно прав для этого действия.';
    }
    if (response?.statusCode == 429) {
      return 'Слишком много запросов. Повторите попытку позже.';
    }
    if (_isTimeout(error)) {
      return 'Сервис не успел ответить. Попробуйте ещё раз.';
    }
    if (response == null) return 'Нет связи с сервером. Проверьте подключение.';
    return 'Сервис ИИ недоступен. Повторите попытку позже.';
  }
}

/// Доступен только фрагмент страницы с заданием и одно нажатие на ревизию.
class IncidentAiVerificationFrame {
  const IncidentAiVerificationFrame._(
    this._revision,
    this.image,
    this.width,
    this.height,
    this.tap,
  );

  final String _revision;
  final Uint8List image;
  final int width;
  final int height;

  /// Обновление картинки в пределах одной ревизии сохраняет этот обработчик.
  final void Function(double x, double y) tap;
}

class _GoogleVerification {
  _GoogleVerification(this._api, this._path, this._draft, this._onFrame) {
    _draft.whenCancel.then((_) => stop());
    _timer = Timer(const Duration(seconds: 1), _poll);
  }

  static final _random = Random.secure();
  final id = List.generate(
    16,
    (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
  final IncidentAiReplyService _api;
  final String _path;
  final CancelToken _draft;
  final void Function(IncidentAiVerificationFrame?) _onFrame;
  final _cancel = CancelToken();
  final _session = TenantService.sessionGeneration;
  late Timer _timer;
  Future<void>? _polling;
  IncidentAiVerificationFrame? _frame;
  bool _tapped = false;
  bool _retryingStatus = false;

  bool get _active =>
      !_draft.isCancelled &&
      !_cancel.isCancelled &&
      _session == TenantService.sessionGeneration;

  void stop() {
    if (_cancel.isCancelled) return;
    _timer.cancel();
    _cancel.cancel();
    if (_frame != null && !_draft.isCancelled) _onFrame(null);
    _frame = null;
  }

  void _poll() {
    _polling = _send({'action': 'status'});
  }

  Future<void> _tap(String revision, double x, double y) async {
    if (!_active) return stop();
    if (_tapped || revision != _frame?._revision) return;
    _tapped = true;
    // Если уже получаем статус, дождёмся ответа и сверим кадр ещё раз.
    await _polling;
    if (!_active || revision != _frame?._revision) return;
    _timer.cancel();
    await _send({'action': 'tap', 'x': x, 'y': y, 'revision': revision});
  }

  Future<void> _send(Map<String, dynamic> action) async {
    if (!_active) return stop();
    try {
      final response = await _api._dio.post<Map<String, dynamic>>(
        '$_path/ai-verification',
        data: {'request_id': id, ...action},
        options: _api._options()..receiveTimeout = const Duration(seconds: 4),
        cancelToken: _cancel,
      );
      if (!_active) return stop();
      _retryingStatus = false;
      switch (response.data) {
        case {'state': 'idle'}:
          if (_frame != null) _onFrame(null);
          _frame = null;
        case {
              'state': 'captcha',
              'revision': String revision,
              'width': int width,
              'height': int height,
              'image': String image,
            }
            when width > 0 &&
                height > 0 &&
                RegExp(r'^[0-9a-f]+$').hasMatch(revision):
          final previous = _frame;
          final same = previous != null && revision == previous._revision;
          // Изменение геометрии требует новой ревизии от сервера.
          if (same && (width != previous.width || height != previous.height)) {
            return stop();
          }
          final bytes = base64Decode(image);
          if (!same || !listEquals(bytes, previous.image)) {
            if (!same) _tapped = false;
            _frame = IncidentAiVerificationFrame._(
              revision,
              bytes,
              width,
              height,
              same ? previous.tap : (x, y) => _tap(revision, x, y),
            );
            _onFrame(_frame);
          }
        default:
          return stop();
      }
      // Если нажатие ещё не отразилось на экране, один раз сверимся раньше.
      final delay = _frame == null
          ? 1500
          : action['revision'] == _frame!._revision
          ? 120
          : 600;
      _timer = Timer(Duration(milliseconds: delay), _poll);
    } on DioException catch (error) {
      // Пропускаем один сетевой сбой при опросе. Нажатия не повторяем.
      if (_active &&
          action['action'] == 'status' &&
          !_retryingStatus &&
          const {
            DioExceptionType.connectionTimeout,
            DioExceptionType.receiveTimeout,
            DioExceptionType.connectionError,
          }.contains(error.type)) {
        _retryingStatus = true;
        _timer = Timer(const Duration(milliseconds: 1500), _poll);
        return;
      }
      // Старый сервер может не поддерживать проверку. Черновик ждём как обычно.
      stop();
    } on FormatException {
      stop();
    }
  }
}
