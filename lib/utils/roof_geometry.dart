/// Геометрия крыш и фасадов в логических пикселях, экранная ось Y вниз.
library;

import 'dart:math' as math;
import 'dart:ui';

double _cross(Offset a, Offset b) => a.dx * b.dy - a.dy * b.dx;
double _dot(Offset a, Offset b) => a.dx * b.dx + a.dy * b.dy;

Rect screenRingBounds(List<Offset> p) {
  if (p.isEmpty) return Rect.zero;
  var left = p.first.dx;
  var right = left;
  var top = p.first.dy;
  var bottom = top;
  for (final v in p) {
    left = math.min(left, v.dx);
    top = math.min(top, v.dy);
    right = math.max(right, v.dx);
    bottom = math.max(bottom, v.dy);
  }
  return Rect.fromLTRB(left, top, right, bottom);
}

/// Перенос начала координат сохраняет точность вдали от видимой области.
double signedScreenArea(List<Offset> ring) {
  var area = 0.0;
  for (var i = 2; i < ring.length; i++) {
    area += _cross(ring[i - 1] - ring.first, ring[i] - ring.first);
  }
  return area / 2;
}

Offset screenPolygonCentroid(List<Offset> ring) {
  var sum = Offset.zero;
  var area2 = 0.0;
  for (var i = 2; i < ring.length; i++) {
    final a = ring[i - 1] - ring.first;
    final b = ring[i] - ring.first;
    final cross = _cross(a, b);
    area2 += cross;
    sum += (a + b) * cross;
  }
  if (area2.abs() < 1e-6) return screenRingBounds(ring).center;
  return ring.first + sum / (3 * area2);
}

typedef BuildingWall = ({
  int i,
  int next,
  double avgY,
  double sunFactor,
  double edgeLenPx,
});

/// Порядок и отсечение граней общие у отрисовки, предпросмотра и hit-test.
List<BuildingWall> visibleBuildingWalls(List<Offset> base) {
  final sign = signedScreenArea(base).sign;
  final result = <BuildingWall>[];
  for (var i = 0; i < base.length; i++) {
    final next = (i + 1) % base.length;
    final d = base[next] - base[i];
    final len = d.distance;
    if (len < 1e-3) continue;
    final ny = -d.dx * sign / len;
    if (ny <= 0.001) continue;
    final nx = d.dy * sign / len;
    result.add((
      i: i,
      next: next,
      avgY: (base[i].dy + base[next].dy) * 0.5,
      edgeLenPx: len,
      sunFactor: ((1 - nx * 0.82 - ny * 0.57) * 0.5).clamp(0.0, 1.0),
    ));
  }
  return result..sort((a, b) => a.avgY.compareTo(b.avgY));
}

bool _intersects(Offset a, Offset b, Offset c, Offset d) {
  const eps = 1e-7;
  if (math.max(a.dx, b.dx) < math.min(c.dx, d.dx) - eps ||
      math.max(c.dx, d.dx) < math.min(a.dx, b.dx) - eps ||
      math.max(a.dy, b.dy) < math.min(c.dy, d.dy) - eps ||
      math.max(c.dy, d.dy) < math.min(a.dy, b.dy) - eps) {
    return false;
  }
  return _cross(b - a, c - a) * _cross(b - a, d - a) <= eps &&
      _cross(d - c, a - c) * _cross(d - c, b - c) <= eps;
}

/// Пересечение двух смещённых прямых через биссектрису единичных нормалей.
/// Рёбра на входе и выходе соответствуют друг другу индекс в индекс.
List<Offset> _parallelRing(List<Offset> ring, double delta) {
  final sign = signedScreenArea(ring).sign;
  if (sign == 0 || ring.length < 3) return const [];
  final normals = <Offset>[];
  for (var i = 0; i < ring.length; i++) {
    final d = ring[(i + 1) % ring.length] - ring[i];
    if (d.distance < 1e-5) return const [];
    normals.add(Offset(-d.dy, d.dx) * (sign / d.distance));
  }
  final result = <Offset>[];
  for (var i = 0; i < ring.length; i++) {
    final a = normals[(i + ring.length - 1) % ring.length];
    final b = normals[i];
    final den = 1 + _dot(a, b);
    if (den < 0.02) return const [];
    result.add(ring[i] + (a + b) * (delta / den));
  }
  return result;
}

bool _validInset(List<Offset> ring, List<Offset> inset) {
  final n = ring.length;
  if (inset.length != n) return false;
  for (var i = 0; i < n; i++) {
    final next = (i + 1) % n;
    final a = inset[i];
    final b = inset[next];
    // Схлопнувшееся крыло: смещённое ребро развернулось.
    if (_dot(b - a, ring[next] - ring[i]) <= 1e-6) return false;
    for (var j = 0; j < n; j++) {
      final k = (j + 1) % n;
      if (_intersects(a, b, ring[j], ring[k])) return false;
      if (j > i &&
          j != next &&
          k != i &&
          _intersects(a, b, inset[j], inset[k])) {
        return false;
      }
    }
  }
  // Любой выход наружу уже пересёк бы границу. Достаточно одной точки.
  return (Path()..addPolygon(ring, true)).contains(inset.first);
}

/// На узких крыльях уменьшаем отступ. Для вырожденного контура без
/// безопасного отступа пропускаем декоративную фаску.
List<Offset> inwardOffsetScreenPolygon(List<Offset> poly, double insetPx) {
  if (poly.length < 3 || !insetPx.isFinite || insetPx <= 0) return const [];
  for (var attempt = 0; attempt < 7; attempt++) {
    final inset = _parallelRing(poly, insetPx);
    if (inset.isEmpty) return const [];
    if (_validInset(poly, inset)) return inset;
    insetPx /= 2;
  }
  return const [];
}

/// Вальмовая кровля допустима только на выпуклом почти прямоугольном основании.
bool isHippedRoofFootprint(List<Offset> ring) {
  if (ring.length != 4) return false;
  final sign = signedScreenArea(ring).sign;
  for (var i = 0; i < 4; i++) {
    final a = ring[(i + 1) % 4] - ring[i];
    final b = ring[(i + 2) % 4] - ring[(i + 1) % 4];
    if (a.distance < 1 ||
        _cross(a, b) * sign < 0.95 * a.distance * b.distance) {
      return false;
    }
  }
  return true;
}

/// Для сложной крыши верхняя площадка лежит строго внутри стен, без
/// вынесенного в проём конька. Для вальмовой — две точки на оси дома.
class PitchedRoofGeometry {
  final List<Offset> eaves;
  final List<Offset> deck;
  final List<List<Offset>> slopes;
  final Rect? flue;

  const PitchedRoofGeometry._(this.eaves, this.deck, this.slopes, this.flue);

  bool get isHipped => deck.length == 2;

  factory PitchedRoofGeometry(
    List<Offset> roof,
    double lift, {
    required bool detailed,
    required bool compact,
  }) {
    final hipped = compact || isHippedRoofFootprint(roof);
    final eaves = hipped && detailed && !compact
        ? _parallelRing(roof, -1.2)
        : roof;
    final List<Offset> deck;
    final List<Offset> upper;
    Rect? flue;
    if (hipped) {
      final edgeA = eaves[1] - eaves[0];
      final edgeB = eaves[2] - eaves[1];
      final axis = compact
          ? eaves[1] - eaves[3]
          : (edgeA.distance >= edgeB.distance ? edgeA : edgeB);
      final center = screenPolygonCentroid(eaves);
      final top = center - Offset(0, lift);
      final half = axis * 0.26;
      deck = [top - half, top + half];
      upper = [
        for (final p in eaves)
          _dot(p - center, axis) <= 0 ? deck.first : deck.last,
      ];
      if (detailed && !compact && lift >= 7) {
        flue = Rect.fromCenter(
          center:
              Offset.lerp(deck.first, deck.last, .72)! - const Offset(0, 1.1),
          width: 4.2,
          height: 5.2,
        );
      }
    } else {
      deck = inwardOffsetScreenPolygon(roof, lift.clamp(1.8, 7.0));
      upper = deck;
    }
    final slopes = <List<Offset>>[];
    if (upper.length == eaves.length) {
      for (var i = 0; i < eaves.length; i++) {
        final j = (i + 1) % eaves.length;
        slopes.add([eaves[i], eaves[j], upper[j], upper[i]]);
      }
      slopes.sort((a, b) => (a[0].dy + a[1].dy).compareTo(b[0].dy + b[1].dy));
    }
    return PitchedRoofGeometry._(eaves, deck, slopes, flue);
  }

  double get topY => math.min(
    screenRingBounds(eaves).top,
    math.min(
      flue == null ? double.infinity : flue!.top - 1.2,
      deck.isEmpty ? double.infinity : screenRingBounds(deck).top,
    ),
  );

  bool contains(Offset point) {
    if ((Path()..addPolygon(eaves, true)).contains(point)) return true;
    if (!isHipped) return false;
    return (flue?.contains(point) ?? false) ||
        slopes.any((face) => (Path()..addPolygon(face, true)).contains(point));
  }
}
