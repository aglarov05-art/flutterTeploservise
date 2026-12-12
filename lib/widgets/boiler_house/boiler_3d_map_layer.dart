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
///   полупрозрачный живой 3D-предпросмотр позволял подогнать углы и высоту точно 1-в-1
///   поверх подложки 2ГИС без двоения.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' hide Path;

import '../../models/boiler_house_models.dart';
import '../../utils/heating_network_geometry.dart';
import '../../utils/heating_network_styles.dart';

/// Экранная геометрия 3D-здания котельной (общая для рендера и pixel-accurate hit-test).
class Boiler3DScreenGeometry {
  final BoilerHouseResponse boilerHouse;
  final List<Offset> basePolygon;
  final List<Offset> roofPolygon;
  final Offset baseCenter;
  final Offset roofCenter;
  final double extrudePx;
  final double heightM;
  final bool hasRealFootprint;

  const Boiler3DScreenGeometry({
    required this.boilerHouse,
    required this.basePolygon,
    required this.roofPolygon,
    required this.baseCenter,
    required this.roofCenter,
    required this.extrudePx,
    required this.heightM,
    required this.hasRealFootprint,
  });

  /// Проверяет попадание точки `pt` в кровлю, основание или любую видимую стену 3D-здания.
  bool hitTest(Offset pt) {
    if (pointInScreenPolygon(pt, roofPolygon)) return true;
    if (pointInScreenPolygon(pt, basePolygon)) return true;
    for (int i = 0; i < basePolygon.length; i++) {
      final next = (i + 1) % basePolygon.length;
      final wall = <Offset>[
        basePolygon[i],
        basePolygon[next],
        roofPolygon[next],
        roofPolygon[i],
      ];
      if (pointInScreenPolygon(pt, wall)) return true;
    }
    return false;
  }
}

Offset _projectPoint(MapCamera camera, LatLng p) {
  final sp = camera.latLngToScreenPoint(p);
  return Offset(sp.x, sp.y);
}

Offset _polygonScreenCenter(List<Offset> poly) {
  if (poly.isEmpty) return Offset.zero;
  double sx = 0;
  double sy = 0;
  for (final p in poly) {
    sx += p.dx;
    sy += p.dy;
  }
  return Offset(sx / poly.length, sy / poly.length);
}

double _polygonScreenSpan(List<Offset> poly) {
  if (poly.isEmpty) return 0;
  double minX = poly.first.dx;
  double maxX = poly.first.dx;
  double minY = poly.first.dy;
  double maxY = poly.first.dy;
  for (final p in poly) {
    if (p.dx < minX) minX = p.dx;
    if (p.dx > maxX) maxX = p.dx;
    if (p.dy < minY) minY = p.dy;
    if (p.dy > maxY) maxY = p.dy;
  }
  return math.max(maxX - minX, maxY - minY);
}

/// Строит экранную 3D-геометрию одного здания котельной для текущей камеры карты.
Boiler3DScreenGeometry computeBoiler3DScreenGeometry({
  required BoilerHouseResponse boilerHouse,
  required MapCamera camera,
  List<LatLng>? fallbackDetectedPolygon,
  double? fallbackDetectedHeightM,
  double liftPx = 0.0,
}) {
  final centerGeo = LatLng(boilerHouse.latitude, boilerHouse.longitude);
  final savedRing = parseBoilerBuildingPolygon(boilerHouse.additionalData);
  var realRing = savedRing ??
      ((fallbackDetectedPolygon != null && fallbackDetectedPolygon.length >= 3)
          ? fallbackDetectedPolygon
          : null);
  // Защита от рассинхрона координат и устаревшего полигона (> 20 м до ближайшей стены;
  // внутри любого сколь угодно крупного здания minDistanceToGeoRingM == 0 м).
  if (realRing != null && minDistanceToGeoRingM(centerGeo, realRing) > 20.0) {
    realRing = null;
  }
  final heightM = savedRing != null
      ? parseBoilerBuildingHeightM(boilerHouse.additionalData)
      : (fallbackDetectedHeightM ?? parseBoilerBuildingHeightM(boilerHouse.additionalData));
  final zoom = camera.zoom;

  final List<Offset> basePoly;
  final double extrudePx;
  var hasRealFootprint = false;

  if (realRing != null) {
    final projectedRing = realRing.map((p) => _projectPoint(camera, p)).toList();
    final spanPx = _polygonScreenSpan(projectedRing);
    if (spanPx >= 14.0) {
      hasRealFootprint = true;
      basePoly = projectedRing;
      // 2.5D-высота, пропорциональная реальной высоте дома (масштабируется до zoom 20 без искусственного потолка 56 px).
      final rawExtrude = metersToScreenPixels(
            meters: heightM,
            latitudeDeg: boilerHouse.latitude,
            zoom: zoom,
          ) *
          0.90;
      extrudePx = rawExtrude.clamp(8.0, 140.0) + liftPx;
    } else {
      basePoly = _compactIsometricPavilionBase(
        _projectPoint(camera, polygonCentroid(realRing)),
      );
      extrudePx = 10.5 + liftPx;
    }
  } else {
    basePoly = _compactIsometricPavilionBase(_projectPoint(camera, centerGeo));
    extrudePx = 10.5 + liftPx;
  }

  final extrudeVec = Offset(0.0, -extrudePx);
  final roofPoly = basePoly.map((p) => p + extrudeVec).toList();
  final baseCenter = _polygonScreenCenter(basePoly);
  final roofCenter = _polygonScreenCenter(roofPoly);

  return Boiler3DScreenGeometry(
    boilerHouse: boilerHouse,
    basePolygon: basePoly,
    roofPolygon: roofPoly,
    baseCenter: baseCenter,
    roofCenter: roofCenter,
    extrudePx: extrudePx,
    heightM: heightM,
    hasRealFootprint: hasRealFootprint,
  );
}

List<Offset> _compactIsometricPavilionBase(Offset c) {
  const rx = 11.0;
  const ry = 6.8;
  return <Offset>[
    Offset(c.dx, c.dy - ry),
    Offset(c.dx + rx, c.dy),
    Offset(c.dx, c.dy + ry),
    Offset(c.dx - rx, c.dy),
  ];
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
    if (bh.latitude == 0 && bh.longitude == 0) continue;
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
  final int? filterBoilerHouseId;
  final int? selectedBoilerHouseId;
  final int? hoveredBoilerHouseId;
  final int? editingBoilerHouseId;
  final List<LatLng> draftBuildingPoints;
  final LatLng? draftAimPoint;
  final double draftBuildingHeightM;
  final bool isDrawingBuilding;
  final bool isDraftBuildingClosed;

  const Boiler3DBuildingLayer({
    super.key,
    required this.boilerHouses,
    required this.colorStatuses,
    this.autoDetectedPolygons = const {},
    this.autoDetectedHeightsM = const {},
    this.filterBoilerHouseId,
    this.selectedBoilerHouseId,
    this.hoveredBoilerHouseId,
    this.editingBoilerHouseId,
    this.draftBuildingPoints = const [],
    this.draftAimPoint,
    this.draftBuildingHeightM = kDefaultBoilerBuildingHeightM,
    this.isDrawingBuilding = false,
    this.isDraftBuildingClosed = false,
  });

  @override
  State<Boiler3DBuildingLayer> createState() => _Boiler3DBuildingLayerState();
}

class _Boiler3DBuildingLayerState extends State<Boiler3DBuildingLayer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;

  bool get _hasActiveCritical {
    for (final bh in widget.boilerHouses) {
      if (widget.filterBoilerHouseId != null && bh.id != widget.filterBoilerHouseId) {
        continue;
      }
      final st = widget.colorStatuses[bh.id];
      if (st == 'full' || st == 'partial') return true;
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    );
    if (_hasActiveCritical) {
      _pulseCtrl.repeat(reverse: true);
    }
  }

  @override
  void didUpdateWidget(covariant Boiler3DBuildingLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final needPulse = _hasActiveCritical;
    if (needPulse && !_pulseCtrl.isAnimating) {
      _pulseCtrl.repeat(reverse: true);
    } else if (!needPulse && _pulseCtrl.isAnimating) {
      _pulseCtrl.stop();
      _pulseCtrl.value = 0.0;
    }
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final camera = MapCamera.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return IgnorePointer(
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _pulseCtrl,
          builder: (context, _) {
            return CustomPaint(
              size: Size.infinite,
              painter: _Boiler3DBuildingPainter(
                camera: camera,
                boilerHouses: widget.boilerHouses,
                colorStatuses: widget.colorStatuses,
                autoDetectedPolygons: widget.autoDetectedPolygons,
                autoDetectedHeightsM: widget.autoDetectedHeightsM,
                filterBoilerHouseId: widget.filterBoilerHouseId,
                selectedBoilerHouseId: widget.selectedBoilerHouseId,
                hoveredBoilerHouseId: widget.hoveredBoilerHouseId,
                editingBoilerHouseId: widget.editingBoilerHouseId,
                draftBuildingPoints: widget.draftBuildingPoints,
                draftAimPoint: widget.draftAimPoint,
                draftBuildingHeightM: widget.draftBuildingHeightM,
                isDrawingBuilding: widget.isDrawingBuilding,
                isDraftBuildingClosed: widget.isDraftBuildingClosed,
                pulseValue: _pulseCtrl.value,
                isDark: isDark,
              ),
            );
          },
        ),
      ),
    );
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
  final MapCamera camera;
  final List<BoilerHouseResponse> boilerHouses;
  final Map<int, String> colorStatuses;
  final Map<int, List<LatLng>> autoDetectedPolygons;
  final Map<int, double> autoDetectedHeightsM;
  final int? filterBoilerHouseId;
  final int? selectedBoilerHouseId;
  final int? hoveredBoilerHouseId;
  final int? editingBoilerHouseId;
  final List<LatLng> draftBuildingPoints;
  final LatLng? draftAimPoint;
  final double draftBuildingHeightM;
  final bool isDrawingBuilding;
  final bool isDraftBuildingClosed;
  final double pulseValue;
  final bool isDark;

  const _Boiler3DBuildingPainter({
    required this.camera,
    required this.boilerHouses,
    required this.colorStatuses,
    required this.autoDetectedPolygons,
    required this.autoDetectedHeightsM,
    required this.filterBoilerHouseId,
    required this.selectedBoilerHouseId,
    required this.hoveredBoilerHouseId,
    required this.editingBoilerHouseId,
    required this.draftBuildingPoints,
    required this.draftAimPoint,
    required this.draftBuildingHeightM,
    required this.isDrawingBuilding,
    required this.isDraftBuildingClosed,
    required this.pulseValue,
    required this.isDark,
  });

  static _BuildingPalette _paletteForStatus(String status, {required bool isHighlighted}) {
    if (status == 'full') {
      return _BuildingPalette(
        roofLight: isHighlighted ? const Color(0xFFFCA5A5) : const Color(0xFFF87171),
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
        roofLight: isHighlighted ? const Color(0xFFFED7AA) : const Color(0xFFFB923C),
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
      roofLight: isHighlighted ? const Color(0xFF5EEAD4) : const Color(0xFF2DD4BF),
      roofMid: isHighlighted ? const Color(0xFF14B8A6) : const Color(0xFF0D9488),
      roofDeck: isHighlighted ? const Color(0xFF0D9488) : const Color(0xFF0F766E),
      wallSunTop: isHighlighted ? const Color(0xFF14B8A6) : const Color(0xFF0E7490),
      wallSunBottom: isHighlighted ? const Color(0xFF0F766E) : const Color(0xFF155E75),
      wallShadowTop: isHighlighted ? const Color(0xFF115E59) : const Color(0xFF134E4A),
      wallShadowBottom: isHighlighted ? const Color(0xFF0A3A38) : const Color(0xFF082F49),
      highlightEdge: const Color(0xFFCCFBF1),
      glow: const Color(0xFF2DD4BF),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final screenRect = Rect.fromLTWH(-180, -180, size.width + 360, size.height + 360);

    final geoms = <Boiler3DScreenGeometry>[];
    for (final bh in boilerHouses) {
      if (filterBoilerHouseId != null && bh.id != filterBoilerHouseId) continue;
      if (isDrawingBuilding && editingBoilerHouseId == bh.id) continue;
      if (bh.latitude == 0 && bh.longitude == 0) continue;
      final isSelected = bh.id == selectedBoilerHouseId;
      final isHovered = bh.id == hoveredBoilerHouseId;
      final lift = isSelected ? 2.5 : (isHovered ? 1.8 : 0.0);
      final g = computeBoiler3DScreenGeometry(
        boilerHouse: bh,
        camera: camera,
        fallbackDetectedPolygon: autoDetectedPolygons[bh.id],
        fallbackDetectedHeightM: autoDetectedHeightsM[bh.id],
        liftPx: lift,
      );
      if (!screenRect.contains(g.baseCenter) && !screenRect.contains(g.roofCenter)) {
        continue;
      }
      geoms.add(g);
    }

    geoms.sort((a, b) => a.baseCenter.dy.compareTo(b.baseCenter.dy));

    for (final g in geoms) {
      final status = colorStatuses[g.boilerHouse.id] ?? 'normal';
      final isSelected = g.boilerHouse.id == selectedBoilerHouseId;
      final isHovered = g.boilerHouse.id == hoveredBoilerHouseId;
      final isDimmed = hoveredBoilerHouseId != null && !isHovered && !isSelected && status == 'normal';

      _paint3DBuilding(
        canvas,
        g,
        status: status,
        isSelected: isSelected,
        isHovered: isHovered,
        isDimmed: isDimmed,
      );
    }

    if (isDrawingBuilding && (draftBuildingPoints.isNotEmpty || draftAimPoint != null)) {
      _paintDraftBuilding(canvas);
    }
  }

  /// Определяет ориентацию полигона на экране (signed area > 0 — по часовой в экранных Y-вниз).
  static double _signedScreenArea(List<Offset> poly) {
    double sum = 0;
    for (int i = 0; i < poly.length; i++) {
      final a = poly[i];
      final b = poly[(i + 1) % poly.length];
      sum += (a.dx * b.dy - b.dx * a.dy);
    }
    return sum * 0.5;
  }

  void _paint3DBuilding(
    Canvas canvas,
    Boiler3DScreenGeometry g, {
    required String status,
    required bool isSelected,
    required bool isHovered,
    required bool isDimmed,
  }) {
    final base = g.basePolygon;
    final roof = g.roofPolygon;
    if (base.length < 3 || roof.length != base.length) return;

    final palette = _paletteForStatus(status, isHighlighted: isSelected || isHovered);
    final alphaMul = isDimmed ? 0.52 : 1.0;

    // 1) Падающая архитектурная тень на землю (вниз-вправо от условного солнца сверху-слева)
    final basePath = _pathFromPoints(base);
    final castShift = Offset(g.extrudePx * 0.24, g.extrudePx * 0.14);
    canvas.drawPath(
      basePath.shift(castShift),
      Paint()
        ..color = Colors.black.withValues(alpha: (isDark ? 0.36 : 0.16) * alphaMul)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5.5),
    );
    // Чёткая контактная тень AO по самому цоколю здания
    canvas.drawPath(
      basePath,
      Paint()
        ..color = Colors.black.withValues(alpha: (isDark ? 0.45 : 0.24) * alphaMul)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0
        ..strokeJoin = StrokeJoin.round
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.5),
    );

    // 2) Свечение при аварии ИЛИ при наведении/выделении
    if (status == 'full' || status == 'partial') {
      final pulseAlpha = 0.22 + 0.30 * pulseValue;
      canvas.drawPath(
        basePath,
        Paint()
          ..color = palette.glow.withValues(alpha: pulseAlpha)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 5.0 + 4.0 * pulseValue
          ..strokeJoin = StrokeJoin.round
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5.0),
      );
    } else if (isSelected || isHovered) {
      final glowColor = isSelected
          ? (isDark ? Colors.white : HeatingNetworkPalette.selectionGlowLight)
          : palette.glow;
      canvas.drawPath(
        basePath,
        Paint()
          ..color = glowColor.withValues(alpha: isSelected ? 0.65 : 0.48)
          ..style = PaintingStyle.stroke
          ..strokeWidth = isSelected ? 5.5 : 4.5
          ..strokeJoin = StrokeJoin.round
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4.0),
      );
    }

    // 3) Вычисляем внешние нормали стен и сортируем от дальних к ближним (Painter's algorithm)
    final isCwScreen = _signedScreenArea(base) > 0;
    final walls = <({int i, int next, double avgY, double sunFactor, bool isFrontFacing})>[];
    // Свет падает с левого-верхнего направления (-0.82, -0.57)
    const lightX = -0.82;
    const lightY = -0.57;

    for (int i = 0; i < base.length; i++) {
      final next = (i + 1) % base.length;
      final a = base[i];
      final b = base[next];
      final avgY = (a.dy + b.dy) * 0.5;
      final dx = b.dx - a.dx;
      final dy = b.dy - a.dy;
      final len = math.sqrt(dx * dx + dy * dy);
      // Внешняя нормаль ребра в экранных координатах (Y вниз)
      final double nx;
      final double ny;
      if (len > 1e-3) {
        if (isCwScreen) {
          nx = dy / len;
          ny = -dx / len;
        } else {
          nx = -dy / len;
          ny = dx / len;
        }
      } else {
        nx = 0.0;
        ny = 1.0;
      }
      final sunDot = (nx * lightX + ny * lightY).clamp(-1.0, 1.0);
      final sunFactor = (sunDot + 1.0) * 0.5; // 1 = полностью на солнце (левая стена), 0 = в тени (правая стена)
      walls.add((
        i: i,
        next: next,
        avgY: avgY,
        sunFactor: sunFactor,
        isFrontFacing: ny > -0.15,
      ));
    }
    walls.sort((a, b) => a.avgY.compareTo(b.avgY));

    // Определяем этажность для тонких архитектурных полос фасада
    final floors = (g.heightM / 3.1).round().clamp(1, 10);

    for (final w in walls) {
      final b0 = base[w.i];
      final b1 = base[w.next];
      final r0 = roof[w.i];
      final r1 = roof[w.next];

      final quad = Path()
        ..moveTo(b0.dx, b0.dy)
        ..lineTo(b1.dx, b1.dy)
        ..lineTo(r1.dx, r1.dy)
        ..lineTo(r0.dx, r0.dy)
        ..close();

      // Контрастное 3D-разделение: левые (солнечные) и правые (теневые) стены чётко отличаются тоном!
      final topColor = Color.lerp(palette.wallShadowTop, palette.wallSunTop, w.sunFactor)!;
      final botColor = Color.lerp(palette.wallShadowBottom, palette.wallSunBottom, w.sunFactor)!;
      final wallRect = quad.getBounds();

      canvas.drawPath(
        quad,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              topColor.withValues(alpha: 0.96 * alphaMul),
              botColor.withValues(alpha: 0.98 * alphaMul),
            ],
          ).createShader(wallRect),
      );

      // Тонкие линии этажей / панелей фасада на реальных зданиях — передают масштаб и 3D-структуру
      if (g.hasRealFootprint && w.isFrontFacing && g.extrudePx >= 18.0 && floors >= 2) {
        final floorLinePaint = Paint()
          ..color = (w.sunFactor > 0.5
                  ? Colors.white.withValues(alpha: 0.13 * alphaMul)
                  : Colors.black.withValues(alpha: 0.15 * alphaMul))
          ..strokeWidth = 0.75;
        for (int f = 1; f < floors; f++) {
          final t = f / floors;
          final pL = Offset.lerp(b0, r0, t)!;
          final pR = Offset.lerp(b1, r1, t)!;
          canvas.drawLine(pL, pR, floorLinePaint);
        }
      }

      // Тонкая тень под карнизом кровли (отделяет крышу от стены как настоящий козырёк)
      if (g.hasRealFootprint && g.extrudePx >= 14.0) {
        final corniceL = Offset.lerp(r0, b0, (3.0 / g.extrudePx).clamp(0.05, 0.22))!;
        final corniceR = Offset.lerp(r1, b1, (3.0 / g.extrudePx).clamp(0.05, 0.22))!;
        canvas.drawLine(
          corniceL,
          corniceR,
          Paint()
            ..color = Colors.black.withValues(alpha: 0.18 * alphaMul)
            ..strokeWidth = 1.6,
        );
      }

      // Чёткие вертикальные грани-рёбра на стыках стен
      canvas.drawLine(
        b0,
        r0,
        Paint()
          ..color = Colors.black.withValues(alpha: 0.20 * alphaMul)
          ..strokeWidth = 0.85,
      );
      canvas.drawLine(
        b1,
        r1,
        Paint()
          ..color = Colors.black.withValues(alpha: 0.20 * alphaMul)
          ..strokeWidth = 0.85,
      );
      // Нижняя линия цоколя
      canvas.drawLine(
        b0,
        b1,
        Paint()
          ..color = Colors.black.withValues(alpha: 0.26 * alphaMul)
          ..strokeWidth = 0.9,
      );
    }

    // Световое ребро на самом переднем вертикальном угле здания (резко усиливает 3D-объём!)
    if (g.hasRealFootprint && g.extrudePx >= 14.0) {
      int frontIdx = 0;
      for (int i = 1; i < base.length; i++) {
        if (base[i].dy > base[frontIdx].dy) frontIdx = i;
      }
      canvas.drawLine(
        base[frontIdx],
        roof[frontIdx],
        Paint()
          ..color = palette.highlightEdge.withValues(alpha: 0.42 * alphaMul)
          ..strokeWidth = 1.2,
      );
    }

    // 4) Архитектурная кровля с утопленной площадкой (парапет + внутренняя тень)
    final roofPath = _pathFromPoints(roof);
    final roofBounds = roofPath.getBounds();
    canvas.drawPath(
      roofPath,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            palette.roofLight.withValues(alpha: 0.97 * alphaMul),
            palette.roofMid.withValues(alpha: 0.97 * alphaMul),
          ],
        ).createShader(roofBounds),
    );

    // Утопленная внутренняя палуба крыши (эффект толстого парапета промздания)
    if (g.hasRealFootprint && roofBounds.width >= 26 && roofBounds.height >= 18) {
      final insetPts = roof
          .map(
            (p) => Offset(
              g.roofCenter.dx + (p.dx - g.roofCenter.dx) * 0.84,
              g.roofCenter.dy + (p.dy - g.roofCenter.dy) * 0.84,
            ),
          )
          .toList();
      final insetPath = _pathFromPoints(insetPts);
      canvas.drawPath(
        insetPath,
        Paint()..color = palette.roofDeck.withValues(alpha: 0.72 * alphaMul),
      );
      canvas.drawPath(
        insetPath,
        Paint()
          ..color = Colors.black.withValues(alpha: 0.16 * alphaMul)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.0,
      );

      // Небольшой 3D-блок венткамеры / технадстройки на кровле
      if (roofBounds.width >= 54 && roofBounds.height >= 36) {
        final ventCenter = Offset(
          g.roofCenter.dx - roofBounds.width * 0.13,
          g.roofCenter.dy + roofBounds.height * 0.06,
        );
        final vBase = Rect.fromCenter(center: ventCenter, width: 11, height: 7);
        final vTop = vBase.shift(const Offset(0, -3.5));
        canvas.drawRect(
          vBase.shift(const Offset(2.0, 1.5)),
          Paint()..color = Colors.black.withValues(alpha: 0.18 * alphaMul),
        );
        canvas.drawRect(
          Rect.fromLTRB(vBase.left, vTop.bottom, vBase.right, vBase.bottom),
          Paint()..color = palette.wallShadowTop.withValues(alpha: 0.85 * alphaMul),
        );
        canvas.drawRect(
          vTop,
          Paint()..color = palette.roofLight.withValues(alpha: 0.92 * alphaMul),
        );
        canvas.drawRect(
          vTop,
          Paint()
            ..color = Colors.black.withValues(alpha: 0.14 * alphaMul)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.7,
        );
      }
    }

    // Деликатный фасковый кант кровли: светлый на верхних гранях, тёмный на нижних (никакой плоской белой рамки!)
    if (isSelected || isHovered) {
      final rimColor = isSelected
          ? (isDark ? Colors.white : HeatingNetworkPalette.selectionGlowLight)
          : Colors.white.withValues(alpha: 0.85);
      canvas.drawPath(
        roofPath,
        Paint()
          ..color = rimColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = isSelected ? 2.2 : 1.7
          ..strokeJoin = StrokeJoin.round,
      );
    } else {
      for (int i = 0; i < roof.length; i++) {
        final a = roof[i];
        final b = roof[(i + 1) % roof.length];
        final midY = (a.dy + b.dy) * 0.5;
        final isTopEdge = midY <= g.roofCenter.dy;
        canvas.drawLine(
          a,
          b,
          Paint()
            ..color = isTopEdge
                ? palette.highlightEdge.withValues(alpha: 0.45 * alphaMul)
                : Colors.black.withValues(alpha: 0.18 * alphaMul)
            ..strokeWidth = 1.0,
        );
      }
    }

    // 5) Компактная дымовая труба котельной
    final chimneyTopY = _paintChimney(
      canvas,
      g,
      alphaMul: alphaMul,
      isEmergency: status == 'full',
    );

    // 6) Подпись строго НАД верхней границей кровли и трубы
    if (camera.zoom >= 15.2 || isSelected || isHovered || status == 'full') {
      double minRoofY = roof.first.dy;
      for (final p in roof) {
        if (p.dy < minRoofY) minRoofY = p.dy;
      }
      final anchorTopY = math.min(minRoofY, chimneyTopY);
      _paintRoofLabel(
        canvas,
        g,
        anchorTopY: anchorTopY,
        status: status,
        isSelected: isSelected,
        isHovered: isHovered,
      );
    }
  }

  double _paintChimney(
    Canvas canvas,
    Boiler3DScreenGeometry g, {
    required double alphaMul,
    required bool isEmergency,
  }) {
    final stackH = (g.extrudePx * 0.48).clamp(8.0, 20.0);
    final stackW = (g.extrudePx * 0.16).clamp(3.2, 5.8);
    final basePt = g.hasRealFootprint
        ? Offset(g.roofCenter.dx + stackW * 1.1, g.roofCenter.dy - stackW * 0.4)
        : g.roofCenter;
    final topPt = Offset(basePt.dx, basePt.dy - stackH);

    // Тень трубы по кровле
    canvas.drawLine(
      basePt,
      Offset(basePt.dx + stackH * 0.42, basePt.dy + stackH * 0.22),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.26 * alphaMul)
        ..strokeWidth = stackW * 0.72
        ..strokeCap = StrokeCap.round,
    );

    final bodyRect = Rect.fromPoints(
      Offset(topPt.dx - stackW * 0.5, topPt.dy),
      Offset(basePt.dx + stackW * 0.5, basePt.dy),
    );
    final bodyPath = Path()
      ..moveTo(basePt.dx - stackW * 0.54, basePt.dy)
      ..lineTo(basePt.dx + stackW * 0.54, basePt.dy)
      ..lineTo(topPt.dx + stackW * 0.40, topPt.dy)
      ..lineTo(topPt.dx - stackW * 0.40, topPt.dy)
      ..close();
    canvas.drawPath(
      bodyPath,
      Paint()
        ..shader = LinearGradient(
          colors: [
            const Color(0xFFF8FAFC).withValues(alpha: alphaMul),
            const Color(0xFF94A3B8).withValues(alpha: alphaMul),
          ],
        ).createShader(bodyRect),
    );

    final bandStart = Offset.lerp(topPt, basePt, 0.18)!;
    final bandEnd = Offset.lerp(topPt, basePt, 0.36)!;
    canvas.drawLine(
      bandStart,
      bandEnd,
      Paint()
        ..color = const Color(0xFFEF4444).withValues(alpha: 0.90 * alphaMul)
        ..strokeWidth = stackW * 0.88
        ..strokeCap = StrokeCap.butt,
    );

    canvas.drawOval(
      Rect.fromCenter(center: topPt, width: stackW * 0.88, height: stackW * 0.38),
      Paint()
        ..color = (isEmergency ? const Color(0xFF7F1D1D) : const Color(0xFF334155))
            .withValues(alpha: alphaMul),
    );
    return topPt.dy;
  }

  void _paintRoofLabel(
    Canvas canvas,
    Boiler3DScreenGeometry g, {
    required double anchorTopY,
    required String status,
    required bool isSelected,
    required bool isHovered,
  }) {
    final bh = g.boilerHouse;
    final rawTitle = (bh.siteNumber != null && bh.siteNumber!.trim().isNotEmpty)
        ? 'К-${bh.siteNumber!.trim()}'
        : bh.address.trim();
    final label = rawTitle.length > 22 ? '${rawTitle.substring(0, 21)}…' : rawTitle;
    if (label.isEmpty) return;

    final tp = TextPainter(
      text: TextSpan(
        text: label,
        style: TextStyle(
          color: isSelected || isHovered || status == 'full' || status == 'partial'
              ? Colors.white
              : (isDark ? Colors.white : const Color(0xFF0F172A)),
          fontSize: isSelected || isHovered ? 10.8 : 10.0,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.15,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout(maxWidth: 168);

    const padX = 7.0;
    const padY = 2.8;
    final pillW = tp.width + padX * 2;
    final pillH = tp.height + padY * 2;
    final pillCenter = Offset(g.roofCenter.dx, anchorTopY - pillH * 0.5 - 6.0);
    final rrect = RRect.fromRectAndRadius(
      Rect.fromCenter(center: pillCenter, width: pillW, height: pillH),
      const Radius.circular(8),
    );

    final Color bg;
    if (status == 'full') {
      bg = const Color(0xFFDC2626).withValues(alpha: 0.92);
    } else if (status == 'partial') {
      bg = const Color(0xFFEA580C).withValues(alpha: 0.92);
    } else if (isSelected || isHovered) {
      bg = HeatingNetworkPalette.boiler3dNormal.withValues(alpha: 0.94);
    } else {
      bg = (isDark ? const Color(0xFF0F172A) : Colors.white).withValues(alpha: 0.88);
    }

    canvas.drawRRect(
      rrect.shift(const Offset(0, 1.5)),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.22)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3.0),
    );
    canvas.drawRRect(rrect, Paint()..color = bg);
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = (isSelected
            ? HeatingNetworkPalette.selectionGlowLight
            : Colors.white.withValues(alpha: isDark ? 0.22 : 0.7))
        ..style = PaintingStyle.stroke
        ..strokeWidth = isSelected ? 1.4 : 0.85,
    );
    tp.paint(canvas, Offset(pillCenter.dx - tp.width / 2, pillCenter.dy - tp.height / 2));
  }

  void _paintDraftBuilding(Canvas canvas) {
    final pts = <LatLng>[...draftBuildingPoints];
    final previewGeo = <LatLng>[...pts];
    if (draftAimPoint != null &&
        !isDraftBuildingClosed &&
        (previewGeo.isEmpty || haversineDistanceM(previewGeo.last, draftAimPoint!) >= 0.3)) {
      previewGeo.add(draftAimPoint!);
    }
    if (previewGeo.isEmpty) return;

    final baseScreen = previewGeo.map((p) => _projectPoint(camera, p)).toList();

    if (baseScreen.length >= 3) {
      final rawExtrude = metersToScreenPixels(
            meters: draftBuildingHeightM,
            latitudeDeg: previewGeo.first.latitude,
            zoom: camera.zoom,
          ) *
          0.90;
      final extrudePx = rawExtrude.clamp(8.0, 140.0);
      final extrudeVec = Offset(0.0, -extrudePx);
      final roofScreen = baseScreen.map((p) => p + extrudeVec).toList();

      // Полупрозрачный 3D-предпросмотр: дом на подложке 2ГИС отлично просвечивает сквозь стены,
      // чтобы инженер мог идеально подогнать 4 угла и высоту 1-в-1!
      canvas.drawPath(
        _pathFromPoints(baseScreen),
        Paint()..color = HeatingNetworkPalette.boiler3dNormal.withValues(alpha: 0.14),
      );
      canvas.drawPath(
        _pathFromPoints(baseScreen),
        Paint()
          ..color = const Color(0xFF14B8A6)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0,
      );

      final walls = <({int i, int next, double avgY})>[];
      for (int i = 0; i < baseScreen.length; i++) {
        final next = (i + 1) % baseScreen.length;
        walls.add((i: i, next: next, avgY: (baseScreen[i].dy + baseScreen[next].dy) * 0.5));
      }
      walls.sort((a, b) => a.avgY.compareTo(b.avgY));

      for (final w in walls) {
        final quad = Path()
          ..moveTo(baseScreen[w.i].dx, baseScreen[w.i].dy)
          ..lineTo(baseScreen[w.next].dx, baseScreen[w.next].dy)
          ..lineTo(roofScreen[w.next].dx, roofScreen[w.next].dy)
          ..lineTo(roofScreen[w.i].dx, roofScreen[w.i].dy)
          ..close();
        canvas.drawPath(
          quad,
          Paint()..color = const Color(0xFF0E7490).withValues(alpha: 0.34),
        );
        canvas.drawPath(
          quad,
          Paint()
            ..color = Colors.white.withValues(alpha: 0.55)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.0,
        );
      }

      final roofPath = _pathFromPoints(roofScreen);
      canvas.drawPath(
        roofPath,
        Paint()..color = const Color(0xFF14B8A6).withValues(alpha: 0.42),
      );
      canvas.drawPath(
        roofPath,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.92)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.8
          ..strokeJoin = StrokeJoin.round,
      );

      final areaM2 = polygonAreaM2(previewGeo);
      if (areaM2 >= 1.0) {
        final center = _polygonScreenCenter(roofScreen);
        final hStr = draftBuildingHeightM % 1 == 0
            ? draftBuildingHeightM.toStringAsFixed(0)
            : draftBuildingHeightM.toStringAsFixed(1);
        final text = '${areaM2.round()} м² · $hStr м';
        final tp = TextPainter(
          text: TextSpan(
            text: text,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 11.2,
              fontWeight: FontWeight.w800,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        final rrect = RRect.fromRectAndRadius(
          Rect.fromCenter(center: center, width: tp.width + 14, height: tp.height + 7),
          const Radius.circular(9),
        );
        canvas.drawRRect(
          rrect,
          Paint()..color = const Color(0xFF0F172A).withValues(alpha: 0.86),
        );
        canvas.drawRRect(
          rrect,
          Paint()
            ..color = const Color(0xFF2DD4BF)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2,
        );
        tp.paint(canvas, Offset(center.dx - tp.width / 2, center.dy - tp.height / 2));
      }
    }

    if (baseScreen.length >= 2) {
      final linePaint = Paint()
        ..color = const Color(0xFF14B8A6)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      for (int i = 0; i < baseScreen.length - 1; i++) {
        canvas.drawLine(baseScreen[i], baseScreen[i + 1], linePaint);
      }
    }

    // Пока контур не замкнут — рисуем пронумерованные точки углов (1..N, без перекрывающих ручек);
    // при замкнутом контуре (загруженный/OSM) включаются перетаскиваемые ручки в buildNetworkEditorMapLayers.
    if (!isDraftBuildingClosed) {
      for (int i = 0; i < pts.length; i++) {
        final pt = _projectPoint(camera, pts[i]);
        canvas.drawCircle(
          pt,
          8.5,
          Paint()..color = i == 0 ? HeatingNetworkPalette.ageNew : HeatingNetworkPalette.boiler3dNormal,
        );
        canvas.drawCircle(
          pt,
          8.5,
          Paint()
            ..color = Colors.white
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.8,
        );
        final tp = TextPainter(
          text: TextSpan(
            text: '${i + 1}',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 9.2,
              fontWeight: FontWeight.w800,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, Offset(pt.dx - tp.width / 2, pt.dy - tp.height / 2));
      }
    }
  }

  static Path _pathFromPoints(List<Offset> points) {
    final path = Path()..moveTo(points.first.dx, points.first.dy);
    for (int i = 1; i < points.length; i++) {
      path.lineTo(points[i].dx, points[i].dy);
    }
    path.close();
    return path;
  }

  @override
  bool shouldRepaint(covariant _Boiler3DBuildingPainter oldDelegate) {
    return true;
  }
}
