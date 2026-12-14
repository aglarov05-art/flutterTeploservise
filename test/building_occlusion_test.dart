import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:teploservice_flutter/models/boiler_house_models.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/models/heating_network_models.dart';
import 'package:teploservice_flutter/widgets/heating_network/network_map_layers.dart';
import 'package:teploservice_flutter/utils/heating_network_geometry.dart';
import 'package:teploservice_flutter/widgets/boiler_house/boiler_3d_map_layer.dart';

const _center = LatLng(42.985, 47.505);
const _size = Size(640, 400);
const _pipe = Color(0xFFFF00FF);
const _background = Color(0xFFF0F3F5);
const _created = '2026-12-12T10:00:00Z';

Map<String, dynamic> _footprint(List<LatLng> ring, double height) => {
  kBoilerBuildingPolygonKey: serializeBoilerBuildingPolygon(ring),
  kBoilerBuildingHeightMKey: height,
  kHouseBuildingKindKey: 'mkd',
};

/// Центр самой широкой на экране видимой грани, вдали от рёбер и карниза.
Offset _facade(List<Offset> base, double height) {
  double width(BuildingWall wall) =>
      (base[wall.i].dx - base[wall.next].dx).abs();
  final wall = visibleBuildingWalls(
    base,
  ).reduce((a, b) => width(a) > width(b) ? a : b);
  return (base[wall.i] + base[wall.next]) / 2 - Offset(0, height / 2);
}

typedef _Pixel = int Function(Offset);

Future<_Pixel> _readPixels(WidgetTester tester, GlobalKey key) async {
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final bytes = await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      return await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    } finally {
      image.dispose();
    }
  });
  expect(bytes, isNotNull);
  return (Offset p) =>
      bytes!.getUint32(4 * (p.dy.floor() * _size.width.toInt() + p.dx.floor()));
}

enum _View {
  rotated('поворот на 37°'),
  compact('компактные здания'),
  courtyard('П-образный дом'),
  dimmed('приглушённые ИЖС и котельная при наведении на другую сеть'),
  draft('черновик здания');

  final String title;
  const _View(this.title);
}

void main() {
  testWidgets('Плашка трубы переносится целиком на свободную сторону фасада', (
    tester,
  ) async {
    final map = MapController();
    addTearDown(map.dispose);
    final key = GlobalKey<Boiler3DBuildingLayerState>();
    await tester.binding.setSurfaceSize(_size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const options = MapOptions(initialCenter: _center, initialZoom: 19);
    await tester.pumpWidget(
      MaterialApp(
        home: FlutterMap(
          mapController: map,
          options: options,
          children: const [],
        ),
      ),
    );
    final camera = map.camera;
    final houseCenter = camera.offsetToCrs(const Offset(320, 177));
    final ring = [
      for (final p in const [
        Offset(290, 162),
        Offset(350, 162),
        Offset(350, 192),
        Offset(290, 192),
      ])
        camera.offsetToCrs(p),
    ];
    final house = SavedLocationResponse(
      id: 1,
      name: 'Дом УК',
      latitude: houseCenter.latitude,
      longitude: houseCenter.longitude,
      createdAt: _created,
      additionalData: _footprint(ring, 10),
    );
    final seg = PipeSegmentModel(
      localUuid: 'pipe',
      startNodeLocalUuid: 'a',
      endNodeLocalUuid: 'b',
      coordinates: [
        camera.offsetToCrs(const Offset(70, 200)),
        camera.offsetToCrs(const Offset(570, 200)),
      ],
      dnSupplyMm: 150,
      calculatedLengthM: 105,
    );
    final candidates = <(Rect, bool)>[];
    await tester.pumpWidget(
      MaterialApp(
        home: FlutterMap(
          mapController: map,
          options: options,
          children: [
            PipeSegmentLabelsLayer(
              segments: [seg],
              coversLabel: (box) {
                final covered = key.currentState!.coversPipeLabel(box);
                candidates.add((box, covered));
                return covered;
              },
            ),
            Boiler3DBuildingLayer(
              key: key,
              boilerHouses: const [],
              colorStatuses: const {},
              houses: [house],
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    expect(candidates, hasLength(greaterThanOrEqualTo(2)));
    expect(candidates[0].$2, isTrue);
    expect(candidates[0].$1.center.dy, lessThan(200));
    expect(candidates[1].$2, isFalse);
    expect(candidates[1].$1.center.dy, greaterThan(200));
    await tester.pumpWidget(const SizedBox.shrink());
  });
  for (final mode in _View.values) {
    testWidgets('Перекрытие трассы зданиями — ${mode.title}', (tester) async {
      final compact = mode == _View.compact;
      final courtyard = mode == _View.courtyard;
      final dimmed = mode == _View.dimmed;
      final draft = mode == _View.draft;
      final map = MapController();
      addTearDown(map.dispose);
      final key = GlobalKey();
      await tester.binding.setSurfaceSize(_size);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      Future<void> show({
        List<Polyline> lines = const [],
        Boiler3DBuildingLayer? buildings,
      }) async {
        await tester.pumpWidget(
          MaterialApp(
            home: RepaintBoundary(
              key: key,
              child: FlutterMap(
                mapController: map,
                options: MapOptions(
                  initialCenter: _center,
                  initialZoom: compact ? 16 : 19,
                  initialRotation: mode == _View.rotated ? 37 : 0,
                  backgroundColor: _background,
                ),
                children: [
                  PolylineLayer(polylines: lines),
                  ?buildings,
                ],
              ),
            ),
          ),
        );
        await tester.pump();
      }

      await show();
      final camera = map.camera;
      const houseCenter = Offset(164, 242);
      final h = camera.offsetToCrs(houseCenter);
      final b = camera.offsetToCrs(const Offset(472, 242));
      final ring = courtyard
          ? [
              for (final delta in const [
                Offset(-90, -64),
                Offset(90, -64),
                Offset(90, 64),
                Offset(44, 64),
                Offset(44, -30),
                Offset(-44, -30),
                Offset(-44, 64),
                Offset(-90, 64),
              ])
                camera.offsetToCrs(houseCenter + delta),
            ]
          : defaultBoilerBuildingFootprint(h, widthM: 30, depthM: 16);
      final house = SavedLocationResponse(
        id: 1,
        name: 'Дом УК',
        latitude: h.latitude,
        longitude: h.longitude,
        createdAt: _created,
        floors: 5,
        additionalData: compact
            ? null
            : {
                ..._footprint(ring, 15),
                if (dimmed) kHouseBuildingKindKey: 'private',
              },
      );
      // Узкая крыша позволяет проверить дымовую трубу на фоне карты,
      // отдельно от непрозрачной кровли под ней.
      final boiler = BoilerHouseResponse(
        id: 2,
        address: 'Котельная',
        latitude: b.latitude,
        longitude: b.longitude,
        createdAt: _created,
        additionalData: compact
            ? null
            : _footprint(
                defaultBoilerBuildingFootprint(b, widthM: 24, depthM: 5),
                20,
              ),
      );
      final hg = computeHouse3DScreenGeometry(location: house, camera: camera);
      final bg = computeBoiler3DScreenGeometry(
        boilerHouse: boiler,
        camera: camera,
      );
      expect(hg.hasRealFootprint, !compact);
      expect(bg.hasRealFootprint, !compact);
      final hidden = <String, Offset>{
        'крыша дома': courtyard
            ? houseCenter + const Offset(-66, -6)
            : hg.roofCenter - Offset(draft ? 44 : 0, 0),
        'фасад дома': _facade(hg.basePolygon, hg.extrudePx),
        'крыша котельной': bg.roofCenter - Offset(compact ? 4 : 9, 0),
        'фасад котельной': _facade(bg.basePolygon, bg.extrudePx),
        if (!compact) 'дымоход': bg.chimneyTop + const Offset(0, 4),
      };
      expect(hg.onRoof(hidden['крыша дома']!), isTrue);
      expect(hg.onRoof(hidden['фасад дома']!), isFalse);
      expect(bg.onRoof(hidden['крыша котельной']!), isTrue);
      expect(bg.onRoof(hidden['фасад котельной']!), isFalse);
      if (!compact) {
        expect(
          pointInScreenPolygon(hidden['дымоход']!, bg.roofPolygon),
          isFalse,
        );
      }
      final outside = [
        for (final p in hidden.values) Offset(30, p.dy),
        if (courtyard) houseCenter + const Offset(0, -6),
      ];
      final lines = [
        for (final point in hidden.values)
          Polyline(
            points: [
              camera.offsetToCrs(Offset(8, point.dy)),
              camera.offsetToCrs(Offset(_size.width - 8, point.dy)),
            ],
            color: _pipe,
            strokeWidth: 8,
          ),
      ];
      final layer = Boiler3DBuildingLayer(
        houses: draft ? const [] : [house],
        boilerHouses: [boiler],
        hoveredBoilerHouseId: dimmed ? 100 : null,
        isDrawingBuilding: draft,
        isDrawingHouse: draft,
        draftBuildingPoints: draft ? ring : const [],
        draftBuildingHeightM: 15,
        isDraftBuildingClosed: draft,
        colorStatuses: const {},
      );
      // Контрольный кадр без зданий исключает ложный успех из-за того,
      // что линия оказалась смещена или вообще не была нарисована.
      await show(lines: lines);
      final pipeOnly = await _readPixels(tester, key);
      await show(buildings: layer);
      final buildingsOnly = await _readPixels(tester, key);
      await show(lines: lines, buildings: layer);
      final combined = await _readPixels(tester, key);
      for (final point in outside) {
        expect(pipeOnly(point), 0xFF00FFFF);
        expect(
          combined(point),
          pipeOnly(point),
          reason: 'Трасса видна вне силуэта в $point',
        );
        expect(buildingsOnly(point), isNot(pipeOnly(point)));
      }
      for (final entry in hidden.entries) {
        final p = entry.value;
        expect(pipeOnly(p), 0xFF00FFFF, reason: entry.key);
        expect(
          buildingsOnly(p),
          isNot(buildingsOnly(const Offset(1, 1))),
          reason: entry.key,
        );
        expect(
          combined(p),
          buildingsOnly(p),
          reason: '${entry.key} в $p пропускает цвет трубы',
        );
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
