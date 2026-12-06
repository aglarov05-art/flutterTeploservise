import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_map/flutter_map.dart';

/// Обёртка над [FlutterMap], добавляющая поддержку трекпадного зума щипком
/// (pinch-to-zoom) в Web-браузерах (Chrome, Edge, Firefox, Safari).
///
/// В Flutter Web трекпадный жест щипка (DOM `wheel` с `ctrlKey == true`, а в
/// Safari — мост из `gesturechange`) поступает в дерево виджетов как
/// [PointerScaleEvent]. В `flutter_map 7.x` обработчик `_onPointerSignal`
/// реагирует только на [PointerScrollEvent] и игнорирует [PointerScaleEvent].
/// Эта обёртка перехватывает [PointerScaleEvent], вычисляет плавный шаг зума
/// `log2(scale)` и масштабирует карту относительно позиции курсора
/// ([MapCamera.focusedZoomCenter]).
class MapTrackpadZoomWrapper extends StatelessWidget {
  final MapController mapController;
  final double minZoom;
  final double maxZoom;
  final VoidCallback? onZoomStart;
  final Widget child;

  /// Ограничение изменения зума за один тик, чтобы случайный выброс браузера
  /// не «телепортировал» масштаб на несколько уровней сразу.
  static const double maxZoomDeltaPerEvent = 1.5;

  const MapTrackpadZoomWrapper({
    super.key,
    required this.mapController,
    required this.child,
    this.minZoom = 3.0,
    this.maxZoom = 20.0,
    this.onZoomStart,
  });

  void _handlePointerSignal(PointerSignalEvent pointerSignal) {
    if (pointerSignal is! PointerScaleEvent) return;

    final scale = pointerSignal.scale;
    if (!scale.isFinite || scale <= 0.0 || (scale - 1.0).abs() < 1e-6) {
      return;
    }

    GestureBinding.instance.pointerSignalResolver.register(
      pointerSignal,
      (resolvedEvent) {
        if (resolvedEvent is! PointerScaleEvent) return;
        final resolvedScale = resolvedEvent.scale;
        if (!resolvedScale.isFinite || resolvedScale <= 0.0) return;

        final MapCamera camera;
        try {
          camera = mapController.camera;
        } catch (_) {
          // Контроллер ещё не привязан к FlutterMap.
          return;
        }

        final effectiveMinZoom = camera.minZoom ?? minZoom;
        final effectiveMaxZoom = camera.maxZoom ?? maxZoom;
        final zoomDelta = (math.log(resolvedScale) / math.ln2)
            .clamp(-maxZoomDeltaPerEvent, maxZoomDeltaPerEvent);
        final nextZoom =
            (camera.zoom + zoomDelta).clamp(effectiveMinZoom, effectiveMaxZoom);
        if ((nextZoom - camera.zoom).abs() < 1e-5) return;

        onZoomStart?.call();

        final hasViewportSize =
            camera.nonRotatedSize.x > 0 && camera.nonRotatedSize.y > 0;
        final nextCenter = hasViewportSize
            ? camera.focusedZoomCenter(
                math.Point<double>(
                  resolvedEvent.localPosition.dx,
                  resolvedEvent.localPosition.dy,
                ),
                nextZoom,
              )
            : camera.center;

        mapController.move(nextCenter, nextZoom);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerSignal: _handlePointerSignal,
      child: child,
    );
  }
}
