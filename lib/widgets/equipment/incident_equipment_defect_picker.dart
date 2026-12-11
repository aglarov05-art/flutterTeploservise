/// Инженерный блок детализации по котлу, запчастям, причинам, замене и снижению мощности
/// внутри форм создания и редактирования инцидента (`IncidentFormScreen`, `HouseIncidentFormDialog`).
///
/// Всё внутри опционально и НЕ блокирует быстрое сохранение инцидента в 3 часа ночи:
/// - 1-тап выбор котла/группы с превью свойств и быстрым переходом в паспорт;
/// - выбор режима котла (останов / снижение мощности / резерв / работа с дефектом);
/// - интерактивный ввод снижения мощности (`%`, `МВт`, `Гкал/ч`) с живым расчётом баланса котельной;
/// - 1-тап выбор поломанных деталей из паспорта котла ИЛИ быстрые категории (с сохранением в паспорт);
/// - структурированная карточка каждой поломки: пострадавшее свойство + «Было → Стало»,
///   причина, требуемое действие, срочность и заявка «что привезти/заменить» с кол-вом;
/// - быстрые чипы корневой причины по котельной.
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
  final int? selectedUnitId;
  final String? selectedUnitLocalUuid;
  final bool boilerStopped;
  final String? boilerOperatingMode;
  final double? powerLossPercent;
  final double? powerLossMw;
  final double? powerLossGcalH;
  final String? rootCauseSummary;
  final List<IncidentEquipmentDefectDraft> defects;
  final void Function(int? unitId, {String? localUuid}) onUnitChanged;
  final void Function(bool stopped, {int? boilerNumber}) onBoilerStoppedChanged;
  final void Function(String? mode, {int? boilerNumber, double? unitPowerMw})?
      onOperatingModeChanged;
  final void Function({
    double? percent,
    double? mw,
    double? gcalH,
    double? unitPowerMw,
    bool clear,
  })? onPowerLossChanged;
  final ValueChanged<String?>? onRootCauseChanged;
  final void Function(IncidentEquipmentDefectDraft defect) onAddDefect;
  final void Function(int index, IncidentEquipmentDefectDraft defect) onUpdateDefect;
  final void Function(int index) onRemoveDefect;

  const IncidentEquipmentDefectPicker({
    super.key,
    required this.boilerHouseId,
    required this.selectedUnitId,
    this.selectedUnitLocalUuid,
    required this.boilerStopped,
    this.boilerOperatingMode,
    this.powerLossPercent,
    this.powerLossMw,
    this.powerLossGcalH,
    this.rootCauseSummary,
    required this.defects,
    required this.onUnitChanged,
    required this.onBoilerStoppedChanged,
    this.onOperatingModeChanged,
    this.onPowerLossChanged,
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
  List<EquipmentComponentModel> _unitComponents = const [];
  int? _loadedUnitId;
  bool _loadingComponents = false;
  late final TextEditingController _rootCauseCtrl;
  late final TextEditingController _lossMwCtrl;
  late final TextEditingController _lossGcalCtrl;

  @override
  void initState() {
    super.initState();
    _rootCauseCtrl = TextEditingController(text: widget.rootCauseSummary ?? '');
    _lossMwCtrl = TextEditingController(
      text: widget.powerLossMw != null ? _fmtNum(widget.powerLossMw!) : '',
    );
    _lossGcalCtrl = TextEditingController(
      text: widget.powerLossGcalH != null ? _fmtNum(widget.powerLossGcalH!) : '',
    );
    if (widget.selectedUnitId != null) {
      _loadComponentsForUnit(widget.selectedUnitId!);
    }
  }

  @override
  void dispose() {
    _rootCauseCtrl.dispose();
    _lossMwCtrl.dispose();
    _lossGcalCtrl.dispose();
    super.dispose();
  }

  static String _fmtNum(double v) {
    final s = v.toStringAsFixed(2);
    return s.endsWith('.00') ? s.substring(0, s.length - 3) : s;
  }

  @override
  void didUpdateWidget(covariant IncidentEquipmentDefectPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selectedUnitId != _loadedUnitId) {
      if (widget.selectedUnitId != null) {
        _loadComponentsForUnit(widget.selectedUnitId!);
      } else {
        setState(() {
          _loadedUnitId = null;
          _unitComponents = const [];
        });
      }
    }
    if (widget.powerLossMw != oldWidget.powerLossMw) {
      final expected =
          widget.powerLossMw != null ? _fmtNum(widget.powerLossMw!) : '';
      if (_lossMwCtrl.text != expected &&
          double.tryParse(_lossMwCtrl.text.replaceAll(',', '.')) !=
              widget.powerLossMw) {
        _lossMwCtrl.text = expected;
      }
    }
    if (widget.powerLossGcalH != oldWidget.powerLossGcalH) {
      final expected =
          widget.powerLossGcalH != null ? _fmtNum(widget.powerLossGcalH!) : '';
      if (_lossGcalCtrl.text != expected &&
          double.tryParse(_lossGcalCtrl.text.replaceAll(',', '.')) !=
              widget.powerLossGcalH) {
        _lossGcalCtrl.text = expected;
      }
    }
    if (widget.rootCauseSummary != oldWidget.rootCauseSummary &&
        _rootCauseCtrl.text != (widget.rootCauseSummary ?? '')) {
      _rootCauseCtrl.text = widget.rootCauseSummary ?? '';
    }
  }

  Future<void> _loadComponentsForUnit(int unitId) async {
    _loadedUnitId = unitId;
    setState(() => _loadingComponents = true);
    try {
      final detail = await ref.read(equipmentServiceProvider).getUnitDetail(unitId);
      if (mounted && _loadedUnitId == unitId) {
        setState(() {
          _unitComponents = detail.components.where((c) => !c.isArchived).toList();
          _loadingComponents = false;
        });
      }
    } catch (_) {
      if (mounted && _loadedUnitId == unitId) {
        setState(() => _loadingComponents = false);
      }
    }
  }

  void _addDefectFromPassportComponent(EquipmentComponentModel c) {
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
        equipmentUnitId: widget.selectedUnitId ?? c.equipmentUnitId,
        equipmentUnitLocalUuid: widget.selectedUnitLocalUuid,
        componentId: c.id,
        componentLocalUuid: c.localUuid,
        componentCategory: c.category,
        failureMode: _defaultFailureModeForCategory(c.category),
        requiredAction: 'repair',
        affectedProperty: defaultProp,
        propertyBefore: defaultBefore,
        urgency: widget.boilerStopped ? 'emergency' : 'urgent',
        replacementNeededSpec: defaultSpec.isNotEmpty ? defaultSpec : c.slotName,
        replacementQuantity: 1,
        displaySlotName: c.slotName,
        modelHint: c.model,
        articleSkuHint: c.articleSku,
      ),
    );
  }

  void _addQuickCategoryDefect(String category, String defaultName) {
    widget.onAddDefect(
      IncidentEquipmentDefectDraft(
        localUuid: _uuid.v4(),
        equipmentUnitId: widget.selectedUnitId,
        equipmentUnitLocalUuid: widget.selectedUnitLocalUuid,
        componentCategory: category,
        customPartName: defaultName,
        addToPassport: true,
        failureMode: _defaultFailureModeForCategory(category),
        requiredAction: 'repair',
        affectedProperty: _defaultAffectedPropertyForCategory(category),
        urgency: widget.boilerStopped ? 'emergency' : 'urgent',
        replacementQuantity: 1,
      ),
    );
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

  Future<void> _pickPassportComponent() async {
    if (_unitComponents.isEmpty) return;
    final picked = await showDialog<EquipmentComponentModel>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Выбрать деталь из паспорта'),
        children: _unitComponents.map((c) {
          return SimpleDialogOption(
            onPressed: () => Navigator.of(ctx).pop(c),
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                EquipmentCatalogs.componentCategoryIcon(c.category),
                color: EquipmentCatalogs.componentStatusColor(c.status),
              ),
              title: Text(c.slotName, style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text(
                [
                  EquipmentCatalogs.componentCategoryLabels[c.category] ?? c.category,
                  if (c.model != null && c.model!.isNotEmpty) c.model!,
                  if (c.articleSku != null && c.articleSku!.isNotEmpty)
                    'SKU: ${c.articleSku}',
                ].join(' • '),
                style: const TextStyle(fontSize: 11.5),
              ),
            ),
          );
        }).toList(),
      ),
    );
    if (picked == null) return;
    _addDefectFromPassportComponent(picked);
  }

  Future<void> _addCustomPartDialog() async {
    String category = 'other';
    String customName = '';
    bool addToPassport = true;

    final draft = await showDialog<IncidentEquipmentDefectDraft>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('Вписать деталь вручную'),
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
                      .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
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
                    equipmentUnitId: widget.selectedUnitId,
                    equipmentUnitLocalUuid: widget.selectedUnitLocalUuid,
                    componentCategory: category,
                    customPartName: customName.trim(),
                    addToPassport: addToPassport,
                    failureMode: _defaultFailureModeForCategory(category),
                    requiredAction: 'repair',
                    affectedProperty: _defaultAffectedPropertyForCategory(category),
                    urgency: widget.boilerStopped ? 'emergency' : 'urgent',
                    replacementQuantity: 1,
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

  @override
  Widget build(BuildContext context) {
    final summaryAsync =
        ref.watch(boilerHouseEquipmentSummaryProvider(widget.boilerHouseId));
    final summary = summaryAsync.asData?.value;
    final units = summary?.units ?? const <BoilerEquipmentUnitModel>[];
    final selectedUnit = units
        .where((u) =>
            (widget.selectedUnitId != null && u.id == widget.selectedUnitId) ||
            (widget.selectedUnitLocalUuid != null &&
                u.localUuid == widget.selectedUnitLocalUuid))
        .firstOrNull;
    final unitPowerMw = selectedUnit != null && selectedUnit.effectivePowerMw > 0
        ? selectedUnit.effectivePowerMw
        : null;
    final cs = Theme.of(context).colorScheme;
    final effectiveMode =
        widget.boilerOperatingMode ?? (widget.boilerStopped ? 'stopped' : null);
    final showPowerLossControls = effectiveMode == 'reduced_power' ||
        effectiveMode == 'stopped' ||
        widget.powerLossPercent != null ||
        widget.powerLossMw != null;
    final addedCompIds = widget.defects
        .map((d) => d.componentId)
        .whereType<int>()
        .toSet();

    return Column(
      key: const ValueKey('incident_equipment_defect_picker'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Divider(height: 22, color: AppTheme.glassBorder(context)),
        Row(
          children: [
            const Icon(
              Icons.precision_manufacturing_rounded,
              size: 17,
              color: Color(0xFF0D9488),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                'Оборудование, мощность и сломанные узлы',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w800,
                  color: cs.onSurface,
                ),
              ),
            ),
            if (widget.defects.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFFDC2626).withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  'Узлов: ${widget.defects.length}',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFFDC2626),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'Опционально — укажите конкретный котёл, потерю мощности, причину и что нужно заменить.',
          style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
        ),
        const SizedBox(height: 10),

        // 1. Быстрый выбор котла / общекотельной группы (визуальные чипы + dropdown)
        if (units.isNotEmpty) ...[
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final u in units)
                ChoiceChip(
                  key: ValueKey('incident_unit_chip_${u.id ?? u.localUuid}'),
                  avatar: Icon(
                    EquipmentCatalogs.unitTypeIcon(u.unitType),
                    size: 15,
                    color: (widget.selectedUnitId == u.id)
                        ? Colors.white
                        : EquipmentCatalogs.unitStatusColor(u.status),
                  ),
                  label: Text(
                    u.effectivePowerMw > 0
                        ? '${u.name} · ${u.effectivePowerMw.toStringAsFixed(1)} МВт'
                        : u.name,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: (widget.selectedUnitId == u.id)
                          ? Colors.white
                          : cs.onSurface,
                    ),
                  ),
                  selected: widget.selectedUnitId != null &&
                      widget.selectedUnitId == u.id,
                  selectedColor: const Color(0xFF0D9488),
                  onSelected: (selected) {
                    if (selected) {
                      widget.onUnitChanged(u.id, localUuid: u.localUuid);
                    } else {
                      widget.onUnitChanged(null, localUuid: null);
                    }
                  },
                ),
            ],
          ),
          const SizedBox(height: 8),
        ],

        DropdownButtonFormField<int?>(
          key: const ValueKey('incident_equipment_unit_dropdown'),
          initialValue: units.any((u) => u.id == widget.selectedUnitId)
              ? widget.selectedUnitId
              : null,
          decoration: const InputDecoration(
            labelText: 'Аварийный котёл / группа (опционально)',
            isDense: true,
            border: OutlineInputBorder(),
          ),
          items: [
            const DropdownMenuItem<int?>(
              value: null,
              child: Text('Не привязан к конкретному агрегату'),
            ),
            ...units.map(
              (u) => DropdownMenuItem<int?>(
                value: u.id,
                child: Text(
                  '${u.name} (${EquipmentCatalogs.unitStatusLabels[u.status] ?? u.status})',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ],
          onChanged: (unitId) {
            final chosen = units.where((u) => u.id == unitId).firstOrNull;
            widget.onUnitChanged(unitId, localUuid: chosen?.localUuid);
          },
        ),

        // 1b. Превью свойств выбранного котла прямо в форме инцидента
        if (selectedUnit != null) ...[
          const SizedBox(height: 8),
          _SelectedBoilerSpecsPreview(
            unit: selectedUnit,
            boilerHouseId: widget.boilerHouseId,
          ),
        ],

        // 2. Режим работы котла и снижение мощности
        if (widget.selectedUnitId != null ||
            (widget.selectedUnitLocalUuid?.isNotEmpty ?? false) ||
            showPowerLossControls) ...[
          const SizedBox(height: 10),
          Text(
            'Режим котла и влияние на мощность',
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
                ('stopped', 'Аварийный останов', Icons.power_off_rounded, Color(0xFFDC2626)),
                ('reduced_power', 'Снижена мощность', Icons.trending_down_rounded, Color(0xFFD97706)),
                ('standby_switched', 'Перевод на резерв', Icons.swap_horiz_rounded, Color(0xFF0D9488)),
                ('running_with_defect', 'В работе с дефектом', Icons.warning_amber_rounded, Color(0xFFEA580C)),
              ])
                ChoiceChip(
                  key: ValueKey('incident_boiler_mode_${entry.$1}'),
                  avatar: Icon(
                    entry.$3,
                    size: 15,
                    color: effectiveMode == entry.$1 ? Colors.white : entry.$4,
                  ),
                  label: Text(
                    entry.$2,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: effectiveMode == entry.$1 ? Colors.white : cs.onSurface,
                    ),
                  ),
                  selected: effectiveMode == entry.$1,
                  selectedColor: entry.$4,
                  onSelected: (sel) {
                    final nextMode = sel ? entry.$1 : null;
                    if (widget.onOperatingModeChanged != null) {
                      widget.onOperatingModeChanged!(
                        nextMode,
                        boilerNumber: selectedUnit?.boilerNumber,
                        unitPowerMw: unitPowerMw,
                      );
                    } else {
                      widget.onBoilerStoppedChanged(
                        nextMode == 'stopped',
                        boilerNumber: selectedUnit?.boilerNumber,
                      );
                    }
                  },
                ),
            ],
          ),
          const SizedBox(height: 4),
          SwitchListTile.adaptive(
            key: const ValueKey('incident_boiler_stopped_switch'),
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text(
              'Котёл остановлен (аварийный останов)',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              widget.boilerStopped
                  ? 'Котёл перейдёт в «Аварийный останов», располагаемая мощность снизится'
                  : 'Котёл продолжает работу / в резерве',
              style: TextStyle(
                fontSize: 11.5,
                color: widget.boilerStopped
                    ? const Color(0xFFDC2626)
                    : cs.onSurfaceVariant,
              ),
            ),
            value: widget.boilerStopped,
            onChanged: (v) {
              if (widget.onOperatingModeChanged != null) {
                widget.onOperatingModeChanged!(
                  v ? 'stopped' : null,
                  boilerNumber: selectedUnit?.boilerNumber,
                  unitPowerMw: unitPowerMw,
                );
              } else {
                widget.onBoilerStoppedChanged(
                  v,
                  boilerNumber: selectedUnit?.boilerNumber,
                );
              }
            },
          ),
        ] else if (widget.onPowerLossChanged != null) ...[
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: ActionChip(
              key: const ValueKey('incident_specify_power_loss_btn'),
              avatar: const Icon(
                Icons.trending_down_rounded,
                size: 16,
                color: Color(0xFFD97706),
              ),
              label: const Text(
                'Указать снижение мощности котельной',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
              onPressed: () {
                if (widget.onOperatingModeChanged != null) {
                  widget.onOperatingModeChanged!('reduced_power');
                } else {
                  widget.onPowerLossChanged!(percent: 25);
                }
              },
            ),
          ),
        ],

        // 2b. Блок точного снижения мощности (%, МВт, Гкал/ч + баланс котельной)
        if (showPowerLossControls && widget.onPowerLossChanged != null) ...[
          const SizedBox(height: 6),
          _buildPowerLossCard(
            context,
            summary: summary,
            selectedUnit: selectedUnit,
            unitPowerMw: unitPowerMw,
          ),
        ],

        // 3. Что именно сломалось: запчасти из паспорта (1 тап) + быстрые категории
        const SizedBox(height: 10),
        Text(
          'Что именно вышло из строя / требует замены',
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            color: cs.onSurface,
          ),
        ),
        const SizedBox(height: 6),

        if (_loadingComponents)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 6),
            child: LinearProgressIndicator(minHeight: 2),
          ),

        // 3a. Прямые 1-тап чипы деталей из паспорта выбранного котла
        if (_unitComponents.isNotEmpty) ...[
          Text(
            'Узлы из паспорта (${selectedUnit?.name ?? "котла"}) — нажмите, чтобы добавить поломку:',
            style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 5),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final c in _unitComponents)
                ActionChip(
                  key: ValueKey('incident_passport_part_chip_${c.id ?? c.localUuid}'),
                  avatar: Icon(
                    addedCompIds.contains(c.id)
                        ? Icons.check_circle_rounded
                        : EquipmentCatalogs.componentCategoryIcon(c.category),
                    size: 15,
                    color: addedCompIds.contains(c.id)
                        ? const Color(0xFFDC2626)
                        : EquipmentCatalogs.componentStatusColor(c.status),
                  ),
                  label: Text(
                    (c.model != null && c.model!.isNotEmpty)
                        ? '${c.slotName} (${c.model})'
                        : c.slotName,
                    style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
                  ),
                  backgroundColor: addedCompIds.contains(c.id)
                      ? const Color(0xFFDC2626).withValues(alpha: 0.10)
                      : null,
                  onPressed: () => _addDefectFromPassportComponent(c),
                ),
            ],
          ),
          const SizedBox(height: 8),
        ],

        // 3b. Быстрые 1-тап категории (работают всегда, даже если паспорт котла ещё пуст!)
        Text(
          'Быстро добавить по типу узла:',
          style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
        ),
        const SizedBox(height: 5),
        Wrap(
          spacing: 6,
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
                key: ValueKey('incident_quick_cat_${quick.$1}'),
                visualDensity: VisualDensity.compact,
                avatar: Icon(
                  EquipmentCatalogs.componentCategoryIcon(quick.$1),
                  size: 14,
                  color: const Color(0xFF2563EB),
                ),
                label: Text(
                  '+ ${quick.$2}',
                  style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
                ),
                onPressed: () => _addQuickCategoryDefect(quick.$1, quick.$2),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            if (widget.selectedUnitId != null)
              FilledButton.tonalIcon(
                key: const ValueKey('incident_pick_passport_part_btn'),
                onPressed: _loadingComponents || _unitComponents.isEmpty
                    ? null
                    : _pickPassportComponent,
                icon: _loadingComponents
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.list_alt_rounded, size: 16),
                label: Text(
                  _unitComponents.isEmpty
                      ? 'В паспорте нет деталей'
                      : 'Из паспорта (${_unitComponents.length})',
                ),
              ),
            OutlinedButton.icon(
              key: const ValueKey('incident_add_custom_part_btn'),
              onPressed: _addCustomPartDialog,
              icon: const Icon(Icons.add_rounded, size: 16),
              label: const Text('Вписать деталь вручную'),
            ),
          ],
        ),

        // 4. Список выбранных дефектов с пострадавшими свойствами, Было→Стало, причиной и заменой
        for (int i = 0; i < widget.defects.length; i++) ...[
          const SizedBox(height: 10),
          _DefectDraftCard(
            index: i,
            draft: widget.defects[i],
            unitPowerMw: unitPowerMw,
            onChanged: (updated) => widget.onUpdateDefect(i, updated),
            onRemove: () => widget.onRemoveDefect(i),
          ),
        ],

        // 5. Краткая причина по котельной / котлу (быстрые чипы + поле ввода)
        if (widget.onRootCauseChanged != null) ...[
          const SizedBox(height: 12),
          Text(
            'Краткая причина неисправности (опционально)',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: cs.onSurface,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 5,
            children: [
              for (final preset in EquipmentCatalogs.rootCauseQuickPresets)
                ActionChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(preset, style: const TextStyle(fontSize: 11.5)),
                  onPressed: () {
                    final cur = _rootCauseCtrl.text.trim();
                    final next = cur.isEmpty
                        ? preset
                        : (cur.contains(preset) ? cur : '$cur; $preset');
                    _rootCauseCtrl.text = next;
                    widget.onRootCauseChanged!(next);
                  },
                ),
            ],
          ),
          const SizedBox(height: 6),
          TextField(
            key: const ValueKey('incident_root_cause_field'),
            controller: _rootCauseCtrl,
            maxLines: 2,
            decoration: InputDecoration(
              labelText: 'Причина по котлу / котельной',
              hintText: 'Например: прогар жаровой трубы, падение давления газа до 0.2 МПа...',
              isDense: true,
              border: const OutlineInputBorder(),
              suffixIcon: _rootCauseCtrl.text.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.close_rounded, size: 17),
                      onPressed: () {
                        _rootCauseCtrl.clear();
                        widget.onRootCauseChanged!(null);
                      },
                    )
                  : null,
            ),
            onChanged: (v) => widget.onRootCauseChanged!(v),
          ),
        ],
      ],
    );
  }

  Widget _buildPowerLossCard(
    BuildContext context, {
    required BoilerHouseEquipmentSummaryModel? summary,
    required BoilerEquipmentUnitModel? selectedUnit,
    required double? unitPowerMw,
  }) {
    final cs = Theme.of(context).colorScheme;
    final pct = (widget.powerLossPercent ?? 0).clamp(0.0, 100.0);
    final lossMw = widget.powerLossMw ??
        (unitPowerMw != null && pct > 0 ? unitPowerMw * pct / 100.0 : 0.0);
    final lossGcal = widget.powerLossGcalH ?? mwToGcalH(lossMw);

    // Прогноз баланса котельной после снижения мощности
    double? projectedAvailGcal;
    double? housesLoadGcal;
    if (summary != null && summary.housesTotalHeatLoadGcalH > 0) {
      housesLoadGcal = summary.housesTotalHeatLoadGcalH;
      final alreadyDeducted =
          selectedUnit != null && selectedUnit.status == 'faulty';
      final delta = alreadyDeducted ? 0.0 : lossGcal;
      projectedAvailGcal =
          (summary.availableThermalPowerGcalH - delta).clamp(0.0, 1e9);
    }
    final isDeficit = projectedAvailGcal != null &&
        housesLoadGcal != null &&
        projectedAvailGcal < housesLoadGcal - 1e-4;

    return Container(
      key: const ValueKey('incident_power_loss_card'),
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: const Color(0xFFD97706).withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: const Color(0xFFD97706).withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(
                Icons.speed_rounded,
                size: 16,
                color: Color(0xFFD97706),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Снижение мощности: −${pct.round()}%'
                  '${lossMw > 0 ? ' (−${lossMw.toStringAsFixed(2)} МВт / −${lossGcal.toStringAsFixed(2)} Гкал/ч)' : ''}',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFFB45309),
                  ),
                ),
              ),
              InkWell(
                onTap: () => widget.onPowerLossChanged!(clear: true),
                child: Icon(
                  Icons.close_rounded,
                  size: 16,
                  color: cs.onSurfaceVariant,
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
                  key: ValueKey('incident_power_loss_pct_$preset'),
                  visualDensity: VisualDensity.compact,
                  label: Text(
                    preset == 100 ? '−100% (останов)' : '−$preset%',
                    style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
                  ),
                  selected: (pct - preset).abs() < 0.5,
                  selectedColor: preset == 100
                      ? const Color(0xFFDC2626)
                      : const Color(0xFFD97706),
                  labelStyle: TextStyle(
                    color: (pct - preset).abs() < 0.5 ? Colors.white : cs.onSurface,
                  ),
                  onSelected: (_) {
                    widget.onPowerLossChanged!(
                      percent: preset.toDouble(),
                      unitPowerMw: unitPowerMw,
                    );
                  },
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
            onChanged: (v) {
              widget.onPowerLossChanged!(
                percent: v.roundToDouble(),
                unitPowerMw: unitPowerMw,
              );
            },
          ),
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('incident_power_loss_mw_field'),
                  controller: _lossMwCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Потеря, МВт',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (v) {
                    final parsed = double.tryParse(v.trim().replaceAll(',', '.'));
                    if (parsed != null) {
                      widget.onPowerLossChanged!(
                        mw: parsed,
                        unitPowerMw: unitPowerMw,
                      );
                    }
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  key: const ValueKey('incident_power_loss_gcal_field'),
                  controller: _lossGcalCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Потеря, Гкал/ч',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (v) {
                    final parsed = double.tryParse(v.trim().replaceAll(',', '.'));
                    if (parsed != null) {
                      widget.onPowerLossChanged!(
                        gcalH: parsed,
                        unitPowerMw: unitPowerMw,
                      );
                    }
                  },
                ),
              ),
            ],
          ),
          if (unitPowerMw != null && lossMw > 0) ...[
            const SizedBox(height: 6),
            Text(
              '${selectedUnit!.name}: ${unitPowerMw.toStringAsFixed(2)} → '
              '${(unitPowerMw - lossMw).clamp(0.0, unitPowerMw).toStringAsFixed(2)} МВт',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: cs.onSurface,
              ),
            ),
          ],
          if (projectedAvailGcal != null && housesLoadGcal != null) ...[
            const SizedBox(height: 5),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(
                color: (isDeficit
                        ? const Color(0xFFDC2626)
                        : const Color(0xFF0D9488))
                    .withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                isDeficit
                    ? 'ДЕФИЦИТ: останется ${projectedAvailGcal.toStringAsFixed(2)} Гкал/ч при нагрузке домов ${housesLoadGcal.toStringAsFixed(2)} Гкал/ч — нужен запуск резерва!'
                    : 'Баланс котельной: останется ${projectedAvailGcal.toStringAsFixed(2)} Гкал/ч при нагрузке домов ${housesLoadGcal.toStringAsFixed(2)} Гкал/ч',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: isDeficit
                      ? const Color(0xFFDC2626)
                      : const Color(0xFF0F766E),
                ),
              ),
            ),
          ],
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
      key: const ValueKey('incident_form_boiler_specs_card'),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: AppTheme.glassBorder(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                EquipmentCatalogs.unitTypeIcon(unit.unitType),
                size: 15,
                color: statusColor,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Свойства: ${unit.name}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                ),
              ),
              if (unit.id != null && unit.id! > 0)
                TextButton.icon(
                  key: const ValueKey('incident_form_open_boiler_props_btn'),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    minimumSize: const Size(0, 28),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () {
                    showEquipmentUnitDetailSheet(
                      context,
                      unitId: unit.id!,
                      boilerHouseId: boilerHouseId,
                    );
                  },
                  icon: const Icon(Icons.open_in_new_rounded, size: 14),
                  label: const Text(
                    'Паспорт',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                ),
            ],
          ),
          if (chips.isNotEmpty) ...[
            const SizedBox(height: 5),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: chips
                  .map(
                    (c) => Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                      decoration: BoxDecoration(
                        color: cs.surface.withValues(alpha: 0.85),
                        borderRadius: BorderRadius.circular(7),
                        border: Border.all(
                          color: AppTheme.glassBorder(context),
                          width: 0.7,
                        ),
                      ),
                      child: Text(
                        c,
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
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isReplace
              ? const Color(0xFFDC2626).withValues(alpha: 0.45)
              : AppTheme.glassBorder(context),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Заголовок детали
          Row(
            children: [
              Icon(
                EquipmentCatalogs.componentCategoryIcon(draft.componentCategory),
                size: 16,
                color: const Color(0xFFDC2626),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                ),
              ),
              if (draft.addToPassport && isCustomPart)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0D9488).withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Text(
                    '+ В паспорт',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF0D9488),
                    ),
                  ),
                ),
              IconButton(
                tooltip: 'Удалить',
                visualDensity: VisualDensity.compact,
                onPressed: onRemove,
                icon: const Icon(Icons.close_rounded, size: 17),
              ),
            ],
          ),

          if ((draft.modelHint != null && draft.modelHint!.isNotEmpty) ||
              (draft.articleSkuHint != null && draft.articleSkuHint!.isNotEmpty)) ...[
            Text(
              [
                if (draft.modelHint != null && draft.modelHint!.isNotEmpty)
                  draft.modelHint!,
                if (draft.articleSkuHint != null && draft.articleSkuHint!.isNotEmpty)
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

          // Для детали без привязки к паспорту — уточнение названия прямо в карточке
          if (isCustomPart) ...[
            TextFormField(
              key: ValueKey('defect_custom_name_${draft.localUuid}'),
              initialValue: draft.customPartName ?? '',
              decoration: const InputDecoration(
                labelText: 'Уточнить название узла / детали',
                hintText: 'Напр. Насос сетевой №2, Клапан ПЗК-50, Датчик давления',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => onChanged(draft.copyWith(customPartName: v)),
            ),
            const SizedBox(height: 8),
          ],

          // 1. Какое свойство / параметр пострадало
          DropdownButtonFormField<String?>(
            key: ValueKey('defect_affected_prop_${draft.localUuid}_${draft.affectedProperty}'),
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

          // 2. Было (норма) → Стало (факт)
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
                child: Icon(Icons.arrow_forward_rounded, size: 16),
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

          // 3. Что случилось (характер неисправности)
          DropdownButtonFormField<String>(
            key: ValueKey('defect_failure_${draft.localUuid}_${draft.failureMode}'),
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

          // 4. Что требуется сделать (4 понятных чипа)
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
                  onSelected: (_) => onChanged(draft.copyWith(requiredAction: act.$1)),
                ),
            ],
          ),
          const SizedBox(height: 8),

          // 5. Срочность и заявка «Что привезти / заменить»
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
                        ? 'Что нужно привезти / заменить (модель, размер, SKU)'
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
                width: 78,
                child: TextFormField(
                  key: ValueKey('defect_replace_qty_${draft.localUuid}'),
                  initialValue: draft.replacementQuantity != null
                      ? (draft.replacementQuantity! ==
                              draft.replacementQuantity!.roundToDouble()
                          ? '${draft.replacementQuantity!.round()}'
                          : '${draft.replacementQuantity}')
                      : '1',
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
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

          // 6. Комментарий бригаде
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
