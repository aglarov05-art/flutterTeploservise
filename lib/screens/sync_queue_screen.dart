import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../database/database.dart';
import '../providers/connectivity_provider.dart';
import '../providers/offline_edit_permission.dart';
import '../providers/pending_count_provider.dart';
import '../repositories/offline_outbox_repository.dart';
import '../repositories/sync_repository.dart';
import '../services/incident_service.dart';
import '../services/offline_cache_service.dart';
import '../services/offline_cache_store.dart';
import '../services/offline_tile_warmer.dart';
import '../services/outbox_sync_service.dart';
import '../services/sync_worker.dart';
import '../services/reconnect_sync.dart';
import '../utils/app_theme.dart';
import '../widgets/ios_ui.dart';
import '../widgets/pending_conflict_dialog.dart';

final _unsyncedChangesProvider = StreamProvider.autoDispose<List<PendingChangeDb>>((ref) {
  return ref.watch(syncRepositoryProvider).watchUnsyncedChanges();
});

/// OFFLINE (фаза 4.2): очередь синхронизации и данные для работы без сети.
class SyncQueueScreen extends ConsumerWidget {
  const SyncQueueScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final changesAsync = ref.watch(_unsyncedChangesProvider);
    final outboxItems = ref.watch(outboxActiveItemsProvider).value ?? const <OfflineOutboxDb>[];
    final baseCounts = ref.watch(pendingCountsProvider).value ?? const PendingCounts();
    final isOffline = ref.watch(isOfflineProvider);
    final syncing = ref.watch(syncActivityProvider).value?.isSyncing == true ||
        ref.watch(outboxSyncActivityProvider).value?.isSyncing == true;

    final outboxFailed = outboxItems
        .where((i) => i.status == OutboxStatus.failedNeedsReview)
        .length;
    final outboxSyncing =
        outboxItems.where((i) => i.status == OutboxStatus.syncing).length;
    final outboxPending = outboxItems.length - outboxFailed - outboxSyncing;

    final counts = PendingCounts(
      pending: baseCounts.pending + outboxPending,
      syncing: baseCounts.syncing + outboxSyncing,
      failed: baseCounts.failed + outboxFailed,
      conflict: baseCounts.conflict,
    );

    Future<void> syncAllNow() async {
      final actor = ref.read(outboxActorScopeProvider);
      await syncAfterReconnect(
        worker: ref.read(syncWorkerProvider),
        sender: ref.read(outboxSyncServiceProvider),
        isCurrent: () {
          if (!context.mounted || ref.read(isOfflineProvider)) return false;
          final current = ref.read(outboxActorScopeProvider);
          return current.userId == actor.userId && current.organizationId == actor.organizationId;
        },
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Синхронизация'),
        actions: [
          if (counts.problems > 0)
            TextButton(
              onPressed: () async {
                final scope = ref.read(outboxActorScopeProvider);
                await ref.read(syncRepositoryProvider).retryAllFailed();
                await ref.read(offlineOutboxRepositoryProvider).retryAllFailed(
                      organizationId: scope.organizationId,
                      userId: scope.userId,
                    );
                await syncAllNow();
              },
              child: const Text('Повторить все'),
            ),
        ],
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: IosAdaptiveBody(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
            children: [
              _StatusCard(
                counts: counts,
                isOffline: isOffline,
                syncing: syncing,
                onSyncNow: syncAllNow,
              ),
              const SizedBox(height: 18),
              if (ref.watch(canReadOfflineProvider)) ...[
                const IosSectionHeader('Данные для работы без сети'),
                const _OfflineDataCard(),
                const SizedBox(height: 22),
              ],
              const IosSectionHeader('Очередь отправки'),
              if (outboxItems.isNotEmpty) ...[
                for (final item in outboxItems)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: IosGlassCard(
                      tintColor: item.status == OutboxStatus.failedNeedsReview
                          ? AppTheme.red(context)
                          : AppTheme.orange(context),
                      padding: const EdgeInsets.all(14),
                      child: Row(
                        children: [
                          IosSquircleIcon(
                            icon: OutboxOperationType.isChatOperation(item.operationType)
                                ? Icons.chat_bubble_outline_rounded
                                : Icons.point_of_sale_rounded,
                            color: item.status == OutboxStatus.failedNeedsReview
                                ? AppTheme.red(context)
                                : AppTheme.orange(context),
                            size: 36,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item.title.isNotEmpty ? item.title : item.operationType,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 14,
                                  ),
                                ),
                                if ((item.lastErrorRu ?? '').isNotEmpty)
                                  Text(
                                    item.lastErrorRu!,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: AppTheme.red(context),
                                    ),
                                  )
                                else
                                  Text(
                                    'Статус: ${item.status} (попыток: ${item.retryCount})',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onSurface
                                          .withAlpha(150),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          if (item.status == OutboxStatus.failedNeedsReview)
                            IconButton(
                              tooltip: OfflineOutboxRepository.decodePayload(item)['_server_conflict'] != null
                                  ? 'Сравнить' : 'Повторить',
                              icon: Icon(OfflineOutboxRepository.decodePayload(item)['_server_conflict'] != null
                                  ? Icons.compare_arrows : Icons.refresh_rounded, size: 20),
                              onPressed: () => retryOutboxWithReview(context, ref, item),
                            ),
                          IconButton(
                            tooltip: 'Удалить из очереди',
                            icon: Icon(
                              Icons.delete_outline_rounded,
                              size: 20,
                              color: AppTheme.red(context),
                            ),
                            onPressed: () => ref
                                .read(offlineOutboxRepositoryProvider)
                                .deleteItem(item.id),
                          ),
                        ],
                      ),
                    ),
                  ),
                const SizedBox(height: 6),
              ],
              changesAsync.when(
                loading: () => const Padding(
                  padding: EdgeInsets.all(32),
                  child: Center(child: CircularProgressIndicator()),
                ),
                error: (e, _) => IosGlassCard(
                  tintColor: AppTheme.red(context),
                  padding: const EdgeInsets.all(16),
                  child: Text('Ошибка чтения очереди: $e'),
                ),
                data: (changes) => (changes.isEmpty && outboxItems.isEmpty)
                    ? IosGlassCard(
                        padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
                        child: Column(
                          children: [
                            IosSquircleIcon(
                              icon: Icons.cloud_done_rounded,
                              color: AppTheme.green(context),
                              size: 46,
                              iconSize: 24,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              'Все изменения отправлены',
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.onSurface,
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Локальная очередь пуста — данные синхронизированы с сервером',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.onSurface.withAlpha(135),
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                      )
                    : Column(
                        children: [
                          for (final c in changes)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: _ChangeTile(change: c),
                            ),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatusCard extends ConsumerWidget {
  final PendingCounts counts;
  final bool isOffline;
  final bool syncing;
  final VoidCallback onSyncNow;

  const _StatusCard({
    required this.counts,
    required this.isOffline,
    required this.syncing,
    required this.onSyncNow,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final String text;
    final IconData icon;
    final Color color;
    if (counts.problems > 0) {
      text = 'Сервер не принял: ${pluralChanges(counts.problems)}';
      icon = Icons.sync_problem_rounded;
      color = AppTheme.red(context);
    } else if (counts.unsynced > 0) {
      text = isOffline
          ? 'Ждут связи: ${pluralChanges(counts.unsynced)}'
          : 'В очереди: ${pluralChanges(counts.unsynced)}';
      icon = Icons.cloud_upload_rounded;
      color = AppTheme.orange(context);
    } else {
      text = 'Синхронизировано';
      icon = Icons.cloud_done_rounded;
      color = AppTheme.green(context);
    }

    return IosGlassCard(
      tintColor: color,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      child: Row(
        children: [
          IosSquircleIcon(icon: icon, color: color, size: 42, iconSize: 22),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  text,
                  style: TextStyle(
                    color: onSurface,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.2,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  isOffline
                      ? 'Нет связи с сервером — правки сохранены на устройстве'
                      : (counts.isEmpty
                          ? 'Подключение стабильно, все данные актуальны'
                          : 'Нажмите синхронизацию для немедленной отправки'),
                  style: TextStyle(color: onSurface.withAlpha(145), fontSize: 12.5),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          syncing
              ? const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2.2),
                )
              : IosCircleIconButton(
                  tooltip: 'Отправить сейчас',
                  icon: Icons.sync_rounded,
                  iconColor: isOffline || counts.unsynced == 0
                      ? onSurface.withAlpha(70)
                      : color,
                  onPressed: isOffline || counts.unsynced == 0
                      ? null
                      : onSyncNow,
                ),
        ],
      ),
    );
  }
}

class _OfflineDataCard extends ConsumerStatefulWidget {
  const _OfflineDataCard();

  @override
  ConsumerState<_OfflineDataCard> createState() => _OfflineDataCardState();
}

class _OfflineDataCardState extends ConsumerState<_OfflineDataCard> {
  bool _warming = false;

  Future<void> _refresh() async {
    setState(() => _warming = true);
    try {
      await ref.read(offlineCacheServiceProvider).warmCache(force: true);
    } finally {
      if (mounted) setState(() => _warming = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final warmedAt = ref.watch(offlineCacheFreshnessProvider).value;
    final isOffline = ref.watch(isOfflineProvider);
    final cacheService = ref.watch(offlineCacheServiceProvider);
    final warmer = ref.watch(offlineTileWarmerProvider);
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final orange = AppTheme.orange(context);

    String fmt(DateTime d) {
      final l = d.toLocal();
      String two(int v) => v.toString().padLeft(2, '0');
      return '${two(l.day)}.${two(l.month)}.${l.year} ${two(l.hour)}:${two(l.minute)}';
    }

    final stale = warmedAt != null &&
        DateTime.now().difference(warmedAt) > OfflineCacheService.staleAfter;

    return ValueListenableBuilder<OfflineWarmProgress>(
      valueListenable: cacheService.progress,
      builder: (context, warmProgress, _) {
        final busy = _warming || warmProgress.running;
        return IosGlassCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  IosSquircleIcon(
                    icon: Icons.offline_pin_rounded,
                    color: stale ? orange : AppTheme.accent(context),
                    size: 36,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          busy
                              ? (warmProgress.currentLabel.isNotEmpty
                                  ? 'Загрузка: ${warmProgress.currentLabel}'
                                  : 'Загрузка базы на устройство...')
                              : (warmedAt == null
                                  ? 'Кэш ещё не загружался'
                                  : 'Обновлены ${fmt(warmedAt)}'),
                          style: TextStyle(
                            color: stale && !busy ? orange : onSurface,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (busy && warmProgress.totalSections > 0)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: LinearProgressIndicator(
                              value: warmProgress.fraction,
                              minHeight: 4,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          )
                        else if (stale)
                          Text(
                            'Данные могли устареть — рекомендуется обновить',
                            style: TextStyle(color: orange, fontSize: 12),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                busy
                    ? 'Разделы ${warmProgress.doneSections} из ${warmProgress.totalSections} · '
                      'Лицевые счета ${warmProgress.downloadedAccounts} · Документы ${warmProgress.downloadedDocs}'
                    : warmProgress.lastError != null
                        ? 'Не все разделы обновились. Доступны ранее сохранённые данные. Повторите загрузку при устойчивой связи.'
                        : 'Загружаются доступные вам разделы, включая всю историю платёжных документов и кассовых операций. '
                          'Перед работой без сети дождитесь завершения загрузки.',
                style: TextStyle(fontSize: 12.5, color: onSurface.withAlpha(145), height: 1.35),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: isOffline || busy ? null : _refresh,
                    icon: busy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.download_rounded, size: 18),
                    label: Text(
                      busy && warmProgress.totalSections > 0
                          ? 'Загрузка ${warmProgress.doneSections}/${warmProgress.totalSections}'
                          : 'Обновить сейчас',
                    ),
                  ),
                  ValueListenableBuilder<TileWarmProgress>(
                    valueListenable: warmer.progress,
                    builder: (context, p, _) => p.running
                        ? OutlinedButton.icon(
                            onPressed: warmer.cancel,
                            icon: const Icon(Icons.stop_rounded, size: 18),
                            label: Text('Карта: ${p.done}/${p.total}'),
                          )
                        : OutlinedButton.icon(
                            onPressed: isOffline
                                ? null
                                : () => warmer.warmAroundObjects(force: true),
                            icon: const Icon(Icons.map_outlined, size: 18),
                            label: const Text('Загрузить карту'),
                          ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                'Карта: окрестности котельных и домов, до ~60 МБ.',
                style: TextStyle(fontSize: 11.5, color: onSurface.withAlpha(115)),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ChangeTile extends ConsumerWidget {
  final PendingChangeDb change;

  const _ChangeTile({required this.change});

  static const _entityNames = {
    'incident': 'Инцидент',
    'incident_comment': 'Комментарий',
    'incident_photo': 'Фото',
    'boiler_house': 'Котельная',
    'saved_location': 'Дом',
    'management_company': 'Управляющая компания',
    'account': 'Лицевой счёт',
  };

  static const _actionNames = {
    'create': 'создание',
    'update': 'изменение',
    'delete': 'удаление',
    'comment': 'комментарий',
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final payload = SyncRepository.decodePayload(change);
    final entity = _entityNames[change.entityType] ?? change.entityType;
    final action = _actionNames[change.actionType] ?? change.actionType;
    final id = change.entityId ?? 0;
    final title = StringBuffer('$entity — $action');
    if (id > 0 && change.entityType == 'incident') title.write(' №$id');
    final detail = _detail(payload);

    final (Color color, IconData icon, String status) = switch (change.syncStatus) {
      'failed' => (AppTheme.red(context), Icons.error_outline_rounded, 'Сервер отклонил'),
      'conflict' => (Colors.deepOrange, Icons.call_split_rounded, 'Конфликт'),
      'syncing' => (AppTheme.accent(context), Icons.sync_rounded, 'Отправляется'),
      _ => (AppTheme.orange(context), Icons.schedule_rounded, 'Ждёт отправки'),
    };
    final problem = change.syncStatus == 'failed' || change.syncStatus == 'conflict';

    return IosGlassCard(
      tintColor: problem ? color : null,
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IosSquircleIcon(icon: icon, color: color, size: 34),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title.toString(),
                  style: TextStyle(
                    color: onSurface,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (detail != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    detail,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: onSurface.withAlpha(165), fontSize: 13),
                  ),
                ],
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    IosStatusPill(label: status, color: color),
                    Text(
                      '${_time(change.createdAt)}'
                      '${(change.retryCount ?? 0) > 0 ? ' · попыток: ${change.retryCount}' : ''}',
                      style: TextStyle(fontSize: 11.5, color: onSurface.withAlpha(125)),
                    ),
                  ],
                ),
                if (change.lastError != null && change.syncStatus != 'syncing') ...[
                  const SizedBox(height: 6),
                  Text(
                    change.lastError!,
                    style: TextStyle(fontSize: 12, color: color),
                  ),
                ],
              ],
            ),
          ),
          if (change.syncStatus != 'syncing')
            PopupMenuButton<String>(
              icon: Icon(Icons.more_horiz_rounded, color: onSurface.withAlpha(150)),
              onSelected: (v) => v == 'retry' ? _retry(context, ref) : _delete(context, ref),
              itemBuilder: (_) => [
                if (problem)
                  PopupMenuItem(
                    value: 'retry',
                    child: Text(change.syncStatus == 'conflict'
                        ? 'Сравнить правки'
                        : 'Повторить'),
                  ),
                const PopupMenuItem(value: 'delete', child: Text('Удалить из очереди')),
              ],
            ),
        ],
      ),
    );
  }

  String? _detail(Map<String, dynamic> p) {
    final text = p['text'] ?? p['title'] ?? p['name'] ?? p['account_number'] ?? p['fio'];
    return text?.toString();
  }

  static String _time(DateTime d) {
    final l = d.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(l.day)}.${two(l.month)} ${two(l.hour)}:${two(l.minute)}';
  }

  Future<void> _retry(BuildContext context, WidgetRef ref) async {
    final worker = ref.read(syncWorkerProvider);
    if (await retryWithConflictReview(context, ref, change)) {
      await worker.syncPending();
    }
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удалить из очереди?'),
        content: const Text(
          'Изменение не будет отправлено на сервер и пропадёт. '
          'Отменить это нельзя.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.red(context)),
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
}
