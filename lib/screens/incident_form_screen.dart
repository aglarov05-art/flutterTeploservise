import 'package:flutter/material.dart';
import 'package:freezed_annotation/freezed_annotation.dart' show DeepCollectionEquality;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/heating_network_models.dart';
import '../models/incident_models.dart';
import '../models/permission_key.dart';
import '../providers/boiler_digital_twin_provider.dart';
import '../providers/incident_form_controller.dart';
import '../providers/map_providers.dart';
import '../widgets/paged_incident_houses.dart';
import '../services/permission_service.dart';
import '../services/tenant_service.dart';
import '../widgets/base_card.dart';
import '../widgets/boiler_house/digital_twin/boiler_live_telemetry_banner.dart';
import '../widgets/equipment/incident_equipment_defect_picker.dart';
import '../widgets/heating_network/network_map_layers.dart';
import '../widgets/incident_type_picker.dart';
import '../widgets/ios_ui.dart';
import '../widgets/house_kind_filter.dart';
import '../utils/compact_house_address.dart';
import '../utils/app_theme.dart';
import '../utils/gis_appeal_time.dart';
import '../utils/incident_types.dart';
import '../services/realtime_event_bus.dart';
import '../services/user_service.dart';
import '../models/user_role.dart';
import '../widgets/live_conflict_guard.dart';
import 'package:intl/intl.dart';
import '../utils/directory_search.dart';
import '../models/location_models.dart';

class IncidentFormScreen extends ConsumerStatefulWidget {
  final IncidentResponse? initialIncident;

  /// Тип, выбранный ДО открытия формы (кнопка «Инцидент» в журнале).
  /// Подставляется вместе с подсказками по серьёзности и ресурсам,
  /// чтобы не спрашивать одно и то же дважды.
  final String? presetTitle;

  /// Предустановка при создании инцидента напрямую с карты теплосети
  /// (из шторки участка `PipeSegmentSheet` или узла `NetworkNodeSheet`).
  final int? presetBoilerHouseId;
  final int? presetPipeSegmentId;
  final String? presetPipeSegmentLocalUuid;
  final int? presetNetworkNodeId;
  final String? presetNetworkNodeLocalUuid;
  final PipeContour? presetContour;
  final double? presetDefectLatitude;
  final double? presetDefectLongitude;
  final bool autoPickDownstream;

  const IncidentFormScreen({
    super.key,
    this.initialIncident,
    this.presetTitle,
    this.presetBoilerHouseId,
    this.presetPipeSegmentId,
    this.presetPipeSegmentLocalUuid,
    this.presetNetworkNodeId,
    this.presetNetworkNodeLocalUuid,
    this.presetContour,
    this.presetDefectLatitude,
    this.presetDefectLongitude,
    this.autoPickDownstream = false,
  });

  @override
  ConsumerState<IncidentFormScreen> createState() => _IncidentFormScreenState();
}

class _IncidentFormScreenState extends ConsumerState<IncidentFormScreen> {
  final _formKey = GlobalKey<FormState>();
  /// Временное кол-во котлов если у котельной totalBoilersCount не задан
  int _localBoilerCount = 1;
  LiveConflictController? _conflictCtrl;
  bool _applyingRemotePatch = false;
  Map<String, Object?>? _savedDraft;
  static const _equality = DeepCollectionEquality();

  // Сравниваем сохраняемые значения. У настроек уведомлений и строк
  // оборудования объект пересоздаётся даже при возврате исходных значений.
  Map<String, Object?> _draft(IncidentFormState state) => {
    'title': state.title,
    'description': state.description,
    'status': state.status,
    'severity': state.severity,
    'boilerHouseId': state.boilerHouseId,
    'assignedTo': state.assignedTo,
    'stopHeating': state.stopHeating,
    'stopHotWater': state.stopHotWater,
    'supplyFullyStopped': state.supplyFullyStopped,
    'autoResolveOnFinish': state.autoResolveOnFinish,
    'createdAt': state.createdAt,
    'startedAt': state.startedAt,
    'finishedAt': state.finishedAt,
    'resolvedAt': state.resolvedAt,
    'affectedHouseIds': state.affectedHouseIds,
    'inactiveBoilers': state.inactiveBoilers,
    'pendingPhotoPaths': state.pendingPhotoPaths,
    'audience': state.notificationConfig?.type ?? AudienceType.broadcast,
    'userIds': state.notificationConfig?.userIds?.toSet() ?? const <int>{},
    'roleIds': state.notificationConfig?.roleIds?.toSet() ?? const <String>{},
    'pipeSegmentId': state.pipeSegmentId,
    'networkNodeId': state.networkNodeId,
    'pipeSegmentLocalUuid': state.pipeSegmentLocalUuid,
    'networkNodeLocalUuid': state.networkNodeLocalUuid,
    'defectLatitude': state.defectLatitude,
    'defectLongitude': state.defectLongitude,
    'isTemporaryRepair': state.isTemporaryRepair,
    'temporaryRepairType': state.temporaryRepairType,
    'temporaryRepairResolvedAt': state.temporaryRepairResolvedAt,
    'equipmentUnitId': state.equipmentUnitId,
    'equipmentUnitLocalUuid': state.equipmentUnitLocalUuid,
    'boilerStopped': state.boilerStopped,
    'powerLossPercent': state.powerLossPercent,
    'powerLossMw': state.powerLossMw,
    'powerLossGcalH': state.powerLossGcalH,
    'boilerOperatingMode': state.boilerOperatingMode,
    'rootCauseSummary': state.rootCauseSummary,
    'unitImpacts': [for (final unit in state.unitImpacts) unit.toJson()],
    'equipmentDefects': [for (final defect in state.equipmentDefects) defect.toJson()],
  };

  @override
  void initState() {
    super.initState();
    final inc = widget.initialIncident;
    if (inc != null) {
      _conflictCtrl = LiveConflictController(
        entityType: 'incident',
        entityId: inc.id,
        initialVersion: inc.updatedAt,
        readCurrentValues: _readCurrentIncidentValues,
        onSilentPatchCleanField: _applySilentPatchField,
        onAcceptServerData: _applyFullServerIncident,
      )..attach(ref.read(realtimeEventBusProvider), ref: ref);
    }
    // Тип, выбранный до открытия формы, вместе с его подсказками.
    //
    // Через post-frame: контроллер берётся из ref.read, а изменять
    // состояние провайдера во время initState нельзя — Riverpod бросит
    // ошибку о модификации при построении.
    final preset = widget.presetTitle;
    final hasNetworkPreset = widget.presetBoilerHouseId != null ||
        widget.presetPipeSegmentId != null ||
        widget.presetNetworkNodeId != null ||
        widget.presetPipeSegmentLocalUuid != null ||
        widget.presetNetworkNodeLocalUuid != null;
    if ((preset != null && preset.isNotEmpty) || hasNetworkPreset) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        final hasRso = ref.read(currentOrganizationFunctionProvider).hasRso;
        final controller = ref.read(
          incidentFormControllerProvider(widget.initialIncident).notifier,
        );
        if (preset != null && preset.isNotEmpty) {
          controller.updateTitle(preset);
          final severity = IncidentTypeCatalog.suggestedSeverity(preset);
          if (severity != null) controller.updateSeverity(severity);
          if (hasRso) {
            final (heating, hotWater) =
                IncidentTypeCatalog.suggestedResources(preset);
            if (heating) controller.updateStopHeating(true);
            if (hotWater) controller.updateStopHotWater(true);
          } else {
            controller.updateStopHeating(false);
            controller.updateStopHotWater(false);
          }
          if (!hasRso || IncidentTypeCatalog.isManagementType(preset)) {
            controller.updateBoilerHouse(null);
          }
        }
        if (!hasRso) {
          controller.updateBoilerHouse(null);
          controller.updateStopHeating(false);
          controller.updateStopHotWater(false);
          return;
        }
        // Если инцидент создаётся с конкретного контура трубы (ГВС / Отопление / 4-трубная),
        // выставляем ровно те ресурсы, которые несёт этот контур.
        if (widget.presetContour == PipeContour.dhw) {
          controller.updateStopHeating(false);
          controller.updateStopHotWater(true);
        } else if (widget.presetContour == PipeContour.heating) {
          controller.updateStopHeating(true);
          controller.updateStopHotWater(false);
        } else if (widget.presetContour == PipeContour.combined) {
          controller.updateStopHeating(true);
          controller.updateStopHotWater(true);
        }
        if (hasNetworkPreset) {
          controller.applyNetworkPreset(
            boilerHouseId: widget.presetBoilerHouseId,
            pipeSegmentId: widget.presetPipeSegmentId,
            pipeSegmentLocalUuid: widget.presetPipeSegmentLocalUuid,
            networkNodeId: widget.presetNetworkNodeId,
            networkNodeLocalUuid: widget.presetNetworkNodeLocalUuid,
            defectLatitude: widget.presetDefectLatitude,
            defectLongitude: widget.presetDefectLongitude,
          );
          if (widget.autoPickDownstream) {
            final mapData = ref.read(mapDataProvider);
            await controller.pickDownstreamAffectedHouses(
              localNodes: mapData.networkNodes,
              localSegments: mapData.pipeSegments,
              localLocations: mapData.locations,
              pipeSegmentLocalUuid: widget.presetPipeSegmentLocalUuid,
              networkNodeLocalUuid: widget.presetNetworkNodeLocalUuid,
              contour: widget.presetContour,
            );
          }
        }
      });
    }
  }

  @override
  void dispose() {
    _conflictCtrl?.dispose();
    super.dispose();
  }

  static String _statusWireValue(IncidentStatus status) {
    return switch (status) {
      IncidentStatus.open => 'open',
      IncidentStatus.inProgress => 'in_progress',
      IncidentStatus.resolved => 'resolved',
      IncidentStatus.closed => 'closed',
    };
  }

  Map<String, dynamic> _readCurrentIncidentValues() {
    final s = ref.read(incidentFormControllerProvider(widget.initialIncident));
    return {
      'title': s.title,
      'description': s.description,
      'status': _statusWireValue(s.status),
      'severity': s.severity,
      'boiler_house_id': s.boilerHouseId,
      'assigned_to': s.assignedTo,
      'resource_hot_water_stopped': s.stopHotWater ? 1 : 0,
      'resource_heating_stopped': s.stopHeating ? 1 : 0,
      'supply_fully_stopped': s.supplyFullyStopped,
      'auto_resolve_on_finish': s.autoResolveOnFinish,
    };
  }

  void _applySilentPatchField(String key, dynamic val) {
    if (!mounted) return;
    _applyingRemotePatch = true;
    try {
      final ctrl = ref.read(
        incidentFormControllerProvider(widget.initialIncident).notifier,
      );
      switch (key) {
        case 'title':
          if (val != null) ctrl.updateTitle(val.toString());
          break;
        case 'description':
          ctrl.updateDescription(val?.toString() ?? '');
          break;
        case 'status':
          if (val != null) ctrl.updateStatus(IncidentStatus.fromAny(val));
          break;
        case 'severity':
          if (val != null) ctrl.updateSeverity(val.toString(), fromServer: true);
          break;
        case 'boiler_house_id':
          if (val is int) ctrl.updateBoilerHouse(val);
          break;
        case 'assigned_to':
          ctrl.updateAssignedTo(
            val is int ? val : (val == null ? null : int.tryParse('$val')),
          );
          break;
        case 'resource_hot_water_stopped':
          ctrl.updateStopHotWater(val == 1 || val == true);
          break;
        case 'resource_heating_stopped':
          ctrl.updateStopHeating(val == 1 || val == true);
          break;
        case 'supply_fully_stopped':
          if (val is bool) ctrl.updateSupplyFullyStopped(val);
          break;
        case 'auto_resolve_on_finish':
          if (val is bool) ctrl.updateAutoResolveOnFinish(val);
          break;
        case 'started_at':
          final dt = DateTime.tryParse(val?.toString() ?? '');
          if (dt != null) ctrl.updateStartedAt(dt.toLocal(), fromServer: true);
          break;
        case 'finished_at':
          final dt = DateTime.tryParse(val?.toString() ?? '');
          ctrl.updateFinishedAt(dt?.toLocal(), fromServer: true);
          break;
        case 'resolved_at':
          final dt = DateTime.tryParse(val?.toString() ?? '');
          ctrl.updateResolvedAt(dt?.toLocal());
          break;
      }
    } finally {
      _applyingRemotePatch = false;
    }
  }

  void _applyFullServerIncident(Map<String, dynamic> data) {
    for (final entry in data.entries) {
      _applySilentPatchField(entry.key, entry.value);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_conflictCtrl != null) {
      ref.listen<IncidentFormState>(
        incidentFormControllerProvider(widget.initialIncident),
        (prev, next) {
          if (prev == null) return;
          if (_applyingRemotePatch) {
            // Обновляем только поля, которые пришли с сервера. Независимые
            // местные изменения по-прежнему требуют подтверждения выхода.
            final before = _draft(prev);
            final saved = _savedDraft ??= before;
            _draft(next).forEach((key, value) {
              if (!_equality.equals(before[key], value)) saved[key] = value;
            });
            return;
          }
          final c = _conflictCtrl!;
          if (prev.title != next.title) c.markDirty('title');
          if (prev.description != next.description) c.markDirty('description');
          if (prev.status != next.status) c.markDirty('status');
          if (prev.severity != next.severity) c.markDirty('severity');
          if (prev.boilerHouseId != next.boilerHouseId) c.markDirty('boiler_house_id');
          if (prev.assignedTo != next.assignedTo) c.markDirty('assigned_to');
          if (prev.stopHotWater != next.stopHotWater) {
            c.markDirty('resource_hot_water_stopped');
          }
          if (prev.stopHeating != next.stopHeating) {
            c.markDirty('resource_heating_stopped');
          }
          if (prev.supplyFullyStopped != next.supplyFullyStopped) {
            c.markDirty('supply_fully_stopped');
          }
          if (prev.autoResolveOnFinish != next.autoResolveOnFinish) {
            c.markDirty('auto_resolve_on_finish');
          }
          if (prev.startedAt != next.startedAt) c.markDirty('started_at');
          if (prev.finishedAt != next.finishedAt) c.markDirty('finished_at');
          if (prev.resolvedAt != next.resolvedAt) c.markDirty('resolved_at');
        },
      );
    }
    final state = ref.watch(incidentFormControllerProvider(widget.initialIncident));
    _savedDraft ??= _draft(state);
    final controller = ref.read(incidentFormControllerProvider(widget.initialIncident).notifier);
    final mapData = ref.watch(mapDataProvider);
    final usersAsync = ref.watch(usersProvider);

    return PopScope(
      // Правки не теряются молча: кнопка «назад» и свайп спрашивают
      // подтверждение, если что-то введено. Особенно важно при
      // редактировании — там уходит уже существующий текст.
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final current = ref.read(incidentFormControllerProvider(widget.initialIncident));
        if (current.isSaving) return;
        final leave = await _confirmLeave(current);
        if (leave && context.mounted) Navigator.of(context).pop();
      },
      child: AbsorbPointer(
        absorbing: state.isSaving,
        child: _buildForm(context, state, controller, mapData, usersAsync),
      ),
    );
  }

  /// Спрашивает подтверждение, если есть несохранённые изменения.
  Future<bool> _confirmLeave(IncidentFormState state) async {
    final initial = widget.initialIncident;
    final dirty = !_equality.equals(_draft(state), _savedDraft);
    if (!dirty || !mounted) return true;

    return showIosConfirmDialog(
      context,
      title: 'Выйти без сохранения?',
      message: initial == null
          ? 'Инцидент не будет создан.'
          : 'Изменения инцидента не сохранятся.',
      cancelLabel: 'Продолжить правку',
      confirmLabel: 'Выйти',
      isDestructive: true,
      icon: Icons.warning_amber_rounded,
    );
  }

  Future<void> _save(IncidentFormController controller) async {
    final provider = incidentFormControllerProvider(widget.initialIncident);
    final conflict = _conflictCtrl;
    // Повторное нажатие возможно до первого кадра с индикатором.
    if (ref.read(provider).isSaving || conflict?.canSave == false) return;
    if (_formKey.currentState?.validate() != true) return;
    FocusScope.of(context).unfocus();
    if (!ref.read(currentOrganizationFunctionProvider).hasRso) {
      controller.updateBoilerHouse(null);
      controller.updateStopHotWater(false);
      controller.updateStopHeating(false);
    }
    final success = await controller.save(
      ifUnmodifiedSince: conflict?.baseVersion,
      onConflict: conflict == null ? null : (error) => mounted && conflict.handleHttpConflict(error),
    );
    // Во время записи кнопка с ListenableBuilder заменяется индикатором.
    // Результат возвращаем через контекст самой формы, который остаётся жив.
    if (!success || !mounted) return;
    _savedDraft = _draft(ref.read(provider));
    if (ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop(true);
    }
  }

  Widget _saveButton(IncidentFormController controller) => FilledButton(
        onPressed: _conflictCtrl?.canSave == false ? null : () => _save(controller),
        style: FilledButton.styleFrom(
          padding: EdgeInsets.symmetric(
            horizontal: MediaQuery.sizeOf(context).width < 440 ? 6 : 16,
            vertical: 8,
          ),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        ),
        child: const Text('Сохранить', style: TextStyle(fontWeight: FontWeight.w600)),
      );

  Widget _buildForm(
    BuildContext context,
    IncidentFormState state,
    IncidentFormController controller,
    MapDataState mapData,
    // Тип значения провайдера не экспортирован под стабильным именем,
    // поэтому AsyncValue без параметра: внутри он разворачивается
    // через .when, где элементы уже типизированы.
    AsyncValue usersAsync,
  ) {
    final compact = MediaQuery.sizeOf(context).width < 440;
    final gis = widget.initialIncident?.isGisAppeal == true ? widget.initialIncident : null;
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        leadingWidth: compact ? 48 : null,
        titleSpacing: compact ? 0 : null,
        toolbarHeight: compact ? 64 : null,
        title: Text(
          widget.initialIncident == null ? 'Новый инцидент' : 'Редактирование',
          maxLines: compact ? 2 : 1,
          softWrap: true,
          style: compact ? const TextStyle(fontSize: 15, fontWeight: FontWeight.w600) : null,
        ),
        actions: [
          if (state.isSaving)
            const Center(
              child: Padding(
                padding: EdgeInsets.only(right: 16.0),
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          else
            Padding(
              padding: EdgeInsets.only(right: compact ? 6 : 12),
              child: _conflictCtrl == null
                  ? _saveButton(controller)
                  : ListenableBuilder(
                      listenable: _conflictCtrl!,
                      builder: (_, _) => _saveButton(controller),
                    ),
            ),
        ],
      ),
      body: IosAmbientBackdrop(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isWide = constraints.maxWidth >= 1020;
            final hPad = AppTheme.pageHorizontalPadding(constraints.maxWidth);
            final orgFn = ref.watch(currentOrganizationFunctionProvider);
            final hasRso = orgFn.hasRso;
            final isManagementType =
                IncidentTypeCatalog.isManagementType(state.title);
            final perms = ref.watch(permissionStateProvider);
            final canOpenDigitalTwin = hasRso &&
                (perms.hasPermission(PermissionKey.boilerHouseRead) ||
                    perms.hasPermission(PermissionKey.equipmentRead));
            final selectedBoilerHouse = (!hasRso || state.boilerHouseId == null)
                ? null
                : mapData.boilerHouses
                    .where((bh) => bh.id == state.boilerHouseId)
                    .firstOrNull;
            final serverBoilerCount = selectedBoilerHouse?.totalBoilersCount;
            final totalBoilers =
                hasRso && !isManagementType && state.boilerHouseId != null
                    ? ((serverBoilerCount != null && serverBoilerCount > 0)
                        ? serverBoilerCount
                        : _localBoilerCount)
                    : 0;
            final allBoilersInactive =
                totalBoilers > 0 && state.inactiveBoilers.length >= totalBoilers;
            final existingVerif = (hasRso &&
                    widget.initialIncident != null &&
                    widget.initialIncident!.id > 0)
                ? ref.watch(
                    incidentVerificationsSummaryProvider,
                  )[widget.initialIncident!.id]
                : null;

          final errorBanner = state.errorMessage != null
              ? Padding(
                  padding: const EdgeInsets.only(bottom: 16.0),
                  child: IosGlassCard(
                    tintColor: AppTheme.red(context),
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      children: [
                        IosSquircleIcon(icon: Icons.error_outline_rounded, color: AppTheme.red(context), size: 28),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            state.errorMessage!,
                            style: TextStyle(color: AppTheme.red(context), fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : const SizedBox.shrink();

          final mainInfoSection = _buildSection(
            title: 'ОСНОВНАЯ ИНФОРМАЦИЯ',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _TypeField(
                  value: state.title,
                  onPick: () => _pickType(state, controller),
                ),
                if (hasRso) ...[
                  const SizedBox(height: 14),
                  if (isManagementType)
                    Container(
                      key: const ValueKey('incident_uk_no_boiler_banner'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: AppTheme.accent(context).withAlpha(18),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: AppTheme.accent(context).withAlpha(70),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.apartment_rounded,
                            size: 18,
                            color: AppTheme.accent(context),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Управляющая компания — котельная и свойства котлов не используются.',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: Theme.of(context).colorScheme.onSurface,
                              ),
                            ),
                          ),
                        ],
                      ),
                    )
                  else ...[
                    DropdownButtonFormField<int?>(
                      key: ValueKey('incident_bh_dropdown_${state.boilerHouseId}'),
                      initialValue: mapData.boilerHouses
                              .any((bh) => bh.id == state.boilerHouseId)
                          ? state.boilerHouseId
                          : null,
                      isExpanded: true,
                      isDense: false,
                      itemHeight: null,
                      dropdownColor: Theme.of(context).colorScheme.surface,
                      decoration: _inputDecoration('Котельная (необязательно для УК)'),
                      selectedItemBuilder: (ctx) => [
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            'Без котельной (УК / общедомовой)',
                            softWrap: true,
                            style: TextStyle(
                              color: Theme.of(ctx)
                                  .colorScheme
                                  .onSurface
                                  .withAlpha(185),
                              fontSize: 13.5,
                              height: 1.2,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ),
                        ...mapData.boilerHouses.map((bh) {
                          return Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              bh.address,
                              softWrap: true,
                              style: TextStyle(
                                color: Theme.of(ctx).colorScheme.onSurface,
                                fontSize: 13.5,
                                height: 1.2,
                              ),
                            ),
                          );
                        }),
                      ],
                      items: [
                        DropdownMenuItem<int?>(
                          value: null,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Text(
                              'Без котельной (УК / общедомовой)',
                              softWrap: true,
                              style: TextStyle(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurface
                                    .withAlpha(185),
                                fontSize: 13.5,
                                height: 1.2,
                                fontStyle: FontStyle.italic,
                              ),
                            ),
                          ),
                        ),
                        ...mapData.boilerHouses.map((bh) {
                          return DropdownMenuItem<int?>(
                            value: bh.id,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Text(
                                bh.address,
                                softWrap: true,
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.onSurface,
                                  fontSize: 13.5,
                                  height: 1.2,
                                ),
                              ),
                            ),
                          );
                        }),
                      ],
                      onChanged: (v) {
                        controller.updateBoilerHouse(v);
                        setState(() => _localBoilerCount = 1);
                      },
                    ),
                    if (state.boilerHouseId != null && state.boilerHouseId! > 0) ...[
                      const SizedBox(height: 10),
                      BoilerLiveTelemetryBanner(
                        boilerHouseId: state.boilerHouseId!,
                        boilerHouseAddress: selectedBoilerHouse?.address,
                        canOpenDigitalTwin: canOpenDigitalTwin,
                        compact: true,
                      ),
                    ],
                    if (existingVerif != null) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: AppTheme.accent(context).withAlpha(
                            Theme.of(context).brightness == Brightness.dark
                                ? 24
                                : 14,
                          ),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                          color: AppTheme.accent(context).withAlpha(65),
                          width: 0.75,
                        ),
                      ),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          IosStatusPill(
                            label: existingVerif.verdictLabel,
                            color: existingVerif.isConfirmed
                                ? AppTheme.red(context)
                                : (existingVerif.isNotConfirmed
                                    ? AppTheme.green(context)
                                    : Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant),
                            showDot: true,
                          ),
                          if (gis?.isGisWithdrawn != true && existingVerif.recoveryShortLabel != null)
                            IosStatusPill(
                              label: existingVerif.recoveryShortLabel!,
                              color: existingVerif.isRelapse
                                  ? AppTheme.red(context)
                                  : (existingVerif.isRecoveryVerified
                                      ? AppTheme.green(context)
                                      : AppTheme.orange(context)),
                            ),
                          Text(
                            'При смене котельной, домов или статуса верификация и пост-контроль обновятся автоматически.',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                    if (state.boilerHouseId == null) ...[
                      const SizedBox(height: 6),
                      Text(
                        'Для жалоб по УК (уборка, кровля, свет, лифт) котельную можно не выбирать.',
                        style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(context)
                              .colorScheme
                              .onSurface
                              .withAlpha(145),
                        ),
                      ),
                    ],
                  ],
                ],
                const SizedBox(height: 16),
                Text(
                  'Статус',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: Theme.of(context).colorScheme.onSurface.withAlpha(150),
                  ),
                ),
                const SizedBox(height: 8),
                if (gis?.isGisWithdrawn == true)
                  IosStatusPill(
                    label: 'Отозвано',
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  )
                else Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: IncidentStatus.values.map((s) {
                    final selected = state.status == s;
                    final tone = switch (s) {
                      IncidentStatus.open => AppTheme.red(context),
                      IncidentStatus.inProgress => AppTheme.orange(context),
                      IncidentStatus.resolved => AppTheme.green(context),
                      IncidentStatus.closed => Colors.blueGrey,
                    };
                    return GestureDetector(
                      onTap: () => controller.updateStatus(s),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                        decoration: BoxDecoration(
                          color: selected
                              ? tone
                              : tone.withAlpha(Theme.of(context).brightness == Brightness.dark ? 28 : 18),
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(
                            color: selected ? tone : tone.withAlpha(90),
                            width: 1,
                          ),
                        ),
                        child: Text(
                          s.title,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: selected ? Colors.white : tone,
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 16),
                Text(
                  'Серьёзность',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: Theme.of(context).colorScheme.onSurface.withAlpha(150),
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final item in [
                      ('1', '1 · Критическая', AppTheme.red(context)),
                      ('2', '2 · Высокая', AppTheme.orange(context)),
                      ('3', '3 · Обычная', AppTheme.accent(context)),
                    ])
                      GestureDetector(
                        onTap: () => controller.updateSeverity(item.$1),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 160),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                          decoration: BoxDecoration(
                            color: state.severity == item.$1
                                ? item.$3
                                : item.$3.withAlpha(Theme.of(context).brightness == Brightness.dark ? 28 : 18),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: state.severity == item.$1 ? item.$3 : item.$3.withAlpha(95),
                              width: 1,
                            ),
                          ),
                          child: Text(
                            item.$2,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: state.severity == item.$1 ? Colors.white : item.$3,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          );

          final assigneeAndTimeSection = _buildSection(
            title: 'ОТВЕТСТВЕННЫЙ И ВРЕМЯ',
            child: Column(
              children: [
                usersAsync.when(
                  data: (users) {
                    return DropdownButtonFormField<int>(
                      initialValue: (state.assignedTo == null || users.any((u) => u.id == state.assignedTo))
                          ? state.assignedTo
                          : null,
                      isExpanded: true,
                      isDense: false,
                      itemHeight: null,
                      dropdownColor: Theme.of(context).colorScheme.surface,
                      decoration: _inputDecoration('Ответственный'),
                      items: [
                        DropdownMenuItem<int>(
                          value: null,
                          child: Text('Не назначен', softWrap: true, style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(180), fontSize: 14)),
                        ),
                        ...users.map((u) {
                          return DropdownMenuItem<int>(
                            value: u.id,
                            child: Text(u.formattedDisplayName, softWrap: true, style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 14)),
                          );
                        }),
                      ],
                      onChanged: controller.updateAssignedTo,
                    );
                  },
                  loading: () => const Padding(
                    padding: EdgeInsets.all(8.0),
                    child: Center(child: CircularProgressIndicator()),
                  ),
                  error: (err, stack) => Text('Ошибка загрузки пользователей: $err', style: TextStyle(color: AppTheme.red(context))),
                ),
                const SizedBox(height: 14),
                if (gis != null) ...[
                  _gisSchedule(context, gis, state),
                ] else ...[
                  ListTile(
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius)),
                    tileColor: Theme.of(context).colorScheme.surfaceContainerHighest,
                    leading: IosSquircleIcon(icon: Icons.calendar_today_rounded, color: AppTheme.accent(context), size: 32),
                    title: Text('Время создания', style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(160), fontSize: 12)),
                    subtitle: Text(DateFormat('dd.MM.yyyy HH:mm').format(state.createdAt), style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontWeight: FontWeight.w500)),
                    trailing: Icon(Icons.chevron_right_rounded, color: Theme.of(context).colorScheme.onSurface.withAlpha(90), size: 20),
                    onTap: () async {
                      final date = await showDatePicker(
                        context: context,
                        initialDate: state.createdAt,
                        firstDate: DateTime(2000),
                        lastDate: DateTime.now().add(const Duration(days: 365)),
                      );
                      if (date != null && context.mounted) {
                        final time = await showTimePicker(
                          context: context,
                          initialTime: TimeOfDay.fromDateTime(state.createdAt),
                        );
                        if (time != null) {
                          controller.updateCreatedAt(DateTime(date.year, date.month, date.day, time.hour, time.minute));
                        }
                      }
                    },
                  ),
                  const SizedBox(height: 10),
                  ListTile(
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius)),
                    tileColor: Theme.of(context).colorScheme.surfaceContainerHighest,
                    leading: IosSquircleIcon(icon: Icons.play_arrow_rounded, color: AppTheme.orange(context), size: 32),
                    title: Text('Время начала', style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(160), fontSize: 12)),
                    subtitle: Text(
                      state.startedAt != null ? DateFormat('dd.MM.yyyy HH:mm').format(state.startedAt!) : 'Сейчас',
                      style: TextStyle(
                        color: state.startedAt != null && state.startedAt!.isAfter(DateTime.now())
                          ? AppTheme.orange(context)
                          : Theme.of(context).colorScheme.onSurface,
                        fontWeight: state.startedAt != null && state.startedAt!.isAfter(DateTime.now())
                          ? FontWeight.w700
                          : FontWeight.w500,
                      ),
                    ),
                    trailing: Icon(Icons.chevron_right_rounded, color: Theme.of(context).colorScheme.onSurface.withAlpha(90), size: 20),
                    onTap: () async {
                      final initialDate = state.startedAt ?? DateTime.now();
                      final date = await showDatePicker(
                        context: context,
                        initialDate: initialDate,
                        firstDate: DateTime(2000),
                        lastDate: DateTime.now().add(const Duration(days: 365)),
                      );
                      if (date != null && context.mounted) {
                        final time = await showTimePicker(
                          context: context,
                          initialTime: TimeOfDay.fromDateTime(initialDate),
                        );
                        if (time != null) {
                          controller.updateStartedAt(DateTime(date.year, date.month, date.day, time.hour, time.minute));
                        }
                      }
                    },
                  ),
                  const SizedBox(height: 10),
                  ListTile(
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius)),
                    tileColor: Theme.of(context).colorScheme.surfaceContainerHighest,
                    leading: const IosSquircleIcon(icon: Icons.timer_off_outlined, color: AppTheme.systemIndigo, size: 32),
                    title: Text('Время завершения', style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(160), fontSize: 12)),
                    subtitle: Text(
                      state.finishedAt != null ? DateFormat('dd.MM.yyyy HH:mm').format(state.finishedAt!) : 'Не указано (бессрочный)',
                      style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontWeight: FontWeight.w500),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (state.finishedAt != null)
                          IosCircleIconButton(
                            icon: Icons.close_rounded,
                            iconColor: AppTheme.red(context),
                            size: 28,
                            iconSize: 16,
                            tooltip: 'Очистить',
                            onPressed: () => controller.updateFinishedAt(null),
                          ),
                        const SizedBox(width: 4),
                        Icon(Icons.chevron_right_rounded, color: Theme.of(context).colorScheme.onSurface.withAlpha(90), size: 20),
                      ],
                    ),
                    onTap: () async {
                      final initialDate = state.finishedAt ?? state.startedAt?.add(const Duration(hours: 1)) ?? DateTime.now().add(const Duration(hours: 1));
                      final date = await showDatePicker(
                        context: context,
                        initialDate: initialDate,
                        firstDate: DateTime(2000),
                        lastDate: DateTime.now().add(const Duration(days: 365)),
                      );
                      if (date != null && context.mounted) {
                        final time = await showTimePicker(
                          context: context,
                          initialTime: TimeOfDay.fromDateTime(initialDate),
                        );
                        if (time != null) {
                          controller.updateFinishedAt(DateTime(date.year, date.month, date.day, time.hour, time.minute));
                        }
                      }
                    },
                  ),
                  if (state.finishedAt != null) ...[
                    const SizedBox(height: 10),
                    SwitchListTile.adaptive(
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius)),
                      tileColor: Theme.of(context).colorScheme.surfaceContainerHighest,
                      title: Text('Авто-завершение по окончании', style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 14)),
                      subtitle: Text(
                        state.autoResolveOnFinish
                          ? 'Закроется сам ${DateFormat('dd.MM.yyyy в HH:mm').format(state.finishedAt!)}'
                          : 'Закрыть инцидент придётся вручную',
                        style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(140), fontSize: 12),
                      ),
                      secondary: IosSquircleIcon(
                        icon: Icons.check_circle_outline_rounded,
                        color: state.autoResolveOnFinish ? AppTheme.green(context) : Colors.blueGrey,
                        size: 32,
                      ),
                      value: state.autoResolveOnFinish,
                      onChanged: (value) => controller.updateAutoResolveOnFinish(value),
                    ),
                  ],
                ],
                if (gis?.isGisWithdrawn != true &&
                    (state.status == IncidentStatus.resolved || state.status == IncidentStatus.closed)) ...[
                  const SizedBox(height: 10),
                  ListTile(
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius)),
                    tileColor: Theme.of(context).colorScheme.surfaceContainerHighest,
                    leading: IosSquircleIcon(icon: Icons.check_circle_outline_rounded, color: AppTheme.green(context), size: 32),
                    title: Text('Время решения', style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(160), fontSize: 12)),
                    subtitle: Text(
                      state.resolvedAt != null ? DateFormat('dd.MM.yyyy HH:mm').format(state.resolvedAt!) : 'Не указано',
                      style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontWeight: FontWeight.w500),
                    ),
                    trailing: Icon(Icons.chevron_right_rounded, color: Theme.of(context).colorScheme.onSurface.withAlpha(90), size: 20),
                    onTap: () async {
                      final initialDate = state.resolvedAt ?? DateTime.now();
                      final date = await showDatePicker(
                        context: context,
                        initialDate: initialDate,
                        firstDate: DateTime(2000),
                        lastDate: DateTime.now().add(const Duration(days: 365)),
                      );
                      if (date != null && context.mounted) {
                        final time = await showTimePicker(
                          context: context,
                          initialTime: TimeOfDay.fromDateTime(initialDate),
                        );
                        if (time != null) {
                          controller.updateResolvedAt(DateTime(date.year, date.month, date.day, time.hour, time.minute));
                        }
                      }
                    },
                  ),
                ],
              ],
            ),
          );

          final resourcesSection = _buildSection(
            title: hasRso ? 'ЗАТРОНУТЫЕ РЕСУРСЫ И ДОМА' : 'ЗАТРОНУТЫЕ ДОМА',
            child: Column(
              children: [
                if (hasRso) ...[
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    secondary: IosSquircleIcon(icon: Icons.water_drop_rounded, color: AppTheme.accent(context), size: 32),
                    title: Text('Остановить ГВС', style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontWeight: FontWeight.w500)),
                    subtitle: Text(
                      allBoilersInactive
                          ? 'Остановлено: все котлы не работают'
                          : (state.stopHotWater
                              ? 'Жильцы без горячей воды'
                              : 'Горячая вода подаётся'),
                      style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(128), fontSize: 12),
                    ),
                    value: state.stopHotWater,
                    onChanged: allBoilersInactive
                        ? null
                        : (v) => controller.updateStopHotWater(
                              v,
                              totalBoilers: totalBoilers,
                            ),
                  ),
                  Divider(color: AppTheme.glassBorder(context)),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    secondary: IosSquircleIcon(icon: Icons.local_fire_department_rounded, color: AppTheme.red(context), size: 32),
                    title: Text('Остановить отопление', style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontWeight: FontWeight.w500)),
                    subtitle: Text(
                      allBoilersInactive
                          ? 'Остановлено: все котлы не работают'
                          : (state.stopHeating
                              ? 'Жильцы без отопления'
                              : 'Отопление подаётся'),
                      style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(128), fontSize: 12),
                    ),
                    value: state.stopHeating,
                    onChanged: allBoilersInactive
                        ? null
                        : (v) => controller.updateStopHeating(
                              v,
                              totalBoilers: totalBoilers,
                            ),
                  ),
                  if (!isManagementType && state.boilerHouseId != null) ...[
                    Divider(color: AppTheme.glassBorder(context)),
                    _buildHeatingNetworkLinkBlock(context, state, controller, mapData),
                    _buildTemporaryRepairBlock(context, state, controller),
                  ] else
                    Divider(color: AppTheme.glassBorder(context)),
                ],
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const IosSquircleIcon(icon: Icons.apartment_rounded, color: AppTheme.systemIndigo, size: 32),
                  title: Text('Выбрать дома', style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontWeight: FontWeight.w500)),
                  subtitle: Text(
                    'Выбрано: ${state.affectedHouseIds.length}',
                    style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(128)),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (state.affectedHouseIds.isNotEmpty)
                        IosStatusPill(label: '${state.affectedHouseIds.length}', color: AppTheme.accent(context)),
                      const SizedBox(width: 4),
                      Icon(Icons.chevron_right_rounded, color: Theme.of(context).colorScheme.onSurface.withAlpha(90)),
                    ],
                  ),
                  onTap: () => _showHouseSelector(context, ref, state, controller),
                ),
              ],
            ),
          );

          final showBoilersSection =
              hasRso && !isManagementType && state.boilerHouseId != null;
          final boilersSection = !showBoilersSection
              ? const SizedBox.shrink()
              : _buildBoilerSection(context, state, controller, mapData);

          final currentAudience = state.notificationConfig?.type ?? AudienceType.broadcast;
          final notificationsSection = _buildSection(
            title: 'УВЕДОМЛЕНИЯ ПРИ ПУБЛИКАЦИИ',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                IosSegmentedControl<AudienceType>(
                  segments: const {
                    AudienceType.broadcast: 'Всем',
                    AudienceType.roleBased: 'По ролям',
                    AudienceType.userBased: 'Выбранным',
                  },
                  selected: currentAudience,
                  onChanged: (v) {
                    controller.updateNotificationConfig(
                      NotificationConfig(
                        type: v,
                        userIds: state.notificationConfig?.userIds,
                        roleIds: state.notificationConfig?.roleIds,
                      ),
                    );
                  },
                ),
                if (currentAudience == AudienceType.userBased) ...[
                  const SizedBox(height: 12),
                  ListTile(
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius)),
                    tileColor: Theme.of(context).colorScheme.surfaceContainerHighest,
                    leading: IosSquircleIcon(icon: Icons.group_rounded, color: AppTheme.accent(context), size: 32),
                    title: Text('Выбрать получателей', style: TextStyle(color: Theme.of(context).colorScheme.onSurface)),
                    subtitle: Text(
                      'Выбрано: ${state.notificationConfig?.userIds?.length ?? 0}',
                      style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(128)),
                    ),
                    trailing: Icon(Icons.chevron_right_rounded, color: Theme.of(context).colorScheme.onSurface.withAlpha(90)),
                    onTap: () => _showUserSelector(context, ref, state, controller),
                  ),
                ],
                if (currentAudience == AudienceType.roleBased) ...[
                  const SizedBox(height: 12),
                  ListTile(
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius)),
                    tileColor: Theme.of(context).colorScheme.surfaceContainerHighest,
                    leading: const IosSquircleIcon(icon: Icons.admin_panel_settings_rounded, color: AppTheme.systemPurple, size: 32),
                    title: Text('Выбрать роли', style: TextStyle(color: Theme.of(context).colorScheme.onSurface)),
                    subtitle: Text(
                      'Выбрано: ${state.notificationConfig?.roleIds?.length ?? 0}',
                      style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(128)),
                    ),
                    trailing: Icon(Icons.chevron_right_rounded, color: Theme.of(context).colorScheme.onSurface.withAlpha(90)),
                    onTap: () => _showRoleSelector(context, ref, state, controller),
                  ),
                ],
              ],
            ),
          );

          final descriptionSection = _buildSection(
            title: 'ОПИСАНИЕ',
            child: TextFormField(
              initialValue: state.description,
              maxLines: 5,
              decoration: _inputDecoration('Детали инцидента, причины, принятые меры...'),
              style: TextStyle(color: Theme.of(context).colorScheme.onSurface),
              onChanged: controller.updateDescription,
            ),
          );

          return SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(hPad, 12, hPad, 32),
            child: Form(
              key: _formKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_conflictCtrl != null)
                    LiveConflictBanner(
                      controller: _conflictCtrl!,
                      entityLabel: 'Инцидент',
                      onCloseDeleted: () => Navigator.of(context).pop(),
                    ),
                  errorBanner,
                  if (isWide)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          flex: 6,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              mainInfoSection,
                              const SizedBox(height: 16),
                              resourcesSection,
                              if (showBoilersSection) ...[
                                const SizedBox(height: 16),
                                boilersSection,
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          flex: 5,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              assigneeAndTimeSection,
                              const SizedBox(height: 16),
                              notificationsSection,
                              const SizedBox(height: 16),
                              descriptionSection,
                            ],
                          ),
                        ),
                      ],
                    )
                  else ...[
                    mainInfoSection,
                    const SizedBox(height: 16),
                    assigneeAndTimeSection,
                    const SizedBox(height: 16),
                    resourcesSection,
                    if (showBoilersSection) ...[
                      const SizedBox(height: 16),
                      boilersSection,
                    ],
                    const SizedBox(height: 16),
                    notificationsSection,
                    const SizedBox(height: 16),
                    descriptionSection,
                  ],
                ],
              ),
            ),
          );
        },
        ),
      ),
    );
  }

  /// Блок привязки инцидента к участку теплотрассы / ТК и автоподбора
  /// зависимых домов вниз по графу (онлайн BFS + офлайн fallback).
  Widget _buildHeatingNetworkLinkBlock(
    BuildContext context,
    IncidentFormState state,
    IncidentFormController controller,
    MapDataState mapData,
  ) {
    final activeSegs = mapData.pipeSegments.where((s) {
      if (s.isDeleted) return false;
      if (state.boilerHouseId != null &&
          s.boilerHouseId != null &&
          s.boilerHouseId != state.boilerHouseId) {
        return false;
      }
      return true;
    }).toList();

    final activeNodes = mapData.networkNodes.where((n) {
      if (n.isDeleted) return false;
      if (n.nodeType != NetworkNodeType.heatChamber &&
          n.nodeType != NetworkNodeType.junction &&
          n.nodeType != NetworkNodeType.tee) {
        return false;
      }
      if (state.boilerHouseId != null &&
          n.boilerHouseId != null &&
          n.boilerHouseId != state.boilerHouseId) {
        return false;
      }
      return true;
    }).toList();

    final hasLocalPreset = state.pipeSegmentLocalUuid != null ||
        state.networkNodeLocalUuid != null ||
        widget.presetPipeSegmentLocalUuid != null ||
        widget.presetNetworkNodeLocalUuid != null;
    if (activeSegs.isEmpty &&
        activeNodes.isEmpty &&
        state.pipeSegmentId == null &&
        state.networkNodeId == null &&
        !hasLocalPreset) {
      return const SizedBox.shrink();
    }

    final items = <DropdownMenuItem<String?>>[
      const DropdownMenuItem<String?>(
        value: null,
        child: Text('Не привязан к участку теплосети'),
      ),
      for (final s in activeSegs)
        DropdownMenuItem<String?>(
          value: 'seg:${s.localUuid}',
          child: Text(
            'Участок: ${s.name?.isNotEmpty == true ? s.name! : (s.backendId != null ? "#${s.backendId}" : "офлайн")} (${s.shortMapLabel})',
            overflow: TextOverflow.ellipsis,
          ),
        ),
      for (final n in activeNodes)
        DropdownMenuItem<String?>(
          value: 'node:${n.localUuid}',
          child: Text(
            'Узел: ${n.displayName} (${n.nodeType.title})',
            overflow: TextOverflow.ellipsis,
          ),
        ),
    ];

    String? selectedKey;
    for (final s in activeSegs) {
      if ((state.pipeSegmentLocalUuid != null && s.localUuid == state.pipeSegmentLocalUuid) ||
          (state.pipeSegmentId != null && s.backendId == state.pipeSegmentId)) {
        selectedKey = 'seg:${s.localUuid}';
        break;
      }
    }
    if (selectedKey == null) {
      for (final n in activeNodes) {
        if ((state.networkNodeLocalUuid != null && n.localUuid == state.networkNodeLocalUuid) ||
            (state.networkNodeId != null && n.backendId == state.networkNodeId)) {
          selectedKey = 'node:${n.localUuid}';
          break;
        }
      }
    }

    final canComputeDownstream = state.pipeSegmentId != null ||
        state.networkNodeId != null ||
        hasLocalPreset;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 6),
        Row(
          children: [
            const IosSquircleIcon(
              icon: Icons.timeline_rounded,
              color: Color(0xFF1D6FE2),
              size: 28,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Участок теплотрассы / ТК',
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurface,
                  fontWeight: FontWeight.w600,
                  fontSize: 13.5,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<String?>(
          key: ValueKey('hn_link_${state.boilerHouseId}_$selectedKey'),
          initialValue: selectedKey,
          isExpanded: true,
          dropdownColor: Theme.of(context).colorScheme.surface,
          decoration: _inputDecoration('Участок трубы или тепловая камера'),
          items: items,
          onChanged: (val) {
            if (val == null) {
              controller.updatePipeSegment(null, localUuid: null);
              controller.updateNetworkNode(null, localUuid: null);
            } else if (val.startsWith('seg:')) {
              final uuid = val.substring(4);
              PipeSegmentModel? matched;
              for (final s in activeSegs) {
                if (s.localUuid == uuid) {
                  matched = s;
                  break;
                }
              }
              final mid = matched != null ? polylineMidpoint(matched.coordinates) : null;
              controller.updatePipeSegment(
                matched?.backendId,
                localUuid: uuid,
                defectLatitude: mid?.latitude,
                defectLongitude: mid?.longitude,
              );
            } else if (val.startsWith('node:')) {
              final uuid = val.substring(5);
              NetworkNodeModel? matched;
              for (final n in activeNodes) {
                if (n.localUuid == uuid) {
                  matched = n;
                  break;
                }
              }
              controller.updateNetworkNode(
                matched?.backendId,
                localUuid: uuid,
                defectLatitude: matched?.latitude,
                defectLongitude: matched?.longitude,
              );
            }
          },
        ),
        if (canComputeDownstream) ...[
          const SizedBox(height: 10),
          SizedBox(
            height: 42,
            child: OutlinedButton.icon(
              onPressed: state.isComputingDownstream
                  ? null
                  : () => controller.pickDownstreamAffectedHouses(
                        localNodes: mapData.networkNodes,
                        localSegments: mapData.pipeSegments,
                        localLocations: mapData.locations,
                        pipeSegmentLocalUuid: widget.presetPipeSegmentLocalUuid,
                        networkNodeLocalUuid: widget.presetNetworkNodeLocalUuid,
                      ),
              icon: state.isComputingDownstream
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.account_tree_rounded, size: 18),
              label: const Text(
                'Подобрать дома по графу ниже порыва',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ],
        if (state.downstreamSummary != null) ...[
          const SizedBox(height: 10),
          IosGlassCard(
            tintColor: const Color(0xFF0D9488),
            padding: const EdgeInsets.all(10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.hub_rounded,
                  size: 18,
                  color: Color(0xFF0D9488),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        state.downstreamSummary!,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Диспетчер может скорректировать список домов вручную ниже.',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: Theme.of(context).colorScheme.onSurface.withAlpha(150),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 6),
        Divider(color: AppTheme.glassBorder(context)),
      ],
    );
  }

  /// Блок отметки временного ремонта (хомут / латка / времянка ОЗП) на инциденте.
  Widget _buildTemporaryRepairBlock(
    BuildContext context,
    IncidentFormState state,
    IncidentFormController controller,
  ) {
    final cs = Theme.of(context).colorScheme;
    final selectedType = TemporaryRepairType.fromWire(state.temporaryRepairType);
    const amber = Color(0xFFF59E0B);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          key: const ValueKey('incident_temp_repair_switch'),
          contentPadding: EdgeInsets.zero,
          secondary: const IosSquircleIcon(
            icon: Icons.build_rounded,
            color: amber,
            size: 28,
          ),
          title: Text(
            'Временный ремонт (хомут / латка)',
            style: TextStyle(
              color: cs.onSurface,
              fontWeight: FontWeight.w500,
              fontSize: 14,
            ),
          ),
          subtitle: Text(
            state.isTemporaryRepair
                ? 'Будет отмечен янтарным значком на карте в плане ОЗП'
                : 'Отметить, если поставлен хомут или времянка до перекладки',
            style: TextStyle(color: cs.onSurface.withAlpha(135), fontSize: 12),
          ),
          value: state.isTemporaryRepair,
          onChanged: controller.updateTemporaryRepair,
        ),
        if (state.isTemporaryRepair) ...[
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              children: TemporaryRepairType.values.map((t) {
                return ChoiceChip(
                  key: ValueKey('incident_temp_repair_type_${t.wire}'),
                  label: Text(t.title),
                  selected: selectedType == t,
                  selectedColor: amber.withValues(alpha: 0.25),
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => controller.updateTemporaryRepairType(t.wire),
                );
              }).toList(),
            ),
          ),
        ],
        Divider(color: AppTheme.glassBorder(context)),
      ],
    );
  }

  Widget _gisSchedule(BuildContext context, IncidentResponse incident, IncidentFormState state) {
    final theme = Theme.of(context);
    final registered = state.startedAt;
    final deadline = state.finishedAt;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius),
        color: theme.colorScheme.surfaceContainerHighest,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Регистрация в ГИС ЖКХ', style: theme.textTheme.labelMedium),
          Text(
            registered == null ? 'Дата не указана в файле' : gisAppealTime(registered),
            style: theme.textTheme.titleMedium,
          ),
          const Divider(height: 22),
          if (incident.isGisWithdrawn)
            const Text('Обращение отозвано в ГИС ЖКХ')
          else if (incident.gisAnswerNotRequired)
            const Text('По отметке ГИС ответ не требуется')
          else ...[
            Text('Срок ответа · 10 дней с регистрации', style: theme.textTheme.labelMedium),
            Text(
              deadline == null ? 'Срок не рассчитан' : gisAppealTime(deadline),
              style: theme.textTheme.titleMedium?.copyWith(
                color: incident.isOverdue ? AppTheme.red(context) : null,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSection({required String title, required Widget child}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        IosSectionHeader(title, padding: const EdgeInsets.fromLTRB(4, 0, 4, 8)),
        BaseCard(child: child),
      ],
    );
  }

  /// Секция "СОСТОЯНИЕ КОТЛОВ": чипы котлов + тумблер + статус-индикатор
  Widget _buildBoilerSection(
    BuildContext context,
    IncidentFormState state,
    IncidentFormController controller,
    MapDataState mapData,
  ) {
    // Ищем котельную по всему списку (независимо от фильтров)
    final selectedBh = state.boilerHouseId != null
        ? mapData.boilerHouses.where((b) => b.id == state.boilerHouseId).firstOrNull
        : null;
    // Если totalBoilersCount не задан в БД — используем локальный стейт формы
    final serverBoilerCount = selectedBh?.totalBoilersCount;
    final totalBoilers = (serverBoilerCount != null && serverBoilerCount > 0)
        ? serverBoilerCount
        : (state.boilerHouseId != null ? _localBoilerCount : 0);
    final boilerHouseNotSelected = state.boilerHouseId == null;
    final usingLocalCount = serverBoilerCount == null || serverBoilerCount == 0;
    final allBoilersInactive =
        totalBoilers > 0 && state.inactiveBoilers.length >= totalBoilers;

    return _buildSection(
      title: 'СОСТОЯНИЕ КОТЛОВ',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Placeholder: котельная не выбрана ──
          if (boilerHouseNotSelected) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8.0),
              child: Row(
                children: [
                  Icon(Icons.info_outline, size: 16, color: Theme.of(context).colorScheme.onSurface.withAlpha(100)),
                  const SizedBox(width: 8),
                  Text(
                    'Сначала выберите котельную выше',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurface.withAlpha(120),
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
          ]

          // ── Чипы котлов (всегда если котельная выбрана) ──
          else ...[
            // Предупреждение + ручной счётчик если totalBoilersCount не задан
            if (usingLocalCount) ...[
              IosGlassCard(
                tintColor: AppTheme.orange(context),
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                borderRadius: 14,
                child: Row(
                  children: [
                    Icon(Icons.info_outline_rounded, size: 16, color: AppTheme.orange(context)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Кол-во котлов не задано в котельной — укажите для этого '
                        'инцидента (в котельной не сохранится):',
                        style: TextStyle(color: AppTheme.orange(context), fontSize: 11.5),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IosCircleIconButton(
                      icon: Icons.remove_rounded,
                      size: 28,
                      iconSize: 16,
                      onPressed: _localBoilerCount > 1
                          ? () => setState(() => _localBoilerCount--)
                          : null,
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: Text(
                        '$_localBoilerCount',
                        style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontWeight: FontWeight.bold, fontSize: 16),
                      ),
                    ),
                    IosCircleIconButton(
                      icon: Icons.add_rounded,
                      size: 28,
                      iconSize: 16,
                      onPressed: _localBoilerCount < 20
                          ? () => setState(() => _localBoilerCount++)
                          : null,
                    ),
                  ],
                ),
              ),
            ],
            // Единый выбор котлов / групп и индивидуальные свойства каждого выбранного котла (без дублей!)
            IncidentEquipmentDefectPicker(
              boilerHouseId: state.boilerHouseId!,
              totalBoilers: totalBoilers,
              inactiveBoilers: state.inactiveBoilers,
              supplyFullyStopped: state.supplyFullyStopped,
              unitImpacts: state.unitImpacts,
              rootCauseSummary: state.rootCauseSummary,
              defects: state.equipmentDefects,
              onToggleUnitImpact: ({
                unitId,
                unitLocalUuid,
                boilerNumber,
                unitName,
                unitType = 'boiler',
                unitPowerMw,
              }) =>
                  controller.toggleUnitImpact(
                unitId: unitId,
                unitLocalUuid: unitLocalUuid,
                boilerNumber: boilerNumber,
                unitName: unitName,
                unitType: unitType,
                unitPowerMw: unitPowerMw,
                totalBoilers: totalBoilers,
              ),
              onRemoveUnitImpact: (key) =>
                  controller.removeUnitImpact(key, totalBoilers: totalBoilers),
              onUnitModeChanged: (key, mode, {unitPowerMw}) =>
                  controller.updateUnitImpactMode(
                key,
                mode,
                unitPowerMw: unitPowerMw,
                totalBoilers: totalBoilers,
              ),
              onUnitPowerLossChanged: (
                key, {
                percent,
                mw,
                gcalH,
                unitPowerMw,
                clear = false,
              }) =>
                  controller.updateUnitImpactPowerLoss(
                key,
                percent: percent,
                mw: mw,
                gcalH: gcalH,
                unitPowerMw: unitPowerMw,
                clear: clear,
                totalBoilers: totalBoilers,
              ),
              onUnitRootCauseChanged: controller.updateUnitImpactRootCause,
              onPassportUnitsLoaded: controller.rebindUnitImpactsFromPassport,
              onRootCauseChanged: controller.updateRootCauseSummary,
              onAddDefect: controller.addEquipmentDefect,
              onUpdateDefect: controller.updateEquipmentDefect,
              onRemoveDefect: controller.removeEquipmentDefect,
            ),
            Divider(height: 20, color: AppTheme.glassBorder(context)),
          ],

          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: Text(
              'Подача теплоносителя прекращена',
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurface,
                fontSize: 14,
                fontWeight: FontWeight.w500,
              ),
            ),
            subtitle: Text(
              allBoilersInactive
                  ? 'Все котлы остановлены — подача ГВС и отопления невозможна'
                  : (state.supplyFullyStopped
                      ? (state.inactiveBoilers.isEmpty
                          ? 'ГВС и отопление остановлены (котлы в работе — останов на сети / вводе)'
                          : 'Теплоноситель не подаётся · ГВС и отопление остановлены')
                      : (state.stopHotWater || state.stopHeating
                          ? 'Подача идёт частично (остановлено: ${[
                              if (state.stopHotWater) 'ГВС',
                              if (state.stopHeating) 'отопление',
                            ].join(', ')})'
                          : 'Теплоноситель подаётся · ГВС и отопление в работе')),
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurface.withAlpha(128),
                fontSize: 12,
              ),
            ),
            secondary: IosSquircleIcon(
              icon: state.supplyFullyStopped
                  ? Icons.cancel_outlined
                  : Icons.check_circle_outline_rounded,
              color: state.supplyFullyStopped ? AppTheme.red(context) : AppTheme.green(context),
              size: 32,
            ),
            value: state.supplyFullyStopped,
            onChanged: allBoilersInactive
                ? null
                : (value) => controller.updateSupplyFullyStopped(value, totalBoilers: totalBoilers),
          ),

          // ── Итог по инциденту: котлы + услуги ──
          const SizedBox(height: 8),
          _buildBoilerStatusIndicator(context, state, totalBoilers),
        ],
      ),
    );
  }

  /// Цветной статус-индикатор в нижней части секции
  /// Итог по инциденту: что с котлами И что с услугами.
  ///
  /// Раньше индикатор смотрел только на котлы и мог написать «Все котлы
  /// работают / Подача в штатном режиме» у инцидента, в котором ГВС и
  /// отопление отключены — то есть прямо противоречил двум тумблерам выше.
  /// Также он исчезал при totalBoilers == 0 (котельная не выбрана), и форма
  /// вообще не показывала, что проблема не указана.
  Widget _buildBoilerStatusIndicator(
    BuildContext context,
    IncidentFormState state,
    int totalBoilers,
  ) {
    final stoppedServices = <String>[
      if (state.stopHotWater) 'ГВС',
      if (state.stopHeating) 'отопление',
    ];
    final inactiveCount = state.inactiveBoilers.length;
    final allInactive = totalBoilers > 0 && inactiveCount >= totalBoilers;
    final tempRepairLabel = state.isTemporaryRepair
        ? TemporaryRepairType.fromWire(state.temporaryRepairType).title
        : null;

    final Color toneColor;
    final IconData statusIcon;
    final String statusText;
    final String subText;

    // Описание состояния котлов — одной фразой, переиспользуется ниже.
    final String boilerPart;
    if (totalBoilers == 0) {
      boilerPart = '';
    } else if (allInactive) {
      boilerPart = 'все $totalBoilers котлов не работают';
    } else if (inactiveCount == 0) {
      boilerPart = 'все котлы в работе';
    } else {
      boilerPart = '$inactiveCount из $totalBoilers котлов не работают';
    }

    final servicesPart = stoppedServices.isEmpty
        ? 'ГВС и отопление подаются'
        : 'остановлено: ${stoppedServices.join(', ')}';

    if (allInactive) {
      toneColor = AppTheme.red(context);
      statusIcon = Icons.error_rounded;
      statusText = 'Полная остановка котельной';
      subText = [
        boilerPart,
        servicesPart,
        if (tempRepairLabel != null) 'врем. ремонт: $tempRepairLabel',
      ].where((s) => s.isNotEmpty).join(' • ');
    } else if (state.supplyFullyStopped) {
      toneColor = AppTheme.red(context);
      statusIcon = Icons.error_rounded;
      statusText = 'Подача теплоносителя прекращена';
      subText = [
        inactiveCount == 0
            ? 'котлы исправны (останов на теплосети / насосах / вводе)'
            : boilerPart,
        servicesPart,
        if (tempRepairLabel != null) 'врем. ремонт: $tempRepairLabel',
      ].where((s) => s.isNotEmpty).join(' • ');
    } else if (inactiveCount > 0) {
      toneColor = AppTheme.orange(context);
      statusIcon = Icons.warning_amber_rounded;
      statusText = 'Частичная остановка котлов';
      subText = [
        boilerPart,
        servicesPart,
        if (tempRepairLabel != null) 'врем. ремонт: $tempRepairLabel',
      ].where((s) => s.isNotEmpty).join(' • ');
    } else if (state.unitImpacts.isNotEmpty) {
      toneColor = AppTheme.orange(context);
      statusIcon = Icons.trending_down_rounded;
      final hasReduced =
          state.unitImpacts.any((u) => u.operatingMode == 'reduced_power');
      statusText = hasReduced
          ? 'Снижение мощности оборудования'
          : 'Работа с дефектом оборудования';
      final lossPart = state.powerLossMw != null && state.powerLossMw! > 0
          ? 'потеря −${state.powerLossMw!.toStringAsFixed(2)} МВт'
          : '';
      subText = [
        'Агрегатов: ${state.unitImpacts.length}',
        if (lossPart.isNotEmpty) lossPart,
        servicesPart,
        if (tempRepairLabel != null) 'врем. ремонт: $tempRepairLabel',
      ].where((s) => s.isNotEmpty).join(' • ');
    } else if (stoppedServices.isNotEmpty) {
      toneColor = AppTheme.orange(context);
      statusIcon = Icons.warning_amber_rounded;
      statusText = 'Частичное ограничение подачи';
      subText = [
        servicesPart,
        if (boilerPart.isNotEmpty) boilerPart,
        if (tempRepairLabel != null) 'врем. ремонт: $tempRepairLabel',
      ].join(' • ');
    } else if (tempRepairLabel != null) {
      toneColor = const Color(0xFFF59E0B);
      statusIcon = Icons.build_rounded;
      statusText = 'Временный ремонт ($tempRepairLabel) без отключения';
      subText = [
        if (boilerPart.isNotEmpty) boilerPart,
        servicesPart,
      ].join(' • ');
    } else {
      toneColor = AppTheme.green(context);
      statusIcon = Icons.check_circle_outline_rounded;
      statusText = 'Инцидент без отключения подачи';
      subText = [
        if (boilerPart.isNotEmpty) boilerPart,
        servicesPart,
      ].join(' • ');
    }

    return IosGlassCard(
      tintColor: toneColor,
      borderRadius: 14,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          IosSquircleIcon(icon: statusIcon, color: toneColor, size: 30),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  statusText,
                  style: TextStyle(
                    color: toneColor,
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                  ),
                ),
                Text(
                  subText,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurface.withAlpha(170),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }


  /// Выбор типа из каталога + подстановка серьёзности и ресурсов.
  ///
  /// Подсказки правимы: тип задаёт разумное значение по умолчанию, а не
  /// запрещает менять. При РЕДАКТИРОВАНИИ серьёзность не перетираем,
  /// если оператор уже выставил её осознанно — иначе правка типа
  /// молча сбрасывала бы приоритет инцидента.
  Future<void> _pickType(
    IncidentFormState state,
    IncidentFormController controller,
  ) async {
    final orgFn = ref.read(currentOrganizationFunctionProvider);
    final picked = await IncidentTypePicker.show(
      context,
      selected: state.title.isEmpty ? null : state.title,
      organizationFunction: orgFn,
    );
    if (picked == null) return;
    controller.updateTitle(picked);

    final isMgmt = IncidentTypeCatalog.isManagementType(picked);
    if (!orgFn.hasRso || isMgmt) {
      // Управляющая компания котлами не занимается: сбрасываем котельную,
      // котлы, дефекты оборудования и привязку к теплосети.
      controller.updateBoilerHouse(null);
    }

    final isNew = widget.initialIncident == null;
    final severity = IncidentTypeCatalog.suggestedSeverity(picked);
    if (severity != null && (isNew || state.severity.isEmpty)) {
      controller.updateSeverity(severity);
    }
    if (!orgFn.hasRso) {
      controller.updateStopHeating(false);
      controller.updateStopHotWater(false);
      return;
    }
    if (isNew) {
      final (heating, hotWater) =
          IncidentTypeCatalog.suggestedResources(picked);
      if (isMgmt) {
        controller.updateStopHeating(heating);
        controller.updateStopHotWater(hotWater);
      } else {
        if (heating) controller.updateStopHeating(true);
        if (hotWater) controller.updateStopHotWater(true);
      }
    }
  }

  InputDecoration _inputDecoration(String label) {
    return InputDecoration(
      labelText: label,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
    );
  }

  void _showHouseSelector(
    BuildContext context,
    WidgetRef ref,
    IncidentFormState state,
    IncidentFormController controller,
  ) {
    final mapData = ref.read(mapDataProvider);
    final hasRso = ref.read(currentOrganizationFunctionProvider).hasRso;
    if (mapData.directory != null) {
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => PagedIncidentHouses(
          incident: widget.initialIncident,
          boilerHouseId: hasRso ? state.boilerHouseId : null,
          assignedOnly: hasRso && state.boilerHouseId == null,
          boilerAddresses: {
            if (hasRso) for (final bh in mapData.boilerHouses) bh.id: bh.address,
          },
        ),
      );
      return;
    }
    final boilerHouseById = {
      if (hasRso)
        for (final bh in mapData.boilerHouses) bh.id: bh.address,
    };
    final baseHouses = !hasRso
        ? mapData.locations.toList()
        : (state.boilerHouseId != null
            ? mapData.locations
                .where((loc) => loc.boilerHouseId == state.boilerHouseId)
                .toList()
            : mapData.locations
                .where(
                  (loc) =>
                      (loc.boilerHouseId != null && loc.boilerHouseId! > 0) ||
                      state.affectedHouseIds.contains(loc.id),
                )
                .toList());

    if (baseHouses.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            !hasRso
                ? 'В базе пока нет домов'
                : (state.boilerHouseId != null
                    ? 'У выбранной котельной нет привязанных домов'
                    : 'Нет домов, привязанных к котельным'),
          ),
        ),
      );
      return;
    }

    final mcNames = <String>{
      for (final h in baseHouses)
        if ((h.managementCompanyName ?? '').trim().isNotEmpty)
          h.managementCompanyName!.trim(),
    }.toList()
      ..sort();

    final searchCtrl = TextEditingController();
    var searchQuery = '';
    String? selectedMc;
    HouseBuildingKind? kind;
    final kinds = houseKindsOf(baseHouses);

    showModalBottomSheet(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius)),
      ),
      builder: (context) {
        return StatefulBuilder(
          builder: (sheetCtx, setSheetState) {
            return Consumer(
              builder: (context, modalRef, child) {
                final modalState = modalRef.watch(incidentFormControllerProvider(widget.initialIncident));
                final filteredHouses = AddressSearchQuery(searchQuery).houses(
                  baseHouses.where((h) =>
                      (kind == null || resolveHouseBuildingKind(h) == kind) &&
                      (selectedMc == null || (h.managementCompanyName ?? '').trim() == selectedMc)),
                  boilers: boilerHouseById,
                );
                final allSelected = filteredHouses.isNotEmpty &&
                    filteredHouses.every((h) => modalState.affectedHouseIds.contains(h.id));
                return IncidentHouseSheet(
                  controls: Column(
                      children: [
                        IosSheetHeader(
                          title: state.boilerHouseId == null
                              ? 'Выбор домов (по котельным)'
                              : 'Выбор домов',
                          subtitle:
                              'Выбрано ${modalState.affectedHouseIds.length} · показано ${filteredHouses.length}',
                          icon: Icons.apartment_rounded,
                          iconColor: AppTheme.accent(context),
                          actions: [
                            IncidentHouseSheet.selectionButton(
                              context,
                              onPressed: filteredHouses.isEmpty
                                  ? null
                                  : () {
                                      final visibleIds =
                                          filteredHouses.map((h) => h.id).toList();
                                      controller.toggleAllHouses(visibleIds);
                                    },
                              label: allSelected ? 'Снять все' : 'Выбрать все',
                            ),
                          ],
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
                          child: IosSearchBar(
                            controller: searchCtrl,
                            hintText: hasRso
                                ? 'Поиск по адресу, котельной или УК...'
                                : 'Поиск по адресу или УК...',
                            onChanged: (v) => setSheetState(() => searchQuery = v),
                            onClear: () => setSheetState(() => searchQuery = ''),
                          ),
                        ),
                        HouseKindFilter(
                          value: kind,
                          kinds: kinds,
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                          onChanged: (value) => setSheetState(() => kind = value),
                        ),
                        if (mcNames.isNotEmpty)
                          SizedBox(
                            height: 40,
                            child: ListView(
                              scrollDirection: Axis.horizontal,
                              padding: const EdgeInsets.symmetric(horizontal: 16),
                              children: [
                                Padding(
                                  padding: const EdgeInsets.only(right: 6),
                                  child: ChoiceChip(
                                    label: const Text('Все УК'),
                                    selected: selectedMc == null,
                                    onSelected: (_) =>
                                        setSheetState(() => selectedMc = null),
                                  ),
                                ),
                                for (final mc in mcNames)
                                  Padding(
                                    padding: const EdgeInsets.only(right: 6),
                                    child: ChoiceChip(
                                      label: Text(mc),
                                      selected: selectedMc == mc,
                                      onSelected: (_) => setSheetState(
                                        () => selectedMc = selectedMc == mc ? null : mc,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                      ],
                  ),
                  results: (scrollController) => filteredHouses.isEmpty
                              ? SingleChildScrollView(
                                  controller: scrollController,
                                  child: Text(
                                    'Дома не найдены',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onSurface
                                          .withAlpha(140),
                                    ),
                                  ),
                                )
                              : ListView.builder(
                                  controller: scrollController,
                                  itemCount: filteredHouses.length,
                                  itemBuilder: (context, index) {
                                    final house = filteredHouses[index];
                                    final isSelected =
                                        modalState.affectedHouseIds.contains(house.id);
                                    final mc =
                                        (house.managementCompanyName ?? '').trim();
                                    final bhAddr = hasRso &&
                                            state.boilerHouseId == null &&
                                            house.boilerHouseId != null
                                        ? (boilerHouseById[house.boilerHouseId!] ?? '')
                                            .trim()
                                        : '';
                                    final subParts = <String>[
                                      houseRegistryLabel(house),
                                      if (bhAddr.isNotEmpty) 'Котельная: $bhAddr',
                                      if (mc.isNotEmpty) 'УК: $mc',
                                    ];
                                    return SwitchListTile.adaptive(
                                      title: Text(
                                        compactHouseAddress(house.name, query: searchQuery).label,
                                        semanticsLabel: house.name,
                                        style: TextStyle(
                                          color: Theme.of(context).colorScheme.onSurface,
                                        ),
                                      ),
                                      subtitle: subParts.isNotEmpty
                                          ? Text(
                                              subParts.join(' · '),
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: Theme.of(context)
                                                    .colorScheme
                                                    .onSurface
                                                    .withAlpha(140),
                                              ),
                                            )
                                          : null,
                                      value: isSelected,
                                      onChanged: (_) => controller.toggleHouse(house.id),
                                    );
                                  },
                                ),
                );
              },
            );
          },
        );
      },
    ).whenComplete(searchCtrl.dispose);
  }

  void _showUserSelector(
    BuildContext context,
    WidgetRef ref,
    IncidentFormState state,
    IncidentFormController controller,
  ) {
    final usersAsync = ref.read(usersProvider);
    final users = usersAsync.value ?? [];

    showModalBottomSheet(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius)),
      ),
      builder: (context) {
        return Consumer(
          builder: (context, modalRef, child) {
            final modalState = modalRef.watch(incidentFormControllerProvider(widget.initialIncident));
            final selectedUserIds = Set<int>.from(modalState.notificationConfig?.userIds ?? []);
            final allIds = users.map((u) => u.id).toList();
            final allIncluded = allIds.isNotEmpty && allIds.every((id) => selectedUserIds.contains(id));

            return DraggableScrollableSheet(
              expand: false,
              initialChildSize: 0.7,
              builder: (context, scrollController) {
                return Column(
                  children: [
                    IosSheetHeader(
                      title: 'Выбор пользователей',
                      subtitle: 'Выбрано ${selectedUserIds.length} из ${users.length}',
                      icon: Icons.group_rounded,
                      iconColor: AppTheme.accent(context),
                      actions: [
                        TextButton(
                          onPressed: () {
                            if (allIncluded) {
                              controller.updateNotificationConfig(NotificationConfig(type: AudienceType.userBased, userIds: []));
                            } else {
                              controller.updateNotificationConfig(NotificationConfig(type: AudienceType.userBased, userIds: allIds));
                            }
                          },
                          child: Text(allIncluded ? 'Снять всех' : 'Выбрать всех'),
                        ),
                      ],
                    ),
                    Expanded(
                      child: ListView.builder(
                        controller: scrollController,
                        itemCount: users.length,
                        itemBuilder: (context, index) {
                          final user = users[index];
                          final isSelected = selectedUserIds.contains(user.id);
                          return SwitchListTile.adaptive(
                            title: Text(user.formattedDisplayName, style: TextStyle(color: Theme.of(context).colorScheme.onSurface)),
                            value: isSelected,
                            onChanged: (v) {
                              if (v) {
                                selectedUserIds.add(user.id);
                              } else {
                                selectedUserIds.remove(user.id);
                              }
                              controller.updateNotificationConfig(
                                NotificationConfig(type: AudienceType.userBased, userIds: selectedUserIds.toList()),
                              );
                            },
                          );
                        },
                      ),
                    ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }
  void _showRoleSelector(
    BuildContext context,
    WidgetRef ref,
    IncidentFormState state,
    IncidentFormController controller,
  ) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius)),
      ),
      builder: (context) {
        return Consumer(
          builder: (context, modalRef, child) {
            final modalState = modalRef.watch(incidentFormControllerProvider(widget.initialIncident));
            final selectedRoles = Set<String>.from(modalState.notificationConfig?.roleIds ?? []);
            final allRoles = UserRole.values.map((r) => r.serverValue).toList();
            final allIncluded = allRoles.every((r) => selectedRoles.contains(r));

            return DraggableScrollableSheet(
              expand: false,
              initialChildSize: 0.7,
              builder: (context, scrollController) {
                return Column(
                  children: [
                    IosSheetHeader(
                      title: 'Выбор ролей',
                      subtitle: 'Выбрано ${selectedRoles.length} из ${UserRole.values.length}',
                      icon: Icons.admin_panel_settings_rounded,
                      iconColor: AppTheme.systemPurple,
                      actions: [
                        TextButton(
                          onPressed: () {
                            if (allIncluded) {
                              controller.updateNotificationRoles([]);
                            } else {
                              controller.updateNotificationRoles(allRoles);
                            }
                          },
                          child: Text(allIncluded ? 'Снять все' : 'Выбрать все'),
                        ),
                      ],
                    ),
                    Expanded(
                      child: ListView.builder(
                        controller: scrollController,
                        itemCount: UserRole.values.length,
                        itemBuilder: (context, index) {
                          final role = UserRole.values[index];
                          final isSelected = selectedRoles.contains(role.serverValue);
                          return SwitchListTile.adaptive(
                            title: Text(role.title, style: TextStyle(color: Theme.of(context).colorScheme.onSurface)),
                            value: isSelected,
                            onChanged: (v) {
                              if (v) {
                                selectedRoles.add(role.serverValue);
                              } else {
                                selectedRoles.remove(role.serverValue);
                              }
                              controller.updateNotificationRoles(selectedRoles.toList());
                            },
                          );
                        },
                      ),
                    ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }
}


/// Поле «Тип инцидента»: показывает выбранное и открывает каталог.
///
/// Отдельный виджет, а не `TextFormField`: валидация обязательности
/// нужна прежняя, а ввод — через селектор.
class _TypeField extends StatelessWidget {
  final String value;
  final VoidCallback onPick;

  const _TypeField({required this.value, required this.onPick});

  @override
  Widget build(BuildContext context) {
    final empty = value.trim().isEmpty;
    final known = IncidentTypeCatalog.isKnown(value);
    return FormField<String>(
      initialValue: value,
      validator: (_) => empty ? 'Выберите тип инцидента' : null,
      builder: (field) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: onPick,
            borderRadius: BorderRadius.circular(8),
            child: InputDecorator(
              decoration: InputDecoration(
                labelText: 'Тип инцидента',
                errorText: field.errorText,
                // Своему типу — пометка: видно, что он не из каталога,
                // и журнал по нему не сгруппируется.
                helperText: empty
                    ? 'Ресурсоснабжение или управляющая компания'
                    : (known ? null : 'Свой вариант'),
                suffixIcon: const Icon(Icons.chevron_right_rounded),
              ),
              child: Text(
                empty ? 'Выберите тип' : value,
                style: TextStyle(
                  fontSize: 15,
                  color: empty
                      ? Theme.of(context).colorScheme.onSurface.withAlpha(120)
                      : Theme.of(context).colorScheme.onSurface,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
