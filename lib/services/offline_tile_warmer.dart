import 'dart:async';
import 'dart:math' as math;
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../database/database.dart';
import '../providers/cached_tile_provider.dart';
import '../providers/connectivity_provider.dart';
import '../providers/map_tile_provider.dart';
import '../utils/app_logger.dart';
import 'background_process_gate.dart';

final offlineTileWarmerProvider = Provider<OfflineTileWarmer>((ref) {
  final gate = ref.read(backgroundProcessGateProvider);
  final warmer = OfflineTileWarmer(
    db: () => ref.read(databaseProvider),
    tileConfig: () => ref.read(resolvedMapTileSourceProvider),
    isOffline: () => ref.read(isOfflineProvider),
    isBackgroundAllowed: () => gate.isBackgroundWorkAllowed,
  );
  gate.registerPauseHook('offline_tile_warmer', (_) => warmer.cancel());
  ref.onDispose(() {
    gate.unregisterPauseHook('offline_tile_warmer');
    warmer.dispose();
  });
  return warmer;
});

/// Ход загрузки карты для работы без сети.
class TileWarmProgress {
  final int done;
  final int total;
  final bool running;

  const TileWarmProgress({this.done = 0, this.total = 0, this.running = false});
}

/// Тайл карты.
@immutable
class TileXYZ {
  final int x, y, z;
  const TileXYZ(this.x, this.y, this.z);

  @override
  bool operator ==(Object other) =>
      other is TileXYZ && other.x == x && other.y == y && other.z == z;

  @override
  int get hashCode => Object.hash(x, y, z);
}

/// OFFLINE (фаза 7): предзагрузка тайлов карты вокруг объектов.
///
/// Тайлы кэшируются при просмотре (CachedTileProviderManager), но район,
/// который пользователь не открывал онлайн, без сети был бы пустым. Здесь
/// загружается обзор всей территории на мелких масштабах и окрестности
/// каждой котельной и дома на крупных.
///
/// Лимит [maxTiles] — тайл в среднем ~20 КБ, 3000 тайлов ≈ 60 МБ.
class OfflineTileWarmer {
  final AppDatabase Function() _db;
  final MapTileConfig Function() _tileConfig;
  final bool Function() _isOffline;
  final bool Function() _isBackgroundAllowed;
  final Future<bool> Function(String url)? _prefetchTileOverride;

  OfflineTileWarmer({
    required AppDatabase Function() db,
    required MapTileConfig Function() tileConfig,
    bool Function()? isOffline,
    bool Function()? isBackgroundAllowed,
    Future<bool> Function(String url)? prefetchTileOverride,
  })  : _db = db,
        _tileConfig = tileConfig,
        _isOffline = isOffline ?? (() => false),
        _isBackgroundAllowed = isBackgroundAllowed ?? (() => true),
        _prefetchTileOverride = prefetchTileOverride;

  static const maxTiles = 3000;

  /// Автоматически — не чаще раза в неделю: тайлы хранятся год.
  static const minInterval = Duration(days: 7);

  static const _lastWarmKey = 'offline_tiles_warmed_at';
  static const _concurrency = 4;
  static const _maxFailuresInRow = 20;

  final progress = ValueNotifier(const TileWarmProgress());
  bool _cancelled = false;
  bool _disposed = false;

  bool get isRunning => !_disposed && progress.value.running;

  bool get _shouldStop => _disposed || _cancelled || _isOffline() || !_isBackgroundAllowed();

  void cancel() => _cancelled = true;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _cancelled = true;
    progress.dispose();
  }

  void _setProgress(TileWarmProgress next) {
    if (!_disposed) progress.value = next;
  }

  /// [force] — кнопка «Загрузить карту»: без проверки интервала и типа сети.
  /// Автоматически грузим только по Wi-Fi/проводу — сотни МБ мобильного
  /// трафика без спроса недопустимы.
  Future<void> warmAroundObjects({bool force = false}) async {
    if (isRunning) return;
    if (_isOffline() || !_isBackgroundAllowed()) {
      logDebug('🗺️ [TileWarm] Skipped — offline or BackgroundProcessGate paused');
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    if (!force) {
      final last = DateTime.tryParse(prefs.getString(_lastWarmKey) ?? '');
      if (last != null && DateTime.now().difference(last) < minInterval) return;
      final net = await Connectivity().checkConnectivity();
      final unmetered = net.contains(ConnectivityResult.wifi) ||
          net.contains(ConnectivityResult.ethernet);
      if (!unmetered) {
        logDebug('🗺️ [TileWarm] Skipped — not on Wi-Fi');
        return;
      }
    }

    if (_isOffline() || !_isBackgroundAllowed()) return;
    final points = await _objectPoints();
    if (points.isEmpty) return;
    final tiles = tilesFor(points, maxTiles: maxTiles);
    final config = _tileConfig();

    _cancelled = false;
    _setProgress(TileWarmProgress(total: tiles.length, running: true));
    logDebug('🗺️ [TileWarm] Prefetching ${tiles.length} tiles');

    var done = 0;
    var index = 0;
    var failuresInRow = 0;
    final prefetchFn = _prefetchTileOverride ?? CachedTileProviderManager.instance.prefetchTile;
    Future<void> worker() async {
      while (!_shouldStop && index < tiles.length) {
        final tile = tiles[index++];
        final ok = await prefetchFn(tileUrl(config, tile));
        if (_shouldStop) {
          _cancelled = true;
          break;
        }
        // Сервер тайлов недоступен (Wi-Fi без интернета, блокировка) —
        // не перебираем тысячи тайлов по таймауту каждый.
        failuresInRow = ok ? 0 : failuresInRow + 1;
        if (failuresInRow >= _maxFailuresInRow) {
          logDebug('🗺️ [TileWarm] Aborted: $failuresInRow failures in a row');
          _cancelled = true;
        }
        done++;
        if (done % 25 == 0 || done == tiles.length) {
          _setProgress(TileWarmProgress(done: done, total: tiles.length, running: true));
        }
      }
    }

    try {
      await Future.wait(List.generate(_concurrency, (_) => worker()));
      if (!_shouldStop) {
        await prefs.setString(_lastWarmKey, DateTime.now().toIso8601String());
      }
    } finally {
      _setProgress(TileWarmProgress(done: done, total: tiles.length, running: false));
      logDebug('🗺️ [TileWarm] Done: $done/${tiles.length}${_shouldStop ? ' (cancelled)' : ''}');
    }
  }

  Future<List<(double, double, bool)>> _objectPoints() async {
    final db = _db();
    final boilers = await db.select(db.boilerHouses).get();
    final houses = await (db.select(db.savedLocations)
          ..where((t) => t.boilerHouseId.isNotNull()))
        .get();
    bool valid(double? lat, double? lon) =>
        lat != null && lon != null && lat != 0 && lon != 0 && lat.abs() < 85;
    return [
      for (final b in boilers)
        if (valid(b.latitude, b.longitude)) (b.latitude!, b.longitude!, true),
      for (final h in houses)
        if (valid(h.latitude, h.longitude)) (h.latitude!, h.longitude!, false),
    ];
  }

  static String tileUrl(MapTileConfig config, TileXYZ t) {
    var url = config.urlTemplate
        .replaceAll('{z}', '${t.z}')
        .replaceAll('{x}', '${t.x}')
        .replaceAll('{y}', '${t.y}');
    if (config.subdomains.isNotEmpty) {
      url = url.replaceAll('{s}', config.subdomains[(t.x + t.y) % config.subdomains.length]);
    }
    return url;
  }

  static int lonToX(double lon, int z) => ((lon + 180) / 360 * (1 << z)).floor();

  static int latToY(double lat, int z) {
    final rad = lat * math.pi / 180;
    return ((1 - math.log(math.tan(rad) + 1 / math.cos(rad)) / math.pi) / 2 * (1 << z)).floor();
  }

  /// Набор тайлов: от мелкого масштаба к крупному, чтобы при срабатывании
  /// лимита пропали детали, а не обзор.
  ///
  /// Точки — (широта, долгота, котельная?). У котельной на крупных
  /// масштабах берётся ещё кольцо соседних тайлов: вокруг неё работают.
  static List<TileXYZ> tilesFor(
    List<(double, double, bool)> points, {
    int maxTiles = OfflineTileWarmer.maxTiles,
  }) {
    final result = <TileXYZ>[];
    final seen = <TileXYZ>{};
    void add(TileXYZ t) {
      if (result.length < maxTiles && seen.add(t)) result.add(t);
    }

    final minLat = points.map((p) => p.$1).reduce(math.min);
    final maxLat = points.map((p) => p.$1).reduce(math.max);
    final minLon = points.map((p) => p.$2).reduce(math.min);
    final maxLon = points.map((p) => p.$2).reduce(math.max);

    // Обзор территории: z10–12, не больше 400 тайлов на уровень.
    for (var z = 10; z <= 12; z++) {
      final x0 = lonToX(minLon, z), x1 = lonToX(maxLon, z);
      final y0 = latToY(maxLat, z), y1 = latToY(minLat, z);
      if ((x1 - x0 + 1) * (y1 - y0 + 1) > 400) break;
      for (var x = x0; x <= x1; x++) {
        for (var y = y0; y <= y1; y++) {
          add(TileXYZ(x, y, z));
        }
      }
    }

    // Окрестности объектов: z13–16.
    for (var z = 13; z <= 16; z++) {
      for (final (lat, lon, isBoiler) in points) {
        final cx = lonToX(lon, z), cy = latToY(lat, z);
        final r = (isBoiler && z <= 15) ? 1 : 0;
        for (var dx = -r; dx <= r; dx++) {
          for (var dy = -r; dy <= r; dy++) {
            add(TileXYZ(cx + dx, cy + dy, z));
          }
        }
      }
    }
    return result;
  }
}
