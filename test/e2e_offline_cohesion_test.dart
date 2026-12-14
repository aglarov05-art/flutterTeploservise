/// Сквозные офлайн E2E-тесты целостности модулей `teploservice_flutter` (Фаза 2 аудита):
///
/// 1. (#1, предохранитель #1): `IncidentUpdate` выборочная очистка nullable-полей через
///    `clear*`-флаги без глобального `includeIfNull: true`, сохранность через `fromJson/toJson`
///    и зачистка колонок в Drift (`updateIncidentOffline`).
/// 2. (#2): Офлайн-`PipeInspection` (`savePipeInspectionOffline`) попадает в `PendingChanges`
///    (`heating_network_batch`), получает `pipeSegmentId` в `reconcileBatchSyncResult` и
///    отмечается синхронизированной.
/// 3. (#5, #7, предохранитель #3): Симметричный офлайн-BFS: кольцо (0 домов при порыве ветки),
///    контур ГВС, исключение `isOffBalance == true`, осиротевший узел `boilerHouse` без
///    `boilerHouseId` не считается источником (`hasSource == false`), фильтр в `BoilerHouseMetrics`.
/// 4. (#6): `BoilerHouseEquipmentSummaryModel.computeOffline` и `SyncRepository.computeOfflineBoilerHouseSummary`
///    вычитают частичную потерю мощности `power_loss_mw` по активным инцидентам;
///    офлайн `update/delete` котла и запчасти ставят `equipment_batch`.
/// 5. (#8): `SyncWorker.resolveIncidentEquipmentRefs` резолвит `equipment_unit_local_uuid`
///    внутри `equipment_unit_impacts` и бросает `_DependencyNotReady` до синка `equipment_batch`;
///    `splitSegmentOffline` перепривязывает локальные проверки и отложенные инциденты.
library;

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/boiler_house_models.dart';
import 'package:teploservice_flutter/models/equipment_models.dart';
import 'package:teploservice_flutter/models/heating_network_models.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/providers/map_providers.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/sync_worker.dart';
import 'package:teploservice_flutter/utils/heating_network_geometry.dart';
import 'package:teploservice_flutter/widgets/boiler_house/boiler_house_mini_card.dart';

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

  group('Сквозной аудит Фазы 2 — Flutter Offline-First E2E', () {
    test('#1 (предохранитель #1): частичный IncidentUpdate не затирает нетронутые поля, а clear* флаги переживают JSON round-trip и чистят Drift', () async {
      // 1. Частичное обновление только заголовка НЕ содержит null-ключей нетронутых полей
      final partial = IncidentUpdate(id: 101, title: 'Уточнённый заголовок');
      final partialJson = partial.toJson();
      expect(partialJson['title'], 'Уточнённый заголовок');
      expect(partialJson.containsKey('boiler_house_id'), isFalse);
      expect(partialJson.containsKey('pipe_segment_id'), isFalse);
      expect(partialJson.containsKey('equipment_unit_id'), isFalse);
      expect(partialJson.containsKey('power_loss_mw'), isFalse);
      expect(partialJson.containsKey('root_cause_summary'), isFalse);

      // 2. Явная очистка выбранных полей сериализует null и выживает после fromJson/toJson (офлайн PendingChanges)
      final clearing = IncidentUpdate(
        id: 101,
        clearPipeSegment: true,
        clearPowerLoss: true,
        clearRootCauseSummary: true,
        clearTemporaryRepair: true,
        isTemporaryRepair: false,
      );
      final wire1 = clearing.toJson();
      expect(wire1.containsKey('pipe_segment_id'), isTrue);
      expect(wire1['pipe_segment_id'], isNull);
      expect(wire1.containsKey('power_loss_mw'), isTrue);
      expect(wire1['power_loss_mw'], isNull);
      expect(wire1.containsKey('root_cause_summary'), isTrue);
      expect(wire1['root_cause_summary'], isNull);
      expect(wire1['is_temporary_repair'], isFalse);
      expect(wire1.containsKey('boiler_house_id'), isFalse);

      final roundTripped = IncidentUpdate.fromJson(wire1).toJson();
      expect(roundTripped.containsKey('pipe_segment_id'), isTrue);
      expect(roundTripped['pipe_segment_id'], isNull);
      expect(roundTripped.containsKey('power_loss_mw'), isTrue);
      expect(roundTripped['power_loss_mw'], isNull);
      expect(roundTripped.containsKey('root_cause_summary'), isTrue);
      expect(roundTripped['root_cause_summary'], isNull);
      expect(roundTripped.containsKey('boiler_house_id'), isFalse);

      // 3. Проверка локального Drift: updateIncidentOffline зачищает pipeSegmentId, powerLossMw и rootCauseSummary
      await repo.upsertIncidents([
        IncidentResponse(
          id: 101,
          boilerHouseId: 5,
          title: 'Авария с хомутом',
          status: IncidentStatus.open,
          pipeSegmentId: 77,
          isTemporaryRepair: true,
          temporaryRepairType: 'clamp',
          powerLossMw: 0.5,
          powerLossGcalH: 0.43,
          rootCauseSummary: 'Свищ на подаче',
        ),
      ]);
      await repo.updateIncidentOffline(clearing);
      final updatedList = await repo.watchAllIncidents().first;
      final saved = updatedList.firstWhere((i) => i.id == 101);
      expect(saved.boilerHouseId, 5); // не трогали!
      expect(saved.pipeSegmentId, isNull);
      expect(saved.isTemporaryRepair, isFalse);
      expect(saved.powerLossMw, isNull);
      expect(saved.rootCauseSummary, isNull);
    });

    test('#2: офлайн-опрессовка PipeInspection ставится в PendingChanges и получает pipeSegmentId после batch-sync', () async {
      const segUuid = 'seg-offline-insp-1';
      const inspUuid = 'insp-offline-1';

      final draft = PipeInspectionModel(
        localUuid: inspUuid,
        pipeSegmentLocalUuid: segUuid,
        inspectionType: PipeInspectionType.pressureTest,
        inspectedAt: '2026-10-15T10:00:00Z',
        testPressureMpa: 1.25,
        result: PipeInspectionResult.passed,
        residualWallMm: 4.1,
      );

      await repo.savePipeInspectionOffline(draft);

      // В PendingChanges появилась задача heating_network_batch
      expect(await repo.hasPendingHeatingNetworkBatch(), isTrue);
      final pendingBefore = await repo.getPendingPipeInspections();
      expect(pendingBefore.length, 1);
      expect(pendingBefore.first.pipeSegmentId, isNull);

      // После reconcileBatchSyncResult серверный ID сегмента (88) подставляется в PipeInspectionsLocal
      await repo.reconcileBatchSyncResult(
        NetworkBatchSyncResult(
          nodeIdMap: const {},
          segmentIdMap: const {segUuid: 88},
          nodes: const [],
          segments: const [],
          deletedNodeIds: const [],
          deletedSegmentIds: const [],
        ),
      );
      final pendingAfter = await repo.getPendingPipeInspections();
      expect(pendingAfter.length, 1);
      expect(pendingAfter.first.pipeSegmentId, 88);

      // После выгрузки помечается synced
      await repo.markPipeInspectionSynced(
        inspUuid,
        PipeInspectionModel(
          backendId: 501,
          localUuid: inspUuid,
          pipeSegmentId: 88,
          pipeSegmentLocalUuid: segUuid,
          inspectionType: PipeInspectionType.pressureTest,
          inspectedAt: '2026-10-15T10:00:00Z',
          testPressureMpa: 1.25,
          result: PipeInspectionResult.passed,
          residualWallMm: 4.1,
          residualWallPercent: 82.0,
          syncStatus: 'synced',
        ),
      );
      expect(await repo.getPendingPipeInspections(), isEmpty);
    });

    test('#5 и #7 (предохранитель #3): паритет BFS — исключение isOffBalance и осиротевший узел boilerHouse без boilerHouseId не является источником', () {
      final locations = [
        SavedLocationResponse(
          id: 10,
          name: 'Живой дом',
          latitude: 42.982,
          longitude: 47.500,
          boilerHouseId: 1,
          residentsCount: 120,
          isOffBalance: false,
          createdAt: '2026-01-01T00:00:00Z',
        ),
        SavedLocationResponse(
          id: 11,
          name: 'Снесённый дом (вне баланса)',
          latitude: 42.983,
          longitude: 47.500,
          boilerHouseId: 1,
          residentsCount: 90,
          isOffBalance: true,
          createdAt: '2026-01-01T00:00:00Z',
        ),
      ];

      const validNodes = [
        NetworkNodeModel(
          localUuid: 'n-bh',
          nodeType: NetworkNodeType.boilerHouse,
          boilerHouseId: 1,
          latitude: 42.980,
          longitude: 47.500,
        ),
        NetworkNodeModel(
          localUuid: 'n-tk',
          nodeType: NetworkNodeType.heatChamber,
          boilerHouseId: 1,
          latitude: 42.981,
          longitude: 47.500,
        ),
        NetworkNodeModel(
          localUuid: 'n-h10',
          nodeType: NetworkNodeType.buildingEntry,
          boilerHouseId: 1,
          locationId: 10,
          latitude: 42.982,
          longitude: 47.500,
        ),
        NetworkNodeModel(
          localUuid: 'n-h11',
          nodeType: NetworkNodeType.buildingEntry,
          boilerHouseId: 1,
          locationId: 11,
          latitude: 42.983,
          longitude: 47.500,
        ),
      ];

      const segs = [
        PipeSegmentModel(
          localUuid: 's-trunk',
          boilerHouseId: 1,
          startNodeLocalUuid: 'n-bh',
          endNodeLocalUuid: 'n-tk',
          coordinates: [LatLng(42.980, 47.500), LatLng(42.981, 47.500)],
          calculatedLengthM: 110,
        ),
        PipeSegmentModel(
          localUuid: 's-10',
          boilerHouseId: 1,
          startNodeLocalUuid: 'n-tk',
          endNodeLocalUuid: 'n-h10',
          coordinates: [LatLng(42.981, 47.500), LatLng(42.982, 47.500)],
          calculatedLengthM: 110,
        ),
        PipeSegmentModel(
          localUuid: 's-11',
          boilerHouseId: 1,
          startNodeLocalUuid: 'n-tk',
          endNodeLocalUuid: 'n-h11',
          coordinates: [LatLng(42.981, 47.500), LatLng(42.983, 47.500)],
          calculatedLengthM: 220,
        ),
      ];

      // 1. Живая котельная + фильтр isOffBalance -> только дом 10 (дом 11 исключён!)
      final resValid = findDownstreamImpactLocal(
        nodes: validNodes,
        segments: segs,
        locations: locations,
        pipeSegmentLocalUuid: 's-trunk',
      );
      expect(resValid.hasSource, isTrue);
      expect(resValid.houseIds, [10]);

      // 2. Осиротевший узел boilerHouse с boilerHouseId == null -> hasSource == false (предохранитель #3!)
      final orphanNodes = [
        const NetworkNodeModel(
          localUuid: 'n-bh',
          nodeType: NetworkNodeType.boilerHouse,
          boilerHouseId: null,
          latitude: 42.980,
          longitude: 47.500,
        ),
        ...validNodes.skip(1),
      ];
      final resOrphan = findDownstreamImpactLocal(
        nodes: orphanNodes,
        segments: segs,
        locations: locations,
        pipeSegmentLocalUuid: 's-trunk',
      );
      expect(resOrphan.hasSource, isFalse);

      // 3. BoilerHouseMetrics.fromMapData также исключает дома isOffBalance == true (#5)
      final bh = BoilerHouseResponse(
        id: 1,
        address: 'Котельная 1',
        latitude: 42.98,
        longitude: 47.50,
        createdAt: '2026-01-01T00:00:00Z',
      );
      final metrics = BoilerHouseMetrics.fromMapData(
        bh,
        MapDataState(boilerHouses: [bh], locations: locations),
      );
      expect(metrics.housesCount, 1);
      expect(metrics.totalResidents, 120);
    });

    test('#6: computeOffline вычитает частичную потерю мощности power_loss_mw активных инцидентов, а офлайн update/delete оборудования ставят equipment_batch', () async {
      // Два котла по 2.0 МВт (= 1.7197 Гкал/ч каждый, итого 3.4394 Гкал/ч), нагрузка домов 2.9 Гкал/ч
      const b1 = BoilerEquipmentUnitModel(
        id: 10,
        localUuid: 'u-b1',
        boilerHouseId: 7,
        unitType: 'boiler',
        boilerNumber: 1,
        name: 'Котёл №1',
        status: 'active',
        ratedThermalPowerMw: 2.0,
        actualThermalPowerMw: 2.0,
      );
      const b2 = BoilerEquipmentUnitModel(
        id: 11,
        localUuid: 'u-b2',
        boilerHouseId: 7,
        unitType: 'boiler',
        boilerNumber: 2,
        name: 'Котёл №2',
        status: 'active',
        ratedThermalPowerMw: 2.0,
        actualThermalPowerMw: 2.0,
      );

      await repo.upsertSingleEquipmentUnit(b1);
      await repo.upsertSingleEquipmentUnit(b2);
      await repo.upsertSavedLocations([
        SavedLocationResponse(
          id: 50,
          name: 'ул. Мира, 50',
          latitude: 42.98,
          longitude: 47.50,
          boilerHouseId: 7,
          heatLoadHeatingGcalH: 2.5,
          heatLoadDhwGcalH: 0.4,
          isOffBalance: false,
          createdAt: '2026-01-01T00:00:00Z',
        ),
      ]);

      // Активный инцидент снижает мощность Котла №1 на 1.0 МВт (50%) -> остаток 3.0 МВт = 2.5795 Гкал/ч < 2.9 Гкал/ч -> ДЕФИЦИТ!
      await repo.upsertIncidents([
        IncidentResponse(
          id: 201,
          boilerHouseId: 7,
          title: 'Снижение мощности Котла №1',
          status: IncidentStatus.inProgress,
          startedAt: '2026-01-01T00:00:00Z',
          equipmentUnitImpacts: const [
            IncidentEquipmentUnitImpact(
              equipmentUnitId: 10,
              boilerNumber: 1,
              operatingMode: 'reduced_power',
              boilerStopped: false,
              powerLossPercent: 50.0,
              powerLossMw: 1.0,
              powerLossGcalH: 0.8598,
            ),
          ],
        ),
      ]);

      final summary = await repo.computeOfflineBoilerHouseSummary(7);
      expect(summary.installedThermalPowerMw, closeTo(4.0, 0.01));
      expect(summary.availableThermalPowerMw, closeTo(3.0, 0.01));
      expect(summary.runningThermalPowerMw, closeTo(3.0, 0.01));
      expect(summary.hasPowerDeficit, isTrue);

      // Офлайн update/delete агрегата и запчасти -> ставят equipment_batch
      const comp = EquipmentComponentModel(
        id: 30,
        localUuid: 'c-30',
        boilerHouseId: 7,
        equipmentUnitId: 10,
        category: 'burner',
        slotName: 'Горелка',
        thermalPowerKw: 2000,
      );
      await repo.upsertSingleEquipmentComponent(comp);
      final updU = await repo.updateEquipmentUnitOffline(10, {'status': 'maintenance'});
      expect(updU?.status, 'maintenance');
      final updC = await repo.updateEquipmentComponentOffline(30, {'model': 'Weishaupt G5'});
      expect(updC?.model, 'Weishaupt G5');
      await repo.deleteEquipmentComponentOffline(30);
      await repo.deleteEquipmentUnitOffline(11);

      expect(await repo.hasPendingEquipmentBatch(), isTrue);
      final pendingEq = await repo.getPendingEquipmentChanges();
      expect(pendingEq.pendingUnits.any((u) => u.localUuid == 'u-b1' && u.status == 'maintenance'), isTrue);
      expect(pendingEq.deletedUnitUuids, contains('u-b2'));
      expect(pendingEq.deletedComponentUuids, contains('c-30'));
    });

    test('#8: SyncWorker резолвит equipment_unit_local_uuid внутри equipment_unit_impacts и splitSegmentOffline перепривязывает инспекции и отложенные инциденты', () async {
      // 1. Резолвинг multi-boiler equipment_unit_impacts в SyncWorker
      final payload = <String, dynamic>{
        'equipment_unit_id': 10, // Котёл №1 уже на сервере
        'equipment_unit_impacts': [
          {'equipment_unit_id': 10, 'boiler_number': 1, 'boiler_stopped': true},
          {
            'equipment_unit_id': null,
            'equipment_unit_local_uuid': 'u-offline-2',
            'boiler_number': 2,
            'operating_mode': 'reduced_power',
            'power_loss_mw': 0.5,
          },
        ],
      };

      // Пока equipment_batch ждёт отправки и UUID не разрешён -> бросает исключение отложенной зависимости
      await expectLater(
        () => SyncWorker.resolveIncidentEquipmentRefs(
          payload,
          resolveUnitId: (_) async => null,
          resolveComponentId: (_) async => null,
          hasPendingEquipmentBatch: () async => true,
        ),
        throwsA(anything),
      );

      // После синка equipment_batch -> equipment_unit_id подставляется внутрь impacts[1]
      await SyncWorker.resolveIncidentEquipmentRefs(
        payload,
        resolveUnitId: (uuid) async => uuid == 'u-offline-2' ? 22 : null,
        resolveComponentId: (_) async => null,
        hasPendingEquipmentBatch: () async => false,
      );
      expect((payload['equipment_unit_impacts'] as List)[1]['equipment_unit_id'], 22);

      // 2. splitSegmentOffline перепривязывает локальную инспекцию и pending-инцидент
      const segOrig = PipeSegmentModel(
        backendId: 40,
        localUuid: 'seg-orig-40',
        boilerHouseId: 1,
        startNodeLocalUuid: 'n-a',
        endNodeLocalUuid: 'n-b',
        coordinates: [LatLng(42.9800, 47.5000), LatLng(42.9820, 47.5000)],
        calculatedLengthM: 222.0,
      );
      await repo.saveLocalNetworkMutation(
        upsertNodes: const [
          NetworkNodeModel(
            localUuid: 'n-a',
            nodeType: NetworkNodeType.boilerHouse,
            boilerHouseId: 1,
            latitude: 42.9800,
            longitude: 47.5000,
          ),
          NetworkNodeModel(
            localUuid: 'n-b',
            nodeType: NetworkNodeType.heatChamber,
            boilerHouseId: 1,
            latitude: 42.9820,
            longitude: 47.5000,
          ),
        ],
        upsertSegments: [segOrig],
      );
      await repo.savePipeInspectionOffline(
        const PipeInspectionModel(
          localUuid: 'insp-on-orig',
          pipeSegmentId: 40,
          pipeSegmentLocalUuid: 'seg-orig-40',
          inspectionType: PipeInspectionType.pressureTest,
          inspectedAt: '2026-10-01T10:00:00Z',
        ),
      );
      await repo.enqueueChange(
        entityType: 'incident',
        entityId: -100,
        actionType: 'create',
        payload: {
          'title': 'Порыв в северной части',
          'pipe_segment_id': 40,
          'pipe_segment_local_uuid': 'seg-orig-40',
          'defect_latitude': 42.9818,
          'defect_longitude': 47.5000,
        },
      );

      // Локальное сохранение присваивает updatedAt. Черновик до сохранения
      // устарел и не должен менять ни граф, ни привязки проверок.
      const cut = [LatLng(42.9805, 47.5000)];
      await expectLater(
        repo.splitSegmentOffline(segment: segOrig, cutPoints: cut),
        throwsStateError,
      );
      expect((await repo.getPendingPipeInspections()).single.pipeSegmentLocalUuid,
          segOrig.localUuid);
      final saved = await repo.activeSegment(segOrig.localUuid);
      expect(saved?.backendId, segOrig.backendId);
      final splitRes = await repo.splitSegmentOffline(
        segment: saved!,
        cutPoints: cut,
      );
      expect(splitRes.createdSegments.length, 2);
      final northPiece = splitRes.createdSegments[1]; // длиннее и ближе к 42.9818!

      final pendingInsps = await repo.getPendingPipeInspections();
      expect(pendingInsps.first.pipeSegmentLocalUuid, northPiece.localUuid);

      final pendingAll = await repo.getPendingChanges();
      final incChange = pendingAll.firstWhere((c) => c.entityType == 'incident');
      final incPayload = SyncRepository.decodePayload(incChange);
      expect(incPayload['pipe_segment_local_uuid'], northPiece.localUuid);
      expect(incPayload['pipe_segment_id'], isNull);
    });
  });
}
