import 'package:flutter/material.dart';
import '../../../widgets/ios_ui.dart';
import '../../../utils/app_theme.dart';
import '../report_utils.dart';
import 'section_card.dart';

/// Секция 1: Общая финансовая сводка (честные метрики без искажения >100%).
class SummarySection extends StatelessWidget {
  final Map<String, dynamic> data;
  final void Function(Map<String, dynamic>)? onPersonTap;

  const SummarySection({super.key, required this.data, this.onPersonTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    final uniqueAccounts = (data['unique_accounts'] as num?)?.toInt() ??
        (data['count'] as num?)?.toInt() ?? 0;
    final debtStart = (data['debt_start'] as num?)?.toDouble() ?? 0;
    final totalCharged = (data['total_charged'] as num?)?.toDouble() ??
        (data['charged'] as num?)?.toDouble() ?? 0;
    final totalRecalc = (data['total_recalc'] as num?)?.toDouble() ??
        (data['recalc'] as num?)?.toDouble() ?? 0;
    final totalPaid = (data['total_paid'] as num?)?.toDouble() ??
        (data['paid'] as num?)?.toDouble() ?? 0;
    final totalDebt = ((data['interval_debt_end'] ?? data['total_debt']) as num?)?.toDouble() ??
        (data['debt_end'] as num?)?.toDouble() ?? 0;
    final grossDebt = ((data['period_end_gross_debt'] ?? data['gross_debt']) as num?)?.toDouble() ?? (totalDebt > 0 ? totalDebt : 0);
    final totalOverpay = (data['total_overpayment'] as num?)?.toDouble() ?? 0;
    final debtDelta = (data['debt_delta'] as num?)?.toDouble() ?? (totalDebt - debtStart);
    final balanceAdjustment = (data['balance_adjustment'] as num?)?.toDouble() ?? 0;
    final adjCount = (data['accounts_with_adjustment_count'] as num?)?.toInt() ?? 0;
    final adjAccounts = ((data['adjustment_accounts'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final isOpenPeriod = data['is_open_period'] == true;
    final overdueDebt = (data['overdue_debt'] as num?)?.toDouble() ?? grossDebt;
    final currentAccrualDue = (data['current_accrual_due'] as num?)?.toDouble() ?? 0;

    final debtorsCount = (data['debtors_count'] as num?)?.toInt() ?? 0;
    final overpaidCount = (data['overpaid_count'] as num?)?.toInt() ?? 0;
    final paidAccounts = (data['paid_accounts'] as num?)?.toInt() ?? 0;
    final unpaidAccounts = (data['unpaid_accounts'] as num?)?.toInt() ?? 0;
    final payersShare = (data['payers_share'] as num?)?.toDouble() ??
        (uniqueAccounts > 0 ? paidAccounts / uniqueAccounts * 100 : 0.0);

    final paidCurrent = (data['paid_current'] as num?)?.toDouble() ?? 0;
    final paidOldDebt = (data['paid_old_debt'] as num?)?.toDouble() ??
        (data['paid_debt'] as num?)?.toDouble() ?? 0;
    final paidAdvance = (data['paid_advance'] as num?)?.toDouble() ?? 0;

    final collCurrent = (data['collection_current'] as num?)?.toDouble() ??
        (totalCharged > 0 ? (totalPaid / totalCharged * 100).clamp(0.0, 100.0) : 0.0);
    final cashflowRatio = (data['cashflow_ratio'] as num?)?.toDouble() ??
        (data['collection_total'] as num?)?.toDouble() ??
        (totalCharged > 0 ? totalPaid / totalCharged * 100 : 0.0);

    final chronicCount = (data['chronic_debtors_count'] as num?)?.toInt() ?? 0;
    final chronicSum = (data['chronic_debt_sum'] as num?)?.toDouble() ?? 0;
    final chronicShare = (data['chronic_debt_share'] as num?)?.toDouble() ?? 0;
    final courtCount = (data['court_ready_count'] as num?)?.toInt() ?? 0;
    final courtSum = (data['court_ready_sum'] as num?)?.toDouble() ?? 0;
    final sidCount = (data['sid_over_36m_count'] as num?)?.toInt() ?? 0;
    final sidSum = (data['sid_over_36m_sum'] as num?)?.toDouble() ?? 0;
    final channelsRec = data['channels_reconciliation'] is Map
        ? Map<String, dynamic>.from(data['channels_reconciliation'] as Map)
        : null;

    final deltaDown = debtDelta <= 0.01;
    final collColor = collCurrent >= 80
        ? AppTheme.green(context)
        : collCurrent >= 50
            ? AppTheme.orange(context)
            : AppTheme.red(context);

    return ReportSectionCard(
      icon: Icons.pie_chart,
      title: 'Общая сводка',
      color: AppTheme.accent(context),
      subtitle: '$uniqueAccounts лицевых счетов · баланс и реальная собираемость',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (isOpenPeriod) ...[
            IosGlassCard(
              padding: const EdgeInsets.all(10),
              margin: const EdgeInsets.only(bottom: 10),
              tintColor: AppTheme.orange(context).withAlpha(18),
              child: Text(
                'Открытый период: просроченный долг ${fmtRub(overdueDebt)} · текущее начисление ${fmtRub(currentAccrualDue)}',
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppTheme.orange(context)),
              ),
            ),
          ],
          // 1. Балансовое уравнение периода
          IosGlassCard(
            padding: const EdgeInsets.all(12),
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
                    IosStatusPill(
                      label: '${debtDelta >= 0 ? "+" : "−"}${fmtRub(debtDelta.abs())}',
                      color: deltaDown ? AppTheme.green(context) : AppTheme.red(context),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 12,
                  runSpacing: 6,
                  children: [
                    _balanceChip('На начало', fmtRub(debtStart), cs.onSurfaceVariant),
                    _balanceChip('Начислено', '+${fmtRub(totalCharged)}', AppTheme.accent(context)),
                    if (totalRecalc.abs() > 0.005)
                      _balanceChip(
                        'Перерасчёт',
                        '${totalRecalc >= 0 ? "+" : "−"}${fmtRub(totalRecalc.abs())}',
                        AppTheme.orange(context),
                      ),
                    if (balanceAdjustment.abs() > 0.005)
                      _balanceChip(
                        'Корр. сальдо',
                        '${balanceAdjustment >= 0 ? "+" : "−"}${fmtRub(balanceAdjustment.abs())}',
                        Colors.deepPurple,
                      ),
                    _balanceChip('Оплачено', '−${fmtRub(totalPaid)}', AppTheme.green(context)),
                    _balanceChip(
                      'На конец',
                      fmtRub(totalDebt),
                      totalDebt > 0 ? AppTheme.red(context) : AppTheme.green(context),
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
                payersShare >= 70
                    ? AppTheme.green(context)
                    : payersShare >= 40
                        ? AppTheme.orange(context)
                        : AppTheme.red(context),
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
                fmtRub(grossDebt),
                totalOverpay > 0 ? 'авансы: ${fmtRub(totalOverpay)}' : '$debtorsCount должников',
                AppTheme.red(context),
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
                AppTheme.systemIndigo,
                Icons.account_balance_wallet_outlined,
              ),
            ],
          ),

          // 3. Куда пошли деньги (разбивка поступлений)
          if (totalPaid > 0.01) ...[
            const SizedBox(height: 12),
            Text(
              'Структура поступлений (${fmtRub(totalPaid)})',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: cs.onSurface.withAlpha(180),
              ),
            ),
            const SizedBox(height: 6),
            _paymentStackedBar(context, paidCurrent, paidOldDebt, paidAdvance),
            const SizedBox(height: 6),
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                _legendDot('Текущие', fmtRub(paidCurrent), AppTheme.green(context)),
                if (paidOldDebt > 0.01)
                  _legendDot('Старые долги', fmtRub(paidOldDebt), AppTheme.accent(context)),
                if (paidAdvance > 0.01)
                  _legendDot('Аванс', fmtRub(paidAdvance), Colors.teal),
              ],
            ),
          ],

          // 4. Аномалии и разрывы сальдо (раскрываемый список ЛС и месяцев)
          if (balanceAdjustment.abs() > 0.005 || adjCount > 0 || adjAccounts.isNotEmpty) ...[
            const SizedBox(height: 12),
            BalanceAdjustmentBlock(
              adjustment: balanceAdjustment,
              accountsCount: adjCount > 0 ? adjCount : adjAccounts.length,
              accounts: adjAccounts,
              onPersonTap: onPersonTap,
            ),
          ],

          // 5. Сверка каналов поступлений
          if (channelsRec != null) ...[
            const SizedBox(height: 12),
            ChannelsReconciliationBlock(rec: channelsRec),
          ],

          // 6. Хроники, судебная готовность и риск СИД
          if (chronicCount > 0 || courtCount > 0 || sidCount > 0) ...[
            const SizedBox(height: 12),
            IosGlassCard(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              tintColor: AppTheme.red(context).withAlpha(15),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (chronicCount > 0)
                    Row(
                      children: [
                        Icon(Icons.hourglass_disabled_rounded, size: 18, color: AppTheme.red(context)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Хронические должники (6+ мес. без оплаты): $chronicCount ЛС держат '
                            '${fmtRub(chronicSum)} (${chronicShare.toStringAsFixed(1)}% валового долга)',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: AppTheme.red(context),
                            ),
                          ),
                        ),
                      ],
                    ),
                  if (courtCount > 0) ...[
                    if (chronicCount > 0) const SizedBox(height: 4),
                    Text(
                      'На судебный приказ: $courtCount ЛС · ${fmtRub(courtSum)}',
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.systemIndigo,
                      ),
                    ),
                  ],
                  if (sidCount > 0) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Риск СИД (>36 мес.): $sidCount ЛС · ${fmtRub(sidSum)}',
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

          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _miniCounter('Платили', paidAccounts, AppTheme.green(context)),
              _miniCounter('Без оплаты', unpaidAccounts, AppTheme.orange(context)),
              _miniCounter('Должники', debtorsCount, AppTheme.red(context)),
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

  Widget _paymentStackedBar(BuildContext context, double cur, double oldDebt, double adv) {
    final sum = cur + oldDebt + adv;
    if (sum <= 0.01) return const SizedBox.shrink();
    return ClipRRect(
      borderRadius: BorderRadius.circular(5),
      child: Row(
        children: [
          if (cur > 0.01)
            Expanded(
              flex: (cur / sum * 1000).round().clamp(1, 1000),
              child: Container(height: 8, color: AppTheme.green(context)),
            ),
          if (oldDebt > 0.01)
            Expanded(
              flex: (oldDebt / sum * 1000).round().clamp(1, 1000),
              child: Container(height: 8, color: AppTheme.accent(context)),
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
    return Expanded(
      child: IosGlassCard(
        padding: const EdgeInsets.all(12),
        tintColor: color.withAlpha(12),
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
            Text(
              value,
              style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800, color: color),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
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
