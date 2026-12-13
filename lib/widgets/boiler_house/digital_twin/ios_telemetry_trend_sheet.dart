/// Инженерный экран «Параметры и тренды» Цифрового двойника котельной (iOS-стиль).
///
/// Объединяет:
/// 1. Входные и выходные параметры (Газ, Вода исходная, Электричество, Тепло, Давление сети, КПД по прямому балансу);
/// 2. Водоподготовка и подпитка (Исходная вода, Подпитка ПН-1, Контроль утечек + статус-лента);
/// 3. Синхронизированные интерактивные тренды:
///    - Температура теплоносителя (подача/обратка) и наружного воздуха (°C) с правыми живыми подписями;
///    - Расход теплоносителя (подача/обратка) + отдельная шкала подпитки с линией порога утечки (т/ч);
///    - Математические строки верификации (массовый баланс + невязка, температурный график, прямой тепловой баланс);
///    - Детальный тренд выбранного контура/агрегата (Температуры, Мощность, КПД, Давление, Расход, Газ);
/// 4. Электрощит ГРЩ-0,4 кВ (Ввод 1, Ввод 2, Суммарно — 3-фазный баланс $I = P\cdot 1000 / (\sqrt{3}\cdot U\cdot \cos\varphi)$).
///
/// 0 внешних чарт-библиотек, 0 `dart:io`, адаптивно для Desktop / Web / Mobile.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/telemetry_models.dart';
import '../../../providers/boiler_digital_twin_provider.dart';
import '../../../services/telemetry_service.dart';
import '../../../utils/app_theme.dart';
import '../../../utils/boiler_thermal_math.dart';
import '../../ios_ui.dart';

Future<void> showIosTelemetryTrendSheet(
  BuildContext context, {
  required int boilerHouseId,
  String? nodeKey,
  required String title,
  String? boilerHouseAddress,
  BoilerTelemetryLatestModel? initialLatest,
  BoilerTelemetryConfigModel? initialConfig,
  List<BoilerTelemetrySampleModel>? initialSamples,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    constraints: const BoxConstraints(maxWidth: 1180),
    builder: (ctx) {
      final h = MediaQuery.sizeOf(ctx).height;
      return SizedBox(
        height: h * 0.92,
        child: IosTelemetryTrendSheet(
          boilerHouseId: boilerHouseId,
          nodeKey: nodeKey,
          title: title,
          boilerHouseAddress: boilerHouseAddress,
          initialLatest: initialLatest,
          initialConfig: initialConfig,
          initialSamples: initialSamples,
        ),
      );
    },
  );
}

class IosTelemetryTrendSheet extends ConsumerStatefulWidget {
  final int boilerHouseId;
  final String? nodeKey;
  final String title;
  final String? boilerHouseAddress;
  final BoilerTelemetryLatestModel? initialLatest;
  final BoilerTelemetryConfigModel? initialConfig;
  final List<BoilerTelemetrySampleModel>? initialSamples;
  final bool embedded;

  const IosTelemetryTrendSheet({
    super.key,
    required this.boilerHouseId,
    this.nodeKey,
    required this.title,
    this.boilerHouseAddress,
    this.initialLatest,
    this.initialConfig,
    this.initialSamples,
    this.embedded = false,
  });

  @override
  ConsumerState<IosTelemetryTrendSheet> createState() => _IosTelemetryTrendSheetState();
}

class _IosTelemetryTrendSheetState extends ConsumerState<IosTelemetryTrendSheet> {
  static const List<(String, String, String)> _ranges = [
    ('15m', '15 м', 'последние 15 мин'),
    ('1h', '1 ч', 'последний час'),
    ('6h', '6 ч', 'последние 6 ч'),
    ('24h', '24 ч', 'последние 24 ч'),
    ('7d', '7 д', 'последние 7 дн'),
    ('30d', '30 д', 'последние 30 дн'),
  ];

  String _range = '1h';
  String _metric = 'temp'; // temp | power | pressure | flow | gas | efficiency
  String _resolution = 'raw';
  bool _loading = true;
  String? _error;
  List<BoilerTelemetrySampleModel> _samples = const [];
  int? _scrubIndex;

  @override
  void initState() {
    super.initState();
    _metric = _defaultMetricForNode(widget.nodeKey);
    if (widget.initialSamples != null) {
      _samples = widget.initialSamples!;
      _loading = false;
    } else {
      _load();
    }
  }

  @override
  void didUpdateWidget(covariant IosTelemetryTrendSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialSamples != oldWidget.initialSamples && widget.initialSamples != null) {
      _samples = widget.initialSamples!;
      _loading = false;
      _scrubIndex = null;
    } else if (widget.boilerHouseId != oldWidget.boilerHouseId ||
        widget.nodeKey != oldWidget.nodeKey) {
      _metric = _defaultMetricForNode(widget.nodeKey);
      if (widget.initialSamples == null) {
        _load();
      }
    }
  }

  String _defaultMetricForNode(String? nk) {
    if (nk == null) return 'temp';
    if (nk.startsWith('boiler_')) return 'power';
    if (nk == 'pipe_gas' || nk == 'gas_unit') return 'gas';
    if (nk == 'pipe_makeup' || nk == 'pump_makeup') return 'flow';
    if (nk.startsWith('pump_')) return 'flow';
    return 'temp';
  }

  String get _rangeSubtitle =>
      _ranges.firstWhere((e) => e.$1 == _range, orElse: () => _ranges[1]).$3;

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _scrubIndex = null;
    });
    try {
      final isUnitNode = widget.nodeKey != null && !widget.nodeKey!.startsWith('pipe_');
      final res = await ref.read(telemetryServiceProvider).fetchTrendsWithMeta(
            widget.boilerHouseId,
            range: _range,
            nodeKey: isUnitNode ? widget.nodeKey : null,
          );
      if (mounted) {
        setState(() {
          _samples = res.points;
          _resolution = res.resolution;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Не удалось загрузить тренд: $e';
        });
      }
    }
  }

  List<_TrendSeries> _buildDetailSeries(BuildContext context, BoilerTelemetryConfigModel config) {
    final red = AppTheme.red(context);
    final blue = AppTheme.accent(context);
    final orange = AppTheme.orange(context);
    final green = AppTheme.green(context);
    const teal = Color(0xFF0D9488);

    final nk = widget.nodeKey;
    if (nk != null && !nk.startsWith('pipe_') && _metric == 'power') {
      if (nk.startsWith('boiler_')) {
        return [
          _TrendSeries(
            label: 'Мощность узла (Гкал/ч)',
            unit: 'Гкал/ч',
            color: red,
            values: _samples.map((s) {
              final u = s.unitsCompact?[nk];
              if (u is Map && u['power_gcal_h'] is num) {
                return (u['power_gcal_h'] as num).toDouble();
              }
              return s.thermalPowerGcalH;
            }).toList(),
          ),
          _TrendSeries(
            label: 'КПД узла (%)',
            unit: '%',
            color: teal,
            dashed: true,
            values: _samples.map((s) {
              final u = s.unitsCompact?[nk];
              if (u is Map && u['efficiency_pct'] is num) {
                return (u['efficiency_pct'] as num).toDouble();
              }
              return s.efficiencyPct;
            }).toList(),
          ),
        ];
      }
    }

    switch (_metric) {
      case 'power':
        return [
          _TrendSeries(
            label: 'Мощность котельной',
            unit: 'Гкал/ч',
            color: red,
            values: _samples.map((s) => s.thermalPowerGcalH).toList(),
          ),
        ];
      case 'efficiency':
        return [
          _TrendSeries(
            label: 'КПД котельной',
            unit: '%',
            color: green,
            values: _samples.map((s) => s.efficiencyPct).toList(),
          ),
        ];
      case 'pressure':
        final pUnit = config.pressureUnit;
        final pLabel = TelemetryFormat.pressureUnitLabel(pUnit);
        return [
          _TrendSeries(
            label: 'P подачи',
            unit: pLabel,
            color: red,
            values: _samples
                .map((s) => TelemetryFormat.convertPressure(s.supplyPressureKgf, unit: pUnit))
                .toList(),
          ),
          _TrendSeries(
            label: 'P обратки',
            unit: pLabel,
            color: blue,
            values: _samples
                .map((s) => TelemetryFormat.convertPressure(s.returnPressureKgf, unit: pUnit))
                .toList(),
          ),
        ];
      case 'flow':
        return [
          _TrendSeries(
            label: 'Расход подачи',
            unit: 'т/ч',
            color: green,
            values: _samples.map((s) => s.supplyFlowTH).toList(),
          ),
          _TrendSeries(
            label: 'Расход обратки',
            unit: 'т/ч',
            color: blue,
            values: _samples.map((s) => s.returnFlowTH).toList(),
          ),
          _TrendSeries(
            label: 'Подпитка ΔG',
            unit: 'т/ч',
            color: teal,
            dashed: true,
            values: _samples.map((s) => s.makeupFlowTH).toList(),
          ),
        ];
      case 'gas':
        final gpUnit = config.pressureUnit;
        final gpLabel = TelemetryFormat.pressureUnitLabel(gpUnit);
        return [
          _TrendSeries(
            label: 'Давление газа',
            unit: gpLabel,
            color: orange,
            values: _samples
                .map((s) => TelemetryFormat.convertPressure(s.gasPressureKgf, unit: gpUnit))
                .toList(),
          ),
          _TrendSeries(
            label: 'Расход газа / 100',
            unit: '×100 м³/ч',
            color: blue,
            dashed: true,
            values: _samples
                .map((s) => s.gasFlowM3H != null ? s.gasFlowM3H! / 100.0 : null)
                .toList(),
          ),
        ];
      case 'temp':
      default:
        return [
          _TrendSeries(
            label: 'T подачи',
            unit: '°C',
            color: red,
            values: _samples.map((s) => s.supplyTempC).toList(),
          ),
          _TrendSeries(
            label: 'T обратки',
            unit: '°C',
            color: blue,
            values: _samples.map((s) => s.returnTempC).toList(),
          ),
          _TrendSeries(
            label: 'График (норма)',
            unit: '°C',
            color: teal,
            dashed: true,
            values: _samples.map((s) {
              if (s.supplyTempTargetC != null) return s.supplyTempTargetC;
              return BoilerThermalMath.computeTargetTemperatures(
                s.outdoorTempC,
                curveCode: config.tempCurveCode,
              ).$1;
            }).toList(),
          ),
        ];
    }
  }

  String _formatDateTime(DateTime dt) {
    final l = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(l.hour)}:${two(l.minute)} · ${two(l.day)}.${two(l.month)}.${l.year}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;
    final isDark = theme.brightness == Brightness.dark;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final red = AppTheme.red(context);
    final orange = AppTheme.orange(context);

    // В боевом режиме реактивно слушаем живого двойника; в автономном режиме/тесте с initialSamples
    // не трогаем сетевые провайдеры.
    final liveTwin = widget.initialSamples == null
        ? ref.watch(boilerDigitalTwinProvider(widget.boilerHouseId)).twin
        : null;

    final config = liveTwin?.config ??
        widget.initialConfig ??
        BoilerTelemetryConfigModel(boilerHouseId: widget.boilerHouseId);
    final latest = liveTwin?.latest ?? widget.initialLatest;
    final address = (liveTwin?.boilerHouseAddress.isNotEmpty ?? false)
        ? liveTwin!.boilerHouseAddress
        : (widget.boilerHouseAddress != null && widget.boilerHouseAddress!.isNotEmpty
            ? widget.boilerHouseAddress!
            : widget.title);

    final activeIdx = (_scrubIndex != null && _scrubIndex! < _samples.length)
        ? _scrubIndex!
        : (_samples.isNotEmpty ? _samples.length - 1 : null);
    final bool isScrubbingHistory =
        _scrubIndex != null && _samples.isNotEmpty && _scrubIndex! < _samples.length - 1;
    final BoilerTelemetrySampleModel? activeSample =
        activeIdx != null ? _samples[activeIdx] : null;

    // Текущий рабочий срез для карточек и математических строк:
    // при скраббинге — точка истории, в live-режиме — latest с fallback на последний сэмпл.
    final double? curSupplyT =
        isScrubbingHistory ? activeSample?.supplyTempC : (latest?.supplyTempC ?? activeSample?.supplyTempC);
    final double? curReturnT =
        isScrubbingHistory ? activeSample?.returnTempC : (latest?.returnTempC ?? activeSample?.returnTempC);
    final double? curOutdoorT = isScrubbingHistory
        ? activeSample?.outdoorTempC
        : (latest?.outdoorTempC ?? activeSample?.outdoorTempC);
    final double? curSupplyTargetT = isScrubbingHistory
        ? activeSample?.supplyTempTargetC
        : (latest?.supplyTempTargetC ?? activeSample?.supplyTempTargetC);
    final double? curSupplyP = isScrubbingHistory
        ? activeSample?.supplyPressureKgf
        : (latest?.supplyPressureKgf ?? activeSample?.supplyPressureKgf);
    final double? curReturnP = isScrubbingHistory
        ? activeSample?.returnPressureKgf
        : (latest?.returnPressureKgf ?? activeSample?.returnPressureKgf);
    final double? curSupplyG = isScrubbingHistory
        ? activeSample?.supplyFlowTH
        : (latest?.supplyFlowTH ?? activeSample?.supplyFlowTH);
    final double? curReturnG = isScrubbingHistory
        ? activeSample?.returnFlowTH
        : (latest?.returnFlowTH ?? activeSample?.returnFlowTH);
    final double? curMakeupG = isScrubbingHistory
        ? activeSample?.makeupFlowTH
        : (latest?.makeupFlowTH ?? activeSample?.makeupFlowTH);
    final double? curGasP = isScrubbingHistory
        ? activeSample?.gasPressureKgf
        : (latest?.gasPressureKgf ?? activeSample?.gasPressureKgf);
    final double? curGasFlow = isScrubbingHistory
        ? activeSample?.gasFlowM3H
        : (latest?.gasFlowM3H ?? activeSample?.gasFlowM3H);
    final double? curGasTemp = isScrubbingHistory
        ? activeSample?.gasTempC
        : (latest?.gasTempC ?? activeSample?.gasTempC);
    final double? curMakeupP = isScrubbingHistory
        ? activeSample?.makeupPressureKgf
        : (latest?.makeupPressureKgf ?? activeSample?.makeupPressureKgf);
    final double? curMakeupTemp = isScrubbingHistory
        ? activeSample?.makeupTempC
        : (latest?.makeupTempC ?? activeSample?.makeupTempC);
    final double? curRawWaterFlow = isScrubbingHistory
        ? activeSample?.rawWaterFlowM3H
        : (latest?.rawWaterFlowM3H ?? activeSample?.rawWaterFlowM3H);
    final double? curRawWaterP = isScrubbingHistory
        ? activeSample?.rawWaterPressureKgf
        : (latest?.rawWaterPressureKgf ?? activeSample?.rawWaterPressureKgf);
    final double? curRawWaterTemp = isScrubbingHistory
        ? activeSample?.rawWaterTempC
        : (latest?.rawWaterTempC ?? activeSample?.rawWaterTempC);
    final double? curPanelTemp = isScrubbingHistory
        ? activeSample?.panelTempC
        : (latest?.panelTempC ?? activeSample?.panelTempC);
    final double? curPowerGcal = isScrubbingHistory
        ? activeSample?.thermalPowerGcalH
        : (latest?.thermalPowerGcalH ?? activeSample?.thermalPowerGcalH);
    final double? curEffPct = isScrubbingHistory
        ? activeSample?.efficiencyPct
        : (latest?.efficiencyPct ?? activeSample?.efficiencyPct);
    final double? curElectricKw = isScrubbingHistory
        ? activeSample?.electricPowerKw
        : (latest?.electricPowerKw ?? activeSample?.electricPowerKw);
    final pUnit = config.pressureUnit;

    final boilers = latest?.boilers ?? const <UnitTelemetryModel>[];
    final networkPumps = latest?.networkPumps ?? const <UnitTelemetryModel>[];
    final makeupPump = latest?.makeupPump;
    final electricalUnit = latest?.electricalPanel;

    final heatBalance = BoilerThermalMath.computeDirectBalance(
      thermalPowerGcalH: curPowerGcal,
      gasFlowM3H: curGasFlow,
      supplyFlowTH: curSupplyG,
      supplyTempC: curSupplyT,
      returnTempC: curReturnT,
      reportedEfficiencyPct: curEffPct,
      boilers: boilers,
    );

    final hydraulic = BoilerThermalMath.computeHydraulicBalance(
      supplyFlowTH: curSupplyG,
      returnFlowTH: curReturnG,
      makeupFlowTH: curMakeupG,
      makeupPressureKgf: curMakeupP,
      maxMakeupFlowTH: config.maxMakeupFlowTH,
      makeupPump: makeupPump,
    );

    final tempCurve = BoilerThermalMath.computeCurveDeviation(
      supplyTempC: curSupplyT,
      outdoorTempC: curOutdoorT,
      supplyTempTargetC: curSupplyTargetT,
      returnTempTargetC: latest?.returnTempTargetC,
      curveCode: config.tempCurveCode,
      warnLimitC: config.tempDeviationWarnC,
    );

    final electrical = BoilerThermalMath.computeElectricalBalance(
      electricPowerKw: curElectricKw,
      gridVoltageV: latest?.gridVoltageV,
      avrOnReserve: latest?.avrOnReserve ?? false,
      electricalUnit: electricalUnit,
      cosPhi: isScrubbingHistory ? activeSample?.cosPhi : (latest?.cosPhi ?? activeSample?.cosPhi),
      gridFrequencyHz: isScrubbingHistory
          ? activeSample?.gridFrequencyHz
          : (latest?.gridFrequencyHz ?? activeSample?.gridFrequencyHz),
      input1VoltageV: isScrubbingHistory
          ? activeSample?.input1VoltageV
          : (latest?.input1VoltageV ?? activeSample?.input1VoltageV),
      input1CurrentA: isScrubbingHistory
          ? activeSample?.input1CurrentA
          : (latest?.input1CurrentA ?? activeSample?.input1CurrentA),
      input1PowerKw: isScrubbingHistory
          ? activeSample?.input1PowerKw
          : (latest?.input1PowerKw ?? activeSample?.input1PowerKw),
      input2VoltageV: isScrubbingHistory
          ? activeSample?.input2VoltageV
          : (latest?.input2VoltageV ?? activeSample?.input2VoltageV),
      input2CurrentA: isScrubbingHistory
          ? activeSample?.input2CurrentA
          : (latest?.input2CurrentA ?? activeSample?.input2CurrentA),
      input2PowerKw: isScrubbingHistory
          ? activeSample?.input2PowerKw
          : (latest?.input2PowerKw ?? activeSample?.input2PowerKw),
    );

    final detailSeries = _buildDetailSeries(context, config);

    final double? deltaP = (curSupplyP != null && curReturnP != null)
        ? double.parse((curSupplyP - curReturnP).toStringAsFixed(2))
        : latest?.deltaPKgf;

    final headerTime = activeSample != null
        ? _formatDateTime(activeSample.recordedAt)
        : (latest != null ? _formatDateTime(latest.measuredAt) : null);

    return Container(
      key: const ValueKey('ios_telemetry_trend_sheet'),
      decoration: widget.embedded
          ? null
          : BoxDecoration(
              color: theme.scaffoldBackgroundColor,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(AppTheme.sheetCornerRadius),
              ),
              border: Border.all(color: AppTheme.glassBorder(context), width: 0.8),
            ),
      clipBehavior: widget.embedded ? Clip.none : Clip.antiAlias,
      child: SafeArea(
        top: false,
        bottom: !widget.embedded,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Ручка шторки + верхняя панель заголовка (в embedded-режиме компактная шапка без ×)
            Padding(
              padding: EdgeInsets.fromLTRB(
                widget.embedded ? 0 : 18,
                widget.embedded ? 4 : 10,
                widget.embedded ? 0 : 14,
                10,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!widget.embedded) ...[
                    Center(
                      child: Container(
                        width: 38,
                        height: 4,
                        decoration: BoxDecoration(
                          color: onSurface.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      if (!widget.embedded) ...[
                        IosSquircleIcon(
                          icon: Icons.analytics_rounded,
                          color: accent,
                          size: 36,
                        ),
                        const SizedBox(width: 11),
                      ],
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Параметры и тренды · $address',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: (widget.embedded
                                      ? theme.textTheme.titleLarge
                                      : theme.textTheme.titleMedium)
                                  ?.copyWith(
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.3,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Wrap(
                              spacing: 8,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                if (widget.title != address && !widget.embedded)
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: accent.withValues(alpha: isDark ? 0.22 : 0.12),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      widget.title,
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: isDark ? Colors.white : accent,
                                      ),
                                    ),
                                  ),
                                if (latest != null)
                                  Text(
                                    latest.sourceLabel,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: latest.source == 'simulator'
                                          ? orange
                                          : onSurface.withValues(alpha: 0.62),
                                    ),
                                  ),
                                if (headerTime != null)
                                  Text(
                                    isScrubbingHistory ? 'Срез: $headerTime' : headerTime,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: isScrubbingHistory
                                          ? accent
                                          : onSurface.withValues(alpha: 0.56),
                                      fontWeight:
                                          isScrubbingHistory ? FontWeight.w700 : FontWeight.w500,
                                      fontFeatures: const [FontFeature.tabularFigures()],
                                    ),
                                  ),
                                if (_resolution != 'raw' && _samples.isNotEmpty)
                                  IosStatusPill(
                                    label: 'шаг $_resolution · ${_samples.length} т.',
                                    color: accent,
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      if (widget.initialSamples == null)
                        IosCircleIconButton(
                          icon: Icons.refresh_rounded,
                          tooltip: 'Обновить тренды',
                          onPressed: _load,
                        ),
                      if (!widget.embedded) ...[
                        const SizedBox(width: 6),
                        IosCircleIconButton(
                          icon: Icons.close_rounded,
                          tooltip: 'Закрыть',
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            if (!widget.embedded) Divider(height: 1, color: onSurface.withValues(alpha: 0.08)),

            // Основное прокручиваемое тело дашборда
            Flexible(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth;
                  final int ioCols = width >= 900 ? 3 : (width >= 580 ? 2 : 1);
                  final int threeCols = width >= 860 ? 3 : 1;
                  final bool sideBySideCharts = width >= 860;

                  return SingleChildScrollView(
                    padding: EdgeInsets.fromLTRB(
                      widget.embedded ? 0 : 18,
                      widget.embedded ? 6 : 14,
                      widget.embedded ? 0 : 18,
                      24,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // ═════════════════════════════════════════════════════════════════
                        // 1. ВХОДНЫЕ И ВЫХОДНЫЕ ПАРАМЕТРЫ (6 карточек)
                        // ═════════════════════════════════════════════════════════════════
                        _SectionTitle(
                          key: const ValueKey('trend_section_io_params'),
                          title: 'Входные и выходные параметры',
                        ),
                        const SizedBox(height: 10),
                        _ResponsiveGrid(
                          columns: ioCols,
                          spacing: 12,
                          children: [
                            // 1.1 Газ (вход)
                            _ParamCard(
                              title: 'Газ (вход)',
                              rows: [
                                _ParamRowData(
                                  label: 'Расход',
                                  value: curGasFlow != null
                                      ? '${TelemetryFormat.numRu(curGasFlow)} м³/ч'
                                      : '—',
                                ),
                                _ParamRowData(
                                  label: 'Давление',
                                  value: TelemetryFormat.formatPressure(curGasP, unit: pUnit),
                                  valueColor: (curGasP != null &&
                                          (curGasP < config.minGasPressureKgf ||
                                              curGasP > config.maxGasPressureKgf))
                                      ? red
                                      : null,
                                ),
                                if (curGasTemp != null)
                                  _ParamRowData(
                                    label: 'Температура',
                                    value: '${TelemetryFormat.numRu(curGasTemp)}°C',
                                  ),
                                _ParamRowData(
                                  label: (latest?.gasCh4Alarm == true || latest?.gasCoAlarm == true)
                                      ? 'Загазованность'
                                      : 'Клапан ГРУ',
                                  value: (latest?.gasCh4Alarm == true || latest?.gasCoAlarm == true)
                                      ? 'ТРЕВОГА CH₄/CO'
                                      : (latest?.gasValveOpen == null
                                          ? '—'
                                          : (latest!.gasValveOpen! ? 'Открыт' : 'Закрыт')),
                                  valueColor:
                                      (latest?.gasCh4Alarm == true ||
                                              latest?.gasCoAlarm == true ||
                                              latest?.gasValveOpen == false)
                                          ? red
                                          : (latest?.gasValveOpen == true ? green : null),
                                ),
                              ],
                            ),

                            // 1.2 Вода на входе (исходная)
                            _ParamCard(
                              title: 'Вода на входе (исходная)',
                              rows: [
                                _ParamRowData(
                                  label: 'Расход',
                                  value: (curRawWaterFlow ?? hydraulic.makeupFlowTH) != null
                                      ? '${TelemetryFormat.numRu(curRawWaterFlow ?? hydraulic.makeupFlowTH)} м³/ч'
                                      : '—',
                                ),
                                _ParamRowData(
                                  label: 'Давление',
                                  value: TelemetryFormat.formatPressure(
                                    curRawWaterP ?? hydraulic.makeupPressureKgf ?? curReturnP,
                                    unit: pUnit,
                                  ),
                                ),
                                if (curRawWaterTemp != null)
                                  _ParamRowData(
                                    label: 'Температура',
                                    value: '${TelemetryFormat.numRu(curRawWaterTemp)}°C',
                                  )
                                else
                                  _ParamRowData(
                                    label: 'Контур ХВО',
                                    value: makeupPump != null
                                        ? makeupPump.stateLabel
                                        : (hydraulic.makeupFlowTH != null ? 'В работе' : '—'),
                                  ),
                              ],
                            ),

                            // 1.3 Электричество (вход)
                            _ParamCard(
                              title: 'Электричество (вход)',
                              rows: [
                                _ParamRowData(
                                  label: 'Нагрузка',
                                  value: electrical.totalPowerKw != null
                                      ? '${TelemetryFormat.numRu(electrical.totalPowerKw, decimals: electrical.totalPowerKw! >= 100 ? 0 : 1)} кВт'
                                      : '—',
                                ),
                                _ParamRowData(
                                  label: 'Напряжение',
                                  value: electrical.gridVoltageV != null
                                      ? '${TelemetryFormat.numRu(electrical.gridVoltageV, decimals: 0)} В'
                                      : '—',
                                  valueColor: electrical.avrOnReserve ? orange : null,
                                ),
                                _ParamRowData(
                                  label: 'Коэффициент мощности',
                                  value: electrical.cosPhi != null
                                      ? 'cos φ ${TelemetryFormat.numRu(electrical.cosPhi, decimals: 2)}'
                                      : '—',
                                ),
                                if (curPanelTemp != null)
                                  _ParamRowData(
                                    label: 'Температура шкафа',
                                    value: '${TelemetryFormat.numRu(curPanelTemp)}°C',
                                  ),
                                if (electrical.totalCurrentA != null)
                                  _ParamRowData(
                                    label: 'Ток фазный (3~)',
                                    value:
                                        '${TelemetryFormat.numRu(electrical.totalCurrentA, decimals: 1)} А',
                                  ),
                              ],
                            ),

                            // 1.4 Тепло (выход)
                            _ParamCard(
                              title: 'Тепло (выход)',
                              rows: [
                                _ParamRowData(
                                  label: 'Мощность',
                                  value: heatBalance.effectiveOutputGcalH != null
                                      ? '${TelemetryFormat.numRu(heatBalance.effectiveOutputGcalH, decimals: 2)} Гкал/ч'
                                      : '—',
                                ),
                                _ParamRowData(
                                  label: 'Подача / обратка',
                                  value: (curSupplyT != null || curReturnT != null)
                                      ? '${TelemetryFormat.numRu(curSupplyT)} / ${TelemetryFormat.numRu(curReturnT)}°C'
                                      : '—',
                                ),
                                _ParamRowData(
                                  label: 'Расход под. / обр.',
                                  value: (curSupplyG != null || curReturnG != null)
                                      ? '${TelemetryFormat.numRu(curSupplyG)} / ${TelemetryFormat.numRu(curReturnG)} т/ч'
                                      : '—',
                                ),
                                _ParamRowData(
                                  label: 'Насосы Н-1 / Н-2',
                                  value: _formatPumpsFlow(networkPumps),
                                ),
                              ],
                            ),

                            // 1.5 Давление сети
                            _ParamCard(
                              title: 'Давление сети',
                              rows: [
                                _ParamRowData(
                                  label: 'Подача',
                                  value: TelemetryFormat.formatPressure(curSupplyP, unit: pUnit),
                                ),
                                _ParamRowData(
                                  label: 'Обратка',
                                  value: TelemetryFormat.formatPressure(curReturnP, unit: pUnit),
                                  valueColor: (curReturnP != null &&
                                          curReturnP < config.minReturnPressureKgf)
                                      ? red
                                      : null,
                                ),
                                _ParamRowData(
                                  label: 'Перепад ΔP',
                                  value: TelemetryFormat.formatPressure(deltaP, unit: pUnit),
                                  valueColor:
                                      (deltaP != null && deltaP < config.minDeltaPKgf) ? orange : null,
                                ),
                                _ParamRowData(
                                  label: 'Наружная температура',
                                  value: TelemetryFormat.signedTemp(curOutdoorT),
                                ),
                              ],
                            ),

                            // 1.6 КПД по прямому балансу
                            _ParamCard(
                              title: 'КПД по прямому балансу',
                              rows: [
                                _ParamRowData(
                                  label: 'Приход с газом',
                                  value: heatBalance.gasHeatInputGcalH != null
                                      ? '${TelemetryFormat.numRu(heatBalance.gasHeatInputGcalH, decimals: 2)} Гкал/ч'
                                      : '—',
                                ),
                                _ParamRowData(
                                  label: 'Выработка',
                                  value: heatBalance.effectiveOutputGcalH != null
                                      ? '${TelemetryFormat.numRu(heatBalance.effectiveOutputGcalH, decimals: 2)} Гкал/ч'
                                      : '—',
                                ),
                                _ParamRowData(
                                  label: heatBalance.runningBoilersAvgEfficiencyPct != null
                                      ? 'КПД работающих котлов'
                                      : 'КПД по балансу',
                                  value: _formatDirectEfficiency(heatBalance),
                                  valueColor: heatBalance.isBalanceAnomaly ? orange : null,
                                ),
                                _ParamRowData(
                                  label: heatBalance.totalBoilersCount > 0
                                      ? 'КПД котельной (среднее по ${heatBalance.totalBoilersCount})'
                                      : 'КПД котельной',
                                  value: heatBalance.boilerHouseAvgEfficiencyPct != null
                                      ? '${TelemetryFormat.numRu(heatBalance.boilerHouseAvgEfficiencyPct)}%'
                                      : '—',
                                  valueColor: heatBalance.boilerHouseAvgEfficiencyPct == null
                                      ? null
                                      : (heatBalance.boilerHouseAvgEfficiencyPct! <
                                              config.targetEfficiencyPct - 10
                                          ? red
                                          : (heatBalance.boilerHouseAvgEfficiencyPct! <
                                                  config.targetEfficiencyPct
                                              ? orange
                                              : green)),
                                ),
                              ],
                            ),
                          ],
                        ),

                        const SizedBox(height: 18),

                        // ═════════════════════════════════════════════════════════════════
                        // 2. ВОДОПОДГОТОВКА И ПОДПИТКА (3 карточки + статус-лента)
                        // ═════════════════════════════════════════════════════════════════
                        _SectionTitle(
                          key: const ValueKey('trend_section_water_makeup'),
                          title: 'Водоподготовка и подпитка',
                        ),
                        const SizedBox(height: 10),
                        _ResponsiveGrid(
                          columns: threeCols,
                          spacing: 12,
                          children: [
                            _ParamCard(
                              title: 'Исходная вода · вход в котельную',
                              rows: [
                                _ParamRowData(
                                  label: 'Расход',
                                  value: (curRawWaterFlow ?? hydraulic.makeupFlowTH) != null
                                      ? '${TelemetryFormat.numRu(curRawWaterFlow ?? hydraulic.makeupFlowTH)} м³/ч'
                                      : '—',
                                ),
                                _ParamRowData(
                                  label: 'Давление на вводе',
                                  value: TelemetryFormat.formatPressure(
                                    curRawWaterP ?? hydraulic.makeupPressureKgf ?? curReturnP,
                                    unit: pUnit,
                                  ),
                                ),
                                if (curRawWaterTemp != null)
                                  _ParamRowData(
                                    label: 'Температура',
                                    value: '${TelemetryFormat.numRu(curRawWaterTemp)}°C',
                                  ),
                                _ParamRowData(
                                  label: 'Невязка баланса',
                                  value: hydraulic.imbalanceTH != null
                                      ? '${TelemetryFormat.numRu(hydraulic.imbalanceTH, decimals: 1)} т/ч'
                                      : '—',
                                  valueColor: hydraulic.isMeteringDiscrepancy ? orange : null,
                                ),
                              ],
                            ),
                            _ParamCard(
                              title: 'Подпитка · насос ПН-1',
                              rows: [
                                _ParamRowData(
                                  label: 'Расход',
                                  value: hydraulic.makeupFlowTH != null
                                      ? '${TelemetryFormat.numRu(hydraulic.makeupFlowTH)} т/ч'
                                      : '—',
                                  valueColor: hydraulic.isLeakExceeded ? red : null,
                                ),
                                _ParamRowData(
                                  label: 'Давление / напор',
                                  value: hydraulic.makeupPressureKgf != null
                                      ? '${TelemetryFormat.formatPressure(hydraulic.makeupPressureKgf, unit: pUnit)}${makeupPump?.headM != null ? ' (${TelemetryFormat.numRu(makeupPump!.headM, decimals: 0)} м)' : ''}'
                                      : '—',
                                ),
                                if (curMakeupTemp != null)
                                  _ParamRowData(
                                    label: 'Температура',
                                    value: '${TelemetryFormat.numRu(curMakeupTemp)}°C',
                                  ),
                                _ParamRowData(
                                  label: 'Частота ПЧ',
                                  value: makeupPump?.vfdHz != null
                                      ? '${TelemetryFormat.numRu(makeupPump!.vfdHz)} Гц'
                                      : '—',
                                ),
                                _ParamRowData(
                                  label: 'Нагрузка ПН-1',
                                  value: hydraulic.makeupPumpLoadPct != null
                                      ? '${hydraulic.makeupPumpLoadPct!.toStringAsFixed(0)}%'
                                      : '—',
                                ),
                              ],
                            ),
                            _ParamCard(
                              title: 'Контроль утечек',
                              rows: [
                                _ParamRowData(
                                  label: 'Порог предупреждения',
                                  value: '${TelemetryFormat.numRu(config.maxMakeupFlowTH)} т/ч',
                                ),
                                _ParamRowData(
                                  label: 'Текущий расход',
                                  value: hydraulic.makeupFlowTH != null
                                      ? '${TelemetryFormat.numRu(hydraulic.makeupFlowTH)} т/ч'
                                      : '—',
                                  valueColor: hydraulic.isLeakExceeded ? red : null,
                                ),
                                _ParamRowData(
                                  label: 'Статус',
                                  value: hydraulic.makeupFlowTH == null
                                      ? 'Нет данных'
                                      : (hydraulic.isLeakExceeded
                                          ? 'Утечка (превышен порог)'
                                          : 'Норма'),
                                  valueColor: hydraulic.makeupFlowTH == null
                                      ? onSurface.withValues(alpha: 0.5)
                                      : (hydraulic.isLeakExceeded ? red : green),
                                ),
                              ],
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        _LeakStatusBanner(
                          key: const ValueKey('trend_leak_status_banner'),
                          hydraulic: hydraulic,
                        ),

                        const SizedBox(height: 20),

                        // ═════════════════════════════════════════════════════════════════
                        // 3. ТРЕНДЫ (2 синхронизированных главных графика + верификация + детальный)
                        // ═════════════════════════════════════════════════════════════════
                        LayoutBuilder(
                          builder: (ctx, c) {
                            final compactHeader = c.maxWidth < 620;
                            final seg = _buildRangeSegmentedControl(onSurface, isDark);
                            if (compactHeader) {
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  _SectionTitle(
                                    key: const ValueKey('trend_section_charts'),
                                    title: 'Тренды · $_rangeSubtitle',
                                  ),
                                  const SizedBox(height: 8),
                                  seg,
                                ],
                              );
                            }
                            return Row(
                              children: [
                                Expanded(
                                  child: _SectionTitle(
                                    key: const ValueKey('trend_section_charts'),
                                    title: 'Тренды · $_rangeSubtitle',
                                  ),
                                ),
                                SizedBox(width: 340, child: seg),
                              ],
                            );
                          },
                        ),
                        const SizedBox(height: 10),

                        if (_loading)
                          const _ChartStatusBox(
                            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                          )
                        else if (_error != null)
                          _ChartStatusBox(
                            child: Center(
                              child: Text(
                                _error!,
                                textAlign: TextAlign.center,
                                style: TextStyle(color: red, fontSize: 12.5),
                              ),
                            ),
                          )
                        else if (_samples.length < 2)
                          _ChartStatusBox(
                            child: Center(
                              child: Text(
                                'Недостаточно точек за выбранный период.\nЗапустите тренажёр сценариев или дождитесь новых пакетов датчиков.',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: onSurface.withValues(alpha: 0.62),
                                ),
                              ),
                            ),
                          )
                        else ...[
                          // Два синхронизированных главных графика: Температуры + Расход/Подпитка
                          _ResponsiveGrid(
                            columns: sideBySideCharts ? 2 : 1,
                            spacing: 12,
                            children: [
                              _DualTempChartCard(
                                key: const ValueKey('trend_dual_temp_chart'),
                                samples: _samples,
                                config: config,
                                scrubIndex: activeIdx,
                                onScrubChanged: (idx) => setState(() => _scrubIndex = idx),
                              ),
                              _SplitFlowChartCard(
                                key: const ValueKey('trend_dual_flow_chart'),
                                samples: _samples,
                                maxMakeupFlowTH: config.maxMakeupFlowTH,
                                scrubIndex: activeIdx,
                                onScrubChanged: (idx) => setState(() => _scrubIndex = idx),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),

                          // Математические строки верификации (точно под графиками как на референсе)
                          _MathVerificationStrip(
                            key: const ValueKey('trend_math_verification_strip'),
                            hydraulic: hydraulic,
                            tempCurve: tempCurve,
                            heatBalance: heatBalance,
                          ),
                          const SizedBox(height: 14),

                          // Детальный интерактивный график выбранного параметра / агрегата
                          _buildDetailChartCard(
                            context: context,
                            series: detailSeries,
                            activeIdx: activeIdx,
                            isDark: isDark,
                            onSurface: onSurface,
                            accent: accent,
                          ),
                        ],

                        const SizedBox(height: 20),

                        // ═════════════════════════════════════════════════════════════════
                        // 4. ЭЛЕКТРОЩИТ ГРЩ-0,4 кВ (Ввод 1, Ввод 2, Суммарно)
                        // ═════════════════════════════════════════════════════════════════
                        _SectionTitle(
                          key: const ValueKey('trend_section_electrical'),
                          title: 'Электрощит ГРЩ-0,4 кВ',
                        ),
                        const SizedBox(height: 10),
                        _ResponsiveGrid(
                          columns: threeCols,
                          spacing: 12,
                          children: [
                            _buildElectricalInputCard(
                              context,
                              electrical.input1,
                              key: const ValueKey('trend_grsh_input_1'),
                            ),
                            _buildElectricalInputCard(
                              context,
                              electrical.input2,
                              key: const ValueKey('trend_grsh_input_2'),
                            ),
                            _ParamCard(
                              key: const ValueKey('trend_grsh_total'),
                              title: 'Суммарно',
                              rows: [
                                _ParamRowData(
                                  label: 'Нагрузка',
                                  value: electrical.totalPowerKw != null
                                      ? '${TelemetryFormat.numRu(electrical.totalPowerKw, decimals: electrical.totalPowerKw! >= 100 ? 0 : 1)} кВт'
                                      : '—',
                                ),
                                _ParamRowData(
                                  label: 'Ток',
                                  value: electrical.totalCurrentA != null
                                      ? '${TelemetryFormat.numRu(electrical.totalCurrentA, decimals: electrical.totalCurrentA! >= 100 ? 0 : 1)} А'
                                      : '—',
                                ),
                                _ParamRowData(
                                  label: 'Частота сети',
                                  value: electrical.frequencyHz != null
                                      ? '${TelemetryFormat.numRu(electrical.frequencyHz, decimals: 1)} Гц'
                                      : '—',
                                ),
                                _ParamRowData(
                                  label: 'Коэффициент мощности',
                                  value: electrical.cosPhi != null
                                      ? 'cos φ ${TelemetryFormat.numRu(electrical.cosPhi, decimals: 2)}'
                                      : '—',
                                ),
                                if (curPanelTemp != null)
                                  _ParamRowData(
                                    label: 'Температура шкафа',
                                    value: '${TelemetryFormat.numRu(curPanelTemp)}°C',
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _formatPumpsFlow(List<UnitTelemetryModel> pumps) {
    if (pumps.isEmpty) return '—';
    final p1 = pumps.isNotEmpty ? pumps[0].flowM3H : null;
    final p2 = pumps.length > 1 ? pumps[1].flowM3H : null;
    if (p1 == null && p2 == null) return '—';
    if (pumps.length == 1) {
      return '${TelemetryFormat.numRu(p1)} м³/ч';
    }
    return '${TelemetryFormat.numRu(p1)} / ${TelemetryFormat.numRu(p2)} м³/ч';
  }

  String _formatDirectEfficiency(DirectHeatBalanceResult hb) {
    if (hb.runningBoilersAvgEfficiencyPct != null) {
      if (hb.directBalanceEfficiencyPct != null && hb.isBalanceAnomaly) {
        return '${TelemetryFormat.numRu(hb.runningBoilersAvgEfficiencyPct)}% (баланс >100%)';
      }
      return '${TelemetryFormat.numRu(hb.runningBoilersAvgEfficiencyPct)}%';
    }
    if (hb.directBalanceEfficiencyPct != null) {
      if (hb.isBalanceAnomaly) {
        return '>100% (проверить газ)';
      }
      return '${TelemetryFormat.numRu(hb.directBalanceEfficiencyPct)}%';
    }
    return '—';
  }

  Widget _buildElectricalInputCard(
    BuildContext context,
    ElectricalInputMetrics input, {
    Key? key,
  }) {
    final red = AppTheme.red(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final onSurface = Theme.of(context).colorScheme.onSurface;

    final badgeColor = input.isFault
        ? red
        : (input.isActiveLoad
            ? (input.statusLabel.contains('АВР') ? orange : green)
            : onSurface.withValues(alpha: 0.48));

    return _ParamCard(
      key: key,
      title: input.title,
      badge: input.statusLabel,
      badgeColor: badgeColor,
      rows: [
        _ParamRowData(
          label: 'Напряжение',
          value: input.voltageV != null
              ? '${TelemetryFormat.numRu(input.voltageV, decimals: 0)} В'
              : '—',
          valueColor: input.isFault ? red : null,
        ),
        _ParamRowData(
          label: 'Ток',
          value: input.currentA != null
              ? '${TelemetryFormat.numRu(input.currentA, decimals: input.currentA! >= 100 ? 0 : 1)} А'
              : '—',
        ),
        _ParamRowData(
          label: 'Мощность',
          value: input.powerKw != null
              ? '${TelemetryFormat.numRu(input.powerKw, decimals: input.powerKw! >= 100 ? 0 : 1)} кВт'
              : '—',
        ),
      ],
    );
  }

  Widget _buildRangeSegmentedControl(Color onSurface, bool isDark) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: onSurface.withValues(alpha: isDark ? 0.09 : 0.06),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          for (final item in _ranges)
            Expanded(
              child: GestureDetector(
                key: ValueKey('trend_range_${item.$1}'),
                onTap: () {
                  if (_range == item.$1) return;
                  HapticFeedback.selectionClick();
                  setState(() => _range = item.$1);
                  if (widget.initialSamples == null) {
                    _load();
                  }
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  height: 28,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: _range == item.$1
                        ? (isDark ? Colors.white.withValues(alpha: 0.16) : Colors.white)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(9),
                    boxShadow: _range == item.$1 && !isDark
                        ? [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.06),
                              blurRadius: 4,
                              offset: const Offset(0, 1),
                            ),
                          ]
                        : null,
                  ),
                  child: Text(
                    item.$2,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: _range == item.$1 ? FontWeight.w700 : FontWeight.w500,
                      color: _range == item.$1 ? onSurface : onSurface.withValues(alpha: 0.65),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildDetailChartCard({
    required BuildContext context,
    required List<_TrendSeries> series,
    required int? activeIdx,
    required bool isDark,
    required Color onSurface,
    required Color accent,
  }) {
    return _SurfaceCard(
      key: const ValueKey('trend_detail_chart_card'),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Детальный график контура · ${widget.title}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: onSurface,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final m in const [
                  ('temp', 'Температуры'),
                  ('power', 'Мощность'),
                  ('efficiency', 'КПД'),
                  ('pressure', 'Давление'),
                  ('flow', 'Расход / Подпитка'),
                  ('gas', 'Газ'),
                ]) ...[
                  GestureDetector(
                    key: ValueKey('trend_metric_${m.$1}'),
                    onTap: () {
                      HapticFeedback.selectionClick();
                      setState(() => _metric = m.$1);
                    },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 140),
                      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                      decoration: BoxDecoration(
                        color: _metric == m.$1
                            ? accent.withValues(alpha: isDark ? 0.25 : 0.14)
                            : onSurface.withValues(alpha: isDark ? 0.07 : 0.05),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: _metric == m.$1
                              ? accent.withValues(alpha: 0.5)
                              : Colors.transparent,
                        ),
                      ),
                      child: Text(
                        m.$2,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: _metric == m.$1 ? FontWeight.w700 : FontWeight.w500,
                          color: _metric == m.$1
                              ? (isDark ? Colors.white : accent)
                              : onSurface.withValues(alpha: 0.78),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
              ],
            ),
          ),
          const SizedBox(height: 10),
          if (activeIdx != null)
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final s in series)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: s.color.withValues(alpha: isDark ? 0.16 : 0.10),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(color: s.color, shape: BoxShape.circle),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            '${s.label}: ',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: onSurface.withValues(alpha: 0.75),
                            ),
                          ),
                        ),
                        Text(
                          '${TelemetryFormat.numRu(s.values[activeIdx], decimals: 1)} ${s.unit}',
                          style: TextStyle(
                            fontSize: 12.2,
                            fontWeight: FontWeight.w800,
                            color: s.color,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          const SizedBox(height: 10),
          SizedBox(
            height: 200,
            child: LayoutBuilder(
              builder: (ctx, box) {
                void updateScrub(double dx) {
                  const leftPad = 42.0;
                  final plotW = math.max(1.0, box.maxWidth - leftPad - 10);
                  final t = ((dx - leftPad) / plotW).clamp(0.0, 1.0);
                  final idx = (t * (_samples.length - 1)).round();
                  if (idx != _scrubIndex) {
                    setState(() => _scrubIndex = idx);
                  }
                }

                return MouseRegion(
                  onHover: (e) => updateScrub(e.localPosition.dx),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapDown: (d) => updateScrub(d.localPosition.dx),
                    onHorizontalDragUpdate: (d) => updateScrub(d.localPosition.dx),
                    child: CustomPaint(
                      size: Size(box.maxWidth, box.maxHeight),
                      painter: _IosTrendChartPainter(
                        series: series,
                        timestamps: _samples.map((e) => e.recordedAt).toList(),
                        scrubIndex: activeIdx,
                        isDark: isDark,
                        onSurface: onSurface,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// КАРТОЧКИ И ВЁРСТКА ДАШБОРДА
// ═════════════════════════════════════════════════════════════════════════════

class _SectionTitle extends StatelessWidget {
  final String title;
  const _SectionTitle({super.key, required this.title});

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Text(
      title,
      style: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.2,
        color: onSurface.withValues(alpha: 0.9),
      ),
    );
  }
}

class _SurfaceCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;

  const _SurfaceCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(14),
  });

  @override
  Widget build(BuildContext context) {
    return IosGlassCard(
      padding: padding,
      borderRadius: AppTheme.cardCornerRadius,
      child: child,
    );
  }
}

class _ChartStatusBox extends StatelessWidget {
  final Widget child;
  const _ChartStatusBox({required this.child});

  @override
  Widget build(BuildContext context) {
    return _SurfaceCard(
      child: SizedBox(height: 170, child: child),
    );
  }
}

class _ParamRowData {
  final String label;
  final String value;
  final Color? valueColor;

  const _ParamRowData({
    required this.label,
    required this.value,
    this.valueColor,
  });
}

class _ParamCard extends StatelessWidget {
  final String title;
  final String? badge;
  final Color? badgeColor;
  final List<_ParamRowData> rows;

  const _ParamCard({
    super.key,
    required this.title,
    this.badge,
    this.badgeColor,
    required this.rows,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return _SurfaceCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: onSurface,
                    letterSpacing: -0.15,
                  ),
                ),
              ),
              if (badge != null) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: (badgeColor ?? onSurface).withValues(alpha: isDark ? 0.2 : 0.11),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    badge!,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: badgeColor ?? onSurface,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          for (int i = 0; i < rows.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                color: onSurface.withValues(alpha: isDark ? 0.08 : 0.06),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 7),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Expanded(
                    child: Text(
                      rows[i].label,
                      style: TextStyle(
                        fontSize: 12,
                        color: onSurface.withValues(alpha: 0.64),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      rows[i].value,
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        fontSize: 12.6,
                        fontWeight: FontWeight.w800,
                        color: rows[i].valueColor ?? onSurface,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Адаптивная сетка с выравниванием карточек в строках без overflow.
class _ResponsiveGrid extends StatelessWidget {
  final int columns;
  final double spacing;
  final List<Widget> children;

  const _ResponsiveGrid({
    required this.columns,
    required this.spacing,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    if (columns <= 1) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (int i = 0; i < children.length; i++) ...[
            if (i > 0) SizedBox(height: spacing),
            children[i],
          ],
        ],
      );
    }

    final rows = <Widget>[];
    for (int i = 0; i < children.length; i += columns) {
      final rowChildren = <Widget>[];
      for (int c = 0; c < columns; c++) {
        if (c > 0) rowChildren.add(SizedBox(width: spacing));
        final idx = i + c;
        if (idx < children.length) {
          rowChildren.add(Expanded(child: children[idx]));
        } else {
          rowChildren.add(const Expanded(child: SizedBox.shrink()));
        }
      }
      if (i > 0) rows.add(SizedBox(height: spacing));
      rows.add(
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: rowChildren,
          ),
        ),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows);
  }
}

class _LeakStatusBanner extends StatelessWidget {
  final HydraulicBalanceResult hydraulic;
  const _LeakStatusBanner({super.key, required this.hydraulic});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final green = AppTheme.green(context);
    final red = AppTheme.red(context);

    final bool noData = hydraulic.makeupFlowTH == null;
    final Color pillColor = noData
        ? onSurface.withValues(alpha: 0.5)
        : (hydraulic.isLeakExceeded ? red : green);

    final String pillText = noData
        ? 'Нет данных расходомера подпитки'
        : (hydraulic.isLeakExceeded
            ? 'Авария подпитки (${TelemetryFormat.numRu(hydraulic.makeupFlowTH)} > ${TelemetryFormat.numRu(hydraulic.maxMakeupFlowTH)} т/ч): утечка на трассе'
            : 'Штатный режим: утечки трассы восполняются');

    return Wrap(
      spacing: 10,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: pillColor.withValues(alpha: isDark ? 0.22 : 0.13),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: pillColor.withValues(alpha: 0.35)),
          ),
          child: Text(
            pillText,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: pillColor,
            ),
          ),
        ),
        Text(
          'При невосполнении утечек котельная обязана остановиться',
          style: TextStyle(
            fontSize: 11.5,
            color: onSurface.withValues(alpha: 0.56),
          ),
        ),
      ],
    );
  }
}

class _MathVerificationStrip extends StatelessWidget {
  final HydraulicBalanceResult hydraulic;
  final TempCurveDeviationResult tempCurve;
  final DirectHeatBalanceResult heatBalance;

  const _MathVerificationStrip({
    super.key,
    required this.hydraulic,
    required this.tempCurve,
    required this.heatBalance,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final red = AppTheme.red(context);
    final orange = AppTheme.orange(context);

    final balanceLine = BoilerThermalMath.formatHydraulicBalanceLine(hydraulic);
    final curveLine = BoilerThermalMath.formatTempCurveLine(tempCurve);

    String? heatLine;
    if (heatBalance.networkThermalOutputGcalH != null ||
        heatBalance.gasHeatInputGcalH != null) {
      final parts = <String>[];
      if (heatBalance.networkThermalOutputGcalH != null) {
        parts.add(
          'Q = G·ΔT/1000 = ${TelemetryFormat.numRu(heatBalance.networkThermalOutputGcalH, decimals: 2)} Гкал/ч',
        );
      }
      if (heatBalance.gasHeatInputGcalH != null) {
        parts.add(
          'приход с газом ${TelemetryFormat.numRu(heatBalance.gasHeatInputGcalH, decimals: 2)} Гкал/ч (Qнр = 8000 ккал/м³)',
        );
      }
      if (heatBalance.directBalanceEfficiencyPct != null) {
        final effTxt = heatBalance.isBalanceAnomaly
            ? '>100% (проверить расходомер газа)'
            : '${TelemetryFormat.numRu(heatBalance.directBalanceEfficiencyPct)}%';
        parts.add('КПД по балансу $effTxt');
      }
      heatLine = 'Тепловой баланс: ${parts.join(' · ')}';
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            balanceLine,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: hydraulic.isMeteringDiscrepancy ? FontWeight.w700 : FontWeight.w500,
              color: hydraulic.isMeteringDiscrepancy
                  ? orange
                  : onSurface.withValues(alpha: 0.72),
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 3),
          Text(
            curveLine,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: tempCurve.isExceedingLimit ? FontWeight.w700 : FontWeight.w500,
              color: tempCurve.isExceedingLimit
                  ? red
                  : onSurface.withValues(alpha: 0.72),
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          if (heatLine != null) ...[
            const SizedBox(height: 3),
            Text(
              heatLine,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: heatBalance.isBalanceAnomaly ? FontWeight.w700 : FontWeight.w500,
                color: heatBalance.isBalanceAnomaly
                    ? orange
                    : onSurface.withValues(alpha: 0.64),
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// ГРАФИК 1: ТЕМПЕРАТУРА ТЕПЛОНОСИТЕЛЯ И НАРУЖНОГО ВОЗДУХА (°C)
// ═════════════════════════════════════════════════════════════════════════════

class _DualTempChartCard extends StatelessWidget {
  final List<BoilerTelemetrySampleModel> samples;
  final BoilerTelemetryConfigModel config;
  final int? scrubIndex;
  final ValueChanged<int> onScrubChanged;

  const _DualTempChartCard({
    super.key,
    required this.samples,
    required this.config,
    required this.scrubIndex,
    required this.onScrubChanged,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    const supplyColor = Color(0xFFDC4C2E);
    const returnColor = Color(0xFF2575C0);
    final outdoorColor = isDark ? const Color(0xFFCBD5E1) : const Color(0xFF334155);
    const targetColor = Color(0xFF0D9488);

    final series = <_TrendSeries>[
      _TrendSeries(
        label: 'Подача',
        unit: '°C',
        color: supplyColor,
        values: samples.map((s) => s.supplyTempC).toList(),
      ),
      _TrendSeries(
        label: 'Обратка',
        unit: '°C',
        color: returnColor,
        values: samples.map((s) => s.returnTempC).toList(),
      ),
      _TrendSeries(
        label: 'Наружный воздух',
        unit: '°C',
        color: outdoorColor,
        dashed: true,
        signedLabel: true,
        values: samples.map((s) => s.outdoorTempC).toList(),
      ),
      _TrendSeries(
        label: 'График ${config.tempCurveLabel}',
        unit: '°C',
        color: targetColor,
        dashed: true,
        showRightCallout: false,
        values: samples.map((s) {
          if (s.supplyTempTargetC != null) return s.supplyTempTargetC;
          return BoilerThermalMath.computeTargetTemperatures(
            s.outdoorTempC,
            curveCode: config.tempCurveCode,
          ).$1;
        }).toList(),
      ),
    ];

    return _SurfaceCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Температура теплоносителя и наружного воздуха, °C',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w800,
              color: onSurface,
              letterSpacing: -0.15,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              _LegendItem(color: supplyColor, label: 'Подача'),
              _LegendItem(color: returnColor, label: 'Обратка'),
              _LegendItem(color: outdoorColor, label: 'Наружный воздух', dashed: true),
              _LegendItem(color: targetColor, label: 'График ${config.tempCurveLabel}', dashed: true),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 245,
            child: LayoutBuilder(
              builder: (ctx, box) {
                void handleX(double dx) {
                  const leftPad = 36.0;
                  const rightPad = 64.0;
                  final plotW = math.max(1.0, box.maxWidth - leftPad - rightPad);
                  final t = ((dx - leftPad) / plotW).clamp(0.0, 1.0);
                  final idx = (t * (samples.length - 1)).round();
                  if (idx != scrubIndex) onScrubChanged(idx);
                }

                return MouseRegion(
                  onHover: (e) => handleX(e.localPosition.dx),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapDown: (d) => handleX(d.localPosition.dx),
                    onHorizontalDragUpdate: (d) => handleX(d.localPosition.dx),
                    child: CustomPaint(
                      size: Size(box.maxWidth, box.maxHeight),
                      painter: _RightAnnotatedChartPainter(
                        series: series,
                        timestamps: samples.map((e) => e.recordedAt).toList(),
                        scrubIndex: scrubIndex,
                        isDark: isDark,
                        onSurface: onSurface,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// ГРАФИК 2: РАСХОД ТЕПЛОНОСИТЕЛЯ + ОТДЕЛЬНАЯ ШКАЛА ПОДПИТКИ (т/ч)
// ═════════════════════════════════════════════════════════════════════════════

class _SplitFlowChartCard extends StatelessWidget {
  final List<BoilerTelemetrySampleModel> samples;
  final double maxMakeupFlowTH;
  final int? scrubIndex;
  final ValueChanged<int> onScrubChanged;

  const _SplitFlowChartCard({
    super.key,
    required this.samples,
    required this.maxMakeupFlowTH,
    required this.scrubIndex,
    required this.onScrubChanged,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    const supplyColor = Color(0xFFDC4C2E);
    const returnColor = Color(0xFF0D9488);
    const makeupColor = Color(0xFF10B981);
    final dangerColor = AppTheme.red(context);

    final supplyVals = samples.map((s) => s.supplyFlowTH).toList();
    final returnVals = samples.map((s) => s.returnFlowTH).toList();
    final makeupVals = samples.map((s) {
      if (s.makeupFlowTH != null) return s.makeupFlowTH;
      if (s.supplyFlowTH != null && s.returnFlowTH != null) {
        return math.max(0.0, s.supplyFlowTH! - s.returnFlowTH!);
      }
      return null;
    }).toList();

    return _SurfaceCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Расход теплоносителя, т/ч',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w800,
              color: onSurface,
              letterSpacing: -0.15,
            ),
          ),
          const SizedBox(height: 6),
          const Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              _LegendItem(color: supplyColor, label: 'Подача'),
              _LegendItem(color: returnColor, label: 'Обратка'),
              _LegendItem(color: makeupColor, label: 'Подпитка'),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 245,
            child: LayoutBuilder(
              builder: (ctx, box) {
                void handleX(double dx) {
                  const leftPad = 38.0;
                  const rightPad = 72.0;
                  final plotW = math.max(1.0, box.maxWidth - leftPad - rightPad);
                  final t = ((dx - leftPad) / plotW).clamp(0.0, 1.0);
                  final idx = (t * (samples.length - 1)).round();
                  if (idx != scrubIndex) onScrubChanged(idx);
                }

                return MouseRegion(
                  onHover: (e) => handleX(e.localPosition.dx),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapDown: (d) => handleX(d.localPosition.dx),
                    onHorizontalDragUpdate: (d) => handleX(d.localPosition.dx),
                    child: CustomPaint(
                      size: Size(box.maxWidth, box.maxHeight),
                      painter: _SplitFlowChartPainter(
                        supplyValues: supplyVals,
                        returnValues: returnVals,
                        makeupValues: makeupVals,
                        maxMakeupThreshold: maxMakeupFlowTH,
                        timestamps: samples.map((e) => e.recordedAt).toList(),
                        scrubIndex: scrubIndex,
                        isDark: isDark,
                        onSurface: onSurface,
                        supplyColor: supplyColor,
                        returnColor: returnColor,
                        makeupColor: makeupColor,
                        dangerColor: dangerColor,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _LegendItem extends StatelessWidget {
  final Color color;
  final String label;
  final bool dashed;

  const _LegendItem({
    required this.color,
    required this.label,
    this.dashed = false,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!dashed)
          Container(
            width: 14,
            height: 2.2,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(2),
            ),
          )
        else
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(width: 5, height: 2, color: color),
              const SizedBox(width: 2),
              Container(width: 5, height: 2, color: color),
            ],
          ),
        const SizedBox(width: 5),
        Text(
          label,
          style: TextStyle(
            fontSize: 11,
            color: onSurface.withValues(alpha: 0.7),
          ),
        ),
      ],
    );
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// CUSTOM PAINTERS (0 внешних зависимостей)
// ═════════════════════════════════════════════════════════════════════════════

class _TrendSeries {
  final String label;
  final String unit;
  final Color color;
  final List<double?> values;
  final bool dashed;
  final bool signedLabel;
  final bool showRightCallout;

  const _TrendSeries({
    required this.label,
    required this.unit,
    required this.color,
    required this.values,
    this.dashed = false,
    this.signedLabel = false,
    this.showRightCallout = true,
  });
}

void _drawDashedPath(Canvas canvas, Path path, Paint paint, {double dash = 5, double gap = 4}) {
  for (final metric in path.computeMetrics()) {
    double d = 0;
    while (d < metric.length) {
      canvas.drawPath(metric.extractPath(d, math.min(metric.length, d + dash)), paint);
      d += dash + gap;
    }
  }
}

void _drawTimeAxis({
  required Canvas canvas,
  required List<DateTime> timestamps,
  required double leftPad,
  required double plotW,
  required double yBaseline,
  required Color onSurface,
}) {
  final n = timestamps.length;
  if (n < 2) return;
  final tickCount = n >= 6 ? 5 : n;
  final indices = <int>{};
  for (int i = 0; i < tickCount; i++) {
    indices.add(((i / (tickCount - 1)) * (n - 1)).round());
  }
  for (final idx in indices) {
    final t = timestamps[idx].toLocal();
    final label = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    final tp = TextPainter(
      text: TextSpan(
        text: label,
        style: TextStyle(
          fontSize: 10,
          color: onSurface.withValues(alpha: 0.52),
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final cx = leftPad + plotW * (idx / (n - 1));
    final x = (cx - tp.width / 2).clamp(leftPad, leftPad + plotW - tp.width);
    tp.paint(canvas, Offset(x, yBaseline));
  }
}

/// Разводит правые подписи по вертикали, чтобы значения никогда не налезали друг на друга.
void _paintRightAnnotations({
  required Canvas canvas,
  required List<({double y, String text, Color color})> items,
  required double xLeft,
  required double minY,
  required double maxY,
}) {
  if (items.isEmpty) return;
  final sorted = List.of(items)..sort((a, b) => a.y.compareTo(b.y));
  const minGap = 14.0;
  final adjustedY = <double>[];
  for (int i = 0; i < sorted.length; i++) {
    double y = sorted[i].y.clamp(minY + 6, maxY - 6);
    if (i > 0 && y - adjustedY[i - 1] < minGap) {
      y = adjustedY[i - 1] + minGap;
    }
    adjustedY.add(y);
  }
  // Если нижняя вышла за границу — сдвигаем вверх
  if (adjustedY.last > maxY - 4) {
    final shift = adjustedY.last - (maxY - 4);
    for (int i = 0; i < adjustedY.length; i++) {
      adjustedY[i] = math.max(minY + 4, adjustedY[i] - shift);
    }
  }

  for (int i = 0; i < sorted.length; i++) {
    final item = sorted[i];
    final tp = TextPainter(
      text: TextSpan(
        text: item.text,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
          color: item.color,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(xLeft, adjustedY[i] - tp.height / 2));
  }
}

/// График с правыми живыми подписями (используется для Температур: Подача / Обратка / Наружный воздух).
class _RightAnnotatedChartPainter extends CustomPainter {
  final List<_TrendSeries> series;
  final List<DateTime> timestamps;
  final int? scrubIndex;
  final bool isDark;
  final Color onSurface;

  const _RightAnnotatedChartPainter({
    required this.series,
    required this.timestamps,
    required this.scrubIndex,
    required this.isDark,
    required this.onSurface,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final allVals = <double>[];
    for (final s in series) {
      for (final v in s.values) {
        if (v != null && v.isFinite) allVals.add(v);
      }
    }
    if (allVals.isEmpty || timestamps.length < 2) return;

    double rawMin = allVals.reduce(math.min);
    double rawMax = allVals.reduce(math.max);
    // Красивые шаги оси Y (по 5 или 10°C)
    final span = math.max(10.0, rawMax - rawMin);
    final step = span > 50 ? 10.0 : (span > 20 ? 10.0 : 5.0);
    double minV = (rawMin / step).floor() * step;
    double maxV = (rawMax / step).ceil() * step;
    if ((maxV - minV) < step) {
      minV -= step;
      maxV += step;
    }

    const leftPad = 36.0;
    const rightPad = 64.0;
    const topPad = 10.0;
    const bottomPad = 24.0;
    final plotW = size.width - leftPad - rightPad;
    final plotH = size.height - topPad - bottomPad;
    if (plotW <= 12 || plotH <= 12) return;

    final n = timestamps.length;
    double xAt(int i) => leftPad + plotW * (i / (n - 1));
    double yAt(double v) => topPad + plotH * (1.0 - (v - minV) / (maxV - minV));

    // Сетка и подписи оси Y
    final gridPaint = Paint()
      ..color = onSurface.withValues(alpha: isDark ? 0.10 : 0.08)
      ..strokeWidth = 0.8;
    const rows = 5;
    for (int r = 0; r <= rows; r++) {
      final y = topPad + plotH * (r / rows);
      canvas.drawLine(Offset(leftPad, y), Offset(leftPad + plotW, y), gridPaint);
      final val = maxV - (maxV - minV) * (r / rows);
      final tp = TextPainter(
        text: TextSpan(
          text: val.round().toString(),
          style: TextStyle(
            fontSize: 10,
            color: onSurface.withValues(alpha: 0.52),
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(leftPad - tp.width - 6, y - tp.height / 2));
    }

    _drawTimeAxis(
      canvas: canvas,
      timestamps: timestamps,
      leftPad: leftPad,
      plotW: plotW,
      yBaseline: size.height - bottomPad + 6,
      onSurface: onSurface,
    );

    final activeIdx = (scrubIndex != null && scrubIndex! >= 0 && scrubIndex! < n)
        ? scrubIndex!
        : n - 1;

    final rightItems = <({double y, String text, Color color})>[];

    // Отрисовка кривых
    for (final s in series) {
      final path = Path();
      bool started = false;
      for (int i = 0; i < n; i++) {
        final v = s.values[i];
        if (v == null || !v.isFinite) continue;
        final x = xAt(i);
        final y = yAt(v);
        if (!started) {
          path.moveTo(x, y);
          started = true;
        } else {
          path.lineTo(x, y);
        }
      }
      if (!started) continue;

      final linePaint = Paint()
        ..color = s.color.withValues(alpha: s.showRightCallout ? 1.0 : 0.55)
        ..style = PaintingStyle.stroke
        ..strokeWidth = s.dashed ? (s.showRightCallout ? 1.7 : 1.3) : 2.2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;

      if (!s.dashed) {
        canvas.drawPath(path, linePaint);
      } else {
        _drawDashedPath(canvas, path, linePaint);
      }

      // Точка на правом краю + подпись значения
      if (s.showRightCallout) {
        final vActive = s.values[activeIdx];
        final vEnd = s.values[n - 1];
        if (vEnd != null && vEnd.isFinite) {
          final endY = yAt(vEnd);
          canvas.drawCircle(Offset(xAt(n - 1), endY), 3.0, Paint()..color = s.color);
        }
        if (vActive != null && vActive.isFinite) {
          final txt = s.signedLabel
              ? TelemetryFormat.signedTemp(vActive)
              : '${TelemetryFormat.numRu(vActive)}${s.unit}';
          rightItems.add((y: yAt(vActive), text: txt, color: s.color));
        }
      }
    }

    // Вертикальный скраббер
    if (scrubIndex != null && scrubIndex! >= 0 && scrubIndex! < n) {
      final sx = xAt(scrubIndex!);
      canvas.drawLine(
        Offset(sx, topPad),
        Offset(sx, topPad + plotH),
        Paint()
          ..color = onSurface.withValues(alpha: 0.30)
          ..strokeWidth = 1.1,
      );
      for (final s in series) {
        if (!s.showRightCallout) continue;
        final v = s.values[scrubIndex!];
        if (v == null || !v.isFinite) continue;
        final sy = yAt(v);
        canvas.drawCircle(Offset(sx, sy), 4.8, Paint()..color = Colors.white);
        canvas.drawCircle(Offset(sx, sy), 3.4, Paint()..color = s.color);
      }
    }

    _paintRightAnnotations(
      canvas: canvas,
      items: rightItems,
      xLeft: leftPad + plotW + 8,
      minY: topPad,
      maxY: topPad + plotH,
    );
  }

  @override
  bool shouldRepaint(covariant _RightAnnotatedChartPainter oldDelegate) =>
      oldDelegate.series != series ||
      oldDelegate.scrubIndex != scrubIndex ||
      oldDelegate.isDark != isDark;
}

/// Двухшкальный график расхода:
/// - верхняя зона: Подача и Обратка (т/ч);
/// - нижняя зона: Подпитка (т/ч) со своей шкалой и пунктирной линией порога утечки.
class _SplitFlowChartPainter extends CustomPainter {
  final List<double?> supplyValues;
  final List<double?> returnValues;
  final List<double?> makeupValues;
  final double maxMakeupThreshold;
  final List<DateTime> timestamps;
  final int? scrubIndex;
  final bool isDark;
  final Color onSurface;
  final Color supplyColor;
  final Color returnColor;
  final Color makeupColor;
  final Color dangerColor;

  const _SplitFlowChartPainter({
    required this.supplyValues,
    required this.returnValues,
    required this.makeupValues,
    required this.maxMakeupThreshold,
    required this.timestamps,
    required this.scrubIndex,
    required this.isDark,
    required this.onSurface,
    required this.supplyColor,
    required this.returnColor,
    required this.makeupColor,
    required this.dangerColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final n = timestamps.length;
    if (n < 2) return;

    const leftPad = 38.0;
    const rightPad = 72.0;
    const topPad = 8.0;
    const midGap = 28.0;
    const bottomPad = 24.0;

    final plotW = size.width - leftPad - rightPad;
    final usableH = size.height - topPad - midGap - bottomPad;
    if (plotW <= 12 || usableH <= 40) return;

    final upperH = usableH * 0.58;
    final lowerTop = topPad + upperH + midGap;
    final lowerH = usableH * 0.42;

    double xAt(int i) => leftPad + plotW * (i / (n - 1));
    final activeIdx = (scrubIndex != null && scrubIndex! >= 0 && scrubIndex! < n)
        ? scrubIndex!
        : n - 1;

    final gridPaint = Paint()
      ..color = onSurface.withValues(alpha: isDark ? 0.10 : 0.08)
      ..strokeWidth = 0.8;

    // ─── ВЕРХНЯЯ ПАНЕЛЬ: ПОДАЧА И ОБРАТКА ───
    final topVals = <double>[
      for (final v in supplyValues)
        if (v != null && v.isFinite) v,
      for (final v in returnValues)
        if (v != null && v.isFinite) v,
    ];
    if (topVals.isNotEmpty) {
      double minT = topVals.reduce(math.min);
      double maxT = topVals.reduce(math.max);
      final pad = math.max(4.0, (maxT - minT) * 0.35);
      minT = ((minT - pad) / 5.0).floor() * 5.0;
      maxT = ((maxT + pad) / 5.0).ceil() * 5.0;
      if (maxT - minT < 10.0) {
        minT = math.max(0.0, minT - 5.0);
        maxT += 5.0;
      }
      double yTop(double v) => topPad + upperH * (1.0 - (v - minT) / (maxT - minT));

      const topRows = 4;
      for (int r = 0; r <= topRows; r++) {
        final y = topPad + upperH * (r / topRows);
        canvas.drawLine(Offset(leftPad, y), Offset(leftPad + plotW, y), gridPaint);
        final val = maxT - (maxT - minT) * (r / topRows);
        final tp = TextPainter(
          text: TextSpan(
            text: val.round().toString(),
            style: TextStyle(
              fontSize: 10,
              color: onSurface.withValues(alpha: 0.52),
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, Offset(leftPad - tp.width - 6, y - tp.height / 2));
      }

      void drawTopCurve(List<double?> vals, Color color) {
        final path = Path();
        bool started = false;
        for (int i = 0; i < n; i++) {
          final v = vals[i];
          if (v == null || !v.isFinite) continue;
          final pt = Offset(xAt(i), yTop(v));
          if (!started) {
            path.moveTo(pt.dx, pt.dy);
            started = true;
          } else {
            path.lineTo(pt.dx, pt.dy);
          }
        }
        if (!started) return;
        canvas.drawPath(
          path,
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.0
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round,
        );
        final lastV = vals[n - 1];
        if (lastV != null && lastV.isFinite) {
          canvas.drawCircle(Offset(xAt(n - 1), yTop(lastV)), 2.8, Paint()..color = color);
        }
      }

      drawTopCurve(supplyValues, supplyColor);
      drawTopCurve(returnValues, returnColor);

      final topRight = <({double y, String text, Color color})>[];
      final sAct = supplyValues[activeIdx];
      final rAct = returnValues[activeIdx];
      if (sAct != null && sAct.isFinite) {
        topRight.add((y: yTop(sAct), text: '${TelemetryFormat.numRu(sAct)} т/ч', color: supplyColor));
      }
      if (rAct != null && rAct.isFinite) {
        topRight.add((y: yTop(rAct), text: '${TelemetryFormat.numRu(rAct)} т/ч', color: returnColor));
      }
      _paintRightAnnotations(
        canvas: canvas,
        items: topRight,
        xLeft: leftPad + plotW + 7,
        minY: topPad,
        maxY: topPad + upperH,
      );

      if (scrubIndex != null && scrubIndex! >= 0 && scrubIndex! < n) {
        final sx = xAt(scrubIndex!);
        canvas.drawLine(
          Offset(sx, topPad),
          Offset(sx, topPad + upperH),
          Paint()
            ..color = onSurface.withValues(alpha: 0.30)
            ..strokeWidth = 1.1,
        );
        if (sAct != null && sAct.isFinite) {
          canvas.drawCircle(Offset(sx, yTop(sAct)), 4.5, Paint()..color = Colors.white);
          canvas.drawCircle(Offset(sx, yTop(sAct)), 3.2, Paint()..color = supplyColor);
        }
        if (rAct != null && rAct.isFinite) {
          canvas.drawCircle(Offset(sx, yTop(rAct)), 4.5, Paint()..color = Colors.white);
          canvas.drawCircle(Offset(sx, yTop(rAct)), 3.2, Paint()..color = returnColor);
        }
      }
    }

    // ─── ЗАГОЛОВОК НИЖНЕЙ ШКАЛЫ ПОДПИТКИ ───
    final subTitle = TextPainter(
      text: TextSpan(
        children: [
          TextSpan(
            text: 'Подпитка, т/ч  ',
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              color: onSurface.withValues(alpha: 0.85),
            ),
          ),
          TextSpan(
            text: 'своя шкала · пунктир — порог ${TelemetryFormat.numRu(maxMakeupThreshold)} т/ч',
            style: TextStyle(
              fontSize: 10,
              color: onSurface.withValues(alpha: 0.55),
            ),
          ),
        ],
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: plotW + rightPad);
    subTitle.paint(canvas, Offset(leftPad, topPad + upperH + 10));

    // ─── НИЖНЯЯ ПАНЕЛЬ: ПОДПИТКА + ПОРОГ УТЕЧКИ ───
    final mkVals = <double>[
      for (final v in makeupValues)
        if (v != null && v.isFinite) v,
    ];
    final maxMkVal = mkVals.isNotEmpty ? mkVals.reduce(math.max) : 0.0;
    final double maxM = math.max(
      maxMakeupThreshold * 1.4,
      math.max(maxMkVal * 1.25, 2.0),
    );
    final double niceMaxM = (maxM / 2.0).ceil() * 2.0;
    double yBot(double v) => lowerTop + lowerH * (1.0 - (v.clamp(0.0, niceMaxM)) / niceMaxM);

    const botRows = 2;
    for (int r = 0; r <= botRows; r++) {
      final y = lowerTop + lowerH * (r / botRows);
      canvas.drawLine(Offset(leftPad, y), Offset(leftPad + plotW, y), gridPaint);
      final val = niceMaxM - niceMaxM * (r / botRows);
      final tp = TextPainter(
        text: TextSpan(
          text: val == val.roundToDouble() ? val.round().toString() : TelemetryFormat.numRu(val),
          style: TextStyle(
            fontSize: 10,
            color: onSurface.withValues(alpha: 0.52),
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(leftPad - tp.width - 6, y - tp.height / 2));
    }

    // Пунктирная горизонтальная линия порога утечки
    final yThresh = yBot(maxMakeupThreshold);
    final threshPath = Path()
      ..moveTo(leftPad, yThresh)
      ..lineTo(leftPad + plotW, yThresh);
    _drawDashedPath(
      canvas,
      threshPath,
      Paint()
        ..color = (maxMkVal > maxMakeupThreshold ? dangerColor : onSurface).withValues(alpha: 0.45)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
      dash: 4,
      gap: 4,
    );

    if (mkVals.isNotEmpty) {
      final mkAct = makeupValues[activeIdx];
      final lineColor =
          (mkAct != null && mkAct > maxMakeupThreshold) ? dangerColor : makeupColor;

      final path = Path();
      final fillPath = Path();
      bool started = false;
      double firstX = leftPad;
      double lastX = leftPad;

      for (int i = 0; i < n; i++) {
        final v = makeupValues[i];
        if (v == null || !v.isFinite) continue;
        final x = xAt(i);
        final y = yBot(v);
        if (!started) {
          path.moveTo(x, y);
          fillPath.moveTo(x, lowerTop + lowerH);
          fillPath.lineTo(x, y);
          firstX = x;
          started = true;
        } else {
          path.lineTo(x, y);
          fillPath.lineTo(x, y);
        }
        lastX = x;
      }

      if (started) {
        fillPath.lineTo(lastX, lowerTop + lowerH);
        fillPath.lineTo(firstX, lowerTop + lowerH);
        fillPath.close();
        canvas.drawPath(
          fillPath,
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                lineColor.withValues(alpha: isDark ? 0.25 : 0.16),
                lineColor.withValues(alpha: 0.0),
              ],
            ).createShader(Rect.fromLTWH(leftPad, lowerTop, plotW, lowerH)),
        );
        canvas.drawPath(
          path,
          Paint()
            ..color = lineColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.0
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round,
        );
        final lastMk = makeupValues[n - 1];
        if (lastMk != null && lastMk.isFinite) {
          canvas.drawCircle(Offset(xAt(n - 1), yBot(lastMk)), 2.8, Paint()..color = lineColor);
        }
      }

      if (mkAct != null && mkAct.isFinite) {
        _paintRightAnnotations(
          canvas: canvas,
          items: [
            (
              y: yBot(mkAct),
              text: '${TelemetryFormat.numRu(mkAct)} т/ч',
              color: lineColor,
            ),
          ],
          xLeft: leftPad + plotW + 7,
          minY: lowerTop,
          maxY: lowerTop + lowerH,
        );

        if (scrubIndex != null && scrubIndex! >= 0 && scrubIndex! < n) {
          final sx = xAt(scrubIndex!);
          canvas.drawLine(
            Offset(sx, lowerTop),
            Offset(sx, lowerTop + lowerH),
            Paint()
              ..color = onSurface.withValues(alpha: 0.30)
              ..strokeWidth = 1.1,
          );
          canvas.drawCircle(Offset(sx, yBot(mkAct)), 4.5, Paint()..color = Colors.white);
          canvas.drawCircle(Offset(sx, yBot(mkAct)), 3.2, Paint()..color = lineColor);
        }
      }
    }

    _drawTimeAxis(
      canvas: canvas,
      timestamps: timestamps,
      leftPad: leftPad,
      plotW: plotW,
      yBaseline: size.height - bottomPad + 6,
      onSurface: onSurface,
    );
  }

  @override
  bool shouldRepaint(covariant _SplitFlowChartPainter oldDelegate) =>
      oldDelegate.supplyValues != supplyValues ||
      oldDelegate.returnValues != returnValues ||
      oldDelegate.makeupValues != makeupValues ||
      oldDelegate.scrubIndex != scrubIndex ||
      oldDelegate.isDark != isDark;
}

class _IosTrendChartPainter extends CustomPainter {
  final List<_TrendSeries> series;
  final List<DateTime> timestamps;
  final int? scrubIndex;
  final bool isDark;
  final Color onSurface;

  const _IosTrendChartPainter({
    required this.series,
    required this.timestamps,
    required this.scrubIndex,
    required this.isDark,
    required this.onSurface,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final allVals = <double>[];
    for (final s in series) {
      for (final v in s.values) {
        if (v != null && v.isFinite) allVals.add(v);
      }
    }
    if (allVals.isEmpty || timestamps.length < 2) return;

    double minV = allVals.reduce(math.min);
    double maxV = allVals.reduce(math.max);
    if ((maxV - minV).abs() < 1e-3) {
      minV -= 2.0;
      maxV += 2.0;
    } else {
      final pad = (maxV - minV) * 0.12;
      minV -= pad;
      maxV += pad;
    }

    const leftPad = 42.0;
    const rightPad = 10.0;
    const topPad = 10.0;
    const bottomPad = 24.0;
    final plotW = size.width - leftPad - rightPad;
    final plotH = size.height - topPad - bottomPad;
    if (plotW <= 10 || plotH <= 10) return;

    final n = timestamps.length;
    double xAt(int i) => leftPad + plotW * (i / (n - 1));
    double yAt(double v) => topPad + plotH * (1.0 - (v - minV) / (maxV - minV));

    final gridPaint = Paint()
      ..color = onSurface.withValues(alpha: isDark ? 0.10 : 0.08)
      ..strokeWidth = 0.8;
    const rows = 4;
    for (int r = 0; r <= rows; r++) {
      final y = topPad + plotH * (r / rows);
      canvas.drawLine(Offset(leftPad, y), Offset(size.width - rightPad, y), gridPaint);
      final val = maxV - (maxV - minV) * (r / rows);
      final tp = TextPainter(
        text: TextSpan(
          text: val.toStringAsFixed(val.abs() >= 100 ? 0 : 1),
          style: TextStyle(
            fontSize: 10,
            color: onSurface.withValues(alpha: 0.55),
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: leftPad - 4);
      tp.paint(canvas, Offset(leftPad - tp.width - 5, y - tp.height / 2));
    }

    _drawTimeAxis(
      canvas: canvas,
      timestamps: timestamps,
      leftPad: leftPad,
      plotW: plotW,
      yBaseline: size.height - bottomPad + 6,
      onSurface: onSurface,
    );

    for (int sIdx = 0; sIdx < series.length; sIdx++) {
      final s = series[sIdx];
      final path = Path();
      final fillPath = Path();
      bool started = false;
      double firstX = leftPad;
      double lastX = leftPad;

      for (int i = 0; i < n; i++) {
        final v = s.values[i];
        if (v == null || !v.isFinite) continue;
        final x = xAt(i);
        final y = yAt(v);
        if (!started) {
          path.moveTo(x, y);
          fillPath.moveTo(x, topPad + plotH);
          fillPath.lineTo(x, y);
          firstX = x;
          started = true;
        } else {
          path.lineTo(x, y);
          fillPath.lineTo(x, y);
        }
        lastX = x;
      }
      if (!started) continue;

      if (!s.dashed && sIdx == 0) {
        fillPath.lineTo(lastX, topPad + plotH);
        fillPath.lineTo(firstX, topPad + plotH);
        fillPath.close();
        canvas.drawPath(
          fillPath,
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                s.color.withValues(alpha: isDark ? 0.28 : 0.20),
                s.color.withValues(alpha: 0.0),
              ],
            ).createShader(Rect.fromLTWH(leftPad, topPad, plotW, plotH)),
        );
      }

      final linePaint = Paint()
        ..color = s.color
        ..style = PaintingStyle.stroke
        ..strokeWidth = s.dashed ? 1.7 : 2.4
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;

      if (!s.dashed) {
        canvas.drawPath(path, linePaint);
      } else {
        _drawDashedPath(canvas, path, linePaint, dash: 6, gap: 5);
      }
    }

    if (scrubIndex != null && scrubIndex! >= 0 && scrubIndex! < n) {
      final sx = xAt(scrubIndex!);
      canvas.drawLine(
        Offset(sx, topPad),
        Offset(sx, topPad + plotH),
        Paint()
          ..color = onSurface.withValues(alpha: 0.35)
          ..strokeWidth = 1.2,
      );
      for (final s in series) {
        final v = s.values[scrubIndex!];
        if (v == null || !v.isFinite) continue;
        final sy = yAt(v);
        canvas.drawCircle(Offset(sx, sy), 5.0, Paint()..color = Colors.white);
        canvas.drawCircle(Offset(sx, sy), 3.6, Paint()..color = s.color);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _IosTrendChartPainter oldDelegate) =>
      oldDelegate.series != series ||
      oldDelegate.scrubIndex != scrubIndex ||
      oldDelegate.isDark != isDark;
}
