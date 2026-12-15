import 'package:flutter/material.dart';
import '../../../widgets/ios_ui.dart';
import '../../../utils/app_theme.dart';
import '../report_utils.dart';

/// Автоматическое управленческое резюме «Коротко о главном».
///
/// Читает готовые цифры сформированного отчёта и формулирует 3–5 главных
/// выводов простым человеческим языком для директора, бухгалтера и юриста:
/// вырос или снизился долг, почему поступления выше начислений, какую долю
/// долга держат хронические неплательщики и на чём сосредоточиться.
class ExecutiveInsightsCard extends StatelessWidget {
  final Map<String, dynamic> reportResult;

  const ExecutiveInsightsCard({super.key, required this.reportResult});

  @override
  Widget build(BuildContext context) {
    final insights = _buildInsights(context);
    if (insights.isEmpty) return const SizedBox.shrink();

    final cs = Theme.of(context).colorScheme;

    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const IosSquircleIcon(
                icon: Icons.lightbulb_outline_rounded,
                color: AppTheme.systemIndigo,
                size: 32,
                iconSize: 18,
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Коротко о главном',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
                ),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => showFinanceGlossarySheet(context),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.help_outline_rounded, size: 14, color: cs.primary),
                      const SizedBox(width: 4),
                      Text(
                        'Словарь',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: cs.primary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ...insights.map((ins) => Padding(
                padding: const EdgeInsets.only(bottom: 7),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Icon(ins.icon, size: 15, color: ins.color),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        ins.text,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.35,
                          color: cs.onSurface.withAlpha(225),
                        ),
                      ),
                    ),
                  ],
                ),
              )),
        ],
      ),
    );
  }

  List<_InsightItem> _buildInsights(BuildContext context) {
    final out = <_InsightItem>[];

    final overview = (reportResult['collection_summary'] as Map?)?.cast<String, dynamic>() ??
        (reportResult['summary'] as Map?)?.cast<String, dynamic>();
    final aging = (reportResult['debt_aging'] as Map?)?.cast<String, dynamic>();
    final recalcs = (reportResult['recalc_analysis'] as List?)?.cast<Map<String, dynamic>>();

    if (overview != null && overview.isNotEmpty) {
      final delta = (overview['debt_delta'] as num?)?.toDouble() ?? 0;
      final collCur = (overview['collection_current'] as num?)?.toDouble() ?? 0;
      final cashflow = (overview['cashflow_ratio'] as num?)?.toDouble() ??
          (overview['collection_total'] as num?)?.toDouble() ?? 0;
      final paidAcc = (overview['paid_accounts'] as num?)?.toInt() ?? 0;
      final uniqueAcc = (overview['unique_accounts'] as num?)?.toInt() ?? 0;
      final unpaidAcc = (overview['unpaid_accounts'] as num?)?.toInt() ?? 0;
      final payersShare = (overview['payers_share'] as num?)?.toDouble() ?? 0;
      final paidOld = (overview['paid_old_debt'] as num?)?.toDouble() ??
          (overview['paid_debt'] as num?)?.toDouble() ?? 0;
      final paidAdv = (overview['paid_advance'] as num?)?.toDouble() ?? 0;

      final isOpenPeriod = overview['is_open_period'] == true;
      final overdueDebt = (overview['overdue_debt'] as num?)?.toDouble() ?? 0;
      final currentDue = (overview['current_accrual_due'] as num?)?.toDouble() ?? 0;
      final balAdj = (overview['balance_adjustment'] as num?)?.toDouble() ?? 0;
      final adjCount = (overview['accounts_with_adjustment_count'] as num?)?.toInt() ?? 0;

      if (overview['interval_debt_end'] != null) {
        out.add(_InsightItem(
          Icons.calculate_outlined, AppTheme.systemIndigo, balanceCheckLabel(overview),
        ));
        final archived = (overview['archived_in_range_debt'] as num?)?.toDouble() ?? 0;
        if (archived.abs() >= 0.005) {
          out.add(_InsightItem(
            Icons.archive_outlined, AppTheme.orange(context),
            'В оборотах учтены выбывшие ЛС с долгом ${fmtRub(archived)}. В срезе последнего месяца этих ЛС нет.',
          ));
        }
      }

      if (isOpenPeriod && currentDue > 0.01) {
        out.add(_InsightItem(
          Icons.schedule_rounded,
          AppTheme.orange(context),
          'Открытый расчётный период: просроченный долг прошлых месяцев ${fmtRub(overdueDebt)}, '
          'текущее начисление к оплате — ${fmtRub(currentDue)}.',
        ));
      }

      if (delta.abs() > 0.5) {
        if (delta < 0) {
          out.add(_InsightItem(
            Icons.trending_down_rounded,
            AppTheme.green(context),
            'Портфель долга сократился на ${fmtRub(delta.abs())} — поступления превысили начисления.',
          ));
        } else {
          out.add(_InsightItem(
            Icons.trending_up_rounded,
            AppTheme.red(context),
            'Общий долг вырос на +${fmtRub(delta)} — текущие оплаты не покрыли начисления периода.',
          ));
        }
      }

      if (cashflow > 102 && collCur < 95) {
        out.add(_InsightItem(
          Icons.info_outline_rounded,
          AppTheme.systemIndigo,
          'Приток к начислениям ${cashflow.toStringAsFixed(0)}%, но текущие начисления закрыты на '
          '${collCur.toStringAsFixed(1)}%: ${fmtRub(paidOld)} — погашение старых долгов'
          '${paidAdv > 0.5 ? ', ${fmtRub(paidAdv)} — авансы вперёд' : ''}.',
        ));
      } else if (collCur > 0 || uniqueAcc > 0) {
        out.add(_InsightItem(
          collCur >= 80 ? Icons.check_circle_outline : Icons.warning_amber_rounded,
          collCur >= 80 ? AppTheme.green(context) : AppTheme.orange(context),
          'Текущие начисления закрыты на ${collCur.toStringAsFixed(1)}%. '
          '${uniqueAcc > 0 ? 'Оплатили $paidAcc из $uniqueAcc ЛС (${payersShare.toStringAsFixed(0)}%), без оплаты — $unpaidAcc ЛС.' : ''}',
        ));
      }

      if (balAdj.abs() > 0.005 || adjCount > 0) {
        out.add(_InsightItem(
          Icons.compare_arrows_rounded,
          Colors.deepPurple,
          balAdj.abs() > 0.005
              ? 'Обнаружен разрыв стыка сальдо на ${balAdj >= 0 ? "+" : "−"}${fmtRub(balAdj.abs())}'
                  '${adjCount > 0 ? ' ($adjCount ЛС)' : ''} — проверьте перенос остатков и ручные правки.'
              : 'Обнаружены взаимогасящиеся расхождения стыка сальдо ($adjCount ЛС) — проверьте перенос остатков и ручные правки.',
        ));
      }
    }

    // Хронический долг, суд, риск СИД (>36 мес.) и концентрация Парето.
    final chronicCount = (aging?['chronic_debtors_count'] as num?)?.toInt() ??
        (overview?['chronic_debtors_count'] as num?)?.toInt() ?? 0;
    final chronicSum = (aging?['chronic_debt_sum'] as num?)?.toDouble() ??
        (overview?['chronic_debt_sum'] as num?)?.toDouble() ?? 0;
    final chronicShare = (aging?['chronic_debt_share'] as num?)?.toDouble() ??
        (overview?['chronic_debt_share'] as num?)?.toDouble() ?? 0;
    final courtCount = (aging?['court_ready_count'] as num?)?.toInt() ??
        (overview?['court_ready_count'] as num?)?.toInt() ?? 0;
    final courtSum = (aging?['court_ready_sum'] as num?)?.toDouble() ??
        (overview?['court_ready_sum'] as num?)?.toDouble() ?? 0;
    final sidCount = (aging?['sid_over_36m_count'] as num?)?.toInt() ??
        (overview?['sid_over_36m_count'] as num?)?.toInt() ?? 0;
    final sidSum = (aging?['sid_over_36m_sum'] as num?)?.toDouble() ??
        (overview?['sid_over_36m_sum'] as num?)?.toDouble() ?? 0;
    final pareto = (aging?['pareto'] as Map?)?.cast<String, dynamic>();
    final top10Share = (pareto?['top10_share_pct'] as num?)?.toDouble() ??
        (overview?['top10_debt_share_pct'] as num?)?.toDouble() ?? 0;

    if (chronicCount > 0 && chronicShare >= 20) {
      out.add(_InsightItem(
        Icons.gavel_rounded,
        AppTheme.red(context),
        'На $chronicCount ЛС с хроническим долгом приходится ${chronicShare.toStringAsFixed(0)}% долга (${fmtRub(chronicSum)}). Проверьте историю платежей по этим счетам.',
      ));
    }
    if (courtCount > 0) {
      out.add(_InsightItem(
        Icons.balance_rounded,
        AppTheme.systemIndigo,
        'Готово на судебный приказ: $courtCount ЛС на сумму ${fmtRub(courtSum)}.',
      ));
    }
    if (sidCount > 0 && sidSum > 0.01) {
      out.add(_InsightItem(
        Icons.warning_rounded,
        AppTheme.red(context),
        'Риск сгорания по СИД (>36 мес.): $sidCount ЛС — ${fmtRub(sidSum)} требуют срочного обращения в суд.',
      ));
    }
    if (top10Share >= 40) {
      out.add(_InsightItem(
        Icons.track_changes_rounded,
        AppTheme.orange(context),
        'Высокая концентрация долга: топ-10% самых крупных должников формируют ${top10Share.toStringAsFixed(0)}% всей задолженности — точечная работа с ними даст максимальный возврат.',
      ));
    }

    if (recalcs != null) {
      final anomalies = recalcs.where((r) => r['is_anomaly'] == true).toList();
      if (anomalies.isNotEmpty) {
        final names = anomalies.take(2).map((a) => a['label'] ?? '').join(', ');
        out.add(_InsightItem(
          Icons.sync_problem_rounded,
          AppTheme.orange(context),
          'Крупные перерасчёты (>10% от начислений) по услугам: $names — стоит проверить основания.',
        ));
      }
    }

    return out;
  }
}

class _InsightItem {
  final IconData icon;
  final Color color;
  final String text;
  const _InsightItem(this.icon, this.color, this.text);
}

/// Памятка «Как читать финансовые отчёты» простым языком.
Future<void> showFinanceGlossarySheet(BuildContext context) {
  final cs = Theme.of(context).colorScheme;

  final items = [
    (
      Icons.verified_outlined,
      AppTheme.green(context),
      'Текущая собираемость (0–100%)',
      'Сколько процентов от начислений ЭТОГО месяца реально закрыто жильцами. '
          'Считается отдельно по каждому лицевому счёту: переплата или погашение старого '
          'долга одним жильцом НЕ скрывает неплательщиков.',
    ),
    (
      Icons.people_outline,
      AppTheme.accent(context),
      'Охват плательщиков',
      'Какая доля лицевых счетов вообще внесла деньги в периоде (например, 148 из 420 ЛС = 35%). '
          'Показывает, платят ли массово или «тянут» одни и те же квартиры.',
    ),
    (
      Icons.account_balance_wallet_outlined,
      AppTheme.systemIndigo,
      'Поступления / Начисления (может быть >100%)',
      'Все поступившие деньги делятся на начисления периода. Если показатель равен 238%, '
          'значит жильцы активно гасили старые долги или внесли авансы вперёд. '
          'Ниже всегда показана точная разбивка: текущие / старые долги / аванс.',
    ),
    (
      Icons.warning_amber_rounded,
      AppTheme.red(context),
      'Валовой долг vs Чистое сальдо',
      'Валовой долг — это реальная сумма, которую должны должники (без вычитания чужих переплат). '
          'Чистое сальдо = Валовой долг − Авансы. Чужой аванс не гасит долг неплательщика, '
          'поэтому для контроля дебиторки смотрите на валовой долг.',
    ),
    (
      Icons.hourglass_bottom_rounded,
      Colors.brown,
      'Старение и хронический долг',
      'При длительной недоплате долг может стать хроническим, даже если на лицевой счёт '
          'регулярно поступают деньги. Для счетов без единой оплаты этот статус возможен '
          'уже после трёх расчётных периодов. Доля хронического долга считается по сумме задолженности.',
    ),
    (
      Icons.track_changes_rounded,
      AppTheme.orange(context),
      'Концентрация (правило Парето)',
      'Показывает, какую долю всего долга держат топ-10% самых крупных должников. '
          'Обычно 10% квартир держат 60–80% всей задолженности — взыскание с них даёт главный эффект.',
    ),
    (
      Icons.sync_alt_rounded,
      Colors.teal,
      'Перерасчёты (+ и −)',
      'Знак «+» означает доначисление (увеличивает счёт жильца и сальдо). '
          'Знак «−» означает снятие / скидку / возврат (уменьшает начисления и выручку).',
    ),
    (
      Icons.gavel_rounded,
      AppTheme.red(context),
      'Судебный приказ и СИД (> 36 мес.)',
      'Готовые на судебный приказ — должники, превысившие заданный порог долга и срока просрочки. '
          'Риск СИД — часть долга старше 3 лет (36 мес.), которую должник может заявить к списанию в суде.',
    ),
    (
      Icons.compare_arrows_rounded,
      Colors.deepPurple,
      'Корректировка стыка сальдо (разрывы)',
      'Показывает разницу между фактическим сальдо на конец и расчётным (Начало + Начислено + Перерасчёт − Оплачено). '
          'Возникает при ручных правках остатков или расхождении входящего сальдо между месяцами.',
    ),
    (
      Icons.schedule_rounded,
      AppTheme.orange(context),
      'Открытый период (просрочка vs текущий счёт)',
      'В текущем незакрытом месяце жильцы ещё успеют оплатить до срока: система разделяет '
          'просроченный долг прошлых месяцев и текущее начисление к оплате, чтобы не записывать добросовестных в должники.',
    ),
  ];

  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius)),
    ),
    builder: (ctx) => Container(
      height: MediaQuery.of(ctx).size.height * 0.78,
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius)),
      ),
      child: Column(
        children: [
          IosSheetHeader(
            title: 'Как читать отчёты',
            icon: Icons.menu_book_rounded,
            onClose: () => Navigator.pop(ctx),
          ),
          Expanded(
            child: ListView.separated(
              padding: const EdgeInsets.all(14),
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (_, i) {
                final (icon, color, title, desc) = items[i];
                return IosGlassCard(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      IosSquircleIcon(icon: icon, color: color, size: 32, iconSize: 17),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: color)),
                            const SizedBox(height: 4),
                            Text(desc, style: TextStyle(fontSize: 12, height: 1.4, color: cs.onSurface.withAlpha(215))),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    ),
  );
}
