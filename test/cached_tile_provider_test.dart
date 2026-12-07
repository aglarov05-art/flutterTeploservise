import 'dart:io';

import 'package:dio_cache_interceptor/dio_cache_interceptor.dart';
import 'package:flutter_map_cache/flutter_map_cache.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http_cache_hive_store/http_cache_hive_store.dart';
import 'package:teploservice_flutter/providers/cached_tile_provider.dart';

void main() {
  test('HiveCacheStore (http_cache_hive_store) works with CachedTileProvider',
      () async {
    final tempDir = await Directory.systemTemp.createTemp('hive_tile_cache_');
    HiveCacheStore? store;
    try {
      store = HiveCacheStore(
        tempDir.path,
        hiveBoxName: 'map_tiles_test',
      );
      final provider = CachedTileProvider(
        store: store,
        maxStale: const Duration(days: 365),
        hitCacheOnErrorCodes: const [404, 408, 429, 500, 502, 503, 504],
        hitCacheOnNetworkFailure: true,
      );

      expect(provider.dio.interceptors, isNotEmpty);
      expect(
        provider.dio.interceptors.any((i) => i is DioCacheInterceptor),
        isTrue,
      );
      expect(CachedTileProviderManager.instance.tileProvider, isNotNull);

      final response = CacheResponse(
        cacheControl: CacheControl(),
        content: <int>[1, 2, 3, 4],
        date: DateTime.now().toUtc(),
        eTag: '"test-etag"',
        expires: null,
        headers: null,
        key: 'tile-1-2-3',
        lastModified: null,
        maxStale: DateTime.now().toUtc().add(const Duration(days: 1)),
        priority: CachePriority.normal,
        requestDate: DateTime.now().toUtc(),
        responseDate: DateTime.now().toUtc(),
        url: 'https://tile.example.test/1/2/3.png',
        statusCode: 200,
      );
      await store.set(response);
      final cached = await store.get('tile-1-2-3');
      expect(cached, isNotNull);
      expect(cached!.content, equals(<int>[1, 2, 3, 4]));
    } finally {
      await store?.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    }
  });
}
