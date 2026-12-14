import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:teploservice_flutter/models/boiler_house_models.dart';
import 'package:teploservice_flutter/models/heating_network_models.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/utils/heating_network_geometry.dart';
import 'package:teploservice_flutter/utils/heating_network_styles.dart';
import 'package:teploservice_flutter/widgets/boiler_house/boiler_3d_map_layer.dart';
import 'package:teploservice_flutter/widgets/heating_network/network_map_layers.dart';

void main() {
  testWidgets('Карта 3D и двухтрубный канал. Выбор после поворота, масштаба и сдвига', (
    tester,
  ) async {
    const center = LatLng(42.985, 47.505);
    const site = LatLng(42.985, 47.5046);
    const home = LatLng(42.985, 47.5054);
    const created = '2026-12-12T10:00:00Z';
    Map<String, dynamic> footprint(LatLng point) => {
      kBoilerBuildingPolygonKey: serializeBoilerBuildingPolygon(
        defaultBoilerBuildingFootprint(point, widthM: 24, depthM: 14),
      ),
      kBoilerBuildingHeightMKey: 12,
    };

    final station = BoilerHouseResponse(
      id: 1,
      address: 'Котельная',
      latitude: site.latitude,
      longitude: site.longitude,
      createdAt: created,
      additionalData: footprint(site),
    );
    final house = SavedLocationResponse(
      id: 2,
      name: 'Дом УК',
      floors: 4,
      latitude: home.latitude,
      longitude: home.longitude,
      createdAt: created,
      additionalData: footprint(home),
    );
    const nodes = [
      NetworkNodeModel(
        localUuid: 'a',
        nodeType: NetworkNodeType.boilerHouse,
        latitude: 42.985,
        longitude: 47.50475,
        boilerHouseId: 1,
      ),
      NetworkNodeModel(
        localUuid: 'b',
        nodeType: NetworkNodeType.buildingEntry,
        latitude: 42.985,
        longitude: 47.50525,
        locationId: 2,
      ),
    ];
    final segments = [
      PipeSegmentModel(
        localUuid: 'ab',
        startNodeLocalUuid: 'b',
        endNodeLocalUuid: 'a',
        coordinates: [nodes.last.latLng, nodes.first.latLng],
        calculatedLengthM: 41,
        layingMethod: LayingMethod.channel,
        dnSupplyMm: 150,
      ),
    ];
    final flow = segmentReversedByFlow(nodes: nodes, segments: segments);
    expect(flow['ab'], isTrue);
    final map = MapController();
    addTearDown(map.dispose);
    final key = GlobalKey<Boiler3DBuildingLayerState>();
    Building3DHit? selected;
    const mode = NetworkColorMode.supplyReturn;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, refresh) => FlutterMap(
              mapController: map,
              options: MapOptions(
                initialCenter: center,
                initialZoom: 13,
                onTap: (tap, _) =>
                    refresh(() => selected = key.currentState!.hitTestBuilding(tap.relative!)),
              ),
              children: [
                Builder(
                  builder: (context) => PolylineLayer(
                    polylines: buildHeatingNetworkPolylines(
                      segments: segments,
                      nodes: nodes,
                      flowDirections: flow,
                      colorMode: mode,
                      brightness: Brightness.light,
                      currentZoom: MapCamera.of(context).zoom,
                    ),
                  ),
                ),
                PipeSegmentLabelsLayer(segments: segments, colorMode: mode, flowDirections: flow),
                Boiler3DBuildingLayer(
                  key: key,
                  boilerHouses: [station],
                  houses: [house],
                  colorStatuses: const {},
                  selectedHouseId: selected?.house?.id,
                  selectedBoilerHouseId: selected?.boilerHouse?.id,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    Future<void> tap(Offset point) async {
      await tester.tapAt(point);
      // FlutterMap ждёт второе нажатие 250 мс до подтверждения одиночного.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
    }

    for (final (zoom, angle) in [(13.0, 20.0), (16.0, 37.0), (19.0, 72.0)]) {
      map.moveAndRotate(center, zoom, angle);
      await tester.pumpAndSettle();
      expect(map.camera.rotation, closeTo(angle, .001));
      expect(map.camera.zoom, zoom);
      final lines = tester.widget<PolylineLayer>(find.bySubtype<PolylineLayer>()).polylines;
      expect(lines, hasLength(3)); // короб канала и две трубы
      expect(lines.first.strokeWidth, greaterThan(lines.last.strokeWidth));
      final roof = computeHouse3DScreenGeometry(location: house, camera: map.camera).roofCenter;
      expect(key.currentState!.hitTestBuilding(roof)?.house, same(house), reason: 'zoom $zoom');
      await tap(roof);
      expect(key.currentState!.widget.selectedHouseId, house.id);
      expect(selected?.onRoof, isTrue);

      final viewport = map.camera.nonRotatedSize;
      map.move(map.camera.offsetToCrs(Offset(viewport.x / 2 + 150, viewport.y / 2)), zoom);
      await tester.pumpAndSettle();
      final moved = computeHouse3DScreenGeometry(
        location: house,
        camera: map.camera,
        liftPx: 2.2,
      ).roofCenter;
      expect((moved - roof).distance, greaterThan(140));
      expect(key.currentState!.hitTestBuilding(roof)?.house, isNull);
      expect(key.currentState!.hitTestBuilding(moved)?.house, same(house));
      await tap(const Offset(30, 30));
      expect(selected, isNull);
      if (zoom >= 16) {
        await tap(
          computeBoiler3DScreenGeometry(boilerHouse: station, camera: map.camera).roofCenter,
        );
        expect(key.currentState!.widget.selectedBoilerHouseId, station.id);
      }
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
