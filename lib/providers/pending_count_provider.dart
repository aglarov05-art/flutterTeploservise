import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../repositories/sync_repository.dart';
import '../services/sync_worker.dart';

/// Состояние очереди неотправленных изменений.
class PendingCounts {
  /// Ждут отправки (в том числе повтора после сбоя связи).
  final int pending;
  final int syncing;

  /// Сервер отказал — нужен «Повторить» или «Удалить».
  final int failed;

  /// Объект изменён другим пользователем, правка не применена.
  final int conflict;

  const PendingCounts({
    this.pending = 0,
    this.syncing = 0,
    this.failed = 0,
    this.conflict = 0,
  });

  /// Всё, что ещё не дошло до сервера.
  int get unsynced => pending + syncing + failed + conflict;

  /// Требует внимания пользователя.
  int get problems => failed + conflict;

  bool get isEmpty => unsynced == 0;

  factory PendingCounts.fromMap(Map<String, int> m) => PendingCounts(
        pending: m['pending'] ?? 0,
        syncing: m['syncing'] ?? 0,
        failed: m['failed'] ?? 0,
        conflict: m['conflict'] ?? 0,
      );
}

/// OFFLINE: счётчики очереди для бейджа и баннера.
final pendingCountsProvider = StreamProvider<PendingCounts>((ref) {
  return ref
      .watch(syncRepositoryProvider)
      .watchPendingCounts()
      .map(PendingCounts.fromMap);
});

/// Идёт ли сейчас отправка очереди.
final syncActivityProvider = StreamProvider<SyncActivity>((ref) {
  return ref.watch(syncWorkerProvider).activity;
});

/// «1 изменение», «3 изменения», «5 изменений».
String pluralChanges(int n) {
  final mod10 = n % 10, mod100 = n % 100;
  if (mod10 == 1 && mod100 != 11) return '$n изменение';
  if (mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14)) return '$n изменения';
  return '$n изменений';
}
