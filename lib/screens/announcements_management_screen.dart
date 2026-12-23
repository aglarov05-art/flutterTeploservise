import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/announcement_models.dart';
import '../models/permission_key.dart';
import '../services/announcement_service.dart';
import '../services/permission_service.dart';
import '../utils/app_theme.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/ios_ui.dart';
import 'announcement_editor_screen.dart';
import 'whatsapp_broadcast_screen.dart' if (dart.library.js_interop) 'web_modules.dart' show WhatsappBroadcastScreen;

/// Управление срочными объявлениями жильцам (Активные / Запланированные / Завершённые).
class AnnouncementsManagementScreen extends ConsumerStatefulWidget {
  const AnnouncementsManagementScreen({super.key});

  @override
  ConsumerState<AnnouncementsManagementScreen> createState() =>
      _AnnouncementsManagementScreenState();
}

class _AnnouncementsManagementScreenState
    extends ConsumerState<AnnouncementsManagementScreen>
    with RealtimeScreenMixin<AnnouncementsManagementScreen> {
  String _tab = 'active';
  StaffAnnouncementsPage? _page;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
    subscribeRealtime(
      {'resident_announcement', 'account', 'saved_location'},
      readsFromServer: true,
      onEvents: (_) => _load(silent: true),
    );
  }

  int _liveRequest = 0;

  Future<void> _load({bool silent = false}) async {
    final load = ++_liveRequest;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final page = await ref
          .read(announcementServiceProvider)
          .listAnnouncements(tab: _tab);
      if (!mounted || load != _liveRequest) return;
      setState(() {
        _page = page;
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || load != _liveRequest) return;
      if (!silent || _page == null) {
        setState(() {
          _error = '$e';
          _loading = false;
        });
      }
    }
  }

  Future<void> _openWhatsappBroadcast() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const WhatsappBroadcastScreen()),
    );
  }

  Future<void> _openEditor([StaffAnnouncementItem? existing]) async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => AnnouncementEditorScreen(existing: existing),
      ),
    );
    if (changed == true && mounted) _load();
  }

  Future<void> _stop(StaffAnnouncementItem item) async {
    try {
      await ref.read(announcementServiceProvider).stopAnnouncement(item.id);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: const Text('Показ объявления остановлен'),
          backgroundColor: AppTheme.orange(context),
        ));
        _load();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Ошибка: $e'),
          backgroundColor: AppTheme.red(context),
        ));
      }
    }
  }

  Future<void> _extend(StaffAnnouncementItem item) async {
    final hours = await showModalBottomSheet<int>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(
              title: Text(
                'Продлить срок показа',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            for (final (h, label) in const [
              (6, '+ 6 часов'),
              (24, '+ 24 часа (1 день)'),
              (72, '+ 3 дня'),
              (168, '+ 7 дней'),
            ])
              ListTile(
                leading: const Icon(Icons.more_time_rounded),
                title: Text(label),
                onTap: () => Navigator.pop(ctx, h),
              ),
          ],
        ),
      ),
    );
    if (hours == null) return;
    try {
      await ref
          .read(announcementServiceProvider)
          .extendAnnouncement(item.id, addHours: hours);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: const Text('Срок показа продлён'),
          backgroundColor: AppTheme.green(context),
        ));
        _load();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Ошибка продления: $e'),
          backgroundColor: AppTheme.red(context),
        ));
      }
    }
  }

  Future<void> _delete(StaffAnnouncementItem item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удалить объявление?'),
        content: Text('«${item.title}» и статистика его просмотров будут удалены.'),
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
    try {
      await ref.read(announcementServiceProvider).deleteAnnouncement(item.id);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: const Text('Объявление удалено'),
          backgroundColor: AppTheme.green(context),
        ));
        _load();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Ошибка удаления: $e'),
          backgroundColor: AppTheme.red(context),
        ));
      }
    }
  }

  Future<void> _showViews(StaffAnnouncementItem item) async {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.65,
        maxChildSize: 0.9,
        builder: (ctx, scrollCtrl) => _AnnouncementViewsSheet(
          announcementId: item.id,
          scrollController: scrollCtrl,
          formatDateTime: _fmtDt,
        ),
      ),
    );
  }

  String _fmtDt(DateTime? dt) {
    if (dt == null) return '—';
    final dd = dt.day.toString().padLeft(2, '0');
    final mm = dt.month.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mi = dt.minute.toString().padLeft(2, '0');
    return '$dd.$mm.${dt.year} $hh:$mi';
  }

  @override
  Widget build(BuildContext context) {
    final perms = ref.watch(permissionStateProvider);
    final canCreate = perms.hasPermission(PermissionKey.announcementCreate);
    final canUpdate = perms.hasPermission(PermissionKey.announcementUpdate);
    final canDelete = perms.hasPermission(PermissionKey.announcementDelete);
    final page = _page;
    final compact = MediaQuery.sizeOf(context).width < 520;

    return Scaffold(
      appBar: AppBar(
        title: Text('Объявления жильцам', maxLines: 2,
            style: compact ? const TextStyle(fontSize: 17) : null),
        actions: [
          if (!compact) ...[
            IosCircleIconButton(
              key: const Key('announcements_open_whatsapp_btn'),
              icon: Icons.chat_rounded,
              iconColor: const Color(0xFF25D366),
              tooltip: 'WhatsApp-рассылка абонентам',
              onPressed: _openWhatsappBroadcast,
            ),
            const SizedBox(width: 6),
          ],
          IosCircleIconButton(
            icon: Icons.refresh_rounded,
            tooltip: 'Обновить',
            onPressed: _load,
          ),
          const SizedBox(width: 8),
          if (canCreate && compact)
            IconButton(
              tooltip: 'Создать объявление',
              icon: const Icon(Icons.add_rounded),
              onPressed: () => _openEditor(),
            )
          else if (canCreate)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilledButton.icon(
                onPressed: () => _openEditor(),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Создать'),
              ),
            ),
        ],
      ),
      body: Center(
        child: IosAdaptiveBody(
          maxWidth: 900,
          child: Column(
            children: [
              // ── Быстрый переход в центр WhatsApp-рассылок ──
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
                child: IosGlassCard(
                  key: const Key('announcements_whatsapp_banner'),
                  tintColor: const Color(0xFF25D366),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  onTap: _openWhatsappBroadcast,
                  child: Row(
                    children: [
                      const IosSquircleIcon(
                        icon: Icons.chat_rounded,
                        color: Color(0xFF25D366),
                        size: 38,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Объявления и рассылка в WhatsApp',
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 14,
                              ),
                            ),
                            Text(
                              'Все абоненты с телефоном · фильтр по сумме долга · выборочно или массово',
                              style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurface
                                    .withAlpha(165),
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      const Icon(
                        Icons.chevron_right_rounded,
                        color: Color(0xFF128C7E),
                      ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final (value, label, count) in [
                      ('active', 'Активные', page?.activeCount),
                      ('scheduled', 'Запланированные', page?.scheduledCount),
                      ('expired', 'Завершённые', page?.expiredCount),
                    ])
                      ChoiceChip(
                        label: Text(count == null ? label : '$label ($count)'),
                        showCheckmark: false,
                        selected: _tab == value,
                        onSelected: (selected) {
                          if (!selected) return;
                          setState(() => _tab = value);
                          _load();
                        },
                      ),
                  ],
                ),
              ),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null
                        ? SingleChildScrollView(child: IosEmptyState(
                            icon: Icons.error_outline_rounded,
                            iconColor: AppTheme.red(context),
                            title: 'Ошибка загрузки',
                            subtitle: _error!,
                            action: FilledButton.icon(
                              onPressed: _load,
                              icon: const Icon(Icons.refresh_rounded, size: 18),
                              label: const Text('Повторить'),
                            ),
                          ))
                        : (page == null || page.items.isEmpty)
                            ? SingleChildScrollView(child: IosEmptyState(
                                icon: Icons.campaign_outlined,
                                title: 'Нет объявлений',
                                subtitle: _tab == 'active'
                                    ? 'Создайте срочное объявление для всех домов, конкретного дома или жильца.'
                                    : 'В этой вкладке объявлений нет.',
                                action: canCreate
                                    ? FilledButton.icon(
                                        onPressed: () => _openEditor(),
                                        icon: const Icon(Icons.add_rounded),
                                        label: const Text('Новое объявление'),
                                      )
                                    : null,
                              ))
                            : RefreshIndicator(
                                onRefresh: _load,
                                child: ListView.separated(
                                  padding:
                                      const EdgeInsets.fromLTRB(16, 6, 16, 36),
                                  itemCount: page.items.length,
                                  separatorBuilder: (_, _) =>
                                      const SizedBox(height: 12),
                                  itemBuilder: (_, idx) => _buildCard(
                                    page.items[idx],
                                    canUpdate: canUpdate,
                                    canDelete: canDelete,
                                  ),
                                ),
                              ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCard(
    StaffAnnouncementItem item, {
    required bool canUpdate,
    required bool canDelete,
  }) {
    final cs = Theme.of(context).colorScheme;
    final pColor = announcementPriorityColor(item.priority);

    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                icon: announcementPriorityIcon(item.priority),
                color: pColor,
                size: 36,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 16,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      item.targetSummary,
                      style: TextStyle(
                        fontSize: 12,
                        color: cs.onSurface.withAlpha(155),
                      ),
                    ),
                  ],
                ),
              ),
              IosStatusPill(
                label: announcementPriorityLabel(item.priority),
                color: pColor,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            item.body,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 14, height: 1.35),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              IosStatusPill(
                label: item.status == 'active'
                    ? formatRemainingTime(item.remainingSeconds)
                    : item.status == 'scheduled'
                        ? 'Старт: ${_fmtDt(item.startsAt)}'
                        : 'До: ${_fmtDt(item.expiresAt)}',
                color: item.status == 'active'
                    ? AppTheme.green(context)
                    : Colors.grey,
              ),
              InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () => _showViews(item),
                child: IosStatusPill(
                  label:
                      'Просмотрели: ${item.viewsAccountsCount} ЛС (${item.viewsTotalCount})',
                  color: AppTheme.accent(context),
                ),
              ),
              if (item.showOnEveryLaunch)
                const IosStatusPill(
                  label: 'Каждый вход',
                  color: Color(0xFF5856D6),
                )
              else
                const IosStatusPill(
                  label: 'Однократно',
                  color: Color(0xFF8E8E93),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              OutlinedButton.icon(
                onPressed: () => _showViews(item),
                icon: const Icon(Icons.visibility_rounded, size: 16),
                label: const Text('Просмотры'),
              ),
              if (canUpdate)
                OutlinedButton.icon(
                  onPressed: () => _openEditor(item),
                  icon: const Icon(Icons.edit_rounded, size: 16),
                  label: const Text('Редактировать'),
                ),
              if (canUpdate)
                OutlinedButton.icon(
                  onPressed: () => _extend(item),
                  icon: const Icon(Icons.more_time_rounded, size: 16),
                  label: const Text('Продлить'),
                ),
              if (canUpdate && item.status == 'active')
                FilledButton.tonalIcon(
                  onPressed: () => _stop(item),
                  icon: Icon(Icons.stop_circle_outlined,
                      size: 16, color: AppTheme.orange(context)),
                  label: const Text('Остановить'),
                ),
              if (canDelete)
                IconButton(
                  tooltip: 'Удалить',
                  icon: Icon(Icons.delete_outline_rounded,
                      color: AppTheme.red(context)),
                  onPressed: () => _delete(item),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Живой bottom sheet статистики просмотров (`ack`) объявления —
/// мгновенно обновляется по WebSocket при каждом ознакомлении жильцов.
class _AnnouncementViewsSheet extends ConsumerStatefulWidget {
  final int announcementId;
  final ScrollController scrollController;
  final String Function(DateTime?) formatDateTime;

  const _AnnouncementViewsSheet({
    required this.announcementId,
    required this.scrollController,
    required this.formatDateTime,
  });

  @override
  ConsumerState<_AnnouncementViewsSheet> createState() =>
      _AnnouncementViewsSheetState();
}

class _AnnouncementViewsSheetState
    extends ConsumerState<_AnnouncementViewsSheet>
    with RealtimeScreenMixin<_AnnouncementViewsSheet> {
  AnnouncementViewsPage? _data;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
    subscribeRealtime(
      {'resident_announcement'},
      readsFromServer: true,
      onEvents: (_) => _load(silent: true),
      where: (e) => e.affectsId(widget.announcementId),
    );
  }

  int _liveRequest = 0;

  Future<void> _load({bool silent = false}) async {
    final load = ++_liveRequest;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final page = await ref
          .read(announcementServiceProvider)
          .getViews(widget.announcementId);
      if (!mounted || load != _liveRequest) return;
      setState(() {
        _data = page;
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || load != _liveRequest) return;
      if (!silent || _data == null) {
        setState(() {
          _error = '$e';
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(child: Text('Ошибка: $_error'));
    }
    final data = _data!;
    return Column(
      children: [
        IosSheetHeader(
          title: 'Кто просмотрел',
          subtitle:
              'Уникальных ЛС: ${data.uniqueAccountsCount} · Всего показов: ${data.totalViewsCount}',
          icon: Icons.visibility_rounded,
          iconColor: AppTheme.accent(context),
          onClose: () => Navigator.pop(context),
        ),
        Expanded(
          child: data.items.isEmpty
              ? const IosEmptyState(
                  icon: Icons.visibility_off_outlined,
                  title: 'Пока нет просмотров',
                  subtitle:
                      'Статистика появится, как только жильцы нажмут «Ознакомлен».',
                )
              : ListView.separated(
                  controller: widget.scrollController,
                  padding: const EdgeInsets.all(16),
                  itemCount: data.items.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, i) {
                    final v = data.items[i];
                    return ListTile(
                      title: Text(
                        '${v.fio ?? 'Без ФИО'} · ЛС ${v.accountNumber ?? v.accountId}',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(
                        '${v.address ?? ''}\nПоследний показ: ${widget.formatDateTime(v.lastSeenAt)}',
                      ),
                      isThreeLine: true,
                      trailing: IosStatusPill(
                        label: '${v.viewsCount} раз',
                        color: AppTheme.accent(context),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
