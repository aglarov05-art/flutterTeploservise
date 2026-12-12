/// Слой 2.5D/3D-зданий котельных поверх `FlutterMap` (заменяет плоские круглые пины).
///
/// Ключевые принципы визуальной интеграции с картой (2ГИС / OpenStreetMap):
/// - строго вертикальная 2.5D-экструзия `Offset(0, -extrudePx)` без бокового перекоса —
///   стены 3D-котельной параллельны стенам соседних зданий на тайлах 2ГИС;
/// - пропорциональная высота (`0.58×` от метрической шкалы, `7..28 px`) — котельная
///   не «торчит» огромным кубом выше 5-этажек;
/// - если у котельной есть реальный контур (`additionalData['building_polygon']` или
///   автоподобранный контур из OSM), 3D-подсветка ложится стена-в-стену прямо на само здание;
/// - если контур ещё не задан, рисуется компактный аккуратный 3D-павильон котельной
///   (не перегораживающий соседние дома и не конфликтующий с углом поворота улицы);
/// - подпись всегда размещается строго НАД оголовком дымовой трубы, не перекрывая кровлю.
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
  final bool hasRealFootprint;

  const Boiler3DScreenGeometry({
    required this.boilerHouse,
    required this.basePolygon,
    required this.roofPolygon,
    required this.baseCenter,
    required this.roofCenter,
    required this.extrudePx,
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
  final realRing = savedRing ??
      ((fallbackDetectedPolygon != null && fallbackDetectedPolygon.length >= 3)
          ? fallbackDetectedPolygon
          : null);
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
      // 2.5D-высота, точно откалиброванная под высоту стен домов 2ГИС (0.88× от метрической шкалы).
      final rawExtrude = metersToScreenPixels(
            meters: heightM,
            latitudeDeg: boilerHouse.latitude,
            zoom: zoom,
          ) *
          0.88;
      extrudePx = rawExtrude.clamp(8.0, 56.0) + liftPx;
    } else {
      basePoly = _compactIsometricPavilionBase(
        _projectPoint(camera, polygonCentroid(realRing)),
      );
      extrudePx = 10.5 + liftPx;
    }
  } else {
    // Пока реальный контур здания из OSM загружается (или здания нет в OSM),
    // НЕ рисуем неповёрнутый «чужой» квадрат поверх повёрнутого дома на карте —
    // показываем аккуратный компактный 3D-маркер котельной до подстановки точного контура дома.
    basePoly = _compactIsometricPavilionBase(_projectPoint(camera, centerGeo));
    extrudePx = 10.5 + liftPx;
  }

  // Строго вертикальная 2.5D-экструзия (совпадает с проекцией зданий на тайлах 2ГИС).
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
    hasRealFootprint: hasRealFootprint,
  );
}

List<Offset> _compactIsometricPavilionBase(Offset c) {
  // Компактный шестигранный/ромбовидный 3D-павильон (~22×14 px) — аккуратно садится
  // на любую подложку вне зависимости от угла поворота улиц.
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

  // Сортируем спереди назад (нижние на экране здания перекрывают верхние — проверяем их первыми).
  geoms.sort((a, b) => b.baseCenter.dy.compareTo(a.baseCenter.dy));

  // 1. Точное попадание в 3D-полигон (кровля / стены / основание).
  for (final g in geoms) {
    if (g.hitTest(screenPoint)) {
      return g.boilerHouse;
    }
  }

  // 2. Буфер попадания вокруг центра 3D-здания (удобно на тач-экранах и мелком зуме).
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
/// при рисовании новой котельной на карте.
class Boiler3DBuildingLayer extends StatefulWidget {
  final List<BoilerHouseResponse> boilerHouses;
  final Map<int, String> colorStatuses;
  final Map<int, List<LatLng>> autoDetectedPolygons;
  final Map<int, double> autoDetectedHeightsM;
  final int? filterBoilerHouseId;
  final int? selectedBoilerHouseId;
  final int? hoveredBoilerHouseId;
  final List<LatLng> draftBuildingPoints;
  final LatLng? draftAimPoint;
  final double draftBuildingHeightM;
  final bool isDrawingBuilding;

  const Boiler3DBuildingLayer({
    super.key,
    required this.boilerHouses,
    required this.colorStatuses,
    this.autoDetectedPolygons = const {},
    this.autoDetectedHeightsM = const {},
    this.filterBoilerHouseId,
    this.selectedBoilerHouseId,
    this.hoveredBoilerHouseId,
    this.draftBuildingPoints = const [],
    this.draftAimPoint,
    this.draftBuildingHeightM = kDefaultBoilerBuildingHeightM,
    this.isDrawingBuilding = false,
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
                draftBuildingPoints: widget.draftBuildingPoints,
                draftAimPoint: widget.draftAimPoint,
                draftBuildingHeightM: widget.draftBuildingHeightM,
                isDrawingBuilding: widget.isDrawingBuilding,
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
  final Color roofTop;
  final Color roofBottom;
  final Color wallLight;
  final Color wallMid;
  final Color wallDark;
  final Color rim;
  final Color glow;

  const _BuildingPalette({
    required this.roofTop,
    required this.roofBottom,
    required this.wallLight,
    required this.wallMid,
    required this.wallDark,
    required this.rim,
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
  final List<LatLng> draftBuildingPoints;
  final LatLng? draftAimPoint;
  final double draftBuildingHeightM;
  final bool isDrawingBuilding;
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
    required this.draftBuildingPoints,
    required this.draftAimPoint,
    required this.draftBuildingHeightM,
    required this.isDrawingBuilding,
    required this.pulseValue,
    required this.isDark,
  });

  static _BuildingPalette _paletteForStatus(String status, {required bool isHighlighted}) {
    if (status == 'full') {
      return _BuildingPalette(
        roofTop: isHighlighted ? const Color(0xFFFCA5A5) : const Color(0xFFEF4444),
        roofBottom: const Color(0xFFB91C1C),
        wallLight: const Color(0xFFDC2626),
        wallMid: const Color(0xFFB91C1C),
        wallDark: const Color(0xFF7F1D1D),
        rim: const Color(0xFFFECACA),
        glow: const Color(0xFFEF4444),
      );
    }
    if (status == 'partial') {
      return _BuildingPalette(
        roofTop: isHighlighted ? const Color(0xFFFDBA74) : const Color(0xFFF97316),
        roofBottom: const Color(0xFFC2410C),
        wallLight: const Color(0xFFEA580C),
        wallMid: const Color(0xFFC2410C),
        wallDark: const Color(0xFF9A3412),
        rim: const Color(0xFFFED7AA),
        glow: const Color(0xFFF97316),
      );
    }
    return _BuildingPalette(
      roofTop: isHighlighted ? const Color(0xFF2DD4BF) : const Color(0xFF14B8A6),
      roofBottom: isHighlighted ? const Color(0xFF0D9488) : HeatingNetworkPalette.boiler3dNormal,
      wallLight: isHighlighted ? const Color(0xFF0D9488) : const Color(0xFF0E7490),
      wallMid: isHighlighted ? const Color(0xFF0F766E) : const Color(0xFF155E75),
      wallDark: isHighlighted ? const Color(0xFF115E59) : const Color(0xFF164E63),
      rim: isHighlighted ? const Color(0xFFCCFBF1) : const Color(0xFF99F6E4),
      glow: const Color(0xFF2DD4BF),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final screenRect = Rect.fromLTWH(-140, -140, size.width + 280, size.height + 280);

    final geoms = <Boiler3DScreenGeometry>[];
    for (final bh in boilerHouses) {
      if (filterBoilerHouseId != null && bh.id != filterBoilerHouseId) continue;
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

    // 1) Мягкая контактная тень прямо под основанием здания (привязывает к земле без «парения»)
    final basePath = _pathFromPoints(base);
    canvas.drawPath(
      basePath.shift(const Offset(0, 2.0)),
      Paint()
        ..color = Colors.black.withValues(alpha: (isDark ? 0.45 : 0.22) * alphaMul)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4.0),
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

    // 3) Вертикальные экструдированные стены (от дальних к ближним) с гладким фасетным освещением
    final walls = <({int i, int next, double avgY, double shade})>[];
    for (int i = 0; i < base.length; i++) {
      final next = (i + 1) % base.length;
      final a = base[i];
      final b = base[next];
      final avgY = (a.dy + b.dy) * 0.5;
      final dx = b.dx - a.dx;
      final dy = b.dy - a.dy;
      final len = math.sqrt(dx * dx + dy * dy);
      // Освещённость грани зависит от направления нормали к условному свету сверху-слева
      final shade = len > 1e-3 ? (((dx / len) * 0.65 - (dy / len) * 0.75) + 1.0) * 0.5 : 0.5;
      walls.add((i: i, next: next, avgY: avgY, shade: shade.clamp(0.0, 1.0)));
    }
    walls.sort((a, b) => a.avgY.compareTo(b.avgY));

    final wallEdgePaint = Paint()
      ..color = Colors.black.withValues(alpha: 0.22 * alphaMul)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.75
      ..strokeJoin = StrokeJoin.round;

    for (final w in walls) {
      final quad = Path()
        ..moveTo(base[w.i].dx, base[w.i].dy)
        ..lineTo(base[w.next].dx, base[w.next].dy)
        ..lineTo(roof[w.next].dx, roof[w.next].dy)
        ..lineTo(roof[w.i].dx, roof[w.i].dy)
        ..close();

      final Color wallColor = w.shade >= 0.5
          ? Color.lerp(palette.wallMid, palette.wallLight, (w.shade - 0.5) * 2.0)!
          : Color.lerp(palette.wallDark, palette.wallMid, w.shade * 2.0)!;

      canvas.drawPath(
        quad,
        Paint()..color = wallColor.withValues(alpha: 0.90 * alphaMul),
      );
      canvas.drawPath(quad, wallEdgePaint);
    }

    // 4) Кровля с мягким градиентом и деликатным архитектурным кантом (без грубой толстой белой рамки)
    final roofPath = _pathFromPoints(roof);
    final roofBounds = roofPath.getBounds();
    final roofPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          palette.roofTop.withValues(alpha: 0.94 * alphaMul),
          palette.roofBottom.withValues(alpha: 0.94 * alphaMul),
        ],
      ).createShader(roofBounds);
    canvas.drawPath(roofPath, roofPaint);

    // Тонкий внутренний парапет на крупных реальных зданиях
    if (g.hasRealFootprint && roofBounds.width >= 26 && roofBounds.height >= 18) {
      final insetPts = roof
          .map(
            (p) => Offset(
              g.roofCenter.dx + (p.dx - g.roofCenter.dx) * 0.82,
              g.roofCenter.dy + (p.dy - g.roofCenter.dy) * 0.82,
            ),
          )
          .toList();
      canvas.drawPath(
        _pathFromPoints(insetPts),
        Paint()
          ..color = Colors.white.withValues(alpha: 0.14 * alphaMul)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.85,
      );
    }

    final rimColor = isSelected
        ? (isDark ? Colors.white : HeatingNetworkPalette.selectionGlowLight)
        : (isHovered ? Colors.white.withValues(alpha: 0.95) : palette.rim.withValues(alpha: 0.65 * alphaMul));
    canvas.drawPath(
      roofPath,
      Paint()
        ..color = rimColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = isSelected ? 2.2 : (isHovered ? 1.8 : 1.1)
        ..strokeJoin = StrokeJoin.round,
    );

    // 5) Компактная дымовая труба котельной (возвращает верхнюю Y-координату для подписи)
    final chimneyTopY = _paintChimney(
      canvas,
      g,
      alphaMul: alphaMul,
      isEmergency: status == 'full',
    );

    // 6) Подпись строго НАД верхней границей кровли и трубы (без наложений!)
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
    final stackH = (g.extrudePx * 0.62).clamp(7.0, 17.0);
    final stackW = (g.extrudePx * 0.22).clamp(3.0, 5.2);
    final basePt = g.roofCenter;
    final topPt = Offset(basePt.dx, basePt.dy - stackH);

    // Короткая тень трубы по кровле
    canvas.drawLine(
      basePt,
      Offset(basePt.dx + stackH * 0.34, basePt.dy + stackH * 0.18),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.22 * alphaMul)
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
          0.88;
      final extrudePx = rawExtrude.clamp(8.0, 56.0);
      final extrudeVec = Offset(0.0, -extrudePx);
      final roofScreen = baseScreen.map((p) => p + extrudeVec).toList();

      canvas.drawPath(
        _pathFromPoints(baseScreen),
        Paint()..color = HeatingNetworkPalette.boiler3dNormal.withValues(alpha: 0.22),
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
          Paint()..color = const Color(0xFF0E7490).withValues(alpha: 0.46),
        );
        canvas.drawPath(
          quad,
          Paint()
            ..color = Colors.white.withValues(alpha: 0.50)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.9,
        );
      }

      final roofPath = _pathFromPoints(roofScreen);
      canvas.drawPath(
        roofPath,
        Paint()..color = const Color(0xFF14B8A6).withValues(alpha: 0.58),
      );
      canvas.drawPath(
        roofPath,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.92)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..strokeJoin = StrokeJoin.round,
      );

      final areaM2 = polygonAreaM2(previewGeo);
      if (areaM2 >= 1.0) {
        final center = _polygonScreenCenter(roofScreen);
        final text =
            '${areaM2.round()} м² · ${draftBuildingHeightM.toStringAsFixed(draftBuildingHeightM % 1 == 0 ? 0 : 1)} м';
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
          Paint()..color = const Color(0xFF0F172A).withValues(alpha: 0.88),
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

    final committedCount = pts.length;
    for (int i = 0; i < committedCount; i++) {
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
