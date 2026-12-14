/// Мастер замены / модернизации узла или запчасти («Было → Стало»).
///
/// Кроссплатформенный (Web/Mobile), переиспользуется из `EquipmentUnitDetailSheet`
/// и напрямую из карточки аварийного инцидента (`IncidentDetailScreen`).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/equipment_models.dart';
import '../../services/equipment_service.dart';
import '../../services/realtime_event_bus.dart';
import '../../utils/realtime_screen_mixin.dart';

/// Открывает диалог транзакционной замены / модернизации запчасти.
Future<ComponentReplaceResponseModel?> showComponentReplaceDialog(
  BuildContext context, {
  required EquipmentComponentModel component,
  int? incidentId,
  int? incidentDefectId,
  String? initialReason,
}) {
  return showDialog<ComponentReplaceResponseModel>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ComponentReplaceDialog(
      component: component,
      incidentId: incidentId,
      incidentDefectId: incidentDefectId,
      initialReason: initialReason ?? (incidentId != null ? 'emergency' : 'wear'),
    ),
  );
}

/// Чистый расчёт превью дельты «Было → Стало» (экспортируется для unit-тестов).
({String eventType, String label, double? deltaPercent}) computeReplacePreviewDelta({
  required EquipmentComponentModel oldComp,
  double? newThermalKw,
  double? newElectricKw,
  double? newFlowM3H,
}) {
  final pairs = <(String, double?, double?)>[
    ('Тепл. мощность', oldComp.thermalPowerKw, newThermalKw ?? oldComp.thermalPowerKw),
    ('Эл. мощность', oldComp.electricPowerKw, newElectricKw ?? oldComp.electricPowerKw),
    ('Подача', oldComp.flowRateM3H, newFlowM3H ?? oldComp.flowRateM3H),
  ];
  for (final (_, oldVal, newVal) in pairs) {
    if (oldVal != null && newVal != null && oldVal > 0) {
      if ((newVal - oldVal).abs() > 1e-6) {
        final pct = ((newVal - oldVal) / oldVal) * 100.0;
        final rounded = double.parse(pct.toStringAsFixed(1));
        if (newVal > oldVal) {
          return (
            eventType: 'upgraded',
            label: 'Усиление (+${rounded.toStringAsFixed(1)}%)',
            deltaPercent: rounded,
          );
        }
        return (
          eventType: 'downgraded',
          label: 'Снижение (${rounded.toStringAsFixed(1)}%)',
          deltaPercent: rounded,
        );
      }
    }
  }
  return (eventType: 'replaced', label: 'Замена (аналог)', deltaPercent: null);
}

class _ComponentReplaceDialog extends ConsumerStatefulWidget {
  final EquipmentComponentModel component;
  final int? incidentId;
  final int? incidentDefectId;
  final String initialReason;

  const _ComponentReplaceDialog({
    required this.component,
    this.incidentId,
    this.incidentDefectId,
    required this.initialReason,
  });

  @override
  ConsumerState<_ComponentReplaceDialog> createState() =>
      _ComponentReplaceDialogState();
}

class _ComponentReplaceDialogState
    extends ConsumerState<_ComponentReplaceDialog>
    with RealtimeScreenMixin<_ComponentReplaceDialog> {
  late EquipmentComponentModel _current;
  int _request = 0;
  bool _checking = false;
  bool _removed = false;
  bool _review = false;
  bool _failed = false;

  bool get _canReplace => !_submitting && !_checking && !_removed && !_review && !_failed;
  late final TextEditingController _manufacturerCtrl;
  late final TextEditingController _modelCtrl;
  late final TextEditingController _skuCtrl;
  late final TextEditingController _serialCtrl;
  late final TextEditingController _thermalKwCtrl;
  late final TextEditingController _electricKwCtrl;
  late final TextEditingController _flowCtrl;
  late final TextEditingController _headCtrl;
  late final TextEditingController _dnCtrl;
  late final TextEditingController _pressureCtrl;
  late final TextEditingController _notesCtrl;

  late String _reason;
  String _disposition = 'scrapped';
  bool _recalculatePower = true;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final c = widget.component;
    _current = c;
    if (c.id != null && c.id! > 0) {
      subscribeRealtime(
        const {'equipment_component', 'boiler_equipment_unit', 'incident_equipment_defect'},
        where: (event) {
          if (event.isBulkReload) return affectsBoilerHouse(event, c.boilerHouseId);
          if (event.entityType == 'equipment_component') return event.affectsId(c.id!);
          if (event.entityType == 'incident_equipment_defect') {
            return widget.incidentDefectId != null && event.affectsId(widget.incidentDefectId!);
          }
          return c.equipmentUnitId != null && event.affectsId(c.equipmentUnitId!);
        },
        onEvents: (events) {
          if (events.any((event) => event.action == RealtimeAction.delete &&
              const {'equipment_component', 'boiler_equipment_unit', 'incident_equipment_defect'}
                  .contains(event.entityType))) {
            ++_request;
            setState(() {
              _removed = true;
              _checking = false;
            });
          } else {
            _refreshSource();
          }
        },
      );
    }
    _reason = widget.initialReason;
    _manufacturerCtrl = TextEditingController(text: c.manufacturer ?? '');
    _modelCtrl = TextEditingController(text: c.model ?? '');
    _skuCtrl = TextEditingController(text: c.articleSku ?? '');
    _serialCtrl = TextEditingController();
    _thermalKwCtrl = TextEditingController(
      text: c.thermalPowerKw != null ? c.thermalPowerKw!.toString() : '',
    );
    _electricKwCtrl = TextEditingController(
      text: c.electricPowerKw != null ? c.electricPowerKw!.toString() : '',
    );
    _flowCtrl = TextEditingController(
      text: c.flowRateM3H != null ? c.flowRateM3H!.toString() : '',
    );
    _headCtrl = TextEditingController(
      text: c.headM != null ? c.headM!.toString() : '',
    );
    _dnCtrl = TextEditingController(text: c.dnMm != null ? '${c.dnMm}' : '');
    _pressureCtrl = TextEditingController(
      text: c.pressureMpa != null ? c.pressureMpa!.toString() : '',
    );
    _notesCtrl = TextEditingController();
  }

  @override
  void dispose() {
    _manufacturerCtrl.dispose();
    _modelCtrl.dispose();
    _skuCtrl.dispose();
    _serialCtrl.dispose();
    _thermalKwCtrl.dispose();
    _electricKwCtrl.dispose();
    _flowCtrl.dispose();
    _headCtrl.dispose();
    _dnCtrl.dispose();
    _pressureCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  double? _parseDouble(TextEditingController ctrl) {
    final t = ctrl.text.trim().replaceAll(',', '.');
    if (t.isEmpty) return null;
    return double.tryParse(t);
  }

  int? _parseInt(TextEditingController ctrl) {
    final t = ctrl.text.trim();
    if (t.isEmpty) return null;
    return int.tryParse(t);
  }

  Future<void> _refreshSource() async {
    if (_removed) return;
    final request = ++_request;
    final id = _current.equipmentUnitId;
    if (id == null) {
      setState(() => _removed = true);
      return;
    }
    setState(() => _checking = true);
    try {
      final detail = await ref.read(equipmentServiceProvider)
          .getUnitDetail(id, includeArchived: true, allowOfflineFallback: false);
      if (!mounted || request != _request) return;
      final fresh = detail.components.where((c) => c.id == _current.id).firstOrNull;
      setState(() {
        _checking = false;
        _failed = false;
        if (fresh == null || fresh.isArchived) {
          _removed = true;
        } else {
          if (fresh.updatedAt == null || fresh.updatedAt != _current.updatedAt) _review = true;
          _current = fresh;
        }
      });
    } catch (_) {
      if (!mounted || request != _request) return;
      setState(() {
        _checking = false;
        _failed = true;
      });
    }
  }

  Future<void> _submit() async {
    if (!_canReplace) return;
    final compId = _current.id;
    if (compId == null || compId <= 0) {
      setState(() => _error = 'Деталь ещё не синхронизирована с сервером.');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final res = await ref.read(equipmentServiceProvider).replaceComponent(
            compId,
            manufacturer: _manufacturerCtrl.text.trim().isEmpty
                ? null
                : _manufacturerCtrl.text.trim(),
            model: _modelCtrl.text.trim().isEmpty ? null : _modelCtrl.text.trim(),
            articleSku:
                _skuCtrl.text.trim().isEmpty ? null : _skuCtrl.text.trim(),
            serialNumber: _serialCtrl.text.trim().isEmpty
                ? null
                : _serialCtrl.text.trim(),
            thermalPowerKw: _parseDouble(_thermalKwCtrl),
            electricPowerKw: _parseDouble(_electricKwCtrl),
            flowRateM3H: _parseDouble(_flowCtrl),
            headM: _parseDouble(_headCtrl),
            dnMm: _parseInt(_dnCtrl),
            pressureMpa: _parseDouble(_pressureCtrl),
            reason: _reason,
            oldPartDisposition: _disposition,
            incidentId: widget.incidentId,
            incidentDefectId: widget.incidentDefectId,
            recalculateUnitPower: _recalculatePower,
            notes:
                _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
          );
      if (mounted) {
        Navigator.of(context).pop(res);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _error = 'Ошибка замены: $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _current;
    final theme = Theme.of(context);
    final preview = computeReplacePreviewDelta(
      oldComp: c,
      newThermalKw: _parseDouble(_thermalKwCtrl),
      newElectricKw: _parseDouble(_electricKwCtrl),
      newFlowM3H: _parseDouble(_flowCtrl),
    );
    final badgeColor = EquipmentCatalogs.eventTypeColor(preview.eventType);

    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.swap_horiz_rounded, color: Color(0xFF0D9488)),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Замена / модернизация',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                ),
                Text(
                  c.slotName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_checking) const LinearProgressIndicator(),
              if (_removed)
                const Text('Замена недоступна. Заново откройте карточку оборудования.')
              else if (_failed)
                TextButton(onPressed: _refreshSource, child: const Text('Повторить проверку детали'))
              else if (_review) ...[
                const Text('Деталь изменена на другом устройстве. Проверьте исходные параметры и свой ввод.'),
                TextButton(onPressed: () => setState(() => _review = false),
                    child: const Text('Параметры проверены')),
              ],
              // Живое превью «Было → Стало»
              Container(
                key: const ValueKey('replace_delta_preview_box'),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: badgeColor.withValues(alpha: 0.45)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: badgeColor,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            preview.label,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (widget.incidentId != null) ...[
                          const SizedBox(width: 8),
                          Text(
                            'По инциденту #${widget.incidentId}',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Было: ${c.manufacturer ?? ''} ${c.model ?? '—'}'
                      '${c.specsSummaryLine.isNotEmpty ? ' (${c.specsSummaryLine})' : ''}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _reason,
                      decoration: const InputDecoration(
                        labelText: 'Причина замены',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      items: EquipmentCatalogs.changeReasonLabels.entries
                          .map(
                            (e) => DropdownMenuItem(
                              value: e.key,
                              child: Text(e.value, overflow: TextOverflow.ellipsis),
                            ),
                          )
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setState(() => _reason = v);
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _disposition,
                      decoration: const InputDecoration(
                        labelText: 'Судьба старой детали',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      items: EquipmentCatalogs.dispositionLabels.entries
                          .map(
                            (e) => DropdownMenuItem(
                              value: e.key,
                              child: Text(e.value, overflow: TextOverflow.ellipsis),
                            ),
                          )
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setState(() => _disposition = v);
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),

              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _manufacturerCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Производитель',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _modelCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Новая модель',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),

              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _skuCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Артикул (SKU)',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _serialCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Серийный № новой',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),

              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('replace_thermal_kw_field'),
                      controller: _thermalKwCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        labelText: 'Тепл. мощность (кВт)',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _electricKwCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        labelText: 'Эл. мощность (кВт)',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),

              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _flowCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        labelText: 'Подача (м³/ч)',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _headCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        labelText: 'Напор (м)',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),

              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _dnCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Ду (мм)',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _pressureCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        labelText: 'Давление (МПа)',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),

              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text(
                  'Пересчитать фактическую мощность котла',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Старая деталь уйдёт в архив, пин со схемы перенесётся на новую',
                  style: TextStyle(fontSize: 11.5),
                ),
                value: _recalculatePower,
                onChanged: (v) => setState(() => _recalculatePower = v),
              ),

              TextField(
                controller: _notesCtrl,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Комментарий к замене',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),

              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: const TextStyle(color: Color(0xFFDC2626), fontSize: 12),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton.icon(
          key: const ValueKey('replace_confirm_btn'),
          style: FilledButton.styleFrom(backgroundColor: const Color(0xFF0D9488)),
          onPressed: _canReplace ? _submit : null,
          icon: _submitting
              ? const SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.check_rounded, size: 18),
          label: const Text('Заменить и записать в журнал'),
        ),
      ],
    );
  }
}
