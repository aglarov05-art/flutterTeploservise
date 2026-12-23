import '../models/incident_models.dart';
import 'incident_service_impact.dart';

/// Candidate correlations for display only. Never resolve or acknowledge a row.
class IncidentAlarmGroup {
  IncidentAlarmGroup(this.source, this.houses)
    : first = source,
      firstTime = _time(source)!;

  final IncidentResponse source;
  final Set<int> houses;
  final List<IncidentResponse> related = [];
  IncidentResponse first;
  DateTime firstTime;

  String get sourceLabel {
    if (source.pipeSegmentId != null) return 'Участок №${source.pipeSegmentId}';
    if (source.networkNodeId != null) return 'Узел №${source.networkNodeId}';
    return 'Котельная №${source.boilerHouseId}';
  }

  Set<int> get possibleSocialSites => {
    for (final incident in [source, ...related]) ...socialSiteIds(incident),
  };
}

// The register has no facility category. This is a positive hint only:
// do not infer a school from an address like «ул. Школьная».
final _socialName = RegExp(
  r'(^|[^а-яёa-z])(школа|сош|гимназия|лицей|детсад|детский\s+сад|доу|мбдоу|больница|поликлиника|роддом|црб|интернат|хоспис)(?=$|[^а-яёa-z])',
  caseSensitive: false,
  unicode: true,
);

Set<int> socialSiteIds(IncidentResponse incident) => {
  for (final house
      in incident.affectedHouseDetails ?? const <AffectedHouseDetail>[])
    if (house.savedLocationId > 0 &&
        _socialName.hasMatch(house.savedLocation?.name ?? ''))
      house.savedLocationId,
};

bool isCriticalSignal(IncidentResponse incident) =>
    incident.isActiveNow &&
    (const {
          '1',
          'critical',
        }.contains(incident.severity?.trim().toLowerCase()) ||
        incident.colorStatus == 'full' ||
        (isIncidentHeatingStopped(incident) &&
            isIncidentHotWaterStopped(incident)) ||
        incident.boilerStopped);

DateTime? _time(IncidentResponse inc) =>
    DateTime.tryParse(inc.startedAt ?? '') ??
    DateTime.tryParse(inc.createdAt ?? '');

Set<int> _houses(IncidentResponse inc) => {
  for (final id in inc.affectedHouseIds ?? const <int>[])
    if (id > 0) id,
  for (final detail
      in inc.affectedHouseDetails ?? const <AffectedHouseDetail>[])
    if (detail.savedLocationId > 0) detail.savedLocationId,
};

bool _isSource(IncidentResponse inc) =>
    inc.pipeSegmentId != null ||
    inc.networkNodeId != null ||
    inc.boilerStopped ||
    inc.equipmentUnitId != null ||
    inc.equipmentUnitImpacts.isNotEmpty ||
    (inc.inactiveBoilerNumbers?.isNotEmpty ?? false);

// A single address can be fed by more than one network. Only consider an
// explicitly listed downstream house with the same supply and outage window.
Map<int, IncidentAlarmGroup> groupIncidentAlarms(
  Iterable<IncidentResponse> incidents,
) {
  final index = <(int, int), List<IncidentAlarmGroup>>{};
  final candidates = <(IncidentResponse, int)>[];
  for (final inc in incidents) {
    final boiler = inc.boilerHouseId;
    if (boiler == null ||
        boiler <= 0 ||
        inc.id <= 0 ||
        !inc.isActiveNow ||
        inc.isGisAppeal ||
        inc.localPendingAck == true ||
        _time(inc) == null ||
        !(isIncidentHeatingStopped(inc) || isIncidentHotWaterStopped(inc))) {
      continue;
    }
    final houses = _houses(inc);
    // The form also sets supplyFullyStopped when a single house loses
    // both resources. That alone does not identify a fault at the plant.
    if (_isSource(inc) ||
        (houses.length > 1 && inc.supplyFullyStopped == true)) {
      final group = IncidentAlarmGroup(inc, houses);
      for (final house in houses) {
        (index[(boiler, house)] ??= []).add(group);
      }
    } else if (houses.length == 1 &&
        !inc.isTemporaryRepair &&
        (inc.rootCauseSummary?.trim().isEmpty ?? true)) {
      candidates.add((inc, houses.single));
    }
  }
  final groups = <int, IncidentAlarmGroup>{};
  for (final (inc, house) in candidates) {
    final time = _time(inc)!;
    final sources = index[(inc.boilerHouseId!, house)];
    if (sources == null) continue;
    final matches = sources.where((group) {
      final root = group.source;
      return (!isIncidentHeatingStopped(inc) ||
              isIncidentHeatingStopped(root)) &&
          (!isIncidentHotWaterStopped(inc) ||
              isIncidentHotWaterStopped(root)) &&
          time.difference(_time(root)!).abs() <= const Duration(minutes: 30);
    });
    final match = matches.singleOrNull;
    if (match == null) continue;
    groups[match.source.id] = match;
    match.related.add(inc);
    if (time.isBefore(match.firstTime) ||
        (time == match.firstTime && inc.id < match.first.id)) {
      match.first = inc;
      match.firstTime = time;
    }
  }
  return groups;
}

/// Keep urgent, assigned, pending, unread and social-site signals in plain sight.
bool mayCollapseAlarm(
  IncidentResponse inc,
  Map<int, int> unread, {
  Set<int> socialSites = const {},
}) =>
    !isCriticalSignal(inc) &&
    !const {'2', 'high'}.contains(inc.severity?.trim().toLowerCase()) &&
    !_houses(inc).any(socialSites.contains) &&
    !inc.isOverdue &&
    !inc.isGisAppeal &&
    inc.isActiveNow &&
    inc.assignedTo == null &&
    inc.localPendingAck != true &&
    (unread[inc.id] ?? 0) == 0 &&
    socialSiteIds(inc).isEmpty;

/// One line for the boiler directory on the map. Count each address once.
String? alarmImpactLabel(Iterable<IncidentResponse> active) {
  final incidents = active.where((item) => item.isActiveNow).toList();
  final groups = groupIncidentAlarms(incidents);
  final sites = <int>{for (final item in incidents) ...socialSiteIds(item)};
  final critical = incidents.where(isCriticalSignal).length;
  final overdue = incidents
      .where((item) => item.isGisAppeal && item.isOverdue)
      .length;
  final summary = [
    if (overdue > 0) 'Просрочено ГИС · $overdue',
    if (critical > 0) 'Критических · $critical',
    if (sites.isNotEmpty) 'Соцобъекты по названию · ${sites.length}',
    if (groups.isNotEmpty) 'Групп отключений · ${groups.length}',
    if (groups.isNotEmpty)
      'Домов · ${{for (final g in groups.values) ...g.houses}.length}',
  ];
  return summary.isEmpty ? null : summary.join('   •   ');
}
