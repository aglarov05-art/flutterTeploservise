import 'dart:math';
import 'package:flutter/material.dart';
import '../report_utils.dart';
import 'section_card.dart';

/// Секция 5: Честная помесячная динамика (текущая собираемость, охват ЛС,
/// структура поступлений, постоянные vs вернувшиеся плательщики и хроники).
class DynamicsSection extends StatelessWidget {
  final List<Map<String, dynamic>> periods;

  const DynamicsSection({super.key, required this.periods});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cs = theme.colorScheme;

    // Масштабируем полосы от max(charged, paid), чтобы полоса оплат не вылезала.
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
              children: periods.map((p) {
                final charged = (p['total_charged'] as num?)?.toDouble() ?? 0;
                final paid = (p['total_paid'] as num?)?.toDouble() ?? 0;
                final recalc = (p['total_recalc'] as num?)?.toDouble() ?? 0;
                final debtEnd = (p['total_debt'] as num?)?.toDouble() ?? 0;
                final grossDebt = (p['gross_debt'] as num?)?.toDouble() ?? (debtEnd > 0 ? debtEnd : 0);
                final debtDelta = (p['debt_delta'] as num?)?.toDouble() ?? 0;

                final count = (p['count'] as num?)?.toInt() ?? 0;
                final paidAcc = (p['paid_accounts'] as num?)?.toInt() ?? 0;
                final unpaidAcc = (p['unpaid_accounts'] as num?)?.toInt() ?? 0;
                final payersShare = (p['payers_share'] as num?)?.toDouble() ??
                    (count > 0 ? paidAcc / count * 100 : 0.0);

                final collCurrent = (p['collection_current'] as num?)?.toDouble() ??
                    (charged > 0 ? (paid / charged * 100).clamp(0.0, 100.0) : 0.0);
                final cashflow = (p['cashflow_ratio'] as num?)?.toDouble() ??
                    (charged > 0 ? paid / charged * 100 : 0.0);

                final paidCur = (p['paid_current'] as num?)?.toDouble() ?? 0;
                final paidOld = (p['paid_old_debt'] as num?)?.toDouble() ?? 0;
                final paidAdv = (p['paid_advance'] as num?)?.toDouble() ?? 0;

                final repeatPayers = (p['repeat_payers'] as num?)?.toInt() ?? 0;
                final returnedPayers = (p['returned_payers'] as num?)?.toInt() ?? 0;
                final chronicCount = (p['chronic_debtors_count'] as num?)?.toInt() ?? 0;
                final chronicSum = (p['chronic_debt_sum'] as num?)?.toDouble() ?? 0;
                final chronicShare = (p['chronic_debt_share'] as num?)?.toDouble() ?? 0;

                final collColor = collCurrent >= 80
                    ? Colors.green
                    : collCurrent >= 50
                        ? Colors.orange
                        : Colors.red;
                final deltaGood = debtDelta <= 0.01;

                return Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    color: cs.surfaceContainerHighest.withAlpha(isDark ? 34 : 22),
                    border: Border.all(color: cs.onSurface.withAlpha(16)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Заголовок месяца + дельта долга
                      Row(
                        children: [
                          Text(
                            p['period_label'] ?? formatPeriod(p['period']?.toString()),
                            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(width: 6),
                          Text('$count ЛС', style: TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant)),
                          const Spacer(),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: (deltaGood ? Colors.green : Colors.red).withAlpha(22),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              'Долг ${debtDelta >= 0 ? "+" : "−"}${fmtMoney(debtDelta.abs())}₽',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: deltaGood ? Colors.green : Colors.red,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),

                      // Полосы Начислено / Оплачено
                      _miniBar('Начисл.', charged, maxVal, Colors.blue, theme),
                      const SizedBox(height: 4),
                      _miniBar('Оплач.', paid, maxVal, Colors.green, theme),
                      if (recalc.abs() > 0.01) ...[
                        const SizedBox(height: 3),
                        Text(
                          'Перерасчёт: ${recalc >= 0 ? "+" : "−"}${fmtMoney(recalc.abs())}₽',
                          style: const TextStyle(fontSize: 10, color: Colors.deepOrange),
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
                            payersShare >= 70 ? Colors.green : payersShare >= 40 ? Colors.orange : Colors.red,
                          ),
                          _pill(
                            'Поступ./Нач.: ${cashflow.toStringAsFixed(0)}%',
                            cashflow > 100 ? Colors.indigo : Colors.blueGrey,
                          ),
                        ],
                      ),

                      // Разбивка поступлений месяца
                      if (paid > 0.01 && (paidCur > 0.01 || paidOld > 0.01 || paidAdv > 0.01)) ...[
                        const SizedBox(height: 7),
                        _stackedBar(paidCur, paidOld, paidAdv),
                        const SizedBox(height: 4),
                        Text(
                          'Деньги: текущие ${fmtMoney(paidCur)}₽'
                          '${paidOld > 0.01 ? ' · долги ${fmtMoney(paidOld)}₽' : ''}'
                          '${paidAdv > 0.01 ? ' · аванс ${fmtMoney(paidAdv)}₽' : ''}',
                          style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant),
                        ),
                      ],

                      // Плательщики (постоянные vs вернулись) и хроники
                      const SizedBox(height: 5),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Сальдо: ${fmtMoney(grossDebt)}₽'
                              '${unpaidAcc > 0 ? ' · $unpaidAcc не платили' : ''}',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: grossDebt > 0 ? Colors.red : Colors.green,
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
                          'Хроники 6+ мес.: $chronicCount ЛС · ${fmtMoney(chronicSum)}₽ (${chronicShare.toStringAsFixed(0)}% долга)',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: Colors.red.withAlpha(210),
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              }).toList(),
            ),
    );
  }

  Widget _pill(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withAlpha(22),
        borderRadius: BorderRadius.circular(7),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: color),
      ),
    );
  }

  Widget _stackedBar(double cur, double oldDebt, double adv) {
    final sum = cur + oldDebt + adv;
    if (sum <= 0.01) return const SizedBox.shrink();
    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: Row(
        children: [
          if (cur > 0.01)
            Expanded(
              flex: (cur / sum * 1000).round().clamp(1, 1000),
              child: Container(height: 5, color: Colors.green),
            ),
          if (oldDebt > 0.01)
            Expanded(
              flex: (oldDebt / sum * 1000).round().clamp(1, 1000),
              child: Container(height: 5, color: Colors.blue),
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
        SizedBox(
          width: 70,
          child: Text(
            '${fmtMoney(value)}₽',
            textAlign: TextAlign.right,
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color),
          ),
        ),
      ],
    );
  }
}
