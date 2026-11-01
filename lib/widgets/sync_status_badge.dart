import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/pending_count_provider.dart';
import '../screens/sync_queue_screen.dart';

/// OFFLINE (фаза 6.1): индикатор очереди неотправленных изменений.
///
/// - 🟡 «N ждут отправки» — изменения в очереди;
/// - 🔴 «N ошибок» — сервер отказал, нужно решение пользователя;
/// - очередь пуста — не показывается (карта и так перегружена кнопками).
///
/// По нажатию — экран очереди.
class SyncStatusBadge extends ConsumerWidget {
  const SyncStatusBadge({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final counts = ref.watch(pendingCountsProvider).value ?? const PendingCounts();
    if (counts.isEmpty) return const SizedBox.shrink();

    final hasProblems = counts.problems > 0;
    final color = hasProblems ? Colors.red.shade600 : Colors.orange.shade700;
    final label = hasProblems
        ? 'Ошибок: ${counts.problems}'
        : 'Не отправлено: ${counts.unsynced}';

    return Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const SyncQueueScreen()),
        ),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: color.withValues(alpha: 0.4), width: 1),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(hasProblems ? Icons.sync_problem : Icons.cloud_upload_outlined,
                  color: color, size: 18),
              const SizedBox(width: 4),
              Text(label,
                  style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.bold)),
            ],
          ),
        ),
      ),
    );
  }
}
