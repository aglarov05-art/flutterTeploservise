import 'package:flutter/material.dart';
import '../report_utils.dart';
import 'section_card.dart';

/// Секция 8: Лучшие плательщики (по регулярности за историю и отсутствию долга).
class BestPayersSection extends StatelessWidget {
  final List items;
  final void Function(Map<String, dynamic>)? onPersonTap;

  const BestPayersSection({super.key, required this.items, this.onPersonTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return ReportSectionCard(
      icon: Icons.star,
      title: 'Лучшие плательщики',
      color: Colors.purple,
      subtitle: '${items.length} абонентов · без долга, по регулярности оплат',
      child: items.isEmpty
          ? const Center(child: Text('Нет данных', style: TextStyle(fontSize: 13)))
          : Column(
              children: items.asMap().entries.map((e) {
                final i = e.key;
                final d = e.value as Map<String, dynamic>;
                final regularity = (d['regularity_pct'] as num?)?.toDouble() ??
                    (d['_pay_percent'] as num?)?.toDouble() ?? 0;
                final paidMonths = (d['paid_months'] as num?)?.toInt() ?? 0;
                final totalMonths = (d['total_months'] as num?)?.toInt() ?? 0;
                final paidAll = (d['total_paid_all_time'] as num?)?.toDouble() ??
                    (d['total_paid'] as num?)?.toDouble() ?? 0;
                final debtEnd = (d['total_debt_end'] as num?)?.toDouble() ?? 0;
                final locationName = d['location_name']?.toString() ?? '';
                final address = d['address']?.toString() ?? '';

                String medal = '';
                if (i == 0) medal = '🥇';
                if (i == 1) medal = '🥈';
                if (i == 2) medal = '🥉';

                return InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: onPersonTap != null ? () => onPersonTap!(d) : null,
                  child: Container(
                    margin: const EdgeInsets.only(bottom: 4),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      color: i < 3 ? Colors.purple.withAlpha(isDark ? 15 : 8) : Colors.transparent,
                    ),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 30,
                          child: Text(
                            medal.isNotEmpty ? medal : '${i + 1}',
                            style: TextStyle(
                              fontSize: medal.isNotEmpty ? 18 : 11,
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
                                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (locationName.isNotEmpty)
                                Text(
                                  '🏠 $locationName',
                                  style: TextStyle(fontSize: 10, color: theme.colorScheme.onSurfaceVariant),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              if (address.isNotEmpty)
                                Text(
                                  '📍 $address',
                                  style: TextStyle(fontSize: 10, color: theme.colorScheme.onSurfaceVariant),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              Text(
                                'Оплачено всего: ${fmtMoney(paidAll)}₽'
                                '${debtEnd < -0.01 ? ' · аванс ${fmtMoney(debtEnd.abs())}₽' : ' · без долга'}',
                                style: TextStyle(fontSize: 10, color: theme.colorScheme.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                              decoration: BoxDecoration(
                                color: Colors.purple.withAlpha(22),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                '${regularity.toStringAsFixed(0)}%',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.purple,
                                ),
                              ),
                            ),
                            if (totalMonths > 0)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(
                                  '$paidMonths/$totalMonths мес.',
                                  style: TextStyle(fontSize: 9.5, color: theme.colorScheme.onSurfaceVariant),
                                ),
                              ),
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
