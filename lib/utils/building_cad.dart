/// Небольшие контуры зданий рассчитываем в локальной плоскости восток / север.
/// Координаты карты не зависят от масштаба и поворота камеры.
library;

import 'dart:math' as math;
import 'dart:ui' show Offset;

import 'package:latlong2/latlong.dart';

import 'heating_network_geometry.dart' show kEarthRadiusM, polygonAreaM2, polygonCentroid;

class _Plane {
  static const _perDegree = kEarthRadiusM * math.pi / 180;
  final LatLng origin;
  final double _perLon;

  _Plane(this.origin)
    : _perLon = _perDegree * math.cos(origin.latitudeInRad).abs().clamp(1e-8, 1.0);

  Offset project(LatLng p) => Offset(
    (p.longitude - origin.longitude) * _perLon,
    (p.latitude - origin.latitude) * _perDegree,
  );

  LatLng unproject(Offset p) =>
      LatLng(origin.latitude + p.dy / _perDegree, origin.longitude + p.dx / _perLon);
}

double _dot(Offset a, Offset b) => a.dx * b.dx + a.dy * b.dy;
double _cross(Offset a, Offset b) => a.dx * b.dy - a.dy * b.dx;
Offset _normal(Offset v) => Offset(-v.dy, v.dx);

typedef BuildingRectangle = ({List<LatLng> points, double widthM, double depthM, double angleDeg});

/// Третья точка задаёт только глубину с учётом стороны от фасада.
/// Нулевая глубина допустима в предпросмотре, но не при фиксации.
BuildingRectangle buildRotatedRectangleFrom3Points(LatLng p1, LatLng p2, LatLng cursor) {
  final plane = _Plane(p1);
  final base = plane.project(p2);
  final width = base.distance;
  final normal = width > 0 ? _normal(base) / width : Offset.zero;
  final depth = _dot(plane.project(cursor), normal);
  final offset = normal * depth;
  return (
    points: [p1, p2, plane.unproject(base + offset), plane.unproject(offset)],
    widthM: width,
    depthM: depth.abs(),
    angleDeg: base.direction * 180 / math.pi,
  );
}

bool _intersects(Offset a, Offset b, Offset c, Offset d) {
  const eps = 1e-7;
  if (math.max(a.dx, b.dx) + eps < math.min(c.dx, d.dx) ||
      math.max(c.dx, d.dx) + eps < math.min(a.dx, b.dx) ||
      math.max(a.dy, b.dy) + eps < math.min(c.dy, d.dy) ||
      math.max(c.dy, d.dy) + eps < math.min(a.dy, b.dy)) {
    return false;
  }
  bool straddles(Offset start, Offset end, Offset p, Offset q) {
    final x = _cross(end - start, p - start);
    final y = _cross(end - start, q - start);
    return (x <= eps && y >= -eps) || (y <= eps && x >= -eps);
  }

  return straddles(a, b, c, d) && straddles(c, d, a, b);
}

/// Индексы начала конфликтующих рёбер. Общая вершина соседних стен допустима,
/// обратный ход по той же стене и соприкосновения несмежных рёбер — нет.
Set<int> detectPolygonSelfIntersections(List<LatLng> ring) {
  if (ring.length < 3) return const {};
  final plane = _Plane(ring.first);
  final pts = ring.map(plane.project).toList();
  final n = pts.length;
  final bad = <int>{};
  for (var i = 0; i < n; i++) {
    final a = pts[i];
    final b = pts[(i + 1) % n];
    final c = pts[(i + 2) % n];
    if ((a - b).distance < 0.01) bad.add(i);
    if (_cross(a - b, c - b).abs() < 1e-7 && _dot(a - b, c - b) > 0) {
      bad.addAll([i, (i + 1) % n]);
    }
    for (var j = i + 2; j < n; j++) {
      if (i == 0 && j == n - 1) continue;
      if (_intersects(a, b, pts[j], pts[(j + 1) % n])) bad.addAll([i, j]);
    }
  }
  return bad;
}

/// Единый обход против часовой стрелки с сохранением первой точки.
/// У простой «бабочки» разворачиваем ровно одну из пересекающихся ветвей.
List<LatLng> normalizePolygonWinding(List<LatLng> ring) {
  if (ring.length < 3) return List.of(ring);
  final out = List.of(ring);
  if (out.first == out.last) out.removeLast();
  if (out.length == 4) {
    final crossing = detectPolygonSelfIntersections(out);
    if (crossing.length == 2 && crossing.last == crossing.first + 2) {
      final i = crossing.first + 1;
      final old = out[i];
      out[i] = out[i + 1];
      out[i + 1] = old;
    }
  }
  final plane = _Plane(out.first);
  var signed = 0.0;
  for (var i = 1; i + 1 < out.length; i++) {
    signed += _cross(plane.project(out[i]), plane.project(out[i + 1]));
  }
  return signed < 0 ? [out.first, ...out.skip(1).toList().reversed] : out;
}

int longestBuildingWallIndex(List<LatLng> ring) {
  if (ring.isEmpty) return -1;
  final plane = _Plane(ring.first);
  var longest = -1.0;
  var index = 0;
  for (var i = 0; i < ring.length; i++) {
    final length = (plane.project(ring[(i + 1) % ring.length]) - plane.project(ring[i])).distance;
    if (length > longest + 0.01) {
      index = i;
      longest = length;
    }
  }
  return index;
}

/// Совмещает почти прямые углы (72..108°) с осями самой длинной стены.
/// Каждая цепочка соосных стен получает общую координату за один проход,
/// в том числе цепочка через вершину 0. Диагональные срезы сохраняются.
List<LatLng> orthogonalizeBuildingPolygon(List<LatLng> ring) {
  final n = ring.length;
  if (n < 4 || detectPolygonSelfIntersections(ring).isNotEmpty) return ring;
  final center = polygonCentroid(ring);
  final plane = _Plane(center);
  final pts = ring.map(plane.project).toList();
  final longest = longestBuildingWallIndex(ring);
  final axis = pts[(longest + 1) % n] - pts[longest];
  if (axis.distance < 0.01) return ring;
  final u = axis / axis.distance;
  final v = _normal(u);
  final x = pts.map((p) => _dot(p, u)).toList();
  final y = pts.map((p) => _dot(p, v)).toList();
  final tolerance = math.sin(18 * math.pi / 180);
  final edges = [for (var i = 0; i < n; i++) pts[(i + 1) % n] - pts[i]];
  final nearRight = [
    for (var i = 0; i < n; i++)
      _dot(edges[i], edges[(i + n - 1) % n]).abs() <=
          tolerance * edges[i].distance * edges[(i + n - 1) % n].distance,
  ];
  void align(List<double> coords) {
    final joins = [
      for (var i = 0; i < n; i++)
        (nearRight[i] || nearRight[(i + 1) % n] || i == longest) &&
            (coords[i] - coords[(i + 1) % n]).abs() <= tolerance * edges[i].distance,
    ];
    final split = joins.indexOf(false);
    if (split < 0) return;
    var start = split + 1;
    var sum = 0.0;
    for (var i = start; i <= split + n; i++) {
      sum += coords[i % n];
      if (joins[i % n]) continue;
      final mean = sum / (i - start + 1);
      for (var j = start; j <= i; j++) {
        coords[j % n] = mean;
      }
      sum = 0;
      start = i + 1;
    }
  }

  align(x);
  align(y);
  var result = [for (var i = 0; i < n; i++) plane.unproject(u * x[i] + v * y[i])];
  if (detectPolygonSelfIntersections(result).isNotEmpty) return ring;
  final area = polygonAreaM2(ring);
  if (area < 1e-4) return ring;
  // Площадь при географическом пересчёте зависит от широты первой точки.
  // Повторяем поправку после возврата центроида на место.
  for (var iteration = 0; iteration < 3; iteration++) {
    final newArea = polygonAreaM2(result);
    if (newArea < 1e-4) return ring;
    final scale = math.sqrt(area / newArea);
    final shift = plane.project(polygonCentroid(result));
    result = [for (final p in result) plane.unproject((plane.project(p) - shift) * scale)];
  }
  return result;
}

List<LatLng> rotateBuildingPolygon(List<LatLng> ring, double radians) {
  if (ring.length < 3 || !radians.isFinite) return ring;
  final plane = _Plane(polygonCentroid(ring));
  final u = Offset.fromDirection(radians);
  final v = _normal(u);
  return ring.map((point) {
    final p = plane.project(point);
    return plane.unproject(u * p.dx + v * p.dy);
  }).toList();
}

/// Сдвигает обе вершины стены на нормальную составляющую перемещения.
List<LatLng> slideBuildingWall(List<LatLng> ring, int index, double dLat, double dLon) {
  if (index < 0 || index >= ring.length) return ring;
  final j = (index + 1) % ring.length;
  final plane = _Plane(ring[index]);
  final edge = plane.project(ring[j]);
  if (edge.distance < 0.01) return ring;
  final normal = _normal(edge) / edge.distance;
  final delta = plane.project(LatLng(ring[index].latitude + dLat, ring[index].longitude + dLon));
  final offset = normal * _dot(delta, normal);
  return List<LatLng>.of(ring)
    ..[index] = plane.unproject(offset)
    ..[j] = plane.unproject(edge + offset);
}

/// Изменение курса, от 0° на прямой до 180° при развороте.
double? pipeTurnAngleDeg(LatLng a, LatLng b, LatLng c) {
  final plane = _Plane(b);
  final incoming = -plane.project(a);
  final outgoing = plane.project(c);
  if (incoming.distance < 0.05 || outgoing.distance < 0.05) return null;
  return math.atan2(_cross(incoming, outgoing).abs(), _dot(incoming, outgoing)) * 180 / math.pi;
}
