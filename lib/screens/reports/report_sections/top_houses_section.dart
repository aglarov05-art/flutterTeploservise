import 'dart:math';
import 'package:flutter/material.dart';
import '../report_utils.dart';
import 'section_card.dart';

/// Секция 2: Топ домов по долгу (честное сальдо, текущая собираемость, охват, хроники).
class TopHousesSection extends StatelessWidget {
  final List<Map<String, dynamic>> houses;

  const TopHousesSection({super.key, required this.houses});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final maxDebt = houses.isNotEmpty
        ? houses
            .map((h) => (h['gross_debt'] as num?)?.toDouble() ??
                (h['total_debt'] as num?)?.toDouble() ?? 0)
            .reduce(max)
        : 1.0;

    return ReportSectionCard(
      icon: Icons.apartment,
      title: 'Топ домов по долгу',
      color: Colors.orange,
      subtitle: '${houses.length} домов · сальдо на конец, сбор и хроники',
      child: houses.isEmpty
          ? const Center(child: Text('Нет данных', style: TextStyle(fontSize: 13)))
          : Column(
              children: houses.asMap().entries.map((e) {
                final i = e.key;
                final h = e.value;
                final grossDebt = (h['gross_debt'] as num?)?.toDouble() ??
                    (h['total_debt'] as num?)?.toDouble() ?? 0;
                final charged = (h['total_charged'] as num?)?.toDouble() ?? 0;
                final paid = (h['total_paid'] as num?)?.toDouble() ?? 0;
                final count = (h['unique_accounts'] as num?)?.toInt() ??
                    (h['count'] as num?)?.toInt() ?? 0;
                final paidAcc = (h['paid_accounts'] as num?)?.toInt() ?? 0;
                final payersShare = (h['payers_share'] as num?)?.toDouble() ??
                    (count > 0 ? paidAcc / count * 100 : 0.0);
                final coll = (h['collection_current'] as num?)?.toDouble() ??
                    (charged > 0 ? (paid / charged * 100).clamp(0.0, 100.0) : 0.0);
                final chronicCount = (h['chronic_debtors_count'] as num?)?.toInt() ?? 0;
                final chronicShare = (h['chronic_debt_share'] as num?)?.toDouble() ?? 0;

                return Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    color: theme.colorScheme.surfaceContainerHighest.withAlpha(isDark ? 40 : 28),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 26,
                            height: 26,
                            decoration: BoxDecoration(
                              color: Colors.orange.withAlpha(30),
                              borderRadius: BorderRadius.circular(7),
                            ),
                            child: Center(
                              child: Text(
                                '${i + 1}',
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.orange,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Text(
                              h['name'] ?? '',
                              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(
                            '${fmtMoney(grossDebt)}₽',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: grossDebt > 0 ? Colors.red : Colors.green,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 7),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: maxDebt > 0 ? (grossDebt / maxDebt).clamp(0.0, 1.0) : 0,
                          backgroundColor: Colors.grey.withAlpha(30),
                          color: Colors.orange,
                          minHeight: 5,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 10,
                        runSpacing: 3,
                        children: [
                          Text(
                            '$count ЛС (платили $paidAcc · ${payersShare.toStringAsFixed(0)}%)',
                            style: TextStyle(fontSize: 10, color: theme.colorScheme.onSurfaceVariant),
                          ),
                          Text(
                            'Тек. сбор: ${coll.toStringAsFixed(0)}%',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: coll >= 80 ? Colors.green : coll >= 50 ? Colors.orange : Colors.red,
                            ),
                          ),
                          if (chronicCount > 0)
                            Text(
                              'Хроники: $chronicCount (${chronicShare.toStringAsFixed(0)}% долга)',
                              style: const TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: Colors.red,
                              ),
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
