import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../database/database.dart';
import '../providers/connectivity_provider.dart';
import '../providers/pending_count_provider.dart';
import '../repositories/offline_outbox_repository.dart';
import '../repositories/sync_repository.dart';
import '../screens/sync_queue_screen.dart';
import '../services/incident_service.dart';
import '../services/offline_cache_store.dart';
import '../services/outbox_sync_service.dart';
import '../services/sync_worker.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';
import 'pending_conflict_dialog.dart';

final _syncCenterPendingChangesProvider =
    StreamProvider.autoDispose<List<PendingChangeDb>>((ref) {
  return ref.watch(syncRepositoryProvider).watchUnsyncedChanges();
});

/// Открывает единую шторку «Центр синхронизации» (касса + чаты + догоняющее сохранение).
Future<void> showSyncCenterSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const SyncCenterSheet(),
  );
}

/// Единая шторка «Центр синхронизации».
///
/// Объединяет в одном списке:
/// - `offline_outbox`: платежи кассы и сообщения/вложения чатов инцидентов;
/// - `pending_changes`: «догоняющее сохранение» (правки инцидентов, домов,
///   котельных, УК, лицевых счетов, фото).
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
      final outboxRes = await ref.read(offlineOutboxRepositoryProvider).retryAllFailed(
            organizationId: scope.organizationId,
            userId: scope.userId,
          );
      final legacyRes = await ref.read(syncRepositoryProvider).retryAllFailed();

      final syncedLegacy = await ref.read(syncWorkerProvider).syncNow();
      if (!mounted) return;
      final syncedOutbox = await ref.read(outboxSyncServiceProvider).syncNow();
      final totalSynced = syncedOutbox + syncedLegacy;
      final skippedConflicts =
          outboxRes.skippedConflicts + legacyRes.skippedConflicts;

      if (!mounted) return;
      if (skippedConflicts > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              totalSynced > 0
                  ? 'Отправлено операций: $totalSynced · пропущено конфликтов: $skippedConflicts (нужно сравнить)'
                  : 'Пропущено конфликтов: $skippedConflicts — откройте «Сравнить»',
            ),
            backgroundColor: AppTheme.orange(context),
          ),
        );
      } else if (totalSynced > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Отправлено операций: $totalSynced'),
            backgroundColor: AppTheme.green(context),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _sendingAll = false);
    }
  }

  Future<void> _retryPendingChange(PendingChangeDb change) async {
    final worker = ref.read(syncWorkerProvider);
    if (await retryWithConflictReview(context, ref, change)) {
      await worker.syncNow();
    }
  }

  /// Подтверждение локальной отмены/удаления записи `offline_outbox`.
  /// Для кассовых операций — двойное подтверждение с чекбоксом; для статуса
  /// `syncing` — дополнительное предупреждение, что запрос уже мог дойти до сервера.
  Future<void> _deleteOutboxItem(OfflineOutboxDb item) async {
    final isCashier = OutboxOperationType.isCashierOperation(item.operationType);
    final isSyncing = item.status == OutboxStatus.syncing;
    if (isSyncing) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Операция сейчас отправляется и не может быть удалена'),
        ),
      );
      return;
    }

    if (!isCashier) {
      final isChat = OutboxOperationType.isChatOperation(item.operationType);
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(isChat ? 'Удалить сообщение из очереди?' : 'Удалить операцию из очереди?'),
          content: Text(
            isChat
                ? 'Сообщение «${item.title}» не будет отправлено на сервер.'
                : '«${item.title}» будет отменено. Локальные вложения этой операции удалятся.',
            style: const TextStyle(fontSize: 13.5, height: 1.4),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              key: const Key('confirm_delete_outbox_item_btn'),
              style: FilledButton.styleFrom(backgroundColor: AppTheme.red(ctx)),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Удалить'),
            ),
          ],
        ),
      );
      if (!mounted || ok != true) return;
      try {
        final removed =
            await ref.read(offlineOutboxRepositoryProvider).deleteItem(item.id);
        if (removed == 0 && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content:
                  Text('Запись сейчас отправляется или уже синхронизирована'),
            ),
          );
        }
      } on StateError catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message)));
        }
      }
      return;
    }

    var acknowledged = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final danger = AppTheme.red(ctx);
          return AlertDialog(
            scrollable: true,
            title: Row(
              children: [
                IosSquircleIcon(
                  icon: Icons.warning_amber_rounded,
                  color: danger,
                  size: 34,
                ),
                const SizedBox(width: 10),
                const Expanded(child: Text('Отменить платёж из очереди?')),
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
                if (item.amount != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Сумма: ${item.amount!.toStringAsFixed(2)} ₽',
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
                  ),
                ],
                if (item.accountNumber?.trim().isNotEmpty == true) ...[
                  const SizedBox(height: 2),
                  Text(
                    'Лицевой счёт ${item.accountNumber}',
                    style: const TextStyle(fontSize: 12.5),
                  ),
                ],
                const SizedBox(height: 8),
                const Text(
                  'Эта операция будет отменена локально и НЕ уйдёт на сервер. '
                  'Если вы уже приняли деньги от плательщика, удаление создаст расхождение в кассе.',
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
                child: const Text('Назад'),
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
    final removed =
        await ref.read(offlineOutboxRepositoryProvider).deleteItem(item.id);
    if (removed == 0 && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Платёж сейчас отправляется и не может быть удалён'),
        ),
      );
    }
  }

  Future<void> _deletePendingChange(PendingChangeDb change) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удалить правку из очереди?'),
        content: const Text(
          'Изменение не будет отправлено на сервер и пропадёт. Отменить это нельзя.',
          style: TextStyle(fontSize: 13.5, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.red(ctx)),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (ok != true) return;

    final repo = ref.read(syncRepositoryProvider);
    final payload = SyncRepository.decodePayload(change);
    final id = change.entityId ?? 0;
    switch (change.entityType) {
      case 'incident' when change.actionType == 'create' && id < 0:
        await repo.deleteIncidentOffline(id);
      case 'incident_comment':
        final temp = payload['temp_comment_id'];
        if (temp is int) await repo.discardOfflineComment(temp);
      case 'incident_photo':
        final temp = payload['temp_photo_id'];
        if (temp is int) await repo.discardOfflinePhoto(temp);
      case 'account' when change.actionType == 'create' && id < 0:
        await ref.read(offlineCacheStoreProvider).deleteRecord(OfflineCollections.account, '$id');
      default:
        break;
    }
    await repo.deletePendingChange(change.id);
    if (change.entityType == 'incident' && id > 0 && !ref.read(isOfflineProvider)) {
      try {
        await ref.read(incidentServiceProvider).getIncident(id);
      } catch (_) {}
    }
  }

  @override
  Widget build(BuildContext context) {
    final outboxItemsAsync = ref.watch(outboxActiveItemsProvider);
    final legacyItemsAsync = ref.watch(_syncCenterPendingChangesProvider);
    final outboxSummary = ref.watch(outboxSummaryProvider).value ?? const OutboxSummary();
    final legacyCounts = ref.watch(pendingCountsProvider).value ?? const PendingCounts();
    final isOffline = ref.watch(isOfflineProvider);
    final outboxSyncing = ref.watch(outboxSyncActivityProvider).value?.isSyncing == true;
    final legacySyncing = ref.watch(syncActivityProvider).value?.isSyncing == true;
    final anySyncing = outboxSyncing || legacySyncing;
    final cs = Theme.of(context).colorScheme;

    final totalUnsynced = outboxSummary.unsynced + legacyCounts.unsynced;
    final hasAnyProblem = outboxSummary.hasProblems || legacyCounts.problems > 0;
    final outboxItems = outboxItemsAsync.value ?? const <OfflineOutboxDb>[];
    final legacyItems = legacyItemsAsync.value ?? const <PendingChangeDb>[];
    final isLoadingInitial =
        (outboxItemsAsync.isLoading && outboxItems.isEmpty) &&
        (legacyItemsAsync.isLoading && legacyItems.isEmpty);

    return DraggableScrollableSheet(
      initialChildSize: 0.75,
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
              subtitle: totalUnsynced == 0
                  ? 'Все очереди пусты'
                  : 'В очереди: $totalUnsynced'
                      '${outboxSummary.pendingAmount > 0 ? ' · касса ${_fmtRub(outboxSummary.pendingAmount)} ₽' : ''}',
              icon: Icons.sync_rounded,
              iconColor: hasAnyProblem
                  ? AppTheme.red(ctx)
                  : (totalUnsynced > 0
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
                      onPressed: (totalUnsynced == 0 || _sendingAll || anySyncing)
                          ? null
                          : _sendAll,
                      icon: (_sendingAll || anySyncing)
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
                        (_sendingAll || anySyncing)
                            ? 'Отправляем...'
                            : 'Отправить все сейчас',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Tooltip(
                    message: 'Офлайн-кэш и карты',
                    child: OutlinedButton(
                      onPressed: () {
                        Navigator.pop(ctx);
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => const SyncQueueScreen(),
                          ),
                        );
                      },
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                      ),
                      child: const Icon(Icons.offline_pin_outlined, size: 18),
                    ),
                  ),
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
                          'Нет подключения к серверу — все операции сохранены и уйдут автоматически при восстановлении связи.',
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
              child: isLoadingInitial
                  ? const Center(child: CircularProgressIndicator())
                  : (outboxItems.isEmpty && legacyItems.isEmpty)
                      ? IosEmptyState(
                          icon: Icons.cloud_done_rounded,
                          iconColor: AppTheme.green(ctx),
                          title: 'Все операции синхронизированы',
                          subtitle:
                              'Очереди кассы, чатов и локальных правок пусты — всё подтверждено сервером',
                        )
                      : ListView(
                          controller: scrollController,
                          padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
                          children: [
                            for (final item in outboxItems) ...[
                              _buildOutboxCard(ctx, item),
                              const SizedBox(height: 10),
                            ],
                            if (legacyItems.isNotEmpty && outboxItems.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 4, bottom: 8),
                                child: Text(
                                  'Догоняющее сохранение (${legacyItems.length})',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: cs.onSurface.withAlpha(140),
                                  ),
                                ),
                              ),
                            for (final change in legacyItems) ...[
                              _buildLegacyChangeCard(ctx, change),
                              const SizedBox(height: 10),
                            ],
                          ],
                        ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOutboxCard(BuildContext context, OfflineOutboxDb item) {
    final cs = Theme.of(context).colorScheme;
    final isFailed = item.status == OutboxStatus.failedNeedsReview;
    final isSyncing = item.status == OutboxStatus.syncing;
    final isChat = OutboxOperationType.isChatOperation(item.operationType);

    final Color color = isFailed
        ? AppTheme.red(context)
        : (isSyncing ? AppTheme.accent(context) : AppTheme.orange(context));
    final IconData icon = isFailed
        ? Icons.error_outline_rounded
        : (isSyncing
            ? Icons.sync_rounded
            : (isChat ? Icons.chat_bubble_outline_rounded : Icons.schedule_rounded));
    final String statusLabel = isFailed
        ? 'Ошибка отправки'
        : (isSyncing ? 'Отправляется...' : 'Ожидает отправки');
    final String categoryLabel = isChat ? 'Чат'
        : OutboxOperationType.isCashierOperation(item.operationType) ? 'Касса'
        : item.operationType == OutboxOperationType.fileImport ? 'Импорт' : 'Правка';
    final conflict = isFailed && OfflineOutboxRepository.decodePayload(item)['_server_conflict'] != null;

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
                        IosStatusPill(
                          label: categoryLabel,
                          color: isChat ? AppTheme.accent(context) : AppTheme.systemPurple,
                        ),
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
          const SizedBox(height: 10),
          Row(
            children: [
              if (isFailed) ...[
                Expanded(
                  child: FilledButton.tonalIcon(
                    key: Key('outbox_retry_${item.id}'),
                    onPressed: () => retryOutboxWithReview(context, ref, item),
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: Text(conflict ? 'Сравнить' : 'Повторить'),
                  ),
                ),
                const SizedBox(width: 8),
              ] else
                const Spacer(),
              Tooltip(
                message: isSyncing
                    ? 'Нельзя удалить во время отправки'
                    : (isFailed ? 'Удалить из очереди' : 'Отменить отправку'),
                child: OutlinedButton.icon(
                  key: Key('outbox_delete_${item.id}'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.red(context),
                    side: BorderSide(color: AppTheme.red(context).withAlpha(110)),
                  ),
                  onPressed: isSyncing ? null : () => _deleteOutboxItem(item),
                  icon: const Icon(Icons.delete_outline_rounded, size: 16),
                  label: Text(isSyncing
                      ? 'Отправляется…'
                      : (isFailed ? 'Удалить' : 'Отменить')),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  static const _legacyEntityNames = {
    'incident': 'Инцидент',
    'incident_comment': 'Комментарий',
    'incident_photo': 'Фото',
    'boiler_house': 'Котельная',
    'saved_location': 'Дом',
    'management_company': 'Управляющая компания',
    'account': 'Лицевой счёт',
  };

  static const _legacyActionNames = {
    'create': 'создание',
    'update': 'изменение',
    'delete': 'удаление',
    'comment': 'комментарий',
  };

  Widget _buildLegacyChangeCard(BuildContext context, PendingChangeDb change) {
    final cs = Theme.of(context).colorScheme;
    final payload = SyncRepository.decodePayload(change);
    final entity = _legacyEntityNames[change.entityType] ?? change.entityType;
    final action = _legacyActionNames[change.actionType] ?? change.actionType;
    final id = change.entityId ?? 0;
    final titleBuf = StringBuffer('$entity — $action');
    if (id > 0 && change.entityType == 'incident') titleBuf.write(' №$id');
    final detail = (payload['text'] ??
            payload['title'] ??
            payload['name'] ??
            payload['account_number'] ??
            payload['fio'])
        ?.toString();

    final (Color color, IconData icon, String statusLabel) =
        switch (change.syncStatus) {
      'failed' => (AppTheme.red(context), Icons.error_outline_rounded, 'Сервер отклонил'),
      'conflict' => (Colors.deepOrange, Icons.call_split_rounded, 'Конфликт'),
      'syncing' => (AppTheme.accent(context), Icons.sync_rounded, 'Отправляется...'),
      _ => (AppTheme.orange(context), Icons.schedule_rounded, 'Ожидает отправки'),
    };
    final isProblem = change.syncStatus == 'failed' || change.syncStatus == 'conflict';
    final isSyncing = change.syncStatus == 'syncing';

    return IosGlassCard(
      key: Key('legacy_change_${change.id}'),
      tintColor: isProblem ? color : null,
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
                      titleBuf.toString(),
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    if (detail != null && detail.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        detail,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: cs.onSurface.withAlpha(170),
                        ),
                      ),
                    ],
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        IosStatusPill(label: 'Правка', color: AppTheme.accent(context)),
                        IosStatusPill(label: statusLabel, color: color),
                        Text(
                          _fmtDateTime(change.createdAt),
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
          if (change.lastError != null &&
              change.lastError!.trim().isNotEmpty &&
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
                change.lastError!,
                style: TextStyle(fontSize: 12, color: color, height: 1.35),
              ),
            ),
          ],
          if (!isSyncing) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                if (isProblem) ...[
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: () => _retryPendingChange(change),
                      icon: const Icon(Icons.refresh_rounded, size: 16),
                      label: Text(
                        change.syncStatus == 'conflict'
                            ? 'Сравнить правки'
                            : 'Повторить',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                ] else
                  const Spacer(),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.red(context),
                    side: BorderSide(color: AppTheme.red(context).withAlpha(110)),
                  ),
                  onPressed: () => _deletePendingChange(change),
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
