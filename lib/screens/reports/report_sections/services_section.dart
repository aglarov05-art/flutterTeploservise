import 'dart:math';
import 'package:flutter/material.dart';
import '../report_utils.dart';
import 'section_card.dart';

/// Секция 6: Разбивка по услугам (честное сальдо на конец, тек. собираемость и Δ долга).
class ServicesSection extends StatelessWidget {
  final List<Map<String, dynamic>> services;

  const ServicesSection({super.key, required this.services});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final maxCharged = services.isNotEmpty
        ? services.map((s) => (s['charged'] as num?)?.toDouble() ?? 0).reduce(max)
        : 1.0;

    const svcColors = <String, Color>{
      'heating': Color(0xFFEF5350),
      'hot_water': Color(0xFFFFA726),
      'maintenance': Color(0xFF42A5F5),
      'waste': Color(0xFF8D6E63),
      'odn_electricity': Color(0xFFFFB300),
      'odn_water': Color(0xFF26C6DA),
    };

    return ReportSectionCard(
      icon: Icons.category,
      title: 'Разбивка по услугам',
      color: Colors.amber,
      subtitle: '${services.length} услуг · сальдо на конец и текущая собираемость',
      child: services.isEmpty
          ? const Center(child: Text('Нет данных', style: TextStyle(fontSize: 13)))
          : Column(
              children: services.map((s) {
                final charged = (s['charged'] as num?)?.toDouble() ?? 0;
                final paid = (s['paid'] as num?)?.toDouble() ?? 0;
                final debt = (s['debt'] as num?)?.toDouble() ?? 0;
                final debtDelta = (s['debt_delta'] as num?)?.toDouble() ?? 0;
                final collCurrent = (s['collection_current'] as num?)?.toDouble() ??
                    (charged > 0 ? (paid / charged * 100).clamp(0.0, 100.0) : 0.0);
                final color = svcColors[s['key']] ?? Colors.teal;

                return Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    color: color.withAlpha(isDark ? 15 : 8),
                    border: Border.all(color: color.withAlpha(30)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              s['label'] ?? '',
                              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: color),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: (collCurrent >= 80 ? Colors.green : collCurrent >= 50 ? Colors.orange : Colors.red).withAlpha(22),
                              borderRadius: BorderRadius.circular(7),
                            ),
                            child: Text(
                              'Тек. сбор ${collCurrent.toStringAsFixed(0)}%',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: collCurrent >= 80 ? Colors.green : collCurrent >= 50 ? Colors.orange : Colors.red,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          value: maxCharged > 0 ? (charged / maxCharged).clamp(0.0, 1.0) : 0,
                          backgroundColor: Colors.grey.withAlpha(30),
                          color: color,
                          minHeight: 7,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 12,
                        runSpacing: 4,
                        children: [
                          Text('Начисл: ${fmtMoney(charged)}₽', style: TextStyle(fontSize: 10.5, color: color)),
                          Text('Оплач: ${fmtMoney(paid)}₽', style: const TextStyle(fontSize: 10.5, color: Colors.green)),
                          Text(
                            'Сальдо: ${fmtMoney(debt)}₽',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: debt > 0 ? Colors.red : Colors.green,
                            ),
                          ),
                          if (debtDelta.abs() > 0.01)
                            Text(
                              'Δ ${debtDelta >= 0 ? "+" : "−"}${fmtMoney(debtDelta.abs())}₽',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: debtDelta <= 0 ? Colors.green : Colors.red,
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
