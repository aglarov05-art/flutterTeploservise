import 'package:flutter/material.dart';

import '../../models/cashier_detail_models.dart';
import '../../utils/app_theme.dart';
import '../../utils/money_format.dart';
import '../../widgets/review_common_widgets.dart';

/// История содержит итоги всех месяцев, но услуги только открытого ПД.
class CashierMonthCard extends StatelessWidget {
  const CashierMonthCard({
    super.key,
    required this.period,
    required this.details,
    required this.expanded,
    required this.onToggle,
    required this.onOpenPeriodDoc,
  });

  final CashierPeriodRow period;
  final CashierDocumentDetails details;
  final bool expanded;
  final VoidCallback onToggle;
  final ValueChanged<int> onOpenPeriodDoc;

  @override
  Widget build(BuildContext context) {
    final r = period;
    final accent = AppTheme.accent(context);
    final current = details.id == r.id && r.id > 0;
    final endColor = r.isDebt
        ? AppTheme.red(context)
        : r.isOverpayment
        ? AppTheme.systemMint
        : AppTheme.green(context);
    final adjustment = r.balance - r.computedBalance;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: current ? accent.withAlpha(18) : AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: current
              ? accent.withAlpha(120)
              : AppTheme.glassBorder(context),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            expanded: expanded,
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: onToggle,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  formatPeriodRu(r.periodDate),
                                  style: const TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                if (current)
                                  ReviewStatusBadge(
                                    label: 'Текущий',
                                    icon: Icons.radio_button_checked_rounded,
                                    color: accent,
                                    compact: true,
                                  ),
                              ],
                            ),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                if (r.isOverpayment)
                                  Text(
                                    'Переплата',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: endColor,
                                    ),
                                  ),
                                _amount(
                                  formatRubForUi(
                                    r.isOverpayment
                                        ? r.balance.abs()
                                        : r.balance,
                                  ),
                                  TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w800,
                                    color: endColor,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        expanded
                            ? Icons.keyboard_arrow_up_rounded
                            : Icons.keyboard_arrow_down_rounded,
                        size: 18,
                      ),
                    ],
                  ),
                  const SizedBox(height: 7),
                  _summary(context),
                ],
              ),
            ),
          ),
          if (expanded) ...[
            const Divider(height: 16),
            if (adjustment.abs() >= 0.005)
              Wrap(
                spacing: 4,
                children: [
                  const Text(
                    'Ручная корректировка сальдо',
                    style: TextStyle(fontSize: 12),
                  ),
                  _amount(
                    formatRubForUi(adjustment, showSign: true),
                    TextStyle(fontSize: 12, color: AppTheme.orange(context)),
                  ),
                ],
              ),
            if (current)
              _services(context)
            else if (r.id > 0)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () => onOpenPeriodDoc(r.id),
                  icon: const Icon(Icons.open_in_new_rounded, size: 15),
                  label: const Text('Открыть документ'),
                ),
              )
            else
              const Text('Документ за этот месяц недоступен'),
          ],
        ],
      ),
    );
  }

  Widget _amount(String value, TextStyle style) => FittedBox(
    fit: BoxFit.scaleDown,
    alignment: Alignment.centerLeft,
    child: Text(value, maxLines: 1, softWrap: false, style: style),
  );

  Widget _summary(BuildContext context) {
    final r = period;
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    final fields = [
      (
        r.prevBalance <= -0.005 ? 'Вх. аванс' : 'Вх. долг',
        formatRubForUi(r.prevBalance.abs()),
        muted,
      ),
      ('Начислено', formatRubForUi(r.charged), muted),
      (
        'Оплачено',
        formatRubForUi(r.paid),
        r.paid >= 0.005 ? AppTheme.green(context) : muted,
      ),
      if (r.recalc.abs() >= 0.005)
        (
          'Перерасчёт',
          formatRubForUi(r.recalc, showSign: true),
          AppTheme.orange(context),
        ),
    ];
    const gap = 6.0;
    const size = 12.0;
    final font = MediaQuery.textScalerOf(context).scale(size);
    final longest = fields
        .map((f) => f.$2.length)
        .reduce((a, b) => a > b ? a : b);
    // Вмещаем разряды без уменьшения текста, оставляя запас на подпись.
    final width = font * (longest * .57).clamp(6.3, double.infinity);
    return LayoutBuilder(
      builder: (context, box) {
        final fit = ((box.maxWidth + gap) / (width + gap)).floor();
        final columns = fit >= fields.length
            ? fields.length
            : fit >= 2
            ? 2
            : 1;
        final cell = (box.maxWidth - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: 6,
          children: [
            for (final (label, amount, color) in fields)
              SizedBox(
                width: cell,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label, style: TextStyle(fontSize: 11.5, color: muted)),
                    _amount(
                      amount,
                      TextStyle(
                        fontSize: size,
                        fontWeight: FontWeight.w600,
                        color: color,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _services(BuildContext context) {
    // Локальные операции меняют услуги до пересчёта истории на сервере.
    if (details.ledger.any((e) => e.isPendingLocal && e.docId == period.id)) {
      return const Text(
        'Разбивка обновится после отправки операций.',
        style: TextStyle(fontSize: 12),
      );
    }
    const labelStyle = TextStyle(fontSize: 12);
    final sections = <Widget>[];
    void addSection(
      String title,
      double Function(CashierServiceRow) select, {
      bool signed = false,
    }) {
      final rows = details.services.where((s) => select(s).abs() >= 0.005);
      if (rows.isEmpty) return;
      sections.add(
        Padding(
          padding: EdgeInsets.only(top: sections.isEmpty ? 0 : 6),
          child: Text(
            title,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
          ),
        ),
      );
      for (final s in rows) {
        sections.add(
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Wrap(
              spacing: 6,
              alignment: WrapAlignment.spaceBetween,
              children: [
                Text(s.label, style: labelStyle),
                _amount(
                  formatRubForUi(select(s), showSign: signed),
                  labelStyle,
                ),
              ],
            ),
          ),
        );
      }
    }

    addSection('Начислено по услугам', (s) => s.charged);
    addSection('Перерасчёты по услугам', (s) => s.recalc, signed: true);
    addSection('Оплачено по услугам', (s) => s.paid);
    if (sections.isEmpty) {
      addSection('Остаток по услугам', (s) => s.debtEnd);
    }
    if (sections.isEmpty) {
      return const Text(
        'Нет разбивки по услугам за этот месяц',
        style: labelStyle,
      );
    }
    return Column(
      key: Key('period_services_${period.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: sections,
    );
  }
}
