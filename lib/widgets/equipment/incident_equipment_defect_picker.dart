/// Единый инженерный блок выбора котлов / общекотельных групп и детализации
/// их состояния, снижения мощности, сломанных запчастей, причин и заявок на замену
/// внутри `IncidentFormScreen` и `HouseIncidentFormDialog`.
///
/// Ключевые принципы UX:
/// - **Нет дублирования котлов:** один ряд чипов `Котёл 1..N` (+ опциональные
///   общекотельные группы).
/// - **1-тап старт:** при первом нажатии на `Котёл 1` он сразу отмечается
///   (красный «Аварийный останов») и прямо под чипами раскрывается его карточка
///   свойств — режим, потеря мощности (%, МВт, Гкал/ч), детали из паспорта / быстрые
///   категории, «Было → Стало», причина и заявка «что заменить».
/// - **Несколько котлов независимо:** можно выбрать `Котёл 2`, `Котёл 3` или
///   насосную группу — для каждого открывается отдельная карточка со своим режимом,
///   своим падением мощности, своими запчастями и своей причиной, а внизу
///   считается общий баланс мощности всей котельной.
/// - Всё опционально и НЕ блокирует быстрое сохранение в 3 часа ночи.
///
/// Кроссплатформенный (Web/Mobile).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../models/equipment_models.dart';
import '../../services/equipment_service.dart';
import '../../utils/app_theme.dart';
import 'equipment_unit_detail_sheet.dart';

class IncidentEquipmentDefectPicker extends ConsumerStatefulWidget {
  final int boilerHouseId;
  final int totalBoilers;
  final Set<int> inactiveBoilers;
  final bool supplyFullyStopped;
  final List<IncidentEquipmentUnitImpact> unitImpacts;
  final String? rootCauseSummary;
  final List<IncidentEquipmentDefectDraft> defects;

  final void Function({
    int? unitId,
    String? unitLocalUuid,
    int? boilerNumber,
    String? unitName,
    String unitType,
    double? unitPowerMw,
  }) onToggleUnitImpact;
  final ValueChanged<String> onRemoveUnitImpact;
  final void Function(String unitKey, String? mode, {double? unitPowerMw})
      onUnitModeChanged;
  final void Function(
    String unitKey, {
    double? percent,
    double? mw,
    double? gcalH,
    double? unitPowerMw,
    bool clear,
  }) onUnitPowerLossChanged;
  final void Function(String unitKey, String? cause) onUnitRootCauseChanged;
  final ValueChanged<List<BoilerEquipmentUnitModel>>? onPassportUnitsLoaded;
  final ValueChanged<String?>? onRootCauseChanged;
  final void Function(IncidentEquipmentDefectDraft defect) onAddDefect;
  final void Function(int index, IncidentEquipmentDefectDraft defect) onUpdateDefect;
  final void Function(int index) onRemoveDefect;

  const IncidentEquipmentDefectPicker({
    super.key,
    required this.boilerHouseId,
    required this.totalBoilers,
    required this.inactiveBoilers,
    required this.supplyFullyStopped,
    required this.unitImpacts,
    this.rootCauseSummary,
    required this.defects,
    required this.onToggleUnitImpact,
    required this.onRemoveUnitImpact,
    required this.onUnitModeChanged,
    required this.onUnitPowerLossChanged,
    required this.onUnitRootCauseChanged,
    this.onPassportUnitsLoaded,
    this.onRootCauseChanged,
    required this.onAddDefect,
    required this.onUpdateDefect,
    required this.onRemoveDefect,
  });

  @override
  ConsumerState<IncidentEquipmentDefectPicker> createState() =>
      _IncidentEquipmentDefectPickerState();
}

class _IncidentEquipmentDefectPickerState
    extends ConsumerState<IncidentEquipmentDefectPicker> {
  static const _uuid = Uuid();
  final Map<int, List<EquipmentComponentModel>> _componentsByUnitId = {};
  final Set<int> _loadingUnitIds = {};
  final Set<String> _collapsedKeys = {};
  bool _showGeneralBlock = false;
  late final TextEditingController _generalCauseCtrl;
  String? _lastBoundUnitsSignature;

  @override
  void initState() {
    super.initState();
    _generalCauseCtrl =
        TextEditingController(text: widget.rootCauseSummary ?? '');
    _ensureComponentsLoadedForImpacts(widget.unitImpacts);
  }

  @override
  void dispose() {
    _generalCauseCtrl.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant IncidentEquipmentDefectPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.boilerHouseId != oldWidget.boilerHouseId) {
      _componentsByUnitId.clear();
      _loadingUnitIds.clear();
      _collapsedKeys.clear();
      _lastBoundUnitsSignature = null;
    }
    _ensureComponentsLoadedForImpacts(widget.unitImpacts);

    // Новые добавленные котлы всегда раскрываем сразу
    final oldKeys = oldWidget.unitImpacts.map((u) => u.stableKey).toSet();
    for (final imp in widget.unitImpacts) {
      if (!oldKeys.contains(imp.stableKey)) {
        _collapsedKeys.remove(imp.stableKey);
      }
    }

    if (widget.rootCauseSummary != oldWidget.rootCauseSummary &&
        _generalCauseCtrl.text != (widget.rootCauseSummary ?? '')) {
      _generalCauseCtrl.text = widget.rootCauseSummary ?? '';
    }
  }

  void _ensureComponentsLoadedForImpacts(
    List<IncidentEquipmentUnitImpact> impacts,
  ) {
    for (final imp in impacts) {
      final uid = imp.equipmentUnitId;
      if (uid != null &&
          uid > 0 &&
          !_componentsByUnitId.containsKey(uid) &&
          !_loadingUnitIds.contains(uid)) {
        _loadComponentsForUnit(uid);
      }
    }
  }

  Future<void> _loadComponentsForUnit(int unitId) async {
    _loadingUnitIds.add(unitId);
    if (mounted) setState(() {});
    try {
      final detail =
          await ref.read(equipmentServiceProvider).getUnitDetail(unitId);
      if (mounted) {
        setState(() {
          _componentsByUnitId[unitId] =
              detail.components.where((c) => !c.isArchived).toList();
          _loadingUnitIds.remove(unitId);
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _loadingUnitIds.remove(unitId));
      }
    }
  }

  static String _defaultAffectedPropertyForCategory(String category) {
    return switch (category) {
      'burner' => 'thermal_power',
      'heat_exchanger_sections' => 'heat_exchange_sections',
      'pump' => 'water_pressure',
      'fan_exhauster' => 'draft_combustion',
      'electric_motor' || 'vfd_inverter' => 'electrical_drive',
      'gas_ramp_valves' => 'gas_pressure',
      'safety_armature' => 'safety_valve',
      'automation' || 'instrumentation' => 'automation_control',
      _ => 'thermal_power',
    };
  }

  static String _defaultFailureModeForCategory(String category) {
    return switch (category) {
      'burner' => 'ignition_flame_failure',
      'heat_exchanger_sections' => 'leak_rupture',
      'pump' || 'fan_exhauster' => 'mechanical_jam',
      'electric_motor' || 'vfd_inverter' => 'electrical_short',
      'gas_ramp_valves' => 'gas_valve_leak',
      'automation' || 'instrumentation' => 'automation_sensor_fault',
      _ => 'other',
    };
  }

  void _addDefectFromPassportComponent(
    EquipmentComponentModel c, {
    required IncidentEquipmentUnitImpact? impact,
  }) {
    final defaultSpec = [
      if ((c.manufacturer ?? '').trim().isNotEmpty) c.manufacturer!.trim(),
      if ((c.model ?? '').trim().isNotEmpty) c.model!.trim(),
      if ((c.articleSku ?? '').trim().isNotEmpty) 'SKU: ${c.articleSku!.trim()}',
    ].join(' • ');
    final defaultProp = _defaultAffectedPropertyForCategory(c.category);
    final defaultBefore = c.thermalPowerKw != null && c.thermalPowerKw! > 0
        ? '${c.thermalPowerKw!.toStringAsFixed(0)} кВт'
        : (c.electricPowerKw != null && c.electricPowerKw! > 0
            ? '${c.electricPowerKw!.toStringAsFixed(1)} кВт'
            : (c.flowRateM3H != null && c.flowRateM3H! > 0
                ? '${c.flowRateM3H!.toStringAsFixed(1)} м³/ч'
                : (c.pressureMpa != null && c.pressureMpa! > 0
                    ? '${c.pressureMpa!.toStringAsFixed(2)} МПа'
                    : null)));

    widget.onAddDefect(
      IncidentEquipmentDefectDraft(
        localUuid: _uuid.v4(),
        equipmentUnitId: impact?.equipmentUnitId ?? c.equipmentUnitId,
        equipmentUnitLocalUuid: impact?.equipmentUnitLocalUuid,
        componentId: c.id,
        componentLocalUuid: c.localUuid,
        componentCategory: c.category,
        failureMode: _defaultFailureModeForCategory(c.category),
        requiredAction: 'repair',
        affectedProperty: defaultProp,
        propertyBefore: defaultBefore,
        urgency: (impact?.isStopped ?? false) ? 'emergency' : 'urgent',
        replacementNeededSpec: defaultSpec.isNotEmpty ? defaultSpec : c.slotName,
        replacementQuantity: 1,
        displaySlotName: c.slotName,
        modelHint: c.model,
        articleSkuHint: c.articleSku,
        unitKeyHint: impact?.stableKey,
      ),
    );
  }

  void _addQuickCategoryDefect(
    String category,
    String defaultName, {
    required IncidentEquipmentUnitImpact? impact,
  }) {
    widget.onAddDefect(
      IncidentEquipmentDefectDraft(
        localUuid: _uuid.v4(),
        equipmentUnitId: impact?.equipmentUnitId,
        equipmentUnitLocalUuid: impact?.equipmentUnitLocalUuid,
        componentCategory: category,
        customPartName: defaultName,
        addToPassport: true,
        failureMode: _defaultFailureModeForCategory(category),
        requiredAction: 'repair',
        affectedProperty: _defaultAffectedPropertyForCategory(category),
        urgency: (impact?.isStopped ?? false) ? 'emergency' : 'urgent',
        replacementQuantity: 1,
        unitKeyHint: impact?.stableKey,
      ),
    );
  }

  Future<void> _addCustomPartDialog({
    required IncidentEquipmentUnitImpact? impact,
  }) async {
    String category = 'other';
    String customName = '';
    bool addToPassport = true;

    final draft = await showDialog<IncidentEquipmentDefectDraft>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(
            impact != null
                ? 'Деталь для ${impact.displayName}'
                : 'Вписать деталь вручную',
          ),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  initialValue: category,
                  decoration: const InputDecoration(
                    labelText: 'Категория узла',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  items: EquipmentCatalogs.componentCategoryLabels.entries
                      .map((e) =>
                          DropdownMenuItem(value: e.key, child: Text(e.value)))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setDlg(() => category = v);
                  },
                ),
                const SizedBox(height: 10),
                TextFormField(
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: 'Название детали * (напр. Клапан ПЗК-50)',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (v) => customName = v,
                ),
                const SizedBox(height: 8),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: addToPassport,
                  title: const Text(
                    'Добавить в паспорт котла',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text(
                    'Деталь автоматически сохранится в паспорте без блокировки аварии',
                    style: TextStyle(fontSize: 11),
                  ),
                  onChanged: (v) => setDlg(() => addToPassport = v ?? true),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () {
                if (customName.trim().isEmpty) return;
                Navigator.of(ctx).pop(
                  IncidentEquipmentDefectDraft(
                    localUuid: _uuid.v4(),
                    equipmentUnitId: impact?.equipmentUnitId,
                    equipmentUnitLocalUuid: impact?.equipmentUnitLocalUuid,
                    componentCategory: category,
                    customPartName: customName.trim(),
                    addToPassport: addToPassport,
                    failureMode: _defaultFailureModeForCategory(category),
                    requiredAction: 'repair',
                    affectedProperty:
                        _defaultAffectedPropertyForCategory(category),
                    urgency:
                        (impact?.isStopped ?? false) ? 'emergency' : 'urgent',
                    replacementQuantity: 1,
                    unitKeyHint: impact?.stableKey,
                  ),
                );
              },
              child: const Text('Добавить'),
            ),
          ],
        ),
      ),
    );
    if (draft != null) {
      widget.onAddDefect(draft);
    }
  }

  static (Color, IconData, String?) _impactVisualStyle(
    BuildContext context,
    IncidentEquipmentUnitImpact? impact, {
    required bool forceStopped,
  }) {
    final red = AppTheme.red(context);
    final green = AppTheme.green(context);
    if (impact == null) {
      if (forceStopped) {
        return (red, Icons.power_off_rounded, null);
      }
      return (green, Icons.local_fire_department_rounded, null);
    }
    return switch (impact.operatingMode) {
      'stopped' => (red, Icons.power_off_rounded, 'останов'),
      'reduced_power' => (
          const Color(0xFFD97706),
          Icons.trending_down_rounded,
          impact.powerLossPercent != null
              ? '−${impact.powerLossPercent!.round()}%'
              : 'снижена',
        ),
      'standby_switched' => (
          const Color(0xFF0D9488),
          Icons.swap_horiz_rounded,
          'резерв',
        ),
      'running_with_defect' => (
          const Color(0xFFEA580C),
          Icons.warning_amber_rounded,
          'дефект',
        ),
      _ => impact.isStopped
          ? (red, Icons.power_off_rounded, 'останов')
          : (const Color(0xFFEA580C), Icons.build_rounded, 'выбран'),
    };
  }

  @override
  Widget build(BuildContext context) {
    final summaryAsync =
        ref.watch(boilerHouseEquipmentSummaryProvider(widget.boilerHouseId));
    final summary = summaryAsync.asData?.value;
    final allUnits = summary?.units ?? const <BoilerEquipmentUnitModel>[];
    final passportBoilers = allUnits.where((u) => u.isBoiler).toList();
    final passportGroups = allUnits.where((u) => !u.isBoiler).toList();

    // Подвязываем passport unitId/мощность для котлов, выбранных до загрузки сводки
    if (allUnits.isNotEmpty && widget.onPassportUnitsLoaded != null) {
      final sig = allUnits.map((u) => '${u.id}:${u.effectivePowerMw}').join(',');
      if (sig != _lastBoundUnitsSignature &&
          widget.unitImpacts.any(
            (imp) =>
                imp.equipmentUnitId == null ||
                (imp.powerLossMw == null && imp.powerLossPercent != null),
          )) {
        _lastBoundUnitsSignature = sig;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) widget.onPassportUnitsLoaded!(allUnits);
        });
      }
    }

    // Определяем единый список котлов 1..N (без дублей!)
    int maxBoilerNum = widget.totalBoilers;
    for (final u in passportBoilers) {
      if (u.boilerNumber != null && u.boilerNumber! > maxBoilerNum) {
        maxBoilerNum = u.boilerNumber!;
      }
    }
    for (final imp in widget.unitImpacts) {
      if (imp.unitType == 'boiler' &&
          imp.boilerNumber != null &&
          imp.boilerNumber! > maxBoilerNum) {
        maxBoilerNum = imp.boilerNumber!;
      }
    }

    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    // Распределяем дефекты по индексам для безопасного onUpdateDefect/onRemoveDefect
    final matchedDefectIndices = <int>{};
    final defectsByImpactKey = <String, List<(int, IncidentEquipmentDefectDraft)>>{};
    for (final imp in widget.unitImpacts) {
      final bucket = <(int, IncidentEquipmentDefectDraft)>[];
      for (int i = 0; i < widget.defects.length; i++) {
        if (!matchedDefectIndices.contains(i) && imp.matchesDefect(widget.defects[i])) {
          bucket.add((i, widget.defects[i]));
          matchedDefectIndices.add(i);
        }
      }
      defectsByImpactKey[imp.stableKey] = bucket;
    }
    final unmatchedDefects = <(int, IncidentEquipmentDefectDraft)>[
      for (int i = 0; i < widget.defects.length; i++)
        if (!matchedDefectIndices.contains(i)) (i, widget.defects[i]),
    ];

    return Column(
      key: const ValueKey('incident_equipment_defect_picker'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (maxBoilerNum > 0) ...[
          Text(
            'Нажмите на котёл, чтобы отметить останов, снижение мощности или сломанные узлы:',
            style: TextStyle(
              color: cs.onSurface.withAlpha(155),
              fontSize: 12,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: List.generate(maxBoilerNum, (index) {
              final boilerNum = index + 1;
              final passportUnit = passportBoilers
                  .where((u) => u.boilerNumber == boilerNum)
                  .firstOrNull;
              final impact = widget.unitImpacts
                  .where(
                    (imp) =>
                        (passportUnit != null && imp.matchesUnit(passportUnit)) ||
                        (imp.unitType == 'boiler' && imp.boilerNumber == boilerNum),
                  )
                  .firstOrNull;
              final defectCount = impact != null
                  ? (defectsByImpactKey[impact.stableKey]?.length ?? 0)
                  : 0;
              // Котёл отображается остановленным только если он действительно
              // отмечен неработающим (при аварии на теплосети котлы в котельной
              // остаются рабочими, даже если подача теплоносителя перекрыта).
              final isLegacyInactive = widget.inactiveBoilers.contains(boilerNum);
              final (chipColor, chipIcon, modeBadge) = _impactVisualStyle(
                context,
                impact,
                forceStopped: isLegacyInactive,
              );
              final isSelected = impact != null || isLegacyInactive;
              final unitPowMw =
                  passportUnit != null && passportUnit.effectivePowerMw > 0
                      ? passportUnit.effectivePowerMw
                      : null;

              return Material(
                color: Colors.transparent,
                child: InkWell(
                  key: ValueKey('incident_boiler_chip_$boilerNum'),
                  borderRadius: BorderRadius.circular(18),
                  onTap: () {
                    widget.onToggleUnitImpact(
                      unitId: passportUnit?.id,
                      unitLocalUuid: passportUnit?.localUuid,
                      boilerNumber: boilerNum,
                      unitName: passportUnit?.name ?? 'Котёл №$boilerNum',
                      unitType: 'boiler',
                      unitPowerMw: unitPowMw,
                    );
                  },
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOutCubic,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: chipColor.withAlpha(
                        isSelected ? (isDark ? 55 : 32) : (isDark ? 32 : 18),
                      ),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: chipColor.withAlpha(isSelected ? 210 : 125),
                        width: isSelected ? 1.4 : 1.0,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(chipIcon, size: 15, color: chipColor),
                        const SizedBox(width: 5),
                        Text(
                          unitPowMw != null
                              ? 'Котёл $boilerNum · ${unitPowMw.toStringAsFixed(1)} МВт'
                              : 'Котёл $boilerNum',
                          style: TextStyle(
                            color: chipColor,
                            fontSize: 13,
                            fontWeight:
                                isSelected ? FontWeight.w700 : FontWeight.w600,
                          ),
                        ),
                        if (modeBadge != null) ...[
                          const SizedBox(width: 5),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: chipColor.withValues(alpha: 0.18),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              defectCount > 0
                                  ? '$modeBadge · $defectCount'
                                  : modeBadge,
                              style: TextStyle(
                                color: chipColor,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              );
            }),
          ),
        ],

        // Опциональный ряд общекотельных групп (Насосная, ХВО, ГРУ, Автоматика)
        if (passportGroups.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(
            'Общекотельное оборудование (опционально):',
            style: TextStyle(
              color: cs.onSurface.withAlpha(140),
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final g in passportGroups) ...[
                () {
                  final impact = widget.unitImpacts
                      .where((imp) => imp.matchesUnit(g))
                      .firstOrNull;
                  final selected = impact != null;
                  final defectCount = impact != null
                      ? (defectsByImpactKey[impact.stableKey]?.length ?? 0)
                      : 0;
                  const tone = Color(0xFF0D9488);
                  return FilterChip(
                    key: ValueKey('incident_group_chip_${g.id ?? g.localUuid}'),
                    visualDensity: VisualDensity.compact,
                    avatar: Icon(
                      EquipmentCatalogs.unitTypeIcon(g.unitType),
                      size: 15,
                      color: selected ? Colors.white : tone,
                    ),
                    label: Text(
                      defectCount > 0 ? '${g.name} · $defectCount' : g.name,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: selected ? Colors.white : cs.onSurface,
                      ),
                    ),
                    selected: selected,
                    selectedColor: tone,
                    showCheckmark: false,
                    onSelected: (_) {
                      widget.onToggleUnitImpact(
                        unitId: g.id,
                        unitLocalUuid: g.localUuid,
                        unitName: g.name,
                        unitType: g.unitType,
                        unitPowerMw: g.effectivePowerMw > 0
                            ? g.effectivePowerMw
                            : null,
                      );
                    },
                  );
                }(),
              ],
            ],
          ),
        ],

        // Индивидуальные карточки свойств для КАЖДОГО выбранного котла / группы
        if (widget.unitImpacts.isNotEmpty) ...[
          const SizedBox(height: 12),
          for (final imp in widget.unitImpacts) ...[
            () {
              final passportUnit = allUnits
                  .where((u) => imp.matchesUnit(u))
                  .firstOrNull;
              final unitDefects =
                  defectsByImpactKey[imp.stableKey] ?? const [];
              final unitComps = imp.equipmentUnitId != null
                  ? (_componentsByUnitId[imp.equipmentUnitId!] ?? const [])
                  : const <EquipmentComponentModel>[];
              final isLoadingComps = imp.equipmentUnitId != null &&
                  _loadingUnitIds.contains(imp.equipmentUnitId!);
              final isExpanded = !_collapsedKeys.contains(imp.stableKey);

              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: _PerUnitIncidentCard(
                  key: ValueKey('incident_unit_impact_card_${imp.stableKey}'),
                  boilerHouseId: widget.boilerHouseId,
                  impact: imp,
                  passportUnit: passportUnit,
                  passportComponents: unitComps,
                  loadingComponents: isLoadingComps,
                  unitDefects: unitDefects,
                  isExpanded: isExpanded,
                  onToggleExpanded: () {
                    setState(() {
                      if (isExpanded) {
                        _collapsedKeys.add(imp.stableKey);
                      } else {
                        _collapsedKeys.remove(imp.stableKey);
                      }
                    });
                  },
                  onRemove: () => widget.onRemoveUnitImpact(imp.stableKey),
                  onModeChanged: (mode) => widget.onUnitModeChanged(
                    imp.stableKey,
                    mode,
                    unitPowerMw: passportUnit != null &&
                            passportUnit.effectivePowerMw > 0
                        ? passportUnit.effectivePowerMw
                        : null,
                  ),
                  onPowerLossChanged: ({percent, mw, gcalH, clear = false}) =>
                      widget.onUnitPowerLossChanged(
                    imp.stableKey,
                    percent: percent,
                    mw: mw,
                    gcalH: gcalH,
                    unitPowerMw: passportUnit != null &&
                            passportUnit.effectivePowerMw > 0
                        ? passportUnit.effectivePowerMw
                        : null,
                    clear: clear,
                  ),
                  onRootCauseChanged: (cause) =>
                      widget.onUnitRootCauseChanged(imp.stableKey, cause),
                  onAddPassportComponent: (c) =>
                      _addDefectFromPassportComponent(c, impact: imp),
                  onAddQuickCategory: (cat, label) =>
                      _addQuickCategoryDefect(cat, label, impact: imp),
                  onAddCustomPart: () => _addCustomPartDialog(impact: imp),
                  onUpdateDefect: widget.onUpdateDefect,
                  onRemoveDefect: widget.onRemoveDefect,
                ),
              );
            }(),
          ],
        ],

        // Общий живой баланс мощности по всей котельной (суммарно по всем выбранным котлам)
        if (widget.unitImpacts.isNotEmpty)
          _buildTotalPowerBalanceBanner(
            context,
            summary: summary,
            allUnits: allUnits,
          ),

        // Непривязанные (общекотельные) дефекты, если были
        if (unmatchedDefects.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            'Общекотельные дефекты и узлы',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: cs.onSurface,
            ),
          ),
          for (final entry in unmatchedDefects) ...[
            const SizedBox(height: 8),
            _DefectDraftCard(
              index: entry.$1,
              draft: entry.$2,
              onChanged: (updated) => widget.onUpdateDefect(entry.$1, updated),
              onRemove: () => widget.onRemoveDefect(entry.$1),
            ),
          ],
        ],

        // Компактная кнопка «Общекотельная причина / деталь», если котёл не выбран
        if (widget.unitImpacts.isEmpty && widget.onRootCauseChanged != null) ...[
          const SizedBox(height: 6),
          if (!_showGeneralBlock &&
              (widget.rootCauseSummary ?? '').trim().isEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey('incident_toggle_general_equipment_btn'),
                style: TextButton.styleFrom(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  minimumSize: const Size(0, 30),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () => setState(() => _showGeneralBlock = true),
                icon: const Icon(Icons.add_circle_outline_rounded, size: 16),
                label: const Text(
                  'Указать общекотельную причину или деталь без выбора котла',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
            )
          else ...[
            const SizedBox(height: 6),
            TextField(
              key: const ValueKey('incident_root_cause_field'),
              controller: _generalCauseCtrl,
              maxLines: 2,
              decoration: InputDecoration(
                labelText: 'Общая причина по котельной (опционально)',
                hintText: 'Например: отключение электроэнергии, падение давления газа...',
                isDense: true,
                border: const OutlineInputBorder(),
                suffixIcon: _generalCauseCtrl.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.close_rounded, size: 17),
                        onPressed: () {
                          _generalCauseCtrl.clear();
                          widget.onRootCauseChanged!(null);
                        },
                      )
                    : null,
              ),
              onChanged: (v) => widget.onRootCauseChanged!(v),
            ),
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                key: const ValueKey('incident_add_custom_part_btn'),
                onPressed: () => _addCustomPartDialog(impact: null),
                icon: const Icon(Icons.add_rounded, size: 16),
                label: const Text('Вписать общекотельную деталь'),
              ),
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildTotalPowerBalanceBanner(
    BuildContext context, {
    required BoilerHouseEquipmentSummaryModel? summary,
    required List<BoilerEquipmentUnitModel> allUnits,
  }) {
    double totalLossMw = 0.0;
    double newDeltaGcal = 0.0;
    for (final imp in widget.unitImpacts) {
      final matched = allUnits.where((u) => imp.matchesUnit(u)).firstOrNull;
      final lossMw = imp.powerLossMw ??
          ((matched != null &&
                  matched.effectivePowerMw > 0 &&
                  imp.powerLossPercent != null)
              ? matched.effectivePowerMw * imp.powerLossPercent! / 100.0
              : 0.0);
      final lossGcal = imp.powerLossGcalH ?? mwToGcalH(lossMw);
      if (lossMw > 0) totalLossMw += lossMw;
      final alreadyDeducted = matched != null && matched.status == 'faulty';
      if (!alreadyDeducted && lossGcal > 0) {
        newDeltaGcal += lossGcal;
      }
    }
    final totalLossGcal = mwToGcalH(totalLossMw);
    if (totalLossMw <= 0 && (summary == null || summary.housesTotalHeatLoadGcalH <= 0)) {
      return const SizedBox.shrink();
    }

    double? projectedAvailGcal;
    double? housesLoadGcal;
    if (summary != null && summary.housesTotalHeatLoadGcalH > 0) {
      housesLoadGcal = summary.housesTotalHeatLoadGcalH;
      projectedAvailGcal =
          (summary.availableThermalPowerGcalH - newDeltaGcal).clamp(0.0, 1e9);
    }
    final isDeficit = projectedAvailGcal != null &&
        housesLoadGcal != null &&
        projectedAvailGcal < housesLoadGcal - 1e-4;
    final tone = isDeficit ? const Color(0xFFDC2626) : const Color(0xFF0F766E);

    return Container(
      key: const ValueKey('incident_total_power_balance_card'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: tone.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (totalLossMw > 0)
            Text(
              'Суммарная потеря по котельной: −${totalLossMw.toStringAsFixed(2)} МВт '
              '(−${totalLossGcal.toStringAsFixed(2)} Гкал/ч)',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: isDeficit
                    ? const Color(0xFFDC2626)
                    : const Color(0xFFB45309),
              ),
            ),
          if (projectedAvailGcal != null && housesLoadGcal != null) ...[
            if (totalLossMw > 0) const SizedBox(height: 3),
            Text(
              isDeficit
                  ? 'ДЕФИЦИТ: останется ${projectedAvailGcal.toStringAsFixed(2)} Гкал/ч при нагрузке домов ${housesLoadGcal.toStringAsFixed(2)} Гкал/ч — нужен запуск резерва!'
                  : 'Баланс котельной: останется ${projectedAvailGcal.toStringAsFixed(2)} Гкал/ч при нагрузке домов ${housesLoadGcal.toStringAsFixed(2)} Гкал/ч',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: tone,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Независимая карточка состояния, потери мощности, запчастей и причины
/// для ОДНОГО выбранного котла или общекотельной группы.
class _PerUnitIncidentCard extends StatefulWidget {
  final int boilerHouseId;
  final IncidentEquipmentUnitImpact impact;
  final BoilerEquipmentUnitModel? passportUnit;
  final List<EquipmentComponentModel> passportComponents;
  final bool loadingComponents;
  final List<(int, IncidentEquipmentDefectDraft)> unitDefects;
  final bool isExpanded;
  final VoidCallback onToggleExpanded;
  final VoidCallback onRemove;
  final ValueChanged<String?> onModeChanged;
  final void Function({double? percent, double? mw, double? gcalH, bool clear})
      onPowerLossChanged;
  final ValueChanged<String?> onRootCauseChanged;
  final ValueChanged<EquipmentComponentModel> onAddPassportComponent;
  final void Function(String category, String defaultName) onAddQuickCategory;
  final VoidCallback onAddCustomPart;
  final void Function(int index, IncidentEquipmentDefectDraft updated)
      onUpdateDefect;
  final ValueChanged<int> onRemoveDefect;

  const _PerUnitIncidentCard({
    super.key,
    required this.boilerHouseId,
    required this.impact,
    required this.passportUnit,
    required this.passportComponents,
    required this.loadingComponents,
    required this.unitDefects,
    required this.isExpanded,
    required this.onToggleExpanded,
    required this.onRemove,
    required this.onModeChanged,
    required this.onPowerLossChanged,
    required this.onRootCauseChanged,
    required this.onAddPassportComponent,
    required this.onAddQuickCategory,
    required this.onAddCustomPart,
    required this.onUpdateDefect,
    required this.onRemoveDefect,
  });

  @override
  State<_PerUnitIncidentCard> createState() => _PerUnitIncidentCardState();
}

class _PerUnitIncidentCardState extends State<_PerUnitIncidentCard> {
  late final TextEditingController _mwCtrl;
  late final TextEditingController _gcalCtrl;
  late final TextEditingController _causeCtrl;

  static String _fmtNum(double v) {
    final s = v.toStringAsFixed(2);
    return s.endsWith('.00') ? s.substring(0, s.length - 3) : s;
  }

  @override
  void initState() {
    super.initState();
    _mwCtrl = TextEditingController(
      text: widget.impact.powerLossMw != null
          ? _fmtNum(widget.impact.powerLossMw!)
          : '',
    );
    _gcalCtrl = TextEditingController(
      text: widget.impact.powerLossGcalH != null
          ? _fmtNum(widget.impact.powerLossGcalH!)
          : '',
    );
    _causeCtrl = TextEditingController(text: widget.impact.rootCause ?? '');
  }

  @override
  void dispose() {
    _mwCtrl.dispose();
    _gcalCtrl.dispose();
    _causeCtrl.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _PerUnitIncidentCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.impact.powerLossMw != oldWidget.impact.powerLossMw) {
      final expected = widget.impact.powerLossMw != null
          ? _fmtNum(widget.impact.powerLossMw!)
          : '';
      if (_mwCtrl.text != expected &&
          double.tryParse(_mwCtrl.text.replaceAll(',', '.')) !=
              widget.impact.powerLossMw) {
        _mwCtrl.text = expected;
      }
    }
    if (widget.impact.powerLossGcalH != oldWidget.impact.powerLossGcalH) {
      final expected = widget.impact.powerLossGcalH != null
          ? _fmtNum(widget.impact.powerLossGcalH!)
          : '';
      if (_gcalCtrl.text != expected &&
          double.tryParse(_gcalCtrl.text.replaceAll(',', '.')) !=
              widget.impact.powerLossGcalH) {
        _gcalCtrl.text = expected;
      }
    }
    if (widget.impact.rootCause != oldWidget.impact.rootCause &&
        _causeCtrl.text != (widget.impact.rootCause ?? '')) {
      _causeCtrl.text = widget.impact.rootCause ?? '';
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final imp = widget.impact;
    final unit = widget.passportUnit;
    final isBoiler = imp.unitType == 'boiler';
    final unitPowerMw =
        unit != null && unit.effectivePowerMw > 0 ? unit.effectivePowerMw : null;
    final effectiveMode = imp.operatingMode ?? (imp.isStopped ? 'stopped' : null);

    final Color accentTone = switch (effectiveMode) {
      'stopped' => const Color(0xFFDC2626),
      'reduced_power' => const Color(0xFFD97706),
      'standby_switched' => const Color(0xFF0D9488),
      'running_with_defect' => const Color(0xFFEA580C),
      _ => const Color(0xFF0D9488),
    };
    final IconData headerIcon = switch (effectiveMode) {
      'stopped' => Icons.power_off_rounded,
      'reduced_power' => Icons.trending_down_rounded,
      'standby_switched' => Icons.swap_horiz_rounded,
      'running_with_defect' => Icons.warning_amber_rounded,
      _ => EquipmentCatalogs.unitTypeIcon(imp.unitType),
    };
    final modeLabel = effectiveMode != null
        ? (EquipmentCatalogs.boilerOperatingModeLabels[effectiveMode] ??
            effectiveMode)
        : 'Выбран';

    final showPowerControls = isBoiler &&
        (effectiveMode == 'reduced_power' ||
            effectiveMode == 'stopped' ||
            imp.powerLossPercent != null ||
            imp.powerLossMw != null);

    final pct = (imp.powerLossPercent ?? 0).clamp(0.0, 100.0);
    final lossMw = imp.powerLossMw ??
        (unitPowerMw != null && pct > 0 ? unitPowerMw * pct / 100.0 : 0.0);
    final lossGcal = imp.powerLossGcalH ?? mwToGcalH(lossMw);

    final addedCompIds = widget.unitDefects
        .map((e) => e.$2.componentId)
        .whereType<int>()
        .toSet();

    final summaryBits = <String>[
      modeLabel,
      if (isBoiler && imp.powerLossPercent != null && imp.powerLossPercent! > 0)
        '−${imp.powerLossPercent!.round()}%'
            '${lossMw > 0 ? ' (−${lossMw.toStringAsFixed(2)} МВт)' : ''}',
      if (widget.unitDefects.isNotEmpty) 'Узлов: ${widget.unitDefects.length}',
    ];

    return Container(
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: accentTone.withValues(alpha: 0.45),
          width: 1.2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ── Шапка карточки конкретного котла / группы ──
          InkWell(
            key: ValueKey('incident_unit_header_${imp.stableKey}'),
            borderRadius: BorderRadius.vertical(
              top: const Radius.circular(13),
              bottom: Radius.circular(widget.isExpanded ? 0 : 13),
            ),
            onTap: widget.onToggleExpanded,
            child: Container(
              padding: const EdgeInsets.fromLTRB(12, 9, 6, 9),
              decoration: BoxDecoration(
                color: accentTone.withValues(alpha: 0.09),
                borderRadius: BorderRadius.vertical(
                  top: const Radius.circular(13),
                  bottom: Radius.circular(widget.isExpanded ? 0 : 13),
                ),
              ),
              child: Row(
                children: [
                  Icon(headerIcon, size: 18, color: accentTone),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          imp.displayName,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            color: cs.onSurface,
                          ),
                        ),
                        Text(
                          summaryBits.join(' • '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: accentTone,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    widget.isExpanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 20,
                    color: cs.onSurfaceVariant,
                  ),
                  IconButton(
                    key: ValueKey('incident_unit_remove_btn_${imp.stableKey}'),
                    tooltip: 'Убрать ${imp.displayName} из инцидента',
                    visualDensity: VisualDensity.compact,
                    onPressed: widget.onRemove,
                    icon: const Icon(Icons.close_rounded, size: 17),
                  ),
                ],
              ),
            ),
          ),

          if (widget.isExpanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 1. Паспортные свойства именно этого котла
                  if (unit != null) ...[
                    _SelectedBoilerSpecsPreview(
                      unit: unit,
                      boilerHouseId: widget.boilerHouseId,
                    ),
                    const SizedBox(height: 10),
                  ],

                  // 2. Режим работы и влияние на мощность (только для котлов)
                  if (isBoiler) ...[
                    Text(
                      'Режим и влияние (${imp.displayName})',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final entry in const [
                          (
                            'stopped',
                            'Аварийный останов',
                            Icons.power_off_rounded,
                            Color(0xFFDC2626),
                          ),
                          (
                            'reduced_power',
                            'Снижена мощность',
                            Icons.trending_down_rounded,
                            Color(0xFFD97706),
                          ),
                          (
                            'standby_switched',
                            'Перевод на резерв',
                            Icons.swap_horiz_rounded,
                            Color(0xFF0D9488),
                          ),
                          (
                            'running_with_defect',
                            'В работе с дефектом',
                            Icons.warning_amber_rounded,
                            Color(0xFFEA580C),
                          ),
                        ])
                          ChoiceChip(
                            key: ValueKey(
                              'incident_unit_mode_${imp.stableKey}_${entry.$1}',
                            ),
                            visualDensity: VisualDensity.compact,
                            avatar: Icon(
                              entry.$3,
                              size: 14,
                              color: effectiveMode == entry.$1
                                  ? Colors.white
                                  : entry.$4,
                            ),
                            label: Text(
                              entry.$2,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: effectiveMode == entry.$1
                                    ? Colors.white
                                    : cs.onSurface,
                              ),
                            ),
                            selected: effectiveMode == entry.$1,
                            selectedColor: entry.$4,
                            onSelected: (sel) {
                              if (sel) widget.onModeChanged(entry.$1);
                            },
                          ),
                      ],
                    ),
                    if (showPowerControls) ...[
                      const SizedBox(height: 8),
                      Container(
                        key: ValueKey(
                          'incident_unit_power_loss_card_${imp.stableKey}',
                        ),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: accentTone.withValues(alpha: 0.07),
                          borderRadius: BorderRadius.circular(11),
                          border: Border.all(
                            color: accentTone.withValues(alpha: 0.30),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  Icons.speed_rounded,
                                  size: 15,
                                  color: accentTone,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    'Снижение мощности: −${pct.round()}%'
                                    '${lossMw > 0 ? ' (−${lossMw.toStringAsFixed(2)} МВт / −${lossGcal.toStringAsFixed(2)} Гкал/ч)' : ''}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: accentTone,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              children: [
                                for (final preset in const [15, 25, 50, 75, 100])
                                  ChoiceChip(
                                    key: ValueKey(
                                      'incident_unit_power_loss_pct_${imp.stableKey}_$preset',
                                    ),
                                    visualDensity: VisualDensity.compact,
                                    label: Text(
                                      preset == 100 ? '−100% (останов)' : '−$preset%',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        color: (pct - preset).abs() < 0.5
                                            ? Colors.white
                                            : cs.onSurface,
                                      ),
                                    ),
                                    selected: (pct - preset).abs() < 0.5,
                                    selectedColor: preset == 100
                                        ? const Color(0xFFDC2626)
                                        : const Color(0xFFD97706),
                                    onSelected: (_) => widget.onPowerLossChanged(
                                      percent: preset.toDouble(),
                                    ),
                                  ),
                              ],
                            ),
                            Slider(
                              value: pct,
                              min: 0,
                              max: 100,
                              divisions: 20,
                              activeColor: pct >= 99
                                  ? const Color(0xFFDC2626)
                                  : const Color(0xFFD97706),
                              label: '−${pct.round()}%',
                              onChanged: (v) => widget.onPowerLossChanged(
                                percent: v.roundToDouble(),
                              ),
                            ),
                            Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    controller: _mwCtrl,
                                    keyboardType:
                                        const TextInputType.numberWithOptions(
                                      decimal: true,
                                    ),
                                    decoration: const InputDecoration(
                                      labelText: 'Потеря, МВт',
                                      isDense: true,
                                      border: OutlineInputBorder(),
                                    ),
                                    onChanged: (v) {
                                      final parsed = double.tryParse(
                                        v.trim().replaceAll(',', '.'),
                                      );
                                      if (parsed != null) {
                                        widget.onPowerLossChanged(mw: parsed);
                                      }
                                    },
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: TextField(
                                    controller: _gcalCtrl,
                                    keyboardType:
                                        const TextInputType.numberWithOptions(
                                      decimal: true,
                                    ),
                                    decoration: const InputDecoration(
                                      labelText: 'Потеря, Гкал/ч',
                                      isDense: true,
                                      border: OutlineInputBorder(),
                                    ),
                                    onChanged: (v) {
                                      final parsed = double.tryParse(
                                        v.trim().replaceAll(',', '.'),
                                      );
                                      if (parsed != null) {
                                        widget.onPowerLossChanged(gcalH: parsed);
                                      }
                                    },
                                  ),
                                ),
                              ],
                            ),
                            if (unitPowerMw != null && lossMw > 0) ...[
                              const SizedBox(height: 5),
                              Text(
                                '${imp.displayName}: ${unitPowerMw.toStringAsFixed(2)} → '
                                '${(unitPowerMw - lossMw).clamp(0.0, unitPowerMw).toStringAsFixed(2)} МВт',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: cs.onSurface,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                  ],

                  // 3. Что именно вышло из строя / требует замены на ЭТОМ котле
                  Text(
                    'Сломанные узлы и запчасти (${imp.displayName})',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: cs.onSurface,
                    ),
                  ),
                  const SizedBox(height: 5),

                  if (widget.loadingComponents)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 4),
                      child: LinearProgressIndicator(minHeight: 2),
                    ),

                  if (widget.passportComponents.isNotEmpty) ...[
                    Text(
                      'Из паспорта ${imp.displayName} (1 тап — добавить поломку):',
                      style: TextStyle(
                        fontSize: 11,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 5,
                      children: [
                        for (final c in widget.passportComponents)
                          ActionChip(
                            key: ValueKey(
                              'incident_passport_part_${imp.stableKey}_${c.id ?? c.localUuid}',
                            ),
                            visualDensity: VisualDensity.compact,
                            avatar: Icon(
                              addedCompIds.contains(c.id)
                                  ? Icons.check_circle_rounded
                                  : EquipmentCatalogs.componentCategoryIcon(
                                      c.category,
                                    ),
                              size: 14,
                              color: addedCompIds.contains(c.id)
                                  ? const Color(0xFFDC2626)
                                  : EquipmentCatalogs.componentStatusColor(
                                      c.status,
                                    ),
                            ),
                            label: Text(
                              (c.model != null && c.model!.isNotEmpty)
                                  ? '${c.slotName} (${c.model})'
                                  : c.slotName,
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            backgroundColor: addedCompIds.contains(c.id)
                                ? const Color(0xFFDC2626).withValues(alpha: 0.10)
                                : null,
                            onPressed: () => widget.onAddPassportComponent(c),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                  ],

                  Wrap(
                    spacing: 5,
                    runSpacing: 5,
                    children: [
                      for (final quick in const [
                        ('burner', 'Горелка'),
                        ('pump', 'Насос'),
                        ('heat_exchanger_sections', 'Теплообменник / секции'),
                        ('gas_ramp_valves', 'Газовая рампа / клапан'),
                        ('safety_armature', 'Арматура / задвижка'),
                        ('automation', 'Автоматика / датчик'),
                        ('fan_exhauster', 'Дымосос / вентилятор'),
                        ('electric_motor', 'Электродвигатель / ПЧ'),
                      ])
                        ActionChip(
                          key: ValueKey(
                            'incident_unit_quick_cat_${imp.stableKey}_${quick.$1}',
                          ),
                          visualDensity: VisualDensity.compact,
                          avatar: Icon(
                            EquipmentCatalogs.componentCategoryIcon(quick.$1),
                            size: 13,
                            color: const Color(0xFF2563EB),
                          ),
                          label: Text(
                            '+ ${quick.$2}',
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          onPressed: () =>
                              widget.onAddQuickCategory(quick.$1, quick.$2),
                        ),
                      ActionChip(
                        key: ValueKey(
                          'incident_unit_custom_part_${imp.stableKey}',
                        ),
                        visualDensity: VisualDensity.compact,
                        avatar: const Icon(Icons.edit_outlined, size: 13),
                        label: const Text(
                          '+ Другая деталь',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        onPressed: widget.onAddCustomPart,
                      ),
                    ],
                  ),

                  // Карточки добавленных дефектов именно ЭТОГО котла
                  for (final entry in widget.unitDefects) ...[
                    const SizedBox(height: 8),
                    _DefectDraftCard(
                      index: entry.$1,
                      draft: entry.$2,
                      unitPowerMw: unitPowerMw,
                      onChanged: (updated) =>
                          widget.onUpdateDefect(entry.$1, updated),
                      onRemove: () => widget.onRemoveDefect(entry.$1),
                    ),
                  ],

                  // 4. Краткая причина именно по этому котлу
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 5,
                    runSpacing: 4,
                    children: [
                      for (final preset
                          in EquipmentCatalogs.rootCauseQuickPresets)
                        ActionChip(
                          visualDensity: VisualDensity.compact,
                          label: Text(
                            preset,
                            style: const TextStyle(fontSize: 11),
                          ),
                          onPressed: () {
                            final cur = _causeCtrl.text.trim();
                            final next = cur.isEmpty
                                ? preset
                                : (cur.contains(preset) ? cur : '$cur; $preset');
                            _causeCtrl.text = next;
                            widget.onRootCauseChanged(next);
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    key: ValueKey('incident_unit_cause_${imp.stableKey}'),
                    controller: _causeCtrl,
                    maxLines: 2,
                    decoration: InputDecoration(
                      labelText: 'Причина по ${imp.displayName} (опционально)',
                      hintText: 'Прогар секции, срыв пламени, течь уплотнения...',
                      isDense: true,
                      border: const OutlineInputBorder(),
                      suffixIcon: _causeCtrl.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.close_rounded, size: 17),
                              onPressed: () {
                                _causeCtrl.clear();
                                widget.onRootCauseChanged(null);
                              },
                            )
                          : null,
                    ),
                    onChanged: (v) => widget.onRootCauseChanged(v),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _SelectedBoilerSpecsPreview extends StatelessWidget {
  final BoilerEquipmentUnitModel unit;
  final int boilerHouseId;

  const _SelectedBoilerSpecsPreview({
    required this.unit,
    required this.boilerHouseId,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final statusColor = EquipmentCatalogs.unitStatusColor(unit.status);
    final chips = <String>[
      if ((unit.manufacturer ?? '').trim().isNotEmpty) unit.manufacturer!.trim(),
      if ((unit.model ?? '').trim().isNotEmpty) unit.model!.trim(),
      if (unit.effectivePowerMw > 0 || unit.effectivePowerGcalH > 0)
        '${unit.effectivePowerMw.toStringAsFixed(2)} МВт (${unit.effectivePowerGcalH.toStringAsFixed(2)} Гкал/ч)',
      if ((unit.fuelType ?? '').trim().isNotEmpty)
        EquipmentCatalogs.fuelTypeLabels[unit.fuelType] ?? unit.fuelType!,
      if (unit.efficiencyPercent != null && unit.efficiencyPercent! > 0)
        'КПД ${unit.efficiencyPercent!.toStringAsFixed(1)}%',
      if (unit.workingPressureMpa != null && unit.workingPressureMpa! > 0)
        '${unit.workingPressureMpa!.toStringAsFixed(2)} МПа',
      if (unit.sectionsCount != null && unit.sectionsCount! > 0)
        '${unit.sectionsCount} секц.',
      if (unit.componentsCount > 0) 'Узлов: ${unit.componentsCount}',
    ];

    return Container(
      key: ValueKey('incident_form_boiler_specs_card_${unit.id ?? unit.localUuid}'),
      padding: const EdgeInsets.fromLTRB(10, 7, 10, 7),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppTheme.glassBorder(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                EquipmentCatalogs.unitTypeIcon(unit.unitType),
                size: 14,
                color: statusColor,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Паспорт: ${unit.name}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
              ),
              if (unit.id != null && unit.id! > 0)
                TextButton.icon(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    minimumSize: const Size(0, 26),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () {
                    showEquipmentUnitDetailSheet(
                      context,
                      unitId: unit.id!,
                      boilerHouseId: boilerHouseId,
                    );
                  },
                  icon: const Icon(Icons.open_in_new_rounded, size: 13),
                  label: const Text(
                    'Паспорт',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                  ),
                ),
            ],
          ),
          if (chips.isNotEmpty) ...[
            const SizedBox(height: 4),
            Wrap(
              spacing: 5,
              runSpacing: 4,
              children: chips
                  .map(
                    (c) => Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: cs.surface.withValues(alpha: 0.85),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: AppTheme.glassBorder(context),
                          width: 0.7,
                        ),
                      ),
                      child: Text(
                        c,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
          ],
        ],
      ),
    );
  }
}

class _DefectDraftCard extends StatelessWidget {
  final int index;
  final IncidentEquipmentDefectDraft draft;
  final double? unitPowerMw;
  final void Function(IncidentEquipmentDefectDraft updated) onChanged;
  final VoidCallback onRemove;

  const _DefectDraftCard({
    required this.index,
    required this.draft,
    this.unitPowerMw,
    required this.onChanged,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final title = draft.displaySlotName ??
        draft.customPartName ??
        (EquipmentCatalogs.componentCategoryLabels[draft.componentCategory] ??
            draft.componentCategory);
    final isReplace = draft.requiredAction == 'replace';
    final isCustomPart = draft.componentId == null;

    return Container(
      key: ValueKey('incident_defect_draft_card_$index'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(
          color: isReplace
              ? const Color(0xFFDC2626).withValues(alpha: 0.45)
              : AppTheme.glassBorder(context),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                EquipmentCatalogs.componentCategoryIcon(draft.componentCategory),
                size: 15,
                color: const Color(0xFFDC2626),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
              ),
              if (draft.addToPassport && isCustomPart)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0D9488).withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Text(
                    '+ В паспорт',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF0D9488),
                    ),
                  ),
                ),
              IconButton(
                tooltip: 'Удалить',
                visualDensity: VisualDensity.compact,
                onPressed: onRemove,
                icon: const Icon(Icons.close_rounded, size: 16),
              ),
            ],
          ),

          if ((draft.modelHint != null && draft.modelHint!.isNotEmpty) ||
              (draft.articleSkuHint != null &&
                  draft.articleSkuHint!.isNotEmpty)) ...[
            Text(
              [
                if (draft.modelHint != null && draft.modelHint!.isNotEmpty)
                  draft.modelHint!,
                if (draft.articleSkuHint != null &&
                    draft.articleSkuHint!.isNotEmpty)
                  'SKU: ${draft.articleSkuHint}',
              ].join(' • '),
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: Color(0xFF2563EB),
              ),
            ),
            const SizedBox(height: 6),
          ],

          if (isCustomPart) ...[
            TextFormField(
              key: ValueKey('defect_custom_name_${draft.localUuid}'),
              initialValue: draft.customPartName ?? '',
              decoration: const InputDecoration(
                labelText: 'Уточнить название узла / детали',
                hintText: 'Напр. Насос котловой №2, Клапан ПЗК-50',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => onChanged(draft.copyWith(customPartName: v)),
            ),
            const SizedBox(height: 8),
          ],

          DropdownButtonFormField<String?>(
            key: ValueKey(
              'defect_affected_prop_${draft.localUuid}_${draft.affectedProperty}',
            ),
            initialValue: EquipmentCatalogs.affectedPropertyLabels
                    .containsKey(draft.affectedProperty)
                ? draft.affectedProperty
                : null,
            decoration: const InputDecoration(
              labelText: 'Какое свойство / параметр пострадало',
              isDense: true,
              border: OutlineInputBorder(),
            ),
            items: [
              const DropdownMenuItem<String?>(
                value: null,
                child: Text('Не уточнять'),
              ),
              ...EquipmentCatalogs.affectedPropertyLabels.entries.map(
                (e) => DropdownMenuItem<String?>(
                  value: e.key,
                  child: Text(e.value, style: const TextStyle(fontSize: 12.5)),
                ),
              ),
            ],
            onChanged: (v) => onChanged(draft.copyWith(affectedProperty: v)),
          ),
          const SizedBox(height: 8),

          Row(
            children: [
              Expanded(
                child: TextFormField(
                  key: ValueKey('defect_before_${draft.localUuid}'),
                  initialValue: draft.propertyBefore ?? '',
                  decoration: const InputDecoration(
                    labelText: 'Было (норма)',
                    hintText: '1.8 МВт / 0.6 МПа',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (v) => onChanged(
                    draft.copyWith(propertyBefore: v.trim().isEmpty ? null : v),
                  ),
                ),
              ),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 6),
                child: Icon(Icons.arrow_forward_rounded, size: 15),
              ),
              Expanded(
                child: TextFormField(
                  key: ValueKey('defect_after_${draft.localUuid}'),
                  initialValue: draft.propertyAfter ?? '',
                  decoration: const InputDecoration(
                    labelText: 'Стало (факт)',
                    hintText: '0.9 МВт / 0.2 МПа',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (v) => onChanged(
                    draft.copyWith(propertyAfter: v.trim().isEmpty ? null : v),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),

          DropdownButtonFormField<String>(
            key: ValueKey(
              'defect_failure_${draft.localUuid}_${draft.failureMode}',
            ),
            initialValue: EquipmentCatalogs.failureModeLabels
                    .containsKey(draft.failureMode)
                ? draft.failureMode
                : 'other',
            decoration: const InputDecoration(
              labelText: 'Причина / характер неисправности',
              isDense: true,
              border: OutlineInputBorder(),
            ),
            items: EquipmentCatalogs.failureModeLabels.entries
                .map(
                  (e) => DropdownMenuItem(
                    value: e.key,
                    child: Text(e.value, style: const TextStyle(fontSize: 12.5)),
                  ),
                )
                .toList(),
            onChanged: (v) {
              if (v != null) onChanged(draft.copyWith(failureMode: v));
            },
          ),
          const SizedBox(height: 8),

          Text(
            'Что требуется:',
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: cs.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 5,
            children: [
              for (final act in const [
                ('replace', 'Под замену', Color(0xFFDC2626)),
                ('repair', 'В ремонт', Color(0xFFD97706)),
                ('adjust_clean', 'Чистка / ревизия', Color(0xFF2563EB)),
                ('temporary_bypass', 'Времен. глушение', Color(0xFF7C3AED)),
              ])
                ChoiceChip(
                  key: ValueKey('defect_action_${draft.localUuid}_${act.$1}'),
                  visualDensity: VisualDensity.compact,
                  label: Text(
                    act.$2,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: draft.requiredAction == act.$1
                          ? Colors.white
                          : cs.onSurface,
                    ),
                  ),
                  selected: draft.requiredAction == act.$1,
                  selectedColor: act.$3,
                  onSelected: (_) =>
                      onChanged(draft.copyWith(requiredAction: act.$1)),
                ),
            ],
          ),
          const SizedBox(height: 8),

          Row(
            children: [
              Text(
                'Срочность:',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Wrap(
                  spacing: 5,
                  runSpacing: 4,
                  children: [
                    for (final urg in const [
                      ('emergency', 'Аварийно', Color(0xFFDC2626)),
                      ('urgent', 'Срочно 24ч', Color(0xFFD97706)),
                      ('planned', 'Планово', Color(0xFF0D9488)),
                    ])
                      ChoiceChip(
                        visualDensity: VisualDensity.compact,
                        label: Text(
                          urg.$2,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: draft.urgency == urg.$1
                                ? Colors.white
                                : cs.onSurface,
                          ),
                        ),
                        selected: draft.urgency == urg.$1,
                        selectedColor: urg.$3,
                        onSelected: (sel) => onChanged(
                          draft.copyWith(urgency: sel ? urg.$1 : null),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),

          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextFormField(
                  key: ValueKey('defect_replace_spec_${draft.localUuid}'),
                  initialValue: draft.replacementNeededSpec ?? '',
                  decoration: InputDecoration(
                    labelText: isReplace
                        ? 'Что привезти / заменить (модель, размер, SKU)'
                        : 'Материалы / запчасти для ремонта (опционально)',
                    hintText: 'Напр. Уплотнение Ø32 мм, Клапан ПЗК-50',
                    isDense: true,
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (v) => onChanged(
                    draft.copyWith(
                      replacementNeededSpec: v.trim().isEmpty ? null : v,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 74,
                child: TextFormField(
                  key: ValueKey('defect_replace_qty_${draft.localUuid}'),
                  initialValue: draft.replacementQuantity != null
                      ? (draft.replacementQuantity! ==
                              draft.replacementQuantity!.roundToDouble()
                          ? '${draft.replacementQuantity!.round()}'
                          : '${draft.replacementQuantity}')
                      : '1',
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Кол-во',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (v) {
                    final q = double.tryParse(v.trim().replaceAll(',', '.'));
                    onChanged(draft.copyWith(replacementQuantity: q));
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),

          TextFormField(
            key: ValueKey('defect_notes_${draft.localUuid}'),
            initialValue: draft.defectNotes ?? '',
            decoration: const InputDecoration(
              labelText: 'Комментарий бригаде / снабжению (опционально)',
              hintText: 'Подробности поломки, замеры, что перекрыли...',
              isDense: true,
              border: OutlineInputBorder(),
            ),
            maxLines: 2,
            onChanged: (v) => onChanged(
              draft.copyWith(defectNotes: v.trim().isEmpty ? null : v),
            ),
          ),
        ],
      ),
    );
  }
}
