import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';

/// Горизонтальная строка фильтров. Градиент показывает, с какой стороны
/// остались скрытые элементы, и исчезает у соответствующего края.
class FilterStrip extends StatefulWidget {
  const FilterStrip({
    super.key,
    required this.backgroundColor,
    required this.child,
    this.scrollKey,
    this.edgesKey,
  });

  final Color backgroundColor;
  final Widget child;
  final Key? scrollKey;
  final Key? edgesKey;

  @override
  State<FilterStrip> createState() => _FilterStripState();
}

class _FilterStripState extends State<FilterStrip> {
  // При смене компоновки один кадр могут существовать обе полосы.
  // Для прорисовки краёв у каждой должен оставаться свой ScrollPosition.
  final controller = ScrollController();

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scroll = ScrollConfiguration.of(context);
    return ScrollConfiguration(
      behavior: scroll.copyWith(
        dragDevices: {...scroll.dragDevices, PointerDeviceKind.mouse},
      ),
      child: CustomPaint(
        key: widget.edgesKey,
        foregroundPainter: _FilterEdgeFade(controller, widget.backgroundColor),
        child: SingleChildScrollView(
          key: widget.scrollKey,
          controller: controller,
          scrollDirection: Axis.horizontal,
          primary: false,
          child: widget.child,
        ),
      ),
    );
  }
}

class _FilterEdgeFade extends CustomPainter {
  _FilterEdgeFade(this.controller, this.surface) : super(repaint: controller);

  final ScrollController controller;
  final Color surface;

  @override
  void paint(Canvas canvas, Size size) {
    if (!controller.hasClients) return;
    final position = controller.position;
    if (!position.hasContentDimensions) return;

    void fade(double remaining, {required bool left}) {
      if (remaining <= 0) return;
      final width = remaining.clamp(0.0, 24.0);
      final rect = Rect.fromLTWH(
        left ? 0 : size.width - width,
        0,
        width,
        size.height,
      );
      final gradient = LinearGradient(
        begin: left ? Alignment.centerLeft : Alignment.centerRight,
        end: left ? Alignment.centerRight : Alignment.centerLeft,
        colors: [surface, surface.withAlpha(0)],
      );
      canvas.drawRect(rect, Paint()..shader = gradient.createShader(rect));
    }

    final forward = position.axisDirection == AxisDirection.right;
    fade(position.extentBefore, left: forward);
    fade(position.extentAfter, left: !forward);
  }

  @override
  bool shouldRepaint(_FilterEdgeFade oldDelegate) =>
      surface != oldDelegate.surface || controller != oldDelegate.controller;
}
