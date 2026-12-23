import 'package:flutter/material.dart';

import '../../models/cashier_detail_models.dart';
import '../../utils/app_theme.dart';
import '../../utils/money_format.dart';
import '../../widgets/month_year_picker_dialog.dart';

DateTime? _month(String? iso) {
  final date = DateTime.tryParse(iso ?? '');
  return date == null ? null : DateTime(date.year, date.month);
}

String _label(DateTime? month) => month == null
    ? 'ММ.ГГГГ'
    : '${month.month.toString().padLeft(2, '0')}.${month.year}';

/// Выбор периода не меняет уже введённую кассиром сумму.
class CashierPaymentPeriod extends StatelessWidget {
  final CashierDocumentDetails details;
  final OperationPreviewResult? preview;
  final bool smart;
  final bool enabled;
  final DateTimeRange? selection;
  final void Function(DateTimeRange? range, double? amount) onSelect;
  final bool writeoff;
  final ValueChanged<bool> onWriteoff;

  const CashierPaymentPeriod({
    super.key,
    required this.details,
    required this.preview,
    required this.smart,
    required this.enabled,
    required this.selection,
    required this.onSelect,
    required this.writeoff,
    required this.onWriteoff,
  });

  /// В режиме «По услуге» используем только её собственные месяцы из
  /// предпросмотра. Остатки всего счёта могут относиться к другим услугам.
  Map<DateTime, int> _unpaidCents() {
    final cents = <DateTime, int>{};
    void add(String? iso, double amount) {
      final date = _month(iso);
      if (date != null && amount >= 0.005) {
        cents[date] = (cents[date] ?? 0) + (amount * 100).round();
      }
    }

    if (smart && details.debtBreakdown.isNotEmpty) {
      for (final item in details.debtBreakdown) {
        if (item.kind == 'period') add(item.periodDate, item.amount);
      }
    } else {
      for (final row in preview?.coveredPeriods ?? const []) {
        if (row['kind'] != 'period') continue;
        add(
          row['period_date']?.toString(),
          (row['debt_before'] as num?)?.toDouble() ?? 0,
        );
      }
    }
    return cents;
  }

  Future<void> _pick(
    BuildContext context,
    DateTime? from,
    DateTime? to, {
    required bool start,
  }) async {
    final picked = await showMonthYearPickerDialog(
      context: context,
      initialDate:
          (start ? from : to) ??
          from ??
          _month(details.periodDate) ??
          DateTime.now(),
      firstYear: 2000,
      title: start ? 'Начало периода оплаты' : 'Последний месяц включительно',
    );
    if (!context.mounted || picked == null) return;
    // Перенос границы за другую границу выбирает один месяц.
    final first = start || from == null || from.isAfter(picked) ? picked : from;
    final last = !start || to == null || to.isBefore(picked) ? picked : to;
    onSelect(DateTimeRange(start: first, end: last), null);
  }

  @override
  Widget build(BuildContext context) {
    final cents = _unpaidCents();
    final months = cents.keys.toList()..sort();
    final first = months.firstOrNull;
    final from =
        selection?.start ??
        _month(preview?.periodFrom) ??
        first ??
        (smart ? _month(details.estimatedPeriodFrom) : null);
    final to = selection?.end ?? _month(preview?.periodTo);
    final delta = preview?.roundingDelta;
    final accent = AppTheme.accent(context);
    final chips = <Widget>[];
    var total = 0;
    if (first != null) {
      for (var n = 1; n <= 3; n++) {
        final end = DateTime(first.year, first.month + n - 1);
        final amount = cents[end];
        // Не включаем в заявленный диапазон уже оплаченный месяц.
        if (amount == null) break;
        total += amount;
        final range = DateTimeRange(start: first, end: end);
        final price = total / 100;
        final span = n == 1 ? _label(first) : '${_label(first)}–${_label(end)}';
        chips.add(
          ChoiceChip(
            key: Key('cashier_period_${n}m'),
            selected: selection == range,
            showCheckmark: false,
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            labelPadding: EdgeInsets.zero,
            label: Text(
              '$n мес. ($span)',
              style: const TextStyle(fontSize: 11.5),
            ),
            tooltip: 'Остаток за период ${formatRubForUi(price)}',
            onSelected: enabled ? (_) => onSelect(range, price) : null,
          ),
        );
      }
    }

    Widget monthButton(bool start) => Expanded(
      child: OutlinedButton(
        key: Key(start ? 'cashier_period_from' : 'cashier_period_to'),
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          visualDensity: VisualDensity.compact,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
        onPressed: enabled
            ? () => _pick(context, from, to, start: start)
            : null,
        child: Text(
          '${start ? 'От' : 'По'} ${_label(start ? from : to)}',
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
      ),
    );

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: AppTheme.subtleFill(context),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Период оплаты (включительно)',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
              ),
              if (selection != null) ...[
                const Text('Вручную', style: TextStyle(fontSize: 11.5)),
                TextButton(
                  key: const Key('cashier_period_reset'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: enabled ? () => onSelect(null, null) : null,
                  child: const Text('Авто'),
                ),
              ] else
                Text('Авто', style: TextStyle(fontSize: 12, color: accent)),
            ],
          ),
          Row(
            children: [
              monthButton(true),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 8),
                child: Text('—'),
              ),
              monthButton(false),
            ],
          ),
          if (chips.isNotEmpty)
            Wrap(spacing: 5, runSpacing: 4, children: chips),
          if (delta != null && delta.abs() >= 0.005 && delta.abs() <= 0.50)
            SwitchListTile.adaptive(
              key: const Key('cashier_rounding_switch'),
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(
                'Списать копейки округления (${formatRubForUi(delta, showSign: true)} до 0,00\u00A0₽)',
                style: const TextStyle(fontSize: 12),
              ),
              value: writeoff,
              onChanged: enabled ? onWriteoff : null,
            ),
        ],
      ),
    );
  }
}
