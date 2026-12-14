import 'dart:async';

import 'package:dio/dio.dart';
import 'package:dio_cache_interceptor/dio_cache_interceptor.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_map_cache/flutter_map_cache.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/providers/cached_tile_provider.dart';
import 'package:teploservice_flutter/providers/map_tile_provider.dart';
import 'package:teploservice_flutter/services/offline_tile_warmer.dart';

import 'fake_adapter.dart';

void main() {
  test(
    'Слой карты использует точный URL прогрева и не запрашивает отсутствующие тайлы',
    () async {
      final store = MemCacheStore();
      addTearDown(store.close);
      final provider = OfflineTileProvider(() => store);
      const config = MapTileConfig(
        urlTemplate: 'https://tile{s}.test/{z}/{x}/{y}.png',
        subdomains: ['a', 'b', 'c'],
      );
      final layer = TileLayer(
        urlTemplate: config.urlTemplate,
        subdomains: config.subdomains,
        tileProvider: provider,
      );
      const t = TileXYZ(36, 29, 10);
      final url = OfflineTileWarmer.tileUrl(config, t);
      final key = CacheOptions.defaultCacheKeyBuilder(url: Uri.parse(url));
      final now = DateTime.now().toUtc();
      await store.set(
        CacheResponse(
          cacheControl: CacheControl(),
          content: [1, 2, 3],
          date: now,
          eTag: null,
          expires: null,
          headers: null,
          key: key,
          lastModified: null,
          maxStale: null,
          priority: CachePriority.normal,
          requestDate: now,
          responseDate: now,
          url: url,
          statusCode: 200,
        ),
      );
      final server = FakeAdapter();
      Future<List<int>?> read(int x) async {
        final tile =
            provider.getImageWithCancelLoadingSupport(
                  TileCoordinates(x, t.y, t.z),
                  layer,
                  Completer<void>().future,
                )
                as CachedImageProvider;
        tile.dio.httpClientAdapter = server;
        return (await tile.dio.get<List<int>>(
          tile.url,
          options: Options(responseType: ResponseType.bytes),
        )).data;
      }

      expect(await read(t.x), [1, 2, 3]);
      expect(await read(t.x + 1), TileProvider.transparentImage);
      expect(server.calls, isEmpty);
    },
  );
  test('Обзор покрывает удалённые посёлки и не превышает лимит', () {
    final tiles = OfflineTileWarmer.tilesFor([
      (50, 40, false),
      (60, 110, true),
    ]);
    for (final z in [10, 11, 12, 13]) {
      expect(
        tiles,
        contains(
          TileXYZ(
            OfflineTileWarmer.lonToX(110, z),
            OfflineTileWarmer.latToY(60, z),
            z,
          ),
        ),
      );
    }
    expect(OfflineTileWarmer.tilesFor([]), isEmpty);
    expect(tiles.length, lessThanOrEqualTo(OfflineTileWarmer.maxTiles));
  });
  test(
    'Дом без котельной получает карту. Ошибка одного тайла не ставит недельную отметку',
    () async {
      SharedPreferences.setMockInitialValues({});
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      await db
          .into(db.savedLocations)
          .insert(
            SavedLocationsCompanion.insert(
              backendId: const Value(12),
              name: const Value('Мира 3'),
              latitude: const Value(50),
              longitude: const Value(40),
            ),
          );
      final urls = <String>[];
      final warmer = OfflineTileWarmer(
        db: () => db,
        tileConfig: () =>
            const MapTileConfig(urlTemplate: 'https://tiles.test/{z}/{x}/{y}'),
        prefetchTileOverride: (url) async {
          urls.add(url);
          return urls.length != 1;
        },
      );
      addTearDown(warmer.dispose);
      await warmer.warmAroundObjects(force: true);
      expect(urls, isNotEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getKeys(), isEmpty);
      await warmer.warmAroundObjects(force: true);
      expect(prefs.getKeys().single, startsWith('offline_tiles_warmed_at:'));
    },
  );
}
