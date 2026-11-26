import 'package:flutter/material.dart';

import '../../models/cashier_detail_models.dart';
import '../../utils/app_theme.dart';
import '../../utils/money_format.dart';
import '../../widgets/ios_ui.dart';
import '../../widgets/review_common_widgets.dart';

/// Единая история лицевого счёта и документа с вкладками `ReviewFilterPillBar`:
/// - **События** (банковская выписка + локальные pending-платежи, фильтры, поиск)
/// - **По месяцам** (формула строки БЕЗ бага двойного минуса, переход на период)
/// - **Журнал кассира** (группировка по `tx_group_id`, автор, `old → new`, «Чек», `truncated`)
/// + сворачиваемый блок XLS-детализации с корректным склонением.
class CashierUnifiedHistory extends StatefulWidget {
  final CashierDocumentDetails details;
  final CashierOperationsPage? operationsPage;
  final bool operationsLoading;
  final String? operationsError;
  final List<Map<String, dynamic>> xlsDetails;
  final VoidCallback onLoadOperations;
  final VoidCallback? onLoadMoreOperations;
  final ValueChanged<int> onOpenPeriodDoc;
  final void Function({String? txGroupId, int? operationId}) onOpenReceipt;

  const CashierUnifiedHistory({
    super.key,
    required this.details,
    required this.operationsPage,
    required this.operationsLoading,
    this.operationsError,
    required this.xlsDetails,
    required this.onLoadOperations,
    this.onLoadMoreOperations,
    required this.onOpenPeriodDoc,
    required this.onOpenReceipt,
  });

  @override
  State<CashierUnifiedHistory> createState() => _CashierUnifiedHistoryState();
}

class _CashierUnifiedHistoryState extends State<CashierUnifiedHistory> {
  String _activeTab = 'ledger'; // ledger | months | journal
  String _ledgerKindFilter = 'all';
  final TextEditingController _searchCtrl = TextEditingController();
  final Set<int> _expandedPeriods = {};
  bool _xlsExpanded = false;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);

    final ledgerReversed = widget.details.ledger.reversed.toList();
    final opsCount = widget.operationsPage?.total ?? 0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // ── XLS-детализация (сворачиваемый блок с исправленным склонением) ──
        if (widget.xlsDetails.isNotEmpty) ...[
          IosGlassCard(
            key: const Key('cashier_xls_details_card'),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InkWell(
                  onTap: () => setState(() => _xlsExpanded = !_xlsExpanded),
                  child: Row(
                    children: [
                      IosSquircleIcon(
                        icon: Icons.table_chart_rounded,
                        color: AppTheme.systemTeal,
                        size: 28,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Детализация из XLS (${pluralRu(widget.xlsDetails.length, 'запись', 'записи', 'записей')})',
                          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                        ),
                      ),
                      Icon(
                        _xlsExpanded
                            ? Icons.keyboard_arrow_up_rounded
                            : Icons.keyboard_arrow_down_rounded,
                      ),
                    ],
                  ),
                ),
                if (_xlsExpanded) ...[
                  const Divider(height: 16),
                  for (final row in widget.xlsDetails.take(20))
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${formatPeriodRu(row['period_date']?.toString())} · '
                              '${row['service_name'] ?? row['tariff_name'] ?? 'Начисление'}',
                              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                            ),
                          ),
                          Text(
                            formatRub((row['charged'] as num?)?.toDouble() ??
                                (row['amount'] as num?)?.toDouble() ??
                                0),
                            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                          ),
                        ],
                      ),
                    ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],

        // ── Единый блок истории ──
        IosGlassCard(
          key: const Key('cashier_unified_history_card'),
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  IosSquircleIcon(
                    icon: Icons.timeline_rounded,
                    color: AppTheme.systemIndigo,
                    size: 28,
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'Финансовая история и журнал',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),

              // Вкладки ReviewFilterPillBar в стиле AddressCompareScreen / ImportCenter
              ReviewFilterPillBar(
                activeKey: _activeTab,
                tabs: [
                  ReviewFilterTab(
                    keyValue: 'ledger',
                    label: 'События',
                    count: ledgerReversed.length,
                    color: accent,
                    widgetKey: const Key('history_tab_ledger'),
                  ),
                  ReviewFilterTab(
                    keyValue: 'months',
                    label: 'По месяцам',
                    count: widget.details.periodHistory.length,
                    color: green,
                    widgetKey: const Key('history_tab_months'),
                  ),
                  ReviewFilterTab(
                    keyValue: 'journal',
                    label: 'Журнал кассира',
                    count: opsCount,
                    color: orange,
                    widgetKey: const Key('history_tab_journal'),
                  ),
                ],
                onSelected: (k) {
                  setState(() => _activeTab = k);
                  if (k == 'journal' &&
                      widget.operationsPage == null &&
                      !widget.operationsLoading) {
                    widget.onLoadOperations();
                  }
                },
              ),
              const SizedBox(height: 12),

              if (_activeTab == 'ledger')
                _buildLedgerTab(context, ledgerReversed, cs, accent, green, orange)
              else if (_activeTab == 'months')
                _buildMonthsTab(context, cs, accent, green, orange)
              else
                _buildJournalTab(context, cs, accent, green, orange),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildLedgerTab(
    BuildContext context,
    List<CashierLedgerEvent> events,
    ColorScheme cs,
    Color accent,
    Color green,
    Color orange,
  ) {
    final red = AppTheme.red(context);
    final query = _searchCtrl.text.trim().toLowerCase();
    final filtered = events.where((e) {
      if (_ledgerKindFilter != 'all' && e.kind != _ledgerKindFilter) {
        return false;
      }
      if (query.isNotEmpty) {
        final hay =
            '${e.label} ${e.detail} ${e.periodLabel ?? ''} ${e.date ?? ''}'.toLowerCase();
        if (!hay.contains(query)) return false;
      }
      return true;
    }).toList();

    // Локальные pending-события поднимаем вверх.
    filtered.sort((a, b) {
      if (a.isPendingLocal != b.isPendingLocal) {
        return a.isPendingLocal ? -1 : 1;
      }
      return 0;
    });

    const kindChips = [
      ('all', 'Все'),
      ('payment', 'Оплаты'),
      ('charge', 'Начисления'),
      ('recalc', 'Перерасчёты'),
      ('adjustment', 'Корректировки'),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final (k, lbl) in kindChips)
              ChoiceChip(
                label: Text(lbl, style: const TextStyle(fontSize: 11.5)),
                selected: _ledgerKindFilter == k,
                visualDensity: VisualDensity.compact,
                onSelected: (_) => setState(() => _ledgerKindFilter = k),
              ),
          ],
        ),
        const SizedBox(height: 8),
        TextField(
          key: const Key('ledger_search_field'),
          controller: _searchCtrl,
          decoration: InputDecoration(
            hintText: 'Поиск по событиям, периоду, примечанию…',
            prefixIcon: const Icon(Icons.search_rounded, size: 18),
            suffixIcon: _searchCtrl.text.isNotEmpty
                ? IconButton(
                    icon: const Icon(Icons.clear_rounded, size: 16),
                    onPressed: () {
                      _searchCtrl.clear();
                      setState(() {});
                    },
                  )
                : null,
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 10),
        if (filtered.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 18),
            child: Center(
              child: Text(
                'Нет событий по выбранным фильтрам',
                style: TextStyle(fontSize: 13, color: cs.onSurface.withAlpha(150)),
              ),
            ),
          )
        else
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 460),
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: filtered.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (ctx, i) {
                final e = filtered[i];
                final color = switch (e.kind) {
                  'payment' => green,
                  'charge' => accent,
                  'recalc' => e.amount < 0 ? green : orange,
                  'opening' => AppTheme.systemIndigo,
                  _ => orange,
                };
                final icon = switch (e.kind) {
                  'payment' => Icons.payments_rounded,
                  'charge' => Icons.receipt_rounded,
                  'recalc' => Icons.tune_rounded,
                  'opening' => Icons.flag_rounded,
                  _ => Icons.edit_note_rounded,
                };

                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(
                          color: color.withAlpha(26),
                          borderRadius: BorderRadius.circular(9),
                        ),
                        child: Icon(icon, size: 16, color: color),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  e.label,
                                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                                ),
                                if (e.isPendingLocal)
                                  ReviewStatusBadge(
                                    label: 'Ожидает отправки',
                                    icon: Icons.schedule_rounded,
                                    color: orange,
                                    compact: true,
                                  ),
                                if (e.date != null && e.date!.isNotEmpty)
                                  Text(
                                    formatDateRu(e.date),
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: cs.onSurface.withAlpha(140),
                                    ),
                                  ),
                              ],
                            ),
                            if (e.detail.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                e.detail,
                                style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(185)),
                              ),
                            ],
                            const SizedBox(height: 4),
                            Wrap(
                              spacing: 8,
                              runSpacing: 4,
                              children: [
                                if (e.docId != null && e.docId != widget.details.id)
                                  InkWell(
                                    onTap: () => widget.onOpenPeriodDoc(e.docId!),
                                    child: Text(
                                      'Открыть ${e.periodLabel ?? formatPeriodRu(e.periodDate)} →',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        color: accent,
                                      ),
                                    ),
                                  ),
                                if (e.kind == 'payment' &&
                                    !e.isPendingLocal &&
                                    (e.txGroupId != null || e.operationId != null))
                                  InkWell(
                                    onTap: () => widget.onOpenReceipt(
                                      txGroupId: e.txGroupId,
                                      operationId: e.operationId,
                                    ),
                                    child: Text(
                                      'Чек 🧾',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        color: green,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            formatRub(e.amount, showSign: true),
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w800,
                              color: e.amount < -0.005 ? green : (e.amount > 0.005 ? red : cs.onSurface),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            e.balanceAfter <= -0.005
                                ? 'Аванс ${formatRub(e.balanceAfter.abs())}'
                                : 'Остаток ${formatRub(e.balanceAfter)}',
                            style: TextStyle(fontSize: 10.5, color: cs.onSurface.withAlpha(150)),
                          ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
      ],
    );
  }

  Widget _buildMonthsTab(
    BuildContext context,
    ColorScheme cs,
    Color accent,
    Color green,
    Color orange,
  ) {
    final red = AppTheme.red(context);
    final rows = widget.details.periodHistory;
    if (rows.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 18),
        child: Center(
          child: Text(
            'Нет истории по месяцам',
            style: TextStyle(fontSize: 13, color: cs.onSurface.withAlpha(150)),
          ),
        ),
      );
    }

    return Column(
      children: [
        for (final r in rows) _periodMonthCard(context, r, cs, accent, green, orange, red),
      ],
    );
  }

  Widget _periodMonthCard(
    BuildContext context,
    CashierPeriodRow r,
    ColorScheme cs,
    Color accent,
    Color green,
    Color orange,
    Color red,
  ) {
    final isExpanded = _expandedPeriods.contains(r.id);
    final endColor = r.isDebt ? red : (r.isOverpayment ? AppTheme.systemMint : green);
    // Фикс бага двойного минуса в формуле расчёта месяца!
    final recalcTerm = r.recalc.abs() < 0.005
        ? ''
        : (r.recalc < 0
            ? ' − ${formatRub(r.recalc.abs())}'
            : ' + ${formatRub(r.recalc)}');

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: r.isCurrent ? accent.withAlpha(18) : AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: r.isCurrent ? accent.withAlpha(120) : AppTheme.glassBorder(context),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: () {
              setState(() {
                if (isExpanded) {
                  _expandedPeriods.remove(r.id);
                } else {
                  _expandedPeriods.add(r.id);
                }
              });
            },
            child: Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Text(
                        formatPeriodRu(r.periodDate),
                        style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                      ),
                      if (r.isCurrent) ...[
                        const SizedBox(width: 6),
                        ReviewStatusBadge(
                          label: 'Текущий',
                          icon: Icons.radio_button_checked_rounded,
                          color: accent,
                          compact: true,
                        ),
                      ],
                    ],
                  ),
                ),
                Text(
                  r.isOverpayment
                      ? 'Переплата ${formatRub(r.balance.abs())}'
                      : formatRub(r.balance),
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: endColor),
                ),
                const SizedBox(width: 4),
                Icon(
                  isExpanded
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.keyboard_arrow_down_rounded,
                  size: 18,
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              Text('Начисл.: ${formatRub(r.charged)}', style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(180))),
              Text('Оплач.: ${formatRub(r.paid)}', style: TextStyle(fontSize: 11.5, color: green)),
              if (r.recalc.abs() >= 0.005)
                Text('Перер.: ${formatRub(r.recalc, showSign: true)}', style: TextStyle(fontSize: 11.5, color: orange)),
            ],
          ),
          if (isExpanded) ...[
            const Divider(height: 14),
            Text(
              'Формула: ${formatRub(r.prevBalance)} (нач.) + ${formatRub(r.charged)} (нач.)$recalcTerm − ${formatRub(r.paid)} (опл.) = ${formatRub(r.computedBalance)}',
              key: Key('period_formula_${r.id}'),
              style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(200)),
            ),
            if ((r.balance - r.computedBalance).abs() > 0.01)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text(
                  'Ручная корректировка сальдо: ${formatRub(r.balance - r.computedBalance, showSign: true)}',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: orange),
                ),
              ),
            if (!r.isCurrent) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () => widget.onOpenPeriodDoc(r.id),
                  icon: const Icon(Icons.open_in_new_rounded, size: 15),
                  label: const Text('Открыть документ'),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildJournalTab(
    BuildContext context,
    ColorScheme cs,
    Color accent,
    Color green,
    Color orange,
  ) {
    if (widget.operationsLoading && widget.operationsPage == null) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 20),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (widget.operationsError != null && widget.operationsPage == null) {
      return Column(
        children: [
          Text(widget.operationsError!, style: TextStyle(color: AppTheme.red(context))),
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: widget.onLoadOperations,
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: const Text('Повторить'),
          ),
        ],
      );
    }

    final page = widget.operationsPage;
    if (page == null || page.operations.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 18),
        child: Center(
          child: Text(
            'Операций кассира по этому документу пока нет',
            style: TextStyle(fontSize: 13, color: cs.onSurface.withAlpha(150)),
          ),
        ),
      );
    }

    // Группируем операции по tx_group_id (один чек с несколькими услугами — одна карточка).
    final groups = <List<CashierOperationItem>>[];
    final indexByKey = <String, int>{};
    for (final op in page.operations) {
      final gk = (op.txGroupId != null && op.txGroupId!.isNotEmpty)
          ? '${op.operationType}:${op.txGroupId}'
          : 'single:${op.id}';
      final existingIdx = indexByKey[gk];
      if (existingIdx != null) {
        groups[existingIdx].add(op);
      } else {
        indexByKey[gk] = groups.length;
        groups.add([op]);
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (page.truncated) ...[
          Container(
            key: const Key('cashier_ops_truncated_banner'),
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: orange.withAlpha(24),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: orange.withAlpha(110)),
            ),
            child: Row(
              children: [
                Icon(Icons.info_outline_rounded, size: 16, color: orange),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Показано ${page.operations.length} из ${page.total} '
                    '(${pluralRu(page.total, 'операция', 'операции', 'операций')}).',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                ),
                if (widget.onLoadMoreOperations != null)
                  TextButton(
                    onPressed: widget.operationsLoading ? null : widget.onLoadMoreOperations,
                    child: const Text('Показать ещё'),
                  ),
              ],
            ),
          ),
        ],
        for (final grp in groups) _journalGroupCard(context, grp, cs, accent, green, orange),
      ],
    );
  }

  Widget _journalGroupCard(
    BuildContext context,
    List<CashierOperationItem> grp,
    ColorScheme cs,
    Color accent,
    Color green,
    Color orange,
  ) {
    final head = grp.first;
    final allUndone = grp.every((o) => o.isUndone);
    final totalAmt = grp.fold<double>(0.0, (a, b) => a + b.amount);
    final isPayment = head.operationType == 'payment';

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: AppTheme.glassBorder(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      head.operationLabel,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        decoration: allUndone ? TextDecoration.lineThrough : null,
                      ),
                    ),
                    if (allUndone)
                      ReviewStatusBadge(
                        label: 'Отменена',
                        icon: Icons.undo_rounded,
                        color: orange,
                        compact: true,
                      ),
                    if (head.createdByName != null && head.createdByName!.isNotEmpty)
                      Text(
                        '· ${head.createdByName}',
                        style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(165)),
                      ),
                  ],
                ),
              ),
              Text(
                formatRub(totalAmt, showSign: !isPayment),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  color: allUndone ? cs.onSurface.withAlpha(130) : (isPayment ? green : accent),
                  decoration: allUndone ? TextDecoration.lineThrough : null,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          for (final op in grp)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '• ${op.serviceLabel}'
                '${op.fieldName != null ? ' [${op.fieldName}]' : ''}: '
                '${op.oldValue != null && op.newValue != null ? '${formatRub(op.oldValue!)} → ${formatRub(op.newValue!)}' : formatRub(op.amount)}',
                style: TextStyle(
                  fontSize: 11.5,
                  color: cs.onSurface.withAlpha(allUndone ? 130 : 200),
                ),
              ),
            ),
          if (head.note != null && head.note!.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              'Примечание: ${head.note}',
              style: TextStyle(fontSize: 11, color: cs.onSurface.withAlpha(160)),
            ),
          ],
          const SizedBox(height: 6),
          Row(
            children: [
              Text(
                formatDateTimeRu(head.createdAt ?? head.paymentDate),
                style: TextStyle(fontSize: 10.5, color: cs.onSurface.withAlpha(140)),
              ),
              const Spacer(),
              if (isPayment && !allUndone)
                FilledButton.tonalIcon(
                  key: Key('journal_receipt_btn_${head.id}'),
                  onPressed: () => widget.onOpenReceipt(
                    txGroupId: head.txGroupId,
                    operationId: head.id,
                  ),
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  ),
                  icon: const Icon(Icons.receipt_long_rounded, size: 15),
                  label: const Text('Чек', style: TextStyle(fontSize: 12)),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
