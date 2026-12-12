/// Слой 2.5D/3D-зданий котельных поверх `FlutterMap` (заменяет плоские круглые пины).
///
/// Возможности:
/// - рисует каждую котельную как объёмное 3D-здание (тень, направленное освещение стен,
///   кровля с обводкой, фирменная дымовая труба котельной);
/// - берёт произвольный контур и высоту из `additionalData['building_polygon']` /
///   `additionalData['building_height_m']`, либо строит типовое 3D-здание 16×11 м
///   (на мелком зуме `< 14.5` — аккуратное фиксированное изометрическое 3D-здание);
/// - подсвечивает само здание по статусу (бирюза / янтарь / пульсирующий красный при аварии),
///   при наведении мышкой (hover) и выделении;
/// - в режиме рисования `NetworkEditorTool.drawBoilerBuilding` показывает живой 3D-предпросмотр
///   строящегося здания и площадь кровли в `м²`.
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
  final bool hasCustomPolygon;

  const Boiler3DScreenGeometry({
    required this.boilerHouse,
    required this.basePolygon,
    required this.roofPolygon,
    required this.baseCenter,
    required this.roofCenter,
    required this.extrudePx,
    required this.hasCustomPolygon,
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
  double liftPx = 0.0,
}) {
  final centerGeo = LatLng(boilerHouse.latitude, boilerHouse.longitude);
  final customRing = parseBoilerBuildingPolygon(boilerHouse.additionalData);
  final heightM = parseBoilerBuildingHeightM(boilerHouse.additionalData);
  final zoom = camera.zoom;

  final geoRing = customRing ?? defaultBoilerBuildingFootprint(centerGeo);
  final projectedRing = geoRing.map((p) => _projectPoint(camera, p)).toList();
  final spanPx = _polygonScreenSpan(projectedRing);

  final List<Offset> basePoly;
  final double extrudePx;

  // Если масштаб крупный (или пользовательский контур достаточно крупный на экране),
  // используем реальный географический многоугольник; на обзорном зуме —
  // компактный изометрический 3D-корпус фиксированного размера, чтобы котельная
  // оставалась чётким 3D-зданием на любом масштабе.
  if (zoom >= 14.5 || (customRing != null && spanPx >= 18.0)) {
    basePoly = projectedRing;
    final rawExtrude = metersToScreenPixels(
          meters: heightM,
          latitudeDeg: boilerHouse.latitude,
          zoom: zoom,
        ) *
        1.15;
    extrudePx = rawExtrude.clamp(10.0, 56.0) + liftPx;
  } else {
    final c = _projectPoint(camera, customRing != null ? polygonCentroid(customRing) : centerGeo);
    const halfW = 12.5;
    const halfH = 8.5;
    const skewX = 3.5;
    basePoly = <Offset>[
      Offset(c.dx - halfW + skewX, c.dy - halfH),
      Offset(c.dx + halfW + skewX, c.dy - halfH),
      Offset(c.dx + halfW - skewX, c.dy + halfH),
      Offset(c.dx - halfW - skewX, c.dy + halfH),
    ];
    extrudePx = (11.5 + (heightM - 6.0) * 0.4).clamp(10.0, 18.0) + liftPx;
  }

  final extrudeVec = Offset(-extrudePx * 0.24, -extrudePx);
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
    hasCustomPolygon: customRing != null,
  );
}

/// Точный hit-test по 3D-зданиям котельных (кровля + стены + основание + буфер вокруг центра).
BoilerHouseResponse? findBoiler3DAtScreenPoint({
  required Offset screenPoint,
  required MapCamera camera,
  required List<BoilerHouseResponse> boilerHouses,
  int? filterBoilerHouseId,
  double fallbackRadiusPt = 24.0,
}) {
  final geoms = <Boiler3DScreenGeometry>[];
  for (final bh in boilerHouses) {
    if (filterBoilerHouseId != null && bh.id != filterBoilerHouseId) continue;
    if (bh.latitude == 0 && bh.longitude == 0) continue;
    geoms.add(computeBoiler3DScreenGeometry(boilerHouse: bh, camera: camera));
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
  final Color wallDark;
  final Color rim;
  final Color glow;

  const _BuildingPalette({
    required this.roofTop,
    required this.roofBottom,
    required this.wallLight,
    required this.wallDark,
    required this.rim,
    required this.glow,
  });
}

class _Boiler3DBuildingPainter extends CustomPainter {
  final MapCamera camera;
  final List<BoilerHouseResponse> boilerHouses;
  final Map<int, String> colorStatuses;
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
        roofTop: isHighlighted ? const Color(0xFFFCA5A5) : const Color(0xFFF87171),
        roofBottom: const Color(0xFFDC2626),
        wallLight: const Color(0xFFEF4444),
        wallDark: const Color(0xFF991B1B),
        rim: const Color(0xFFFEE2E2),
        glow: const Color(0xFFEF4444),
      );
    }
    if (status == 'partial') {
      return _BuildingPalette(
        roofTop: isHighlighted ? const Color(0xFFFDBA74) : const Color(0xFFFB923C),
        roofBottom: const Color(0xFFEA580C),
        wallLight: const Color(0xFFF97316),
        wallDark: const Color(0xFFC2410C),
        rim: const Color(0xFFFFEDD5),
        glow: const Color(0xFFF97316),
      );
    }
    return _BuildingPalette(
      roofTop: isHighlighted ? const Color(0xFF2DD4BF) : const Color(0xFF14B8A6),
      roofBottom: isHighlighted ? const Color(0xFF0D9488) : HeatingNetworkPalette.boiler3dNormal,
      wallLight: isHighlighted ? const Color(0xFF14B8A6) : const Color(0xFF0E7490),
      wallDark: isHighlighted ? const Color(0xFF0F766E) : const Color(0xFF155E75),
      rim: isHighlighted ? const Color(0xFFFFFFFF) : const Color(0xFFCCFBF1),
      glow: const Color(0xFF2DD4BF),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final screenRect = Rect.fromLTWH(-120, -120, size.width + 240, size.height + 240);

    // 1. Собираем видимые 3D-котельные и сортируем по Y (задние сначала, передние поверх).
    final geoms = <Boiler3DScreenGeometry>[];
    for (final bh in boilerHouses) {
      if (filterBoilerHouseId != null && bh.id != filterBoilerHouseId) continue;
      if (bh.latitude == 0 && bh.longitude == 0) continue;
      final isSelected = bh.id == selectedBoilerHouseId;
      final isHovered = bh.id == hoveredBoilerHouseId;
      final lift = isSelected ? 3.5 : (isHovered ? 2.5 : 0.0);
      final g = computeBoiler3DScreenGeometry(
        boilerHouse: bh,
        camera: camera,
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

    // 2. Живой 3D-предпросмотр строящейся котельной.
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
    final alphaMul = isDimmed ? 0.55 : 1.0;

    // 1) Падающая тень на землю (вниз-вправо)
    final shadowShift = Offset(g.extrudePx * 0.44, g.extrudePx * 0.34);
    final shadowPath = _pathFromPoints(base.map((p) => p + shadowShift).toList());
    canvas.drawPath(
      shadowPath,
      Paint()
        ..color = Colors.black.withValues(alpha: (isDark ? 0.42 : 0.24) * alphaMul)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5.0),
    );

    // 2) Пульсирующее свечение при аварии ИЛИ мягкое свечение при hover / выделении
    if (status == 'full' || status == 'partial') {
      final pulseAlpha = (0.28 + 0.34 * pulseValue);
      final basePath = _pathFromPoints(base);
      canvas.drawPath(
        basePath,
        Paint()
          ..color = palette.glow.withValues(alpha: pulseAlpha)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 6.0 + 5.0 * pulseValue
          ..strokeJoin = StrokeJoin.round
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6.0),
      );
    } else if (isSelected || isHovered) {
      final glowColor = isSelected
          ? (isDark ? Colors.white : HeatingNetworkPalette.selectionGlowLight)
          : palette.glow;
      canvas.drawPath(
        _pathFromPoints(base),
        Paint()
          ..color = glowColor.withValues(alpha: isSelected ? 0.72 : 0.55)
          ..style = PaintingStyle.stroke
          ..strokeWidth = isSelected ? 7.0 : 6.0
          ..strokeJoin = StrokeJoin.round
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4.5),
      );
    }

    // 3) Экструдированные боковые стены (сортировка от дальних к ближним)
    final walls = <({int i, int next, double avgY, bool isLit})>[];
    for (int i = 0; i < base.length; i++) {
      final next = (i + 1) % base.length;
      final a = base[i];
      final b = base[next];
      final avgY = (a.dy + b.dy) * 0.5;
      // Направление ребра определяет, освещена ли грань (верхне-левый источник света)
      final dx = b.dx - a.dx;
      final dy = b.dy - a.dy;
      final isLit = (dx - dy) >= 0;
      walls.add((i: i, next: next, avgY: avgY, isLit: isLit));
    }
    walls.sort((a, b) => a.avgY.compareTo(b.avgY));

    final wallEdgePaint = Paint()
      ..color = Colors.black.withValues(alpha: 0.16 * alphaMul)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.85
      ..strokeJoin = StrokeJoin.round;

    for (final w in walls) {
      final quad = Path()
        ..moveTo(base[w.i].dx, base[w.i].dy)
        ..lineTo(base[w.next].dx, base[w.next].dy)
        ..lineTo(roof[w.next].dx, roof[w.next].dy)
        ..lineTo(roof[w.i].dx, roof[w.i].dy)
        ..close();
      final wallColor = (w.isLit ? palette.wallLight : palette.wallDark)
          .withValues(alpha: 0.96 * alphaMul);
      canvas.drawPath(quad, Paint()..color = wallColor);
      canvas.drawPath(quad, wallEdgePaint);
    }

    // 4) Кровля (градиент + аккуратная световая фаска по периметру)
    final roofPath = _pathFromPoints(roof);
    final roofBounds = roofPath.getBounds();
    final roofPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          palette.roofTop.withValues(alpha: alphaMul),
          palette.roofBottom.withValues(alpha: alphaMul),
        ],
      ).createShader(roofBounds);
    canvas.drawPath(roofPath, roofPaint);

    // Внутренний «парапет» кровли (добавляет объём и реалистичность промздания)
    if (roofBounds.width >= 24 && roofBounds.height >= 16) {
      final insetPts = roof
          .map(
            (p) => Offset(
              g.roofCenter.dx + (p.dx - g.roofCenter.dx) * 0.78,
              g.roofCenter.dy + (p.dy - g.roofCenter.dy) * 0.78,
            ),
          )
          .toList();
      canvas.drawPath(
        _pathFromPoints(insetPts),
        Paint()
          ..color = Colors.white.withValues(alpha: 0.14 * alphaMul)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.0,
      );
    }

    // Яркий контур кровли
    final rimColor = isSelected
        ? (isDark ? Colors.white : HeatingNetworkPalette.selectionGlowLight)
        : (isHovered ? Colors.white : palette.rim.withValues(alpha: 0.92 * alphaMul));
    canvas.drawPath(
      roofPath,
      Paint()
        ..color = rimColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = isSelected ? 2.8 : (isHovered ? 2.4 : 1.35)
        ..strokeJoin = StrokeJoin.round,
    );

    // 5) Фирменная дымовая труба котельной (отличает котельную от обычных домов)
    _paintChimney(
      canvas,
      g,
      alphaMul: alphaMul,
      isEmergency: status == 'full',
    );

    // 6) Компактная подпись над кровлей на крупном зуме, при наведении или выделении
    if (camera.zoom >= 15.2 || isSelected || isHovered || status == 'full') {
      _paintRoofLabel(
        canvas,
        g,
        status: status,
        isSelected: isSelected,
        isHovered: isHovered,
      );
    }
  }

  void _paintChimney(
    Canvas canvas,
    Boiler3DScreenGeometry g, {
    required double alphaMul,
    required bool isEmergency,
  }) {
    final stackH = (g.extrudePx * 0.72).clamp(9.0, 26.0);
    final stackW = (g.extrudePx * 0.24).clamp(3.6, 7.2);
    // Смещаем трубу чуть правее и выше центра кровли
    final basePt = Offset(
      g.roofCenter.dx + stackW * 0.7,
      g.roofCenter.dy - stackW * 0.25,
    );
    final topPt = Offset(basePt.dx - stackH * 0.10, basePt.dy - stackH);

    // Тень трубы по кровле
    canvas.drawLine(
      basePt,
      Offset(basePt.dx + stackH * 0.36, basePt.dy + stackH * 0.22),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.24 * alphaMul)
        ..strokeWidth = stackW * 0.75
        ..strokeCap = StrokeCap.round,
    );

    // Ствол трубы (светло-серый металлический цилиндр)
    final bodyRect = Rect.fromPoints(
      Offset(topPt.dx - stackW * 0.5, topPt.dy),
      Offset(basePt.dx + stackW * 0.5, basePt.dy),
    );
    final bodyPath = Path()
      ..moveTo(basePt.dx - stackW * 0.56, basePt.dy)
      ..lineTo(basePt.dx + stackW * 0.56, basePt.dy)
      ..lineTo(topPt.dx + stackW * 0.42, topPt.dy)
      ..lineTo(topPt.dx - stackW * 0.42, topPt.dy)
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

    // Сигнальная красно-белая полоса в верхней трети трубы
    final bandStart = Offset.lerp(topPt, basePt, 0.18)!;
    final bandEnd = Offset.lerp(topPt, basePt, 0.36)!;
    canvas.drawLine(
      bandStart,
      bandEnd,
      Paint()
        ..color = const Color(0xFFEF4444).withValues(alpha: 0.92 * alphaMul)
        ..strokeWidth = stackW * 0.92
        ..strokeCap = StrokeCap.butt,
    );

    // Оголовок трубы
    canvas.drawOval(
      Rect.fromCenter(center: topPt, width: stackW * 0.92, height: stackW * 0.42),
      Paint()
        ..color = (isEmergency ? const Color(0xFF7F1D1D) : const Color(0xFF334155))
            .withValues(alpha: alphaMul),
    );
  }

  void _paintRoofLabel(
    Canvas canvas,
    Boiler3DScreenGeometry g, {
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
          color: isSelected || isHovered || status == 'full'
              ? Colors.white
              : (isDark ? Colors.white : const Color(0xFF0F172A)),
          fontSize: isSelected || isHovered ? 11.0 : 10.2,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.15,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout(maxWidth: 168);

    const padX = 7.0;
    const padY = 3.0;
    final pillW = tp.width + padX * 2;
    final pillH = tp.height + padY * 2;
    final stackH = (g.extrudePx * 0.72).clamp(9.0, 26.0);
    final pillCenter = Offset(g.roofCenter.dx, g.roofCenter.dy - stackH - pillH * 0.65 - 4);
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
        ..color = Colors.black.withValues(alpha: 0.18)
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
        ..strokeWidth = isSelected ? 1.5 : 0.9,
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

    // Если уже >= 3 углов (включая курсор), рисуем живой полупрозрачный 3D-объём!
    if (baseScreen.length >= 3) {
      final rawExtrude = metersToScreenPixels(
            meters: draftBuildingHeightM,
            latitudeDeg: previewGeo.first.latitude,
            zoom: camera.zoom,
          ) *
          1.15;
      final extrudePx = rawExtrude.clamp(12.0, 56.0);
      final extrudeVec = Offset(-extrudePx * 0.24, -extrudePx);
      final roofScreen = baseScreen.map((p) => p + extrudeVec).toList();

      // Основание
      canvas.drawPath(
        _pathFromPoints(baseScreen),
        Paint()..color = HeatingNetworkPalette.boiler3dNormal.withValues(alpha: 0.22),
      );

      // Полупрозрачные 3D-стены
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
          Paint()..color = const Color(0xFF0E7490).withValues(alpha: 0.48),
        );
        canvas.drawPath(
          quad,
          Paint()
            ..color = Colors.white.withValues(alpha: 0.55)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.0,
        );
      }

      // Полупрозрачная кровля
      final roofPath = _pathFromPoints(roofScreen);
      canvas.drawPath(
        roofPath,
        Paint()..color = const Color(0xFF14B8A6).withValues(alpha: 0.62),
      );
      canvas.drawPath(
        roofPath,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0
          ..strokeJoin = StrokeJoin.round,
      );

      // Бейдж площади и высоты прямо в центре строящейся кровли
      final areaM2 = polygonAreaM2(previewGeo);
      if (areaM2 >= 1.0) {
        final center = _polygonScreenCenter(roofScreen);
        final text = '${areaM2.round()} м² · ${draftBuildingHeightM.toStringAsFixed(draftBuildingHeightM % 1 == 0 ? 0 : 1)} м';
        final tp = TextPainter(
          text: TextSpan(
            text: text,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 11.5,
              fontWeight: FontWeight.w800,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        final rrect = RRect.fromRectAndRadius(
          Rect.fromCenter(center: center, width: tp.width + 16, height: tp.height + 8),
          const Radius.circular(10),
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
            ..strokeWidth = 1.4,
        );
        tp.paint(canvas, Offset(center.dx - tp.width / 2, center.dy - tp.height / 2));
      }
    }

    // Контур зафиксированных рёбер и «резинка» к курсору
    if (baseScreen.length >= 2) {
      final linePaint = Paint()
        ..color = const Color(0xFF14B8A6)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      for (int i = 0; i < baseScreen.length - 1; i++) {
        canvas.drawLine(baseScreen[i], baseScreen[i + 1], linePaint);
      }
    }

    // Нумерованные вершины основания
    final committedCount = pts.length;
    for (int i = 0; i < committedCount; i++) {
      final pt = _projectPoint(camera, pts[i]);
      canvas.drawCircle(
        pt,
        9.0,
        Paint()..color = i == 0 ? HeatingNetworkPalette.ageNew : HeatingNetworkPalette.boiler3dNormal,
      );
      canvas.drawCircle(
        pt,
        9.0,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0,
      );
      final tp = TextPainter(
        text: TextSpan(
          text: '${i + 1}',
          style: const TextStyle(
            color: Colors.white,
            fontSize: 9.5,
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
