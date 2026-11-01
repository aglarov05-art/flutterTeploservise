import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../database/database.dart';
import '../providers/connectivity_provider.dart';
import '../providers/offline_edit_permission.dart';
import '../providers/pending_count_provider.dart';
import '../repositories/sync_repository.dart';
import '../services/incident_service.dart';
import '../services/offline_cache_service.dart';
import '../services/offline_cache_store.dart';
import '../services/offline_tile_warmer.dart';
import '../services/sync_worker.dart';

final _unsyncedChangesProvider = StreamProvider.autoDispose<List<PendingChangeDb>>((ref) {
  return ref.watch(syncRepositoryProvider).watchUnsyncedChanges();
});

/// OFFLINE (фаза 4.2): очередь синхронизации и данные для работы без сети.
///
/// Что ещё не ушло на сервер и почему, «Повторить» / «Удалить» для
/// отклонённого, ручное обновление офлайн-данных и загрузка карты.
class SyncQueueScreen extends ConsumerWidget {
  const SyncQueueScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final changesAsync = ref.watch(_unsyncedChangesProvider);
    final counts = ref.watch(pendingCountsProvider).value ?? const PendingCounts();
    final isOffline = ref.watch(isOfflineProvider);
    final syncing = ref.watch(syncActivityProvider).value?.isSyncing == true;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Синхронизация'),
        actions: [
          if (counts.problems > 0)
            TextButton(
              onPressed: () => ref.read(syncRepositoryProvider).retryAllFailed().then(
                    (_) => ref.read(syncWorkerProvider).syncPending(),
                  ),
              child: const Text('Повторить все'),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _StatusCard(counts: counts, isOffline: isOffline, syncing: syncing),
          const SizedBox(height: 16),
          if (ref.watch(canEditOfflineProvider)) ...[
            const _OfflineDataCard(),
            const SizedBox(height: 16),
          ],
          Text('Очередь', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          changesAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => Text('Ошибка чтения очереди: $e'),
            data: (changes) => changes.isEmpty
                ? const Padding(
                    padding: EdgeInsets.symmetric(vertical: 24),
                    child: Center(child: Text('Все изменения отправлены')),
                  )
                : Column(
                    children: [for (final c in changes) _ChangeTile(change: c)],
                  ),
          ),
        ],
      ),
    );
  }
}

class _StatusCard extends ConsumerWidget {
  final PendingCounts counts;
  final bool isOffline;
  final bool syncing;

  const _StatusCard({required this.counts, required this.isOffline, required this.syncing});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final String text;
    final IconData icon;
    final Color color;
    if (counts.problems > 0) {
      text = 'Сервер не принял: ${pluralChanges(counts.problems)}';
      icon = Icons.sync_problem;
      color = Colors.red;
    } else if (counts.unsynced > 0) {
      text = isOffline
          ? 'Ждут связи: ${pluralChanges(counts.unsynced)}'
          : 'В очереди: ${pluralChanges(counts.unsynced)}';
      icon = Icons.cloud_upload_outlined;
      color = Colors.orange;
    } else {
      text = 'Синхронизировано';
      icon = Icons.cloud_done_outlined;
      color = Colors.green;
    }

    return Card(
      child: ListTile(
        leading: Icon(icon, color: color),
        title: Text(text),
        subtitle: isOffline ? const Text('Нет связи с сервером') : null,
        trailing: syncing
            ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
            : IconButton(
                tooltip: 'Отправить сейчас',
                icon: const Icon(Icons.sync),
                onPressed: isOffline || counts.unsynced == 0
                    ? null
                    : () => ref.read(syncWorkerProvider).syncPending(),
              ),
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
    final warmer = ref.watch(offlineTileWarmerProvider);

    String fmt(DateTime d) {
      final l = d.toLocal();
      String two(int v) => v.toString().padLeft(2, '0');
      return '${two(l.day)}.${two(l.month)}.${l.year} ${two(l.hour)}:${two(l.minute)}';
    }

    final stale = warmedAt != null &&
        DateTime.now().difference(warmedAt) > OfflineCacheService.staleAfter;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Данные для работы без сети', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(
              warmedAt == null
                  ? 'Ещё не загружались'
                  : 'Обновлены ${fmt(warmedAt)}${stale ? ' — могли устареть' : ''}',
              style: TextStyle(color: stale ? Colors.orange.shade800 : null),
            ),
            const SizedBox(height: 4),
            const Text(
              'Лицевые счета, последние начисления, УК и сотрудники. '
              'Инциденты, дома и котельные обновляются постоянно.',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonalIcon(
                  onPressed: isOffline || _warming ? null : _refresh,
                  icon: _warming
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.download),
                  label: const Text('Обновить сейчас'),
                ),
                ValueListenableBuilder<TileWarmProgress>(
                  valueListenable: warmer.progress,
                  builder: (context, p, _) => p.running
                      ? OutlinedButton.icon(
                          onPressed: warmer.cancel,
                          icon: const Icon(Icons.stop),
                          label: Text('Карта: ${p.done}/${p.total}'),
                        )
                      : OutlinedButton.icon(
                          onPressed: isOffline
                              ? null
                              : () => warmer.warmAroundObjects(force: true),
                          icon: const Icon(Icons.map_outlined),
                          label: const Text('Загрузить карту'),
                        ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            const Text(
              'Карта: окрестности котельных и домов, до ~60 МБ.',
              style: TextStyle(fontSize: 11),
            ),
          ],
        ),
      ),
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
    final payload = SyncRepository.decodePayload(change);
    final entity = _entityNames[change.entityType] ?? change.entityType;
    final action = _actionNames[change.actionType] ?? change.actionType;
    final id = change.entityId ?? 0;
    final title = StringBuffer('$entity — $action');
    if (id > 0 && change.entityType == 'incident') title.write(' №$id');
    final detail = _detail(payload);

    final (Color color, IconData icon, String status) = switch (change.syncStatus) {
      'failed' => (Colors.red, Icons.error_outline, 'Сервер отклонил'),
      'conflict' => (Colors.deepOrange, Icons.call_split, 'Конфликт'),
      'syncing' => (Colors.blue, Icons.sync, 'Отправляется'),
      _ => (Colors.orange, Icons.schedule, 'Ждёт отправки'),
    };
    final problem = change.syncStatus == 'failed' || change.syncStatus == 'conflict';

    return Card(
      child: ListTile(
        leading: Icon(icon, color: color),
        title: Text(title.toString()),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (detail != null) Text(detail, maxLines: 2, overflow: TextOverflow.ellipsis),
            Text(
              '$status · ${_time(change.createdAt)}'
              '${(change.retryCount ?? 0) > 0 ? ' · попыток: ${change.retryCount}' : ''}',
              style: TextStyle(fontSize: 12, color: color),
            ),
            if (change.lastError != null && change.syncStatus != 'syncing')
              Text(change.lastError!, style: const TextStyle(fontSize: 12)),
          ],
        ),
        isThreeLine: true,
        trailing: change.syncStatus == 'syncing'
            ? null
            : PopupMenuButton<String>(
                onSelected: (v) => v == 'retry' ? _retry(ref) : _delete(context, ref),
                itemBuilder: (_) => [
                  if (problem)
                    PopupMenuItem(
                      value: 'retry',
                      // Повтор конфликта применяет правку поверх чужой версии.
                      child: Text(change.syncStatus == 'conflict'
                          ? 'Применить мою правку'
                          : 'Повторить'),
                    ),
                  const PopupMenuItem(value: 'delete', child: Text('Удалить из очереди')),
                ],
              ),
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

  Future<void> _retry(WidgetRef ref) async {
    await ref.read(syncRepositoryProvider).retryPendingChange(change.id);
    await ref.read(syncWorkerProvider).syncPending();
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
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Удалить', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (ok != true) return;

    final repo = ref.read(syncRepositoryProvider);
    final payload = SyncRepository.decodePayload(change);
    final id = change.entityId ?? 0;
    // Вместе с изменением убираем и его локальный след, иначе на экране
    // осталось бы то, чего на сервере никогда не будет.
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
    // Отменённая правка (или удаление) существующего инцидента: вернуть
    // серверную версию. Без связи она придёт при следующей синхронизации.
    if (change.entityType == 'incident' && id > 0 && !ref.read(isOfflineProvider)) {
      try {
        await ref.read(incidentServiceProvider).getIncident(id);
      } catch (_) {}
    }
  }
}
