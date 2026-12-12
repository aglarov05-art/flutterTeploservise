/// Полноэкранный «Цифровой двойник котельной и Онлайн-телеметрия» в стиле **iOS 27.2.1 Liquid Glass**.
///
/// Состав экрана:
/// - Навигация `← Карта`, адрес котельной, индикатор LIVE-связи, переключатель сценариев тренажёра, `⚙`;
/// - Интерактивная 2.5D/3D сцена [BoilerDigitalTwinCanvas] с котлами `1..N`, узлами на трубах
///   (`Н`, `Н`, `П`, `Г`, `Э`), кликабельными коллекторами и стеклянными поповерами;
/// - 3 KPI-карточки (`Мощность`, `КПД`, `Наружная температура + график`);
/// - Контурные полосы (`Подача`, `Обратка`, `Газ`, `Подпитка и Электрика`) — тап открывает тренд;
/// - Блок `Последние события` с рекомендациями, квитированием и созданием `Incident` в 1 тап.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/permission_key.dart';
import '../models/telemetry_models.dart';
import '../providers/boiler_digital_twin_provider.dart';
import '../services/permission_service.dart';
import '../utils/app_theme.dart';
import '../widgets/boiler_house/digital_twin/boiler_digital_twin_canvas.dart';
import '../widgets/boiler_house/digital_twin/ios_telemetry_trend_sheet.dart';
import '../widgets/boiler_house/digital_twin/telemetry_settings_sheet.dart';
import '../widgets/boiler_house/digital_twin/twin_appeals_tab.dart';
import '../widgets/boiler_house/digital_twin/twin_efficiency_tab.dart';
import '../widgets/boiler_house/digital_twin/twin_equipment_tab.dart';
import '../widgets/boiler_house/digital_twin/twin_events_journal_tab.dart';
import '../widgets/boiler_house/digital_twin/twin_maintenance_tab.dart';
import '../widgets/boiler_house/digital_twin/twin_object_detail_dialog.dart';
import '../widgets/boiler_house/digital_twin/twin_shell_sections.dart';
import '../widgets/equipment/equipment_unit_detail_sheet.dart';
import '../widgets/ios_ui.dart';
import 'boiler_houses_comparison_screen.dart';
import 'digital_twin_pilot_kpi_screen.dart';

class BoilerDigitalTwinScreen extends ConsumerStatefulWidget {
  final int boilerHouseId;
  final String? initialTitle;
  final TwinSection initialSection;
  final void Function(int incidentId)? onOpenIncidentById;

  const BoilerDigitalTwinScreen({
    super.key,
    required this.boilerHouseId,
    this.initialTitle,
    this.initialSection = TwinSection.overview,
    this.onOpenIncidentById,
  });

  @override
  ConsumerState<BoilerDigitalTwinScreen> createState() => _BoilerDigitalTwinScreenState();
}

class _BoilerDigitalTwinScreenState extends ConsumerState<BoilerDigitalTwinScreen> {
  late TwinSection _activeSection;

  @override
  void initState() {
    super.initState();
    _activeSection = widget.initialSection;
  }

  void _openComparison() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const BoilerHousesComparisonScreen(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final boilerHouseId = widget.boilerHouseId;
    final initialTitle = widget.initialTitle;
    final state = ref.watch(boilerDigitalTwinProvider(boilerHouseId));
    final notifier = ref.read(boilerDigitalTwinProvider(boilerHouseId).notifier);
    final perms = ref.watch(permissionStateProvider);
    final canWrite = perms.hasPermission(PermissionKey.equipmentWrite) ||
        perms.hasPermission(PermissionKey.boilerHouseUpdate);
    final canCreateIncident = perms.hasPermission(PermissionKey.incidentCreate);

    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;
    final brightness = theme.brightness;
    final twin = state.twin;
    final latest = twin?.latest;
    final screenW = MediaQuery.sizeOf(context).width;
    final isCompact = screenW < 640;
    final showDesktopSidebar = screenW >= 960;
    final useSingleWindowOverview = screenW >= 1180;
    final hPad = AppTheme.pageHorizontalPadding(screenW);

    final statusColor = TelemetryFormat.statusColor(
      latest?.overallStatus ?? 'normal',
      brightness,
    );

    void openUnitObject(UnitTelemetryModel unit) {
      if (twin == null || latest == null) return;
      showTwinObjectDetailDialog(
        context,
        boilerHouseId: boilerHouseId,
        boilerHouseAddress: twin.boilerHouseAddress.isNotEmpty
            ? twin.boilerHouseAddress
            : (initialTitle ?? 'Котельная #$boilerHouseId'),
        initialUnit: unit,
        initialLatest: latest,
        initialActiveEvents: twin.activeEvents,
        onShowTrend: (nodeKey, title) => showIosTelemetryTrendSheet(
          context,
          boilerHouseId: boilerHouseId,
          nodeKey: nodeKey,
          title: title,
          boilerHouseAddress: twin.boilerHouseAddress.isNotEmpty
              ? twin.boilerHouseAddress
              : initialTitle,
          initialLatest: latest,
          initialConfig: twin.config,
        ),
        onOpenFullEquipmentPassport: (eqUnitId) {
          showEquipmentUnitDetailSheet(
            context,
            unitId: eqUnitId,
            boilerHouseId: boilerHouseId,
            onChanged: notifier.refresh,
          );
        },
        onCreateOrOpenIncident: canCreateIncident
            ? (ev) => _handleEventIncidentAction(context, notifier, ev)
            : null,
      );
    }

    return Scaffold(
      key: const ValueKey('boiler_digital_twin_screen'),
      backgroundColor: theme.scaffoldBackgroundColor,
      body: SafeArea(
        child: Column(
          children: [
            // ── Верхний стеклянный iOS-бар ──
            Padding(
              padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 6),
              child: Row(
                children: [
                  IosMapLiquidGlass(
                    borderRadius: BorderRadius.circular(18),
                    inkWellKey: const ValueKey('twin_back_to_map_btn'),
                    onTap: () => Navigator.of(context).pop(),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.arrow_back_ios_new_rounded, size: 14, color: onSurface),
                          const SizedBox(width: 4),
                          Text(
                            'Карта',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: onSurface,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          twin?.boilerHouseAddress ?? initialTitle ?? 'Котельная #$boilerHouseId',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.2,
                          ),
                        ),
                        Row(
                          children: [
                            Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                color: (latest?.isOnline == true)
                                    ? AppTheme.green(context)
                                    : onSurface.withValues(alpha: 0.35),
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(
                                latest != null
                                    ? '${latest.sourceLabel} · Цифровой двойник'
                                    : 'Технологическая схема · онлайн',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.2,
                                  color: onSurface.withValues(alpha: 0.62),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (canWrite && twin != null) ...[
                    const SizedBox(width: 6),
                    Tooltip(
                      message: 'Сценарии телеметрии (тренажёр)',
                      child: IosMapLiquidGlass(
                        borderRadius: BorderRadius.circular(18),
                        inkWellKey: const ValueKey('twin_scenario_picker_btn'),
                        tint: twin.config.activeScenarioCode != null
                            ? AppTheme.orange(context)
                            : null,
                        onTap: () => _showScenarioSheet(context, state, notifier),
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: isCompact ? 9 : 11,
                            vertical: 7,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.play_circle_outline_rounded,
                                size: 17,
                                color: twin.config.activeScenarioCode != null
                                    ? AppTheme.orange(context)
                                    : onSurface,
                              ),
                              if (!isCompact) ...[
                                const SizedBox(width: 5),
                                Text(
                                  twin.config.activeScenarioCode != null
                                      ? 'Сценарий'
                                      : 'Тренажёр',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: onSurface,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Tooltip(
                      message: 'Эффекты и KPI пилота',
                      child: IosMapLiquidGlass(
                        borderRadius: BorderRadius.circular(18),
                        inkWellKey: const ValueKey('twin_pilot_kpi_btn'),
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => DigitalTwinPilotKpiScreen(
                              onOpenBoilerHouse: (bhId, addr) {
                                Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => BoilerDigitalTwinScreen(
                                      boilerHouseId: bhId,
                                      initialTitle: addr,
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(7.5),
                          child: Icon(Icons.analytics_outlined, size: 17, color: onSurface),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Tooltip(
                      message: 'Настройки датчиков, графика и замера смены',
                      child: IosMapLiquidGlass(
                        borderRadius: BorderRadius.circular(18),
                        inkWellKey: const ValueKey('twin_settings_btn'),
                        onTap: () => showTelemetrySettingsSheet(
                          context,
                          boilerHouseId: boilerHouseId,
                          twin: twin,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(7.5),
                          child: Icon(Icons.tune_rounded, size: 17, color: onSurface),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 6),
                  IosMapLiquidGlass(
                    borderRadius: BorderRadius.circular(18),
                    onTap: () => notifier.refresh(),
                    child: Padding(
                      padding: const EdgeInsets.all(7.5),
                      child: state.isSubmitting
                          ? const SizedBox(
                              width: 17,
                              height: 17,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Icon(Icons.refresh_rounded, size: 17, color: onSurface),
                    ),
                  ),
                ],
              ),
            ),

            // Компактная полоса 7 разделов для Mobile / Tablet (< 960px)
            if (!showDesktopSidebar && twin != null)
              TwinCompactNavBar(
                active: _activeSection,
                activeAlertsCount: twin.activeEvents.length,
                activeIncidentsCount: twin.activeIncidentsCount,
                onSelect: (s) => setState(() => _activeSection = s),
                onOpenComparison: _openComparison,
              ),

            // ── Основная рабочая область (сайдбар на Desktop + активный раздел) ──
            Expanded(
              child: state.isLoading && twin == null
                  ? const Center(child: CircularProgressIndicator(strokeWidth: 2.2))
                  : twin == null || latest == null
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  state.errorMessage ?? 'Нет данных по котельной',
                                  textAlign: TextAlign.center,
                                ),
                                const SizedBox(height: 12),
                                FilledButton(
                                  onPressed: notifier.refresh,
                                  child: const Text('Повторить'),
                                ),
                              ],
                            ),
                          ),
                        )
                      : Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (showDesktopSidebar)
                              TwinNavigationRail(
                                active: _activeSection,
                                activeAlertsCount: twin.activeEvents.length,
                                activeIncidentsCount: twin.activeIncidentsCount,
                                onSelect: (s) => setState(() => _activeSection = s),
                                onOpenComparison: _openComparison,
                              ),
                            Expanded(
                              child: _activeSection == TwinSection.params
                                  ? Padding(
                                      padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 0),
                                      child: IosTelemetryTrendSheet(
                                        key: const ValueKey('twin_embedded_params_tab'),
                                        boilerHouseId: boilerHouseId,
                                        title: 'Параметры котельной',
                                        boilerHouseAddress: twin.boilerHouseAddress.isNotEmpty
                                            ? twin.boilerHouseAddress
                                            : initialTitle,
                                        initialLatest: latest,
                                        initialConfig: twin.config,
                                        embedded: true,
                                      ),
                                    )
                                  : RefreshIndicator(
                                      onRefresh: notifier.refresh,
                                      child: SingleChildScrollView(
                                        physics: const AlwaysScrollableScrollPhysics(),
                                        padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 28),
                                        child: Center(
                                          child: ConstrainedBox(
                                            constraints: const BoxConstraints(maxWidth: 1240),
                                            child: _buildActiveScrollableSection(
                                              context: context,
                                              twin: twin,
                                              latest: latest,
                                              state: state,
                                              notifier: notifier,
                                              statusColor: statusColor,
                                              canWrite: canWrite,
                                              canCreateIncident: canCreateIncident,
                                              isCompact: isCompact,
                                              useSingleWindowOverview: useSingleWindowOverview,
                                              openUnitObject: openUnitObject,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                            ),
                          ],
                        ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildActiveScrollableSection({
    required BuildContext context,
    required BoilerDigitalTwinModel twin,
    required BoilerTelemetryLatestModel latest,
    required BoilerDigitalTwinState state,
    required BoilerDigitalTwinNotifier notifier,
    required Color statusColor,
    required bool canWrite,
    required bool canCreateIncident,
    required bool isCompact,
    required bool useSingleWindowOverview,
    required ValueChanged<UnitTelemetryModel> openUnitObject,
  }) {
    final boilerHouseId = widget.boilerHouseId;
    final initialTitle = widget.initialTitle;

    switch (_activeSection) {
      case TwinSection.equipment:
        return TwinEquipmentTab(
          twin: twin,
          latest: latest,
          onOpenUnit: openUnitObject,
          onOpenFullPassport: (u) {
            if (u.equipmentUnitId != null) {
              showEquipmentUnitDetailSheet(
                context,
                unitId: u.equipmentUnitId!,
                boilerHouseId: boilerHouseId,
                onChanged: notifier.refresh,
              );
            }
          },
        );
      case TwinSection.journal:
        return TwinEventsJournalTab(
          boilerHouseId: boilerHouseId,
          boilerHouseAddress: twin.boilerHouseAddress.isNotEmpty
              ? twin.boilerHouseAddress
              : (initialTitle ?? 'Котельная #$boilerHouseId'),
          fallbackEvents: twin.recentEvents,
          canAck: canWrite || canCreateIncident,
          canCreateIncident: canCreateIncident,
          onAck: (ev, comment) => notifier.acknowledgeEvent(ev.id, comment: comment),
          onEscalate: (ev) => notifier.escalateEvent(ev.id),
          onCreateOrOpenIncident: (ev) =>
              _handleEventIncidentAction(context, notifier, ev),
        );
      case TwinSection.efficiency:
        return TwinEfficiencyTab(
          boilerHouseId: boilerHouseId,
          boilerHouseAddress: twin.boilerHouseAddress.isNotEmpty
              ? twin.boilerHouseAddress
              : (initialTitle ?? 'Котельная #$boilerHouseId'),
          canWrite: canWrite,
          onOpenTrends: () => setState(() => _activeSection = TwinSection.params),
        );
      case TwinSection.maintenance:
        return TwinMaintenanceTab(
          boilerHouseId: boilerHouseId,
          canWrite: canWrite,
        );
      case TwinSection.appeals:
        return TwinAppealsTab(
          boilerHouseId: boilerHouseId,
          canWrite: canWrite || canCreateIncident,
          onOpenIncidentById: widget.onOpenIncidentById,
        );
      case TwinSection.params:
      case TwinSection.overview:
        final canvasWidget = BoilerDigitalTwinCanvas(
          latest: latest,
          config: twin.config,
          activeEvents: twin.activeEvents,
          onShowTrend: (nodeKey, title) => showIosTelemetryTrendSheet(
            context,
            boilerHouseId: boilerHouseId,
            nodeKey: nodeKey,
            title: title,
            boilerHouseAddress: twin.boilerHouseAddress.isNotEmpty
                ? twin.boilerHouseAddress
                : initialTitle,
            initialLatest: latest,
            initialConfig: twin.config,
          ),
          onOpenUnitPassport: openUnitObject,
          onCreateOrOpenIncident: canCreateIncident
              ? (ev) => _handleEventIncidentAction(context, notifier, ev)
              : null,
        );

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _StatusAndScenarioBar(
              twin: twin,
              latest: latest,
              scenarios: state.scenarios,
              statusColor: statusColor,
              autoTick: state.simulatorAutoTick,
              canWrite: canWrite,
              onToggleAutoTick: notifier.toggleAutoTick,
              onStopScenario: notifier.stopScenario,
            ),
            const SizedBox(height: 10),

            if (useSingleWindowOverview) ...[
              // Компоновка «в одном окне» по Сл. 6 PDF: 3D-сцена слева + живые KPI справа
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 13, child: canvasWidget),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 7,
                    child: TwinDesktopSummaryPanel(
                      twin: twin,
                      latest: latest,
                      autoTick: state.simulatorAutoTick,
                      onOpenParamsTab: () => setState(() => _activeSection = TwinSection.params),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
            ] else ...[
              canvasWidget,
              const SizedBox(height: 12),
              _TopKpiCardsRow(
                twin: twin,
                latest: latest,
                isCompact: isCompact,
                onOpenTrend: (nodeKey, title) => showIosTelemetryTrendSheet(
                  context,
                  boilerHouseId: boilerHouseId,
                  nodeKey: nodeKey,
                  title: title,
                  boilerHouseAddress: twin.boilerHouseAddress.isNotEmpty
                      ? twin.boilerHouseAddress
                      : initialTitle,
                  initialLatest: latest,
                  initialConfig: twin.config,
                ),
              ),
              const SizedBox(height: 10),
              _PipelineStripCard(
                key: const ValueKey('twin_strip_supply'),
                icon: Icons.arrow_upward_rounded,
                iconColor: AppTheme.green(context),
                title: 'ПОДАЧА',
                metrics: [
                  _StripMetric(
                    value: TelemetryFormat.numRu(latest.supplyTempC),
                    caption: latest.supplyTempTargetC != null
                        ? 'температура, °C (норма ${TelemetryFormat.numRu(latest.supplyTempTargetC)})'
                        : 'температура, °C',
                    accentColor: _supplyTempColor(context, latest, twin.config),
                  ),
                  _StripMetric(
                    value: TelemetryFormat.formatPressure(
                      latest.supplyPressureKgf,
                      unit: twin.config.pressureUnit,
                      includeUnit: false,
                    ),
                    caption: 'давление, ${TelemetryFormat.pressureUnitLabel(twin.config.pressureUnit)}',
                    accentColor: AppTheme.green(context),
                  ),
                  _StripMetric(
                    value: TelemetryFormat.numRu(latest.supplyFlowTH),
                    caption: 'расход, т/ч',
                    accentColor: AppTheme.green(context),
                  ),
                ],
                onTap: () => showIosTelemetryTrendSheet(
                  context,
                  boilerHouseId: boilerHouseId,
                  nodeKey: 'pipe_supply',
                  title: 'Подающий трубопровод',
                  boilerHouseAddress: twin.boilerHouseAddress.isNotEmpty
                      ? twin.boilerHouseAddress
                      : initialTitle,
                  initialLatest: latest,
                  initialConfig: twin.config,
                ),
              ),
              const SizedBox(height: 8),
              _PipelineStripCard(
                key: const ValueKey('twin_strip_return'),
                icon: Icons.arrow_downward_rounded,
                iconColor: AppTheme.accent(context),
                title: 'ОБРАТКА',
                metrics: [
                  _StripMetric(
                    value: TelemetryFormat.numRu(latest.returnTempC),
                    caption: latest.deltaTC != null
                        ? 'температура, °C (ΔT ${TelemetryFormat.numRu(latest.deltaTC)}°)'
                        : 'температура, °C',
                    accentColor: AppTheme.accent(context),
                  ),
                  _StripMetric(
                    value: TelemetryFormat.formatPressure(
                      latest.returnPressureKgf,
                      unit: twin.config.pressureUnit,
                      includeUnit: false,
                    ),
                    caption: latest.deltaPKgf != null
                        ? 'давление, ${TelemetryFormat.pressureUnitLabel(twin.config.pressureUnit)} (ΔP ${TelemetryFormat.formatPressure(latest.deltaPKgf, unit: twin.config.pressureUnit, includeUnit: false)})'
                        : 'давление, ${TelemetryFormat.pressureUnitLabel(twin.config.pressureUnit)}',
                    accentColor: AppTheme.accent(context),
                  ),
                  _StripMetric(
                    value: TelemetryFormat.numRu(latest.returnFlowTH),
                    caption: 'расход, т/ч',
                    accentColor: AppTheme.accent(context),
                  ),
                ],
                onTap: () => showIosTelemetryTrendSheet(
                  context,
                  boilerHouseId: boilerHouseId,
                  nodeKey: 'pipe_return',
                  title: 'Обратный трубопровод',
                  boilerHouseAddress: twin.boilerHouseAddress.isNotEmpty
                      ? twin.boilerHouseAddress
                      : initialTitle,
                  initialLatest: latest,
                  initialConfig: twin.config,
                ),
              ),
              const SizedBox(height: 8),
              _PipelineStripCard(
                key: const ValueKey('twin_strip_gas'),
                icon: Icons.local_fire_department_rounded,
                iconColor: AppTheme.orange(context),
                title: 'ГАЗ',
                metrics: [
                  _StripMetric(
                    value: TelemetryFormat.formatPressure(
                      latest.gasPressureKgf,
                      unit: twin.config.pressureUnit,
                      includeUnit: false,
                    ),
                    caption: 'давление, ${TelemetryFormat.pressureUnitLabel(twin.config.pressureUnit)}',
                    accentColor: AppTheme.orange(context),
                  ),
                  _StripMetric(
                    value: TelemetryFormat.numRu(latest.gasFlowM3H),
                    caption: 'расход, м³/ч',
                    accentColor: AppTheme.orange(context),
                  ),
                  _StripMetric(
                    value: (latest.gasCh4Alarm || latest.gasCoAlarm)
                        ? 'ТРЕВОГА'
                        : (latest.gasValveOpen == false ? 'Закрыт' : 'Норма'),
                    caption: 'ГРУ · CH₄ / CO',
                    accentColor: (latest.gasCh4Alarm || latest.gasCoAlarm)
                        ? AppTheme.red(context)
                        : AppTheme.green(context),
                  ),
                ],
                onTap: () => showIosTelemetryTrendSheet(
                  context,
                  boilerHouseId: boilerHouseId,
                  nodeKey: 'pipe_gas',
                  title: 'Газовый контур (ГРУ)',
                  boilerHouseAddress: twin.boilerHouseAddress.isNotEmpty
                      ? twin.boilerHouseAddress
                      : initialTitle,
                  initialLatest: latest,
                  initialConfig: twin.config,
                ),
              ),
              const SizedBox(height: 8),
              _PipelineStripCard(
                key: const ValueKey('twin_strip_aux'),
                icon: Icons.electric_bolt_rounded,
                iconColor: const Color(0xFF0D9488),
                title: 'ПОДПИТКА И ЭЛЕКТРОСНАБЖЕНИЕ',
                metrics: [
                  _StripMetric(
                    value: TelemetryFormat.numRu(latest.makeupFlowTH),
                    caption: 'подпитка ΔG, т/ч',
                    accentColor: (latest.makeupFlowTH != null &&
                            latest.makeupFlowTH! > twin.config.maxMakeupFlowTH)
                        ? AppTheme.red(context)
                        : const Color(0xFF0D9488),
                  ),
                  _StripMetric(
                    value: TelemetryFormat.numRu(latest.electricPowerKw),
                    caption: 'электричество, кВт',
                    accentColor: AppTheme.systemIndigo,
                  ),
                  _StripMetric(
                    value: latest.avrOnReserve
                        ? 'АВР (резерв)'
                        : (latest.gridVoltageV != null
                            ? '${TelemetryFormat.numRu(latest.gridVoltageV, decimals: 0)} В'
                            : 'Основной'),
                    caption: 'ввод ГРЩ-0,4 кВ',
                    accentColor: latest.avrOnReserve
                        ? AppTheme.orange(context)
                        : AppTheme.green(context),
                  ),
                ],
                onTap: () => showIosTelemetryTrendSheet(
                  context,
                  boilerHouseId: boilerHouseId,
                  nodeKey: 'pipe_makeup',
                  title: 'Подпитка и электроснабжение',
                  boilerHouseAddress: twin.boilerHouseAddress.isNotEmpty
                      ? twin.boilerHouseAddress
                      : initialTitle,
                  initialLatest: latest,
                  initialConfig: twin.config,
                ),
              ),
              const SizedBox(height: 14),
            ],

            _RecentEventsCard(
              events: twin.recentEvents,
              activeCount: twin.activeEvents.length,
              canAck: canWrite || canCreateIncident,
              canCreateIncident: canCreateIncident,
              onAck: (ev) => notifier.acknowledgeEvent(ev.id),
              onCreateOrOpenIncident: (ev) =>
                  _handleEventIncidentAction(context, notifier, ev),
            ),
          ],
        );
    }
  }

  Color _supplyTempColor(
    BuildContext context,
    BoilerTelemetryLatestModel latest,
    BoilerTelemetryConfigModel cfg,
  ) {
    if (latest.supplyTempC != null && latest.supplyTempTargetC != null) {
      final dev = (latest.supplyTempC! - latest.supplyTempTargetC!).abs();
      if (dev > cfg.tempDeviationWarnC) return AppTheme.red(context);
    }
    return AppTheme.red(context);
  }

  Future<void> _handleEventIncidentAction(
    BuildContext context,
    BoilerDigitalTwinNotifier notifier,
    BoilerTelemetryEventModel ev,
  ) async {
    if (ev.linkedIncidentId != null) {
      widget.onOpenIncidentById?.call(ev.linkedIncidentId!);
      return;
    }
    final incId = await notifier.createIncidentFromEvent(ev.id);
    if (!context.mounted) return;
    if (incId != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Создан инцидент #$incId по событию телеметрии')),
      );
      widget.onOpenIncidentById?.call(incId);
    }
  }

  void _showScenarioSheet(
    BuildContext context,
    BoilerDigitalTwinState state,
    BoilerDigitalTwinNotifier notifier,
  ) {
    final activeCode = state.twin?.config.activeScenarioCode;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      constraints: const BoxConstraints(maxWidth: 560),
      builder: (ctx) {
        final theme = Theme.of(ctx);
        final onSurface = theme.colorScheme.onSurface;
        return Container(
          decoration: BoxDecoration(
            color: theme.scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(AppTheme.sheetCornerRadius),
            ),
          ),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 38,
                      height: 4,
                      decoration: BoxDecoration(
                        color: onSurface.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'Тренажёр сценариев телеметрии',
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Запускает физическую модель котельной с живой трансляцией WebSocket и ретро-трендом.',
                    style: TextStyle(fontSize: 12, color: onSurface.withValues(alpha: 0.65)),
                  ),
                  const SizedBox(height: 12),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final sc in state.scenarios)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 7),
                            child: IosGlassCard(
                              borderRadius: 15,
                              tintColor: activeCode == sc.code
                                  ? AppTheme.accent(ctx)
                                  : (sc.severity == 'critical' ? AppTheme.red(ctx) : null),
                              onTap: () {
                                HapticFeedback.selectionClick();
                                Navigator.of(ctx).pop();
                                notifier.startScenario(sc.code, seedHistory: true, autoTick: true);
                              },
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                              child: Row(
                                children: [
                                  IosSquircleIcon(
                                    icon: sc.code == 'normal'
                                        ? Icons.check_circle_outline_rounded
                                        : Icons.bolt_rounded,
                                    color: sc.severity == 'critical'
                                        ? AppTheme.red(ctx)
                                        : (sc.severity == 'warning'
                                            ? AppTheme.orange(ctx)
                                            : AppTheme.green(ctx)),
                                    size: 32,
                                    soft: true,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          sc.title,
                                          style: const TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                        Text(
                                          sc.subtitle,
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            color: onSurface.withValues(alpha: 0.65),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (activeCode == sc.code)
                                    Icon(Icons.check_rounded, color: AppTheme.accent(ctx), size: 20),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (activeCode != null) ...[
                    const SizedBox(height: 6),
                    OutlinedButton.icon(
                      onPressed: () {
                        Navigator.of(ctx).pop();
                        notifier.stopScenario();
                      },
                      icon: const Icon(Icons.stop_circle_outlined, size: 18),
                      label: const Text('Остановить тренажёр'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _StatusAndScenarioBar extends StatelessWidget {
  final BoilerDigitalTwinModel twin;
  final BoilerTelemetryLatestModel latest;
  final List<TelemetryScenarioInfo> scenarios;
  final Color statusColor;
  final bool autoTick;
  final bool canWrite;
  final VoidCallback onToggleAutoTick;
  final VoidCallback onStopScenario;

  const _StatusAndScenarioBar({
    required this.twin,
    required this.latest,
    required this.scenarios,
    required this.statusColor,
    required this.autoTick,
    required this.canWrite,
    required this.onToggleAutoTick,
    required this.onStopScenario,
  });

  String _scenarioTitle(String code) {
    for (final s in scenarios) {
      if (s.code == code) return s.title;
    }
    return code;
  }

  @override
  Widget build(BuildContext context) {
    final activeScenario = twin.config.activeScenarioCode;
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        IosStatusPill(
          showDot: true,
          color: statusColor,
          label: latest.statusHeadline ?? 'Работает штатно',
        ),
        if (activeScenario != null && activeScenario.isNotEmpty)
          IosGlassCard(
            borderRadius: 14,
            tintColor: AppTheme.orange(context),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.science_rounded, size: 14, color: AppTheme.orange(context)),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    'Сценарий: ${_scenarioTitle(activeScenario)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                  ),
                ),
                if (canWrite) ...[
                  const SizedBox(width: 6),
                  InkWell(
                    onTap: onToggleAutoTick,
                    child: Icon(
                      autoTick ? Icons.pause_circle_outline : Icons.play_circle_outline,
                      size: 17,
                      color: AppTheme.accent(context),
                    ),
                  ),
                  const SizedBox(width: 4),
                  InkWell(
                    onTap: onStopScenario,
                    child: Icon(Icons.close_rounded, size: 16, color: AppTheme.red(context)),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}

class _TopKpiCardsRow extends StatelessWidget {
  final BoilerDigitalTwinModel twin;
  final BoilerTelemetryLatestModel latest;
  final bool isCompact;
  final void Function(String? nodeKey, String title) onOpenTrend;

  const _TopKpiCardsRow({
    required this.twin,
    required this.latest,
    required this.isCompact,
    required this.onOpenTrend,
  });

  @override
  Widget build(BuildContext context) {
    final housesLoad = (twin.equipmentSummary['houses_total_heat_load_gcal_h'] as num?)?.toDouble();
    final pct = (latest.installedPowerPct ?? 0).clamp(0.0, 100.0) / 100.0;
    final eff = latest.efficiencyPct;
    final targetEff = twin.config.targetEfficiencyPct;
    final effRatio = ((eff ?? 0) / 100.0).clamp(0.0, 1.0);

    final powerCard = _KpiGlassTile(
      key: const ValueKey('twin_kpi_power'),
      icon: Icons.waves_rounded,
      iconColor: const Color(0xFF0D9488),
      label: 'МОЩНОСТЬ',
      value: TelemetryFormat.numRu(latest.thermalPowerGcalH),
      unit: 'Гкал/ч',
      valueColor: latest.overallStatus == 'critical' ? AppTheme.red(context) : null,
      subtitle: latest.installedPowerPct != null
          ? '${TelemetryFormat.numRu(latest.installedPowerPct, decimals: 0)}% установленной'
              '${housesLoad != null && housesLoad > 0 ? ' • дома ${TelemetryFormat.numRu(housesLoad)} Гкал/ч' : ''}'
          : (housesLoad != null && housesLoad > 0
              ? 'Нагрузка домов: ${TelemetryFormat.numRu(housesLoad)} Гкал/ч'
              : 'Фактическая выработка'),
      progress: latest.installedPowerPct != null ? pct : null,
      progressColor: latest.overallStatus == 'critical'
          ? AppTheme.red(context)
          : const Color(0xFF0D9488),
      onTap: () => onOpenTrend(null, 'Мощность котельной'),
    );

    final effCard = _KpiGlassTile(
      key: const ValueKey('twin_kpi_efficiency'),
      icon: Icons.donut_large_rounded,
      iconColor: const Color(0xFF0D9488),
      label: 'КПД',
      value: eff != null ? '${TelemetryFormat.numRu(eff)}%' : '—',
      unit: '',
      valueColor: (eff != null && eff < targetEff - 5) ? AppTheme.red(context) : AppTheme.green(context),
      subtitle: 'цель ≥ ${targetEff.toStringAsFixed(0)}%',
      progress: eff != null ? effRatio : null,
      progressColor: (eff != null && eff < targetEff - 5)
          ? AppTheme.orange(context)
          : const Color(0xFF0D9488),
      onTap: () => onOpenTrend(null, 'КПД котельной'),
    );

    final tempCard = _KpiGlassTile(
      key: const ValueKey('twin_kpi_outdoor'),
      icon: Icons.ac_unit_rounded,
      iconColor: AppTheme.accent(context),
      label: 'НАРУЖНАЯ ТЕМПЕРАТУРА',
      value: TelemetryFormat.signedTemp(latest.outdoorTempC),
      unit: '',
      valueColor: AppTheme.accent(context),
      subtitle: latest.supplyTempTargetC != null
          ? 'График ${twin.config.tempCurveLabel} → ${TelemetryFormat.numRu(latest.supplyTempTargetC)}°C'
          : 'График ${twin.config.tempCurveLabel} °C',
      onTap: () => onOpenTrend('pipe_supply', 'Температурный график'),
    );

    if (isCompact) {
      return Column(
        children: [
          Row(
            children: [
              Expanded(child: powerCard),
              const SizedBox(width: 8),
              Expanded(child: effCard),
            ],
          ),
          const SizedBox(height: 8),
          tempCard,
        ],
      );
    }

    return Row(
      children: [
        Expanded(child: powerCard),
        const SizedBox(width: 10),
        Expanded(child: effCard),
        const SizedBox(width: 10),
        Expanded(child: tempCard),
      ],
    );
  }
}

class _KpiGlassTile extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String label;
  final String value;
  final String unit;
  final Color? valueColor;
  final String subtitle;
  final double? progress;
  final Color? progressColor;
  final VoidCallback? onTap;

  const _KpiGlassTile({
    super.key,
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.value,
    required this.unit,
    this.valueColor,
    required this.subtitle,
    this.progress,
    this.progressColor,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return IosGlassCard(
      onTap: onTap,
      padding: const EdgeInsets.fromLTRB(13, 12, 13, 12),
      borderRadius: 18,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IosSquircleIcon(icon: icon, color: iconColor, size: 28, soft: true),
          const SizedBox(height: 8),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
              color: onSurface.withValues(alpha: 0.55),
            ),
          ),
          const SizedBox(height: 2),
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
                    fontSize: 23,
                    fontWeight: FontWeight.w800,
                    color: valueColor ?? onSurface,
                    letterSpacing: -0.5,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                if (unit.isNotEmpty) ...[
                  const SizedBox(width: 4),
                  Text(
                    unit,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: onSurface.withValues(alpha: 0.62),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              color: onSurface.withValues(alpha: 0.58),
            ),
          ),
          if (progress != null) ...[
            const SizedBox(height: 7),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                minHeight: 4.5,
                value: progress,
                color: progressColor ?? iconColor,
                backgroundColor: onSurface.withValues(alpha: 0.09),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _StripMetric {
  final String value;
  final String caption;
  final Color accentColor;

  const _StripMetric({
    required this.value,
    required this.caption,
    required this.accentColor,
  });
}

class _PipelineStripCard extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String title;
  final List<_StripMetric> metrics;
  final VoidCallback? onTap;

  const _PipelineStripCard({
    super.key,
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.metrics,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return IosGlassCard(
      onTap: onTap,
      borderRadius: 18,
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
      child: Row(
        children: [
          IosSquircleIcon(icon: icon, color: iconColor, size: 34, soft: true),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.5,
                    color: onSurface.withValues(alpha: 0.52),
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    for (int i = 0; i < metrics.length; i++) ...[
                      if (i > 0) const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                metrics[i].value,
                                style: TextStyle(
                                  fontSize: 21,
                                  fontWeight: FontWeight.w800,
                                  color: metrics[i].accentColor,
                                  letterSpacing: -0.4,
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              ),
                            ),
                            Text(
                              metrics[i].caption,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10.8,
                                color: onSurface.withValues(alpha: 0.58),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          Icon(
            Icons.chevron_right_rounded,
            size: 18,
            color: onSurface.withValues(alpha: 0.35),
          ),
        ],
      ),
    );
  }
}

class _RecentEventsCard extends StatefulWidget {
  final List<BoilerTelemetryEventModel> events;
  final int activeCount;
  final bool canAck;
  final bool canCreateIncident;
  final void Function(BoilerTelemetryEventModel ev) onAck;
  final void Function(BoilerTelemetryEventModel ev) onCreateOrOpenIncident;

  const _RecentEventsCard({
    required this.events,
    required this.activeCount,
    required this.canAck,
    required this.canCreateIncident,
    required this.onAck,
    required this.onCreateOrOpenIncident,
  });

  @override
  State<_RecentEventsCard> createState() => _RecentEventsCardState();
}

class _RecentEventsCardState extends State<_RecentEventsCard> {
  bool _showAll = false;

  String _hhmm(DateTime dt) {
    final l = dt.toLocal();
    return '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final shown = _showAll ? widget.events : widget.events.take(5).toList();

    return IosGlassCard(
      key: const ValueKey('twin_recent_events_card'),
      borderRadius: 18,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Text(
                      'Последние события',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                    ),
                    Text(
                      'Активные: ${widget.activeCount} · всего ${widget.events.length}',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: widget.activeCount > 0
                            ? AppTheme.red(context)
                            : onSurface.withValues(alpha: 0.58),
                      ),
                    ),
                  ],
                ),
              ),
              if (widget.events.length > 5)
                TextButton(
                  onPressed: () => setState(() => _showAll = !_showAll),
                  child: Text(_showAll ? 'Свернуть' : 'Все события'),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (shown.isEmpty)
            Text(
              'Нештатных событий не зафиксировано — все параметры в пределах уставок.',
              style: TextStyle(fontSize: 12.5, color: onSurface.withValues(alpha: 0.6)),
            )
          else
            for (final ev in shown) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: (ev.isActive
                          ? (ev.severity == 'critical'
                              ? AppTheme.red(context)
                              : AppTheme.orange(context))
                          : onSurface)
                      .withValues(alpha: ev.isActive ? (isDark ? 0.16 : 0.08) : 0.04),
                  borderRadius: BorderRadius.circular(13),
                  border: Border.all(
                    color: (ev.isActive
                            ? (ev.severity == 'critical'
                                ? AppTheme.red(context)
                                : AppTheme.orange(context))
                            : onSurface)
                        .withValues(alpha: ev.isActive ? 0.28 : 0.08),
                    width: 0.8,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _hhmm(ev.triggeredAt),
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: onSurface.withValues(alpha: 0.55),
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        const SizedBox(width: 7),
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: ev.isActive
                                  ? (ev.severity == 'critical'
                                      ? AppTheme.red(context)
                                      : AppTheme.orange(context))
                                  : AppTheme.green(context),
                            ),
                          ),
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            ev.description != null && ev.description!.isNotEmpty
                                ? '${ev.title} — ${ev.description}'
                                : ev.title,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: onSurface,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          ev.status == 'active'
                              ? 'активна'
                              : (ev.status == 'acknowledged' ? 'принята' : 'устранена'),
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: ev.status == 'active'
                                ? AppTheme.red(context)
                                : (ev.status == 'acknowledged'
                                    ? AppTheme.orange(context)
                                    : AppTheme.green(context)),
                          ),
                        ),
                      ],
                    ),
                    if (ev.recommendation != null && ev.recommendation!.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        'Рекомендация: ${ev.recommendation}',
                        style: TextStyle(
                          fontSize: 11.8,
                          fontWeight: FontWeight.w600,
                          color: ev.isActive
                              ? (ev.severity == 'critical'
                                  ? AppTheme.red(context)
                                  : AppTheme.orange(context))
                              : onSurface.withValues(alpha: 0.7),
                        ),
                      ),
                    ],
                    if (ev.isActive && (widget.canAck || widget.canCreateIncident)) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          if (widget.canAck && ev.status == 'active' && ev.id > 0 && ev.source != 'incident')
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              onPressed: () => widget.onAck(ev),
                              icon: const Icon(Icons.done_rounded, size: 15),
                              label: const Text('Принять', style: TextStyle(fontSize: 12)),
                            ),
                          if (widget.canCreateIncident)
                            FilledButton.tonalIcon(
                              style: FilledButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              onPressed: () => widget.onCreateOrOpenIncident(ev),
                              icon: Icon(
                                ev.linkedIncidentId != null
                                    ? Icons.open_in_new_rounded
                                    : Icons.add_alert_rounded,
                                size: 15,
                              ),
                              label: Text(
                                ev.linkedIncidentId != null
                                    ? 'Инцидент #${ev.linkedIncidentId}'
                                    : 'Создать инцидент',
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
        ],
      ),
    );
  }
}
