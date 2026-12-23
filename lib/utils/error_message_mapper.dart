import 'dart:async';
import '../services/request_trace.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;
import 'io_error_checks.dart';
import 'network_errors.dart';
import 'offline_write.dart';

/// Единый переводчик ошибок в спокойные понятные сообщения на русском языке.
///
/// Гарантирует, что пользователю никогда не показываются сырые тексты
/// исключений (`DioException`, `SocketException`, `HandshakeException`,
/// `FormatException`, URL, стектрейсы) и безликий «Сбой».
class ErrorMessageMapper {
  ErrorMessageMapper._();

  static const String noInternet = 'Нет подключения к интернету';
  static const String timeout = 'Сервер долго отвечает. Попробуем ещё раз';
  static const String serverUnavailable =
      'Сервер временно недоступен, идёт восстановление связи';
  static const String authOrForbidden = 'Нет доступа или истекла сессия';
  static const String secureConnectionError =
      'Ошибка защищённого соединения с сервером';
  static const String badFormat = 'Получен некорректный ответ от сервера';
  static const String serverInternalError =
      'Временная ошибка сервера. Попробуйте ещё раз';
  static const String genericFallback =
      'Не удалось выполнить операцию. Попробуйте ещё раз';

  static const String pluginUnavailable =
      'Системный модуль устройства недоступен. Попробуйте сохранить файл вручную';
  static const String platformError =
      'Системная ошибка устройства. Попробуйте ещё раз';

  static final RegExp _rawExceptionPattern = RegExp(
    r'(DioException|SocketException|HandshakeException|FormatException|'
    r'HttpException|TimeoutException|ClientException|TlsException|'
    r'MissingPluginException|PlatformException|UnimplementedError|'
    r'UnsupportedError|No implementation found for method|'
    r'OS Error|errno\s*=|https?://|Exception:|Error:)',
    caseSensitive: false,
  );

  /// Преобразует любую ошибку в понятное русское сообщение для UI.
  static String map(Object error, {String? fallback}) {
    if (error is DioException && error.message == missingOfflineDataMessage) {
      return missingOfflineDataMessage;
    }
    if (error is OfflineWriteNotPermitted) {
      return offlineNotPermittedMessage;
    }
    if (error is MissingPluginException) {
      return fallback ?? pluginUnavailable;
    }
    if (error is PlatformException) {
      final msg = error.message?.trim();
      if (msg != null && msg.isNotEmpty && !_looksTechnical(msg)) {
        return msg;
      }
      return fallback ?? platformError;
    }
    if (isSocketException(error)) {
      return noInternet;
    }
    if (error is TimeoutException) {
      return timeout;
    }
    if (isHandshakeException(error)) {
      return secureConnectionError;
    }
    if (error is FormatException) {
      return badFormat;
    }
    if (isHttpException(error)) {
      return serverUnavailable;
    }

    if (error is DioException) {
      return _mapDio(error, fallback: fallback);
    }

    final raw = error.toString().trim();
    if (raw.isEmpty || _looksTechnical(raw)) {
      return fallback ?? genericFallback;
    }
    return raw;
  }

  static String _mapDio(DioException err, {String? fallback}) {
    final reference = serverErrorWithReference(err);
    if (reference != null) return reference;
    switch (err.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return timeout;
      case DioExceptionType.connectionError:
        return noInternet;
      case DioExceptionType.badCertificate:
        return secureConnectionError;
      case DioExceptionType.cancel:
        return 'Операция отменена';
      case DioExceptionType.unknown:
        final inner = err.error;
        if (isSocketException(inner)) return noInternet;
        if (inner is TimeoutException) return timeout;
        if (isHandshakeException(inner)) return secureConnectionError;
        if (inner is FormatException) return badFormat;
        if (isHttpException(inner)) return serverUnavailable;
        if (isNetworkError(err)) return noInternet;
        return fallback ?? genericFallback;
      case DioExceptionType.badResponse:
        return _mapHttpStatus(err, fallback: fallback);
    }
  }

  static String _mapHttpStatus(DioException err, {String? fallback}) {
    final status = err.response?.statusCode;
    final detail = _extractServerDetail(err.response?.data);

    if (status == 408) return timeout;
    if (status == 502 || status == 503 || status == 504) {
      return serverUnavailable;
    }
    if (status == 401) {
      return authOrForbidden;
    }
    if (status == 403) {
      if (detail != null &&
          !detail.toLowerCase().startsWith('permission_denied') &&
          !_looksTechnical(detail)) {
        return detail;
      }
      return authOrForbidden;
    }
    if (status == 400 || status == 404 || status == 409 || status == 422) {
      if (detail != null && !_looksTechnical(detail)) {
        return detail;
      }
      if (status == 404) return 'Запись не найдена на сервере';
      if (status == 409) {
        return 'Данные были изменены на сервере. Обновите экран и повторите';
      }
      return 'Проверьте введённые данные и попробуйте ещё раз';
    }
    if (status != null && status >= 500) {
      return serverInternalError;
    }
    if (detail != null && !_looksTechnical(detail)) {
      return detail;
    }
    return fallback ?? genericFallback;
  }

  static String? _cleanValidationMsg(String raw) {
    var msg = raw.trim();
    for (final prefix in const ['Value error, ', 'Assertion failed, ']) {
      if (msg.startsWith(prefix)) {
        msg = msg.substring(prefix.length).trim();
      }
    }
    return msg.isNotEmpty ? msg : null;
  }

  static String? _validationMessage(Object? errors) {
    if (errors is! List) return null;
    for (final error in errors) {
      // Наш обработчик 400 использует field/message, FastAPI — loc/msg.
      final raw = error is Map ? error['message'] ?? error['msg'] : error;
      if (raw is! String) continue;
      final message = _cleanValidationMsg(raw);
      if (message != null && !_looksTechnical(message)) return message;
    }
    return null;
  }

  static String? _extractServerDetail(Object? data) {
    if (data is Map) {
      final validation = _validationMessage(data['errors']);
      if (validation != null) return validation;

      final detail = data['detail'] ?? data['message'] ?? data['error'];
      if (detail is String && detail.trim().isNotEmpty) {
        return detail.trim();
      }
      if (detail is Map) {
        final nestedMsg = detail['message'] ?? detail['detail'] ?? detail['error'];
        if (nestedMsg is String && nestedMsg.trim().isNotEmpty) {
          return nestedMsg.trim();
        }
      }
      if (detail is List) return _validationMessage(detail);
    }
    return null;
  }

  static bool _looksTechnical(String text) {
    if (_rawExceptionPattern.hasMatch(text)) return true;
    // Односложный «Сбой», англоязычный заголовок валидации или сырые стектрейсы
    final lower = text.toLowerCase().trim();
    if (lower == 'сбой' ||
        lower == 'error' ||
        lower == 'null' ||
        lower == 'validation error') {
      return true;
    }
    return false;
  }
}
