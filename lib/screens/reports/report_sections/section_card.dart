import 'package:flutter/material.dart';
import '../../../utils/app_theme.dart';
import '../../../widgets/ios_ui.dart';
import '../report_utils.dart';

/// Обёртка-карточка для секции отчёта в стиле iOS 27.2.1.
class ReportSectionCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final Color color;
  final String? subtitle;
  final Widget child;

  const ReportSectionCard({
    super.key,
    required this.icon,
    required this.title,
    required this.color,
    required this.child,
    this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 16),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  color.withAlpha(isDark ? 34 : 20),
                  color.withAlpha(isDark ? 10 : 6),
                ],
              ),
            ),
            child: Row(
              children: [
                IosSquircleIcon(
                  icon: icon,
                  color: color,
                  size: 34,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.2,
                          color: theme.colorScheme.onSurface,
                        ),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 1),
                        Text(
                          subtitle!,
                          style: TextStyle(
                            fontSize: 12,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
          Divider(
            height: 0.75,
            thickness: 0.75,
            color: AppTheme.glassBorder(context),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: child,
          ),
        ],
      ),
    );
  }
}

/// Бухгалтерский блок «Сверка каналов поступлений»:
/// Поступило в ПД всего = Касса Pulse + Банковские реестры (2BD9) + Ручные правки (+ расхождение).
class ChannelsReconciliationBlock extends StatelessWidget {
  final Map<String, dynamic> rec;

  const ChannelsReconciliationBlock({super.key, required this.rec});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final pdTotal = (rec['pd_total_paid'] as num?)?.toDouble() ?? 0.0;
    final cashierTotal = (rec['cashier_total'] as num?)?.toDouble() ?? 0.0;
    final cashierCount = ((rec['cashier_tx_count'] ?? rec['cashier_count']) as num?)?.toInt() ?? 0;
    final xlsTotal = (rec['xls_registry_total'] as num?)?.toDouble() ?? 0.0;
    final xlsCount = (rec['xls_registry_count'] as num?)?.toInt() ?? 0;
    final manualTotal = (rec['manual_corrections_total'] as num?)?.toDouble() ?? 0.0;
    final manualCount = (rec['manual_corrections_count'] as num?)?.toInt() ?? 0;
    final diff = (rec['unattributed_diff'] as num?)?.toDouble() ?? 0.0;
    final isExact = (diff * 100).round() == 0;

    return IosGlassCard(
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Сверка каналов поступлений',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface.withAlpha(200),
                  ),
                ),
              ),
              IosStatusPill(
                label: isExact ? 'Сходится' : 'Расхождение',
                color: isExact ? AppTheme.green(context) : AppTheme.orange(context),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            'Поступило в ПД всего = Касса Pulse + Банковские реестры (2BD9) + Ручные правки',
            style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 8),
          _row(
            context,
            'Поступило в ПД всего',
            fmtRub(pdTotal),
            color: cs.primary,
            bold: true,
          ),
          _row(
            context,
            rec.containsKey('cashier_tx_count')
                ? 'Касса Pulse (чеков $cashierCount)'
                : cashierCount > 0 ? 'Касса Pulse ($cashierCount оп.)' : 'Касса Pulse (операции кассира)',
            fmtRub(cashierTotal),
            color: AppTheme.green(context),
          ),
          _row(
            context,
            'Реестры XLS/банк ($xlsCount плат.)',
            fmtRub(xlsTotal),
            color: AppTheme.accent(context),
          ),
          if (manualTotal.abs() > 0.005 ||
              manualCount > 0 ||
              rec.containsKey('manual_corrections_total'))
            _row(
              context,
              manualCount > 0 ? 'Ручные правки ($manualCount оп.)' : 'Ручные правки',
              fmtRub(manualTotal),
              color: AppTheme.systemIndigo,
            ),
          if (!isExact)
            _row(
              context,
              'Нераспределённая разница к ПД',
              '${diff >= 0 ? "+" : ""}${fmtRub(diff)}',
              color: AppTheme.orange(context),
            ),
        ],
      ),
    );
  }

  Widget _row(
    BuildContext context,
    String label,
    String value, {
    required Color color,
    bool bold = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
              color: bold ? color : null,
            ),
          ),
        ],
      ),
    );
  }
}

/// Раскрываемый блок «Аномалии и разрывы сальдо» (`balance_adjustment` + `adjustment_accounts`).
class BalanceAdjustmentBlock extends StatefulWidget {
  final double adjustment;
  final int accountsCount;
  final List<Map<String, dynamic>> accounts;
  final void Function(Map<String, dynamic>)? onPersonTap;

  const BalanceAdjustmentBlock({
    super.key,
    required this.adjustment,
    required this.accountsCount,
    this.accounts = const [],
    this.onPersonTap,
  });

  @override
  State<BalanceAdjustmentBlock> createState() => _BalanceAdjustmentBlockState();
}

class _BalanceAdjustmentBlockState extends State<BalanceAdjustmentBlock> {
  bool _expanded = false;
  bool _showAll = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final hasList = widget.accounts.isNotEmpty;
    final shown = _showAll ? widget.accounts : widget.accounts.take(25).toList();
    final adj = widget.adjustment;

    return IosGlassCard(
      padding: const EdgeInsets.all(10),
      tintColor: Colors.deepPurple.withAlpha(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: hasList ? () => setState(() => _expanded = !_expanded) : null,
            child: Row(
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: const BoxDecoration(color: Colors.deepPurple, shape: BoxShape.circle),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Корр. стыка сальдо (${widget.accountsCount} ЛС)',
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                      ),
                      Text(
                        hasList
                            ? 'Аномалии и разрывы сальдо · нажмите для списка ЛС и месяцев'
                            : 'Аномалии и разрывы сальдо',
                        style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  '${adj >= 0 ? "+" : ""}${fmtRub(adj)}',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: Colors.deepPurple,
                  ),
                ),
                if (hasList) ...[
                  const SizedBox(width: 4),
                  Icon(
                    _expanded ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                    color: Colors.deepPurple,
                  ),
                ],
              ],
            ),
          ),
          if (_expanded && hasList) ...[
            const SizedBox(height: 8),
            Divider(height: 1, color: AppTheme.glassBorder(context)),
            const SizedBox(height: 6),
            ...shown.map((acc) {
              final aAdj = (acc['adjustment'] as num?)?.toDouble() ?? 0.0;
              final months = ((acc['months'] as List?) ?? const [])
                  .whereType<Map>()
                  .map((e) => Map<String, dynamic>.from(e))
                  .toList();
              final address = acc['address']?.toString() ?? '';
              final accNum = acc['account_number']?.toString() ?? '';
              return InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: widget.onPersonTap != null ? () => widget.onPersonTap!(acc) : null,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 2),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              acc['fio']?.toString() ?? '—',
                              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '${aAdj >= 0 ? "+" : ""}${fmtRub(aAdj)}',
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.deepPurple,
                            ),
                          ),
                          if (widget.onPersonTap != null) ...[
                            const SizedBox(width: 2),
                            Icon(Icons.chevron_right, size: 14, color: cs.onSurfaceVariant),
                          ],
                        ],
                      ),
                      Text(
                        [
                          if (address.isNotEmpty) address,
                          if (accNum.isNotEmpty) 'ЛС: $accNum',
                        ].join(' • '),
                        style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (months.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Wrap(
                          spacing: 4,
                          runSpacing: 3,
                          children: months.map((m) {
                            final d = (m['delta'] as num?)?.toDouble() ?? 0.0;
                            final lbl = m['period_label']?.toString() ??
                                formatPeriod(m['period']?.toString());
                            final kind = m['kind']?.toString();
                            final kindHint = kind == 'inter_month'
                                ? 'стык'
                                : (kind == 'intra_month' ? 'внутри мес.' : '');
                            return IosStatusPill(
                              label: '$lbl: ${d >= 0 ? "+" : ""}${fmtRub(d)}'
                                  '${kindHint.isNotEmpty ? " ($kindHint)" : ""}',
                              color: Colors.deepPurple,
                            );
                          }).toList(),
                        ),
                      ],
                    ],
                  ),
                ),
              );
            }),
            if (!_showAll && widget.accounts.length > 25)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => setState(() => _showAll = true),
                  child: Text('Показать все (${widget.accounts.length} ЛС)'),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
