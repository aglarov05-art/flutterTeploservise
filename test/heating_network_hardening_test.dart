import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/heating_network_models.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/boiler_house_service.dart';
import 'package:teploservice_flutter/services/comment_service.dart';
import 'package:teploservice_flutter/services/heating_network_service.dart';
import 'package:teploservice_flutter/services/incident_service.dart';
import 'package:teploservice_flutter/services/location_service.dart';
import 'package:teploservice_flutter/services/management_company_service.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/sync_worker.dart';
import 'package:teploservice_flutter/utils/heating_network_geometry.dart';
import 'package:teploservice_flutter/widgets/heating_network/network_map_layers.dart';

class _FakeHeatingNetworkBatchSvc implements HeatingNetworkService {
  final SyncRepository repo;
  int batchCalls = 0;

  _FakeHeatingNetworkBatchSvc(this.repo);

  @override
  Future<NetworkBatchSyncResult> batchSync({
    List<NetworkNodeModel> nodes = const [],
    List<PipeSegmentModel> segments = const [],
    List<String> deletedNodeUuids = const [],
    List<String> deletedSegmentUuids = const [],
    String? idempotencyKey,
  }) async {
    batchCalls++;
    final nodeIdMap = <String, int>{};
    final syncedNodes = <NetworkNodeModel>[];
    for (int i = 0; i < nodes.length; i++) {
      final assignedId = nodes[i].backendId ?? (100 + i);
      nodeIdMap[nodes[i].localUuid] = assignedId;
      syncedNodes.add(nodes[i].copyWith(backendId: assignedId, syncStatus: 'synced'));
    }
    final segIdMap = <String, int>{};
    final syncedSegs = <PipeSegmentModel>[];
    for (int i = 0; i < segments.length; i++) {
      final assignedId = segments[i].backendId ?? (777 + i);
      segIdMap[segments[i].localUuid] = assignedId;
      syncedSegs.add(
        segments[i].copyWith(
          backendId: assignedId,
          startNodeId: nodeIdMap[segments[i].startNodeLocalUuid] ?? segments[i].startNodeId,
          endNodeId: nodeIdMap[segments[i].endNodeLocalUuid] ?? segments[i].endNodeId,
          syncStatus: 'synced',
        ),
      );
    }
    final result = NetworkBatchSyncResult(
      nodeIdMap: nodeIdMap,
      segmentIdMap: segIdMap,
      nodes: syncedNodes,
      segments: syncedSegs,
      deletedNodeIds: const [],
      deletedSegmentIds: const [],
    );
    await repo.reconcileBatchSyncResult(
      result,
      deletedNodeUuids: deletedNodeUuids,
      deletedSegmentUuids: deletedSegmentUuids,
    );
    return result;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CapturingIncidentSvc implements IncidentService {
  IncidentCreate? lastCreate;

  @override
  Future<IncidentResponse> createIncident(
    IncidentCreate incident, {
    String? idempotencyKey,
  }) async {
    lastCreate = incident;
    return IncidentResponse(
      id: 999,
      boilerHouseId: incident.boilerHouseId,
      title: incident.title,
      status: incident.status ?? IncidentStatus.open,
      pipeSegmentId: incident.pipeSegmentId,
      networkNodeId: incident.networkNodeId,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubLocationSvc implements LocationService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubBhSvc implements BoilerHouseService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubMcSvc implements ManagementCompanyService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubCommentSvc implements CommentService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('6 архитектурных правок (кольца, split, сдвиг узла, офлайн-инцидент, BBox, Drift v24→25)', () {
    test('Правка 1: findDownstreamImpactLocal корректно работает на кольце и отдаёт hasSource=false без котельной', () {
      final ringNodes = <NetworkNodeModel>[
        const NetworkNodeModel(
          localUuid: 'bh',
          nodeType: NetworkNodeType.boilerHouse,
          boilerHouseId: 1,
          latitude: 42.9800,
          longitude: 47.5000,
        ),
        const NetworkNodeModel(
          localUuid: 'tk1',
          nodeType: NetworkNodeType.heatChamber,
          latitude: 42.9810,
          longitude: 47.5000,
        ),
        const NetworkNodeModel(
          localUuid: 'tk2',
          nodeType: NetworkNodeType.heatChamber,
          latitude: 42.9810,
          longitude: 47.5020,
        ),
        const NetworkNodeModel(
          localUuid: 'h1',
          nodeType: NetworkNodeType.buildingEntry,
          locationId: 11,
          latitude: 42.9820,
          longitude: 47.5000,
        ),
        const NetworkNodeModel(
          localUuid: 'iso-tk',
          nodeType: NetworkNodeType.heatChamber,
          latitude: 42.9900,
          longitude: 47.5100,
        ),
        const NetworkNodeModel(
          localUuid: 'iso-h',
          nodeType: NetworkNodeType.buildingEntry,
          locationId: 99,
          latitude: 42.9910,
          longitude: 47.5100,
        ),
      ];
      final ringSegs = <PipeSegmentModel>[
        PipeSegmentModel(
          localUuid: 's-bh-tk1',
          startNodeLocalUuid: 'bh',
          endNodeLocalUuid: 'tk1',
          coordinates: const [LatLng(42.9800, 47.5000), LatLng(42.9810, 47.5000)],
          calculatedLengthM: 111,
        ),
        PipeSegmentModel(
          localUuid: 's-tk1-tk2',
          startNodeLocalUuid: 'tk1',
          endNodeLocalUuid: 'tk2',
          coordinates: const [LatLng(42.9810, 47.5000), LatLng(42.9810, 47.5020)],
          calculatedLengthM: 160,
        ),
        PipeSegmentModel(
          localUuid: 's-tk2-bh',
          startNodeLocalUuid: 'tk2',
          endNodeLocalUuid: 'bh',
          coordinates: const [LatLng(42.9810, 47.5020), LatLng(42.9800, 47.5000)],
          calculatedLengthM: 195,
        ),
        PipeSegmentModel(
          localUuid: 's-tk1-h1',
          startNodeLocalUuid: 'tk1',
          endNodeLocalUuid: 'h1',
          coordinates: const [LatLng(42.9810, 47.5000), LatLng(42.9820, 47.5000)],
          calculatedLengthM: 111,
        ),
        PipeSegmentModel(
          localUuid: 's-iso',
          startNodeLocalUuid: 'iso-tk',
          endNodeLocalUuid: 'iso-h',
          coordinates: const [LatLng(42.9900, 47.5100), LatLng(42.9910, 47.5100)],
          calculatedLengthM: 111,
        ),
      ];

      // Порыв на одной стороне кольца — 0 отключённых домов!
      final ringRes = findDownstreamImpactLocal(
        nodes: ringNodes,
        segments: ringSegs,
        pipeSegmentLocalUuid: 's-bh-tk1',
      );
      expect(ringRes.hasSource, isTrue);
      expect(ringRes.houseIds, isEmpty);

      // Кусок без котельной — hasSource=false + fallback возвращает дом 99
      final isoRes = findDownstreamImpactLocal(
        nodes: ringNodes,
        segments: ringSegs,
        pipeSegmentLocalUuid: 's-iso',
      );
      expect(isoRes.hasSource, isFalse);
      expect(isoRes.houseIds, [99]);
    });

    test('Правки 2 и 3: сдвиг узла в Drift тянет смежные сегменты, а split сохраняет parentSegmentId', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = SyncRepository(db);

      const n1 = NetworkNodeModel(
        localUuid: 'n-1',
        nodeType: NetworkNodeType.boilerHouse,
        name: 'К1',
        latitude: 42.9800,
        longitude: 47.5000,
      );
      const n2 = NetworkNodeModel(
        localUuid: 'n-2',
        nodeType: NetworkNodeType.heatChamber,
        name: 'ТК-4',
        latitude: 42.9810,
        longitude: 47.5000,
      );
      final seg = PipeSegmentModel(
        backendId: 40,
        localUuid: 'seg-40',
        startNodeLocalUuid: 'n-1',
        endNodeLocalUuid: 'n-2',
        name: 'Участок 40',
        coordinates: const [LatLng(42.9800, 47.5000), LatLng(42.9810, 47.5000)],
        calculatedLengthM: 111.2,
      );
      await repo.saveLocalNetworkMutation(upsertNodes: [n1, n2], upsertSegments: [seg]);

      // Правка 3: двигаем ТК-4 в Drift -> крайняя точка и длина сегмента обновляются автоматически
      await repo.saveLocalNetworkMutation(
        upsertNodes: [n2.copyWith(latitude: 42.9820)],
      );
      final afterMove = await repo.getActivePipeSegments();
      expect(afterMove.single.coordinates.last.latitude, closeTo(42.9820, 1e-6));
      expect(afterMove.single.calculatedLengthM, greaterThan(200.0));

      // Правка 2: офлайн-разрез проставляет parentSegmentId и parentSegmentLocalUuid
      final splitRes = await repo.splitSegmentOffline(
        segment: afterMove.single,
        cutPoints: const [LatLng(42.9810, 47.5000)],
      );
      expect(splitRes.createdSegments.length, 2);
      expect(splitRes.createdSegments.every((s) => s.parentSegmentId == 40), isTrue);
      expect(splitRes.createdSegments.every((s) => s.parentSegmentLocalUuid == 'seg-40'), isTrue);
    });

    test('Правка 4: офлайн-инцидент на новом несинхронизированном участке получает реальный pipe_segment_id в SyncWorker', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = SyncRepository(db);
      final fakeNetSvc = _FakeHeatingNetworkBatchSvc(repo);
      final capIncSvc = _CapturingIncidentSvc();

      const n1 = NetworkNodeModel(
        localUuid: 'off-n1',
        nodeType: NetworkNodeType.boilerHouse,
        boilerHouseId: 5,
        latitude: 42.9800,
        longitude: 47.5000,
      );
      const n2 = NetworkNodeModel(
        localUuid: 'off-n2',
        nodeType: NetworkNodeType.heatChamber,
        boilerHouseId: 5,
        latitude: 42.9810,
        longitude: 47.5000,
      );
      final newSeg = PipeSegmentModel(
        backendId: null, // Ещё не синхронизирован с сервером!
        localUuid: 'off-seg-uuid-1',
        startNodeLocalUuid: 'off-n1',
        endNodeLocalUuid: 'off-n2',
        boilerHouseId: 5,
        coordinates: const [LatLng(42.9800, 47.5000), LatLng(42.9810, 47.5000)],
        calculatedLengthM: 111.2,
      );
      await repo.saveLocalNetworkMutation(upsertNodes: [n1, n2], upsertSegments: [newSeg]);

      // Создаём офлайн-инцидент сразу на новом сегменте (pipeSegmentId == null, передан только localUuid!)
      await repo.saveIncidentOffline(
        create: IncidentCreate(
          boilerHouseId: 5,
          title: 'Офлайн-порыв на новой трубе',
          affectedHouseIds: const [101],
          pipeSegmentId: null,
          pipeSegmentLocalUuid: 'off-seg-uuid-1',
          defectLatitude: 42.9805,
          defectLongitude: 47.5000,
        ),
      );

      final worker = SyncWorker(
        repository: repo,
        incidentService: capIncSvc,
        boilerHouseService: _StubBhSvc(),
        locationService: _StubLocationSvc(),
        mcService: _StubMcSvc(),
        commentService: _StubCommentSvc(),
        heatingNetworkService: fakeNetSvc,
        cacheStore: OfflineCacheStore(db),
        dio: Dio(),
        isServerUnreachable: () => false,
      );
      addTearDown(worker.dispose);

      await worker.syncNow();

      expect(fakeNetSvc.batchCalls, 1);
      expect(capIncSvc.lastCreate, isNotNull);
      // Сервер получил реальный backendId = 777 (НЕ null!)
      expect(capIncSvc.lastCreate!.pipeSegmentId, 777);
      expect(capIncSvc.lastCreate!.pipeSegmentLocalUuid, 'off-seg-uuid-1');
    });

    test('Правка 5: BBox culling в PipeSegmentLabelsLayer отсекает сегменты вне visibleBounds', () {
      final bounds = LatLngBounds(
        const LatLng(42.9800, 47.5000),
        const LatLng(42.9850, 47.5050),
      );
      expect(
        segmentIntersectsBounds(
          const [LatLng(42.9810, 47.5010), LatLng(42.9820, 47.5020)],
          bounds,
        ),
        isTrue,
      );
      expect(
        segmentIntersectsBounds(
          const [LatLng(43.1000, 47.8000), LatLng(43.1050, 47.8050)],
          bounds,
        ),
        isFalse,
      );
      // Сегмент с концами за краями экрана, но пересекающий visibleBounds
      expect(
        segmentIntersectsBounds(
          const [LatLng(42.9750, 47.4950), LatLng(42.9900, 47.5100)],
          bounds,
        ),
        isTrue,
      );
    });

    test('Правка 6: инкрементальная миграция Drift v24 -> v25 сохраняет существующий кэш без сброса', () async {
      // Собираем чистую SQLite-БД в состоянии v24 с живыми данными в boiler_houses / incidents / pending_changes
      final executor = NativeDatabase.memory(
        setup: (rawDb) {
          rawDb.execute('''
            CREATE TABLE boiler_houses (
              backend_id INTEGER NOT NULL DEFAULT 0 PRIMARY KEY,
              boiler_house_u_u_i_d TEXT,
              latitude REAL DEFAULT 0.0,
              longitude REAL DEFAULT 0.0,
              name TEXT,
              site_manager TEXT,
              site_manager_id INTEGER DEFAULT 0,
              site_number TEXT,
              updated_at INTEGER,
              total_boilers_count INTEGER DEFAULT 1
            );
          ''');
          rawDb.execute('''
            INSERT INTO boiler_houses (backend_id, name, latitude, longitude)
            VALUES (77, 'Котельная из v24', 42.98, 47.50);
          ''');
          rawDb.execute('''
            CREATE TABLE incidents (
              backend_id INTEGER NOT NULL DEFAULT 0 PRIMARY KEY,
              assigned_to INTEGER DEFAULT 0,
              created_at INTEGER,
              details TEXT,
              finished_at INTEGER,
              incident_u_u_i_d TEXT,
              last_local_edit_at INTEGER,
              last_server_update_at INTEGER,
              local_pending_ack INTEGER DEFAULT 0,
              notification_config_role_ids TEXT,
              notification_config_type TEXT,
              notification_config_user_ids TEXT,
              resource_heating_stopped INTEGER,
              resource_hot_water_stopped INTEGER,
              severity INTEGER DEFAULT 0,
              resolved_at INTEGER,
              started_at INTEGER,
              status TEXT,
              type TEXT,
              auto_resolve_on_finish INTEGER DEFAULT 0,
              inactive_boiler_numbers TEXT,
              supply_fully_stopped INTEGER DEFAULT 0,
              color_status TEXT,
              gis_appeal_guid TEXT,
              gis_appeal_number TEXT,
              gis_appeal_date TEXT,
              gis_theme_code TEXT,
              gis_theme_name TEXT,
              gis_address TEXT,
              gis_premises_number TEXT,
              gis_applicant_last_name TEXT,
              gis_applicant_first_name TEXT,
              gis_applicant_middle_name TEXT,
              gis_applicant_org TEXT,
              gis_applicant_email TEXT,
              gis_applicant_phone TEXT,
              gis_appeal_status TEXT,
              gis_text TEXT,
              gis_due_date TEXT,
              gis_collective TEXT,
              gis_answer_text TEXT,
              gis_answer_executor_guid TEXT,
              gis_answer_executor_name TEXT,
              gis_answer_mark_done INTEGER DEFAULT 0,
              gis_answer_auto_send INTEGER DEFAULT 1,
              gis_answer_at TEXT,
              boiler_house_id INTEGER
            );
          ''');
          rawDb.execute('''
            INSERT INTO incidents (backend_id, boiler_house_id, type, status)
            VALUES (501, 77, 'Инцидент из v24', 'open');
          ''');
          rawDb.execute('''
            CREATE TABLE pending_changes (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              entity_type TEXT NOT NULL,
              entity_id INTEGER,
              action_type TEXT NOT NULL,
              payload BLOB,
              created_at INTEGER NOT NULL,
              retry_count INTEGER NOT NULL DEFAULT 0,
              sync_status TEXT NOT NULL DEFAULT 'pending',
              priority INTEGER NOT NULL DEFAULT 1,
              last_error TEXT,
              last_attempt_at INTEGER
            );
          ''');
          rawDb.execute('''
            CREATE TABLE offline_outbox (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              scope TEXT NOT NULL,
              action_type TEXT NOT NULL,
              idempotency_key TEXT NOT NULL UNIQUE,
              payload_json TEXT NOT NULL,
              status TEXT NOT NULL DEFAULT 'pending',
              attempts INTEGER NOT NULL DEFAULT 0,
              last_error TEXT,
              created_at INTEGER NOT NULL,
              next_retry_at INTEGER
            );
          ''');
          rawDb.execute('PRAGMA user_version = 24;');
        },
      );

      final db = AppDatabase.forTesting(executor);
      addTearDown(db.close);

      // Открытие БД v25 выполняет инкрементальный onUpgrade(24, 25)
      final bhRows = await db.select(db.boilerHouses).get();
      expect(bhRows.length, 1);
      expect(bhRows.single.name, 'Котельная из v24');

      final incRows = await db.select(db.incidents).get();
      expect(incRows.length, 1);
      expect(incRows.single.type, 'Инцидент из v24');
      expect(incRows.single.pipeSegmentId, isNull);

      // Новые таблицы теплосети созданы и готовы к записи
      final repo = SyncRepository(db);
      await repo.saveLocalNetworkMutation(
        upsertNodes: const [
          NetworkNodeModel(
            localUuid: 'migrated-node-1',
            nodeType: NetworkNodeType.heatChamber,
            name: 'ТК-Миграция',
            latitude: 42.98,
            longitude: 47.50,
          ),
        ],
      );
      final nodes = await repo.getActiveNetworkNodes();
      expect(nodes.length, 1);
      expect(nodes.single.name, 'ТК-Миграция');
    });
  });
}
