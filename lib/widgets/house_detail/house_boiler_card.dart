import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/boiler_house_models.dart';
import '../../models/incident_models.dart';
import '../../models/location_models.dart';
import '../../utils/app_theme.dart';
import '../../utils/incident_service_impact.dart';
import '../base_card.dart';
import '../ios_ui.dart';

/// Карточка котельной внутри детальной карточки дома (iOS 27.2.1 Liquid Glass).
class HouseBoilerCard extends StatelessWidget {
  final BoilerHouseResponse boilerHouse;
  final SavedLocationResponse location;
  final List<IncidentResponse> activeIncidents;
  final List<IncidentResponse> houseActiveIncidents;
  final VoidCallback? onOpenIncidents;
  final VoidCallback? onOpenHouseIncidents;
  final VoidCallback? onEditBoilerHouse;

  const HouseBoilerCard({
    super.key,
    required this.boilerHouse,
    required this.location,
    required this.activeIncidents,
    this.houseActiveIncidents = const [],
    this.onOpenIncidents,
    this.onOpenHouseIncidents,
    this.onEditBoilerHouse,
  });

  void _copyAddress(BuildContext context) {
    final address = boilerHouse.address.trim();
    if (address.isEmpty) return;
    Clipboard.setData(ClipboardData(text: address));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Адрес котельной скопирован'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;
    final orange = AppTheme.orange(context);
    final green = AppTheme.green(context);
    final red = AppTheme.red(context);
    final borderColor = AppTheme.glassBorder(context);
    final mutedColor = onSurface.withAlpha(115);

    final boilersCount = boilerHouse.totalBoilersCount ?? 0;
    final siteNumber = boilerHouse.siteNumber?.trim() ?? '';
    final siteManager = boilerHouse.siteManager?.trim() ?? '';

    final hotWaterConnected = location.providesHotWater == true;
    final heatingConnected = location.providesHeating == true;

    // Ресурсы этого дома считаем по всем активным инцидентам, которые реально
    // затрагивают данный дом (и РСО, и УК), плюс общие полные остановки котельной.
    final affectingThisHouse = <int, IncidentResponse>{
      for (final inc in houseActiveIncidents) inc.id: inc,
    };
    for (final inc in activeIncidents) {
      final hasHousesList = (inc.affectedHouseIds?.isNotEmpty ?? false) ||
          (inc.affectedHouseDetails?.isNotEmpty ?? false);
      final targetsThisHouse =
          (inc.affectedHouseIds?.contains(location.id) ?? false) ||
          (inc.affectedHouseDetails
                  ?.any((d) => d.savedLocationId == location.id) ??
              false);
      if (targetsThisHouse || (!hasHousesList && inc.supplyFullyStopped == true)) {
        affectingThisHouse[inc.id] = inc;
      }
    }
    final houseOutage = HouseOutageSummary.fromActiveIncidents(
      affectingThisHouse.values.toList(),
      residentsCount: location.residentsCount ?? 0,
    );
    final hotWaterStopped = houseOutage.hotWaterStopped;
    final heatingStopped = houseOutage.heatingStopped;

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
                children: [
                  IosSquircleIcon(
                    icon: Icons.local_fire_department_rounded,
                    color: orange,
                    size: 32,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            'Котельная',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (boilersCount > 0) ...[
                          const SizedBox(width: 8),
                          IosStatusPill(
                            label: 'Котлов: $boilersCount',
                            color: orange,
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (onEditBoilerHouse != null) ...[
                    const SizedBox(width: 8),
                    IosCircleIconButton(
                      icon: Icons.edit_rounded,
                      tooltip: 'Редактировать котельную',
                      size: 32,
                      iconSize: 17,
                      onPressed: onEditBoilerHouse,
                    ),
                  ],
                ],
              ),
            ),

            Divider(height: 0.75, thickness: 0.75, color: borderColor),

            // ── Inset Grouped реквизиты ──
            IosDetailRow(
              icon: Icons.location_on_rounded,
              iconColor: orange,
              label: 'Адрес',
              value: boilerHouse.address.trim().isNotEmpty
                  ? boilerHouse.address.trim()
                  : 'Не указан',
              valueColor:
                  boilerHouse.address.trim().isNotEmpty ? null : mutedColor,
              onTap: boilerHouse.address.trim().isNotEmpty
                  ? () => _copyAddress(context)
                  : null,
            ),
            Divider(
              height: 0.75,
              thickness: 0.75,
              color: borderColor,
              indent: 44,
              endIndent: 16,
            ),
            IosDetailRow(
              icon: Icons.tag_rounded,
              label: 'Номер участка',
              value: siteNumber.isNotEmpty ? siteNumber : 'Не указан',
              valueColor: siteNumber.isNotEmpty ? null : mutedColor,
            ),
            Divider(
              height: 0.75,
              thickness: 0.75,
              color: borderColor,
              indent: 44,
              endIndent: 16,
            ),
            IosDetailRow(
              icon: Icons.person_outline_rounded,
              label: 'Начальник участка',
              value: siteManager.isNotEmpty ? siteManager : 'Не указан',
              valueColor: siteManager.isNotEmpty ? null : mutedColor,
            ),

            Divider(height: 0.75, thickness: 0.75, color: borderColor),

            // ── Ресурсы и активные инциденты ──
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'РЕСУРСЫ СЕЙЧАС',
                    style: TextStyle(
                      color: onSurface.withAlpha(135),
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.55,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: _ResourceStatusChip(
                          title: 'ГВС',
                          resourceIcon: Icons.water_drop_rounded,
                          isConnected: hotWaterConnected,
                          isStopped: hotWaterStopped,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _ResourceStatusChip(
                          title: 'Отопление',
                          resourceIcon: Icons.thermostat_rounded,
                          isConnected: heatingConnected,
                          isStopped: heatingStopped,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _buildIncidentsBanner(
                    context,
                    green: green,
                    orange: orange,
                    red: red,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildIncidentsBanner(
    BuildContext context, {
    required Color green,
    required Color orange,
    required Color red,
  }) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final boilerIds = {for (final inc in activeIncidents) inc.id};
    final houseOnlyIncidents = houseActiveIncidents
        .where((inc) => !boilerIds.contains(inc.id))
        .toList();

    if (activeIncidents.isEmpty && houseOnlyIncidents.isEmpty) {
      return IosGlassCard(
        tintColor: green,
        borderRadius: 14,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Icon(Icons.check_circle_rounded, color: green, size: 19),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Нет активных инцидентов',
                softWrap: true,
                style: TextStyle(
                  color: green,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      );
    }

    if (activeIncidents.isEmpty && houseOnlyIncidents.isNotEmpty) {
      final hasSevereUk = houseOnlyIncidents.any(
        (inc) =>
            isIncidentHeatingStopped(inc) ||
            isIncidentHotWaterStopped(inc) ||
            inc.severity?.trim() == '1',
      );
      final bannerColor = hasSevereUk ? red : orange;
      return IosGlassCard(
        tintColor: bannerColor,
        borderRadius: 14,
        onTap: onOpenHouseIncidents ?? onOpenIncidents,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            IosSquircleIcon(
              icon: Icons.warning_amber_rounded,
              color: bannerColor,
              size: 28,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Активных инцидентов по дому (УК): ${houseOnlyIncidents.length}',
                    softWrap: true,
                    style: TextStyle(
                      color: bannerColor,
                      fontSize: 13.2,
                      height: 1.2,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.1,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Котельная работает штатно · нажмите, чтобы открыть журнал',
                    softWrap: true,
                    style: TextStyle(
                      color: onSurface.withAlpha(155),
                      fontSize: 11.8,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Icon(
              Icons.chevron_right_rounded,
              color: bannerColor.withAlpha(190),
              size: 20,
            ),
          ],
        ),
      );
    }

    final hasCriticalBoiler = activeIncidents.any(
      (inc) =>
          inc.supplyFullyStopped == true ||
          (isIncidentHeatingStopped(inc) && isIncidentHotWaterStopped(inc)) ||
          inc.severity?.trim() == '1',
    );
    final bannerColor = hasCriticalBoiler ? red : orange;
    final subtitleText = houseOnlyIncidents.isNotEmpty
        ? 'Также по дому (УК): ${houseOnlyIncidents.length} · нажмите для журнала'
        : 'Нажмите, чтобы открыть журнал';

    return IosGlassCard(
      tintColor: bannerColor,
      borderRadius: 14,
      onTap: onOpenIncidents,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          IosSquircleIcon(
            icon: Icons.warning_amber_rounded,
            color: bannerColor,
            size: 28,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Инцидентов по котельной: ${activeIncidents.length}',
                  softWrap: true,
                  style: TextStyle(
                    color: bannerColor,
                    fontSize: 13.5,
                    height: 1.2,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.1,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitleText,
                  softWrap: true,
                  style: TextStyle(
                    color: onSurface.withAlpha(155),
                    fontSize: 11.8,
                    height: 1.2,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Icon(
            Icons.chevron_right_rounded,
            color: bannerColor.withAlpha(190),
            size: 20,
          ),
        ],
      ),
    );
  }
}

class _ResourceStatusChip extends StatelessWidget {
  final String title;
  final IconData resourceIcon;
  final bool isConnected;
  final bool isStopped;

  const _ResourceStatusChip({
    required this.title,
    required this.resourceIcon,
    required this.isConnected,
    required this.isStopped,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final green = AppTheme.green(context);
    final red = AppTheme.red(context);

    if (!isConnected) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: AppTheme.subtleFill(context),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: AppTheme.glassBorder(context),
            width: AppTheme.cardBorderWidth,
          ),
        ),
        child: Row(
          children: [
            Icon(resourceIcon, color: onSurface.withAlpha(110), size: 18),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: onSurface.withAlpha(165),
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    'Не подключено',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: onSurface.withAlpha(115),
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              Icons.remove_circle_outline_rounded,
              color: onSurface.withAlpha(105),
              size: 16,
            ),
          ],
        ),
      );
    }

    final statusColor = isStopped ? red : green;
    final statusIcon =
        isStopped ? Icons.error_rounded : Icons.check_circle_rounded;
    final statusText = isStopped ? 'Остановлено' : 'Подаётся';

    return IosGlassCard(
      tintColor: statusColor,
      borderRadius: 14,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          Icon(resourceIcon, color: statusColor, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: onSurface,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  statusText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: statusColor,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          Icon(statusIcon, color: statusColor, size: 17),
        ],
      ),
    );
  }
}
