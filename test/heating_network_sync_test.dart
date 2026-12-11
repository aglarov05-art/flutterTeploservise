import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/heating_network_models.dart';
import 'package:teploservice_flutter/providers/map_providers.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/sync_worker.dart';
import 'package:teploservice_flutter/utils/heating_network_geometry.dart';

void main() {
  late AppDatabase db;
  late SyncRepository repo;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = SyncRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  group('Phase 3: Heating Network Drift v25 & Offline-First Sync', () {
    test('таблицы и индексы теплосети созданы в Drift v25', () async {
      final tables = (await db
              .customSelect("SELECT name FROM sqlite_master WHERE type = 'table'")
              .get())
          .map((r) => r.read<String>('name'))
          .toSet();
      expect(
        tables,
        containsAll(['network_nodes', 'pipe_segments', 'heating_network_photos_local']),
      );

      final indices = (await db
              .customSelect("SELECT name FROM sqlite_master WHERE type = 'index'")
              .get())
          .map((r) => r.read<String>('name'))
          .toSet();
      expect(
        indices,
        containsAll([
          'network_nodes_backend_id',
          'pipe_segments_backend_id',
          'pipe_segments_nodes',
          'hn_photos_target',
        ]),
      );
    });

    test('офлайн-создание графа, коалесинг batch-задачи, защита от перезаписи и reconcile', () async {
      const nBh = NetworkNodeModel(
        localUuid: 'uuid-bh-1',
        nodeType: NetworkNodeType.boilerHouse,
        name: 'Котельная №1',
        boilerHouseId: 10,
        latitude: 42.9800,
        longitude: 47.5000,
      );
      const nTk = NetworkNodeModel(
        localUuid: 'uuid-tk-1',
        nodeType: NetworkNodeType.heatChamber,
        name: 'ТК-1',
        boilerHouseId: 10,
        latitude: 42.9810,
        longitude: 47.5000,
      );
      const nHouse = NetworkNodeModel(
        localUuid: 'uuid-house-1',
        nodeType: NetworkNodeType.buildingEntry,
        name: 'Ввод ул. Ленина, 5',
        boilerHouseId: 10,
        locationId: 501,
        latitude: 42.9820,
        longitude: 47.5000,
      );

      final seg1 = PipeSegmentModel(
        localUuid: 'uuid-seg-1',
        boilerHouseId: 10,
        startNodeLocalUuid: nBh.localUuid,
        endNodeLocalUuid: nTk.localUuid,
        name: 'Котельная №1 → ТК-1',
        coordinates: const [LatLng(42.9800, 47.5000), LatLng(42.9810, 47.5000)],
        calculatedLengthM: calculatePolylineLengthM(
          const [LatLng(42.9800, 47.5000), LatLng(42.9810, 47.5000)],
        ),
        networkRole: NetworkRole.trunk,
        pipeCount: 2,
        dnSupplyMm: 200,
        material: PipeMaterial.steelWelded,
        insulationType: InsulationType.ppuPe,
      );
      final seg2 = PipeSegmentModel(
        localUuid: 'uuid-seg-2',
        boilerHouseId: 10,
        startNodeLocalUuid: nTk.localUuid,
        endNodeLocalUuid: nHouse.localUuid,
        name: 'ТК-1 → Дом 501',
        coordinates: const [LatLng(42.9810, 47.5000), LatLng(42.9820, 47.5000)],
        calculatedLengthM: calculatePolylineLengthM(
          const [LatLng(42.9810, 47.5000), LatLng(42.9820, 47.5000)],
        ),
        networkRole: NetworkRole.branch,
        pipeCount: 2,
        dnSupplyMm: 100,
        material: PipeMaterial.steelWelded,
        insulationType: InsulationType.mineralWool,
      );

      // Optimistic UI: мгновенная запись в Drift + постановка в PendingChanges
      await repo.saveLocalNetworkMutation(
        upsertNodes: [nBh, nTk, nHouse],
        upsertSegments: [seg1, seg2],
      );
      // Повторная мутация коалесируется в ту же одну задачу heating_network_batch
      await repo.saveLocalNetworkMutation(
        upsertSegments: [seg2.copyWith(installYear: 1995)],
      );

      final pendingTasks = await repo.getPendingChanges();
      final netTasks =
          pendingTasks.where((c) => c.entityType == 'heating_network_batch').toList();
      expect(netTasks.length, 1);

      final activeNodes = await repo.getActiveNetworkNodes();
      final activeSegs = await repo.getActivePipeSegments();
      expect(activeNodes.length, 3);
      expect(activeSegs.length, 2);
      expect(activeSegs.every((s) => s.isPendingSync), isTrue);

      // Дом 501 уже считается подключённым к графу (старая прямая линия скроется)
      final connected = MapData.computeConnectedLocationIds(activeNodes, activeSegs);
      expect(connected, contains(501));

      // Серверная выгрузка НЕ должна затирать локальные pending-правки
      await repo.upsertServerNetworkGraph(
        [nTk.copyWith(backendId: 99, name: 'Серверное старое имя')],
        const [],
      );
      final tkAfterServer =
          (await repo.getActiveNetworkNodes()).firstWhere((n) => n.localUuid == nTk.localUuid);
      expect(tkAfterServer.name, 'ТК-1');
      expect(tkAfterServer.isPendingSync, isTrue);

      // Очередь офлайн-фото привязана к localUuid до получения серверного ID
      final localPhotoId = await repo.queueNetworkPhotoUpload(
        targetType: 'pipe_segment',
        targetLocalUuid: seg2.localUuid,
        bytes: Uint8List.fromList([1, 2, 3, 4]),
        fileName: 'shurf.jpg',
        caption: 'Шурф №2',
      );
      expect(localPhotoId, greaterThan(0));

      // Reconcile после ответа POST /heating-network/batch-sync
      final batchResult = NetworkBatchSyncResult(
        nodeIdMap: {
          nBh.localUuid: 101,
          nTk.localUuid: 102,
          nHouse.localUuid: 103,
        },
        segmentIdMap: {
          seg1.localUuid: 201,
          seg2.localUuid: 202,
        },
        nodes: [
          nBh.copyWith(backendId: 101, syncStatus: 'synced'),
          nTk.copyWith(backendId: 102, syncStatus: 'synced'),
          nHouse.copyWith(backendId: 103, syncStatus: 'synced'),
        ],
        segments: [
          seg1.copyWith(backendId: 201, startNodeId: 101, endNodeId: 102, syncStatus: 'synced'),
          seg2.copyWith(
            backendId: 202,
            startNodeId: 102,
            endNodeId: 103,
            installYear: 1995,
            syncStatus: 'synced',
          ),
        ],
        deletedNodeIds: const [],
        deletedSegmentIds: const [],
      );
      await repo.reconcileBatchSyncResult(batchResult);

      final syncedSegs = await repo.getActivePipeSegments();
      expect(syncedSegs.every((s) => !s.isPendingSync), isTrue);
      expect(syncedSegs.map((s) => s.backendId).toSet(), {201, 202});

      // У отложенного фото проставился серверный targetBackendId = 202
      final pendingPhotos = await repo.getPendingNetworkPhotos();
      expect(pendingPhotos.single.targetBackendId, 202);
    });

    test('офлайн-инструмент «Ножницы» делит 150 м участок на 3 независимых сегмента', () async {
      final origCoords = const [
        LatLng(42.98000, 47.50000),
        LatLng(42.98135, 47.50000),
      ];
      final origLen = calculatePolylineLengthM(origCoords);

      const n1 = NetworkNodeModel(
        localUuid: 'n1',
        backendId: 1,
        nodeType: NetworkNodeType.boilerHouse,
        latitude: 42.98000,
        longitude: 47.50000,
      );
      const n2 = NetworkNodeModel(
        localUuid: 'n2',
        backendId: 2,
        nodeType: NetworkNodeType.heatChamber,
        latitude: 42.98135,
        longitude: 47.50000,
      );
      final origSeg = PipeSegmentModel(
        localUuid: 'seg-old',
        backendId: 50,
        boilerHouseId: 7,
        startNodeId: 1,
        endNodeId: 2,
        startNodeLocalUuid: 'n1',
        endNodeLocalUuid: 'n2',
        name: 'Магистраль',
        coordinates: origCoords,
        calculatedLengthM: origLen,
        dnSupplyMm: 150,
        material: PipeMaterial.steelWelded,
        insulationType: InsulationType.mineralWool,
        layingMethod: LayingMethod.channel,
        installYear: 1986,
      );
      await repo.upsertServerNetworkGraph([n1, n2], [origSeg]);

      final splitRes = await repo.splitSegmentOffline(
        segment: origSeg,
        cutPoints: const [
          LatLng(42.98075, 47.50001),
          LatLng(42.98055, 47.50001),
        ],
      );

      expect(splitRes.createdNodes.length, 2);
      expect(splitRes.createdSegments.length, 3);
      final sumLen = splitRes.createdSegments
          .fold<double>(0.0, (acc, s) => acc + s.calculatedLengthM);
      expect((sumLen - origLen).abs(), lessThan(0.1));
      expect(
        splitRes.createdSegments.every((s) => s.insulationType == InsulationType.mineralWool),
        isTrue,
      );

      // Старый сегмент скрыт из активных и помечен на удаление для batch-sync
      final activeSegs = await repo.getActivePipeSegments();
      expect(activeSegs.length, 3);
      expect(activeSegs.any((s) => s.localUuid == 'seg-old'), isFalse);

      final pending = await repo.getPendingHeatingNetworkChanges();
      expect(pending.pendingNodes.length, 2);
      expect(pending.pendingSegments.length, 3);
      expect(pending.deletedSegmentUuids, contains('seg-old'));
    });

    test('офлайн-BFS корректно находит затронутые дома даже при обратной стрелке сегмента', () {
      const nBh = NetworkNodeModel(
        localUuid: 'bh',
        nodeType: NetworkNodeType.boilerHouse,
        boilerHouseId: 1,
        latitude: 42.9800,
        longitude: 47.5000,
      );
      const nTk1 = NetworkNodeModel(
        localUuid: 'tk1',
        nodeType: NetworkNodeType.heatChamber,
        latitude: 42.9810,
        longitude: 47.5000,
      );
      const nTk2 = NetworkNodeModel(
        localUuid: 'tk2',
        nodeType: NetworkNodeType.heatChamber,
        latitude: 42.9800,
        longitude: 47.5010,
      );
      const nA = NetworkNodeModel(
        localUuid: 'ha',
        nodeType: NetworkNodeType.buildingEntry,
        locationId: 101,
        latitude: 42.9820,
        longitude: 47.5000,
      );
      const nB = NetworkNodeModel(
        localUuid: 'hb',
        nodeType: NetworkNodeType.buildingEntry,
        locationId: 102,
        latitude: 42.9820,
        longitude: 47.5010,
      );
      const nC = NetworkNodeModel(
        localUuid: 'hc',
        nodeType: NetworkNodeType.buildingEntry,
        locationId: 103,
        latitude: 42.9800,
        longitude: 47.5020,
      );

      final segs = [
        PipeSegmentModel(
          localUuid: 's_trunk1',
          startNodeLocalUuid: 'bh',
          endNodeLocalUuid: 'tk1',
          coordinates: [nBh.latLng, nTk1.latLng],
          calculatedLengthM: 111,
        ),
        PipeSegmentModel(
          localUuid: 's_a',
          startNodeLocalUuid: 'tk1',
          endNodeLocalUuid: 'ha',
          coordinates: [nTk1.latLng, nA.latLng],
          calculatedLengthM: 111,
        ),
        // Нарисовано задом наперёд: от дома B к ТК-1
        PipeSegmentModel(
          localUuid: 's_b_rev',
          startNodeLocalUuid: 'hb',
          endNodeLocalUuid: 'tk1',
          coordinates: [nB.latLng, nTk1.latLng],
          calculatedLengthM: 130,
        ),
        PipeSegmentModel(
          localUuid: 's_trunk2',
          startNodeLocalUuid: 'bh',
          endNodeLocalUuid: 'tk2',
          coordinates: [nBh.latLng, nTk2.latLng],
          calculatedLengthM: 82,
        ),
        PipeSegmentModel(
          localUuid: 's_c',
          startNodeLocalUuid: 'tk2',
          endNodeLocalUuid: 'hc',
          coordinates: [nTk2.latLng, nC.latLng],
          calculatedLengthM: 82,
        ),
      ];

      final affected = findDownstreamHouseIdsLocal(
        nodes: const [nBh, nTk1, nTk2, nA, nB, nC],
        segments: segs,
        pipeSegmentLocalUuid: 's_trunk1',
      );
      expect(affected, [101, 102]);
    });

    test('SyncWorker отправляет heating_network_batch после saved_location и до incident', () {
      expect(
        SyncWorker.dependencyRank('saved_location'),
        lessThan(SyncWorker.dependencyRank('heating_network_batch')),
      );
      expect(
        SyncWorker.dependencyRank('heating_network_batch'),
        lessThan(SyncWorker.dependencyRank('incident')),
      );
    });
  });
}
