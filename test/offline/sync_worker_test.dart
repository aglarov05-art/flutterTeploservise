import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/boiler_house_service.dart';
import 'package:teploservice_flutter/services/comment_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/incident_service.dart';
import 'package:teploservice_flutter/services/location_service.dart';
import 'package:teploservice_flutter/services/management_company_service.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/services/sync_worker.dart';
import 'fake_adapter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late SyncRepository repo;
  late FakeAdapter server;
  late SyncWorker worker;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = SyncRepository(db);
    server = FakeAdapter();
    final dio = fakeDio(server);
    worker = SyncWorker(
      repository: repo,
      incidentService: IncidentService(dio, repo, DeviceIdService(SecureStorageService())),
      boilerHouseService: BoilerHouseService(dio, repo),
      locationService: LocationService(dio, repo),
      mcService: ManagementCompanyService(dio),
      commentService: CommentService(dio),
      cacheStore: OfflineCacheStore(db),
      dio: dio,
      isServerUnreachable: () => false,
      probeServer: () async => true,
    );
  });

  tearDown(() => db.close());

  Future<List<PendingChangeDb>> all() => db.select(db.pendingChanges).get();

  test('созданный без сети инцидент и комментарий к нему уходят за один проход', () async {
    final tempId = await repo.saveIncidentOffline(
      create: IncidentCreate(boilerHouseId: 1, title: 'Порыв'),
    );
    await repo.addCommentOffline(incidentId: tempId, text: 'на месте');

    server.on('POST', '/api/v1/incidents/', (_) => const FakeReply(201, {'id': 500, 'title': 'Порыв'}));
    server.on('POST', '/api/v1/incidents/500/comments/', (_) => const FakeReply(201, {
          'id': 77,
          'incident_id': 500,
          'text': 'на месте',
          'created_at': '2026-11-02T10:00:00Z',
        }));

    await worker.syncPending();

    expect(server.calls, ['POST /api/v1/incidents/', 'POST /api/v1/incidents/500/comments/']);
    expect(await all(), isEmpty, reason: 'отправленное вычищается из очереди');
    final incidents = await db.select(db.incidents).get();
    expect(incidents.map((i) => i.backendId), [500], reason: 'без дубля под временным id');
    final comments = await db.select(db.incidentComments).get();
    expect(comments.map((c) => c.backendId), [77], reason: 'временный комментарий заменён');
  });

  test('нет связи: изменение ждёт, счётчик попыток не растёт, очередь не перебирается', () async {
    await repo.enqueueChange(entityType: 'incident', entityId: 1, actionType: 'update', payload: {'title': 'a'});
    await repo.enqueueChange(entityType: 'incident', entityId: 2, actionType: 'update', payload: {'title': 'b'});
    server.on('PUT', '/api/v1/incidents/1', (_) => const FakeReply.offline());

    await worker.syncPending();

    expect(server.calls, ['PUT /api/v1/incidents/1'], reason: 'после сетевой ошибки — стоп');
    final changes = await all();
    expect(changes.every((c) => c.syncStatus == 'pending'), isTrue);
    expect(changes.first.retryCount, 0);
    expect(changes.first.lastError, 'Нет связи с сервером');
  });

  test('отказ сервера (422) — failed с причиной, остальное уходит', () async {
    await repo.enqueueChange(entityType: 'incident', entityId: 1, actionType: 'update', payload: {'title': 'a'});
    await repo.enqueueChange(entityType: 'incident', entityId: 2, actionType: 'update', payload: {'title': 'b'});
    server.on('PUT', '/api/v1/incidents/1', (_) => const FakeReply(422, {'detail': 'плохая дата'}));
    server.on('PUT', '/api/v1/incidents/2', (_) => const FakeReply(200, {'id': 2, 'title': 'b'}));

    await worker.syncPending();

    final changes = await all();
    expect(changes, hasLength(1));
    expect(changes.single.syncStatus, 'failed');
    expect(changes.single.lastError, 'плохая дата');
  });

  test('404 на правку — объект удалён на сервере: локальная копия убрана', () async {
    await db.into(db.incidents).insert(IncidentsCompanion.insert(backendId: const Value(9)));
    await repo.updateIncidentOffline(IncidentUpdate(id: 9, title: 'x'));
    server.on('PUT', '/api/v1/incidents/9', (_) => const FakeReply(404, {'detail': 'not found'}));

    await worker.syncPending();

    expect(await all(), isEmpty, reason: 'resolved вычищается');
    expect(await db.select(db.incidents).get(), isEmpty);
  });

  test('409 — конфликт: серверная версия подтянута, правка помечена', () async {
    await db.into(db.incidents).insert(IncidentsCompanion.insert(
          backendId: const Value(4),
          type: const Value('Старое'),
        ));
    await repo.updateIncidentOffline(IncidentUpdate(id: 4, title: 'Моё'));
    server.on('PUT', '/api/v1/incidents/4', (_) => const FakeReply(409, {'detail': 'изменено'}));
    server.on('GET', '/api/v1/incidents/4', (_) => const FakeReply(200, {'id': 4, 'title': 'Чужое'}));

    await worker.syncPending();

    final change = (await all()).single;
    expect(change.syncStatus, 'conflict');
    final row = (await db.select(db.incidents).get()).single;
    expect(row.type, 'Чужое', reason: 'server wins');
  });

  test('500 — повтор с паузой, без немедленного второго запроса', () async {
    await repo.enqueueChange(entityType: 'incident', entityId: 1, actionType: 'update', payload: {'title': 'a'});
    server.on('PUT', '/api/v1/incidents/1', (_) => const FakeReply(500, {'detail': 'oops'}));

    await worker.syncPending();
    await worker.syncPending();

    expect(server.calls, hasLength(1), reason: 'вторая попытка — после backoff');
    final change = (await all()).single;
    expect(change.syncStatus, 'pending');
    expect(change.retryCount, 1);
  });

  test('backoff растёт и ограничен', () {
    expect(SyncWorker.backoffFor(0), Duration.zero);
    expect(SyncWorker.backoffFor(1), const Duration(seconds: 1));
    expect(SyncWorker.backoffFor(4), const Duration(seconds: 8));
    expect(SyncWorker.backoffFor(30), const Duration(seconds: 600));
  });

  test('лицевой счёт, созданный без сети: временная запись заменяется серверной', () async {
    final store = OfflineCacheStore(db);
    await repo.enqueueChange(
      entityType: 'account',
      entityId: -5,
      actionType: 'create',
      payload: {'location_id': 10, 'account_number': '777'},
    );
    await store.putRecords(OfflineCollections.account, [
      const OfflineRecord('-5', {'id': -5, 'location_id': 10, 'account_number': '777'}, parentId: 10),
    ]);
    server.on('POST', '/api/v1/accounts/', (_) => const FakeReply(201, {
          'id': 321,
          'location_id': 10,
          'account_number': '777',
        }));

    await worker.syncPending();

    final rows = await store.getRecords(OfflineCollections.account, parentId: 10);
    expect(rows.single['id'], 321);
    expect(await all(), isEmpty);
  });

  group('фаза 8: заголовки для сервера', () {
    test('создание уходит с постоянным Idempotency-Key, служебные поля — не в теле', () async {
      await repo.saveIncidentOffline(create: IncidentCreate(boilerHouseId: 1, title: 'Порыв'));
      final key = SyncRepository.decodePayload((await all()).single)[SyncRepository.idempotencyField];
      expect(key, isA<String>());

      // Первая попытка: ответ потерян (таймаут на чтении) — изменение
      // остаётся, повтор должен прийти с ТЕМ ЖЕ ключом.
      server.on('POST', '/api/v1/incidents/', (_) => const FakeReply(504, {'detail': 'gateway'}));
      await worker.syncPending();
      server.on('POST', '/api/v1/incidents/', (_) => const FakeReply(201, {'id': 600}));
      await worker.syncPending();

      final sent = server.requests.where((r) => r.method == 'POST').toList();
      expect(sent, hasLength(2));
      expect(sent.map((r) => r.headers['Idempotency-Key']).toSet(), {key});
      expect((sent.last.data as Map).containsKey(SyncRepository.idempotencyField), isFalse);
    });

    test('правка уходит с If-Unmodified-Since, следующая — поверх новой версии', () async {
      final base = DateTime.utc(2026, 11, 1, 9);
      await db.into(db.incidents).insert(IncidentsCompanion.insert(
            backendId: const Value(10),
            lastServerUpdateAt: Value(base),
          ));
      await repo.updateIncidentOffline(IncidentUpdate(id: 10, title: 'раз'));
      await repo.updateIncidentOffline(IncidentUpdate(id: 10, title: 'два'));

      var version = 0;
      server.on('PUT', '/api/v1/incidents/10', (_) {
        version++;
        return FakeReply(200, {'id': 10, 'updated_at': '2026-11-02T10:0$version:00+00:00'});
      });
      await worker.syncPending();

      final puts = server.requests.where((r) => r.method == 'PUT').toList();
      expect(puts, hasLength(2));
      expect(DateTime.parse(puts[0].headers['If-Unmodified-Since'] as String), base);
      // Вторая правка — после первой: базой стала версия из ответа сервера,
      // иначе своя же предыдущая правка дала бы 409.
      expect(puts[1].headers['If-Unmodified-Since'], '2026-11-02T10:01:00+00:00');
      expect((puts[0].data as Map).containsKey(SyncRepository.baseVersionField), isFalse);
    });

    test('409 помечает и остальные правки объекта; «применить» снимает проверку', () async {
      await db.into(db.incidents).insert(IncidentsCompanion.insert(
            backendId: const Value(11),
            lastServerUpdateAt: Value(DateTime.utc(2026, 11, 1)),
          ));
      await repo.updateIncidentOffline(IncidentUpdate(id: 11, title: 'раз'));
      await repo.updateIncidentOffline(IncidentUpdate(id: 11, title: 'два'));
      server.on('PUT', '/api/v1/incidents/11', (_) => const FakeReply(409, {'detail': 'изменено'}));
      server.on('GET', '/api/v1/incidents/11', (_) => const FakeReply(200, {'id': 11, 'title': 'чужое'}));

      await worker.syncPending();
      expect((await all()).map((c) => c.syncStatus).toSet(), {'conflict'});
      expect(server.calls.where((c) => c.startsWith('PUT')), hasLength(1));

      await repo.retryAllFailed();
      final payloads = (await all()).map(SyncRepository.decodePayload);
      expect(payloads.every((p) => !p.containsKey(SyncRepository.baseVersionField)), isTrue);
    });
  });
}
