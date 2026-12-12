/// Вкладка «Оборудование» Цифрового двойника котельной (Фаза 4, Слайды 1, 5, 7 PDF v2).
///
/// Структурированный каталог агрегатов котельной (`Котлы 1..N`, `Сетевые насосы`,
/// `Подпитка / ХВО`, `Газовый узел ГРУ`, `Электрощит ГРЩ`, `Прочее`), соединённый с
/// живыми метриками телеметрии, фильтрами по статусу и переходом в карточку объекта / паспорт.
///
/// 100% Web-совместим, 0 `dart:io`, адаптивно для Desktop (`1440×900`) и Mobile (`375×812`).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../models/telemetry_models.dart';
import '../../../utils/app_theme.dart';
import '../../ios_ui.dart';

class TwinEquipmentTab extends StatefulWidget {
  final BoilerDigitalTwinModel twin;
  final BoilerTelemetryLatestModel latest;
  final ValueChanged<UnitTelemetryModel> onOpenUnit;
  final ValueChanged<UnitTelemetryModel>? onOpenFullPassport;

  const TwinEquipmentTab({
    super.key,
    required this.twin,
    required this.latest,
    required this.onOpenUnit,
    this.onOpenFullPassport,
  });

  @override
  State<TwinEquipmentTab> createState() => _TwinEquipmentTabState();
}

class _TwinEquipmentTabState extends State<TwinEquipmentTab> {
  String _statusFilter = 'all'; // all | running | alert | standby
  String _search = '';

  static const _groupOrder = <(String, String, IconData)>[
    ('boiler', 'Котлы', Icons.local_fire_department_rounded),
    ('network_pump', 'Сетевые насосы', Icons.water_drop_rounded),
    ('makeup_pump', 'Подпитка и ХВО', Icons.opacity_rounded),
    ('gas_unit', 'Газовый узел (ГРУ)', Icons.gas_meter_rounded),
    ('electrical', 'Электрощит (ГРЩ-0,4 кВ)', Icons.electric_bolt_rounded),
    ('other', 'Прочее оборудование', Icons.precision_manufacturing_rounded),
  ];

  String _groupKey(UnitTelemetryModel u) {
    switch (u.kind) {
      case 'boiler':
        return 'boiler';
      case 'network_pump':
      case 'pump':
        return 'network_pump';
      case 'makeup_pump':
      case 'makeup':
        return 'makeup_pump';
      case 'gas_unit':
      case 'gas':
        return 'gas_unit';
      case 'electrical_panel':
      case 'electrical':
      case 'electric':
        return 'electrical';
      default:
        return 'other';
    }
  }

  bool _matchesFilter(UnitTelemetryModel u, String? resolvedSev) {
    if (_statusFilter == 'running' && !u.isRunning) return false;
    if (_statusFilter == 'alert' && resolvedSev == null && !u.isFault && !u.isWarning) {
      return false;
    }
    if (_statusFilter == 'standby' && (u.isRunning || u.isFault)) return false;

    final q = _search.trim().toLowerCase();
    if (q.isNotEmpty) {
      final hay = '${u.label} ${u.badge} ${u.modelName ?? ''} ${u.inventoryNumber ?? ''} ${u.nodeKey}'.toLowerCase();
      if (!hay.contains(q)) return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    final accent = AppTheme.accent(context);

    final allUnits = widget.latest.units;
    final activeEvents = widget.twin.activeEvents;

    int runningCnt = 0;
    int alertCnt = 0;
    int standbyCnt = 0;
    final sevByKey = <String, String?>{};
    for (final u in allUnits) {
      final sev = TelemetryAlertResolver.resolveUnitSeverity(u, activeEvents);
      sevByKey[u.nodeKey] = sev;
      if (sev != null || u.isFault || u.isWarning) {
        alertCnt++;
      } else if (u.isRunning) {
        runningCnt++;
      } else {
        standbyCnt++;
      }
    }

    final filtered = allUnits.where((u) => _matchesFilter(u, sevByKey[u.nodeKey])).toList();
    final grouped = <String, List<UnitTelemetryModel>>{};
    for (final u in filtered) {
      grouped.putIfAbsent(_groupKey(u), () => []).add(u);
    }

    final installedGcal = (widget.twin.equipmentSummary['installed_thermal_power_gcal_h'] as num?)?.toDouble();
    final availableGcal = (widget.twin.equipmentSummary['available_thermal_power_gcal_h'] as num?)?.toDouble();
    final housesLoad = (widget.twin.equipmentSummary['houses_total_heat_load_gcal_h'] as num?)?.toDouble();

    return Column(
      key: const ValueKey('twin_tab_equipment_body'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Реестр оборудования котельной',
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                ),
                Text(
                  'Всего агрегатов: ${allUnits.length} · В работе: $runningCnt · Внимание/авария: $alertCnt · Резерв: $standbyCnt',
                  style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.62)),
                ),
              ],
            ),
            SizedBox(
              width: 240,
              child: TextField(
                key: const ValueKey('equip_search_field'),
                onChanged: (v) => setState(() => _search = v),
                decoration: InputDecoration(
                  hintText: 'Поиск котла, насоса, модели...',
                  isDense: true,
                  prefixIcon: const Icon(Icons.search_rounded, size: 17),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),

        // Сводка мощностей котельной (если доступна из паспорта)
        if (installedGcal != null || availableGcal != null || housesLoad != null) ...[
          IosGlassCard(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Wrap(
                spacing: 18,
                runSpacing: 6,
                children: [
                  _MiniPowerMetric(
                    label: 'Установленная мощность',
                    value: installedGcal != null
                        ? '${TelemetryFormat.numRu(installedGcal, decimals: 2)} Гкал/ч'
                        : '—',
                    color: accent,
                  ),
                  _MiniPowerMetric(
                    label: 'Располагаемая мощность',
                    value: availableGcal != null
                        ? '${TelemetryFormat.numRu(availableGcal, decimals: 2)} Гкал/ч'
                        : '—',
                    color: green,
                  ),
                  _MiniPowerMetric(
                    label: 'Нагрузка подключённых домов',
                    value: housesLoad != null
                        ? '${TelemetryFormat.numRu(housesLoad, decimals: 2)} Гкал/ч'
                        : '—',
                    color: (availableGcal != null && housesLoad != null && housesLoad > availableGcal)
                        ? red
                        : onSurface,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
        ],

        // Чипы фильтра статуса
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            ChoiceChip(
              key: const ValueKey('equip_filter_all'),
              label: Text('Все (${allUnits.length})', style: const TextStyle(fontSize: 12)),
              selected: _statusFilter == 'all',
              onSelected: (_) {
                HapticFeedback.selectionClick();
                setState(() => _statusFilter = 'all');
              },
            ),
            ChoiceChip(
              key: const ValueKey('equip_filter_running'),
              label: Text('В работе ($runningCnt)', style: const TextStyle(fontSize: 12)),
              selected: _statusFilter == 'running',
              onSelected: (_) {
                HapticFeedback.selectionClick();
                setState(() => _statusFilter = 'running');
              },
            ),
            ChoiceChip(
              key: const ValueKey('equip_filter_alert'),
              label: Text('Авария / Тревога ($alertCnt)', style: const TextStyle(fontSize: 12)),
              selected: _statusFilter == 'alert',
              onSelected: (_) {
                HapticFeedback.selectionClick();
                setState(() => _statusFilter = 'alert');
              },
            ),
            ChoiceChip(
              key: const ValueKey('equip_filter_standby'),
              label: Text('Резерв ($standbyCnt)', style: const TextStyle(fontSize: 12)),
              selected: _statusFilter == 'standby',
              onSelected: (_) {
                HapticFeedback.selectionClick();
                setState(() => _statusFilter = 'standby');
              },
            ),
          ],
        ),
        const SizedBox(height: 12),

        if (filtered.isEmpty)
          IosGlassCard(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'Нет агрегатов, подходящих под выбранный фильтр.',
                style: TextStyle(fontSize: 13, color: onSurface.withValues(alpha: 0.65)),
              ),
            ),
          )
        else
          for (final (gKey, gTitle, gIcon) in _groupOrder)
            if ((grouped[gKey] ?? const []).isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.only(bottom: 8, top: 4),
                child: Row(
                  children: [
                    Icon(gIcon, size: 17, color: accent),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '$gTitle (${grouped[gKey]!.length})',
                        style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ],
                ),
              ),
              LayoutBuilder(
                builder: (ctx, box) {
                  final twoCols = box.maxWidth >= 680;
                  final units = grouped[gKey]!;
                  if (!twoCols) {
                    return Column(
                      children: [
                        for (int i = 0; i < units.length; i++) ...[
                          if (i > 0) const SizedBox(height: 8),
                          _EquipmentUnitCard(
                            unit: units[i],
                            severity: sevByKey[units[i].nodeKey],
                            green: green,
                            orange: orange,
                            red: red,
                            accent: accent,
                            onOpenUnit: () => widget.onOpenUnit(units[i]),
                            onOpenFullPassport: (widget.onOpenFullPassport != null &&
                                    units[i].equipmentUnitId != null)
                                ? () => widget.onOpenFullPassport!(units[i])
                                : null,
                          ),
                        ],
                      ],
                    );
                  }
                  final rows = <Widget>[];
                  for (int i = 0; i < units.length; i += 2) {
                    rows.add(
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: _EquipmentUnitCard(
                              unit: units[i],
                              severity: sevByKey[units[i].nodeKey],
                              green: green,
                              orange: orange,
                              red: red,
                              accent: accent,
                              onOpenUnit: () => widget.onOpenUnit(units[i]),
                              onOpenFullPassport: (widget.onOpenFullPassport != null &&
                                      units[i].equipmentUnitId != null)
                                  ? () => widget.onOpenFullPassport!(units[i])
                                  : null,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: (i + 1 < units.length)
                                ? _EquipmentUnitCard(
                                    unit: units[i + 1],
                                    severity: sevByKey[units[i + 1].nodeKey],
                                    green: green,
                                    orange: orange,
                                    red: red,
                                    accent: accent,
                                    onOpenUnit: () => widget.onOpenUnit(units[i + 1]),
                                    onOpenFullPassport: (widget.onOpenFullPassport != null &&
                                            units[i + 1].equipmentUnitId != null)
                                        ? () => widget.onOpenFullPassport!(units[i + 1])
                                        : null,
                                  )
                                : const SizedBox.shrink(),
                          ),
                        ],
                      ),
                    );
                    if (i + 2 < units.length) rows.add(const SizedBox(height: 8));
                  }
                  return Column(children: rows);
                },
              ),
              const SizedBox(height: 12),
            ],
      ],
    );
  }
}

class _MiniPowerMetric extends StatelessWidget {
  final String label;
  final String value;
  final Color color;

  const _MiniPowerMetric({required this.label, required this.value, required this.color});

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: TextStyle(fontSize: 10.5, color: onSurface.withValues(alpha: 0.58))),
        Text(
          value,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w800,
            color: color,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

class _EquipmentUnitCard extends StatelessWidget {
  final UnitTelemetryModel unit;
  final String? severity;
  final Color green;
  final Color orange;
  final Color red;
  final Color accent;
  final VoidCallback onOpenUnit;
  final VoidCallback? onOpenFullPassport;

  const _EquipmentUnitCard({
    required this.unit,
    required this.severity,
    required this.green,
    required this.orange,
    required this.red,
    required this.accent,
    required this.onOpenUnit,
    this.onOpenFullPassport,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final stColor = (severity == 'critical' || unit.isFault)
        ? red
        : (severity == 'warning' || unit.isWarning
            ? orange
            : (unit.isRunning ? green : onSurface.withValues(alpha: 0.45)));
    final stLabel = (severity == 'critical' || unit.isFault)
        ? 'Авария'
        : (severity == 'warning' || unit.isWarning
            ? 'Предупреждение'
            : (unit.isRunning ? 'В работе' : 'Резерв / Стоп'));

    return IosGlassCard(
      key: ValueKey('equip_unit_card_${unit.nodeKey}'),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onOpenUnit,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: stColor.withValues(alpha: 0.16),
                      shape: BoxShape.circle,
                      border: Border.all(color: stColor, width: 1.5),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      unit.badge,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w900,
                        color: stColor,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          unit.label,
                          style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
                        ),
                        if (unit.modelName != null && unit.modelName!.isNotEmpty)
                          Text(
                            unit.modelName!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: onSurface.withValues(alpha: 0.6)),
                          ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: stColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      stLabel,
                      style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: stColor),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 12,
                runSpacing: 4,
                children: [
                  if (unit.loadPct != null)
                    _UnitKv(label: 'Нагрузка', val: '${TelemetryFormat.numRu(unit.loadPct, decimals: 0)}%'),
                  if (unit.powerGcalH != null)
                    _UnitKv(label: 'Мощность', val: '${TelemetryFormat.numRu(unit.powerGcalH)} Гкал/ч'),
                  if (unit.efficiencyPct != null)
                    _UnitKv(label: 'КПД', val: '${TelemetryFormat.numRu(unit.efficiencyPct)}%'),
                  if (unit.outletTempC != null)
                    _UnitKv(label: 'Выход', val: '${TelemetryFormat.numRu(unit.outletTempC)}°C'),
                  if (unit.flowM3H != null)
                    _UnitKv(label: 'Расход', val: '${TelemetryFormat.numRu(unit.flowM3H)} м³/ч'),
                  if (unit.operatingHours != null)
                    _UnitKv(label: 'Наработка', val: '${unit.operatingHours} ч'),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  FilledButton.tonal(
                    onPressed: onOpenUnit,
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    ),
                    child: const Text('Карточка', style: TextStyle(fontSize: 11.5)),
                  ),
                  if (onOpenFullPassport != null)
                    OutlinedButton(
                      onPressed: onOpenFullPassport,
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      ),
                      child: const Text('Паспорт и запчасти', style: TextStyle(fontSize: 11.5)),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _UnitKv extends StatelessWidget {
  final String label;
  final String val;
  const _UnitKv({required this.label, required this.val});

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '$label: ',
            style: TextStyle(fontSize: 11, color: onSurface.withValues(alpha: 0.58)),
          ),
          TextSpan(
            text: val,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: onSurface,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
