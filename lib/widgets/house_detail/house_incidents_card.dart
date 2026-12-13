import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/api_models.dart';
import '../../models/boiler_house_models.dart';
import '../../models/incident_models.dart';
import '../../models/location_models.dart';
import '../../screens/incident_detail_screen.dart';
import '../../services/tenant_service.dart';
import '../../services/user_service.dart';
import '../../utils/app_theme.dart';
import '../base_card.dart';
import '../ios_ui.dart';
import 'house_incidents_pdf_sheet.dart';

enum _HouseIncidentFilter { active, all, resolved }

/// Карточка «Инциденты дома» внутри детальной карточки дома
/// в стиле iOS 27.2.1 Liquid Glass (Dark & Light, Desktop & Mobile).
class HouseIncidentsCard extends ConsumerStatefulWidget {
  final SavedLocationResponse location;
  final List<IncidentResponse> incidents;
  final BoilerHouseResponse? boilerHouse;
  final VoidCallback? onCreateIncident;
  final VoidCallback? onOpenJournal;

  const HouseIncidentsCard({
    super.key,
    required this.location,
    required this.incidents,
    this.boilerHouse,
    this.onCreateIncident,
    this.onOpenJournal,
  });

  @override
  ConsumerState<HouseIncidentsCard> createState() => _HouseIncidentsCardState();
}

class _HouseIncidentsCardState extends ConsumerState<HouseIncidentsCard> {
  static const int _initialVisibleCount = 5;

  _HouseIncidentFilter _filter = _HouseIncidentFilter.active;
  bool _showAll = false;
  final Set<int> _expandedDescriptions = <int>{};

  static bool _isResolved(IncidentResponse inc) =>
      inc.status == IncidentStatus.resolved ||
      inc.status == IncidentStatus.closed;

  static int _sortPriority(IncidentResponse inc) {
    if (_isResolved(inc)) return 2;
    if (inc.isScheduledLocal) return 1;
    return 0;
  }

  static DateTime _parseSortDate(IncidentResponse inc) {
    final created = inc.createdAt != null ? DateTime.tryParse(inc.createdAt!) : null;
    if (created != null) return created.toLocal();
    final started = inc.startedAt != null ? DateTime.tryParse(inc.startedAt!) : null;
    if (started != null) return started.toLocal();
    return DateTime.fromMillisecondsSinceEpoch(0);
  }

  static int _compareIncidents(IncidentResponse a, IncidentResponse b) {
    final prioCmp = _sortPriority(a).compareTo(_sortPriority(b));
    if (prioCmp != 0) return prioCmp;
    final dateCmp = _parseSortDate(b).compareTo(_parseSortDate(a));
    if (dateCmp != 0) return dateCmp;
    return b.id.compareTo(a.id);
  }

  static String? _formatLocalDate(IncidentResponse inc) {
    final raw = (inc.createdAt != null && inc.createdAt!.trim().isNotEmpty)
        ? inc.createdAt!
        : inc.startedAt;
    if (raw == null || raw.trim().isEmpty) return null;
    final parsed = DateTime.tryParse(raw.trim());
    if (parsed == null) return raw.trim();
    final local = parsed.toLocal();
    final dd = local.day.toString().padLeft(2, '0');
    final mm = local.month.toString().padLeft(2, '0');
    final yyyy = local.year.toString().padLeft(4, '0');
    final hh = local.hour.toString().padLeft(2, '0');
    final min = local.minute.toString().padLeft(2, '0');
    return '$dd.$mm.$yyyy $hh:$min';
  }

  void _openPdfSheet(Map<int, String> userNamesMap) {
    showHouseIncidentsPdfSheet(
      context,
      location: widget.location,
      incidents: widget.incidents,
      boilerHouse: widget.boilerHouse,
      userNames: userNamesMap,
    );
  }

  void _openIncidentDetail(IncidentResponse inc) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => IncidentDetailScreen(incidentId: inc.id),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final accent = AppTheme.accent(context);
    final red = AppTheme.red(context);
    final orange = AppTheme.orange(context);
    final green = AppTheme.green(context);
    final glassBorder = AppTheme.glassBorder(context);

    final usersMap =
        ref.watch(usersMapProvider).value ?? const <int, APIUserResponse>{};
    final userNamesMap = <int, String>{
      for (final entry in usersMap.entries)
        entry.key: entry.value.formattedDisplayName,
    };

    final allIncidents = List<IncidentResponse>.from(widget.incidents)
      ..sort(_compareIncidents);
    final activeIncidents =
        allIncidents.where((inc) => !_isResolved(inc)).toList();
    final resolvedIncidents =
        allIncidents.where((inc) => _isResolved(inc)).toList();

    final totalCount = allIncidents.length;
    final activeCount = activeIncidents.length;
    final resolvedCount = resolvedIncidents.length;

    final filtered = switch (_filter) {
      _HouseIncidentFilter.all => allIncidents,
      _HouseIncidentFilter.active => activeIncidents,
      _HouseIncidentFilter.resolved => resolvedIncidents,
    };

    final hasMore = filtered.length > _initialVisibleCount;
    final visibleItems = (!_showAll && hasMore)
        ? filtered.take(_initialVisibleCount).toList()
        : filtered;

    return BaseCard(
      padding: EdgeInsets.zero,
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // ── Шапка карточки ──
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 14, 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  IosSquircleIcon(
                    icon: Icons.warning_amber_rounded,
                    color: activeCount > 0 ? red : orange,
                    size: 32,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Инциденты дома',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.2,
                          ),
                        ),
                        if (activeCount > 0 || resolvedCount > 0) ...[
                          const SizedBox(height: 5),
                          Wrap(
                            spacing: 6,
                            runSpacing: 5,
                            children: [
                              if (activeCount > 0)
                                IosStatusPill(
                                  label: 'Активных: $activeCount',
                                  color: red,
                                  showDot: true,
                                ),
                              if (resolvedCount > 0)
                                IosStatusPill(
                                  label: 'Всего: $totalCount',
                                  color: activeCount > 0
                                      ? cs.onSurfaceVariant
                                      : green,
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Tooltip(
                        message: totalCount > 0
                            ? 'Отправить PDF'
                            : 'Нет инцидентов для экспорта',
                        child: FilledButton.tonalIcon(
                          onPressed: totalCount > 0
                              ? () => _openPdfSheet(userNamesMap)
                              : null,
                          icon: const Icon(
                            Icons.picture_as_pdf_rounded,
                            size: 16,
                          ),
                          label: const Text('PDF'),
                          style: FilledButton.styleFrom(
                            backgroundColor: totalCount > 0
                                ? accent.withAlpha(isDark ? 42 : 24)
                                : AppTheme.subtleFill(context),
                            foregroundColor: totalCount > 0
                                ? accent
                                : cs.onSurfaceVariant.withAlpha(130),
                            disabledBackgroundColor:
                                AppTheme.subtleFill(context),
                            disabledForegroundColor:
                                cs.onSurfaceVariant.withAlpha(120),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 0,
                            ),
                            minimumSize: const Size(0, 32),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16),
                              side: BorderSide(
                                color: totalCount > 0
                                    ? accent.withAlpha(isDark ? 72 : 52)
                                    : glassBorder,
                                width: 0.75,
                              ),
                            ),
                            textStyle: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              letterSpacing: -0.1,
                            ),
                          ),
                        ),
                      ),
                      if (widget.onCreateIncident != null) ...[
                        const SizedBox(width: 6),
                        IosCircleIconButton(
                          icon: Icons.add_rounded,
                          tooltip: 'Создать инцидент',
                          iconColor: accent,
                          size: 32,
                          iconSize: 19,
                          onPressed: widget.onCreateIncident,
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),

            Divider(height: 0.75, thickness: 0.75, color: glassBorder),

            // ── Фильтр и список инцидентов ──
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (totalCount > 0) ...[
                    IosSegmentedControl<_HouseIncidentFilter>(
                      selected: _filter,
                      segments: {
                        _HouseIncidentFilter.active: 'Активные ($activeCount)',
                        _HouseIncidentFilter.all: 'Все ($totalCount)',
                        _HouseIncidentFilter.resolved:
                            'Завершённые ($resolvedCount)',
                      },
                      onChanged: (next) {
                        if (next == _filter) return;
                        setState(() {
                          _filter = next;
                          _showAll = false;
                        });
                      },
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (visibleItems.isEmpty)
                    _buildEmptyState(context, totalCount: totalCount)
                  else ...[
                    for (int i = 0; i < visibleItems.length; i++) ...[
                      if (i > 0) const SizedBox(height: 10),
                      _IncidentListItem(
                        incident: visibleItems[i],
                        dateText: _formatLocalDate(visibleItems[i]),
                        assigneeName: _resolveAssigneeName(
                          visibleItems[i].assignedTo,
                          usersMap,
                        ),
                        isExpanded:
                            _expandedDescriptions.contains(visibleItems[i].id),
                        onToggleExpand: () {
                          final id = visibleItems[i].id;
                          setState(() {
                            if (_expandedDescriptions.contains(id)) {
                              _expandedDescriptions.remove(id);
                            } else {
                              _expandedDescriptions.add(id);
                            }
                          });
                        },
                        onTap: () => _openIncidentDetail(visibleItems[i]),
                      ),
                    ],
                    if (hasMore) ...[
                      const SizedBox(height: 10),
                      SizedBox(
                        width: double.infinity,
                        child: TextButton.icon(
                          onPressed: () =>
                              setState(() => _showAll = !_showAll),
                          icon: Icon(
                            _showAll
                                ? Icons.keyboard_arrow_up_rounded
                                : Icons.keyboard_arrow_down_rounded,
                            size: 19,
                          ),
                          label: Text(
                            _showAll
                                ? 'Свернуть'
                                : 'Показать все (${filtered.length})',
                          ),
                          style: TextButton.styleFrom(
                            backgroundColor: AppTheme.subtleFill(context),
                            foregroundColor: accent,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 10,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                              side: BorderSide(
                                color: glassBorder,
                                width: AppTheme.cardBorderWidth,
                              ),
                            ),
                            textStyle: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                  if (widget.onOpenJournal != null && totalCount > 0) ...[
                    const SizedBox(height: 10),
                    Divider(height: 0.75, thickness: 0.75, color: glassBorder),
                    const SizedBox(height: 6),
                    InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: widget.onOpenJournal,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 7,
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.list_alt_rounded,
                              size: 16,
                              color: accent,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              'Открыть в журнале инцидентов',
                              style: TextStyle(
                                color: accent,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(width: 2),
                            Icon(
                              Icons.chevron_right_rounded,
                              size: 17,
                              color: accent,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String? _resolveAssigneeName(
    int? assignedTo,
    Map<int, APIUserResponse> usersMap,
  ) {
    if (assignedTo == null) return null;
    final user = usersMap[assignedTo];
    if (user != null) return user.formattedDisplayName;
    return 'Сотрудник #$assignedTo';
  }

  Widget _buildEmptyState(BuildContext context, {required int totalCount}) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);

    final (IconData icon, Color color, String title, String subtitle) =
        totalCount == 0
            ? (
                Icons.check_circle_outline_rounded,
                green,
                'Инцидентов по дому нет',
                'По этому адресу ещё не зафиксировано ни одного инцидента',
              )
            : _filter == _HouseIncidentFilter.active
                ? (
                    Icons.verified_rounded,
                    green,
                    'Нет активных инцидентов',
                    'Все зафиксированные инциденты по этому дому завершены',
                  )
                : (
                    Icons.history_toggle_off_rounded,
                    accent,
                    'Нет завершённых инцидентов',
                    'Завершённые инциденты появятся здесь после решения',
                  );

    return IosGlassCard(
      tintColor: color,
      borderRadius: 16,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          IosSquircleIcon(
            icon: icon,
            color: color,
            size: 40,
            iconSize: 22,
          ),
          const SizedBox(height: 10),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: cs.onSurface,
              fontSize: 15,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            subtitle,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: cs.onSurfaceVariant,
              fontSize: 12.5,
              height: 1.35,
            ),
          ),
          if (totalCount == 0 && widget.onCreateIncident != null) ...[
            const SizedBox(height: 14),
            FilledButton.tonalIcon(
              onPressed: widget.onCreateIncident,
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('Создать инцидент'),
              style: FilledButton.styleFrom(
                backgroundColor: accent.withAlpha(isDark ? 42 : 24),
                foregroundColor: accent,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: BorderSide(
                    color: accent.withAlpha(isDark ? 72 : 52),
                    width: 0.75,
                  ),
                ),
                textStyle: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _IncidentListItem extends ConsumerWidget {
  final IncidentResponse incident;
  final String? dateText;
  final String? assigneeName;
  final bool isExpanded;
  final VoidCallback onToggleExpand;
  final VoidCallback onTap;

  const _IncidentListItem({
    required this.incident,
    required this.dateText,
    required this.assigneeName,
    required this.isExpanded,
    required this.onToggleExpand,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = Theme.of(context).colorScheme;
    final red = AppTheme.red(context);
    final orange = AppTheme.orange(context);
    final green = AppTheme.green(context);
    final accent = AppTheme.accent(context);
    final indigo = AppTheme.systemIndigo;
    final subtleFill = AppTheme.subtleFill(context);
    final glassBorder = AppTheme.glassBorder(context);

    final isResolved = incident.status == IncidentStatus.resolved ||
        incident.status == IncidentStatus.closed;
    final isScheduled = !isResolved && incident.isScheduledLocal;
    final isInProgress =
        !isResolved && !isScheduled && incident.status == IncidentStatus.inProgress;
    final isActive = !isResolved && !isScheduled;

    final Color statusColor = isResolved
        ? green
        : isScheduled
            ? indigo
            : (isInProgress ? orange : red);

    final String statusLabel = isScheduled
        ? 'Запланирован'
        : isInProgress
            ? 'В работе'
            : isActive
                ? 'Активен'
                : (incident.status == IncidentStatus.closed
                    ? 'Закрыт'
                    : 'Решён');

    final sevRaw = incident.severity?.trim().toLowerCase();
    final (String, Color)? severityBadge = switch (sevRaw) {
      '1' || 'critical' => ('Критическая', red),
      '2' || 'high' => ('Высокая', orange),
      '3' || 'normal' || 'medium' => ('Обычная', accent),
      _ => null,
    };

    final titleText = (incident.title?.trim().isNotEmpty == true)
        ? incident.title!.trim()
        : 'Инцидент #${incident.id}';

    final descriptionText = incident.description?.trim() ?? '';
    final hasDescription = descriptionText.isNotEmpty;
    final isLongDescription = descriptionText.length > 160 ||
        '\n'.allMatches(descriptionText).length >= 3;

    final hasRso = ref.watch(currentOrganizationFunctionProvider).hasRso;
    final hotWaterStopped = hasRso && incident.resourceHotWaterStopped == 1;
    final heatingStopped = hasRso && incident.resourceHeatingStopped == 1;
    final fullStopOnly = hasRso &&
        incident.supplyFullyStopped == true &&
        !hotWaterStopped &&
        !heatingStopped;
    final resourcePillColor = isActive ? red : cs.onSurfaceVariant;

    return IosGlassCard(
      tintColor: isActive ? statusColor : (isScheduled ? indigo : null),
      borderRadius: 16,
      onTap: onTap,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Цветной левый индикатор состояния инцидента
            Container(
              width: 4,
              color: statusColor,
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 11, 12, 11),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Верхняя строка: #ID, статус, серьёзность, дата
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          '#${incident.id}',
                          style: TextStyle(
                            color: cs.onSurfaceVariant,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        IosStatusPill(
                          label: statusLabel,
                          color: statusColor,
                          showDot: isActive,
                        ),
                        if (severityBadge != null)
                          IosStatusPill(
                            label: severityBadge.$1,
                            color: severityBadge.$2,
                          ),
                        if (dateText != null)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.schedule_rounded,
                                size: 13,
                                color: cs.onSurfaceVariant.withAlpha(170),
                              ),
                              const SizedBox(width: 4),
                              Text(
                                dateText!,
                                style: TextStyle(
                                  color: cs.onSurfaceVariant,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w500,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),

                    const SizedBox(height: 8),

                    // Титульное название инцидента
                    Text(
                      titleText,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: cs.onSurface,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.2,
                        height: 1.25,
                      ),
                    ),

                    const SizedBox(height: 7),

                    // Описание инцидента
                    if (hasDescription)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: subtleFill,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: glassBorder,
                            width: 0.6,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              descriptionText,
                              maxLines: isExpanded ? null : 4,
                              overflow: isExpanded
                                  ? TextOverflow.visible
                                  : TextOverflow.ellipsis,
                              style: TextStyle(
                                color: cs.onSurface.withAlpha(220),
                                fontSize: 13.5,
                                height: 1.38,
                              ),
                            ),
                            if (isLongDescription) ...[
                              const SizedBox(height: 4),
                              GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: onToggleExpand,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 2,
                                  ),
                                  child: Text(
                                    isExpanded ? 'Свернуть' : 'Читать полностью',
                                    style: TextStyle(
                                      color: accent,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      )
                    else
                      Text(
                        'Без описания',
                        style: TextStyle(
                          color: cs.onSurfaceVariant.withAlpha(155),
                          fontSize: 12.5,
                          fontStyle: FontStyle.italic,
                        ),
                      ),

                    const SizedBox(height: 9),

                    // Нижняя мета-строка: остановленные ресурсы, ответственный, стрелка
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (hotWaterStopped)
                                IosStatusPill(
                                  label: 'ГВС',
                                  color: resourcePillColor,
                                  icon: Icons.water_drop_rounded,
                                ),
                              if (heatingStopped)
                                IosStatusPill(
                                  label: 'Отопление',
                                  color: resourcePillColor,
                                  icon: Icons.local_fire_department_rounded,
                                ),
                              if (fullStopOnly)
                                IosStatusPill(
                                  label: 'Подача остановлена',
                                  color: resourcePillColor,
                                  icon: Icons.block_rounded,
                                ),
                              if (assigneeName != null)
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.person_outline_rounded,
                                      size: 14,
                                      color: cs.onSurfaceVariant,
                                    ),
                                    const SizedBox(width: 4),
                                    Flexible(
                                      child: Text(
                                        assigneeName!,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: cs.onSurfaceVariant,
                                          fontSize: 12,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 19,
                          color: cs.onSurface.withAlpha(95),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
