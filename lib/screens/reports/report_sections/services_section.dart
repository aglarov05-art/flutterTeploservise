import 'dart:math';
import 'package:flutter/material.dart';
import '../../../widgets/ios_ui.dart';
import '../../../utils/app_theme.dart';
import '../report_utils.dart';
import 'section_card.dart';

/// Секция 6: Разбивка по услугам (честное сальдо на конец, корр. сальдо, тек. собираемость и Δ долга).
class ServicesSection extends StatelessWidget {
  final List<Map<String, dynamic>> services;

  const ServicesSection({super.key, required this.services});

  @override
  Widget build(BuildContext context) {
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
      color: AppTheme.orange(context),
      subtitle: '${services.length} услуг · сальдо на конец и текущая собираемость',
      child: services.isEmpty
          ? const Center(child: Text('Нет данных', style: TextStyle(fontSize: 13)))
          : Column(
              children: services.map((s) {
                final charged = (s['charged'] as num?)?.toDouble() ?? 0;
                final paid = (s['paid'] as num?)?.toDouble() ?? 0;
                final recalc = (s['recalc'] as num?)?.toDouble() ?? 0;
                final balAdj = (s['balance_adjustment'] as num?)?.toDouble() ?? 0;
                final debt = (s['debt'] as num?)?.toDouble() ?? 0;
                final debtDelta = (s['debt_delta'] as num?)?.toDouble() ?? 0;
                final collCurrent = (s['collection_current'] as num?)?.toDouble() ??
                    (charged > 0 ? (paid / charged * 100).clamp(0.0, 100.0) : 0.0);
                final color = svcColors[s['key']] ?? Colors.teal;
                final collColor = collCurrent >= 80
                    ? AppTheme.green(context)
                    : collCurrent >= 50
                        ? AppTheme.orange(context)
                        : AppTheme.red(context);

                return IosGlassCard(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(12),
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
                          IosStatusPill(
                            label: 'Тек. сбор ${collCurrent.toStringAsFixed(1)}%',
                            color: collColor,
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
                          Text('Начисл: ${fmtRub(charged)}', style: TextStyle(fontSize: 10.5, color: color)),
                          if (recalc.abs() > 0.005)
                            Text(
                              'Перерасчёт: ${recalc >= 0 ? "+" : "−"}${fmtRub(recalc.abs())}',
                              style: TextStyle(fontSize: 10.5, color: AppTheme.orange(context)),
                            ),
                          if (balAdj.abs() > 0.005)
                            Text(
                              'Корр. сальдо: ${balAdj >= 0 ? "+" : "−"}${fmtRub(balAdj.abs())}',
                              style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: Colors.deepPurple),
                            ),
                          Text('Оплач: ${fmtRub(paid)}', style: TextStyle(fontSize: 10.5, color: AppTheme.green(context))),
                          Text(
                            'Сальдо: ${fmtRub(debt)}',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: debt > 0 ? AppTheme.red(context) : AppTheme.green(context),
                            ),
                          ),
                          if (debtDelta.abs() > 0.005)
                            Text(
                              'Δ ${debtDelta >= 0 ? "+" : "−"}${fmtRub(debtDelta.abs())}',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: debtDelta <= 0 ? AppTheme.green(context) : AppTheme.red(context),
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
