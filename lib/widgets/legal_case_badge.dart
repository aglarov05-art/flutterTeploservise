import 'package:flutter/material.dart';
import '../models/legal_case_models.dart';
import '../utils/app_theme.dart';

/// Единый переиспользуемый бейдж судебно-претензионного статуса должника.
///
/// Правила отображения (утверждённый контракт):
/// - `isActiveCourtDecision == true` → яркий бейдж **«Есть судебное решение»**.
/// - Этапы 1–3 (`pretrialSent`, `pretrialDelivered`, `courtFiled`) → компактный чип этапа.
/// - `recoveredManual` / `recoveredAuto` → бейдж «Есть судебное решение» **строго скрыт**;
///   при `showRecovered == true` выводится зелёный бейдж «Взыскано» / «Взыскано (авто)».
class LegalCaseStatusBadge extends StatelessWidget {
  final LegalCaseSummary? legalCase;
  final bool hasCourtDecisionFallback;
  final bool compact;
  final bool showRecovered;
  final bool showIntermediateStages;
  final VoidCallback? onTap;

  const LegalCaseStatusBadge({
    super.key,
    required this.legalCase,
    this.hasCourtDecisionFallback = false,
    this.compact = false,
    this.showRecovered = false,
    this.showIntermediateStages = true,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final lc = legalCase;

    // Закрытые/взысканные дела: активный бейдж «Есть судебное решение» СТРОГО скрыт!
    if (lc != null && lc.isRecovered) {
      if (!showRecovered) return const SizedBox.shrink();
      final green = AppTheme.green(context);
      final text = lc.recoveryStatus == LegalRecoveryStatus.recoveredAuto
          ? 'Взыскано (авто)'
          : 'Взыскано';
      return _buildPill(
        context,
        label: text,
        icon: Icons.verified_rounded,
        color: green,
        prominent: false,
      );
    }

    // Активное невзысканное судебное решение
    final isActiveDecision =
        (lc?.isActiveCourtDecision ?? false) ||
        (lc == null && hasCourtDecisionFallback);
    if (isActiveDecision) {
      return _buildPill(
        context,
        label: 'Есть судебное решение',
        icon: Icons.gavel_rounded,
        color: AppTheme.red(context),
        prominent: true,
      );
    }

    // Промежуточные этапы 1–3 (Досудебное отправлено / получено / В суде)
    if (lc != null &&
        showIntermediateStages &&
        lc.stage != LegalCaseStage.none) {
      return _buildPill(
        context,
        label: lc.stage.shortLabel,
        icon: lc.stage.icon,
        color: lc.stage.color(context),
        prominent: false,
      );
    }

    return const SizedBox.shrink();
  }

  Widget _buildPill(
    BuildContext context, {
    required String label,
    required IconData icon,
    required Color color,
    required bool prominent,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgAlpha = prominent ? (isDark ? 48 : 34) : (isDark ? 34 : 22);
    final borderAlpha = prominent ? 160 : 95;
    final hPad = compact ? 7.0 : 9.0;
    final vPad = compact ? 3.0 : 4.5;
    final fontSize = compact ? 10.5 : 11.5;
    final iconSize = compact ? 12.5 : 14.0;

    final pill = Container(
      padding: EdgeInsets.symmetric(horizontal: hPad, vertical: vPad),
      decoration: BoxDecoration(
        color: color.withAlpha(bgAlpha),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: color.withAlpha(borderAlpha),
          width: prominent ? 1.1 : 0.85,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: iconSize, color: color),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: fontSize,
                fontWeight: prominent ? FontWeight.w700 : FontWeight.w600,
                color: color,
                height: 1.1,
              ),
            ),
          ),
        ],
      ),
    );

    if (onTap == null) return pill;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: pill,
      ),
    );
  }
}
