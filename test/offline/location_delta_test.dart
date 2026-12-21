import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/location_directory.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/offline_cache_service.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';

const _snapshots = 'offline_location_snapshots';
const _key = 'directory-v1';
const _changes = '/locations/changes';

Map<String, dynamic> _row(int id, {String? name, int boiler = 7}) => {
  'id': id,
  'name': name ?? 'Дом $id',
  'latitude': gisPlaceholderLatitude,
  'longitude': gisPlaceholderLongitude,
  'boiler_house_id': boiler,
  'fias_house_guid': 'guid-$id',
  'created_at': '2026-01-01T00:00:00Z',
};

Map<String, dynamic> _page({
  String revision = 'new',
  List<Map<String, dynamic>> items = const [],
  List<int> deleted = const [],
  bool more = false,
  int? next,
}) => {
  'revision': revision,
  'items': items,
  'deleted_ids': deleted,
  'has_more': more,
  'next_after_id':
      next ??
      ([0, ...items.map((e) => e['id'] as int), ...deleted]..sort()).last,
};

void main() {
  late AppDatabase db;
  late SyncRepository repo;
  late OfflineCacheStore store;
  late OfflineCacheService service;
  late Dio dio;
  late List<RequestOptions> calls;
  late Map<String, dynamic> manifest;
  late List<Map<String, dynamic>> all;
  late FutureOr<Object> Function(RequestOptions) changes;
  late bool offline;
  late int mapRefreshes;

  Future<Map<String, dynamic>?> checkpoint() =>
      store.getRecord(_snapshots, _key);
  Future<dynamic> home(int id) => store.locationResponse({}, id: id);
  Iterable<RequestOptions> getCalls(String path) =>
      calls.where((c) => c.path == path);
  Future<void> cleanStage() async {
    final staged = await db
        .customSelect(
          "SELECT 1 FROM cached_records WHERE collection LIKE 'stage:%' LIMIT 1",
        )
        .get();
    expect(staged, isEmpty);
  }

  Future<void> seed() async {
    await service.warmLocations();
    expect((await checkpoint())?['revision'], 'base');
    manifest['revision'] = 'new';
    calls.clear();
  }

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = SyncRepository(db);
    store = OfflineCacheStore(db);
    await repo.saveMapDirectory(const LocationDirectory(3, {7: 3}));
    calls = [];
    all = [_row(1), _row(2), _row(5)];
    manifest = {
      'count': 3,
      'ids': 8,
      'revision': 'base',
      'supports_delta': true,
    };
    changes = (_) => _page(items: [_row(1, name: 'Новый')]);
    offline = false;
    mapRefreshes = 0;
    dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) async {
            calls.add(request);
            final result = switch (request.path) {
              '/locations/count' => {...manifest},
              '/locations/' => all,
              _changes => await changes(request),
              _ => throw StateError('Unexpected request ${request.path}'),
            };
            if (result is int) {
              return handler.reject(
                DioException.badResponse(
                  statusCode: result,
                  requestOptions: request,
                  response: Response(
                    requestOptions: request,
                    statusCode: result,
                  ),
                ),
              );
            }
            handler.resolve(
              Response(
                requestOptions: request,
                statusCode: 200,
                data: result,
                extra: {
                  if (offline && request.path == _changes)
                    offlineCacheExtraKey: true,
                },
              ),
            );
          },
        ),
      );
    service = OfflineCacheService(
      dio: dio,
      repository: repo,
      store: store,
      hasPermission: (_) => true,
      refreshProfile: () async {},
      warmLocations: () async {
        mapRefreshes++;
      },
    );
  });

  tearDown(() async {
    service.dispose();
    dio.close();
    await db.close();
  });

  test(
    'Cold map skips delta before first checkpoint. Concurrent readers share a single uncached probe',
    () async {
      expect(await service.tryRefreshLocationDelta(), isFalse);
      expect(calls, isEmpty);
      await seed();
      await Future.wait([
        service.warmLocations(),
        service.tryRefreshLocationDelta().then((ok) => expect(ok, isTrue)),
      ]);
      expect(calls.map((r) => r.path), ['/locations/count', _changes]);
      expect(calls.first.queryParameters, {
        'off_balance': 'all',
        'with_revision': true,
        'with_delta': true,
      });
      expect(calls.last.queryParameters, {
        'since': 'base',
        'until': 'new',
        'after_id': 0,
        'limit': 500,
      });
      for (final r in calls) {
        expect(r.extra[offlineNoStoreExtraKey], true);
        expect(r.headers['Cache-Control'], contains('no-store'));
      }
      expect((await home(1))['name'], 'Новый');
      expect((await checkpoint())?['revision'], 'new');
      expect(await repo.watchMapDirectory().first, isNull);
      calls.clear();
      await service.warmLocations();
      expect(calls.map((r) => r.path), ['/locations/count']);
      expect(mapRefreshes, 0);
      await cleanStage();
    },
  );

  test(
    'A legacy directory-v1 is adopted only after revision and ID checks',
    () async {
      manifest.remove('supports_delta');
      await seed();
      manifest.addAll({'supports_delta': true, 'legacy_revision': 'base'});
      expect(await service.tryRefreshLocationDelta(), isTrue);
      expect(calls.single.queryParameters['with_legacy_revision'], true);
      expect(await checkpoint(), {
        'count': 3,
        'ids': 8,
        'revision': 'new',
        'supports_delta': true,
      });
      await service.warmLocations();
      expect(
        calls.last.queryParameters.containsKey('with_legacy_revision'),
        isFalse,
      );
      expect(getCalls('/locations/'), isEmpty);
      expect(getCalls(_changes), isEmpty);
    },
  );

  test(
    'A legacy mismatch requires a single full install before using deltas',
    () async {
      manifest.remove('supports_delta');
      await seed();
      manifest.addAll({'supports_delta': true, 'legacy_revision': 'other'});
      await service.warmLocations();
      expect(getCalls('/locations/'), hasLength(1));
      expect(getCalls(_changes), isEmpty);
      expect((await checkpoint())?['supports_delta'], true);
    },
  );

  test(
    'Interleaved upserts and deletes tolerate partial websocket replay and preserve untouched rows',
    () async {
      await seed();
      await repo.deleteSavedLocation(2);
      await repo.upsertSavedLocations([
        SavedLocationResponse.fromJson(_row(4)),
        SavedLocationResponse.fromJson(_row(-7)),
      ]);
      manifest.addAll({'count': 3, 'ids': 10});
      changes = (r) => r.queryParameters['after_id'] == 0
          ? _page(
              items: [_row(1, name: 'Новый')],
              deleted: [2],
              more: true,
            )
          : _page(items: [_row(4, name: 'С сервера')]);
      await service.warmLocations();
      expect(getCalls(_changes).map((r) => r.queryParameters['after_id']), [
        0,
        2,
      ]);
      expect(getCalls('/locations/'), isEmpty);
      expect((await home(4))['name'], 'С сервера');
      expect((await home(5))['name'], 'Дом 5');
      expect((await home(-7))['name'], 'Дом -7');
      expect(await home(2), isNull);
      expect((await checkpoint())?['ids'], 10);
      await cleanStage();
    },
  );

  test(
    'Explicit deletion removes links and uploaded photos but no other houses',
    () async {
      await seed();
      await db.customStatement(
        "INSERT INTO house_photos(backend_id,id,house_id,file_name,created_at,sha256) VALUES (10,'x',2,'x',0,''),(11,'y',5,'y',0,'')",
      );
      await store.putHttp('house:2', '/locations/2', '{}', 200);
      await store.putHttp('house:5', '/locations/5', '{}', 200);
      await db.customStatement('INSERT INTO incidents(backend_id) VALUES (9)');
      await db.customStatement(
        'INSERT INTO affected_houses(incident_id,saved_location_id) VALUES (9,2),(9,5)',
      );
      manifest.addAll({'count': 2, 'ids': 6});
      changes = (_) => _page(deleted: [2]);
      await service.warmLocations();
      expect(await home(2), isNull);
      expect(await store.getHttp('house:2'), isNull);
      expect(await store.getHttp('house:5'), isNotNull);
      expect((await db.select(db.housePhotos).get()).single.houseId, 5);
      expect(
        (await db.select(db.affectedHouses).get()).single.savedLocationId,
        5,
      );
      expect((await home(1))['name'], 'Дом 1');
      expect((await home(5))['name'], 'Дом 5');
    },
  );

  test(
    'An unsent photo blocks a tombstone without losing the previous checkpoint',
    () async {
      await seed();
      await db.customStatement(
        "INSERT INTO house_photos(backend_id,id,house_id,file_name,created_at,sha256) VALUES (-1,'draft',2,'x',0,'')",
      );
      manifest.addAll({'count': 2, 'ids': 6});
      changes = (_) => _page(deleted: [2]);
      await expectLater(
        service.warmLocations(),
        throwsA(isA<SnapshotSuperseded>()),
      );
      expect((await checkpoint())?['revision'], 'base');
      expect((await db.select(db.housePhotos).get()).single.backendId, -1);
      expect((await home(2))['name'], 'Дом 2');
      expect(getCalls('/locations/'), isEmpty);
      await cleanStage();
    },
  );

  test(
    'A 409 on page two retries only once, from the last committed checkpoint',
    () async {
      await seed();
      var conflict = true;
      changes = (r) {
        if (r.queryParameters['after_id'] == 0) {
          return _page(
            revision: manifest['revision'],
            items: [_row(1, name: conflict ? 'Промежуточный' : 'Новый')],
            more: true,
          );
        }
        if (conflict) {
          conflict = false;
          manifest['revision'] = 'newer';
          return 409;
        }
        return _page(revision: 'newer', items: [_row(5)]);
      };
      await service.warmLocations();
      expect(
        getCalls(_changes).map((r) => r.queryParameters['since']),
        everyElement('base'),
      );
      expect(getCalls(_changes).map((r) => r.queryParameters['after_id']), [
        0,
        1,
        0,
        1,
      ]);
      expect(getCalls('/locations/'), isEmpty);
      expect((await checkpoint())?['revision'], 'newer');
      expect((await home(1))['name'], 'Новый');
      await cleanStage();
    },
  );

  test(
    'Expired cursor triggers a full snapshot only for the background reader',
    () async {
      await seed();
      changes = (_) => 410;
      expect(await service.tryRefreshLocationDelta(), isFalse);
      expect(getCalls('/locations/'), isEmpty);
      all[0] = _row(1, name: 'Восстановлен');
      await service.warmLocations();
      expect(getCalls('/locations/'), hasLength(1));
      expect((await home(1))['name'], 'Восстановлен');
      expect((await checkpoint())?['revision'], 'new');
    },
  );

  for (final failure in [
    409,
    503,
    'cancel',
    'websocket',
    'tenant',
    'offline',
  ]) {
    test(
      'Interrupted changes ($failure) preserve both rows and checkpoint',
      () async {
        await seed();
        if (failure == 'tenant') {
          SharedPreferences.setMockInitialValues({});
          addTearDown(TenantService.clear);
        }
        changes = (r) async {
          if (r.queryParameters['after_id'] == 0) {
            return _page(items: [_row(1, name: 'Промежуточный')], more: true);
          }
          if (failure is int) return failure;
          if (failure == 'cancel') service.cancel();
          if (failure == 'websocket') repo.invalidateSnapshot('saved_location');
          if (failure == 'tenant') await TenantService.setOrganization(17);
          if (failure == 'offline') offline = true;
          return _page(items: [_row(2)]);
        };
        await expectLater(
          service.warmLocations(),
          throwsA(anyOf(isA<DioException>(), isA<SnapshotSuperseded>())),
        );
        expect((await home(1))['name'], 'Дом 1');
        expect((await checkpoint())?['revision'], 'base');
        expect(getCalls('/locations/'), isEmpty);
        if (failure == 409) expect(getCalls(_changes), hasLength(4));
        await cleanStage();
        if (failure == 'cancel') {
          changes = (_) => _page(items: [_row(1, name: 'Новый')]);
          expect(await service.tryRefreshLocationDelta(), true);
          expect((await home(1))['name'], 'Новый');
        }
      },
    );
  }

  test(
    'Invalid order, duplicates, oversized pages, bad revisions and broken cursors are not installed',
    () async {
      await seed();
      for (final invalid in [
        _page(items: [_row(5), _row(1)]),
        _page(items: [_row(1), _row(1)]),
        _page(items: [_row(1)], deleted: [1]),
        _page(deleted: [5, 2]),
        _page(deleted: [-1]),
        _page(items: [_row(1)], next: 2),
        _page(more: true),
        _page(items: [_row(1)], revision: 'other'),
        _page(items: List.generate(501, (i) => _row(i + 1))),
        _page()..remove('deleted_ids'),
      ]) {
        changes = (_) => invalid;
        await expectLater(service.warmLocations(), throwsFormatException);
        expect((await checkpoint())?['revision'], 'base');
        await cleanStage();
      }
      expect(getCalls('/locations/'), isEmpty);
    },
  );

  test(
    'An empty change set can advance the revision without deleting any houses',
    () async {
      await seed();
      changes = (_) => _page();
      await service.warmLocations();
      expect((await checkpoint())?['revision'], 'new');
      expect((await home(1))['name'], 'Дом 1');
      expect(getCalls('/locations/'), isEmpty);
      await cleanStage();
    },
  );

  test(
    'A newer checkpoint installed by another reader wins over late pages',
    () async {
      await seed();
      changes = (_) async {
        await store.putRecords(_snapshots, [
          const OfflineRecord(_key, {
            'revision': 'later',
            'count': 3,
            'ids': 8,
            'supports_delta': true,
          }),
        ]);
        return _page(items: [_row(1, name: 'Устаревший')]);
      };
      await expectLater(
        service.warmLocations(),
        throwsA(isA<SnapshotSuperseded>()),
      );
      expect((await checkpoint())?['revision'], 'later');
      expect((await home(1))['name'], 'Дом 1');
      expect(getCalls('/locations/'), isEmpty);
      await cleanStage();
    },
  );

  test(
    'A repeated ID on the next page is rejected before the active copy changes',
    () async {
      await seed();
      changes = (r) => r.queryParameters['after_id'] == 0
          ? _page(
              items: [_row(1, name: 'Не публиковать')],
              deleted: [2],
              more: true,
            )
          : _page(items: [_row(2)]);
      await expectLater(service.warmLocations(), throwsFormatException);
      expect((await checkpoint())?['revision'], 'base');
      expect((await home(1))['name'], 'Дом 1');
      expect(getCalls('/locations/'), isEmpty);
      await cleanStage();
    },
  );

  test(
    'Missing or inconsistent later pages roll back previously staged changes',
    () async {
      await seed();
      changes = (r) => r.queryParameters['after_id'] == 0
          ? _page(items: [_row(1, name: 'Не публиковать')], more: true)
          : _page(items: [_row(3)], deleted: [2]);
      await expectLater(service.warmLocations(), throwsFormatException);
      expect(getCalls('/locations/'), isEmpty);
      expect((await checkpoint())?['revision'], 'base');
      expect((await home(1))['name'], 'Дом 1');
      expect((await home(2))['name'], 'Дом 2');
      expect(await home(3), isNull);
      await cleanStage();
    },
  );

  test(
    'Missing base row and a valid change repair from a confirmed manifest',
    () async {
      await seed();
      await repo.deleteSavedLocation(5);
      all[0] = _row(1, name: 'Обновлён');
      await service.warmLocations();
      expect(getCalls(_changes), hasLength(1));
      expect(getCalls('/locations/'), hasLength(1));
      expect((await checkpoint())?['revision'], 'new');
      expect((await home(5))['name'], 'Дом 5');
      expect((await home(1))['name'], 'Обновлён');
      await cleanStage();
    },
  );

  for (final deletion in [false, true]) {
    test(
      'Pending edits protect against ${deletion ? 'deletion' : 'update'} and a later retry can finish',
      () async {
        await seed();
        await repo.enqueueChange(
          entityType: 'saved_location',
          entityId: 2,
          actionType: 'update',
          payload: {'name': 'Правка'},
        );
        if (deletion) manifest.addAll({'count': 2, 'ids': 6});
        changes = (r) => r.queryParameters['after_id'] == 0
            ? _page(items: [_row(1, name: 'Изменён')], more: true)
            : deletion
            ? _page(deleted: [2])
            : _page(items: [_row(2, name: 'Удалённый')]);
        await expectLater(
          service.warmLocations(),
          throwsA(isA<SnapshotSuperseded>()),
        );
        expect((await checkpoint())?['revision'], 'base');
        expect((await home(1))['name'], 'Дом 1');
        expect((await home(2))['name'], 'Дом 2');
        expect(getCalls('/locations/'), isEmpty);
        await db.delete(db.pendingChanges).go();
        await service.warmLocations();
        expect((await checkpoint())?['revision'], 'new');
        expect((await home(1))['name'], 'Изменён');
        await cleanStage();
      },
    );
  }

  test(
    'Small map checkpoint requires exact local totals, no unsent edits and a matching transaction',
    () async {
      await repo.saveMapDirectory(null);
      await repo.upsertSavedLocations(
        all.map(SavedLocationResponse.fromJson).toList(),
      );
      expect(
        await service.recordSmallLocationSnapshot(
          revision: 'base',
          count: 3,
          ids: 9,
        ),
        isFalse,
      );
      expect(await checkpoint(), isNull);
      await repo.transaction(() async {
        expect(
          await service.recordSmallLocationSnapshot(
            revision: 'base',
            count: 3,
            ids: 8,
          ),
          isTrue,
        );
      });
      manifest['revision'] = 'new';
      await service.warmLocations();
      expect(mapRefreshes, 0);
      expect(getCalls('/locations/'), isEmpty);
      expect((await home(1))['name'], 'Новый');
      await repo.enqueueChange(
        entityType: 'saved_location',
        entityId: 2,
        actionType: 'update',
        payload: {},
      );
      expect(
        await service.recordSmallLocationSnapshot(
          revision: 'later',
          count: 3,
          ids: 8,
        ),
        isFalse,
      );
      expect((await checkpoint())?['revision'], 'new');
    },
  );

  test(
    '92 715 houses, 10 changes transfer only one delta page and update map totals',
    () async {
      const count = 92715;
      const sum = count * (count + 1) ~/ 2;
      await db.customStatement('''
      WITH RECURSIVE seq(id) AS (
        SELECT 1 UNION ALL SELECT id + 1 FROM seq WHERE id < $count
      )
      INSERT INTO saved_locations(backend_id, name, latitude, longitude, boiler_house_id)
      SELECT id, 'Дом ' || id, $gisPlaceholderLatitude, $gisPlaceholderLongitude, 7 FROM seq
    ''');
      await repo.saveMapDirectory(const LocationDirectory(count, {7: count}));
      await store.putRecords(_snapshots, [
        const OfflineRecord(_key, {
          'revision': 'base',
          'count': count,
          'ids': sum,
          'supports_delta': true,
        }),
      ]);
      manifest.addAll({'count': count, 'ids': sum, 'revision': 'new'});
      changes = (_) => _page(
        items: [
          for (int id = count - 9; id <= count; id++)
            _row(id, name: 'Обновлён $id', boiler: 8),
        ],
      );
      final watch = Stopwatch()..start();
      await service.warmLocations();
      final deltaMs = watch.elapsedMilliseconds;
      expect(calls.map((r) => r.path), ['/locations/count', _changes]);
      expect((await repo.watchMapDirectory().first)?.boilerCounts, {
        7: count - 10,
        8: 10,
      });
      expect((await home(count))['name'], 'Обновлён $count');
      expect((await home(1))['name'], 'Дом 1');
      expect((await checkpoint())?['revision'], 'new');
      calls.clear();
      watch.reset();
      await service.warmLocations();
      expect(calls.map((r) => r.path), ['/locations/count']);
      // ignore: avoid_print
      print(
        '92715 homes, 10 updates, 1 changes page, delta_ms=$deltaMs unchanged_ms=${watch.elapsedMilliseconds}',
      );
      await cleanStage();
    },
  );
}
