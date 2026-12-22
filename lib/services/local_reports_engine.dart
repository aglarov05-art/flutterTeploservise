import 'dart:math' as math;
import 'dart:convert';
import 'package:drift/drift.dart' show Variable;
import '../utils/tariff_rates.dart';
import 'offline_cache_store.dart';
import 'local_incident_reports.dart';
import '../utils/directory_search.dart';

part 'local_benefit_summary.dart';
part 'local_report_queries.dart';

typedef _Row = Map<String, dynamic>;
typedef _Query = Map<String, String>;

int _int(Object? v) => int.tryParse('$v') ?? 0;
int _cents(Object? v) => ((num.tryParse('$v') ?? 0) * 100).round();
int _sum(Iterable<_Row> rows, String field) =>
    rows.fold(0, (a, r) => a + _cents(r[field]));
double _pct(int part, int total) =>
    total <= 0 ? 0 : (part * 1000 / total).round() / 10;
String _date(Object? v) =>
    (v is DateTime ? v.toIso8601String() : (v ?? '').toString())
        .split('T')
        .first;
String _month(Object? v) {
  final date = _date(v);
  return date.length > 7 ? date.substring(0, 7) : date;
}

int _monthIndex(Object? v) {
  final parts = _month(v).split('-');
  return parts.length == 2 ? _int(parts.first) * 12 + _int(parts.last) : 0;
}

bool _range(String date, String? from, String? to) =>
    (from == null || date.compareTo(from) >= 0) &&
    (to == null || date.compareTo(to) <= 0);
bool _backfill(_Row r) => '${r['import_source']}'.startsWith('debt_backfill_');
List<_Row> _page(List<_Row> rows, _Query q) => rows
    .skip(math.max<int>(0, _int(q['skip'] ?? q['offset'])))
    .take(math.max<int>(0, int.tryParse(q['limit'] ?? '') ?? rows.length))
    .toList();
Map<Object?, List<_Row>> _group(Iterable<_Row> rows, String field) {
  final map = <Object?, List<_Row>>{};
  for (final row in rows) {
    (map[row[field]] ??= []).add(row);
  }
  return map;
}

/// Read only complete snapshots. A page saved by the HTTP interceptor cannot
/// stand in for an organization's entire history. Money is summed in kopecks.
abstract final class LocalReportsEngine {
  static const _prefix = '/payment-documents/reports/';
  static const _paymentReports = {
    'cashier-shift',
    'cashier-performance',
    'payments-register',
    'top-payments',
    'payment-structure',
  };
  static const _types = {
    'turnover',
    'debtors',
    'receipts',
    'best-payers',
    'monthly-dynamics',
    'top-locations',
    'by-services',
    'debt-aging',
    'debt-distribution',
    'collection-summary',
    'statistics-range',
    'house_summary',
    'off_balance',
    'periods',
    'by-period',
    'summary',
    'benefit_summary',
    ..._paymentReports,
  };
  static const _services = {
    'heating': 'Отопление',
    'hot_water': 'Горячая вода',
    'maintenance': 'Содержание',
    'waste': 'ТБО',
    'odn_electricity': 'ОДН электричество',
    'odn_water': 'ОДН вода',
    'extra': 'Дополнительные услуги',
  };
  static const _buckets = {
    'paying_partial': 'Гасят частями',
    '1_2': '1–2 мес. без оплаты',
    '3_5': '3–5 мес. без оплаты',
    '6_11': '6–11 мес. без оплаты',
    '12_plus': '12+ мес. без оплаты',
    'never_paid': 'Никогда не платили',
  };

  static Future<Object?> resolve(
    OfflineCacheStore store,
    String path,
    Map<String, String> q,
  ) async {
    if (path.startsWith('/incident-reports/')) {
      return localIncidentReport(store, path, q);
    }
    if (path == '${_prefix}presets') {
      final rows = await store.getRecords('custom_report_preset');
      return rows.isEmpty && await store.warmedAt('presets') == null
          ? null
          : rows;
    }
    if (path == '${_prefix}filters') {
      final kind = OfflineCacheStore.houseKindCondition(q['gis_house_kind']);
      // Only a page of house labels is needed by the picker. Keep all
      // boilers so a user may select a boiler without expanding its houses.
      final search = OfflineCacheStore.addressSearchSql(
        q['q'] ?? '', address: 'h.name', extra: const ['b.name'],
      );
      final source = '''
        FROM saved_locations h LEFT JOIN boiler_houses b ON b.backend_id=h.boiler_house_id
        WHERE h.backend_id <> 0 AND h.is_stub=0 AND ${kind.sql} AND ${search.whereClause}
      ''';
      final args = [...kind.args, ...search.whereArgs];
      if (q['house_kinds_only'] == 'true') return store.distinctHouseKinds(source, args);
      final houses = await store.database.customSelect('''
        SELECT h.backend_id AS id, h.name, h.boiler_house_id, h.gis_house_kind,
               (${store.houseOffBalanceSql}) AS is_off_balance
        $source
        ORDER BY ${search.orderBy}, h.name COLLATE NOCASE, h.backend_id LIMIT ? OFFSET ?
      ''', variables: [
        ...args, ...search.orderArgs,
        Variable.withInt(int.tryParse(q['limit'] ?? '') ?? -1),
        Variable.withInt(math.max(0, _int(q['skip']))),
      ]).get();
      return <String, dynamic>{
        'locations': [
          for (final house in houses)
            <String, dynamic>{...house.data, 'is_off_balance': house.data['is_off_balance'] == 1},
        ],
        'boiler_houses': [
          for (final b in await store.getBoilerHousesAsApiJson())
            {...b, 'name': b['address']},
        ],
      };
    }
    final type = switch (path) {
      '/benefits/summary' => 'benefit_summary',
      '/locations/off-balance/summary' => 'off_balance',
      '/payment-documents/collection-analytics' => 'house_summary',
      _ when path.startsWith(_prefix) => path.substring(_prefix.length),
      _ when path.startsWith('/archives/') => path.substring(
        '/archives/'.length,
      ),
      _ => '',
    };
    if (!_types.contains(type)) return null;
    if (_paymentReports.contains(type)) {
      if (await store.warmedAt('cashier_operations') == null) return null;
      if (q['source'] != 'cashier' &&
          q['payment_method'] != 'cashier' &&
          await store.warmedAt('xls_payment_details') == null) {
        return null;
      }
    } else if (await store.warmedAt('payment_documents_full') == null) {
      return null;
    }
    if (path == '/archives/summary' || path == '/archives/periods') {
      return _archiveIndex(store, q, type == 'summary');
    }
    final houses = <int, _Row>{};
    final accounts = {
      for (final a in await store.getRecords(OfflineCollections.account))
        a['id']: a,
    };
    final requestedLocation = int.tryParse(q['location_id'] ?? '');
    final boiler = int.tryParse(q['boiler_house_id'] ?? '');
    final balance = type == 'off_balance'
        ? 'only'
        : q['off_balance'] ?? (requestedLocation == null ? 'exclude' : 'all');
    bool inScope(_Row row) {
      final a = accounts[row['account_id']];
      final id = a?['location_id'] ?? row['location_id'];
      final h = houses[id];
      if (requestedLocation != null && (id ?? 0) != requestedLocation) {
        return false;
      }
      if (boiler != null &&
          (h?['boiler_house_id'] ?? row['boiler_house_id']) != boiler) {
        return false;
      }
      final off =
          (h?['is_off_balance'] ??
              row['is_off_balance'] ??
              a?['is_off_balance']) ==
          true;
      return balance == 'all' || (balance == 'only') == off;
    }

    final payments = _paymentReports.contains(type);
    final operations = <_Row>[
      if (payments) ...await store.cashierOperations(),
      if (payments && q['source'] != 'cashier')
        ...await store.getRecords('xls_payment_detail'),
    ];
    if (payments) {
      operations.removeWhere(
        (r) =>
            r['is_undone'] == true ||
            !_range(
              _date(r['payment_date'] ?? r['date'] ?? r['created_at']),
              q['date_from'],
              q['date_to'],
            ),
      );
    }
    final docs = await _reportDocuments(
      store,
      type,
      q,
      payments
          ? {
              for (final r in operations)
                _int(r['payment_document_id'] ?? r['doc_id']),
            }
          : null,
    );
    // Offline summaries need only the houses referenced by the source
    // records. The off-balance report also includes houses with no invoices.
    final ids = <int>{
      for (final source in [accounts.values, operations, docs])
        for (final row in source)
          if (row['location_id'] case final int id) id,
    };
    if (type == 'off_balance') {
      final off = await store.database.customSelect(
        'SELECT h.backend_id FROM saved_locations h '
        'WHERE h.is_stub=0 AND h.backend_id <> 0 AND (${store.houseOffBalanceSql})=1',
      ).get();
      ids.addAll(off.map((h) => h.read<int>('backend_id')));
    }
    for (final house in await store.getSavedLocationsAsApiJson(ids: ids)) {
      houses[house['id'] as int] = house;
    }
    for (final doc in docs) {
      final a = accounts[doc['account_id']];
      doc['location_id'] = a?['location_id'] ?? doc['location_id'];
      final h = houses[doc['location_id']];
      doc['location_name'] ??= h?['name'];
      doc['boiler_house_id'] ??= h?['boiler_house_id'];
      for (final key in ['account_number', 'address', 'fio', 'area']) {
        doc[key] ??= a?[key];
      }
    }
    if (_paymentReports.contains(type)) {
      return _payments(type, q, docs, operations, inScope);
    }
    docs.removeWhere(
      (row) => !inScope(row) || _monthIndex(row['period_date']) == 0,
    );
    docs.sort(
      (a, b) => _date(a['period_date']).compareTo(_date(b['period_date'])),
    );
    final real = docs.where((r) => !_backfill(r)).toList();
    final latest = _date(real.lastOrNull?['period_date']);
    if (type == 'benefit_summary') {
      return _benefitSummary(store, q, accounts, inScope, real, latest);
    }
    final to = _date(
      q['period_to'] ?? q['period_date'] ?? q['period'] ?? latest,
    );
    final from = _date(q['period_from'] ?? q['period_date'] ?? q['period']);
    final search = AddressSearchQuery(q['search'] ?? '', identifierMinLength: 1);
    bool matches(_Row r) => search.matchesAccount(r);
    final includeAll =
        type == 'by-period' ||
        type == 'summary' ||
        q['include_backfill'] == 'true';
    final data = (includeAll ? docs : real).where((r) {
      final period = _month(r['period_date']);
      return _range(period, _month(from), _month(to)) && matches(r);
    }).toList();
    final periods = _group(data, 'period_date');
    if (type == 'summary') {
      return <String, dynamic>{
        'total_documents': data.length,
        'total_periods': periods.length,
        'earliest_period': periods.keys.firstOrNull,
        'latest_period': periods.keys.lastOrNull,
      };
    }
    if (type == 'by-period') {
      data.sort(
        (a, b) => '${a['account_number']}'.compareTo('${b['account_number']}'),
      );
      return <String, dynamic>{
        'total': data.length,
        'period': q['period'],
        'items': [for (final r in _page(data, q)) _archiveRow(r)],
      };
    }
    if (type == 'periods' || type == 'monthly-dynamics') {
      return [
        for (final e in periods.entries)
          <String, dynamic>{
            ..._totals(_interval(e.value)),
            'period': e.key,
            'period_label': _month(e.key),
            'count': e.value.length,
            'docs_count': e.value.length,
          },
      ];
    }
    final isOpen =
        to == latest &&
        !real.any((r) => r['import_source'] == 'period_close_$to') &&
        (_month(to).compareTo(_month(DateTime.now())) >= 0 ||
            (_sum(periods[to] ?? [], 'total_paid') == 0 &&
                _sum(periods[to] ?? [], 'total_charged') > 0 &&
                real.any((r) => _cents(r['total_paid']) > 0)));
    if (type == 'receipts') {
      final counts = <String, int>{};
      for (final row in data) {
        final end = _cents(row['total_debt_end']);
        final paid = _cents(row['total_paid']);
        final net = _cents(row['total_charged']) + _cents(row['total_recalc']);
        final status = end < 0
            ? 'overpaid'
            : end == 0
            ? 'paid'
            : paid > 0
            ? (net > 0 && paid >= net ? 'paid_with_debt' : 'partial')
            : isOpen &&
                  _date(row['period_date']) == to &&
                  _cents(row['total_debt_start']) <= 0
            ? 'open_current'
            : 'unpaid';
        row['receipt_status'] = status;
        counts[status] = (counts[status] ?? 0) + 1;
      }
      data.removeWhere(
        (r) =>
            (q['receipt_status'] != null &&
                q['receipt_status'] != r['receipt_status']) ||
            (q['overpaid_only'] == 'true' && _cents(r['total_debt_end']) >= 0),
      );
      data.sort(
        (a, b) =>
            (_cents(a['total_debt_end']) - _cents(b['total_debt_end'])) *
            (q['sort_order'] == 'asc' ? 1 : -1),
      );
      return <String, dynamic>{
        'items': _page(data, q),
        'total_matched': data.length,
        'totals': _totals(_interval(data)),
        'status_counts': counts,
        'is_open_period': isOpen,
      };
    }
    final rows = _interval(data);
    final totals = _totals(rows)
      ..addAll({'count': data.length, 'docs_count': data.length});
    if (type == 'turnover' || type == 'by-services') {
      final services = <String, _Row>{};
      for (final entry in _services.entries) {
        final key = entry.key;
        final amounts = _interval(data, service: key);
        final summary = _totals(amounts);
        if ([
          'charged',
          'recalc',
          'paid',
          'debt_start',
          'debt_end',
        ].any((k) => _cents(summary[k]) != 0)) {
          services[key] = {
            ...summary,
            'code': key,
            'service': key,
            'name': entry.value,
            'label': entry.value,
          };
        }
        for (var i = 0; i < rows.length; i++) {
          final a = amounts[i];
          rows[i].addAll({
            'charged_$key': a['total_charged'],
            'paid_$key': a['total_paid'],
            'recalc_$key': a['total_recalc'],
            'debt_${key}_start': a['total_debt_start'],
            'debt_${key}_end': a['total_debt_end'],
          });
        }
      }
      if (type == 'by-services') return services.values.toList();
      rows.sort(
        (a, b) =>
            _cents(b['total_debt_end']).compareTo(_cents(a['total_debt_end'])),
      );
      return <String, dynamic>{
        'period': to,
        'total_matched': rows.length,
        'accounts': _page(rows, q),
        'total': totals,
        'by_service': services,
        'adjustment_accounts': rows
            .where((r) => _cents(r['balance_adjustment']) != 0)
            .map((r) => {...r, 'adjustment': r['balance_adjustment']})
            .toList(),
      };
    }
    if (type == 'house_summary' ||
        type == 'top-locations' ||
        type == 'off_balance') {
      final byHouse = _group(rows, 'location_id');
      if (type == 'off_balance') {
        for (final h in houses.values.where(
          (h) => h['is_off_balance'] == true,
        )) {
          byHouse.putIfAbsent(h['id'], () => []);
        }
      }
      final counts = _group(accounts.values, 'location_id');
      final locations = <_Row>[];
      for (final e in byHouse.entries) {
        final h = houses[e.key];
        final stats = _totals(e.value);
        if (_cents(stats['gross_debt']) < _cents(q['min_debt'])) continue;
        locations.add({
          ...?h,
          ...stats,
          'id': e.key ?? 0,
          'location_id': e.key ?? 0,
          'name':
              h?['name'] ??
              e.value.firstOrNull?['location_name'] ??
              'Без привязки',
          'location_name':
              h?['name'] ??
              e.value.firstOrNull?['location_name'] ??
              'Без привязки',
          'accounts_count': type == 'off_balance'
              ? counts[e.key]?.length ?? 0
              : e.value.length,
          'docs_count': e.value.length,
          'count': e.value.length,
        });
      }
      locations.sort(
        (a, b) => q['sort_by'] == 'name'
            ? '${a['name']}'.compareTo('${b['name']}')
            : _cents(b['gross_debt']).compareTo(_cents(a['gross_debt'])),
      );
      if (type == 'top-locations') return _page(locations, q);
      if (type == 'off_balance') {
        return <String, dynamic>{
          ...totals,
          'houses_count': locations.length,
          'accounts_count': locations.fold<int>(
            0,
            (n, h) => n + _int(h['accounts_count']),
          ),
          'docs_count': rows.length,
          'houses': locations,
        };
      }
      return <String, dynamic>{'totals': totals, 'houses': locations};
    }
    if (type == 'collection-summary' || type == 'statistics-range') {
      return totals;
    }
    return _debt(type, q, docs, to, isOpen);
  }

  static List<_Row> _interval(List<_Row> data, {String? service}) {
    final rows = <_Row>[];
    for (final history in _group(data, 'account_id').values) {
      final start = _cents(
        history.first[service == null
            ? 'total_debt_start'
            : 'debt_${service}_start'],
      );
      final end = _cents(
        history.last[service == null
            ? 'total_debt_end'
            : 'debt_${service}_end'],
      );
      final charged = _sum(
        history,
        service == null ? 'total_charged' : 'charged_$service',
      );
      final paid = _sum(
        history,
        service == null ? 'total_paid' : 'paid_$service',
      );
      final recalc = _sum(
        history,
        service == null ? 'total_recalc' : 'recalc_$service',
      );
      rows.add({
        if (service == null) ...history.last,
        'months_count': history.length,
        'total_debt_start': start / 100,
        'total_debt_end': end / 100,
        'total_charged': charged / 100,
        'total_paid': paid / 100,
        'total_recalc': recalc / 100,
        'balance_adjustment': (end - start - charged - recalc + paid) / 100,
      });
    }
    return rows;
  }

  static _Row _totals(List<_Row> rows) {
    final start = _sum(rows, 'total_debt_start'),
        end = _sum(rows, 'total_debt_end');
    final charged = _sum(rows, 'total_charged'),
        paid = _sum(rows, 'total_paid'),
        recalc = _sum(rows, 'total_recalc');
    var gross = 0,
        debtors = 0,
        overpaid = 0,
        payers = 0,
        current = 0,
        old = 0,
        advance = 0,
        offset = 0,
        due = 0;
    for (final r in rows) {
      final balance = _cents(r['total_debt_end']);
      if (balance > 0) {
        gross += balance;
        debtors++;
      }
      if (balance < 0) overpaid++;
      final net = _cents(r['total_charged']) + _cents(r['total_recalc']);
      final initial = _cents(r['total_debt_start']) + math.min<int>(0, net);
      final p = math.max<int>(0, _cents(r['total_paid']));
      if (p > 0) payers++;
      final cur = math.min<int>(p, math.max<int>(0, net));
      final previous = math.min<int>(p - cur, math.max<int>(0, initial));
      current += cur;
      old += previous;
      advance += p - cur - previous;
      offset += math.min<int>(
        math.max<int>(0, net - cur),
        math.max<int>(0, -initial),
      );
      due += math.max<int>(0, net);
    }
    return {
      'total_accounts': rows.length,
      'unique_accounts': rows.length,
      'paid_accounts': payers,
      'unpaid_accounts': rows.length - payers,
      'payers_share': _pct(payers, rows.length),
      'debt_start': start / 100,
      'total_debt_start': start / 100,
      'debt_end': end / 100,
      'total_debt_end': end / 100,
      'charged': charged / 100,
      'total_charged': charged / 100,
      'paid': paid / 100,
      'total_paid': paid / 100,
      'recalc': recalc / 100,
      'total_recalc': recalc / 100,
      'total_debt': end / 100,
      'gross_debt': gross / 100,
      'overpaid_count': overpaid,
      'total_overpayment': (gross - end) / 100,
      'debtors_count': debtors,
      'debt_delta': (end - start) / 100,
      'balance_adjustment': (end - start - charged - recalc + paid) / 100,
      'paid_current': current / 100,
      'paid_old_debt': old / 100,
      'paid_advance': advance / 100,
      'advance_offset': offset / 100,
      'collection_current': _pct(current, due),
      'collection_rate': _pct(paid, due),
      'collection_effective': _pct(current + offset, due),
      'cashflow_ratio': _pct(paid, due),
      'avg_debt_per_debtor': debtors == 0
          ? 0.0
          : (gross / debtors).round() / 100,
    };
  }

  static Object _debt(
    String type,
    _Query q,
    List<_Row> docs,
    String to,
    bool open,
  ) {
    final snapshots = <_Row>[];
    bool meaningful(_Row d) =>
        _cents(d['total_paid']) > 0 &&
        (_cents(d['total_debt_end']) <= 0 ||
            _cents(d['total_paid']) >=
                _cents(d['total_charged']) + _cents(d['total_recalc']) ||
            _cents(d['total_debt_end']) < _cents(d['total_debt_start']));
    for (final history in _group(
      docs.where((r) => _monthIndex(r['period_date']) <= _monthIndex(to)),
      'account_id',
    ).values) {
      final actual = history.where((r) => !_backfill(r)).toList();
      if (actual.isEmpty || _month(actual.last['period_date']) != _month(to)) {
        continue;
      }
      final r = actual.last;
      final start = _cents(r['total_debt_start']);
      final end = _cents(r['total_debt_end']);
      final net = _cents(r['total_charged']) + _cents(r['total_recalc']);
      final paid = _cents(r['total_paid']);
      final debt = math.max<int>(0, end);
      final overdue = open
          ? (start + math.min<int>(0, net) - math.max<int>(paid, 0)).clamp(
              0,
              debt,
            )
          : debt;
      final evaluated = actual
          .take(actual.length - (open && paid <= 0 ? 1 : 0))
          .toList();
      final streak = evaluated.reversed
          .takeWhile((d) => _cents(d['total_debt_end']) > 0 && !meaningful(d))
          .length;
      final lastPaid = actual
          .where((d) => _cents(d['total_paid']) > 0)
          .lastOrNull?['period_date'];
      final paidMonths = evaluated.where(meaningful).length;
      final never = overdue > 0 && lastPaid == null && evaluated.length >= 2;
      final last = evaluated.lastOrNull;
      final partial = last != null && meaningful(last);
      var remaining = overdue, age = streak, oldDebt = 0;
      String? oldest;
      final ref = open && actual.length > 1
          ? _monthIndex(actual[actual.length - 2]['period_date'])
          : _monthIndex(to) - (open ? 1 : 0);
      for (final d in history.reversed) {
        if (remaining == 0) break;
        if (open && identical(d, r)) continue;
        final charge = math.max<int>(
          0,
          _cents(d['total_charged']) + _cents(d['total_recalc']),
        );
        if (charge == 0) continue;
        final take = math.min<int>(charge, remaining);
        oldest = _date(d['period_date']);
        final months = ref - _monthIndex(oldest) + 1;
        if (months > 36) oldDebt += take;
        age = math.max<int>(age, months);
        remaining -= take;
      }
      final bucket = overdue == 0
          ? null
          : partial
          ? 'paying_partial'
          : never
          ? 'never_paid'
          : age >= 12
          ? '12_plus'
          : age >= 6
          ? '6_11'
          : age >= 3
          ? '3_5'
          : '1_2';
      final chronic =
          bucket == '12_plus' ||
          bucket == '6_11' ||
          (never && math.max<int>(age, evaluated.length) >= 3);
      final court =
          overdue > 0 &&
          overdue >= _cents(q['court_min_debt'] ?? 5000) &&
          age >= _int(q['court_min_months'] ?? 3);
      final positive = actual
          .where((d) => _cents(d['total_charged']) > 0)
          .toList();
      final avg = positive.isEmpty
          ? 0.0
          : _sum(positive, 'total_charged') / positive.length;
      snapshots.add({
        ...r,
        'overdue_debt': overdue / 100,
        'current_accrual_due': (debt - overdue) / 100,
        'debt_delta': (end - start) / 100,
        'aging_bucket': bucket,
        'aging_label': _buckets[bucket] ?? '—',
        'oldest_debt_age_months': age,
        'oldest_unpaid_period': oldest,
        'oldest_unpaid_label': oldest ?? '—',
        'last_paid_period': lastPaid,
        'last_paid_label': lastPaid ?? 'Нет оплат',
        'is_open_period': open,
        'sid_over_36m_debt': oldDebt / 100,
        'court_order_ready': court,
        'unpaid_streak': streak,
        'never_paid': never,
        'total_months': evaluated.length,
        'paid_months': paidMonths,
        'regularity_pct': _pct(paidMonths, evaluated.length),
        'is_chronic': chronic,
        'token_payment':
            last != null && _cents(last['total_paid']) > 0 && !partial,
        'is_paying_partially': partial && overdue > 0,
        'avg_monthly_charge': avg.round() / 100,
        'debt_in_months': avg == 0 ? 0.0 : (overdue * 10 / avg).round() / 10,
      });
    }
    if (type == 'best-payers') {
      snapshots.removeWhere((r) => _int(r['paid_months']) == 0);
      snapshots.sort(
        (a, b) =>
            _cents(b['regularity_pct']).compareTo(_cents(a['regularity_pct'])),
      );
      return _page(snapshots, q);
    }
    final field = q['only_overdue'] == 'true'
        ? 'overdue_debt'
        : 'total_debt_end';
    final debtors = snapshots.where((r) => _cents(r[field]) > 0).toList()
      ..sort((a, b) => _cents(b[field]).compareTo(_cents(a[field])));
    final total = _sum(debtors, field);
    final groups = _group(debtors, 'aging_bucket');
    final chronic = debtors.where((r) => r['is_chronic'] == true);
    final court = debtors.where((r) => r['court_order_ready'] == true);
    final stats = _totals(snapshots);
    final summary = <String, dynamic>{
      ...stats,
      'total_debtors': debtors.length,
      'no_debt_count': snapshots.length - debtors.length,
      'is_open_period': open,
      'only_overdue': q['only_overdue'] == 'true',
      'overdue_debt_total': _sum(snapshots, 'overdue_debt') / 100,
      'current_accrual_due_total': _sum(snapshots, 'current_accrual_due') / 100,
      'net_debt': stats['total_debt'],
      'chronic_debtors_count': chronic.length,
      'chronic_debt_sum': _sum(chronic, field) / 100,
      'chronic_debt_share': _pct(_sum(chronic, field), total),
      'sid_over_36m_sum': _sum(debtors, 'sid_over_36m_debt') / 100,
      'sid_over_36m_count': debtors
          .where((d) => _cents(d['sid_over_36m_debt']) > 0)
          .length,
      'court_ready_count': court.length,
      'court_ready_sum': _sum(court, field) / 100,
      'token_payers_count': debtors
          .where((d) => d['token_payment'] == true)
          .length,
      'aging_groups': [
        for (final e in _buckets.entries)
          <String, dynamic>{
            'key': e.key,
            'label': e.value,
            'count': groups[e.key]?.length ?? 0,
            'total': _sum(groups[e.key] ?? [], field) / 100,
            'share_of_debt': _pct(_sum(groups[e.key] ?? [], field), total),
            'share_of_debtors': _pct(
              groups[e.key]?.length ?? 0,
              debtors.length,
            ),
          },
      ],
      'pareto': {
        for (final percent in [1, 5, 10, 20])
          'top_${percent}_share': _pct(
            _sum(debtors.take((debtors.length * percent / 100).ceil()), field),
            total,
          ),
      },
    };
    if (type == 'debt-aging') return summary;
    if (type == 'debt-distribution') {
      const bounds = [0, 1000, 5000, 10000, 25000, 50000, 100000];
      final distribution = <_Row>[];
      for (var i = 0; i < bounds.length; i++) {
        final max = i + 1 < bounds.length ? bounds[i + 1] : null;
        final rows = debtors.where(
          (d) =>
              _cents(d[field]) > bounds[i] * 100 &&
              (max == null || _cents(d[field]) <= max * 100),
        );
        distribution.add({
          'label': max == null ? 'Более ${bounds[i]}' : '${bounds[i]}–$max',
          'count': rows.length,
          'total': _sum(rows, field) / 100,
          'share_of_debt': _pct(_sum(rows, field), total),
        });
      }
      return {
        ...summary,
        'groups': distribution,
        'total_debt': total / 100,
        'period': to,
      };
    }
    final filtered = debtors
        .where(
          (r) =>
              _cents(r[field]) >= _cents(q['min_debt']) &&
              (q['aging_bucket'] == null ||
                  q['aging_bucket'] == r['aging_bucket']) &&
              (q['court_ready_only'] != 'true' ||
                  r['court_order_ready'] == true) &&
              (q['sid_risk_only'] != 'true' ||
                  _cents(r['sid_over_36m_debt']) > 0) &&
              (q['token_payment_only'] != 'true' || r['token_payment'] == true),
        )
        .toList();
    return <String, dynamic>{
      'period': to,
      'period_label': _month(to),
      'is_open_period': open,
      'summary': summary,
      'items': _page(filtered, q),
      'total_matched': filtered.length,
      'totals': {
        ..._totals(filtered),
        'overdue_debt': _sum(filtered, 'overdue_debt') / 100,
      },
    };
  }

  static Object _payments(
    String type,
    _Query q,
    List<_Row> docs,
    List<_Row> operations,
    bool Function(_Row) inScope,
  ) {
    final byId = {for (final d in docs) d['id']: d};
    final checks = <Object, _Row>{};
    final shift =
        type == 'cashier-shift' &&
            !q.containsKey('date_from') &&
            !q.containsKey('period_from')
        ? q['shift_date'] ??
              _date(DateTime.now().toUtc().add(const Duration(hours: 3)))
        : null;
    final search = AddressSearchQuery(q['search'] ?? '', identifierMinLength: 1);
    for (final op in operations) {
      final xls = op['channel'] == 'xls_registry';
      if (op['is_undone'] == true ||
          (!xls && op['operation_type'] != 'payment')) {
        continue;
      }
      if (q['source'] == 'cashier' && xls ||
          (q['source'] == 'xls' || q['source'] == 'xls_registry') && !xls) {
        continue;
      }
      if (q['cashier_id'] != null &&
          (xls || q['cashier_id'] != '${op['created_by']}')) {
        continue;
      }
      final method = xls || op['payment_method'] == 'bank' ? 'bank' : 'cashier';
      if (q['payment_method'] != null &&
          q['payment_method'] != 'all' &&
          q['payment_method'] != method) {
        continue;
      }
      final doc = byId[op['payment_document_id'] ?? op['doc_id']];
      if (doc != null && _backfill(doc) && q['exclude_backfill'] != 'false') {
        continue;
      }
      final date = _date(op['payment_date'] ?? op['date'] ?? op['created_at']);
      final period = _date(
        op['period_date'] ?? op['doc_period'] ?? doc?['period_date'],
      );
      if (!_range(date, q['date_from'] ?? shift, q['date_to'] ?? shift) ||
          !_range(period, q['period_from'], q['period_to'])) {
        continue;
      }
      final row = <String, dynamic>{
        ...op,
        for (final key in [
          'account_id',
          'account_number',
          'fio',
          'location_id',
          'boiler_house_id',
          'address',
          'is_off_balance',
        ])
          key: op[key] ?? doc?[key],
        'id': op['register_id'] ?? op['id'],
        'doc_id': doc?['id'] ?? op['doc_id'],
        'doc_period': period,
        'date': date,
        'amount': _cents(op['amount']) / 100,
        'cashier':
            op['created_by_name'] ??
            op['cashier'] ??
            (xls ? 'Реестр XLS' : 'Касса'),
        'channel': xls ? 'xls_registry' : 'cashier',
        'payment_method': method,
        'channel_label': xls
            ? 'Реестр XLS/банк'
            : method == 'bank'
            ? 'Банк'
            : 'Касса',
        'payment_method_label': method == 'bank' ? 'Банк' : 'Касса',
        'operations_count': 1,
      };
      if (!inScope(row) ||
          (!search.matchesAccount(row) &&
              !'${row['cashier'] ?? ''}'.toLowerCase().contains(search.text))) {
        continue;
      }
      final key =
          !xls &&
              op['tx_group_id'] != null &&
              op['tx_group_id'] != '' &&
              q['group_by_tx'] != 'false'
          ? (op['tx_group_id'], row['doc_id'], row['account_id'])
          : (xls, op['id']);
      final existing = checks[key];
      if (existing == null) {
        checks[key] = row;
      } else {
        existing['amount'] =
            (_cents(existing['amount']) + _cents(row['amount'])) / 100;
        existing['operations_count']++;
        existing['id'] = math.max(_int(existing['id']), _int(row['id']));
        if (method == 'bank') {
          existing['payment_method'] = 'bank';
          existing['payment_method_label'] = 'Банк';
        }
      }
    }
    final rows = checks.values.toList();
    final field = q['sort_by'] ?? (type == 'top-payments' ? 'amount' : 'date');
    rows.sort((a, b) {
      final order = field == 'amount'
          ? _cents(a[field]).compareTo(_cents(b[field]))
          : '${a[field]}'.compareTo('${b[field]}');
      final cmp = order == 0 ? _int(a['id']).compareTo(_int(b['id'])) : order;
      return q['sort_order'] == 'asc' ? cmp : -cmp;
    });
    _Row subtotal(List<_Row> lines) => {
      'amount': _sum(lines, 'amount') / 100,
      'total': _sum(lines, 'amount') / 100,
      'count': lines.length,
      'operations_count': lines.fold<int>(
        0,
        (sum, r) => sum + _int(r['operations_count']),
      ),
    };
    _Row groups(String key) => {
      for (final e in _group(rows, key).entries) '${e.key}': subtotal(e.value),
    };
    final shown = _page(rows, q);
    final summary = <String, dynamic>{
      ...subtotal(rows),
      'by_channel': groups('channel'),
      'by_payment_method': groups('payment_method'),
    };
    if (type == 'top-payments') return shown;
    final cashiers = [
      for (final e in _group(rows, 'cashier').entries)
        <String, dynamic>{...subtotal(e.value), 'cashier': e.key},
    ];
    if (type == 'cashier-performance') return cashiers;
    if (type == 'cashier-shift') {
      return <String, dynamic>{
        ...summary,
        'date': shift,
        'by_day': [
          for (final e in _group(rows, 'date').entries)
            {...subtotal(e.value), 'date': e.key},
        ],
        'by_cashier': cashiers,
        'by_service': [
          for (final e in _group(rows, 'service').entries)
            {...subtotal(e.value), 'service': e.key},
        ],
      };
    }
    if (type == 'payment-structure') {
      final parts = <String, List<_Row>>{};
      for (final row in rows) {
        final from = _monthIndex(row['period_from']),
            to = _monthIndex(row['period_to']);
        final ref = _monthIndex(row['doc_period']);
        final key = from == 0 || to == 0 || ref == 0 || from != to
            ? 'unclassified'
            : from < ref
            ? 'debt'
            : from > ref
            ? 'advance'
            : 'current';
        (parts[key] ??= []).add(row);
      }
      return <String, dynamic>{
        ...summary,
        'buckets': [
          for (final e in parts.entries)
            {
              ...subtotal(e.value),
              'key': e.key,
              'label': const {
                'current': 'Текущие начисления',
                'advance': 'Аванс',
                'debt': 'Погашение долга',
                'unclassified': 'Не распределено',
              }[e.key],
              'share': _pct(_sum(e.value, 'amount'), _sum(rows, 'amount')),
            },
        ],
      };
    }
    final offset = _int(q['skip']);
    return <String, dynamic>{
      ...summary,
      'rows': shown,
      'source': q['source'] ?? 'all',
      'payment_method': q['payment_method'] ?? 'all',
      'limit': int.tryParse(q['limit'] ?? '') ?? shown.length,
      'skip': offset,
      'shown': shown.length,
      'grouped': q['group_by_tx'] != 'false',
      'has_more': offset + shown.length < rows.length,
      'truncated': shown.length < rows.length,
    };
  }
}
