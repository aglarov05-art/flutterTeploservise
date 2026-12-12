/// Компактный переключатель режимов раскраски теплосети (Материал / Диаметр / Износ)
/// и раскрываемая мини-легенда цветов, толщин и паттернов прокладки.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/heating_network_models.dart';
import '../../utils/heating_network_styles.dart';
import '../ios_ui.dart';
import 'network_editor_overlay.dart';

class NetworkLegendPill extends StatefulWidget {
  final NetworkColorMode mode;
  final ValueChanged<NetworkColorMode> onModeChanged;
  final int segmentsCount;
  final bool showEditorButton;
  final VoidCallback? onOpenEditor;
  final PipeContour? contourFilter;
  final ValueChanged<PipeContour?>? onContourFilterChanged;
  final bool showTemporaryRepairs;
  final VoidCallback? onToggleTemporaryRepairs;
  final int activeTemporaryRepairsCount;
  final bool showProtectionZone;
  final VoidCallback? onToggleProtectionZone;

  const NetworkLegendPill({
    super.key,
    required this.mode,
    required this.onModeChanged,
    required this.segmentsCount,
    this.showEditorButton = false,
    this.onOpenEditor,
    this.contourFilter,
    this.onContourFilterChanged,
    this.showTemporaryRepairs = true,
    this.onToggleTemporaryRepairs,
    this.activeTemporaryRepairsCount = 0,
    this.showProtectionZone = false,
    this.onToggleProtectionZone,
  });

  @override
  State<NetworkLegendPill> createState() => _NetworkLegendPillState();
}

class _NetworkLegendPillState extends State<NetworkLegendPill> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final swatches = legendSwatchesForMode(widget.mode);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.showEditorButton && widget.onOpenEditor != null) ...[
              IosMapLiquidGlass(
                borderRadius: BorderRadius.circular(20),
                child: InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: () {
                    HapticFeedback.selectionClick();
                    widget.onOpenEditor!();
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.polyline_rounded,
                          size: 17,
                          color: HeatingNetworkPalette.steelPpuPe,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'Редактор сетей',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: onSurface,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
            ],
            if (widget.segmentsCount > 0)
              IosMapLiquidGlass(
                borderRadius: BorderRadius.circular(20),
                child: InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: () {
                    HapticFeedback.selectionClick();
                    setState(() => _expanded = !_expanded);
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _LegendColorDots(mode: widget.mode),
                        const SizedBox(width: 6),
                        Text(
                          widget.contourFilter != null
                              ? '${widget.mode.title} · ${widget.contourFilter!.shortTitle}'
                              : widget.mode.title,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: onSurface,
                          ),
                        ),
                        const SizedBox(width: 3),
                        Icon(
                          _expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                          size: 16,
                          color: onSurface.withValues(alpha: 0.7),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
        if (_expanded && widget.segmentsCount > 0) ...[
          const SizedBox(height: 8),
          IosMapLiquidGlass(
            borderRadius: BorderRadius.circular(16),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: 256,
                maxHeight: math.min(MediaQuery.sizeOf(context).height * 0.56, 420.0),
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                  Text(
                    'Режим раскраски трасс',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: onSurface.withValues(alpha: 0.7),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: NetworkColorMode.values.map((m) {
                      final active = m == widget.mode;
                      return ChoiceChip(
                        label: Text(m.title, style: const TextStyle(fontSize: 11.5)),
                        selected: active,
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        selectedColor: HeatingNetworkPalette.steelPpuPe.withValues(alpha: 0.22),
                        onSelected: (_) {
                          HapticFeedback.selectionClick();
                          widget.onModeChanged(m);
                        },
                      );
                    }).toList(),
                  ),
                  if (widget.onContourFilterChanged != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      'Контур теплосети',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: onSurface.withValues(alpha: 0.7),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        ChoiceChip(
                          key: const ValueKey('legend_contour_all'),
                          label: const Text('Все', style: TextStyle(fontSize: 11.5)),
                          selected: widget.contourFilter == null,
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          selectedColor: HeatingNetworkPalette.steelPpuPe.withValues(alpha: 0.22),
                          onSelected: (_) {
                            HapticFeedback.selectionClick();
                            widget.onContourFilterChanged!(null);
                          },
                        ),
                        ChoiceChip(
                          key: const ValueKey('legend_contour_heating'),
                          label: const Text('Отопление', style: TextStyle(fontSize: 11.5)),
                          selected: widget.contourFilter == PipeContour.heating,
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          selectedColor: HeatingNetworkPalette.steelPpuPe.withValues(alpha: 0.22),
                          onSelected: (_) {
                            HapticFeedback.selectionClick();
                            widget.onContourFilterChanged!(PipeContour.heating);
                          },
                        ),
                        ChoiceChip(
                          key: const ValueKey('legend_contour_dhw'),
                          label: const Text('ГВС', style: TextStyle(fontSize: 11.5)),
                          selected: widget.contourFilter == PipeContour.dhw,
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          selectedColor: HeatingNetworkPalette.steelPpuOc.withValues(alpha: 0.24),
                          onSelected: (_) {
                            HapticFeedback.selectionClick();
                            widget.onContourFilterChanged!(PipeContour.dhw);
                          },
                        ),
                      ],
                    ),
                  ],
                  if (widget.onToggleTemporaryRepairs != null ||
                      widget.onToggleProtectionZone != null) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        if (widget.onToggleTemporaryRepairs != null)
                          FilterChip(
                            key: const ValueKey('legend_toggle_temp_repairs'),
                            avatar: const Icon(
                              Icons.build_rounded,
                              size: 14,
                              color: HeatingNetworkPalette.temporaryRepairClamp,
                            ),
                            label: Text(
                              widget.activeTemporaryRepairsCount > 0
                                  ? 'Хомуты ОЗП (${widget.activeTemporaryRepairsCount})'
                                  : 'Слой хомутов (ОЗП)',
                              style: const TextStyle(fontSize: 11.5),
                            ),
                            selected: widget.showTemporaryRepairs,
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            selectedColor:
                                HeatingNetworkPalette.temporaryRepairClamp.withValues(alpha: 0.22),
                            onSelected: (_) {
                              HapticFeedback.selectionClick();
                              widget.onToggleTemporaryRepairs!();
                            },
                          ),
                        if (widget.onToggleProtectionZone != null)
                          FilterChip(
                            key: const ValueKey('legend_toggle_protection_zone'),
                            avatar: const Icon(
                              Icons.shield_outlined,
                              size: 14,
                              color: Color(0xFF0F766E),
                            ),
                            label: const Text(
                              'Охранная зона 3 м',
                              style: TextStyle(fontSize: 11.5),
                            ),
                            selected: widget.showProtectionZone,
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            selectedColor: const Color(0xFF0F766E).withValues(alpha: 0.22),
                            onSelected: (_) {
                              HapticFeedback.selectionClick();
                              widget.onToggleProtectionZone!();
                            },
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 10),
                  ...swatches.map(
                    (s) => Padding(
                      padding: const EdgeInsets.only(bottom: 5),
                      child: Row(
                        children: [
                          Container(
                            width: 22,
                            height: 4,
                            decoration: BoxDecoration(
                              color: s.color,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              s.label,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: onSurface.withValues(alpha: 0.88),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (widget.mode == NetworkColorMode.supplyReturn) ...[
                    const SizedBox(height: 2),
                    Text(
                      'Наведите на 3D-котельную — подсветится её сеть и подключённые дома · аварии отмечаются прямо на котельных',
                      style: TextStyle(
                        fontSize: 10.6,
                        color: onSurface.withValues(alpha: 0.68),
                        height: 1.3,
                      ),
                    ),
                  ],
                  Divider(
                    height: 14,
                    color: onSurface.withValues(alpha: isDark ? 0.14 : 0.12),
                  ),
                  Text(
                    'Рисунок линии (способ прокладки)',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: onSurface.withValues(alpha: 0.7),
                    ),
                  ),
                  const SizedBox(height: 5),
                  const _LegendLineSampleRow(
                    laying: LayingMethod.channelless,
                    label: 'В земле (бесканальная)',
                  ),
                  const _LegendLineSampleRow(
                    laying: LayingMethod.channel,
                    label: 'В ж/б канале / тоннеле',
                  ),
                  const _LegendLineSampleRow(
                    laying: LayingMethod.aboveground,
                    label: 'Надземная (воздушка)',
                  ),
                  const _LegendLineSampleRow(
                    laying: LayingMethod.basement,
                    label: 'Транзит по подвалу',
                  ),
                  Divider(
                    height: 12,
                    color: onSurface.withValues(alpha: isDark ? 0.14 : 0.12),
                  ),
                  Text(
                    'Узлы: ⬜ Тепловая камера (ТК) · ◆ Стык смены трубы · ● Тройник',
                    style: TextStyle(
                      fontSize: 10.8,
                      color: onSurface.withValues(alpha: 0.72),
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
  }
}

class _LegendColorDots extends StatelessWidget {
  final NetworkColorMode mode;
  const _LegendColorDots({required this.mode});

  @override
  Widget build(BuildContext context) {
    final colors = mode == NetworkColorMode.supplyReturn
        ? const [
            HeatingNetworkPalette.supplyPipe,
            HeatingNetworkPalette.returnPipe,
            HeatingNetworkPalette.boiler3dNormal,
          ]
        : const [
            HeatingNetworkPalette.steelPpuPe,
            HeatingNetworkPalette.pexFlex,
            HeatingNetworkPalette.steelMineralWool,
          ];
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final c in colors)
          Container(
            width: 7,
            height: 7,
            margin: const EdgeInsets.only(right: 2),
            decoration: BoxDecoration(color: c, shape: BoxShape.circle),
          ),
      ],
    );
  }
}

class _LegendLineSampleRow extends StatelessWidget {
  final LayingMethod laying;
  final String label;

  const _LegendLineSampleRow({
    required this.laying,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.only(bottom: 3.5),
      child: Row(
        children: [
          PipeLineSampleSwatch(
            color: HeatingNetworkPalette.steelPpuPe,
            layingMethod: laying,
            strokeWidth: 3.6,
            width: 24,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 11,
                color: onSurface.withValues(alpha: 0.85),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
