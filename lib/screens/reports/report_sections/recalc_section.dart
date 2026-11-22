import 'package:flutter/material.dart';
import '../report_utils.dart';
import 'section_card.dart';

/// Секция 10: Анализ перерасчётов (+ доначисления, − снятия/скидки, аномалии >10%).
class RecalcSection extends StatelessWidget {
  final List<Map<String, dynamic>> items;

  const RecalcSection({super.key, required this.items});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    double addedSum = 0;
    double deductedSum = 0;
    for (final s in items) {
      final rc = (s['recalc'] as num?)?.toDouble() ?? 0;
      if (rc > 0) {
        addedSum += rc;
      } else {
        deductedSum += rc.abs();
      }
    }
    final netRecalc = addedSum - deductedSum;

    return ReportSectionCard(
      icon: Icons.sync_alt,
      title: 'Анализ перерасчётов',
      color: Colors.deepOrange,
      subtitle: items.isEmpty
          ? 'Перерасчётов нет'
          : '${items.length} услуг · итог ${netRecalc >= 0 ? "+" : "−"}${fmtMoney(netRecalc.abs())}₽',
      child: items.isEmpty
          ? const Center(child: Text('Нет перерасчётов за период', style: TextStyle(fontSize: 13)))
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (addedSum > 0.01 || deductedSum > 0.01) ...[
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      color: theme.colorScheme.surfaceContainerHighest.withAlpha(isDark ? 35 : 22),
                    ),
                    child: Wrap(
                      spacing: 14,
                      runSpacing: 4,
                      children: [
                        Text(
                          'Доначислено: +${fmtMoney(addedSum)}₽',
                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Colors.orange),
                        ),
                        Text(
                          'Снято/скидки: −${fmtMoney(deductedSum)}₽',
                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Colors.blue),
                        ),
                        Text(
                          'Чистый итог: ${netRecalc >= 0 ? "+" : "−"}${fmtMoney(netRecalc.abs())}₽',
                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
                        ),
                      ],
                    ),
                  ),
                ],
                ...items.map((s) {
                  final recalc = (s['recalc'] as num?)?.toDouble() ?? 0;
                  final ratio = (s['recalc_ratio'] as num?)?.toDouble() ?? 0;
                  final isAnomaly = s['is_anomaly'] == true;
                  final isAdd = recalc >= 0;
                  final badgeColor = isAnomaly ? Colors.red : (isAdd ? Colors.orange : Colors.blue);

                  return Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      color: badgeColor.withAlpha(isDark ? 14 : 7),
                      border: Border.all(color: badgeColor.withAlpha(35)),
                    ),
                    child: Row(
                      children: [
                        if (isAnomaly)
                          const Padding(
                            padding: EdgeInsets.only(right: 8),
                            child: Icon(Icons.warning_amber_rounded, size: 18, color: Colors.red),
                          ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(s['label'] ?? '', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                              Text(
                                '${isAdd ? "Доначисление" : "Снятие / корректировка"} · '
                                'начисл. ${fmtMoney((s['charged'] as num?)?.toDouble() ?? 0)}₽',
                                style: TextStyle(fontSize: 10.5, color: theme.colorScheme.onSurfaceVariant),
                              ),
                              if (isAnomaly)
                                const Text(
                                  'Выше 10% от начислений — проверьте основание',
                                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: Colors.red),
                                ),
                            ],
                          ),
                        ),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                              '${isAdd ? "+" : "−"}${fmtMoney(recalc.abs())}₽',
                              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: badgeColor),
                            ),
                            Text(
                              '${ratio.toStringAsFixed(1)}% от начисл.',
                              style: TextStyle(
                                fontSize: 10,
                                color: isAnomaly ? Colors.red : theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                }),
              ],
            ),
    );
  }
}
