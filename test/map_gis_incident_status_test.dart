import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/boiler_house_models.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/providers/map_providers.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/widgets/boiler_house/boiler_house_mini_card.dart';

void main() {
  final boiler = BoilerHouseResponse(
    id: 21,
    address: 'Котельная',
    latitude: 42,
    longitude: 47,
    createdAt: '',
  );
  final house = SavedLocationResponse(
    id: 7,
    name: 'Дом 7',
    boilerHouseId: boiler.id,
    residentsCount: 18,
    latitude: 42,
    longitude: 47,
    createdAt: '',
  );
  IncidentResponse appeal(
    int id,
    String portal, {
    IncidentStatus status = IncidentStatus.open,
  }) => IncidentResponse(
    id: id,
    boilerHouseId: boiler.id,
    affectedHouseIds: [house.id],
    status: status,
    gisAppealGuid: 'appeal-$id',
    gisAppealStatus: portal,
    supplyFullyStopped: true,
    colorStatus: 'full',
    pipeSegmentId: 31,
    networkNodeId: 12,
  );

  MapIncidentHighlights highlights(List<IncidentResponse> incidents) =>
      computeMapIncidentHighlights(
        incidents: incidents,
        boilerHouses: [boiler],
        locations: [house],
        pipeSegments: const [],
        networkNodes: const [],
      );

  test('Связь с домом переживает неполную карту и загрузку адреса позже', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = SyncRepository(db);
    await repo.upsertIncidents([
      IncidentResponse(
        id: 42,
        boilerHouseId: boiler.id,
        affectedHouseIds: [house.id, 88888],
        status: IncidentStatus.open,
      ),
    ]);

    Future<void> check({bool hasAddress = false}) async {
      final journal = await repo.watchAllIncidents().first;
      final card = await repo.watchIncidentById(42).first;
      for (final item in [journal.single, card!]) {
        expect(item.affectedHouseIds, unorderedEquals([house.id, 88888]));
        final details = item.affectedHouseDetails!;
        expect(details.singleWhere((d) => d.savedLocationId == 88888).savedLocation, isNull);
        final first = details.singleWhere((d) => d.savedLocationId == house.id);
        expect(first.savedLocation?.name, hasAddress ? house.name : null);
      }
    }

    await check();
    expect(await db.select(db.savedLocations).get(), isEmpty);
    await repo.upsertSavedLocations([house]);
    await check(hasAddress: true);
    await repo.reconcileSavedLocations([], mapOnly: true);
    await check();
    await repo.upsertIncidents([IncidentResponse(id: 42, status: IncidentStatus.closed)]);
    await check();
    await repo.upsertIncidents([
      IncidentResponse(
        id: 42,
        affectedHouseDetails: [AffectedHouseDetail(savedLocationId: 88888)],
      ),
    ]);
    expect((await repo.watchIncidentById(42).first)!.affectedHouseIds, [88888]);
    await repo.upsertIncidents([IncidentResponse(id: 42, affectedHouseIds: [])]);
    expect((await repo.watchIncidentById(42).first)!.affectedHouseIds, isEmpty);
  });

  test(
    '78 отзывов не подсвечивают дом, котельную и сеть, история доступна',
    () {
      final incidents = [
        for (var id = 1; id <= 78; id++) appeal(id, 'Отозвано'),
        appeal(79, '  ИСПОЛНЕНО ', status: IncidentStatus.inProgress),
        appeal(80, 'Закрыто'),
        appeal(81, 'В работе', status: IncidentStatus.resolved),
        appeal(82, 'Получено', status: IncidentStatus.closed),
      ];
      expect(incidents.every((i) => i.isDoneInJournal), isTrue);
      expect(incidents.where((i) => i.needsGisReply).length, 2);
      final state = highlights(incidents);
      expect(state.locationIdsWithIncidents, isEmpty);
      expect(state.boilerHouseIdsWithIncidents, isEmpty);
      expect(state.emergencyNodeIds, isEmpty);
      expect(state.emergencySegmentIds, isEmpty);
      final metrics = BoilerHouseMetrics.fromMapData(
        boiler,
        MapDataState(
          locations: [house],
          boilerHouses: [boiler],
          incidents: incidents,
        ),
      );
      expect(metrics.activeIncidentsCount, 0);
      expect(metrics.allIncidents, hasLength(82));
      expect(metrics.residentsWithoutHeating, 0);
      expect(computeIncidentColorStatus(incidents.first), 'normal');
    },
  );

  test('Новое открытое обращение сохраняет сигнал на том же доме', () {
    final incidents = [appeal(1, 'Отозвано'), appeal(2, 'Получено')];
    final state = highlights(incidents);
    expect(state.locationIdsWithIncidents, {house.id});
    expect(state.boilerHouseIdsWithIncidents, {boiler.id});
    expect(state.locationColorStatuses[house.id], 'full');
    expect(
      computeIncidentColorStatus(
        IncidentResponse(
          id: 3,
          status: IncidentStatus.open,
          gisAppealStatus: 'Отозвано',
        ),
      ),
      'partial',
      reason: 'Локальный инцидент без идентификатора ГИС',
    );
  });

  test('Отозванное обращение нельзя возобновить офлайн из старого меню', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = SyncRepository(db);
    await repo.upsertIncidents([
      IncidentResponse(
        id: 42,
        status: IncidentStatus.resolved,
        gisAppealGuid: 'gis-42',
        gisAppealStatus: 'Отозвано',
        gisAnswerMarkDone: true,
        createdAt: '2026-01-01T00:00:00Z',
      ),
    ]);
    for (final status in [IncidentStatus.open, IncidentStatus.inProgress]) {
      await expectLater(
        repo.updateIncidentOffline(
          IncidentUpdate(id: 42, status: status),
          resume: status == IncidentStatus.open,
        ),
        throwsStateError,
      );
    }
    expect(await db.select(db.pendingChanges).get(), isEmpty);
    await repo.updateIncidentOffline(IncidentUpdate(id: 42, gisAnswerMarkDone: false));
    final after = (await repo.watchIncidentById(42).first)!;
    expect(after.status, IncidentStatus.resolved);
    expect(after.isActiveNow, isFalse);
    expect(after.needsGisReply, isFalse);
  });

  test(
    'После синхронизации отзыва красный статус исчезает при сохранённом open',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = SyncRepository(db);
      for (final portal in ['В работе', 'Отозвано', 'Получено']) {
        await repo.upsertIncidents([
          IncidentResponse(
            id: 42,
            status: IncidentStatus.open,
            gisAppealGuid: 'gis-42',
            gisAppealStatus: portal,
            createdAt: '2026-01-01T00:00:00Z',
          ),
        ]);
        final incident = (await repo.watchAllIncidents().first).single;
        expect(incident.status, IncidentStatus.open);
        expect(incident.isDoneInJournal, portal == 'Отозвано');
        expect(
          computeIncidentColorStatus(incident),
          portal == 'Отозвано' ? 'normal' : 'partial',
        );
      }
    },
  );
}
