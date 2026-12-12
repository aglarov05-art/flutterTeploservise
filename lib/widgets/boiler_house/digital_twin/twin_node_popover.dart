/// Плавающие стеклянные мини-карточки (поповеры) для узлов (`1..N`, `Н`, `П`, `Г`, `Э`)
/// и трубопроводов (`Подача`, `Обратка`, `Газ`, `Подпитка`) на 3D-сцене Цифрового двойника котельной.
library;

import 'dart:ui' show ImageFilter;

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

/// Тёмная стеклянная мини-карточка узла при клике по котлу/агрегату на 3D-разрезе
/// (название, статус, причина аварии, 3 живых показателя, сетка 2×2 «Инвентарный № / Наработка / ТО»,
/// кнопки «Показать тренд» и «Карточка объекта»).
class TwinNodePopoverCard extends StatelessWidget {
  final UnitTelemetryModel unit;
  final BoilerTelemetryEventModel? activeEvent;
  final VoidCallback onClose;
  final VoidCallback? onShowTrend;
  final VoidCallback? onOpenPassport;

  const TwinNodePopoverCard({
    super.key,
    required this.unit,
    this.activeEvent,
    required this.onClose,
    this.onShowTrend,
    this.onOpenPassport,
  });

  static String formatDateRu(DateTime? dt) {
    if (dt == null) return '—';
    final l = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(l.day)}.${two(l.month)}.${l.year}';
  }

  static String fallbackInventoryNumber(UnitTelemetryModel unit) {
    if (unit.inventoryNumber != null && unit.inventoryNumber!.trim().isNotEmpty) {
      return unit.inventoryNumber!.trim();
    }
    switch (unit.kind) {
      case 'boiler':
        final n = (unit.boilerNumber ?? 1).toString().padLeft(3, '0');
        return 'КОТ-$n';
      case 'network_pump':
        return 'НАС-${unit.nodeKey.endsWith('2') ? '02' : '01'}';
      case 'makeup_pump':
        return 'ПДП-01';
      case 'gas_unit':
        return 'ГРУ-01';
      case 'electrical_panel':
        return 'ГРЩ-01';
      default:
        return '—';
    }
  }

  @override
  Widget build(BuildContext context) {
    final isFault = unit.isFault || (activeEvent != null && activeEvent!.severity == 'critical');
    final isWarning = !isFault && (unit.isWarning || (activeEvent != null && activeEvent!.severity == 'warning'));
    final alertReason = (unit.faultText != null && unit.faultText!.isNotEmpty)
        ? unit.faultText!
        : (activeEvent?.title ?? '');
    final statusColor = isFault
        ? const Color(0xFFFF453A)
        : (isWarning
            ? const Color(0xFFFFB340)
            : (unit.state == 'running'
                ? const Color(0xFF2DD4BF)
                : const Color(0xFF94A3B8)));

    const surfaceBg = Color(0xFF17222D);
    const mutedText = Color(0xFFA7B5C4);

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 382),
      child: ClipRRect(
        key: ValueKey('twin_node_popover_${unit.nodeKey}'),
        borderRadius: BorderRadius.circular(20),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
          child: Container(
            decoration: BoxDecoration(
              color: surfaceBg.withValues(alpha: 0.92),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: isFault
                    ? const Color(0xFFEF4444).withValues(alpha: 0.36)
                    : Colors.white.withValues(alpha: 0.14),
                width: 1.0,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.42),
                  blurRadius: 28,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            padding: const EdgeInsets.fromLTRB(16, 14, 14, 15),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // ── Заголовок + подзаголовок + кнопка закрытия × ──
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            unit.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 18.5,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                              letterSpacing: -0.3,
                              height: 1.15,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            '${unit.kindSubtitle} · ${unit.stateLabel}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12.2,
                              color: mutedText,
                              height: 1.25,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    _DarkGlassCloseButton(onTap: onClose),
                  ],
                ),

                // ── Статус-пилюля причины аварии / режима ──
                if (isFault || isWarning || unit.state == 'running') ...[
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
                      decoration: BoxDecoration(
                        color: statusColor.withValues(alpha: isFault ? 0.22 : 0.16),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: statusColor.withValues(alpha: isFault ? 0.34 : 0.28),
                          width: 0.8,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 6.5,
                            height: 6.5,
                            decoration: BoxDecoration(
                              color: statusColor,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              isFault
                                  ? (alertReason.isNotEmpty
                                      ? '${unit.isFault ? 'Аварийная остановка' : 'Авария'} — $alertReason'
                                      : 'Аварийная остановка')
                                  : (isWarning
                                      ? (alertReason.isNotEmpty
                                          ? 'Внимание — $alertReason'
                                          : unit.stateLabel)
                                      : 'В работе · параметры в норме'),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.6,
                                fontWeight: FontWeight.w700,
                                color: isFault
                                    ? const Color(0xFFFF8A80)
                                    : (isWarning
                                        ? const Color(0xFFFDE047)
                                        : const Color(0xFF5EEAD4)),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],

                const SizedBox(height: 12),

                // ── 3 главных живых показателя в тёмных рамках ──
                _buildMetricCells(isFault: isFault, isWarning: isWarning),

                const SizedBox(height: 12),
                Divider(height: 1, color: Colors.white.withValues(alpha: 0.12)),
                const SizedBox(height: 11),

                // ── Паспортная сетка 2×2 (всегда отображается аккуратно) ──
                Row(
                  children: [
                    Expanded(
                      child: _DarkInfoPair(
                        label: 'Инвентарный №',
                        value: fallbackInventoryNumber(unit),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _DarkInfoPair(
                        label: 'Наработка',
                        value: TelemetryFormat.hoursRu(unit.operatingHours),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 9),
                Row(
                  children: [
                    Expanded(
                      child: _DarkInfoPair(
                        label: 'Последнее ТО',
                        value: formatDateRu(unit.lastMaintenanceAt),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _DarkInfoPair(
                        label: 'Следующее ТО',
                        value: unit.nextMaintenanceHoursLeft != null
                            ? 'через ${unit.nextMaintenanceHoursLeft} ч'
                            : formatDateRu(unit.nextInspectionAt),
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 14),

                // ── Две кнопки действий: «Показать тренд» и «Карточка объекта» ──
                Row(
                  children: [
                    if (onShowTrend != null)
                      Expanded(
                        child: _DarkActionButton(
                          key: ValueKey('twin_popover_trend_${unit.nodeKey}'),
                          label: 'Показать тренд',
                          primary: onOpenPassport == null,
                          onTap: onShowTrend!,
                        ),
                      ),
                    if (onShowTrend != null && onOpenPassport != null)
                      const SizedBox(width: 10),
                    if (onOpenPassport != null)
                      Expanded(
                        child: _DarkActionButton(
                          key: ValueKey('twin_popover_passport_${unit.nodeKey}'),
                          label: 'Карточка объекта',
                          primary: true,
                          onTap: onOpenPassport!,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMetricCells({
    required bool isFault,
    required bool isWarning,
  }) {
    List<({String label, String value, bool alert, Color? valueColor})> cells;
    switch (unit.kind) {
      case 'boiler':
        cells = [
          (
            label: 'Нагрузка',
            value: unit.loadPct != null ? '${TelemetryFormat.numRu(unit.loadPct, decimals: 0)}%' : '—',
            alert: isFault,
            valueColor: isFault ? const Color(0xFFFF453A) : Colors.white,
          ),
          (
            label: 'Мощность',
            value: unit.powerGcalH != null
                ? '${TelemetryFormat.numRu(unit.powerGcalH, decimals: 1)} Гкал/ч'
                : '—',
            alert: isFault,
            valueColor: isFault ? const Color(0xFFFF453A) : Colors.white,
          ),
          (
            label: 'КПД',
            value: unit.efficiencyPct != null
                ? '${TelemetryFormat.numRu(unit.efficiencyPct, decimals: 1)}%'
                : '—',
            alert: isFault || (unit.efficiencyPct != null && unit.efficiencyPct! < 85),
            valueColor: (isFault || (unit.efficiencyPct != null && unit.efficiencyPct! < 85))
                ? const Color(0xFFFF453A)
                : const Color(0xFF34D399),
          ),
        ];
        break;
      case 'network_pump':
      case 'makeup_pump':
        cells = [
          (
            label: 'Частота ПЧ',
            value: unit.vfdHz != null ? '${TelemetryFormat.numRu(unit.vfdHz)} Гц' : '—',
            alert: isFault,
            valueColor: isFault ? const Color(0xFFFF453A) : const Color(0xFF5EEAD4),
          ),
          (
            label: 'Подача',
            value: unit.flowM3H != null ? '${TelemetryFormat.numRu(unit.flowM3H)} м³/ч' : '—',
            alert: isFault,
            valueColor: Colors.white,
          ),
          (
            label: 'Мощность',
            value: unit.powerKw != null ? '${TelemetryFormat.numRu(unit.powerKw)} кВт' : '—',
            alert: isFault,
            valueColor: Colors.white,
          ),
        ];
        break;
      case 'gas_unit':
        cells = [
          (
            label: 'Давление',
            value: unit.gasPressureKgf != null
                ? '${TelemetryFormat.numRu(unit.gasPressureKgf, decimals: 2)} кгс'
                : '—',
            alert: isFault || isWarning,
            valueColor: const Color(0xFFFBBF24),
          ),
          (
            label: 'Расход',
            value: unit.gasFlowM3H != null ? '${TelemetryFormat.numRu(unit.gasFlowM3H)} м³/ч' : '—',
            alert: false,
            valueColor: Colors.white,
          ),
          (
            label: 'Клапан ГРУ',
            value: unit.valveOpen == false ? 'Перекрыт' : 'Открыт',
            alert: unit.valveOpen == false,
            valueColor: unit.valveOpen == false
                ? const Color(0xFFFF453A)
                : const Color(0xFF34D399),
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
            alert: unit.inputSource == 'off',
            valueColor: unit.inputSource == 'reserve_avr'
                ? const Color(0xFFFBBF24)
                : (unit.inputSource == 'off'
                    ? const Color(0xFFFF453A)
                    : const Color(0xFF34D399)),
          ),
          (
            label: 'Напряжение',
            value: unit.voltageV != null ? '${TelemetryFormat.numRu(unit.voltageV, decimals: 0)} В' : '—',
            alert: isFault,
            valueColor: Colors.white,
          ),
          (
            label: 'Нагрузка',
            value: unit.powerKw != null ? '${TelemetryFormat.numRu(unit.powerKw)} кВт' : '—',
            alert: false,
            valueColor: Colors.white,
          ),
        ];
        break;
      default:
        cells = [
          (
            label: 'Состояние',
            value: unit.stateLabel,
            alert: isFault,
            valueColor: isFault ? const Color(0xFFFF453A) : Colors.white,
          ),
        ];
    }

    return Row(
      children: [
        for (int i = 0; i < cells.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: cells[i].alert
                    ? const Color(0xFF7F1D1D).withValues(alpha: 0.42)
                    : Colors.white.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: cells[i].alert
                      ? const Color(0xFFEF4444).withValues(alpha: 0.78)
                      : Colors.white.withValues(alpha: 0.14),
                  width: 1.1,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    cells[i].label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 10.6,
                      color: Color(0xFFA7B5C4),
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 3),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      cells[i].value,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: cells[i].valueColor ?? Colors.white,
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

class _DarkInfoPair extends StatelessWidget {
  final String label;
  final String value;

  const _DarkInfoPair({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 11,
            color: Color(0xFF94A3B8),
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w800,
            color: Colors.white,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

class _DarkGlassCloseButton extends StatelessWidget {
  final VoidCallback onTap;

  const _DarkGlassCloseButton({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: const SizedBox(
          width: 28,
          height: 28,
          child: Icon(Icons.close_rounded, size: 16, color: Colors.white70),
        ),
      ),
    );
  }
}

class _DarkActionButton extends StatelessWidget {
  final String label;
  final bool primary;
  final VoidCallback onTap;

  const _DarkActionButton({
    super.key,
    required this.label,
    required this.primary,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: primary
                ? const Color(0xFF28A99E)
                : Colors.white.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(12),
            border: primary
                ? null
                : Border.all(
                    color: Colors.white.withValues(alpha: 0.22),
                    width: 1.0,
                  ),
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
        ),
      ),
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
