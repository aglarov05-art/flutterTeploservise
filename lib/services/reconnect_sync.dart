import 'outbox_sync_service.dart';
import 'sync_worker.dart';

/// Одна смена состояния сети может разблокировать целую цепочку зависимостей.
/// Сначала публикуем локальные сущности с временными ID. Операции кассы и
/// вложения получают серверные ID прежде, чем попадают в следующий запрос.
/// Повтор с сохранённым ключом разрешён только при обрыве. Ответы 409 с
/// Retry-After и ошибки валидации остаются на штатном расписании очереди.
Future<int> syncAfterReconnect({
  required SyncWorker worker,
  required OutboxSyncService sender,
  required bool Function() isCurrent,
  Duration initialDelay = const Duration(milliseconds: 600),
}) async {
  var total = 0;
  var interruptions = 0;
  // Обычно хватает одного прохода и проверки пустых очередей. Ограничение
  // важно, если оператор добавляет новые записи во время отправки.
  for (var pass = 0; pass < 16 && isCurrent(); pass++) {
    await Future.wait([worker.whenIdle, sender.whenIdle]);
    if (!isCurrent()) break;
    final created = await worker.syncPending(bypassOfflineCheck: true);
    total += created;
    if (!isCurrent()) break;
    var interrupted = worker.interruptedByNetwork;
    var submitted = 0;
    if (!interrupted) {
      submitted = await sender.syncPending(bypassOfflineCheck: true);
      total += submitted;
      interrupted = sender.interruptedByNetwork;
    }
    if (!isCurrent()) break;
    if (!interrupted) {
      if (created + submitted == 0) break;
      continue;
    }
    if (++interruptions > 6) break;
    final delay = initialDelay * (1 << (interruptions - 1).clamp(0, 3));
    await Future<void>.delayed(delay);
  }
  return total;
}
