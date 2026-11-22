import 'package:flutter/material.dart';
import '../../../widgets/ios_ui.dart';
import '../../../utils/app_theme.dart';
import '../report_utils.dart';
import 'section_card.dart';

/// Секция 9: Честный тренд текущей собираемости, охвата плательщиков и долга.
class TrendSection extends StatelessWidget {
  final List<Map<String, dynamic>> trends;

  const TrendSection({super.key, required this.trends});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final avgDelta = trends.isNotEmpty
        ? trends.map((t) => (t['delta'] as num?)?.toDouble() ?? 0).reduce((a, b) => a + b) / trends.length
        : 0.0;

    return ReportSectionCard(
      icon: Icons.trending_up,
      title: 'Тренд собираемости и долга',
      color: AppTheme.accent(context),
      subtitle: trends.isEmpty
          ? 'Недостаточно данных'
          : 'Ср. сдвиг текущей собираемости: ${avgDelta >= 0 ? "+" : ""}${avgDelta.toStringAsFixed(1)} п.п.',
      child: trends.isEmpty
          ? const Center(child: Text('Нужно минимум 2 периода', style: TextStyle(fontSize: 13)))
          : Column(
              children: trends.map((t) {
                final delta = (t['delta'] as num?)?.toDouble() ?? 0;
                final coll = (t['collection'] as num?)?.toDouble() ?? 0;
                final payers = (t['payers_share'] as num?)?.toDouble() ?? 0;
                final payersDelta = (t['payers_delta'] as num?)?.toDouble() ?? 0;
                final debtDelta = (t['debt_delta'] as num?)?.toDouble() ??
                    (t['debt_change'] as num?)?.toDouble() ?? 0;
                final isUp = delta >= 0;
                final debtDown = debtDelta <= 0.01;
                final trendColor = isUp ? AppTheme.green(context) : AppTheme.red(context);
                final debtColor = debtDown ? AppTheme.green(context) : AppTheme.red(context);

                return IosGlassCard(
                  margin: const EdgeInsets.only(bottom: 6),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  child: Row(
                    children: [
                      Icon(
                        isUp ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
                        size: 18,
                        color: trendColor,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              t['period_label'] ?? '',
                              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                            ),
                            Text(
                              'Тек. сбор: ${coll.toStringAsFixed(1)}% · Охват: ${payers.toStringAsFixed(0)}% '
                              '(${payersDelta >= 0 ? "+" : ""}${payersDelta.toStringAsFixed(1)} п.п.)',
                              style: TextStyle(fontSize: 10.5, color: theme.colorScheme.onSurfaceVariant),
                            ),
                            Text(
                              'Долг за мес.: ${debtDelta >= 0 ? "+" : "−"}${fmtMoney(debtDelta.abs())}₽',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: debtColor,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IosStatusPill(
                        label: '${isUp ? "+" : ""}${delta.toStringAsFixed(1)} п.п.',
                        color: trendColor,
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
    );
  }
}
