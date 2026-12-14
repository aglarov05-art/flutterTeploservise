/// Вкладка «Оборудование» Цифрового двойника котельной (Фаза 4, Слайды 1, 5, 7 PDF v2).
///
/// Стиль iOS 27.2.1 Liquid Glass, адаптивно для Mobile (`375×812`), Web, macOS и Windows (`1440×900+`).
/// Структурированный каталог агрегатов котельной (`Котлы 1..N`, `Сетевые насосы`,
/// `Подпитка и ХВО`, `Газовый узел (ГРУ)`, `Электрощит (ГРЩ-0,4 кВ)`, `Теплообменники`,
/// `Прочее`), соединённый с живыми метриками телеметрии, фильтрами по статусу, поиском
/// и переходом в карточку объекта / полный паспорт оборудования.
///
/// 100% Web-совместим, 0 `dart:io`.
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
  final TextEditingController _searchCtrl = TextEditingController();
  String _search = '';

  static const _groupOrder = <(String, String, IconData)>[
    ('boiler', 'Котлы', Icons.local_fire_department_rounded),
    ('network_pump', 'Сетевые насосы', Icons.water_drop_rounded),
    ('makeup_pump', 'Подпитка и ХВО', Icons.opacity_rounded),
    ('gas_unit', 'Газовый узел (ГРУ)', Icons.gas_meter_rounded),
    ('electrical', 'Электрощит (ГРЩ-0,4 кВ)', Icons.electric_bolt_rounded),
    ('heat_exchanger', 'Теплообменники', Icons.compare_arrows_rounded),
    ('other', 'Прочее оборудование', Icons.precision_manufacturing_rounded),
  ];

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  String _groupKey(UnitTelemetryModel u) {
    switch (u.kind) {
      case 'boiler':
        return 'boiler';
      case 'network_pump':
      case 'pump':
        return 'network_pump';
      case 'makeup_pump':
      case 'water_treatment':
      case 'makeup':
        return 'makeup_pump';
      case 'gas_unit':
      case 'gas':
        return 'gas_unit';
      case 'electrical_panel':
      case 'electrical':
      case 'electric':
        return 'electrical';
      case 'heat_exchanger':
      case 'exchanger':
        return 'heat_exchanger';
      default:
        return 'other';
    }
  }

  bool _matchesFilter(UnitTelemetryModel u, String? resolvedSev) {
    if (_statusFilter == 'running' && !u.isRunning) return false;
    if (_statusFilter == 'alert' && resolvedSev == null && !u.isFault && !u.isWarning) {
      return false;
    }
    if (_statusFilter == 'standby' && (u.state != 'standby' || resolvedSev != null)) return false;

    final q = _search.trim().toLowerCase();
    if (q.isNotEmpty) {
      final hay =
          '${u.label} ${u.badge} ${u.modelName ?? ''} ${u.inventoryNumber ?? ''} ${u.nodeKey}'
              .toLowerCase();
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
      } else if (u.state == 'standby') {
        standbyCnt++;
      }
    }

    final filtered = allUnits.where((u) => _matchesFilter(u, sevByKey[u.nodeKey])).toList();
    final grouped = <String, List<UnitTelemetryModel>>{};
    for (final u in filtered) {
      grouped.putIfAbsent(_groupKey(u), () => []).add(u);
    }

    final installedGcal =
        (widget.twin.equipmentSummary['installed_thermal_power_gcal_h'] as num?)?.toDouble();
    final availableGcal =
        (widget.twin.equipmentSummary['available_thermal_power_gcal_h'] as num?)?.toDouble();
    final housesLoad =
        (widget.twin.equipmentSummary['houses_total_heat_load_gcal_h'] as num?)?.toDouble();
    final hasPowerSummary = installedGcal != null || availableGcal != null || housesLoad != null;
    final double? powerMargin =
        (availableGcal != null && housesLoad != null) ? (availableGcal - housesLoad) : null;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 680;

        return Column(
          key: const ValueKey('twin_tab_equipment_body'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Шапка + поиск + iOS-переключатель фильтра статуса
            IosGlassCard(
              padding: EdgeInsets.all(isCompact ? 12 : 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (isCompact) ...[
                    _buildTitleBlock(theme, onSurface, accent, allUnits.length, runningCnt,
                        alertCnt, standbyCnt),
                    const SizedBox(height: 10),
                    IosSearchBar(
                      key: const ValueKey('equip_search_field'),
                      controller: _searchCtrl,
                      hintText: 'Поиск котла, насоса, модели...',
                      height: 40,
                      onChanged: (v) => setState(() => _search = v),
                      onClear: () => setState(() => _search = ''),
                    ),
                  ] else
                    Row(
                      children: [
                        Expanded(
                          child: _buildTitleBlock(theme, onSurface, accent, allUnits.length,
                              runningCnt, alertCnt, standbyCnt),
                        ),
                        const SizedBox(width: 14),
                        SizedBox(
                          width: 280,
                          child: IosSearchBar(
                            key: const ValueKey('equip_search_field'),
                            controller: _searchCtrl,
                            hintText: 'Поиск котла, насоса, модели...',
                            height: 40,
                            onChanged: (v) => setState(() => _search = v),
                            onClear: () => setState(() => _search = ''),
                          ),
                        ),
                      ],
                    ),
                  const SizedBox(height: 12),
                  _EquipFilterBar(
                    selected: _statusFilter,
                    allCount: allUnits.length,
                    runningCount: runningCnt,
                    alertCount: alertCnt,
                    standbyCount: standbyCnt,
                    accent: accent,
                    green: green,
                    red: red,
                    onChanged: (val) {
                      HapticFeedback.selectionClick();
                      setState(() => _statusFilter = val);
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // Сводка мощностей котельной (из паспорта)
            if (hasPowerSummary) ...[
              IosGlassCard(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: 10,
                      runSpacing: 6,
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IosSquircleIcon(
                              icon: Icons.bolt_rounded,
                              color: accent,
                              size: 28,
                              iconSize: 15,
                            ),
                            const SizedBox(width: 9),
                            Flexible(
                              child: Text(
                                'Баланс тепловой мощности котельной',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w800,
                                  color: onSurface,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (powerMargin != null)
                          IosStatusPill(
                            label: powerMargin >= 0
                                ? 'Запас +${TelemetryFormat.numRu(powerMargin, decimals: 2)} Гкал/ч'
                                : 'Дефицит ${TelemetryFormat.numRu(powerMargin, decimals: 2)} Гкал/ч',
                            color: powerMargin >= 0 ? green : red,
                            showDot: true,
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    LayoutBuilder(
                      builder: (ctx, pBox) {
                        final cols = pBox.maxWidth >= 560 ? 3 : 1;
                        final items = [
                          _PowerBalanceTile(
                            label: 'Установленная мощность',
                            value: installedGcal != null
                                ? '${TelemetryFormat.numRu(installedGcal, decimals: 2)} Гкал/ч'
                                : '—',
                            color: accent,
                            icon: Icons.factory_rounded,
                          ),
                          _PowerBalanceTile(
                            label: 'Располагаемая мощность',
                            value: availableGcal != null
                                ? '${TelemetryFormat.numRu(availableGcal, decimals: 2)} Гкал/ч'
                                : '—',
                            color: green,
                            icon: Icons.check_circle_outline_rounded,
                          ),
                          _PowerBalanceTile(
                            label: 'Нагрузка подключённых домов',
                            value: housesLoad != null
                                ? '${TelemetryFormat.numRu(housesLoad, decimals: 2)} Гкал/ч'
                                : '—',
                            color: (powerMargin != null && powerMargin < 0) ? red : orange,
                            icon: Icons.apartment_rounded,
                          ),
                        ];
                        if (cols == 1) {
                          return Column(
                            children: [
                              for (int i = 0; i < items.length; i++) ...[
                                if (i > 0) const SizedBox(height: 8),
                                items[i],
                              ],
                            ],
                          );
                        }
                        return IntrinsicHeight(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (int i = 0; i < items.length; i++) ...[
                                if (i > 0) const SizedBox(width: 8),
                                Expanded(child: items[i]),
                              ],
                            ],
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ],

            if (filtered.isEmpty)
              IosGlassCard(
                child: IosEmptyState(
                  icon: Icons.precision_manufacturing_rounded,
                  iconColor: accent,
                  title: 'Агрегаты не найдены',
                  subtitle: _search.trim().isNotEmpty || _statusFilter != 'all'
                      ? 'Попробуйте сбросить поисковый запрос или переключить фильтр статуса.'
                      : 'Для этой котельной ещё не заведены агрегаты оборудования.',
                  action: (_search.trim().isNotEmpty || _statusFilter != 'all')
                      ? FilledButton.tonalIcon(
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() {
                              _search = '';
                              _statusFilter = 'all';
                            });
                          },
                          icon: const Icon(Icons.filter_alt_off_rounded, size: 17),
                          label: const Text('Сбросить фильтры'),
                        )
                      : null,
                ),
              )
            else
              for (final (gKey, gTitle, gIcon) in _groupOrder)
                if ((grouped[gKey] ?? const []).isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8, top: 4),
                    child: Row(
                      children: [
                        IosSquircleIcon(
                          icon: gIcon,
                          color: accent,
                          size: 28,
                          iconSize: 15,
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Text(
                            gTitle,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.15,
                            ),
                          ),
                        ),
                        IosStatusPill(
                          label: '${grouped[gKey]!.length}',
                          color: accent,
                        ),
                      ],
                    ),
                  ),
                  LayoutBuilder(
                    builder: (ctx, box) {
                      final cols = box.maxWidth >= 1120 ? 3 : (box.maxWidth >= 660 ? 2 : 1);
                      final units = grouped[gKey]!;
                      if (cols == 1) {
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
                      for (int i = 0; i < units.length; i += cols) {
                        rows.add(
                          IntrinsicHeight(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (int c = 0; c < cols; c++) ...[
                                  if (c > 0) const SizedBox(width: 10),
                                  Expanded(
                                    child: (i + c < units.length)
                                        ? _EquipmentUnitCard(
                                            unit: units[i + c],
                                            severity: sevByKey[units[i + c].nodeKey],
                                            green: green,
                                            orange: orange,
                                            red: red,
                                            accent: accent,
                                            onOpenUnit: () => widget.onOpenUnit(units[i + c]),
                                            onOpenFullPassport:
                                                (widget.onOpenFullPassport != null &&
                                                        units[i + c].equipmentUnitId != null)
                                                    ? () =>
                                                        widget.onOpenFullPassport!(units[i + c])
                                                    : null,
                                          )
                                        : const SizedBox.shrink(),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        );
                        if (i + cols < units.length) rows.add(const SizedBox(height: 10));
                      }
                      return Column(children: rows);
                    },
                  ),
                  const SizedBox(height: 14),
                ],
          ],
        );
      },
    );
  }

  Widget _buildTitleBlock(
    ThemeData theme,
    Color onSurface,
    Color accent,
    int total,
    int running,
    int alert,
    int standby,
  ) {
    return Row(
      children: [
        IosSquircleIcon(
          icon: Icons.precision_manufacturing_rounded,
          color: accent,
          size: 38,
        ),
        const SizedBox(width: 11),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Реестр оборудования котельной',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.25,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                'Всего: $total · В работе: $running · Тревога: $alert · Резерв: $standby',
                style: TextStyle(fontSize: 12, color: onSurface.withValues(alpha: 0.60)),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _EquipFilterBar extends StatelessWidget {
  final String selected;
  final int allCount;
  final int runningCount;
  final int alertCount;
  final int standbyCount;
  final Color accent;
  final Color green;
  final Color red;
  final ValueChanged<String> onChanged;

  const _EquipFilterBar({
    required this.selected,
    required this.allCount,
    required this.runningCount,
    required this.alertCount,
    required this.standbyCount,
    required this.accent,
    required this.green,
    required this.red,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final items = <(String, String, Color)>[
      ('all', 'Все ($allCount)', accent),
      ('running', 'В работе ($runningCount)', green),
      ('alert', 'Авария / Тревога ($alertCount)', red),
      ('standby', 'Резерв ($standbyCount)', onSurface.withValues(alpha: 0.6)),
    ];

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final (code, label, col) in items)
          Builder(
            builder: (_) {
              final active = selected == code;
              final bg = active
                  ? col.withAlpha(isDark ? 44 : 26)
                  : (isDark ? Colors.white.withAlpha(12) : Colors.black.withAlpha(8));
              final border = active
                  ? col.withAlpha(isDark ? 110 : 85)
                  : AppTheme.glassBorder(context);
              final txtColor = active ? col : onSurface.withValues(alpha: 0.72);

              return Material(
                color: bg,
                borderRadius: BorderRadius.circular(18),
                child: InkWell(
                  key: ValueKey('equip_filter_$code'),
                  borderRadius: BorderRadius.circular(18),
                  onTap: () => onChanged(code),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: border, width: active ? 1.0 : 0.7),
                    ),
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                        color: txtColor,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
      ],
    );
  }
}

class _PowerBalanceTile extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  final IconData icon;

  const _PowerBalanceTile({
    required this.label,
    required this.value,
    required this.color,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.045)
            : Colors.black.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: AppTheme.glassBorder(context).withValues(alpha: 0.7),
          width: 0.7,
        ),
      ),
      child: Row(
        children: [
          Icon(icon, size: 17, color: color),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: onSurface.withValues(alpha: 0.60)),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w800,
                    color: color,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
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
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final stColor = (severity == 'critical' || severity == 'alarm' || unit.isFault)
        ? red
        : (severity == 'warning' || unit.isWarning
            ? orange
            : (unit.isRunning ? green : onSurface.withValues(alpha: 0.45)));
    final stLabel = (severity == 'critical' || severity == 'alarm' || unit.isFault)
        ? 'Авария'
        : (severity == 'warning' || unit.isWarning
            ? 'Внимание'
            : (unit.isRunning ? 'В работе' : 'Резерв / Стоп'));

    final metrics = <(String, String)>[
      if (unit.loadPct != null)
        ('Нагрузка', '${TelemetryFormat.numRu(unit.loadPct, decimals: 0)}%'),
      if (unit.powerGcalH != null)
        ('Мощность', '${TelemetryFormat.numRu(unit.powerGcalH)} Гкал/ч'),
      if (unit.efficiencyPct != null)
        ('КПД', '${TelemetryFormat.numRu(unit.efficiencyPct)}%'),
      if (unit.outletTempC != null)
        ('Выход', '${TelemetryFormat.numRu(unit.outletTempC)}°C'),
      if (unit.flowM3H != null)
        ('Расход', '${TelemetryFormat.numRu(unit.flowM3H)} м³/ч'),
      if (unit.operatingHours != null)
        ('Наработка', TelemetryFormat.hoursRu(unit.operatingHours)),
    ];

    return IosGlassCard(
      key: ValueKey('equip_unit_card_${unit.nodeKey}'),
      onTap: onOpenUnit,
      padding: const EdgeInsets.all(13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: stColor.withValues(alpha: isDark ? 0.22 : 0.14),
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(color: stColor.withValues(alpha: 0.65), width: 1.2),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      unit.badge,
                      style: TextStyle(
                        fontSize: 12.5,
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
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.15,
                          ),
                        ),
                        if (unit.modelName != null && unit.modelName!.isNotEmpty)
                          Text(
                            unit.modelName!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: onSurface.withValues(alpha: 0.58),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  IosStatusPill(label: stLabel, color: stColor, showDot: true),
                ],
              ),
              if (unit.loadPct != null) ...[
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    minHeight: 5,
                    value: (unit.loadPct! / 100.0).clamp(0.0, 1.0),
                    backgroundColor: isDark
                        ? Colors.white.withValues(alpha: 0.08)
                        : Colors.black.withValues(alpha: 0.07),
                    valueColor: AlwaysStoppedAnimation(stColor),
                  ),
                ),
              ],
              if (metrics.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final (lbl, val) in metrics)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: isDark
                              ? Colors.white.withValues(alpha: 0.05)
                              : Colors.black.withValues(alpha: 0.035),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: '$lbl: ',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: onSurface.withValues(alpha: 0.58),
                                ),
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
                        ),
                      ),
                  ],
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _UnitActionChip(
                icon: Icons.tune_rounded,
                label: 'Карточка',
                color: accent,
                filled: true,
                onTap: onOpenUnit,
              ),
              if (onOpenFullPassport != null)
                _UnitActionChip(
                  icon: Icons.description_outlined,
                  label: 'Паспорт и запчасти',
                  color: onSurface,
                  filled: false,
                  onTap: onOpenFullPassport!,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _UnitActionChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final bool filled;
  final VoidCallback onTap;

  const _UnitActionChip({
    required this.icon,
    required this.label,
    required this.color,
    required this.filled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = filled
        ? color.withAlpha(isDark ? 38 : 24)
        : (isDark ? Colors.white.withAlpha(12) : Colors.black.withAlpha(8));
    final border = filled ? color.withAlpha(isDark ? 76 : 54) : AppTheme.glassBorder(context);
    final fg = filled ? color : color.withValues(alpha: 0.82);

    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: border, width: 0.7),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: fg),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
