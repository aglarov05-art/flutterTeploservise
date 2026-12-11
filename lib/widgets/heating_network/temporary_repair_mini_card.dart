/// Компактная плавающая мини-карточка временного ремонта (хомута / латки / времянки ОЗП)
/// при клике по янтарно-жёлтому маркеру на карте.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../models/heating_network_models.dart';
import '../../models/incident_models.dart';
import '../../utils/app_theme.dart';
import '../../utils/heating_network_styles.dart';

class TemporaryRepairMiniCard extends StatelessWidget {
  final IncidentResponse incident;
  final PipeSegmentModel? segment;
  final bool canResolve;
  final bool resolving;
  final VoidCallback onOpenIncident;
  final VoidCallback? onResolveClamp;
  final VoidCallback onClose;

  const TemporaryRepairMiniCard({
    super.key,
    required this.incident,
    this.segment,
    this.canResolve = false,
    this.resolving = false,
    required this.onOpenIncident,
    this.onResolveClamp,
    required this.onClose,
  });

  String _formatDate(String? raw) {
    if (raw == null || raw.isEmpty) return '—';
    final dt = DateTime.tryParse(raw)?.toLocal();
    if (dt == null) return raw;
    final dd = dt.day.toString().padLeft(2, '0');
    final mm = dt.month.toString().padLeft(2, '0');
    return '$dd.$mm.${dt.year}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final cardWidth = math.min(screenWidth - 32.0, 286.0);

    final repairType = TemporaryRepairType.fromWire(incident.temporaryRepairType);
    const amber = HeatingNetworkPalette.temporaryRepairClamp;
    const amberText = Color(0xFFB45309);

    final dnLabel = segment?.dnSupplyMm != null ? 'Ду ${segment!.dnSupplyMm} мм' : null;
    final segLabel = segment?.name?.trim().isNotEmpty == true
        ? segment!.name!.trim()
        : (incident.pipeSegmentId != null ? 'Участок #${incident.pipeSegmentId}' : null);

    return ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: math.min(248.0, cardWidth),
        maxWidth: cardWidth,
      ),
      child: Material(
        color: Colors.transparent,
        child: Container(
          key: const ValueKey('temp_repair_mini_card'),
          decoration: BoxDecoration(
            color: cs.surface.withValues(alpha: isDark ? 0.96 : 0.98),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: amber.withValues(alpha: 0.65),
              width: 1.3,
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
                // Янтарно-жёлтая полоска (строго НЕ красная)
                Container(height: 5, color: amber),
                Padding(
                  padding: const EdgeInsets.fromLTRB(13, 10, 11, 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 24,
                            height: 24,
                            decoration: BoxDecoration(
                              color: amber.withValues(alpha: 0.2),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.build_rounded,
                              size: 14,
                              color: amberText,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Временный ремонт · ${repairType.title}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: amberText,
                              ),
                            ),
                          ),
                          InkWell(
                            key: const ValueKey('temp_repair_mini_card_close_btn'),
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
                        incident.title?.trim().isNotEmpty == true
                            ? incident.title!.trim()
                            : 'Инцидент #${incident.id}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: cs.onSurface,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Icon(Icons.event_outlined, size: 13.5, color: cs.onSurfaceVariant),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              'Установлен: ${_formatDate(incident.createdAt)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 11.8, color: cs.onSurfaceVariant),
                            ),
                          ),
                        ],
                      ),
                      if (segLabel != null || dnLabel != null) ...[
                        const SizedBox(height: 3),
                        Row(
                          children: [
                            Icon(Icons.straighten_rounded, size: 13.5, color: cs.onSurfaceVariant),
                            const SizedBox(width: 5),
                            Expanded(
                              child: Text(
                                [?segLabel, ?dnLabel].join(' • '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.8,
                                  fontWeight: FontWeight.w600,
                                  color: cs.onSurface,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 10),
                      Divider(height: 1, thickness: 0.7, color: AppTheme.glassBorder(context)),
                      const SizedBox(height: 9),
                      OutlinedButton.icon(
                        key: const ValueKey('temp_repair_open_incident_btn'),
                        onPressed: onOpenIncident,
                        icon: const Icon(Icons.open_in_new_rounded, size: 15),
                        label: const Text('Открыть инцидент', style: TextStyle(fontSize: 12.5)),
                      ),
                      if (canResolve && onResolveClamp != null) ...[
                        const SizedBox(height: 6),
                        FilledButton.icon(
                          key: const ValueKey('temp_repair_resolve_btn'),
                          style: FilledButton.styleFrom(
                            backgroundColor: HeatingNetworkPalette.ageNew,
                            foregroundColor: Colors.white,
                          ),
                          onPressed: resolving ? null : onResolveClamp,
                          icon: resolving
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.check_circle_outline_rounded, size: 16),
                          label: const Text(
                            'Отметить перекладку / снять',
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                      ],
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
