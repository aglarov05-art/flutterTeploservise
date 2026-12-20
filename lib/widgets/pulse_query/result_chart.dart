import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../models/pulse_query_result.dart';

class QueryChart extends StatelessWidget {
  const QueryChart(this.result, this.view, {super.key});

  final PulseQueryResult result;
  final PulseQueryView view;

  // A chart must not omit a group, turn missing values into zeros, or
  // accidentally plot a second dimension as if it were the measure.
  static bool supports(PulseQueryResult result, PulseQueryView view) {
    final rows = result.rows;
    if (rows.isEmpty ||
        result.columns.indexWhere((column) => column.measure) != 1 ||
        rows.any((row) => row[1] is! num)) {
      return false;
    }
    return switch (view) {
      PulseQueryView.line => rows.length >= 2,
      PulseQueryView.bar => rows.length <= 24,
      PulseQueryView.pie =>
        rows.length <= _colors.length &&
            rows.every((row) => (row[1] as num) >= 0) &&
            rows.any((row) => (row[1] as num) > 0),
      _ => false,
    };
  }

  static const _colors = [
    Color(0xff136bc9),
    Color(0xff008b79),
    Color(0xffd77b1a),
    Color(0xff7c5bc4),
    Color(0xffda5867),
    Color(0xff438cab),
    Color(0xff931e60),
    Color(0xff9d8316),
    Color(0xff4a844b),
    Color(0xff9a5637),
    Color(0xff385391),
    Color(0xff86617f),
  ];

  List<List<String>> get data => result.displayRows;
  double _value(int i) => (result.rows[i][1] as num).toDouble();
  String _tooltip(int i) => '${data[i].first}\n${data[i][1]}';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final metric = result.columns[1];
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: theme.colorScheme.surfaceContainerLow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            [
              result.columns.first.label,
              if (result.columns.length > 2) metric.label,
              ?metric.unit,
            ].join(' · '),
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: 18),
          if (view == PulseQueryView.pie)
            ..._pie(theme)
          else
            SizedBox(
              height: 198,
              child: LayoutBuilder(
                builder: (_, box) => _cartesian(theme, box.maxWidth),
              ),
            ),
        ],
      ),
    );
  }

  List<Widget> _pie(ThemeData theme) => [
    SizedBox(
      height: 168,
      child: PieChart(
        PieChartData(
          centerSpaceRadius: 44,
          sectionsSpace: 2,
          sections: [
            for (var i = 0; i < data.length; i++)
              if (_value(i) > 0)
                PieChartSectionData(
                  value: _value(i),
                  color: _colors[i],
                  radius: 36,
                  showTitle: false,
                ),
          ],
        ),
        duration: Duration.zero,
      ),
    ),
    const SizedBox(height: 8),
    for (var i = 0; i < data.length; i++)
      Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Row(
          children: [
            Icon(Icons.circle, size: 12, color: _colors[i]),
            const SizedBox(width: 8),
            Expanded(child: Text(data[i][0], style: theme.textTheme.bodySmall)),
            const SizedBox(width: 8),
            Flexible(
              child: Text(data[i][1], style: theme.textTheme.labelMedium),
            ),
          ],
        ),
      ),
  ];

  Widget _cartesian(ThemeData theme, double width) {
    final accent = theme.colorScheme.primary;
    final labels = theme.textTheme.labelSmall;
    const tooltip = TextStyle(color: Colors.white, fontWeight: FontWeight.w600);
    final number = NumberFormat.compact(locale: 'ru');
    final n = data.length;
    // Reserve room for the first and last labels, which are shifted
    // inward at the edge of the plot.
    final intervals = math.max(1, math.min(n - 1, (width - 56) ~/ 96));
    final ticks = {
      for (var i = 0; i <= intervals; i++) (i * (n - 1) / intervals).round(),
    };
    final titles = FlTitlesData(
      rightTitles: const AxisTitles(),
      topTitles: const AxisTitles(),
      leftTitles: AxisTitles(
        sideTitles: SideTitles(
          showTitles: true,
          reservedSize: 56,
          minIncluded: false,
          maxIncluded: false,
          getTitlesWidget: (y, meta) => SideTitleWidget(
            meta: meta,
            child: SizedBox(
              width: 47,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: Text(number.format(y), style: labels),
              ),
            ),
          ),
        ),
      ),
      bottomTitles: AxisTitles(
        sideTitles: SideTitles(
          showTitles: true,
          reservedSize: 36,
          interval: 1,
          getTitlesWidget: (x, meta) {
            final i = x.round();
            if (!ticks.contains(i)) {
              return const SizedBox.shrink();
            }
            final text = data[i].first;
            return SideTitleWidget(
              meta: meta,
              space: 8,
              fitInside: SideTitleFitInsideData.fromTitleMeta(meta),
              child: SizedBox(
                width: 54,
                child: result.columns.first.type == 'date'
                    ? FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(text, style: labels),
                      )
                    : Text(
                        text,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: labels,
                      ),
              ),
            );
          },
        ),
      ),
    );
    final grid = FlGridData(
      drawVerticalLine: false,
      getDrawingHorizontalLine: (_) => FlLine(
        color: theme.colorScheme.outlineVariant,
        strokeWidth: 0.8,
        dashArray: [3, 5],
      ),
    );
    final border = FlBorderData(show: false);
    final values = List.generate(n, _value);
    final low = values.reduce(math.min);
    final high = values.reduce(math.max);
    if (view == PulseQueryView.line) {
      final margin = high == low
          ? math.max(high.abs() * 0.05, 1.0)
          : (high - low) * 0.1;
      return LineChart(
        LineChartData(
          minY: low - margin,
          maxY: high + margin,
          titlesData: titles,
          borderData: border,
          gridData: grid,
          lineTouchData: LineTouchData(
            touchTooltipData: LineTouchTooltipData(
              fitInsideHorizontally: true,
              fitInsideVertically: true,
              getTooltipItems: (spots) => [
                for (final spot in spots)
                  LineTooltipItem(_tooltip(spot.spotIndex), tooltip),
              ],
            ),
          ),
          lineBarsData: [
            LineChartBarData(
              spots: [
                for (var i = 0; i < n; i++) FlSpot(i.toDouble(), values[i]),
              ],
              color: accent,
              barWidth: 2.5,
              dotData: FlDotData(show: n <= 24),
            ),
          ],
        ),
        duration: Duration.zero,
      );
    }
    return BarChart(
      BarChartData(
        minY: math.min(0, low),
        maxY: low == 0 && high == 0 ? 1 : math.max(0, high),
        titlesData: titles,
        borderData: border,
        gridData: grid,
        barTouchData: BarTouchData(
          touchTooltipData: BarTouchTooltipData(
            fitInsideHorizontally: true,
            fitInsideVertically: true,
            getTooltipItem: (_, i, _, _) =>
                BarTooltipItem(_tooltip(i), tooltip),
          ),
        ),
        barGroups: [
          for (var i = 0; i < n; i++)
            BarChartGroupData(
              x: i,
              barRods: [
                BarChartRodData(
                  toY: values[i],
                  color: accent,
                  width: ((width - 56) * .62 / n).clamp(2, 36),
                  borderRadius: BorderRadius.circular(3),
                ),
              ],
            ),
        ],
      ),
      duration: Duration.zero,
    );
  }
}
