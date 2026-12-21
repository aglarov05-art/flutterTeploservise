import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/location_directory.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/offline_cache_service.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';

void main() {
  late AppDatabase db;
  late Dio dio;
  late SyncRepository repo;
  late OfflineCacheStore store;
  late String? revision;
  late String address;
  late bool changeDuringDownload;
  late int pages;
  late int counts;

  OfflineCacheService service() {
    final svc = OfflineCacheService(
      dio: dio,
      repository: repo,
      store: store,
      hasPermission: (_) => true,
      refreshProfile: () async {},
      warmLocations: () async => fail('Снимок карты уже установлен'),
    );
    addTearDown(svc.dispose);
    return svc;
  }

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = SyncRepository(db);
    store = OfflineCacheStore(db);
    await repo.saveMapDirectory(const LocationDirectory(2, {}));
    pages = counts = 0;
    address = 'Мира 1';
    revision = 'r1';
    changeDuringDownload = false;
    dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (r, handler) {
            if (r.path == '/locations/count') {
              counts++;
              expect(r.queryParameters['with_revision'], isTrue);
              expect(r.queryParameters['off_balance'], 'all');
              handler.resolve(
                Response(
                  requestOptions: r,
                  data: {
                    'count': 2,
                    'revision': ?revision,
                  },
                ),
              );
              return;
            }
            expect(r.path, '/locations/');
            pages++;
            if (changeDuringDownload) revision = 'next';
            handler.resolve(
              Response(
                requestOptions: r,
                data: [
                  for (final id in [1, 2])
                    {
                      'id': id,
                      'name': id == 1 ? address : 'Мира 2',
                      'latitude': gisPlaceholderLatitude,
                      'longitude': gisPlaceholderLongitude,
                      'created_at': '2026-01-01T00:00:00Z',
                    },
                ],
              ),
            );
          },
        ),
      );
  });

  tearDown(() async {
    dio.close();
    await db.close();
  });

  test(
    'Повторный вход проверяет версию и пропускает неизменные страницы',
    () async {
      await service().warmLocations();
      expect(pages, 1);
      expect(counts, 2);

      await service().warmLocations();
      expect(pages, 1);
      expect(counts, 3);

      address = 'Мира 1А';
      revision = 'r2';
      await service().warmLocations();
      expect(pages, 2);
      expect((await store.locationResponse({}, id: 1))['name'], address);
    },
  );

  test(
    'Потерянная локальная карточка восстанавливается при той же версии',
    () async {
      final svc = service();
      await svc.warmLocations();
      await repo.deleteSavedLocation(2);
      await svc.warmLocations();
      expect(pages, 2);
      expect((await store.locationResponse({}, id: 2))['name'], 'Мира 2');
    },
  );

  test(
    'Изменение данных на сервере между страницами не заменяет старую копию',
    () async {
      final svc = service();
      await svc.warmLocations();
      address = 'Мира 1Б';
      revision = 'r2';
      changeDuringDownload = true;
      await expectLater(
        svc.warmLocations(),
        throwsA(isA<SnapshotSuperseded>()),
      );
      expect((await store.locationResponse({}, id: 1))['name'], 'Мира 1');
      expect(
        (await db.select(db.cachedRecords).get()).where(
          (r) => r.collection.startsWith('stage:'),
        ),
        isEmpty,
      );
      changeDuringDownload = false;
      await svc.warmLocations();
      expect(pages, 3);
      expect((await store.locationResponse({}, id: 1))['name'], address);
    },
  );

  test('Старый сервер без версии всегда требует полной проверки', () async {
    revision = null;
    final svc = service();
    await svc.warmLocations();
    await svc.warmLocations();
    expect(pages, 2);
    expect(counts, 2);
  });

  test(
    'Локальные правки не дают отметить неполный снимок как установленный',
    () async {
      final svc = service();
      await svc.warmLocations();
      await repo.enqueueChange(
        entityType: 'saved_location',
        entityId: 1,
        actionType: 'update',
        payload: {'name': 'Мира 1В'},
      );
      address = 'Мира 1А';
      revision = 'r2';
      await svc.warmLocations();
      expect((await store.locationResponse({}, id: 1))['name'], 'Мира 1');
      await db.delete(db.pendingChanges).go();
      await svc.warmLocations();
      expect(pages, 3);
      expect((await store.locationResponse({}, id: 1))['name'], address);
    },
  );
}
