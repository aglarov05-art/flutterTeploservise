/// Полноэкранный «Цифровой двойник котельной и Онлайн-телеметрия» в стиле **iOS 27.2.1 Liquid Glass**.
///
/// 7-раздельная адаптивная оболочка (Mobile 375px / Tablet / Web / macOS / Windows):
/// - Навигация `← Назад`, адрес котельной, LIVE-индикатор, тренажёр сценариев (24 ч / 7 д), KPI пилота, `⚙`;
/// - Боковая стеклянная панель (`>= 960px`) / капсульная лента (`< 960px`) с сохранением скролла и состояния;
/// - «Обзор»: однооконная компоновка (Слайд 6 PDF) — 3D-разрез + боковая живая панель KPI на Desktop,
///   компактные KPI-карточки и контурные полосы на Mobile/Tablet;
/// - «Оборудование», «Параметры и тренды», «Журнал», «Эффективность», «Обслуживание», «Заявки».
///
/// 0 `dart:io`, 100% Web-совместим.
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
import '../widgets/boiler_house/digital_twin/twin_training_network.dart';
import '../widgets/equipment/equipment_unit_detail_sheet.dart';
import '../widgets/ios_ui.dart';
import 'boiler_houses_comparison_screen.dart';
import 'digital_twin_pilot_kpi_screen.dart';
import 'incident_detail_screen.dart';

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
  late final Set<TwinSection> _visitedSections;
  String? _focusedTrendNodeKey;
  String _focusedTrendTitle = 'Параметры котельной';

  @override
  void initState() {
    super.initState();
    _activeSection = widget.initialSection;
    _visitedSections = <TwinSection>{widget.initialSection};
  }

  void _selectSection(TwinSection section) {
    if (_activeSection == section) return;
    setState(() {
      _activeSection = section;
      _visitedSections.add(section);
    });
  }

  void _openParamsForNode(String? nodeKey, String title) {
    setState(() {
      _focusedTrendNodeKey = nodeKey;
      _focusedTrendTitle = title;
      _activeSection = TwinSection.params;
      _visitedSections.add(TwinSection.params);
    });
  }

  void _openIncident(int incidentId) {
    if (widget.onOpenIncidentById != null) {
      widget.onOpenIncidentById!(incidentId);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => IncidentDetailScreen(incidentId: incidentId),
      ),
    );
  }

  void _openComparison() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BoilerHousesComparisonScreen(
          onSelectBoilerHouse: (item) {
            if (item.boilerHouseId == widget.boilerHouseId) {
              Navigator.of(context).pop();
              return;
            }
            Navigator.of(context).pushReplacement(
              MaterialPageRoute<void>(
                builder: (_) => BoilerDigitalTwinScreen(
                  boilerHouseId: item.boilerHouseId,
                  initialTitle: item.address,
                  onOpenIncidentById: widget.onOpenIncidentById,
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  void _openPilotKpi() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DigitalTwinPilotKpiScreen(
          onOpenBoilerHouse: (bhId, addr) {
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => BoilerDigitalTwinScreen(
                  boilerHouseId: bhId,
                  initialTitle: addr,
                  onOpenIncidentById: widget.onOpenIncidentById,
                ),
              ),
            );
          },
        ),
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
    final sidebarWidth = screenW >= 1280 ? 240.0 : 212.0;
    final useSingleWindowOverview = screenW >= 1120;
    final hPad = AppTheme.pageHorizontalPadding(screenW);

    final status = latest?.overallStatus;
    final statusColor = switch (status) {
      'critical' || 'alarm' || 'warning' => TelemetryFormat.statusColor(status!, brightness),
      _ when twin?.activeEvents.isNotEmpty == true => AppTheme.orange(context),
      _ when latest?.isOnline == true && status != 'offline' => AppTheme.accent(context),
      _ => TelemetryFormat.statusColor('offline', brightness),
    };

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

    // Горячие клавиши Desktop/Web: Alt+1..7 / Cmd+1..7 — переключение разделов
    final Map<ShortcutActivator, VoidCallback> shortcuts = {
      for (int i = 0; i < TwinSection.values.length; i++) ...{
        SingleActivator(
          LogicalKeyboardKey(LogicalKeyboardKey.digit1.keyId + i),
          alt: true,
        ): () => _selectSection(TwinSection.values[i]),
        SingleActivator(
          LogicalKeyboardKey(LogicalKeyboardKey.digit1.keyId + i),
          meta: true,
        ): () => _selectSection(TwinSection.values[i]),
      },
    };

    return CallbackShortcuts(
      bindings: shortcuts,
      child: Focus(
        autofocus: false,
        child: Scaffold(
          key: const ValueKey('boiler_digital_twin_screen'),
          backgroundColor: theme.scaffoldBackgroundColor,
          body: IosAmbientBackdrop(
            child: SafeArea(
              child: Column(
                children: [
                  // ── Верхний стеклянный iOS 27.2.1 бар ──
                  Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 6),
                    child: Row(
                      children: [
                        IosMapLiquidGlass(
                          borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
                          inkWellKey: const ValueKey('twin_back_to_map_btn'),
                          onTap: () => Navigator.of(context).pop(),
                          child: Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: isCompact ? 10 : 12,
                              vertical: 7.5,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.arrow_back_ios_new_rounded,
                                  size: 14,
                                  color: onSurface,
                                ),
                                if (!isCompact) ...[
                                  const SizedBox(width: 4),
                                  Text(
                                    'Назад',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: onSurface,
                                    ),
                                  ),
                                ],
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
                                twin?.boilerHouseAddress ??
                                    initialTitle ??
                                    'Котельная #$boilerHouseId',
                                softWrap: true,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontSize: isCompact ? 13.0 : 14.0,
                                  height: 1.18,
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
                                          ? '${latest.source == 'passport' ? 'Паспорт и инциденты' : latest.sourceLabel} · Цифровой двойник'
                                          : 'Технологическая схема',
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
                        if (twin != null && !isCompact) ...[
                          if (canWrite) ...[
                            const SizedBox(width: 6),
                            Tooltip(
                              message: 'Сценарии телеметрии (тренажёр)',
                              child: IosMapLiquidGlass(
                                borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
                                inkWellKey: const ValueKey('twin_scenario_picker_btn'),
                                tint: twin.config.activeScenarioCode != null
                                    ? AppTheme.orange(context)
                                    : null,
                                onTap: () => _showScenarioSheet(context, state, notifier),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.play_circle_outline_rounded,
                                        size: 16.5,
                                        color: twin.config.activeScenarioCode != null
                                            ? AppTheme.orange(context)
                                            : onSurface,
                                      ),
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
                                  ),
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(width: 6),
                          Tooltip(
                            message: 'Эффекты и KPI пилота',
                            child: IosMapLiquidGlass(
                              borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
                              inkWellKey: const ValueKey('twin_pilot_kpi_btn'),
                              onTap: _openPilotKpi,
                              child: Padding(
                                padding: const EdgeInsets.all(7.5),
                                child: Icon(
                                  Icons.analytics_outlined,
                                  size: 17.5,
                                  color: onSurface,
                                ),
                              ),
                            ),
                          ),
                          if (canWrite) ...[
                            const SizedBox(width: 6),
                            Tooltip(
                              message: 'Настройки датчиков, графика, дооснащения и замера смены',
                              child: IosMapLiquidGlass(
                                borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
                                inkWellKey: const ValueKey('twin_settings_btn'),
                                onTap: () => showTelemetrySettingsSheet(
                                  context,
                                  boilerHouseId: boilerHouseId,
                                  twin: twin,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.all(7.5),
                                  child: Icon(Icons.tune_rounded, size: 17.5, color: onSurface),
                                ),
                              ),
                            ),
                          ],
                        ] else if (twin != null && isCompact) ...[
                          // На узких мобильных (375px): компактное iOS-меню без сжатия заголовка
                          if (canWrite) ...[
                            const SizedBox(width: 5),
                            IosMapLiquidGlass(
                              borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
                              inkWellKey: const ValueKey('twin_scenario_picker_btn'),
                              tint: twin.config.activeScenarioCode != null
                                  ? AppTheme.orange(context)
                                  : null,
                              onTap: () => _showScenarioSheet(context, state, notifier),
                              child: Padding(
                                padding: const EdgeInsets.all(7.5),
                                child: Icon(
                                  Icons.play_circle_outline_rounded,
                                  size: 17,
                                  color: twin.config.activeScenarioCode != null
                                      ? AppTheme.orange(context)
                                      : onSurface,
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(width: 5),
                          IosCirclePopupMenuButton<String>(
                            icon: Icons.more_horiz_rounded,
                            tooltip: 'Действия котельной',
                            size: 34,
                            iconSize: 18,
                            onSelected: (action) {
                              if (action == 'kpi') {
                                _openPilotKpi();
                              } else if (action == 'comparison') {
                                _openComparison();
                              } else if (action == 'settings') {
                                showTelemetrySettingsSheet(
                                  context,
                                  boilerHouseId: boilerHouseId,
                                  twin: twin,
                                );
                              }
                            },
                            itemBuilder: (ctx) => [
                              const PopupMenuItem(
                                value: 'comparison',
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(Icons.compare_arrows_rounded, size: 19),
                                  title: Text('Сравнение котельных'),
                                ),
                              ),
                              const PopupMenuItem(
                                value: 'kpi',
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(Icons.analytics_outlined, size: 19),
                                  title: Text('Эффекты и KPI пилота'),
                                ),
                              ),
                              if (canWrite)
                                const PopupMenuItem(
                                  value: 'settings',
                                  child: ListTile(
                                    dense: true,
                                    contentPadding: EdgeInsets.zero,
                                    leading: Icon(Icons.tune_rounded, size: 19),
                                    title: Text('Настройки и дооснащение'),
                                  ),
                                ),
                            ],
                          ),
                        ],
                        const SizedBox(width: 6),
                        IosMapLiquidGlass(
                          borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
                          onTap: () => notifier.refresh(),
                          child: Padding(
                            padding: const EdgeInsets.all(7.5),
                            child: state.isSubmitting
                                ? const SizedBox(
                                    width: 17,
                                    height: 17,
                                    child: CircularProgressIndicator(strokeWidth: 2),
                                  )
                                : Icon(Icons.refresh_rounded, size: 17.5, color: onSurface),
                          ),
                        ),
                      ],
                    ),
                  ),

                  // Неблокирующий стеклянный баннер ошибки (если обновление/действие не прошло)
                  if (state.errorMessage != null && twin != null)
                    Padding(
                      padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 6),
                      child: IosGlassCard(
                        borderRadius: 14,
                        tintColor: AppTheme.red(context),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        child: Row(
                          children: [
                            Icon(
                              Icons.error_outline_rounded,
                              size: 16,
                              color: AppTheme.red(context),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                state.errorMessage!,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                              ),
                            ),
                            IconButton(
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                              icon: const Icon(Icons.close_rounded, size: 16),
                              onPressed: notifier.clearError,
                            ),
                          ],
                        ),
                      ),
                    ),

                  // Капсульная полоса 7 разделов для Mobile / Tablet (< 960px)
                  if (!showDesktopSidebar && twin != null)
                    TwinCompactNavBar(
                      active: _activeSection,
                      activeAlertsCount: twin.activeEvents.length,
                      activeIncidentsCount: twin.activeIncidentsCount,
                      onSelect: _selectSection,
                      onOpenComparison: _openComparison,
                    ),

                  // ── Основная рабочая область (сайдбар на Desktop + IndexedStack с сохранением состояния) ──
                  Expanded(
                    child: state.isLoading && twin == null
                        ? const Center(child: CircularProgressIndicator(strokeWidth: 2.2))
                        : twin == null || latest == null
                            ? IosEmptyState(
                                icon: Icons.sensors_off_rounded,
                                iconColor: AppTheme.orange(context),
                                title: 'Нет данных по котельной',
                                subtitle: state.errorMessage ??
                                    'Не удалось получить состояние цифрового двойника.',
                                action: FilledButton.icon(
                                  onPressed: notifier.refresh,
                                  icon: const Icon(Icons.refresh_rounded, size: 18),
                                  label: const Text('Повторить'),
                                ),
                              )
                            : Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (showDesktopSidebar)
                                    TwinNavigationRail(
                                      active: _activeSection,
                                      width: sidebarWidth,
                                      activeAlertsCount: twin.activeEvents.length,
                                      activeIncidentsCount: twin.activeIncidentsCount,
                                      onSelect: _selectSection,
                                      onOpenComparison: _openComparison,
                                      onOpenPilotKpi: _openPilotKpi,
                                    ),
                                  Expanded(
                                    child: IndexedStack(
                                      index: TwinSection.values.indexOf(_activeSection),
                                      children: [
                                        for (final sec in TwinSection.values)
                                          TickerMode(
                                            enabled: sec == _activeSection,
                                            child: _visitedSections.contains(sec)
                                                ? _buildSectionViewport(
                                                    section: sec,
                                                    context: context,
                                                    twin: twin,
                                                    latest: latest,
                                                    state: state,
                                                    notifier: notifier,
                                                    statusColor: statusColor,
                                                    canWrite: canWrite,
                                                    canCreateIncident: canCreateIncident,
                                                    isCompact: isCompact,
                                                    useSingleWindowOverview:
                                                        useSingleWindowOverview,
                                                    hPad: hPad,
                                                    openUnitObject: openUnitObject,
                                                  )
                                                : const SizedBox.shrink(),
                                          ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSectionViewport({
    required TwinSection section,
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
    required double hPad,
    required ValueChanged<UnitTelemetryModel> openUnitObject,
  }) {
    final boilerHouseId = widget.boilerHouseId;
    final initialTitle = widget.initialTitle;

    if (section == TwinSection.params) {
      return Padding(
        padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 0),
        child: IosTelemetryTrendSheet(
          key: const ValueKey('twin_embedded_params_tab'),
          boilerHouseId: boilerHouseId,
          nodeKey: _focusedTrendNodeKey,
          title: _focusedTrendTitle,
          boilerHouseAddress: twin.boilerHouseAddress.isNotEmpty
              ? twin.boilerHouseAddress
              : initialTitle,
          initialLatest: latest,
          initialConfig: twin.config,
          embedded: true,
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: notifier.refresh,
      child: SingleChildScrollView(
        key: PageStorageKey<String>('twin_scroll_${section.name}'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 28),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1520),
            child: _buildScrollableSectionBody(
              section: section,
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
    );
  }

  Widget _buildScrollableSectionBody({
    required TwinSection section,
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
    final bhAddress = twin.boilerHouseAddress.isNotEmpty
        ? twin.boilerHouseAddress
        : (initialTitle ?? 'Котельная #$boilerHouseId');

    switch (section) {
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
          key: ValueKey((boilerHouseId, twin.config.activeScenarioCode)),
          boilerHouseId: boilerHouseId,
          boilerHouseAddress: bhAddress,
          fallbackEvents: twin.recentEvents,
          canAck: canWrite || canCreateIncident,
          canCreateIncident: canCreateIncident,
          onChanged: notifier.refresh,
          visible: _activeSection == TwinSection.journal,
          onCreateOrOpenIncident: (ev) =>
              _handleEventIncidentAction(context, notifier, ev),
        );
      case TwinSection.efficiency:
        return TwinEfficiencyTab(
          key: ValueKey((boilerHouseId, twin.config.activeScenarioCode)),
          boilerHouseId: boilerHouseId,
          boilerHouseAddress: bhAddress,
          canWrite: canWrite,
          onOpenTrends: () => _selectSection(TwinSection.params),
        );
      case TwinSection.maintenance:
        return TwinMaintenanceTab(
          boilerHouseId: boilerHouseId,
          canWrite: canWrite,
        );
      case TwinSection.appeals:
        return TwinAppealsTab(
          visible: _activeSection == TwinSection.appeals,
          boilerHouseId: boilerHouseId,
          canWrite: canWrite || canCreateIncident,
          onOpenIncidentById: _openIncident,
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
                  const SizedBox(width: 14),
                  Expanded(
                    flex: 7,
                    child: TwinDesktopSummaryPanel(
                      twin: twin,
                      latest: latest,
                      autoTick: state.simulatorAutoTick,
                      onOpenParamsTab: () => _selectSection(TwinSection.params),
                      onOpenNodeTrend: _openParamsForNode,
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
                iconColor: _supplyTempColor(context, latest, twin.config),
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
                    caption:
                        'давление, ${TelemetryFormat.pressureUnitLabel(twin.config.pressureUnit)}',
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
                    caption:
                        'давление, ${TelemetryFormat.pressureUnitLabel(twin.config.pressureUnit)}',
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
                        : switch (latest.gasValveOpen) {
                            true => 'Открыт',
                            false => 'Закрыт',
                            null => '—',
                          },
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
                            : '—'),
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

            if (twin.config.activeScenarioCode != null && latest.source == 'simulator') ...[
              TwinTrainingNetwork(latest: latest),
              const SizedBox(height: 14),
            ],
            _RecentEventsCard(
              events: twin.recentEvents.isEmpty ? twin.activeEvents : twin.recentEvents,
              activeCount: twin.activeEvents.length,
              canAck: canWrite || canCreateIncident,
              canCreateIncident: canCreateIncident,
              onAck: (ev) => notifier.acknowledgeEvent(ev.id),
              onCreateOrOpenIncident: (ev) =>
                  _handleEventIncidentAction(context, notifier, ev),
              onOpenFullJournal: () => _selectSection(TwinSection.journal),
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
      if (dev > cfg.tempDeviationWarnC * 0.7) return AppTheme.orange(context);
    }
    return AppTheme.green(context);
  }

  Future<void> _handleEventIncidentAction(
    BuildContext context,
    BoilerDigitalTwinNotifier notifier,
    BoilerTelemetryEventModel ev,
  ) async {
    if (ev.linkedIncidentId != null) {
      _openIncident(ev.linkedIncidentId!);
      return;
    }
    if (ev.source == 'simulator') {
      final approved = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Создать реальный инцидент?'),
          content: Text(
            'Событие «${ev.title}» создано тренажёром. '
            'Инцидент попадёт в рабочий журнал и останется в нём после остановки тренажёра.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Создать инцидент'),
            ),
          ],
        ),
      );
      if (!context.mounted || approved != true) return;
    }
    final incId = await notifier.createIncidentFromEvent(
      ev.id,
      eventBoilerHouseId: ev.boilerHouseId,
    );
    if (!context.mounted) return;
    if (incId != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Создан инцидент #$incId по событию телеметрии')),
      );
      _openIncident(incId);
    }
  }

  void _showScenarioSheet(
    BuildContext context,
    BoilerDigitalTwinState state,
    BoilerDigitalTwinNotifier notifier,
  ) {
    final activeCode = state.twin?.config.activeScenarioCode;
    int diurnalDays = 1;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      constraints: const BoxConstraints(maxWidth: 580),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            final theme = Theme.of(ctx);
            final onSurface = theme.colorScheme.onSurface;
            return Container(
              decoration: BoxDecoration(
                color: theme.scaffoldBackgroundColor,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(AppTheme.sheetCornerRadius),
                ),
                border: Border.all(color: AppTheme.glassBorder(ctx), width: 0.8),
              ),
              clipBehavior: Clip.antiAlias,
              child: SafeArea(
                top: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const IosSheetHeader(
                      title: 'Тренажёр сценариев',
                      subtitle: 'Физическая модель котельной · WebSocket 5 с + ретро-тренд',
                      icon: Icons.science_rounded,
                      iconColor: AppTheme.warningOrangeLight,
                    ),
                    Flexible(
                      child: ListView(
                        shrinkWrap: true,
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                        children: [
                          // Выбор глубины суточного хода (24 ч / 7 д)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    'Глубина истории для суточного хода:',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: onSurface.withValues(alpha: 0.7),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                SizedBox(
                                  width: 146,
                                  child: IosSegmentedControl<int>(
                                    segments: const {1: '24 ч', 7: '7 дн'},
                                    selected: diurnalDays,
                                    onChanged: (v) => setModalState(() => diurnalDays = v),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          for (final sc in state.scenarios)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: IosGlassCard(
                                borderRadius: 16,
                                tintColor: activeCode == sc.code
                                    ? AppTheme.accent(ctx)
                                    : (sc.severity == 'critical' ? AppTheme.red(ctx) : null),
                                onTap: () {
                                  HapticFeedback.selectionClick();
                                  Navigator.of(ctx).pop();
                                  notifier.startScenario(
                                    sc.code,
                                    seedHistory: true,
                                    seedDays: sc.code == 'diurnal_cycle' ? diurnalDays : 1,
                                    autoTick: true,
                                  );
                                },
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                child: Row(
                                  children: [
                                    IosSquircleIcon(
                                      icon: sc.code == 'normal'
                                          ? Icons.check_circle_outline_rounded
                                          : (sc.code == 'diurnal_cycle'
                                              ? Icons.wb_twilight_rounded
                                              : Icons.bolt_rounded),
                                      color: sc.severity == 'critical'
                                          ? AppTheme.red(ctx)
                                          : (sc.severity == 'warning'
                                              ? AppTheme.orange(ctx)
                                              : (sc.code == 'diurnal_cycle'
                                                  ? AppTheme.accent(ctx)
                                                  : AppTheme.green(ctx))),
                                      size: 34,
                                      soft: activeCode != sc.code,
                                    ),
                                    const SizedBox(width: 11),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            sc.title,
                                            style: const TextStyle(
                                              fontSize: 13.8,
                                              fontWeight: FontWeight.w700,
                                              letterSpacing: -0.15,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            sc.subtitle,
                                            style: TextStyle(
                                              fontSize: 11.8,
                                              color: onSurface.withValues(alpha: 0.65),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (activeCode == sc.code)
                                      Icon(
                                        Icons.check_circle_rounded,
                                        color: AppTheme.accent(ctx),
                                        size: 20,
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          if (activeCode != null) ...[
                            const SizedBox(height: 4),
                            OutlinedButton.icon(
                              onPressed: () {
                                Navigator.of(ctx).pop();
                                notifier.stopScenario();
                              },
                              icon: const Icon(Icons.stop_circle_outlined, size: 18),
                              label: const Text('Остановить тренажёр и вернуться к реальным данным'),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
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

  String get _headline {
    final status = latest.overallStatus;
    if (status == 'critical' || status == 'alarm' || status == 'warning') {
      return latest.statusHeadline ?? (status == 'warning' ? 'Внимание' : 'Авария');
    }
    if (twin.activeEvents.isNotEmpty) return 'Активных событий: ${twin.activeEvents.length}';
    if (latest.source == 'passport') return 'Паспорт · нет онлайн-измерений';
    if (latest.source == 'manual_shift') return 'Данные сменного замера';
    if (latest.source == 'simulator') return 'Данные тренажёра';
    if (!latest.isOnline || status == 'offline') return 'Нет связи с контроллером';
    final hasReadings = latest.supplyTempC != null || latest.returnTempC != null ||
        latest.thermalPowerGcalH != null || latest.efficiencyPct != null;
    if (hasReadings && latest.statusHeadline?.isNotEmpty == true) return latest.statusHeadline!;
    return 'Контроллер на связи';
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
          label: _headline,
        ),
        if (activeScenario != null && activeScenario.isNotEmpty)
          IosGlassCard(
            borderRadius: AppTheme.pillCornerRadius,
            tintColor: AppTheme.orange(context),
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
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
                  Tooltip(
                    message: autoTick ? 'Пауза 5-сек обновления' : 'Возобновить 5-сек цикл',
                    child: InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: onToggleAutoTick,
                      child: Icon(
                        autoTick ? Icons.pause_circle_outline : Icons.play_circle_outline,
                        size: 17,
                        color: AppTheme.accent(context),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Tooltip(
                    message: 'Остановить тренажёр',
                    child: InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: onStopScenario,
                      child: Icon(Icons.close_rounded, size: 16, color: AppTheme.red(context)),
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
      valueColor: (eff != null && eff < targetEff - 5)
          ? AppTheme.red(context)
          : AppTheme.green(context),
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
      borderRadius: AppTheme.cardCornerRadius,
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
      borderRadius: AppTheme.cardCornerRadius,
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
                                  fontSize: 20,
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
  final VoidCallback onOpenFullJournal;

  const _RecentEventsCard({
    required this.events,
    required this.activeCount,
    required this.canAck,
    required this.canCreateIncident,
    required this.onAck,
    required this.onCreateOrOpenIncident,
    required this.onOpenFullJournal,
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
    final brightness = Theme.of(context).brightness;
    final isDark = brightness == Brightness.dark;
    final shown = _showAll ? widget.events : widget.events.take(5).toList();

    return IosGlassCard(
      key: const ValueKey('twin_recent_events_card'),
      borderRadius: AppTheme.cardCornerRadius,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Text(
                      'Последние события',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                    ),
                    IosStatusPill(
                      label: 'Активные: ${widget.activeCount} · всего ${widget.events.length}',
                      color: widget.activeCount > 0
                          ? AppTheme.red(context)
                          : AppTheme.green(context),
                    ),
                  ],
                ),
              ),
              if (widget.events.length > 5)
                TextButton(
                  onPressed: () => setState(() => _showAll = !_showAll),
                  child: Text(_showAll ? 'Свернуть' : 'Все'),
                ),
              TextButton(
                onPressed: widget.onOpenFullJournal,
                child: const Text('Журнал →'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (shown.isEmpty)
            Text(
              'В журнале пока нет событий.',
              style: TextStyle(fontSize: 12.5, color: onSurface.withValues(alpha: 0.6)),
            )
          else
            for (final ev in shown) ...[
              Builder(
                builder: (_) {
                  final evColor = ev.isActive
                      ? TelemetryFormat.statusColor(ev.severity, brightness)
                      : onSurface;
                  return Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(11),
                    decoration: BoxDecoration(
                      color: evColor.withValues(alpha: ev.isActive ? (isDark ? 0.16 : 0.08) : 0.04),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: evColor.withValues(alpha: ev.isActive ? 0.30 : 0.08),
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
                                  color: ev.isActive ? evColor : AppTheme.green(context),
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
                                  fontSize: 12.6,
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
                                    ? evColor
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
                              color: ev.isActive ? evColor : onSurface.withValues(alpha: 0.7),
                            ),
                          ),
                        ],
                        if (ev.isActive && (widget.canAck || widget.canCreateIncident)) ...[
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              if (widget.canAck &&
                                  ev.status == 'active' &&
                                  ev.id > 0 &&
                                  ev.source != 'incident')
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
                  );
                },
              ),
            ],
        ],
      ),
    );
  }
}
