import 'dart:math';
import 'package:flutter/material.dart';
import '../../../widgets/ios_ui.dart';
import '../../../utils/app_theme.dart';
import '../../../utils/money_format.dart' show pluralRu;
import '../report_utils.dart';
import 'section_card.dart';

/// Секция 11: Старение долгов по срокам неоплаты + сегментация дисциплины + Парето + суд/СИД (вся база).
class DebtAgingSection extends StatelessWidget {
  final dynamic data;
  final void Function(String key, String label)? onBucketTap;
  final void Function(String key, String label)? onSegmentTap;

  const DebtAgingSection({
    super.key,
    required this.data,
    this.onBucketTap,
    this.onSegmentTap,
  });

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
    final courtMinDebt = (map['court_min_debt'] as num?)?.toDouble() ?? 5000.0;
    final courtMinMonths = (map['court_min_months'] as num?)?.toInt() ?? 3;
    final sidCount = (map['sid_over_36m_count'] as num?)?.toInt() ?? 0;
    final sidSum = (map['sid_over_36m_sum'] as num?)?.toDouble() ?? 0;
    final tokenPayersCount = (map['token_payers_count'] as num?)?.toInt() ?? 0;
    final hasLegalSection = courtCount > 0 ||
        sidCount > 0 ||
        tokenPayersCount > 0 ||
        map.containsKey('court_ready_count') ||
        map.containsKey('sid_over_36m_count');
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
      subtitle: '${pluralRu(totalDebtors, 'должник', 'должника', 'должников')} · ${fmtRub(grossDebt)}',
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
                // 1. Ключевые инсайты (Парето + Хроники)
                if (top10Count > 0 || chronicCount > 0) ...[
                  IosGlassCard(
                    padding: const EdgeInsets.all(10),
                    margin: const EdgeInsets.only(bottom: 10),
                    tintColor: AppTheme.orange(context).withAlpha(15),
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
                            'Хронический долг · $chronicCount ЛС · '
                            '${fmtRub(chronicSum)} (${chronicShare.toStringAsFixed(1)}% долга)',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: AppTheme.red(context),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],

                // 2. Выделенный блок «Судебный конвейер и риск потери денег (СИД 3 года)»
                if (hasLegalSection) ...[
                  IosGlassCard(
                    padding: const EdgeInsets.all(11),
                    margin: const EdgeInsets.only(bottom: 12),
                    tintColor: AppTheme.red(context).withAlpha(isDark ? 24 : 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.gavel_rounded, size: 16, color: AppTheme.red(context)),
                            const SizedBox(width: 6),
                            const Expanded(
                              child: Text(
                                'Судебный конвейер и риск потери денег (СИД 3 года)',
                                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Порог суд. приказа: долг ≥ ${fmtRub(courtMinDebt)} и просрочка ≥ $courtMinMonths мес.',
                          style: TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Готово на судебный приказ: $courtCount ЛС — ${fmtRub(courtSum)}',
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.systemIndigo,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'Риск сгорания по СИД (>36 мес.): $sidCount ЛС — ${fmtRub(sidSum)}',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: sidCount > 0 ? AppTheme.red(context) : cs.onSurfaceVariant,
                          ),
                        ),
                        if (tokenPayersCount > 0) ...[
                          const SizedBox(height: 3),
                          Text(
                            'Символические оплаты (долг растёт): $tokenPayersCount ЛС',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: AppTheme.orange(context),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],

                // 3. Корзины старения по сроку неоплаты
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                        'По давности неоплаты',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: cs.onSurface.withAlpha(185),
                        ),
                    ),
                    if (onBucketTap != null)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppTheme.accent(context).withAlpha(isDark ? 36 : 18),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.touch_app_rounded, size: 12, color: AppTheme.accent(context)),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                'Нажмите для просмотра платежей',
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                  color: AppTheme.accent(context),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                ...groups.where((g) => ((g['count'] as num?)?.toInt() ?? 0) > 0).map((g) {
                  final key = g['key']?.toString() ?? '';
                  final label = g['label']?.toString() ?? '—';
                  final count = (g['count'] as num?)?.toInt() ?? 0;
                  final total = (g['total'] as num?)?.toDouble() ?? 0;
                  final shareDebt = (g['share_of_debt'] as num?)?.toDouble() ??
                      (grossDebt > 0 ? total / grossDebt * 100 : 0.0);
                  final hint = g['hint']?.toString() ?? '';
                  final color = _bucketColor(context, key, isDark);
                  final isClickable = onBucketTap != null && count > 0;

                  final cardContent = Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 9,
                            height: 9,
                            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              label,
                              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(
                            '$count ЛС',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            fmtRub(total),
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: color),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          value: maxTotal > 0 ? (total / maxTotal).clamp(0.0, 1.0) : 0,
                          backgroundColor: cs.onSurface.withAlpha(18),
                          color: color,
                          minHeight: 5,
                        ),
                      ),
                      const SizedBox(height: 6),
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
                          const SizedBox(width: 6),
                          Text(
                            '${shareDebt.toStringAsFixed(1)}% долга',
                            style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: color),
                          ),
                          if (isClickable) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: color.withAlpha(isDark ? 42 : 22),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(color: color.withAlpha(isDark ? 110 : 85), width: 0.8),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.payments_outlined, size: 11, color: color),
                                  const SizedBox(width: 3),
                                  Text(
                                    'Платежи',
                                    style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w700,
                                      color: color,
                                    ),
                                  ),
                                  Icon(Icons.chevron_right_rounded, size: 13, color: color),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  );

                  if (!isClickable) {
                    return IosGlassCard(
                      margin: const EdgeInsets.only(bottom: 7),
                      padding: const EdgeInsets.all(10),
                      child: cardContent,
                    );
                  }

                  return Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: Material(
                        color: Color.alphaBlend(
                          color.withAlpha(isDark ? 20 : 10),
                          cs.surface,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                          side: BorderSide(
                            color: color.withAlpha(isDark ? 90 : 65),
                            width: 1,
                          ),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: () => onBucketTap!(key, label),
                          hoverColor: color.withAlpha(isDark ? 34 : 20),
                          splashColor: color.withAlpha(42),
                          borderRadius: BorderRadius.circular(14),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
                            child: cardContent,
                          ),
                        ),
                      ),
                    ),
                  );
                }),

                // 4. Сегменты дисциплины по всей базе (100% ЛС)
                if (segments.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Дисциплина всей базы (${map['total_accounts'] ?? 0} ЛС)',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: cs.onSurface.withAlpha(185),
                          ),
                        ),
                      ),
                      if (onSegmentTap != null)
                        Text(
                          'Нажмите — жильцы и платежи',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.accent(context),
                          ),
                        ),
                    ],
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
                    final segKey = s['key']?.toString() ?? '';
                    final segLabel = s['label']?.toString() ?? '—';
                    final col = _segmentColor(context, segKey, isDark);
                    final cnt = (s['count'] as num?)?.toInt() ?? 0;
                    final pctAcc = (s['share_of_accounts'] as num?)?.toDouble() ?? 0;
                    final debt = (s['debt'] as num?)?.toDouble() ?? 0;
                    final isClickable = onSegmentTap != null && cnt > 0;
                    final rowChild = Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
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
                              segLabel,
                              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(
                            '$cnt ЛС (${pctAcc.toStringAsFixed(1)}%)',
                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: col),
                          ),
                          if (debt > 0.01) ...[
                            const SizedBox(width: 8),
                            Text(
                              fmtRub(debt),
                              textAlign: TextAlign.right,
                              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
                            ),
                          ],
                          if (isClickable) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                              decoration: BoxDecoration(
                                color: col.withAlpha(isDark ? 36 : 20),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    'Платежи',
                                    style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w700, color: col),
                                  ),
                                  Icon(Icons.chevron_right_rounded, size: 12, color: col),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    );

                    if (!isClickable) return rowChild;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: Material(
                          color: cs.surfaceContainerHighest.withAlpha(isDark ? 60 : 80),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                            side: BorderSide(color: col.withAlpha(isDark ? 70 : 48), width: 0.8),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            hoverColor: col.withAlpha(isDark ? 30 : 18),
                            splashColor: col.withAlpha(38),
                            onTap: () => onSegmentTap!(segKey, segLabel),
                            child: rowChild,
                          ),
                        ),
                      ),
                    );
                  }),
                ],
              ],
            ),
    );
  }
}
