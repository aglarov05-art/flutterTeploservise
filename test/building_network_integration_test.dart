import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/boiler_house_models.dart';
import 'package:teploservice_flutter/models/heating_network_models.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/boiler_house_service.dart';
import 'package:teploservice_flutter/utils/heating_network_geometry.dart';
import 'package:teploservice_flutter/utils/heating_network_styles.dart';
import 'package:teploservice_flutter/widgets/heating_network/network_map_layers.dart';

const source = LatLng(43, 47);
const chamber = LatLng(43, 47.001);
const entry = LatLng(43.001, 47.001);
const ring = [
  LatLng(43.001, 47),
  LatLng(43.001, 47.002),
  LatLng(43.0013, 47.002),
  LatLng(43.0013, 47),
];
const created = '2026-11-01T00:00:00Z';
final house = SavedLocationResponse(
  id: 7,
  name: 'Дом УК',
  latitude: 43.00115,
  longitude: 47.001,
  createdAt: created,
);
final boiler = BoilerHouseResponse(
  id: 7,
  address: 'Котельная',
  latitude: 43,
  longitude: 47,
  createdAt: created,
);
final nodes = [
  const NetworkNodeModel(
    localUuid: 'a',
    nodeType: NetworkNodeType.boilerHouse,
    boilerHouseId: 7,
    latitude: 43,
    longitude: 47,
  ),
  const NetworkNodeModel(
    localUuid: 'b',
    nodeType: NetworkNodeType.heatChamber,
    latitude: 43,
    longitude: 47.001,
  ),
  const NetworkNodeModel(
    localUuid: 'c',
    nodeType: NetworkNodeType.buildingEntry,
    locationId: 7,
    latitude: 43.001,
    longitude: 47.001,
  ),
];
final segments = [
  const PipeSegmentModel(
    localUuid: 'ab',
    startNodeLocalUuid: 'a',
    endNodeLocalUuid: 'b',
    pipeCount: 2,
    coordinates: [source, chamber],
    layingMethod: LayingMethod.channel,
    calculatedLengthM: 81.3,
  ),
  const PipeSegmentModel(
    localUuid: 'cb',
    startNodeLocalUuid: 'c',
    endNodeLocalUuid: 'b',
    pipeCount: 2,
    coordinates: [entry, chamber],
    layingMethod: LayingMethod.tunnel,
    calculatedLengthM: 111,
    manualLengthM: 120,
  ),
];

void main() {
  test('Встречные звенья сходятся на повороте по направлению от котельной', () {
    final flow = segmentReversedByFlow(nodes: nodes, segments: segments);
    expect(flow, {'ab': false, 'cb': true});
    expect(
      segmentReversedByFlow(nodes: nodes.skip(1).toList(), segments: segments),
      isEmpty,
    );
    final lines = buildHeatingNetworkPolylines(
      nodes: nodes,
      segments: segments,
      currentZoom: 18,
      colorMode: NetworkColorMode.supplyReturn,
      brightness: Brightness.light,
    );
    expect(lines.length, 6);
    for (final box in lines.take(2)) {
      expect(box.strokeWidth, greaterThan(lines.last.strokeWidth + 8));
      expect(
        box.color.withValues(alpha: 1),
        HeatingNetworkPalette.channelBorder,
      );
    }
    expect(lines[2].points.last, lines[4].points.last);
    expect(lines[3].points.last, lines[5].points.last);
    expect(lines[2].points.last, isNot(lines[3].points.last));
  });

  test('Магнит притягивает к стене у дальнего угла, включая высокую крышу', () {
    Offset project(LatLng p) =>
        Offset((p.longitude - 47) * 100000, (43.0013 - p.latitude) * 100000);
    SnapTarget? snap(Offset point, {bool roof = false}) =>
        findSnapTargetAtScreenPoint(
          cursorScreenPoint: point,
          project: project,
          unproject: (_) => source,
          boilerHouses: const [],
          locations: [house],
          nodes: const [],
          housePolygons: {7: ring},
          roofLiftPx: roof ? 80 : 0,
          hitHouseId: roof ? 7 : null,
        );
    for (final hit in [
      snap(const Offset(216, 15)),
      snap(const Offset(192, 15)),
      snap(const Offset(192, -65), roof: true),
    ]) {
      expect(hit?.isWallEntry, isTrue);
      expect(hit?.location?.id, 7);
      expect(hit!.point.longitude, closeTo(47.002, 1e-8));
      expect(hit.point.latitude, closeTo(43.00115, 1e-8));
    }
    expect(snap(const Offset(221, 15)), isNull);
  });

  test(
    'На остром повороте внешняя фаска не даёт шипа, внутренняя не образует петлю',
    () {
      const points = [source, chamber, LatLng(43.0002, 47)];
      final outer = offsetPolylineMeters(points, -3);
      final inner = offsetPolylineMeters(points, 3);
      expect(outer.length, 4);
      for (final p in outer.sublist(1, 3)) {
        expect(haversineDistanceM(p, chamber), closeTo(3, .03));
      }
      expect(inner.length, 3);
      expect(inner[1].longitude, lessThan(chamber.longitude));
      expect(inner[1].longitude, greaterThan(source.longitude));
    },
  );

  test('Мягкая направляющая учитывает расстояние и направление фасада', () {
    Offset project(LatLng p) =>
        Offset((p.longitude - 47) * 1e5, (43 - p.latitude) * 1e5);
    OrthoSnapResult? guide(LatLng anchor) => snapToParallelWallOrSegment(
      anchor: anchor,
      cursor: project(anchor) + const Offset(100, 7),
      project: project,
      rings: [ring],
    );
    expect(guide(source), isNull);
    expect(
      guide(entry)!.snappedScreenPoint.dy,
      closeTo(project(entry).dy, 1e-6),
    );
  });

  test(
    'Офлайн в Drift контур, узел и начало трубы сохраняются одной правкой',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = SyncRepository(db);
      await repo.upsertSavedLocations([house]);
      for (final n in nodes) {
        await repo.upsertSingleServerNetworkNode(n);
      }
      await repo.upsertSingleServerPipeSegment(segments.last);
      await repo.applyBuildingFootprint(
        isHouse: true,
        id: 7,
        center: polygonCentroid(ring),
        additionalData: {
          kBoilerBuildingPolygonKey: serializeBoilerBuildingPolygon(ring),
        },
      );
      final moved = [
        for (final p in ring) LatLng(p.latitude + .0005, p.longitude + .0003),
      ];
      final data = {
        kBoilerBuildingPolygonKey: serializeBoilerBuildingPolygon(moved),
      };
      await repo.applyBuildingFootprint(
        isHouse: true,
        id: 7,
        center: polygonCentroid(moved),
        floors: 25,
        additionalData: data,
        offlineUpdate: {'additional_data': data},
      );
      await repo.upsertServerNetworkGraph(nodes, [segments.last]);
      await repo.upsertSingleServerNetworkNode(nodes.last);
      await repo.upsertSingleServerPipeSegment(segments.last);
      final saved = (await repo.watchAllLocations().first).single;
      expect(saved.floors, 25);
      expect(saved.latitude, closeTo(43.00165, 1e-8));
      final newNode = (await repo.getActiveNetworkNodes()).singleWhere(
        (n) => n.locationId == 7,
      );
      expect(newNode.latLng, const LatLng(43.0015, 47.0013));
      final pipe = (await repo.getActivePipeSegments()).single;
      expect(pipe.coordinates, [newNode.latLng, chamber]);
      expect(
        pipe.calculatedLengthM,
        calculatePolylineLengthM(pipe.coordinates),
      );
      expect(pipe.manualLengthM, 120);
      expect(
        (await repo.getPendingChanges()).single.entityType,
        'saved_location',
      );
      expect(
        relocatedBuildingEntry(
          entry: chamber,
          oldCenter: entry,
          oldRing: ring,
          newRing: moved,
        ),
        isNull,
      );
    },
  );

  test('Узел у старой метки за крышей не перехватывает ввод на фасаде', () {
    Offset project(LatLng p) =>
        Offset((p.longitude - 47) * 1e5, (43.0013 - p.latitude) * 1e5);
    final snap = findSnapTargetAtScreenPoint(
      cursorScreenPoint: const Offset(100, 15),
      project: project,
      unproject: (_) => source,
      nodes: [nodes.last],
      boilerHouses: const [],
      locations: [house],
      housePolygons: {7: ring},
      hitHouseId: 7,
    );
    expect(snap?.isWallEntry, isTrue);
    expect(minDistanceToGeoRingM(snap!.point, ring), closeTo(0, 1e-6));
    expect(
      snap.point.latitude,
      anyOf(closeTo(43.001, 1e-7), closeTo(43.0013, 1e-7)),
    );
  });

  test(
    'Ожидающая правка трубы принимает только подтверждённый переход версий',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = SyncRepository(db);
      const newer = '2026-11-01T00:01:00.112233Z';
      await repo.enqueueChange(
        entityType: 'heating_network_batch',
        actionType: 'update',
        payload: {
          'node_versions': {'c': created},
          'segment_versions': {'cb': created},
        },
      );
      await repo.acceptBuildingNetworkVersions({
        'nodes': [
          {'local_uuid': 'c', 'before': created, 'after': newer},
        ],
        'segments': [
          {
            'local_uuid': 'cb',
            'before': '2026-11-01T00:00:00.000001Z',
            'after': newer,
          },
        ],
      });
      final versions = await repo.networkBatchVersions(null);
      expect(versions.nodes, {'c': newer});
      expect(versions.segments, {'cb': created});
    },
  );

  test(
    'Ответ по котельной догружает конец трубы после WS и пропускает более свежий узел',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = SyncRepository(db);
      await repo.upsertBoilerHouses([boiler]);
      const after = '2026-11-01T00:01:00Z';
      const latest = '2026-11-01T00:02:00Z';
      const exit = LatLng(43, 47.0002);
      final boilerRing = [
        for (final p in ring) LatLng(p.latitude - .00115, p.longitude - .0018),
      ];
      final data = {
        kBoilerBuildingPolygonKey: serializeBoilerBuildingPolygon(boilerRing),
      };
      await repo.upsertSingleServerNetworkNode(
        nodes.first.copyWith(
          latitude: exit.latitude,
          longitude: exit.longitude,
          updatedAt: after,
        ),
      );
      await repo.upsertSingleServerNetworkNode(nodes[1]);
      await repo.upsertSingleServerPipeSegment(
        segments.first.copyWith(
          startNodeLocalUuid: 'b',
          endNodeLocalUuid: 'a',
          coordinates: [chamber, source],
          updatedAt: created,
        ),
      );
      Future<void> apply() => repo.applyBuildingFootprint(
        isHouse: false,
        id: 7,
        additionalData: data,
        center: polygonCentroid(boilerRing),
        updatedAt: after,
        networkVersions: {
          'nodes': [
            {
              'local_uuid': 'a',
              'latitude': exit.latitude,
              'longitude': exit.longitude,
              'after': after,
            },
          ],
          'segments': [
            {'local_uuid': 'ab', 'after': after},
          ],
        },
      );
      await apply();
      expect((await repo.getActivePipeSegments()).single.coordinates, [
        chamber,
        exit,
      ]);
      await repo.upsertSingleServerNetworkNode(
        nodes.first.copyWith(updatedAt: latest),
      );
      await apply();
      expect(
        (await repo.getActiveNetworkNodes())
            .firstWhere((n) => n.localUuid == 'a')
            .latLng,
        source,
      );
    },
  );

  test('Подбор OSM пропускает дом с неотправленной правкой', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = SyncRepository(db);
    await repo.enqueueChange(
      entityType: 'saved_location',
      entityId: 7,
      actionType: 'update',
      payload: {},
    );
    final dio = Dio();
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) => fail('Лишний запрос OSM'),
      ),
    );
    final results = await BoilerHouseService(dio, repo)
        .detectBuildingFootprintsBatch([
          const FootprintRequest(
            isHouse: true,
            id: 7,
            point: entry,
            address: 'Дом УК',
          ),
        ]);
    expect(results, isEmpty);
  });

  test(
    'Один запрос на дом и котельную с одинаковым ID, retry не фиксируется как отсутствие',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = SyncRepository(db);
      await repo.upsertBoilerHouses([boiler]);
      await repo.upsertSavedLocations([house]);
      final dio = Dio();
      var requests = 0;
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            requests++;
            expect(request.path, '/boiler-houses/building-footprints-batch');
            expect(request.method, 'POST');
            expect(request.data, hasLength(2));
            final poly = serializeBoilerBuildingPolygon(ring);
            handler.resolve(
              Response<List<dynamic>>(
                requestOptions: request,
                data: [
                  {'kind': 'boiler_house', 'id': 7, 'retry': true},
                  {
                    'kind': 'location',
                    'id': 7,
                    'found': true,
                    'polygon': poly,
                    'persisted': true,
                    'additional_data': {kBoilerBuildingPolygonKey: poly},
                  },
                ],
              ),
            );
          },
        ),
      );
      final result = await BoilerHouseService(dio, repo)
          .detectBuildingFootprintsBatch([
            const FootprintRequest(
              isHouse: false,
              id: 7,
              point: source,
              address: 'Котельная',
            ),
            FootprintRequest(
              isHouse: true,
              id: 7,
              point: polygonCentroid(ring),
              address: 'Дом УК',
            ),
          ]);
      expect(requests, 1);
      expect(result.keys, [(true, 7)]);
      expect(
        parseBoilerBuildingPolygon(
          (await repo.watchAllLocations().first).single.additionalData,
        ),
        ring,
      );
      expect(
        (await repo.watchAllBoilerHouses().first).single.additionalData,
        isNull,
      );
    },
  );
  test('При подходе к фасаду направляющая учитывает расстояние от курсора', () {
    Offset project(LatLng p) =>
        Offset((p.longitude - 47) * 1e5, (43 - p.latitude) * 1e5);
    const cursor = LatLng(43.00095, 47.00105);
    final guide = snapToParallelWallOrSegment(
      anchor: chamber,
      cursor: project(cursor),
      cursorPoint: cursor,
      project: project,
      rings: [ring],
    );
    expect(guide!.snappedScreenPoint.dx, closeTo(project(chamber).dx, 1e-6));
  });

  test(
    'После PUT котельной Drift получает точный выход и обе версии сети',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = SyncRepository(db);
      await repo.upsertBoilerHouses([boiler]);
      await repo.upsertServerNetworkGraph(
        [nodes.first.copyWith(updatedAt: created), nodes[1]],
        [segments.first.copyWith(updatedAt: created)],
      );
      const after = '2026-11-01T00:12:00.030006Z';
      const exit = LatLng(43, 47.0002);
      final polygon = [
        for (final p in ring) LatLng(p.latitude - .00115, p.longitude - .0018),
      ];
      final center = polygonCentroid(polygon);
      final data = {
        kBoilerBuildingPolygonKey: serializeBoilerBuildingPolygon(polygon),
      };
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            expect(request.path, '/boiler-houses/7');
            expect(request.method, 'PUT');
            expect(request.headers['If-Unmodified-Since'], created);
            expect(request.data, isNot(contains('management_company_id')));
            expect(request.data, isNot(contains('total_boilers_count')));
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: request,
                data: {
                  ...boiler.toJson(),
                  'latitude': center.latitude,
                  'longitude': center.longitude,
                  'management_company_id': 13,
                  'additional_data': data,
                  'updated_at': after,
                  'network_versions': {
                    'nodes': [
                      {
                        'local_uuid': 'a',
                        'latitude': exit.latitude,
                        'longitude': exit.longitude,
                        'before': created,
                        'after': after,
                      },
                    ],
                    'segments': [
                      {'local_uuid': 'ab', 'before': created, 'after': after},
                    ],
                  },
                },
              ),
            );
          },
        ),
      );
      final result = await BoilerHouseService(dio, repo).updateBoilerHouse(
        7,
        BoilerHouseUpdate(
          address: boiler.address,
          latitude: center.latitude,
          longitude: center.longitude,
          additionalData: data,
        ),
        ifUnmodifiedSince: created,
      );
      expect(result.managementCompanyId, '13');
      final segment = (await repo.getActivePipeSegments()).single;
      final node = (await repo.getActiveNetworkNodes()).firstWhere(
        (n) => n.localUuid == 'a',
      );
      expect(node.latLng, exit);
      expect(node.updatedAt, after);
      expect(segment.coordinates, [exit, chamber]);
      expect(segment.updatedAt, after);
    },
  );
}
