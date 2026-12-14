part of 'local_reports_engine.dart';

/// Calculate the archive index in SQLite. Opening the archive must not decode
/// every service, resident and document for every historical month into Dart.
Future<Object> _archiveIndex(
  OfflineCacheStore store,
  _Query query,
  bool summary,
) async {
  final location = int.tryParse(query['location_id'] ?? '');
  final off = query['off_balance'] ?? (location == null ? 'exclude' : 'all');
  const loc = OfflineCacheStore.documentLocationSql;
  final balance = store.documentOffBalanceSql;
  final source =
      '''
    ${OfflineCacheStore.documentSourceSql}
    WHERE d.collection='payment_document'
    ${off == 'all' ? '' : 'AND $balance = ${off == 'only' ? 1 : 0}'}
    ${location == null ? '' : 'AND $loc = ?'}
  ''';
  final variables = [if (location != null) Variable.withInt(location)];
  if (summary) {
    final res = await store.database.customSelect('''
      SELECT count(*) AS total_documents, count(distinct period) AS total_periods,
      min(period) AS earliest_period, max(period) AS latest_period
      FROM (SELECT json_extract(d.body,'\$.period_date') AS period $source)
    ''', variables: variables).getSingle();
    return res.data;
  }
  String cents(String field) =>
      "cast(round(100*coalesce(json_extract(d.body,'\$.$field'),0)) as integer)";
  final periods = await store.database.customSelect('''
    SELECT json_extract(d.body,'\$.period_date') AS period, count(*) AS count,
      sum(${cents('total_charged')})/100.0 AS total_charged,
      sum(${cents('total_paid')})/100.0 AS total_paid,
      sum(${cents('total_debt_end')})/100.0 AS total_debt,
      sum(${cents('total_recalc')})/100.0 AS total_recalc
    $source AND coalesce(json_extract(d.body,'\$.import_source'),'') NOT GLOB 'debt_backfill_*'
    GROUP BY period ORDER BY period DESC
  ''', variables: variables).get();
  return [
    for (final row in periods)
      <String, dynamic>{
        ...row.data,
        'period_label': _month(row.data['period']),
      },
  ];
}

/// Month filters run before JSON decoding. Debt aging still needs older
/// history. Register rows need only documents referenced by transactions.
Future<List<_Row>> _reportDocuments(
  OfflineCacheStore store,
  String type,
  _Query q,
  Set<int>? ids,
) async {
  final db = store.database;
  final docs = <_Row>[];
  Future<void> read(String where, List<Variable> args) async {
    final rows = await db
        .customSelect(
          "SELECT body FROM cached_records WHERE collection='payment_document' AND $where",
          variables: args,
        )
        .get();
    for (final row in rows) {
      docs.add(jsonDecode(row.read<String>('body')) as _Row);
    }
  }

  if (ids != null) {
    final all = ids.toList();
    for (var i = 0; i < all.length; i += 500) {
      final chunk = all.sublist(i, math.min(i + 500, all.length));
      await read("record_id IN (${List.filled(chunk.length, '?').join(',')})", [
        for (final id in chunk) Variable.withString('$id'),
      ]);
    }
    return docs;
  }
  final history = const {
    'debtors',
    'debt-aging',
    'debt-distribution',
    'best-payers',
  }.contains(type);
  final from = history
      ? ''
      : _month(q['period'] ?? q['period_date'] ?? q['period_from']);
  final to = _month(q['period'] ?? q['period_date'] ?? q['period_to']);
  const period = r"substr(json_extract(body,'$.period_date'),1,7)";
  if (from.isEmpty && to.isEmpty) {
    if (type == 'benefit_summary') {
      await read(r"""rowid IN (
        SELECT rowid FROM (
          SELECT rowid, row_number() OVER (PARTITION BY parent_id ORDER BY json_extract(body,'$.period_date') DESC) AS rn
          FROM cached_records WHERE collection='payment_document'
          AND coalesce(json_extract(body,'$.import_source'),'') NOT GLOB 'debt_backfill_*')
        WHERE rn=1)""", []);
      return docs;
    }
    return store.getRecords(OfflineCollections.paymentDocument);
  }
  await read(
    [
      if (from.isNotEmpty) '$period >= ?',
      if (to.isNotEmpty) '$period <= ?',
    ].join(' AND '),
    [
      if (from.isNotEmpty) Variable.withString(from),
      if (to.isNotEmpty) Variable.withString(to),
    ],
  );
  return docs;
}

_Row _archiveRow(_Row doc) {
  double amount(String prefix, String suffix, String fallback) {
    final fields = [
      for (final s in LocalReportsEngine._services.keys)
        if (s != 'extra') '$prefix$s$suffix',
    ];
    if (!fields.any(doc.containsKey)) return _cents(doc[fallback]) / 100;
    return fields.fold<int>(0, (n, f) => n + _cents(doc[f])) / 100;
  }

  return {
    'id': doc['id'],
    'account_number': doc['account_number'],
    'resident': doc['fio'],
    'address': doc['address'] ?? doc['location_name'],
    'area': doc['area'],
    'charged_total': amount('charged_', '', 'total_charged'),
    'paid_total': amount('paid_', '', 'total_paid'),
    'recalc_total': amount('recalc_', '', 'total_recalc'),
    'debt_begin': amount('debt_', '_start', 'total_debt_start'),
    'debt_end': amount('debt_', '_end', 'total_debt_end'),
  };
}
