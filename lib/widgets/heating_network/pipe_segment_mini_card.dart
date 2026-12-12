/// Компактная плавающая мини-карточка («квадратик») выделенного участка теплотрассы
/// поверх карты (Шаг 1 двухшагового UX: клик по участку → квадратик → клик по квадратику → полный паспорт).
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../models/heating_network_models.dart';
import '../../utils/app_theme.dart';
import '../../utils/heating_network_styles.dart';
import 'network_editor_overlay.dart';

/// Компактная плавающая карточка-превью участка теплотрассы прямо на карте.
/// Вся поверхность кликабельна и открывает полную карточку `PipeSegmentSheet` (Шаг 2).
class PipeSegmentMiniCard extends StatelessWidget {
  final PipeSegmentModel segment;
  final NetworkColorMode colorMode;
  final bool isEmergency;
  final String emergencySeverity;
  final int activeTemporaryRepairsCount;
  final VoidCallback onOpenFullCard;
  final VoidCallback onClose;
  final VoidCallback? onContinueFromEnd;

  const PipeSegmentMiniCard({
    super.key,
    required this.segment,
    this.colorMode = NetworkColorMode.material,
    this.isEmergency = false,
    this.emergencySeverity = 'full',
    this.activeTemporaryRepairsCount = 0,
    required this.onOpenFullCard,
    required this.onClose,
    this.onContinueFromEnd,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final cardWidth = math.min(screenWidth - 32.0, 276.0);

    final segmentColor = isEmergency
        ? (emergencySeverity == 'partial'
            ? HeatingNetworkPalette.emergencyPartial
            : HeatingNetworkPalette.emergencyFull)
        : resolveNormalPipeColor(segment, colorMode);

    final title = (segment.name != null && segment.name!.trim().isNotEmpty)
        ? segment.name!.trim()
        : (segment.backendId != null ? 'Участок #${segment.backendId}' : 'Участок теплотрассы');

    final dnText = segment.dnSupplyMm != null
        ? (segment.dnReturnMm != null && segment.dnReturnMm != segment.dnSupplyMm
            ? 'Ду ${segment.dnSupplyMm}/${segment.dnReturnMm}'
            : 'Ду ${segment.dnSupplyMm}')
        : 'Ду не указан';

    final matParts = <String>[
      if (segment.material != null) segment.material!.shortTitle,
      if (segment.insulationType != null) segment.insulationType!.shortTitle,
    ];
    final matText = matParts.isNotEmpty ? matParts.join(' • ') : 'Материал не задан';

    final lenText = PipeSegmentModel.formatLengthCompact(segment.effectiveLengthM);

    final ageParts = <String>[
      if (segment.installYear != null) '${segment.installYear} г.',
      if (segment.conditionStatus != null) segment.conditionStatus!.title,
      if (segment.wearPercent != null) 'износ ${segment.wearPercent}%',
    ];

    final accent = AppTheme.accent(context);

    return ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: math.min(240.0, cardWidth),
        maxWidth: cardWidth,
      ),
      child: Material(
        color: Colors.transparent,
        child: Container(
          decoration: BoxDecoration(
            color: cs.surface.withValues(alpha: isDark ? 0.96 : 0.98),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: isEmergency
                  ? segmentColor.withValues(alpha: 0.6)
                  : AppTheme.glassBorder(context),
              width: isEmergency ? 1.4 : 1.0,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.42 : 0.18),
                blurRadius: 20,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: InkWell(
              key: const ValueKey('pipe_segment_mini_card_surface'),
              onTap: onOpenFullCard,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Цветная полоска в цвет именно этого участка
                  Container(height: 5, color: segmentColor),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(13, 10, 11, 11),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Шапка: цветной маркер + роль + (+ Продолжить) + ×
                        Row(
                          children: [
                            PipeLineSampleSwatch(
                              color: segmentColor,
                              layingMethod: segment.layingMethod,
                              strokeWidth: strokeWidthForDn(segment.dnSupplyMm),
                              width: 22,
                              isDraft: segment.isDraft,
                            ),
                            const SizedBox(width: 7),
                            Expanded(
                              child: Text(
                                '${segment.networkRole.title} · ${segment.contour.shortTitle}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: segmentColor,
                                ),
                              ),
                            ),
                            if (onContinueFromEnd != null) ...[
                              Tooltip(
                                message: 'Продолжить трассу от конца этого участка',
                                child: InkWell(
                                  key: const ValueKey('pipe_mini_card_continue_btn'),
                                  borderRadius: BorderRadius.circular(14),
                                  onTap: onContinueFromEnd,
                                  child: Container(
                                    width: 28,
                                    height: 28,
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: HeatingNetworkPalette.steelPpuPe
                                          .withValues(alpha: 0.14),
                                    ),
                                    child: const Icon(
                                      Icons.add_road_rounded,
                                      size: 16,
                                      color: HeatingNetworkPalette.steelPpuPe,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                            ],
                            InkWell(
                              key: const ValueKey('pipe_segment_mini_card_close_btn'),
                              borderRadius: BorderRadius.circular(14),
                              onTap: onClose,
                              child: Container(
                                width: 28,
                                height: 28,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: cs.surfaceContainerHighest.withValues(alpha: 0.6),
                                ),
                                child: Icon(
                                  Icons.close_rounded,
                                  size: 16,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),

                        // Название участка
                        Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: cs.onSurface,
                            letterSpacing: -0.2,
                            height: 1.2,
                          ),
                        ),
                        if (segment.isDraft) ...[
                          const SizedBox(height: 5),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: HeatingNetworkPalette.steelPpuPe.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              'Черновик — нажмите, чтобы задать диаметр и материал',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: HeatingNetworkPalette.steelPpuPe,
                              ),
                            ),
                          ),
                        ],

                        // Аварийная метка (единственный случай красного цвета!)
                        if (isEmergency) ...[
                          const SizedBox(height: 7),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: segmentColor.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: segmentColor.withValues(alpha: 0.45),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.bolt_rounded, size: 14, color: segmentColor),
                                const SizedBox(width: 4),
                                Flexible(
                                  child: Text(
                                    'Активный инцидент / порыв',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                      color: segmentColor,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        // Активные хомуты ОЗП (янтарно-жёлтый, НЕ красный!)
                        if (activeTemporaryRepairsCount > 0) ...[
                          const SizedBox(height: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: HeatingNetworkPalette.temporaryRepairClamp
                                  .withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: HeatingNetworkPalette.temporaryRepairClamp
                                    .withValues(alpha: 0.55),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.build_rounded,
                                  size: 13.5,
                                  color: Color(0xFFB45309),
                                ),
                                const SizedBox(width: 5),
                                Flexible(
                                  child: Text(
                                    'Врем. ремонт (хомут): $activeTemporaryRepairsCount',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 11.2,
                                      fontWeight: FontWeight.w700,
                                      color: Color(0xFFB45309),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 8),

                        // Главные свойства: Ду + Длина в компактном ряду
                        Row(
                          children: [
                            Expanded(
                              child: _PropPill(
                                icon: Icons.straighten_rounded,
                                label: dnText,
                                color: segmentColor,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: _PropPill(
                                icon: Icons.route_rounded,
                                label: '$lenText (${segment.pipeCount}-тр)',
                                color: cs.onSurface,
                              ),
                            ),
                          ],
                        ),
                        if (segment.isManualLength) ...[
                          const SizedBox(height: 4),
                          _InfoLine(
                            key: const ValueKey('pipe_mini_card_manual_length_note'),
                            icon: Icons.edit_note_rounded,
                            text:
                                'Длина вручную (по карте ${PipeSegmentModel.formatLengthCompact(segment.calculatedLengthM)})',
                            color: HeatingNetworkPalette.steelPpuPe,
                          ),
                        ],
                        const SizedBox(height: 6),

                        // Материал/изоляция, ГВС (если 4-трубная) и способ прокладки
                        _InfoLine(
                          icon: Icons.layers_outlined,
                          text: matText,
                          color: cs.onSurface.withAlpha(205),
                        ),
                        if (segment.contour == PipeContour.combined &&
                            (segment.dhwDnSupplyMm != null || segment.dhwMaterial != null)) ...[
                          const SizedBox(height: 3),
                          _InfoLine(
                            icon: Icons.water_drop_outlined,
                            text: [
                              'ГВС:',
                              if (segment.dhwDnSupplyMm != null) 'Ду ${segment.dhwDnSupplyMm}',
                              if (segment.dhwMaterial != null) segment.dhwMaterial!.shortTitle,
                              if (segment.dhwInsulationType != null)
                                segment.dhwInsulationType!.shortTitle,
                            ].join(' '),
                            color: HeatingNetworkPalette.steelPpuOc,
                          ),
                        ],
                        const SizedBox(height: 3),
                        _InfoLine(
                          icon: Icons.construction_outlined,
                          text: segment.layingMethod.title,
                          color: cs.onSurface.withAlpha(170),
                        ),
                        if (ageParts.isNotEmpty) ...[
                          const SizedBox(height: 3),
                          _InfoLine(
                            icon: Icons.schedule_rounded,
                            text: ageParts.join(' • '),
                            color: cs.onSurface.withAlpha(170),
                          ),
                        ],
                        if (segment.hasCasing) ...[
                          const SizedBox(height: 3),
                          _InfoLine(
                            icon: Icons.view_in_ar_outlined,
                            text: [
                              'В футляре',
                              if (segment.casingMaterial != null) segment.casingMaterial!.title,
                              if (segment.casingLengthM != null)
                                '${segment.casingLengthM!.toStringAsFixed(1)} м',
                            ].join(' • '),
                            color: HeatingNetworkPalette.steelPpm,
                          ),
                        ],
                        if (segment.hasHighRiskCrossings) ...[
                          const SizedBox(height: 3),
                          _InfoLine(
                            icon: Icons.warning_amber_rounded,
                            text:
                                'Опасные пересечения: ${segment.crossings.where((c) => c.utilityType.isHighRisk).map((c) => c.utilityType.title).toSet().join(', ')}',
                            color: const Color(0xFFB45309),
                          ),
                        ],

                        const SizedBox(height: 9),
                        Divider(
                          height: 1,
                          thickness: 0.7,
                          color: AppTheme.glassBorder(context),
                        ),
                        const SizedBox(height: 8),

                        // Явный CTA внизу карточки
                        Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Подробные свойства',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                      color: accent,
                                    ),
                                  ),
                                  Text(
                                    'Длина, диаметр, материал и паспорт участка',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 10.8,
                                      color: cs.onSurface.withValues(alpha: 0.62),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Icon(
                              Icons.arrow_forward_rounded,
                              size: 16,
                              color: accent,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PropPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;

  const _PropPill({
    required this.icon,
    required this.label,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Icon(icon, size: 13.5, color: color),
          const SizedBox(width: 5),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: cs.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _InfoLine extends StatelessWidget {
  final IconData icon;
  final String text;
  final Color color;

  const _InfoLine({
    super.key,
    required this.icon,
    required this.text,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 13.5, color: color.withValues(alpha: 0.8)),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.8,
              fontWeight: FontWeight.w500,
              color: color,
            ),
          ),
        ),
      ],
    );
  }
}
