import 'package:flutter/material.dart';

import '../../models/cashier_detail_models.dart';
import '../../utils/app_theme.dart';
import '../../utils/money_format.dart';
import '../../widgets/ios_ui.dart';

/// Универсальный блок живого предпросмотра «Было → Стало» от
/// `POST /payment-documents/{id}/preview-operation`.
///
/// Единый визуальный язык с `AddressCompareScreen` и `ImportCenterScreen`.
class CashierPreviewDiffBox extends StatelessWidget {
  final OperationPreviewResult? preview;
  final bool loading;
  final String? error;

  const CashierPreviewDiffBox({
    super.key,
    required this.preview,
    this.loading = false,
    this.error,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);

    if (loading && preview == null) {
      return Container(
        key: const Key('cashier_preview_loading'),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppTheme.subtleFill(context),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppTheme.glassBorder(context)),
        ),
        child: Row(
          children: [
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Рассчитываем «Было → Стало»…',
                style: TextStyle(fontSize: 12.5, color: cs.onSurface.withAlpha(180)),
              ),
            ),
          ],
        ),
      );
    }

    if (error != null) {
      return Container(
        key: const Key('cashier_preview_error'),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: orange.withAlpha(20),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: orange.withAlpha(90)),
        ),
        child: Row(
          children: [
            Icon(Icons.info_outline_rounded, size: 16, color: orange),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                error!,
                style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(210)),
              ),
            ),
          ],
        ),
      );
    }

    final p = preview;
    if (p == null) return const SizedBox.shrink();

    if (!p.canApply) {
      return Container(
        key: const Key('cashier_preview_blocked'),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: red.withAlpha(22),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: red.withAlpha(110)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.block_rounded, size: 18, color: red),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                p.blockReason ?? 'Операция недоступна',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: red,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final newDebtColor = p.newDebtEnd <= -0.005
        ? green
        : (p.newDebtEnd >= 0.005 ? red : green);

    return IosGlassCard(
      key: const Key('cashier_preview_diff_box'),
      tintColor: accent,
      padding: const EdgeInsets.all(12),
      borderRadius: 16,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.compare_arrows_rounded, size: 16, color: accent),
              const SizedBox(width: 6),
              const Expanded(
                child: Text(
                  'Предпросмотр: Было → Стало',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                ),
              ),
              if (loading)
                const SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(strokeWidth: 1.8),
                ),
            ],
          ),
          const SizedBox(height: 8),

          if (p.periodDisplayHeader?.trim().isNotEmpty == true) ...[
            Text(
              p.periodDisplayHeader!,
              key: const Key('cashier_period_display_header'),
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: accent,
              ),
            ),
            const SizedBox(height: 8),
          ],

          // Целевая операция (для Undo / Redo)
          if (p.targetOperation != null) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              margin: const EdgeInsets.only(bottom: 8),
              decoration: BoxDecoration(
                color: cs.surface.withAlpha(180),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppTheme.glassBorder(context)),
              ),
              child: Row(
                children: [
                  Icon(Icons.history_rounded, size: 15, color: accent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '${p.targetOperation!.typeLabel} · '
                      '${formatRubForUi(p.targetOperation!.totalAmount)}'
                      '${p.targetOperation!.servicesCount > 1 ? ' (${pluralRu(p.targetOperation!.servicesCount, 'услуга', 'услуги', 'услуг')})' : ''}',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
          ],

          // Итог по документу: Было → Стало
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: cs.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.glassBorder(context)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Итог документа (было)',
                        style: TextStyle(fontSize: 10.5, color: cs.onSurface.withAlpha(140)),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _signedBalanceText(p.oldDebtEnd),
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Icon(Icons.arrow_forward_rounded, size: 16, color: accent),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        p.newDebtEnd <= -0.005 ? 'Переплата (стало)' : 'Долг (стало)',
                        style: TextStyle(fontSize: 10.5, color: cs.onSurface.withAlpha(140)),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _signedBalanceText(p.newDebtEnd),
                        key: const Key('preview_new_debt_text'),
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                          color: newDebtColor,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // Распределение по услугам
          if (p.servicesDiff.isNotEmpty) ...[
            const SizedBox(height: 8),
            for (final s in p.servicesDiff)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    Expanded(
                      flex: 5,
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              s.field == 'recalc' && p.operation.startsWith('pay')
                                  ? 'Округление · ${s.label}'
                                  : s.label,
                              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (s.isExtra) ...[
                            const SizedBox(width: 4),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                              decoration: BoxDecoration(
                                color: AppTheme.systemPurple.withAlpha(30),
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: const Text(
                                'Доп.',
                                style: TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w700,
                                  color: AppTheme.systemPurple,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    Expanded(
                      flex: 6,
                      child: Text(
                        '${formatRubForUi(s.oldDebtEnd)} → ${formatRubForUi(s.newDebtEnd)}',
                        textAlign: TextAlign.right,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: s.delta < -0.005
                              ? green
                              : (s.delta > 0.005 ? orange : cs.onSurface),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],

          // Закрытые периоды (если оплата)
          if (p.coveredPeriods.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final c in p.coveredPeriods.where((x) =>
                    x['rounding_only'] != true &&
                    ((x['covered'] as num?)?.toDouble() ?? 0) >= 0.005))
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                    decoration: BoxDecoration(
                      color: (c['status'] == 'full' ? green : orange).withAlpha(24),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '${c['period_label'] ?? ''}: ${formatRubForUi((c['covered'] as num?)?.toDouble() ?? 0)}'
                      '${c['status'] == 'partial' ? ' (част.)' : ''}',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: c['status'] == 'full' ? green : orange,
                      ),
                    ),
                  ),
              ],
            ),
          ],

          // Переплата / аванс
          if (p.overpaymentAmount >= 0.005) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
              decoration: BoxDecoration(
                color: AppTheme.systemMint.withAlpha(26),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppTheme.systemMint.withAlpha(110)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.savings_rounded, size: 15, color: AppTheme.systemMint),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'В аванс (переплата): ${formatRubForUi(p.overpaymentAmount)}',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
          ],

          // Каскад на будущие периоды
          if (p.affectedFuturePeriods.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
              decoration: BoxDecoration(
                color: orange.withAlpha(22),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: orange.withAlpha(100)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.trending_flat_rounded, size: 15, color: orange),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          'Каскад на ${pluralRu(p.affectedFuturePeriods.length, 'будущий период', 'будущих периода', 'будущих периодов')}:',
                          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: orange),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  for (final fp in p.affectedFuturePeriods.take(4))
                    Text(
                      '• ${fp.periodLabel}: ${formatRubForUi(fp.oldDebtEnd)} → ${formatRubForUi(fp.newDebtEnd)}',
                      style: TextStyle(fontSize: 11, color: cs.onSurface.withAlpha(210)),
                    ),
                  if (p.affectedFuturePeriods.length > 4)
                    Text(
                      '…и ещё ${p.affectedFuturePeriods.length - 4}',
                      style: TextStyle(fontSize: 10.5, color: cs.onSurface.withAlpha(150)),
                    ),
                ],
              ),
            ),
          ],

          // Предупреждения от движка
          if (p.warnings.isNotEmpty) ...[
            const SizedBox(height: 6),
            for (final w in p.warnings)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.warning_amber_rounded, size: 14, color: orange),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        w,
                        style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(210)),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }

  String _signedBalanceText(double val) {
    if (val <= -0.005) return 'Переплата ${formatRubForUi(val.abs())}';
    return formatRubForUi(val);
  }
}
