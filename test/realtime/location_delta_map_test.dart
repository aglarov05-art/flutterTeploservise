import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/location_directory.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/offline_edit_permission.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/location_service.dart';
import 'package:teploservice_flutter/services/offline_cache_service.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';

Map<String, dynamic> _house(int id, {bool point = true}) => {
  'id': id,
  'name': 'Мира, д. $id',
  'latitude': point ? 42.8 : gisPlaceholderLatitude,
  'longitude': point ? 47.4 : gisPlaceholderLongitude,
  'created_at': '2026-01-01T00:00:00Z',
};

class _Warmer extends Fake implements OfflineCacheService {
  _Warmer(this.refresh);
  final Future<bool> Function() refresh;

  @override
  Future<bool> tryRefreshLocationDelta() => refresh();
}

void main() {
  late AppDatabase db;
  late SyncRepository repo;
  late Dio dio;
  late List<RequestOptions> calls;
  late Object Function(RequestOptions) reply;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = SyncRepository(db);
    calls = [];
    reply = (r) => fail('Unexpected GET ${r.path}');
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

  ProviderContainer container(Future<bool> Function() refresh) {
    final scope = ProviderContainer(
      overrides: [
        canReadOfflineProvider.overrideWithValue(true),
        isOfflineProvider.overrideWithValue(false),
        permissionStateProvider.overrideWithBuild(
          (_, _) => const PermissionSnapshot(
            isLoaded: true,
            permissions: {'saved_location.read': true},
          ),
        ),
        dioProvider.overrideWithValue(dio),
        syncRepositoryProvider.overrideWithValue(repo),
        offlineCacheServiceProvider.overrideWithValue(_Warmer(refresh)),
      ],
    );
    addTearDown(scope.dispose);
    scope.read(canReadOfflineProvider);
    return scope;
  }

  OfflineCacheService realCache() {
    final cache = OfflineCacheService(
      dio: dio,
      repository: repo,
      store: OfflineCacheStore(db),
      hasPermission: (_) => true,
      refreshProfile: () async {},
    );
    addTearDown(cache.dispose);
    return cache;
  }

  test(
    'Малая база получает курсор первого снимка, затем только изменённые строки',
    () async {
      final cache = realCache();
      final service = LocationService(
        dio,
        repo,
        locationCache: () async => cache,
      );
      var revision = 'old';
      reply = (r) {
        final q = r.queryParameters;
        if (r.path == '/locations/count') {
          expect(q['with_revision'], isTrue);
          expect(q['with_delta'], isTrue);
          return {
            'supports_map_only': true,
            'supports_delta': true,
            'revision': revision,
            'count': 2,
            'ids': revision == 'old' ? 3 : 5,
          };
        }
        if (r.path == '/locations/changes') {
          expect(q['since'], 'old');
          expect(q['until'], 'new');
          return {
            'revision': revision,
            'items': [_house(3, point: false)],
            'deleted_ids': [1],
            'next_after_id': 3,
            'has_more': false,
          };
        }
        expect(q['map_only'], isNull);
        return [_house(1), _house(2)];
      };
      await service.refreshMapLocations();
      expect(calls.map((r) => r.path), [
        '/locations/count',
        '/locations/',
        '/locations/count',
      ]);
      calls.clear();
      await cache.warmLocations();
      expect(calls.single.path, '/locations/count');
      revision = 'new';
      calls.clear();
      await service.refreshMapLocations(forceRefresh: true);
      expect(calls.map((r) => r.path), [
        '/locations/count',
        '/locations/changes',
      ]);
      expect(
        (await repo.watchAllLocations().first).map((h) => h.id),
        unorderedEquals([2, 3]),
      );
      expect(await repo.watchMapDirectory().first, isNull);
    },
  );

  test(
    'Большая база с 92 715 адресами обновляет точку и счётчики только по дельте',
    () async {
      await db.customStatement('''
      WITH RECURSIVE seq(id) AS (
        SELECT 1 UNION ALL SELECT id + 1 FROM seq WHERE id < 92715
      )
      INSERT INTO saved_locations(backend_id, name, latitude, longitude)
      SELECT id, 'Мира, д. ' || id, $gisPlaceholderLatitude,
        $gisPlaceholderLongitude FROM seq
    ''');
      await repo.saveMapDirectory(const LocationDirectory(92715, {}));
      await OfflineCacheStore(db).putRecords('offline_location_snapshots', [
        const OfflineRecord('directory-v1', {
          'count': 92715,
          'ids': 92715 * 92716 ~/ 2,
          'revision': 'one',
          'supports_delta': true,
        }),
      ]);
      final cache = realCache();
      final service = LocationService(
        dio,
        repo,
        locationCache: () async => cache,
      );
      reply = (r) {
        if (r.path == '/locations/count') {
          expect(r.queryParameters['with_boiler_counts'], isNull);
          return {
            'supports_delta': true,
            'revision': 'two',
            'count': 92715,
            'ids': 92715 * 92716 ~/ 2,
          };
        }
        expect(r.path, '/locations/changes');
        return {
          'revision': 'two',
          'items': [
            {..._house(92715), 'boiler_house_id': 42},
          ],
          'deleted_ids': [],
          'next_after_id': 92715,
          'has_more': false,
        };
      };
      await service.refreshMapLocations();
      expect(calls.map((r) => r.path), [
        '/locations/count',
        '/locations/changes',
      ]);
      expect(
        (await repo.watchAllLocations(forMap: true).first).single.id,
        92715,
      );
      expect((await repo.watchMapDirectory().first)?.boilerCounts[42], 1);
    },
  );

  test(
    'Старт, восстановление сети и WS делят дельту без повторной выгрузки карты',
    () async {
      var attempted = 0;
      final scope = container(() async {
        final id = ++attempted;
        await repo.upsertSavedLocations([
          SavedLocationResponse.fromJson(_house(id)),
          SavedLocationResponse.fromJson(_house(3, point: false)),
        ]);
        await repo.saveMapDirectory(LocationDirectory(92715, {42: id}));
        return true;
      });
      final service = scope.read(locationServiceProvider);
      await Future.wait([
        for (var i = 0; i < 10; i++) service.refreshMapLocations(),
      ]);
      expect(attempted, 1);
      expect(repo.hasInstalledSnapshot('saved_location'), isTrue);
      expect((await repo.watchAllLocations(forMap: true).first).single.id, 1);
      await service.refreshMapLocations(forceRefresh: true);
      expect(attempted, 2);
      expect((await repo.watchMapDirectory().first)?.boilerCounts[42], 2);
      expect(await repo.watchAllLocations().first, hasLength(3));
      expect(calls, isEmpty);
    },
  );

  for (final large in [true, false]) {
    test(
      'Нет локальной версии: корректный резервный запрос, большой каталог $large',
      () async {
        final scope = container(() async => false);
        await repo.upsertSavedLocations([
          SavedLocationResponse.fromJson(_house(2, point: false)),
        ]);
        reply = (r) => r.path == '/locations/count'
            ? large
                  ? {
                      'count': 92715,
                      'supports_map_only': true,
                      'active_count': 92715,
                      'boiler_counts': {'2': 40},
                    }
                  : {'count': 1}
            : [_house(1)];
        await scope
            .read(locationServiceProvider)
            .refreshMapLocations(forceRefresh: true);
        expect(calls.map((r) => r.path), ['/locations/count', '/locations/']);
        expect(calls.last.queryParameters['map_only'] == true, large);
        expect(await repo.watchAllLocations().first, hasLength(large ? 2 : 1));
        expect(
          (await repo.watchMapDirectory().first)?.boilerCounts[2],
          large ? 40 : null,
        );
      },
    );
  }

  test('Массовое удаление не удаляет оставшиеся локальные дома', () async {
    await repo.upsertSavedLocations([
      for (var i = 1; i <= 2; i++) SavedLocationResponse.fromJson(_house(i)),
    ]);
    final scope = container(() async {
      await repo.deleteSavedLocation(1);
      return true;
    });
    reply = (_) => {'deleted': 1};
    final service = scope.read(locationServiceProvider);
    await service.deleteUnlinkedLocations(dryRun: true);
    expect(await repo.watchAllLocations().first, hasLength(2));
    await service.deleteUnlinkedLocations();
    expect((await repo.watchAllLocations().first).single.id, 2);
    expect(calls.every((r) => r.method == 'POST'), isTrue);
  });

  test(
    'Точечные события обновляют только счётчики крупной базы один раз',
    () async {
      final scope = container(() async => fail('Unexpected full refresh'));
      await repo.saveMapDirectory(const LocationDirectory(92715, {42: 2}));
      scope.read(locationServiceProvider);
      final bus = scope.read(realtimeEventBusProvider);
      reply = (r) => {
        'count': 92715,
        'supports_map_only': true,
        'active_count': 92713,
        'boiler_counts': {'42': 7},
      };
      for (var i = 0; i < 12; i++) {
        bus.publish(
          RealtimeDomainEvent(
            entityType: 'saved_location',
            entityIdInt: i + 1,
            action: RealtimeAction.update,
            rawAction: 'update',
            receivedAt: DateTime.now(),
          ),
        );
      }
      await repo
          .watchMapDirectory()
          .firstWhere((d) => d?.boilerCounts[42] == 7)
          .timeout(const Duration(seconds: 5));
      expect(calls.single.path, '/locations/count');
      expect(calls.single.queryParameters['with_boiler_counts'], isTrue);
    },
  );

  test('Сбой дельты не стирает карту и не инициирует полный GET', () async {
    final scope = container(() async => throw StateError('sync interrupted'));
    await repo.upsertSavedLocations([
      SavedLocationResponse.fromJson(_house(1)),
    ]);
    await expectLater(
      scope.read(locationServiceProvider).refreshMapLocations(),
      throwsStateError,
    );
    expect((await repo.watchAllLocations().first).single.id, 1);
    expect(repo.hasInstalledSnapshot('saved_location'), isFalse);
    expect(calls, isEmpty);
  });
}
