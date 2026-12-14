import 'dart:math' as math;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/boiler_house_models.dart';
import 'package:teploservice_flutter/models/heating_network_models.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/models/telemetry_models.dart';
import 'package:teploservice_flutter/providers/network_editor_controller.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/utils/heating_network_geometry.dart';
import 'package:teploservice_flutter/utils/heating_network_styles.dart';
import 'package:teploservice_flutter/widgets/boiler_house/boiler_3d_map_layer.dart';
import 'package:teploservice_flutter/widgets/boiler_house/boiler_map_telemetry.dart';
import 'package:teploservice_flutter/widgets/boiler_house_form_dialog.dart';
import 'package:teploservice_flutter/widgets/heating_network/network_editor_overlay.dart';
import 'package:teploservice_flutter/widgets/heating_network/network_legend_pill.dart';
import 'package:teploservice_flutter/widgets/heating_network/network_map_layers.dart';

PipeSegmentModel _pipe({
  required String uuid,
  required int? boilerHouseId,
  int pipeCount = 2,
  int dn = 150,
  List<LatLng>? coords,
}) {
  return PipeSegmentModel(
    localUuid: uuid,
    boilerHouseId: boilerHouseId,
    startNodeLocalUuid: 'n1',
    endNodeLocalUuid: 'n2',
    coordinates: coords ??
        const [
          LatLng(42.9800, 47.5000),
          LatLng(42.9800, 47.5020),
          LatLng(42.9815, 47.5020),
        ],
    calculatedLengthM: 250.0,
    dnSupplyMm: dn,
    pipeCount: pipeCount,
    material: PipeMaterial.steelWelded,
    insulationType: InsulationType.ppuPe,
    layingMethod: LayingMethod.channelless,
    isDraft: false,
  );
}

void main() {
  group('Общая геометрия 3D-слоя и выбора объектов', () {
    const center = LatLng(42.985, 47.505);
    MapCamera camera(double zoom) => MapCamera(
      crs: const Epsg3857(),
      center: center,
      zoom: zoom,
      rotation: 0,
      nonRotatedSize: const math.Point<double>(800, 600),
    );
    final house = SavedLocationResponse(
      id: 781,
      name: 'Дом без котельной',
      latitude: center.latitude,
      longitude: center.longitude,
      floors: 25,
      additionalData: {
        kBoilerBuildingPolygonKey: serializeBoilerBuildingPolygon(
          defaultBoilerBuildingFootprint(center, widthM: 48, depthM: 20),
        ),
        kBoilerBuildingHeightMKey: 75,
      },
      createdAt: '2026-12-12T10:00:00Z',
    );

    test('Дом УК виден до фильтра, крыша и фасад кликабельны', () {
      final cam = camera(19);
      final g = computeHouse3DScreenGeometry(location: house, camera: cam);
      expect(g.heightM, 75);
      expect(g.onRoof(g.roofCenter), isTrue);
      expect(g.hitTest(g.baseCenter), isTrue);
      expect(
        findHouse3DAtScreenPoint(
          screenPoint: g.roofCenter,
          camera: cam,
          houses: [house],
          fallbackRadiusPt: 0,
        ),
        same(house),
      );
      expect(
        findHouse3DAtScreenPoint(
          screenPoint: g.roofCenter,
          camera: cam,
          houses: [house],
          filterBoilerHouseId: 2,
        ),
        isNull,
      );
    });

    test('Центроид устойчив к вставке вершин на стене, вырожденный контур даёт центр BBox', () {
      const points = [Offset.zero, Offset(9, 0), Offset(9, 3), Offset(3, 3), Offset(3, 9), Offset(0, 9)];
      expect(screenPolygonCentroid(points), const Offset(3.3, 3.3));
      expect(
        screenPolygonCentroid([points.first, const Offset(8, 0), ...points.skip(1)]),
        screenPolygonCentroid(points),
      );
      expect(screenPolygonCentroid(const [Offset.zero, Offset(2, 0), Offset(8, 0)]), const Offset(4, 0));
    });

    test('Задние и боковые стены отсекаются при любом направлении обхода', () {
      const ring = [Offset.zero, Offset(20, 0), Offset(20, 12), Offset(0, 12)];
      for (final poly in [ring, ring.reversed.toList()]) {
        final wall = visibleBuildingWalls(poly).single;
        expect(poly[wall.i].dy, 12);
        expect(poly[wall.next].dy, 12);
      }
    });

    test('Г- и П-образные крыши не пересекают проёмы даже на узких крыльях', () {
      const l = [Offset.zero, Offset(60, 0), Offset(60, 20), Offset(14, 20), Offset(14, 48), Offset(0, 48)];
      const u = [
        Offset.zero,
        Offset(60, 0),
        Offset(60, 60),
        Offset(58, 60),
        Offset(58, 4),
        Offset(2, 4),
        Offset(2, 60),
        Offset(0, 60),
      ];
      for (final ring in [l, u, u.reversed.toList()]) {
        final deck = inwardOffsetScreenPolygon(ring, 6);
        expect(deck, hasLength(ring.length));
        expect(deck.every((p) => pointInScreenPolygon(p, ring)), isTrue);
        expect(signedScreenArea(deck).abs(), lessThan(signedScreenArea(ring).abs()));
        final roof = PitchedRoofGeometry(ring, 12, detailed: true, compact: false);
        expect(roof.isHipped, isFalse);
        expect(roof.contains(const Offset(30, 30)), isFalse);
        expect(roof.slopes, hasLength(ring.length));
        for (final slope in roof.slopes) {
          for (var i = 0; i < 2; i++) {
            final midpoint = Offset.lerp(slope[i], slope[3 - i], .5)!;
            expect(pointInScreenPolygon(midpoint, ring), isTrue);
          }
        }
      }
      final hipped = PitchedRoofGeometry(
        const [Offset.zero, Offset(40, 0), Offset(40, 20), Offset(0, 20)],
        8,
        detailed: true,
        compact: false,
      );
      expect(hipped.isHipped, isTrue);
      expect(hipped.eaves.first.dx, closeTo(-1.2, 1e-6));
    });

    test('Плавный LOD без скачка около прежней границы 14 px', () {
      final zoom =
          18 +
          math.log(
                14 /
                    screenRingBounds(
                      computeHouse3DScreenGeometry(location: house, camera: camera(18)).basePolygon,
                    ).width,
              ) /
              math.ln2;
      final g1 = computeHouse3DScreenGeometry(location: house, camera: camera(zoom - .001));
      final g2 = computeHouse3DScreenGeometry(location: house, camera: camera(zoom + .001));
      expect((g1.extrudePx - g2.extrudePx).abs(), lessThan(.2));
      expect((g1.roofBounds.width - g2.roofBounds.width).abs(), lessThan(.2));
    });

    test('Сетка защищает многоколоночную плашку от конкурирующих адресов', () {
      final grid = RoofLabelGrid();
      expect(grid.tryPlace(const Rect.fromLTWH(20, 35, 220, 28)), isTrue);
      expect(grid.tryPlace(const Rect.fromLTWH(235, 60, 70, 15)), isFalse);
      expect(grid.tryPlace(const Rect.fromLTWH(80, 40, 40, 15)), isFalse);
      expect(grid.tryPlace(const Rect.fromLTWH(240, 69, 40, 15)), isTrue);
    });

    testWidgets('Передний дом УК перекрывает котельную и доступен по той же геометрии, что и рендер', (
      tester,
    ) async {
      final key = GlobalKey<Boiler3DBuildingLayerState>();
      final plant = BoilerHouseResponse(
        id: 712,
        address: 'Котельная',
        latitude: center.latitude + .000025,
        longitude: center.longitude,
        createdAt: '2026-12-12T10:00:00Z',
      );
      final active = TelemetryOverviewModel(
        boilerHouseId: plant.id,
        isOnline: true,
        source: 'sensor',
        overallStatus: 'normal',
        thermalPowerGcalH: 1.2,
        supplyTempC: 72,
        measuredAt: DateTime.utc(2026),
      );
      expect(mapTelemetryCaption(active), contains('Норма'));
      expect(mapTelemetryCaption(active.asOffline()), 'Нет связи');
      final controller = MapController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FlutterMap(
              mapController: controller,
              options: const MapOptions(initialCenter: center, initialZoom: 19),
              children: [
                Boiler3DBuildingLayer(
                  key: key,
                  boilerHouses: [plant],
                  houses: [house],
                  colorStatuses: const {},
                  telemetry: {plant.id: active},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 160));
      final state = key.currentState!;
      final plantGeom = computeBoiler3DScreenGeometry(boilerHouse: plant, camera: controller.camera);
      final g = computeHouse3DScreenGeometry(location: house, camera: controller.camera);
      expect(plantGeom.hitTest(plantGeom.chimneyTop), isTrue);
      expect(g.hitTest(plantGeom.roofCenter), isTrue);
      expect(state.hitTestBuilding(plantGeom.roofCenter)?.house, same(house));
      final roof = state.hitTestBuilding(g.roofCenter)!;
      expect(roof.onRoof, isTrue);
      expect(roof.extrudePx, g.extrudePx);
      for (final zoom in [13.0, 16.0, 19.0]) {
        controller.moveAndRotate(center, zoom, 37);
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('1. Параллельные линии «Подача / Обратка» и геометрия 3D-полигона', () {
    test('offsetPolylineMeters раздвигает подачу и обратку симметрично с miter-join на 90°', () {
      const base = [
        LatLng(42.9800, 47.5000),
        LatLng(42.9800, 47.5015),
        LatLng(42.9815, 47.5015),
      ];
      final left = offsetPolylineMeters(base, 3.0);
      final right = offsetPolylineMeters(base, -3.0);

      expect(left.length, base.length);
      expect(right.length, base.length);

      // На первом горизонтальном участке левый сдвиг уходит строго севернее, правый — южнее
      expect(left.first.latitude, greaterThan(base.first.latitude));
      expect(right.first.latitude, lessThan(base.first.latitude));
      // Расстояние между парой труб в начале ≈ 6 м
      expect(haversineDistanceM(left.first, right.first), closeTo(6.0, 0.35));
      // На угловом стыке 90° miter-сдвиг = 3 * sqrt(2) ≈ 4.24 м в каждую сторону → ~8.48 м
      expect(haversineDistanceM(left[1], right[1]), closeTo(6.0 * 1.4142, 0.6));
      // Адаптивное смещение уменьшается при приближении
      expect(
        supplyReturnOffsetMetersForZoom(18.0),
        lessThan(supplyReturnOffsetMetersForZoom(15.0)),
      );
    });

    test('polygonCentroid, polygonAreaM2, pointInPolygon и parse/serialize 3D-контура', () {
      const center = LatLng(42.9850, 47.5050);
      final rect = defaultBoilerBuildingFootprint(center, widthM: 20.0, depthM: 12.0);
      expect(rect.length, 4);

      final area = polygonAreaM2(rect);
      expect(area, closeTo(240.0, 3.0));

      final c = polygonCentroid(rect);
      expect(haversineDistanceM(c, center), lessThan(0.2));
      expect(pointInPolygon(center, rect), isTrue);
      expect(pointInPolygon(const LatLng(42.9900, 47.5100), rect), isFalse);

      final data = <String, dynamic>{
        kBoilerBuildingPolygonKey: serializeBoilerBuildingPolygon(rect),
        kBoilerBuildingHeightMKey: 9.0,
      };
      final parsed = parseBoilerBuildingPolygon(data);
      expect(parsed, isNotNull);
      expect(parsed!.length, 4);
      expect(parseBoilerBuildingHeightM(data), 9.0);
    });

    test('parseOsmMapBuildingsJson выбирает точный повёрнутый полигон дома №29 по OSM map.json', () {
      final osmPayload = <String, dynamic>{
        'elements': [
          {'type': 'node', 'id': 1, 'lat': 42.9503103, 'lon': 47.5559025},
          {'type': 'node', 'id': 2, 'lat': 42.9503992, 'lon': 47.5560382},
          {'type': 'node', 'id': 3, 'lat': 42.9502873, 'lon': 47.5561750},
          {'type': 'node', 'id': 4, 'lat': 42.9501984, 'lon': 47.5560393},
          {
            'type': 'way',
            'id': 446897271,
            'nodes': [1, 2, 3, 4, 1],
            'tags': {
              'addr:street': 'Красноярская улица',
              'addr:housenumber': '29',
              'building': 'yes',
              'building:levels': '3',
            },
          },
        ],
      };
      final match = parseOsmMapBuildingsJson(
        osmPayload,
        const LatLng(42.950292, 47.556094),
        addressHint: 'ООО УК «Стандарт-Сервис»',
      );
      expect(match, isNotNull);
      expect(match!.polygon.length, 4);
      expect(match.areaM2, closeTo(248.0, 5.0));
      expect(match.heightM, closeTo(9.3, 0.1));
      expect(match.displayName, contains('29'));

      // Если координаты перенесены через дорогу (45+ м) — дом #29 НЕ должен подцепляться
      final farMatch = parseOsmMapBuildingsJson(
        osmPayload,
        const LatLng(42.950032, 47.555569),
      );
      expect(farMatch, isNull);
    });

    test('minDistanceToGeoRingM и computeBoiler3DScreenGeometry отсекают оторванный полигон (45 м), но сохраняют крупное здание (0 м внутри)', () {
      final house29 = const [
        LatLng(42.9503541, 47.5559466),
        LatLng(42.9502039, 47.5560869),
        LatLng(42.9503308, 47.5562795),
        LatLng(42.9504687, 47.5561228),
      ];
      const movedPt = LatLng(42.950032, 47.555569);
      expect(minDistanceToGeoRingM(movedPt, house29), greaterThan(40.0));

      final largePlant = defaultBoilerBuildingFootprint(
        const LatLng(42.9850, 47.5050),
        widthM: 120.0,
        depthM: 60.0,
      );
      expect(minDistanceToGeoRingM(const LatLng(42.9850, 47.5050), largePlant), 0.0);

      final camera = MapCamera(
        crs: const Epsg3857(),
        center: movedPt,
        zoom: 18.0,
        rotation: 0.0,
        nonRotatedSize: const math.Point<double>(800, 600),
      );
      final detachedBh = BoilerHouseResponse(
        id: 2564,
        address: 'ООО УК «Стандарт-Сервис»',
        latitude: movedPt.latitude,
        longitude: movedPt.longitude,
        additionalData: {
          kBoilerBuildingPolygonKey: serializeBoilerBuildingPolygon(house29),
          kBoilerBuildingHeightMKey: 9.0,
          'building_footprint_source': 'osm_map_api',
        },
        createdAt: '2026-12-12T10:00:00Z',
      );
      final geom = computeBoiler3DScreenGeometry(
        boilerHouse: detachedBh,
        camera: camera,
      );
      // Оторванный полигон через дорогу отброшен — рендер точно в новых координатах (центр экрана 400,300)
      expect(geom.hasRealFootprint, isFalse);
      expect((geom.baseCenter - const Offset(400, 300)).distance, lessThan(2.0));

      final insideLargeBh = BoilerHouseResponse(
        id: 2565,
        address: 'ТЭЦ крупная',
        latitude: 42.9850,
        longitude: 47.5050,
        additionalData: {
          kBoilerBuildingPolygonKey: serializeBoilerBuildingPolygon(largePlant),
          kBoilerBuildingHeightMKey: 12.0,
        },
        createdAt: '2026-12-12T10:00:00Z',
      );
      final plantCam = MapCamera(
        crs: const Epsg3857(),
        center: const LatLng(42.9850, 47.5050),
        zoom: 17.0,
        rotation: 0.0,
        nonRotatedSize: const math.Point<double>(800, 600),
      );
      final plantGeom = computeBoiler3DScreenGeometry(
        boilerHouse: insideLargeBh,
        camera: plantCam,
      );
      expect(plantGeom.hasRealFootprint, isTrue);
    });

    test('buildHeatingNetworkPolylines в режиме supplyReturn строит 2 параллельные линии и подсвечивает сеть котельной при hover', () {
      final segBh1 = _pipe(uuid: 's1', boilerHouseId: 10, pipeCount: 2);
      final segBh2 = _pipe(
        uuid: 's2',
        boilerHouseId: 20,
        pipeCount: 2,
        coords: const [LatLng(42.9700, 47.4900), LatLng(42.9710, 47.4910)],
      );

      final dualLines = buildHeatingNetworkPolylines(
        segments: [segBh1],
        colorMode: NetworkColorMode.supplyReturn,
        brightness: Brightness.light,
        currentZoom: 16.0,
      );
      expect(dualLines.length, 2);
      expect(dualLines.any((p) => p.color == HeatingNetworkPalette.supplyPipe), isTrue);
      expect(dualLines.any((p) => p.color == HeatingNetworkPalette.returnPipe), isTrue);
      expect(dualLines[0].points.first, isNot(equals(dualLines[1].points.first)));

      // При наведении на котельную #10 её сеть получает halo + полную яркость, а #20 приглушается до 0.20
      final hoverLines = buildHeatingNetworkPolylines(
        segments: [segBh1, segBh2],
        colorMode: NetworkColorMode.supplyReturn,
        brightness: Brightness.light,
        currentZoom: 16.0,
        hoveredBoilerHouseId: 10,
      );
      // 2 линии bh2 (dimmed) + 1 halo bh1 + 2 линии bh1 (full) = 5
      expect(hoverLines.length, 5);
      expect(hoverLines[0].color.a, closeTo(0.20, 0.03));
      expect(hoverLines[1].color.a, closeTo(0.20, 0.03));
      expect(hoverLines.last.color.a, closeTo(1.0, 0.01));
    });
  });

  group('2. Рисование 3D-котельной в NetworkEditorController и Drift v33', () {
    test('NetworkEditorController: свободные углы многоугольника (без залипания 90°), 4 угла, авто-полигон, высота, undo', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final ctrl = container.read(networkEditorProvider.notifier);
      ctrl.startDrawBoilerBuilding(forBoilerHouseId: 2564, initialHeightM: 9.0);
      ctrl.setBuildingMode(BuildingDrawingMode.polygon);

      var st = container.read(networkEditorProvider);
      expect(st.isActive, isTrue);
      expect(st.tool, NetworkEditorTool.drawBoilerBuilding);
      expect(st.orthoSnapEnabled, isFalse);
      expect(st.isBuildingContourClosed, isFalse);
      expect(st.draftBuildingHeightM, 9.0);

      // Свободная обводка по форме дома (6 углов для существующей котельной — без лимита на 3 точки!)
      const lShape = [
        LatLng(42.98500, 47.50500),
        LatLng(42.98500, 47.50530),
        LatLng(42.98515, 47.50530),
        LatLng(42.98515, 47.50515),
        LatLng(42.98530, 47.50515),
        LatLng(42.98530, 47.50500),
      ];
      for (final p in lShape) {
        ctrl.addBuildingVertex(p);
      }
      st = container.read(networkEditorProvider);
      expect(st.draftBuildingPoints.length, 6);
      expect(st.isBuildingContourClosed, isFalse);

      // Включили 90°/45° вручную -> переключение на прокладку трубы ОБЯЗАНО сбросить замок 90°
      ctrl.toggleOrthoSnap(true);
      expect(container.read(networkEditorProvider).orthoSnapEnabled, isTrue);
      ctrl.setTool(NetworkEditorTool.drawSegment);
      expect(container.read(networkEditorProvider).orthoSnapEnabled, isFalse);

      // Возврат в 3D-котельную и подстановка автоподобранного полигона OSM (включает замкнутый режим 1-в-1)
      ctrl.startDrawBoilerBuilding(initialHeightM: 9.0);
      final rect = defaultBoilerBuildingFootprint(const LatLng(42.985, 47.505));
      ctrl.setDraftBuildingPolygon(rect, heightM: 12.8);
      st = container.read(networkEditorProvider);
      expect(st.draftBuildingPoints.length, 4);
      expect(st.isBuildingContourClosed, isTrue);
      expect(st.draftBuildingHeightM, 12.8);
      expect(st.canUndo, isTrue);
      expect(st.liveDraftBuildingAreaM2, greaterThan(100.0));

      ctrl.setBuildingHeightM(12.0);
      expect(container.read(networkEditorProvider).draftBuildingHeightM, 12.0);

      // Перетаскивание угла, сдвиг всего здания целиком, вставка и удаление угла
      final beforeMove = container.read(networkEditorProvider).draftBuildingPoints[0];
      ctrl.moveBuildingVertex(0, LatLng(beforeMove.latitude + 0.0001, beforeMove.longitude));
      expect(
        container.read(networkEditorProvider).draftBuildingPoints[0].latitude,
        closeTo(beforeMove.latitude + 0.0001, 1e-7),
      );
      final beforeShift = container.read(networkEditorProvider).draftBuildingPoints[1];
      ctrl.translateBuilding(0.00005, 0.00003);
      expect(
        container.read(networkEditorProvider).draftBuildingPoints[1].latitude,
        closeTo(beforeShift.latitude + 0.00005, 1e-7),
      );
      ctrl.insertBuildingVertex(1, const LatLng(42.9851, 47.5051));
      expect(container.read(networkEditorProvider).draftBuildingPoints.length, 5);
      ctrl.removeBuildingVertex(2);
      expect(container.read(networkEditorProvider).draftBuildingPoints.length, 4);

      ctrl.undoLastStep();
      expect(container.read(networkEditorProvider).draftBuildingPoints.length, 5);

      ctrl.cancelCurrentChain();
      expect(container.read(networkEditorProvider).draftBuildingPoints, isEmpty);
      expect(container.read(networkEditorProvider).isBuildingContourClosed, isFalse);
    });

    test('snapScreenPointToOrthoAngles поддерживает привязку относительно повёрнутой стены (referenceAngleRad)', () {
      // Первая стена здания идёт под углом 30° (pi/6); курсор чуть отклоняется от перпендикуляра 120°
      const wallRad = 3.1415926535 / 6.0;
      const anchor = Offset(100, 100);
      // Точка примерно под 122° на расстоянии 50 px
      const raw = Offset(100 - 26.5, 100 + 42.4);
      final res = snapScreenPointToOrthoAngles(
        anchorScreenPoint: anchor,
        rawScreenPoint: raw,
        referenceAngleRad: wallRad,
      );
      expect(res.snappedAngleDeg, 90);
    });

    test('Drift v33 сохраняет и восстанавливает additionalData (building_polygon + building_height_m)', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = SyncRepository(db);

      final rect = defaultBoilerBuildingFootprint(const LatLng(42.985, 47.505));
      final bh = BoilerHouseResponse(
        id: 101,
        address: 'Котельная №101 (3D)',
        latitude: 42.985,
        longitude: 47.505,
        siteNumber: '101',
        totalBoilersCount: 3,
        additionalData: {
          kBoilerBuildingPolygonKey: serializeBoilerBuildingPolygon(rect),
          kBoilerBuildingHeightMKey: 12.0,
        },
        createdAt: '2026-12-12T10:00:00Z',
        updatedAt: '2026-12-12T10:00:00Z',
      );

      await repo.upsertBoilerHouses([bh]);
      final list = await repo.watchAllBoilerHouses().first;
      expect(list.length, 1);
      final stored = list.first;
      expect(parseBoilerBuildingHeightM(stored.additionalData), 12.0);
      final parsedPoly = parseBoilerBuildingPolygon(stored.additionalData);
      expect(parsedPoly, isNotNull);
      expect(parsedPoly!.length, 4);
    });
  });

  group('3. Виджет-тесты: Boiler3DBuildingLayer, NetworkLegendPill, NetworkEditorOverlay и форма 3D-котельной', () {
    testWidgets('Boiler3DBuildingLayer рендерит кастомный и типовой 3D-контуры + живой черновик без ошибок', (tester) async {
      final customRect = defaultBoilerBuildingFootprint(const LatLng(42.9850, 47.5050));
      final bhCustom = BoilerHouseResponse(
        id: 1,
        address: 'Котельная №1',
        latitude: 42.9850,
        longitude: 47.5050,
        siteNumber: '1',
        additionalData: {
          kBoilerBuildingPolygonKey: serializeBoilerBuildingPolygon(customRect),
          kBoilerBuildingHeightMKey: 9.0,
        },
        createdAt: '2026-12-12T10:00:00Z',
      );
      final bhDefault = BoilerHouseResponse(
        id: 2,
        address: 'Котельная №2 (авария)',
        latitude: 42.9862,
        longitude: 47.5065,
        siteNumber: '2',
        createdAt: '2026-12-12T10:00:00Z',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 800,
              height: 600,
              child: FlutterMap(
                options: const MapOptions(
                  initialCenter: LatLng(42.9855, 47.5055),
                  initialZoom: 16.5,
                ),
                children: [
                  Boiler3DBuildingLayer(
                    boilerHouses: [bhCustom, bhDefault],
                    colorStatuses: const {1: 'normal', 2: 'full'},
                    hoveredBoilerHouseId: 1,
                    draftBuildingPoints: defaultBoilerBuildingFootprint(
                      const LatLng(42.9842, 47.5042),
                    ).take(3).toList(),
                    draftAimPoint: const LatLng(42.9843, 47.5040),
                    draftBuildingHeightM: 12.0,
                    isDrawingBuilding: true,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(Boiler3DBuildingLayer), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('NetworkLegendPill показывает режим «Подача / Обратка» с подсказкой о 3D-котельных', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topRight,
              child: NetworkLegendPill(
                mode: NetworkColorMode.supplyReturn,
                segmentsCount: 4,
                onModeChanged: (_) {},
              ),
            ),
          ),
        ),
      );

      expect(find.text('Подача / Обратка'), findsOneWidget);
      await tester.tap(find.text('Подача / Обратка'));
      await tester.pumpAndSettle();

      expect(find.text('Подача (прямая труба)'), findsOneWidget);
      expect(find.text('Обратка (обратная труба)'), findsOneWidget);
      expect(find.text('Котельные (3D-здания)'), findsOneWidget);
      expect(find.textContaining('Наведите на 3D-котельную'), findsOneWidget);
    });

    testWidgets('NetworkEditorOverlay (Mobile 375×812) без переполнений отображает вкладку «3D-котельная» и кнопки высоты', (tester) async {
      await tester.binding.setSurfaceSize(const Size(375, 812));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      double selectedHeight = 9.0;
      var finished = false;
      var autoDetectTapped = false;
      final pts = defaultBoilerBuildingFootprint(const LatLng(42.985, 47.505));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NetworkEditorOverlay(
              state: NetworkEditorState(
                isActive: true,
                tool: NetworkEditorTool.drawBoilerBuilding,
                aimMode: AimInputMode.directTap,
                draftBuildingPoints: pts,
                draftBuildingHeightM: selectedHeight,
              ),
              onExit: () {},
              onSelectTool: (_) {},
              onToggleAimMode: () {},
              onToggleHideSchematicLines: () {},
              onUndo: () {},
              onCancelChain: () {},
              onAddPointAtCrosshair: () {},
              onCommitJunctionAndSwitchPipe: () {},
              onFinishSegment: () {},
              onPlaceChamberAtCrosshair: () {},
              onCommitVertices: () {},
              onExecuteScissorsSplit: () {},
              onSelectBrush: (_) {},
              onToggleBrushPicker: () {},
              onSelectBuildingHeight: (h) => selectedHeight = h,
              onFinishBoilerBuilding: () => finished = true,
              onAutoDetectBuilding: () => autoDetectTapped = true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('editor_tool_3d_boiler_tab')), findsOneWidget);
      expect(find.byKey(const ValueKey('editor_auto_detect_3d_btn')), findsOneWidget);
      expect(find.byKey(const ValueKey('editor_3d_height_slider')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('editor_auto_detect_3d_btn')));
      expect(autoDetectTapped, isTrue);
      expect(find.byKey(const ValueKey('editor_3d_height_12')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('editor_3d_height_12')));
      expect(selectedHeight, 12.0);

      await tester.tap(find.byKey(const ValueKey('editor_finish_3d_boiler_btn')));
      expect(finished, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('BoilerHouseFormDialog отображает плашку прикреплённого 3D-контура', (tester) async {
      final rect = defaultBoilerBuildingFootprint(const LatLng(42.985, 47.505));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            usersProvider.overrideWithValue(const AsyncData([])),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: BoilerHouseFormDialog(
                position: const LatLng(42.985, 47.505),
                initialAdditionalData: {
                  kBoilerBuildingPolygonKey: serializeBoilerBuildingPolygon(rect),
                  kBoilerBuildingHeightMKey: 9.0,
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('boiler_form_3d_contour_banner')), findsOneWidget);
      expect(find.textContaining('3D-контур котельной: 4 углов'), findsOneWidget);
    });

    test('resolveHouseBuildingKind, computeHouse3DScreenGeometry (МКД vs Частный дом) и Drift v34', () async {
      final mkdRect = defaultBoilerBuildingFootprint(const LatLng(42.9850, 47.5050), widthM: 32, depthM: 14);
      final cottageRect = defaultBoilerBuildingFootprint(const LatLng(42.9860, 47.5060), widthM: 11, depthM: 9);

      final mkd = SavedLocationResponse(
        id: 501,
        name: 'ул. Ленина, д. 12',
        latitude: 42.9850,
        longitude: 47.5050,
        boilerHouseId: 1,
        floors: 5,
        rooms: 40,
        gisHouseKind: 'MKD',
        additionalData: {
          kBoilerBuildingPolygonKey: serializeBoilerBuildingPolygon(mkdRect),
          kBoilerBuildingHeightMKey: 15.0,
          kHouseBuildingKindKey: 'mkd',
        },
        createdAt: '2026-12-12T10:00:00Z',
      );
      final cottage = SavedLocationResponse(
        id: 502,
        name: 'ул. Садовая, д. 4',
        latitude: 42.9860,
        longitude: 47.5060,
        boilerHouseId: 1,
        floors: 1,
        rooms: 1,
        gisHouseKind: 'ZHD',
        additionalData: {
          kBoilerBuildingPolygonKey: serializeBoilerBuildingPolygon(cottageRect),
          kBoilerBuildingHeightMKey: 5.5,
          kHouseBuildingKindKey: 'private',
        },
        createdAt: '2026-12-12T10:00:00Z',
      );

      expect(resolveHouseBuildingKind(mkd), HouseBuildingKind.mkd);
      expect(resolveHouseBuildingKind(cottage), HouseBuildingKind.privateHouse);

      final cam = MapCamera(
        crs: const Epsg3857(),
        center: const LatLng(42.9855, 47.5055),
        zoom: 18.0,
        rotation: 0.0,
        nonRotatedSize: const math.Point<double>(800, 600),
      );
      final mkdGeom = computeHouse3DScreenGeometry(location: mkd, camera: cam);
      final cottageGeom = computeHouse3DScreenGeometry(location: cottage, camera: cam);
      expect(mkdGeom.hasRealFootprint, isTrue);
      expect(mkdGeom.ridgeLiftPx, 0.0);
      expect(cottageGeom.hasRealFootprint, isTrue);
      expect(cottageGeom.ridgeLiftPx, greaterThan(4.0));

      // Drift v34 сохраняет gisHouseKind и additionalData для домов
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = SyncRepository(db);
      await repo.upsertSavedLocations([mkd, cottage]);
      final stored = await repo.watchAllLocations().first;
      expect(stored.length, 2);
      final storedCottage = stored.firstWhere((l) => l.id == 502);
      expect(storedCottage.gisHouseKind, 'ZHD');
      expect(resolveHouseBuildingKind(storedCottage), HouseBuildingKind.privateHouse);
      expect(parseBoilerBuildingPolygon(storedCottage.additionalData)?.length, 4);
    });

    testWidgets('Boiler3DBuildingLayer и NetworkEditorOverlay рендерят 3D-котельные, МКД и частные дома без ошибок', (tester) async {
      await tester.binding.setSurfaceSize(const Size(375, 812));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final mkdRect = defaultBoilerBuildingFootprint(const LatLng(42.9850, 47.5050), widthM: 28, depthM: 12);
      final cottageRect = defaultBoilerBuildingFootprint(const LatLng(42.9858, 47.5058), widthM: 11, depthM: 9);

      final mkd = SavedLocationResponse(
        id: 601,
        name: 'ул. Мира, д. 5',
        latitude: 42.9850,
        longitude: 47.5050,
        boilerHouseId: 1,
        floors: 5,
        additionalData: {
          kBoilerBuildingPolygonKey: serializeBoilerBuildingPolygon(mkdRect),
          kBoilerBuildingHeightMKey: 15.0,
          kHouseBuildingKindKey: 'mkd',
        },
        createdAt: '2026-12-12T10:00:00Z',
      );
      final cottage = SavedLocationResponse(
        id: 602,
        name: 'ул. Дачная, д. 7',
        latitude: 42.9858,
        longitude: 47.5058,
        boilerHouseId: 1,
        floors: 1,
        gisHouseKind: 'ZHD',
        additionalData: {
          kBoilerBuildingPolygonKey: serializeBoilerBuildingPolygon(cottageRect),
          kBoilerBuildingHeightMKey: 5.5,
          kHouseBuildingKindKey: 'private',
        },
        createdAt: '2026-12-12T10:00:00Z',
      );

      var selectedKind = HouseBuildingKind.mkd;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                FlutterMap(
                  options: const MapOptions(
                    initialCenter: LatLng(42.9854, 47.5054),
                    initialZoom: 17.5,
                  ),
                  children: [
                    Boiler3DBuildingLayer(
                      boilerHouses: const [],
                      colorStatuses: const {},
                      houses: [mkd, cottage],
                      houseColorStatuses: const {601: 'normal', 602: 'partial'},
                      draftBuildingPoints: cottageRect,
                      draftBuildingHeightM: 5.5,
                      isDrawingBuilding: true,
                      isDrawingHouse: true,
                      draftHouseKind: HouseBuildingKind.privateHouse,
                    ),
                  ],
                ),
                NetworkEditorOverlay(
                  state: NetworkEditorState(
                    isActive: true,
                    tool: NetworkEditorTool.drawHouseBuilding,
                    aimMode: AimInputMode.directTap,
                    draftHouseKind: selectedKind,
                    draftBuildingPoints: cottageRect,
                    draftBuildingHeightM: 5.5,
                  ),
                  onExit: () {},
                  onSelectTool: (_) {},
                  onToggleAimMode: () {},
                  onToggleHideSchematicLines: () {},
                  onUndo: () {},
                  onCancelChain: () {},
                  onAddPointAtCrosshair: () {},
                  onCommitJunctionAndSwitchPipe: () {},
                  onFinishSegment: () {},
                  onPlaceChamberAtCrosshair: () {},
                  onCommitVertices: () {},
                  onExecuteScissorsSplit: () {},
                  onSelectBrush: (_) {},
                  onToggleBrushPicker: () {},
                  onSelectHouseKind: (k) => selectedKind = k,
                  onSelectBuildingHeight: (_) {},
                  onFinishBoilerBuilding: () {},
                  onAutoDetectBuilding: () {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byKey(const ValueKey('editor_tool_3d_house_tab')), findsOneWidget);
      expect(find.byKey(const ValueKey('editor_3d_house_kind_mkd')), findsOneWidget);
      expect(find.byKey(const ValueKey('editor_3d_house_kind_private')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('editor_3d_house_kind_private')));
      expect(selectedKind, HouseBuildingKind.privateHouse);
      expect(tester.takeException(), isNull);
    });
  });
}
