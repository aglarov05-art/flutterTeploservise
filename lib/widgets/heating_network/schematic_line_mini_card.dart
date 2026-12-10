/// Компактный квадратик-подсказка при клике по старой схематической прямой линии
/// «Котельная → Дом» (когда реальная ГИС-трасса ещё не проложена).
/// Показывает пояснение и кнопку «Проложить реальную трассу» сразу от этой котельной.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../utils/app_theme.dart';
import '../../utils/heating_network_geometry.dart';
import '../../utils/heating_network_styles.dart';
import '../boiler_house/boiler_house_mini_card.dart';

class SchematicLineMiniCard extends StatelessWidget {
  final SchematicConnectionHit hit;
  final VoidCallback onClose;
  final VoidCallback? onStartRealRoute;

  const SchematicLineMiniCard({
    super.key,
    required this.hit,
    required this.onClose,
    this.onStartRealRoute,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final cardWidth = math.min(screenWidth - 32.0, 276.0);
    final bhTitle = boilerHouseDisplayTitle(hit.boilerHouse);
    final lenText = hit.straightLengthM >= 1000
        ? '${(hit.straightLengthM / 1000).toStringAsFixed(2)} км'
        : '${hit.straightLengthM.round()} м';

    return ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: math.min(240.0, cardWidth),
        maxWidth: cardWidth,
      ),
      child: Material(
        color: Colors.transparent,
        child: Container(
          key: const ValueKey('schematic_line_mini_card'),
          decoration: BoxDecoration(
            color: cs.surface.withValues(alpha: isDark ? 0.96 : 0.98),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: AppTheme.green(context).withValues(alpha: 0.45),
              width: 1.1,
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
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  height: 5,
                  color: AppTheme.green(context).withValues(alpha: 0.65),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(13, 10, 11, 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.linear_scale_rounded,
                            size: 16,
                            color: AppTheme.green(context),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Схематическая связь',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: AppTheme.green(context),
                              ),
                            ),
                          ),
                          InkWell(
                            key: const ValueKey('schematic_mini_card_close_btn'),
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
                      Text(
                        '$bhTitle → ${hit.location.name}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: cs.onSurface,
                          height: 1.2,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Схематическая связь (свойства трубы не заданы). По прямой ~$lenText.',
                        style: TextStyle(
                          fontSize: 12,
                          color: cs.onSurfaceVariant,
                          height: 1.3,
                        ),
                      ),
                      const SizedBox(height: 10),
                      if (onStartRealRoute != null)
                        FilledButton.icon(
                          key: const ValueKey('schematic_start_real_route_btn'),
                          style: FilledButton.styleFrom(
                            backgroundColor: HeatingNetworkPalette.steelPpuPe,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          onPressed: onStartRealRoute,
                          icon: const Icon(Icons.edit_road_rounded, size: 17),
                          label: const Text(
                            'Проложить реальную трассу',
                            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                          ),
                        )
                      else
                        Text(
                          'Для прокладки реальной трассы нужно право редактирования теплосети.',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: cs.onSurfaceVariant.withValues(alpha: 0.8),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
