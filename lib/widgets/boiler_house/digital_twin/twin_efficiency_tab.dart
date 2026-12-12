/// Вкладка «Эффективность» Цифрового двойника котельной (Фаза 3, Слайды 2, 3, 8, 12 PDF v2).
///
/// Отображает:
/// - интегральный КПД и удельные расходы ресурсов на 1 Гкал (газ м³/Гкал + кг у.т./Гкал,
///   электроэнергия кВт·ч/Гкал, вода м³/Гкал) в сравнении с нормативами;
/// - баланс ресурсов за период (24 ч / 7 д / 30 д / Сезон) и денежную оценку
///   экономии / перерасхода (₽);
/// - графики динамики по дням с линией норматива (CustomPainter, 0 внешних библиотек);
/// - диалог настройки нормативов/тарифов и выгрузку Excel (.xlsx).
///
/// 100% Web-совместим, 0 `dart:io`, адаптивно для Desktop (`1440×900`) и Mobile (`375×812`).
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/telemetry_models.dart';
import '../../../services/file_export_helper.dart';
import '../../../services/telemetry_service.dart';
import '../../../utils/app_theme.dart';
import '../../ios_ui.dart';

class TwinEfficiencyTab extends ConsumerStatefulWidget {
  final int boilerHouseId;
  final String boilerHouseAddress;
  final bool canWrite;
  final VoidCallback? onOpenTrends;
  final BoilerEfficiencyReportModel? initialReport;

  const TwinEfficiencyTab({
    super.key,
    required this.boilerHouseId,
    required this.boilerHouseAddress,
    this.canWrite = false,
    this.onOpenTrends,
    this.initialReport,
  });

  @override
  ConsumerState<TwinEfficiencyTab> createState() => _TwinEfficiencyTabState();
}

enum _EfficiencyChartMetric {
  efficiency('КПД, %', '%'),
  gas('Газ, м³/Гкал', 'м³/Гкал'),
  electric('Эл-во, кВт·ч/Гкал', 'кВт·ч/Гкал'),
  water('Вода, м³/Гкал', 'м³/Гкал');

  final String label;
  final String unit;
  const _EfficiencyChartMetric(this.label, this.unit);
}

class _TwinEfficiencyTabState extends ConsumerState<TwinEfficiencyTab> {
  String _period = '7d';
  _EfficiencyChartMetric _chartMetric = _EfficiencyChartMetric.efficiency;
  BoilerEfficiencyReportModel? _report;
  bool _loading = false;
  bool _exporting = false;
  String? _error;

  static const _periods = <(String, String)>[
    ('24h', '24 ч'),
    ('7d', '7 д'),
    ('30d', '30 д'),
    ('season', 'Сезон'),
  ];

  @override
  void initState() {
    super.initState();
    _report = widget.initialReport;
    if (widget.initialReport != null) {
      _period = widget.initialReport!.period;
    } else {
      Future.microtask(_load);
    }
  }

  @override
  void didUpdateWidget(covariant TwinEfficiencyTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialReport != null && widget.initialReport != oldWidget.initialReport) {
      _report = widget.initialReport;
    } else if (widget.boilerHouseId != oldWidget.boilerHouseId && widget.initialReport == null) {
      _load();
    }
  }

  Future<void> _load() async {
    if (widget.initialReport != null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final rep = await ref.read(telemetryServiceProvider).fetchEfficiencyReport(
            widget.boilerHouseId,
            period: _period,
          );
      if (mounted) {
        setState(() {
          _report = rep;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  Future<void> _exportXlsx() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final bytes = await ref.read(telemetryServiceProvider).downloadEfficiencyXlsx(
            widget.boilerHouseId,
            period: _period,
          );
      if (bytes.isNotEmpty) {
        await FileExportHelper.exportBytes(
          bytes: bytes,
          fileName: 'boiler_efficiency_${widget.boilerHouseId}_$_period.xlsx',
          mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка выгрузки Excel: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _openBenchmarksDialog(BoilerEfficiencyBenchmarkModel current) async {
    final updated = await showDialog<BoilerEfficiencyBenchmarkModel>(
      context: context,
      builder: (_) => _BenchmarksEditorDialog(initial: current),
    );
    if (updated == null || !mounted) return;
    try {
      await ref.read(telemetryServiceProvider).updateEfficiencyBenchmarks(
            widget.boilerHouseId,
            updated,
          );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Нормативы и тарифы сохранены')),
        );
      }
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка сохранения нормативов: $e')),
        );
      }
    }
  }

  static String _formatRub(double? rub, {bool signed = false}) {
    if (rub == null) return '—';
    final absVal = rub.abs().round();
    final raw = absVal.toString();
    final buf = StringBuffer();
    for (int i = 0; i < raw.length; i++) {
      final revIdx = raw.length - i;
      if (i > 0 && revIdx % 3 == 0) buf.write('\u00A0');
      buf.write(raw[i]);
    }
    final sign = signed ? (rub > 0 ? '+' : (rub < 0 ? '−' : '')) : (rub < 0 ? '−' : '');
    return '$sign$buf ₽';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);

    final report = _report;

    return Column(
      key: const ValueKey('twin_tab_efficiency_body'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Заголовок + переключение периода + действия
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
                  'Энергоэффективность и удельные расходы',
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                ),
                Text(
                  'Расход газа, электроэнергии и воды на 1 Гкал · ГОСТ 5542-2014',
                  style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.6)),
                ),
              ],
            ),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final (code, label) in _periods)
                  ChoiceChip(
                    key: ValueKey('eff_period_$code'),
                    label: Text(label, style: const TextStyle(fontSize: 12)),
                    selected: _period == code,
                    onSelected: (_) {
                      HapticFeedback.selectionClick();
                      setState(() => _period = code);
                      _load();
                    },
                  ),
                if (widget.canWrite && report != null)
                  OutlinedButton.icon(
                    key: const ValueKey('eff_benchmarks_btn'),
                    onPressed: () => _openBenchmarksDialog(report.benchmark),
                    icon: const Icon(Icons.tune_rounded, size: 15),
                    label: const Text('Нормативы', style: TextStyle(fontSize: 12)),
                  ),
                if (widget.initialReport == null)
                  OutlinedButton.icon(
                    key: const ValueKey('eff_export_xlsx_btn'),
                    onPressed: _exporting ? null : _exportXlsx,
                    icon: _exporting
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.table_view_rounded, size: 15),
                    label: const Text('Excel', style: TextStyle(fontSize: 12)),
                  ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 12),

        if (_loading && report == null)
          const Padding(
            padding: EdgeInsets.all(28),
            child: Center(child: CircularProgressIndicator.adaptive()),
          )
        else if (_error != null && report == null)
          IosGlassCard(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Не удалось загрузить отчёт: $_error', style: TextStyle(color: red)),
                  const SizedBox(height: 8),
                  FilledButton.tonal(onPressed: _load, child: const Text('Повторить')),
                ],
              ),
            ),
          )
        else if (report == null || !report.hasData)
          IosGlassCard(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.bolt_rounded, color: accent),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Недостаточно телеметрии за выбранный период',
                          style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Для расчёта интегрального КПД и удельных расходов на 1 Гкал требуется минимум 2 точки замеров и отпуск тепла > 0,01 Гкал. Подключите контроллер котельной или запустите сценарий «Суточный ход» для демонстрации.',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: onSurface.withValues(alpha: 0.7),
                      height: 1.4,
                    ),
                  ),
                  if (widget.onOpenTrends != null) ...[
                    const SizedBox(height: 10),
                    FilledButton.tonalIcon(
                      onPressed: widget.onOpenTrends,
                      icon: const Icon(Icons.show_chart_rounded, size: 16),
                      label: const Text('Перейти к параметрам и трендам'),
                    ),
                  ],
                ],
              ),
            ),
          )
        else ...[
          // 4 KPI-карточки удельных расходов и КПД
          LayoutBuilder(
            builder: (ctx, box) {
              final cols = box.maxWidth >= 900 ? 4 : (box.maxWidth >= 520 ? 2 : 1);
              final cards = [
                _EfficiencyKpiCard(
                  key: const ValueKey('eff_kpi_eta'),
                  title: 'Интегральный КПД',
                  value: '${TelemetryFormat.numRu(report.efficiencyPct)}%',
                  normLabel: 'Норма: ≥ ${TelemetryFormat.numRu(report.benchmark.normEfficiencyPct)}%',
                  deltaLabel: report.efficiencyDeltaPct != null
                      ? '${report.efficiencyDeltaPct! >= 0 ? '+' : ''}${TelemetryFormat.numRu(report.efficiencyDeltaPct)} п.п.'
                      : '—',
                  isGood: (report.efficiencyDeltaPct ?? 0) >= 0,
                  accentColor: (report.efficiencyDeltaPct ?? 0) >= 0
                      ? green
                      : ((report.efficiencyDeltaPct ?? 0) >= -2.5 ? orange : red),
                ),
                _EfficiencyKpiCard(
                  key: const ValueKey('eff_kpi_gas'),
                  title: 'Удельный газ на 1 Гкал',
                  value: '${TelemetryFormat.numRu(report.specificGasM3PerGcal)} м³/Гкал',
                  secondaryValue: report.specificGasKgcePerGcal != null
                      ? '${TelemetryFormat.numRu(report.specificGasKgcePerGcal)} кг у.т./Гкал'
                      : null,
                  normLabel:
                      'Норма: ${TelemetryFormat.numRu(report.benchmark.normGasM3PerGcal)} м³ (${TelemetryFormat.numRu(report.benchmark.normGasKgcePerGcal)} кг у.т.)',
                  deltaLabel: report.gasDeltaM3PerGcal != null
                      ? '${report.gasDeltaM3PerGcal! > 0 ? '+' : ''}${TelemetryFormat.numRu(report.gasDeltaM3PerGcal)} м³'
                      : '—',
                  isGood: (report.gasDeltaM3PerGcal ?? 0) <= 0,
                  accentColor: (report.gasDeltaM3PerGcal ?? 0) <= 0
                      ? green
                      : ((report.gasDeltaM3PerGcal ?? 0) <= 5.0 ? orange : red),
                ),
                _EfficiencyKpiCard(
                  key: const ValueKey('eff_kpi_electric'),
                  title: 'Электроэнергия на 1 Гкал',
                  value:
                      '${TelemetryFormat.numRu(report.specificElectricKwhPerGcal, decimals: 2)} кВт·ч/Гкал',
                  normLabel:
                      'Норма: ${TelemetryFormat.numRu(report.benchmark.normElectricKwhPerGcal)} кВт·ч/Гкал',
                  deltaLabel: report.electricDeltaKwhPerGcal != null
                      ? '${report.electricDeltaKwhPerGcal! > 0 ? '+' : ''}${TelemetryFormat.numRu(report.electricDeltaKwhPerGcal, decimals: 2)} кВт·ч'
                      : '—',
                  isGood: (report.electricDeltaKwhPerGcal ?? 0) <= 0,
                  accentColor: (report.electricDeltaKwhPerGcal ?? 0) <= 0
                      ? green
                      : ((report.electricDeltaKwhPerGcal ?? 0) <= 3.0 ? orange : red),
                ),
                _EfficiencyKpiCard(
                  key: const ValueKey('eff_kpi_water'),
                  title: 'Вода на 1 Гкал',
                  value:
                      '${TelemetryFormat.numRu(report.specificWaterM3PerGcal, decimals: 2)} м³/Гкал',
                  normLabel:
                      'Норма: ${TelemetryFormat.numRu(report.benchmark.normWaterM3PerGcal, decimals: 2)} м³/Гкал',
                  deltaLabel: report.waterDeltaM3PerGcal != null
                      ? '${report.waterDeltaM3PerGcal! > 0 ? '+' : ''}${TelemetryFormat.numRu(report.waterDeltaM3PerGcal, decimals: 2)} м³'
                      : '—',
                  isGood: (report.waterDeltaM3PerGcal ?? 0) <= 0,
                  accentColor: (report.waterDeltaM3PerGcal ?? 0) <= 0
                      ? green
                      : ((report.waterDeltaM3PerGcal ?? 0) <= 0.25 ? orange : red),
                ),
              ];

              if (cols == 1) {
                return Column(
                  children: [
                    for (int i = 0; i < cards.length; i++) ...[
                      if (i > 0) const SizedBox(height: 8),
                      cards[i],
                    ],
                  ],
                );
              }
              if (cols == 2) {
                return Column(
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: cards[0]),
                        const SizedBox(width: 8),
                        Expanded(child: cards[1]),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: cards[2]),
                        const SizedBox(width: 8),
                        Expanded(child: cards[3]),
                      ],
                    ),
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (int i = 0; i < cards.length; i++) ...[
                    if (i > 0) const SizedBox(width: 8),
                    Expanded(child: cards[i]),
                  ],
                ],
              );
            },
          ),
          const SizedBox(height: 12),

          // Карточка баланса ресурсов и финансового эффекта (₽)
          _buildResourceBalanceCard(context, report, green, orange, red),
          const SizedBox(height: 12),

          // График динамики по дням
          _buildDailyChartCard(context, report, accent, green, orange, red),
        ],
      ],
    );
  }

  Widget _buildResourceBalanceCard(
    BuildContext context,
    BoilerEfficiencyReportModel report,
    Color green,
    Color orange,
    Color red,
  ) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final overrun = report.totalOverrunRub ?? 0.0;
    final isOverrun = overrun > 0;
    final effectColor = isOverrun ? red : green;
    final effectTitle = isOverrun ? 'Перерасход к нормативу' : 'Экономия к нормативу';

    return IosGlassCard(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 10,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'Баланс ресурсов и финансовый эффект',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: onSurface,
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: effectColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: effectColor.withValues(alpha: 0.35)),
                  ),
                  child: Text(
                    '$effectTitle: ${_formatRub(overrun, signed: true)}',
                    key: const ValueKey('eff_financial_badge'),
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: effectColor,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 18,
              runSpacing: 8,
              children: [
                _MetricMiniStat(
                  label: 'Отпущено тепла',
                  value: '${TelemetryFormat.numRu(report.totalHeatGcal, decimals: 2)} Гкал',
                ),
                _MetricMiniStat(
                  label: 'Потреблено газа',
                  value: '${TelemetryFormat.numRu(report.totalGasM3, decimals: 1)} м³',
                  sub: _formatRub(report.gasOverrunRub, signed: true),
                  subColor: (report.gasOverrunRub ?? 0) > 0 ? red : green,
                ),
                _MetricMiniStat(
                  label: 'Электроэнергия',
                  value: '${TelemetryFormat.numRu(report.totalElectricKwh, decimals: 1)} кВт·ч',
                  sub: _formatRub(report.electricOverrunRub, signed: true),
                  subColor: (report.electricOverrunRub ?? 0) > 0 ? red : green,
                ),
                _MetricMiniStat(
                  label: 'Исходная / подпиточная вода',
                  value: '${TelemetryFormat.numRu(report.totalWaterM3, decimals: 2)} м³',
                  sub: _formatRub(report.waterOverrunRub, signed: true),
                  subColor: (report.waterOverrunRub ?? 0) > 0 ? red : green,
                ),
                _MetricMiniStat(
                  label: 'Стоимость ресурсов',
                  value: _formatRub(report.totalCostRub),
                  sub: 'Охват: ${TelemetryFormat.numRu(report.coveredHours, decimals: 1)} ч (${report.samplesCount} точек)',
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDailyChartCard(
    BuildContext context,
    BoilerEfficiencyReportModel report,
    Color accent,
    Color green,
    Color orange,
    Color red,
  ) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final series = report.dailySeries;

    double? pickValue(EfficiencyDailyPointModel p) {
      switch (_chartMetric) {
        case _EfficiencyChartMetric.efficiency:
          return p.efficiencyPct;
        case _EfficiencyChartMetric.gas:
          return p.specificGasM3Gcal;
        case _EfficiencyChartMetric.electric:
          return p.specificElectricKwhGcal;
        case _EfficiencyChartMetric.water:
          return p.specificWaterM3Gcal;
      }
    }

    double pickNorm() {
      switch (_chartMetric) {
        case _EfficiencyChartMetric.efficiency:
          return report.benchmark.normEfficiencyPct;
        case _EfficiencyChartMetric.gas:
          return report.benchmark.normGasM3PerGcal;
        case _EfficiencyChartMetric.electric:
          return report.benchmark.normElectricKwhPerGcal;
        case _EfficiencyChartMetric.water:
          return report.benchmark.normWaterM3PerGcal;
      }
    }

    final normVal = pickNorm();
    final higherIsBetter = _chartMetric == _EfficiencyChartMetric.efficiency;

    return IosGlassCard(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'Динамика по дням (${_chartMetric.label})',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color: onSurface,
                  ),
                ),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final m in _EfficiencyChartMetric.values)
                      ChoiceChip(
                        key: ValueKey('eff_chart_${m.name}'),
                        label: Text(m.label, style: const TextStyle(fontSize: 11)),
                        selected: _chartMetric == m,
                        onSelected: (_) => setState(() => _chartMetric = m),
                      ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (series.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  'Нет суточных точек за выбранный период',
                  style: TextStyle(fontSize: 12, color: onSurface.withValues(alpha: 0.6)),
                ),
              )
            else ...[
              SizedBox(
                height: 185,
                width: double.infinity,
                child: CustomPaint(
                  painter: _DailyEfficiencyChartPainter(
                    labels: series.map((e) => _shortDate(e.date)).toList(),
                    values: series.map(pickValue).toList(),
                    normValue: normVal,
                    higherIsBetter: higherIsBetter,
                    lineColor: accent,
                    goodColor: green,
                    badColor: red,
                    gridColor: onSurface.withValues(alpha: 0.10),
                    textColor: onSurface.withValues(alpha: 0.62),
                    normColor: orange,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 14,
                runSpacing: 4,
                children: [
                  Text(
                    '— Пунктир: норматив ${TelemetryFormat.numRu(normVal, decimals: _chartMetric == _EfficiencyChartMetric.water ? 2 : 1)} ${_chartMetric.unit}',
                    style: TextStyle(fontSize: 11, color: orange, fontWeight: FontWeight.w600),
                  ),
                  Text(
                    'Режим: ${report.sourceMode == 'simulator' ? 'Тренажёр' : 'Реальная телеметрия'}',
                    style: TextStyle(fontSize: 11, color: onSurface.withValues(alpha: 0.55)),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  static String _shortDate(String isoDate) {
    final parts = isoDate.split('-');
    if (parts.length == 3) return '${parts[2]}.${parts[1]}';
    return isoDate;
  }
}

class _EfficiencyKpiCard extends StatelessWidget {
  final String title;
  final String value;
  final String? secondaryValue;
  final String normLabel;
  final String deltaLabel;
  final bool isGood;
  final Color accentColor;

  const _EfficiencyKpiCard({
    super.key,
    required this.title,
    required this.value,
    this.secondaryValue,
    required this.normLabel,
    required this.deltaLabel,
    required this.isGood,
    required this.accentColor,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return IosGlassCard(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: onSurface.withValues(alpha: 0.65),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              value,
              style: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w900,
                color: onSurface,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            if (secondaryValue != null) ...[
              const SizedBox(height: 2),
              Text(
                secondaryValue!,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: onSurface.withValues(alpha: 0.72),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: accentColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '${isGood ? 'Норма' : 'Откл.'} $deltaLabel',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      color: accentColor,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              normLabel,
              style: TextStyle(fontSize: 10.5, color: onSurface.withValues(alpha: 0.55)),
            ),
          ],
        ),
      ),
    );
  }
}

class _MetricMiniStat extends StatelessWidget {
  final String label;
  final String value;
  final String? sub;
  final Color? subColor;

  const _MetricMiniStat({
    required this.label,
    required this.value,
    this.sub,
    this.subColor,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: TextStyle(fontSize: 11, color: onSurface.withValues(alpha: 0.58))),
        const SizedBox(height: 2),
        Text(
          value,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w800,
            color: onSurface,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        if (sub != null)
          Text(
            sub!,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: subColor ?? onSurface.withValues(alpha: 0.6),
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
      ],
    );
  }
}

class _DailyEfficiencyChartPainter extends CustomPainter {
  final List<String> labels;
  final List<double?> values;
  final double normValue;
  final bool higherIsBetter;
  final Color lineColor;
  final Color goodColor;
  final Color badColor;
  final Color gridColor;
  final Color textColor;
  final Color normColor;

  const _DailyEfficiencyChartPainter({
    required this.labels,
    required this.values,
    required this.normValue,
    required this.higherIsBetter,
    required this.lineColor,
    required this.goodColor,
    required this.badColor,
    required this.gridColor,
    required this.textColor,
    required this.normColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const leftPad = 42.0;
    const rightPad = 14.0;
    const topPad = 12.0;
    const bottomPad = 24.0;
    final plotW = math.max(10.0, size.width - leftPad - rightPad);
    final plotH = math.max(10.0, size.height - topPad - bottomPad);

    final nums = values.whereType<double>().toList();
    final allVals = [...nums, normValue];
    double minV = allVals.reduce(math.min);
    double maxV = allVals.reduce(math.max);
    final span = math.max(1.0, maxV - minV);
    minV = math.max(0.0, minV - span * 0.18);
    maxV = maxV + span * 0.18;

    double yFor(double v) => topPad + plotH * (1.0 - ((v - minV) / math.max(0.0001, maxV - minV)));

    // Сетка 4 линии
    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (int i = 0; i <= 3; i++) {
      final frac = i / 3.0;
      final y = topPad + plotH * frac;
      canvas.drawLine(Offset(leftPad, y), Offset(leftPad + plotW, y), gridPaint);
      final v = maxV - (maxV - minV) * frac;
      final tp = TextPainter(
        text: TextSpan(
          text: v >= 10 ? v.toStringAsFixed(0) : v.toStringAsFixed(1),
          style: TextStyle(fontSize: 10, color: textColor),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(leftPad - tp.width - 6, y - tp.height / 2));
    }

    // Линия норматива (пунктир)
    final normY = yFor(normValue).clamp(topPad, topPad + plotH);
    final normPaint = Paint()
      ..color = normColor
      ..strokeWidth = 1.5;
    double x = leftPad;
    while (x < leftPad + plotW) {
      canvas.drawLine(Offset(x, normY), Offset(math.min(x + 6, leftPad + plotW), normY), normPaint);
      x += 10;
    }

    // Точки и линия
    final count = values.length;
    if (count == 0) return;
    final path = Path();
    bool started = false;
    final dotOffsets = <(Offset, bool)>[];

    for (int i = 0; i < count; i++) {
      final cx = count == 1 ? leftPad + plotW / 2 : leftPad + (plotW * i) / (count - 1);
      final v = values[i];
      if (v != null) {
        final cy = yFor(v).clamp(topPad, topPad + plotH);
        final isOk = higherIsBetter ? v >= normValue : v <= normValue;
        dotOffsets.add((Offset(cx, cy), isOk));
        if (!started) {
          path.moveTo(cx, cy);
          started = true;
        } else {
          path.lineTo(cx, cy);
        }
      }

      // Подпись оси X (не чаще ~6 подписей)
      final step = math.max(1, (count / 6).ceil());
      if (i % step == 0 || i == count - 1) {
        final tp = TextPainter(
          text: TextSpan(text: labels[i], style: TextStyle(fontSize: 9.5, color: textColor)),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, Offset((cx - tp.width / 2).clamp(leftPad, size.width - tp.width), topPad + plotH + 6));
      }
    }

    if (started && dotOffsets.length >= 2) {
      canvas.drawPath(
        path,
        Paint()
          ..color = lineColor
          ..strokeWidth = 2.2
          ..style = PaintingStyle.stroke,
      );
    }

    for (final (pos, isOk) in dotOffsets) {
      canvas.drawCircle(pos, 4.2, Paint()..color = isOk ? goodColor : badColor);
      canvas.drawCircle(
        pos,
        4.2,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _DailyEfficiencyChartPainter oldDelegate) {
    return oldDelegate.values != values ||
        oldDelegate.normValue != normValue ||
        oldDelegate.higherIsBetter != higherIsBetter;
  }
}

class _BenchmarksEditorDialog extends StatefulWidget {
  final BoilerEfficiencyBenchmarkModel initial;
  const _BenchmarksEditorDialog({required this.initial});

  @override
  State<_BenchmarksEditorDialog> createState() => _BenchmarksEditorDialogState();
}

class _BenchmarksEditorDialogState extends State<_BenchmarksEditorDialog> {
  late final TextEditingController _effCtrl;
  late final TextEditingController _gasCtrl;
  late final TextEditingController _elCtrl;
  late final TextEditingController _waterCtrl;
  late final TextEditingController _lhvCtrl;
  late final TextEditingController _gasTariffCtrl;
  late final TextEditingController _elTariffCtrl;
  late final TextEditingController _waterTariffCtrl;

  @override
  void initState() {
    super.initState();
    final b = widget.initial;
    _effCtrl = TextEditingController(text: b.normEfficiencyPct.toStringAsFixed(1));
    _gasCtrl = TextEditingController(text: b.normGasM3PerGcal.toStringAsFixed(1));
    _elCtrl = TextEditingController(text: b.normElectricKwhPerGcal.toStringAsFixed(1));
    _waterCtrl = TextEditingController(text: b.normWaterM3PerGcal.toStringAsFixed(2));
    _lhvCtrl = TextEditingController(text: b.gasLhvKcalM3.toStringAsFixed(0));
    _gasTariffCtrl = TextEditingController(text: b.gasTariffRubM3.toStringAsFixed(2));
    _elTariffCtrl = TextEditingController(text: b.electricTariffRubKwh.toStringAsFixed(2));
    _waterTariffCtrl = TextEditingController(text: b.waterTariffRubM3.toStringAsFixed(2));
  }

  @override
  void dispose() {
    _effCtrl.dispose();
    _gasCtrl.dispose();
    _elCtrl.dispose();
    _waterCtrl.dispose();
    _lhvCtrl.dispose();
    _gasTariffCtrl.dispose();
    _elTariffCtrl.dispose();
    _waterTariffCtrl.dispose();
    super.dispose();
  }

  double _parse(TextEditingController c, double fallback) {
    return double.tryParse(c.text.trim().replaceAll(',', '.')) ?? fallback;
  }

  Widget _field(String label, TextEditingController ctrl) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextField(
        controller: ctrl,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(
          labelText: label,
          isDense: true,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final b = widget.initial;
    return AlertDialog(
      title: const Text('Нормативы и тарифы котельной'),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _field('Норматив КПД (%)', _effCtrl),
              _field('Норматив газа (м³/Гкал)', _gasCtrl),
              _field('Норматив электроэнергии (кВт·ч/Гкал)', _elCtrl),
              _field('Норматив воды (м³/Гкал)', _waterCtrl),
              _field('Теплота сгорания газа Qнр (ккал/м³)', _lhvCtrl),
              const Divider(height: 18),
              _field('Тариф на газ (₽/м³)', _gasTariffCtrl),
              _field('Тариф на электроэнергию (₽/кВт·ч)', _elTariffCtrl),
              _field('Тариф на воду (₽/м³)', _waterTariffCtrl),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: () {
            Navigator.of(context).pop(
              BoilerEfficiencyBenchmarkModel(
                boilerHouseId: b.boilerHouseId,
                normEfficiencyPct: _parse(_effCtrl, b.normEfficiencyPct),
                normGasM3PerGcal: _parse(_gasCtrl, b.normGasM3PerGcal),
                normElectricKwhPerGcal: _parse(_elCtrl, b.normElectricKwhPerGcal),
                normWaterM3PerGcal: _parse(_waterCtrl, b.normWaterM3PerGcal),
                gasLhvKcalM3: _parse(_lhvCtrl, b.gasLhvKcalM3),
                gasTariffRubM3: _parse(_gasTariffCtrl, b.gasTariffRubM3),
                electricTariffRubKwh: _parse(_elTariffCtrl, b.electricTariffRubKwh),
                waterTariffRubM3: _parse(_waterTariffCtrl, b.waterTariffRubM3),
              ),
            );
          },
          child: const Text('Сохранить'),
        ),
      ],
    );
  }
}
