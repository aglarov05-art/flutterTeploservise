import 'package:flutter/material.dart';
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
    final insights = _buildInsights();
    if (insights.isEmpty) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cs = theme.colorScheme;

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: isDark
              ? [const Color(0xFF1A2234), const Color(0xFF1C1C28)]
              : [const Color(0xFFEEF4FF), const Color(0xFFF6F2FF)],
        ),
        border: Border.all(color: Colors.indigo.withAlpha(isDark ? 70 : 45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: Colors.indigo.withAlpha(28),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(Icons.lightbulb_outline_rounded, color: Colors.indigo, size: 17),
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

  List<_InsightItem> _buildInsights() {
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

      if (delta.abs() > 0.5) {
        if (delta < 0) {
          out.add(_InsightItem(
            Icons.trending_down_rounded,
            Colors.green,
            'Портфель долга сократился на ${fmtMoney(delta.abs())}₽ — поступления превысили начисления.',
          ));
        } else {
          out.add(_InsightItem(
            Icons.trending_up_rounded,
            Colors.red,
            'Общий долг вырос на +${fmtMoney(delta)}₽ — текущие оплаты не покрыли начисления периода.',
          ));
        }
      }

      if (cashflow > 102 && collCur < 95) {
        out.add(_InsightItem(
          Icons.info_outline_rounded,
          Colors.indigo,
          'Приток к начислениям ${cashflow.toStringAsFixed(0)}%, но текущие начисления закрыты на '
          '${collCur.toStringAsFixed(1)}%: ${fmtMoney(paidOld)}₽ — погашение старых долгов'
          '${paidAdv > 0.5 ? ', ${fmtMoney(paidAdv)}₽ — авансы вперёд' : ''}.',
        ));
      } else if (collCur > 0 || uniqueAcc > 0) {
        out.add(_InsightItem(
          collCur >= 80 ? Icons.check_circle_outline : Icons.warning_amber_rounded,
          collCur >= 80 ? Colors.green : Colors.orange,
          'Текущие начисления закрыты на ${collCur.toStringAsFixed(1)}%. '
          '${uniqueAcc > 0 ? 'Оплатили $paidAcc из $uniqueAcc ЛС (${payersShare.toStringAsFixed(0)}%), без оплаты — $unpaidAcc ЛС.' : ''}',
        ));
      }
    }

    // Хронический долг и концентрация Парето (из debt_aging или overview).
    final chronicCount = (aging?['chronic_debtors_count'] as num?)?.toInt() ??
        (overview?['chronic_debtors_count'] as num?)?.toInt() ?? 0;
    final chronicSum = (aging?['chronic_debt_sum'] as num?)?.toDouble() ??
        (overview?['chronic_debt_sum'] as num?)?.toDouble() ?? 0;
    final chronicShare = (aging?['chronic_debt_share'] as num?)?.toDouble() ??
        (overview?['chronic_debt_share'] as num?)?.toDouble() ?? 0;
    final pareto = (aging?['pareto'] as Map?)?.cast<String, dynamic>();
    final top10Share = (pareto?['top10_share_pct'] as num?)?.toDouble() ??
        (overview?['top10_debt_share_pct'] as num?)?.toDouble() ?? 0;

    if (chronicCount > 0 && chronicShare >= 20) {
      out.add(_InsightItem(
        Icons.gavel_rounded,
        Colors.red,
        '${chronicShare.toStringAsFixed(0)}% долга (${fmtMoney(chronicSum)}₽) держат $chronicCount хронических неплательщиков (6+ мес. без оплаты) — здесь нужны претензии и суд, а не общие рассылки.',
      ));
    }
    if (top10Share >= 40) {
      out.add(_InsightItem(
        Icons.track_changes_rounded,
        Colors.deepOrange,
        'Высокая концентрация долга: топ-10% самых крупных должников формируют ${top10Share.toStringAsFixed(0)}% всей задолженности — точечная работа с ними даст максимальный возврат.',
      ));
    }

    if (recalcs != null) {
      final anomalies = recalcs.where((r) => r['is_anomaly'] == true).toList();
      if (anomalies.isNotEmpty) {
        final names = anomalies.take(2).map((a) => a['label'] ?? '').join(', ');
        out.add(_InsightItem(
          Icons.sync_problem_rounded,
          Colors.deepOrange,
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
  final theme = Theme.of(context);
  final cs = theme.colorScheme;

  const items = [
    (
      Icons.verified_outlined,
      Colors.green,
      'Текущая собираемость (0–100%)',
      'Сколько процентов от начислений ЭТОГО месяца реально закрыто жильцами. '
          'Считается отдельно по каждому лицевому счёту: переплата или погашение старого '
          'долга одним жильцом НЕ скрывает неплательщиков.',
    ),
    (
      Icons.people_outline,
      Colors.blue,
      'Охват плательщиков',
      'Какая доля лицевых счетов вообще внесла деньги в периоде (например, 148 из 420 ЛС = 35%). '
          'Показывает, платят ли массово или «тянут» одни и те же квартиры.',
    ),
    (
      Icons.account_balance_wallet_outlined,
      Colors.indigo,
      'Поступления / Начисления (может быть >100%)',
      'Все поступившие деньги делятся на начисления периода. Если показатель равен 238%, '
          'значит жильцы активно гасили старые долги или внесли авансы вперёд. '
          'Ниже всегда показана точная разбивка: текущие / старые долги / аванс.',
    ),
    (
      Icons.warning_amber_rounded,
      Colors.red,
      'Валовой долг vs Чистое сальдо',
      'Валовой долг — это реальная сумма, которую должны должники (без вычитания чужих переплат). '
          'Чистое сальдо = Валовой долг − Авансы. Чужой аванс не гасит долг неплательщика, '
          'поэтому для контроля дебиторки смотрите на валовой долг.',
    ),
    (
      Icons.hourglass_bottom_rounded,
      Colors.brown,
      'Старение долгов и хроники',
      'Группировка должников по числу месяцев подряд без оплаты:\n'
          '• 1–2 мес. — рабочая просрочка (напоминание)\n'
          '• 3–5 мес. — пора направлять претензию\n'
          '• 6–11 мес. и 12+ / Никогда — хронический долг для юриста и суда.',
    ),
    (
      Icons.track_changes_rounded,
      Colors.deepOrange,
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
  ];

  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => Container(
      height: MediaQuery.of(ctx).size.height * 0.78,
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Column(
        children: [
          Center(
            child: Container(
              margin: const EdgeInsets.only(top: 10, bottom: 6),
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: cs.onSurface.withAlpha(45),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 8, 8),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: Colors.indigo.withAlpha(25),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.menu_book_rounded, color: Colors.indigo, size: 20),
                ),
                const SizedBox(width: 10),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Как читать отчёты', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                      Text('Понятная расшифровка финансовых показателей', style: TextStyle(fontSize: 12, color: Colors.grey)),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => Navigator.pop(ctx),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView.separated(
              padding: const EdgeInsets.all(14),
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (_, i) {
                final (icon, color, title, desc) = items[i];
                return Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    color: color.withAlpha(14),
                    border: Border.all(color: color.withAlpha(40)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: color.withAlpha(28),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(icon, color: color, size: 17),
                      ),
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
