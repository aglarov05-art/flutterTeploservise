import 'package:flutter/material.dart';
import '../../../widgets/ios_ui.dart';
import '../../../utils/app_theme.dart';
import '../report_utils.dart';
import 'section_card.dart';

/// Секция 3: Топ должников со сроком неоплаты, последней оплатой и глубиной долга.
class TopDebtorsSection extends StatelessWidget {
  final List items;
  final void Function(Map<String, dynamic>)? onPersonTap;

  const TopDebtorsSection({super.key, required this.items, this.onPersonTap});

  Color _agingColor(BuildContext context, String? bucket, bool neverPaid, int streak) {
    if (neverPaid || bucket == 'never_paid') return const Color(0xFF4B5563);
    if (bucket == '12_plus' || streak >= 12) return const Color(0xFF7C3AED);
    if (bucket == '6_11' || streak >= 6) return AppTheme.red(context);
    if (bucket == '3_5' || streak >= 3) return AppTheme.orange(context);
    if (bucket == 'paying_partial') return AppTheme.accent(context);
    return AppTheme.orange(context);
  }

  String _agingBadge(Map<String, dynamic> d) {
    final neverPaid = d['never_paid'] == true;
    final streak = (d['unpaid_streak'] as num?)?.toInt() ?? 0;
    final partial = d['is_paying_partially'] == true;
    if (neverPaid) return 'Никогда не платил';
    if (partial) return 'Гасит частями';
    if (streak > 0) return 'Не платит $streak мес.';
    return d['aging_label']?.toString() ?? 'Есть долг';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ReportSectionCard(
      icon: Icons.person_off,
      title: 'Топ должников',
      color: AppTheme.red(context),
      subtitle: '${items.length} абонентов · срок неоплаты и последняя оплата',
      child: items.isEmpty
          ? const Center(child: Text('Нет должников 🎉', style: TextStyle(fontSize: 13)))
          : Column(
              children: items.asMap().entries.map((e) {
                final i = e.key;
                final d = e.value as Map<String, dynamic>;
                final debt = (d['total_debt_end'] as num?)?.toDouble() ?? 0;
                final charged = (d['total_charged'] as num?)?.toDouble() ?? 0;
                final paid = (d['total_paid'] as num?)?.toDouble() ?? 0;
                final debtMonths = (d['debt_in_months'] as num?)?.toDouble() ?? 0;
                final streak = (d['unpaid_streak'] as num?)?.toInt() ?? 0;
                final neverPaid = d['never_paid'] == true;
                final bucket = d['aging_bucket']?.toString();
                final lastPaidLabel = d['last_paid_label']?.toString() ?? '';
                final oldestLabel = d['oldest_unpaid_label']?.toString();
                final sidDebt = (d['sid_over_36m_debt'] as num?)?.toDouble() ?? 0;
                final courtReady = d['court_order_ready'] == true;
                final tokenPay = d['token_payment'] == true;

                final sevColor = _agingColor(context, bucket, neverPaid, streak);
                final badgeText = _agingBadge(d);

                return IosGlassCard(
                  margin: const EdgeInsets.only(bottom: 6),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  onTap: onPersonTap != null ? () => onPersonTap!(d) : null,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 26,
                        child: Text(
                          '${i + 1}',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              d['fio'] ?? '',
                              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              '${d['address'] ?? ''} • ЛС: ${d['account_number'] ?? ''}',
                              style: TextStyle(fontSize: 10, color: theme.colorScheme.onSurfaceVariant),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 5),
                            Wrap(
                              spacing: 5,
                              runSpacing: 4,
                              children: [
                                IosStatusPill(
                                  label: badgeText,
                                  color: sevColor,
                                ),
                                if (oldestLabel != null && oldestLabel != '—')
                                  IosStatusPill(label: 'с $oldestLabel', color: Colors.blueGrey),
                                if (courtReady)
                                  const IosStatusPill(label: 'Суд. приказ', color: AppTheme.systemIndigo),
                                if (sidDebt > 0.01)
                                  IosStatusPill(label: 'СИД ${fmtMoney(sidDebt)}₽', color: AppTheme.red(context)),
                                if (tokenPay)
                                  IosStatusPill(label: 'Символ. опл.', color: AppTheme.orange(context)),
                                if (debtMonths > 0.1 && (oldestLabel == null || oldestLabel == '—'))
                                  Text(
                                    '≈ ${debtMonths.toStringAsFixed(1)} мес. начисл.',
                                    style: TextStyle(
                                      fontSize: 10,
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                              ],
                            ),
                            if (lastPaidLabel.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                'Посл. оплата: $lastPaidLabel',
                                style: TextStyle(fontSize: 10, color: theme.colorScheme.onSurfaceVariant),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            fmtRub(debt),
                            style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: sevColor),
                          ),
                          Text(
                            'нач. ${fmtRub(charged)}',
                            style: TextStyle(fontSize: 9.5, color: theme.colorScheme.onSurfaceVariant),
                          ),
                          if (paid > 0.01)
                            Text(
                              'опл. +${fmtRub(paid)}',
                              style: TextStyle(fontSize: 9.5, color: AppTheme.green(context), fontWeight: FontWeight.w600),
                            ),
                        ],
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
    );
  }
}
