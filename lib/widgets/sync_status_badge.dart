import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/pending_count_provider.dart';
import '../screens/sync_queue_screen.dart';
import '../utils/app_theme.dart';

/// OFFLINE (фаза 6.1): капсульный индикатор очереди неотправленных изменений
/// в стиле iOS 27.2.1 Liquid Glass.
class SyncStatusBadge extends ConsumerWidget {
  const SyncStatusBadge({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final counts = ref.watch(pendingCountsProvider).value ?? const PendingCounts();
    if (counts.isEmpty) return const SizedBox.shrink();

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final hasProblems = counts.problems > 0;
    final color = hasProblems ? AppTheme.red(context) : AppTheme.orange(context);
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
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          decoration: BoxDecoration(
            color: Color.alphaBlend(
              color.withAlpha(isDark ? 45 : 26),
              Theme.of(context).colorScheme.surface,
            ),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: color.withAlpha(isDark ? 115 : 90), width: 0.9),
            boxShadow: [
              BoxShadow(
                color: color.withAlpha(35),
                blurRadius: 8,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                hasProblems ? Icons.sync_problem_rounded : Icons.cloud_upload_rounded,
                color: color,
                size: 16,
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  color: color,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
