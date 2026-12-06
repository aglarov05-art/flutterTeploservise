import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'theme_provider.dart';

part 'map_tile_provider.g.dart';

// ─────────────────────────────────────────────────
// Map tile source enum
// ─────────────────────────────────────────────────

/// Варианты подложки карты, доступные пользователю.
enum MapTileSource {
  openStreetMap,
  cartoVoyager,
  cartoPositron,
  esriSatellite,
  stadiaSmooth,
}

/// Внутренние варианты, включая тёмные версии (не показываются в UI).
enum _ResolvedTile {
  openStreetMap,
  twoGis,
  esriLightGray,
  esriDarkGray,
  esriSatellite,
  esriStreets,
}

// ─────────────────────────────────────────────────
// Tile config — результат резолва
// ─────────────────────────────────────────────────

class MapTileConfig {
  final String urlTemplate;
  final List<String> subdomains;
  final bool needsDarkFilter;
  final int maxNativeZoom;

  const MapTileConfig({
    required this.urlTemplate,
    this.subdomains = const [],
    this.needsDarkFilter = false,
    this.maxNativeZoom = 19,
  });
}

// ─────────────────────────────────────────────────
// Display info for UI
// ─────────────────────────────────────────────────

class MapTileDisplayInfo {
  final MapTileSource source;
  final String displayName;
  final String icon;

  const MapTileDisplayInfo({
    required this.source,
    required this.displayName,
    required this.icon,
  });
}

const mapTileDisplayOptions = [
  MapTileDisplayInfo(source: MapTileSource.openStreetMap, displayName: 'OpenStreetMap', icon: '🗺️'),
  MapTileDisplayInfo(source: MapTileSource.cartoVoyager, displayName: '2ГИС', icon: '🏢'),
  MapTileDisplayInfo(source: MapTileSource.cartoPositron, displayName: 'Минимализм', icon: '⬜'),
  MapTileDisplayInfo(source: MapTileSource.esriSatellite, displayName: 'Спутник', icon: '🛰️'),
  MapTileDisplayInfo(source: MapTileSource.stadiaSmooth, displayName: 'Улицы Esri', icon: '🛣️'),
];

// ─────────────────────────────────────────────────
// URL templates
// ─────────────────────────────────────────────────

MapTileConfig _configFor(_ResolvedTile tile, {required bool isDark}) {
  switch (tile) {
    case _ResolvedTile.openStreetMap:
      // Проксируем через собственный кэширующий nginx-прокси:
      // соблюдаем OSM Tile Usage Policy (User-Agent + кэш 14 дней),
      // гарантируем CORS для Flutter Web и стабильную работу в сетях РФ.
      return MapTileConfig(
        urlTemplate: 'https://standart.teploservis05.ru/tiles/osm/{z}/{x}/{y}.png',
        needsDarkFilter: isDark,
        maxNativeZoom: 19,
      );
    case _ResolvedTile.twoGis:
      return MapTileConfig(
        urlTemplate: 'https://tile{s}.maps.2gis.com/tiles?x={x}&y={y}&z={z}&v=1',
        subdomains: const ['0', '1', '2', '3'],
        needsDarkFilter: isDark,
        maxNativeZoom: 18,
      );
    case _ResolvedTile.esriLightGray:
      return const MapTileConfig(
        urlTemplate:
            'https://server.arcgisonline.com/ArcGIS/rest/services/Canvas/World_Light_Gray_Base/MapServer/tile/{z}/{y}/{x}',
        maxNativeZoom: 16,
      );
    case _ResolvedTile.esriDarkGray:
      return const MapTileConfig(
        urlTemplate:
            'https://server.arcgisonline.com/ArcGIS/rest/services/Canvas/World_Dark_Gray_Base/MapServer/tile/{z}/{y}/{x}',
        maxNativeZoom: 16,
      );
    case _ResolvedTile.esriSatellite:
      return const MapTileConfig(
        urlTemplate:
            'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}',
        maxNativeZoom: 19,
      );
    case _ResolvedTile.esriStreets:
      return MapTileConfig(
        urlTemplate:
            'https://server.arcgisonline.com/ArcGIS/rest/services/World_Street_Map/MapServer/tile/{z}/{y}/{x}',
        needsDarkFilter: isDark,
        maxNativeZoom: 19,
      );
  }
}

/// Резолвит пользовательский выбор → конкретный тайл с учётом темы.
///
/// Публичный helper для юнит-тестов и провайдера.
MapTileConfig resolveMapTileConfig(MapTileSource source, {required bool isDark}) {
  final _ResolvedTile resolved;
  switch (source) {
    case MapTileSource.openStreetMap:
      resolved = _ResolvedTile.openStreetMap;
    case MapTileSource.cartoVoyager:
      resolved = _ResolvedTile.twoGis;
    case MapTileSource.cartoPositron:
      resolved = isDark ? _ResolvedTile.esriDarkGray : _ResolvedTile.esriLightGray;
    case MapTileSource.esriSatellite:
      resolved = _ResolvedTile.esriSatellite;
    case MapTileSource.stadiaSmooth:
      resolved = _ResolvedTile.esriStreets;
  }
  return _configFor(resolved, isDark: isDark);
}

// ─────────────────────────────────────────────────
// Notifier (persisted choice)
// ─────────────────────────────────────────────────

const String _mapTileStorageKey = 'map_tile_source';

@riverpod
class MapTileSourceNotifier extends _$MapTileSourceNotifier {
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(),
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock),
    mOptions: MacOsOptions(accessibility: KeychainAccessibility.first_unlock),
  );

  @override
  MapTileSource build() {
    _load();
    return MapTileSource.openStreetMap;
  }

  Future<void> _load() async {
    try {
      final saved = await _storage.read(key: _mapTileStorageKey);
      if (saved != null) {
        state = MapTileSource.values.firstWhere(
          (e) => e.name == saved,
          orElse: () => MapTileSource.openStreetMap,
        );
      }
    } catch (_) {
      // Ignore read errors — keep default
    }
  }

  Future<void> setSource(MapTileSource source) async {
    state = source;
    try {
      await _storage.write(key: _mapTileStorageKey, value: source.name);
    } catch (_) {
      // Ignore write errors
    }
  }
}

// ─────────────────────────────────────────────────
// Convenience: resolved tile config
// ─────────────────────────────────────────────────

@riverpod
MapTileConfig resolvedMapTileSource(Ref ref) {
  final source = ref.watch(mapTileSourceProvider);
  final isDark = ref.watch(isDarkModeProvider);
  return resolveMapTileConfig(source, isDark: isDark);
}
