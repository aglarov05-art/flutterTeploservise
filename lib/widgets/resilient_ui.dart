import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../repositories/offline_outbox_repository.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';
import 'sync_center_sheet.dart';

/// Аккуратная плашка актуальности кэшированных данных при работе офлайн:
/// «Нет сети · данные от 14:25».
class OfflineFreshnessBadge extends StatelessWidget {
  final DateTime? cachedAt;
  final VoidCallback? onRefresh;

  const OfflineFreshnessBadge({
    super.key,
    required this.cachedAt,
    this.onRefresh,
  });

  static String formatTime(DateTime? dt) {
    if (dt == null) return 'кэш устройства';
    final local = dt.toLocal();
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final hhmm = '${two(local.hour)}:${two(local.minute)}';
    final sameDay = local.year == now.year &&
        local.month == now.month &&
        local.day == now.day;
    return sameDay ? hhmm : '${two(local.day)}.${two(local.month)} $hhmm';
  }

  @override
  Widget build(BuildContext context) {
    final orange = AppTheme.orange(context);
    final cs = Theme.of(context).colorScheme;
    final label = cachedAt != null
        ? 'Нет сети · данные от ${formatTime(cachedAt)}'
        : 'Нет сети · данные из локального кэша';

    return IosGlassCard(
      tintColor: orange,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          Icon(Icons.cloud_off_rounded, size: 16, color: orange),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: cs.onSurface.withAlpha(220),
              ),
            ),
          ),
          if (onRefresh != null)
            TextButton(
              onPressed: onRefresh,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              child: const Text('Обновить'),
            ),
        ],
      ),
    );
  }
}

/// Спокойная карточка при отсутствии кэша и сети — без сырых исключений.
class OfflineEmptyStateCard extends StatelessWidget {
  final String? message;
  final VoidCallback onRetry;

  const OfflineEmptyStateCard({
    super.key,
    this.message,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    return IosEmptyState(
      icon: Icons.cloud_off_rounded,
      iconColor: AppTheme.orange(context),
      title: 'Нет подключения к серверу',
      subtitle: message ??
          'Данные для этого экрана ещё не сохранены на устройстве. '
              'Проверьте интернет и нажмите «Повторить».',
      action: FilledButton.icon(
        onPressed: onRetry,
        icon: const Icon(Icons.refresh_rounded, size: 18),
        label: const Text('Повторить'),
      ),
    );
  }
}

/// Кликабельный чип очереди кассы в шапке экрана — открывает «Центр синхронизации».
class CashierOutboxHeaderChip extends ConsumerWidget {
  const CashierOutboxHeaderChip({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final summary = ref.watch(outboxSummaryProvider).value ?? const OutboxSummary();
    if (summary.isEmpty) return const SizedBox.shrink();

    final hasError = summary.hasProblems;
    final color = hasError ? AppTheme.red(context) : AppTheme.orange(context);
    final label = hasError
        ? 'Ошибка: ${summary.failedNeedsReview}'
        : 'Очередь: ${summary.unsynced}';

    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: InkWell(
        key: const Key('cashier_outbox_header_chip'),
        onTap: () => showSyncCenterSheet(context),
        borderRadius: BorderRadius.circular(20),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: color.withAlpha(28),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: color.withAlpha(110)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                hasError ? Icons.sync_problem_rounded : Icons.schedule_rounded,
                size: 14,
                color: color,
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
