/// Вычисление изолированной области подсветки при наведении на котельную:
/// сама котельная, только её дома, только её участки теплотрассы и узлы сети.
library;

import '../models/heating_network_models.dart';
import '../models/location_models.dart';

/// Изолированный набор сущностей, которые подсвечиваются при hover на котельную.
class BoilerHoverScope {
  final int boilerHouseId;
  final Set<int> houseIds;
  final Set<String> segmentUuids;
  final Set<String> nodeUuids;

  const BoilerHoverScope({
    required this.boilerHouseId,
    required this.houseIds,
    required this.segmentUuids,
    required this.nodeUuids,
  });

  bool containsHouse(int locationId, int? locationBoilerHouseId) {
    return locationBoilerHouseId == boilerHouseId || houseIds.contains(locationId);
  }

  bool containsSegment(PipeSegmentModel seg) {
    if (seg.isDeleted) return false;
    if (seg.boilerHouseId != null && seg.boilerHouseId != boilerHouseId) {
      return false;
    }
    return seg.boilerHouseId == boilerHouseId || segmentUuids.contains(seg.localUuid);
  }

  bool containsNode(NetworkNodeModel node) {
    if (node.isDeleted) return false;
    if (node.boilerHouseId != null && node.boilerHouseId != boilerHouseId) {
      return false;
    }
    return node.boilerHouseId == boilerHouseId || nodeUuids.contains(node.localUuid);
  }
}

/// Строит [BoilerHoverScope] для [boilerHouseId] без утечки в чужие котельные и дома:
/// 1. Включает все дома с `loc.boilerHouseId == boilerHouseId`.
/// 2. Включает все не удалённые участки с `seg.boilerHouseId == boilerHouseId`.
/// 3. Выполняет ограниченный BFS от узлов этой котельной, вводов в её дома и
///    концов её участков, строго останавливаясь на сегментах и узлах,
///    принадлежащих другим котельным (или домам других котельных).
BoilerHoverScope computeBoilerHoverScope({
  required int boilerHouseId,
  required List<SavedLocationResponse> locations,
  required List<NetworkNodeModel> nodes,
  required List<PipeSegmentModel> segments,
}) {
  final locBoilerById = <int, int?>{};
  final houseIds = <int>{};
  for (final loc in locations) {
    locBoilerById[loc.id] = loc.boilerHouseId;
    if (loc.boilerHouseId == boilerHouseId) {
      houseIds.add(loc.id);
    }
  }

  final nodeByUuid = <String, NetworkNodeModel>{};
  final foreignNodeUuids = <String>{};
  for (final n in nodes) {
    if (n.isDeleted) continue;
    nodeByUuid[n.localUuid] = n;
    final hasForeignBh = n.boilerHouseId != null && n.boilerHouseId != boilerHouseId;
    final locBh = n.locationId != null ? locBoilerById[n.locationId!] : null;
    final hasForeignHouse =
        n.nodeType == NetworkNodeType.buildingEntry &&
        locBh != null &&
        locBh != boilerHouseId;
    if (hasForeignBh || hasForeignHouse) {
      foreignNodeUuids.add(n.localUuid);
    }
  }

  final segmentUuids = <String>{};
  final adj = <String, List<({String to, String segUuid})>>{};
  final queue = <String>[];
  final visited = <String>{};

  void enqueueNode(String uuid) {
    if (uuid.isEmpty || foreignNodeUuids.contains(uuid)) return;
    if (visited.add(uuid)) {
      queue.add(uuid);
    }
  }

  for (final seg in segments) {
    if (seg.isDeleted) continue;
    if (seg.boilerHouseId != null && seg.boilerHouseId != boilerHouseId) {
      continue;
    }

    final u = seg.startNodeLocalUuid;
    final v = seg.endNodeLocalUuid;
    final touchesForeign =
        foreignNodeUuids.contains(u) || foreignNodeUuids.contains(v);

    if (seg.boilerHouseId == boilerHouseId) {
      segmentUuids.add(seg.localUuid);
      enqueueNode(u);
      enqueueNode(v);
    }

    if (u.isNotEmpty && v.isNotEmpty && !touchesForeign) {
      (adj[u] ??= []).add((to: v, segUuid: seg.localUuid));
      (adj[v] ??= []).add((to: u, segUuid: seg.localUuid));
    }
  }

  for (final n in nodeByUuid.values) {
    if (foreignNodeUuids.contains(n.localUuid)) continue;
    final isOwnNode = n.boilerHouseId == boilerHouseId;
    final isOwnHouseEntry =
        n.nodeType == NetworkNodeType.buildingEntry &&
        n.locationId != null &&
        houseIds.contains(n.locationId!);
    if (isOwnNode || isOwnHouseEntry) {
      enqueueNode(n.localUuid);
    }
  }

  final nodeUuids = <String>{};
  var head = 0;
  while (head < queue.length) {
    final cur = queue[head++];
    nodeUuids.add(cur);

    final node = nodeByUuid[cur];
    if (node != null &&
        node.nodeType == NetworkNodeType.buildingEntry &&
        node.locationId != null) {
      final locBh = locBoilerById[node.locationId!];
      if (locBh == null || locBh == boilerHouseId) {
        houseIds.add(node.locationId!);
      }
    }

    for (final edge in adj[cur] ?? const <({String to, String segUuid})>[]) {
      segmentUuids.add(edge.segUuid);
      if (!foreignNodeUuids.contains(edge.to) && visited.add(edge.to)) {
        queue.add(edge.to);
      }
    }
  }

  return BoilerHoverScope(
    boilerHouseId: boilerHouseId,
    houseIds: houseIds,
    segmentUuids: segmentUuids,
    nodeUuids: nodeUuids,
  );
}
