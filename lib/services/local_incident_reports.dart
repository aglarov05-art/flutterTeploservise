import 'offline_cache_store.dart';

/// Dispatcher shifts run from noon to noon (UTC+3), including incidents
/// inherited from earlier shifts and excluding those closed at the boundary.
Future<Object?> localIncidentReport(
  OfflineCacheStore store,
  String path,
  Map<String, String> q,
) async {
  if (!const {
        '/incident-reports/shifts',
        '/incident-reports/shift',
        '/incident-reports/period',
      }.contains(path) ||
      q['format'] == 'pdf') {
    return null;
  }
  final db = store.database;
  final incidents = await db.select(db.incidents).get();
  if (incidents.isEmpty && await store.warmedAt('incidents') == null) {
    return null;
  }
  final boilers = {
    for (final b in await store.getBoilerHousesAsApiJson())
      b['id']: b['address'],
  };
  final affected = <int, Set<int>>{};
  for (final entry in await db.select(db.affectedHouses).get()) {
    (affected[entry.incidentId] ??= {}).add(entry.savedLocationId);
  }
  final houseIds = affected.values.expand((ids) => ids).toSet();
  final houses = {
    for (final h in await store.getSavedLocationsAsApiJson(ids: houseIds)) h['id']: h,
  };
  const zone = Duration(hours: 3);
  const day = Duration(days: 1);
  final now = DateTime.now().toUtc().add(zone);
  final today = DateTime.utc(now.year, now.month, now.day);
  final current = today
      .add(const Duration(hours: 12))
      .subtract(now.hour < 12 ? day : Duration.zero);
  final plannedWork = RegExp(
    r'(^|[^а-яё])(?:планов|профилактич|по\s+плану|регламентн)',
    caseSensitive: false,
  );
  String iso(DateTime d) => d.toIso8601String().split('T').first;
  DateTime? parse(String key) => DateTime.tryParse('${q[key]}T00:00:00Z');
  final boilerId = int.tryParse(q['boiler_house_id'] ?? '');
  final houseId = int.tryParse(q['house_id'] ?? '');
  final status = q['status']?.toLowerCase();
  Map<String, dynamic> summary(
    DateTime start,
    DateTime end, {
    bool list = false,
  }) {
    final rows = <Map<String, dynamic>>[];
    final ids = <int>{};
    final byBoiler = <int, int>{}, byHouse = <int, int>{};
    var total = 0, active = 0, inherited = 0, failures = 0, planned = 0;
    for (final i in incidents) {
      if (boilerId != null && boilerId != i.boilerHouseId) continue;
      final links = affected[i.backendId] ?? const <int>{};
      if (houseId != null && !links.contains(houseId)) continue;
      final state = i.status?.toLowerCase();
      if (status != null && status != 'all' && status != state) continue;
      final begin = (i.startedAt ?? i.createdAt)?.toUtc().add(zone);
      if (begin == null || !begin.isBefore(end)) continue;
      final closed = const {'open', 'in_progress'}.contains(state)
          ? null
          : (i.resolvedAt ?? i.finishedAt ?? i.lastServerUpdateAt)?.toUtc().add(
              zone,
            );
      if (closed != null && !closed.isAfter(start)) continue;
      final stillActive = closed == null || closed.isAfter(end);
      final isPlanned = plannedWork.hasMatch(
        '${i.type ?? ''} ${i.details ?? ''}',
      );
      if (stillActive) active++;
      if (begin.isBefore(start)) inherited++;
      if (isPlanned) planned++;
      if (!isPlanned &&
          (i.supplyFullyStopped == true ||
              RegExp(r'\d').hasMatch(i.inactiveBoilerNumbers ?? ''))) {
        failures++;
      }
      total++;
      ids.addAll(links);
      if (list) continue;
      if (i.boilerHouseId != null) {
        byBoiler.update(i.boilerHouseId!, (v) => v + 1, ifAbsent: () => 1);
      }
      for (final h in links) {
        byHouse.update(h, (v) => v + 1, ifAbsent: () => 1);
      }
      final elapsed = (stillActive ? end : closed).difference(begin);
      final duration = elapsed.inMinutes;
      rows.add({
        'id': i.backendId,
        'title': i.type ?? i.details ?? 'Инцидент №${i.backendId}',
        'description': i.details,
        'boiler_house': boilers[i.boilerHouseId],
        'boiler_house_id': i.boilerHouseId,
        'status': state,
        'started_at': begin.toIso8601String(),
        'inherited': begin.isBefore(start),
        'still_active': stillActive,
        'heating_stopped': i.resourceHeatingStopped,
        'hot_water_stopped': i.resourceHotWaterStopped,
        'duration': elapsed.isNegative
            ? '—'
            : '${duration ~/ 60} ч ${duration % 60} мин',
        'houses': [
          for (final id in links)
            if (houses[id] != null) houses[id],
        ],
      });
    }
    final data = <String, dynamic>{
      'total': total,
      'new_in_period': total - inherited,
      'inherited': inherited,
      'finished': total - active,
      'still_active': active,
      'planned_works': planned,
      'boiler_failures': failures,
      'houses_affected': ids.length,
      'residents_affected': ids.fold<int>(
        0,
        (n, id) => n + (houses[id]?['residents_count'] as int? ?? 0),
      ),
    };
    final label = '${iso(start)} ${start.hour}:00 — ${iso(end)} ${end.hour}:00';
    if (list) {
      return {
        ...data,
        'label': label,
        'is_current': start == current,
        'shift_date': iso(start),
      };
    }
    return {
      'title': path.endsWith('/shift')
          ? 'Отчёт за смену'
          : 'Инциденты за период',
      'period_label': label,
      'summary': data,
      'incidents': rows,
      'compact': rows,
      'by_house': [
        for (final e in byHouse.entries)
          {'name': houses[e.key]?['name'], 'count': e.value},
      ],
      'by_boiler_house': [
        for (final e in byBoiler.entries)
          {'name': boilers[e.key], 'count': e.value},
      ],
    };
  }

  if (path.endsWith('/shifts')) {
    final days = (int.tryParse(q['days'] ?? '') ?? 14).clamp(1, 365);
    return [
      for (var i = 0; i < days; i++)
        summary(
          current.subtract(day * i),
          current.subtract(day * i).add(day),
          list: true,
        ),
    ];
  }
  if (path.endsWith('/shift')) {
    final start =
        parse('shift_date')?.add(const Duration(hours: 12)) ?? current;
    return summary(start, start.add(day));
  }
  return summary(
    parse('date_from') ?? today,
    (parse('date_to') ?? today).add(day),
  );
}
