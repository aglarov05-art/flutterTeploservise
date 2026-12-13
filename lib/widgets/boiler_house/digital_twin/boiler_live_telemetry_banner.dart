/// Компактный iOS 27.2.1 Liquid Glass баннер живой телеметрии котельной.
///
/// Используется в просмотре (`BoilerHouseInfoCard`), создании и редактировании
/// инцидентов (`IncidentFormScreen`, `HouseIncidentFormDialog`), чтобы диспетчер
/// сразу видел live-параметры котельной и в 1 тап переходил в Цифровой двойник.
///
/// 0 `dart:io`, адаптивен для Mobile (320–430px), Web, macOS, Windows.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/telemetry_models.dart';
import '../../../providers/boiler_digital_twin_provider.dart';
import '../../../screens/boiler_digital_twin_screen.dart';
import '../../../utils/app_theme.dart';
import '../../ios_ui.dart';
import 'twin_shell_sections.dart';

class BoilerLiveTelemetryBanner extends ConsumerWidget {
  final int boilerHouseId;
  final String? boilerHouseAddress;
  final bool canOpenDigitalTwin;
  final bool compact;
  final TwinSection targetSection;
  final TelemetryOverviewModel? overrideOverview;
  final VoidCallback? onOpenTwinOverride;

  const BoilerLiveTelemetryBanner({
    super.key,
    required this.boilerHouseId,
    this.boilerHouseAddress,
    this.canOpenDigitalTwin = true,
    this.compact = false,
    this.targetSection = TwinSection.overview,
    this.overrideOverview,
    this.onOpenTwinOverride,
  });

  void _openDigitalTwin(BuildContext context) {
    HapticFeedback.selectionClick();
    if (onOpenTwinOverride != null) {
      onOpenTwinOverride!();
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => BoilerDigitalTwinScreen(
          boilerHouseId: boilerHouseId,
          initialTitle: boilerHouseAddress,
          initialSection: targetSection,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final overview =
        overrideOverview ?? ref.watch(telemetryOverviewProvider)[boilerHouseId];
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);

    final bool hasLive = overview != null && overview.isOnline;
    final status = overview?.overallStatus ?? 'offline';
    final Color statusColor = switch (status) {
      'critical' || 'alarm' => red,
      'warning' => orange,
      'ok' || 'normal' => hasLive ? green : cs.onSurfaceVariant,
      _ => cs.onSurfaceVariant,
    };

    final String statusLabel = overview == null
        ? 'Телеметрия не подключена'
        : (!overview.isOnline
            ? 'Нет связи с ПЛК'
            : switch (status) {
                'critical' || 'alarm' => 'LIVE · Авария',
                'warning' => 'LIVE · Внимание',
                _ => 'LIVE · Норма',
              });

    final metricChips = <Widget>[
      if (overview?.supplyTempC != null || overview?.returnTempC != null)
        _LiveMetricChip(
          icon: Icons.thermostat_rounded,
          color: statusColor,
          text:
              '${TelemetryFormat.numRu(overview?.supplyTempC)} / ${TelemetryFormat.numRu(overview?.returnTempC)} °C',
        ),
      if (overview?.thermalPowerGcalH != null)
        _LiveMetricChip(
          icon: Icons.local_fire_department_rounded,
          color: orange,
          text: '${TelemetryFormat.numRu(overview?.thermalPowerGcalH)} Гкал/ч',
        ),
      if (overview?.efficiencyPct != null)
        _LiveMetricChip(
          icon: Icons.speed_rounded,
          color: green,
          text: 'КПД ${TelemetryFormat.numRu(overview?.efficiencyPct)}%',
        ),
      if ((overview?.activeAlertsCount ?? 0) > 0)
        _LiveMetricChip(
          icon: Icons.notifications_active_rounded,
          color: red,
          text: 'Тревог: ${overview!.activeAlertsCount}',
          highlight: true,
        ),
    ];

    final bgColor = overview != null && overview.isOnline
        ? statusColor.withAlpha(isDark ? 24 : 14)
        : (isDark
            ? Colors.white.withValues(alpha: 0.04)
            : Colors.black.withValues(alpha: 0.03));
    final borderColor = overview != null && overview.isOnline
        ? statusColor.withAlpha(isDark ? 80 : 58)
        : AppTheme.glassBorder(context);

    return Container(
      key: ValueKey('boiler_live_telemetry_banner_$boilerHouseId'),
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 11 : 13,
        vertical: compact ? 9 : 11,
      ),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor, width: 0.85),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IosSquircleIcon(
                    icon: Icons.sensors_rounded,
                    color: hasLive ? statusColor : accent,
                    size: compact ? 26 : 28,
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Онлайн-телеметрия',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: compact ? 12 : 12.5,
                            fontWeight: FontWeight.w700,
                            color: cs.onSurface,
                          ),
                        ),
                        if ((overview?.statusHeadline ?? '').trim().isNotEmpty &&
                            !compact)
                          Text(
                            overview!.statusHeadline!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  IosStatusPill(
                    label: statusLabel,
                    color: statusColor,
                    showDot: hasLive,
                  ),
                  if (canOpenDigitalTwin && boilerHouseId > 0)
                    Material(
                      color: accent.withAlpha(isDark ? 38 : 22),
                      borderRadius: BorderRadius.circular(12),
                      child: InkWell(
                        key: ValueKey(
                          'open_digital_twin_banner_btn_$boilerHouseId',
                        ),
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => _openDigitalTwin(context),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: accent.withAlpha(isDark ? 105 : 75),
                              width: 0.75,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.view_in_ar_rounded,
                                size: 13.5,
                                color: accent,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                compact ? 'Двойник' : 'Цифровой двойник',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: accent,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
          if (metricChips.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 5,
              children: metricChips,
            ),
          ] else if (overview == null) ...[
            const SizedBox(height: 6),
            Text(
              'Откройте Цифровой двойник для настройки ПЛК или запуска симулятора режимов.',
              style: TextStyle(
                fontSize: 11.5,
                color: cs.onSurfaceVariant,
                height: 1.3,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _LiveMetricChip extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String text;
  final bool highlight;

  const _LiveMetricChip({
    required this.icon,
    required this.color,
    required this.text,
    this.highlight = false,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7.5, vertical: 3.5),
      decoration: BoxDecoration(
        color: highlight
            ? color.withAlpha(isDark ? 42 : 24)
            : cs.surface.withValues(alpha: isDark ? 0.55 : 0.85),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: highlight
              ? color.withAlpha(isDark ? 115 : 85)
              : AppTheme.glassBorder(context),
          width: 0.7,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12.5, color: color),
          const SizedBox(width: 4),
          Text(
            text,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: highlight ? FontWeight.w700 : FontWeight.w600,
              color: highlight ? color : cs.onSurface,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
