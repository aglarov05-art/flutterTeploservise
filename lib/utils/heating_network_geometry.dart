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
  final LatLng point;
  final double distancePx;
  final String label;
  final NetworkNodeModel? node;
  final BoilerHouseResponse? boilerHouse;
  final SavedLocationResponse? location;
  final PipeSegmentModel? segment;

  const SnapTarget({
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
/// Приоритет: существующий узел -> котельная -> дом -> (опционально) ребро существующей трубы.
SnapTarget? findSnapTargetAtScreenPoint({
  required Offset cursorScreenPoint,
  required Offset Function(LatLng) project,
  required LatLng Function(Offset) unproject,
  required List<NetworkNodeModel> nodes,
  required List<BoilerHouseResponse> boilerHouses,
  required List<SavedLocationResponse> locations,
  List<PipeSegmentModel> segments = const [],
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
  if (bestNode != null) return bestNode;

  SnapTarget? bestBh;
  for (final bh in boilerHouses) {
    if (bh.latitude == 0 && bh.longitude == 0) continue;
    final pt = LatLng(bh.latitude, bh.longitude);
    final d = (cursorScreenPoint - project(pt)).distance;
    if (d <= snapRadiusPt && (bestBh == null || d < bestBh.distancePx)) {
      bestBh = SnapTarget(
        kind: SnapTargetKind.boilerHouse,
        point: pt,
        distancePx: d,
        label: bh.address,
        boilerHouse: bh,
      );
    }
  }
  if (bestBh != null) return bestBh;

  SnapTarget? bestLoc;
  for (final loc in locations) {
    if (loc.latitude == 0 && loc.longitude == 0) continue;
    final pt = LatLng(loc.latitude, loc.longitude);
    final d = (cursorScreenPoint - project(pt)).distance;
    if (d <= snapRadiusPt && (bestLoc == null || d < bestLoc.distancePx)) {
      bestLoc = SnapTarget(
        kind: SnapTargetKind.location,
        point: pt,
        distancePx: d,
        label: loc.name,
        location: loc,
      );
    }
  }
  if (bestLoc != null) return bestLoc;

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
/// Вычисляется в screen-space (экранных пикселях), поэтому углы визуально строго ровные
/// на любой широте и при любом повороте карты.
OrthoSnapResult snapScreenPointToOrthoAngles({
  required Offset anchorScreenPoint,
  required Offset rawScreenPoint,
  double stepDegrees = 45.0,
}) {
  final dx = rawScreenPoint.dx - anchorScreenPoint.dx;
  final dy = rawScreenPoint.dy - anchorScreenPoint.dy;
  final dist = math.sqrt(dx * dx + dy * dy);
  if (dist < 1e-3 || stepDegrees <= 0) {
    return OrthoSnapResult(snappedScreenPoint: rawScreenPoint, snappedAngleDeg: 0);
  }
  final stepRad = stepDegrees * math.pi / 180.0;
  final rawAngle = math.atan2(dy, dx);
  final stepIndex = (rawAngle / stepRad).round();
  final snappedRad = stepIndex * stepRad;

  // Удобный для инженера угол в градусах [0..180] (0° — горизонталь, 90° — вертикаль, 45° — диагональ)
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
