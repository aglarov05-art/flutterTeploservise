import 'package:universal_io/universal_io.dart';
import 'package:dio/dio.dart';
import 'package:dio_cache_interceptor/dio_cache_interceptor.dart';
import 'package:http_cache_hive_store/http_cache_hive_store.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/painting.dart' show ImageProvider;
import 'package:flutter_map_cache/flutter_map_cache.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:path_provider/path_provider.dart';
import '../utils/app_logger.dart';

/// Офлайн читаем хранилище напрямую. Даже отсутствующий или устаревший
/// тайл не вызывает HTTP-запроса. Прозрачную подложку не сохраняем в Hive.
class OfflineTileProvider extends TileProvider {
  OfflineTileProvider(CacheStore? Function() store) {
    _dio.interceptors.add(InterceptorsWrapper(onRequest: (request, handler) async {
      List<int>? bytes;
      try {
        final key = CacheOptions.defaultCacheKeyBuilder(url: request.uri);
        bytes = (await store()?.get(key))?.content;
      } catch (e) {
        logDebug('⚠️ [TileCache] Не удалось прочитать тайл: $e');
      }
      handler.resolve(Response<List<int>>(
        requestOptions: request,
        statusCode: 200,
        data: bytes == null || bytes.isEmpty ? TileProvider.transparentImage : bytes,
      ));
    }));
  }

  final _dio = Dio();

  @override
  bool get supportsCancelLoading => true;

  @override
  ImageProvider<Object> getImageWithCancelLoadingSupport(
    TileCoordinates coordinates,
    TileLayer options,
    Future<void> cancelLoading,
  ) => CachedImageProvider(
        dio: _dio,
        url: getTileUrl(coordinates, options),
        headers: headers,
        cancelLoading: cancelLoading,
      );
}

/// Singleton that provides a cached [TileProvider] for flutter_map.
///
/// Tiles are stored on disk using Hive. HTTP cache headers from the tile
/// server are respected (ETag / Last-Modified / max-age), so tiles are
/// re-validated only when the server says they've changed.
///
/// При повреждении Hive-бокса кэш автоматически пересоздаётся.
class CachedTileProviderManager {
  CachedTileProviderManager._();
  static final instance = CachedTileProviderManager._();

  /// HTTP-коды ошибок тайл-сервера, при которых отдаём кэшированный тайл
  /// (замена удалённого `hitCacheOnErrorExcept: [401, 403]` в dio_cache_interceptor 4.x).
  static const List<int> _hitCacheOnErrorCodes = [
    404,
    408,
    429,
    500,
    502,
    503,
    504,
  ];

  CacheStore? _store;
  late final TileProvider offlineTileProvider = OfflineTileProvider(() => _store);

  CachedTileProvider _onlineProvider() => CachedTileProvider(
        store: _store!,
        dio: Dio(BaseOptions(
          connectTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 8),
        )),
        maxStale: const Duration(days: 365),
        hitCacheOnErrorCodes: _hitCacheOnErrorCodes,
        hitCacheOnNetworkFailure: true,
      );

  bool _initialized = false;
  String? _cachePath;

  /// Кэшированный экземпляр TileProvider — создаётся один раз
  CachedTileProvider? _cachedProvider;
  TileProvider? _fallbackProvider;

  /// Must be called once at app startup (e.g., in main.dart).
  Future<void> init() async {
    if (_initialized) return;
    // A null Hive path selects IndexedDB in the browser.
    if (!kIsWeb) {
      final dir = await getApplicationSupportDirectory();
      _cachePath = '${dir.path}/map_tile_cache';
    }

    try {
      _store = HiveCacheStore(
        _cachePath,
        hiveBoxName: 'map_tiles',
      );
      _cachedProvider = _onlineProvider();
      _initialized = true;
    } catch (e) {
      // Hive box corrupted at init — удаляем и пересоздаём
      logDebug('⚠️ [TileCache] Hive init failed, clearing corrupted cache: $e');
      await _clearAndReinit();
    }
  }

  /// Удаляет повреждённый кэш и пересоздаёт.
  Future<void> _clearAndReinit() async {
    try {
      await _store?.close();
      _store = null;
      if (!kIsWeb) {
        final cacheDir = Directory(_cachePath!);
        if (await cacheDir.exists()) await cacheDir.delete(recursive: true);
      }
      _store = HiveCacheStore(
        _cachePath,
        hiveBoxName: 'map_tiles',
      );
      _cachedProvider = _onlineProvider();
      _initialized = true;
      logDebug('✅ [TileCache] Cache recreated successfully');
    } catch (e) {
      logDebug('❌ [TileCache] Failed to recreate cache: $e');
      // Fallback — используем NetworkTileProvider без кэша
      _initialized = false;
    }
  }

  /// Returns a [TileProvider] that caches tiles to disk.
  /// Falls back to the default network provider if not yet initialized.
  /// ВАЖНО: возвращает один и тот же экземпляр — без этого FlutterMap
  /// перезагружает все тайлы при каждом rebuild виджета.
  TileProvider get tileProvider {
    if (!_initialized || _cachedProvider == null) {
      _fallbackProvider ??= NetworkTileProvider();
      return _fallbackProvider!;
    }
    return _cachedProvider!;
  }

  /// Pre-загружает тайл в Hive кэш (скачивает через Dio с кэш-интерцептором).
  /// Вызывается фоново для предзагрузки тайлов соседних уровней зума.
  /// Если тайл уже в кэше — Dio вернёт его мгновенно (CachePolicy.forceCache).
  /// Возвращает false, если тайл получить не удалось (для предзагрузки
  /// карты: серия неудач — повод остановиться, а не перебирать тысячи).
  Future<bool> prefetchTile(String url) async {
    if (!_initialized || _cachedProvider == null) return false;
    try {
      await _cachedProvider!.dio.get<List<int>>(
        url,
        options: Options(responseType: ResponseType.bytes),
      );
      return true;
    } catch (e) {
      // HiveError при чтении — кэш повреждён
      if (e.toString().contains('HiveError') || e.toString().contains('corrupted')) {
        logDebug('⚠️ [TileCache] Corrupted cache detected, clearing...');
        _clearAndReinit(); // fire-and-forget
      }
      // Молча игнорируем остальные ошибки предзагрузки
      return false;
    }
  }
}
