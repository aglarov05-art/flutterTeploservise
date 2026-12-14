import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/heating_network_models.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/heating_network_service.dart';
import '../offline/fake_adapter.dart';

void main() {
  const base = '2026-12-13T12:00:00.123456Z';
  const fresh = '2026-12-13T12:01:01Z';
  const node = NetworkNodeModel(
    localUuid: 'n',
    backendId: 1,
    nodeType: NetworkNodeType.heatChamber,
    latitude: 1,
    longitude: 2,
    updatedAt: base,
  );
  const segment = PipeSegmentModel(
    localUuid: 's',
    backendId: 2,
    startNodeLocalUuid: 'n',
    endNodeLocalUuid: 'b',
    coordinates: [LatLng(1, 2), LatLng(2, 2)],
    calculatedLengthM: 100,
    updatedAt: base,
  );
  late AppDatabase db;
  late SyncRepository repo;
  late FakeAdapter server;
  late HeatingNetworkService service;
  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = SyncRepository(db);
    await repo.upsertServerNetworkGraph([node], [segment]);
    server = FakeAdapter();
    server.on(
      'POST',
      '/api/v1/heating-network/batch-sync',
      (_) => const FakeReply(200, {}),
    );
    service = HeatingNetworkService(fakeDio(server), repo);
  });
  tearDown(() => db.close());

  test(
    'Сдвиг узла, повторная правка и удаление используют исходные версии',
    () async {
      await repo.saveLocalNetworkMutation(
        upsertNodes: [node.copyWith(latitude: 1.1)],
        expectedNode: node,
      );
      await repo.saveLocalNetworkMutation(
        upsertSegments: [segment.copyWith(name: 'вторая')],
        upsertNodes: [
          const NetworkNodeModel(
            localUuid: 'new',
            nodeType: NetworkNodeType.heatChamber,
            latitude: 1,
            longitude: 3,
          ),
        ],
      );
      final pending = await repo.getPendingHeatingNetworkChanges();
      await service.batchSync(
        nodes: pending.pendingNodes,
        segments: pending.pendingSegments,
      );
      final sent = server.requests.last.data as Map;
      expect(sent['segments'].single['if_unmodified_since'], base);
      final nodes = sent['nodes'] as List;
      expect(
        nodes
            .where((n) => n['local_uuid'] == 'n')
            .single['if_unmodified_since'],
        base,
      );
      expect(
        nodes
            .where((n) => n['local_uuid'] == 'new')
            .single
            .containsKey('if_unmodified_since'),
        isFalse,
      );
      await repo.saveLocalNetworkMutation(
        deleteSegmentUuids: ['s'],
        deleteNodeUuids: ['n'],
      );
      await service.batchSync(
        deletedNodeUuids: ['n'],
        deletedSegmentUuids: ['s'],
      );
      final deleted = server.requests.last.data as Map;
      expect(deleted['deleted_node_versions'], {'n': base});
      expect(deleted['deleted_segment_versions'], {'s': base});
    },
  );

  test(
    'Устаревшая геометрия не перезаписывает актуальную, Z и +00:00 равны',
    () async {
      await expectLater(
        repo.saveLocalNetworkMutation(
          expectedSegment: segment.copyWith(updatedAt: fresh),
          deleteSegmentUuids: ['s'],
        ),
        throwsStateError,
      );
      await expectLater(
        repo.saveLocalNetworkMutation(
          expectedNode: node.copyWith(updatedAt: fresh),
          deleteNodeUuids: ['n'],
        ),
        throwsStateError,
      );
      expect(await repo.getPendingChanges(), isEmpty);
      await repo.saveLocalNetworkMutation(
        expectedSegment: segment.copyWith(
          updatedAt: base.replaceFirst('Z', '+00:00'),
        ),
        deleteSegmentUuids: ['s'],
      );
      expect(await repo.activeSegment('s'), isNull);
      await expectLater(
        repo.saveLocalNetworkMutation(
          expectedSegment: segment,
          upsertSegments: [segment],
        ),
        throwsStateError,
      );
    },
  );

  test(
    'Ответ на первую правку не затирает следующую и переносит её версию',
    () async {
      await repo.saveLocalNetworkMutation(
        upsertSegments: [segment.copyWith(name: 'первая')],
      );
      final previous = (await repo.activeSegment('s'))!;
      await repo.updatePendingStatus(
        (await repo.getPendingChanges()).single.id,
        'syncing',
      );
      await repo.saveLocalNetworkMutation(
        upsertSegments: [previous.copyWith(name: 'вторая')],
      );
      await repo.reconcileBatchSyncResult(
        NetworkBatchSyncResult(
          nodeIdMap: {},
          segmentIdMap: {'s': 2},
          nodes: [],
          segments: [previous.copyWith(updatedAt: fresh)],
          deletedNodeIds: [],
          deletedSegmentIds: [],
        ),
        sentSegments: {'s': previous.updatedAt},
      );
      final latest = (await repo.activeSegment('s'))!;
      expect(latest.name, 'вторая');
      expect(latest.syncStatus, 'pending');
      final next = SyncRepository.decodePayload(
        (await repo.getPendingChanges()).single,
      );
      expect(next['segment_versions'], {'s': fresh});
    },
  );
}
