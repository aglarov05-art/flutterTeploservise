import 'package:flutter/material.dart';

import '../utils/app_theme.dart';

/// Интерактивная область WYSIWYG-предпросмотра печатного листа (А4 / лента 80 и 58 мм)
/// с зумом (`InteractiveViewer` 0.5×..3.0×) и навигацией страниц (`← Стр. 1 / N →`).
///
/// 100% автономный рендер на Flutter — ноль обращений к jsDelivr/pdf.js CDN на Web.
class PrintPreviewPane extends StatefulWidget {
  final double aspectRatio;
  final int currentPage;
  final int totalPages;
  final ValueChanged<int>? onPageChanged;
  final String? subtitle;
  final Widget sheetChild;

  const PrintPreviewPane({
    super.key,
    required this.aspectRatio,
    this.currentPage = 1,
    this.totalPages = 1,
    this.onPageChanged,
    this.subtitle,
    required this.sheetChild,
  });

  @override
  State<PrintPreviewPane> createState() => _PrintPreviewPaneState();
}

class _PrintPreviewPaneState extends State<PrintPreviewPane> {
  final TransformationController _txCtrl = TransformationController();
  double _zoom = 1.0;

  @override
  void dispose() {
    _txCtrl.dispose();
    super.dispose();
  }

  void _setZoom(double next) {
    final clamped = next.clamp(0.5, 3.0);
    setState(() {
      _zoom = clamped;
      _txCtrl.value = Matrix4.diagonal3Values(clamped, clamped, 1.0);
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final total = widget.totalPages < 1 ? 1 : widget.totalPages;
    final cur = widget.currentPage.clamp(1, total);

    return Container(
      key: const Key('print_preview_pane'),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF141B2B) : const Color(0xFFE9ECF2),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppTheme.glassBorder(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Верхняя панель: пагинация + масштаб
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: cs.surface.withAlpha(220),
              borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
              border: Border(bottom: BorderSide(color: AppTheme.glassBorder(context))),
            ),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (total > 1 && widget.onPageChanged != null) ...[
                      IconButton(
                        key: const Key('preview_prev_page_btn'),
                        visualDensity: VisualDensity.compact,
                        onPressed: cur > 1 ? () => widget.onPageChanged!(cur - 1) : null,
                        icon: const Icon(Icons.chevron_left_rounded, size: 20),
                      ),
                      Text(
                        'Стр. $cur / $total',
                        key: const Key('preview_page_indicator'),
                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                      ),
                      IconButton(
                        key: const Key('preview_next_page_btn'),
                        visualDensity: VisualDensity.compact,
                        onPressed: cur < total ? () => widget.onPageChanged!(cur + 1) : null,
                        icon: const Icon(Icons.chevron_right_rounded, size: 20),
                      ),
                    ] else
                      Flexible(
                        child: Text(
                          widget.subtitle ?? 'Предпросмотр листа',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                        ),
                      ),
                  ],
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: 'Уменьшить',
                      onPressed: _zoom > 0.55 ? () => _setZoom(_zoom - 0.25) : null,
                      icon: const Icon(Icons.zoom_out_rounded, size: 18),
                    ),
                    InkWell(
                      onTap: () => _setZoom(1.0),
                      borderRadius: BorderRadius.circular(6),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                        child: Text(
                          '${(_zoom * 100).round()}%',
                          style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: 'Увеличить',
                      onPressed: _zoom < 2.95 ? () => _setZoom(_zoom + 0.25) : null,
                      icon: const Icon(Icons.zoom_in_rounded, size: 18),
                    ),
                  ],
                ),
              ],
            ),
          ),

          // Холст листа с InteractiveViewer
          Expanded(
            child: ClipRRect(
              borderRadius: const BorderRadius.vertical(bottom: Radius.circular(18)),
              child: InteractiveViewer(
                transformationController: _txCtrl,
                minScale: 0.5,
                maxScale: 3.0,
                onInteractionEnd: (_) {
                  final s = _txCtrl.value.getMaxScaleOnAxis();
                  if ((s - _zoom).abs() > 0.02 && mounted) {
                    setState(() => _zoom = s);
                  }
                },
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: AspectRatio(
                      aspectRatio: widget.aspectRatio,
                      child: Container(
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(4),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withAlpha(45),
                              blurRadius: 16,
                              offset: const Offset(0, 4),
                            ),
                          ],
                        ),
                        child: DefaultTextStyle(
                          style: const TextStyle(
                            color: Colors.black87,
                            fontSize: 10,
                          ),
                          child: widget.sheetChild,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Пунктирная линия отреза для WYSIWYG-превью.
class DashedCutLine extends StatelessWidget {
  final Axis axis;

  const DashedCutLine({super.key, required this.axis});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (ctx, box) {
      final len = axis == Axis.horizontal ? box.maxWidth : box.maxHeight;
      final count = (len / 7).floor().clamp(6, 120);
      return Flex(
        direction: axis,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: List.generate(
          count,
          (_) => Container(
            width: axis == Axis.horizontal ? 4 : 1,
            height: axis == Axis.horizontal ? 1 : 4,
            color: Colors.grey.shade500,
          ),
        ),
      );
    });
  }
}
