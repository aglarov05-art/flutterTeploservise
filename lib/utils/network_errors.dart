import 'dart:async';
import '../services/request_trace.dart';
import 'package:dio/dio.dart';
import 'io_error_checks.dart';

const wsCommandSentKey = 'ws_command_sent';

const missingOfflineDataMessage =
    'Эти данные ещё не загружены на устройство. После подключения откройте '
    '«Синхронизация и сеть» и нажмите «Обновить сейчас» в очереди синхронизации.';

/// Классификация ошибок для offline-режима.
///
/// Главное различие: «сервер не ответил» против «сервер ответил отказом».
/// Первое — повод работать локально и повторить позже. Второе (401, 403,
/// 400, 409, 422) — окончательный ответ: повторять бессмысленно, а
/// выкидывать пользователя на логин из-за пропавшего Wi-Fi — нельзя.

/// Ответ от сервера не получен: нет сети, таймаут, обрыв, DNS, TLS-обрыв,
/// либо прокси/балансировщик сообщил, что бэкенд недоступен (502/503/504).
bool isNetworkError(Object error) {
  if (isSocketException(error) ||
      error is TimeoutException ||
      isHttpException(error) ||
      isHandshakeException(error)) {
    return true;
  }
  if (error is DioException) {
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.connectionError:
        return true;
      case DioExceptionType.unknown:
        final inner = error.error;
        return isSocketException(inner) ||
            isHttpException(inner) ||
            isHandshakeException(inner) ||
            inner is TimeoutException;
      case DioExceptionType.badResponse:
        return isServerUnavailableStatus(error.response?.statusCode);
      case DioExceptionType.cancel:
      case DioExceptionType.badCertificate:
        return false;
    }
  }
  return false;
}

/// Запрос ТОЧНО не обработан сервером: соединение не установилось, или
/// прокси сообщил, что бэкенд недоступен.
///
/// Уже ушедший запрос, ответ на который не дошёл (receiveTimeout, 504),
/// сюда не относится: сервер мог его выполнить, и повтор создания из
/// offline-очереди дал бы дубль. Используется, чтобы решить, можно ли
/// после неудачной попытки онлайн молча сохранить действие в очередь.
bool wasNotDelivered(Object error) {
  // A sent command may have committed even if its result never reached us.
  // Creating another offline command with a fresh key could duplicate a payment.
  if (error is DioException && (error.requestOptions.extra[wsCommandSentKey] == true ||
      error.requestOptions.extra['foreground_receipt'] != null)) {
    return false;
  }
  if (isSocketException(error)) return true;
  if (error is DioException) {
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.connectionError:
        return true;
      case DioExceptionType.unknown:
        return isSocketException(error.error);
      case DioExceptionType.badResponse:
        final status = error.response?.statusCode;
        return status == 502 || status == 503;
      default:
        return false;
    }
  }
  return false;
}

/// Статусы, которые означают «бэкенд недоступен», а не «запрос плохой».
bool isServerUnavailableStatus(int? status) =>
    status == 502 || status == 503 || status == 504;

/// Сервер ответил окончательным отказом — повтор не поможет.
/// 401 сюда НЕ входит: его обрабатывает AuthInterceptor (refresh).
bool isPermanentError(Object error) {
  if (error is! DioException) return false;
  final status = error.response?.statusCode;
  if (status == null) return false;
  return status == 400 ||
      status == 403 ||
      status == 404 ||
      status == 409 ||
      status == 410 ||
      status == 422;
}

/// Человекочитаемое описание ошибки сервера (поле `detail` FastAPI).
String humanizeError(Object error) {
  final reference = serverErrorWithReference(error);
  if (reference != null) return reference;
  if (error is DioException && error.message == missingOfflineDataMessage) {
    return missingOfflineDataMessage;
  }
  if (error is DioException) {
    final data = error.response?.data;
    if (data is Map && data['detail'] != null) {
      final detail = data['detail'];
      if (detail is String) return detail;
      if (detail is List && detail.isNotEmpty) {
        final first = detail.first;
        if (first is Map && first['msg'] != null) return first['msg'].toString();
      }
      return detail.toString();
    }
    final status = error.response?.statusCode;
    if (status != null) return 'HTTP $status';
    if (isNetworkError(error)) return 'нет связи с сервером';
  }
  return error.toString();
}

