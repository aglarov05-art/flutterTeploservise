/// Клиентская геометрия тепловых сетей: Гаверсинус, hit-testing 26 pt,
/// магнитное прилипание (Snapping 20 pt), локальный разрез («Ножницы») и офлайн-BFS.
///
/// ВАЖНО: чистый кроссплатформенный Dart — 100% совместим с Flutter Web.
library;

import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui';

import 'package:latlong2/latlong.dart';

import '../models/boiler_house_models.dart';
import '../models/heating_network_models.dart';
import '../models/location_models.dart';

export 'building_cad.dart';
export 'roof_geometry.dart';

const double kEarthRadiusM = 6371008.8;
const double kDefaultSegmentHitRadiusPt = 26.0;
const double kDefaultNodeHitRadiusPt = 22.0;
const double kDefaultSnapRadiusPt = 20.0;

class ProjectedCutPoint {
  final LatLng point;
  final int segmentIndex;
  final double t;
  final double distanceAlongM;
  final double offsetM;

  const ProjectedCutPoint({
    required this.point,
    required this.segmentIndex,
    required this.t,
    required this.distanceAlongM,
    required this.offsetM,
  });
}

class SplitPolylineResult {
  final List<ProjectedCutPoint> sortedCuts;
  final List<List<LatLng>> pieces;

  const SplitPolylineResult({
    required this.sortedCuts,
    required this.pieces,
  });
}

enum NetworkHitKind { node, segment }

class NetworkHitCandidate {
  final NetworkHitKind kind;
  final double distancePx;
  final NetworkNodeModel? node;
  final PipeSegmentModel? segment;

  const NetworkHitCandidate.node({
    required this.distancePx,
    required NetworkNodeModel this.node,
  })  : kind = NetworkHitKind.node,
        segment = null;

  const NetworkHitCandidate.segment({
    required this.distancePx,
    required PipeSegmentModel this.segment,
  })  : kind = NetworkHitKind.segment,
        node = null;
}

enum SnapTargetKind { node, boilerHouse, location, segmentEdge }

class SnapTarget {
  final SnapTargetKind kind;
  final bool isWallEntry;
  final LatLng point;
  final double distancePx;
  final String label;
  final NetworkNodeModel? node;
  final BoilerHouseResponse? boilerHouse;
  final SavedLocationResponse? location;
  final PipeSegmentModel? segment;

  const SnapTarget({
    this.isWallEntry = false,
    required this.kind,
    required this.point,
    required this.distancePx,
    required this.label,
    this.node,
    this.boilerHouse,
    this.location,
    this.segment,
  });
}

/// Геодезическое расстояние между двумя WGS-84 точками (метры).
double haversineDistanceM(LatLng a, LatLng b) {
  final phi1 = a.latitude * math.pi / 180.0;
  final phi2 = b.latitude * math.pi / 180.0;
  final dPhi = (b.latitude - a.latitude) * math.pi / 180.0;
  final dLambda = (b.longitude - a.longitude) * math.pi / 180.0;

  final sinPhi = math.sin(dPhi / 2.0);
  final sinLam = math.sin(dLambda / 2.0);
  final h = (sinPhi * sinPhi + math.cos(phi1) * math.cos(phi2) * sinLam * sinLam)
      .clamp(0.0, 1.0);
  final c = 2.0 * math.atan2(math.sqrt(h), math.sqrt(1.0 - h));
  return kEarthRadiusM * c;
}

/// Суммарная геодезическая длина полилинии в метрах (округление до 0.01 м).
double calculatePolylineLengthM(List<LatLng> points) {
  if (points.length < 2) return 0.0;
  double total = 0.0;
  for (int i = 0; i < points.length - 1; i++) {
    total += haversineDistanceM(points[i], points[i + 1]);
  }
  return double.parse(total.toStringAsFixed(2));
}

/// Протяжённость в однотрубном исчислении: L_1тр = L_трассы * pipeCount.
double singlePipeLengthM(double traceLengthM, int pipeCount) {
  if (traceLengthM <= 0 || pipeCount <= 0) return 0.0;
  return double.parse((traceLengthM * pipeCount).toStringAsFixed(2));
}

({double minLat, double maxLat, double minLon, double maxLon}) computeBBox(
  List<LatLng> points,
) {
  if (points.isEmpty) {
    return (minLat: 0, maxLat: 0, minLon: 0, maxLon: 0);
  }
  double minLat = points.first.latitude;
  double maxLat = points.first.latitude;
  double minLon = points.first.longitude;
  double maxLon = points.first.longitude;
  for (final p in points) {
    if (p.latitude < minLat) minLat = p.latitude;
    if (p.latitude > maxLat) maxLat = p.latitude;
    if (p.longitude < minLon) minLon = p.longitude;
    if (p.longitude > maxLon) maxLon = p.longitude;
  }
  return (minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon);
}

(double, double) _toLocalMeters(LatLng p, LatLng ref) {
  final cosLat = math.cos(ref.latitude * math.pi / 180.0);
  final x = (p.longitude - ref.longitude) * (math.pi / 180.0) * cosLat * kEarthRadiusM;
  final y = (p.latitude - ref.latitude) * (math.pi / 180.0) * kEarthRadiusM;
  return (x, y);
}

/// Ортогональная проекция географической точки на полилинию.
ProjectedCutPoint projectPointOntoPolyline(LatLng point, List<LatLng> polyline) {
  if (polyline.length < 2) {
    throw ArgumentError('Полилиния должна содержать минимум 2 точки');
  }
  ProjectedCutPoint? best;
  double cumulative = 0.0;

  for (int i = 0; i < polyline.length - 1; i++) {
    final a = polyline[i];
    final b = polyline[i + 1];
    final edgeLen = haversineDistanceM(a, b);

    final (ax, ay) = _toLocalMeters(a, point);
    final (bx, by) = _toLocalMeters(b, point);
    final abx = bx - ax;
    final aby = by - ay;
    final abSq = abx * abx + aby * aby;

    final double t = abSq <= 1e-12
        ? 0.0
        : (((-ax) * abx + (-ay) * aby) / abSq).clamp(0.0, 1.0);

    final qLat = double.parse((a.latitude + t * (b.latitude - a.latitude)).toStringAsFixed(7));
    final qLon = double.parse((a.longitude + t * (b.longitude - a.longitude)).toStringAsFixed(7));
    final q = LatLng(qLat, qLon);
    final offsetM = haversineDistanceM(point, q);
    final distAlong = cumulative + haversineDistanceM(a, q);

    final cand = ProjectedCutPoint(
      point: q,
      segmentIndex: i,
      t: t,
      distanceAlongM: distAlong,
      offsetM: offsetM,
    );
    if (best == null || cand.offsetM < best.offsetM) {
      best = cand;
    }
    cumulative += edgeLen;
  }

  return best!;
}

void _appendDistinct(List<LatLng> target, LatLng pt) {
  if (target.isEmpty || haversineDistanceM(target.last, pt) > 1e-4) {
    target.add(pt);
  }
}

/// Локальный алгоритм разреза полилинии («Ножницы» — работает в том числе офлайн).
SplitPolylineResult splitPolylineAtPoints(
  List<LatLng> polyline,
  List<LatLng> cutPoints, {
  double minPieceLengthM = 0.5,
}) {
  if (polyline.length < 2) {
    throw ArgumentError('Полилиния должна содержать минимум 2 точки');
  }
  if (cutPoints.isEmpty) {
    throw ArgumentError('Нужна хотя бы одна точка разреза');
  }

  double totalLen = 0.0;
  for (int i = 0; i < polyline.length - 1; i++) {
    totalLen += haversineDistanceM(polyline[i], polyline[i + 1]);
  }
  if (totalLen < minPieceLengthM * (cutPoints.length + 1)) {
    throw ArgumentError('Участок слишком короткий для разреза');
  }

  final projected = cutPoints.map((cp) => projectPointOntoPolyline(cp, polyline)).toList()
    ..sort((a, b) {
      final d = a.distanceAlongM.compareTo(b.distanceAlongM);
      if (d != 0) return d;
      final si = a.segmentIndex.compareTo(b.segmentIndex);
      if (si != 0) return si;
      return a.t.compareTo(b.t);
    });

  double prevD = 0.0;
  for (final c in projected) {
    if (c.distanceAlongM - prevD < minPieceLengthM) {
      throw ArgumentError('Точки разреза слишком близко друг к другу или к краю участка');
    }
    prevD = c.distanceAlongM;
  }
  if (totalLen - prevD < minPieceLengthM) {
    throw ArgumentError('Точка разреза слишком близко к концу участка');
  }

  final pieces = <List<LatLng>>[];
  var current = <LatLng>[polyline.first];
  int cutIdx = 0;

  for (int edgeIdx = 0; edgeIdx < polyline.length - 1; edgeIdx++) {
    while (cutIdx < projected.length && projected[cutIdx].segmentIndex == edgeIdx) {
      final cutPt = projected[cutIdx].point;
      _appendDistinct(current, cutPt);
      if (current.length < 2) current.add(cutPt);
      pieces.add(current);
      current = <LatLng>[cutPt];
      cutIdx++;
    }
    _appendDistinct(current, polyline[edgeIdx + 1]);
  }
  if (current.length < 2) current.add(polyline.last);
  pieces.add(current);

  return SplitPolylineResult(sortedCuts: projected, pieces: pieces);
}

/// Расстояние в экранных пикселях (pt) от точки `p` до отрезка `a–b`.
double distancePointToSegmentPx(Offset p, Offset a, Offset b) {
  final abx = b.dx - a.dx;
  final aby = b.dy - a.dy;
  final abSq = abx * abx + aby * aby;
  if (abSq <= 1e-9) return (p - a).distance;
  final t = (((p.dx - a.dx) * abx + (p.dy - a.dy) * aby) / abSq).clamp(0.0, 1.0);
  final proj = Offset(a.dx + t * abx, a.dy + t * aby);
  return (p - proj).distance;
}

/// Поиск всех узлов и сегментов, попавших в буфер клика (`26 pt` для труб, `22 pt` для узлов).
/// Узлы идут с приоритетом перед линиями; внутри каждой группы — от ближайшего к дальнему.
List<NetworkHitCandidate> hitTestNetworkAtScreenPoint({
  required Offset tapScreenPoint,
  required Offset Function(LatLng) project,
  required List<NetworkNodeModel> nodes,
  required List<PipeSegmentModel> segments,
  double nodeHitRadiusPt = kDefaultNodeHitRadiusPt,
  double segmentHitRadiusPt = kDefaultSegmentHitRadiusPt,
}) {
  final nodeHits = <NetworkHitCandidate>[];
  for (final n in nodes) {
    if (n.isDeleted) continue;
    final p = project(n.latLng);
    final dist = (tapScreenPoint - p).distance;
    if (dist <= nodeHitRadiusPt) {
      nodeHits.add(NetworkHitCandidate.node(distancePx: dist, node: n));
    }
  }
  nodeHits.sort((a, b) => a.distancePx.compareTo(b.distancePx));

  final segHits = <NetworkHitCandidate>[];
  for (final seg in segments) {
    if (seg.isDeleted || seg.coordinates.length < 2) continue;
    double bestDist = double.infinity;
    final screenPts = seg.coordinates.map(project).toList();
    for (int i = 0; i < screenPts.length - 1; i++) {
      final d = distancePointToSegmentPx(tapScreenPoint, screenPts[i], screenPts[i + 1]);
      if (d < bestDist) bestDist = d;
    }
    if (bestDist <= segmentHitRadiusPt) {
      segHits.add(NetworkHitCandidate.segment(distancePx: bestDist, segment: seg));
    }
  }
  segHits.sort((a, b) => a.distancePx.compareTo(b.distancePx));

  return [...nodeHits, ...segHits];
}

/// Магнитное прилипание (Snapping) в радиусе `20 pt`:
/// На видимой грани приоритет у стены, вне здания — у существующих узлов.
SnapTarget? findSnapTargetAtScreenPoint({
  required Offset cursorScreenPoint,
  required Offset Function(LatLng) project,
  required LatLng Function(Offset) unproject,
  required List<NetworkNodeModel> nodes,
  required List<BoilerHouseResponse> boilerHouses,
  required List<SavedLocationResponse> locations,
  List<PipeSegmentModel> segments = const [],
  Map<int, List<LatLng>> boilerPolygons = const {},
  Map<int, List<LatLng>> housePolygons = const {},
  int? hitBoilerId,
  int? hitHouseId,
  double roofLiftPx = 0,
  bool allowSnapToSegmentEdge = false,
  double snapRadiusPt = kDefaultSnapRadiusPt,
}) {
  SnapTarget? bestNode;
  for (final n in nodes) {
    if (n.isDeleted) continue;
    final d = (cursorScreenPoint - project(n.latLng)).distance;
    if (d <= snapRadiusPt && (bestNode == null || d < bestNode.distancePx)) {
      bestNode = SnapTarget(
        kind: SnapTargetKind.node,
        point: n.latLng,
        distancePx: d,
        label: n.displayName,
        node: n,
      );
    }
  }
  final hitBuilding = hitHouseId != null || hitBoilerId != null;
  if (bestNode != null && !hitBuilding) return bestNode;

  // Полигон имеет приоритет над его геометкой. Для крыши сначала
  // опускаем курсор в плоскость основания, не меняя координаты стены.
  SnapTarget? bestBuilding;
  void consider(LatLng center, List<LatLng>? ring, bool hit,
      {BoilerHouseResponse? boiler, SavedLocationResponse? house}) {
    if (center.latitude == 0 && center.longitude == 0) return;
    if (!hit && (hitHouseId != null || hitBoilerId != null)) return;
    final wall = ring != null && ring.length >= 3;
    LatLng point = center;
    double distance;
    if (wall) {
      final cursor = cursorScreenPoint + Offset(0, hit ? roofLiftPx : 0);
      final screen = ring.map(project).toList(growable: false);
      double nearest = double.infinity;
      for (int i = 0; i < screen.length; i++) {
        final a = screen[i];
        final j = (i + 1) % ring.length;
        final delta = screen[j] - a;
        final v = cursor - a;
        final t = delta.distanceSquared < 1e-9 ? 0.0 :
            ((v.dx * delta.dx + v.dy * delta.dy) / delta.distanceSquared).clamp(0.0, 1.0);
        final d = (v - delta * t).distance;
        if (d < nearest) {
          nearest = d;
          point = LatLng(ring[i].latitude + (ring[j].latitude - ring[i].latitude) * t,
              ring[i].longitude + (ring[j].longitude - ring[i].longitude) * t);
        }
      }
      distance = hit || pointInScreenPolygon(cursor, screen) ? 0 : nearest;
    } else {
      distance = hit ? 0 : (cursorScreenPoint - project(center)).distance;
    }
    if (distance > snapRadiusPt || distance >= (bestBuilding?.distancePx ?? double.infinity)) return;
    bestBuilding = SnapTarget(
      kind: boiler != null ? SnapTargetKind.boilerHouse : SnapTargetKind.location,
      isWallEntry: wall,
      point: point,
      distancePx: distance,
      label: boiler?.address ?? house!.name,
      boilerHouse: boiler,
      location: house,
    );
  }
  for (final bh in boilerHouses) {
    consider(LatLng(bh.latitude, bh.longitude),
        cachedBuildingPolygon(bh.additionalData) ?? boilerPolygons[bh.id],
        hitBoilerId == bh.id, boiler: bh);
  }
  for (final loc in locations) {
    consider(LatLng(loc.latitude, loc.longitude),
        cachedBuildingPolygon(loc.additionalData) ?? housePolygons[loc.id],
        hitHouseId == loc.id, house: loc);
  }
  if (bestBuilding?.isWallEntry == true) return bestBuilding;
  if (bestNode != null) return bestNode;
  if (bestBuilding != null) return bestBuilding;

  if (allowSnapToSegmentEdge && segments.isNotEmpty) {
    final cursorGeo = unproject(cursorScreenPoint);
    SnapTarget? bestEdge;
    for (final seg in segments) {
      if (seg.isDeleted || seg.coordinates.length < 2) continue;
      final screenPts = seg.coordinates.map(project).toList();
      double minDist = double.infinity;
      for (int i = 0; i < screenPts.length - 1; i++) {
        final d = distancePointToSegmentPx(cursorScreenPoint, screenPts[i], screenPts[i + 1]);
        if (d < minDist) minDist = d;
      }
      if (minDist <= snapRadiusPt && (bestEdge == null || minDist < bestEdge.distancePx)) {
        final proj = projectPointOntoPolyline(cursorGeo, seg.coordinates);
        bestEdge = SnapTarget(
          kind: SnapTargetKind.segmentEdge,
          point: proj.point,
          distancePx: minDist,
          label: 'Врезка в ${seg.name ?? seg.shortMapLabel}',
          segment: seg,
        );
      }
    }
    return bestEdge;
  }

  return null;
}

/// Проверяет, соответствует ли контур задвижки запрашиваемому контуру расчёта.
bool _valveMatchesContour(PipeContour? valveContour, PipeContour? requestedContour) {
  if (requestedContour == null || valveContour == null) return true;
  if (valveContour == PipeContour.combined || requestedContour == PipeContour.combined) {
    return true;
  }
  return valveContour == requestedContour;
}

/// Анализирует задвижки узла (ТК):
/// - закрытая исправная задвижка (`!isOpen && state == holds`) с привязкой к сегменту
///   блокирует ТОЛЬКО конкретное ребро (соседние ветки из ТК продолжают питаться);
/// - непривязанные (legacy) задвижки без ссылки на сегмент сохраняют прежнее поведение:
///   если они есть и все закрыты и держат — перекрывается весь узел.
({bool nodeClosed, Set<String> blockedSegUuids}) _extractValveBlocksForNode(
  NetworkNodeModel node, {
  required Map<int, String> segUuidById,
  PipeContour? requestedContour,
}) {
  if (node.valves.isEmpty) {
    return (nodeClosed: false, blockedSegUuids: const <String>{});
  }

  final blockedSegs = <String>{};
  final unscoped = <ValveItem>[];

  for (final v in node.valves) {
    if (!_valveMatchesContour(v.contour, requestedContour)) continue;
    final isClosedAndHolds = !v.isOpen && v.state == ValveState.holds;
    if (v.hasSegmentBinding) {
      if (isClosedAndHolds) {
        String? resolvedUuid =
            (v.pipeSegmentLocalUuid != null && v.pipeSegmentLocalUuid!.isNotEmpty)
                ? v.pipeSegmentLocalUuid
                : null;
        if (resolvedUuid == null && v.pipeSegmentId != null) {
          resolvedUuid = segUuidById[v.pipeSegmentId!];
        }
        if (resolvedUuid != null) {
          blockedSegs.add(resolvedUuid);
        }
      }
    } else {
      unscoped.add(v);
    }
  }

  final nodeClosed = unscoped.isNotEmpty &&
      unscoped.every((v) => !v.isOpen && v.state == ValveState.holds);
  return (nodeClosed: nodeClosed, blockedSegUuids: blockedSegs);
}

/// Локальный офлайн-BFS расчёт затронутых домов вниз по потоку от аварии
/// (метод разрыва связности `fed_before - fed_after` — корректно работает на
/// деревьях, кольцевых сетях, 3-лучевых ТК с задвижками на отдельных ветках
/// и раздельными контурами Отопление / ГВС / 4-трубная; fallback только если
/// `hasSource == false`).
({List<int> houseIds, bool hasSource, List<String> blockedSegmentUuids}) findDownstreamImpactLocal({
  required List<NetworkNodeModel> nodes,
  required List<PipeSegmentModel> segments,
  List<SavedLocationResponse>? locations,
  int? pipeSegmentId,
  String? pipeSegmentLocalUuid,
  int? networkNodeId,
  String? networkNodeLocalUuid,
  bool respectClosedValves = true,
  PipeContour? contour,
}) {
  final activeNodes = nodes.where((n) => !n.isDeleted).toList();
  final allActiveSegs = segments.where((s) => !s.isDeleted).toList();
  final effectiveContour = contour == PipeContour.combined ? null : contour;

  final nodeByUuid = <String, NetworkNodeModel>{
    for (final n in activeNodes) n.localUuid: n,
  };
  final uuidByNodeId = <int, String>{
    for (final n in activeNodes)
      if (n.backendId != null) n.backendId!: n.localUuid,
  };

  String? resolveStartUuid(PipeSegmentModel s) {
    if (s.startNodeLocalUuid.isNotEmpty && nodeByUuid.containsKey(s.startNodeLocalUuid)) {
      return s.startNodeLocalUuid;
    }
    if (s.startNodeId != null) return uuidByNodeId[s.startNodeId!];
    return null;
  }

  String? resolveEndUuid(PipeSegmentModel s) {
    if (s.endNodeLocalUuid.isNotEmpty && nodeByUuid.containsKey(s.endNodeLocalUuid)) {
      return s.endNodeLocalUuid;
    }
    if (s.endNodeId != null) return uuidByNodeId[s.endNodeId!];
    return null;
  }

  PipeSegmentModel? targetSeg;
  NetworkNodeModel? targetNode;
  for (final s in allActiveSegs) {
    if ((pipeSegmentLocalUuid != null && s.localUuid == pipeSegmentLocalUuid) ||
        (pipeSegmentId != null && s.backendId == pipeSegmentId)) {
      targetSeg = s;
      break;
    }
  }
  if (targetSeg == null) {
    for (final n in activeNodes) {
      if ((networkNodeLocalUuid != null && n.localUuid == networkNodeLocalUuid) ||
          (networkNodeId != null && n.backendId == networkNodeId)) {
        targetNode = n;
        break;
      }
    }
  }
  if (targetSeg == null && targetNode == null) {
    return (houseIds: const [], hasSource: false, blockedSegmentUuids: const []);
  }

  // Фильтрация по контуру (если авария на сегменте не касается выбранного контура — 0 домов)
  if (targetSeg != null && !targetSeg.contour.matchesFilter(effectiveContour)) {
    return (houseIds: const [], hasSource: true, blockedSegmentUuids: const []);
  }

  final activeSegs = effectiveContour == null
      ? allActiveSegs
      : allActiveSegs.where((s) => s.contour.matchesFilter(effectiveContour)).toList();

  final segUuidById = <int, String>{
    for (final s in activeSegs)
      if (s.backendId != null) s.backendId!: s.localUuid,
  };

  final undirected = <String, List<(String, String)>>{};
  final directed = <String, List<(String, String)>>{};
  for (final s in activeSegs) {
    final u = resolveStartUuid(s);
    final v = resolveEndUuid(s);
    if (u == null || v == null) continue;
    (undirected[u] ??= []).add((v, s.localUuid));
    (undirected[v] ??= []).add((u, s.localUuid));
    (directed[u] ??= []).add((v, s.localUuid));
  }

  final seeds = <String>{};
  if (targetSeg != null) {
    final u = resolveStartUuid(targetSeg);
    final v = resolveEndUuid(targetSeg);
    if (u != null) seeds.add(u);
    if (v != null) seeds.add(v);
  } else if (targetNode != null) {
    seeds.add(targetNode.localUuid);
  }

  // Компонента связности
  final component = <String>{...seeds};
  final compQ = Queue<String>.from(seeds);
  while (compQ.isNotEmpty) {
    final cur = compQ.removeFirst();
    for (final (nxt, _) in undirected[cur] ?? const <(String, String)>[]) {
      if (component.add(nxt)) compQ.add(nxt);
    }
  }

  // Паритет с серверным graph_traversal.py:_is_valid_heat_source:
  // осиротевший узел boiler_house без boilerHouseId не считается источником тепла.
  final sources = component
      .where((u) {
        final node = nodeByUuid[u];
        return node != null &&
            node.nodeType == NetworkNodeType.boilerHouse &&
            node.boilerHouseId != null;
      })
      .toSet();
  final hasSource = sources.isNotEmpty;

  final closedNodes = <String>{};
  final blockedSegs = <String>{};
  if (respectClosedValves) {
    for (final u in component) {
      final node = nodeByUuid[u];
      if (node == null) continue;
      final res = _extractValveBlocksForNode(
        node,
        segUuidById: segUuidById,
        requestedContour: effectiveContour,
      );
      if (res.nodeClosed) {
        closedNodes.add(u);
      }
      blockedSegs.addAll(res.blockedSegUuids);
    }
  }

  Set<String> bfsFromSources({String? skipSegUuid, String? skipNodeUuid}) {
    final visited = <String>{};
    final q = Queue<String>();
    for (final src in sources) {
      if (src == skipNodeUuid) continue;
      if (visited.add(src)) q.add(src);
    }
    while (q.isNotEmpty) {
      final cur = q.removeFirst();
      if (closedNodes.contains(cur) && !sources.contains(cur)) continue;
      for (final (nxt, segUuid) in undirected[cur] ?? const <(String, String)>[]) {
        if (segUuid == skipSegUuid || nxt == skipNodeUuid) continue;
        if (blockedSegs.contains(segUuid)) continue;
        if (visited.add(nxt)) q.add(nxt);
      }
    }
    return visited;
  }

  Set<String> affectedUuids;
  if (hasSource) {
    // Разрыв связности (до/после): на кольцевой сети с резервом affectedUuids == {}
    final before = bfsFromSources();
    final after = bfsFromSources(
      skipSegUuid: targetSeg?.localUuid,
      skipNodeUuid: targetNode?.localUuid,
    );
    affectedUuids = before.difference(after);
    if (targetNode != null && before.contains(targetNode.localUuid)) {
      affectedUuids.add(targetNode.localUuid);
    }
  } else {
    // Fallback ТОЛЬКО при отсутствии котельной в компоненте (hasSource == false)
    final startDir = targetSeg != null
        ? {?resolveEndUuid(targetSeg)}
        : {if (targetNode != null) targetNode.localUuid};
    final skipBack = targetSeg != null ? resolveStartUuid(targetSeg) : null;
    final visited = <String>{...startDir};
    final q = Queue<String>.from(startDir);
    while (q.isNotEmpty) {
      final cur = q.removeFirst();
      if (closedNodes.contains(cur) && !startDir.contains(cur)) continue;
      for (final (nxt, segUuid) in directed[cur] ?? const <(String, String)>[]) {
        if (targetSeg != null && segUuid == targetSeg.localUuid) continue;
        if (blockedSegs.contains(segUuid)) continue;
        if (nxt == skipBack) continue;
        if (visited.add(nxt)) q.add(nxt);
      }
    }
    affectedUuids = visited;
  }

  // Паритет с серверным graph_traversal.py: исключаем дома, снятые с баланса (isOffBalance == true)
  final offBalanceIds = locations == null
      ? const <int>{}
      : {
          for (final loc in locations)
            if (loc.isOffBalance == true) loc.id,
        };

  final houseIds = <int>{};
  for (final u in affectedUuids) {
    final locId = nodeByUuid[u]?.locationId;
    if (locId != null && !offBalanceIds.contains(locId)) {
      houseIds.add(locId);
    }
  }
  final sorted = houseIds.toList()..sort();
  final sortedBlockedSegs = blockedSegs.toList()..sort();
  return (houseIds: sorted, hasSource: hasSource, blockedSegmentUuids: sortedBlockedSegs);
}

/// Упрощённая обёртка, возвращающая только отсортированный список ID затронутых домов.
List<int> findDownstreamHouseIdsLocal({
  required List<NetworkNodeModel> nodes,
  required List<PipeSegmentModel> segments,
  List<SavedLocationResponse>? locations,
  int? pipeSegmentId,
  String? pipeSegmentLocalUuid,
  int? networkNodeId,
  String? networkNodeLocalUuid,
  bool respectClosedValves = true,
  PipeContour? contour,
}) {
  return findDownstreamImpactLocal(
    nodes: nodes,
    segments: segments,
    locations: locations,
    pipeSegmentId: pipeSegmentId,
    pipeSegmentLocalUuid: pipeSegmentLocalUuid,
    networkNodeId: networkNodeId,
    networkNodeLocalUuid: networkNodeLocalUuid,
    respectClosedValves: respectClosedValves,
    contour: contour,
  ).houseIds;
}

/// Результат попадания клика по старой схематической прямой линии «Котельная → Дом».
class SchematicConnectionHit {
  final BoilerHouseResponse boilerHouse;
  final SavedLocationResponse location;
  final double distancePx;
  final double straightLengthM;

  const SchematicConnectionHit({
    required this.boilerHouse,
    required this.location,
    required this.distancePx,
    required this.straightLengthM,
  });
}

/// Screen-space hit-test по старым зелёным схематическим прямым «Котельная → Дом»
/// (для домов, к которым ещё не проложена реальная трасса `PipeSegment`).
SchematicConnectionHit? hitTestSchematicLinesAtScreenPoint({
  required Offset tapScreenPoint,
  required Offset Function(LatLng) project,
  required List<BoilerHouseResponse> boilerHouses,
  required List<SavedLocationResponse> locations,
  required Set<int> connectedLocationIds,
  int? filterBoilerHouseId,
  double hitRadiusPt = 18.0,
}) {
  final bhById = <int, BoilerHouseResponse>{};
  for (final bh in boilerHouses) {
    if (filterBoilerHouseId != null && bh.id != filterBoilerHouseId) continue;
    if (bh.latitude == 0 && bh.longitude == 0) continue;
    bhById[bh.id] = bh;
  }
  if (bhById.isEmpty) return null;

  SchematicConnectionHit? best;
  for (final loc in locations) {
    if (connectedLocationIds.contains(loc.id)) continue;
    final bhId = loc.boilerHouseId;
    if (bhId == null) continue;
    final bh = bhById[bhId];
    if (bh == null || (loc.latitude == 0 && loc.longitude == 0)) continue;

    final bhGeo = LatLng(bh.latitude, bh.longitude);
    final locGeo = LatLng(loc.latitude, loc.longitude);
    final d = distancePointToSegmentPx(
      tapScreenPoint,
      project(bhGeo),
      project(locGeo),
    );
    if (d <= hitRadiusPt && (best == null || d < best.distancePx)) {
      best = SchematicConnectionHit(
        boilerHouse: bh,
        location: loc,
        distancePx: d,
        straightLengthM: haversineDistanceM(bhGeo, locGeo),
      );
    }
  }
  return best;
}

/// Результат выравнивания курсора по «магнитно ровным» углам (шаг 45°: 0°, 45°, 90°, ...).
class OrthoSnapResult {
  final Offset snappedScreenPoint;
  final int snappedAngleDeg;

  const OrthoSnapResult({
    required this.snappedScreenPoint,
    required this.snappedAngleDeg,
  });
}

/// Выравнивает курсор `rawScreenPoint` относительно предыдущей вершины `anchorScreenPoint`
/// к ближайшему лучу с шагом `stepDegrees` (по умолчанию 45°: 0° / 45° / 90°).
/// Если передан `referenceAngleRad` (например, угол первой стены повёрнутого здания),
/// привязка выполняется относительно этой оси — удобно для обводки зданий под любым углом.
OrthoSnapResult snapScreenPointToOrthoAngles({
  required Offset anchorScreenPoint,
  required Offset rawScreenPoint,
  double stepDegrees = 45.0,
  double referenceAngleRad = 0.0,
}) {
  final dx = rawScreenPoint.dx - anchorScreenPoint.dx;
  final dy = rawScreenPoint.dy - anchorScreenPoint.dy;
  final dist = math.sqrt(dx * dx + dy * dy);
  if (dist < 1e-3 || stepDegrees <= 0) {
    return OrthoSnapResult(snappedScreenPoint: rawScreenPoint, snappedAngleDeg: 0);
  }
  final stepRad = stepDegrees * math.pi / 180.0;
  final rawAngle = math.atan2(dy, dx) - referenceAngleRad;
  final stepIndex = (rawAngle / stepRad).round();
  final snappedRad = referenceAngleRad + stepIndex * stepRad;

  // Удобный для инженера угол в градусах [0..90] (0° — вдоль оси, 90° — перпендикуляр, 45° — диагональ)
  var deg = (stepIndex * stepDegrees).round() % 180;
  if (deg < 0) deg += 180;
  if (deg > 90) deg = 180 - deg;

  return OrthoSnapResult(
    snappedScreenPoint: Offset(
      anchorScreenPoint.dx + dist * math.cos(snappedRad),
      anchorScreenPoint.dy + dist * math.sin(snappedRad),
    ),
    snappedAngleDeg: deg,
  );
}

/// Пересчитывает физическую ширину на местности (в метрах) в экранные логические пиксели (pt)
/// для проекции Web Mercator (EPSG:3857) по широте `latitudeDeg` и текущему `zoom`.
///
/// Формула разрешения карты: `metersPerPixel = 156543.03392 * cos(lat) / 2^zoom`.
/// Для охранной зоны 3 м в обе стороны от оси трубы передаётся `meters = 6.0`.
double metersToScreenPixels({
  required double meters,
  required double latitudeDeg,
  required double zoom,
}) {
  if (meters <= 0) return 0.0;
  final clampedLat = latitudeDeg.clamp(-85.05112878, 85.05112878);
  final cosLat = math.cos(clampedLat * math.pi / 180.0).abs();
  if (cosLat <= 1e-6) return 0.0;
  final metersPerPixel = 156543.03392 * cosLat / math.pow(2.0, zoom);
  if (metersPerPixel <= 1e-9) return 0.0;
  return meters / metersPerPixel;
}

/// Ключи хранения геометрии 3D-здания котельной внутри `BoilerHouse.additionalData`.
const String kBoilerBuildingPolygonKey = 'building_polygon';
const String kBoilerBuildingHeightMKey = 'building_height_m';
const double kDefaultBoilerBuildingHeightM = 7.5;

/// Адаптивное полусмещение (в метрах) между параллельными линиями «Подача» и «Обратка»
/// для текущего зума карты: держит визуальный зазор ~2.7 px в обе стороны от оси трассы.
double supplyReturnOffsetMetersForZoom(
  double zoom, {
  double latitudeDeg = 43.0,
  double halfGapPx = 2.7,
}) {
  final clampedLat = latitudeDeg.clamp(-85.05112878, 85.05112878);
  final cosLat = math.cos(clampedLat * math.pi / 180.0).abs().clamp(0.15, 1.0);
  final metersPerPixel = 156543.03392 * cosLat / math.pow(2.0, zoom);
  return (halfGapPx * metersPerPixel).clamp(0.85, 22.0);
}

/// Строит параллельно смещённую полилинию на `offsetMeters` метров по нормали
/// (положительное значение — влево по ходу линии, отрицательное — вправо)
/// с аккуратными угловыми стыками (miter join с ограничением `miterLimit = 2.0`).
List<LatLng> offsetPolylineMeters(
  List<LatLng> points,
  double offsetMeters, {
  double miterLimit = 2.0,
}) {
  if (points.length < 2 || offsetMeters.abs() < 1e-6) {
    return List<LatLng>.from(points);
  }

  final origin = points.first;
  final mPerLat = 111320.0;
  final cosLat = math.cos(origin.latitude * math.pi / 180.0).abs().clamp(0.15, 1.0);
  final mPerLon = 111320.0 * cosLat;

  // Переводим в локальную метрическую плоскость и схлопываем совпадающие вершины.
  final local = <Offset>[];
  for (final p in points) {
    final pt = Offset(
      (p.longitude - origin.longitude) * mPerLon,
      (p.latitude - origin.latitude) * mPerLat,
    );
    if (local.isEmpty || (pt - local.last).distance > 1e-4) {
      local.add(pt);
    }
  }
  if (local.length < 2) {
    return List<LatLng>.from(points);
  }

  // Единичные левые нормали для каждого ребра.
  final normals = <Offset>[];
  for (int i = 0; i < local.length - 1; i++) {
    final dx = local[i + 1].dx - local[i].dx;
    final dy = local[i + 1].dy - local[i].dy;
    final len = math.sqrt(dx * dx + dy * dy);
    if (len < 1e-6) {
      normals.add(const Offset(0, 1));
    } else {
      normals.add(Offset(-dy / len, dx / len));
    }
  }

  final shifted = <Offset>[local.first + normals.first * offsetMeters];
  double cross(Offset a, Offset b) => a.dx * b.dy - a.dy * b.dx;
  for (int i = 1; i < local.length - 1; i++) {
    final prev = normals[i - 1], next = normals[i];
    final sum = prev + next;
    final cosine = sum.distance * .5;
    final inner = cross(prev, next) * offsetMeters > 0;
    final sharp = cosine < math.sin(25 * math.pi / 180) || cosine * miterLimit < 1;
    if (sharp && !inner) {
      // Фаска на внешней стороне вместо длинного острия.
      shifted.add(local[i] + prev * offsetMeters);
      shifted.add(local[i] + next * offsetMeters);
    } else {
      // На внутренней стороне отрезаем петлю в точке пересечения.
      // Если отрезок слишком короткий, сужаем зазор локально.
      final shortest = math.min((local[i] - local[i-1]).distance,
          (local[i+1] - local[i]).distance);
      final limit = inner ? shortest * .48 : double.infinity;
      final length = math.min(offsetMeters.abs() / math.max(cosine, 1e-6), limit);
      shifted.add(local[i] + sum * (offsetMeters.sign * length / math.max(sum.distance, 1e-6)));
    }
  }
  shifted.add(local.last + normals.last * offsetMeters);
  return [
    for (final p in shifted)
      LatLng(origin.latitude + p.dy / mPerLat, origin.longitude + p.dx / mPerLon),
  ];
}

// Ключ — неизменяемый список координат ответа. После замены данных
// Drift запись освобождается вместе со старым списком.
final _parsedBuildingRings = Expando<List<LatLng>>('building_polygon');

List<LatLng>? cachedBuildingPolygon(Map<String, dynamic>? data) {
  final raw = data?[kBoilerBuildingPolygonKey];
  if (raw is! List) return null;
  return _parsedBuildingRings[raw] ??= parseBoilerBuildingPolygon(data);
}

/// Читает полигон контура 3D-здания котельной из `additionalData['building_polygon']`.
/// Возвращает `null`, если контур не задан или содержит меньше 3 валидных вершин.
List<LatLng>? parseBoilerBuildingPolygon(Map<String, dynamic>? additionalData) {
  if (additionalData == null) return null;
  final raw = additionalData[kBoilerBuildingPolygonKey];
  if (raw is! List || raw.length < 3) return null;

  final pts = <LatLng>[];
  for (final item in raw) {
    double? lat;
    double? lon;
    if (item is List && item.length >= 2) {
      final a = item[0];
      final b = item[1];
      if (a is num && b is num) {
        lat = a.toDouble();
        lon = b.toDouble();
      }
    } else if (item is Map) {
      final a = item['lat'] ?? item['latitude'];
      final b = item['lng'] ?? item['lon'] ?? item['longitude'];
      if (a is num && b is num) {
        lat = a.toDouble();
        lon = b.toDouble();
      }
    }
    if (lat == null || lon == null) continue;
    if (!lat.isFinite || !lon.isFinite) continue;
    if (lat < -90 || lat > 90 || lon < -180 || lon > 180) continue;
    pts.add(LatLng(lat, lon));
  }

  // Убираем замыкающий дубликат последней точки, если он совпадает с первой.
  if (pts.length >= 4 && haversineDistanceM(pts.first, pts.last) < 0.05) {
    pts.removeLast();
  }
  return pts.length >= 3 ? pts : null;
}

/// Читает высоту 3D-здания котельной (в метрах) из `additionalData['building_height_m']`.
double parseBoilerBuildingHeightM(Map<String, dynamic>? additionalData, {double maxHeightM = 35.0}) {
  final raw = additionalData?[kBoilerBuildingHeightMKey];
  if (raw is num && raw.isFinite) {
    return raw.toDouble().clamp(3.0, maxHeightM);
  }
  if (raw is String) {
    final parsed = double.tryParse(raw.replaceAll(',', '.'));
    if (parsed != null && parsed.isFinite) {
      return parsed.clamp(3.0, maxHeightM);
    }
  }
  return kDefaultBoilerBuildingHeightM;
}

/// Сериализует полигон 3D-здания в компактный JSON-массив `[[lat, lon], ...]`.
List<List<double>> serializeBoilerBuildingPolygon(List<LatLng> ring) {
  double round7(double v) => (v * 1e7).roundToDouble() / 1e7;
  return [
    for (final p in ring) [round7(p.latitude), round7(p.longitude)],
  ];
}

/// Геометрический центроид полигона (формула шнуровки в локальной плоскости).
LatLng polygonCentroid(List<LatLng> ring) {
  if (ring.isEmpty) return const LatLng(0, 0);
  if (ring.length < 3) {
    double sumLat = 0;
    double sumLon = 0;
    for (final p in ring) {
      sumLat += p.latitude;
      sumLon += p.longitude;
    }
    return LatLng(sumLat / ring.length, sumLon / ring.length);
  }

  final origin = ring.first;
  final mPerLat = 111320.0;
  final cosLat = math.cos(origin.latitude * math.pi / 180.0).abs().clamp(0.15, 1.0);
  final mPerLon = 111320.0 * cosLat;

  final pts = ring
      .map(
        (p) => Offset(
          (p.longitude - origin.longitude) * mPerLon,
          (p.latitude - origin.latitude) * mPerLat,
        ),
      )
      .toList();

  double area2 = 0.0;
  double cx = 0.0;
  double cy = 0.0;
  for (int i = 0; i < pts.length; i++) {
    final p0 = pts[i];
    final p1 = pts[(i + 1) % pts.length];
    final cross = p0.dx * p1.dy - p1.dx * p0.dy;
    area2 += cross;
    cx += (p0.dx + p1.dx) * cross;
    cy += (p0.dy + p1.dy) * cross;
  }

  if (area2.abs() < 1e-5) {
    double sumLat = 0;
    double sumLon = 0;
    for (final p in ring) {
      sumLat += p.latitude;
      sumLon += p.longitude;
    }
    return LatLng(sumLat / ring.length, sumLon / ring.length);
  }

  final fx = cx / (3.0 * area2);
  final fy = cy / (3.0 * area2);
  return LatLng(
    origin.latitude + fy / mPerLat,
    origin.longitude + fx / mPerLon,
  );
}

/// Площадь полигона основания/кровли здания на местности (в м²).
double polygonAreaM2(List<LatLng> ring) {
  if (ring.length < 3) return 0.0;
  final origin = ring.first;
  final mPerLat = 111320.0;
  final cosLat = math.cos(origin.latitude * math.pi / 180.0).abs().clamp(0.15, 1.0);
  final mPerLon = 111320.0 * cosLat;

  double sum = 0.0;
  for (int i = 0; i < ring.length; i++) {
    final a = ring[i];
    final b = ring[(i + 1) % ring.length];
    final x1 = (a.longitude - origin.longitude) * mPerLon;
    final y1 = (a.latitude - origin.latitude) * mPerLat;
    final x2 = (b.longitude - origin.longitude) * mPerLon;
    final y2 = (b.latitude - origin.latitude) * mPerLat;
    sum += (x1 * y2 - x2 * y1);
  }
  return sum.abs() * 0.5;
}

/// Проверяет попадание географической точки `point` внутрь полигона `ring` (ray casting).
bool pointInPolygon(LatLng point, List<LatLng> ring) {
  if (ring.length < 3) return false;
  var inside = false;
  for (int i = 0, j = ring.length - 1; i < ring.length; j = i++) {
    final xi = ring[i].longitude;
    final yi = ring[i].latitude;
    final xj = ring[j].longitude;
    final yj = ring[j].latitude;

    final intersects = ((yi > point.latitude) != (yj > point.latitude)) &&
        (point.longitude <
            (xj - xi) * (point.latitude - yi) / ((yj - yi) == 0 ? 1e-12 : (yj - yi)) + xi);
    if (intersects) inside = !inside;
  }
  return inside;
}

/// Проверяет попадание экранной точки `point` внутрь экранного многоугольника `polygon`.
bool pointInScreenPolygon(Offset point, List<Offset> polygon) {
  if (polygon.length < 3) return false;
  var inside = false;
  for (int i = 0, j = polygon.length - 1; i < polygon.length; j = i++) {
    final xi = polygon[i].dx;
    final yi = polygon[i].dy;
    final xj = polygon[j].dx;
    final yj = polygon[j].dy;

    final intersects = ((yi > point.dy) != (yj > point.dy)) &&
        (point.dx <
            (xj - xi) * (point.dy - yi) / ((yj - yi) == 0 ? 1e-12 : (yj - yi)) + xi);
    if (intersects) inside = !inside;
  }
  return inside;
}

/// Типовой прямоугольный 3D-контур котельной (`widthM × depthM`, по умолчанию 16×11 м)
/// вокруг точки `center`, когда свой контур ещё не обведён инженером на карте.
List<LatLng> defaultBoilerBuildingFootprint(
  LatLng center, {
  double widthM = 16.0,
  double depthM = 11.0,
}) {
  final mPerLat = 111320.0;
  final cosLat = math.cos(center.latitude * math.pi / 180.0).abs().clamp(0.15, 1.0);
  final mPerLon = 111320.0 * cosLat;
  final dLat = (depthM / 2.0) / mPerLat;
  final dLon = (widthM / 2.0) / mPerLon;

  return [
    LatLng(center.latitude - dLat, center.longitude - dLon),
    LatLng(center.latitude - dLat, center.longitude + dLon),
    LatLng(center.latitude + dLat, center.longitude + dLon),
    LatLng(center.latitude + dLat, center.longitude - dLon),
  ];
}

/// Результат подбора реального полигона здания по данным OpenStreetMap `/api/0.6/map.json`.
class OsmBuildingMatch {
  final List<LatLng> polygon;
  final double heightM;
  final double areaM2;
  final String? displayName;

  const OsmBuildingMatch({
    required this.polygon,
    required this.heightM,
    required this.areaM2,
    this.displayName,
  });
}

/// Минимальное расстояние в метрах от точки `point` до контура `ring`
/// (`0.0`, если точка лежит строго внутри многоугольника).
double minDistanceToGeoRingM(LatLng point, List<LatLng> ring) {
  if (pointInPolygon(point, ring)) return 0.0;
  final mPerLat = 111320.0;
  final cosLat = math.cos(point.latitude * math.pi / 180.0).abs().clamp(0.15, 1.0);
  final mPerLon = 111320.0 * cosLat;
  double best = double.infinity;
  for (int i = 0; i < ring.length; i++) {
    final a = ring[i];
    final b = ring[(i + 1) % ring.length];
    final ax = (a.longitude - point.longitude) * mPerLon;
    final ay = (a.latitude - point.latitude) * mPerLat;
    final bx = (b.longitude - point.longitude) * mPerLon;
    final by = (b.latitude - point.latitude) * mPerLat;
    final dx = bx - ax;
    final dy = by - ay;
    final len2 = dx * dx + dy * dy;
    final double d;
    if (len2 < 1e-9) {
      d = math.sqrt(ax * ax + ay * ay);
    } else {
      final t = (-(ax * dx + ay * dy) / len2).clamp(0.0, 1.0);
      final px = ax + t * dx;
      final py = ay + t * dy;
      d = math.sqrt(px * px + py * py);
    }
    if (d < best) best = d;
  }
  return best;
}

double _extractOsmHeightM(Map<String, dynamic> tags) {
  final rawH = tags['height'] ?? tags['building:height'];
  if (rawH != null) {
    final cleaned = rawH.toString().toLowerCase().replaceAll('m', '').replaceAll('м', '').replaceAll(',', '.').trim();
    final h = double.tryParse(cleaned);
    if (h != null && h.isFinite && h > 0) {
      return h.clamp(4.0, 32.0);
    }
  }
  final rawLevels = tags['building:levels'];
  if (rawLevels != null) {
    final lv = double.tryParse(rawLevels.toString().replaceAll(',', '.').trim());
    if (lv != null && lv.isFinite && lv > 0) {
      return (lv * 3.1).clamp(4.0, 32.0);
    }
  }
  return 9.0;
}

/// Выбирает из ответа OpenStreetMap `/api/0.6/map.json` точный повёрнутый полигон здания,
/// совпадающий с координатами `target` (и опциональным номером дома в `addressHint`).
OsmBuildingMatch? parseOsmMapBuildingsJson(
  Map<String, dynamic> payload,
  LatLng target, {
  String? addressHint,
}) {
  final rawElements = payload['elements'];
  if (rawElements is! List || rawElements.isEmpty) return null;

  final nodesById = <int, LatLng>{};
  final ways = <Map<String, dynamic>>[];

  for (final item in rawElements) {
    if (item is! Map) continue;
    final type = item['type'];
    if (type == 'node') {
      final id = (item['id'] as num?)?.toInt();
      final lat = (item['lat'] as num?)?.toDouble();
      final lon = (item['lon'] as num?)?.toDouble();
      if (id != null && lat != null && lon != null) {
        nodesById[id] = LatLng(lat, lon);
      }
    } else if (type == 'way') {
      ways.add(Map<String, dynamic>.from(item));
    }
  }

  final hintNums = <String>{};
  if (addressHint != null && addressHint.isNotEmpty) {
    for (final m in RegExp(r'\b(\d+[а-яa-z]?(?:/\d+[а-яa-z]?)?)\b', caseSensitive: false)
        .allMatches(addressHint)) {
      hintNums.add(m.group(1)!.toLowerCase());
    }
  }

  OsmBuildingMatch? best;
  double bestScore = double.infinity;

  for (final way in ways) {
    final rawTags = way['tags'];
    if (rawTags is! Map) continue;
    final tags = Map<String, dynamic>.from(rawTags);
    if (!tags.containsKey('building') && !tags.containsKey('building:part')) continue;
    final nids = way['nodes'];
    if (nids is! List || nids.length < 4) continue;

    final ring = <LatLng>[];
    for (final rawId in nids) {
      final id = (rawId as num?)?.toInt();
      final pt = id != null ? nodesById[id] : null;
      if (pt != null && (ring.isEmpty || haversineDistanceM(ring.last, pt) > 0.05)) {
        ring.add(pt);
      }
    }
    if (ring.length >= 4 && haversineDistanceM(ring.first, ring.last) < 0.05) {
      ring.removeLast();
    }
    if (ring.length < 3 || ring.length > 160) continue;

    final area = polygonAreaM2(ring);
    if (area < 8.0 || area > 25000.0) continue;

    final dist = minDistanceToGeoRingM(target, ring);
    if (dist > 18.0) continue;

    double score = dist;
    final houseNum = (tags['addr:housenumber']?.toString() ?? '').trim().toLowerCase();
    if (houseNum.isNotEmpty && hintNums.isNotEmpty) {
      if (hintNums.contains(houseNum) || hintNums.any((h) => h.startsWith('$houseNum/'))) {
        score -= 14.0;
      }
    }
    if (tags.containsKey('building') && !tags.containsKey('building:part')) {
      score -= 2.0;
    }

    if (score < bestScore) {
      bestScore = score;
      final parts = [
        tags['name']?.toString(),
        tags['addr:street']?.toString(),
        tags['addr:housenumber']?.toString(),
      ].whereType<String>().where((s) => s.trim().isNotEmpty).toList();
      best = OsmBuildingMatch(
        polygon: ring,
        heightM: _extractOsmHeightM(tags),
        areaM2: area,
        displayName: parts.isEmpty ? null : parts.join(', '),
      );
    }
  }

  return best;
}

/// Переносим только ввод на стене или внутри прежнего здания.
/// Отдельно вынесенный на улицу узел сохраняет заданное инженером положение.
LatLng? relocatedBuildingEntry({
  required LatLng entry,
  required LatLng oldCenter,
  required List<LatLng>? oldRing,
  required List<LatLng> newRing,
}) {
  if (newRing.length < 3) return null;
  var target = entry;
  if (oldRing != null && oldRing.length >= 3) {
    if (minDistanceToGeoRingM(entry, oldRing) > .25) return null;
    final a = polygonCentroid(oldRing), b = polygonCentroid(newRing);
    target = LatLng(entry.latitude + b.latitude - a.latitude,
        entry.longitude + b.longitude - a.longitude);
  } else if (haversineDistanceM(entry, oldCenter) > 1.5 &&
      minDistanceToGeoRingM(entry, newRing) > .25) {
    return null;
  }
  return projectPointOntoPolyline(target, [...newRing, newRing.first]).point;
}

/// Мягкая привязка к оси предыдущего участка или ближайшей стене.
/// Углы сравниваются в проекции камеры, радиус поиска задаётся в метрах.
OrthoSnapResult? snapToParallelWallOrSegment({
  required LatLng anchor,
  LatLng? previous,
  LatLng? cursorPoint,
  required Offset cursor,
  required Offset Function(LatLng) project,
  required Iterable<List<LatLng>> rings,
  double radiusM = 30,
  double toleranceDeg = 8,
}) {
  final start = project(anchor);
  final direction = cursor - start;
  if (direction.distance < 1) return null;
  double? reference;
  double nearest = radiusM;
  final (x, y) = _toLocalMeters(cursorPoint ?? anchor, anchor);
  final end = Offset(x, y);
  for (final ring in rings) {
    for (int i = 0; i < ring.length; i++) {
      final a = ring[i], b = ring[(i + 1) % ring.length];
      final (ax, ay) = _toLocalMeters(a, anchor);
      final (bx, by) = _toLocalMeters(b, anchor);
      final u = Offset(ax, ay), v = Offset(bx, by);
      final distance = math.min(distancePointToSegmentPx(Offset.zero, u, v),
          distancePointToSegmentPx(end, u, v));
      if (distance > nearest || (ax == bx && ay == by)) continue;
      nearest = distance;
      reference = (project(b) - project(a)).direction;
    }
  }
  OrthoSnapResult? best;
  var error = toleranceDeg * math.pi / 180;
  for (final angle in [
    ?reference,
    if (previous != null && previous != anchor) (start - project(previous)).direction,
  ]) {
    final delta = direction.direction - angle;
    final deviation = (delta - (delta / (math.pi / 2)).round() * math.pi / 2).abs();
    if (deviation > error) continue;
    error = deviation;
    best = snapScreenPointToOrthoAngles(anchorScreenPoint: start,
        rawScreenPoint: cursor, stepDegrees: 90, referenceAngleRad: angle);
  }
  return best;
}

/// Многоточечный BFS. Участки без источника и перемычки одного ранга
/// не получают стрелок, так как направление для них неизвестно.
Map<String, bool> segmentReversedByFlow({
  required List<NetworkNodeModel> nodes,
  required List<PipeSegmentModel> segments,
}) {
  final ids = {for (final n in nodes)
    if (!n.isDeleted && n.backendId != null) n.backendId!: n.localUuid};
  final rank = <String, int>{
    for (final n in nodes)
      if (!n.isDeleted && n.nodeType == NetworkNodeType.boilerHouse && n.localUuid.isNotEmpty)
        n.localUuid: 0,
  };
  if (rank.isEmpty) return const {};
  final adjacent = <String, List<String>>{};
  final endpoints = <String, (String, String)>{};
  for (final s in segments) {
    if (s.isDeleted || s.coordinates.length < 2) continue;
    final a = s.startNodeLocalUuid.isNotEmpty ? s.startNodeLocalUuid : ids[s.startNodeId];
    final b = s.endNodeLocalUuid.isNotEmpty ? s.endNodeLocalUuid : ids[s.endNodeId];
    if (a == null || b == null || a.isEmpty || b.isEmpty || a == b) continue;
    (adjacent[a] ??= []).add(b);
    (adjacent[b] ??= []).add(a);
    endpoints[s.localUuid] = (a, b);
  }
  final queue = Queue.of(rank.keys);
  while (queue.isNotEmpty) {
    final current = queue.removeFirst();
    for (final next in adjacent[current] ?? const <String>[]) {
      if (rank.containsKey(next)) continue;
      rank[next] = rank[current]! + 1;
      queue.addLast(next);
    }
  }
  return {
    for (final e in endpoints.entries)
      if (rank[e.value.$1] != rank[e.value.$2])
        e.key: rank[e.value.$1]! > rank[e.value.$2]!,
  };
}
