import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../../models/cashier_detail_models.dart';
import '../../models/legal_case_models.dart';
import '../../models/meter_models.dart';
import '../../utils/app_theme.dart';
import '../../utils/money_format.dart';
import '../../widgets/account_phone_dialog.dart';
import '../../widgets/ios_ui.dart';
import '../../widgets/legal_case_badge.dart';
import '../../widgets/review_common_widgets.dart';

/// Шапка карточки документа: статус (`ReviewStatusBadge`), баннер архивного
/// периода, реквизиты ЛС/жильца, 4 KPI-плитки, чип пеней и аванса.
class CashierHeaderKpi extends StatelessWidget {
  final CashierDocumentDetails details;
  final bool isWide;
  final bool compact;
  final double pendingPaidSum;
  final VoidCallback? onOpenLatestPeriod;
  final VoidCallback? onOpenPenalties;
  final VoidCallback? onChargeTap;
  final VoidCallback? onOpenLegalCase;
  final VoidCallback? onPreviewDecisionFile;
  final ValueListenable<AccountMetersChipSummary?>? metersSummaryListenable;
  final VoidCallback? onOpenMeters;
  final VoidCallback? onEditPhone;

  const CashierHeaderKpi({
    super.key,
    required this.details,
    required this.isWide,
    this.compact = false,
    this.pendingPaidSum = 0.0,
    this.onOpenLatestPeriod,
    this.onOpenPenalties,
    this.onChargeTap,
    this.onOpenLegalCase,
    this.onPreviewDecisionFile,
    this.metersSummaryListenable,
    this.onOpenMeters,
    this.onEditPhone,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);

    final totals = details.totals;
    final isOverpaid = totals.debtEnd <= -0.005;
    final hasDebt = totals.debtEnd >= 0.005;
    final balanceColor = hasDebt ? red : green;

    final statusBadge = switch (details.documentStatus) {
      'overpaid' => ReviewStatusBadge(
          label: 'Переплата',
          icon: Icons.savings_rounded,
          color: AppTheme.systemMint,
        ),
      'paid' => ReviewStatusBadge(
          label: 'Оплачен',
          icon: Icons.check_circle_rounded,
          color: green,
        ),
      'partial' => ReviewStatusBadge(
          label: 'Оплачен частично',
          icon: Icons.timelapse_rounded,
          color: orange,
        ),
      _ => ReviewStatusBadge(
          label: 'Задолженность',
          icon: Icons.warning_amber_rounded,
          color: red,
        ),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // ── Баннер дома, снятого с баланса ──
        if (details.isOffBalance) ...[
          Container(
            key: const Key('cashier_off_balance_banner'),
            margin: EdgeInsets.only(bottom: compact ? 6 : 10),
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 12 : 14,
              vertical: compact ? 7 : 10,
            ),
            decoration: BoxDecoration(
              color: Colors.blueGrey.withAlpha(28),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.blueGrey.withAlpha(120)),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.domain_disabled_rounded,
                  color: Colors.blueGrey.shade300,
                  size: compact ? 18 : 20,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Дом снят с баланса',
                        style: TextStyle(
                          fontSize: compact ? 12.5 : 13,
                          fontWeight: FontWeight.w700,
                          color: cs.onSurface,
                        ),
                      ),
                      Text(
                        'Начисления остановлены. Доступны просмотр истории и приём оплаты старого долга.',
                        maxLines: compact ? 1 : 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: cs.onSurface.withAlpha(200)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
        // ── Баннер архивного периода (P0-5) ──
        if (!details.isLatestPeriod) ...[
          Container(
            key: const Key('cashier_archived_period_banner'),
            margin: EdgeInsets.only(bottom: compact ? 6 : 10),
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 12 : 14,
              vertical: compact ? 7 : 10,
            ),
            decoration: BoxDecoration(
              color: orange.withAlpha(26),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: orange.withAlpha(120)),
            ),
            child: Row(
              children: [
                Icon(Icons.history_toggle_off_rounded, color: orange, size: compact ? 18 : 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Архивный период (${formatPeriodRu(details.periodDate)})',
                        style: TextStyle(
                          fontSize: compact ? 12.5 : 13,
                          fontWeight: FontWeight.w700,
                          color: orange,
                        ),
                      ),
                      Text(
                        'Актуальный документ: ${formatPeriodRu(details.latestPeriodDate)}. '
                        'Изменения каскадом обновят будущие месяцы.',
                        maxLines: compact ? 1 : 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: cs.onSurface.withAlpha(200)),
                      ),
                    ],
                  ),
                ),
                if (onOpenLatestPeriod != null) ...[
                  const SizedBox(width: 8),
                  FilledButton.tonal(
                    key: const Key('cashier_open_latest_period_btn'),
                    onPressed: onOpenLatestPeriod,
                    style: FilledButton.styleFrom(
                      backgroundColor: orange.withAlpha(38),
                      foregroundColor: orange,
                      visualDensity: VisualDensity.compact,
                    ),
                    child: const Text('Открыть актуальный'),
                  ),
                ],
              ],
            ),
          ),
        ],

        // ── Основная карточка ЛС + Главный бейдж сальдо ──
        IosGlassCard(
          tintColor: accent,
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 14 : (isWide ? 18 : 14),
            vertical: compact ? 10 : (isWide ? 18 : 14),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (isWide)
                LayoutBuilder(
                  builder: (context, box) => Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: _accountMeta(context, theme, statusBadge)),
                      SizedBox(width: compact ? 14 : 20),
                      ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: box.maxWidth / 2),
                        child: _mainBalanceCard(context, totals.debtEnd, balanceColor, isOverpaid),
                      ),
                    ],
                  ),
                )
              else ...[
                _accountMeta(context, theme, statusBadge),
                const SizedBox(height: 12),
                _mainBalanceCard(context, totals.debtEnd, balanceColor, isOverpaid),
              ],
              SizedBox(height: compact ? 8 : 14),

              // ── 4 KPI-плитки ──
              LayoutBuilder(builder: (ctx, box) {
                final amounts = [
                  formatRubForUi(totals.debtStart.abs()),
                  formatRubForUi(totals.charged),
                  formatRubForUi(totals.paid),
                  formatRubForUi(totals.recalc, showSign: true),
                ];
                // На широком шрифте или при увеличении текста лучше перенести
                // показатели в отдельные строки, чем уменьшать цифры до нечитаемых.
                final minAmountWidth = TextPainter.computeWidth(
                  text: TextSpan(
                    text: amounts.join('\n'),
                    style: DefaultTextStyle.of(ctx).style.copyWith(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  textScaler: MediaQuery.textScalerOf(ctx),
                  textDirection: Directionality.of(ctx),
                );
                final minTileWidth = minAmountWidth + (compact ? 18 : 22);
                final four = box.maxWidth >= (compact ? 560 : 620) &&
                    box.maxWidth >= 4 * minTileWidth + 24;
                final cols = four ? 4 : (box.maxWidth >= 2 * minTileWidth + 8 ? 2 : 1);
                final tileWidth = (box.maxWidth - (cols - 1) * 8) / cols;
                Widget tile(int index, String label, Color color) => _kpiTile(
                  ctx,
                  width: tileWidth,
                  label: label,
                  value: amounts[index],
                  color: color,
                  rowAmountWidth: cols == 1
                      ? minAmountWidth.clamp(0.0, tileWidth * .70)
                      : null,
                );
                return Wrap(
                  spacing: 8,
                  runSpacing: cols == 1 ? 4 : 8,
                  children: [
                    tile(0, totals.debtStart <= -0.005 ? 'Аванс на начало' : 'На начало',
                        cs.onSurface.withAlpha(190)),
                    InkWell(
                      onTap: onChargeTap,
                      child: tile(1, 'Начислено', accent),
                    ),
                    tile(2, 'Оплачено', green),
                    tile(3, 'Перерасчёт', totals.recalc < -0.005
                        ? green
                        : (totals.recalc > 0.005 ? orange : cs.onSurface.withAlpha(160))),
                  ],
                );
              }),

              // ── Чипы: Пени (PdPenalty), Аванс, Судебное решение / скан ──
              if (details.penaltiesSummary.count > 0 ||
                  details.advance.available > 0.005 ||
                  details.advance.appliedNow > 0.005 ||
                  details.legalCase?.hasDecisionFile == true ||
                  details.legalCase?.recoveryStatus ==
                      LegalRecoveryStatus.recoveredAuto) ...[
                SizedBox(height: compact ? 6 : 10),
                Wrap(
                  spacing: 8,
                  runSpacing: compact ? 4 : 6,
                  children: [
                    if (details.legalCase?.recoveryStatus ==
                        LegalRecoveryStatus.recoveredAuto)
                      InkWell(
                        key: const Key('cashier_legal_recovered_auto_chip'),
                        onTap: onOpenLegalCase,
                        borderRadius: BorderRadius.circular(12),
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: compact ? 4 : 6,
                          ),
                          decoration: BoxDecoration(
                            color: green.withAlpha(24),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: green.withAlpha(110)),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.verified_rounded, size: 15, color: green),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  LegalRecoveryStatus.recoveredAuto.label,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: green,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (details.legalCase?.hasDecisionFile == true &&
                        onPreviewDecisionFile != null)
                      InkWell(
                        key: const Key('cashier_legal_decision_file_chip'),
                        onTap: onPreviewDecisionFile,
                        borderRadius: BorderRadius.circular(12),
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: compact ? 4 : 6,
                          ),
                          decoration: BoxDecoration(
                            color: (details.isActiveCourtDecision ? red : accent)
                                .withAlpha(24),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color:
                                  (details.isActiveCourtDecision ? red : accent)
                                      .withAlpha(110),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.description_rounded,
                                size: 15,
                                color: details.isActiveCourtDecision ? red : accent,
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  'Скан решения суда',
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: details.isActiveCourtDecision
                                        ? red
                                        : accent,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              Icon(
                                Icons.open_in_new_rounded,
                                size: 14,
                                color: details.isActiveCourtDecision ? red : accent,
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (details.penaltiesSummary.count > 0)
                      InkWell(
                        key: const Key('cashier_penalties_chip'),
                        onTap: onOpenPenalties,
                        borderRadius: BorderRadius.circular(12),
                        child: _moneyChip(
                          context,
                          icon: Icons.gavel_rounded,
                          color: orange,
                          label: 'Неустойки / пени (${details.penaltiesSummary.count})',
                          value: details.penaltiesSummary.total,
                          showArrow: true,
                        ),
                      ),
                    if (details.advance.available > 0.005)
                      _moneyChip(
                        context,
                        icon: Icons.savings_rounded,
                        color: AppTheme.systemMint,
                        label: 'Аванс на счёте',
                        value: details.advance.available,
                      ),
                    if (details.advance.appliedNow > 0.005)
                      _moneyChip(
                        context,
                        icon: Icons.check_circle_outline_rounded,
                        color: green,
                        label: 'Зачтён аванс',
                        value: details.advance.appliedNow,
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),

        // ── Карточка привязанного жильца (если есть) ──
        if (details.resident != null) ...[
          const SizedBox(height: 10),
          _residentCard(context, details.resident!),
        ],
      ],
    );
  }

  // Системные цвета рассчитаны на заливку, для текста усиливаем контраст.
  Color _onTint(BuildContext context, Color color) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Color.alphaBlend(
      dark ? Colors.white.withAlpha(64) : Colors.black.withAlpha(112),
      color.withAlpha(255),
    );
  }

  Widget _moneyChip(
    BuildContext context, {
    required IconData icon,
    required Color color,
    required String label,
    required double value,
    bool showArrow = false,
  }) {
    final ink = _onTint(context, color);
    final style = TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: ink);
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 10, vertical: compact ? 4 : 6),
      decoration: BoxDecoration(
        color: color.withAlpha(24),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withAlpha(100)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: ink),
          const SizedBox(width: 6),
          Flexible(
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 4,
              runSpacing: 2,
              children: [
                Text(label, style: style),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(formatRubForUi(value), maxLines: 1, style: style),
                ),
              ],
            ),
          ),
          if (showArrow) ...[
            const SizedBox(width: 4),
            Icon(Icons.chevron_right_rounded, size: 15, color: ink),
          ],
        ],
      ),
    );
  }

  Widget _accountMeta(BuildContext context, ThemeData theme, Widget statusBadge) {
    final cs = theme.colorScheme;
    final area = details.area
        ?.toString()
        .replaceFirst(RegExp(r'\.0$'), '')
        .replaceFirst('.', ',');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            statusBadge,
            if (details.isActiveCourtDecision ||
                (details.legalCase != null &&
                    (details.legalCase!.isInWork ||
                        details.legalCase!.isRecovered)))
              LegalCaseStatusBadge(
                legalCase: details.legalCase,
                hasCourtDecisionFallback: details.hasCourtDecision,
                compact: true,
                showRecovered: true,
                onTap: onOpenLegalCase,
              ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: AppTheme.subtleFill(context),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                formatPeriodRu(details.periodDate),
                style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
              ),
            ),
            if (details.gisPdType != null && details.gisPdType!.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppTheme.systemIndigo.withAlpha(24),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  'ГИС: ${details.gisPdType}',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.systemIndigo,
                  ),
                ),
              ),
            if (metersSummaryListenable != null)
              ValueListenableBuilder<AccountMetersChipSummary?>(
                valueListenable: metersSummaryListenable!,
                builder: (ctx, summary, _) {
                  if (summary == null || summary.total <= 0) {
                    return const SizedBox.shrink();
                  }
                  final hasAlert = summary.alertCount > 0;
                  final chipColor = summary.expiredCount > 0
                      ? AppTheme.red(ctx)
                      : (hasAlert ? AppTheme.orange(ctx) : AppTheme.accent(ctx));
                  final label = hasAlert
                      ? 'ИПУ: ${summary.total} · ⚠ поверка'
                      : 'ИПУ: ${summary.total}';
                  return InkWell(
                    key: const Key('cashier_header_meters_chip'),
                    onTap: onOpenMeters,
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: chipColor.withAlpha(24),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: chipColor.withAlpha(90),
                          width: 0.75,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.speed_rounded, size: 12, color: chipColor),
                          const SizedBox(width: 4),
                          Text(
                            label,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: chipColor,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
          ],
        ),
        SizedBox(height: compact ? 4 : 8),
        Text(
          details.fio?.isNotEmpty == true ? details.fio! : 'Абонент не указан',
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w700,
            fontSize: compact ? 16.5 : 19,
            letterSpacing: -0.3,
          ),
          maxLines: compact ? 1 : 2,
          overflow: TextOverflow.ellipsis,
        ),
        SizedBox(height: compact ? 3 : 6),
        Wrap(
          spacing: 12,
          runSpacing: 3,
          children: [
            _metaItem(cs, Icons.credit_card_rounded, 'Л/С ${details.accountNumber ?? '—'}'),
            if (area != null)
              _metaItem(cs, Icons.square_foot_rounded, '$area м²'),
            if (details.roomsCount != null)
              _metaItem(cs, Icons.meeting_room_rounded, 'Комнат: ${details.roomsCount}'),
            if (compact)
              _metaItem(
                cs,
                Icons.location_on_rounded,
                details.address ?? details.locationName ?? '—',
              ),
          ],
        ),
        if (!compact) ...[
          const SizedBox(height: 4),
          _metaItem(
            cs,
            Icons.location_on_rounded,
            details.address ?? details.locationName ?? '—',
          ),
        ],
        if (details.cadastralNumber != null && details.cadastralNumber!.isNotEmpty) ...[
          const SizedBox(height: 3),
          _metaItem(cs, Icons.pin_rounded, 'Кадастр: ${details.cadastralNumber}'),
        ],
        if (onEditPhone != null ||
            (details.phone != null && details.phone!.trim().isNotEmpty)) ...[
          const SizedBox(height: 6),
          _phoneChip(context),
        ],
      ],
    );
  }

  Widget _phoneChip(BuildContext context) {
    final hasPhone = details.phone != null && details.phone!.trim().isNotEmpty;
    const waGreen = Color(0xFF25D366);
    final accent = AppTheme.accent(context);
    final color = hasPhone ? waGreen : accent;
    final ink = _onTint(context, color);
    final display = hasPhone
        ? formatRuPhoneDisplay(details.phone)
        : 'Добавить телефон (WhatsApp)';

    final chip = Container(
      key: const Key('cashier_header_phone_chip'),
      padding: EdgeInsets.symmetric(
        horizontal: 10,
        vertical: compact ? 4 : 5,
      ),
      decoration: BoxDecoration(
        color: color.withAlpha(24),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withAlpha(95), width: 0.75),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            hasPhone ? Icons.phone_rounded : Icons.add_call,
            size: 13.5,
            color: ink,
          ),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              display,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: ink,
              ),
            ),
          ),
          if (onEditPhone != null && hasPhone) ...[
            const SizedBox(width: 5),
            Icon(Icons.edit_rounded, size: 12.5, color: ink),
          ],
        ],
      ),
    );

    if (onEditPhone == null) return chip;
    return InkWell(
      onTap: onEditPhone,
      borderRadius: BorderRadius.circular(10),
      child: chip,
    );
  }

  Widget _metaItem(ColorScheme cs, IconData icon, String text) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: compact ? 13 : 14, color: cs.onSurface.withAlpha(140)),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            text,
            maxLines: compact ? 1 : 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: compact ? 12 : 13, color: cs.onSurface.withAlpha(215)),
          ),
        ),
      ],
    );
  }

  Widget _mainBalanceCard(
    BuildContext context,
    double debtEnd,
    Color color,
    bool isOverpaid,
  ) {
    final ink = _onTint(context, color);
    final displayText = formatRubForUi(debtEnd.abs(), trimZeroCents: !isOverpaid);
    final label = isOverpaid ? 'Переплата (аванс)' : 'Итого к оплате';
    final labelStyle = TextStyle(
      fontSize: compact ? 11 : 12,
      fontWeight: FontWeight.w600,
      color: ink,
    );
    final amountStyle = TextStyle(
      fontSize: compact ? 20 : (isWide ? 25 : 22),
      fontWeight: FontWeight.w800,
      color: ink,
      letterSpacing: -0.4,
    );
    final caption = Text(label, style: labelStyle);
    final amount = FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerRight,
      child: Text(
        displayText,
        key: const Key('cashier_debt_badge_amount'),
        maxLines: 1,
        style: amountStyle,
      ),
    );

    return IosGlassCard(
      key: const Key('cashier_debt_badge'),
      tintColor: color,
      padding: EdgeInsets.symmetric(
        horizontal: compact || !isWide ? 12 : 16,
        vertical: compact ? 7 : 12,
      ),
      borderRadius: 14,
      child: Column(
        crossAxisAlignment: isWide ? CrossAxisAlignment.end : CrossAxisAlignment.stretch,
        children: [
          if (isWide) ...[
            caption,
            SizedBox(height: compact ? 1 : 3),
            amount,
          ] else
            LayoutBuilder(builder: (ctx, box) {
              // Для длинных сумм и крупного текста отдаём числу отдельную
              // строку, прежде чем оно станет мельче 14 с учётом масштаба.
              const gap = 8.0;
              final minWidth = TextPainter.computeWidth(
                text: TextSpan(
                  style: DefaultTextStyle.of(ctx).style,
                  children: [
                    TextSpan(text: label, style: labelStyle),
                    TextSpan(text: displayText, style: amountStyle.copyWith(fontSize: 14)),
                  ],
                ),
                textScaler: MediaQuery.textScalerOf(ctx),
                textDirection: Directionality.of(ctx),
              );
              if (minWidth + gap > box.maxWidth) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [caption, const SizedBox(height: 3), amount],
                );
              }
              return Row(
                children: [
                  caption,
                  const SizedBox(width: gap),
                  Expanded(child: amount),
                ],
              );
            }),
          if (pendingPaidSum > 0.001) ...[
            const SizedBox(height: 3),
            Text(
              '(с учётом ${formatRubForUi(pendingPaidSum, trimZeroCents: true)} в очереди отправки)',
              key: const Key('cashier_debt_pending_note'),
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: _onTint(context, AppTheme.orange(context)),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _kpiTile(
    BuildContext context, {
    required double width,
    required String label,
    required String value,
    required Color color,
    required double? rowAmountWidth,
  }) {
    final cs = Theme.of(context).colorScheme;
    final singleColumn = rowAmountWidth != null;
    final caption = Text(
      label,
      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
    );
    final amount = FittedBox(
      fit: BoxFit.scaleDown,
      alignment: singleColumn ? Alignment.centerRight : Alignment.centerLeft,
      child: Text(
        value,
        style: TextStyle(
          fontSize: compact ? 12.5 : 13.5,
          fontWeight: FontWeight.w700,
          color: _onTint(context, color),
        ),
        maxLines: 1,
      ),
    );
    return Container(
      width: width,
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 10,
        vertical: singleColumn ? 4 : (compact ? 5 : 8),
      ),
      decoration: BoxDecoration(
        color: cs.surface.withAlpha(210),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppTheme.glassBorder(context)),
      ),
      child: singleColumn
          ? Row(
              children: [
                Expanded(child: caption),
                const SizedBox(width: 6),
                SizedBox(width: rowAmountWidth, child: amount),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                caption,
                const SizedBox(height: 1),
                SizedBox(width: double.infinity, child: amount),
              ],
            ),
    );
  }

  Widget _residentCard(BuildContext context, Map<String, dynamic> r) {
    final cs = Theme.of(context).colorScheme;
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final hasPromise = r['promise_to_pay'] == true;
    return IosGlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          IosSquircleIcon(
            icon: Icons.person_rounded,
            color: AppTheme.systemIndigo,
            size: 32,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Личный кабинет жильца: ${r['full_name'] ?? r['username'] ?? '—'}',
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
                if (r['phone_number'] != null && r['phone_number'].toString().isNotEmpty)
                  Text(
                    r['phone_number'].toString(),
                    style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(165)),
                  ),
              ],
            ),
          ),
          if (hasPromise)
            ReviewStatusBadge(
              label: 'Обещание до ${formatDateRu(r['promise_date']?.toString())}',
              icon: Icons.handshake_rounded,
              color: orange,
              compact: true,
            )
          else if (r['is_active'] == true)
            ReviewStatusBadge(
              label: 'Активен',
              icon: Icons.verified_user_rounded,
              color: green,
              compact: true,
            ),
        ],
      ),
    );
  }
}
