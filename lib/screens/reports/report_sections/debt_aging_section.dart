import 'dart:math';
import 'package:flutter/material.dart';
import '../../../widgets/ios_ui.dart';
import '../../../utils/app_theme.dart';
import '../report_utils.dart';
import 'section_card.dart';

/// Секция 11: Старение долгов по срокам неоплаты + сегментация дисциплины + Парето (вся база).
class DebtAgingSection extends StatelessWidget {
  final dynamic data;

  const DebtAgingSection({super.key, required this.data});

  Color _bucketColor(BuildContext context, String key, bool isDark) {
    return switch (key) {
      'paying_partial' => AppTheme.accent(context),
      '1_2' => const Color(0xFFF59E0B),
      '3_5' => AppTheme.orange(context),
      '6_11' => AppTheme.red(context),
      '12_plus' => const Color(0xFF7C3AED),
      'never_paid' => isDark ? const Color(0xFF9CA3AF) : const Color(0xFF374151),
      _ => isDark ? Colors.amber.shade300 : Colors.brown,
    };
  }

  Color _segmentColor(BuildContext context, String key, bool isDark) {
    return switch (key) {
      'regular' => AppTheme.green(context),
      'partial' => AppTheme.accent(context),
      'short_delay' => const Color(0xFFF59E0B),
      'delayed' => AppTheme.orange(context),
      'chronic' => AppTheme.red(context),
      'hardcore' => isDark ? const Color(0xFF9CA3AF) : const Color(0xFF374151),
      _ => Colors.grey,
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cs = theme.colorScheme;

    // Поддерживаем новый формат Map (/reports/debt-aging) и старый List.
    final Map<String, dynamic> map = data is Map
        ? Map<String, dynamic>.from(data as Map)
        : <String, dynamic>{
            'aging_groups': data is List ? data : const [],
          };

    final groups = ((map['aging_groups'] as List?) ?? const [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    final segments = ((map['discipline_segments'] as List?) ?? const [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    final pareto = (map['pareto'] as Map?)?.cast<String, dynamic>() ?? {};

    final totalDebtors = (map['total_debtors'] as num?)?.toInt() ??
        groups.fold<int>(0, (s, g) => s + ((g['count'] as num?)?.toInt() ?? 0));
    final grossDebt = (map['gross_debt'] as num?)?.toDouble() ??
        groups.fold<double>(0, (s, g) => s + ((g['total'] as num?)?.toDouble() ?? 0));
    final chronicCount = (map['chronic_debtors_count'] as num?)?.toInt() ?? 0;
    final chronicSum = (map['chronic_debt_sum'] as num?)?.toDouble() ?? 0;
    final chronicShare = (map['chronic_debt_share'] as num?)?.toDouble() ?? 0;
    final courtCount = (map['court_ready_count'] as num?)?.toInt() ?? 0;
    final courtSum = (map['court_ready_sum'] as num?)?.toDouble() ?? 0;
    final sidCount = (map['sid_over_36m_count'] as num?)?.toInt() ?? 0;
    final sidSum = (map['sid_over_36m_sum'] as num?)?.toDouble() ?? 0;
    final isOpenPeriod = map['is_open_period'] == true;
    final overdueTotal = (map['overdue_debt_total'] as num?)?.toDouble() ?? grossDebt;
    final currentDueTotal = (map['current_accrual_due_total'] as num?)?.toDouble() ?? 0;
    final top10Count = (pareto['top10_count'] as num?)?.toInt() ?? 0;
    final top10Share = (pareto['top10_share_pct'] as num?)?.toDouble() ?? 0;
    final top10Debt = (pareto['top10_debt'] as num?)?.toDouble() ?? 0;

    final maxTotal = groups.isNotEmpty
        ? groups.map((g) => (g['total'] as num?)?.toDouble() ?? 0).reduce(max)
        : 1.0;

    return ReportSectionCard(
      icon: Icons.hourglass_bottom,
      title: 'Старение долгов и дисциплина',
      color: Colors.brown,
      subtitle: '$totalDebtors должников · ${fmtRub(grossDebt)} · вся база',
      child: groups.isEmpty && segments.isEmpty
          ? const Center(child: Text('Нет данных', style: TextStyle(fontSize: 13)))
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (isOpenPeriod)
                  IosGlassCard(
                    padding: const EdgeInsets.all(10),
                    margin: const EdgeInsets.only(bottom: 10),
                    tintColor: AppTheme.orange(context).withAlpha(18),
                    child: Text(
                      'Открытый период: просроченный долг ${fmtRub(overdueTotal)} · текущее начисление ${fmtRub(currentDueTotal)}',
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppTheme.orange(context)),
                    ),
                  ),
                // 1. Ключевые инсайты (Парето + Хроники + Судебная готовность + Риск СИД)
                if (top10Count > 0 || chronicCount > 0 || courtCount > 0 || sidCount > 0) ...[
                  IosGlassCard(
                    padding: const EdgeInsets.all(10),
                    margin: const EdgeInsets.only(bottom: 12),
                    tintColor: AppTheme.red(context).withAlpha(15),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (top10Count > 0)
                          Text(
                            'Концентрация (Парето): топ-10% должников ($top10Count ЛС) '
                            'держат ${top10Share.toStringAsFixed(1)}% долга (${fmtRub(top10Debt)})',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.orange(context),
                            ),
                          ),
                        if (chronicCount > 0) ...[
                          if (top10Count > 0) const SizedBox(height: 4),
                          Text(
                            'Хроники (6+ мес. / никогда): $chronicCount ЛС — '
                            '${fmtRub(chronicSum)} (${chronicShare.toStringAsFixed(1)}% всего долга)',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: AppTheme.red(context),
                            ),
                          ),
                        ],
                        if (courtCount > 0) ...[
                          const SizedBox(height: 4),
                          Text(
                            'Готово на судебный приказ: $courtCount ЛС — ${fmtRub(courtSum)}',
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.systemIndigo,
                            ),
                          ),
                        ],
                        if (sidCount > 0) ...[
                          const SizedBox(height: 4),
                          Text(
                            'Риск сгорания по СИД (>36 мес.): $sidCount ЛС — ${fmtRub(sidSum)}',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.red(context),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],

                // 2. Корзины старения по сроку неоплаты
                Text(
                  'По давности неоплаты',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface.withAlpha(185),
                  ),
                ),
                const SizedBox(height: 6),
                ...groups.where((g) => ((g['count'] as num?)?.toInt() ?? 0) > 0).map((g) {
                  final key = g['key']?.toString() ?? '';
                  final count = (g['count'] as num?)?.toInt() ?? 0;
                  final total = (g['total'] as num?)?.toDouble() ?? 0;
                  final shareDebt = (g['share_of_debt'] as num?)?.toDouble() ??
                      (grossDebt > 0 ? total / grossDebt * 100 : 0.0);
                  final hint = g['hint']?.toString() ?? '';
                  final color = _bucketColor(context, key, isDark);

                  return IosGlassCard(
                    margin: const EdgeInsets.only(bottom: 7),
                    padding: const EdgeInsets.all(10),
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
                            const SizedBox(width: 7),
                            Expanded(
                              child: Text(
                                g['label']?.toString() ?? '—',
                                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                              ),
                            ),
                            Text(
                              '$count ЛС',
                              style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '${fmtMoney(total)}₽',
                              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: color),
                            ),
                          ],
                        ),
                        const SizedBox(height: 5),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(3),
                          child: LinearProgressIndicator(
                            value: maxTotal > 0 ? (total / maxTotal).clamp(0.0, 1.0) : 0,
                            backgroundColor: cs.onSurface.withAlpha(18),
                            color: color,
                            minHeight: 5,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                hint,
                                style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            Text(
                              '${shareDebt.toStringAsFixed(1)}% долга',
                              style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: color),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                }),

                // 3. Сегменты дисциплины по всей базе (100% ЛС)
                if (segments.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    'Дисциплина всей базы (${map['total_accounts'] ?? 0} ЛС)',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: cs.onSurface.withAlpha(185),
                    ),
                  ),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(5),
                    child: Row(
                      children: segments
                          .where((s) => ((s['count'] as num?)?.toInt() ?? 0) > 0)
                          .map((s) {
                        final cnt = (s['count'] as num?)?.toInt() ?? 0;
                        final col = _segmentColor(context, s['key']?.toString() ?? '', isDark);
                        return Expanded(
                          flex: cnt.clamp(1, 100000),
                          child: Container(height: 9, color: col),
                        );
                      }).toList(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  ...segments.where((s) => ((s['count'] as num?)?.toInt() ?? 0) > 0).map((s) {
                    final col = _segmentColor(context, s['key']?.toString() ?? '', isDark);
                    final cnt = (s['count'] as num?)?.toInt() ?? 0;
                    final pctAcc = (s['share_of_accounts'] as num?)?.toDouble() ?? 0;
                    final debt = (s['debt'] as num?)?.toDouble() ?? 0;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Row(
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(color: col, shape: BoxShape.circle),
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              s['label']?.toString() ?? '—',
                              style: const TextStyle(fontSize: 11.5),
                            ),
                          ),
                          Text(
                            '$cnt ЛС (${pctAcc.toStringAsFixed(0)}%)',
                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: col),
                          ),
                          if (debt > 0.01) ...[
                            const SizedBox(width: 8),
                            SizedBox(
                              width: 72,
                              child: Text(
                                '${fmtMoney(debt)}₽',
                                textAlign: TextAlign.right,
                                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
                              ),
                            ),
                          ],
                        ],
                      ),
                    );
                  }),
                ],
              ],
            ),
    );
  }
}
