import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/heating_network_models.dart';
import '../models/incident_models.dart';
import '../models/permission_key.dart';
import '../providers/boiler_digital_twin_provider.dart';
import '../providers/connectivity_provider.dart';
import '../providers/incident_providers.dart';
import '../providers/offline_edit_permission.dart';
import '../repositories/sync_repository.dart';
import '../services/chat_read_service.dart';
import '../services/heating_network_service.dart';
import '../services/incident_schedule_manager.dart';
import '../services/incident_service.dart';
import '../services/permission_service.dart';
import '../services/realtime_event_bus.dart';
import '../services/tenant_service.dart';
import '../utils/app_theme.dart';
import '../utils/offline_write.dart';
import '../widgets/boiler_house/digital_twin/boiler_live_telemetry_banner.dart';
import '../widgets/boiler_house/digital_twin/twin_appeals_tab.dart';
import '../widgets/boiler_house/digital_twin/twin_shell_sections.dart';
import '../widgets/equipment/incident_equipment_defects_card.dart';
import '../widgets/gis_appeal_deadline.dart';
import '../widgets/incident_detail/affected_houses_card.dart';
import '../widgets/incident_detail/boiler_house_info_card.dart';
import '../widgets/incident_detail/gis_appeal_card.dart';
import '../widgets/incident_detail/incident_activity_card.dart';
import '../widgets/incident_detail/incident_attachments_card.dart';
import '../widgets/incident_detail/incident_chat_card.dart';
import '../widgets/incident_detail/incident_description_card.dart';
import '../widgets/incident_detail/incident_header_card.dart';
import '../widgets/incident_detail/incident_photos_card.dart';
import '../widgets/incident_print_sheet.dart';
import '../widgets/ios_ui.dart';
import 'boiler_digital_twin_screen.dart';
import 'incident_chat_screen.dart';
import 'incident_form_screen.dart';
import '../utils/directory_search.dart';

class _SheetHouseItem {
  final String name;
  final int? residentsCount;

  const _SheetHouseItem({required this.name, this.residentsCount});
}

class IncidentDetailScreen extends ConsumerStatefulWidget {
  final int incidentId;

  const IncidentDetailScreen({super.key, required this.incidentId});

  @override
  ConsumerState<IncidentDetailScreen> createState() => _IncidentDetailScreenState();
}

class _IncidentDetailScreenState extends ConsumerState<IncidentDetailScreen> {
  bool _refreshing = false;
  bool _togglingStatus = false;
  bool _resolvingTempRepair = false;
  bool _hadIncident = false;
  bool _closedOnDelete = false;
  int _verifRefreshToken = 0;
  late final UnreadCountsNotifier _unreadNotifier;
  StreamSubscription<RealtimeDomainEvent>? _rtDeleteSub;
  final ScrollController _detailScrollController = ScrollController();
  final GlobalKey _chatSectionKey = GlobalKey();
  final GlobalKey _gisSectionKey = GlobalKey();
  bool _chatEntered = false;
  bool _isWideLayout = false;

  void _openGisAppeal() {
    final target = _gisSectionKey.currentContext;
    if (target == null) return;
    Scrollable.ensureVisible(
      target,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
  }

  void _setChatVisible(bool visible) {
    if (visible == _chatEntered) return;
    _chatEntered = visible;
    if (visible) {
      _unreadNotifier.enterIncident(widget.incidentId);
    } else {
      _unreadNotifier.leaveIncident(widget.incidentId);
    }
  }

  void _checkChatVisibility() {
    if (!mounted) return;
    if (_isWideLayout) {
      _setChatVisible(true);
      return;
    }
    final chatCtx = _chatSectionKey.currentContext;
    if (chatCtx == null) return;
    final box = chatCtx.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || !box.attached) return;
    final topY = box.localToGlobal(Offset.zero).dy;
    final bottomY = topY + box.size.height;
    final viewportHeight = MediaQuery.sizeOf(context).height;
    final visible = topY < viewportHeight - 60 && bottomY > 60;
    _setChatVisible(visible);
  }

  void _scheduleChatVisibilityCheck() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkChatVisibility());
  }

  void _closeDeletedIncident([String message = 'Инцидент был удалён на другом устройстве']) {
    if (_closedOnDelete || !mounted) return;
    _closedOnDelete = true;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  @override
  void initState() {
    super.initState();
    _unreadNotifier = ref.read(unreadCountsProvider.notifier);
    _detailScrollController.addListener(_checkChatVisibility);
    _rtDeleteSub = ref
        .read(realtimeEventBusProvider)
        .onEntity('incident', entityId: widget.incidentId)
        .listen((event) {
      if (!mounted) return;
      if (event.action == RealtimeAction.delete) {
        _closeDeletedIncident();
      }
    });
  }

  @override
  void dispose() {
    _rtDeleteSub?.cancel();
    _detailScrollController.removeListener(_checkChatVisibility);
    _detailScrollController.dispose();
    if (_chatEntered) {
      _unreadNotifier.leaveIncident(widget.incidentId);
      _chatEntered = false;
    }
    super.dispose();
  }

  void _syncDigitalTwinAndVerification(int? boilerHouseId) {
    if (mounted) {
      setState(() => _verifRefreshToken++);
    }
    try {
      ref.read(incidentVerificationsSummaryProvider.notifier).refresh();
    } catch (_) {}
    try {
      ref.read(telemetryOverviewProvider.notifier).refresh();
    } catch (_) {}
    if (boilerHouseId != null && boilerHouseId > 0) {
      try {
        ref.invalidate(boilerDigitalTwinProvider(boilerHouseId));
      } catch (_) {}
    }
  }

  void _openDigitalTwin(
    int boilerHouseId, {
    String? title,
    TwinSection section = TwinSection.overview,
  }) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => BoilerDigitalTwinScreen(
          boilerHouseId: boilerHouseId,
          initialTitle: title,
          initialSection: section,
        ),
      ),
    );
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      final service = ref.read(incidentServiceProvider);
      final updated = await service.getIncident(widget.incidentId);
      _syncDigitalTwinAndVerification(updated.boilerHouseId);
    } catch (_) {
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _openEdit(IncidentResponse incident) async {
    if (!ref.read(permissionStateProvider).hasPermission(PermissionKey.incidentUpdate)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Нет прав на редактирование инцидентов'),
          backgroundColor: AppTheme.red(context),
        ),
      );
      return;
    }
    final oldBhId = incident.boilerHouseId;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => IncidentFormScreen(initialIncident: incident),
      ),
    );
    if (!mounted) return;
    await _refresh();
    if (oldBhId != null && oldBhId > 0) {
      try {
        ref.invalidate(boilerDigitalTwinProvider(oldBhId));
      } catch (_) {}
    }
  }

  void _openFullScreenChat() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => IncidentChatScreen(incidentId: widget.incidentId),
      ),
    );
  }

  void _copyIncidentSummary(IncidentResponse? incident) {
    final title = incident?.title?.trim();
    final text = (title != null && title.isNotEmpty)
        ? 'Инцидент #${widget.incidentId}: $title'
        : 'Инцидент #${widget.incidentId}';
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Номер и заголовок скопированы'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  Future<void> _toggleStatus(IncidentResponse incident) async {
    if (_togglingStatus) return;
    if (!ref.read(permissionStateProvider).hasPermission(PermissionKey.incidentUpdate)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Нет прав на редактирование инцидентов'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
      return;
    }
    final canWrite = ref.read(writeAccessProvider);
    if (!canWrite) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(offlineNotPermittedMessage),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
      return;
    }
    final service = ref.read(incidentServiceProvider);
    final syncRepo = ref.read(syncRepositoryProvider);
    final isClosed = incident.status == IncidentStatus.resolved ||
        incident.status == IncidentStatus.closed;
    final newStatus = isClosed ? IncidentStatus.open : IncidentStatus.resolved;

    setState(() => _togglingStatus = true);
    try {
      final outcome = await offlineAwareWrite(
        isOffline: ref.read(isOfflineProvider),
        canEditOffline: ref.read(canEditOfflineProvider),
        online: () async {
          if (isClosed) {
            // КРИТИЧНО: При возобновлении используем resumeIncident,
            // чтобы отправить finishedAt=null и autoResolveOnFinish=false.
            await service.resumeIncident(widget.incidentId);
          } else {
            await service.updateIncident(
              widget.incidentId,
              IncidentUpdate(id: widget.incidentId, status: newStatus),
            );
          }
        },
        offline: () => syncRepo.updateIncidentOffline(
          IncidentUpdate(
            id: widget.incidentId,
            status: newStatus,
            resolvedAt: newStatus == IncidentStatus.resolved
                ? DateTime.now().toUtc().toIso8601String()
                : null,
          ),
          resume: isClosed,
        ),
      );
      if (outcome == WriteOutcome.queued && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(offlineSavedMessage),
            backgroundColor: AppTheme.orange(context),
          ),
        );
      } else if (outcome == WriteOutcome.sent) {
        _syncDigitalTwinAndVerification(incident.boilerHouseId);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка обновления статуса: $e'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _togglingStatus = false);
    }
  }

  void _showAllAffectedHouses(IncidentResponse incident) {
    final items = <_SheetHouseItem>[
      if (incident.affectedHouseDetails != null &&
          incident.affectedHouseDetails!.isNotEmpty)
        ...incident.affectedHouseDetails!.map(
          (d) => _SheetHouseItem(
            name: d.savedLocation?.name ?? 'Дом ID ${d.savedLocationId}',
            residentsCount: d.residentsCount ?? d.savedLocation?.residentsCount,
          ),
        )
      else if (incident.affectedHouseIds != null)
        ...incident.affectedHouseIds!
            .map((id) => _SheetHouseItem(name: 'Дом ID $id')),
    ];
    if (items.isEmpty) return;

    final searchCtrl = TextEditingController();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetCornerRadius),
        ),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          final q = searchCtrl.text.trim().toLowerCase();
          final filtered = q.isEmpty
              ? items
              : AddressSearchQuery(q).ranked(items, (item) => item.name);
          final accent = AppTheme.accent(ctx);
          final cs = Theme.of(ctx).colorScheme;

          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.72,
            maxChildSize: 0.92,
            builder: (_, scrollController) => Column(
              children: [
                IosSheetHeader(
                  title: 'Затронутые дома',
                  subtitle: 'Всего: ${items.length}',
                  icon: Icons.apartment_rounded,
                  iconColor: accent,
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: IosSearchBar(
                    controller: searchCtrl,
                    hintText: 'Поиск по адресу дома...',
                    onChanged: (_) => setSheet(() {}),
                  ),
                ),
                Expanded(
                  child: filtered.isEmpty
                      ? const IosEmptyState(
                          icon: Icons.search_off_rounded,
                          title: 'Ничего не найдено',
                        )
                      : ListView.separated(
                          controller: scrollController,
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                          itemCount: filtered.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 8),
                          itemBuilder: (_, idx) {
                            final item = filtered[idx];
                            final residents = item.residentsCount;
                            return IosGlassCard(
                              borderRadius: 16,
                              onTap: () {
                                Clipboard.setData(ClipboardData(text: item.name));
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text('Адрес скопирован: ${item.name}'),
                                    duration: const Duration(seconds: 2),
                                  ),
                                );
                              },
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 12,
                              ),
                              child: Row(
                                children: [
                                  IosSquircleIcon(
                                    icon: Icons.home_rounded,
                                    color: accent,
                                    size: 30,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          item.name,
                                          style: TextStyle(
                                            fontSize: 14.5,
                                            fontWeight: FontWeight.w500,
                                            color: cs.onSurface,
                                          ),
                                        ),
                                        if (residents != null && residents > 0) ...[
                                          const SizedBox(height: 2),
                                          Text(
                                            'Жильцов: $residents',
                                            style: TextStyle(
                                              fontSize: 12.5,
                                              color: cs.onSurfaceVariant,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Icon(
                                    Icons.copy_rounded,
                                    size: 16,
                                    color: cs.onSurface.withAlpha(95),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          );
        },
      ),
    ).whenComplete(searchCtrl.dispose);
  }

  (String, Color) _statusBadgeFor(BuildContext context, IncidentResponse incident) {
    final gisBadge = gisJournalBadge(context, incident);
    if (gisBadge != null) return gisBadge;
    if (incident.isScheduledLocal) {
      return ('Запланирован', AppTheme.systemIndigo);
    }
    final isClosed = incident.status == IncidentStatus.resolved ||
        incident.status == IncidentStatus.closed;
    if (isClosed) {
      return (
        incident.status == IncidentStatus.closed ? 'Закрыт' : 'Решён',
        AppTheme.green(context),
      );
    }
    if (incident.isOverdue) {
      return ('Просрочен', AppTheme.orange(context));
    }
    if (incident.status == IncidentStatus.inProgress) {
      return ('В работе', AppTheme.red(context));
    }
    return ('Активен', AppTheme.red(context));
  }

  Widget _buildRefreshAction(BuildContext context) {
    if (!_refreshing) {
      return IosCircleIconButton(
        icon: Icons.refresh_rounded,
        tooltip: 'Обновить',
        onPressed: _refresh,
      );
    }
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Tooltip(
      message: 'Обновление...',
      child: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: isDark ? Colors.white.withAlpha(18) : Colors.black.withAlpha(12),
          shape: BoxShape.circle,
        ),
        alignment: Alignment.center,
        child: SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: onSurface.withAlpha(205),
          ),
        ),
      ),
    );
  }

  Widget _buildAddAffectedHousesCard(
    BuildContext context,
    IncidentResponse incident,
  ) {
    final accent = AppTheme.accent(context);
    final cs = Theme.of(context).colorScheme;
    return IosGlassCard(
      onTap: () => _openEdit(incident),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          IosSquircleIcon(
            icon: Icons.apartment_rounded,
            color: accent,
            size: 30,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Затронутые дома',
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface,
                  ),
                ),
                Text(
                  incident.boilerHouseId != null
                      ? 'Нажмите, чтобы указать дома по котельной'
                      : 'Нажмите, чтобы указать затронутые дома',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Icon(Icons.add_circle_outline_rounded, size: 20, color: accent),
        ],
      ),
    );
  }

  Future<void> _resolveTemporaryRepair(IncidentResponse incident) async {
    if (_resolvingTempRepair) return;
    setState(() => _resolvingTempRepair = true);
    try {
      final isOffline = ref.read(isOfflineProvider);
      final nowIso = DateTime.now().toUtc().toIso8601String();
      if (!isOffline && incident.id > 0) {
        await ref.read(heatingNetworkServiceProvider).resolveTemporaryRepair(incident.id);
      } else {
        await ref.read(syncRepositoryProvider).updateIncidentOffline(
              IncidentUpdate(
                id: incident.id,
                temporaryRepairResolvedAt: nowIso,
              ),
            );
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Хомут снят / перекладка участка отмечена')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Не удалось снять хомут: $e'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _resolvingTempRepair = false);
    }
  }

  Widget _buildTemporaryRepairCard(
    BuildContext context,
    IncidentResponse incident, {
    required bool canResolve,
  }) {
    final cs = Theme.of(context).colorScheme;
    final repairType = TemporaryRepairType.fromWire(incident.temporaryRepairType);
    final isActive = incident.hasActiveTemporaryRepair;
    const amber = Color(0xFFF59E0B);
    const amberText = Color(0xFFB45309);

    String fmtDate(String? raw) {
      if (raw == null || raw.isEmpty) return '—';
      final dt = DateTime.tryParse(raw)?.toLocal();
      if (dt == null) return raw;
      return '${dt.day.toString().padLeft(2, '0')}.${dt.month.toString().padLeft(2, '0')}.${dt.year}';
    }

    return IosGlassCard(
      key: const ValueKey('incident_detail_temp_repair_card'),
      tintColor: isActive ? amber : const Color(0xFF10B981),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                icon: isActive ? Icons.build_rounded : Icons.check_circle_rounded,
                color: isActive ? amber : const Color(0xFF10B981),
                size: 30,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isActive
                          ? 'Временный ремонт: ${repairType.title} (план ОЗП)'
                          : 'Временный ремонт снят (${repairType.title})',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: isActive ? amberText : const Color(0xFF047857),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      isActive
                          ? 'Установлен: ${fmtDate(incident.createdAt)} • требуется плановая перекладка'
                          : 'Участок переложен / снят: ${fmtDate(incident.temporaryRepairResolvedAt)}',
                      style: TextStyle(
                        fontSize: 12,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (isActive && canResolve) ...[
            const SizedBox(height: 10),
            FilledButton.icon(
              key: const ValueKey('incident_detail_resolve_clamp_btn'),
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF10B981),
                foregroundColor: Colors.white,
              ),
              onPressed: _resolvingTempRepair ? null : () => _resolveTemporaryRepair(incident),
              icon: _resolvingTempRepair
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.check_circle_outline_rounded, size: 17),
              label: const Text('Хомут снят / участок переложен'),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final incidentAsync = ref.watch(singleIncidentProvider(widget.incidentId));
    final currentIncident = incidentAsync.asData?.value;
    if (currentIncident != null) {
      final deadline = currentIncident.gisReplyDeadline;
      if (currentIncident.needsGisReply && deadline != null) {
        ref.watch(gisDeadlinePassedProvider(deadline));
      }
      _hadIncident = true;
    } else if (_hadIncident && incidentAsync.hasValue && !_closedOnDelete) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _closeDeletedIncident('Инцидент был удалён');
      });
    }
    final perms = ref.watch(permissionStateProvider);
    final hasRso = ref.watch(currentOrganizationFunctionProvider).hasRso;
    final canEdit = perms.hasPermission(PermissionKey.incidentUpdate);
    final canReadBoilerHouse = hasRso &&
        (perms.hasPermission(PermissionKey.boilerHouseRead) ||
            perms.hasPermission(PermissionKey.equipmentRead));
    final verifSummary = hasRso
        ? ref.watch(incidentVerificationsSummaryProvider)[widget.incidentId]
        : null;
    final resolvedBhId = hasRso
        ? (currentIncident?.boilerHouseId ?? verifSummary?.boilerHouseId)
        : null;
    final resolvedBhAddress = hasRso
        ? (currentIncident?.boilerHouse?.address ?? verifSummary?.boilerHouseAddress)
        : null;
    final statusBadge = currentIncident != null
        ? _statusBadgeFor(context, currentIncident)
        : null;
    final isOfflineTemp = widget.incidentId < 0;
    final compactHeader = MediaQuery.sizeOf(context).width < 570;
    final canPrint = canPrintIncidents(perms);

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        titleSpacing: 8,
        title: compactHeader
            ? FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('Инцидент #${widget.incidentId}'),
                    if (statusBadge != null)
                      Text(
                        [statusBadge.$1, if (isOfflineTemp) 'Офлайн'].join(' · '),
                        style: TextStyle(
                          color: statusBadge.$2,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                  ],
                ),
              )
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      'Инцидент #${widget.incidentId}',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (statusBadge != null) ...[
                    const SizedBox(width: 8),
                    IosStatusPill(
                      label: statusBadge.$1,
                      color: statusBadge.$2,
                      showDot: true,
                    ),
                  ],
                  if (isOfflineTemp) ...[
                    const SizedBox(width: 6),
                    IosStatusPill(
                      label: 'Офлайн',
                      color: AppTheme.orange(context),
                      icon: Icons.cloud_upload_outlined,
                    ),
                  ],
                ],
              ),
        actions: [
          if (currentIncident != null && canPrint) ...[
            IosCircleIconButton(
              key: const Key('incident_detail_print'),
              icon: Icons.print_rounded,
              tooltip: 'Печать и PDF',
              iconColor: AppTheme.accent(context),
              onPressed: () => showIncidentPrintSheet(
                context,
                ref,
                incidents: [currentIncident],
              ),
            ),
            const SizedBox(width: 6),
          ],
          if (currentIncident != null && canEdit) ...[
            IosCircleIconButton(
              icon: Icons.edit_rounded,
              tooltip: 'Редактировать инцидент',
              iconColor: AppTheme.accent(context),
              onPressed: () => _openEdit(currentIncident),
            ),
            const SizedBox(width: 6),
          ],
          if (!compactHeader || !canPrint || currentIncident == null) ...[
            _buildRefreshAction(context),
            const SizedBox(width: 6),
          ],
          IosCirclePopupMenuButton<String>(
            icon: Icons.more_horiz_rounded,
            tooltip: 'Ещё',
            onSelected: (action) {
              switch (action) {
                case 'digital_twin':
                  if (resolvedBhId != null && resolvedBhId > 0) {
                    _openDigitalTwin(
                      resolvedBhId,
                      title: resolvedBhAddress,
                    );
                  }
                case 'copy':
                  _copyIncidentSummary(currentIncident);
                case 'chat':
                  _openFullScreenChat();
                case 'refresh':
                  _refresh();
              }
            },
            itemBuilder: (ctx) {
              final onSurface = Theme.of(ctx).colorScheme.onSurface;
              return [
                if (resolvedBhId != null &&
                    resolvedBhId > 0 &&
                    canReadBoilerHouse)
                  PopupMenuItem<String>(
                    value: 'digital_twin',
                    child: Row(
                      children: [
                        Icon(
                          Icons.view_in_ar_rounded,
                          size: 18,
                          color: AppTheme.accent(ctx),
                        ),
                        const SizedBox(width: 10),
                        const Flexible(
                          child: Text(
                            'Цифровой двойник котельной',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                PopupMenuItem<String>(
                  value: 'copy',
                  child: Row(
                    children: [
                      Icon(Icons.copy_rounded, size: 18, color: onSurface),
                      const SizedBox(width: 10),
                      const Flexible(
                        child: Text(
                          'Копировать номер и заголовок',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
                PopupMenuItem<String>(
                  value: 'chat',
                  child: Row(
                    children: [
                      Icon(
                        Icons.forum_outlined,
                        size: 18,
                        color: AppTheme.accent(ctx),
                      ),
                      const SizedBox(width: 10),
                      const Flexible(
                        child: Text(
                          'Открыть чат на весь экран',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
                PopupMenuItem<String>(
                  value: 'refresh',
                  enabled: !_refreshing,
                  child: Row(
                    children: [
                      Icon(Icons.refresh_rounded, size: 18, color: onSurface),
                      const SizedBox(width: 10),
                      const Flexible(
                        child: Text(
                          'Обновить',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              ];
            },
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: IosAmbientBackdrop(
        child: incidentAsync.when(
        data: (incident) => RefreshIndicator(
          onRefresh: _refresh,
          child: incident == null
              ? IosEmptyState(
                  icon: Icons.warning_amber_rounded,
                  iconColor: AppTheme.orange(context),
                  title: 'Инцидент не найден',
                  subtitle: 'Возможно, он был удалён или ещё не синхронизирован.',
                )
              : LayoutBuilder(
                  builder: (context, constraints) {
                    final isWide = constraints.maxWidth >= 1020;
                    _isWideLayout = isWide;
                    _scheduleChatVisibilityCheck();
                    final hPad =
                        AppTheme.pageHorizontalPadding(constraints.maxWidth);

                    final hasAffectedHouses =
                        (incident.affectedHouseDetails != null &&
                            incident.affectedHouseDetails!.isNotEmpty) ||
                        (incident.affectedHouseIds != null &&
                            incident.affectedHouseIds!.isNotEmpty);

                    final headerCard = IncidentHeaderCard(
                      incident: incident,
                      showRsoDetails: hasRso,
                      onOpenGisAppeal: incident.isGisAppeal ? _openGisAppeal : null,
                      onStatusToggle:
                          canEdit ? () => _toggleStatus(incident) : null,
                      onEdit: canEdit ? () => _openEdit(incident) : null,
                      isTogglingStatus: _togglingStatus,
                    );

                    final canResolveClamp = hasRso &&
                        (canEdit ||
                            ref
                                .watch(permissionStateProvider)
                                .hasPermission(PermissionKey.heatingNetworkWrite));

                    final leftCards = <Widget>[
                      headerCard,
                      if (hasRso && incident.isTemporaryRepair) ...[
                        const SizedBox(height: 14),
                        _buildTemporaryRepairCard(
                          context,
                          incident,
                          canResolve: canResolveClamp,
                        ),
                      ],
                      if (incident.description != null &&
                          incident.description!.trim().isNotEmpty) ...[
                        const SizedBox(height: 14),
                        IncidentDescriptionCard(
                          description: incident.description!,
                        ),
                      ],
                      if (hasRso && incident.boilerHouse != null) ...[
                        const SizedBox(height: 14),
                        BoilerHouseInfoCard(
                          boilerHouse: incident.boilerHouse!,
                          inactiveBoilerNumbers: incident.inactiveBoilerNumbers,
                          highlightedUnitId: incident.equipmentUnitId,
                          canReadEquipment: perms.hasPermission(
                            PermissionKey.equipmentRead,
                          ),
                          canOpenDigitalTwin: canReadBoilerHouse,
                          onEquipmentChanged: _refresh,
                        ),
                      ] else if (hasRso && incident.boilerHouseId == null) ...[
                        const SizedBox(height: 14),
                        if (verifSummary?.boilerHouseId != null &&
                            verifSummary!.boilerHouseId! > 0)
                          IosGlassCard(
                            padding: const EdgeInsets.all(14),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    IosSquircleIcon(
                                      icon: Icons.factory_rounded,
                                      color: AppTheme.orange(context),
                                      size: 30,
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            verifSummary.boilerHouseAddress ??
                                                'Котельная #${verifSummary.boilerHouseId}',
                                            style: TextStyle(
                                              fontSize: 14,
                                              fontWeight: FontWeight.w700,
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .onSurface,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            'Определена автоматически по адресу дома',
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
                                  ],
                                ),
                                const SizedBox(height: 10),
                                BoilerLiveTelemetryBanner(
                                  boilerHouseId: verifSummary.boilerHouseId!,
                                  boilerHouseAddress:
                                      verifSummary.boilerHouseAddress,
                                  canOpenDigitalTwin: canReadBoilerHouse,
                                  compact: true,
                                ),
                              ],
                            ),
                          )
                        else
                          IosGlassCard(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 12,
                            ),
                            child: Row(
                              children: [
                                IosSquircleIcon(
                                  icon: Icons.apartment_rounded,
                                  color: AppTheme.accent(context),
                                  size: 32,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        (incident.isGisAppeal ||
                                                hasAffectedHouses)
                                            ? 'Котельная не указана вручную'
                                            : 'Без котельной (УК / общедомовой)',
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600,
                                          color: Theme.of(context)
                                              .colorScheme
                                              .onSurface,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        (incident.isGisAppeal ||
                                                hasAffectedHouses)
                                            ? 'Привязка к источнику выполняется по адресу дома или заявка относится к УК'
                                            : 'Инцидент не связан с котельной и теплосетью',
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
                              ],
                            ),
                          ),
                      ],
                      if (hasRso &&
                          incident.id > 0 &&
                          (incident.boilerHouseId != null ||
                              incident.isGisAppeal ||
                              (incident.affectedHouseIds?.isNotEmpty ?? false) ||
                              (incident.affectedHouseDetails?.isNotEmpty ?? false))) ...[
                        const SizedBox(height: 14),
                        IncidentTelemetryVerificationCard(
                          incidentId: incident.id,
                          isGisAppeal: incident.isGisAppeal,
                          canEdit: canEdit,
                          incidentStatus: incident.status?.name,
                          refreshToken: _verifRefreshToken,
                          onAppliedToGis: _refresh,
                          onOpenDigitalTwin: canReadBoilerHouse
                              ? (bhId, bhAddr) => _openDigitalTwin(
                                    bhId,
                                    title: bhAddr,
                                    section: TwinSection.appeals,
                                  )
                              : null,
                        ),
                      ],
                      if (hasRso &&
                          (incident.equipmentUnit != null ||
                              incident.equipmentUnitImpacts.isNotEmpty ||
                              incident.equipmentDefects.isNotEmpty ||
                              (incident.powerLossPercent != null &&
                                  incident.powerLossPercent! > 0) ||
                              (incident.powerLossMw != null &&
                                  incident.powerLossMw! > 0) ||
                              (incident.boilerOperatingMode ?? '').isNotEmpty ||
                              (incident.rootCauseSummary ?? '').isNotEmpty)) ...[
                        const SizedBox(height: 14),
                        IncidentEquipmentDefectsCard(
                          incident: incident,
                          canAct: canEdit ||
                              ref
                                  .watch(permissionStateProvider)
                                  .hasPermission(PermissionKey.equipmentWrite),
                          onUpdated: _refresh,
                        ),
                      ],
                      if (hasAffectedHouses) ...[
                        const SizedBox(height: 14),
                        AffectedHousesCard(
                          houseIds: incident.affectedHouseIds,
                          houseDetails: incident.affectedHouseDetails,
                          onEdit: canEdit ? () => _openEdit(incident) : null,
                          onShowAll: () => _showAllAffectedHouses(incident),
                        ),
                      ] else if (canEdit) ...[
                        const SizedBox(height: 14),
                        _buildAddAffectedHousesCard(context, incident),
                      ],
                      if (incident.isGisAppeal) ...[
                        const SizedBox(height: 14),
                        GisAppealCard(key: _gisSectionKey, incident: incident),
                      ],
                      const SizedBox(height: 14),
                      IncidentAttachmentsCard(
                        incidentId: widget.incidentId,
                        gisPretrialAttachmentId: incident.gisAnswerPretrialAttachmentId,
                        gisPretrialPdfSha256: incident.gisAnswerPretrialPdfSha256,
                        gisPretrialStatus: incident.gisAnswerPretrialStatus,
                      ),
                      const SizedBox(height: 14),
                      IncidentPhotosCard(
                        incidentId: widget.incidentId,
                        photos: incident.photos ?? [],
                      ),
                    ];

                    final rightCards = <Widget>[
                      KeyedSubtree(
                        key: _chatSectionKey,
                        child: IncidentChatCard(incidentId: widget.incidentId),
                      ),
                      const SizedBox(height: 14),
                      IncidentActivityCard(incidentId: widget.incidentId),
                    ];

                    return SingleChildScrollView(
                      controller: _detailScrollController,
                      padding: EdgeInsets.fromLTRB(hPad, 12, hPad, 32),
                      physics: const AlwaysScrollableScrollPhysics(),
                      child: isWide
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  flex: 6,
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: leftCards,
                                  ),
                                ),
                                const SizedBox(width: 18),
                                Expanded(
                                  flex: 5,
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: rightCards,
                                  ),
                                ),
                              ],
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                ...leftCards,
                                const SizedBox(height: 14),
                                ...rightCards,
                              ],
                            ),
                    );
                  },
                ),
        ),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, stack) => IosEmptyState(
          icon: Icons.error_outline_rounded,
          iconColor: AppTheme.red(context),
          title: 'Ошибка загрузки',
          subtitle: '$err',
          action: FilledButton.icon(
            onPressed: () =>
                ref.refresh(singleIncidentProvider(widget.incidentId)),
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('Повторить'),
          ),
        ),
        ),
      ),
    );
  }
}
