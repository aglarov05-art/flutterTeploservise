/// Навигация 7 разделов Цифрового двойника котельной и компактные live-панели Фазы 1:
/// - [TwinSection]: `Обзор | Оборудование | Параметры и тренды | Журнал | Эффективность | Обслуживание | Заявки`;
/// - [TwinNavigationRail] (Desktop >= 960px) и [TwinCompactNavBar] (Mobile/Tablet);
/// - [TwinDesktopSummaryPanel]: боковая живая панель КПД/Мощности/ΔT/Подачи/Обратки/Подпитки/Газа
///   рядом с 3D-сценой (компоновка «в одном окне» по Слайду 6 PDF v2);
/// - Живые представления вкладок «Оборудование», «Эффективность», «Обслуживание», «Заявки»
///   (которые далее углубятся в Фазах 2–5).
///
/// 0 `dart:io`, 100% Web-совместим.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../models/telemetry_models.dart';
import '../../../utils/app_theme.dart';
import '../../../utils/boiler_thermal_math.dart';
import '../../ios_ui.dart';

enum TwinSection {
  overview('Обзор', Icons.view_in_ar_rounded),
  equipment('Оборудование', Icons.precision_manufacturing_rounded),
  params('Параметры и тренды', Icons.analytics_rounded),
  journal('Журнал', Icons.event_note_rounded),
  efficiency('Эффективность', Icons.bolt_rounded),
  maintenance('Обслуживание', Icons.build_circle_outlined),
  appeals('Заявки', Icons.assignment_turned_in_outlined);

  final String label;
  final IconData icon;
  const TwinSection(this.label, this.icon);
}

/// Левая стеклянная навигационная панель Цифрового двойника (Desktop/Web >= 960px).
class TwinNavigationRail extends StatelessWidget {
  final TwinSection active;
  final int activeAlertsCount;
  final int activeIncidentsCount;
  final ValueChanged<TwinSection> onSelect;
  final VoidCallback onOpenComparison;

  const TwinNavigationRail({
    super.key,
    required this.active,
    required this.activeAlertsCount,
    required this.activeIncidentsCount,
    required this.onSelect,
    required this.onOpenComparison,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;
    final isDark = theme.brightness == Brightness.dark;
    final accent = AppTheme.accent(context);
    final red = AppTheme.red(context);

    return Container(
      key: const ValueKey('twin_desktop_sidebar'),
      width: 224,
      margin: const EdgeInsets.fromLTRB(12, 4, 0, 14),
      padding: const EdgeInsets.fromLTRB(10, 12, 10, 12),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1A1E24) : Colors.white.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: onSurface.withValues(alpha: isDark ? 0.09 : 0.07)),
        boxShadow: isDark
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.04),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 2, 8, 6),
            child: Text(
              'ВСЕ КОТЕЛЬНЫЕ',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.7,
                color: onSurface.withValues(alpha: 0.45),
              ),
            ),
          ),
          InkWell(
            key: const ValueKey('twin_open_comparison_btn'),
            borderRadius: BorderRadius.circular(12),
            onTap: () {
              HapticFeedback.selectionClick();
              onOpenComparison();
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              decoration: BoxDecoration(
                color: onSurface.withValues(alpha: isDark ? 0.06 : 0.04),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Icon(Icons.compare_arrows_rounded, size: 17, color: accent),
                  const SizedBox(width: 9),
                  const Expanded(
                    child: Text(
                      'Сравнение котельных',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 2, 8, 6),
            child: Text(
              'КОТЕЛЬНАЯ',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.7,
                color: onSurface.withValues(alpha: 0.45),
              ),
            ),
          ),
          Expanded(
            child: ListView(
              children: [
                for (final sec in TwinSection.values) ...[
                  _NavTile(
                    section: sec,
                    selected: sec == active,
                    badgeCount: sec == TwinSection.journal
                        ? activeAlertsCount
                        : (sec == TwinSection.appeals ? activeIncidentsCount : 0),
                    accent: accent,
                    badgeColor: red,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      onSelect(sec);
                    },
                  ),
                  const SizedBox(height: 3),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _NavTile extends StatelessWidget {
  final TwinSection section;
  final bool selected;
  final int badgeCount;
  final Color accent;
  final Color badgeColor;
  final VoidCallback onTap;

  const _NavTile({
    required this.section,
    required this.selected,
    required this.badgeCount,
    required this.accent,
    required this.badgeColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return InkWell(
      key: ValueKey('twin_nav_${section.name}'),
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        decoration: BoxDecoration(
          color: selected
              ? accent.withValues(alpha: isDark ? 0.24 : 0.13)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Icon(
              section.icon,
              size: 17,
              color: selected ? (isDark ? Colors.white : accent) : onSurface.withValues(alpha: 0.62),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                section.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.6,
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                  color: selected
                      ? (isDark ? Colors.white : accent)
                      : onSurface.withValues(alpha: 0.82),
                ),
              ),
            ),
            if (badgeCount > 0)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: isDark ? 0.28 : 0.14),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '$badgeCount',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    color: badgeColor,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Горизонтальная iOS-лента разделов для Mobile / Tablet (`< 960px`).
class TwinCompactNavBar extends StatelessWidget {
  final TwinSection active;
  final int activeAlertsCount;
  final int activeIncidentsCount;
  final ValueChanged<TwinSection> onSelect;
  final VoidCallback onOpenComparison;

  const TwinCompactNavBar({
    super.key,
    required this.active,
    required this.activeAlertsCount,
    required this.activeIncidentsCount,
    required this.onSelect,
    required this.onOpenComparison,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppTheme.accent(context);
    final red = AppTheme.red(context);

    return SizedBox(
      key: const ValueKey('twin_compact_navbar'),
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
        children: [
          for (final sec in TwinSection.values) ...[
            GestureDetector(
              key: ValueKey('twin_nav_${sec.name}'),
              onTap: () {
                HapticFeedback.selectionClick();
                onSelect(sec);
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                decoration: BoxDecoration(
                  color: sec == active
                      ? accent.withValues(alpha: isDark ? 0.26 : 0.14)
                      : onSurface.withValues(alpha: isDark ? 0.08 : 0.05),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: sec == active ? accent.withValues(alpha: 0.45) : Colors.transparent,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      sec.icon,
                      size: 14,
                      color: sec == active
                          ? (isDark ? Colors.white : accent)
                          : onSurface.withValues(alpha: 0.65),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      sec.label,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: sec == active ? FontWeight.w700 : FontWeight.w600,
                        color: sec == active
                            ? (isDark ? Colors.white : accent)
                            : onSurface.withValues(alpha: 0.8),
                      ),
                    ),
                    if (sec == TwinSection.journal && activeAlertsCount > 0) ...[
                      const SizedBox(width: 5),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: red.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(7),
                        ),
                        child: Text(
                          '$activeAlertsCount',
                          style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: red),
                        ),
                      ),
                    ] else if (sec == TwinSection.appeals && activeIncidentsCount > 0) ...[
                      const SizedBox(width: 5),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: red.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(7),
                        ),
                        child: Text(
                          '$activeIncidentsCount',
                          style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: red),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(width: 6),
          ],
          GestureDetector(
            key: const ValueKey('twin_open_comparison_btn'),
            onTap: onOpenComparison,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: onSurface.withValues(alpha: isDark ? 0.08 : 0.05),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.compare_arrows_rounded, size: 14, color: accent),
                  const SizedBox(width: 4),
                  Text(
                    'Все котельные',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: isDark ? Colors.white : accent,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Правая живая панель KPI в одном окне рядом с 3D-разрезом (Слайд 6 PDF v2).
class TwinDesktopSummaryPanel extends StatelessWidget {
  final BoilerDigitalTwinModel twin;
  final BoilerTelemetryLatestModel latest;
  final bool autoTick;
  final VoidCallback onOpenParamsTab;

  const TwinDesktopSummaryPanel({
    super.key,
    required this.twin,
    required this.latest,
    required this.autoTick,
    required this.onOpenParamsTab,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final green = AppTheme.green(context);
    final red = AppTheme.red(context);
    final blue = AppTheme.accent(context);
    final orange = AppTheme.orange(context);
    const teal = Color(0xFF0D9488);
    final pUnit = twin.config.pressureUnit;

    final effColor = latest.efficiencyPct == null
        ? onSurface
        : (latest.efficiencyPct! < twin.config.targetEfficiencyPct - 10
            ? red
            : (latest.efficiencyPct! < twin.config.targetEfficiencyPct ? orange : green));

    return IosGlassCard(
      key: const ValueKey('twin_desktop_summary_panel'),
      padding: const EdgeInsets.all(14),
      borderRadius: 20,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Верхняя пара: Мощность + Расчётный КПД
          Row(
            children: [
              Expanded(
                child: _SideKpiTile(
                  key: const ValueKey('twin_kpi_power'),
                  icon: Icons.local_fire_department_rounded,
                  iconColor: green,
                  label: 'Мощность',
                  value: latest.thermalPowerGcalH != null
                      ? '${TelemetryFormat.numRu(latest.thermalPowerGcalH, decimals: 1)} Гкал/ч'
                      : '—',
                  onTap: onOpenParamsTab,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _SideKpiTile(
                  key: const ValueKey('twin_kpi_efficiency'),
                  icon: Icons.speed_rounded,
                  iconColor: effColor,
                  label: 'Расчётный КПД',
                  value: latest.efficiencyPct != null
                      ? '${TelemetryFormat.numRu(latest.efficiencyPct, decimals: 1)}%'
                      : '—',
                  valueColor: effColor,
                  onTap: onOpenParamsTab,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),

          // ΔT и наружная температура
          InkWell(
            key: const ValueKey('twin_kpi_outdoor'),
            borderRadius: BorderRadius.circular(12),
            onTap: onOpenParamsTab,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: onSurface.withValues(alpha: isDark ? 0.06 : 0.04),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Icon(Icons.thermostat_rounded, size: 17, color: blue),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      'Наружная · ΔT (${twin.config.tempCurveLabel})',
                      style: TextStyle(fontSize: 11.2, color: onSurface.withValues(alpha: 0.65)),
                    ),
                  ),
                  Text(
                    '${TelemetryFormat.signedTemp(latest.outdoorTempC)}  ·  ΔT ${TelemetryFormat.numRu(latest.deltaTC)}°',
                    style: const TextStyle(
                      fontSize: 12.2,
                      fontWeight: FontWeight.w800,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),

          // Подача / Обратка / Подпитка / Газ
          _SideContourRow(
            key: const ValueKey('twin_strip_supply'),
            icon: Icons.arrow_upward_rounded,
            color: red,
            title: 'Подача',
            col1Val: latest.supplyTempC != null ? '${TelemetryFormat.numRu(latest.supplyTempC)}°C' : '—',
            col2Val: TelemetryFormat.formatPressure(latest.supplyPressureKgf, unit: pUnit),
            col3Val: latest.supplyFlowTH != null ? '${TelemetryFormat.numRu(latest.supplyFlowTH)} т/ч' : '—',
            onTap: onOpenParamsTab,
          ),
          const SizedBox(height: 6),
          _SideContourRow(
            key: const ValueKey('twin_strip_return'),
            icon: Icons.arrow_downward_rounded,
            color: blue,
            title: 'Обратка',
            col1Val: latest.returnTempC != null ? '${TelemetryFormat.numRu(latest.returnTempC)}°C' : '—',
            col2Val: TelemetryFormat.formatPressure(latest.returnPressureKgf, unit: pUnit),
            col3Val: latest.returnFlowTH != null ? '${TelemetryFormat.numRu(latest.returnFlowTH)} т/ч' : '—',
            onTap: onOpenParamsTab,
          ),
          const SizedBox(height: 6),
          _SideContourRow(
            key: const ValueKey('twin_strip_aux'),
            icon: Icons.water_drop_rounded,
            color: (latest.makeupFlowTH != null && latest.makeupFlowTH! > twin.config.maxMakeupFlowTH)
                ? red
                : teal,
            title: 'Подпитка',
            col1Val: latest.makeupTempC != null ? '${TelemetryFormat.numRu(latest.makeupTempC)}°C' : '—',
            col2Val: TelemetryFormat.formatPressure(
              latest.makeupPressureKgf ??
                  (latest.makeupPump?.headM != null ? latest.makeupPump!.headM! / 10.0 : null),
              unit: pUnit,
            ),
            col3Val: latest.makeupFlowTH != null ? '${TelemetryFormat.numRu(latest.makeupFlowTH)} т/ч' : '—',
            onTap: onOpenParamsTab,
          ),
          const SizedBox(height: 6),
          _SideContourRow(
            key: const ValueKey('twin_strip_gas'),
            icon: Icons.local_fire_department_outlined,
            color: orange,
            title: 'Газ',
            col1Val: TelemetryFormat.formatPressure(latest.gasPressureKgf, unit: pUnit),
            col2Val: latest.gasFlowM3H != null ? '${TelemetryFormat.numRu(latest.gasFlowM3H)} м³/ч' : '—',
            col3Val: latest.gasTempC != null
                ? '${TelemetryFormat.numRu(latest.gasTempC)}°C'
                : (latest.gasValveOpen == false ? 'Закрыт' : 'Норма'),
            onTap: onOpenParamsTab,
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: (latest.source == 'simulator' ? orange : green)
                      .withValues(alpha: isDark ? 0.2 : 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  autoTick
                      ? 'Обновление каждые 5 с'
                      : (latest.isOnline ? 'LIVE · онлайн' : latest.sourceLabel),
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: latest.source == 'simulator' ? orange : green,
                  ),
                ),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: onOpenParamsTab,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: const Icon(Icons.show_chart_rounded, size: 15),
                label: const Text('Все тренды', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SideKpiTile extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String label;
  final String value;
  final Color? valueColor;
  final VoidCallback onTap;

  const _SideKpiTile({
    super.key,
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.value,
    this.valueColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: onSurface.withValues(alpha: isDark ? 0.06 : 0.04),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 15, color: iconColor),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 10.8, color: onSurface.withValues(alpha: 0.65)),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 5),
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 16.5,
                fontWeight: FontWeight.w900,
                color: valueColor ?? onSurface,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SideContourRow extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String col1Val;
  final String col2Val;
  final String col3Val;
  final VoidCallback onTap;

  const _SideContourRow({
    super.key,
    required this.icon,
    required this.color,
    required this.title,
    required this.col1Val,
    required this.col2Val,
    required this.col3Val,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: isDark ? 0.11 : 0.06),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.18)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 14, color: color),
                const SizedBox(width: 5),
                Text(
                  title,
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: color),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Expanded(
                  child: Text(
                    col1Val,
                    style: const TextStyle(
                      fontSize: 12.2,
                      fontWeight: FontWeight.w800,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    col2Val,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 11.8,
                      fontWeight: FontWeight.w700,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    col3Val,
                    textAlign: TextAlign.right,
                    style: const TextStyle(
                      fontSize: 11.8,
                      fontWeight: FontWeight.w700,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Вкладка «Оборудование»: живой реестр всех котлов и общекотельных агрегатов.
class TwinEquipmentQuickTab extends StatelessWidget {
  final BoilerDigitalTwinModel twin;
  final BoilerTelemetryLatestModel latest;
  final ValueChanged<UnitTelemetryModel> onOpenUnit;

  const TwinEquipmentQuickTab({
    super.key,
    required this.twin,
    required this.latest,
    required this.onOpenUnit,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final brightness = Theme.of(context).brightness;
    final boilers = latest.boilers;
    final aux = latest.units.where((u) => u.kind != 'boiler').toList();

    Widget buildUnitTile(UnitTelemetryModel u) {
      final sev = TelemetryAlertResolver.resolveUnitSeverity(u, twin.activeEvents);
      final color = sev == 'critical'
          ? AppTheme.red(context)
          : (sev == 'warning'
              ? AppTheme.orange(context)
              : TelemetryFormat.statusColor(u.state, brightness));

      final metricText = u.kind == 'boiler'
          ? 'Нагр. ${TelemetryFormat.numRu(u.loadPct, decimals: 0)}% · ${TelemetryFormat.numRu(u.powerGcalH)} Гкал/ч · КПД ${TelemetryFormat.numRu(u.efficiencyPct)}%'
          : (u.kind == 'network_pump' || u.kind == 'makeup_pump'
              ? 'ПЧ ${TelemetryFormat.numRu(u.vfdHz)} Гц · ${TelemetryFormat.numRu(u.flowM3H)} м³/ч · ${TelemetryFormat.numRu(u.powerKw)} кВт'
              : (u.kind == 'gas_unit'
                  ? 'P ${TelemetryFormat.formatPressure(u.gasPressureKgf, unit: twin.config.pressureUnit)} · ${TelemetryFormat.numRu(u.gasFlowM3H)} м³/ч'
                  : 'U ${TelemetryFormat.numRu(u.voltageV, decimals: 0)} В · ${TelemetryFormat.numRu(u.powerKw)} кВт'));

      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: IosGlassCard(
          padding: EdgeInsets.zero,
          borderRadius: 16,
          child: InkWell(
            key: ValueKey('twin_eq_tile_${u.nodeKey}'),
            borderRadius: BorderRadius.circular(16),
            onTap: () => onOpenUnit(u),
            child: Padding(
              padding: const EdgeInsets.all(13),
              child: Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.16),
                      shape: BoxShape.circle,
                      border: Border.all(color: color.withValues(alpha: 0.55), width: 1.5),
                    ),
                    child: Text(
                      u.badge,
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900, color: color),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                u.label,
                                style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: color.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                u.stateLabel,
                                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: color),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          metricText,
                          style: TextStyle(
                            fontSize: 11.8,
                            color: onSurface.withValues(alpha: 0.72),
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        if (u.inventoryNumber != null || u.operatingHours != null)
                          Text(
                            '${u.inventoryNumber ?? '—'} · наработка ${TelemetryFormat.hoursRu(u.operatingHours)}',
                            style: TextStyle(fontSize: 11, color: onSurface.withValues(alpha: 0.5)),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(Icons.chevron_right_rounded, color: onSurface.withValues(alpha: 0.4)),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Column(
      key: const ValueKey('twin_tab_equipment_body'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const IosSectionHeader('Котлоагрегаты'),
        for (final b in boilers) buildUnitTile(b),
        const SizedBox(height: 8),
        const IosSectionHeader('Насосы, ГРУ и электроснабжение'),
        for (final a in aux) buildUnitTile(a),
      ],
    );
  }
}

/// Вкладка «Эффективность» (живые удельные показатели Фазы 1; периодные интегралы и ₽ в Фазе 3).
class TwinEfficiencyPreviewTab extends StatelessWidget {
  final BoilerDigitalTwinModel twin;
  final BoilerTelemetryLatestModel latest;
  final VoidCallback onOpenTrends;

  const TwinEfficiencyPreviewTab({
    super.key,
    required this.twin,
    required this.latest,
    required this.onOpenTrends,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final accent = AppTheme.accent(context);

    final hb = BoilerThermalMath.computeDirectBalance(
      thermalPowerGcalH: latest.thermalPowerGcalH,
      gasFlowM3H: latest.gasFlowM3H,
      supplyFlowTH: latest.supplyFlowTH,
      supplyTempC: latest.supplyTempC,
      returnTempC: latest.returnTempC,
      reportedEfficiencyPct: latest.efficiencyPct,
      boilers: latest.boilers,
    );

    final q = hb.effectiveOutputGcalH;
    final specGas = (q != null && q > 0.05 && latest.gasFlowM3H != null)
        ? latest.gasFlowM3H! / q
        : null;
    final specUt = specGas != null ? specGas * (8000.0 / 7000.0) : null;
    final specEl = (q != null && q > 0.05 && latest.electricPowerKw != null)
        ? latest.electricPowerKw! / q
        : null;
    final specWater = (q != null && q > 0.05 && latest.makeupFlowTH != null)
        ? latest.makeupFlowTH! / q
        : null;

    return Column(
      key: const ValueKey('twin_tab_efficiency_body'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const IosSectionHeader('Удельные расходы ресурсов на 1 Гкал (текущий режим)'),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            _EffCard(
              title: 'КПД по прямому балансу',
              value: hb.directBalanceEfficiencyPct != null
                  ? '${TelemetryFormat.numRu(hb.directBalanceEfficiencyPct)}%'
                  : '—',
              subtitle: hb.gasHeatInputGcalH != null
                  ? 'Приход ${TelemetryFormat.numRu(hb.gasHeatInputGcalH, decimals: 2)} / выр. ${TelemetryFormat.numRu(hb.effectiveOutputGcalH, decimals: 2)} Гкал/ч'
                  : 'Ожидаются данные расходомера газа',
              color: green,
            ),
            _EffCard(
              title: 'Удельный расход газа',
              value: specGas != null ? '${TelemetryFormat.numRu(specGas, decimals: 1)} м³/Гкал' : '—',
              subtitle: specUt != null
                  ? '${TelemetryFormat.numRu(specUt, decimals: 1)} кг у.т./Гкал (норма ~139 м³)'
                  : 'Требуется расход газа и мощность',
              color: orange,
            ),
            _EffCard(
              title: 'Удельная электроэнергия',
              value: specEl != null ? '${TelemetryFormat.numRu(specEl, decimals: 1)} кВт·ч/Гкал' : '—',
              subtitle: 'Насосы и собственные нужды ГРЩ',
              color: accent,
            ),
            _EffCard(
              title: 'Удельная подпитка водой',
              value: specWater != null ? '${TelemetryFormat.numRu(specWater, decimals: 2)} м³/Гкал' : '—',
              subtitle: 'Восполнение утечек сети / ХВО',
              color: const Color(0xFF0D9488),
            ),
          ],
        ),
        const SizedBox(height: 12),
        IosGlassCard(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Подробный прямой баланс, графики температур и расхода доступны в разделе «Параметры и тренды». Интегральные отчёты за 7/30 дней и перерасход в рублях подключаются в Фазе 3.',
                  style: TextStyle(fontSize: 12, color: onSurface.withValues(alpha: 0.7)),
                ),
              ),
              const SizedBox(width: 10),
              FilledButton(onPressed: onOpenTrends, child: const Text('Параметры')),
            ],
          ),
        ),
      ],
    );
  }
}

class _EffCard extends StatelessWidget {
  final String title;
  final String value;
  final String subtitle;
  final Color color;

  const _EffCard({
    required this.title,
    required this.value,
    required this.subtitle,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return SizedBox(
      width: 245,
      child: IosGlassCard(
        padding: const EdgeInsets.all(13),
        borderRadius: 16,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.65))),
            const SizedBox(height: 4),
            Text(
              value,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w900,
                color: color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 3),
            Text(subtitle, style: TextStyle(fontSize: 11, color: onSurface.withValues(alpha: 0.55))),
          ],
        ),
      ),
    );
  }
}

/// Вкладка «Обслуживание» (живой контроль моточасов и ТО; календарь ППР и поверки в Фазе 4).
class TwinMaintenancePreviewTab extends StatelessWidget {
  final BoilerTelemetryLatestModel latest;
  final ValueChanged<UnitTelemetryModel> onOpenUnit;

  const TwinMaintenancePreviewTab({
    super.key,
    required this.latest,
    required this.onOpenUnit,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final orange = AppTheme.orange(context);
    final green = AppTheme.green(context);

    return Column(
      key: const ValueKey('twin_tab_maintenance_body'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const IosSectionHeader('Наработка и регламентное ТО агрегатов'),
        for (final u in latest.units)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: IosGlassCard(
              padding: EdgeInsets.zero,
              borderRadius: 15,
              child: InkWell(
                borderRadius: BorderRadius.circular(15),
                onTap: () => onOpenUnit(u),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              u.label,
                              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
                            ),
                            Text(
                              'Наработка: ${TelemetryFormat.hoursRu(u.operatingHours)}',
                              style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.65)),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                        decoration: BoxDecoration(
                          color: ((u.nextMaintenanceHoursLeft ?? 9999) <= 200 ? orange : green)
                              .withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          u.nextMaintenanceHoursLeft != null
                              ? 'ТО через ${TelemetryFormat.hoursRu(u.nextMaintenanceHoursLeft)}'
                              : 'График не задан',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: (u.nextMaintenanceHoursLeft ?? 9999) <= 200 ? orange : green,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Вкладка «Заявки» (сводка текущих инцидентов котельной; 5-шаговая телеметрическая верификация в Фазе 5).
class TwinAppealsPreviewTab extends StatelessWidget {
  final BoilerDigitalTwinModel twin;
  final void Function(int incidentId)? onOpenIncidentById;

  const TwinAppealsPreviewTab({
    super.key,
    required this.twin,
    this.onOpenIncidentById,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final linkedEvents = twin.recentEvents.where((e) => e.linkedIncidentId != null).toList();

    return Column(
      key: const ValueKey('twin_tab_appeals_body'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const IosSectionHeader('Обращения и связанные инциденты котельной'),
        IosGlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Активных инцидентов по котельной: ${twin.activeIncidentsCount}',
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 6),
              Text(
                'Автоматическая ретроспективная сверка обращений жителей с телеметрией и 5-шаговый пост-контроль восстановления подключаются в Фазе 5.',
                style: TextStyle(fontSize: 12, color: onSurface.withValues(alpha: 0.68)),
              ),
              if (linkedEvents.isNotEmpty) ...[
                const SizedBox(height: 10),
                for (final ev in linkedEvents)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.assignment_late_outlined, color: AppTheme.red(context)),
                    title: Text(ev.title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                    subtitle: Text(ev.description ?? 'Инцидент #${ev.linkedIncidentId}'),
                    trailing: TextButton(
                      onPressed: () => onOpenIncidentById?.call(ev.linkedIncidentId!),
                      child: Text('Инцидент #${ev.linkedIncidentId}'),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
