import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';

void main() {
  late AppDatabase db;
  late SyncRepository repo;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = SyncRepository(db);
  });

  tearDown(() => db.close());

  Future<IncidentDb?> incident(int id) =>
      (db.select(db.incidents)..where((t) => t.backendId.equals(id))).getSingleOrNull();

  IncidentCreate create() => IncidentCreate(
        boilerHouseId: 7,
        title: 'Порыв',
        description: 'Описание',
        status: IncidentStatus.open,
        affectedHouseIds: const [11, 12],
      );

  test('создание без сети: временный id, строка и изменение в очереди', () async {
    final id = await repo.saveIncidentOffline(create: create());
    expect(id, lessThan(0));
    final row = await incident(id);
    expect(row?.type, 'Порыв');
    expect(row?.localPendingAck, isTrue);

    final pending = await repo.getPendingChanges();
    expect(pending, hasLength(1));
    expect(pending.single.entityType, 'incident');
    expect(pending.single.actionType, 'create');
    expect(pending.single.entityId, id);
    expect(pending.single.priority, SyncRepository.priorityFor('incident'));
  });

  test('временные id не повторяются даже при создании подряд', () {
    final ids = List.generate(50, (_) => SyncRepository.newTempId());
    expect(ids.toSet(), hasLength(50));
    expect(ids.every((i) => i < 0), isTrue);
  });

  test('правка без сети меняет только переданные поля', () async {
    await db.into(db.incidents).insert(IncidentsCompanion.insert(
          backendId: const Value(100),
          type: const Value('Старое'),
          details: const Value('Не трогать'),
          gisAppealNumber: const Value('ГИС-1'),
          colorStatus: const Value('partial'),
        ));

    await repo.updateIncidentOffline(IncidentUpdate(id: 100, status: IncidentStatus.resolved));

    final row = await incident(100);
    expect(row?.status, IncidentStatus.resolved.name);
    // Раньше insertOrReplace стирал всё, чего не было в правке.
    expect(row?.details, 'Не трогать');
    expect(row?.gisAppealNumber, 'ГИС-1');
    expect(row?.colorStatus, 'partial');
    expect(row?.localPendingAck, isTrue);

    final pending = await repo.getPendingChanges();
    expect(pending.single.actionType, 'update');
    expect(SyncRepository.decodePayload(pending.single)['status'], IncidentStatus.resolved.name);
  });

  test('правка не отправленного инцидента вливается в его создание', () async {
    final id = await repo.saveIncidentOffline(create: create());
    await repo.updateIncidentOffline(IncidentUpdate(id: id, title: 'Новое название'));

    final pending = await repo.getPendingChanges();
    expect(pending, hasLength(1), reason: 'update с временным id уйти на сервер не может');
    expect(SyncRepository.decodePayload(pending.single)['title'], 'Новое название');
  });

  test('возобновление без сети помечается для resumeIncident', () async {
    await db.into(db.incidents).insert(IncidentsCompanion.insert(
          backendId: const Value(5),
          status: const Value('resolved'),
          finishedAt: Value(DateTime(2026, 1, 1)),
        ));
    await repo.updateIncidentOffline(IncidentUpdate(id: 5, status: IncidentStatus.open), resume: true);
    final row = await incident(5);
    expect(row?.finishedAt, isNull);
    final payload = SyncRepository.decodePayload((await repo.getPendingChanges()).single);
    expect(payload['_resume'], isTrue);
  });

  test('серверная версия не затирает неотправленную правку', () async {
    await db.into(db.incidents).insert(IncidentsCompanion.insert(
          backendId: const Value(200),
          type: const Value('Было'),
        ));
    await repo.updateIncidentOffline(IncidentUpdate(id: 200, title: 'Моё'));
    await repo.upsertIncidents([IncidentResponse(id: 200, title: 'С сервера')]);
    expect((await incident(200))?.type, 'Моё');

    // В процессе отправки запоздавший снимок также не должен стереть правку.
    final change = (await repo.getPendingChanges()).single;
    await repo.updatePendingStatus(change.id, 'syncing');
    await repo.upsertIncidents([IncidentResponse(id: 200, title: 'С сервера')]);
    expect((await incident(200))?.type, 'Моё');
    await repo.acknowledgeIncident(change, IncidentResponse(id: 200, title: 'С сервера'));
    expect((await incident(200))?.type, 'С сервера');
  });

  test('замена временного id, когда сервис уже записал настоящий', () async {
    final tempId = await repo.saveIncidentOffline(create: create());
    await repo.addCommentOffline(incidentId: tempId, text: 'привет');

    // createIncident → upsertIncidents уже положил строку с настоящим id.
    await repo.upsertIncidents([IncidentResponse(id: 900, title: 'Порыв')]);
    await repo.resolveTemporaryId('incident', tempId, 900);

    expect(await incident(tempId), isNull, reason: 'временная строка удалена');
    expect(await incident(900), isNotNull);
    final comments = await (db.select(db.incidentComments)).get();
    expect(comments.single.incidentId, 900, reason: 'комментарий перевешен на настоящий id');
    final commentChange = (await repo.getPendingChanges())
        .firstWhere((c) => c.entityType == 'incident_comment');
    expect(commentChange.entityId, 900);
  });

  test('очередь: зависимое уходит после того, от чего зависит', () async {
    await repo.enqueueChange(entityType: 'incident_comment', entityId: 1, actionType: 'create', payload: {});
    await repo.enqueueChange(entityType: 'incident', entityId: 1, actionType: 'update', payload: {});
    await repo.enqueueChange(entityType: 'boiler_house', entityId: 1, actionType: 'update', payload: {});
    final order = (await repo.getPendingChanges()).map((c) => c.entityType).toList();
    expect(order, ['boiler_house', 'incident', 'incident_comment']);
  });

  test('комментарий без сети и его отмена', () async {
    await repo.addCommentOffline(incidentId: 3, text: 'тест', userId: 1, authorName: 'Я');
    final comment = (await db.select(db.incidentComments).get()).single;
    expect(comment.backendId, lessThan(0));
    await repo.discardOfflineComment(comment.backendId);
    expect(await db.select(db.incidentComments).get(), isEmpty);
    expect(await repo.getPendingChanges(), isEmpty);
  });

  test('удаление инцидента, созданного без сети, ничего не шлёт на сервер', () async {
    final id = await repo.saveIncidentOffline(create: create());
    await repo.addCommentOffline(incidentId: id, text: 'к нему');
    await repo.deleteIncidentOffline(id);
    expect(await repo.getPendingChanges(), isEmpty);
    expect(await incident(id), isNull);
  });

  test('удаление существующего инцидента без сети ставит delete и снимает правки', () async {
    await db.into(db.incidents).insert(IncidentsCompanion.insert(backendId: const Value(42)));
    await repo.updateIncidentOffline(IncidentUpdate(id: 42, title: 'x'));
    await repo.deleteIncidentOffline(42);
    final pending = await repo.getPendingChanges();
    expect(pending.single.actionType, 'delete');
    expect(await incident(42), isNull);
  });

  test('зависшие в syncing после сбоя возвращаются в очередь', () async {
    await repo.enqueueChange(entityType: 'incident', entityId: 1, actionType: 'update', payload: {});
    final c = (await repo.getPendingChanges()).single;
    await repo.updatePendingStatus(c.id, 'syncing');
    expect(await repo.getPendingChanges(), isEmpty);
    await repo.resetStuckSyncing();
    expect(await repo.getPendingChanges(), hasLength(1));
  });

  test('счётчики очереди по статусам', () async {
    await repo.enqueueChange(entityType: 'incident', entityId: 1, actionType: 'update', payload: {});
    await repo.enqueueChange(entityType: 'incident', entityId: 2, actionType: 'update', payload: {});
    final c = (await repo.getPendingChanges()).first;
    await repo.updatePendingStatus(c.id, 'failed', lastError: '422');
    final counts = await repo.watchPendingCounts().first;
    expect(counts, {'pending': 1, 'failed': 1});

    await repo.retryAllFailed();
    expect(await repo.watchPendingCounts().first, {'pending': 2});
  });
}
