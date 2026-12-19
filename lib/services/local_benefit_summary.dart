part of 'local_reports_engine.dart';

Future<_Row?> _benefitSummary(
  OfflineCacheStore store,
  _Query q,
  Map<dynamic, _Row> accounts,
  bool Function(_Row) inScope,
  List<_Row> real,
  String latest,
) async {
  if (await store.warmedAt('benefits') == null) return null;
  final period = q['period_date'] ?? latest;
  final month = _month(
    period.isEmpty ? DateTime.now().toIso8601String() : period,
  );
  final activeOnly = q['active_only'] != 'false';
  bool inPeriod(_Row row) =>
      (row['effective_from'] == null ||
          _month(row['effective_from']).compareTo(month) <= 0) &&
      (row['effective_to'] == null ||
          _month(row['effective_to']).compareTo(month) >= 0);
  final docs = {
    for (final d in real)
      if (q['period_date'] == null || _month(d['period_date']) == month)
        d['account_id']: d,
  };
  final tariffs = <(Object?, Object?), _Row>{};
  for (final t in await store.getRecords(OfflineCollections.tariff)) {
    if (t['is_active'] == false || !inPeriod(t)) continue;
    final key = (t['location_id'], t['service']);
    final old = tariffs[key];
    final cmp = _date(
      t['effective_from'],
    ).compareTo(_date(old?['effective_from']));
    if (old == null || cmp > 0 || cmp == 0 && _int(t['id']) > _int(old['id'])) {
      tariffs[key] = t;
    }
  }
  const categories = {
    'veteran': 'Ветеран труда',
    'veteran_war': 'Ветеран ВОВ',
    'disabled_1': 'Инвалид I группы',
    'disabled_2': 'Инвалид II группы',
    'disabled_3': 'Инвалид III группы',
    'disabled_child': 'Ребенок-инвалид',
    'large_family': 'Многодетная семья',
    'chernobyl': 'Чернобылец',
    'repressed': 'Реабилитированный',
    'hero': 'Герой России/СССР',
    'single_parent': 'Мать-одиночка',
    'orphan': 'Сирота',
    'other': 'Другая',
  };
  final items = <_Row>[];
  double number(Object? v) => double.tryParse('$v') ?? 0;
  final benefits = await store.getRecords(OfflineCollections.benefit);
  benefits.sort((a, b) => '${b['created_at']}'.compareTo('${a['created_at']}'));
  for (final b in benefits) {
    final account = accounts[b['account_id']];
    if (account == null ||
        !inScope(b) ||
        (activeOnly && b['is_active'] == false) ||
        ((activeOnly || q['period_date'] != null) && !inPeriod(b))) {
      continue;
    }
    final doc = docs[b['account_id']];
    final residents = math.max(
      1,
      _int(doc?['residents_count']) > 0
          ? _int(doc?['residents_count'])
          : _int(account['residents_count']),
    );
    final people = _int(b['beneficiaries_count']).clamp(1, residents);
    final pct = number(b['discount_percent']);
    final area = number(account['area']);
    final norm = residents == 1
        ? 33
        : residents == 2
        ? 21
        : 18;
    final ratio = area > 0.01 ? math.min(1.0, norm * people / area) : 1.0;
    final raw = '${b['services'] ?? 'all'}'.trim().toLowerCase();
    final tokens = raw
        .replaceAll(RegExp(r'[\[\]"]'), '')
        .split(',')
        .map((v) => v.trim())
        .toSet();
    final keys = LocalReportsEngine._services.keys.where(
      (s) => raw.isEmpty || tokens.contains('all') || tokens.contains(s),
    );
    var charge = keys.fold<double>(
      0,
      (v, s) => v + math.max(0.0, number(doc?['charged_$s'])),
    );
    var source = 'payment_document';
    if (charge <= 0.005) {
      charge = 0;
      final monthNum =
          int.tryParse(month.split('-').last) ?? DateTime.now().month;
      for (final key in keys) {
        if (key == 'extra') continue;
        final tariff =
            tariffs[(account['location_id'], key)] ?? tariffs[(null, key)];
        final rate = resolveTariffRate(tariff, monthNum);
        if (rate <= 0) continue;
        charge += switch (tariff?['unit']) {
          'per_person' => rate * residents,
          'fixed' => rate,
          _ => rate * area,
        };
      }
      source = charge > 0.005 ? 'tariff_fallback' : 'none';
    }
    final category = b['category'] ?? 'other';
    items.add({
      ...b,
      'doc_id': doc?['id'],
      'account_number': account['account_number'],
      'fio': account['fio'],
      'address': account['address'],
      'category': category,
      'category_label': categories[category] ?? category,
      'beneficiaries_count': people,
      'residents_count': residents,
      'base_charge': _cents(charge) / 100,
      'charge_source': source,
      'discount_percent': pct,
      'estimated_discount_rub': (charge * ratio * pct).round() / 100,
    });
  }
  int people(List<_Row> group) =>
      group.fold(0, (n, r) => n + _int(r['beneficiaries_count']));
  double average(List<_Row> group, int count) => count == 0
      ? 0
      : (group.fold<double>(
                      0,
                      (s, r) =>
                          s +
                          number(r['discount_percent']) *
                              _int(r['beneficiaries_count']),
                    ) *
                    10 /
                    count)
                .round() /
            10;
  final total = people(items);
  final groups = <_Row>[];
  for (final group in _group(items, 'category').values) {
    final count = people(group);
    groups.add({
      'category': group.first['category'],
      'category_label': group.first['category_label'],
      'count': count,
      'records_count': group.length,
      'share_pct': _pct(count, total),
      'avg_discount_percent': average(group, count),
      'estimated_discount_rub': _sum(group, 'estimated_discount_rub') / 100,
    });
  }
  groups.sort((a, b) {
    final cmp = _cents(
      b['estimated_discount_rub'],
    ).compareTo(_cents(a['estimated_discount_rub']));
    if (cmp != 0) return cmp;
    final count = _int(b['count']).compareTo(_int(a['count']));
    return count != 0
        ? count
        : '${a['category_label']}'.compareTo('${b['category_label']}');
  });
  return {
    'period': period.isEmpty ? null : period,
    'total_people': total,
    'avg_discount_percent': average(items, total),
    'total_estimated_discount_rub': _sum(items, 'estimated_discount_rub') / 100,
    'truncated': false,
    'by_category': groups,
    'items': items,
  };
}
