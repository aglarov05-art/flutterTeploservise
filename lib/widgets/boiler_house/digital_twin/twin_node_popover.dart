/// Плавающие стеклянные поповеры (`IosMapLiquidGlass`) для узлов (`1..N`, `Н`, `П`, `Г`, `Э`)
/// и трубопроводов (`Подача`, `Обратка`, `Газ`, `Подпитка`) на схеме Цифрового двойника котельной.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../models/telemetry_models.dart';
import '../../../utils/app_theme.dart';
import '../../ios_ui.dart';

enum TwinPipeKind {
  supply,
  returnPipe,
  gas,
  makeup;

  String get title {
    switch (this) {
      case TwinPipeKind.supply:
        return 'Подающий трубопровод';
      case TwinPipeKind.returnPipe:
        return 'Обратный трубопровод';
      case TwinPipeKind.gas:
        return 'Газопровод (ГРУ → горелки)';
      case TwinPipeKind.makeup:
        return 'Линия подпитки и ХВО';
    }
  }

  String get trendNodeKey {
    switch (this) {
      case TwinPipeKind.supply:
        return 'pipe_supply';
      case TwinPipeKind.returnPipe:
        return 'pipe_return';
      case TwinPipeKind.gas:
        return 'pipe_gas';
      case TwinPipeKind.makeup:
        return 'pipe_makeup';
    }
  }

  Color accentColor(BuildContext context) {
    switch (this) {
      case TwinPipeKind.supply:
        return AppTheme.red(context);
      case TwinPipeKind.returnPipe:
        return AppTheme.accent(context);
      case TwinPipeKind.gas:
        return AppTheme.orange(context);
      case TwinPipeKind.makeup:
        return const Color(0xFF0D9488);
    }
  }
}

/// Поповер узла схемы (Котёл 1..N, Сетевой насос Н, Подпитка П, Газ Г, Электрощит Э).
class TwinNodePopoverCard extends StatelessWidget {
  final UnitTelemetryModel unit;
  final VoidCallback onClose;
  final VoidCallback? onShowTrend;
  final VoidCallback? onOpenPassport;

  const TwinNodePopoverCard({
    super.key,
    required this.unit,
    required this.onClose,
    this.onShowTrend,
    this.onOpenPassport,
  });

  String _formatDate(DateTime? dt) {
    if (dt == null) return '—';
    final l = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(l.day)}.${two(l.month)}.${l.year}';
  }

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final isDark = brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final stateColor = TelemetryFormat.statusColor(
      unit.isFault ? 'critical' : (unit.isWarning ? 'warning' : unit.state),
      brightness,
    );

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 360),
      child: IosMapLiquidGlass(
        key: ValueKey('twin_node_popover_${unit.nodeKey}'),
        borderRadius: BorderRadius.circular(20),
        tint: unit.isFault ? AppTheme.red(context) : null,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Заголовок + крестик закрытия
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 30,
                    height: 30,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: stateColor,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: stateColor.withValues(alpha: 0.35),
                          blurRadius: 8,
                        ),
                      ],
                    ),
                    child: Text(
                      unit.badge,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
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
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w700,
                            color: onSurface,
                            letterSpacing: -0.2,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          '${unit.kindSubtitle} · ${unit.stateLabel}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: onSurface.withValues(alpha: 0.65),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  _GlassCloseButton(onTap: onClose),
                ],
              ),

              // Статус-бейдж причины аварии/предупреждения
              if (unit.isFault || unit.isWarning) ...[
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: IosStatusPill(
                    showDot: true,
                    color: stateColor,
                    label: unit.faultText != null && unit.faultText!.isNotEmpty
                        ? '${unit.isFault ? 'Аварийная остановка' : 'Внимание'} — ${unit.faultText}'
                        : unit.stateLabel,
                  ),
                ),
              ],

              const SizedBox(height: 10),
              // 3 главных живых показателя в зависимости от типа узла
              _buildMetricCells(context, stateColor, isDark, onSurface),

              // Паспортно-эксплуатационная сетка 2×2 (как на референсе)
              if (_hasPassportRows()) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: onSurface.withValues(alpha: isDark ? 0.06 : 0.045),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: _InfoPair(
                              label: 'Инвентарный №',
                              value: unit.inventoryNumber ?? '—',
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _InfoPair(
                              label: 'Наработка',
                              value: TelemetryFormat.hoursRu(unit.operatingHours),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: _InfoPair(
                              label: 'Последнее ТО',
                              value: _formatDate(unit.lastMaintenanceAt),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _InfoPair(
                              label: 'Следующее ТО',
                              value: unit.nextMaintenanceHoursLeft != null
                                  ? 'через ${unit.nextMaintenanceHoursLeft} ч'
                                  : _formatDate(unit.nextInspectionAt),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: 10),
              // Две iOS-кнопки: «Показать тренд» и «Карточка объекта»
              Row(
                children: [
                  if (onShowTrend != null)
                    Expanded(
                      child: _GlassActionButton(
                        key: ValueKey('twin_popover_trend_${unit.nodeKey}'),
                        icon: Icons.show_chart_rounded,
                        label: 'Показать тренд',
                        primary: onOpenPassport == null,
                        color: AppTheme.accent(context),
                        onTap: onShowTrend!,
                      ),
                    ),
                  if (onShowTrend != null && onOpenPassport != null)
                    const SizedBox(width: 8),
                  if (onOpenPassport != null)
                    Expanded(
                      child: _GlassActionButton(
                        key: ValueKey('twin_popover_passport_${unit.nodeKey}'),
                        icon: Icons.badge_outlined,
                        label: 'Карточка объекта',
                        primary: true,
                        color: const Color(0xFF0D9488),
                        onTap: onOpenPassport!,
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool _hasPassportRows() =>
      unit.inventoryNumber != null ||
      unit.operatingHours != null ||
      unit.lastMaintenanceAt != null ||
      unit.nextMaintenanceHoursLeft != null ||
      unit.nextInspectionAt != null;

  Widget _buildMetricCells(
    BuildContext context,
    Color stateColor,
    bool isDark,
    Color onSurface,
  ) {
    List<({String label, String value, Color? accent})> cells;
    switch (unit.kind) {
      case 'boiler':
        cells = [
          (
            label: 'Нагрузка',
            value: unit.loadPct != null ? '${TelemetryFormat.numRu(unit.loadPct, decimals: 0)}%' : '—',
            accent: unit.isFault ? AppTheme.red(context) : null,
          ),
          (
            label: 'Мощность',
            value: unit.powerGcalH != null
                ? '${TelemetryFormat.numRu(unit.powerGcalH, decimals: 1)} Гкал/ч'
                : '—',
            accent: unit.isFault ? AppTheme.red(context) : null,
          ),
          (
            label: 'КПД',
            value: unit.efficiencyPct != null
                ? '${TelemetryFormat.numRu(unit.efficiencyPct, decimals: 1)}%'
                : '—',
            accent: (unit.efficiencyPct != null && unit.efficiencyPct! < 85)
                ? AppTheme.red(context)
                : AppTheme.green(context),
          ),
        ];
        break;
      case 'network_pump':
      case 'makeup_pump':
        cells = [
          (
            label: 'Частота ПЧ',
            value: unit.vfdHz != null ? '${TelemetryFormat.numRu(unit.vfdHz)} Гц' : '—',
            accent: stateColor,
          ),
          (
            label: 'Подача',
            value: unit.flowM3H != null ? '${TelemetryFormat.numRu(unit.flowM3H)} м³/ч' : '—',
            accent: null,
          ),
          (
            label: 'Мощность',
            value: unit.powerKw != null ? '${TelemetryFormat.numRu(unit.powerKw)} кВт' : '—',
            accent: null,
          ),
        ];
        break;
      case 'gas_unit':
        cells = [
          (
            label: 'Давление',
            value: unit.gasPressureKgf != null
                ? '${TelemetryFormat.numRu(unit.gasPressureKgf, decimals: 2)} кгс/см²'
                : '—',
            accent: AppTheme.orange(context),
          ),
          (
            label: 'Расход',
            value: unit.gasFlowM3H != null
                ? '${TelemetryFormat.numRu(unit.gasFlowM3H)} м³/ч'
                : '—',
            accent: null,
          ),
          (
            label: 'Клапан ГРУ',
            value: unit.valveOpen == false ? 'Перекрыт' : 'Открыт',
            accent: unit.valveOpen == false ? AppTheme.red(context) : AppTheme.green(context),
          ),
        ];
        break;
      case 'electrical_panel':
        cells = [
          (
            label: 'Ввод',
            value: switch (unit.inputSource) {
              'reserve_avr' => 'Резерв АВР',
              'diesel' => 'ДГУ',
              'off' => 'Отключён',
              _ => 'Основной',
            },
            accent: unit.inputSource == 'reserve_avr'
                ? AppTheme.orange(context)
                : (unit.inputSource == 'off' ? AppTheme.red(context) : AppTheme.green(context)),
          ),
          (
            label: 'Напряжение',
            value: unit.voltageV != null ? '${TelemetryFormat.numRu(unit.voltageV, decimals: 0)} В' : '—',
            accent: null,
          ),
          (
            label: 'Нагрузка',
            value: unit.powerKw != null ? '${TelemetryFormat.numRu(unit.powerKw)} кВт' : '—',
            accent: null,
          ),
        ];
        break;
      default:
        cells = [
          (label: 'Состояние', value: unit.stateLabel, accent: stateColor),
        ];
    }

    return Row(
      children: [
        for (int i = 0; i < cells.length; i++) ...[
          if (i > 0) const SizedBox(width: 6),
          Expanded(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
              decoration: BoxDecoration(
                color: (cells[i].accent ?? onSurface)
                    .withValues(alpha: isDark ? 0.14 : 0.08),
                borderRadius: BorderRadius.circular(11),
                border: Border.all(
                  color: (cells[i].accent ?? onSurface)
                      .withValues(alpha: isDark ? 0.28 : 0.16),
                  width: 0.7,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    cells[i].label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.2,
                      color: onSurface.withValues(alpha: 0.62),
                    ),
                  ),
                  const SizedBox(height: 2),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      cells[i].value,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: cells[i].accent ?? onSurface,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// Поповер трубопровода (при клике прямо по трубе Подачи, Обратки, Газа или Подпитки).
class TwinPipePopoverCard extends StatelessWidget {
  final TwinPipeKind pipe;
  final BoilerTelemetryLatestModel latest;
  final VoidCallback onClose;
  final VoidCallback? onShowTrend;

  const TwinPipePopoverCard({
    super.key,
    required this.pipe,
    required this.latest,
    required this.onClose,
    this.onShowTrend,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final accent = pipe.accentColor(context);

    final List<({String label, String value, String? sub})> cells;
    switch (pipe) {
      case TwinPipeKind.supply:
        final dev = (latest.supplyTempC != null && latest.supplyTempTargetC != null)
            ? latest.supplyTempC! - latest.supplyTempTargetC!
            : null;
        cells = [
          (
            label: 'Температура',
            value: latest.supplyTempC != null
                ? '${TelemetryFormat.numRu(latest.supplyTempC)}°C'
                : '—',
            sub: latest.supplyTempTargetC != null
                ? 'норма ${TelemetryFormat.numRu(latest.supplyTempTargetC)}°C'
                : (dev != null ? '${dev >= 0 ? '+' : ''}${TelemetryFormat.numRu(dev)}°C' : null),
          ),
          (
            label: 'Давление',
            value: latest.supplyPressureKgf != null
                ? '${TelemetryFormat.numRu(latest.supplyPressureKgf, decimals: 2)} кгс/см²'
                : '—',
            sub: null,
          ),
          (
            label: 'Расход',
            value: latest.supplyFlowTH != null
                ? '${TelemetryFormat.numRu(latest.supplyFlowTH)} т/ч'
                : '—',
            sub: null,
          ),
        ];
        break;
      case TwinPipeKind.returnPipe:
        cells = [
          (
            label: 'Температура',
            value: latest.returnTempC != null
                ? '${TelemetryFormat.numRu(latest.returnTempC)}°C'
                : '—',
            sub: latest.deltaTC != null ? 'ΔT ${TelemetryFormat.numRu(latest.deltaTC)}°C' : null,
          ),
          (
            label: 'Давление',
            value: latest.returnPressureKgf != null
                ? '${TelemetryFormat.numRu(latest.returnPressureKgf, decimals: 2)} кгс/см²'
                : '—',
            sub: latest.deltaPKgf != null
                ? 'ΔP ${TelemetryFormat.numRu(latest.deltaPKgf, decimals: 2)}'
                : null,
          ),
          (
            label: 'Расход',
            value: latest.returnFlowTH != null
                ? '${TelemetryFormat.numRu(latest.returnFlowTH)} т/ч'
                : '—',
            sub: latest.makeupFlowTH != null
                ? 'подп. ${TelemetryFormat.numRu(latest.makeupFlowTH)} т/ч'
                : null,
          ),
        ];
        break;
      case TwinPipeKind.gas:
        cells = [
          (
            label: 'Давление газа',
            value: latest.gasPressureKgf != null
                ? '${TelemetryFormat.numRu(latest.gasPressureKgf, decimals: 2)} кгс/см²'
                : '—',
            sub: null,
          ),
          (
            label: 'Расход газа',
            value: latest.gasFlowM3H != null
                ? '${TelemetryFormat.numRu(latest.gasFlowM3H)} м³/ч'
                : '—',
            sub: null,
          ),
          (
            label: 'Клапан ГРУ',
            value: latest.gasValveOpen == false ? 'Перекрыт' : 'Открыт',
            sub: (latest.gasCh4Alarm || latest.gasCoAlarm) ? 'ТРЕВОГА газа!' : 'CH₄/CO норма',
          ),
        ];
        break;
      case TwinPipeKind.makeup:
        cells = [
          (
            label: 'Подпитка ΔG',
            value: latest.makeupFlowTH != null
                ? '${TelemetryFormat.numRu(latest.makeupFlowTH)} т/ч'
                : '—',
            sub: 'G под − G обр',
          ),
          (
            label: 'Подача / Обратка',
            value:
                '${TelemetryFormat.numRu(latest.supplyFlowTH, decimals: 0)} / ${TelemetryFormat.numRu(latest.returnFlowTH, decimals: 0)}',
            sub: 'т/ч',
          ),
        ];
        break;
    }

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 370),
      child: IosMapLiquidGlass(
        key: ValueKey('twin_pipe_popover_${pipe.name}'),
        borderRadius: BorderRadius.circular(18),
        tint: accent,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 11, 11, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      pipe.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: onSurface,
                        letterSpacing: -0.2,
                      ),
                    ),
                  ),
                  _GlassCloseButton(onTap: onClose),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  for (int i = 0; i < cells.length; i++) ...[
                    if (i > 0) const SizedBox(width: 6),
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                        decoration: BoxDecoration(
                          color: onSurface.withValues(alpha: isDark ? 0.08 : 0.055),
                          borderRadius: BorderRadius.circular(11),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              cells[i].label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10,
                                color: onSurface.withValues(alpha: 0.6),
                              ),
                            ),
                            const SizedBox(height: 2),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                cells[i].value,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w800,
                                  color: onSurface,
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              ),
                            ),
                            if (cells[i].sub != null) ...[
                              const SizedBox(height: 1),
                              Text(
                                cells[i].sub!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 9.8,
                                  color: accent.withValues(alpha: 0.9),
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              if (onShowTrend != null) ...[
                const SizedBox(height: 9),
                _GlassActionButton(
                  key: ValueKey('twin_pipe_trend_${pipe.name}'),
                  icon: Icons.show_chart_rounded,
                  label: 'Показать тренд контура',
                  primary: false,
                  color: accent,
                  onTap: onShowTrend!,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _InfoPair extends StatelessWidget {
  final String label;
  final String value;

  const _InfoPair({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 10.2,
            color: onSurface.withValues(alpha: 0.56),
          ),
        ),
        const SizedBox(height: 1),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12.2,
            fontWeight: FontWeight.w700,
            color: onSurface,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

class _GlassCloseButton extends StatelessWidget {
  final VoidCallback onTap;

  const _GlassCloseButton({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Material(
      color: onSurface.withValues(alpha: 0.08),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: SizedBox(
          width: 26,
          height: 26,
          child: Icon(Icons.close_rounded, size: 15, color: onSurface.withValues(alpha: 0.78)),
        ),
      ),
    );
  }
}

class _GlassActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool primary;
  final Color color;
  final VoidCallback onTap;

  const _GlassActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.primary,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: primary
                ? color
                : onSurface.withValues(alpha: isDark ? 0.11 : 0.07),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 15,
                color: primary ? Colors.white : onSurface,
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.2,
                    fontWeight: FontWeight.w600,
                    color: primary ? Colors.white : onSurface,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
