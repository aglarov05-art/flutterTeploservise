/// Каскадный выбор котла/группы и неисправных узлов/запчастей в форме инцидента.
///
/// Поддерживает:
/// - выбор котла / общекотельной группы + тумблер «Котёл остановлен»;
/// - мультивыбор запчастей из паспорта котла (с подтягиванием модели и SKU);
/// - неблокирующий ввод «в 3 часа ночи» с чекбоксом «Добавить в паспорт котла»;
/// - структурированные поля `failure_mode` (что случилось) + `required_action` (что требуется).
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
  final List<IncidentEquipmentDefectDraft> defects;
  final void Function(int? unitId, {String? localUuid}) onUnitChanged;
  final void Function(bool stopped, {int? boilerNumber}) onBoilerStoppedChanged;
  final void Function(IncidentEquipmentDefectDraft defect) onAddDefect;
  final void Function(int index, IncidentEquipmentDefectDraft defect) onUpdateDefect;
  final void Function(int index) onRemoveDefect;

  const IncidentEquipmentDefectPicker({
    super.key,
    required this.boilerHouseId,
    required this.selectedUnitId,
    this.selectedUnitLocalUuid,
    required this.boilerStopped,
    required this.defects,
    required this.onUnitChanged,
    required this.onBoilerStoppedChanged,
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

  @override
  void initState() {
    super.initState();
    if (widget.selectedUnitId != null) {
      _loadComponentsForUnit(widget.selectedUnitId!);
    }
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
    widget.onAddDefect(
      IncidentEquipmentDefectDraft(
        localUuid: _uuid.v4(),
        equipmentUnitId: widget.selectedUnitId,
        equipmentUnitLocalUuid: widget.selectedUnitLocalUuid,
        componentId: picked.id,
        componentLocalUuid: picked.localUuid,
        componentCategory: picked.category,
        failureMode: 'other',
        requiredAction: 'repair',
        displaySlotName: picked.slotName,
        modelHint: picked.model,
        articleSkuHint: picked.articleSku,
      ),
    );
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
                    failureMode: 'other',
                    requiredAction: 'repair',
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
    final units = summaryAsync.asData?.value.units ?? const <BoilerEquipmentUnitModel>[];
    final selectedUnit = units
        .where((u) =>
            (widget.selectedUnitId != null && u.id == widget.selectedUnitId) ||
            (widget.selectedUnitLocalUuid != null &&
                u.localUuid == widget.selectedUnitLocalUuid))
        .firstOrNull;
    final cs = Theme.of(context).colorScheme;

    return Column(
      key: const ValueKey('incident_equipment_defect_picker'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Divider(height: 22, color: AppTheme.glassBorder(context)),
        Row(
          children: [
            const Icon(
              Icons.precision_manufacturing_rounded,
              size: 16,
              color: Color(0xFF0D9488),
            ),
            const SizedBox(width: 6),
            Text(
              'Оборудование и сломанные узлы',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: cs.onSurface,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),

        // 1. Выбор котла / общекотельной группы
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

        // 2. Тумблер «Котёл остановлен»
        if (widget.selectedUnitId != null ||
            (widget.selectedUnitLocalUuid?.isNotEmpty ?? false)) ...[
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
            onChanged: (v) => widget.onBoilerStoppedChanged(
              v,
              boilerNumber: selectedUnit?.boilerNumber,
            ),
          ),
        ],

        // 3. Кнопки добавления сломанной детали
        const SizedBox(height: 6),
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

        // 4. Список выбранных дефектов с failure_mode + required_action
        for (int i = 0; i < widget.defects.length; i++) ...[
          const SizedBox(height: 10),
          _DefectDraftCard(
            index: i,
            draft: widget.defects[i],
            onChanged: (updated) => widget.onUpdateDefect(i, updated),
            onRemove: () => widget.onRemoveDefect(i),
          ),
        ],
      ],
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
  final void Function(IncidentEquipmentDefectDraft updated) onChanged;
  final VoidCallback onRemove;

  const _DefectDraftCard({
    required this.index,
    required this.draft,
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

    return Container(
      padding: const EdgeInsets.all(10),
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
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                ),
              ),
              if (draft.addToPassport)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0D9488).withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: const Text(
                    '+ в паспорт',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF0D9488),
                    ),
                  ),
                ),
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.close_rounded, size: 17),
                onPressed: onRemove,
              ),
            ],
          ),
          if (isReplace &&
              ((draft.modelHint?.isNotEmpty ?? false) ||
                  (draft.articleSkuHint?.isNotEmpty ?? false))) ...[
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                'Для заявки в снабжение: '
                '${[
                  if (draft.modelHint != null && draft.modelHint!.isNotEmpty)
                    draft.modelHint!,
                  if (draft.articleSkuHint != null &&
                      draft.articleSkuHint!.isNotEmpty)
                    'SKU: ${draft.articleSkuHint}',
                ].join(' • ')}',
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF2563EB),
                ),
              ),
            ),
          ],
          const SizedBox(height: 6),
          DropdownButtonFormField<String>(
            initialValue: EquipmentCatalogs.failureModeLabels.containsKey(draft.failureMode)
                ? draft.failureMode
                : 'other',
            decoration: const InputDecoration(
              labelText: 'Что случилось (характер неисправности)',
              isDense: true,
              border: OutlineInputBorder(),
            ),
            items: EquipmentCatalogs.failureModeLabels.entries
                .map(
                  (e) => DropdownMenuItem(
                    value: e.key,
                    child: Text(e.value, overflow: TextOverflow.ellipsis),
                  ),
                )
                .toList(),
            onChanged: (v) {
              if (v != null) onChanged(draft.copyWith(failureMode: v));
            },
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: EquipmentCatalogs.requiredActionLabels.entries.map((e) {
              final selected = draft.requiredAction == e.key;
              return ChoiceChip(
                label: Text(e.value, style: const TextStyle(fontSize: 11.5)),
                selected: selected,
                visualDensity: VisualDensity.compact,
                onSelected: (_) => onChanged(draft.copyWith(requiredAction: e.key)),
              );
            }).toList(),
          ),
          const SizedBox(height: 6),
          TextFormField(
            initialValue: draft.defectNotes ?? '',
            decoration: const InputDecoration(
              hintText: 'Примечание бригаде (опционально)…',
              isDense: true,
              border: OutlineInputBorder(),
            ),
            onChanged: (v) => onChanged(draft.copyWith(defectNotes: v)),
          ),
        ],
      ),
    );
  }
}
