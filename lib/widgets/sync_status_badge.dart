import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/pending_count_provider.dart';
import '../screens/sync_queue_screen.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';

/// OFFLINE (фаза 6.1): капсульный индикатор очереди неотправленных изменений
/// в стиле Apple Maps iOS 26/27 Liquid Glass.
class SyncStatusBadge extends ConsumerWidget {
  const SyncStatusBadge({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final counts = ref.watch(pendingCountsProvider).value ?? const PendingCounts();
    if (counts.isEmpty) return const SizedBox.shrink();

    final onSurface = Theme.of(context).colorScheme.onSurface;
    final hasProblems = counts.problems > 0;
    final color = hasProblems ? AppTheme.red(context) : AppTheme.orange(context);
    final label = hasProblems
        ? 'Ошибок: ${counts.problems}'
        : 'Очередь: ${counts.unsynced}';
    final radius = BorderRadius.circular(AppTheme.pillCornerRadius);

    return Semantics(
      button: true,
      label: label,
      child: IosMapLiquidGlass(
        borderRadius: radius,
        tint: color,
        onTap: () {
          HapticFeedback.selectionClick();
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const SyncQueueScreen()),
          );
        },
        child: SizedBox(
          height: 38,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  hasProblems
                      ? Icons.sync_problem_rounded
                      : Icons.cloud_upload_rounded,
                  color: color,
                  size: 16,
                ),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: TextStyle(
                    color: onSurface,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.1,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
