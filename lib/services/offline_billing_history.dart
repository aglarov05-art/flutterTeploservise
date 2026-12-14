import 'dart:convert';
import 'dart:math' as math;
import 'package:drift/drift.dart' show Variable;
import '../utils/money_format.dart' show formatPeriodRu;
import 'offline_cache_store.dart';

typedef _Row = Map<String, dynamic>;

/// Сводку за все годы агрегируем в SQLite. В Dart возвращаем только итоги
/// по месяцам и меткам закрытия, даже если в организации миллионы ПД.
abstract final class OfflineBillingHistory {
  static const _keys = [
    'heating',
    'hot_water',
    'maintenance',
    'waste',
    'odn_electricity',
    'odn_water',
    'extra',
  ];

  static String _scope(OfflineCacheStore store, int? location) =>
      location == null ? '${store.documentOffBalanceSql}=0' : '${OfflineCacheStore.documentLocationSql}=?';

  static Future<List<Map<String, dynamic>>?> periods(
    OfflineCacheStore store,
    Map<String, String> query,
  ) async {
    if (await store.warmedAt('payment_documents_full') == null) return null;
    final location = int.tryParse(query['location_id'] ?? '');
    final include = query['include_backfill'] == 'true';
    final limit = (int.tryParse(query['limit'] ?? '') ?? 24).clamp(1, 240);
    String cents(String field) => "round(coalesce(json_extract(d.body,'\$.$field'),0)*100)";
    String amount(String field) =>
        "coalesce(round(json_extract(d.body,'\$.total_$field')*100),"
        "${_keys.map((key) => cents('${field}_$key')).join('+')})";
    final opening = _keys.map((key) => 'max(0,${cents('debt_${key}_start')})').join('+');
    final rows = await store.database
        .customSelect(
          '''
      WITH docs AS (
        SELECT json_extract(d.body,'\$.period_date') AS period,
          coalesce(json_extract(d.body,'\$.import_source'),'') AS source,
          ${amount('charged')} AS charged, ${amount('paid')} AS paid, $opening AS opening
          ${OfflineCacheStore.documentSourceSql}
          WHERE d.collection='payment_document' AND ${_scope(store, location)}
      )
      SELECT period, CASE WHEN source GLOB 'debt_backfill_*' OR source GLOB 'period_close_*' THEN source
        WHEN trim(source)<>'' THEN 'external' ELSE '' END AS tag,
        count(*) AS n,sum(charged) AS charged,sum(paid) AS paid,sum(opening) AS opening,
        sum(opening>0) AS with_debt
      FROM docs WHERE period IS NOT NULL GROUP BY period,tag ORDER BY period DESC
    ''',
          variables: [if (location != null) Variable.withInt(location)],
        )
        .get();
    final buckets = <String, Map<String, int>>{};
    final close = <String, int>{}, imported = <String, int>{}, backfilled = <String, int>{};
    final months = <String, Set<String>>{};
    for (final row in rows) {
      final period = row.read<String>('period');
      final tag = row.read<String>('tag');
      final n = row.read<int>('n');
      final totals = buckets.putIfAbsent(period, () => {});
      if (tag.startsWith('debt_backfill_')) {
        final anchor = tag.substring('debt_backfill_'.length);
        backfilled[anchor] = (backfilled[anchor] ?? 0) + n;
        (months[anchor] ??= {}).add(period);
        totals['bf'] = (totals['bf'] ?? 0) + n;
        if (!include) continue;
      } else if (tag.startsWith('period_close_')) {
        final anchor = tag.substring('period_close_'.length);
        close[anchor] = (close[anchor] ?? 0) + n;
      } else if (tag == 'external') {
        imported[period] = n;
      }
      for (final key in ['n', 'charged', 'paid', 'opening', 'with_debt']) {
        totals[key] = (totals[key] ?? 0) + (row.data[key] as num).round();
      }
    }
    final hidden = buckets.values.where((b) => b['n'] == null).length;
    final result = <_Row>[];
    for (final entry in buckets.entries) {
      final period = entry.key, t = entry.value;
      final n = t['n'];
      if (n == null) continue;
      final bfOnly = t['bf'] == n && include;
      final parsed = DateTime.tryParse(period);
      if (parsed == null) continue;
      final next = DateTime(parsed.year, parsed.month + 1, 1).toIso8601String().substring(0, 10);
      final closed = math.min(n, (close[period] ?? 0) + (bfOnly ? 0 : (imported[next] ?? 0)));
      result.add({
        'period': period,
        'period_date': period,
        'docs_count': n,
        'total_charged': t['charged']! / 100,
        'total_paid': t['paid']! / 100,
        'is_closed': closed > 0,
        'closed_docs_count': closed,
        'is_backfill_only': bfOnly,
        'backfill_docs_count': t['bf'] ?? 0,
        'hidden_backfill_periods_count': hidden,
        'opening_debt_total': t['opening']! / 100,
        'accounts_with_opening_debt': t['with_debt'],
        'has_debt_backfill': backfilled.containsKey(period),
        'debt_backfill_docs_count': backfilled[period] ?? 0,
        'debt_backfill_periods_count': months[period]?.length ?? 0,
        'can_undo': false,
        'can_undo_close': false,
        'can_undo_debt_backfill': false,
        'undo_close_block_reason': 'Для отмены закрытия нужна сверка с сервером',
        'undo_debt_backfill_block_reason': 'Для отмены распределения нужна сверка с сервером',
      });
      if (result.length == limit) break;
    }
    return result;
  }

  /// Оценка в режиме «по начислению опорного месяца». Перезапись ПД
  /// недопустима без повторной серверной проверки истории и операций.
  static Future<Map<String, dynamic>?> estimate(
    OfflineCacheStore store, {
    required DateTime anchor,
    int? location,
    int? account,
    List<String>? services,
    required int depth,
    required bool heatingSeasonOnly,
  }) async {
    if (await store.warmedAt('payment_documents_full') == null) return null;
    final iso = DateTime(anchor.year, anchor.month, 1).toIso8601String().substring(0, 10);
    final anchors = await store.database
        .customSelect(
          '''
      WITH prior AS (
        SELECT parent_id, max(coalesce(json_extract(body,'\$.import_source'),'') NOT GLOB 'debt_backfill_*') AS real_doc
        FROM cached_records WHERE collection='payment_document'
        AND json_extract(body,'\$.period_date') < ? GROUP BY parent_id
      )
      SELECT d.body, prior.real_doc
      ${OfflineCacheStore.documentSourceSql}
      LEFT JOIN prior ON prior.parent_id=d.parent_id
      WHERE d.collection='payment_document' AND json_extract(d.body,'\$.period_date')=?
      AND coalesce(json_extract(d.body,'\$.import_source'),'') NOT GLOB 'debt_backfill_*'
      AND ${account == null ? _scope(store, location) : 'd.parent_id=?'}
    ''',
          variables: [
            Variable.withString(iso),
            Variable.withString(iso),
            if (account != null)
              Variable.withInt(account)
            else if (location != null)
              Variable.withInt(location),
          ],
        )
        .get();
    final periodSet = <int>{};
    final samples = <_Row>[], skipped = <_Row>[];
    var distributed = 0,
        uncovered = 0,
        processed = 0,
        withDebt = 0,
        created = 0,
        history = 0,
        protected = 0,
        noRate = 0;
    final pending = {for (final op in await store.pendingCashierOperations()) op.docId};
    final selected = services == null || services.isEmpty ? _keys : services;
    int cents(dynamic amount) => ((num.tryParse('$amount') ?? 0) * 100).round();
    DateTime month(int index) => DateTime(anchor.year, anchor.month - index, 1);
    String label(int index) => formatPeriodRu(month(index).toIso8601String());
    for (final row in anchors) {
      final doc = jsonDecode(row.read<String>('body')) as _Row;
      final debt = {for (final key in selected) key: cents(doc['debt_${key}_start'])}
        ..removeWhere((_, v) => v <= 0);
      if (debt.isEmpty) continue;
      withDebt++;
      void skip(String reason) {
        if (skipped.length < 20) {
          skipped.add({'account_number': doc['account_number'], 'fio': doc['fio'], 'detail': reason});
        }
      }

      if (row.data['real_doc'] == 1) {
        history++;
        skip('До этого месяца есть реальные платёжные документы.');
        continue;
      }
      if (row.data['real_doc'] != null || pending.contains(doc['id'])) {
        protected++;
        skip('Нужна проверка предыдущей разбивки или ожидающих операций.');
        continue;
      }
      final charges = <int, int>{};
      var left = 0, total = 0, monthly = 0;
      for (final entry in debt.entries) {
        var remaining = entry.value;
        total += remaining;
        final rate = cents(doc['charged_${entry.key}']);
        if (rate > 0) {
          monthly += rate;
          final tolerance = rate >= 10000
              ? 50
              : rate >= 1000
              ? 5
              : 0;
          var allocated = 0;
          for (var step = 1; allocated < depth && remaining > 0; step++) {
            final m = month(step).month;
            if (heatingSeasonOnly && entry.key == 'heating' && m >= 5 && m <= 9) continue;
            final take = remaining - rate <= tolerance ? remaining : rate;
            charges[step] = (charges[step] ?? 0) + take;
            remaining -= take;
            allocated++;
          }
        }
        left += remaining;
      }
      uncovered += left;
      if (charges.isEmpty) {
        noRate++;
        skip('Нет положительного начисления опорного месяца.');
        continue;
      }
      distributed += total - left;
      processed++;
      created += charges.length;
      periodSet.addAll(charges.keys);
      if (samples.length < 20) {
        final oldest = charges.keys.reduce(math.max);
        samples.add({
          'account_number': doc['account_number'],
          'fio': doc['fio'],
          'area': doc['area'],
          'debt_start': total / 100,
          'monthly_charge': monthly / 100,
          'months_count': charges.length,
          'period_from_label': label(oldest),
          'period_to_label': label(charges.keys.reduce(math.min)),
          'oldest_month_amount': charges[oldest]! / 100,
          'uncovered_remainder': left / 100,
        });
      }
    }
    return {
      'offline_estimate': true,
      'accounts_processed': processed,
      'accounts_with_debt': withDebt,
      'months_created': created,
      'distinct_periods_count': periodSet.length,
      if (periodSet.isNotEmpty) ...{
        'earliest_label': label(periodSet.reduce(math.max)),
        'latest_label': label(periodSet.reduce(math.min)),
      },
      'total_debt_distributed': distributed / 100,
      'total_debt_uncovered': uncovered / 100,
      'accounts_skipped_has_history': history,
      'accounts_skipped_protected': protected,
      'accounts_skipped_no_rate': noRate,
      'sample_accounts': samples,
      'skipped_samples': skipped,
    };
  }
}
