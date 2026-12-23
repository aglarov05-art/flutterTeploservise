import 'package:flutter/material.dart';

import '../../models/cashier_detail_models.dart';
import '../../utils/app_theme.dart';
import '../../utils/money_format.dart';
import '../../widgets/money_label.dart';
import '../../widgets/ios_ui.dart';
import '../../widgets/isolated_scroll_area.dart';

/// Таблица услуг при доступной ширине от 620 px, иначе карточки.
///
/// Поддерживает:
/// - бейдж «Доп.» для дополнительных услуг (`isExtra`);
/// - явную метку «Переплата» вместо отрицательного долга;
/// - переключатель «Показать / Скрыть нулевые (N)» (по умолчанию нулевые скрыты);
/// - клик по строке услуги → выбор услуги в панели операций / BottomSheet;
/// - независимый изолированный скролл списка строк на Desktop/Web (`isolateScroll`).
class CashierServicesTable extends StatefulWidget {
  final List<CashierServiceRow> services;
  final CashierTotals totals;
  final String? selectedServiceKey;
  final ValueChanged<CashierServiceRow>? onServiceTap;
  final Map<String, String> chargeModes;
  final ValueChanged<String>? onChargeTap;
  final bool isolateScroll;
  final bool compact;
  final double? maxRowsHeight;

  const CashierServicesTable({
    super.key,
    required this.services,
    required this.totals,
    this.selectedServiceKey,
    this.onServiceTap,
    this.chargeModes = const {},
    this.onChargeTap,
    this.isolateScroll = false,
    this.compact = false,
    this.maxRowsHeight,
  });

  @override
  State<CashierServicesTable> createState() => _CashierServicesTableState();
}

class _CashierServicesTableState extends State<CashierServicesTable> {
  bool _hideZero = true;
  final ScrollController _rowsScrollCtrl = ScrollController();

  @override
  void dispose() {
    _rowsScrollCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);

    final zeroCount = widget.services.where((s) => s.isAllZero).length;
    final hasNonZero = widget.services.length > zeroCount;
    final effectiveHideZero = _hideZero && hasNonZero;
    final visible = effectiveHideZero
        ? widget.services.where((s) => !s.isAllZero).toList()
        : widget.services;

    Widget content({required bool useTable}) {
      // В узкой колонке десктопа шапка остаётся над прокручиваемым списком.
      final toggleBelow = !useTable && !widget.isolateScroll;
      final zeroToggle = zeroCount > 0 && hasNonZero
          ? FilterChip(
              key: const Key('cashier_hide_zero_services_chip'),
              selected: !_hideZero,
              label: Text(
                _hideZero
                    ? 'Показать нулевые ($zeroCount)'
                    : 'Скрыть нулевые ($zeroCount)',
                style: const TextStyle(fontSize: 11.5),
              ),
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: toggleBelow
                  ? MaterialTapTargetSize.padded
                  : MaterialTapTargetSize.shrinkWrap,
              onSelected: (showZero) => setState(() => _hideZero = !showZero),
            )
          : null;

      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IosSquircleIcon(
                    icon: Icons.receipt_long_rounded,
                    color: accent,
                    size: widget.compact ? 24 : 28,
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Начисления и долги по услугам',
                          style: TextStyle(
                            fontSize: widget.compact ? 14 : 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (widget.onServiceTap != null && !widget.compact)
                          Text(
                            'Нажмите на услугу для быстрого выбора операции',
                            style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(140)),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              if (!toggleBelow && zeroToggle != null) zeroToggle,
            ],
          ),
          SizedBox(height: widget.compact ? 8 : 12),
          if (visible.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: Text(
                  'Нет услуг для отображения',
                  style: TextStyle(fontSize: 13, color: cs.onSurface.withAlpha(150)),
                ),
              ),
            )
          else if (useTable)
            _buildDesktopTable(context, visible, cs, accent, green, orange, red)
          else
            _buildMobileCards(context, visible, cs, accent, green, orange, red),
          if (toggleBelow && zeroToggle != null) ...[
            const SizedBox(height: 6),
            zeroToggle,
          ],
        ],
      );
    }

    return IosGlassCard(
      key: const Key('cashier_services_table_card'),
      padding: EdgeInsets.symmetric(
        horizontal: widget.compact ? 12 : 14,
        vertical: widget.compact ? 10 : 14,
      ),
      child: LayoutBuilder(
        builder: (_, box) => content(useTable: box.maxWidth >= 620),
      ),
    );
  }

  Widget _buildDesktopTable(
    BuildContext context,
    List<CashierServiceRow> rows,
    ColorScheme cs,
    Color accent,
    Color green,
    Color orange,
    Color red,
  ) {
    final headerStyle = TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w700,
      color: cs.onSurface.withAlpha(140),
    );

    return Column(
      children: [
        Container(
          padding: EdgeInsets.symmetric(horizontal: 10, vertical: widget.compact ? 5 : 7),
          decoration: BoxDecoration(
            color: AppTheme.subtleFill(context),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              Expanded(flex: 32, child: Text('Услуга', style: headerStyle)),
              Expanded(flex: 13, child: Text('На начало', textAlign: TextAlign.right, style: headerStyle)),
              Expanded(flex: 13, child: Text('Начислено', textAlign: TextAlign.right, style: headerStyle)),
              Expanded(flex: 13, child: Text('Перерасчёт', textAlign: TextAlign.right, style: headerStyle)),
              Expanded(flex: 13, child: Text('Оплачено', textAlign: TextAlign.right, style: headerStyle)),
              Expanded(flex: 16, child: Text('Итого', textAlign: TextAlign.right, style: headerStyle)),
            ],
          ),
        ),
        SizedBox(height: widget.compact ? 2 : 4),
        if (widget.isolateScroll && widget.maxRowsHeight != null)
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: widget.maxRowsHeight!),
            child: IsolatedScrollArea(
              key: const Key('cashier_services_scroll_area'),
              controller: _rowsScrollCtrl,
              isolate: true,
              showScrollbar: true,
              showFocusOutline: true,
              borderRadius: BorderRadius.circular(10),
              builder: (ctx, ctrl, physics) => ListView.builder(
                key: const Key('cashier_services_list_view'),
                controller: ctrl,
                primary: false,
                shrinkWrap: true,
                physics: physics,
                padding: const EdgeInsets.only(right: 8),
                itemCount: rows.length,
                itemBuilder: (c, i) =>
                    _desktopRow(c, rows[i], cs, accent, green, orange, red),
              ),
            ),
          )
        else
          for (final s in rows) _desktopRow(context, s, cs, accent, green, orange, red),
        Divider(height: widget.compact ? 10 : 16),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: 10, vertical: widget.compact ? 2 : 4),
          child: Row(
            children: [
              const Expanded(
                flex: 32,
                child: Text('ИТОГО', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
              ),
              Expanded(
                flex: 13,
                child: Text(
                  formatMoneyNumberForUi(widget.totals.debtStart),
                  textAlign: TextAlign.right,
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
              ),
              Expanded(
                flex: 13,
                child: Text(
                  formatMoneyNumberForUi(widget.totals.charged),
                  textAlign: TextAlign.right,
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
              ),
              Expanded(
                flex: 13,
                child: Text(
                  formatMoneyNumberForUi(widget.totals.recalc, showSign: true),
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: widget.totals.recalc < -0.005
                        ? green
                        : (widget.totals.recalc > 0.005 ? orange : cs.onSurface),
                  ),
                ),
              ),
              Expanded(
                flex: 13,
                child: Text(
                  formatMoneyNumberForUi(widget.totals.paid),
                  textAlign: TextAlign.right,
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: green),
                ),
              ),
              Expanded(
                flex: 16,
                child: Text(
                  widget.totals.debtEnd <= -0.005
                      ? 'Аванс ${formatRubForUi(widget.totals.debtEnd.abs())}'
                      : formatRubForUi(widget.totals.debtEnd),
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: widget.totals.debtEnd >= 0.005 ? red : green,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _desktopRow(
    BuildContext context,
    CashierServiceRow s,
    ColorScheme cs,
    Color accent,
    Color green,
    Color orange,
    Color red,
  ) {
    final isSelected = widget.selectedServiceKey == s.key;
    final endColor = s.hasDebt ? red : (s.isOverpaid ? AppTheme.systemMint : green);
    return InkWell(
      key: Key('cashier_service_row_${s.key}'),
      onTap: widget.onServiceTap == null ? null : () => widget.onServiceTap!(s),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 10, vertical: widget.compact ? 5 : 8),
        margin: EdgeInsets.symmetric(vertical: widget.compact ? 1.0 : 1.5),
        decoration: BoxDecoration(
          color: isSelected ? accent.withAlpha(22) : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: isSelected ? Border.all(color: accent.withAlpha(110)) : null,
        ),
        child: Row(
          children: [
            Expanded(
              flex: 32,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          s.label,
                          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (s.isExtra) ...[
                        const SizedBox(width: 5),
                        _extraChip(),
                      ],
                    ],
                  ),
                  if (s.gisStatus != null && s.gisStatus!.isNotEmpty)
                    Text(
                      'ГИС: ${s.gisStatus}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 10, color: orange),
                    ),
                ],
              ),
            ),
            Expanded(
              flex: 13,
              child: Text(
                formatMoneyNumberForUi(s.debtStart),
                textAlign: TextAlign.right,
                style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(190)),
              ),
            ),
            Expanded(
              flex: 13,
              child: _charge(s, Text(
                formatMoneyNumberForUi(s.charged),
                textAlign: TextAlign.right,
                style: const TextStyle(fontSize: 12),
              )),
            ),
            Expanded(
              flex: 13,
              child: Text(
                s.recalc.abs() < 0.005 ? '—' : formatMoneyNumberForUi(s.recalc, showSign: true),
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontSize: 12,
                  color: s.recalc < -0.005
                      ? green
                      : (s.recalc > 0.005 ? orange : cs.onSurface.withAlpha(120)),
                ),
              ),
            ),
            Expanded(
              flex: 13,
              child: Text(
                s.paid < 0.005 ? '—' : formatMoneyNumberForUi(s.paid),
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: s.paid >= 0.005 ? FontWeight.w600 : FontWeight.normal,
                  color: s.paid >= 0.005 ? green : cs.onSurface.withAlpha(120),
                ),
              ),
            ),
            Expanded(
              flex: 16,
              child: Text(
                s.isOverpaid ? 'Аванс ${formatRubForUi(s.debtEnd.abs())}' : formatRubForUi(s.debtEnd),
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: endColor,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMobileCards(
    BuildContext context,
    List<CashierServiceRow> rows,
    ColorScheme cs,
    Color accent,
    Color green,
    Color orange,
    Color red,
  ) {
    if (widget.isolateScroll && widget.maxRowsHeight != null) {
      return ConstrainedBox(
        constraints: BoxConstraints(maxHeight: widget.maxRowsHeight!),
        child: IsolatedScrollArea(
          key: const Key('cashier_services_scroll_area'),
          controller: _rowsScrollCtrl,
          isolate: true,
          showScrollbar: true,
          showFocusOutline: true,
          borderRadius: BorderRadius.circular(12),
          builder: (ctx, ctrl, physics) => ListView.builder(
            key: const Key('cashier_services_list_view'),
            controller: ctrl,
            primary: false,
            shrinkWrap: true,
            physics: physics,
            padding: const EdgeInsets.only(right: 8),
            itemCount: rows.length,
            itemBuilder: (c, i) => _mobileCard(
              c,
              rows[i],
              cs,
              accent,
              green,
              orange,
              red,
              isLast: i == rows.length - 1,
            ),
          ),
        ),
      );
    }

    return Column(
      children: [
        for (int i = 0; i < rows.length; i++)
          _mobileCard(
            context,
            rows[i],
            cs,
            accent,
            green,
            orange,
            red,
            isLast: i == rows.length - 1,
          ),
      ],
    );
  }

  Widget _charge(CashierServiceRow service, Widget child) {
    final mode = widget.chargeModes[service.key];
    if (mode == null || widget.onChargeTap == null) return child;
    return InkWell(
      onTap: () => widget.onChargeTap!(service.key),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          child,
          Text(mode, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10, color: AppTheme.accent(context))),
        ],
      ),
    );
  }

  Widget _mobileCard(
    BuildContext context,
    CashierServiceRow s,
    ColorScheme cs,
    Color accent,
    Color green,
    Color orange,
    Color red, {
    required bool isLast,
  }) {
    final compact = widget.compact;
    final onTap = widget.onServiceTap;
    final incomingAdvance = s.debtStart <= -0.005;
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 3,
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 2,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  s.label,
                  style: TextStyle(
                    fontSize: compact ? 13 : 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (s.isExtra) _extraChip(),
              ],
            ),
            MoneyLabel(
              formatRubForUi(s.debtEnd.abs()),
              label: s.isOverpaid ? 'Переплата' : null,
              style: TextStyle(
                fontSize: compact ? 13 : 13.5,
                fontWeight: FontWeight.w800,
                color: s.hasDebt
                    ? red
                    : (s.isOverpaid ? AppTheme.systemMint : green),
              ),
            ),
          ],
        ),
        SizedBox(height: compact ? 3 : 6),
        Wrap(
          spacing: 12,
          runSpacing: compact ? 2 : 4,
          children: [
            _mobileMetric(
              cs,
              incomingAdvance ? 'Вх. аванс' : 'Вх. долг',
              formatRubForUi(s.debtStart.abs()),
            ),
            _charge(
              s,
              _mobileMetric(
                cs,
                'Начислено',
                formatRubForUi(s.charged.abs() < 0.005 ? 0 : s.charged),
              ),
            ),
            if (s.recalc.abs() >= 0.005)
              _mobileMetric(
                cs,
                'Перерасчёт',
                formatRubForUi(s.recalc, showSign: true),
              ),
            if (s.paid >= 0.005)
              _mobileMetric(cs, 'Оплачено', formatRubForUi(s.paid), color: green),
          ],
        ),
        if (s.gisStatus != null && s.gisStatus!.isNotEmpty) ...[
          SizedBox(height: compact ? 2 : 4),
          Text(
            'ГИС: ${s.gisStatus}',
            style: TextStyle(fontSize: 11, color: orange),
          ),
        ],
      ],
    );
    return Padding(
      padding: EdgeInsets.only(bottom: isLast ? 0 : (compact ? 6 : 8)),
      child: InkWell(
        key: Key('cashier_service_row_${s.key}'),
        onTap: onTap == null ? null : () => onTap(s),
        borderRadius: BorderRadius.circular(compact ? 12 : 14),
        child: Container(
          padding: compact
              ? const EdgeInsets.symmetric(horizontal: 10, vertical: 7)
              : const EdgeInsets.all(11),
          decoration: BoxDecoration(
            color: widget.selectedServiceKey == s.key
                ? accent.withAlpha(22)
                : AppTheme.subtleFill(context),
            borderRadius: BorderRadius.circular(compact ? 12 : 14),
            border: Border.all(
              color: widget.selectedServiceKey == s.key
                  ? accent.withAlpha(120)
                  : AppTheme.glassBorder(context),
            ),
          ),
          child: Row(
            children: [
              Expanded(child: body),
              if (onTap != null) ...[
                const SizedBox(width: 5),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: cs.onSurfaceVariant,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _mobileMetric(ColorScheme cs, String label, String val, {Color? color}) {
    return MoneyLabel(
      val,
      label: '$label:',
      labelStyle: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
      style: TextStyle(
        fontSize: 11.5,
        fontWeight: FontWeight.w600,
        color: color ?? cs.onSurface.withAlpha(220),
      ),
    );
  }

  Widget _extraChip() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
      decoration: BoxDecoration(
        color: AppTheme.systemPurple.withAlpha(28),
        borderRadius: BorderRadius.circular(6),
      ),
      child: const Text(
        'Доп.',
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: AppTheme.systemPurple,
        ),
      ),
    );
  }
}
