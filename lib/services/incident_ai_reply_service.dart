import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/incident_ai_reply.dart';
import 'base_api_service.dart';
import 'offline_cache_interceptor.dart';
import 'retry_interceptor.dart';
import 'tenant_service.dart';

final incidentAiReplyServiceProvider = Provider<IncidentAiReplyService>(
  (ref) => IncidentAiReplyService(ref.watch(dioProvider)),
);

/// Общение только с сервером организации. Получение текста не сохраняет
/// ответ, не отправляет комментарий и не попадает в отложенные операции.
class IncidentAiReplyService {
  const IncidentAiReplyService(this._dio);
  final Dio _dio;

  Options _options({String? verificationId}) => Options(
    receiveTimeout: const Duration(seconds: 70),
    // Оставляем запрос в HTTP. Данные черновика не должны попадать
    // в журнал команд WebSocket и в локальный кэш приложения.
    headers: {
      'Cache-Control': 'no-store',
      'X-AI-Verification': ?verificationId,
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
    final response = await _dio.get<Map<String, dynamic>>(
      whatsapp ? '/whatsapp/ai/providers' : '/incidents/ai/providers',
      options: _options(),
      cancelToken: cancelToken,
    );
    return IncidentAiSettings.fromJson(response.data!);
  }

  Future<IncidentAiSettings> saveSettings(
    IncidentAiSettings settings,
    CancelToken cancelToken, {
    String? groqApiKey,
  }) async {
    // Ключ передаём только при явном изменении. Пустая строка удаляет ключ.
    final body = settings.toJson();
    if (groqApiKey != null) body['groq_api_key'] = groqApiKey;
    try {
      final response = await _dio.put<Map<String, dynamic>>(
        '/incidents/ai/settings',
        data: body,
        options: _options(),
        cancelToken: cancelToken,
      );
      return IncidentAiSettings.fromJson(response.data!);
    } on DioException catch (error) {
      // Ошибки валидации могут содержать введённые данные.
      if (groqApiKey != null) error.response?.data = null;
      rethrow;
    } finally {
      body.remove('groq_api_key');
    }
  }

  Future<IncidentAiDraft> generate({
    required int incidentId,
    required IncidentAiEngine? provider,
    required IncidentAiTone tone,
    required String extraInstruction,
    required bool forceRegenerate,
    required CancelToken cancelToken,
    void Function(IncidentAiVerificationFrame?)? onVerification,
  }) {
    // Данные карточки и настройки модели берёт сервер. Черновик оператора,
    // реквизиты обращения и текст переписки с устройства не пересылаются.
    return _generate(
      '/incidents/$incidentId',
      data: {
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

  Future<IncidentAiDraft> generateWhatsapp({
    required int conversationId,
    required int messageId,
    required IncidentAiEngine? provider,
    required String extraInstruction,
    required bool forceRegenerate,
    required CancelToken cancelToken,
    void Function(IncidentAiVerificationFrame?)? onVerification,
  }) {
    // Текст сообщения и контекст диалога сервер находит по идентификаторам.
    return _generate(
      '/whatsapp/dialogs/$conversationId',
      data: {
        'message_id': messageId,
        'provider': provider?.id,
        'extra_instruction': extraInstruction.trim(),
        'force_regenerate': forceRegenerate,
      },
      onVerification: onVerification,
      cancelToken: cancelToken,
    );
  }

  Future<IncidentAiDraft> _generate(
    String path, {
    required Map<String, dynamic> data,
    required CancelToken cancelToken,
    required void Function(IncidentAiVerificationFrame?)? onVerification,
  }) async {
    final verification = onVerification == null
        ? null
        : _GoogleVerification(this, path, cancelToken, onVerification);
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '$path/ai-draft-reply',
        data: data,
        options: _options(verificationId: verification?.id),
        cancelToken: cancelToken,
      );
      return IncidentAiDraft.fromJson(response.data!);
    } finally {
      verification?.stop();
    }
  }

  static String errorMessage(Object error) {
    if (error is! DioException) return 'Некорректный ответ сервера.';
    final response = error.response;
    final data = response?.data;
    final detail = data is Map ? data['detail'] : null;
    final code =
        (data is Map ? data['code'] : null) ??
        response?.headers.value('X-AI-Error');
    if (detail is String &&
        detail.trim().isNotEmpty &&
        !detail.startsWith('permission_denied')) {
      return detail.trim();
    }
    if (code == 'permission_denied' || response?.statusCode == 403) {
      return 'Недостаточно прав для этого действия.';
    }
    if (response?.statusCode == 429) {
      return 'Слишком много запросов. Повторите попытку позже.';
    }
    if (error.type == DioExceptionType.receiveTimeout ||
        error.type == DioExceptionType.connectionTimeout ||
        response?.statusCode == 504) {
      return 'Сервис не успел ответить. Попробуйте ещё раз.';
    }
    if (response == null) return 'Нет связи с сервером. Проверьте подключение.';
    return 'Сервис ИИ недоступен. Повторите попытку позже.';
  }
}

/// Доступен только фрагмент страницы с заданием и одно нажатие для этого кадра.
class IncidentAiVerificationFrame {
  const IncidentAiVerificationFrame._(
    this.image,
    this.width,
    this.height,
    this.tap,
  );

  final Uint8List image;
  final int width;
  final int height;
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
  String? _revision;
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
    if (_revision != null && !_draft.isCancelled) _onFrame(null);
    _revision = null;
  }

  void _poll() {
    _polling = _send({'action': 'status'});
  }

  Future<void> _tap(String revision, double x, double y) async {
    if (!_active) return stop();
    if (_tapped || revision != _revision) return;
    _tapped = true;
    // Если уже получаем статус, дождёмся ответа и сверим кадр ещё раз.
    await _polling;
    if (!_active || revision != _revision) return;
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
          if (_revision != null) _onFrame(null);
          _revision = null;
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
          // После нажатия сервер может ещё показывать прежний кадр.
          if (revision != _revision) {
            final bytes = base64Decode(image);
            _revision = revision;
            _tapped = false;
            _onFrame(
              IncidentAiVerificationFrame._(
                bytes,
                width,
                height,
                (x, y) => _tap(revision, x, y),
              ),
            );
          }
        default:
          return stop();
      }
      _timer = Timer(
        Duration(milliseconds: _revision == null ? 1500 : 600),
        _poll,
      );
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
