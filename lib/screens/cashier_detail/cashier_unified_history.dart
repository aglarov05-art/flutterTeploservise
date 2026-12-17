import 'package:flutter/material.dart';

import '../../models/action_log_models.dart';
import '../../models/cashier_detail_models.dart';
import '../../utils/app_theme.dart';
import '../../utils/finance_audit.dart';
import '../../utils/money_format.dart';
import '../../widgets/finance_audit_card.dart';
import '../../widgets/ios_ui.dart';
import '../../widgets/isolated_scroll_area.dart';
import '../../widgets/review_common_widgets.dart';

extension _JournalLine on CashierOperationItem {
  // В журнале кассы номер и вид исходной операции записаны в служебной
  // пометке. Обычные примечания сотрудников так не интерпретируем.
  ({int id, String type})? get reversalTarget =>
      operationType == 'undo' || operationType == 'redo'
          ? FinanceAudit.reversalTarget(note ?? '')
          : null;

  String get originalType => reversalTarget?.type ?? operationType;

  String get groupType =>
      operationType == 'recalc' && note == 'Списание копеек округления при оплате'
          ? 'payment'
          : operationType;

  bool sameActionAs(CashierOperationItem previous) =>
      txGroupId?.isNotEmpty == true &&
      txGroupId == previous.txGroupId &&
      createdAt == previous.createdAt &&
      createdBy == previous.createdBy &&
      createdByName == previous.createdByName &&
      groupType == previous.groupType;

  String get changeSummary =>
      originalType == 'payment' || oldValue == null || newValue == null
          ? formatRub(amount)
          : '${formatRub(oldValue!)} → ${formatRub(newValue!)}';
}

/// Единая история лицевого счёта и документа с вкладками `ReviewFilterPillBar`:
/// - **События** (банковская выписка + локальные pending-платежи, фильтры, поиск)
/// - **По месяцам** (формула строки БЕЗ бага двойного минуса, переход на период)
/// - **Журнал кассира** (группировка по `tx_group_id`, автор, `old → new`, «Чек», `truncated`)
/// + сворачиваемый блок XLS-детализации с корректным склонением.
///
/// На Desktop/Web ([isolateScroll] == `true`) каждая вкладка прокручивается
/// строго внутри собственного [IsolatedScrollArea] с видимым [Scrollbar],
/// не передавая события колеса мыши/трекпада/клавиатуры в родителя.
/// При [fillHeight] == `true` карточка занимает всё оставшееся место колонки
/// (`Expanded`), оставляя шапку вкладок/поиска фиксированной.
class CashierUnifiedHistory extends StatefulWidget {
  final CashierDocumentDetails details;
  final CashierOperationsPage? operationsPage;
  final bool operationsLoading;
  final String? operationsError;
  final List<Map<String, dynamic>> xlsDetails;
  final VoidCallback onLoadOperations;
  final ValueChanged<ModalRoute<dynamic>?>? onJournalRoute;
  final VoidCallback? onLoadMoreOperations;
  final ValueChanged<int> onOpenPeriodDoc;
  final void Function({String? txGroupId, int? operationId}) onOpenReceipt;
  final bool canReadReceiptScan;
  final ValueChanged<int>? onOpenReceiptScan;
  final VoidCallback? onBackfillOpeningDebt;
  final bool isolateScroll;
  final bool fillHeight;
  final double maxListHeight;
  final bool isExpanded;
  final VoidCallback? onToggleExpand;

  const CashierUnifiedHistory({
    super.key,
    required this.details,
    required this.operationsPage,
    required this.operationsLoading,
    this.operationsError,
    required this.xlsDetails,
    required this.onLoadOperations,
    this.onJournalRoute,
    this.onLoadMoreOperations,
    required this.onOpenPeriodDoc,
    required this.onOpenReceipt,
    this.canReadReceiptScan = false,
    this.onOpenReceiptScan,
    this.onBackfillOpeningDebt,
    this.isolateScroll = false,
    this.fillHeight = false,
    this.maxListHeight = 460.0,
    this.isExpanded = false,
    this.onToggleExpand,
  });

  @override
  State<CashierUnifiedHistory> createState() => _CashierUnifiedHistoryState();
}

class _CashierUnifiedHistoryState extends State<CashierUnifiedHistory> {
  String _activeTab = 'ledger'; // ledger | months | journal
  String _ledgerKindFilter = 'all';
  final TextEditingController _searchCtrl = TextEditingController();
  final ScrollController _ledgerScrollCtrl = ScrollController();
  final ScrollController _monthsScrollCtrl = ScrollController();
  final ScrollController _journalScrollCtrl = ScrollController();
  final ScrollController _xlsScrollCtrl = ScrollController();
  final ScrollController _compactCardScrollCtrl = ScrollController();
  final Set<int> _expandedPeriods = {};
  bool _xlsExpanded = false;

  @override
  void dispose() {
    _searchCtrl.dispose();
    _ledgerScrollCtrl.dispose();
    _monthsScrollCtrl.dispose();
    _journalScrollCtrl.dispose();
    _xlsScrollCtrl.dispose();
    _compactCardScrollCtrl.dispose();
    super.dispose();
  }

  /// Оборачивает прокручиваемое содержимое вкладки в [IsolatedScrollArea]
  /// на Desktop/Web (либо оставляет естественный не-скроллящийся поток на Mobile).
  Widget _wrapTabScrollBody({
    required Key areaKey,
    required ScrollController controller,
    bool? isolateOverride,
    bool? fillHeightOverride,
    required Widget Function(
      BuildContext context,
      ScrollController ctrl,
      ScrollPhysics physics,
    ) listBuilder,
  }) {
    final shouldIsolate = isolateOverride ?? widget.isolateScroll;
    final shouldFillHeight = fillHeightOverride ?? widget.fillHeight;

    if (!shouldIsolate) {
      return listBuilder(
        context,
        controller,
        const NeverScrollableScrollPhysics(),
      );
    }

    final area = IsolatedScrollArea(
      key: areaKey,
      controller: controller,
      isolate: true,
      showScrollbar: true,
      showFocusOutline: true,
      borderRadius: BorderRadius.circular(12),
      builder: listBuilder,
    );

    if (shouldFillHeight) {
      return Expanded(child: area);
    }
    return ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: 140,
        maxHeight: widget.maxListHeight,
      ),
      child: area,
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);

    final ledgerReversed = widget.details.ledger.reversed.toList();
    final opsCount = widget.operationsPage?.total ?? 0;

    Widget buildColumn({double xlsExpandedMaxHeight = 150.0}) => Column(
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
                      if (widget.isolateScroll)
                        ConstrainedBox(
                          constraints: BoxConstraints(maxHeight: xlsExpandedMaxHeight),
                          child: IsolatedScrollArea(
                            controller: _xlsScrollCtrl,
                            isolate: true,
                            showScrollbar: true,
                            builder: (ctx, ctrl, physics) => ListView.builder(
                              controller: ctrl,
                              primary: false,
                              shrinkWrap: true,
                              physics: physics,
                              padding: const EdgeInsets.only(right: 8),
                              itemCount: widget.xlsDetails.length > 20
                                  ? 20
                                  : widget.xlsDetails.length,
                              itemBuilder: (_, idx) =>
                                  _buildXlsDetailRow(widget.xlsDetails[idx]),
                            ),
                          ),
                        )
                      else
                        for (final row in widget.xlsDetails.take(20))
                          _buildXlsDetailRow(row),
                    ],
                  ],
                ),
              ),
              SizedBox(height: widget.fillHeight ? 8 : 12),
            ],

            // ── Единый блок истории ──
            if (widget.fillHeight)
              Expanded(
                child: _buildHistoryCard(
                  context,
                  ledgerReversed,
                  opsCount,
                  cs,
                  accent,
                  green,
                  orange,
                ),
              )
            else
              _buildHistoryCard(
                context,
                ledgerReversed,
                opsCount,
                cs,
                accent,
                green,
                orange,
              ),
          ],
        );

    if (widget.fillHeight && widget.xlsDetails.isNotEmpty) {
      return LayoutBuilder(
        builder: (ctx, box) {
          final maxH = box.maxHeight.isFinite
              ? (box.maxHeight * 0.30).clamp(56.0, 150.0)
              : 150.0;
          return buildColumn(xlsExpandedMaxHeight: maxH);
        },
      );
    }
    return buildColumn();
  }

  Widget _buildHistoryCard(
    BuildContext context,
    List<CashierLedgerEvent> ledgerReversed,
    int opsCount,
    ColorScheme cs,
    Color accent,
    Color green,
    Color orange,
  ) {
    Widget buildTabContent({
      required bool expandList,
      required bool isolateTabScroll,
    }) =>
        _activeTab == 'ledger'
            ? _buildLedgerTab(
                context,
                ledgerReversed,
                cs,
                accent,
                green,
                orange,
                expandList: expandList,
                isolateTabScroll: isolateTabScroll,
              )
            : (_activeTab == 'months'
                ? _buildMonthsTab(
                    context,
                    cs,
                    accent,
                    green,
                    orange,
                    expandList: expandList,
                    isolateTabScroll: isolateTabScroll,
                  )
                : _buildJournalTab(
                    context,
                    cs,
                    accent,
                    green,
                    orange,
                    expandList: expandList,
                    isolateTabScroll: isolateTabScroll,
                  ));

    final headerRow = Row(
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
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          ),
        ),
        if (widget.onToggleExpand != null) ...[
          const SizedBox(width: 8),
          Tooltip(
            message: widget.isExpanded
                ? 'Свернуть историю (показать шапку и услуги)'
                : 'Развернуть историю на всю высоту',
            child: InkWell(
              key: const Key('history_expand_toggle_btn'),
              onTap: widget.onToggleExpand,
              borderRadius: BorderRadius.circular(10),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: (widget.isExpanded ? accent : cs.onSurface)
                      .withAlpha(widget.isExpanded ? 28 : 16),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      widget.isExpanded
                          ? Icons.close_fullscreen_rounded
                          : Icons.open_in_full_rounded,
                      size: 14,
                      color: widget.isExpanded
                          ? accent
                          : cs.onSurface.withAlpha(190),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      widget.isExpanded ? 'Свернуть' : 'Развернуть',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: widget.isExpanded
                            ? accent
                            : cs.onSurface.withAlpha(190),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );

    // Вкладки ReviewFilterPillBar в стиле AddressCompareScreen / ImportCenter
    final tabsBar = ReviewFilterPillBar(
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
    );

    if (!widget.fillHeight) {
      return IosGlassCard(
        key: const Key('cashier_unified_history_card'),
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            headerRow,
            const SizedBox(height: 10),
            tabsBar,
            const SizedBox(height: 12),
            buildTabContent(
              expandList: false,
              isolateTabScroll: widget.isolateScroll,
            ),
          ],
        ),
      );
    }

    return IosGlassCard(
      key: const Key('cashier_unified_history_card'),
      padding: const EdgeInsets.all(12),
      child: LayoutBuilder(
        builder: (ctx, box) {
          final singleRowFilters = box.maxWidth >= 460;
          final minInnerHeightForPinned = singleRowFilters ? 192.0 : 232.0;
          final isUltraTight =
              box.maxHeight.isFinite && box.maxHeight < minInnerHeightForPinned;

          if (isUltraTight) {
            // При очень тесной высоте оставляем шапку с кнопкой «Развернуть»
            // закреплённой сверху, а вкладки и список прокручиваем целиком
            // внутри карточки — так исключается RenderFlex overflow без
            // появления внешнего скролла всей левой колонки.
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                headerRow,
                const SizedBox(height: 8),
                Expanded(
                  child: IsolatedScrollArea(
                    key: const Key('history_compact_scroll_area'),
                    controller: _compactCardScrollCtrl,
                    isolate: true,
                    showScrollbar: true,
                    showFocusOutline: true,
                    borderRadius: BorderRadius.circular(12),
                    builder: (c, ctrl, physics) => SingleChildScrollView(
                      controller: ctrl,
                      primary: false,
                      physics: physics,
                      padding: const EdgeInsets.only(right: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          tabsBar,
                          const SizedBox(height: 8),
                          buildTabContent(
                            expandList: false,
                            isolateTabScroll: false,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            );
          }

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              headerRow,
              const SizedBox(height: 8),
              tabsBar,
              const SizedBox(height: 8),
              Expanded(
                child: buildTabContent(
                  expandList: true,
                  isolateTabScroll: widget.isolateScroll,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  // Остаток приходит из расчёта по видам операций за дату. Проверяем всю
  // выписку, чтобы пояснение не исчезало при фильтре «Перерасчёты».
  bool _hasMixedOperationsOnDate(List<CashierLedgerEvent> events) {
    final firstKind = <(int?, String), String>{};
    for (final event in events) {
      final date = event.date;
      if (event.isPendingLocal || date == null || date.isEmpty) continue;
      final kind = firstKind.putIfAbsent((event.docId, date), () => event.kind);
      if (kind != event.kind) return true;
    }
    return false;
  }

  Widget _buildLedgerTab(
    BuildContext context,
    List<CashierLedgerEvent> events,
    ColorScheme cs,
    Color accent,
    Color green,
    Color orange, {
    required bool expandList,
    required bool isolateTabScroll,
  }) {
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

    final explainOrder = _hasMixedOperationsOnDate(events);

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

    final searchField = TextField(
      key: const Key('ledger_search_field'),
      controller: _searchCtrl,
      style: const TextStyle(fontSize: 12.5),
      decoration: InputDecoration(
        hintText: 'Поиск по событиям, периоду…',
        prefixIcon: const Icon(Icons.search_rounded, size: 17),
        prefixIconConstraints: const BoxConstraints(minWidth: 34, minHeight: 32),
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
        contentPadding: widget.fillHeight
            ? const EdgeInsets.symmetric(horizontal: 8, vertical: 7)
            : null,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(11)),
      ),
      onChanged: (_) => setState(() {}),
    );

    final chipsRow = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final (k, lbl) in kindChips) ...[
            ChoiceChip(
              label: Text(lbl, style: const TextStyle(fontSize: 11.5)),
              selected: _ledgerKindFilter == k,
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              onSelected: (_) => setState(() => _ledgerKindFilter = k),
            ),
            const SizedBox(width: 6),
          ],
        ],
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.fillHeight)
          LayoutBuilder(
            builder: (ctx, box) {
              if (box.maxWidth >= 460) {
                return Row(
                  children: [
                    Expanded(child: chipsRow),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: box.maxWidth >= 560 ? 220 : 160,
                      child: searchField,
                    ),
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  chipsRow,
                  const SizedBox(height: 6),
                  searchField,
                ],
              );
            },
          )
        else ...[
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
          searchField,
        ],
        SizedBox(height: widget.fillHeight ? 6 : 10),
        if (filtered.isEmpty)
          _wrapTabScrollBody(
            areaKey: const Key('history_ledger_scroll_area'),
            controller: _ledgerScrollCtrl,
            isolateOverride: isolateTabScroll,
            fillHeightOverride: expandList,
            listBuilder: (ctx, ctrl, physics) => ListView(
              key: const Key('history_ledger_list'),
              controller: ctrl,
              primary: false,
              shrinkWrap: !expandList,
              physics: physics,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 18),
                  child: Center(
                    child: Text(
                      'Нет событий по выбранным фильтрам',
                      style: TextStyle(fontSize: 13, color: cs.onSurface.withAlpha(150)),
                    ),
                  ),
                ),
              ],
            ),
          )
        else
          _wrapTabScrollBody(
            areaKey: const Key('history_ledger_scroll_area'),
            controller: _ledgerScrollCtrl,
            isolateOverride: isolateTabScroll,
            fillHeightOverride: expandList,
            listBuilder: (ctx, ctrl, physics) => ListView.separated(
              key: const Key('history_ledger_list'),
              controller: ctrl,
              primary: false,
              shrinkWrap: !expandList,
              physics: physics,
              padding: EdgeInsets.only(right: isolateTabScroll ? 10 : 0),
              itemCount: filtered.length + (explainOrder ? 1 : 0),
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (ctx, i) {
                if (explainOrder && i == 0) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      'Порядок расчёта остатка за одну дату — начисления → перерасчёты → оплаты → корректировки. '
                      'Чтобы увидеть операции по времени, откройте «Журнал кассира».',
                      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                    ),
                  );
                }
                final e = filtered[explainOrder ? i - 1 : i];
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
                                softWrap: true,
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
                                if (e.kind == 'opening' &&
                                    e.amount > 0.005 &&
                                    widget.onBackfillOpeningDebt != null)
                                  InkWell(
                                    key: const Key('ledger_opening_backfill_btn'),
                                    onTap: widget.onBackfillOpeningDebt,
                                    child: const Text(
                                      'Разбить по месяцам →',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        color: AppTheme.systemIndigo,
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
                                if (e.hasReceiptScan &&
                                    e.reconcileItemId != null &&
                                    widget.canReadReceiptScan &&
                                    widget.onOpenReceiptScan != null)
                                  InkWell(
                                    key: Key(
                                      'ledger_receipt_scan_btn_${e.reconcileItemId}',
                                    ),
                                    onTap: () => widget.onOpenReceiptScan!(
                                      e.reconcileItemId!,
                                    ),
                                    borderRadius: BorderRadius.circular(999),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: accent.withAlpha(24),
                                        borderRadius: BorderRadius.circular(999),
                                        border: Border.all(
                                          color: accent.withAlpha(100),
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.document_scanner_rounded,
                                            size: 12,
                                            color: accent,
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            'Скан чека',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w700,
                                              color: accent,
                                            ),
                                          ),
                                        ],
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
    Color orange, {
    required bool expandList,
    required bool isolateTabScroll,
  }) {
    final red = AppTheme.red(context);
    final rows = widget.details.periodHistory;
    Widget content;
    if (rows.isEmpty) {
      content = _wrapTabScrollBody(
        areaKey: const Key('history_months_scroll_area'),
        controller: _monthsScrollCtrl,
        isolateOverride: isolateTabScroll,
        fillHeightOverride: expandList,
        listBuilder: (ctx, ctrl, physics) => ListView(
          key: const Key('history_months_list'),
          controller: ctrl,
          primary: false,
          shrinkWrap: !expandList,
          physics: physics,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 18),
              child: Center(
                child: Text(
                  'Нет истории по месяцам',
                  style: TextStyle(fontSize: 13, color: cs.onSurface.withAlpha(150)),
                ),
              ),
            ),
          ],
        ),
      );
    } else {
      content = _wrapTabScrollBody(
        areaKey: const Key('history_months_scroll_area'),
        controller: _monthsScrollCtrl,
        isolateOverride: isolateTabScroll,
        fillHeightOverride: expandList,
        listBuilder: (ctx, ctrl, physics) => ListView.builder(
          key: const Key('history_months_list'),
          controller: ctrl,
          primary: false,
          shrinkWrap: !expandList,
          physics: physics,
          padding: EdgeInsets.only(right: isolateTabScroll ? 10 : 0),
          itemCount: rows.length,
          itemBuilder: (c, idx) =>
              _periodMonthCard(c, rows[idx], cs, accent, green, orange, red),
        ),
      );
    }
    return expandList
        ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [content])
        : content;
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
    // Фикс бага двойного минуса и дубля (нач.) в формуле расчёта месяца.
    final chargedTerm = r.charged < -0.005
        ? ' − ${formatRub(r.charged.abs())} (начисл.)'
        : ' + ${formatRub(r.charged.abs())} (начисл.)';
    final recalcTerm = r.recalc.abs() < 0.005
        ? ''
        : (r.recalc < 0
            ? ' − ${formatRub(r.recalc.abs())} (перер.)'
            : ' + ${formatRub(r.recalc.abs())} (перер.)');
    final paidTerm = r.paid < -0.005
        ? ' + ${formatRub(r.paid.abs())} (опл.)'
        : ' − ${formatRub(r.paid.abs())} (опл.)';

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
            borderRadius: BorderRadius.circular(10),
            onTap: () {
              setState(() {
                if (isExpanded) {
                  _expandedPeriods.remove(r.id);
                } else {
                  _expandedPeriods.add(r.id);
                }
              });
            },
            child: LayoutBuilder(
              builder: (ctx, box) {
                final stackOverpayment = r.isOverpayment && box.maxWidth < 400;
                final balanceWidget = stackOverpayment
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Переплата',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: endColor.withAlpha(220),
                              height: 1.1,
                            ),
                          ),
                          Text(
                            formatRub(r.balance.abs()),
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w800,
                              color: endColor,
                              height: 1.2,
                            ),
                          ),
                        ],
                      )
                    : Text(
                        r.isOverpayment
                            ? 'Переплата ${formatRub(r.balance.abs())}'
                            : formatRub(r.balance),
                        textAlign: TextAlign.end,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                          color: endColor,
                        ),
                      );

                return Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Wrap(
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
                          if (r.isCurrent)
                            ReviewStatusBadge(
                              label: 'Текущий',
                              icon: Icons.radio_button_checked_rounded,
                              color: accent,
                              compact: true,
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      flex: 0,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          balanceWidget,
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
                  ],
                );
              },
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              if (r.prevBalance.abs() >= 0.005)
                Text(
                  r.prevBalance <= -0.005
                      ? 'Нач.: аванс ${formatRub(r.prevBalance.abs())}'
                      : 'Нач.: ${formatRub(r.prevBalance)}',
                  style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(155)),
                ),
              Text('Начисл.: ${formatRub(r.charged)}', style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(180))),
              Text(
                'Оплач.: ${formatRub(r.paid)}',
                style: TextStyle(
                  fontSize: 11.5,
                  color: r.paid >= 0.005 ? green : cs.onSurface.withAlpha(130),
                ),
              ),
              if (r.recalc.abs() >= 0.005)
                Text('Перер.: ${formatRub(r.recalc, showSign: true)}', style: TextStyle(fontSize: 11.5, color: orange)),
            ],
          ),
          if (isExpanded) ...[
            const Divider(height: 14),
            Text(
              'Формула: ${formatRub(r.prevBalance)} (нач.)$chargedTerm$recalcTerm$paidTerm = ${formatRub(r.computedBalance)}',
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
    Color orange, {
    required bool expandList,
    required bool isolateTabScroll,
  }) {
    Widget wrapPlaceholder(Widget placeholder) {
      final body = _wrapTabScrollBody(
        areaKey: const Key('history_journal_scroll_area'),
        controller: _journalScrollCtrl,
        isolateOverride: isolateTabScroll,
        fillHeightOverride: expandList,
        listBuilder: (ctx, ctrl, physics) => ListView(
          key: const Key('history_journal_list'),
          controller: ctrl,
          primary: false,
          shrinkWrap: !expandList,
          physics: physics,
          children: [placeholder],
        ),
      );
      return expandList
          ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [body])
          : body;
    }

    if (widget.operationsLoading && widget.operationsPage == null) {
      return wrapPlaceholder(
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 20),
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    }
    if (widget.operationsError != null && widget.operationsPage == null) {
      return wrapPlaceholder(
        Column(
          children: [
            Text(widget.operationsError!, style: TextStyle(color: AppTheme.red(context))),
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: widget.onLoadOperations,
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: const Text('Повторить'),
            ),
          ],
        ),
      );
    }

    final page = widget.operationsPage;
    if (page == null || page.operations.isEmpty) {
      return wrapPlaceholder(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 18),
          child: Center(
            child: Text(
              'Операций кассира по этому документу пока нет',
              style: TextStyle(fontSize: 13, color: cs.onSurface.withAlpha(150)),
            ),
          ),
        ),
      );
    }

    // После восстановления новая отмена получает прежний tx_group_id.
    // В выдаче по времени и номеру соседствуют строки одного действия.
    final groups = <List<CashierOperationItem>>[];
    for (final op in page.operations) {
      if (groups.isNotEmpty && op.sameActionAs(groups.last.first)) {
        groups.last.add(op);
      } else {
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
        _wrapTabScrollBody(
          areaKey: const Key('history_journal_scroll_area'),
          controller: _journalScrollCtrl,
          isolateOverride: isolateTabScroll,
          fillHeightOverride: expandList,
          listBuilder: (ctx, ctrl, physics) => ListView.builder(
            key: const Key('history_journal_list'),
            controller: ctrl,
            primary: false,
            shrinkWrap: !expandList,
            physics: physics,
            padding: EdgeInsets.only(right: isolateTabScroll ? 10 : 0),
            itemCount: groups.length,
            itemBuilder: (c, idx) =>
                _journalGroupCard(c, groups[idx], cs, accent, green, orange),
          ),
        ),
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
    // У платежа может быть отдельная проводка перерасчёта для округления.
    // Номинал чека определяется только строками оплаты, как и при его отмене.
    final payments = grp.where((op) => op.originalType == 'payment').toList();
    final primary = payments.isEmpty ? grp : payments;
    final head = primary.first;
    final allUndone = grp.every((o) => o.isUndone);
    final totalAmt = primary.fold<double>(0.0, (a, b) => a + b.amount);
    final isPayment = head.operationType == 'payment';
    final note = FinanceAudit.noteText(head.note ?? '');
    final scanItemId = grp
        .where((o) => o.hasReceiptScan && o.reconcileItemId != null)
        .map((o) => o.reconcileItemId!)
        .firstOrNull;

    final doc = widget.details;
    final entry = ActionLogEntry(
      id: head.id,
      entityType: 'cashier_operation',
      entityId: head.id,
      actionType: head.operationType,
      userId: head.createdBy ?? 0,
      userName: head.createdByName,
      timestamp: ActionLogEntry.parseTimestamp(head.createdAt),
      changes: {
        'payment_document_id': doc.id,
        'account_reference': {
          'account_number': ?doc.accountNumber,
          'address': ?doc.address,
          'location_name': ?doc.locationName,
        },
        'period_date': ?doc.periodDate,
        'payment_date': ?head.paymentDate,
        'client_created_at': ?head.clientCreatedAt,
        if (payments.isNotEmpty) 'payment_method': ?head.paymentMethod,
        'period_from': ?head.periodFrom,
        'period_to': ?head.periodTo,
        'amount': totalAmt,
        'is_undone': allUndone,
        if (head.reversalTarget case final target?) ...{
          'original_operation_id': target.id,
          'original_operation_type': target.type,
        } else if (note.isNotEmpty)
          'note': note,
        'operations': [
          for (final op in grp)
            {
              'id': op.id,
              'type': op.originalType,
              'service': ?op.service,
              'service_label': op.serviceLabel,
              'field_name': ?op.fieldName,
              'amount': op.amount,
              'old_value': ?op.oldValue,
              'new_value': ?op.newValue,
              'old_debt_end': ?op.oldDebtEnd,
              'new_debt_end': ?op.newDebtEnd,
            },
        ],
      },
    );
    final audit = FinanceAudit(entry, const {});
    return IosGlassCard(
      key: Key('journal_operation_${head.id}'),
      onTap: () => FinanceAuditCard.showDetails(
        context,
        audit: audit,
        fromCashier: true,
        onRoute: widget.onJournalRoute,
      ),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      borderRadius: 13,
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
                      entry.actionLabel == entry.actionType ? 'Кассовая операция' : entry.actionLabel,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        decoration: allUndone ? TextDecoration.lineThrough : null,
                      ),
                    ),
                    if (allUndone)
                      ReviewStatusBadge(
                        label: head.operationType == 'undo' ? 'Восстановлено' : 'Отменена',
                        icon: Icons.undo_rounded,
                        color: orange,
                        compact: true,
                      ),
                    Text(
                      audit.author,
                      style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(165)),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                formatRub(totalAmt, showSign: !isPayment),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  color: allUndone ? cs.onSurface.withAlpha(130) : (isPayment ? green : accent),
                  decoration: allUndone ? TextDecoration.lineThrough : null,
                ),
              ),
              Icon(Icons.chevron_right_rounded, size: 18, color: cs.onSurfaceVariant),
            ],
          ),
          const SizedBox(height: 4),
          for (final op in grp)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '• ${FinanceAudit.serviceLabel(op.service ?? '', label: op.serviceLabel)}'
                '${payments.isNotEmpty && op.originalType == 'recalc' ? ' (округление)' : ''}'
                ' · ${op.changeSummary}'
                '${_formatOpPeriodSuffix(op)}',
                softWrap: true,
                style: TextStyle(
                  fontSize: 11.5,
                  color: cs.onSurface.withAlpha(allUndone ? 130 : 200),
                ),
              ),
            ),
          if (note.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              note,
              style: TextStyle(fontSize: 11, color: cs.onSurface.withAlpha(160)),
            ),
          ],
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  head.createdAt == null ? formatDateRu(head.paymentDate) : entry.formattedTime(),
                  style: TextStyle(fontSize: 10.5, color: cs.onSurface.withAlpha(140)),
                ),
                if ((scanItemId != null &&
                        widget.canReadReceiptScan &&
                        widget.onOpenReceiptScan != null) ||
                    (isPayment && !allUndone))
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (scanItemId != null &&
                          widget.canReadReceiptScan &&
                          widget.onOpenReceiptScan != null) ...[
                        OutlinedButton.icon(
                          key: Key('journal_receipt_scan_btn_$scanItemId'),
                          onPressed: () => widget.onOpenReceiptScan!(scanItemId),
                          style: OutlinedButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                          ),
                          icon: const Icon(Icons.document_scanner_rounded, size: 14),
                          label: const Text('Скан чека', style: TextStyle(fontSize: 11.5)),
                        ),
                        if (isPayment && !allUndone) const SizedBox(width: 6),
                      ],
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
          ),
        ],
      ),
    );
  }

  String _formatOpPeriodSuffix(CashierOperationItem op) {
    final pFrom = op.periodFrom?.trim();
    final pTo = op.periodTo?.trim();
    if (pFrom != null && pFrom.isNotEmpty && pTo != null && pTo.isNotEmpty) {
      if (pFrom == pTo) return ' (${formatPeriodRu(pFrom)})';
      return ' (${formatPeriodRu(pFrom)} — ${formatPeriodRu(pTo)})';
    }
    if (pTo != null && pTo.isNotEmpty) return ' (по ${formatPeriodRu(pTo)})';
    if (pFrom != null && pFrom.isNotEmpty) return ' (с ${formatPeriodRu(pFrom)})';
    return '';
  }

  String _formatXlsDetailPeriod(Map<String, dynamic> row) {
    final start = row['period_start']?.toString().trim();
    final end = row['period_end']?.toString().trim();
    if (start != null && start.isNotEmpty && end != null && end.isNotEmpty) {
      if (start == end) return formatPeriodRu(start);
      return '${formatPeriodRu(start)} — ${formatPeriodRu(end)}';
    }
    if (end != null && end.isNotEmpty) {
      return 'по ${formatPeriodRu(end)}';
    }
    if (start != null && start.isNotEmpty) {
      return 'с ${formatPeriodRu(start)}';
    }
    return formatPeriodRu(row['period_date']?.toString());
  }

  Widget _buildXlsDetailRow(Map<String, dynamic> row) {
    final periodLabel = _formatXlsDetailPeriod(row);
    final payDateRaw = row['payment_date']?.toString().trim();
    final payDateStr = (payDateRaw != null && payDateRaw.isNotEmpty)
        ? formatDateRu(payDateRaw)
        : null;
    final hasRegistryAmount = row['opl_vsego'] != null || row['sumopl'] != null;
    final amount = (row['opl_vsego'] as num?)?.toDouble() ??
        (row['sumopl'] as num?)?.toDouble() ??
        (row['charged'] as num?)?.toDouble() ??
        (row['amount'] as num?)?.toDouble() ??
        0;
    final subtitle = hasRegistryAmount
        ? (payDateStr != null ? 'Оплата $payDateStr' : 'Оплата XLS')
        : (row['service_name'] ?? row['tariff_name'] ?? 'Начисление').toString();

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '$periodLabel · $subtitle',
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
            ),
          ),
          Text(
            formatRub(amount),
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}
