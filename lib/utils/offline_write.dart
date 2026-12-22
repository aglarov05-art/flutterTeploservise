import 'dart:async';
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
    'Сохранено на устройстве. Ожидает подтверждения сервера.';

const offlineLostMessage =
    'Связь пропала. Сохранено локально, отправится при подключении.';

/// OFFLINE: единый порядок записи для форм.
///
/// - Без сети: [offline] (если разрешено) — без попытки запроса.
/// - [preferQueue]: сначала транзакция с локальной правкой и командой.
/// - С сетью без локального режима: [online]. Если запрос до сервера не дошёл, а работать без
///   сети можно — [offline]: связь пропала в момент сохранения, и
///   пользователь не должен терять введённое.
///
/// Отказ сервера (400, 403, 409…) пробрасывается как есть: очередь его не
/// исправит.
Future<WriteOutcome> offlineAwareWrite({
  required bool isOffline,
  required bool canEditOffline,
  bool preferQueue = false,
  // Supply only when online and queued delivery share a key and request body.
  String? idempotencyKey,
  required Future<void> Function() online,
  required Future<void> Function() offline,
}) async {
  if (isOffline || (preferQueue && canEditOffline)) {
    if (!canEditOffline) throw const OfflineWriteNotPermitted();
    await offline();
    return WriteOutcome.queued;
  }
  try {
    await online();
    return WriteOutcome.sent;
  } catch (e) {
    if (canEditOffline && (wasNotDelivered(e) ||
        idempotencyKey?.isNotEmpty == true && isNetworkError(e))) {
      await offline();
      return WriteOutcome.queued;
    }
    rethrow;
  }
}

/// До первой правки updated_at бывает null. Сохраняем исходную точность
/// и часовой пояс серверного времени для If-Unmodified-Since.
String? serverVersionOf(Map<String, dynamic> row) {
  for (final key in const ['updated_at', 'created_at']) {
    final value = row[key];
    if (value is String && value.trim().isNotEmpty) return value.trim();
  }
  return null;
}

// The legacy worker calls the same typed service methods as online forms.
// Scope the replay flag to its async call chain, including nested uploads.
final _offlineReplayZone = Object();
bool get isOfflineReplay => Zone.current[_offlineReplayZone] == true;
Future<T> asOfflineReplay<T>(Future<T> Function() action) =>
    runZoned(action, zoneValues: {_offlineReplayZone: true});

/// Заголовки отложенной записи (фаза 8, бэкенд):
/// - `Idempotency-Key` — повтор создания не создаёт дубль;
/// - `If-Unmodified-Since` — правка поверх изменённой другим версии → 409.
/// Без аргументов — null, запрос уходит как обычно.
Options? offlineWriteOptions({String? idempotencyKey, String? ifUnmodifiedSince}) {
  if (idempotencyKey == null && ifUnmodifiedSince == null) return null;
  return Options(headers: {
    'Idempotency-Key': ?idempotencyKey,
    if (Zone.current[_offlineReplayZone] == true) 'X-Offline-Write': '1',
    'If-Unmodified-Since': ?ifUnmodifiedSince,
  });
}
