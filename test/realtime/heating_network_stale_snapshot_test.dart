import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/heating_network_models.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/heating_network_service.dart';
import 'package:teploservice_flutter/utils/heating_network_geometry.dart';

class _ControlledSyncRepository extends SyncRepository {
  _ControlledSyncRepository(super.db);

  Future<void> Function()? onAfterReconcileBatchSync;

  @override
  Future<void> reconcileBatchSyncResult(
    NetworkBatchSyncResult result, {
    Map<String, String?> sentNodes = const {},
    Map<String, String?> sentSegments = const {},
    List<String> deletedNodeUuids = const [],
    List<String> deletedSegmentUuids = const [],
  }) async {
    await super.reconcileBatchSyncResult(
      result,
      sentNodes: sentNodes,
      sentSegments: sentSegments,
      deletedNodeUuids: deletedNodeUuids,
      deletedSegmentUuids: deletedSegmentUuids,
    );
    await onAfterReconcileBatchSync?.call();
  }
}

Map<String, dynamic> _nodeJson(NetworkNodeModel node, int backendId, String updatedAt) => {
  'id': backendId,
  'local_uuid': node.localUuid,
  'node_type': node.nodeType.wire,
  'name': node.name,
  'boiler_house_id': node.boilerHouseId,
  'location_id': node.locationId,
  'latitude': node.latitude,
  'longitude': node.longitude,
  'created_at': node.createdAt ?? updatedAt,
  'updated_at': updatedAt,
};

Map<String, dynamic> _segmentJson(
  PipeSegmentModel segment, {
  required int backendId,
  required int startNodeId,
  required int endNodeId,
  required String updatedAt,
}) => {
  'id': backendId,
  'local_uuid': segment.localUuid,
  'boiler_house_id': segment.boilerHouseId,
  'start_node_id': startNodeId,
  'end_node_id': endNodeId,
  'start_node_local_uuid': segment.startNodeLocalUuid,
  'end_node_local_uuid': segment.endNodeLocalUuid,
  'name': segment.name,
  'coordinates': [
    for (final pt in segment.coordinates) [pt.latitude, pt.longitude],
  ],
  'calculated_length_m': segment.calculatedLengthM,
  'network_role': segment.networkRole.wire,
  'contour': segment.contour.wire,
  'pipe_count': segment.pipeCount,
  'dn_supply_mm': segment.dnSupplyMm,
  'material': segment.material?.wire,
  'insulation_type': segment.insulationType?.wire,
  'laying_method': segment.layingMethod.wire,
  'is_draft': segment.isDraft,
  'created_at': segment.createdAt ?? updatedAt,
  'updated_at': updatedAt,
};

void main() {
  const startNode = NetworkNodeModel(
    localUuid: 'uuid-bh-14a1',
    nodeType: NetworkNodeType.boilerHouse,
    name: 'Котельная Имама Шамиля, 14А/1',
    boilerHouseId: 14,
    latitude: 42.96800,
    longitude: 47.49800,
    createdAt: '2026-12-18T10:00:00Z',
    updatedAt: '2026-12-18T10:00:00Z',
  );
  const endNode = NetworkNodeModel(
    localUuid: 'uuid-house-14',
    nodeType: NetworkNodeType.buildingEntry,
    name: 'Ввод Имама Шамиля, 14',
    boilerHouseId: 14,
    locationId: 140,
    latitude: 42.96850,
    longitude: 47.49865,
    createdAt: '2026-12-18T10:00:00Z',
    updatedAt: '2026-12-18T10:00:00Z',
  );
  const fivePointCoords = [
    LatLng(42.96800, 47.49800),
    LatLng(42.96812, 47.49816),
    LatLng(42.96825, 47.49830),
    LatLng(42.96839, 47.49848),
    LatLng(42.96850, 47.49865),
  ];
  const initialTwoPointCoords = [
    LatLng(42.96800, 47.49800),
    LatLng(42.96850, 47.49865),
  ];

  late AppDatabase db;
  late _ControlledSyncRepository repo;
  late Dio dio;
  late HeatingNetworkService service;
  late FutureOr<Map<String, dynamic>> Function(RequestOptions request) reply;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = _ControlledSyncRepository(db);
    dio = Dio(BaseOptions(baseUrl: 'https://test.local/api/v1'))
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) async {
            final data = await reply(request);
            handler.resolve(
              Response<dynamic>(
                requestOptions: request,
                statusCode: 200,
                data: data,
              ),
            );
          },
        ),
      );
    service = HeatingNetworkService(dio, repo);
  });

  tearDown(() async {
    dio.close(force: true);
    await db.close();
  });

  test(
    'Запоздалый GET /heating-network/full без нового участка не удаляет его после batchSync',
    () async {
      final newSegment = PipeSegmentModel(
        localUuid: 'uuid-seg-38',
        boilerHouseId: 14,
        startNodeLocalUuid: startNode.localUuid,
        endNodeLocalUuid: endNode.localUuid,
        name: 'Участок №38',
        coordinates: fivePointCoords,
        calculatedLengthM: calculatePolylineLengthM(fivePointCoords),
        pipeCount: 2,
        dnSupplyMm: 150,
        material: PipeMaterial.steelWelded,
        insulationType: InsulationType.ppuPe,
        layingMethod: LayingMethod.channelless,
        isDraft: false,
      );

      final firstGetStarted = Completer<void>();
      final releaseFirstGet = Completer<void>();
      var getCalls = 0;

      final syncedNodesJson = [
        _nodeJson(startNode, 101, '2026-12-18T10:05:00Z'),
        _nodeJson(endNode, 102, '2026-12-18T10:05:00Z'),
      ];
      final syncedSegmentJson = _segmentJson(
        newSegment,
        backendId: 38,
        startNodeId: 101,
        endNodeId: 102,
        updatedAt: '2026-12-18T10:05:00Z',
      );

      reply = (request) async {
        if (request.method == 'GET' && request.path == '/heating-network/full') {
          final call = ++getCalls;
          if (call == 1) {
            firstGetStarted.complete();
            await releaseFirstGet.future;
            // Старый снимок, собранный до POST /batch-sync (участка №38 ещё нет)
            return {'nodes': const [], 'segments': const []};
          }
          // Свежий снимок после POST /batch-sync
          return {
            'nodes': syncedNodesJson,
            'segments': [syncedSegmentJson],
          };
        }
        if (request.method == 'POST' && request.path == '/heating-network/batch-sync') {
          return {
            'node_id_map': {
              startNode.localUuid: 101,
              endNode.localUuid: 102,
            },
            'segment_id_map': {newSegment.localUuid: 38},
            'nodes': syncedNodesJson,
            'segments': [syncedSegmentJson],
            'deleted_node_ids': const [],
            'deleted_segment_ids': const [],
          };
        }
        throw StateError('Unexpected request: ${request.method} ${request.path}');
      };

      // 1. Запускаем GET /heating-network/full и задерживаем его ответ
      final staleFetch = service.fetchFullNetwork();
      await firstGetStarted.future.timeout(const Duration(seconds: 3));

      // 2. Сохраняем новый 2-трубный участок локально (syncStatus = 'pending')
      await repo.saveLocalNetworkMutation(
        upsertNodes: [startNode, endNode],
        upsertSegments: [newSegment],
      );
      final pending = await repo.getPendingHeatingNetworkChanges();

      // 3. Отпускаем старый GET ровно после записи reconcileBatchSyncResult в Drift,
      // но до завершения batchSync().
      repo.onAfterReconcileBatchSync = () async {
        final storedAfterReconcile = await repo.getActivePipeSegments();
        expect(storedAfterReconcile, hasLength(1));
        expect(storedAfterReconcile.single.syncStatus, 'synced');
        expect(storedAfterReconcile.single.backendId, 38);
        releaseFirstGet.complete();
        await staleFetch.timeout(const Duration(seconds: 3));
      };

      await service.batchSync(
        nodes: pending.pendingNodes,
        segments: pending.pendingSegments,
      );

      final snapshot = await staleFetch;
      final storedSegments = await repo.getActivePipeSegments();
      expect(storedSegments, hasLength(1));
      expect(storedSegments.single.backendId, 38);
      expect(storedSegments.single.localUuid, newSegment.localUuid);
      expect(storedSegments.single.pipeCount, 2);
      expect(storedSegments.single.coordinates, fivePointCoords);
      expect(storedSegments.single.syncStatus, 'synced');

      final storedNodes = await repo.getActiveNetworkNodes();
      expect(storedNodes, hasLength(2));
      expect(storedNodes.map((n) => n.backendId).toSet(), {101, 102});

      expect(getCalls, 2);
      expect(snapshot.segments, hasLength(1));
      expect(snapshot.segments.single.backendId, 38);
    },
  );

  test(
    'Запоздалый GET /heating-network/full не откатывает обновлённую геометрию существующего участка',
    () async {
      final originalSegment = PipeSegmentModel(
        localUuid: 'uuid-seg-38',
        backendId: 38,
        boilerHouseId: 14,
        startNodeId: 101,
        endNodeId: 102,
        startNodeLocalUuid: startNode.localUuid,
        endNodeLocalUuid: endNode.localUuid,
        name: 'Участок №38',
        coordinates: initialTwoPointCoords,
        calculatedLengthM: calculatePolylineLengthM(initialTwoPointCoords),
        pipeCount: 2,
        dnSupplyMm: 150,
        material: PipeMaterial.steelWelded,
        insulationType: InsulationType.ppuPe,
        layingMethod: LayingMethod.channelless,
        isDraft: false,
        createdAt: '2026-12-18T10:00:00Z',
        updatedAt: '2026-12-18T10:00:00Z',
      );
      await repo.upsertServerNetworkGraph(
        [
          startNode.copyWith(backendId: 101),
          endNode.copyWith(backendId: 102),
        ],
        [originalSegment],
        reconcileMissing: true,
      );

      final editedSegment = originalSegment.copyWith(
        coordinates: fivePointCoords,
        calculatedLengthM: calculatePolylineLengthM(fivePointCoords),
      );

      final firstGetStarted = Completer<void>();
      final releaseFirstGet = Completer<void>();
      var getCalls = 0;

      final nodesJson = [
        _nodeJson(startNode, 101, '2026-12-18T10:00:00Z'),
        _nodeJson(endNode, 102, '2026-12-18T10:00:00Z'),
      ];
      final oldSegmentJson = _segmentJson(
        originalSegment,
        backendId: 38,
        startNodeId: 101,
        endNodeId: 102,
        updatedAt: '2026-12-18T10:00:00Z',
      );
      final updatedSegmentJson = _segmentJson(
        editedSegment,
        backendId: 38,
        startNodeId: 101,
        endNodeId: 102,
        updatedAt: '2026-12-18T10:10:00Z',
      );

      reply = (request) async {
        if (request.method == 'GET' && request.path == '/heating-network/full') {
          final call = ++getCalls;
          if (call == 1) {
            firstGetStarted.complete();
            await releaseFirstGet.future;
            // Устаревший снимок со старой 2-точечной геометрией
            return {
              'nodes': nodesJson,
              'segments': [oldSegmentJson],
            };
          }
          // Свежий снимок с новой 5-точечной геометрией
          return {
            'nodes': nodesJson,
            'segments': [updatedSegmentJson],
          };
        }
        if (request.method == 'POST' && request.path == '/heating-network/batch-sync') {
          return {
            'node_id_map': const <String, int>{},
            'segment_id_map': {editedSegment.localUuid: 38},
            'nodes': const [],
            'segments': [updatedSegmentJson],
            'deleted_node_ids': const [],
            'deleted_segment_ids': const [],
          };
        }
        throw StateError('Unexpected request: ${request.method} ${request.path}');
      };

      final staleFetch = service.fetchFullNetwork();
      await firstGetStarted.future.timeout(const Duration(seconds: 3));

      await repo.saveLocalNetworkMutation(
        upsertSegments: [editedSegment],
        expectedSegment: originalSegment,
      );
      final pending = await repo.getPendingHeatingNetworkChanges();

      repo.onAfterReconcileBatchSync = () async {
        releaseFirstGet.complete();
        await staleFetch.timeout(const Duration(seconds: 3));
      };

      await service.batchSync(segments: pending.pendingSegments);

      final snapshot = await staleFetch;
      final stored = (await repo.getActivePipeSegments()).single;
      expect(stored.coordinates, fivePointCoords);
      expect(stored.coordinates.length, 5);
      expect(stored.updatedAt, '2026-12-18T10:10:00Z');

      expect(getCalls, 2);
      expect(snapshot.segments.single.coordinates, fivePointCoords);
    },
  );

  test(
    'Запоздалый GET /heating-network/full?boiler_house_id=... не откатывает геометрию после batchSync',
    () async {
      final originalSegment = PipeSegmentModel(
        localUuid: 'uuid-seg-38',
        backendId: 38,
        boilerHouseId: 14,
        startNodeId: 101,
        endNodeId: 102,
        startNodeLocalUuid: startNode.localUuid,
        endNodeLocalUuid: endNode.localUuid,
        name: 'Участок №38',
        coordinates: initialTwoPointCoords,
        calculatedLengthM: calculatePolylineLengthM(initialTwoPointCoords),
        pipeCount: 2,
        dnSupplyMm: 150,
        material: PipeMaterial.steelWelded,
        insulationType: InsulationType.ppuPe,
        isDraft: false,
        createdAt: '2026-12-18T10:00:00Z',
        updatedAt: '2026-12-18T10:00:00Z',
      );
      await repo.upsertServerNetworkGraph(
        [
          startNode.copyWith(backendId: 101),
          endNode.copyWith(backendId: 102),
        ],
        [originalSegment],
        reconcileMissing: true,
      );

      final editedSegment = originalSegment.copyWith(
        coordinates: fivePointCoords,
        calculatedLengthM: calculatePolylineLengthM(fivePointCoords),
      );

      final firstGetStarted = Completer<void>();
      final releaseFirstGet = Completer<void>();
      var getCalls = 0;

      final nodesJson = [
        _nodeJson(startNode, 101, '2026-12-18T10:00:00Z'),
        _nodeJson(endNode, 102, '2026-12-18T10:00:00Z'),
      ];
      final oldSegmentJson = _segmentJson(
        originalSegment,
        backendId: 38,
        startNodeId: 101,
        endNodeId: 102,
        updatedAt: '2026-12-18T10:00:00Z',
      );
      final updatedSegmentJson = _segmentJson(
        editedSegment,
        backendId: 38,
        startNodeId: 101,
        endNodeId: 102,
        updatedAt: '2026-12-18T10:10:00Z',
      );

      reply = (request) async {
        if (request.method == 'GET' && request.path == '/heating-network/full') {
          final call = ++getCalls;
          if (call == 1) {
            firstGetStarted.complete();
            await releaseFirstGet.future;
            return {
              'nodes': nodesJson,
              'segments': [oldSegmentJson],
            };
          }
          return {
            'nodes': nodesJson,
            'segments': [updatedSegmentJson],
          };
        }
        if (request.method == 'POST' && request.path == '/heating-network/batch-sync') {
          return {
            'node_id_map': const <String, int>{},
            'segment_id_map': {editedSegment.localUuid: 38},
            'nodes': const [],
            'segments': [updatedSegmentJson],
            'deleted_node_ids': const [],
            'deleted_segment_ids': const [],
          };
        }
        throw StateError('Unexpected request: ${request.method} ${request.path}');
      };

      // Отдельная выборка по котельной создаёт свой SnapshotLoader —
      // её отменяет именно invalidateSnapshot('heating_network') в SyncRepository.
      final filteredFetch = service.fetchFullNetwork(boilerHouseId: 14);
      await firstGetStarted.future.timeout(const Duration(seconds: 3));

      await repo.saveLocalNetworkMutation(
        upsertSegments: [editedSegment],
        expectedSegment: originalSegment,
      );
      final pending = await repo.getPendingHeatingNetworkChanges();
      await service.batchSync(segments: pending.pendingSegments);

      releaseFirstGet.complete();
      final snapshot = await filteredFetch.timeout(const Duration(seconds: 3));
      final stored = (await repo.getActivePipeSegments()).single;
      expect(stored.coordinates, fivePointCoords);

      expect(getCalls, 2);
      expect(snapshot.segments.single.coordinates, fivePointCoords);
    },
  );

  test(
    'Реальное удаление участка из свежего полного снимка по-прежнему применяется',
    () async {
      final segment = PipeSegmentModel(
        localUuid: 'uuid-seg-38',
        boilerHouseId: 14,
        startNodeLocalUuid: startNode.localUuid,
        endNodeLocalUuid: endNode.localUuid,
        name: 'Участок №38',
        coordinates: fivePointCoords,
        calculatedLengthM: calculatePolylineLengthM(fivePointCoords),
        pipeCount: 2,
        dnSupplyMm: 150,
        material: PipeMaterial.steelWelded,
        insulationType: InsulationType.ppuPe,
        isDraft: false,
      );
      final syncedNodesJson = [
        _nodeJson(startNode, 101, '2026-12-18T10:05:00Z'),
        _nodeJson(endNode, 102, '2026-12-18T10:05:00Z'),
      ];
      final syncedSegmentJson = _segmentJson(
        segment,
        backendId: 38,
        startNodeId: 101,
        endNodeId: 102,
        updatedAt: '2026-12-18T10:05:00Z',
      );
      var getCalls = 0;
      var serverHasSegment = true;

      reply = (request) {
        if (request.method == 'POST' && request.path == '/heating-network/batch-sync') {
          return {
            'node_id_map': {
              startNode.localUuid: 101,
              endNode.localUuid: 102,
            },
            'segment_id_map': {segment.localUuid: 38},
            'nodes': syncedNodesJson,
            'segments': [syncedSegmentJson],
            'deleted_node_ids': const [],
            'deleted_segment_ids': const [],
          };
        }
        if (request.method == 'GET' && request.path == '/heating-network/full') {
          getCalls++;
          return {
            'nodes': syncedNodesJson,
            'segments': serverHasSegment ? [syncedSegmentJson] : const [],
          };
        }
        throw StateError('Unexpected request: ${request.method} ${request.path}');
      };

      // Прогреваем кэш загрузчика первым полным снимком
      await repo.saveLocalNetworkMutation(
        upsertNodes: [startNode, endNode],
        upsertSegments: [segment],
      );
      final pending = await repo.getPendingHeatingNetworkChanges();
      await service.batchSync(
        nodes: pending.pendingNodes,
        segments: pending.pendingSegments,
      );
      expect(await repo.getActivePipeSegments(), hasLength(1));

      // Первый свежий GET подтверждает участок
      await service.fetchFullNetwork();
      expect(getCalls, 1);
      expect(await repo.getActivePipeSegments(), hasLength(1));

      // Участок реально удалили на сервере; следующий свежий полный снимок должен удалить его из Drift
      serverHasSegment = false;
      final afterDelete = await service.fetchFullNetwork(forceRefresh: true);
      expect(getCalls, 2);
      expect(afterDelete.segments, isEmpty);
      expect(await repo.getActivePipeSegments(), isEmpty);
      expect(await repo.getActiveNetworkNodes(), hasLength(2));
    },
  );
}
