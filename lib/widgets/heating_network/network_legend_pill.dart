/// Компактный переключатель режимов раскраски теплосети (Материал / Диаметр / Износ)
/// и раскрываемая мини-легенда цветов, толщин и паттернов прокладки.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../utils/heating_network_styles.dart';
import '../ios_ui.dart';

class NetworkLegendPill extends StatefulWidget {
  final NetworkColorMode mode;
  final ValueChanged<NetworkColorMode> onModeChanged;
  final int segmentsCount;
  final bool showEditorButton;
  final VoidCallback? onOpenEditor;

  const NetworkLegendPill({
    super.key,
    required this.mode,
    required this.onModeChanged,
    required this.segmentsCount,
    this.showEditorButton = false,
    this.onOpenEditor,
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
                        Icon(widget.mode.icon, size: 16, color: HeatingNetworkPalette.steelPpuPe),
                        const SizedBox(width: 5),
                        Text(
                          widget.mode.title,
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
            child: Container(
              width: 248,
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
                  Divider(
                    height: 12,
                    color: onSurface.withValues(alpha: isDark ? 0.14 : 0.12),
                  ),
                  Text(
                    'Прокладка: сплошная — бескан. · двойная — ж/б канал · длин. пунктир — надзем. · коротк. — подвал',
                    style: TextStyle(
                      fontSize: 10.5,
                      color: onSurface.withValues(alpha: 0.65),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}
