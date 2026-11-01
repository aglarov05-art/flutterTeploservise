import 'package:dio/dio.dart';
import 'network_errors.dart';

/// Чем закончилась запись.
enum WriteOutcome {
  /// Сервер принял изменение.
  sent,

  /// Сервер недоступен — изменение сохранено локально и уйдёт позже.
  queued,
}

/// Сети нет, а работать без сети пользователю не разрешено.
class OfflineWriteNotPermitted implements Exception {
  const OfflineWriteNotPermitted();

  @override
  String toString() => offlineNotPermittedMessage;
}

const offlineNotPermittedMessage =
    'Нет интернета и у вас нет прав на редактирование без сети';

const offlineSavedMessage =
    'Сохранено локально. Синхронизация при подключении.';

const offlineLostMessage =
    'Связь пропала. Сохранено локально, отправится при подключении.';

/// OFFLINE: единый порядок записи для форм.
///
/// - Без сети: [offline] (если разрешено) — без попытки запроса.
/// - С сетью: [online]. Если запрос до сервера не дошёл, а работать без
///   сети можно — [offline]: связь пропала в момент сохранения, и
///   пользователь не должен терять введённое.
///
/// Отказ сервера (400, 403, 409…) пробрасывается как есть: очередь его не
/// исправит.
Future<WriteOutcome> offlineAwareWrite({
  required bool isOffline,
  required bool canEditOffline,
  required Future<void> Function() online,
  required Future<void> Function() offline,
}) async {
  if (isOffline) {
    if (!canEditOffline) throw const OfflineWriteNotPermitted();
    await offline();
    return WriteOutcome.queued;
  }
  try {
    await online();
    return WriteOutcome.sent;
  } catch (e) {
    if (canEditOffline && wasNotDelivered(e)) {
      await offline();
      return WriteOutcome.queued;
    }
    rethrow;
  }
}

/// Заголовки отложенной записи (фаза 8, бэкенд):
/// - `Idempotency-Key` — повтор создания не создаёт дубль;
/// - `If-Unmodified-Since` — правка поверх изменённой другим версии → 409.
/// Без аргументов — null, запрос уходит как обычно.
Options? offlineWriteOptions({String? idempotencyKey, String? ifUnmodifiedSince}) {
  if (idempotencyKey == null && ifUnmodifiedSince == null) return null;
  return Options(headers: {
    'Idempotency-Key': ?idempotencyKey,
    'If-Unmodified-Since': ?ifUnmodifiedSince,
  });
}
