/// Карточка «Повреждённый котёл и узлы» внутри `IncidentDetailScreen`.
///
/// Отображает привязанный котёл (со статусом), список сломанных запчастей
/// (характер поломки, требуемое действие, модель + артикул SKU для снабжения)
/// и две прямые кнопки для бригады: «Заменить деталь» и «Отремонтировано».
///
/// Кроссплатформенный (Web/Mobile).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/equipment_models.dart';
import '../../models/incident_models.dart';
import '../../services/equipment_service.dart';
import '../../utils/app_theme.dart';
import '../base_card.dart';
import '../ios_ui.dart';
import 'component_replace_dialog.dart';
import 'equipment_unit_detail_sheet.dart';

class IncidentEquipmentDefectsCard extends ConsumerStatefulWidget {
  final IncidentResponse incident;
  final bool canAct;
  final Future<void> Function() onUpdated;

  const IncidentEquipmentDefectsCard({
    super.key,
    required this.incident,
    required this.canAct,
    required this.onUpdated,
  });

  @override
  ConsumerState<IncidentEquipmentDefectsCard> createState() =>
      _IncidentEquipmentDefectsCardState();
}

class _IncidentEquipmentDefectsCardState
    extends ConsumerState<IncidentEquipmentDefectsCard> {
  final Set<int> _busyDefectIds = <int>{};

  Future<void> _replaceDefectComponent(IncidentEquipmentDefectModel defect) async {
    final compId = defect.componentId;
    if (compId == null || compId <= 0) return;

    // Пробуем получить актуальную модель запчасти из карточки котла для полного превью
    EquipmentComponentModel comp = EquipmentComponentModel(
      id: compId,
      localUuid: defect.localUuid,
      boilerHouseId: widget.incident.boilerHouseId ?? 0,
      equipmentUnitId: defect.equipmentUnitId ?? widget.incident.equipmentUnitId,
      slotName: defect.displayPartName,
      category: defect.componentCategory,
      manufacturer: defect.manufacturer,
      model: defect.model,
      articleSku: defect.articleSku,
      status: 'faulty',
    );
    final unitId = defect.equipmentUnitId ?? widget.incident.equipmentUnitId;
    if (unitId != null && unitId > 0) {
      try {
        final detail =
            await ref.read(equipmentServiceProvider).getUnitDetail(unitId);
        final match = detail.components.where((c) => c.id == compId).firstOrNull;
        if (match != null) comp = match;
      } catch (_) {}
    }
    if (!mounted) return;

    final res = await showComponentReplaceDialog(
      context,
      component: comp,
      incidentId: widget.incident.id,
      incidentDefectId: defect.id,
      initialReason: 'emergency',
    );
    if (res != null) {
      if (widget.incident.boilerHouseId != null) {
        ref.invalidate(
          boilerHouseEquipmentSummaryProvider(widget.incident.boilerHouseId!),
        );
      }
      await widget.onUpdated();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Деталь заменена, дефект закрыт, журнал обновлён'),
          ),
        );
      }
    }
  }

  Future<void> _markDefectRepaired(IncidentEquipmentDefectModel defect) async {
    String notes = '';
    String? restoreStatus;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('Отремонтировано без замены'),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Узел «${defect.displayPartName}» вернётся в строй, в журнал котла добавится запись ТО/ремонта.',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
                const SizedBox(height: 10),
                TextFormField(
                  decoration: const InputDecoration(
                    labelText: 'Выполненные работы',
                    hintText: 'Например: заварили свищ, опрессовали',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  maxLines: 2,
                  onChanged: (v) => notes = v,
                ),
                if (widget.incident.boilerStopped) ...[
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String?>(
                    initialValue: restoreStatus,
                    decoration: const InputDecoration(
                      labelText: 'Статус котла после ремонта',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    items: const [
                      DropdownMenuItem<String?>(
                        value: null,
                        child: Text('Не менять до закрытия инцидента'),
                      ),
                      DropdownMenuItem<String?>(
                        value: 'active',
                        child: Text('Вернуть котёл «В работу»'),
                      ),
                      DropdownMenuItem<String?>(
                        value: 'standby',
                        child: Text('Перевести котёл «В резерв»'),
                      ),
                    ],
                    onChanged: (v) => setDlg(() => restoreStatus = v),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF0D9488),
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Подтвердить ремонт'),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;

    setState(() => _busyDefectIds.add(defect.id));
    try {
      await ref.read(equipmentServiceProvider).markDefectRepaired(
            incidentId: widget.incident.id,
            defectId: defect.id,
            notes: notes.trim().isEmpty ? null : notes.trim(),
            restoreBoilerStatus: restoreStatus,
          );
      if (widget.incident.boilerHouseId != null) {
        ref.invalidate(
          boilerHouseEquipmentSummaryProvider(widget.incident.boilerHouseId!),
        );
      }
      await widget.onUpdated();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Ремонт зафиксирован в паспорте котла')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка отметки ремонта: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busyDefectIds.remove(defect.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final inc = widget.incident;
    final unit = inc.equipmentUnit;
    final defects = inc.equipmentDefects;
    if (unit == null && defects.isEmpty) {
      return const SizedBox.shrink();
    }
    final cs = Theme.of(context).colorScheme;
    final unitStatusColor = unit != null
        ? EquipmentCatalogs.unitStatusColor(unit.status)
        : const Color(0xFFD97706);

    return BaseCard(
      key: const ValueKey('incident_equipment_defects_card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                icon: EquipmentCatalogs.unitTypeIcon(unit?.unitType ?? 'boiler'),
                color: inc.boilerStopped ? const Color(0xFFDC2626) : unitStatusColor,
                size: 32,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Повреждённый котёл и узлы',
                      style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800),
                    ),
                    if (unit != null)
                      Text(
                        '${unit.name}${unit.model != null && unit.model!.isNotEmpty ? ' • ${unit.model}' : ''}',
                        style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                      ),
                  ],
                ),
              ),
              if (unit != null)
                IosStatusPill(
                  label: EquipmentCatalogs.unitStatusLabels[unit.status] ??
                      unit.status,
                  color: unitStatusColor,
                ),
            ],
          ),

          if (inc.boilerStopped) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFFDC2626).withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: const Color(0xFFDC2626).withValues(alpha: 0.4),
                ),
              ),
              child: const Row(
                children: [
                  Icon(
                    Icons.report_problem_rounded,
                    size: 16,
                    color: Color(0xFFDC2626),
                  ),
                  SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Котёл остановлен — располагаемая мощность котельной снижена',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFFDC2626),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],

          if (unit != null && inc.boilerHouseId != null) ...[
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () {
                  showEquipmentUnitDetailSheet(
                    context,
                    unitId: unit.id,
                    boilerHouseId: inc.boilerHouseId!,
                    onChanged: () => widget.onUpdated(),
                  );
                },
                icon: const Icon(Icons.open_in_new_rounded, size: 15),
                label: const Text('Открыть паспорт и схему котла'),
              ),
            ),
          ],

          if (defects.isNotEmpty) ...[
            Divider(height: 16, color: AppTheme.glassBorder(context)),
            for (final d in defects) _buildDefectTile(context, d),
          ],
        ],
      ),
    );
  }

  Widget _buildDefectTile(
    BuildContext context,
    IncidentEquipmentDefectModel d,
  ) {
    final cs = Theme.of(context).colorScheme;
    final busy = _busyDefectIds.contains(d.id);
    final isReplaceReq = d.requiredAction == 'replace';
    final hasSupplyInfo =
        (d.model != null && d.model!.isNotEmpty) ||
        (d.articleSku != null && d.articleSku!.isNotEmpty);

    return Container(
      key: ValueKey('incident_defect_tile_${d.id}'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: d.isResolved
            ? const Color(0xFF0D9488).withValues(alpha: 0.08)
            : cs.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: d.isResolved
              ? const Color(0xFF0D9488).withValues(alpha: 0.4)
              : isReplaceReq
                  ? const Color(0xFFDC2626).withValues(alpha: 0.45)
                  : AppTheme.glassBorder(context),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                EquipmentCatalogs.componentCategoryIcon(d.componentCategory),
                size: 16,
                color: d.isResolved
                    ? const Color(0xFF0D9488)
                    : const Color(0xFFDC2626),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  d.displayPartName,
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                ),
              ),
              IosStatusPill(
                label: d.isResolved
                    ? 'Устранено'
                    : (EquipmentCatalogs.requiredActionLabels[d.requiredAction] ??
                        d.requiredAction),
                color: d.isResolved
                    ? const Color(0xFF0D9488)
                    : (isReplaceReq
                        ? const Color(0xFFDC2626)
                        : const Color(0xFFD97706)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Неисправность: ${EquipmentCatalogs.failureModeLabels[d.failureMode] ?? d.failureMode}',
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
          ),
          if (hasSupplyInfo) ...[
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: const Color(0xFF2563EB).withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '${isReplaceReq ? 'Снабжение: ' : ''}${[
                  if (d.manufacturer != null && d.manufacturer!.isNotEmpty)
                    d.manufacturer!,
                  if (d.model != null && d.model!.isNotEmpty) d.model!,
                  if (d.articleSku != null && d.articleSku!.isNotEmpty)
                    'SKU: ${d.articleSku}',
                ].join(' • ')}',
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF2563EB),
                ),
              ),
            ),
          ],
          if (d.defectNotes != null && d.defectNotes!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(d.defectNotes!, style: const TextStyle(fontSize: 12)),
          ],
          if (!d.isResolved && widget.canAct) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (d.componentId != null && d.componentId! > 0)
                  FilledButton.icon(
                    key: ValueKey('incident_defect_replace_btn_${d.id}'),
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF2563EB),
                    ),
                    onPressed: busy ? null : () => _replaceDefectComponent(d),
                    icon: const Icon(Icons.swap_horiz_rounded, size: 16),
                    label: const Text('Заменить деталь'),
                  ),
                OutlinedButton.icon(
                  key: ValueKey('incident_defect_repaired_btn_${d.id}'),
                  onPressed: busy ? null : () => _markDefectRepaired(d),
                  icon: busy
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.build_circle_outlined, size: 16),
                  label: const Text('Отремонтировано'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
