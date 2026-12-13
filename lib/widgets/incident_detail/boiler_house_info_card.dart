import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../models/equipment_models.dart';
import '../../models/incident_models.dart';
import '../../models/telemetry_models.dart';
import '../../services/equipment_service.dart';
import '../../utils/app_theme.dart';
import '../base_card.dart';
import '../boiler_house/digital_twin/boiler_live_telemetry_banner.dart';
import '../equipment/equipment_unit_detail_sheet.dart';
import '../ios_ui.dart';

class BoilerHouseInfoCard extends ConsumerWidget {
  final BoilerHouseSummary? boilerHouse;
  final List<int>? inactiveBoilerNumbers;
  final int? highlightedUnitId;
  final bool canReadEquipment;
  final bool canOpenDigitalTwin;
  final TelemetryOverviewModel? overrideTelemetry;
  final VoidCallback? onOpenDigitalTwinOverride;
  final VoidCallback? onEquipmentChanged;

  const BoilerHouseInfoCard({
    super.key,
    this.boilerHouse,
    this.inactiveBoilerNumbers,
    this.highlightedUnitId,
    this.canReadEquipment = true,
    this.canOpenDigitalTwin = true,
    this.overrideTelemetry,
    this.onOpenDigitalTwinOverride,
    this.onEquipmentChanged,
  });

  void _copyAddress(BuildContext context, String address) {
    Clipboard.setData(ClipboardData(text: address));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Адрес котельной скопирован'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  List<String> _buildUnitSpecChips(BoilerEquipmentUnitModel u) {
    final chips = <String>[];
    final brand = [
      if ((u.manufacturer ?? '').trim().isNotEmpty) u.manufacturer!.trim(),
      if ((u.model ?? '').trim().isNotEmpty) u.model!.trim(),
    ].join(' ');
    if (brand.isNotEmpty) chips.add(brand);

    final mw = u.effectivePowerMw;
    final gcal = u.effectivePowerGcalH;
    if (mw > 0 || gcal > 0) {
      chips.add('${mw.toStringAsFixed(2)} МВт (${gcal.toStringAsFixed(2)} Гкал/ч)');
    }
    if ((u.fuelType ?? '').trim().isNotEmpty) {
      chips.add(EquipmentCatalogs.fuelTypeLabels[u.fuelType] ?? u.fuelType!);
    }
    if (u.efficiencyPercent != null && u.efficiencyPercent! > 0) {
      chips.add('КПД ${u.efficiencyPercent!.toStringAsFixed(1)}%');
    }
    if (u.workingPressureMpa != null && u.workingPressureMpa! > 0) {
      chips.add('${u.workingPressureMpa!.toStringAsFixed(2)} МПа');
    }
    if (u.sectionsCount != null && u.sectionsCount! > 0) {
      chips.add('${u.sectionsCount} секц.');
    }
    if (u.manufactureYear != null && u.manufactureYear! > 0) {
      chips.add('${u.manufactureYear} г.');
    }
    if (u.componentsCount > 0) {
      chips.add(
        u.faultyComponentsCount > 0
            ? 'Узлов: ${u.componentsCount} (неиспр.: ${u.faultyComponentsCount})'
            : 'Узлов: ${u.componentsCount}',
      );
    }
    return chips;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = Theme.of(context).colorScheme;
    final orange = AppTheme.orange(context);
    final accent = AppTheme.accent(context);
    final mutedColor = cs.onSurfaceVariant;

    final address = boilerHouse?.address.trim() ?? '';
    final hasAddress = address.isNotEmpty;
    final siteNumber = boilerHouse?.siteNumber?.trim() ?? '';
    final hasSiteNumber = siteNumber.isNotEmpty;
    final siteManager = boilerHouse?.siteManager?.trim() ?? '';
    final hasSiteManager = siteManager.isNotEmpty;
    final totalBoilers = boilerHouse?.totalBoilersCount ?? 0;

    final summary = (boilerHouse != null && boilerHouse!.id > 0 && canReadEquipment)
        ? ref.watch(boilerHouseEquipmentSummaryProvider(boilerHouse!.id)).asData?.value
        : null;
    final units = summary?.units ?? const <BoilerEquipmentUnitModel>[];
    final inactiveSet = (inactiveBoilerNumbers ?? const <int>[]).toSet();

    return BaseCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            child: Row(
              children: [
                IosSquircleIcon(
                  icon: Icons.factory_rounded,
                  color: orange,
                  size: 32,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Котельная',
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.2,
                      color: cs.onSurface,
                    ),
                  ),
                ),
                if (totalBoilers > 0 || (summary?.boilersTotal ?? 0) > 0)
                  IosStatusPill(
                    label:
                        'Котлов: ${(summary?.boilersTotal ?? 0) > 0 ? summary!.boilersTotal : totalBoilers}',
                    color: orange,
                    icon: Icons.local_fire_department_rounded,
                  ),
              ],
            ),
          ),
          Divider(
            height: 0.75,
            thickness: 0.75,
            color: AppTheme.glassBorder(context),
          ),
          IosDetailRow(
            icon: Icons.location_on_rounded,
            iconColor: orange,
            label: 'Адрес',
            value: hasAddress ? address : 'Не указан',
            valueColor: hasAddress ? cs.onSurface : mutedColor,
            onTap: hasAddress ? () => _copyAddress(context, address) : null,
          ),
          Divider(
            height: 0.75,
            thickness: 0.75,
            indent: 44,
            endIndent: 16,
            color: AppTheme.glassBorder(context),
          ),
          IosDetailRow(
            icon: Icons.tag_rounded,
            iconColor: accent,
            label: 'Номер участка',
            value: hasSiteNumber ? siteNumber : 'Не указан',
            valueColor: hasSiteNumber ? cs.onSurface : mutedColor,
          ),
          Divider(
            height: 0.75,
            thickness: 0.75,
            indent: 44,
            endIndent: 16,
            color: AppTheme.glassBorder(context),
          ),
          IosDetailRow(
            icon: Icons.person_rounded,
            iconColor: AppTheme.systemIndigo,
            label: 'Начальник участка',
            value: hasSiteManager ? siteManager : 'Не указан',
            valueColor: hasSiteManager ? cs.onSurface : mutedColor,
          ),
          if (boilerHouse != null && boilerHouse!.id > 0) ...[
            Divider(
              height: 0.75,
              thickness: 0.75,
              color: AppTheme.glassBorder(context),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: BoilerLiveTelemetryBanner(
                boilerHouseId: boilerHouse!.id,
                boilerHouseAddress: hasAddress ? address : null,
                canOpenDigitalTwin: canOpenDigitalTwin,
                compact: true,
                overrideOverview: overrideTelemetry,
                onOpenTwinOverride: onOpenDigitalTwinOverride,
              ),
            ),
          ],
          if (units.isNotEmpty && boilerHouse != null) ...[
            Divider(
              height: 0.75,
              thickness: 0.75,
              color: AppTheme.glassBorder(context),
            ),
            Padding(
              key: const ValueKey('incident_boiler_properties_section'),
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.local_fire_department_rounded,
                        size: 16,
                        color: Color(0xFF0D9488),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Котлы и свойства оборудования',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: cs.onSurface,
                          ),
                        ),
                      ),
                      if (summary != null && summary.installedThermalPowerGcalH > 0)
                        IosStatusPill(
                          label:
                              '${summary.availableThermalPowerGcalH.toStringAsFixed(2)} / ${summary.installedThermalPowerGcalH.toStringAsFixed(2)} Гкал/ч',
                          color: summary.hasPowerDeficit
                              ? AppTheme.red(context)
                              : const Color(0xFF0D9488),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  for (final u in units) _buildBoilerUnitRow(context, u, inactiveSet),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBoilerUnitRow(
    BuildContext context,
    BoilerEquipmentUnitModel u,
    Set<int> inactiveSet,
  ) {
    final cs = Theme.of(context).colorScheme;
    final statusColor = EquipmentCatalogs.unitStatusColor(u.status);
    final isStoppedInIncident = (highlightedUnitId != null && u.id == highlightedUnitId) ||
        (u.boilerNumber != null && inactiveSet.contains(u.boilerNumber));
    final chips = _buildUnitSpecChips(u);
    final canOpenSheet = u.id != null && u.id! > 0 && boilerHouse != null;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: ValueKey('incident_boiler_unit_tile_${u.id ?? u.localUuid}'),
          borderRadius: BorderRadius.circular(12),
          onTap: canOpenSheet
              ? () {
                  showEquipmentUnitDetailSheet(
                    context,
                    unitId: u.id!,
                    boilerHouseId: boilerHouse!.id,
                    onChanged: onEquipmentChanged,
                  );
                }
              : null,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
            decoration: BoxDecoration(
              color: isStoppedInIncident
                  ? AppTheme.red(context).withValues(alpha: 0.08)
                  : cs.surfaceContainerHighest.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isStoppedInIncident
                    ? AppTheme.red(context).withValues(alpha: 0.45)
                    : AppTheme.glassBorder(context),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      EquipmentCatalogs.unitTypeIcon(u.unitType),
                      size: 16,
                      color: isStoppedInIncident ? AppTheme.red(context) : statusColor,
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        u.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: cs.onSurface,
                        ),
                      ),
                    ),
                    IosStatusPill(
                      label: EquipmentCatalogs.unitStatusLabels[u.status] ?? u.status,
                      color: statusColor,
                    ),
                    if (canOpenSheet) ...[
                      const SizedBox(width: 4),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: cs.onSurfaceVariant,
                      ),
                    ],
                  ],
                ),
                if (isStoppedInIncident) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Отмечен в этом инциденте · нажмите, чтобы открыть паспорт и схему',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.red(context),
                    ),
                  ),
                ],
                if (chips.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 5,
                    children: chips
                        .map(
                          (text) => Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: cs.surface.withValues(alpha: 0.85),
                              borderRadius: BorderRadius.circular(7),
                              border: Border.all(
                                color: AppTheme.glassBorder(context),
                                width: 0.7,
                              ),
                            ),
                            child: Text(
                              text,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                        )
                        .toList(),
                  ),
                ] else ...[
                  const SizedBox(height: 4),
                  Text(
                    'Нажмите, чтобы посмотреть паспорт и свойства котла',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
