import 'dart:async';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/database/connection_native.dart';
import 'package:teploservice_flutter/models/location_directory.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/location_service.dart';
import 'package:teploservice_flutter/services/snapshot_pagination.dart';
import 'package:teploservice_flutter/services/offline_cache_service.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';

Map<String, dynamic> _house(int id, {bool geocoded = false}) => {
  'id': id,
  'name': 'Площадь Мира, д. $id',
  'fias_house_guid': 'guid-$id',
  'latitude': geocoded ? 42.88 : gisPlaceholderLatitude,
  'longitude': geocoded ? 47.42 : gisPlaceholderLongitude,
  'created_at': '2026-01-01T00:00:00Z',
};

void main() {
  _nativeSnapshotTest();
  group('Каталог домов', _directoryTests);
}

void _directoryTests() {
  late AppDatabase db;
  late SyncRepository repo;
  late OfflineCacheStore store;
  late Dio dio;
  late List<RequestOptions> calls;
  late Object Function(RequestOptions) reply;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = SyncRepository(db);
    store = OfflineCacheStore(db);
    calls = [];
    dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (r, handler) {
            calls.add(r);
            handler.resolve(Response(requestOptions: r, data: reply(r)));
          },
        ),
      );
  });

  tearDown(() async {
    dio.close();
    await db.close();
  });

  test('92 715 домов с одной точкой импорта не материализуются на карте', () async {
    await db.customStatement('''
      WITH RECURSIVE seq(id) AS (
        SELECT 1 UNION ALL SELECT id + 1 FROM seq WHERE id < 92715
      )
      INSERT INTO saved_locations(backend_id, name, latitude, longitude, fias_house_guid)
      SELECT id, 'Площадь Мира, д. ' || id, $gisPlaceholderLatitude,
        $gisPlaceholderLongitude, 'guid-' || id FROM seq
    ''');
    await repo.upsertSavedLocations([
      SavedLocationResponse.fromJson(_house(93000, geocoded: true)),
    ]);
    // Upgrade from a previous desktop version before the first network call.
    final cold = Stopwatch()..start();
    await repo.deduplicateSavedLocations();
    expect((await repo.watchAllLocations(forMap: true).first).single.id, 93000);
    final legacy = await SyncRepository(
      db,
      isRsoOnly: false,
    ).watchMapDirectory().first;
    expect(legacy?.activeCount, 92716);
    // ignore: avoid_print
    print(
      'Legacy cache 92716 rows, first map point + counts ${cold.elapsedMilliseconds}ms',
    );
    reply = (r) => r.path == '/locations/count'
        ? {
            'count': 92716,
            'active_count': 92716,
            'boiler_counts': {'7': 92715},
            'supports_map_only': true,
          }
        : [_house(94000, geocoded: true)];
    final timer = Stopwatch()..start();
    await LocationService(dio, repo).refreshMapLocations();
    expect(calls.map((r) => r.path), ['/locations/count', '/locations/']);
    expect(calls.last.queryParameters['map_only'], isTrue);
    final directory = await repo.watchMapDirectory().first;
    expect(directory?.boilerCounts[7], 92715);
    expect((await repo.watchAllLocations(forMap: true).first).single.id, 94000);
    final mapMs = timer.elapsedMilliseconds;
    expect(await store.locationResponse({}, count: true), 92716);
    final page =
        await OfflineResolver.resolve(store, '/locations', {
              'limit': '100',
              'after_id': '92700',
              'skip': '92700',
            })
            as List;
    expect(page, hasLength(16));
    expect(page.first['id'], 92701);
    expect(page.last['id'], 94000);
    final byGuid =
        await store.locationResponse({'q': 'GUID-92715', 'limit': '100'})
            as List;
    expect(byGuid.single['id'], 92715);
    final byAddress =
        await store.locationResponse({'q': 'мИра 92715', 'limit': '100'})
            as List;
    expect(byAddress.single['id'], 92715);
    // ignore: avoid_print
    print(
      '92 715 local rows, map refresh + query ${mapMs}ms; including count, page and two searches ${timer.elapsedMilliseconds}ms',
    );
  });

  test(
    'Удаление из кэша 1500 старых адресов сохраняет дома с правками и локальные записи',
    () async {
      final houses = [
        for (int id = 1; id <= 1502; id++)
          SavedLocationResponse.fromJson(_house(id)),
        SavedLocationResponse.fromJson(_house(-1)),
      ];
      await repo.upsertSavedLocations(houses);
      await repo.enqueueChange(
        entityType: 'saved_location',
        entityId: 1501,
        actionType: 'update',
        payload: {'name': 'Правка'},
      );
      await repo.reconcileSavedLocations([1502]);
      expect(
        (await repo.watchAllLocations().first).map((h) => h.id),
        unorderedEquals([1501, 1502, -1]),
      );
    },
  );

  test(
    'Полная офлайн-копия заменяется только после последней страницы',
    () async {
      await repo.saveMapDirectory(const LocationDirectory(92715, {}));
      await repo.upsertSavedLocations([
        SavedLocationResponse.fromJson(_house(88888)),
      ]);
      final svc = OfflineCacheService(
        dio: dio,
        repository: repo,
        store: store,
        hasPermission: (_) => true,
        refreshProfile: () async {},
        warmLocations: () async => fail('Unexpected synchronous full load'),
      );
      addTearDown(svc.dispose);
      var complete = false;
      reply = (r) => r.path == '/locations/count'
          ? {'count': 501}
          : r.queryParameters['after_id'] == 0
          ? List.generate(500, (i) => _house(i + 1))
          : [if (complete) _house(501)];
      await expectLater(svc.warmLocations(), throwsStateError);
      expect((await repo.watchAllLocations().first).single.id, 88888);
      final initial = Completer<void>();
      final published = Completer<void>();
      final sizes = <int>[];
      final sub = repo.watchAllLocations().listen((houses) {
        sizes.add(houses.length);
        if (!initial.isCompleted) initial.complete();
        if (houses.length == 501 && !published.isCompleted) published.complete();
      });
      addTearDown(sub.cancel);
      await initial.future;
      complete = true;
      await svc.warmLocations();
      await published.future.timeout(const Duration(seconds: 5));
      expect(sizes, [1, 501], reason: 'Одна публикация для всех страниц');
      expect((await repo.watchAllLocations().first), hasLength(501));
      expect((await repo.watchAllLocations(forMap: true).first), isEmpty);
      expect(await db.select(db.cachedRecords).get(), isEmpty);
      expect(
        (await store.locationResponse({}, id: 501))['fias_house_guid'],
        'guid-501',
      );
    },
  );

  test(
    'Быстрый поиск по ФИАС внутри котельной запрашивает только страницу',
    () async {
      reply = (_) => [
        {..._house(557), 'boiler_house_id': 7},
      ];
      final page = await LocationService(dio, repo).mapHousePage(
        boilerHouseId: 7,
        query: 'guid-557',
        skip: 100,
        afterId: 555,
        limit: 100,
      );
      expect(page.single.fiasHouseGuid, 'guid-557');
      expect(calls.single.queryParameters, containsPair('boiler_house_id', 7));
      expect(calls.single.queryParameters, containsPair('q', 'guid-557'));
      expect(calls.single.queryParameters, isNot(contains('after_id')));
      expect(calls.single.queryParameters, containsPair('skip', 100));
      expect(calls.single.queryParameters, containsPair('limit', 100));

      await LocationService(dio, repo).mapHousePage(
        boilerHouseId: 7,
        query: ' ',
        skip: 100,
        afterId: 555,
        limit: 100,
      );
      expect(calls.last.queryParameters, containsPair('after_id', 555));
      expect(calls.last.queryParameters, isNot(contains('q')));
    },
  );
  test(
    'Тёплый кэш не требуется для первого запуска большой организации',
    () async {
      final service = LocationService(dio, repo);
      final warmer = OfflineCacheService(
        dio: dio,
        repository: repo,
        store: store,
        hasPermission: (_) => true,
        refreshProfile: () async {},
        warmLocations: service.refreshMapLocations,
      );
      addTearDown(warmer.dispose);
      reply = (r) {
        if (r.path == '/locations/count') {
          return {
            'count': 92715,
            'active_count': 92715,
            'boiler_counts': {'1': 92715},
            'supports_map_only': true,
          };
        }
        if (r.queryParameters['map_only'] == true) return [];
        // The offline download stops after a partial response. It must not
        // replace the successful map snapshot with a full unfiltered result.
        return [_house(1)];
      };
      await expectLater(warmer.warmLocations(), throwsStateError);
      expect(calls[1].queryParameters['map_only'], isTrue);
      expect((await repo.watchMapDirectory().first)?.activeCount, 92715);
      expect(await repo.watchAllLocations().first, isEmpty);
    },
  );

  test(
    'Краткий справочник не пропускает строки при увеличении страницы',
    () async {
      reply = (r) {
        final after = r.queryParameters['after_id'] as int;
        final size = r.queryParameters['limit'] as int;
        expect(r.queryParameters['skip'], after);
        expect(r.queryParameters['directory'], isTrue);
        return [
          for (int id = after + 1; id <= after + size && id <= 92715; id++)
            {
              'id': id,
              'name': 'Мира $id',
              'boiler_house_id': 7,
              'accounts_count': 2,
              'fias_house_guid': 'guid-$id',
            },
        ];
      };
      final rows = await readDirectoryRows(dio, '/locations/');
      expect(rows.length, 92715);
      expect(rows[5000]['id'], 5001);
      expect(rows.last['fias_house_guid'], 'guid-92715');
      expect(rows.last['accounts_count'], 2);
      expect(calls.last.queryParameters['limit'], 2500);
      expect(calls.length, 46);
    },
  );
}

void _nativeSnapshotTest() {
  test('Во время фоновой записи читается последняя полная версия', () async {
    final dir = await Directory.systemTemp.createTemp('directory_snapshot');
    final native = AppDatabase.forTesting(
      openNativeCache(File('${dir.path}/test.db')),
    );
    final started = Completer<void>();
    final finish = Completer<void>();
    Future<int> count() async =>
        (await native
                .customSelect('SELECT COUNT(*) AS n FROM saved_locations')
                .getSingle())
            .read<int>('n');
    final write = native.transaction(() async {
      await native.customStatement(
        "INSERT INTO saved_locations(backend_id) VALUES(1)",
      );
      started.complete();
      await finish.future;
    });
    try {
      try {
        await started.future.timeout(const Duration(seconds: 10));
        expect(await count().timeout(const Duration(seconds: 3)), 0);
      } finally {
        finish.complete();
        await write;
      }
      expect(await count(), 1);
    } finally {
      await native.close();
      await dir.delete(recursive: true);
    }
  });
}
