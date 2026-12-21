/// Компактная плавающая мини-карточка котельной поверх карты (Шаг 1 двухшагового UX)
/// и вычисление живых offline-first метрик по `MapDataState`.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../models/boiler_house_models.dart';
import '../../models/equipment_models.dart';
import '../../models/heating_network_models.dart';
import '../../models/incident_models.dart';
import '../../models/location_models.dart';
import '../../models/telemetry_models.dart';
import '../../providers/map_providers.dart';
import '../../providers/network_editor_controller.dart';
import '../../utils/app_theme.dart';
import '../../utils/heating_network_styles.dart';
import '../../utils/incident_service_impact.dart';

/// Блокирует ли активный инструмент «Режима конструктора сетей» обычный тап по котельной.
/// При рисовании / расстановке ТК / правке вершин / «Ножницах» мини-карточка не всплывает,
/// чтобы не мешать магнитному прилипанию (Snapping 20 pt) и старту трассы от котельной.
bool isNetworkEditorBlockingBoilerTap(NetworkEditorState editorState) {
  return editorState.isActive && editorState.tool != NetworkEditorTool.idle;
}

/// Читаемый заголовок котельной для мини-карточки и полной карточки.
String boilerHouseDisplayTitle(BoilerHouseResponse bh) {
  final site = bh.siteNumber?.trim() ?? '';
  if (site.isNotEmpty) {
    return 'Котельная • Уч. $site';
  }
  return 'Котельная #${bh.id}';
}

/// Компактное форматирование протяжённости теплотрассы (`420 м` / `1.35 км`).
String formatNetworkLength(double meters) {
  if (meters <= 0) return '0 м';
  if (meters >= 1000.0) {
    return '${(meters / 1000.0).toStringAsFixed(2)} км';
  }
  return '${meters.round()} м';
}

/// Агрегированные живые метрики котельной из `MapDataState` (работают офлайн из Drift).
class BoilerHouseMetrics {
  final List<SavedLocationResponse> linkedHouses;
  final int? directoryCount;
  final int totalResidents;
  final List<IncidentResponse> allIncidents;
  final List<IncidentResponse> activeIncidents;
  final String colorStatus; // 'normal' | 'partial' | 'full'
  final int residentsWithoutHeating;
  final int residentsWithoutHotWater;

  // Сводка по графу тепловой сети котельной
  final List<NetworkNodeModel> networkNodes;
  final List<PipeSegmentModel> pipeSegments;
  final int chambersCount;
  final double totalLengthM;
  final double singlePipeLengthM;
  final int problematicSegmentsCount;

  const BoilerHouseMetrics({
    required this.linkedHouses,
    this.directoryCount,
    required this.totalResidents,
    required this.allIncidents,
    required this.activeIncidents,
    required this.colorStatus,
    required this.residentsWithoutHeating,
    required this.residentsWithoutHotWater,
    required this.networkNodes,
    required this.pipeSegments,
    required this.chambersCount,
    required this.totalLengthM,
    required this.singlePipeLengthM,
    required this.problematicSegmentsCount,
  });

  int get housesCount => directoryCount ?? linkedHouses.length;
  int get activeIncidentsCount => activeIncidents.length;
  int get nodesCount => networkNodes.length;
  int get segmentsCount => pipeSegments.length;
  bool get hasActiveIncidents => activeIncidents.isNotEmpty;
  bool get hasNetwork => pipeSegments.isNotEmpty || networkNodes.isNotEmpty;

  factory BoilerHouseMetrics.fromMapData(
    BoilerHouseResponse bh,
    MapDataState data,
  ) {
    final houses = data.locations
        .where((loc) => loc.boilerHouseId == bh.id && loc.isOffBalance != true)
        .toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    final residents = houses.fold<int>(0, (sum, l) => sum + (l.residentsCount ?? 0));

    final houseIdsOfBh = {for (final l in houses) l.id};
    final segIdsOfBh = {
      for (final s in data.pipeSegments)
        if (!s.isDeleted && s.backendId != null && s.boilerHouseId == bh.id)
          s.backendId!,
    };
    final nodeIdsOfBh = {
      for (final n in data.networkNodes)
        if (!n.isDeleted && n.backendId != null && n.boilerHouseId == bh.id)
          n.backendId!,
    };

    final bhIncidents = data.incidents.where((inc) {
      if (inc.boilerHouseId == bh.id) return true;
      if (inc.boilerHouseId != null && inc.boilerHouseId! > 0) return false;
      if (inc.pipeSegmentId != null && segIdsOfBh.contains(inc.pipeSegmentId!)) {
        return true;
      }
      if (inc.networkNodeId != null && nodeIdsOfBh.contains(inc.networkNodeId!)) {
        return true;
      }
      if (!isThermalOrSupplyIncident(inc)) return false;
      final affected = <int>{
        ...?inc.affectedHouseIds,
        if (inc.affectedHouseDetails != null)
          for (final d in inc.affectedHouseDetails!) d.savedLocationId,
      };
      return affected.any(houseIdsOfBh.contains);
    }).toList()
      ..sort((a, b) => (b.createdAt ?? '').compareTo(a.createdAt ?? ''));

    final activeIncs = bhIncidents
        .where(
          (inc) =>
              inc.status != IncidentStatus.resolved &&
              inc.status != IncidentStatus.closed &&
              !inc.isScheduledLocal,
        )
        .toList();

    // Дедуплицированный подсчёт жильцов без отопления / без ГВС по уникальным домам
    // (2 одновременных инцидента на одном доме не удваивают число пострадавших).
    final houseById = {for (final l in houses) l.id: l};
    final residentsByHouseId = <int, int>{
      for (final l in houses) l.id: l.residentsCount ?? 0,
    };
    final heatingOffHouseIds = <int>{};
    final hotWaterOffHouseIds = <int>{};

    for (final inc in activeIncs) {
      final heatStopped = isIncidentHeatingStopped(inc);
      final hwStopped = isIncidentHotWaterStopped(inc);
      if (!heatStopped && !hwStopped) continue;

      final incHouseIds = <int>{};
      if (inc.affectedHouseDetails != null && inc.affectedHouseDetails!.isNotEmpty) {
        for (final d in inc.affectedHouseDetails!) {
          incHouseIds.add(d.savedLocationId);
          final r = d.residentsCount ??
              d.savedLocation?.residentsCount ??
              houseById[d.savedLocationId]?.residentsCount;
          if (r != null && r > 0) {
            residentsByHouseId[d.savedLocationId] = r;
          }
        }
      }
      if (inc.affectedHouseIds != null) {
        incHouseIds.addAll(inc.affectedHouseIds!);
      }
      // Если вся подача по котельной прекращена, а дома не выбраны — считаем все дома котельной
      if (incHouseIds.isEmpty && inc.supplyFullyStopped == true) {
        incHouseIds.addAll(houseById.keys);
      }

      if (heatStopped) heatingOffHouseIds.addAll(incHouseIds);
      if (hwStopped) hotWaterOffHouseIds.addAll(incHouseIds);
    }

    final withoutHeating = heatingOffHouseIds.fold<int>(
      0,
      (sum, id) => sum + (residentsByHouseId[id] ?? 0),
    );
    final withoutHotWater = hotWaterOffHouseIds.fold<int>(
      0,
      (sum, id) => sum + (residentsByHouseId[id] ?? 0),
    );

    final nodes = data.networkNodes
        .where((n) => !n.isDeleted && n.boilerHouseId == bh.id)
        .toList();
    final segs = data.pipeSegments
        .where((s) => !s.isDeleted && s.boilerHouseId == bh.id)
        .toList();

    final chambers = nodes.where((n) => n.nodeType == NetworkNodeType.heatChamber).length;
    double lenM = 0.0;
    double singleLenM = 0.0;
    int problematic = 0;
    for (final s in segs) {
      lenM += s.effectiveLengthM;
      singleLenM += s.singlePipeLengthM;
      final isBad = s.conditionStatus == SegmentCondition.dilapidated ||
          s.conditionStatus == SegmentCondition.preEmergency ||
          (s.wearPercent != null && s.wearPercent! >= 70) ||
          s.incidentsCount3y > 0;
      if (isBad) problematic++;
    }

    return BoilerHouseMetrics(
      linkedHouses: houses,
      directoryCount: data.directory?.boilerCounts[bh.id],
      totalResidents: residents,
      allIncidents: bhIncidents,
      activeIncidents: activeIncs,
      colorStatus: data.colorStatusForBoilerHouse(bh.id),
      residentsWithoutHeating: withoutHeating,
      residentsWithoutHotWater: withoutHotWater,
      networkNodes: nodes,
      pipeSegments: segs,
      chambersCount: chambers,
      totalLengthM: lenM,
      singlePipeLengthM: singleLenM,
      problematicSegmentsCount: problematic,
    );
  }
}

/// Компактная плавающая мини-карточка котельной (квадрат-превью) прямо на карте.
/// Вся поверхность кликабельна и открывает полную карточку котельной (Шаг 2).
class BoilerHouseMiniCard extends StatelessWidget {
  final BoilerHouseResponse boilerHouse;
  final BoilerHouseMetrics metrics;
  final BoilerHouseEquipmentSummaryModel? equipmentSummary;
  final TelemetryOverviewModel? telemetryOverview;
  final VoidCallback onOpenFullCard;
  final VoidCallback onClose;
  final bool isFilteredToThisBoiler;
  final VoidCallback? onToggleFilterNetwork;
  final VoidCallback? onShowHouses;
  final VoidCallback? onOpenDigitalTwin;
  final VoidCallback? onDraw3DBuilding;

  const BoilerHouseMiniCard({
    super.key,
    required this.boilerHouse,
    required this.metrics,
    this.equipmentSummary,
    this.telemetryOverview,
    required this.onOpenFullCard,
    required this.onClose,
    this.isFilteredToThisBoiler = false,
    this.onToggleFilterNetwork,
    this.onShowHouses,
    this.onOpenDigitalTwin,
    this.onDraw3DBuilding,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final cardWidth = math.min(screenWidth - 32.0, screenWidth < 600 ? 312.0 : 320.0);

    final statusColor = switch (metrics.colorStatus) {
      'full' => AppTheme.red(context),
      'partial' => AppTheme.orange(context),
      _ => AppTheme.green(context),
    };
    final statusLabel = switch (metrics.colorStatus) {
      'full' => 'Авария',
      'partial' => 'Инцидент',
      _ => 'Штатно',
    };
    final accent = AppTheme.accent(context);

    return ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: math.min(236.0, cardWidth),
        maxWidth: cardWidth,
      ),
      child: Material(
        color: Colors.transparent,
        child: Container(
          decoration: BoxDecoration(
            color: cs.surface.withValues(alpha: isDark ? 0.96 : 0.98),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: metrics.hasActiveIncidents
                  ? statusColor.withValues(alpha: 0.55)
                  : AppTheme.glassBorder(context),
              width: metrics.hasActiveIncidents ? 1.3 : 1.0,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.42 : 0.18),
                blurRadius: 20,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: InkWell(
              key: const ValueKey('boiler_house_mini_card_surface'),
              onTap: onOpenFullCard,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(13, 12, 12, 11),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Верхняя строка: иконка + статус + (опц. фильтр сети) + закрыть ×
                    Row(
                      children: [
                        Container(
                          width: 30,
                          height: 30,
                          decoration: BoxDecoration(
                            color: statusColor.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(9),
                          ),
                          child: Icon(
                            Icons.factory_rounded,
                            size: 17,
                            color: statusColor,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Row(
                            children: [
                              Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  color: statusColor,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  statusLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    color: statusColor,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (onDraw3DBuilding != null)
                          IconButton(
                            key: const ValueKey('boiler_mini_card_edit_3d_btn'),
                            tooltip: 'Изменить 3D-контур котельной',
                            iconSize: 18,
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.view_in_ar_rounded),
                            onPressed: onDraw3DBuilding,
                          ),
                        if (onToggleFilterNetwork != null)
                          Tooltip(
                            message: isFilteredToThisBoiler
                                ? 'Показать всю карту'
                                : 'Показать только сеть этой котельной',
                            child: InkWell(
                              key: const ValueKey('boiler_mini_card_filter_btn'),
                              borderRadius: BorderRadius.circular(14),
                              onTap: onToggleFilterNetwork,
                              child: Container(
                                width: 28,
                                height: 28,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: isFilteredToThisBoiler
                                      ? HeatingNetworkPalette.steelPpuPe.withValues(alpha: 0.16)
                                      : cs.surfaceContainerHighest.withValues(alpha: 0.6),
                                ),
                                child: Icon(
                                  isFilteredToThisBoiler
                                      ? Icons.filter_alt_rounded
                                      : Icons.filter_alt_outlined,
                                  size: 16,
                                  color: isFilteredToThisBoiler
                                      ? HeatingNetworkPalette.steelPpuPe
                                      : cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                        const SizedBox(width: 4),
                        InkWell(
                          key: const ValueKey('boiler_mini_card_close_btn'),
                          borderRadius: BorderRadius.circular(14),
                          onTap: onClose,
                          child: Container(
                            width: 28,
                            height: 28,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: cs.surfaceContainerHighest.withValues(alpha: 0.6),
                            ),
                            child: Icon(
                              Icons.close_rounded,
                              size: 16,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 9),

                    // Название котельной и полный адрес (компактный перенос без обрезки)
                    Text(
                      boilerHouseDisplayTitle(boilerHouse),
                      softWrap: true,
                      style: TextStyle(
                        fontSize: 13.0,
                        height: 1.2,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                        letterSpacing: -0.2,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      boilerHouse.address,
                      softWrap: true,
                      style: TextStyle(
                        fontSize: 11.8,
                        height: 1.22,
                        color: cs.onSurface.withAlpha(175),
                      ),
                    ),
                    const SizedBox(height: 10),

                    // Компактные живые метрики (2 ячейки в ряд)
                    Row(
                      children: [
                        Expanded(
                          child: _MiniMetricTile(
                            icon: Icons.home_work_outlined,
                            color: accent,
                            label: 'Дома',
                            value: '${metrics.housesCount}',
                          ),
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: _MiniMetricTile(
                            icon: metrics.hasActiveIncidents
                                ? Icons.warning_amber_rounded
                                : Icons.check_circle_outline_rounded,
                            color: metrics.hasActiveIncidents
                                ? statusColor
                                : AppTheme.green(context),
                            label: 'Инциденты',
                            value: '${metrics.activeIncidentsCount}',
                            emphasized: metrics.hasActiveIncidents,
                          ),
                        ),
                      ],
                    ),

                    // Живая сводка онлайн-телеметрии (если есть)
                    if (telemetryOverview != null) ...[
                      const SizedBox(height: 7),
                      _MiniTelemetryStrip(overview: telemetryOverview!),
                    ],

                    // Сводка по котлам и мощности (живая / из Drift)
                    if (equipmentSummary != null &&
                        (equipmentSummary!.boilersTotal > 0 ||
                            equipmentSummary!.groupsCount > 0)) ...[
                      const SizedBox(height: 7),
                      _MiniBoilerEquipmentStrip(summary: equipmentSummary!),
                    ],

                    // Сводка по теплосети (если трассы уже нанесены)
                    if (metrics.segmentsCount > 0) ...[
                      const SizedBox(height: 7),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                        decoration: BoxDecoration(
                          color: HeatingNetworkPalette.steelPpuPe.withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.timeline_rounded,
                              size: 14,
                              color: HeatingNetworkPalette.steelPpuPe,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                'Сеть: ${metrics.segmentsCount} уч. • ${formatNetworkLength(metrics.totalLengthM)}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: HeatingNetworkPalette.steelPpuPe,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],

                    if (onOpenDigitalTwin != null) ...[
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          key: const ValueKey('boiler_mini_card_digital_twin_btn'),
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            minimumSize: const Size(0, 36),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(11),
                            ),
                            backgroundColor: const Color(0xFF0D9488),
                            foregroundColor: Colors.white,
                          ),
                          onPressed: onOpenDigitalTwin,
                          icon: const Icon(Icons.hub_rounded, size: 16),
                          label: const Text(
                            'Цифровой двойник · Live',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ],

                    if (onShowHouses != null) ...[
                      const SizedBox(height: 9),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.tonalIcon(
                          key: const ValueKey('boiler_mini_card_show_houses_btn'),
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            minimumSize: const Size(0, 36),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(11),
                            ),
                            backgroundColor:
                                accent.withValues(alpha: isDark ? 0.22 : 0.12),
                            foregroundColor: accent,
                          ),
                          onPressed: onShowHouses,
                          icon: const Icon(Icons.home_work_rounded, size: 16),
                          label: Text(
                            'Показать дома (${metrics.housesCount})',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ],

                    const SizedBox(height: 10),
                    Divider(height: 1, thickness: 0.7, color: AppTheme.glassBorder(context)),
                    const SizedBox(height: 8),

                    // Призыв внизу карточки
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Открыть карточку',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: accent,
                            ),
                          ),
                        ),
                        Icon(
                          Icons.arrow_forward_rounded,
                          size: 16,
                          color: accent,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MiniMetricTile extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String label;
  final String value;
  final bool emphasized;

  const _MiniMetricTile({
    required this.icon,
    required this.color,
    required this.label,
    required this.value,
    this.emphasized = false,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
      decoration: BoxDecoration(
        color: emphasized
            ? color.withValues(alpha: 0.14)
            : cs.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(11),
        border: emphasized
            ? Border.all(color: color.withValues(alpha: 0.45), width: 0.9)
            : null,
      ),
      child: Row(
        children: [
          Icon(icon, size: 15, color: color),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: emphasized ? color : cs.onSurface,
                    height: 1.05,
                  ),
                ),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.5,
                    color: cs.onSurface.withAlpha(150),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MiniBoilerEquipmentStrip extends StatelessWidget {
  final BoilerHouseEquipmentSummaryModel summary;

  const _MiniBoilerEquipmentStrip({required this.summary});

  @override
  Widget build(BuildContext context) {
    final active = summary.boilersByStatus['active'] ?? 0;
    final standby = summary.boilersByStatus['standby'] ?? 0;
    final maint = summary.boilersByStatus['maintenance'] ?? 0;
    final faulty = summary.boilersByStatus['faulty'] ?? 0;

    final hasAlarm = faulty > 0 || summary.hasPowerDeficit;
    final stripColor = hasAlarm
        ? const Color(0xFFDC2626)
        : summary.needsStandbyStart
            ? const Color(0xFFD97706)
            : const Color(0xFF0D9488);

    final parts = <String>[
      if (active > 0) '$active раб.',
      if (standby > 0) '$standby рез.',
      if (maint > 0) '$maint рем.',
      if (faulty > 0) '$faulty авар.',
    ];
    final boilersLine =
        'Котлы (${summary.boilersTotal}): ${parts.isEmpty ? 'нет данных' : parts.join(' / ')}';

    final hasPower = summary.availableThermalPowerMw > 0 ||
        summary.installedThermalPowerMw > 0;
    final hasLoad = summary.housesTotalHeatLoadGcalH > 0;

    return Container(
      key: const ValueKey('boiler_mini_card_equipment_strip'),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: stripColor.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(10),
        border: hasAlarm
            ? Border.all(color: stripColor.withValues(alpha: 0.45), width: 0.9)
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.local_fire_department_rounded,
                size: 14,
                color: stripColor,
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  boilersLine,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: stripColor,
                  ),
                ),
              ),
            ],
          ),
          if (hasPower || hasLoad) ...[
            const SizedBox(height: 2),
            Text(
              [
                if (hasPower)
                  'Распол.: ${summary.availableThermalPowerMw.toStringAsFixed(2)} МВт (${summary.availableThermalPowerGcalH.toStringAsFixed(2)} Гкал/ч)',
                if (hasLoad)
                  'Нагр.: ${summary.housesTotalHeatLoadGcalH.toStringAsFixed(2)} Гкал/ч',
                if (summary.hasPowerDeficit) 'ДЕФИЦИТ',
                if (!summary.hasPowerDeficit && summary.needsStandbyStart)
                  'Нужен резерв',
              ].join(' • '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: hasAlarm ? FontWeight.w700 : FontWeight.w500,
                color: hasAlarm
                    ? const Color(0xFFDC2626)
                    : Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _MiniTelemetryStrip extends StatelessWidget {
  final TelemetryOverviewModel overview;

  const _MiniTelemetryStrip({required this.overview});

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final color = TelemetryFormat.statusColor(overview.isLive ? overview.overallStatus : 'offline', brightness);
    final parts = <String>[
      if (overview.supplyTempC != null || overview.returnTempC != null)
        '${TelemetryFormat.numRu(overview.supplyTempC)}° / ${TelemetryFormat.numRu(overview.returnTempC)}°C',
      if (overview.thermalPowerGcalH != null)
        '${TelemetryFormat.numRu(overview.thermalPowerGcalH)} Гкал/ч',
      if (overview.efficiencyPct != null)
        'КПД ${TelemetryFormat.numRu(overview.efficiencyPct, decimals: 0)}%',
    ];

    return Container(
      key: const ValueKey('boiler_mini_card_telemetry_strip'),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.11),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.35), width: 0.8),
      ),
      child: Row(
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              parts.isNotEmpty
                  ? '${overview.sourceLabel} · ${parts.join(' · ')}'
                  : overview.sourceLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.2,
                fontWeight: FontWeight.w700,
                color: color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
