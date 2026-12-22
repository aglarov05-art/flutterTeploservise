import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../../models/incident_models.dart';
import '../../models/user_role.dart';
import '../../services/user_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/gis_appeal_time.dart';
import '../../utils/incident_service_impact.dart';
import '../base_card.dart';
import '../gis_appeal_deadline.dart';
import '../ios_ui.dart';
import '../user_profile_sheet.dart';

class _TimelineEntry {
  final String label;
  final String value;
  final IconData icon;
  final Color? color;

  const _TimelineEntry({
    required this.label,
    required this.value,
    required this.icon,
    this.color,
  });
}

class IncidentHeaderCard extends ConsumerWidget {
  final IncidentResponse incident;
  final bool showRsoDetails;
  final VoidCallback? onStatusToggle;
  final VoidCallback? onEdit;
  final VoidCallback? onOpenGisAppeal;
  final bool isTogglingStatus;

  const IncidentHeaderCard({
    super.key,
    required this.incident,
    this.showRsoDetails = true,
    this.onStatusToggle,
    this.onEdit,
    this.onOpenGisAppeal,
    this.isTogglingStatus = false,
  });

  String? _formatDate(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return raw;
    return DateFormat('dd.MM.yyyy HH:mm').format(parsed.toLocal());
  }

  int _computeTotalAffectedPopulation() {
    final details = incident.affectedHouseDetails;
    if (details == null || details.isEmpty) return 0;
    final seenIds = <int>{};
    var total = 0;
    for (final d in details) {
      if (seenIds.add(d.savedLocationId)) {
        total += d.residentsCount ?? d.savedLocation?.residentsCount ?? 0;
      }
    }
    return total;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final usersMapAsync = ref.watch(usersMapProvider);
    final usersMap = usersMapAsync.value ?? {};
    final cs = Theme.of(context).colorScheme;
    final red = AppTheme.red(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final accent = AppTheme.accent(context);
    final indigo = AppTheme.systemIndigo;

    String getUsername(int? id) {
      if (id == null) return 'Не назначен';
      final user = usersMap[id];
      if (user != null) return user.formattedDisplayName;
      return 'ID $id';
    }

    void showUserProfile(int? id) {
      if (id == null) return;
      final user = usersMap[id];
      if (user != null) {
        showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          backgroundColor: Colors.transparent,
          builder: (_) => UserProfileSheet(user: user),
        );
      }
    }

    String getNotificationTarget() {
      final config = incident.notificationConfig;
      if (config == null || config.type == AudienceType.broadcast) {
        return 'Всем пользователям';
      }
      if (config.type == AudienceType.roleBased) {
        final roleIds = config.roleIds ?? [];
        if (roleIds.isEmpty) return 'Никому (роли не выбраны)';
        if (roleIds.length == 1) {
          final role = UserRole.fromAnyString(roleIds.first);
          return 'Роль: ${role.title}';
        }
        return 'Выбрано ролей: ${roleIds.length}';
      }
      if (config.type == AudienceType.userBased) {
        final ids = config.userIds ?? [];
        if (ids.isEmpty) return 'Никому (список пуст)';
        if (ids.length == 1) return getUsername(ids.first);
        return 'Выбрано: ${ids.length}';
      }
      return 'Всем';
    }

    final isScheduled = incident.isScheduledLocal;
    final isClosed = incident.status == IncidentStatus.resolved ||
        incident.status == IncidentStatus.closed;
    final isActive = !isScheduled && !isClosed;
    final toggleLabel = incident.isGisAppeal
        ? (isActive ? 'Закрыть в Teplo4' : 'Возобновить в Teplo4')
        : (isActive ? 'Закрыть инцидент' : 'Открыть повторно');
    final isOverdue = !isScheduled && incident.isOverdue;
    final gisBadge = gisJournalBadge(context, incident);

    final statusColor = gisBadge?.$2 ?? (isScheduled ? indigo : (isActive ? red : green));
    final statusLabel = gisBadge?.$1 ?? (isScheduled
        ? 'Запланирован'
        : (incident.status == IncidentStatus.inProgress
            ? 'В работе'
            : (isActive
                ? 'Активен'
                : (incident.status == IncidentStatus.closed ? 'Закрыт' : 'Решён'))));

    // Серьёзность
    final (String, Color)? sevBadge = switch (incidentSeverityCode(incident.severity)) {
      1 => ('Критическая', red),
      2 => ('Высокая', orange),
      3 => ('Обычная', accent),
      4 => ('Низкая', accent),
      _ => null,
    };

    final totalResidentsInHouses = _computeTotalAffectedPopulation();
    final outage = IncidentOutageSummary.fromIncident(
      incident,
      totalResidentsInAffectedHouses: totalResidentsInHouses,
    );
    final stopHotWater = showRsoDetails && outage.hotWaterStopped;
    final stopHeating = showRsoDetails && outage.heatingStopped;

    // Временная шкала (.toLocal())
    final registered = incident.gisRegisteredAt;
    final createdStr = incident.isGisAppeal
        ? (registered == null ? 'Дата не указана' : gisAppealTime(registered))
        : _formatDate(incident.createdAt);
    final startedStr = incident.isGisAppeal ? null : _formatDate(incident.startedAt);
    final finishedStr = incident.isGisAppeal ? null : _formatDate(incident.finishedAt);
    final resolvedStr = _formatDate(incident.resolvedAt);

    final timelineItems = <_TimelineEntry>[
      if (createdStr != null)
        _TimelineEntry(
          label: incident.isGisAppeal ? 'Регистрация в ГИС' : 'Создан',
          value: createdStr,
          icon: Icons.add_circle_outline_rounded,
        ),
      if (startedStr != null)
        _TimelineEntry(
          label: 'Начало',
          value: startedStr,
          icon: Icons.play_circle_outline_rounded,
          color: isScheduled ? indigo : null,
        ),
      if (isClosed && resolvedStr != null)
        _TimelineEntry(
          label: incident.isGisAppeal ? 'Закрыт в приложении' : 'Решён',
          value: resolvedStr,
          icon: Icons.check_circle_outline_rounded,
          color: incident.needsGisReply ? cs.onSurfaceVariant : green,
        )
      else if (finishedStr != null)
        _TimelineEntry(
          label: 'План завершения',
          value: finishedStr,
          icon: Icons.flag_outlined,
          color: isOverdue ? orange : null,
        ),
    ];

    // Котлы (скрыты в режиме организации «Только УК»)
    String? boilersTitle;
    String? boilersSub;
    var isFullStop = false;
    if (showRsoDetails) {
      if (incident.supplyFullyStopped == true) {
        isFullStop = true;
        boilersTitle = 'Подача полностью прекращена';
        boilersSub = 'Теплоноситель не поступает';
      } else if (incident.inactiveBoilerNumbers != null &&
          incident.inactiveBoilerNumbers!.isNotEmpty) {
        final inactive = List<int>.from(incident.inactiveBoilerNumbers!)..sort();
        final numsText = inactive.map((n) => '№$n').join(', ');
        final total = incident.boilerHouse?.totalBoilersCount;
        boilersTitle = total != null && total > 0
            ? 'Не работают котлы $numsText из $total'
            : 'Не работают котлы $numsText';
        boilersSub = 'Частичное ограничение подачи';
      }
    }

    final hasAssigneeProfile =
        incident.assignedTo != null && usersMap[incident.assignedTo] != null;
    final showAuthorRow = incident.reportedBy != null &&
        incident.reportedBy != incident.assignedTo;
    final hasAuthorProfile =
        showAuthorRow && usersMap[incident.reportedBy] != null;

    final showActions = onEdit != null || onStatusToggle != null;

    return BaseCard(
      padding: EdgeInsets.zero,
      child: Stack(
        children: [
          Positioned(
            top: 0,
            bottom: 0,
            left: 0,
            width: 4,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: isOverdue && !incident.isGisAppeal ? orange : statusColor,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(AppTheme.cardCornerRadius),
                  bottomLeft: Radius.circular(AppTheme.cardCornerRadius),
                ),
              ),
            ),
          ),
          SizedBox(
            width: double.infinity,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // ── Статус, серьёзность, флаги и затронутое население ──
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      IosStatusPill(
                        label: statusLabel,
                        color: statusColor,
                        showDot: true,
                      ),
                      if (incident.localPendingAck == true)
                        IosStatusPill(
                          label: 'Ожидает подтверждения',
                          color: AppTheme.orange(context),
                          icon: Icons.cloud_upload_outlined,
                        ),
                      if (incident.isGisAppeal && onOpenGisAppeal != null)
                        FilledButton.tonalIcon(
                          key: const Key('incident_gis_jump'),
                          onPressed: onOpenGisAppeal,
                          icon: const Icon(Icons.arrow_downward_rounded, size: 16),
                          label: const Text('К обращению ГИС ЖКХ'),
                          style: FilledButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                          ),
                        ),
                      if (sevBadge != null)
                        IosStatusPill(
                          label: sevBadge.$1,
                          color: sevBadge.$2,
                          icon: Icons.priority_high_rounded,
                        ),
                      if (isOverdue && !incident.isGisAppeal)
                        IosStatusPill(
                          label: 'Просрочен',
                          color: orange,
                          icon: Icons.warning_amber_rounded,
                        ),
                      if (incident.isGisAppeal && incident.gisAnswerNotRequired)
                        IosStatusPill(
                          label: 'Ответ не требуется',
                          color: cs.onSurfaceVariant,
                        ),
                      if (incident.autoResolveOnFinish && !isClosed && !incident.isGisAppeal)
                        IosStatusPill(
                          label: 'Автозакрытие',
                          color: indigo,
                          icon: Icons.auto_mode_rounded,
                        ),
                      if (showRsoDetails && outage.affectedResidentsLabel != null)
                        IosStatusPill(
                          label: outage.affectedResidentsLabel!,
                          color: outage.isFullOutage || isFullStop ? red : orange,
                          icon: Icons.people_alt_rounded,
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  if (incident.needsGisReply) ...[
                    GisAppealDeadline(incident: incident),
                    const SizedBox(height: 12),
                  ],
                  // ── Заголовок ──
                  SelectableText(
                    incident.title ?? 'Без названия',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.35,
                      color: cs.onSurface,
                      height: 1.22,
                    ),
                  ),
                  if (showRsoDetails &&
                      incident.boilerHouse?.address != null &&
                      incident.boilerHouse!.address.trim().isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Icon(
                          Icons.location_on_outlined,
                          size: 15,
                          color: cs.onSurfaceVariant,
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            incident.boilerHouse!.address,
                            style: TextStyle(
                              fontSize: 13.5,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],

                  // ── Временная шкала в компактной стеклянной плитке ──
                  if (timelineItems.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: AppTheme.subtleFill(context),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: AppTheme.glassBorder(context),
                          width: AppTheme.cardBorderWidth,
                        ),
                      ),
                      child: Wrap(
                        spacing: 18,
                        runSpacing: 10,
                        children: timelineItems
                            .map(
                              (item) => Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    item.icon,
                                    size: 15,
                                    color: item.color ?? cs.onSurfaceVariant,
                                  ),
                                  const SizedBox(width: 6),
                                  Flexible(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          item.label,
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w500,
                                            color: cs.onSurfaceVariant,
                                          ),
                                        ),
                                        Text(
                                          item.value,
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w600,
                                            color: item.color ?? cs.onSurface,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            )
                            .toList(),
                      ),
                    ),
                  ],

                  const SizedBox(height: 14),
                  Divider(
                    height: 0.75,
                    thickness: 0.75,
                    color: AppTheme.glassBorder(context),
                  ),
                  const SizedBox(height: 6),

                  // ── Ответственный ──
                  _buildMetaRow(
                    context: context,
                    icon: Icons.person_rounded,
                    iconColor: accent,
                    label: 'Ответственный',
                    value: getUsername(incident.assignedTo),
                    valueWeight: FontWeight.w600,
                    onTap: hasAssigneeProfile
                        ? () => showUserProfile(incident.assignedTo)
                        : null,
                  ),

                  if (showAuthorRow) ...[
                    Divider(
                      height: 0.75,
                      thickness: 0.75,
                      indent: 46,
                      color: AppTheme.glassBorder(context),
                    ),
                    _buildMetaRow(
                      context: context,
                      icon: Icons.badge_rounded,
                      iconColor: indigo,
                      label: 'Автор',
                      value: getUsername(incident.reportedBy),
                      onTap: hasAuthorProfile
                          ? () => showUserProfile(incident.reportedBy)
                          : null,
                    ),
                  ],

                  Divider(
                    height: 0.75,
                    thickness: 0.75,
                    indent: 46,
                    color: AppTheme.glassBorder(context),
                  ),

                  // ── Оповещение ──
                  _buildMetaRow(
                    context: context,
                    icon: Icons.campaign_rounded,
                    iconColor: AppTheme.systemPurple,
                    label: 'Оповещение',
                    value: getNotificationTarget(),
                  ),

                  // ── Состояние подачи ресурсов (отключённые + подаваемые) ──
                  if (showRsoDetails &&
                      (stopHotWater ||
                          stopHeating ||
                          outage.workingServicesLabel != null)) ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        if (stopHotWater)
                          IosStatusPill(
                            label: 'ГВС остановлено',
                            color: accent,
                            icon: Icons.water_drop_rounded,
                          ),
                        if (stopHeating)
                          IosStatusPill(
                            label: 'Отопление остановлено',
                            color: red,
                            icon: Icons.local_fire_department_rounded,
                          ),
                        if (outage.workingServicesLabel != null)
                          IosStatusPill(
                            label: outage.workingServicesLabel!,
                            color: green,
                            icon: Icons.check_circle_outline_rounded,
                          ),
                      ],
                    ),
                  ],

                  // ── Состояние котлов ──
                  if (boilersTitle != null) ...[
                    const SizedBox(height: 12),
                    IosGlassCard(
                      tintColor: isFullStop ? red : orange,
                      borderRadius: 14,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          IosSquircleIcon(
                            icon: isFullStop
                                ? Icons.error_rounded
                                : Icons.warning_amber_rounded,
                            color: isFullStop ? red : orange,
                            size: 28,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  boilersTitle,
                                  style: TextStyle(
                                    color: isFullStop ? red : orange,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                if (boilersSub != null)
                                  Text(
                                    boilersSub,
                                    style: TextStyle(
                                      color: cs.onSurfaceVariant,
                                      fontSize: 12,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  // ── Кнопки действий ──
                  if (showActions) ...[
                    const SizedBox(height: 16),
                    OverflowBar(
                      spacing: 10,
                      overflowSpacing: 8,
                      alignment: MainAxisAlignment.center,
                      overflowAlignment: OverflowBarAlignment.center,
                      children: [
                        if (onEdit != null)
                          OutlinedButton.icon(
                            onPressed: onEdit,
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(216, 44),
                              padding: const EdgeInsets.symmetric(horizontal: 12),
                            ),
                            icon: const Icon(Icons.edit_rounded, size: 17),
                            label: const Text('Редактировать'),
                          ),
                        if (onStatusToggle != null)
                          FilledButton.icon(
                            onPressed: (isScheduled || isTogglingStatus)
                                ? null
                                : onStatusToggle,
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(216, 44),
                              backgroundColor: isScheduled
                                  ? indigo
                                  : (isActive ? green : accent),
                              disabledBackgroundColor: isScheduled
                                  ? indigo.withAlpha(110)
                                  : (isActive ? green : accent)
                                      .withAlpha(155),
                              foregroundColor: Colors.white,
                              disabledForegroundColor:
                                  Colors.white.withAlpha(220),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                              ),
                            ),
                            icon: isTogglingStatus
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : Icon(
                                    isScheduled
                                        ? Icons.schedule_rounded
                                        : (isActive
                                            ? Icons
                                                .check_circle_outline_rounded
                                            : Icons.replay_rounded),
                                    size: 18,
                                  ),
                            label: Text(
                              isScheduled ? 'Ожидает старта' : toggleLabel,
                              textAlign: TextAlign.center,
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMetaRow({
    required BuildContext context,
    required IconData icon,
    required Color iconColor,
    required String label,
    required String value,
    FontWeight valueWeight = FontWeight.w500,
    VoidCallback? onTap,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 4),
          child: Row(
            children: [
              IosSquircleIcon(
                icon: icon,
                color: iconColor,
                size: 30,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        color: cs.onSurfaceVariant,
                        fontSize: 11.5,
                      ),
                    ),
                    Text(
                      value,
                      style: TextStyle(
                        color: cs.onSurface,
                        fontSize: 14.5,
                        fontWeight: valueWeight,
                      ),
                    ),
                  ],
                ),
              ),
              if (onTap != null)
                Icon(
                  Icons.chevron_right_rounded,
                  color: cs.onSurface.withAlpha(90),
                  size: 20,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
