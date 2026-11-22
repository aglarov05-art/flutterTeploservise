import 'package:flutter/material.dart';
import '../report_utils.dart';
import 'section_card.dart';

/// Секция 4: Крупнейшие оплаты периода (с объяснением назначения платежа).
class PaymentsSection extends StatelessWidget {
  final List items;
  final void Function(Map<String, dynamic>)? onPersonTap;

  const PaymentsSection({super.key, required this.items, this.onPersonTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final totalShown = items.fold<double>(
      0,
      (sum, d) => sum + (((d as Map<String, dynamic>)['total_paid'] as num?)?.toDouble() ?? 0),
    );

    return ReportSectionCard(
      icon: Icons.payment,
      title: 'Крупнейшие оплаты периода',
      color: Colors.green,
      subtitle: '${items.length} ЛС · сумма ${fmtMoney(totalShown)}₽',
      child: items.isEmpty
          ? const Center(child: Text('Нет оплат', style: TextStyle(fontSize: 13)))
          : Column(
              children: items.asMap().entries.map((e) {
                final i = e.key;
                final d = e.value as Map<String, dynamic>;
                final paid = (d['total_paid'] as num?)?.toDouble() ?? 0;
                final debt = (d['total_debt_end'] as num?)?.toDouble() ?? 0;
                final debtStart = (d['total_debt_start'] as num?)?.toDouble() ?? 0;
                final charged = (d['total_charged'] as num?)?.toDouble() ?? 0;
                final address = d['address'] as String? ?? '';
                final locationName = d['location_name'] as String? ?? '';

                // Понятная расшифровка: закрыл текущее, погасил прошлый долг или внёс аванс.
                final cPos = charged > 0 ? charged : 0.0;
                final paidCur = paid < cPos ? paid : cPos;
                final excess = paid > paidCur ? paid - paidCur : 0.0;
                final paidOld = debtStart > 0.01 ? (excess < debtStart ? excess : debtStart) : 0.0;
                final paidAdv = excess > paidOld ? excess - paidOld : 0.0;

                String purposeLabel = 'текущее начисление';
                Color purposeColor = Colors.green;
                if (paidOld > 0.01 && paidAdv > 0.01) {
                  purposeLabel = 'долг + аванс';
                  purposeColor = Colors.indigo;
                } else if (paidOld > 0.01) {
                  purposeLabel = 'в т.ч. долг ${fmtMoney(paidOld)}₽';
                  purposeColor = Colors.blue;
                } else if (paidAdv > 0.01) {
                  purposeLabel = 'в т.ч. аванс ${fmtMoney(paidAdv)}₽';
                  purposeColor = Colors.teal;
                } else if (charged > 0.01 && paid < charged - 0.01) {
                  purposeLabel = 'частично (${(paid / charged * 100).toStringAsFixed(0)}%)';
                  purposeColor = Colors.orange;
                }

                final bool isOverpaid = debt < -0.01;
                final String debtLabel = isOverpaid
                    ? 'аванс: ${fmtMoney(debt.abs())}₽'
                    : (debt > 0.01 ? 'остаток: ${fmtMoney(debt)}₽' : 'долг закрыт');
                final Color debtColor = isOverpaid
                    ? Colors.teal
                    : (debt > 0.01 ? Colors.red : Colors.green);

                return InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: onPersonTap != null ? () => onPersonTap!(d) : null,
                  child: Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      color: theme.colorScheme.surfaceContainerHighest.withAlpha(isDark ? 30 : 20),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 24,
                          child: Text(
                            '${i + 1}',
                            style: TextStyle(fontSize: 11, color: theme.colorScheme.onSurfaceVariant),
                          ),
                        ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                d['fio'] ?? '',
                                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (locationName.isNotEmpty || address.isNotEmpty)
                                Text(
                                  [if (locationName.isNotEmpty) locationName, if (address.isNotEmpty) address].join(' · '),
                                  style: TextStyle(fontSize: 10, color: theme.colorScheme.onSurfaceVariant),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              const SizedBox(height: 3),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: purposeColor.withAlpha(22),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  purposeLabel,
                                  style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w600, color: purposeColor),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                              '+${fmtMoney(paid)}₽',
                              style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: Colors.green),
                            ),
                            Text(debtLabel, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: debtColor)),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              }).toList(),
            ),
    );
  }
}
