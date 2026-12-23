import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import '../models/incident_models.dart';
import '../utils/incident_alarm_groups.dart';
import '../widgets/incident_alarm_summary.dart';
import '../models/permission_key.dart';
import '../providers/boiler_digital_twin_provider.dart';
import '../providers/connectivity_provider.dart';
import '../providers/incident_card_settings.dart';
import '../providers/incident_providers.dart';
import '../providers/incident_writes.dart';
import '../providers/map_providers.dart' show isBoilerOnlyIncident;
import '../providers/offline_edit_permission.dart';
import '../repositories/sync_repository.dart';
import '../services/chat_read_service.dart';
import '../services/incident_schedule_manager.dart';
import '../services/incident_service.dart';
import '../services/permission_service.dart';
import '../services/tenant_service.dart';
import '../services/user_service.dart';
import '../utils/app_theme.dart';
import '../utils/offline_write.dart';
import '../widgets/gis_appeals_actions.dart';
import '../widgets/gis_appeal_deadline.dart';
import '../widgets/incident_card.dart';
import '../widgets/incident_card_settings_sheet.dart';
import '../widgets/incident_filter_sheet.dart';
import '../widgets/incident_print_sheet.dart';
import '../widgets/incident_type_picker.dart';
import '../widgets/ios_ui.dart';
import 'boiler_digital_twin_screen.dart';
import 'incident_detail_screen.dart';
import 'incident_form_screen.dart';

class IncidentListScreen extends ConsumerStatefulWidget {
  final int? locationId;
  final String? locationName;
  final int? boilerHouseId;
  final String? boilerHouseName;

  const IncidentListScreen({
    super.key,
    this.locationId,
    this.locationName,
    this.boilerHouseId,
    this.boilerHouseName,
  });

  @override
  ConsumerState<IncidentListScreen> createState() => _IncidentListScreenState();
}

class _IncidentListScreenState extends ConsumerState<IncidentListScreen> {
  final TextEditingController _searchController = TextEditingController();
  final _changingStatus = <int>{};
  final _expandedAlarms = <int>{};
  bool _isRefreshing = false;
  bool _isGisExporting = false;
  int? _scopeLocationId;
  String? _scopeLocationName;
  int? _scopeBoilerHouseId;
  String? _scopeBoilerHouseName;

  @override
  void initState() {
    super.initState();
    _scopeLocationId = widget.locationId;
    _scopeLocationName = widget.locationName;
    _scopeBoilerHouseId = widget.boilerHouseId;
    _scopeBoilerHouseName = widget.boilerHouseName;
    // Синхронизируем поле поиска с глобальным состоянием фильтра,
    // чтобы скрытый запрос не мог оставить журнал пустым при пустом поле.
    _searchController.text = ref.read(incidentFilterProvider).searchQuery;
    Future.microtask(() {
      ref.read(unreadCountsProvider.notifier).fetchAll();
    });
  }

  bool _matchesScope(IncidentResponse inc) {
    if (_scopeLocationId != null) {
      final locId = _scopeLocationId!;
      final inIds = inc.affectedHouseIds?.contains(locId) ?? false;
      final inDetails = inc.affectedHouseDetails
              ?.any((d) => d.savedLocationId == locId) ??
          false;
      if (!inIds && !inDetails) return false;
    }
    if (_scopeBoilerHouseId != null &&
        inc.boilerHouseId != _scopeBoilerHouseId) {
      return false;
    }
    return true;
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _refreshTelemetryCaches([int? boilerHouseId]) {
    try {
      ref.read(incidentVerificationsSummaryProvider.notifier).refresh();
    } catch (_) {}
    try {
      ref.read(telemetryOverviewProvider.notifier).refresh();
    } catch (_) {}
    if (boilerHouseId != null && boilerHouseId > 0) {
      try {
        ref.invalidate(boilerDigitalTwinProvider(boilerHouseId));
      } catch (_) {}
    }
  }

  void _openDigitalTwin(int boilerHouseId, {String? title}) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => BoilerDigitalTwinScreen(
          boilerHouseId: boilerHouseId,
          initialTitle: title,
        ),
      ),
    );
  }

  Future<void> _refresh() async {
    if (_isRefreshing) return;
    setState(() => _isRefreshing = true);
    try {
      if (!ref.read(isOfflineProvider)) {
        try {
          await ref.read(incidentServiceProvider).getAllIncidents();
        } catch (_) {}
        await ref.read(unreadCountsProvider.notifier).fetchAll();
        _refreshTelemetryCaches(_scopeBoilerHouseId);
      }
    } finally {
      if (mounted) setState(() => _isRefreshing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(incidentScheduleManagerProvider);

    final rawViewModelsAsync = ref.watch(incidentViewModelsProvider);
    final hasRso = ref.watch(currentOrganizationFunctionProvider).hasRso;
    final hasScope = _scopeLocationId != null || (hasRso && _scopeBoilerHouseId != null);
    final viewModelsAsync = hasScope
        ? rawViewModelsAsync.whenData(
            (list) => list.where((vm) => _matchesScope(vm.raw)).toList(),
          )
        : rawViewModelsAsync;
    final allUnscopedRaw = ref.watch(allIncidentsProvider).asData?.value ?? const <IncidentResponse>[];
    final allUnscoped = hasRso
        ? allUnscopedRaw
        : allUnscopedRaw.where((inc) => !isBoilerOnlyIncident(inc)).toList();
    final allRaw = hasScope
        ? allUnscoped.where(_matchesScope).toList()
        : allUnscoped;
    final currentUserId = ref.watch(currentUserProvider.select((user) => user.asData?.value.id));
    final filterState = ref.watch(incidentFilterProvider);
    final perms = ref.watch(permissionStateProvider);
    final canCreate = perms.hasPermission(PermissionKey.incidentCreate);
    final canImportGis = perms.hasPermission(PermissionKey.dataImport);
    final canExportGis = perms.hasPermission(PermissionKey.dataExport);

    final hiddenFieldsCount = ref
        .watch(incidentCardSettingsProvider)
        .values
        .where((v) => v == false)
        .length;

    final activeFiltersCount = (filterState.period != IncidentPeriod.allTime ? 1 : 0) +
        (filterState.overdueOnly ? 1 : 0) +
        (hasRso && filterState.stoppedHotWater == true ? 1 : 0) +
        (hasRso && filterState.stoppedHeating == true ? 1 : 0) +
        (hasRso && filterState.telemetryFilter != IncidentTelemetryFilter.all ? 1 : 0);

    // Счётчики по сегментам (M11: разделяем текущие активные и будущие запланированные)
    int activeCount = 0;
    int scheduledCount = 0;
    int myCount = 0;
    int myDoneCount = 0;
    int completedCount = 0;
    for (final inc in allRaw) {
      final isDone = inc.isDoneInJournal;
      if (isDone) {
        completedCount++;
      } else if (inc.isScheduledLocal) {
        scheduledCount++;
      } else {
        activeCount++;
      }
      if (currentUserId != null && inc.assignedTo == currentUserId) {
        myCount++;
        if (isDone) myDoneCount++;
      }
    }

    final screenWidth = MediaQuery.sizeOf(context).width;
    final isWideScreen = screenWidth >= 880;
    final shortWindow = MediaQuery.sizeOf(context).height < 440;
    final createBySearch = canCreate && !isWideScreen && !shortWindow;
    final scopeSubtitle = _scopeLocationName != null
        ? 'Дом: $_scopeLocationName'
        : (hasRso && _scopeBoilerHouseName != null ? 'Котельная: $_scopeBoilerHouseName' : null);

    final title = Text(
      screenWidth < 460 ? 'Инциденты' : 'Журнал инцидентов',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: screenWidth < 380 ? const TextStyle(fontSize: 15) : null,
    );
    return Scaffold(
      appBar: AppBar(
        titleSpacing: screenWidth < 380 ? 2 : null,
        title: scopeSubtitle != null
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  title,
                  Text(
                    scopeSubtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: Theme.of(context).colorScheme.onSurface.withAlpha(145),
                    ),
                  ),
                ],
              )
            : title,
        actions: [
          if ((canImportGis || canExportGis) && isWideScreen) ...[
            GisAppealsExchangeBar(
              canImport: canImportGis,
              canExport: canExportGis,
              isExporting: _isGisExporting,
              compact: true,
              onImport: _importGisAppeals,
              onExport: _exportGisAppeals,
            ),
            const SizedBox(width: 8),
          ],
          if (canCreate && shortWindow && !isWideScreen) ...[
            IosCircleIconButton(
              icon: Icons.add_rounded,
              tooltip: 'Создать инцидент',
              onPressed: _createIncident,
              size: 34,
              iconSize: 18,
            ),
            const SizedBox(width: 6),
          ],
          if (canCreate && isWideScreen) ...[
            SizedBox(
              height: 34,
              child: FilledButton.icon(
                onPressed: _createIncident,
                icon: const Icon(Icons.add_rounded, size: 17),
                label: const Text(
                  'Инцидент',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 13),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(17),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
          ],
          if (canPrintIncidents(perms)) ...[
            IosCircleIconButton(
              key: const Key('incident_list_print'),
              icon: Icons.print_rounded,
              tooltip: 'Печать журнала и PDF',
              size: 34,
              iconSize: 18,
              iconColor: AppTheme.accent(context),
              onPressed: allRaw.isEmpty
                  ? null
                  : () => showIncidentPrintSheet(
                      context,
                      ref,
                      incidents: allRaw,
                      filtered: [
                        for (final vm in viewModelsAsync.asData?.value ??
                            const <IncidentViewModel>[])
                          vm.raw,
                      ],
                      scope: scopeSubtitle,
                    ),
            ),
            const SizedBox(width: 6),
          ],
          Badge(
            isLabelVisible: hiddenFieldsCount > 0,
            offset: const Offset(2, -2),
            label: Text('$hiddenFieldsCount'),
            child: IosCircleIconButton(
              icon: Icons.tune_rounded,
              tooltip: 'Поля карточки',
              size: 34,
              iconSize: 18,
              onPressed: () {
                showModalBottomSheet(
                  context: context,
                  isScrollControlled: true,
                  backgroundColor: Colors.transparent,
                  builder: (_) => const IncidentCardSettingsSheet(),
                );
              },
            ),
          ),
          const SizedBox(width: 6),
          Badge(
            isLabelVisible: activeFiltersCount > 0,
            offset: const Offset(2, -2),
            backgroundColor: AppTheme.accent(context),
            label: Text('$activeFiltersCount'),
            child: IosCircleIconButton(
              icon: Icons.filter_list_rounded,
              tooltip: 'Фильтры',
              size: 34,
              iconSize: 18,
              iconColor: activeFiltersCount > 0 ? AppTheme.accent(context) : null,
              onPressed: () {
                showModalBottomSheet(
                  context: context,
                  isScrollControlled: true,
                  backgroundColor: Colors.transparent,
                  builder: (_) => const IncidentFilterSheet(),
                );
              },
            ),
          ),
          const SizedBox(width: 6),
          IosCircleIconButton(
            icon: Icons.refresh_rounded,
            tooltip: 'Обновить',
            size: 34,
            iconSize: 18,
            onPressed: _isRefreshing ? null : _refresh,
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: IosAmbientBackdrop(
        child: LayoutBuilder(
          builder: (context, constraints) {
          final width = constraints.maxWidth;
          final hPad = AppTheme.pageHorizontalPadding(width);
          final isDesktopRow = width >= 960;

          final activeLabel = allRaw.isNotEmpty
              ? (scheduledCount > 0
                  ? 'Активные $activeCount (+$scheduledCount план)'
                  : 'Активные $activeCount')
              : 'Активные';
          final segments = <IncidentQuickFilter, String>{
            IncidentQuickFilter.active: activeLabel,
            IncidentQuickFilter.assignedToMe: myCount > 0 ? 'Мои $myCount' : 'Мои',
            IncidentQuickFilter.completed: allRaw.isNotEmpty ? 'Заверш. $completedCount' : 'Заверш.',
            IncidentQuickFilter.all: allRaw.isNotEmpty ? 'Все ${allRaw.length}' : 'Все',
          };

          final searchWidget = IosSearchBar(
            controller: _searchController,
            hintText: width < 460
                ? 'ФИО, адрес, № ГИС'
                : 'ФИО, адрес, помещение, тема или № ГИС',
            height: isDesktopRow ? 42 : 40,
            onChanged: (value) {
              setState(() {});
              ref.read(incidentFilterProvider.notifier).updateSearchQuery(value);
            },
            onClear: () {
              setState(() {});
              ref.read(incidentFilterProvider.notifier).updateSearchQuery('');
            },
          );

          final segmentWidget = IosSegmentedControl<IncidentQuickFilter>(
            segments: segments,
            selected: filterState.quickFilter,
            onChanged: (v) => ref.read(incidentFilterProvider.notifier).setQuickFilter(v),
          );

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // ═══ Адаптивная панель: поиск + сегменты ═══
              Padding(
                padding: EdgeInsets.fromLTRB(hPad, 6, hPad, 6),
                child: isDesktopRow
                    ? Row(
                        children: [
                          Expanded(flex: 5, child: searchWidget),
                          const SizedBox(width: 12),
                          Expanded(flex: 6, child: segmentWidget),
                        ],
                      )
                    : Column(
                        children: [
                          if (createBySearch)
                            Row(
                              children: [
                                Expanded(child: searchWidget),
                                const SizedBox(width: 8),
                                SizedBox.square(
                                  dimension: 40,
                                  child: IconButton.filled(
                                    tooltip: 'Создать инцидент',
                                    onPressed: _createIncident,
                                    icon: const Icon(Icons.add_rounded),
                                  ),
                                ),
                              ],
                            )
                          else
                            searchWidget,
                          const SizedBox(height: 8),
                          segmentWidget,
                        ],
                      ),
              ),

              // ═══ Полоска сводки, ГИС-обмена (mobile) и активных фильтров ═══
              _buildSummaryAndFiltersBar(
                context,
                hPad: hPad,
                viewModels: viewModelsAsync.asData?.value ?? const [],
                filterState: filterState,
                activeFiltersCount: activeFiltersCount,
                myDoneCount: myDoneCount,
                showMobileGisBar: !isWideScreen && (canImportGis || canExportGis),
                canImportGis: canImportGis,
                canExportGis: canExportGis,
              ),

              // ═══ Основной список / сетка карточек ═══
              Expanded(
                child: RefreshIndicator(
                  onRefresh: _refresh,
                  child: viewModelsAsync.when(
                    skipLoadingOnReload: true,
                    data: (viewModels) => _buildContent(viewModels, width, hPad),
                    loading: () => const Center(child: CircularProgressIndicator()),
                    error: (err, stack) => IosEmptyState(
                      icon: Icons.error_outline_rounded,
                      iconColor: AppTheme.red(context),
                      title: 'Ошибка загрузки',
                      subtitle: '$err',
                      action: FilledButton.icon(
                        onPressed: () => ref.invalidate(allIncidentsProvider),
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        label: const Text('Повторить'),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
        ),
      ),
    );
  }

  Widget _buildSummaryAndFiltersBar(
    BuildContext context, {
    required double hPad,
    required List<IncidentViewModel> viewModels,
    required IncidentFilterState filterState,
    required int activeFiltersCount,
    int myDoneCount = 0,
    required bool showMobileGisBar,
    required bool canImportGis,
    required bool canExportGis,
  }) {
    final cs = Theme.of(context).colorScheme;
    final unreadCounts = ref.watch(unreadCountsProvider);
    final perms = ref.watch(permissionStateProvider);
    final hasRso = ref.watch(currentOrganizationFunctionProvider).hasRso;
    final canReadBoilerHouse = hasRso &&
        (perms.hasPermission(PermissionKey.boilerHouseRead) ||
            perms.hasPermission(PermissionKey.equipmentRead));
    final overdueCount = viewModels.where((v) => v.raw.isOverdue).length;
    final unreadIncidents = viewModels.where((v) => (unreadCounts[v.raw.id] ?? 0) > 0).length;
    final relapseCount = hasRso
        ? viewModels.where((v) => !v.raw.isGisWithdrawn && v.telemetryVerification?.isRelapse == true).length
        : 0;
    final confirmedTelemCount = hasRso
        ? viewModels.where((v) => v.telemetryVerification?.isConfirmed == true).length
        : 0;
    final notifier = ref.read(incidentFilterProvider.notifier);

    final chips = <Widget>[
      if (filterState.quickFilter == IncidentQuickFilter.assignedToMe && myDoneCount > 0)
        IosStatusPill(
          label: 'Все ваши (вкл. заверш.: $myDoneCount)',
          color: cs.onSurface.withAlpha(155),
          icon: Icons.history_rounded,
        ),
      if (overdueCount > 0 || filterState.overdueOnly)
        Semantics(
          button: true,
          selected: filterState.overdueOnly,
          child: Tooltip(
            message: filterState.overdueOnly ? 'Снять фильтр просрочки' : 'Показать только просроченные',
            child: InkWell(
              key: const Key('incident_overdue_filter'),
              borderRadius: BorderRadius.circular(14),
              onTap: () => notifier.setOverdueOnly(!filterState.overdueOnly),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: IosStatusPill(
                  label: filterState.overdueOnly ? 'Только просроченные · $overdueCount' : 'Просрочено: $overdueCount',
                  color: AppTheme.red(context),
                  icon: filterState.overdueOnly ? Icons.close_rounded : Icons.filter_alt_outlined,
                ),
              ),
            ),
          ),
        ),
      if (unreadIncidents > 0)
        IosStatusPill(
          label: 'Новые чаты: $unreadIncidents',
          color: AppTheme.green(context),
          icon: Icons.chat_bubble_rounded,
        ),
      if (relapseCount > 0 &&
          filterState.telemetryFilter != IncidentTelemetryFilter.relapse)
        GestureDetector(
          onTap: () => notifier.setTelemetryFilter(IncidentTelemetryFilter.relapse),
          child: IosStatusPill(
            label: 'Рецидив: $relapseCount',
            color: AppTheme.red(context),
            icon: Icons.warning_amber_rounded,
          ),
        ),
      if (confirmedTelemCount > 0 &&
          filterState.telemetryFilter != IncidentTelemetryFilter.confirmed)
        GestureDetector(
          onTap: () => notifier.setTelemetryFilter(IncidentTelemetryFilter.confirmed),
          child: IosStatusPill(
            label: 'Подтв. телем.: $confirmedTelemCount',
            color: AppTheme.red(context),
            icon: Icons.sensors_rounded,
          ),
        ),
      if (_scopeLocationId != null)
        _removableFilterChip(
          context,
          label: 'Дом: ${_scopeLocationName ?? '#$_scopeLocationId'}',
          color: AppTheme.green(context),
          onRemove: () => setState(() {
            _scopeLocationId = null;
            _scopeLocationName = null;
          }),
        ),
      if (hasRso && _scopeBoilerHouseId != null)
        _removableFilterChip(
          context,
          label: 'Котельная: ${_scopeBoilerHouseName ?? '#$_scopeBoilerHouseId'}',
          color: AppTheme.orange(context),
          onRemove: () => setState(() {
            _scopeBoilerHouseId = null;
            _scopeBoilerHouseName = null;
          }),
        ),
      if (hasRso && _scopeBoilerHouseId != null && canReadBoilerHouse)
        GestureDetector(
          onTap: () => _openDigitalTwin(
            _scopeBoilerHouseId!,
            title: _scopeBoilerHouseName,
          ),
          child: IosStatusPill(
            label: 'Цифровой двойник',
            color: AppTheme.accent(context),
            icon: Icons.view_in_ar_rounded,
          ),
        ),
      if (hasRso && filterState.telemetryFilter != IncidentTelemetryFilter.all)
        _removableFilterChip(
          context,
          label: switch (filterState.telemetryFilter) {
            IncidentTelemetryFilter.confirmed => 'Подтв. телеметрией',
            IncidentTelemetryFilter.notConfirmed => 'Норма на котельной',
            IncidentTelemetryFilter.relapse => 'Рецидив пост-контроля',
            IncidentTelemetryFilter.all => '',
          },
          color: filterState.telemetryFilter == IncidentTelemetryFilter.notConfirmed
              ? AppTheme.green(context)
              : AppTheme.red(context),
          onRemove: () => notifier.setTelemetryFilter(IncidentTelemetryFilter.all),
        ),
      if (filterState.searchQuery.trim().isNotEmpty)
        _removableFilterChip(
          context,
          label: 'Поиск: ${filterState.searchQuery.trim()}',
          color: AppTheme.accent(context),
          onRemove: () {
            _searchController.clear();
            notifier.updateSearchQuery('');
            setState(() {});
          },
        ),
      if (filterState.period != IncidentPeriod.allTime)
        _removableFilterChip(
          context,
          label: filterState.period == IncidentPeriod.today ? 'Сегодня' : 'За неделю',
          color: AppTheme.accent(context),
          onRemove: () => notifier.setPeriod(IncidentPeriod.allTime),
        ),
      if (hasRso && filterState.stoppedHotWater == true)
        _removableFilterChip(
          context,
          label: 'ГВС остановлено',
          color: AppTheme.accent(context),
          onRemove: () => notifier.setStoppedHotWater(null),
        ),
      if (hasRso && filterState.stoppedHeating == true)
        _removableFilterChip(
          context,
          label: 'Отопление остановлено',
          color: AppTheme.red(context),
          onRemove: () => notifier.setStoppedHeating(null),
        ),
      if (activeFiltersCount > 0 || filterState.searchQuery.trim().isNotEmpty)
        TextButton.icon(
          onPressed: () {
            _searchController.clear();
            notifier.updateSearchQuery('');
            notifier.setOverdueOnly(false);
            notifier.setPeriod(IncidentPeriod.allTime);
            notifier.setStoppedHotWater(null);
            notifier.setStoppedHeating(null);
            notifier.setTelemetryFilter(IncidentTelemetryFilter.all);
            setState(() {});
          },
          icon: const Icon(Icons.close_rounded, size: 15),
          label: const Text('Сбросить', style: TextStyle(fontSize: 12.5)),
          style: TextButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            minimumSize: const Size(0, 28),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
    ];

    return Padding(
      padding: EdgeInsets.fromLTRB(hPad, 2, hPad, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                'Показано: ${viewModels.length}',
                maxLines: 1,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: cs.onSurface.withAlpha(145),
                ),
              ),
              if (showMobileGisBar) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: GisAppealsExchangeBar(
                        canImport: canImportGis,
                        canExport: canExportGis,
                        isExporting: _isGisExporting,
                        compact: false,
                        onImport: _importGisAppeals,
                        onExport: _exportGisAppeals,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (chips.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: chips,
            ),
          ],
        ],
      ),
    );
  }

  Widget _removableFilterChip(
    BuildContext context, {
    required String label,
    required Color color,
    required VoidCallback onRemove,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return GestureDetector(
      onTap: onRemove,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: color.withAlpha(isDark ? 40 : 24),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withAlpha(isDark ? 95 : 70), width: 0.8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ),
            const SizedBox(width: 4),
            Icon(Icons.close_rounded, size: 13, color: color),
          ],
        ),
      ),
    );
  }

  Widget _buildContent(List<IncidentViewModel> viewModels, double width, double hPad) {
    if (viewModels.isEmpty) {
      final filterState = ref.read(incidentFilterProvider);
      final hasAnyFilter = filterState.quickFilter != IncidentQuickFilter.all ||
          filterState.overdueOnly ||
          filterState.searchQuery.trim().isNotEmpty ||
          filterState.period != IncidentPeriod.allTime ||
          filterState.stoppedHotWater == true ||
          filterState.stoppedHeating == true ||
          filterState.telemetryFilter != IncidentTelemetryFilter.all ||
          _scopeLocationId != null ||
          _scopeBoilerHouseId != null;
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          if (MediaQuery.sizeOf(context).height >= 700) const SizedBox(height: 60),
          IosEmptyState(
            icon: Icons.search_off_rounded,
            iconColor: AppTheme.accent(context),
            title: 'Инцидентов не найдено',
            subtitle: 'Попробуйте изменить фильтры, вкладку или строку поиска',
            action: hasAnyFilter
                ? FilledButton.tonalIcon(
                    onPressed: () {
                      final notifier = ref.read(incidentFilterProvider.notifier);
                      _searchController.clear();
                      notifier.setQuickFilter(IncidentQuickFilter.all);
                      notifier.updateSearchQuery('');
                      notifier.setPeriod(IncidentPeriod.allTime);
                      notifier.setStoppedHotWater(null);
                      notifier.setStoppedHeating(null);
                      notifier.setTelemetryFilter(IncidentTelemetryFilter.all);
                      setState(() {
                        _scopeLocationId = null;
                        _scopeLocationName = null;
                        _scopeBoilerHouseId = null;
                        _scopeBoilerHouseName = null;
                      });
                    },
                    icon: const Icon(Icons.filter_alt_off_rounded, size: 18),
                    label: const Text('Показать все инциденты'),
                  )
                : null,
          ),
        ],
      );
    }

    final unreadCounts = ref.watch(unreadCountsProvider);

    // В каждой группе сохраняем хронологию журнала. Срочные обращения
    // остаются наверху даже после прочтения чата или локального закрытия.
    final sorted = <IncidentViewModel>[];
    final priority = <IncidentViewModel>[];
    final unread = <IncidentViewModel>[];
    final other = <IncidentViewModel>[];
    for (final vm in viewModels) {
      final incident = vm.raw;
      if (incident.isGisAppeal && incident.isOverdue) {
        sorted.add(vm);
      } else if (!incident.isGisAppeal && (isCriticalSignal(incident) ||
          (incident.isActiveNow && socialSiteIds(incident).isNotEmpty))) {
        priority.add(vm);
      } else if (!incident.isDoneInJournal && (unreadCounts[incident.id] ?? 0) > 0) {
        unread.add(vm);
      } else {
        other.add(vm);
      }
    }
    sorted
      ..addAll(priority)
      ..addAll(unread)
      ..addAll(other);

    final columns = width >= 1540 ? 3 : (width >= 980 ? 2 : 1);

    final filter = ref.read(incidentFilterProvider);
    final permissions = ref.read(permissionStateProvider);
    final showGroups = ref.read(currentOrganizationFunctionProvider).hasRso &&
        permissions.hasPermission(PermissionKey.boilerHouseRead) &&
        filter.quickFilter == IncidentQuickFilter.active &&
        // A shorter window can hide a second plausible source.
        filter.period == IncidentPeriod.allTime &&
        filter.telemetryFilter == IncidentTelemetryFilter.all &&
        filter.stoppedHeating == null && filter.stoppedHotWater == null &&
        _scopeLocationId == null &&
        filter.searchQuery.trim().isEmpty && !filter.overdueOnly;
    final groups = showGroups
        ? groupIncidentAlarms(sorted.map((vm) => vm.raw))
        : const <int, IncidentAlarmGroup>{};
    final children = <int, List<IncidentViewModel>>{};
    if (groups.isNotEmpty) {
      final byId = {for (final vm in sorted) vm.raw.id: vm};
      final childIds = <int>{};
      for (final group in groups.values) {
        final socialSites = group.possibleSocialSites;
        children[group.source.id] = [
          for (final item in group.related)
            if (mayCollapseAlarm(item, unreadCounts, socialSites: socialSites) && childIds.add(item.id))
              byId[item.id]!,
        ];
      }
      final visible = [
        for (final vm in sorted)
          if (!childIds.contains(vm.raw.id)) ...[
            vm,
            if (_expandedAlarms.contains(vm.raw.id)) ...?children[vm.raw.id],
          ],
      ];
      sorted..clear()..addAll(visible);
    }

    Widget buildEntry(IncidentViewModel vm) {
      final card = columns == 1
          ? _buildSlidableItem(vm, unreadCounts)
          : _buildIncidentCardWidget(vm, unreadCounts, margin: EdgeInsets.zero, showPopupActions: true);
      final group = groups[vm.raw.id];
      if (group == null) return card;
      final id = vm.raw.id;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          IncidentAlarmSummary(
            group: group,
            foldable: children[id]!.length,
            expanded: _expandedAlarms.contains(id),
            onToggle: () => setState(() {
              if (!_expandedAlarms.remove(id)) _expandedAlarms.add(id);
            }),
            onOpenFirst: () => Navigator.push(context, MaterialPageRoute(
              builder: (_) => IncidentDetailScreen(incidentId: group.first.id),
            )),
          ),
          card,
        ],
      );
    }

    if (columns == 1) {
      return ListView.builder(
        padding: const EdgeInsets.fromLTRB(0, 4, 0, 32),
        itemCount: sorted.length,
        itemBuilder: (context, index) => buildEntry(sorted[index]),
      );
    }

    // Десктопная адаптивная сетка (2 или 3 колонки): парные/тройные ряды с выравниванием по верху,
    // чтобы карточки разной высоты не обрезались и не оставляли пустых «кирпичей».
    final rowCount = (sorted.length / columns).ceil();
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 32),
      itemCount: rowCount,
      itemBuilder: (context, rowIdx) {
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (int col = 0; col < columns; col++) ...[
                if (col > 0) const SizedBox(width: 12),
                Expanded(
                  child: (rowIdx * columns + col) < sorted.length
                      ? buildEntry(sorted[rowIdx * columns + col])
                      : const SizedBox.shrink(),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildSlidableItem(IncidentViewModel vm, Map<int, int> unreadCounts) {
    final inc = vm.raw;
    final perms = ref.read(permissionStateProvider);
    final canUpdate = perms.hasPermission(PermissionKey.incidentUpdate);
    final canDelete = perms.hasPermission(PermissionKey.incidentDelete);
    final resolvedBhId = inc.boilerHouseId ?? vm.telemetryVerification?.boilerHouseId;

    return Slidable(
      key: ValueKey(inc.id),
      endActionPane: ActionPane(
        motion: const ScrollMotion(),
        extentRatio: 0.65,
        children: [
          if (canUpdate && !inc.isGisWithdrawn) ...[
            if (inc.isClosedInApp)
              _buildCustomSlidableAction(
                label: 'Возобновить',
                icon: Icons.refresh_rounded,
                color: AppTheme.orange(context),
                onPressed: (_) => _resumeIncident(inc, boilerHouseId: resolvedBhId),
              )
            else
              _buildCustomSlidableAction(
                label: 'Завершить',
                icon: Icons.check_circle_outline_rounded,
                color: AppTheme.green(context),
                onPressed: (_) => _completeIncident(inc, boilerHouseId: resolvedBhId),
              ),
          ],
          if (canDelete)
            _buildCustomSlidableAction(
              label: 'Удалить',
              icon: Icons.delete_outline_rounded,
              color: AppTheme.red(context),
              onPressed: (_) => _deleteIncident(inc.id, inc.title, boilerHouseId: resolvedBhId),
            ),
          if (canUpdate)
            _buildCustomSlidableAction(
              label: 'Редакт.',
              icon: Icons.edit_rounded,
              color: AppTheme.accent(context),
              onPressed: (_) => _editIncident(inc),
            ),
        ],
      ),
      child: _buildIncidentCardWidget(vm, unreadCounts, showPopupActions: true),
    );
  }

  Widget _buildIncidentCardWidget(
    IncidentViewModel vm,
    Map<int, int> unreadCounts, {
    EdgeInsetsGeometry? margin,
    required bool showPopupActions,
  }) {
    final inc = vm.raw;
    final perms = ref.read(permissionStateProvider);
    final hasRso = ref.watch(currentOrganizationFunctionProvider).hasRso;
    final canUpdate = perms.hasPermission(PermissionKey.incidentUpdate);
    final canChangeStatus = canUpdate && !inc.isGisWithdrawn;
    final canDelete = perms.hasPermission(PermissionKey.incidentDelete);
    final canReadBoilerHouse = hasRso &&
        (perms.hasPermission(PermissionKey.boilerHouseRead) ||
            perms.hasPermission(PermissionKey.equipmentRead));
    final resolvedBhId =
        hasRso ? (inc.boilerHouseId ?? vm.telemetryVerification?.boilerHouseId) : null;
    final resolvedBhAddr = hasRso
        ? (inc.boilerHouse?.address ?? vm.telemetryVerification?.boilerHouseAddress)
        : null;
    final canOpenTwin = canReadBoilerHouse && resolvedBhId != null && resolvedBhId > 0;

    Widget? popupMenu;
    if (showPopupActions && (canUpdate || canDelete || canOpenTwin)) {
      popupMenu = IosCirclePopupMenuButton<String>(
        icon: Icons.more_horiz_rounded,
        tooltip: 'Действия',
        size: 30,
        iconSize: 17,
        onSelected: (action) {
          switch (action) {
            case 'digital_twin':
              if (resolvedBhId != null && resolvedBhId > 0) {
                _openDigitalTwin(resolvedBhId, title: resolvedBhAddr);
              }
            case 'edit':
              _editIncident(inc);
            case 'complete':
              _completeIncident(inc, boilerHouseId: resolvedBhId);
            case 'resume':
              _resumeIncident(inc, boilerHouseId: resolvedBhId);
            case 'delete':
              _deleteIncident(inc.id, inc.title, boilerHouseId: resolvedBhId);
          }
        },
        itemBuilder: (ctx) => [
          if (canOpenTwin)
            PopupMenuItem(
              value: 'digital_twin',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: IosSquircleIcon(
                  icon: Icons.view_in_ar_rounded,
                  color: AppTheme.accent(ctx),
                  size: 28,
                ),
                title: const Text('Цифровой двойник'),
              ),
            ),
          if (canUpdate)
            PopupMenuItem(
              value: 'edit',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: IosSquircleIcon(
                  icon: Icons.edit_rounded,
                  color: AppTheme.accent(ctx),
                  size: 28,
                ),
                title: const Text('Редактировать'),
              ),
            ),
          if (canChangeStatus && !inc.isClosedInApp)
            PopupMenuItem(
              value: 'complete',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: IosSquircleIcon(
                  icon: Icons.check_circle_outline_rounded,
                  color: AppTheme.green(ctx),
                  size: 28,
                ),
                title: Text(inc.isGisAppeal ? 'Закрыть в Teplo4' : 'Завершить'),
              ),
            ),
          if (canChangeStatus && inc.isClosedInApp)
            PopupMenuItem(
              value: 'resume',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: IosSquircleIcon(
                  icon: Icons.replay_rounded,
                  color: AppTheme.orange(ctx),
                  size: 28,
                ),
                title: Text(inc.isGisAppeal ? 'Возобновить в Teplo4' : 'Возобновить'),
              ),
            ),
          if (canDelete) ...[
            if (canUpdate) const PopupMenuDivider(),
            PopupMenuItem(
              value: 'delete',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: IosSquircleIcon(
                  icon: Icons.delete_outline_rounded,
                  color: AppTheme.red(ctx),
                  size: 28,
                ),
                title: Text('Удалить', style: TextStyle(color: AppTheme.red(ctx))),
              ),
            ),
          ],
        ],
      );
    }

    // Меню выше меняет локальный статус. Индикаторы учитывают ответ в ГИС.
    final doneInJournal = inc.isDoneInJournal;
    final overdue = inc.isOverdue;
    final scheduled = inc.isScheduledLocal;
    final gisBadge = gisJournalBadge(context, inc);
    final houses = vm.affectedHousesText;
    final hasHouses = houses != null && houses.isNotEmpty;
    // У обращения ГИС адрес с помещением уже показан в строке дома.
    final String location;
    if (hasRso && inc.boilerHouse != null) {
      location = 'Котельная: ${inc.boilerHouse!.address}';
    } else if (inc.isGisAppeal && hasHouses) {
      location = '';
    } else if (!hasRso) {
      location = hasHouses ? '' : 'Управляющая компания';
    } else if (inc.boilerHouseId != null) {
      location = 'Неизвестная локация';
    } else {
      location = hasHouses ? 'УК · $houses' : 'Без котельной (УК)';
    }
    return IncidentCard(
      key: ValueKey('incident_card_${inc.id}'),
      margin: margin,
      trailingMenu: popupMenu,
      gisAppeal: inc.isGisAppeal ? inc : null,
      fieldVisibility: ref.read(incidentCardSettingsProvider),
      title: inc.title ?? 'Инцидент №${inc.id}',
      location: location,
      timestamp: vm.formattedTimestamp,
      statusText: gisBadge?.$1 ?? (scheduled
          ? 'Запланирован'
          : overdue
              ? 'Просрочен'
              : doneInJournal
                  ? 'Завершён'
                  : 'Активен'),
      isStatusActive: !scheduled && !overdue && !doneInJournal,
      statusColor: gisBadge?.$2 ??
          (scheduled ? Colors.blueGrey : overdue ? AppTheme.orange(context) : null),
      colorStatus: vm.resolvedColorStatus,
      assigneeName: vm.assigneeName,
      affectedPopulationCount: vm.totalResidents,
      affectedPopulationLabel: vm.affectedResidentsLabel,
      workingServicesLabel: vm.workingServicesLabel,
      stoppedServicesText: vm.stoppedServicesText,
      broadcastText: vm.broadcastText,
      boilersInfoText: vm.boilersInfoText,
      inactiveBoilerNumbers: vm.inactiveBoilerNumbers,
      totalBoilersCount: vm.totalBoilersCount,
      supplyFullyStopped: vm.supplyFullyStopped,
      isUnsynced: inc.localPendingAck == true,
      isOverdue: overdue,
      boilerHouseDetail: vm.boilerHouseDetail,
      affectedHousesText: houses,
      description: vm.descriptionText,
      lastChatMessageText: vm.lastChatMessageText,
      lastChatMessageAuthor: vm.lastChatMessageAuthor,
      lastChatMessageTime: vm.lastChatMessageTime,
      telemetryVerdict: vm.telemetryVerification?.verdict,
      telemetryRecoveryStatus: inc.isGisWithdrawn ? null : vm.telemetryVerification?.recoveryStatus,
      unreadChatCount: doneInJournal ? 0 : (unreadCounts[inc.id] ?? 0),
      incidentId: inc.id,
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => IncidentDetailScreen(incidentId: inc.id),
          ),
        );
      },
    );
  }

  Widget _buildCustomSlidableAction({
    required String label,
    required IconData icon,
    required Color color,
    required Function(BuildContext) onPressed,
  }) {
    return CustomSlidableAction(
      onPressed: onPressed,
      backgroundColor: Colors.transparent,
      padding: EdgeInsets.zero,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(24),
            ),
            child: Icon(icon, color: Colors.white, size: 22),
          ),
          const SizedBox(height: 6),
          Text(
            label,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurface.withAlpha(180),
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _completeIncident(IncidentResponse incident, {int? boilerHouseId}) async {
    final id = incident.id;
    if (!ref.read(permissionStateProvider).hasPermission(PermissionKey.incidentUpdate)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Нет прав на редактирование инцидентов'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
      return;
    }
    final canWrite = ref.read(writeAccessProvider);
    if (!canWrite) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(offlineNotPermittedMessage),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
      return;
    }
    if (!_changingStatus.add(id)) return;
    try {
      final outcome = await setIncidentClosed(ref, incident, closed: true);
      if (!mounted) return;
      if (outcome == WriteOutcome.sent) {
        _refreshTelemetryCaches(boilerHouseId ?? _scopeBoilerHouseId);
      }
      if (mounted) {
        final message = incident.needsGisReply
            ? 'Закрыто в Teplo4. Срок ответа остаётся на контроле до подтверждения ГИС ЖКХ.'
            : 'Инцидент завершён.';
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(outcome == WriteOutcome.queued ? offlineSavedMessage : message),
          backgroundColor: outcome == WriteOutcome.queued ? AppTheme.orange(context) : null,
        ));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Ошибка завершения: $e')));
      }
    } finally {
      _changingStatus.remove(id);
    }
  }

  Future<void> _resumeIncident(IncidentResponse incident, {int? boilerHouseId}) async {
    final id = incident.id;
    if (!ref.read(permissionStateProvider).hasPermission(PermissionKey.incidentUpdate)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Нет прав на редактирование инцидентов'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
      return;
    }
    final canWrite = ref.read(writeAccessProvider);
    if (!canWrite) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(offlineNotPermittedMessage),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
      return;
    }
    if (!_changingStatus.add(id)) return;
    try {
      final outcome = await setIncidentClosed(ref, incident, closed: false);
      if (!mounted) return;
      if (outcome == WriteOutcome.sent) {
        _refreshTelemetryCaches(boilerHouseId ?? _scopeBoilerHouseId);
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(outcome == WriteOutcome.queued
              ? offlineSavedMessage
              : 'Инцидент возобновлен'),
          backgroundColor: outcome == WriteOutcome.queued ? AppTheme.orange(context) : null,
        ));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Ошибка возобновления: $e')));
      }
    } finally {
      _changingStatus.remove(id);
    }
  }

  Future<void> _deleteIncident(int id, String? title, {int? boilerHouseId}) async {
    if (!ref.read(permissionStateProvider).hasPermission(PermissionKey.incidentDelete)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Нет прав на удаление инцидентов'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
      return;
    }
    final canWrite = ref.read(writeAccessProvider);
    if (!canWrite) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(offlineNotPermittedMessage),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
      return;
    }
    final session = TenantService.sessionGeneration;
    final confirm = await showIosConfirmDialog(
      context,
      title: 'Удаление инцидента',
      message: 'Вы уверены, что хотите удалить ${title ?? "№$id"}?',
      confirmLabel: 'Удалить',
      isDestructive: true,
      icon: Icons.delete_outline_rounded,
    );

    if (confirm && mounted && session == TenantService.sessionGeneration) {
      try {
        final service = ref.read(incidentServiceProvider);
        final syncRepo = ref.read(syncRepositoryProvider);
        final outcome = id < 0
            ? await syncRepo.deleteIncidentOffline(id).then((_) => WriteOutcome.sent)
            : await offlineAwareWrite(
                preferQueue: true,
                isOffline: ref.read(isOfflineProvider),
                canEditOffline: ref.read(canEditOfflineProvider),
                online: () => service.deleteIncident(id),
                offline: () => syncRepo.deleteIncidentOffline(id),
              );
        if (outcome == WriteOutcome.sent) {
          _refreshTelemetryCaches(boilerHouseId ?? _scopeBoilerHouseId);
        }
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(outcome == WriteOutcome.queued
                ? offlineSavedMessage
                : 'Инцидент удален'),
            backgroundColor: outcome == WriteOutcome.queued ? AppTheme.orange(context) : null,
          ));
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Ошибка удаления: $e')));
        }
      }
    }
  }

  Future<void> _importGisAppeals() async {
    await pickAndOpenGisAppealsImport(
      context,
      initialBoilerHouseId: _scopeBoilerHouseId,
      onCompleted: () {
        if (mounted && ref.read(currentOrganizationFunctionProvider).hasRso) {
          _refreshTelemetryCaches(_scopeBoilerHouseId);
        }
      },
    );
  }

  Future<void> _exportGisAppeals() async {
    if (_isGisExporting) return;
    final session = TenantService.sessionGeneration;
    final range = await pickGisAppealsExportRange(context);
    if (range == null || !mounted || session != TenantService.sessionGeneration) return;
    setState(() => _isGisExporting = true);
    try {
      await runGisAppealsExport(context, ref, preselectedRange: range);
    } finally {
      if (mounted) setState(() => _isGisExporting = false);
    }
  }

  Future<void> _createIncident() async {
    final orgFn = ref.read(currentOrganizationFunctionProvider);
    final type = await IncidentTypePicker.show(
      context,
      organizationFunction: orgFn,
    );
    if (type == null || !mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => IncidentFormScreen(
          presetTitle: type,
          presetBoilerHouseId: orgFn.hasRso ? _scopeBoilerHouseId : null,
        ),
      ),
    );
    if (mounted && orgFn.hasRso) _refreshTelemetryCaches(_scopeBoilerHouseId);
  }

  Future<void> _editIncident(IncidentResponse incident) async {
    if (!ref.read(permissionStateProvider).hasPermission(PermissionKey.incidentUpdate)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Нет прав на редактирование инцидентов'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => IncidentFormScreen(initialIncident: incident),
      ),
    );
    if (mounted) _refreshTelemetryCaches(incident.boilerHouseId);
  }
}
