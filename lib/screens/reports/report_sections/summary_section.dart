import 'package:flutter/material.dart';
import '../report_utils.dart';
import 'section_card.dart';

/// Секция 1: Общая финансовая сводка (честные метрики без искажения >100%).
class SummarySection extends StatelessWidget {
  final Map<String, dynamic> data;

  const SummarySection({super.key, required this.data});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cs = theme.colorScheme;

    final uniqueAccounts = (data['unique_accounts'] as num?)?.toInt() ??
        (data['count'] as num?)?.toInt() ?? 0;
    final debtStart = (data['debt_start'] as num?)?.toDouble() ?? 0;
    final totalCharged = (data['total_charged'] as num?)?.toDouble() ?? 0;
    final totalRecalc = (data['total_recalc'] as num?)?.toDouble() ?? 0;
    final totalPaid = (data['total_paid'] as num?)?.toDouble() ?? 0;
    final totalDebt = (data['total_debt'] as num?)?.toDouble() ?? 0;
    final grossDebt = (data['gross_debt'] as num?)?.toDouble() ?? (totalDebt > 0 ? totalDebt : 0);
    final totalOverpay = (data['total_overpayment'] as num?)?.toDouble() ?? 0;
    final debtDelta = (data['debt_delta'] as num?)?.toDouble() ?? (totalDebt - debtStart);

    final debtorsCount = (data['debtors_count'] as num?)?.toInt() ?? 0;
    final overpaidCount = (data['overpaid_count'] as num?)?.toInt() ?? 0;
    final paidAccounts = (data['paid_accounts'] as num?)?.toInt() ?? 0;
    final unpaidAccounts = (data['unpaid_accounts'] as num?)?.toInt() ?? 0;
    final payersShare = (data['payers_share'] as num?)?.toDouble() ??
        (uniqueAccounts > 0 ? paidAccounts / uniqueAccounts * 100 : 0.0);

    final paidCurrent = (data['paid_current'] as num?)?.toDouble() ?? 0;
    final paidOldDebt = (data['paid_old_debt'] as num?)?.toDouble() ?? 0;
    final paidAdvance = (data['paid_advance'] as num?)?.toDouble() ?? 0;

    final collCurrent = (data['collection_current'] as num?)?.toDouble() ??
        (totalCharged > 0 ? (totalPaid / totalCharged * 100).clamp(0.0, 100.0) : 0.0);
    final cashflowRatio = (data['cashflow_ratio'] as num?)?.toDouble() ??
        (totalCharged > 0 ? totalPaid / totalCharged * 100 : 0.0);

    final chronicCount = (data['chronic_debtors_count'] as num?)?.toInt() ?? 0;
    final chronicSum = (data['chronic_debt_sum'] as num?)?.toDouble() ?? 0;
    final chronicShare = (data['chronic_debt_share'] as num?)?.toDouble() ?? 0;

    final deltaDown = debtDelta <= 0.01;
    final collColor = collCurrent >= 80
        ? Colors.green
        : collCurrent >= 50
            ? Colors.orange
            : Colors.red;

    return ReportSectionCard(
      icon: Icons.pie_chart,
      title: 'Общая сводка',
      color: Colors.blue,
      subtitle: '$uniqueAccounts лицевых счетов · баланс и реальная собираемость',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 1. Балансовое уравнение периода
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              color: cs.surfaceContainerHighest.withAlpha(isDark ? 36 : 24),
              border: Border.all(color: cs.onSurface.withAlpha(18)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      'Движение сальдо',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface.withAlpha(180),
                      ),
                    ),
                    const Spacer(),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: (deltaDown ? Colors.green : Colors.red).withAlpha(24),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        '${debtDelta >= 0 ? "+" : "−"}${fmtMoney(debtDelta.abs())}₽',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: deltaDown ? Colors.green : Colors.red,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 12,
                  runSpacing: 6,
                  children: [
                    _balanceChip('На начало', '${fmtMoney(debtStart)}₽', cs.onSurfaceVariant),
                    _balanceChip('Начислено', '+${fmtMoney(totalCharged)}₽', Colors.blue),
                    if (totalRecalc.abs() > 0.01)
                      _balanceChip(
                        'Перерасчёт',
                        '${totalRecalc >= 0 ? "+" : "−"}${fmtMoney(totalRecalc.abs())}₽',
                        Colors.deepOrange,
                      ),
                    _balanceChip('Оплачено', '−${fmtMoney(totalPaid)}₽', Colors.green),
                    _balanceChip(
                      'На конец',
                      '${fmtMoney(totalDebt)}₽',
                      totalDebt > 0 ? Colors.red : Colors.green,
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),

          // 2. Главные KPI без ложных >100%
          Row(
            children: [
              _metricTile(
                theme,
                'Текущая собираемость',
                '${collCurrent.toStringAsFixed(1)}%',
                'закрыто начислений периода',
                collColor,
                Icons.verified_outlined,
              ),
              const SizedBox(width: 8),
              _metricTile(
                theme,
                'Охват плательщиков',
                '${payersShare.toStringAsFixed(1)}%',
                '$paidAccounts из $uniqueAccounts ЛС платили',
                payersShare >= 70 ? Colors.green : payersShare >= 40 ? Colors.orange : Colors.red,
                Icons.people_outline,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              _metricTile(
                theme,
                'Валовой долг',
                '${fmtMoney(grossDebt)}₽',
                totalOverpay > 0 ? 'авансы: ${fmtMoney(totalOverpay)}₽' : '$debtorsCount должников',
                Colors.red,
                Icons.warning_amber_rounded,
              ),
              const SizedBox(width: 8),
              _metricTile(
                theme,
                'Поступления / Начисл.',
                '${cashflowRatio.toStringAsFixed(1)}%',
                cashflowRatio > 100
                    ? 'вкл. старые долги и авансы'
                    : 'всего денег к начисленному',
                Colors.indigo,
                Icons.account_balance_wallet_outlined,
              ),
            ],
          ),

          // 3. Куда пошли деньги (разбивка поступлений)
          if (totalPaid > 0.01) ...[
            const SizedBox(height: 12),
            Text(
              'Структура поступлений (${fmtMoney(totalPaid)}₽)',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: cs.onSurface.withAlpha(180),
              ),
            ),
            const SizedBox(height: 6),
            _paymentStackedBar(paidCurrent, paidOldDebt, paidAdvance),
            const SizedBox(height: 6),
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                _legendDot('Текущие', '${fmtMoney(paidCurrent)}₽', Colors.green),
                if (paidOldDebt > 0.01)
                  _legendDot('Старые долги', '${fmtMoney(paidOldDebt)}₽', Colors.blue),
                if (paidAdvance > 0.01)
                  _legendDot('Аванс', '${fmtMoney(paidAdvance)}₽', Colors.teal),
              ],
            ),
          ],

          // 4. Предупреждение о хронических должниках (6+ мес. / никогда)
          if (chronicCount > 0) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                color: Colors.red.withAlpha(isDark ? 24 : 14),
                border: Border.all(color: Colors.red.withAlpha(55)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.hourglass_disabled_rounded, size: 18, color: Colors.red),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Хронические должники (6+ мес. без оплаты): $chronicCount ЛС держат '
                      '${fmtMoney(chronicSum)}₽ (${chronicShare.toStringAsFixed(1)}% валового долга)',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: isDark ? Colors.red.shade200 : Colors.red.shade900,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],

          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _miniCounter('Платили', paidAccounts, Colors.green),
              _miniCounter('Без оплаты', unpaidAccounts, Colors.orange),
              _miniCounter('Должники', debtorsCount, Colors.red),
              _miniCounter('Аванс', overpaidCount, Colors.teal),
            ],
          ),
        ],
      ),
    );
  }

  Widget _balanceChip(String label, String value, Color color) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: TextStyle(fontSize: 9.5, color: color.withAlpha(185))),
        Text(value, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: color)),
      ],
    );
  }

  Widget _paymentStackedBar(double cur, double oldDebt, double adv) {
    final sum = cur + oldDebt + adv;
    if (sum <= 0.01) return const SizedBox.shrink();
    return ClipRRect(
      borderRadius: BorderRadius.circular(5),
      child: Row(
        children: [
          if (cur > 0.01)
            Expanded(
              flex: (cur / sum * 1000).round().clamp(1, 1000),
              child: Container(height: 8, color: Colors.green),
            ),
          if (oldDebt > 0.01)
            Expanded(
              flex: (oldDebt / sum * 1000).round().clamp(1, 1000),
              child: Container(height: 8, color: Colors.blue),
            ),
          if (adv > 0.01)
            Expanded(
              flex: (adv / sum * 1000).round().clamp(1, 1000),
              child: Container(height: 8, color: Colors.teal),
            ),
        ],
      ),
    );
  }

  Widget _legendDot(String label, String value, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 4),
        Text('$label: $value', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
      ],
    );
  }

  Widget _metricTile(
    ThemeData theme,
    String label,
    String value,
    String hint,
    Color color,
    IconData icon,
  ) {
    final isDark = theme.brightness == Brightness.dark;
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: color.withAlpha(isDark ? 20 : 12),
          border: Border.all(color: color.withAlpha(42)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 15, color: color),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(fontSize: 10.5, color: theme.colorScheme.onSurfaceVariant),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(value, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: color)),
            const SizedBox(height: 2),
            Text(
              hint,
              style: TextStyle(fontSize: 9.5, color: theme.colorScheme.onSurfaceVariant),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }

  Widget _miniCounter(String label, int value, Color color) {
    return Column(
      children: [
        Text('$value', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: color)),
        Text(label, style: TextStyle(fontSize: 10, color: color.withAlpha(190))),
      ],
    );
  }
}
