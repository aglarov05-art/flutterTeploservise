/// Слой 2.5D/3D-зданий котельных поверх `FlutterMap` (заменяет плоские круглые пины).
///
/// Архитектурная визуализация 3D-зданий на картах (2ГИС / OpenStreetMap / Спутник):
/// - строго вертикальная 2.5D-экструзия `Offset(0, -extrudePx)` без бокового перекоса;
/// - выразительное трёхтонное освещение граней (освещённый фасад / теневой фасад /
///   светлая кровля) + вертикальный градиент ambient occlusion + тонкие линии этажей
///   + световое ребро на переднем углу — здание читается как настоящий 3D-объём;
/// - утопленная площадка кровли с парапетом, технадстройкой и дымовой трубой;
/// - точный 1-в-1 контур из `additionalData['building_polygon']` или автоподбора OSM;
/// - при редактировании (`editingBoilerHouseId`) исходное здание скрывается, чтобы
///   живой 3D-предпросмотр позволял подогнать углы и высоту точно 1-в-1
///   поверх подложки 2ГИС без двоения.
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' hide Path;

import '../../models/boiler_house_models.dart';
import '../../models/location_models.dart';
import '../../models/telemetry_models.dart';
import '../../utils/heating_network_geometry.dart';
import '../../utils/heating_network_styles.dart';
import 'boiler_map_telemetry.dart';

final RegExp _postalCodePartRe = RegExp(r'^\d{6}$');
final RegExp _regionPartRe = RegExp(
  r'^(респ\.?|республика)\s+.+$|^.+\s+(респ\.?|республика|обл\.?|область|край)$',
  caseSensitive: false,
);
final RegExp _cityPartRe = RegExp(r'^(г\.?|город)\s+.+$', caseSensitive: false);

/// Убирает из полного адреса только формальный префикс (индекс, регион, город),
/// сохраняя ПОЛНОЕ название улицы, микрорайона, номера дома и корпуса без `…`.
String formatMapStreetAddress(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  final parts = trimmed
      .split(',')
      .map((p) => p.trim())
      .where((p) => p.isNotEmpty)
      .toList();
  if (parts.length <= 1) return trimmed;

  var start = 0;
  while (start < parts.length - 1) {
    final p = parts[start];
    if (_postalCodePartRe.hasMatch(p) ||
        _regionPartRe.hasMatch(p) ||
        _cityPartRe.hasMatch(p)) {
      start++;
    } else {
      break;
    }
  }
  final cleaned = parts.sublist(start).join(', ');
  return cleaned.isNotEmpty ? cleaned : trimmed;
}

/// Полная компактная подпись котельной на 3D-карте (без обрезки `…`):
/// объединяет номер участка (`К-N`) и полный адрес котельной.
String formatMapBoilerRoofLabel(BoilerHouseResponse bh) {
  final cleanAddr = formatMapStreetAddress(bh.address);
  final site = bh.siteNumber?.trim() ?? '';
  if (site.isEmpty) return cleanAddr;
  final prefix = 'К-$site';
  if (cleanAddr.isEmpty) return prefix;
  if (cleanAddr.toLowerCase().startsWith(prefix.toLowerCase())) {
    return cleanAddr;
  }
  return '$prefix · $cleanAddr';
}

/// Проверяет, описывают ли два экранных 3D-полигона одно и то же здание
/// (например, встроенная/пристроенная котельная и МКД/школа/детсад с общим OSM-контуром).
bool doBuildingFootprintsOverlapSameBuilding(
  List<Offset> polyA,
  Offset centerA,
  List<Offset> polyB,
  Offset centerB,
) {
  if (polyA.length < 3 || polyB.length < 3) return false;
  final centerDist = (centerA - centerB).distance;
  if (centerDist > 10.0) return false;
  if (polyA.length == polyB.length) {
    var allClose = true;
    for (int i = 0; i < polyA.length; i++) {
      if ((polyA[i] - polyB[i]).distance > 2.5) {
        allClose = false;
        break;
      }
    }
    if (allClose) return true;
  }
  return centerDist <= 6.0 &&
      pointInScreenPolygon(centerA, polyB) &&
      pointInScreenPolygon(centerB, polyA);
}

int _buildingStatusPriority(String status) => switch (status) {
  'full' => 2,
  'partial' => 1,
  _ => 0,
};

Offset _projectPoint(MapCamera camera, LatLng p) {
  final sp = camera.latLngToScreenPoint(p);
  return Offset(sp.x, sp.y);
}

bool _validCenter(double lat, double lon) =>
    (lat != 0 || lon != 0) && lat.abs() <= 90 && lon.abs() <= 180;

double _smoothstep(double t) {
  t = t.clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}

/// Совмещаем периметры по верхней точке и обходим их в одном направлении.
/// Добавляем изломы ромба только в интервале плавного перехода.
List<Offset> _blendFootprint(
  List<Offset> compact,
  List<Offset> ring,
  double t,
) {
  final top = ring.reduce((a, b) => a.dy <= b.dy ? a : b);
  final first = ring.indexOf(top);
  final n = ring.length;
  final step = signedScreenArea(ring) > 0 ? 1 : -1;
  final path = [for (var i = 0; i <= n; i++) ring[(first + i * step) % n]];
  final arc = [0.0];
  for (var i = 1; i <= n; i++) {
    arc.add(arc.last + (path[i] - path[i - 1]).distance);
  }
  if (arc.last < 1e-4) return compact;
  final result = <Offset>[];
  var corner = 1;
  for (var i = 0; i < n; i++) {
    final pos = 4 * arc[i] / arc.last;
    final next = 4 * arc[i + 1] / arc.last;
    if (next - pos < 1e-7) continue;
    final a = pos.floor();
    final marker = Offset.lerp(compact[a], compact[(a + 1) % 4], pos - a)!;
    result.add(Offset.lerp(marker, path[i], t)!);
    while (corner < 4 && corner <= next) {
      if (next - corner > 1e-7 && corner - pos > 1e-7) {
        final real = Offset.lerp(
          path[i],
          path[i + 1],
          (corner - pos) / (next - pos),
        );
        result.add(Offset.lerp(compact[corner], real, t)!);
      }
      corner++;
    }
  }
  return result;
}

typedef _Footprint = ({List<Offset> base, double extrude, bool real});

_Footprint _projectFootprint({
  required MapCamera camera,
  required LatLng center,
  required List<LatLng>? ring,
  required double heightM,
  required double lift,
  HouseBuildingKind? kind,
}) {
  final private = kind == HouseBuildingKind.privateHouse;
  final mkd = kind == HouseBuildingKind.mkd;
  // На обзорном масштабе плотный квартал не сливается в один объём.
  final minimumScale = kind == null ? .48 : .22;
  final scale =
      minimumScale + (1 - minimumScale) * _smoothstep((camera.zoom - 13) / 2);
  final compactHeight = scale * (private ? 7.5 : (mkd ? 13.5 : 10.5));
  final anchor = _projectPoint(camera, center);
  final rx = scale * (private ? 9.0 : (mkd ? 11.2 : 11.0));
  final ry = scale * (private ? 5.8 : 6.8);
  List<Offset> compact(Offset c) => [
    c - Offset(0, ry),
    c + Offset(rx, 0),
    c + Offset(0, ry),
    c - Offset(rx, 0),
  ];

  if (ring != null &&
      ring.length >= 3 &&
      camera.zoom > 13.5 &&
      (minDistanceToGeoRingM(center, ring) <= 20 ||
          haversineDistanceM(center, polygonCentroid(ring)) < 1)) {
    final projected = ring.map((p) => _projectPoint(camera, p)).toList();
    final span = screenRingBounds(projected).longestSide;
    final t = _smoothstep(
      math.min((camera.zoom - 13.5) / 2.5, (span - 7) / 13),
    );
    if (t > 0) {
      final height =
          (metersToScreenPixels(
                    meters: heightM,
                    latitudeDeg: center.latitude,
                    zoom: camera.zoom,
                  ) *
                  0.9)
              .clamp(
                private ? 6.0 : (mkd ? 10.0 : 8.0),
                private ? 48.0 : 145.0,
              );
      return (
        base: t >= 1
            ? projected
            : _blendFootprint(compact(anchor), projected, t),
        extrude: compactHeight + (height - compactHeight) * t + lift,
        real: true,
      );
    }
  }
  return (base: compact(anchor), extrude: compactHeight + lift, real: false);
}

sealed class _ScreenBuilding {
  final List<Offset> basePolygon;
  final List<Offset> roofPolygon;
  final Offset baseCenter;
  late final Offset roofCenter = baseCenter - Offset(0, extrudePx);
  final double extrudePx;
  final double heightM;
  final bool hasRealFootprint;
  final bool detailed;

  _ScreenBuilding(_Footprint footprint, this.heightM, this.detailed)
    : basePolygon = footprint.base,
      roofPolygon = [
        for (final p in footprint.base) p - Offset(0, footprint.extrude),
      ],
      baseCenter = screenPolygonCentroid(footprint.base),
      extrudePx = footprint.extrude,
      hasRealFootprint = footprint.real;

  late final List<BuildingWall> walls = visibleBuildingWalls(basePolygon);
  late final Path silhouette = _solidVolume(basePolygon, roofPolygon, walls);
  late final Rect roofBounds = screenRingBounds(roofPolygon);
  late final Rect bounds = Rect.fromLTRB(
    roofBounds.left,
    topY,
    roofBounds.right,
    roofBounds.bottom + extrudePx,
  ).inflate(3);

  double get topY;
  bool onRoof(Offset pt);

  bool hitTest(Offset pt) {
    if (!bounds.contains(pt)) return false;
    if (onRoof(pt)) return true;
    for (final w in walls) {
      if (pointInScreenPolygon(pt, [
        basePolygon[w.i],
        basePolygon[w.next],
        roofPolygon[w.next],
        roofPolygon[w.i],
      ])) {
        return true;
      }
    }
    return false;
  }
}

/// На П-образной крыше центроид может оказаться в проёме. В этом случае
/// выбираем центр самого широкого интервала горизонтального сечения.
Offset _chimneyAnchor(List<Offset> roof, Offset desired) {
  if (pointInScreenPolygon(desired, roof)) return desired;
  final bounds = screenRingBounds(roof);
  var best = roof.first;
  var width = 0.0;
  for (final fraction in [.5, .25, .75, .1, .9]) {
    final y = bounds.top + fraction * bounds.height;
    final xs = <double>[];
    for (var i = 0; i < roof.length; i++) {
      final a = roof[i];
      final b = roof[(i + 1) % roof.length];
      if ((a.dy > y) == (b.dy > y)) continue;
      xs.add(a.dx + (b.dx - a.dx) * (y - a.dy) / (b.dy - a.dy));
    }
    xs.sort();
    for (var i = 1; i < xs.length; i += 2) {
      if (xs[i] - xs[i - 1] > width) {
        width = xs[i] - xs[i - 1];
        best = Offset((xs[i] + xs[i - 1]) / 2, y);
      }
    }
  }
  return best;
}

class Boiler3DScreenGeometry extends _ScreenBuilding {
  final BoilerHouseResponse boilerHouse;
  Boiler3DScreenGeometry._(
    this.boilerHouse,
    super.footprint,
    super.heightM,
    super.detailed,
  );

  late final double stackH = hasRealFootprint
      ? (extrudePx * 0.48).clamp(8.0, 20.0)
      : extrudePx * .76;
  late final double stackW = hasRealFootprint
      ? (extrudePx * 0.16).clamp(3.2, 5.8)
      : extrudePx * .30;
  late final Offset chimneyBase = _chimneyAnchor(
    roofPolygon,
    hasRealFootprint
        ? roofCenter + Offset(stackW * 1.1, -stackW * 0.4)
        : roofCenter,
  );
  late final Offset chimneyTop = chimneyBase - Offset(0, stackH);
  @override
  double get topY => math.min(roofBounds.top, chimneyTop.dy - stackW * .2);
  @override
  bool onRoof(Offset pt) =>
      pointInScreenPolygon(pt, roofPolygon) ||
      (pt.dy >= chimneyTop.dy - stackW * .2 &&
          pt.dy <= chimneyBase.dy &&
          (pt.dx - chimneyTop.dx).abs() <=
              stackW * (.4 + .14 * (pt.dy - chimneyTop.dy) / stackH));
}

Boiler3DScreenGeometry computeBoiler3DScreenGeometry({
  required BoilerHouseResponse boilerHouse,
  required MapCamera camera,
  List<LatLng>? fallbackDetectedPolygon,
  double? fallbackDetectedHeightM,
  double liftPx = 0.0,
}) {
  final saved = cachedBuildingPolygon(boilerHouse.additionalData);
  final height = saved == null && fallbackDetectedHeightM != null
      ? fallbackDetectedHeightM
      : parseBoilerBuildingHeightM(boilerHouse.additionalData);
  return Boiler3DScreenGeometry._(
    boilerHouse,
    _projectFootprint(
      center: LatLng(boilerHouse.latitude, boilerHouse.longitude),
      camera: camera,
      ring: saved ?? fallbackDetectedPolygon,
      heightM: height,
      lift: liftPx,
    ),
    height,
    camera.zoom >= 16,
  );
}

class House3DScreenGeometry extends _ScreenBuilding {
  final SavedLocationResponse location;
  final HouseBuildingKind kind;

  House3DScreenGeometry._(
    this.location,
    this.kind,
    super.footprint,
    super.heightM,
    super.detailed,
  );

  double get ridgeLiftPx => kind == HouseBuildingKind.privateHouse
      ? (hasRealFootprint ? (extrudePx * 0.50).clamp(5.5, 22.0) : 7.0)
      : 0.0;

  late final PitchedRoofGeometry? pitch = detailed && ridgeLiftPx > 0
      ? PitchedRoofGeometry(
          roofPolygon,
          ridgeLiftPx,
          detailed: detailed,
          compact: !hasRealFootprint,
        )
      : null;
  @override
  double get topY => pitch?.topY ?? roofBounds.top;
  @override
  bool onRoof(Offset pt) =>
      pitch?.contains(pt) ?? pointInScreenPolygon(pt, roofPolygon);
}

House3DScreenGeometry computeHouse3DScreenGeometry({
  required SavedLocationResponse location,
  required MapCamera camera,
  List<LatLng>? fallbackDetectedPolygon,
  double? fallbackDetectedHeightM,
  double liftPx = 0.0,
}) {
  final kind = resolveHouseBuildingKind(location);
  final saved = cachedBuildingPolygon(location.additionalData);
  final double height;
  if (saved != null &&
      location.additionalData?[kBoilerBuildingHeightMKey] != null) {
    height = parseBoilerBuildingHeightM(
      location.additionalData,
      maxHeightM: 75,
    );
  } else if (fallbackDetectedHeightM != null && location.floors == null) {
    height = kind == HouseBuildingKind.privateHouse
        ? fallbackDetectedHeightM.clamp(4.0, 9.0)
        : fallbackDetectedHeightM;
  } else {
    height = resolveHouseDefaultHeightM(location);
  }
  return House3DScreenGeometry._(
    location,
    kind,
    _projectFootprint(
      center: LatLng(location.latitude, location.longitude),
      camera: camera,
      ring: saved ?? fallbackDetectedPolygon,
      heightM: height,
      lift: liftPx,
      kind: kind,
    ),
    height,
    camera.zoom >= 16,
  );
}

/// Точный hit-test по 3D-домам (МКД и частным домам).
SavedLocationResponse? findHouse3DAtScreenPoint({
  required Offset screenPoint,
  required MapCamera camera,
  required List<SavedLocationResponse> houses,
  Map<int, List<LatLng>> autoDetectedPolygons = const {},
  Map<int, double> autoDetectedHeightsM = const {},
  int? filterBoilerHouseId,
  double fallbackRadiusPt = 22.0,
}) {
  final geoms = <House3DScreenGeometry>[];
  for (final loc in houses) {
    if (filterBoilerHouseId != null &&
        loc.boilerHouseId != filterBoilerHouseId) {
      continue;
    }
    if (!_validCenter(loc.latitude, loc.longitude)) continue;
    geoms.add(
      computeHouse3DScreenGeometry(
        location: loc,
        camera: camera,
        fallbackDetectedPolygon: autoDetectedPolygons[loc.id],
        fallbackDetectedHeightM: autoDetectedHeightsM[loc.id],
      ),
    );
  }

  geoms.sort((a, b) => b.baseCenter.dy.compareTo(a.baseCenter.dy));

  for (final g in geoms) {
    if (g.hitTest(screenPoint)) {
      return g.location;
    }
  }

  SavedLocationResponse? best;
  double bestDist = fallbackRadiusPt;
  for (final g in geoms) {
    final d = math.min(
      (screenPoint - g.roofCenter).distance,
      (screenPoint - g.baseCenter).distance,
    );
    if (d <= bestDist) {
      bestDist = d;
      best = g.location;
    }
  }
  return best;
}

/// Точный hit-test по 3D-зданиям котельных (кровля + стены + основание + буфер вокруг центра).
BoilerHouseResponse? findBoiler3DAtScreenPoint({
  required Offset screenPoint,
  required MapCamera camera,
  required List<BoilerHouseResponse> boilerHouses,
  Map<int, List<LatLng>> autoDetectedPolygons = const {},
  Map<int, double> autoDetectedHeightsM = const {},
  int? filterBoilerHouseId,
  double fallbackRadiusPt = 24.0,
}) {
  final geoms = <Boiler3DScreenGeometry>[];
  for (final bh in boilerHouses) {
    if (filterBoilerHouseId != null && bh.id != filterBoilerHouseId) continue;
    if (!_validCenter(bh.latitude, bh.longitude)) continue;
    geoms.add(
      computeBoiler3DScreenGeometry(
        boilerHouse: bh,
        camera: camera,
        fallbackDetectedPolygon: autoDetectedPolygons[bh.id],
        fallbackDetectedHeightM: autoDetectedHeightsM[bh.id],
      ),
    );
  }

  geoms.sort((a, b) => b.baseCenter.dy.compareTo(a.baseCenter.dy));

  for (final g in geoms) {
    if (g.hitTest(screenPoint)) {
      return g.boilerHouse;
    }
  }

  BoilerHouseResponse? best;
  double bestDist = fallbackRadiusPt;
  for (final g in geoms) {
    final d = math.min(
      (screenPoint - g.roofCenter).distance,
      (screenPoint - g.baseCenter).distance,
    );
    if (d <= bestDist) {
      bestDist = d;
      best = g.boilerHouse;
    }
  }
  return best;
}

/// Слой `FlutterMap`, рисующий все видимые 3D-котельные и живой 3D-предпросмотр
/// при рисовании/подгонке 3D-здания на карте.
class Boiler3DBuildingLayer extends StatefulWidget {
  final List<BoilerHouseResponse> boilerHouses;
  final Map<int, String> colorStatuses;
  final Map<int, List<LatLng>> autoDetectedPolygons;
  final Map<int, double> autoDetectedHeightsM;
  final List<SavedLocationResponse> houses;
  final Map<int, String> houseColorStatuses;
  final Map<int, List<LatLng>> autoDetectedHousePolygons;
  final Map<int, double> autoDetectedHouseHeightsM;
  final int? filterBoilerHouseId;
  final int? selectedBoilerHouseId;
  final int? hoveredBoilerHouseId;
  final Set<int> hoveredConnectedHouseIds;
  final int? selectedHouseId;
  final int? hoveredHouseId;
  final int? editingBoilerHouseId;
  final int? editingHouseId;
  final List<LatLng> draftBuildingPoints;
  final LatLng? draftAimPoint;
  final double draftBuildingHeightM;
  final bool isDrawingBuilding;
  final bool isDrawingHouse;
  final HouseBuildingKind draftHouseKind;
  final bool isDraftBuildingClosed;
  final bool isDraftRectangle;
  final Map<int, TelemetryOverviewModel> telemetry;

  const Boiler3DBuildingLayer({
    super.key,
    required this.boilerHouses,
    required this.colorStatuses,
    this.autoDetectedPolygons = const {},
    this.autoDetectedHeightsM = const {},
    this.houses = const [],
    this.houseColorStatuses = const {},
    this.autoDetectedHousePolygons = const {},
    this.autoDetectedHouseHeightsM = const {},
    this.filterBoilerHouseId,
    this.selectedBoilerHouseId,
    this.hoveredBoilerHouseId,
    this.hoveredConnectedHouseIds = const {},
    this.selectedHouseId,
    this.hoveredHouseId,
    this.editingBoilerHouseId,
    this.editingHouseId,
    this.draftBuildingPoints = const [],
    this.draftAimPoint,
    this.draftBuildingHeightM = kDefaultBoilerBuildingHeightM,
    this.isDrawingBuilding = false,
    this.isDrawingHouse = false,
    this.draftHouseKind = HouseBuildingKind.mkd,
    this.isDraftBuildingClosed = false,
    this.isDraftRectangle = false,
    this.telemetry = const {},
  });

  @override
  Boiler3DBuildingLayerState createState() => Boiler3DBuildingLayerState();
}

typedef Building3DHit = ({
  BoilerHouseResponse? boilerHouse,
  SavedLocationResponse? house,
  double extrudePx,
  bool onRoof,
});

class Boiler3DBuildingLayerState extends State<Boiler3DBuildingLayer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _clock = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2800),
  );
  final _labels = _TextCache();
  _BuildingScene? _scene;

  /// Подписи участков рисуются ниже зданий. К моменту paint все слои уже
  /// построены, и здесь доступна проекция текущего кадра, включая поворот.
  bool coversPipeLabel(Rect box) => _scene?.obstacles.overlaps(box) ?? false;

  /// Проверяем те же видимые грани в обратном порядке отрисовки. Допуск
  /// для компактных объёмов применяется после проверки всех точных попаданий.
  Building3DHit? hitTestBuilding(Offset point, {double fallbackRadiusPt = 0}) {
    final scene = _scene;
    if (scene == null) return null;
    _ScreenBuilding? nearest;
    var best = fallbackRadiusPt;
    for (final item in scene.items.reversed) {
      final g = item.geometry;
      if (g.hitTest(point)) {
        nearest = g;
        break;
      }
      if (best > 0 && !g.hasRealFootprint) {
        final d = math.min(
          (g.baseCenter - point).distance,
          (g.roofCenter - point).distance,
        );
        if (d < best) {
          best = d;
          nearest = g;
        }
      }
    }
    if (nearest == null) return null;
    return (
      boilerHouse: nearest is Boiler3DScreenGeometry
          ? nearest.boilerHouse
          : null,
      house: nearest is House3DScreenGeometry ? nearest.location : null,
      extrudePx: nearest.extrudePx,
      onRoof: nearest.onRoof(point),
    );
  }

  @override
  void dispose() {
    _clock.dispose();
    _labels.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final camera = MapCamera.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final old = _scene;
    final scene = _scene = old != null && old.matches(widget, camera)
        ? old
        : _BuildingScene(widget, camera);
    final animate =
        scene.effects.isNotEmpty && !MediaQuery.disableAnimationsOf(context);
    if (animate && !_clock.isAnimating) {
      _clock.repeat();
    } else if (!animate && _clock.isAnimating) {
      _clock.stop();
    }
    // При пульсации меняются только ореол и дымка. Дорогостоящие грани,
    // размерные надписи и сетка размещения не зависят от тактов анимации.
    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(
            child: CustomPaint(
              painter: _Boiler3DBuildingPainter(scene, isDark),
            ),
          ),
          if (animate)
            RepaintBoundary(
              child: CustomPaint(painter: _EffectsPainter(scene, _clock)),
            ),
          RepaintBoundary(
            child: CustomPaint(
              painter: _OverlayPainter(
                widget,
                scene,
                isDark,
                _labels,
                Theme.of(context).textTheme.bodyMedium?.fontFamily,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

typedef _MapItem = ({
  _ScreenBuilding geometry,
  int id,
  String status,
  bool selected,
  bool hovered,
  bool direct,
  bool dimmed,
  TelemetryOverviewModel? telemetry,
});

bool _emitting(_MapItem item) =>
    item.geometry is Boiler3DScreenGeometry &&
    item.geometry.detailed &&
    item.status != 'full' &&
    item.telemetry?.isLive == true &&
    (item.telemetry?.thermalPowerGcalH ?? 0) > 0;

// Полигон может заходить на карту даже при невидимом центре здания.
// Границы сохраняются вместе с неизменяемым списком точек.
final _ringBounds = Expando<Rect>('building_bounds');

Rect _geoBox(List<LatLng> points) =>
    screenRingBounds([for (final p in points) Offset(p.longitude, p.latitude)]);

class _BuildingScene {
  final Boiler3DBuildingLayer source;
  final MapCamera camera;
  // OSM дополняется по мере загрузки, поэтому фиксируем снимок при построении.
  final Map<int, List<LatLng>> boilerRings;
  final Map<int, List<LatLng>> houseRings;
  final Map<int, double> boilerHeights;
  final Map<int, double> houseHeights;
  final List<_MapItem> items = [];
  // Строим индекс только при наличии подписей на текущем масштабе.
  late final RoofLabelGrid obstacles = _indexVolumes();

  RoofLabelGrid _indexVolumes() {
    final grid = RoofLabelGrid();
    final size = camera.nonRotatedSize;
    final view = Rect.fromLTWH(0, 0, size.x, size.y);
    for (final item in items) {
      final g = item.geometry;
      if (g.bounds.overlaps(view)) grid.reserve(g.bounds.intersect(view));
    }
    return grid;
  }

  late final effects = items
      .where(
        (it) =>
            !it.dimmed &&
            (_buildingStatusPriority(it.status) > 0 || _emitting(it)),
      )
      .toList();

  _BuildingScene(this.source, this.camera)
    : boilerRings = Map.of(source.autoDetectedPolygons),
      houseRings = Map.of(source.autoDetectedHousePolygons),
      boilerHeights = Map.of(source.autoDetectedHeightsM),
      houseHeights = Map.of(source.autoDetectedHouseHeightsM) {
    final size = camera.nonRotatedSize;
    final view = Rect.fromLTWH(0, 0, size.x, size.y).inflate(120);
    // Отсекаем дальние кварталы до расчёта метрических расстояний,
    // проекции всех стен и выбора типа дома. Запас учитывает высоту и дымку.
    final expanded = view.inflate(210);
    final area = _geoBox([
      camera.offsetToCrs(expanded.topLeft),
      camera.offsetToCrs(expanded.topRight),
      camera.offsetToCrs(expanded.bottomLeft),
      camera.offsetToCrs(expanded.bottomRight),
    ]);
    bool near(
      double lat,
      double lon,
      Map<String, dynamic>? data,
      List<LatLng>? fallback,
    ) {
      if (!_validCenter(lat, lon)) return false;
      if (area.contains(Offset(lon, lat))) return true;
      if (camera.zoom <= 13.5) return false;
      final ring = cachedBuildingPolygon(data) ?? fallback;
      if (ring == null || ring.length < 3) return false;
      final bounds = _ringBounds[ring] ??= _geoBox(ring);
      return area.overlaps(bounds);
    }

    bool visible(_ScreenBuilding g) {
      final r = g.roofBounds;
      return view.overlaps(
        Rect.fromLTRB(r.left, r.top - 35, r.right, r.bottom + g.extrudePx),
      );
    }

    final hoveredBoiler = source.hoveredBoilerHouseId;
    final filter = source.filterBoilerHouseId;
    for (final bh in source.boilerHouses) {
      if (filter != null && bh.id != filter) continue;
      if (source.isDrawingBuilding &&
          !source.isDrawingHouse &&
          source.editingBoilerHouseId == bh.id) {
        continue;
      }
      if (!near(
        bh.latitude,
        bh.longitude,
        bh.additionalData,
        boilerRings[bh.id],
      )) {
        continue;
      }
      final selected = bh.id == source.selectedBoilerHouseId;
      final hover = bh.id == hoveredBoiler;
      final g = computeBoiler3DScreenGeometry(
        boilerHouse: bh,
        camera: camera,
        fallbackDetectedPolygon: boilerRings[bh.id],
        fallbackDetectedHeightM: boilerHeights[bh.id],
        liftPx: selected ? 2.5 : (hover ? 2 : 0),
      );
      if (!visible(g)) continue;
      items.add((
        geometry: g,
        id: bh.id,
        status: source.colorStatuses[bh.id] ?? 'normal',
        selected: selected,
        hovered: hover,
        direct: hover,
        dimmed: hoveredBoiler != null && !hover && !selected,
        telemetry: source.telemetry[bh.id],
      ));
    }

    final boilers = items.toList();
    for (final loc in source.houses) {
      if (filter != null && loc.boilerHouseId != filter) continue;
      if (source.isDrawingBuilding &&
          source.isDrawingHouse &&
          source.editingHouseId == loc.id) {
        continue;
      }
      if (!near(
        loc.latitude,
        loc.longitude,
        loc.additionalData,
        houseRings[loc.id],
      )) {
        continue;
      }
      final status = source.houseColorStatuses[loc.id] ?? 'normal';
      final selected = loc.id == source.selectedHouseId;
      final direct = loc.id == source.hoveredHouseId;
      final hover =
          direct ||
          hoveredBoiler != null &&
              (loc.boilerHouseId == hoveredBoiler ||
                  source.hoveredConnectedHouseIds.contains(loc.id));
      final g = computeHouse3DScreenGeometry(
        location: loc,
        camera: camera,
        fallbackDetectedPolygon: houseRings[loc.id],
        fallbackDetectedHeightM: houseHeights[loc.id],
        liftPx: selected ? 2.2 : (hover ? 1.8 : 0),
      );
      if (!visible(g)) continue;
      // Дубликаты общего контура встроенной котельной скрываем и в hit-test.
      if (g.hasRealFootprint &&
          !selected &&
          !direct &&
          boilers.any(
            (b) =>
                b.geometry.hasRealFootprint &&
                _buildingStatusPriority(b.status) >=
                    _buildingStatusPriority(status) &&
                doBuildingFootprintsOverlapSameBuilding(
                  b.geometry.basePolygon,
                  b.geometry.baseCenter,
                  g.basePolygon,
                  g.baseCenter,
                ),
          )) {
        continue;
      }
      items.add((
        geometry: g,
        id: loc.id,
        status: status,
        selected: selected,
        hovered: hover,
        direct: direct,
        dimmed: hoveredBoiler != null && !hover && !selected,
        telemetry: null,
      ));
    }

    items.sort((a, b) {
      if (a.dimmed != b.dimmed) return a.dimmed ? -1 : 1;
      final y = a.geometry.baseCenter.dy.compareTo(b.geometry.baseCenter.dy);
      if (y != 0) return y;
      final rank = _buildingStatusPriority(
        a.status,
      ).compareTo(_buildingStatusPriority(b.status));
      if (rank != 0) return rank;
      if (a.geometry.runtimeType != b.geometry.runtimeType) {
        return a.geometry is Boiler3DScreenGeometry ? 1 : -1;
      }
      return a.id.compareTo(b.id);
    });
  }

  bool matches(Boiler3DBuildingLayer w, MapCamera cam) =>
      camera == cam &&
      source.filterBoilerHouseId == w.filterBoilerHouseId &&
      source.selectedBoilerHouseId == w.selectedBoilerHouseId &&
      source.selectedHouseId == w.selectedHouseId &&
      source.hoveredHouseId == w.hoveredHouseId &&
      source.hoveredBoilerHouseId == w.hoveredBoilerHouseId &&
      source.editingHouseId == w.editingHouseId &&
      source.editingBoilerHouseId == w.editingBoilerHouseId &&
      source.isDrawingBuilding == w.isDrawingBuilding &&
      source.isDrawingHouse == w.isDrawingHouse &&
      setEquals(source.hoveredConnectedHouseIds, w.hoveredConnectedHouseIds) &&
      listEquals(source.boilerHouses, w.boilerHouses) &&
      listEquals(source.houses, w.houses) &&
      mapEquals(source.colorStatuses, w.colorStatuses) &&
      mapEquals(source.houseColorStatuses, w.houseColorStatuses) &&
      mapEquals(source.telemetry, w.telemetry) &&
      mapEquals(boilerRings, w.autoDetectedPolygons) &&
      mapEquals(houseRings, w.autoDetectedHousePolygons) &&
      mapEquals(boilerHeights, w.autoDetectedHeightsM) &&
      mapEquals(houseHeights, w.autoDetectedHouseHeightsM);
}

class _EffectsPainter extends CustomPainter {
  _EffectsPainter(this.scene, this.clock) : super(repaint: clock);
  final _BuildingScene scene;
  final Animation<double> clock;

  @override
  void paint(Canvas canvas, Size size) {
    final pulse = 0.5 - 0.5 * math.cos(clock.value * 2 * math.pi);
    for (final it in scene.effects) {
      final g = it.geometry;
      if (_buildingStatusPriority(it.status) > 0) {
        final color = it.status == 'full'
            ? const Color(0xFFEF4444)
            : const Color(0xFFF97316);
        for (final wall in g.walls) {
          canvas.drawLine(
            g.basePolygon[wall.i],
            g.basePolygon[wall.next],
            Paint()
              ..color = color.withValues(alpha: .18 + .33 * pulse)
              ..strokeWidth = 4 + 4 * pulse
              ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3.5),
          );
        }
      }
      if (g is Boiler3DScreenGeometry && _emitting(it)) {
        for (var i = 0; i < 3; i++) {
          final t = (clock.value + i / 3) % 1;
          final center = g.chimneyTop + Offset(7 * t * t, -2 - 13 * t);
          canvas.drawCircle(
            center,
            1.5 + 2.5 * t,
            Paint()
              ..color = const Color(
                0xFFCBD5E1,
              ).withValues(alpha: .55 * math.sin(t * math.pi))
              ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.4),
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_EffectsPainter old) =>
      old.scene != scene || old.clock != clock;
}

typedef _LabelKey = (String, TextStyle, double);

class _TextCache {
  final _entries = <_LabelKey, TextPainter>{};

  TextPainter layout(
    String text,
    TextStyle style, [
    double width = double.infinity,
  ]) {
    final key = (text, style, width);
    final existing = _entries.remove(key);
    if (existing != null) return _entries[key] = existing;
    if (_entries.length >= 512) _entries.remove(_entries.keys.first)?.dispose();
    return _entries[key] = TextPainter(
      text: TextSpan(text: text, style: style),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: width);
  }

  void dispose() {
    for (final painter in _entries.values) {
      painter.dispose();
    }
    _entries.clear();
  }
}

/// Размещение по приоритету. Проверяем только локальные ячейки, в том числе
/// соседние при попадании границ плашки в разные ячейки.
class RoofLabelGrid {
  final _cells = <(int, int), List<Rect>>{};

  bool overlaps(Rect rect) {
    final x1 = (rect.right / 96).floor();
    final y1 = (rect.bottom / 48).floor();
    for (var x = (rect.left / 96).floor(); x <= x1; x++) {
      for (var y = (rect.top / 48).floor(); y <= y1; y++) {
        if (_cells[(x, y)]?.any(rect.overlaps) ?? false) return true;
      }
    }
    return false;
  }

  void reserve(Rect rect) {
    final x1 = (rect.right / 96).floor();
    final y1 = (rect.bottom / 48).floor();
    for (var x = (rect.left / 96).floor(); x <= x1; x++) {
      for (var y = (rect.top / 48).floor(); y <= y1; y++) {
        (_cells[(x, y)] ??= []).add(rect);
      }
    }
  }

  bool tryPlace(Rect label) {
    final rect = label.inflate(2);
    if (overlaps(rect)) return false;
    reserve(rect);
    return true;
  }
}

class _BuildingPalette {
  final Color roofLight;
  final Color roofMid;
  final Color roofDeck;
  final Color wallSunTop;
  final Color wallSunBottom;
  final Color wallShadowTop;
  final Color wallShadowBottom;
  final Color highlightEdge;
  final Color glow;

  const _BuildingPalette({
    required this.roofLight,
    required this.roofMid,
    required this.roofDeck,
    required this.wallSunTop,
    required this.wallSunBottom,
    required this.wallShadowTop,
    required this.wallShadowBottom,
    required this.highlightEdge,
    required this.glow,
  });
}

class _Boiler3DBuildingPainter extends CustomPainter {
  final _BuildingScene scene;
  final bool isDark;
  MapCamera get camera => scene.camera;

  _Boiler3DBuildingPainter(this.scene, this.isDark);

  static _BuildingPalette _paletteForStatus(
    String status, {
    required bool isHighlighted,
  }) {
    if (status == 'full') {
      return _BuildingPalette(
        roofLight: isHighlighted
            ? const Color(0xFFFCA5A5)
            : const Color(0xFFF87171),
        roofMid: const Color(0xFFDC2626),
        roofDeck: const Color(0xFFCB2424),
        wallSunTop: const Color(0xFFEF4444),
        wallSunBottom: const Color(0xFFB91C1C),
        wallShadowTop: const Color(0xFF991B1B),
        wallShadowBottom: const Color(0xFF5C1010),
        highlightEdge: const Color(0xFFFEE2E2),
        glow: const Color(0xFFEF4444),
      );
    }
    if (status == 'partial') {
      return _BuildingPalette(
        roofLight: isHighlighted
            ? const Color(0xFFFED7AA)
            : const Color(0xFFFB923C),
        roofMid: const Color(0xFFEA580C),
        roofDeck: const Color(0xFFD95310),
        wallSunTop: const Color(0xFFF97316),
        wallSunBottom: const Color(0xFFC2410C),
        wallShadowTop: const Color(0xFF9A3412),
        wallShadowBottom: const Color(0xFF64210A),
        highlightEdge: const Color(0xFFFFEDD5),
        glow: const Color(0xFFF97316),
      );
    }
    return _BuildingPalette(
      roofLight: isHighlighted
          ? const Color(0xFF5EEAD4)
          : const Color(0xFF2DD4BF),
      roofMid: isHighlighted
          ? const Color(0xFF14B8A6)
          : const Color(0xFF0D9488),
      roofDeck: isHighlighted
          ? const Color(0xFF0D9488)
          : const Color(0xFF0F766E),
      wallSunTop: isHighlighted
          ? const Color(0xFF14B8A6)
          : const Color(0xFF0E7490),
      wallSunBottom: isHighlighted
          ? const Color(0xFF0F766E)
          : const Color(0xFF155E75),
      wallShadowTop: isHighlighted
          ? const Color(0xFF115E59)
          : const Color(0xFF134E4A),
      wallShadowBottom: isHighlighted
          ? const Color(0xFF0A3A38)
          : const Color(0xFF082F49),
      highlightEdge: const Color(0xFFCCFBF1),
      glow: const Color(0xFF2DD4BF),
    );
  }

  static _BuildingPalette _paletteForHouse(
    String status, {
    required HouseBuildingKind kind,
    bool unlinked = false,
    required bool isHighlighted,
  }) {
    if (status == 'full' || status == 'partial') {
      return _paletteForStatus(status, isHighlighted: isHighlighted);
    }
    if (unlinked && !isHighlighted) {
      return const _BuildingPalette(
        roofLight: Color(0xFFCFDFE7),
        roofMid: Color(0xFF9CB7C9),
        roofDeck: Color(0xFF6D899E),
        wallSunTop: Color(0xFF8FAEC2),
        wallSunBottom: Color(0xFF648298),
        wallShadowTop: Color(0xFF546F85),
        wallShadowBottom: Color(0xFF344C62),
        highlightEdge: Color(0xFFE5F2F9),
        glow: Color(0xFF7CA6BF),
      );
    }
    if (kind == HouseBuildingKind.privateHouse) {
      // Частный дом: тёплые светлые жилые стены + выразительная терракотово-черепичная скатная крыша
      return _BuildingPalette(
        roofLight: isHighlighted
            ? const Color(0xFFFCD34D)
            : const Color(0xFFF59E0B),
        roofMid: isHighlighted
            ? const Color(0xFFD97706)
            : const Color(0xFFB45309),
        roofDeck: const Color(0xFF92400E),
        wallSunTop: isHighlighted
            ? const Color(0xFF6EE7B7)
            : const Color(0xFF34D399),
        wallSunBottom: isHighlighted
            ? const Color(0xFF10B981)
            : const Color(0xFF059669),
        wallShadowTop: isHighlighted
            ? const Color(0xFF059669)
            : const Color(0xFF047857),
        wallShadowBottom: isHighlighted
            ? const Color(0xFF065F46)
            : const Color(0xFF064E3B),
        highlightEdge: const Color(0xFFFEF3C7),
        glow: const Color(0xFF34D399),
      );
    }
    // МКД: свежий архитектурный изумрудно-мятный блок с плоской кровлей и окнами по этажам
    return _BuildingPalette(
      roofLight: isHighlighted
          ? const Color(0xFFA7F3D0)
          : const Color(0xFF6EE7B7),
      roofMid: isHighlighted
          ? const Color(0xFF34D399)
          : const Color(0xFF10B981),
      roofDeck: isHighlighted
          ? const Color(0xFF10B981)
          : const Color(0xFF059669),
      wallSunTop: isHighlighted
          ? const Color(0xFF34D399)
          : const Color(0xFF10B981),
      wallSunBottom: isHighlighted
          ? const Color(0xFF059669)
          : const Color(0xFF047857),
      wallShadowTop: isHighlighted
          ? const Color(0xFF047857)
          : const Color(0xFF065F46),
      wallShadowBottom: isHighlighted
          ? const Color(0xFF064E3B)
          : const Color(0xFF022C22),
      highlightEdge: const Color(0xFFD1FAE5),
      glow: const Color(0xFF34D399),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    for (final it in scene.items) {
      final g = it.geometry;
      final critical = _buildingStatusPriority(it.status) > 0;
      final highlighted = it.selected || it.hovered;
      final palette = g is House3DScreenGeometry
          ? _paletteForHouse(
              it.status,
              kind: g.kind,
              isHighlighted: highlighted,
              unlinked: (g.location.boilerHouseId ?? 0) == 0,
            )
          : _paletteForStatus(it.status, isHighlighted: highlighted);
      if (!g.bounds.inflate(30).overlaps(Offset.zero & size)) continue;

      // Тень и ореол не проходят по задней линии цоколя.
      final basePath = _pathFromPoints(g.basePolygon);
      if (camera.zoom >= 13.5 && !it.dimmed) {
        canvas.drawPath(
          basePath.shift(Offset(g.extrudePx * .22, g.extrudePx * .13)),
          Paint()
            ..color = Colors.black.withValues(alpha: isDark ? .30 : .14)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4.0),
        );
      }
      if ((highlighted || critical) && !it.dimmed) {
        final glow = it.selected && !critical
            ? (isDark ? Colors.white : HeatingNetworkPalette.selectionGlowLight)
            : palette.glow;
        canvas.drawPath(
          basePath,
          Paint()
            ..color = glow.withValues(alpha: critical ? .27 : .55)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4)
            ..style = PaintingStyle.stroke
            ..strokeJoin = StrokeJoin.round
            ..strokeWidth = 5,
        );
      }

      // При наведении на другую сеть осветляем или затемняем материал,
      // сохраняя непрозрачность фасадов, кровли и дымовой трубы.
      if (it.dimmed) {
        canvas.saveLayer(
          g.bounds.inflate(3).intersect((Offset.zero & size).inflate(35)),
          Paint()
            ..colorFilter = ColorFilter.mode(
              isDark ? const Color(0xBE18232E) : const Color(0xBFEAF0F2),
              BlendMode.srcATop,
            ),
        );
      }
      canvas.drawPath(g.silhouette, Paint()..color = palette.wallShadowTop);
      _paintFacades(canvas, g, palette);
      if (g is House3DScreenGeometry && g.pitch != null) {
        _paintPitchedRoof(canvas, g.pitch!, palette, highlighted: highlighted);
      } else {
        _paintFlatRoof(
          canvas,
          g,
          palette,
          highlighted: highlighted,
          selected: it.selected,
        );
      }
      if (g is Boiler3DScreenGeometry) {
        _paintChimney(canvas, g, isEmergency: it.status == 'full');
      }
      if (it.dimmed) canvas.restore();
    }
  }

  void _paintFacades(
    Canvas canvas,
    _ScreenBuilding g,
    _BuildingPalette palette,
  ) {
    final base = g.basePolygon;
    final roof = g.roofPolygon;
    final detail = g.detailed && g.hasRealFootprint;
    final house = g is House3DScreenGeometry ? g : null;
    final private = house?.kind == HouseBuildingKind.privateHouse;
    final floors = (house?.location.floors ?? (g.heightM / 3).round()).clamp(
      1,
      25,
    );
    final longest = g.walls.isEmpty
        ? null
        : g.walls.reduce((a, b) => a.edgeLenPx >= b.edgeLenPx ? a : b);
    for (final w in g.walls) {
      final b0 = base[w.i];
      final b1 = base[w.next];
      final r0 = roof[w.i];
      final r1 = roof[w.next];
      final quad = _pathFromPoints([b0, b1, r1, r0]);
      final top = Color.lerp(
        palette.wallShadowTop,
        palette.wallSunTop,
        w.sunFactor,
      )!;
      final bottom = Color.lerp(
        palette.wallShadowBottom,
        palette.wallSunBottom,
        w.sunFactor,
      )!;
      final wallPaint = Paint()..color = top;
      if (detail) {
        wallPaint.shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [top, bottom],
        ).createShader(quad.getBounds());
      }
      canvas.drawPath(quad, wallPaint);
      if (!detail) continue;
      final width = (b0.dx - b1.dx).abs();
      if (house != null && width >= 10 && g.extrudePx >= 7) {
        _paintHouseFacadeWindows(
          canvas,
          b0: b0,
          b1: b1,
          r0: r0,
          r1: r1,
          edgeLenPx: width,
          extrudePx: g.extrudePx,
          floors: floors,
          isPrivate: private,
          sunFactor: w.sunFactor,
          entrances: w == longest ? (house.location.entrancesCount ?? 1) : 1,
        );
      } else if (house == null && width >= 8) {
        _paintIndustrialFacade(
          canvas,
          b0,
          b1,
          r0,
          r1,
          palette,
          gate:
              w == longest &&
              camera.zoom >= 17.5 &&
              width >= 18 &&
              g.extrudePx >= 10,
        );
      }

      final edge = Paint()
        ..color = Colors.black.withValues(alpha: .18)
        ..strokeWidth = .75;
      canvas.drawLine(b0, r0, edge);
      canvas.drawLine(b1, r1, edge);
      canvas.drawLine(b0, b1, edge..strokeWidth = .95);
    }
  }

  void _paintIndustrialFacade(
    Canvas canvas,
    Offset b0,
    Offset b1,
    Offset r0,
    Offset r1,
    _BuildingPalette palette, {
    required bool gate,
  }) {
    Offset at(double u, double v) =>
        Offset.lerp(Offset.lerp(b0, b1, u), Offset.lerp(r0, r1, u), v)!;
    final frieze = _pathFromPoints([
      at(0, .80),
      at(1, .80),
      at(1, .95),
      at(0, .95),
    ]);
    canvas.drawPath(
      frieze,
      Paint()..color = palette.highlightEdge.withValues(alpha: .50),
    );
    canvas.drawLine(
      at(0, .80),
      at(1, .80),
      Paint()
        ..color = palette.wallShadowTop
        ..strokeWidth = .85,
    );
    final panels = ((b1.dx - b0.dx).abs() / 12).floor().clamp(1, 24);
    for (var i = 1; i < panels; i++) {
      canvas.drawLine(
        at(i / panels, 0),
        at(i / panels, .8),
        Paint()
          ..color = Colors.black.withValues(alpha: .14)
          ..strokeWidth = .75,
      );
    }
    if (!gate) return;
    final width = (16 / (b1.dx - b0.dx).abs()).clamp(.08, .32);
    const left = .14;
    final right = left + width;
    final door = _pathFromPoints([
      at(left, 0),
      at(right, 0),
      at(right, .63),
      at(left, .63),
    ]);
    canvas.drawPath(door, Paint()..color = const Color(0xFF1E3445));
    canvas.drawPath(
      door,
      Paint()
        ..color = palette.highlightEdge.withValues(alpha: .72)
        ..style = PaintingStyle.stroke
        ..strokeWidth = .95,
    );
    for (var j = 1; j < 5; j++) {
      canvas.drawLine(
        at(left, j * .125),
        at(right, j * .125),
        Paint()
          ..color = const Color(0xFF6C8796)
          ..strokeWidth = .7,
      );
    }
  }

  void _paintFlatRoof(
    Canvas canvas,
    _ScreenBuilding g,
    _BuildingPalette palette, {
    required bool highlighted,
    required bool selected,
  }) {
    final roof = g.roofPolygon;
    final path = _pathFromPoints(roof);
    final bounds = g.roofBounds;
    final paint = Paint()..color = palette.roofLight;
    if (g.detailed && !bounds.isEmpty) {
      paint.shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [palette.roofLight, palette.roofMid],
      ).createShader(bounds);
    }
    canvas.drawPath(path, paint);
    if (g.detailed &&
        g.hasRealFootprint &&
        bounds.width >= 24 &&
        bounds.height >= 16) {
      final deck = inwardOffsetScreenPolygon(
        roof,
        (bounds.shortestSide * .075).clamp(1.5, 4.0),
      );
      if (deck.isNotEmpty) {
        canvas.save();
        canvas.clipPath(path);
        final inset = _pathFromPoints(deck);
        canvas.drawPath(
          inset,
          Paint()..color = palette.roofDeck.withValues(alpha: .52),
        );
        canvas.drawPath(
          inset,
          Paint()
            ..color = Colors.black.withValues(alpha: .16)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .9,
        );
        if (bounds.width >= 48 && bounds.height >= 28) {
          final boiler = g is Boiler3DScreenGeometry;
          final count = g is House3DScreenGeometry
              ? (g.location.entrancesCount ?? 2).clamp(1, 3)
              : 1;
          for (var i = 0; i < count; i++) {
            final fraction = boiler
                ? .33
                : (count == 1 ? .5 : .28 + .44 * i / (count - 1));
            final center = Offset(
              bounds.left + bounds.width * fraction,
              g.roofCenter.dy,
            );
            final block = Rect.fromCenter(
              center: center,
              width: boiler ? 13 : 8.5,
              height: boiler ? 7 : 5.5,
            );
            if (![
              block.topLeft,
              block.topRight,
              block.bottomRight,
              block.bottomLeft,
            ].every(inset.contains)) {
              continue;
            }
            final top = block.shift(const Offset(0, -3.5));
            canvas.drawRect(
              block.shift(const Offset(2, 1.5)),
              Paint()..color = const Color(0x29000000),
            );
            canvas.drawRect(block, Paint()..color = palette.wallShadowTop);
            canvas.drawRect(top, Paint()..color = palette.roofLight);
            if (boiler) {
              for (var j = 0; j < 3; j++) {
                final x = top.left + 1.5 + j * 3.8;
                canvas.drawRect(
                  Rect.fromLTWH(x, top.top + 1.2, 2.5, 4.6),
                  Paint()..color = palette.roofDeck,
                );
              }
            }
          }
        }
        canvas.restore();
      }
    }
    if (highlighted || g.detailed) {
      final color = selected && !isDark
          ? HeatingNetworkPalette.selectionGlowLight
          : Colors.white;
      canvas.drawPath(
        path,
        Paint()
          ..color = highlighted
              ? color
              : palette.highlightEdge.withValues(alpha: .42)
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = highlighted ? (selected ? 2.1 : 1.5) : .95,
      );
    }
  }

  /// Рисует окна на фасаде 3D-дома:
  /// у МКД — многоэтажная сетка окон по этажам; у частного дома — 1–2 уютных окна.
  void _paintHouseFacadeWindows(
    Canvas canvas, {
    required Offset b0,
    required Offset b1,
    required Offset r0,
    required Offset r1,
    required double edgeLenPx,
    required double extrudePx,
    required int floors,
    required bool isPrivate,
    required double sunFactor,
    required int entrances,
  }) {
    final visibleRows = isPrivate
        ? (extrudePx >= 14.0 ? math.min(floors, 2) : 1)
        : (extrudePx / 6.0).floor().clamp(1, math.min(floors, 25));
    final cols = isPrivate
        ? (edgeLenPx / 12.0).floor().clamp(1, 3)
        : (edgeLenPx / 7.2).floor().clamp(1, 10);

    final winColor =
        (isPrivate
                ? const Color(
                    0xFFFEF9C3,
                  ) // тёплый уютный свет окон частного дома
                : (sunFactor > 0.5
                      ? const Color(0xFFECFEFF)
                      : const Color(0xFFBAE6FD)))
            .withValues(alpha: (sunFactor > 0.5 ? 0.56 : 0.36));
    final winPaint = Paint()..color = winColor;

    // У МКД добавляем деликатные межэтажные пояски
    if (!isPrivate && visibleRows >= 2 && extrudePx >= 16.0) {
      final bandPaint = Paint()
        ..color = Colors.black.withValues(alpha: 0.11)
        ..strokeWidth = 0.65;
      for (int f = 1; f < visibleRows; f++) {
        final tv = f / visibleRows;
        canvas.drawLine(
          Offset.lerp(b0, r0, tv)!,
          Offset.lerp(b1, r1, tv)!,
          bandPaint,
        );
      }
    }

    if (!isPrivate && edgeLenPx > 30) {
      final sections = entrances.clamp(1, (edgeLenPx / 15).floor());
      for (var i = 1; i < sections; i++) {
        final u = i / sections;
        canvas.drawLine(
          Offset.lerp(b0, b1, u)!,
          Offset.lerp(r0, r1, u)!,
          Paint()
            ..color = const Color(0x3D0F172A)
            ..strokeWidth = 1.2,
        );
      }
    }
    for (int row = 0; row < visibleRows; row++) {
      final v0 = (row + 0.24) / visibleRows;
      final v1 = (row + 0.72) / visibleRows;
      if (v1 > 0.94) continue;
      for (int col = 0; col < cols; col++) {
        final u0 = .09 + .82 * (col + (isPrivate ? .24 : .20)) / cols;
        final u1 = .09 + .82 * (col + (isPrivate ? .76 : .80)) / cols;
        final p00 = Offset.lerp(
          Offset.lerp(b0, b1, u0)!,
          Offset.lerp(r0, r1, u0)!,
          v0,
        )!;
        final p10 = Offset.lerp(
          Offset.lerp(b0, b1, u1)!,
          Offset.lerp(r0, r1, u1)!,
          v0,
        )!;
        final p11 = Offset.lerp(
          Offset.lerp(b0, b1, u1)!,
          Offset.lerp(r0, r1, u1)!,
          v1,
        )!;
        final p01 = Offset.lerp(
          Offset.lerp(b0, b1, u0)!,
          Offset.lerp(r0, r1, u0)!,
          v1,
        )!;
        final wp = Path()
          ..moveTo(p00.dx, p00.dy)
          ..lineTo(p10.dx, p10.dy)
          ..lineTo(p11.dx, p11.dy)
          ..lineTo(p01.dx, p01.dy)
          ..close();
        canvas.drawPath(wp, winPaint);
      }
    }
  }

  void _paintChimney(
    Canvas canvas,
    Boiler3DScreenGeometry g, {
    required bool isEmergency,
  }) {
    final base = g.chimneyBase;
    final top = g.chimneyTop;
    final width = g.stackW;
    if (!g.detailed) {
      canvas.drawLine(
        base,
        top,
        Paint()
          ..color = const Color(0xFF52667B)
          ..strokeWidth = width,
      );
      canvas.drawLine(
        top,
        Offset.lerp(top, base, .30)!,
        Paint()
          ..color = const Color(0xFFEF4444)
          ..strokeWidth = width,
      );
      return;
    }
    canvas.save();
    canvas.clipPath(_pathFromPoints(g.roofPolygon));
    canvas.drawLine(
      base,
      base + Offset(g.stackH * .42, g.stackH * .22),
      Paint()
        ..color = const Color(0x42000000)
        ..strokeWidth = width * .72
        ..strokeCap = StrokeCap.round,
    );
    canvas.restore();
    final body = _pathFromPoints([
      base - Offset(width * .54, 0),
      base + Offset(width * .54, 0),
      top + Offset(width * .40, 0),
      top - Offset(width * .40, 0),
    ]);
    final bounds = body.getBounds();
    canvas.drawPath(
      body,
      Paint()
        ..shader = const LinearGradient(
          colors: [Color(0xFFF8FAFC), Color(0xFF94A3B8)],
        ).createShader(bounds),
    );
    canvas.save();
    canvas.clipPath(body);
    for (final fraction in [.14, .54]) {
      canvas.drawRect(
        Rect.fromLTWH(
          bounds.left,
          bounds.top + fraction * bounds.height,
          bounds.width,
          bounds.height * .18,
        ),
        Paint()..color = const Color(0xFFE33C3D),
      );
    }
    canvas.restore();
    canvas.drawOval(
      Rect.fromCenter(center: top, width: width * .88, height: width * .38),
      Paint()
        ..color = isEmergency
            ? const Color(0xFF7F1D1D)
            : const Color(0xFF334155),
    );
  }

  @override
  bool shouldRepaint(_Boiler3DBuildingPainter old) =>
      old.scene != scene || old.isDark != isDark;
}

Path _pathFromPoints(List<Offset> points) => Path()..addPolygon(points, true);

// Общая заливка закрывает субпиксельные щели на стыке отдельных
// сглаженных граней. Обход лицевых стен совпадает с обходом кровли.
// Non-zero сохраняет открытые дворы и выемки у Г- и П-образных зданий.
Path _solidVolume(
  List<Offset> base,
  List<Offset> roof,
  List<BuildingWall> walls,
) {
  final path = _pathFromPoints(roof);
  for (final wall in walls) {
    path
      ..moveTo(base[wall.i].dx, base[wall.i].dy)
      ..lineTo(base[wall.next].dx, base[wall.next].dy)
      ..lineTo(roof[wall.next].dx, roof[wall.next].dy)
      ..lineTo(roof[wall.i].dx, roof[wall.i].dy)
      ..close();
  }
  return path;
}

void _paintPitchedRoof(
  Canvas canvas,
  PitchedRoofGeometry pitch,
  _BuildingPalette palette, {
  required bool highlighted,
}) {
  final outline = _pathFromPoints(pitch.eaves);
  canvas.drawPath(outline, Paint()..color = palette.roofMid);
  if (!pitch.isHipped) {
    canvas.save();
    canvas.clipPath(outline);
  }
  final sign = signedScreenArea(pitch.eaves).sign;
  for (final face in pitch.slopes) {
    final d = face[1] - face[0];
    if (d.distance < .001) continue;
    final light = (.5 + (.57 * d.dx - .82 * d.dy) * sign / d.distance * .5)
        .clamp(0.0, 1.0);
    final path = _pathFromPoints(face);
    canvas.drawPath(
      path,
      Paint()..color = Color.lerp(palette.roofDeck, palette.roofLight, light)!,
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = const Color(0x29000000)
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = .85,
    );
  }
  if (!pitch.isHipped) {
    if (pitch.deck.isNotEmpty) {
      canvas.drawPath(
        _pathFromPoints(pitch.deck),
        Paint()..color = palette.roofLight,
      );
    }
    canvas.restore();
  } else {
    canvas.drawLine(
      pitch.deck.first,
      pitch.deck.last,
      Paint()
        ..color = palette.highlightEdge
        ..strokeWidth = 1.5
        ..strokeCap = StrokeCap.round,
    );
    if (pitch.flue case final vent?) {
      canvas.drawRect(vent, Paint()..color = const Color(0xFF7C2D12));
      canvas.drawRect(
        Rect.fromLTWH(vent.left - .6, vent.top - 1.2, vent.width + 1.2, 1.5),
        Paint()..color = const Color(0xFF431407),
      );
    }
  }
  if (highlighted) {
    canvas.drawPath(
      outline,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.7
        ..strokeJoin = StrokeJoin.round,
    );
  }
}

class _OverlayPainter extends CustomPainter {
  final Boiler3DBuildingLayer w;
  final _BuildingScene scene;
  final bool isDark;
  final _TextCache cache;
  final String? fontFamily;
  MapCamera get camera => scene.camera;

  _OverlayPainter(this.w, this.scene, this.isDark, this.cache, this.fontFamily);

  TextPainter _layout(
    String text,
    TextStyle style, [
    double width = double.infinity,
  ]) => cache.layout(text, style.copyWith(fontFamily: fontFamily), width);

  @override
  void paint(Canvas canvas, Size size) {
    final grid = RoofLabelGrid();
    if (w.isDrawingBuilding) _paintDraftBuilding(canvas, size, grid);
    final labels = <_MapItem>[];
    for (final it in scene.items) {
      final g = it.geometry;
      final critical = _buildingStatusPriority(it.status) > 0;
      final showLabel =
          critical ||
          it.selected ||
          it.direct ||
          (g is Boiler3DScreenGeometry
              ? camera.zoom >= 15.2 || it.telemetry != null
              : camera.zoom >= (it.hovered ? 15.8 : 17.0));
      if (showLabel && !it.dimmed) labels.add(it);
    }
    _paintLabels(canvas, size, labels, grid);
  }

  void _paintLabels(
    Canvas canvas,
    Size size,
    List<_MapItem> labels,
    RoofLabelGrid grid,
  ) {
    int priority(_MapItem item) {
      final tel = item.telemetry;
      final alarm =
          tel?.isLive == true &&
          (tel?.overallStatus == 'critical' || tel?.overallStatus == 'alarm');
      return math.max(_buildingStatusPriority(item.status), alarm ? 2 : 0) * 8 +
          (item.selected || item.direct ? 4 : 0) +
          (item.geometry is Boiler3DScreenGeometry ? 2 : 0) +
          (item.hovered ? 1 : 0);
    }

    labels.sort((a, b) {
      final order = priority(b).compareTo(priority(a));
      if (order != 0) return order;
      final depth = b.geometry.baseCenter.dy.compareTo(
        a.geometry.baseCenter.dy,
      );
      return depth != 0 ? depth : a.id.compareTo(b.id);
    });
    for (final item in labels) {
      final g = item.geometry;
      final boiler = g is Boiler3DScreenGeometry;
      final address = switch (g) {
        Boiler3DScreenGeometry() => formatMapBoilerRoofLabel(g.boilerHouse),
        House3DScreenGeometry() => formatMapStreetAddress(g.location.name),
      };
      final reading = item.telemetry;
      final caption = reading == null ? '' : mapTelemetryCaption(reading);
      final showAddress =
          camera.zoom >= 15.2 ||
          item.selected ||
          item.direct ||
          caption.isEmpty ||
          _buildingStatusPriority(item.status) > 0;
      final label = [
        if (showAddress && address.isNotEmpty) address,
        if (caption.isNotEmpty) caption,
      ].join('\n');
      if (label.isEmpty) continue;
      final compact = size.width < 600;
      final highlighted = item.selected || item.direct;
      final strong = highlighted || _buildingStatusPriority(item.status) > 0;
      final maxWidth = compact ? 152.0 : 220.0;
      final text = _layout(
        label,
        TextStyle(
          color: strong || isDark ? Colors.white : const Color(0xFF0F172A),
          fontSize:
              (compact ? 9.4 : 10.2) +
              (highlighted ? .7 : 0) +
              (boiler ? .3 : 0),
          fontWeight: FontWeight.w700,
          letterSpacing: -.1,
          height: 1.18,
        ),
        maxWidth,
      );
      final width = text.width + (boiler ? 13 : 11);
      final height = text.height + (boiler ? 6 : 5);
      final margin = width / 2 + 5;
      final x =
          size.width > margin * 2 &&
              g.roofCenter.dx >= -10 &&
              g.roofCenter.dx <= size.width + 10
          ? g.roofCenter.dx.clamp(margin, size.width - margin)
          : g.roofCenter.dx;
      final top = _emitting(item) && g is Boiler3DScreenGeometry
          ? math.min(g.topY, g.chimneyTop.dy - 18)
          : g.topY;
      final rect = Rect.fromLTWH(
        x - width / 2,
        top - height - 5,
        width,
        height,
      );
      if (!rect.overlaps(Offset.zero & size) || !grid.tryPlace(rect)) continue;
      final bg = switch (item.status) {
        'full' => const Color(0xFFF44336),
        'partial' => const Color(0xFFD4510A),
        _ when highlighted =>
          boiler
              ? HeatingNetworkPalette.boiler3dNormal
              : const Color(0xFF047857),
        _ => isDark ? const Color(0xFF0F172A) : Colors.white,
      };
      final border = reading != null
          ? TelemetryFormat.statusColor(
              reading.isLive ? reading.overallStatus : 'offline',
              isDark ? Brightness.dark : Brightness.light,
            )
          : item.selected
          ? HeatingNetworkPalette.selectionGlowLight
          : Colors.white.withValues(alpha: isDark ? .22 : .7);
      final pill = RRect.fromRectAndRadius(rect, const Radius.circular(7));
      canvas.drawRRect(
        pill.shift(const Offset(0, 1.3)),
        Paint()..color = const Color(0x29000000),
      );
      canvas.drawRRect(pill, Paint()..color = bg.withValues(alpha: .94));
      canvas.drawRRect(
        pill,
        Paint()
          ..color = border
          ..style = PaintingStyle.stroke
          ..strokeWidth = item.selected || reading != null ? 1.4 : .85,
      );
      text.paint(canvas, rect.center - Offset(text.width, text.height) / 2);
    }
  }

  void _paintDraftBuilding(Canvas canvas, Size size, RoofLabelGrid grid) {
    final pts = w.draftBuildingPoints;
    if (pts.isEmpty) return;
    final aim = w.draftAimPoint;
    final preview = [...pts];
    if (aim != null && !w.isDraftBuildingClosed) {
      if (w.isDraftRectangle && pts.length == 2) {
        final box = buildRotatedRectangleFrom3Points(pts.first, pts.last, aim);
        if (box.depthM >= .05) preview.addAll(box.points.skip(2));
      } else if (haversineDistanceM(pts.last, aim) >= .2 &&
          (pts.length < 3 || haversineDistanceM(pts.first, aim) >= .2)) {
        preview.add(aim);
      }
    }
    final base = preview.map((p) => _projectPoint(camera, p)).toList();
    final bad = detectPolygonSelfIntersections(preview);
    final area = polygonAreaM2(preview);
    if (base.length >= 3 && area >= .1 && bad.isEmpty) {
      final raw =
          metersToScreenPixels(
            meters: w.draftBuildingHeightM,
            latitudeDeg: preview.first.latitude,
            zoom: camera.zoom,
          ) *
          .90;
      final private =
          w.isDrawingHouse &&
          w.draftHouseKind == HouseBuildingKind.privateHouse;
      final height = raw.clamp(
        private ? 6.0 : (w.isDrawingHouse ? 10.0 : 8.0),
        private ? 48.0 : 145.0,
      );
      final roof = [for (final p in base) p - Offset(0, height)];
      final walls = visibleBuildingWalls(base);
      canvas.drawPath(
        _solidVolume(base, roof, walls),
        Paint()
          ..color = isDark ? const Color(0xFF36576A) : const Color(0xFFE3F5F3),
      );
      for (final wall in walls) {
        final quad = _pathFromPoints([
          base[wall.i],
          base[wall.next],
          roof[wall.next],
          roof[wall.i],
        ]);
        canvas.drawPath(
          quad,
          Paint()
            ..color = isDark
                ? const Color(0xFF215264)
                : const Color(0xFF87B9C5),
        );
        canvas.drawPath(
          quad,
          Paint()
            ..color = const Color(0x88FFFFFF)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1,
        );
      }
      if (private) {
        _paintPitchedRoof(
          canvas,
          PitchedRoofGeometry(
            roof,
            (height * .5).clamp(5.5, 22),
            detailed: true,
            compact: false,
          ),
          _Boiler3DBuildingPainter._paletteForHouse(
            'normal',
            kind: w.draftHouseKind,
            isHighlighted: true,
          ),
          highlighted: true,
        );
      } else {
        final path = _pathFromPoints(roof);
        canvas.drawPath(
          path,
          Paint()
            ..color = w.isDrawingHouse
                ? (isDark ? const Color(0xFF28765E) : const Color(0xFF92DFC0))
                : (isDark ? const Color(0xFF297D77) : const Color(0xFF97DDD5)),
        );
        canvas.drawPath(
          path,
          Paint()
            ..color = const Color(0xEAFFFFFF)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.8
            ..strokeJoin = StrokeJoin.round,
        );
      }
      final dimensions = w.isDraftRectangle && preview.length == 4
          ? '${haversineDistanceM(preview[0], preview[1]).toStringAsFixed(1)} × '
                '${haversineDistanceM(preview[1], preview[2]).toStringAsFixed(1)} м · '
          : '';
      final text = _layout(
        '$dimensions${area.round()} м² · ${w.draftBuildingHeightM.toStringAsFixed(1)} м',
        const TextStyle(
          color: Colors.white,
          fontSize: 11.2,
          fontWeight: FontWeight.w800,
        ),
      );
      final roofBox = screenRingBounds(roof);
      final areaWidth = text.width + 14;
      final areaHeight = text.height + 7;
      final anchor = screenPolygonCentroid(roof);
      final fits =
          roofBox.width > areaWidth + 24 &&
          roofBox.height > areaHeight + 24 &&
          pointInScreenPolygon(anchor, roof);
      // На обзорном масштабе выносим габариты за пределы ручек.
      final above = roofBox.top - (w.isDraftBuildingClosed ? 88 : 42);
      final below =
          roofBox.bottom + height + (w.isDraftBuildingClosed ? 88 : 54);
      bool clear(double y) {
        final box = Rect.fromCenter(
          center: Offset(anchor.dx, y),
          width: areaWidth,
          height: areaHeight,
        );
        return box.top >= 5 &&
            box.bottom <= size.height - 5 &&
            !scene.items.any((item) => box.overlaps(item.geometry.bounds));
      }

      final y = fits
          ? anchor.dy
          : (!clear(above) && clear(below) ? below : above);
      final center = Offset(
        size.width > areaWidth + 12
            ? anchor.dx.clamp(areaWidth / 2 + 6, size.width - areaWidth / 2 - 6)
            : anchor.dx,
        size.height > areaHeight + 12
            ? y.clamp(areaHeight / 2 + 6, size.height - areaHeight / 2 - 6)
            : y,
      );
      final pos = Rect.fromCenter(
        center: center,
        width: areaWidth,
        height: areaHeight,
      );
      grid.tryPlace(pos);
      final pill = RRect.fromRectAndRadius(pos, const Radius.circular(9));
      canvas.drawRRect(pill, Paint()..color = const Color(0xDF0F172A));
      canvas.drawRRect(
        pill,
        Paint()
          ..color = const Color(0xFF2DD4BF)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2,
      );
      text.paint(canvas, center - Offset(text.width, text.height) / 2);
    }

    final sign = signedScreenArea(base) < 0 ? -1.0 : 1.0;
    final count = base.length < 3 ? base.length - 1 : base.length;
    for (var i = 0; i < count; i++) {
      final j = (i + 1) % base.length;
      final conflict = bad.contains(i);
      final color = conflict
          ? const Color(0xFFFFB020)
          : const Color(0xFF14B8A6);
      canvas.drawLine(
        base[i],
        base[j],
        Paint()
          ..color = color
          ..strokeWidth = conflict ? 4 : 2.4
          ..strokeCap = StrokeCap.round,
      );
    }
    for (var i = 0; i < count; i++) {
      final j = (i + 1) % base.length;
      final d = base[j] - base[i];
      final conflict = bad.contains(i);
      if (d.distance < 1 || (base.length > 2 && d.distance < 18)) continue;
      final label =
          '${haversineDistanceM(preview[i], preview[j]).toStringAsFixed(1)} м';
      final text = _layout(
        label,
        const TextStyle(
          color: Colors.white,
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
        ),
      );
      final outward = Offset(d.dy, -d.dx) * (sign / d.distance);
      final angle = d.dx < 0 ? d.direction + math.pi : d.direction;
      final w = text.width + 10;
      final h = text.height + 4;
      final cos = math.cos(angle).abs();
      final sin = math.sin(angle).abs();
      for (final offset in [32.0, 52.0, -32.0]) {
        final center = (base[i] + base[j]) / 2 + outward * offset;
        final screenRect = Rect.fromCenter(
          center: center,
          width: cos * w + sin * h,
          height: cos * h + sin * w,
        );
        if (!(Offset.zero & size).overlaps(screenRect) ||
            !grid.tryPlace(screenRect)) {
          continue;
        }
        canvas.save();
        canvas.translate(center.dx, center.dy);
        canvas.rotate(angle);
        final pill = RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset.zero, width: w, height: h),
          const Radius.circular(5),
        );
        canvas.drawRRect(
          pill,
          Paint()
            ..color = conflict
                ? const Color(0xFF92400E)
                : const Color(0xEE164E63),
        );
        text.paint(canvas, -Offset(text.width, text.height) / 2);
        canvas.restore();
        break;
      }
    }

    // Рядом с углами не ставим адреса соседних домов.
    for (final point in base) {
      grid.tryPlace(Rect.fromCircle(center: point, radius: 14));
    }
    if (!w.isDraftBuildingClosed) {
      for (var i = 0; i < pts.length; i++) {
        final point = base[i];
        canvas.drawCircle(
          point,
          8.5,
          Paint()
            ..color = i == 0
                ? HeatingNetworkPalette.ageNew
                : HeatingNetworkPalette.boiler3dNormal,
        );
        canvas.drawCircle(
          point,
          8.5,
          Paint()
            ..color = Colors.white
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.8,
        );
        final text = _layout(
          '${i + 1}',
          const TextStyle(
            color: Colors.white,
            fontSize: 9.2,
            fontWeight: FontWeight.w800,
          ),
        );
        text.paint(canvas, point - Offset(text.width, text.height) / 2);
      }
    }
  }

  @override
  bool shouldRepaint(_OverlayPainter old) =>
      scene != old.scene ||
      old.fontFamily != fontFamily ||
      old.isDark != isDark ||
      !listEquals(old.w.draftBuildingPoints, w.draftBuildingPoints) ||
      old.w.draftAimPoint != w.draftAimPoint ||
      old.w.isDraftRectangle != w.isDraftRectangle ||
      old.w.draftBuildingHeightM != w.draftBuildingHeightM ||
      old.w.draftHouseKind != w.draftHouseKind ||
      old.w.isDrawingHouse != w.isDrawingHouse ||
      old.w.isDraftBuildingClosed != w.isDraftBuildingClosed;
}
