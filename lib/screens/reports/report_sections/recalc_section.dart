import 'package:flutter/material.dart';
import '../../../widgets/ios_ui.dart';
import '../../../utils/app_theme.dart';
import '../report_utils.dart';
import 'section_card.dart';

/// Секция 10: Анализ перерасчётов (+ доначисления, − снятия/скидки, аномалии >10%).
class RecalcSection extends StatelessWidget {
  final List<Map<String, dynamic>> items;

  const RecalcSection({super.key, required this.items});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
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
      color: AppTheme.orange(context),
      subtitle: items.isEmpty
          ? 'Перерасчётов нет'
          : '${items.length} услуг · итог ${netRecalc >= 0 ? "+" : "−"}${fmtMoney(netRecalc.abs())}₽',
      child: items.isEmpty
          ? const Center(child: Text('Нет перерасчётов за период', style: TextStyle(fontSize: 13)))
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (addedSum > 0.01 || deductedSum > 0.01) ...[
                  IosGlassCard(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    child: Wrap(
                      spacing: 14,
                      runSpacing: 4,
                      children: [
                        Text(
                          'Доначислено: +${fmtMoney(addedSum)}₽',
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.orange(context)),
                        ),
                        Text(
                          'Снято/скидки: −${fmtMoney(deductedSum)}₽',
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.accent(context)),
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
                  final badgeColor = isAnomaly ? AppTheme.red(context) : (isAdd ? AppTheme.orange(context) : AppTheme.accent(context));

                  return IosGlassCard(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      children: [
                        if (isAnomaly)
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: Icon(Icons.warning_amber_rounded, size: 18, color: AppTheme.red(context)),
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
                                Text(
                                  'Выше 10% от начислений — проверьте основание',
                                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: AppTheme.red(context)),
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
                                color: isAnomaly ? AppTheme.red(context) : theme.colorScheme.onSurfaceVariant,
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
