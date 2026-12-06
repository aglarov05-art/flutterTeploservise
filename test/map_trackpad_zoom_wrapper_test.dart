import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:teploservice_flutter/widgets/map_trackpad_zoom_wrapper.dart';

void main() {
  testWidgets(
      'MapTrackpadZoomWrapper zooms in/out on PointerScaleEvent keeping cursor geo-point fixed and clamps bounds',
      (tester) async {
    final mapController = MapController();
    addTearDown(mapController.dispose);
    int zoomStartCalls = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 800,
            height: 600,
            child: MapTrackpadZoomWrapper(
              mapController: mapController,
              minZoom: 3,
              maxZoom: 20,
              onZoomStart: () => zoomStartCalls++,
              child: FlutterMap(
                mapController: mapController,
                options: const MapOptions(
                  initialCenter: LatLng(42.9849, 47.5047),
                  initialZoom: 13.0,
                  minZoom: 3.0,
                  maxZoom: 20.0,
                  interactionOptions: InteractionOptions(
                    flags: InteractiveFlag.all,
                  ),
                ),
                children: const [],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(mapController.camera.zoom, closeTo(13.0, 1e-6));

    // Запоминаем геокоординаты под курсором (не в центре карты!).
    const cursorPos = Offset(220, 180);
    final geoUnderCursorBefore = mapController.camera.offsetToCrs(cursorPos);

    // 1. Трекпадный pinch-out (scale = 2.0 -> +1.0 уровень зума).
    await tester.sendEventToBinding(
      const PointerScaleEvent(
        position: cursorPos,
        kind: PointerDeviceKind.trackpad,
        scale: 2.0,
      ),
    );
    await tester.pumpAndSettle();

    expect(zoomStartCalls, equals(1));
    expect(mapController.camera.zoom, closeTo(14.0, 1e-4));

    // Точка карты под курсором должна остаться на месте!
    final geoUnderCursorAfterIn = mapController.camera.offsetToCrs(cursorPos);
    expect(
      geoUnderCursorAfterIn.latitude,
      closeTo(geoUnderCursorBefore.latitude, 1e-4),
    );
    expect(
      geoUnderCursorAfterIn.longitude,
      closeTo(geoUnderCursorBefore.longitude, 1e-4),
    );

    // 2. Трекпадный pinch-in (scale = 0.5 -> -1.0 уровень зума, возврат на 13.0).
    await tester.sendEventToBinding(
      const PointerScaleEvent(
        position: cursorPos,
        kind: PointerDeviceKind.trackpad,
        scale: 0.5,
      ),
    );
    await tester.pumpAndSettle();

    expect(zoomStartCalls, equals(2));
    expect(mapController.camera.zoom, closeTo(13.0, 1e-4));

    // 3. Проверка защиты от выбросов и clamping на maxZoom / minZoom.
    mapController.move(const LatLng(42.9849, 47.5047), 19.5);
    await tester.pump();
    await tester.sendEventToBinding(
      const PointerScaleEvent(
        position: Offset(400, 300),
        kind: PointerDeviceKind.trackpad,
        scale: 16.0, // log2(16) = 4, но ограничено maxZoom = 20
      ),
    );
    await tester.pumpAndSettle();
    expect(mapController.camera.zoom, closeTo(20.0, 1e-6));

    // Проверка ограничения шага за 1 событие (maxZoomDeltaPerEvent = 1.5).
    mapController.move(const LatLng(42.9849, 47.5047), 10.0);
    await tester.pump();
    await tester.sendEventToBinding(
      PointerScaleEvent(
        position: const Offset(400, 300),
        kind: PointerDeviceKind.trackpad,
        scale: math.pow(2.0, 5.0).toDouble(),
      ),
    );
    await tester.pumpAndSettle();
    expect(mapController.camera.zoom, closeTo(11.5, 1e-4));

    // Невалидный scale (<= 0 или 1.0) игнорируется без ошибок.
    final zoomBeforeInvalid = mapController.camera.zoom;
    await tester.sendEventToBinding(
      const PointerScaleEvent(
        position: Offset(400, 300),
        kind: PointerDeviceKind.trackpad,
        scale: 0.0,
      ),
    );
    await tester.sendEventToBinding(
      const PointerScaleEvent(
        position: Offset(400, 300),
        kind: PointerDeviceKind.trackpad,
        scale: 1.0,
      ),
    );
    await tester.pumpAndSettle();
    expect(mapController.camera.zoom, closeTo(zoomBeforeInvalid, 1e-6));

    // 4. Обычный скролл колёсиком/двумя пальцами (PointerScrollEvent)
    // продолжает проходить в FlutterMap и менять масштаб.
    final pointer = TestPointer(1, PointerDeviceKind.trackpad);
    await tester.sendEventToBinding(pointer.hover(const Offset(400, 300)));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, -100)));
    await tester.pumpAndSettle();
    expect(mapController.camera.zoom, greaterThan(zoomBeforeInvalid));
  });
}
