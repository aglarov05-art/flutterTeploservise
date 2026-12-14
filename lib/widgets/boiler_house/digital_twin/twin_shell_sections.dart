/// Навигация 7 разделов Цифрового двойника котельной и однооконная панель KPI
/// в стиле **iOS 27.2.1 Liquid Glass** (Mobile / Tablet / Web / macOS / Windows):
/// - [TwinSection]: `Обзор | Оборудование | Параметры и тренды | Журнал | Эффективность | Обслуживание | Заявки`;
/// - [TwinNavigationRail]: стеклянная боковая панель для Desktop / Web (`>= 960px`);
/// - [TwinCompactNavBar]: капсульная iOS-лента разделов для Mobile / Tablet (`< 960px`);
/// - [TwinDesktopSummaryPanel]: боковая живая панель KPI рядом с 3D-разрезом (Слайд 6 PDF v2).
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
  overview('Обзор', Icons.view_in_ar_rounded, AppTheme.primaryBlueLight),
  equipment('Оборудование', Icons.precision_manufacturing_rounded, AppTheme.systemIndigo),
  params('Параметры и тренды', Icons.analytics_rounded, Color(0xFF0D9488)),
  journal('Журнал', Icons.event_note_rounded, AppTheme.errorRedLight),
  efficiency('Эффективность', Icons.bolt_rounded, AppTheme.successGreenLight),
  maintenance('Обслуживание', Icons.build_circle_outlined, AppTheme.warningOrangeLight),
  appeals('Заявки', Icons.assignment_turned_in_outlined, AppTheme.systemPurple);

  final String label;
  final IconData icon;
  final Color tintColor;
  const TwinSection(this.label, this.icon, this.tintColor);
}

/// Левая стеклянная навигационная панель Цифрового двойника (Desktop/Web >= 960px).
class TwinNavigationRail extends StatelessWidget {
  final TwinSection active;
  final int activeAlertsCount;
  final int activeIncidentsCount;
  final ValueChanged<TwinSection> onSelect;
  final VoidCallback onOpenComparison;
  final VoidCallback? onOpenPilotKpi;
  final double width;

  const TwinNavigationRail({
    super.key,
    required this.active,
    required this.activeAlertsCount,
    required this.activeIncidentsCount,
    required this.onSelect,
    required this.onOpenComparison,
    this.onOpenPilotKpi,
    this.width = 236,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;
    final isDark = theme.brightness == Brightness.dark;
    final accent = AppTheme.accent(context);
    final red = AppTheme.red(context);

    return SizedBox(
      key: const ValueKey('twin_desktop_sidebar'),
      width: width,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 0, 14),
        child: IosGlassCard(
          borderRadius: AppTheme.cardCornerRadius,
          padding: const EdgeInsets.fromLTRB(10, 14, 10, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
                child: Text(
                  'ВСЕ КОТЕЛЬНЫЕ',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.65,
                    color: onSurface.withValues(alpha: 0.48),
                  ),
                ),
              ),
              _SidebarActionTile(
                key: const ValueKey('twin_open_comparison_btn'),
                icon: Icons.compare_arrows_rounded,
                iconColor: accent,
                label: 'Сравнение котельных',
                onTap: () {
                  HapticFeedback.selectionClick();
                  onOpenComparison();
                },
              ),
              if (onOpenPilotKpi != null) ...[
                const SizedBox(height: 4),
                _SidebarActionTile(
                  key: const ValueKey('twin_sidebar_pilot_kpi_btn'),
                  icon: Icons.insights_rounded,
                  iconColor: AppTheme.systemIndigo,
                  label: 'Эффекты и KPI',
                  onTap: () {
                    HapticFeedback.selectionClick();
                    onOpenPilotKpi!();
                  },
                ),
              ],
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
                child: Divider(
                  height: 0.75,
                  thickness: 0.75,
                  color: onSurface.withValues(alpha: isDark ? 0.09 : 0.07),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
                child: Text(
                  'РАЗДЕЛЫ ДВОЙНИКА',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.65,
                    color: onSurface.withValues(alpha: 0.48),
                  ),
                ),
              ),
              Expanded(
                child: ListView(
                  children: [
                    for (int idx = 0; idx < TwinSection.values.length; idx++) ...[
                      _NavTile(
                        section: TwinSection.values[idx],
                        shortcutIndex: idx + 1,
                        selected: TwinSection.values[idx] == active,
                        badgeCount: TwinSection.values[idx] == TwinSection.journal
                            ? activeAlertsCount
                            : (TwinSection.values[idx] == TwinSection.appeals
                                ? activeIncidentsCount
                                : 0),
                        accent: accent,
                        badgeColor: red,
                        onTap: () {
                          HapticFeedback.selectionClick();
                          onSelect(TwinSection.values[idx]);
                        },
                      ),
                      const SizedBox(height: 3),
                    ],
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

class _SidebarActionTile extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String label;
  final VoidCallback onTap;

  const _SidebarActionTile({
    super.key,
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(13),
        hoverColor: onSurface.withValues(alpha: isDark ? 0.06 : 0.04),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          decoration: BoxDecoration(
            color: onSurface.withValues(alpha: isDark ? 0.05 : 0.035),
            borderRadius: BorderRadius.circular(13),
            border: Border.all(
              color: onSurface.withValues(alpha: isDark ? 0.08 : 0.05),
              width: 0.7,
            ),
          ),
          child: Row(
            children: [
              IosSquircleIcon(
                icon: icon,
                color: iconColor,
                size: 26,
                iconSize: 15,
                soft: true,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.6,
                    fontWeight: FontWeight.w600,
                    color: onSurface,
                    letterSpacing: -0.1,
                  ),
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                size: 16,
                color: onSurface.withValues(alpha: 0.38),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NavTile extends StatelessWidget {
  final TwinSection section;
  final int shortcutIndex;
  final bool selected;
  final int badgeCount;
  final Color accent;
  final Color badgeColor;
  final VoidCallback onTap;

  const _NavTile({
    required this.section,
    required this.shortcutIndex,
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

    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: ValueKey('twin_nav_${section.name}'),
        borderRadius: BorderRadius.circular(13),
        hoverColor: onSurface.withValues(alpha: isDark ? 0.06 : 0.04),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7.5),
          decoration: BoxDecoration(
            color: selected
                ? accent.withValues(alpha: isDark ? 0.24 : 0.13)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(
              color: selected
                  ? accent.withValues(alpha: isDark ? 0.42 : 0.24)
                  : Colors.transparent,
              width: 0.8,
            ),
          ),
          child: Row(
            children: [
              IosSquircleIcon(
                icon: section.icon,
                color: selected ? section.tintColor : section.tintColor,
                size: 26,
                iconSize: 14.5,
                soft: !selected,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  section.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.8,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    letterSpacing: -0.15,
                    color: selected
                        ? (isDark ? Colors.white : accent)
                        : onSurface.withValues(alpha: 0.84),
                  ),
                ),
              ),
              if (badgeCount > 0)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2),
                  decoration: BoxDecoration(
                    color: badgeColor,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    badgeCount > 99 ? '99+' : '$badgeCount',
                    style: const TextStyle(
                      fontSize: 10.2,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                )
              else if (AppTheme.isDesktopPlatform)
                Text(
                  '$shortcutIndex',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: onSurface.withValues(alpha: selected ? 0.45 : 0.24),
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Горизонтальная капсульная iOS 27.2.1 лента разделов для Mobile / Tablet (`< 960px`).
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
    final surface = Theme.of(context).colorScheme.surface;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppTheme.accent(context);
    final red = AppTheme.red(context);

    return SizedBox(
      key: const ValueKey('twin_compact_navbar'),
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        children: [
          for (final sec in TwinSection.values) ...[
            Builder(
              builder: (_) {
                final isSelected = sec == active;
                final badge = sec == TwinSection.journal
                    ? activeAlertsCount
                    : (sec == TwinSection.appeals ? activeIncidentsCount : 0);
                return GestureDetector(
                  key: ValueKey('twin_nav_${sec.name}'),
                  onTap: () {
                    HapticFeedback.selectionClick();
                    onSelect(sec);
                  },
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    curve: Curves.easeOutCubic,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: isSelected
                          ? accent
                          : surface.withValues(alpha: isDark ? 0.85 : 0.92),
                      borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
                      border: Border.all(
                        color: isSelected
                            ? accent.withValues(alpha: 0.7)
                            : AppTheme.glassBorder(context),
                        width: 0.8,
                      ),
                      boxShadow: isSelected
                          ? [
                              BoxShadow(
                                color: accent.withValues(alpha: isDark ? 0.35 : 0.24),
                                blurRadius: 8,
                                offset: const Offset(0, 2),
                              ),
                            ]
                          : AppTheme.cardShadow(context),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          sec.icon,
                          size: 14.5,
                          color: isSelected ? Colors.white : sec.tintColor,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          sec.label,
                          style: TextStyle(
                            fontSize: 12.2,
                            fontWeight: isSelected ? FontWeight.w700 : FontWeight.w600,
                            letterSpacing: -0.1,
                            color: isSelected
                                ? Colors.white
                                : onSurface.withValues(alpha: 0.85),
                          ),
                        ),
                        if (badge > 0) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1),
                            decoration: BoxDecoration(
                              color: isSelected ? Colors.white.withValues(alpha: 0.26) : red,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              badge > 99 ? '99+' : '$badge',
                              style: const TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                color: Colors.white,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              },
            ),
            const SizedBox(width: 7),
          ],
          GestureDetector(
            key: const ValueKey('twin_open_comparison_btn'),
            onTap: () {
              HapticFeedback.selectionClick();
              onOpenComparison();
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: surface.withValues(alpha: isDark ? 0.85 : 0.92),
                borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
                border: Border.all(color: AppTheme.glassBorder(context), width: 0.8),
                boxShadow: AppTheme.cardShadow(context),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.compare_arrows_rounded, size: 14.5, color: accent),
                  const SizedBox(width: 5),
                  Text(
                    'Все котельные',
                    style: TextStyle(
                      fontSize: 12.2,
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

/// Правая живая панель KPI в одном окне рядом с 3D-разрезом (Слайд 6 PDF v2, iOS 27.2.1 Liquid Glass).
class TwinDesktopSummaryPanel extends StatelessWidget {
  final BoilerDigitalTwinModel twin;
  final BoilerTelemetryLatestModel latest;
  final bool autoTick;
  final VoidCallback onOpenParamsTab;
  final void Function(String? nodeKey, String title)? onOpenNodeTrend;

  const TwinDesktopSummaryPanel({
    super.key,
    required this.twin,
    required this.latest,
    required this.autoTick,
    required this.onOpenParamsTab,
    this.onOpenNodeTrend,
  });

  String _hhmmss(DateTime dt) {
    final l = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(l.hour)}:${two(l.minute)}:${two(l.second)}';
  }

  void _openContour(String nodeKey, String title) {
    if (onOpenNodeTrend != null) {
      onOpenNodeTrend!(nodeKey, title);
    } else {
      onOpenParamsTab();
    }
  }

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
    final pLabel = TelemetryFormat.pressureUnitLabel(pUnit);

    final eff = latest.efficiencyPct;
    final effColor = eff == null
        ? onSurface
        : (eff < twin.config.targetEfficiencyPct - 10
            ? red
            : (eff < twin.config.targetEfficiencyPct ? orange : green));

    final tempCurve = BoilerThermalMath.computeCurveDeviation(
      supplyTempC: latest.supplyTempC,
      outdoorTempC: latest.outdoorTempC,
      supplyTempTargetC: latest.supplyTempTargetC,
      returnTempTargetC: latest.returnTempTargetC,
      curveCode: twin.config.tempCurveCode,
      warnLimitC: twin.config.tempDeviationWarnC,
    );

    final double? installedPct = latest.installedPowerPct;
    final double? powerProgress =
        installedPct != null ? (installedPct.clamp(0.0, 100.0) / 100.0) : null;

    final bool isMakeupLeak =
        latest.makeupFlowTH != null && latest.makeupFlowTH! > twin.config.maxMakeupFlowTH;
    final bool isSupplyDev = tempCurve.isExceedingLimit;
    final bool isGasAlarm =
        latest.gasCh4Alarm || latest.gasCoAlarm || latest.gasValveOpen == false;

    final double? makeupPressure = latest.makeupPressureKgf ??
        (latest.makeupPump?.headM != null ? latest.makeupPump!.headM! / 10.0 : null);

    return IosGlassCard(
      key: const ValueKey('twin_desktop_summary_panel'),
      padding: const EdgeInsets.all(14),
      borderRadius: AppTheme.cardCornerRadius,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Верхняя пара Hero KPI: Мощность + Расчётный КПД (как на Сл. 6 PDF)
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: _HeroKpiTile(
                    key: const ValueKey('twin_kpi_power'),
                    icon: Icons.local_fire_department_rounded,
                    iconColor: latest.overallStatus == 'critical' ? red : teal,
                    label: 'Мощность',
                    value: TelemetryFormat.numRu(latest.thermalPowerGcalH, decimals: 1),
                    unit: 'Гкал/ч',
                    caption: installedPct != null
                        ? '${TelemetryFormat.numRu(installedPct, decimals: 0)}% установленной'
                        : 'Тепловая нагрузка',
                    progress: powerProgress,
                    progressColor: latest.overallStatus == 'critical' ? red : teal,
                    onTap: () => _openContour('boiler_1', 'Мощность котельной'),
                  ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: _HeroKpiTile(
                    key: const ValueKey('twin_kpi_efficiency'),
                    icon: Icons.speed_rounded,
                    iconColor: effColor,
                    label: 'Расчётный КПД',
                    value: eff != null ? '${TelemetryFormat.numRu(eff, decimals: 1)}%' : '—',
                    unit: '',
                    valueColor: effColor,
                    caption: 'Норма ≥ ${twin.config.targetEfficiencyPct.toStringAsFixed(0)}%',
                    progress: eff != null ? (eff / 100.0).clamp(0.0, 1.0) : null,
                    progressColor: effColor,
                    onTap: () => _openContour('pipe_supply', 'КПД котельной'),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 9),

          // Полоса ΔT + Наружная температура + отклонение от температурного графика
          Material(
            color: Colors.transparent,
            child: InkWell(
              key: const ValueKey('twin_kpi_outdoor'),
              borderRadius: BorderRadius.circular(14),
              onTap: () => _openContour('pipe_supply', 'Температурный график'),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
                decoration: BoxDecoration(
                  color: (isSupplyDev ? red : blue).withValues(alpha: isDark ? 0.14 : 0.07),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: (isSupplyDev ? red : blue).withValues(alpha: isDark ? 0.28 : 0.18),
                    width: 0.75,
                  ),
                ),
                child: Row(
                  children: [
                    IosSquircleIcon(
                      icon: Icons.thermostat_rounded,
                      color: isSupplyDev ? red : blue,
                      size: 30,
                      iconSize: 16,
                      soft: true,
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 8,
                            runSpacing: 2,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                'ΔT ${latest.deltaTC != null ? '${TelemetryFormat.numRu(latest.deltaTC)}°C' : '—'}',
                                style: TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w800,
                                  color: onSurface,
                                  letterSpacing: -0.25,
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              ),
                              Text(
                                'Tнар ${TelemetryFormat.signedTemp(latest.outdoorTempC)}',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: blue,
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 1),
                          Text(
                            tempCurve.targetSupplyC != null
                                ? 'График ${twin.config.tempCurveLabel}: норма ${TelemetryFormat.numRu(tempCurve.targetSupplyC)}°C'
                                : 'Температурный график ${twin.config.tempCurveLabel}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: onSurface.withValues(alpha: 0.62),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (tempCurve.deviationC != null)
                      IosStatusPill(
                        label: TelemetryFormat.signedTemp(tempCurve.deviationC),
                        color: isSupplyDev ? red : green,
                      ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),

          // 4 контура (Подача / Обратка / Подпитка / Газ) в стиле iOS Inset Grouped
          Container(
            decoration: BoxDecoration(
              color: onSurface.withValues(alpha: isDark ? 0.045 : 0.028),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: AppTheme.glassBorder(context),
                width: 0.75,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                _SideContourRow(
                  key: const ValueKey('twin_strip_supply'),
                  icon: Icons.arrow_upward_rounded,
                  color: isSupplyDev ? red : const Color(0xFFEF4444),
                  title: 'Подача',
                  m1Val: TelemetryFormat.numRu(latest.supplyTempC),
                  m1Unit: '°C',
                  m1Highlight: isSupplyDev ? red : null,
                  m2Val: TelemetryFormat.formatPressure(
                    latest.supplyPressureKgf,
                    unit: pUnit,
                    includeUnit: false,
                  ),
                  m2Unit: pLabel,
                  m3Val: TelemetryFormat.numRu(latest.supplyFlowTH),
                  m3Unit: 'т/ч',
                  onTap: () => _openContour('pipe_supply', 'Подающий трубопровод'),
                ),
                Divider(height: 0.75, indent: 48, color: onSurface.withValues(alpha: 0.08)),
                _SideContourRow(
                  key: const ValueKey('twin_strip_return'),
                  icon: Icons.arrow_downward_rounded,
                  color: blue,
                  title: 'Обратка',
                  m1Val: TelemetryFormat.numRu(latest.returnTempC),
                  m1Unit: '°C',
                  m2Val: TelemetryFormat.formatPressure(
                    latest.returnPressureKgf,
                    unit: pUnit,
                    includeUnit: false,
                  ),
                  m2Unit: pLabel,
                  m2Highlight: (latest.returnPressureKgf != null &&
                          latest.returnPressureKgf! < twin.config.minReturnPressureKgf)
                      ? red
                      : null,
                  m3Val: TelemetryFormat.numRu(latest.returnFlowTH),
                  m3Unit: 'т/ч',
                  onTap: () => _openContour('pipe_return', 'Обратный трубопровод'),
                ),
                Divider(height: 0.75, indent: 48, color: onSurface.withValues(alpha: 0.08)),
                _SideContourRow(
                  key: const ValueKey('twin_strip_aux'),
                  icon: Icons.water_drop_rounded,
                  color: isMakeupLeak ? red : teal,
                  title: 'Подпитка',
                  m1Val: TelemetryFormat.numRu(latest.makeupTempC),
                  m1Unit: '°C',
                  m2Val: TelemetryFormat.formatPressure(
                    makeupPressure,
                    unit: pUnit,
                    includeUnit: false,
                  ),
                  m2Unit: pLabel,
                  m3Val: TelemetryFormat.numRu(latest.makeupFlowTH),
                  m3Unit: 'т/ч',
                  m3Highlight: isMakeupLeak ? red : null,
                  onTap: () => _openContour('pipe_makeup', 'Подпитка и водоподготовка'),
                ),
                Divider(height: 0.75, indent: 48, color: onSurface.withValues(alpha: 0.08)),
                _SideContourRow(
                  key: const ValueKey('twin_strip_gas'),
                  icon: Icons.local_fire_department_outlined,
                  color: isGasAlarm ? red : orange,
                  title: 'Газ',
                  m1Val: TelemetryFormat.formatPressure(
                    latest.gasPressureKgf,
                    unit: pUnit,
                    includeUnit: false,
                  ),
                  m1Unit: pLabel,
                  m2Val: TelemetryFormat.numRu(latest.gasFlowM3H),
                  m2Unit: 'м³/ч',
                  m3Val: isGasAlarm
                      ? 'ТРЕВОГА'
                      : (latest.gasTempC != null
                          ? '${TelemetryFormat.numRu(latest.gasTempC)}°'
                          : switch (latest.gasValveOpen) { true => 'Открыт', false => 'Закрыт', null => '—' }),
                  m3Unit: isGasAlarm ? 'CH₄/CO' : (latest.gasTempC != null ? 'T газа' : 'ГРУ'),
                  m3Highlight: isGasAlarm ? red : null,
                  onTap: () => _openContour('pipe_gas', 'Газовый контур (ГРУ)'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 11),

          // Нижняя строка: индикатор 5-сек обновления + переход в полные тренды
          Row(
            children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: IosStatusPill(
                    showDot: true,
                    color: latest.source == 'simulator'
                        ? orange
                        : (latest.isOnline ? green : onSurface.withValues(alpha: 0.55)),
                    label: autoTick
                        ? 'Обновление 5 с · ${_hhmmss(latest.measuredAt)}'
                        : (latest.isOnline
                            ? 'LIVE · ${_hhmmss(latest.measuredAt)}'
                            : latest.sourceLabel),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              TextButton.icon(
                onPressed: onOpenParamsTab,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: const Icon(Icons.show_chart_rounded, size: 15),
                label: const Text(
                  'Все тренды',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _HeroKpiTile extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String label;
  final String value;
  final String unit;
  final Color? valueColor;
  final String caption;
  final double? progress;
  final Color? progressColor;
  final VoidCallback onTap;

  const _HeroKpiTile({
    super.key,
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.value,
    required this.unit,
    this.valueColor,
    required this.caption,
    this.progress,
    this.progressColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(15),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.fromLTRB(11, 10, 11, 10),
          decoration: BoxDecoration(
            color: onSurface.withValues(alpha: isDark ? 0.055 : 0.032),
            borderRadius: BorderRadius.circular(15),
            border: Border.all(
              color: onSurface.withValues(alpha: isDark ? 0.09 : 0.06),
              width: 0.75,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  IosSquircleIcon(
                    icon: icon,
                    color: iconColor,
                    size: 24,
                    iconSize: 13.5,
                    soft: true,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: onSurface.withValues(alpha: 0.65),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(
                      value,
                      style: TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.5,
                        color: valueColor ?? onSurface,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    if (unit.isNotEmpty) ...[
                      const SizedBox(width: 4),
                      Text(
                        unit,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: onSurface.withValues(alpha: 0.58),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 3),
              Text(
                caption,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10.5,
                  color: onSurface.withValues(alpha: 0.54),
                ),
              ),
              if (progress != null) ...[
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    minHeight: 3.5,
                    value: progress,
                    color: progressColor ?? iconColor,
                    backgroundColor: onSurface.withValues(alpha: 0.09),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _SideContourRow extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String m1Val;
  final String m1Unit;
  final Color? m1Highlight;
  final String m2Val;
  final String m2Unit;
  final Color? m2Highlight;
  final String m3Val;
  final String m3Unit;
  final Color? m3Highlight;
  final VoidCallback onTap;

  const _SideContourRow({
    super.key,
    required this.icon,
    required this.color,
    required this.title,
    required this.m1Val,
    required this.m1Unit,
    this.m1Highlight,
    required this.m2Val,
    required this.m2Unit,
    this.m2Highlight,
    required this.m3Val,
    required this.m3Unit,
    this.m3Highlight,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;

    Widget metricCol(String val, String unit, Color? highlight, TextAlign align) {
      return Expanded(
        child: Column(
          crossAxisAlignment: align == TextAlign.right
              ? CrossAxisAlignment.end
              : (align == TextAlign.center
                  ? CrossAxisAlignment.center
                  : CrossAxisAlignment.start),
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                val,
                style: TextStyle(
                  fontSize: 13.2,
                  fontWeight: FontWeight.w800,
                  color: highlight ?? onSurface,
                  letterSpacing: -0.2,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            Text(
              unit,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w500,
                color: onSurface.withValues(alpha: 0.5),
              ),
            ),
          ],
        ),
      );
    }

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
          child: Row(
            children: [
              IosSquircleIcon(
                icon: icon,
                color: color,
                size: 28,
                iconSize: 15,
                soft: true,
              ),
              const SizedBox(width: 9),
              SizedBox(
                width: 64,
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: onSurface.withValues(alpha: 0.85),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              metricCol(m1Val, m1Unit, m1Highlight, TextAlign.right),
              const SizedBox(width: 6),
              metricCol(m2Val, m2Unit, m2Highlight, TextAlign.right),
              const SizedBox(width: 6),
              metricCol(m3Val, m3Unit, m3Highlight, TextAlign.right),
            ],
          ),
        ),
      ),
    );
  }
}
