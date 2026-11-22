import 'package:flutter/material.dart';
import '../report_utils.dart';
import 'section_card.dart';

/// Секция 9: Честный тренд текущей собираемости, охвата плательщиков и долга.
class TrendSection extends StatelessWidget {
  final List<Map<String, dynamic>> trends;

  const TrendSection({super.key, required this.trends});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final avgDelta = trends.isNotEmpty
        ? trends.map((t) => (t['delta'] as num?)?.toDouble() ?? 0).reduce((a, b) => a + b) / trends.length
        : 0.0;

    return ReportSectionCard(
      icon: Icons.trending_up,
      title: 'Тренд собираемости и долга',
      color: Colors.indigo,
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

                return Container(
                  margin: const EdgeInsets.only(bottom: 6),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    color: (isUp ? Colors.green : Colors.red).withAlpha(isDark ? 12 : 6),
                    border: Border.all(color: (isUp ? Colors.green : Colors.red).withAlpha(30)),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        isUp ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
                        size: 18,
                        color: isUp ? Colors.green : Colors.red,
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
                                color: debtDown ? Colors.green : Colors.red,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                        decoration: BoxDecoration(
                          color: (isUp ? Colors.green : Colors.red).withAlpha(22),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '${isUp ? "+" : ""}${delta.toStringAsFixed(1)} п.п.',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: isUp ? Colors.green : Colors.red,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
    );
  }
}
