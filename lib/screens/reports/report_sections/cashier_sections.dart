import 'package:flutter/material.dart';
import '../../../widgets/ios_ui.dart';
import '../../../utils/app_theme.dart';
import '../report_utils.dart';
import 'section_card.dart';

/// Секции по кассе и платежам.
///
/// Все цифры приходят с сервера агрегированными: считать их на клиенте
/// из выборки с лимитом означало бы показывать срез вместо итога.

String _money(num? v) => fmtRub((v ?? 0).toDouble());

String _sourceLabel(String? source) => switch (source) {
      'cashier' => 'Только касса',
      'xls' => 'Только реестр XLS',
      _ => 'Все поступления (Касса + Реестр XLS)',
    };

Widget _sourceSwitcherRow({
  required String activeSource,
  required ValueChanged<String> onChanged,
}) {
  return Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: SizedBox(
      width: double.infinity,
      child: SegmentedButton<String>(
        segments: const [
          ButtonSegment(value: 'all', label: Text('Касса + XLS', style: TextStyle(fontSize: 11))),
          ButtonSegment(value: 'cashier', label: Text('Касса', style: TextStyle(fontSize: 11))),
          ButtonSegment(value: 'xls', label: Text('Реестр XLS', style: TextStyle(fontSize: 11))),
        ],
        selected: {activeSource},
        onSelectionChanged: (v) => onChanged(v.first),
        style: const ButtonStyle(
          visualDensity: VisualDensity.compact,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      ),
    ),
  );
}

String _date(String? iso) {
  if (iso == null) return '—';
  final d = DateTime.tryParse(iso);
  if (d == null) return iso;
  return '${d.day.toString().padLeft(2, '0')}.'
      '${d.month.toString().padLeft(2, '0')}.${d.year}';
}

/// Плитка «метрика + подпись».
class _Metric extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  final String? hint;

  const _Metric({
    required this.label,
    required this.value,
    required this.color,
    this.hint,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return IosGlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(value,
              style: TextStyle(
                  fontSize: 15, fontWeight: FontWeight.w700, color: color)),
          const SizedBox(height: 2),
          Text(label,
              style: TextStyle(fontSize: 11, color: cs.onSurface.withAlpha(165))),
          if (hint != null)
            Text(hint!,
                style: TextStyle(fontSize: 10, color: cs.onSurface.withAlpha(120))),
        ],
      ),
    );
  }
}

/// Кассовая смена: чем кассир закрывает день.
class CashierShiftSection extends StatelessWidget {
  final Map<String, dynamic> data;

  const CashierShiftSection({super.key, required this.data});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final days = (data['by_day'] as List? ?? const []).cast<Map<String, dynamic>>();
    final services =
        ((data['by_service'] as List?) ?? const []).cast<Map<String, dynamic>>();
    final cashiers =
        ((data['by_cashier'] as List?) ?? const []).cast<Map<String, dynamic>>();
    final undone = (data['undone'] as num?)?.toInt() ?? 0;

    return ReportSectionCard(
      icon: Icons.point_of_sale,
      title: 'Кассовая смена',
      color: AppTheme.green(context),
      subtitle: data['date'] == null ? 'За весь период' : _date(data['date'] as String?),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _Metric(label: 'Принято в кассе', value: _money(data['total'] as num?),
                  color: AppTheme.green(context)),
              _Metric(label: 'Чеков',
                  value: '${(data['operations'] as num?)?.toInt() ?? 0}',
                  color: AppTheme.accent(context)),
              _Metric(label: 'Лицевых счетов',
                  value: '${(data['accounts'] as num?)?.toInt() ?? 0}',
                  color: AppTheme.accent(context)),
              _Metric(label: 'Средний платёж',
                  value: _money(data['average'] as num?), color: Colors.teal),
              if (undone > 0)
                _Metric(label: 'Отмен', value: '$undone', color: AppTheme.red(context),
                    hint: 'в сумму не входят'),
              if (((data['xls_registry_total'] as num?)?.toDouble() ?? 0) > 0.01)
                _Metric(
                  label: 'Реестры XLS',
                  value: _money(data['xls_registry_total'] as num?),
                  color: Colors.teal,
                  hint: '${(data['xls_registry_count'] as num?)?.toInt() ?? 0} плат.',
                ),
            ],
          ),
          if (days.isNotEmpty) ...[
            const SizedBox(height: 14),
            const Text('Смены по дням', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                columnSpacing: 16, horizontalMargin: 4,
                dataRowMinHeight: 32, dataRowMaxHeight: 40, headingRowHeight: 36,
                columns: const [
                  DataColumn(label: Text('Дата')),
                  DataColumn(label: Text('Касса'), numeric: true),
                  DataColumn(label: Text('Чеки'), numeric: true),
                  DataColumn(label: Text('ЛС'), numeric: true),
                  DataColumn(label: Text('Средний чек'), numeric: true),
                  DataColumn(label: Text('Отмены'), numeric: true),
                  DataColumn(label: Text('XLS'), numeric: true),
                ],
                rows: [for (final day in days) DataRow(cells: [
                  DataCell(Text(day['date'] == null ? 'Без даты' : _date(day['date'] as String?))),
                  DataCell(Text(_money(day['total'] as num?))),
                  DataCell(Text('${day['operations'] ?? 0}')),
                  DataCell(Text('${day['accounts'] ?? 0}')),
                  DataCell(Text(_money(day['average'] as num?))),
                  DataCell(Text('${day['undone'] ?? 0}')),
                  DataCell(Text(_money(day['xls_registry_total'] as num?))),
                ])],
              ),
            ),
          ],
          if (services.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text('По услугам',
                style: TextStyle(
                    fontSize: 12, fontWeight: FontWeight.w600,
                    color: cs.onSurface.withAlpha(175))),
            const SizedBox(height: 6),
            ...services.map((s) => _row(
                  context,
                  s['label']?.toString() ?? '—',
                  _money(s['amount'] as num?),
                  '${(s['count'] as num?)?.toInt() ?? 0} оп.',
                )),
          ],
          if (cashiers.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('По кассирам',
                style: TextStyle(
                    fontSize: 12, fontWeight: FontWeight.w600,
                    color: cs.onSurface.withAlpha(175))),
            const SizedBox(height: 6),
            ...cashiers.map((c) {
              final un = (c['undone'] as num?)?.toInt() ?? 0;
              return _row(
                context,
                c['cashier']?.toString() ?? '—',
                _money(c['amount'] as num?),
                '${(c['count'] as num?)?.toInt() ?? 0} оп.'
                    '${un > 0 ? ' · отмен $un' : ''}',
                warn: un > 0,
              );
            }),
          ],
          if (services.isEmpty && cashiers.isEmpty && days.isEmpty && (data['xls_registry_count'] ?? 0) == 0)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text('За период платежей не было',
                  style: TextStyle(fontSize: 13, color: cs.onSurface.withAlpha(150))),
            ),
        ],
      ),
    );
  }

  Widget _row(BuildContext context, String label, String value, String sub,
      {bool warn = false}) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: const TextStyle(fontSize: 12.5)),
                Text(sub,
                    style: TextStyle(
                        fontSize: 10.5,
                        color: warn ? AppTheme.red(context) : cs.onSurface.withAlpha(140))),
              ],
            ),
          ),
          Text(value,
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }
}

/// Реестр платежей: построчно для бухгалтерии, с кликом на карточку ЛС и фильтром источника.
class PaymentsRegisterSection extends StatelessWidget {
  final Map<String, dynamic> data;
  final void Function(Map<String, dynamic>)? onPersonTap;
  final String searchQuery;
  final String? activeSource;
  final ValueChanged<String>? onSourceChanged;

  const PaymentsRegisterSection({
    super.key,
    required this.data,
    this.onPersonTap,
    this.searchQuery = '',
    this.activeSource,
    this.onSourceChanged,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final allRows = data['rows'] as List? ?? const [];
    final rows = filterReportRows(allRows, searchQuery);
    final truncated = data['truncated'] == true;
    final count = (data['count'] as num?)?.toInt() ?? allRows.length;
    final selected = searchQuery.isEmpty ? data : summarizePayments(rows);
    final byChannel = selected['by_channel'] as Map?;
    final chCashier = byChannel?['cashier'] as Map?;
    final chXls = byChannel?['xls_registry'] as Map?;
    final src = activeSource ?? data['source']?.toString() ?? 'all';

    return ReportSectionCard(
      icon: Icons.receipt_long,
      title: 'Реестр платежей',
      color: Colors.teal,
      subtitle: 'платежей: ${searchQuery.isEmpty ? count : '${rows.length}/$count'} · '
          'итог: ${_money(selected['total'] as num?)} · ${_sourceLabel(src)}',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (onSourceChanged != null)
            _sourceSwitcherRow(activeSource: src, onChanged: onSourceChanged!),
          if (chCashier != null || chXls != null) ...[
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                if (chCashier != null && ((chCashier['count'] as num?)?.toInt() ?? 0) > 0)
                  IosStatusPill(
                    label: 'Касса: ${_money(chCashier['amount'] as num?)} (${chCashier['count']})',
                    color: AppTheme.green(context),
                  ),
                if (chXls != null && ((chXls['count'] as num?)?.toInt() ?? 0) > 0)
                  IosStatusPill(
                    label: 'XLS/банк: ${_money(chXls['amount'] as num?)} (${chXls['count']})',
                    color: AppTheme.accent(context),
                  ),
              ],
            ),
            const SizedBox(height: 8),
          ],
          if (rows.isEmpty)
            Text(
              searchQuery.isNotEmpty
                  ? 'По запросу «$searchQuery» платежей не найдено'
                  : 'За период платежей не было',
              style: TextStyle(fontSize: 13, color: cs.onSurface.withAlpha(150)),
            )
          else ...[
            if (truncated)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'Показаны первые ${allRows.length} из $count. '
                  'Итоговая сумма — по всему периоду.',
                  style: TextStyle(fontSize: 11, color: AppTheme.orange(context)),
                ),
              ),
            _RegisterRows(
              key: ValueKey((src, searchQuery)),
              rows: rows, entry: _entry,
            ),
          ],
        ],
      ),
    );
  }

  Widget _entry(BuildContext context, Map<String, dynamic> r) {
    final cs = Theme.of(context).colorScheme;
    final period = paymentPeriodLabel(r);
    final channelLabel = r['channel_label']?.toString();
    final isXls = r['channel'] == 'xls_registry';
    final hasDoc = r['doc_id'] != null;
    final canTap = onPersonTap != null && hasDoc;

    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: canTap ? () => onPersonTap!(r) : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (channelLabel != null && channelLabel.isNotEmpty) ...[
                        IosStatusPill(
                          label: isXls ? 'XLS' : 'Касса',
                          color: isXls ? AppTheme.accent(context) : AppTheme.green(context),
                        ),
                        const SizedBox(width: 6),
                      ],
                      Expanded(
                        child: Text(
                          '${r['account_number'] ?? '—'} · ${r['fio'] ?? 'без имени'}',
                          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  Text(
                    [
                      _date(r['date'] as String?),
                      if (r['time'] != null) r['time'].toString(),
                      r['service']?.toString() ?? '',
                      if (period.isNotEmpty) 'за $period',
                      r['cashier']?.toString() ?? '',
                    ].where((e) => e.isNotEmpty).join(' · '),
                    style: TextStyle(fontSize: 10.5, color: cs.onSurface.withAlpha(140)),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(_money(r['amount'] as num?),
                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
            if (canTap) ...[
              const SizedBox(width: 2),
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(Icons.chevron_right, size: 15, color: cs.onSurfaceVariant),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Работа кассиров за период.
class CashierPerformanceSection extends StatelessWidget {
  final List<Map<String, dynamic>> rows;

  const CashierPerformanceSection({super.key, required this.rows});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final total = rows.fold<double>(
        0, (a, r) => a + ((r['amount'] as num?)?.toDouble() ?? 0));

    return ReportSectionCard(
      icon: Icons.badge,
      title: 'Работа кассиров',
      color: AppTheme.accent(context),
      subtitle: 'всего принято: ${_money(total)}',
      child: rows.isEmpty
          ? Text('Нет данных за период',
              style: TextStyle(fontSize: 13, color: cs.onSurface.withAlpha(150)))
          : Column(
              children: rows.map((r) {
                final amount = (r['amount'] as num?)?.toDouble() ?? 0;
                final share = total > 0 ? amount / total : 0.0;
                final undone = (r['undone'] as num?)?.toInt() ?? 0;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(r['cashier']?.toString() ?? '—',
                                style: const TextStyle(
                                    fontSize: 13, fontWeight: FontWeight.w500)),
                          ),
                          Text(_money(amount),
                              style: const TextStyle(
                                  fontSize: 13, fontWeight: FontWeight.w600)),
                        ],
                      ),
                      const SizedBox(height: 4),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: share,
                          minHeight: 5,
                          backgroundColor: cs.onSurface.withAlpha(18),
                          valueColor: AlwaysStoppedAnimation(
                              undone > 0 ? AppTheme.orange(context) : AppTheme.accent(context)),
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${(r['count'] as num?)?.toInt() ?? 0} операций · '
                        'ЛС ${(r['accounts'] as num?)?.toInt() ?? 0} · '
                        'средний ${_money(r['average'] as num?)}'
                        '${undone > 0 ? ' · отмен $undone' : ''}',
                        style: TextStyle(
                            fontSize: 10.5,
                            color: undone > 0
                                ? AppTheme.orange(context)
                                : cs.onSurface.withAlpha(140)),
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
    );
  }
}

/// Структура поступлений: текущее / долг / аванс + каналы и переключатель источника.
class PaymentStructureSection extends StatelessWidget {
  final Map<String, dynamic> data;
  final String? activeSource;
  final ValueChanged<String>? onSourceChanged;

  const PaymentStructureSection({
    super.key,
    required this.data,
    this.activeSource,
    this.onSourceChanged,
  });

  Color _bucketColor(BuildContext context, Object? key) => switch (key) {
    'current' => AppTheme.green(context),
    'debt' => AppTheme.orange(context),
    'advance' => AppTheme.accent(context),
    _ => Colors.grey,
  };

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final buckets =
        ((data['buckets'] as List?) ?? const []).cast<Map<String, dynamic>>();
    final total = (data['total'] as num?)?.toDouble() ?? 0;
    final src = activeSource ?? data['source']?.toString() ?? 'all';
    final byChannel = data['by_channel'] as Map?;
    final chCashier = byChannel?['cashier'] as Map?;
    final chXls = byChannel?['xls_registry'] as Map?;

    return ReportSectionCard(
      icon: Icons.call_split,
      title: 'Структура поступлений',
      color: Colors.deepPurple,
      subtitle: 'всего: ${_money(total)} · ${_sourceLabel(src)}',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (onSourceChanged != null)
            _sourceSwitcherRow(activeSource: src, onChanged: onSourceChanged!),
          if (chCashier != null || chXls != null) ...[
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                if (chCashier != null && ((chCashier['count'] as num?)?.toInt() ?? 0) > 0)
                  IosStatusPill(
                    label: 'Касса: ${_money(chCashier['amount'] as num?)} (${chCashier['count']})',
                    color: AppTheme.green(context),
                  ),
                if (chXls != null && ((chXls['count'] as num?)?.toInt() ?? 0) > 0)
                  IosStatusPill(
                    label: 'XLS/банк: ${_money(chXls['amount'] as num?)} (${chXls['count']})',
                    color: AppTheme.accent(context),
                  ),
              ],
            ),
            const SizedBox(height: 10),
          ],
          if (total == 0)
            Text('За период платежей не было',
                style: TextStyle(fontSize: 13, color: cs.onSurface.withAlpha(150)))
          else ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Row(
                children: buckets.map((b) {
                  final share = (b['share'] as num?)?.toDouble() ?? 0;
                  if (share <= 0) return const SizedBox.shrink();
                  return Expanded(
                    flex: (share * 10).round().clamp(1, 1000),
                    child: Container(
                      height: 10,
                      color: _bucketColor(context, b['key']),
                    ),
                  );
                }).toList(),
              ),
            ),
            const SizedBox(height: 12),
            ...buckets.map((b) {
              final color = _bucketColor(context, b['key']);
              return Padding(
                padding: const EdgeInsets.only(bottom: 7),
                child: Row(
                  children: [
                    Container(width: 10, height: 10,
                        decoration: BoxDecoration(
                            color: color, shape: BoxShape.circle)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(b['label']?.toString() ?? '—',
                          style: const TextStyle(fontSize: 12.5)),
                    ),
                    Text('${b['share'] ?? 0}%',
                        style: TextStyle(
                            fontSize: 11, color: cs.onSurface.withAlpha(150))),
                    const SizedBox(width: 10),
                    Text(_money(b['amount'] as num?),
                        style: const TextStyle(
                            fontSize: 12.5, fontWeight: FontWeight.w600)),
                  ],
                ),
              );
            }),
          ],
        ],
      ),
    );
  }
}

/// Расширенная сводка собираемости (честные метрики без искажения >100%).
class CollectionSummarySection extends StatelessWidget {
  final Map<String, dynamic> data;
  final void Function(Map<String, dynamic>)? onPersonTap;

  const CollectionSummarySection({super.key, required this.data, this.onPersonTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final current = (data['collection_current'] as num?)?.toDouble() ?? 0;
    final payersShare = (data['payers_share'] as num?)?.toDouble() ?? 0;
    final cashflow = (data['cashflow_ratio'] as num?)?.toDouble() ??
        (data['collection_total'] as num?)?.toDouble() ?? 0;
    final paidAccounts = (data['paid_accounts'] as num?)?.toInt() ?? 0;
    final uniqueAccounts = (data['unique_accounts'] as num?)?.toInt() ?? 0;
    final unpaidAccounts = (data['unpaid_accounts'] as num?)?.toInt() ?? 0;
    final grossDebt = ((data['period_end_gross_debt'] ?? data['gross_debt']) as num?)?.toDouble() ??
        ((data['debt_end'] as num?)?.toDouble() ?? 0);
    final debtDelta = (data['debt_delta'] as num?)?.toDouble() ?? 0;
    final avgDebtDebtor = (data['avg_debt_per_debtor'] as num?)?.toDouble() ??
        ((data['avg_debt'] as num?)?.toDouble() ?? 0);
    final chronicCount = (data['chronic_debtors_count'] as num?)?.toInt() ?? 0;
    final chronicSum = (data['chronic_debt_sum'] as num?)?.toDouble() ?? 0;
    final chronicShare = (data['chronic_debt_share'] as num?)?.toDouble() ?? 0;
    final top10Share = (data['top10_debt_share_pct'] as num?)?.toDouble() ?? 0;
    final balanceAdjustment = (data['balance_adjustment'] as num?)?.toDouble() ?? 0;
    final adjCount = (data['accounts_with_adjustment_count'] as num?)?.toInt() ?? 0;
    final adjAccounts = ((data['adjustment_accounts'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final isOpenPeriod = data['is_open_period'] == true;
    final overdueDebt = (data['overdue_debt'] as num?)?.toDouble() ?? grossDebt;
    final currentDue = (data['current_accrual_due'] as num?)?.toDouble() ?? 0;

    final paidCur = (data['paid_current'] as num?)?.toDouble() ?? 0;
    final paidDebt = (data['paid_old_debt'] as num?)?.toDouble() ??
        (data['paid_debt'] as num?)?.toDouble() ?? 0;
    final paidAdv = (data['paid_advance'] as num?)?.toDouble() ?? 0;
    final paidSum = paidCur + paidDebt + paidAdv;
    final channelsRec = data['channels_reconciliation'] is Map
        ? Map<String, dynamic>.from(data['channels_reconciliation'] as Map)
        : null;

    return ReportSectionCard(
      icon: Icons.account_balance_wallet,
      title: 'Собираемость (детально)',
      color: AppTheme.accent(context),
      subtitle: '${uniqueAccounts > 0 ? "$uniqueAccounts ЛС · " : ""}${data['scope'] ?? 'вся база'}',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (isOpenPeriod)
            IosGlassCard(
              padding: const EdgeInsets.all(10),
              margin: const EdgeInsets.only(bottom: 10),
              tintColor: AppTheme.orange(context).withAlpha(18),
              child: Text(
                'Открытый период: просроченный долг ${_money(overdueDebt)} · текущее начисление ${_money(currentDue)}',
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppTheme.orange(context)),
              ),
            ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _Metric(label: 'Начислено', value: _money(data['charged'] as num?), color: AppTheme.accent(context)),
              _Metric(label: 'Поступило', value: _money(data['paid'] as num?), color: AppTheme.green(context)),
              _Metric(label: 'Валовой долг', value: _money(grossDebt), color: AppTheme.red(context)),
              _Metric(
                label: 'Изменение долга',
                value: '${debtDelta >= 0 ? "+" : "−"}${_money(debtDelta.abs())}',
                color: debtDelta <= 0.01 ? AppTheme.green(context) : AppTheme.red(context),
              ),
              _Metric(
                label: 'Должников',
                value: '${(data['debtors_count'] as num?)?.toInt() ?? 0}',
                color: AppTheme.orange(context),
              ),
              _Metric(
                label: 'Ср. долг должника',
                value: _money(avgDebtDebtor),
                color: Colors.brown,
              ),
            ],
          ),
          const SizedBox(height: 14),
          _bar(
            context,
            'Текущая собираемость (0–100%)',
            current,
            current >= 80 ? AppTheme.green(context) : current >= 50 ? AppTheme.orange(context) : AppTheme.red(context),
            'закрыто начислений периода (по каждому ЛС без учёта чужих переплат)',
          ),
          const SizedBox(height: 9),
          _bar(
            context,
            'Охват плательщиков',
            payersShare,
            payersShare >= 70 ? AppTheme.green(context) : payersShare >= 40 ? AppTheme.orange(context) : AppTheme.red(context),
            uniqueAccounts > 0
                ? '$paidAccounts из $uniqueAccounts ЛС платили ($unpaidAccounts внесли 0 ₽)'
                : 'доля лицевых счетов с оплатой',
          ),
          const SizedBox(height: 9),
          _bar(
            context,
            'Поступления к начислениям',
            cashflow,
            AppTheme.accent(context),
            cashflow > 100
                ? 'выше 100% за счёт погашения прошлых долгов и авансов'
                : 'все живые деньги периода к начисленному',
          ),
          const SizedBox(height: 12),
          Text(
            'Куда пошли поступления',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: cs.onSurface.withAlpha(185),
            ),
          ),
          if (paidSum > 0.01) ...[
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(5),
              child: Row(
                children: [
                  if (paidCur > 0.01)
                    Expanded(
                      flex: (paidCur / paidSum * 1000).round().clamp(1, 1000),
                      child: Container(height: 8, color: AppTheme.green(context)),
                    ),
                  if (paidDebt > 0.01)
                    Expanded(
                      flex: (paidDebt / paidSum * 1000).round().clamp(1, 1000),
                      child: Container(height: 8, color: AppTheme.accent(context)),
                    ),
                  if (paidAdv > 0.01)
                    Expanded(
                      flex: (paidAdv / paidSum * 1000).round().clamp(1, 1000),
                      child: Container(height: 8, color: Colors.teal),
                    ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 8),
          _line(context, 'Текущие начисления', paidCur, color: AppTheme.green(context)),
          _line(context, 'Погашение прошлых долгов', paidDebt, color: AppTheme.accent(context)),
          _line(context, 'Аванс / переплата вперёд', paidAdv, color: Colors.teal),
          if (balanceAdjustment.abs() > 0.005 || adjCount > 0 || adjAccounts.isNotEmpty) ...[
            const SizedBox(height: 10),
            BalanceAdjustmentBlock(
              adjustment: balanceAdjustment,
              accountsCount: adjCount > 0 ? adjCount : adjAccounts.length,
              accounts: adjAccounts,
              onPersonTap: onPersonTap,
            ),
          ],
          if (channelsRec != null) ...[
            const SizedBox(height: 10),
            ChannelsReconciliationBlock(rec: channelsRec),
          ],
          if (chronicCount > 0 ||
              top10Share > 0 ||
              ((data['court_ready_count'] as num?)?.toInt() ?? 0) > 0 ||
              ((data['sid_over_36m_count'] as num?)?.toInt() ?? 0) > 0) ...[
            const SizedBox(height: 10),
            IosGlassCard(
              padding: const EdgeInsets.all(10),
              tintColor: AppTheme.red(context).withAlpha(isDark ? 22 : 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (chronicCount > 0)
                    Text(
                      'Хронические должники (6+ мес. без оплаты): $chronicCount ЛС · '
                      '${_money(chronicSum)} (${chronicShare.toStringAsFixed(1)}% валового долга)',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.red(context),
                      ),
                    ),
                  if (((data['court_ready_count'] as num?)?.toInt() ?? 0) > 0) ...[
                    const SizedBox(height: 3),
                    Text(
                      'На судебный приказ: ${data['court_ready_count']} ЛС · ${_money(data['court_ready_sum'] as num?)}',
                      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.systemIndigo),
                    ),
                  ],
                  if (((data['sid_over_36m_count'] as num?)?.toInt() ?? 0) > 0) ...[
                    const SizedBox(height: 3),
                    Text(
                      'Риск СИД (>36 мес.): ${data['sid_over_36m_count']} ЛС · ${_money(data['sid_over_36m_sum'] as num?)}',
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppTheme.red(context)),
                    ),
                  ],
                  if (top10Share > 0) ...[
                    if (chronicCount > 0) const SizedBox(height: 3),
                    Text(
                      'Концентрация: топ-10% должников держат ${top10Share.toStringAsFixed(1)}% всего долга',
                      style: TextStyle(
                        fontSize: 11,
                        color: cs.onSurface.withAlpha(185),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _bar(BuildContext context, String label, double pct, Color color, String hint) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: Text(label, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600))),
            Text(
              '${pct.toStringAsFixed(1)} %',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: color),
            ),
          ],
        ),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: (pct / 100).clamp(0.0, 1.0),
            minHeight: 6,
            backgroundColor: cs.onSurface.withAlpha(18),
            valueColor: AlwaysStoppedAnimation(color),
          ),
        ),
        const SizedBox(height: 2),
        Text(hint, style: TextStyle(fontSize: 10, color: cs.onSurface.withAlpha(140))),
      ],
    );
  }

  Widget _line(BuildContext context, String label, num? value, {Color? color}) => Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Row(
          children: [
            if (color != null) ...[
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 6),
            ],
            Expanded(child: Text(label, style: const TextStyle(fontSize: 12))),
            Text(_money(value), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
          ],
        ),
      );
}

/// Распределение долгов по всей базе.
class DebtDistributionSection extends StatelessWidget {
  final Map<String, dynamic> data;

  const DebtDistributionSection({super.key, required this.data});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final groups =
        ((data['groups'] as List?) ?? const []).cast<Map<String, dynamic>>();
    final totalDebt = (data['total_debt'] as num?)?.toDouble() ?? 0;
    final debtors = (data['total_debtors'] as num?)?.toInt() ?? 0;
    final maxCount = groups.fold<int>(
        1, (m, g) => ((g['count'] as num?)?.toInt() ?? 0) > m
            ? (g['count'] as num).toInt() : m);

    return ReportSectionCard(
      icon: Icons.bar_chart,
      title: 'Распределение долгов',
      color: AppTheme.red(context),
      subtitle: 'должников $debtors · ${_money(totalDebt)} · '
          '${data['scope'] ?? 'вся база'}',
      child: groups.isEmpty
          ? Text('Нет данных',
              style: TextStyle(fontSize: 13, color: cs.onSurface.withAlpha(150)))
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ...groups.where((g) => ((g['count'] as num?)?.toInt() ?? 0) > 0)
                    .map((g) {
                  final count = (g['count'] as num?)?.toInt() ?? 0;
                  final sum = (g['total'] as num?)?.toDouble() ?? 0;
                  final share = totalDebt > 0 ? sum / totalDebt : 0.0;
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 9),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(g['label']?.toString() ?? '—',
                                  style: const TextStyle(fontSize: 12.5)),
                            ),
                            Text('$count ЛС',
                                style: TextStyle(
                                    fontSize: 11,
                                    color: cs.onSurface.withAlpha(150))),
                            const SizedBox(width: 10),
                            Text(_money(sum),
                                style: const TextStyle(
                                    fontSize: 12.5, fontWeight: FontWeight.w600)),
                          ],
                        ),
                        const SizedBox(height: 4),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: (count / maxCount).clamp(0.0, 1.0),
                            minHeight: 5,
                            backgroundColor: cs.onSurface.withAlpha(18),
                            valueColor: AlwaysStoppedAnimation(AppTheme.red(context)),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text('${(share * 100).toStringAsFixed(1)} % всего долга',
                            style: TextStyle(
                                fontSize: 10, color: cs.onSurface.withAlpha(130))),
                      ],
                    ),
                  );
                }),
                if ((data['zero_balance_count'] as num?) != null || (data['overpaid_count'] as num?) != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        IosStatusPill(
                          label: 'Нулевой баланс: ${(data['zero_balance_count'] as num?)?.toInt() ?? 0} ЛС',
                          color: AppTheme.green(context),
                        ),
                        if (((data['overpaid_count'] as num?)?.toInt() ?? 0) > 0)
                          IosStatusPill(
                            label: 'Переплаты: ${(data['overpaid_count'] as num).toInt()} ЛС (${_money(data['overpaid_total'] as num?)})',
                            color: Colors.teal,
                          ),
                      ],
                    ),
                  )
                else if ((data['no_debt_count'] as num?) != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      'Без долга: ${(data['no_debt_count'] as num).toInt()} ЛС',
                      style: TextStyle(
                          fontSize: 11.5, color: AppTheme.green(context)),
                    ),
                  ),
              ],
            ),
    );
  }
}

class _RegisterRows extends StatefulWidget {
  final List<Map<String, dynamic>> rows;
  final Widget Function(BuildContext context, Map<String, dynamic> row) entry;

  const _RegisterRows({super.key, required this.rows, required this.entry});

  @override
  State<_RegisterRows> createState() => _RegisterRowsState();
}

class _RegisterRowsState extends State<_RegisterRows> {
  int _visible = 60;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      for (final row in widget.rows.take(_visible)) widget.entry(context, row),
      if (widget.rows.length > _visible)
        TextButton(
          onPressed: () => setState(() => _visible += 60),
          child: Text('Показано $_visible из ${widget.rows.length}. Загрузить ещё'),
        ),
    ],
  );
}
