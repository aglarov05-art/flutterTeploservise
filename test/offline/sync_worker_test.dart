import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/repositories/offline_accounts.dart';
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
  late bool reachable;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = SyncRepository(db);
    reachable = false;
    server = FakeAdapter();
    final dio = fakeDio(server);
    final fixedNow = DateTime(2026, 12, 18, 12, 0, 0);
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
      probeServer: () async => reachable,
      now: () => fixedNow,
    );
  });

  tearDown(() async {
    worker.dispose();
    await db.close();
  });

  Future<List<PendingChangeDb>> all() => db.select(db.pendingChanges).get();

  test('Один исполнитель получает запись, отменённую запись отправить нельзя', () async {
    await repo.saveIncidentOffline(create: IncidentCreate(title: 'Порыв'));
    final id = (await all()).single.id;
    final results = await Future.wait([
      repo.claimPending(id, DateTime.now()),
      repo.claimPending(id, DateTime.now()),
    ]);
    expect(results.whereType<PendingChangeDb>(), hasLength(1));
    expect((await all()).single.syncStatus, 'syncing');
    await repo.deletePendingChange(id);
    expect(await repo.claimPending(id, DateTime.now()), isNull);
  });

  test('Давняя неподтверждённая отправка требует сверки, первая отправка разрешена', () async {
    await repo.saveIncidentOffline(create: IncidentCreate(title: 'Порыв'));
    final old = DateTime(2026, 12, 1);
    await db.update(db.pendingChanges).write(PendingChangesCompanion(createdAt: Value(old)));
    server.on('POST', '/api/v1/incidents/', (request) {
      expect(request.data, isNot(contains(SyncRepository.firstAttemptField)));
      return const FakeReply.offline();
    });
    await worker.syncNow();
    expect(server.calls, hasLength(1));
    final body = SyncRepository.decodePayload((await all()).single);
    body[SyncRepository.firstAttemptField] = old.toIso8601String();
    await db.update(db.pendingChanges).write(PendingChangesCompanion(
      payload: Value(SyncRepository.encodePayload(body)),
    ));
    await worker.syncNow();
    expect((await all()).single.syncStatus, 'conflict');
    expect((await repo.retryAllFailed()).skippedConflicts, 1);
    expect(server.calls, hasLength(1));
  });

  test('текстовые уровни инцидента не превращаются в критические при чтении с устройства', () async {
    for (final (raw, code) in const [
      ('critical', '1'), ('high', '2'), ('medium', '3'), ('low', '4'), ('3', '3'), (null, null),
    ]) {
      await repo.upsertIncidents([IncidentResponse(id: 39, title: 'Обращение', severity: raw)]);
      expect((await repo.watchIncidentById(39).first)?.severity, code, reason: raw);
    }
    final id = await repo.saveIncidentOffline(create: IncidentCreate(title: 'Заявка', severity: 'medium'));
    expect((await repo.watchIncidentById(id).first)?.severity, '3');
    await repo.updateIncidentOffline(IncidentUpdate(id: id, severity: 'high'));
    expect((await repo.watchIncidentById(id).first)?.severity, '2');
  });

  test('старт после закрытия во время отправки ждёт сессию и восстанавливает запись', () async {
    await repo.saveIncidentOffline(create: IncidentCreate(title: 'Порыв'));
    await repo.updatePendingStatus((await all()).single.id, 'syncing');
    server.on('POST', '/api/v1/incidents/', (_) => const FakeReply(201, {
      'id': 725, 'title': 'Порыв',
    }));
    worker.start(syncImmediately: false);
    expect(server.calls, isEmpty);
    expect(await worker.syncPending(), 1);
    expect(server.calls, ['POST /api/v1/incidents/']);
    expect(await all(), isEmpty);
  });

  test('правка во время повторного обрыва не меняет уже отправленный POST', () async {
    final tempId = await repo.saveIncidentOffline(
      create: IncidentCreate(title: 'Порыв'),
    );
    server.on('POST', '/api/v1/incidents/', (_) => const FakeReply.offline());
    expect(await worker.syncPending(), 0);
    expect(worker.interruptedByNetwork, isTrue);
    final original = server.requests.single;
    await repo.updateIncidentOffline(IncidentUpdate(id: tempId, title: 'Уточнение'));
    final rows = await repo.getPendingChanges();
    expect(rows, hasLength(2));
    const version = '2026-12-14T02:03:04.123456+00:00';
    server.on('POST', '/api/v1/incidents/', (_) => const FakeReply(201, {
      'id': 725, 'title': 'Порыв', 'updated_at': version,
    }));
    server.on('PUT', '/api/v1/incidents/725', (_) => const FakeReply(200, {
      'id': 725, 'title': 'Уточнение',
    }));
    expect(await worker.syncPending(), 2);
    final replay = server.requests[1];
    expect(replay.headers['Idempotency-Key'], original.headers['Idempotency-Key']);
    expect(replay.data, original.data);
    final update = server.requests.last;
    expect(update.path, '/incidents/725');
    expect(update.data['title'], 'Уточнение');
    expect(update.headers['If-Unmodified-Since'], version);
    expect(await all(), isEmpty);
  });

  test('потеря ответа на создание ЛС и перезапуск сохраняют следующую правку', () async {
    final store = OfflineCacheStore(db);
    final accounts = OfflineAccounts(repo, store);
    final temp = await accounts.create(AccountCreate(locationId: 8, accountNumber: '007'));
    server.on('POST', '/api/v1/accounts/', (_) => const FakeReply.offline());
    expect(await worker.syncPending(), 0);
    final original = server.requests.single;
    await repo.resetStuckSyncing();
    await accounts.update(temp, AccountUpdate(address: 'Квартира 14'));
    expect(await repo.getPendingChanges(), hasLength(2));
    const version = '2026-12-14T02:03:04.654321+00:00';
    server.on('POST', '/api/v1/accounts/', (_) => const FakeReply(201, {
      'id': 9, 'account_number': '007', 'location_id': 8, 'updated_at': version,
    }));
    server.on('PUT', '/api/v1/accounts/9', (_) => const FakeReply(200, {
      'id': 9, 'account_number': '007', 'location_id': 8, 'address': 'Квартира 14',
    }));
    expect(await worker.syncPending(), 2);
    final replay = server.requests[1];
    expect(replay.data, original.data);
    expect(replay.headers['Idempotency-Key'], original.headers['Idempotency-Key']);
    final update = server.requests.last;
    expect(update.path, '/accounts/9');
    expect(update.headers['If-Unmodified-Since'], version);
    expect((await store.getRecords('account')).single['address'], 'Квартира 14');
    expect(await all(), isEmpty);
  });

  test('dispose завершает текущую отправку и оставляет следующие записи в очереди', () async {
    for (final id in [1, 2]) {
      await repo.enqueueChange(
        entityType: 'incident',
        entityId: id,
        actionType: 'update',
        payload: {'title': 'Инцидент $id'},
      );
      server.on('PUT', '/api/v1/incidents/$id', (_) {
        worker.dispose();
        return FakeReply(200, {'id': id});
      });
    }

    final done = worker.activity.drain<void>();
    expect(await worker.syncNow(), 1);
    await done.timeout(const Duration(seconds: 2));
    expect(await worker.syncNow(), 0);
    expect(server.calls, ['PUT /api/v1/incidents/1']);
    final pending = await repo.getPendingChanges();
    expect(pending.single.entityId, 2);
    expect(pending.single.retryCount, 0);
  });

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

  test('Один таймаут не блокирует соседний инцидент и не нарушает порядок своих правок', () async {
    reachable = true;
    for (final id in [1, 1, 2]) {
      await repo.enqueueChange(entityType: 'incident', entityId: id, actionType: 'update',
          payload: {'title': 'Дом $id'});
    }
    server.on('PUT', '/api/v1/incidents/1', (_) => const FakeReply(504));
    server.on('PUT', '/api/v1/incidents/2', (_) => const FakeReply(200, {'id': 2}));
    expect(await worker.syncPending(), 1);
    expect(await worker.syncPending(), 0);
    expect(server.calls, ['PUT /api/v1/incidents/1', 'PUT /api/v1/incidents/2']);
    expect((await all()).map((c) => c.entityId), [1, 1]);
    expect(worker.interruptedByNetwork, isFalse);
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

  test('подтверждённая правка загружается с сервера без повторной отправки', () async {
    await repo.enqueueChange(
      entityType: 'incident', entityId: 4, actionType: 'update', payload: {'title': 'Новое'},
    );
    server.on('PUT', '/api/v1/incidents/4', (_) => const FakeReply(409, {
      'code': 'already_committed', 'detail': 'Сервер уже принял операцию.',
    }));
    server.on('GET', '/api/v1/incidents/4', (_) => const FakeReply(200, {'id': 4, 'title': 'Новое'}));
    expect(await worker.syncPending(), 1);
    expect(await all(), isEmpty);
    expect(await worker.syncPending(), 0);
    expect(server.calls, ['PUT /api/v1/incidents/4', 'GET /api/v1/incidents/4']);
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

  test('Правка и очистка примечания дома доходят до сервера по порядку', () async {
    const base = '2026-11-02T10:00:00Z';
    const first = '2026-11-02T10:01:00Z';
    const last = '2026-11-02T10:02:00Z';
    const house = {
      'id': 42, 'name': 'Мира, 2', 'latitude': 42.98, 'longitude': 47.5,
      'created_at': base, 'updated_at': base,
    };
    for (final text in ['Ключ у диспетчера', '']) {
      final payload = SavedLocationUpdate(
        name: 'Мира, 2', latitude: 42.98, longitude: 47.5,
        additionalData: {'notes': text, 'source': 'ГАР'},
      ).toJson();
      await repo.saveLocationEditOffline(
        local: SavedLocationResponse.fromJson({...house, ...payload}),
        payload: payload,
        baseVersion: base,
      );
    }

    var sent = 0;
    server.on('PUT', '/api/v1/locations/42', (req) => FakeReply(200, {
      ...house, ...req.data as Map, 'updated_at': ++sent == 1 ? first : last,
    }));
    expect(await worker.syncPending(), 2);
    final puts = server.requests.where((r) => r.method == 'PUT');
    expect(puts.map((req) => req.headers['If-Unmodified-Since']), [base, first]);
    expect(puts.map((req) => req.data['additional_data']), [
      {'notes': 'Ключ у диспетчера', 'source': 'ГАР'},
      {'notes': '', 'source': 'ГАР'},
    ]);
    expect(await all(), isEmpty);
    final cached = await db.select(db.savedLocations).getSingle();
    expect(cached.updatedAt?.toUtc(), DateTime.parse(last));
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

    test('409 сохраняет версию конфликта при массовом повторе', () async {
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
      expect(payloads.every((p) => p.containsKey(SyncRepository.baseVersionField)), isTrue);
      expect((await all()).map((c) => c.syncStatus).toSet(), {'conflict'});
    });
  });
}
