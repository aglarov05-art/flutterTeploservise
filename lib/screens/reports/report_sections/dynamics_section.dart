import 'dart:math';
import 'package:flutter/material.dart';
import '../../../widgets/ios_ui.dart';
import '../../../utils/app_theme.dart';
import '../report_utils.dart';
import 'section_card.dart';

/// Секция 5: Честная помесячная динамика (текущая собираемость, охват ЛС,
/// структура поступлений, корректировка сальдо, статус открытого месяца и хроники).
class DynamicsSection extends StatelessWidget {
  final List<Map<String, dynamic>> periods;

  const DynamicsSection({super.key, required this.periods});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final totals = monthlyIntervalTotals(periods);
    double maxVal = 1;
    for (final p in periods) {
      final ch = (p['total_charged'] as num?)?.toDouble() ?? 0;
      final pd = (p['total_paid'] as num?)?.toDouble() ?? 0;
      maxVal = max(maxVal, max(ch, pd));
    }

    return ReportSectionCard(
      icon: Icons.show_chart,
      title: 'Динамика по периодам',
      color: Colors.cyan,
      subtitle: '${periods.length} мес. · текущая собираемость, охват и хроники',
      child: periods.isEmpty
          ? const Center(child: Text('Нет данных', style: TextStyle(fontSize: 13)))
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (totals != null) ...[
                  Text(monthlyIntervalLabel(totals),
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  Text(
                    'Начислено ${fmtRub((totals['total_charged'] as num).toDouble())}, '
                    'оплачено ${fmtRub((totals['total_paid'] as num).toDouble())}. '
                    '${balanceCheckLabel(totals)}',
                    style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                  ),
                  const SizedBox(height: 10),
                ],
                ...periods.map((p) {
                final charged = (p['total_charged'] as num?)?.toDouble() ?? 0;
                final paid = (p['total_paid'] as num?)?.toDouble() ?? 0;
                final recalc = (p['total_recalc'] as num?)?.toDouble() ?? 0;
                final balAdj = (p['balance_adjustment'] as num?)?.toDouble() ?? 0;
                final openingGap = (p['opening_gap'] as num?)?.toDouble() ?? 0;
                final adjCount = (p['accounts_with_adjustment_count'] as num?)?.toInt() ?? 0;
                final isOpen = p['is_open_period'] == true;
                final debtEnd = (p['total_debt'] as num?)?.toDouble() ?? 0;
                final grossDebt = (p['gross_debt'] as num?)?.toDouble() ?? (debtEnd > 0 ? debtEnd : 0);
                final debtDelta = (p['debt_delta'] as num?)?.toDouble() ?? 0;

                final count = (p['count'] as num?)?.toInt() ?? 0;
                final paidAcc = (p['paid_accounts'] as num?)?.toInt() ?? 0;
                final unpaidAcc = (p['unpaid_accounts'] as num?)?.toInt() ?? 0;
                final payersShare = (p['payers_share'] as num?)?.toDouble() ??
                    (count > 0 ? paidAcc / count * 100 : 0.0);

                final rates = monthlyRates(p);
                final collCurrent = rates.collection;
                final cashflow = rates.cashflow;

                final paidCur = (p['paid_current'] as num?)?.toDouble() ?? 0;
                final paidOld = (p['paid_old_debt'] as num?)?.toDouble() ?? 0;
                final paidAdv = (p['paid_advance'] as num?)?.toDouble() ?? 0;

                final repeatPayers = (p['repeat_payers'] as num?)?.toInt() ?? 0;
                final returnedPayers = (p['returned_payers'] as num?)?.toInt() ?? 0;
                final chronicCount = (p['chronic_debtors_count'] as num?)?.toInt() ?? 0;
                final chronicSum = (p['chronic_debt_sum'] as num?)?.toDouble() ?? 0;
                final chronicShare = (p['chronic_debt_share'] as num?)?.toDouble() ?? 0;

                final collColor = collCurrent >= 80
                    ? AppTheme.green(context)
                    : collCurrent >= 50
                        ? AppTheme.orange(context)
                        : AppTheme.red(context);
                final deltaGood = debtDelta <= 0.01;

                return IosGlassCard(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Заголовок месяца + статус Открыт + дельта долга
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            p['period_label'] ?? formatPeriod(p['period']?.toString()),
                            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                          ),
                          Text('$count ЛС', style: TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant)),
                          if (isOpen)
                            IosStatusPill(label: 'Открыт', color: AppTheme.orange(context)),
                          IosStatusPill(
                            label: 'Сальдо ${debtDelta >= 0 ? "+" : "−"}${fmtRub(debtDelta.abs())}',
                            color: deltaGood ? AppTheme.green(context) : AppTheme.red(context),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),

                      // Полосы Начислено / Оплачено
                      _miniBar('Начисл.', charged, maxVal, AppTheme.accent(context), theme),
                      const SizedBox(height: 4),
                      _miniBar('Оплач.', paid, maxVal, AppTheme.green(context), theme),
                      if (recalc.abs() > 0.005) ...[
                        const SizedBox(height: 3),
                        Text(
                          'Перерасчёт: ${recalc >= 0 ? "+" : "−"}${fmtRub(recalc.abs())}',
                          style: TextStyle(fontSize: 10, color: AppTheme.orange(context)),
                        ),
                      ],
                      if (balAdj.abs() > 0.005 || openingGap.abs() > 0.005) ...[
                        const SizedBox(height: 3),
                        Text(
                          [
                            if (balAdj.abs() > 0.005)
                              'Корр. сальдо: ${balAdj >= 0 ? "+" : "−"}${fmtRub(balAdj.abs())}'
                                  '${adjCount > 0 ? " ($adjCount ЛС)" : ""}',
                            if (openingGap.abs() > 0.005)
                              'Стык вх. сальдо: ${openingGap >= 0 ? "+" : "−"}${fmtRub(openingGap.abs())}',
                          ].join(' · '),
                          style: const TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: Colors.deepPurple,
                          ),
                        ),
                      ],
                      const SizedBox(height: 8),

                      // 3 честных показателя
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          _pill('Тек. сбор: ${collCurrent.toStringAsFixed(1)}%', collColor),
                          _pill(
                            'Платили: $paidAcc/$count (${payersShare.toStringAsFixed(0)}%)',
                            payersShare >= 70 ? AppTheme.green(context) : payersShare >= 40 ? AppTheme.orange(context) : AppTheme.red(context),
                          ),
                          _pill(
                            'Поступ./Нач.: ${cashflow.toStringAsFixed(0)}%',
                            cashflow > 100 ? AppTheme.accent(context) : Colors.blueGrey,
                          ),
                        ],
                      ),

                      // Разбивка поступлений месяца
                      if (paid > 0.01 && (paidCur > 0.01 || paidOld > 0.01 || paidAdv > 0.01)) ...[
                        const SizedBox(height: 7),
                        _stackedBar(context, paidCur, paidOld, paidAdv),
                        const SizedBox(height: 4),
                        Text(
                          'Деньги: текущие ${fmtRub(paidCur)}'
                          '${paidOld > 0.01 ? ' · долги ${fmtRub(paidOld)}' : ''}'
                          '${paidAdv > 0.01 ? ' · аванс ${fmtRub(paidAdv)}' : ''}',
                          style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant),
                        ),
                      ],

                      // Плательщики (постоянные vs вернулись) и хроники
                      const SizedBox(height: 5),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Сальдо ${fmtRub(debtEnd)}'
                              '${(grossDebt - debtEnd).abs() >= 0.005 ? ' · валовой долг ${fmtRub(grossDebt)}' : ''}'
                              '${unpaidAcc > 0 ? ' · $unpaidAcc не платили' : ''}',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: grossDebt > 0 ? AppTheme.red(context) : AppTheme.green(context),
                              ),
                            ),
                          ),
                          if (repeatPayers > 0 || returnedPayers > 0)
                            Text(
                              'пост. $repeatPayers · верн. $returnedPayers',
                              style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant),
                            ),
                        ],
                      ),
                      if (chronicCount > 0) ...[
                        const SizedBox(height: 3),
                        Text(
                          'Хронический долг · $chronicCount ЛС · ${fmtRub(chronicSum)} (${chronicShare.toStringAsFixed(1)}% долга)',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.red(context).withAlpha(210),
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              }),
            ],
            ),
    );
  }

  Widget _pill(String text, Color color) {
    return IosStatusPill(label: text, color: color);
  }

  Widget _stackedBar(BuildContext context, double cur, double oldDebt, double adv) {
    final sum = cur + oldDebt + adv;
    if (sum <= 0.01) return const SizedBox.shrink();
    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: Row(
        children: [
          if (cur > 0.01)
            Expanded(
              flex: (cur / sum * 1000).round().clamp(1, 1000),
              child: Container(height: 5, color: AppTheme.green(context)),
            ),
          if (oldDebt > 0.01)
            Expanded(
              flex: (oldDebt / sum * 1000).round().clamp(1, 1000),
              child: Container(height: 5, color: AppTheme.accent(context)),
            ),
          if (adv > 0.01)
            Expanded(
              flex: (adv / sum * 1000).round().clamp(1, 1000),
              child: Container(height: 5, color: Colors.teal),
            ),
        ],
      ),
    );
  }

  Widget _miniBar(String label, double value, double maxVal, Color color, ThemeData theme) {
    return Row(
      children: [
        SizedBox(
          width: 52,
          child: Text(label, style: TextStyle(fontSize: 10, color: theme.colorScheme.onSurfaceVariant)),
        ),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: maxVal > 0 ? (value / maxVal).clamp(0.0, 1.0) : 0,
              backgroundColor: Colors.grey.withAlpha(30),
              color: color,
              minHeight: 7,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          fmtRub(value),
          textAlign: TextAlign.right,
          style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: color),
        ),
      ],
    );
  }
}
