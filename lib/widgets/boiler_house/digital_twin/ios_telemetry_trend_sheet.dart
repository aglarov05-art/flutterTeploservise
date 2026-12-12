/// Нативные iOS-графики трендов телеметрии (`Показать тренд`) на `CustomPainter`:
/// - окна: `15 мин` | `1 ч` | `6 ч` | `24 ч` | `7 дн` | `30 дн`;
/// - плавная кривая + градиентная заливка + пунктирная линия нормы температурного графика;
/// - интерактивный скраббинг пальцем и мышью с плавающей iOS-плашкой точных значений и времени.
///
/// 0 внешних чарт-библиотек, 0 `dart:io`, мгновенный рендер на Mobile / Web / Desktop.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/telemetry_models.dart';
import '../../../services/telemetry_service.dart';
import '../../../utils/app_theme.dart';
import '../../ios_ui.dart';

Future<void> showIosTelemetryTrendSheet(
  BuildContext context, {
  required int boilerHouseId,
  String? nodeKey,
  required String title,
  List<BoilerTelemetrySampleModel>? initialSamples,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    constraints: const BoxConstraints(maxWidth: 780),
    builder: (_) => IosTelemetryTrendSheet(
      boilerHouseId: boilerHouseId,
      nodeKey: nodeKey,
      title: title,
      initialSamples: initialSamples,
    ),
  );
}

class IosTelemetryTrendSheet extends ConsumerStatefulWidget {
  final int boilerHouseId;
  final String? nodeKey;
  final String title;
  final List<BoilerTelemetrySampleModel>? initialSamples;

  const IosTelemetryTrendSheet({
    super.key,
    required this.boilerHouseId,
    this.nodeKey,
    required this.title,
    this.initialSamples,
  });

  @override
  ConsumerState<IosTelemetryTrendSheet> createState() => _IosTelemetryTrendSheetState();
}

class _IosTelemetryTrendSheetState extends ConsumerState<IosTelemetryTrendSheet> {
  static const List<(String, String)> _ranges = [
    ('15m', '15 м'),
    ('1h', '1 ч'),
    ('6h', '6 ч'),
    ('24h', '24 ч'),
    ('7d', '7 д'),
    ('30d', '30 д'),
  ];

  String _range = '1h';
  String _metric = 'temp'; // temp | power | pressure | flow | gas | efficiency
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

  String _defaultMetricForNode(String? nk) {
    if (nk == null) return 'temp';
    if (nk.startsWith('boiler_')) return 'power';
    if (nk == 'pipe_gas' || nk == 'gas_unit') return 'gas';
    if (nk == 'pipe_makeup' || nk == 'pump_makeup') return 'flow';
    if (nk.startsWith('pump_')) return 'flow';
    return 'temp';
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _scrubIndex = null;
    });
    try {
      final isUnitNode = widget.nodeKey != null && !widget.nodeKey!.startsWith('pipe_');
      final list = await ref.read(telemetryServiceProvider).fetchTrends(
            widget.boilerHouseId,
            range: _range,
            nodeKey: isUnitNode ? widget.nodeKey : null,
          );
      if (mounted) {
        setState(() {
          _samples = list;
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

  List<_TrendSeries> _buildSeries(BuildContext context) {
    final red = AppTheme.red(context);
    final blue = AppTheme.accent(context);
    final orange = AppTheme.orange(context);
    final green = AppTheme.green(context);
    const teal = Color(0xFF0D9488);

    // Если открыт тренд конкретного котла/насоса и есть units_compact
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
        return [
          _TrendSeries(
            label: 'P подачи',
            unit: 'кгс/см²',
            color: red,
            values: _samples.map((s) => s.supplyPressureKgf).toList(),
          ),
          _TrendSeries(
            label: 'P обратки',
            unit: 'кгс/см²',
            color: blue,
            values: _samples.map((s) => s.returnPressureKgf).toList(),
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
        return [
          _TrendSeries(
            label: 'Давление газа',
            unit: 'кгс/см²',
            color: orange,
            values: _samples.map((s) => s.gasPressureKgf).toList(),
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
            values: _samples.map((s) => s.supplyTempTargetC).toList(),
          ),
        ];
    }
  }

  String _formatTime(DateTime dt) {
    final l = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(l.hour)}:${two(l.minute)} (${two(l.day)}.${two(l.month)})';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;
    final isDark = theme.brightness == Brightness.dark;
    final accent = AppTheme.accent(context);
    final series = _buildSeries(context);
    final activeIdx = (_scrubIndex != null && _scrubIndex! < _samples.length)
        ? _scrubIndex!
        : (_samples.isNotEmpty ? _samples.length - 1 : null);

    return Container(
      key: const ValueKey('ios_telemetry_trend_sheet'),
      decoration: BoxDecoration(
        color: theme.scaffoldBackgroundColor,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetCornerRadius),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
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
              Row(
                children: [
                  IosSquircleIcon(
                    icon: Icons.show_chart_rounded,
                    color: accent,
                    size: 34,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Тренд · ${widget.title}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          activeIdx != null
                              ? _formatTime(_samples[activeIdx].recordedAt)
                              : 'Проведите по графику для точных значений',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: onSurface.withValues(alpha: 0.6),
                          ),
                        ),
                      ],
                    ),
                  ),
                  IosCircleIconButton(
                    icon: Icons.close_rounded,
                    tooltip: 'Закрыть',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // Сегментированный переключатель периода (iOS Segmented Control)
              Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: onSurface.withValues(alpha: isDark ? 0.08 : 0.06),
                  borderRadius: BorderRadius.circular(13),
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
                            _load();
                          },
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 150),
                            height: 30,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: _range == item.$1
                                  ? (isDark ? Colors.white.withValues(alpha: 0.16) : Colors.white)
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              item.$2,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: _range == item.$1 ? FontWeight.w700 : FontWeight.w500,
                                color: _range == item.$1
                                    ? onSurface
                                    : onSurface.withValues(alpha: 0.65),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 10),

              // Выбор контура / параметра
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
                                : onSurface.withValues(alpha: isDark ? 0.06 : 0.05),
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
              const SizedBox(height: 12),

              // Плашка текущих / выбранных скраббером значений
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
                            Text(
                              '${s.label}: ',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: onSurface.withValues(alpha: 0.75),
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

              // Область графика CustomPainter с интерактивным скраббингом
              IosGlassCard(
                padding: const EdgeInsets.fromLTRB(10, 12, 12, 10),
                borderRadius: 18,
                child: SizedBox(
                  height: 220,
                  child: _loading
                      ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                      : _error != null
                          ? Center(
                              child: Text(
                                _error!,
                                textAlign: TextAlign.center,
                                style: TextStyle(color: AppTheme.red(context), fontSize: 12.5),
                              ),
                            )
                          : _samples.length < 2
                              ? Center(
                                  child: Text(
                                    'Недостаточно точек за выбранный период.\nЗапустите тренажёр сценариев или дождитесь новых пакетов датчиков.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: onSurface.withValues(alpha: 0.6),
                                    ),
                                  ),
                                )
                              : LayoutBuilder(
                                  builder: (ctx, box) {
                                    void updateScrub(double dx) {
                                      const leftPad = 40.0;
                                      final plotW = math.max(1.0, box.maxWidth - leftPad - 8);
                                      final t = ((dx - leftPad) / plotW).clamp(0.0, 1.0);
                                      final idx = (t * (_samples.length - 1)).round();
                                      if (idx != _scrubIndex) {
                                        setState(() => _scrubIndex = idx);
                                      }
                                    }

                                    return GestureDetector(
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
                                    );
                                  },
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

class _TrendSeries {
  final String label;
  final String unit;
  final Color color;
  final List<double?> values;
  final bool dashed;

  const _TrendSeries({
    required this.label,
    required this.unit,
    required this.color,
    required this.values,
    this.dashed = false,
  });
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

    const leftPad = 40.0;
    const rightPad = 8.0;
    const topPad = 10.0;
    const bottomPad = 24.0;
    final plotW = size.width - leftPad - rightPad;
    final plotH = size.height - topPad - bottomPad;
    if (plotW <= 10 || plotH <= 10) return;

    final n = timestamps.length;
    double xAt(int i) => leftPad + plotW * (i / (n - 1));
    double yAt(double v) => topPad + plotH * (1.0 - (v - minV) / (maxV - minV));

    // Горизонтальная сетка + подписи оси Y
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

    // Подписи времени снизу (начало, середина, конец)
    for (final idx in {0, n ~/ 2, n - 1}) {
      final t = timestamps[idx].toLocal();
      final label = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
      final tp = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(fontSize: 10, color: onSurface.withValues(alpha: 0.52)),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final x = (xAt(idx) - tp.width / 2).clamp(leftPad, size.width - rightPad - tp.width);
      tp.paint(canvas, Offset(x, size.height - bottomPad + 6));
    }

    // Отрисовка кривых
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
        ..strokeWidth = s.dashed ? 1.7 : 2.5
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;

      if (!s.dashed) {
        canvas.drawPath(path, linePaint);
      } else {
        for (final metric in path.computeMetrics()) {
          double d = 0;
          while (d < metric.length) {
            canvas.drawPath(metric.extractPath(d, math.min(metric.length, d + 6)), linePaint);
            d += 11;
          }
        }
      }
    }

    // Вертикальная линия скраббера и точки на пересечении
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
