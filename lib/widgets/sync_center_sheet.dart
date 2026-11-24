import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../database/database.dart';
import '../providers/connectivity_provider.dart';
import '../providers/pending_count_provider.dart';
import '../repositories/offline_outbox_repository.dart';
import '../screens/sync_queue_screen.dart';
import '../services/outbox_sync_service.dart';
import '../services/sync_worker.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';

/// Открывает шторку «Центр синхронизации» кассы.
Future<void> showSyncCenterSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const SyncCenterSheet(),
  );
}

/// Шторка «Центр синхронизации» — список всех ожидающих и ошибочных операций
/// кассы (`offline_outbox`) с ручной отправкой, повтором и двойным
/// подтверждением удаления.
class SyncCenterSheet extends ConsumerStatefulWidget {
  const SyncCenterSheet({super.key});

  @override
  ConsumerState<SyncCenterSheet> createState() => _SyncCenterSheetState();
}

class _SyncCenterSheetState extends ConsumerState<SyncCenterSheet> {
  bool _sendingAll = false;

  Future<void> _sendAll() async {
    if (_sendingAll) return;
    setState(() => _sendingAll = true);
    try {
      final scope = ref.read(outboxActorScopeProvider);
      await ref.read(offlineOutboxRepositoryProvider).retryAllFailed(
            organizationId: scope.organizationId,
            userId: scope.userId,
          );
      final synced = await ref.read(outboxSyncServiceProvider).syncNow();
      ref.read(syncWorkerProvider).syncPending().ignore();
      if (!mounted) return;
      if (synced > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Отправлено операций: $synced'),
            backgroundColor: AppTheme.green(context),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _sendingAll = false);
    }
  }

  Future<void> _retryOne(OfflineOutboxDb item) async {
    await ref.read(offlineOutboxRepositoryProvider).retryItem(item.id);
    await ref.read(outboxSyncServiceProvider).syncNow();
  }

  /// Двойное подтверждение удаления платежа из очереди (защита от случайной потери).
  Future<void> _deleteWithDoubleConfirm(OfflineOutboxDb item) async {
    var acknowledged = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final danger = AppTheme.red(ctx);
          return AlertDialog(
            title: Row(
              children: [
                IosSquircleIcon(
                  icon: Icons.warning_amber_rounded,
                  color: danger,
                  size: 34,
                ),
                const SizedBox(width: 10),
                const Expanded(child: Text('Удалить платёж из очереди?')),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.title,
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Эта операция НЕ будет отправлена на сервер. Если вы уже '
                  'приняли деньги от плательщика, удаление создаст расхождение в кассе.',
                  style: TextStyle(fontSize: 13, height: 1.4),
                ),
                const SizedBox(height: 12),
                CheckboxListTile(
                  value: acknowledged,
                  onChanged: (v) =>
                      setDialogState(() => acknowledged = v == true),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  dense: true,
                  title: const Text(
                    'Подтверждаю: платёж сверен с кассой и не должен уйти на сервер',
                    style: TextStyle(fontSize: 12.5),
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Отмена'),
              ),
              FilledButton(
                key: const Key('confirm_delete_outbox_item_btn'),
                style: FilledButton.styleFrom(backgroundColor: danger),
                onPressed: acknowledged ? () => Navigator.pop(ctx, true) : null,
                child: const Text('Удалить навсегда'),
              ),
            ],
          );
        },
      ),
    );
    if (confirmed != true) return;
    await ref.read(offlineOutboxRepositoryProvider).deleteItem(item.id);
  }

  @override
  Widget build(BuildContext context) {
    final itemsAsync = ref.watch(outboxActiveItemsProvider);
    final summary = ref.watch(outboxSummaryProvider).value ?? const OutboxSummary();
    final isOffline = ref.watch(isOfflineProvider);
    final syncing = ref.watch(outboxSyncActivityProvider).value?.isSyncing == true;
    final genericUnsynced = ref.watch(pendingCountsProvider).value?.unsynced ?? 0;
    final cs = Theme.of(context).colorScheme;

    return DraggableScrollableSheet(
      initialChildSize: 0.72,
      minChildSize: 0.45,
      maxChildSize: 0.94,
      expand: false,
      builder: (ctx, scrollController) => Container(
        decoration: BoxDecoration(
          color: Theme.of(ctx).scaffoldBackgroundColor,
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(AppTheme.sheetCornerRadius),
          ),
        ),
        child: Column(
          children: [
            IosSheetHeader(
              title: 'Центр синхронизации',
              subtitle: summary.isEmpty
                  ? 'Очередь кассы пуста'
                  : 'В очереди: ${summary.unsynced}'
                      '${summary.pendingAmount > 0 ? ' · ${_fmtRub(summary.pendingAmount)} ₽' : ''}',
              icon: Icons.sync_rounded,
              iconColor: summary.hasProblems
                  ? AppTheme.red(ctx)
                  : (summary.unsynced > 0
                      ? AppTheme.orange(ctx)
                      : AppTheme.green(ctx)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      key: const Key('sync_center_send_all_btn'),
                      onPressed: (summary.isEmpty || _sendingAll || syncing)
                          ? null
                          : _sendAll,
                      icon: (_sendingAll || syncing)
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.cloud_upload_rounded, size: 18),
                      label: Text(
                        (_sendingAll || syncing)
                            ? 'Отправляем...'
                            : 'Отправить все сейчас',
                      ),
                    ),
                  ),
                  if (genericUnsynced > 0) ...[
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: () {
                        Navigator.pop(ctx);
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => const SyncQueueScreen(),
                          ),
                        );
                      },
                      icon: const Icon(Icons.list_alt_rounded, size: 17),
                      label: Text('Прочие ($genericUnsynced)'),
                    ),
                  ],
                ],
              ),
            ),
            if (isOffline)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: IosGlassCard(
                  tintColor: AppTheme.orange(ctx),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: Row(
                    children: [
                      Icon(Icons.cloud_off_rounded,
                          size: 16, color: AppTheme.orange(ctx)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Нет подключения к серверу — платежи отправятся автоматически при восстановлении связи.',
                          style: TextStyle(
                            fontSize: 12,
                            color: cs.onSurface.withAlpha(210),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            Expanded(
              child: itemsAsync.when(
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (_, _) => const IosEmptyState(
                  icon: Icons.error_outline_rounded,
                  title: 'Не удалось прочитать очередь',
                  subtitle: 'Попробуйте открыть центр синхронизации ещё раз',
                ),
                data: (items) {
                  if (items.isEmpty) {
                    return IosEmptyState(
                      icon: Icons.cloud_done_rounded,
                      iconColor: AppTheme.green(ctx),
                      title: 'Все платежи синхронизированы',
                      subtitle:
                          'Локальная очередь кассы пуста — все операции подтверждены сервером',
                    );
                  }
                  return ListView.separated(
                    controller: scrollController,
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
                    itemCount: items.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (ctx, i) => _buildItemCard(ctx, items[i]),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildItemCard(BuildContext context, OfflineOutboxDb item) {
    final cs = Theme.of(context).colorScheme;
    final isFailed = item.status == OutboxStatus.failedNeedsReview;
    final isSyncing = item.status == OutboxStatus.syncing;

    final Color color = isFailed
        ? AppTheme.red(context)
        : (isSyncing ? AppTheme.accent(context) : AppTheme.orange(context));
    final IconData icon = isFailed
        ? Icons.error_outline_rounded
        : (isSyncing ? Icons.sync_rounded : Icons.schedule_rounded);
    final String statusLabel = isFailed
        ? 'Ошибка отправки'
        : (isSyncing ? 'Отправляется...' : 'Ожидает отправки');

    return IosGlassCard(
      tintColor: isFailed ? color : null,
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              IosSquircleIcon(icon: icon, color: color, size: 34),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        IosStatusPill(label: statusLabel, color: color),
                        Text(
                          _fmtDateTime(item.clientCreatedAt),
                          style: TextStyle(
                            fontSize: 11.5,
                            color: cs.onSurface.withAlpha(140),
                          ),
                        ),
                        if (item.retryCount > 0)
                          Text(
                            '· попыток: ${item.retryCount}',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: cs.onSurface.withAlpha(140),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (item.lastErrorRu != null &&
              item.lastErrorRu!.trim().isNotEmpty &&
              !isSyncing) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: color.withAlpha(20),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: color.withAlpha(60)),
              ),
              child: Text(
                item.lastErrorRu!,
                style: TextStyle(fontSize: 12, color: color, height: 1.35),
              ),
            ),
          ],
          if (isFailed) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    key: Key('outbox_retry_${item.id}'),
                    onPressed: () => _retryOne(item),
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('Повторить'),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  key: Key('outbox_delete_${item.id}'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.red(context),
                    side: BorderSide(color: AppTheme.red(context).withAlpha(110)),
                  ),
                  onPressed: () => _deleteWithDoubleConfirm(item),
                  icon: const Icon(Icons.delete_outline_rounded, size: 16),
                  label: const Text('Удалить'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  static String _fmtDateTime(DateTime dt) {
    final l = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(l.day)}.${two(l.month)} ${two(l.hour)}:${two(l.minute)}';
  }

  static String _fmtRub(double val) {
    return val.toStringAsFixed(2).replaceAll(RegExp(r'\.?0+$'), '');
  }
}
