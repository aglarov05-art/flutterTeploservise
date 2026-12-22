import 'dart:io';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/services/heating_network_service.dart';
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
  late Directory dir;

  void open() {
    db = AppDatabase.forTesting(
      NativeDatabase(File('${dir.path}/test.sqlite')),
    );
    repo = SyncRepository(db);
    final dio = fakeDio(server);
    final fixedNow = DateTime(2026, 12, 18, 12, 0, 0);
    worker = SyncWorker(
      repository: repo,
      incidentService: IncidentService(
        dio,
        repo,
        DeviceIdService(SecureStorageService()),
      ),
      boilerHouseService: BoilerHouseService(dio, repo),
      locationService: LocationService(dio, repo),
      mcService: ManagementCompanyService(dio),
      heatingNetworkService: HeatingNetworkService(dio, repo),
      commentService: CommentService(dio),
      cacheStore: OfflineCacheStore(db),
      dio: dio,
      isServerUnreachable: () => false,
      probeServer: () async => true,
      now: () => fixedNow,
    );
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('incident-queue');
    server = FakeAdapter();
    open();
  });
  tearDown(() async {
    worker.dispose();
    await db.close();
    await dir.delete(recursive: true);
  });

  Future<List<PendingChangeDb>> all() => db.select(db.pendingChanges).get();

  const version = '2026-12-18T12:01:23.456789+00:00';
  const endpoint = '/api/v1/incidents/27';

  test(
    'обрыв подтверждения возобновления и перезапуск сохраняют запрос без привязки к дому',
    () async {
      await repo.upsertIncidents([
        IncidentResponse(
          id: 27,
          status: IncidentStatus.resolved,
          finishedAt: version,
        ),
      ]);
      await repo.updateIncidentOffline(
        IncidentUpdate(id: 27, status: IncidentStatus.open),
        resume: true,
        baseVersion: version,
      );
      server.on('PUT', endpoint, (_) => const FakeReply(504));
      expect(await worker.syncNow(), 0);
      final original = server.requests.single;
      expect(original.headers['Idempotency-Key'], isNotEmpty);
      expect(original.headers['If-Unmodified-Since'], version);
      worker.dispose();
      await db.close();
      open();
      expect((await repo.watchIncidentById(27).first)?.localPendingAck, isTrue);
      server.on(
        'PUT',
        endpoint,
        (_) => const FakeReply(200, {
          'id': 27,
          'status': 'open',
          'updated_at': version,
        }),
      );
      expect(await worker.syncNow(), 1);
      expect(server.requests, hasLength(2));
      final replay = server.requests.last;
      expect(
        replay.headers['Idempotency-Key'],
        original.headers['Idempotency-Key'],
      );
      expect(replay.data, original.data);
      expect(replay.data['finished_at'], isNull);
      expect(
        (await repo.watchIncidentById(27).first)?.localPendingAck,
        isFalse,
      );
      expect(await all(), isEmpty);
    },
  );

  test(
    'обычный ответ ГИС без дома завершается сразу и дожидается подтверждения',
    () async {
      final old = IncidentResponse(
        id: 27,
        status: IncidentStatus.open,
        gisAppealGuid: 'gis-27',
        updatedAt: version,
      );
      await repo.upsertIncidents([old]);
      await repo.updateIncidentOffline(
        IncidentUpdate(
          id: 27,
          gisAnswerText: 'Готово',
          gisAnswerMarkDone: true,
          gisAnswerAutoSend: false,
        ),
      );
      await repo.upsertIncidents([old]);
      final local = (await repo.watchIncidentById(27).first)!;
      expect(local.status, IncidentStatus.resolved);
      expect(local.localPendingAck, isTrue);
      expect(local.gisAnswerText, 'Готово');
      server.on(
        'PUT',
        endpoint,
        (_) => const FakeReply(200, {
          'id': 27,
          'gis_appeal_guid': 'gis-27',
          'status': 'resolved',
          'gis_answer_mark_done': true,
          'gis_answer_text': 'Готово',
          'gis_answer_auto_send': false,
        }),
      );
      expect(await worker.syncNow(), 1);
      expect(server.requests.single.headers['If-Unmodified-Since'], version);
      expect(
        (await repo.watchIncidentById(27).first)?.localPendingAck,
        isFalse,
      );
      expect(await all(), isEmpty);
    },
  );

  test(
    'входящий снимок создания не затирает следующую локальную правку',
    () async {
      final id = await repo.saveIncidentOffline(
        create: IncidentCreate(title: 'Начало'),
      );
      final first = (await all()).single;
      await repo.updatePendingStatus(
        first.id,
        'syncing',
        attemptedAt: DateTime.now(),
      );
      await repo.updateIncidentOffline(
        IncidentUpdate(id: id, title: 'Уточнение'),
      );
      final ack = IncidentResponse(id: 27, title: 'Начало', updatedAt: version);
      await repo.upsertIncidents([ack]);
      await repo.acknowledgeIncident(first, ack);
      final local = (await repo.watchIncidentById(27).first)!;
      expect(local.title, 'Уточнение');
      expect(local.localPendingAck, isTrue);
      expect((await repo.getPendingChanges()).single.entityId, 27);
      await expectLater(
        repo.updateIncidentOffline(IncidentUpdate(id: id, title: 'Ещё')),
        throwsStateError,
      );
      await expectLater(repo.deleteIncidentOffline(id), throwsStateError);
    },
  );

  test('поздняя синхронизация не восстанавливает удалённое фото', () async {
    final photo = PhotoInfo(id: 42, url: '/test');
    final snapshot = IncidentResponse(id: 27, photos: [photo]);
    await repo.upsertIncidents([snapshot]);
    await repo.deleteIncidentPhotoOffline(27, 42);
    await repo.upsertIncidentPhotos(27, [photo]);
    await repo.upsertIncidents([snapshot]);
    expect(await db.select(db.incidentPhotos).get(), isEmpty);
    expect((await all()).single.actionType, 'delete');
  });

  test('сбой записи очереди откатывает и локальную запись', () async {
    await db.customStatement(
      "CREATE TRIGGER stop_insert BEFORE INSERT ON pending_changes BEGIN SELECT RAISE(ABORT, 'queue full'); END",
    );
    await expectLater(
      repo.saveIncidentOffline(create: IncidentCreate(title: 'Прорыв')),
      throwsA(anything),
    );
    expect(await db.select(db.incidents).get(), isEmpty);
    expect(await all(), isEmpty);
  });

  test('поздний ответ сервера не меняет следующую локальную правку', () async {
    await repo.upsertIncidents([IncidentResponse(id: 27, title: 'Начало')]);
    await repo.updateIncidentOffline(IncidentUpdate(id: 27, title: 'Первая'));
    final first = (await all()).single;
    await repo.updatePendingStatus(first.id, 'syncing');
    await repo.updateIncidentOffline(
      IncidentUpdate(id: 27, title: 'Вторая'),
      baseVersion: '2026-12-18T12:00:00Z',
    );
    await repo.acknowledgeIncident(
      first,
      IncidentResponse(id: 27, title: 'Первая', updatedAt: version),
    );
    final local = (await repo.watchIncidentById(27).first)!;
    expect(local.title, 'Вторая');
    expect(local.localPendingAck, isTrue);
    final command = SyncRepository.decodePayload(
      (await repo.getPendingChanges()).single,
    );
    expect(command[SyncRepository.baseVersionField], version);
  });

  test(
    'после выхода старый ответ не подтверждает команду вне своей сессии',
    () async {
      final scope = ProviderContainer(
        overrides: [databaseProvider.overrideWithValue(db)],
      );
      final retired = scope.read(syncRepositoryProvider);
      await retired.upsertIncidents([IncidentResponse(id: 27)]);
      await retired.updateIncidentOffline(
        IncidentUpdate(id: 27, title: 'Новое'),
      );
      final first = (await all()).single;
      scope.dispose();
      await expectLater(
        retired.acknowledgeIncident(
          first,
          IncidentResponse(id: 27, title: 'Старое'),
        ),
        throwsStateError,
      );
      expect((await repo.watchIncidentById(27).first)?.title, 'Новое');
      expect((await repo.getPendingChanges()).single.id, first.id);
    },
  );

  test('временный ремонт завершается только профильной командой', () async {
    await repo.upsertIncidents([IncidentResponse(id: 27)]);
    await repo.resolveIncidentRepairOffline(27);
    expect(
      (await repo.watchIncidentById(27).first)?.temporaryRepairResolvedAt,
      isNotNull,
    );
    server.on(
      'POST',
      '$endpoint/resolve-temporary-repair',
      (_) => const FakeReply(200, {
        'id': 27,
        'temporary_repair_resolved_at': version,
      }),
    );
    expect(await worker.syncNow(), 1);
    expect(server.requests.single.headers['Idempotency-Key'], isNotEmpty);
    expect(await all(), isEmpty);
  });
}
