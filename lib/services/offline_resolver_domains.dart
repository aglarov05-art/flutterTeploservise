import 'dart:convert';
import 'package:drift/drift.dart' show Variable;
import '../database/database.dart' show OfflineOutboxDb;
import '../models/action_log_models.dart';
import '../models/finance_action.dart';
import '../models/cashier_detail_models.dart';
import '../utils/gost_qr_builder.dart';
import '../utils/money_format.dart' show formatPeriodRu;
import 'offline_cache_interceptor.dart' show OfflineResolver;
import 'offline_billing_history.dart';
import 'offline_cache_store.dart';
import '../utils/directory_search.dart';

typedef _Row = Map<String, dynamic>;
typedef _Query = Map<String, String>;

/// Локальные выборки повторяют формат GET, в том числе различия между
/// списками, страницами и составными объектами. null оставляет приоритет
/// точному ответу API, если для данной выборки ещё нет локального снимка.
abstract final class OfflineResolverDomains {
  static const _routes = <String, String>{
    '/benefits': OfflineCollections.benefit,
    '/debt-notices': OfflineCollections.debtNotice,
    '/residents': OfflineCollections.resident,
    '/announcements': OfflineCollections.residentAnnouncement,
    '/legal-cases': OfflineCollections.legalCase,
    '/subsidies': OfflineCollections.subsidy,
    '/meter-readings': OfflineCollections.meterReading,
    '/meters': OfflineCollections.meter,
    '/receipt-reconcile/batches': OfflineCollections.receiptReconcileBatch,
    '/receipt-reconcile/items': OfflineCollections.receiptReconcile,
    '/gis/details/params': OfflineCollections.gisParam,
    '/gis/details/entrances': OfflineCollections.gisEntrance,
    '/gis/details/lifts': OfflineCollections.gisLift,
    '/gis/details/bases': OfflineCollections.gisBasis,
    '/gis/details/rooms': OfflineCollections.gisRoom,
    '/gis/details/pd/penalties': 'gis_pd_penalty',
    '/gis/details/pd/debts': 'gis_pd_debt',
    '/gis/details/pd/energy': 'gis_pd_energy',
    '/gis/details/pd/requisites': 'gis_pd_requisite',
    '/gis/executors': OfflineCollections.gisExecutor,
    '/action-logs': OfflineCollections.actionLog,
    '/telemetry/events': OfflineCollections.telemetryEvent,
    '/whatsapp/campaigns': OfflineCollections.whatsappCampaign,
    '/tariffs': OfflineCollections.tariff,
    '/extra-services': OfflineCollections.extraService,
  };

  static const _pages = {
    '/subsidies',
    '/announcements',
    '/legal-cases',
    '/meters',
    '/receipt-reconcile/items',
    '/receipt-reconcile/batches',
    '/telemetry/events',
    '/whatsapp/campaigns',
    '/extra-services',
  };

  static int? _int(Object? v) => int.tryParse('$v');
  static double _num(Object? v) => double.tryParse('$v') ?? 0;
  static double _money(double v) => (v * 100).round() / 100;
  static int _offset(_Query q) => (_int(q['offset'] ?? q['skip']) ?? 0).clamp(0, 1 << 30);
  static int _limit(_Query q, [int fallback = 1 << 30]) => (_int(q['limit']) ?? fallback).clamp(0, 1 << 30);
  static List<_Row> _slice(List<_Row> rows, _Query q) => rows.skip(_offset(q)).take(_limit(q)).toList();
  static _Row _page(List<_Row> rows, _Query q) => {
    'items': _slice(rows, q),
    'total': rows.length,
    'limit': _limit(q, rows.length),
    'offset': _offset(q),
    'skip': _offset(q),
  };

  static int _compare(Object? a, Object? b) {
    if (a is num && b is num) return a.compareTo(b);
    return '${a ?? ''}'.compareTo('${b ?? ''}');
  }

  static void _sort(List<_Row> rows, String key, {bool desc = true}) {
    rows.sort((a, b) {
      final value = _compare(a[key], b[key]);
      final result = value == 0 ? _compare(a['id'], b['id']) : value;
      return desc ? -result : result;
    });
  }

  static int _count(List<_Row> rows, String key, Object value) =>
      rows.where((row) => row[key] == value).length;

  static AddressSearchQuery _search(_Query q) =>
      AddressSearchQuery(q['search'] ?? q['q'] ?? '', identifierMinLength: 1);

  static bool _matches(_Row row, AddressSearchQuery search) {
    if (search.isEmpty) return true;
    if (search.matchesAccount(row)) return true;
    final text = row.values.where((value) => value != null).join(' ').toLowerCase();
    return search.text.split(RegExp(r'\s+')).every(text.contains);
  }

  static bool _residentMatches(_Row row, String? status) {
    if (status == 'DELETED') return row['is_deleted'] == true;
    if (row['is_deleted'] == true) return false;
    return switch (status) {
      'ACTIVE' =>
        row['is_active'] == true && row['is_blocked'] != true && row['approval_status'] == 'APPROVED',
      'BLOCKED' => row['is_blocked'] == true,
      null || 'ALL' || '' => true,
      _ => row['approval_status'] == status,
    };
  }

  static bool _accept(String path, _Row row, _Query q, AddressSearchQuery search) {
    if (path == '/action-logs' && q['user_id'] != null) {
      final changes = row['changes'];
      if (ActionLogEntry.automaticAuthor('${row['entity_type']}', changes is Map ? changes : null) != null) {
        return false;
      }
    }
    if (path == '/residents' && !_residentMatches(row, q['status']?.toUpperCase())) {
      return false;
    }
    if (path == '/subsidies' && q['period'] != null) {
      final date = '${q['period']}-01';
      if (_compare(row['period_start'], date) > 0 ||
          row['period_end'] != null && _compare(row['period_end'], date) < 0) {
        return false;
      }
    }
    if ((q['active_only'] == 'true' || (path == '/tariffs' && q['active_only'] == null)) &&
        row['is_active'] == false) {
      return false;
    }
    if (q['active_court_decision_only'] == 'true' && row['is_active_court_decision'] != true) {
      return false;
    }
    if (q['has_court_decision'] == 'true' && row['has_court_decision'] != true) {
      return false;
    }
    if (q['escalated_only'] == 'true' && row['escalated_at'] == null) {
      return false;
    }
    for (final key in const [
      'location_id',
      'account_id',
      'user_id',
      'entity_type',
      'entity_id',
      'action_type',
      'category',
      'notice_type',
      'service',
      'owner_type',
      'owner_id',
      'group_key',
      'payment_document_id',
      'priority',
      'target_type',
      'batch_id',
      'meter_type',
      'period_date',
      'stage',
      'recovery_status',
      'boiler_house_id',
      'severity',
      'year',
      'month',
      'status',
      'meter_resource_id',
      'meter_kind',
      'gis_sync_status',
      'gis_archive_pending',
      'gis_needs_action',
      'has_gis_number',
    ]) {
      final value = q[key];
      if (value == null || value == '' || value == 'all') continue;
      if (path == '/action-logs') {
        final history = q['history_only'] == 'true';
        if (key == 'entity_type') {
          final types = value.split(',').map((t) => t.trim()).toSet();
          if (types.contains(row[key])) continue;
          if (history && types.length == 1 && types.contains('cashier_operation') &&
              !q.containsKey('entity_id') && row[key] == 'payment_document' &&
              cashActions.contains(row['action_type'])) {
            continue;
          }
          return false;
        }
        if (history && key == 'action_type') {
          final data = row['changes'];
          if (financeAction('${row['entity_type']}', '${row[key]}', data is Map ? data : null) == value) continue;
        }
      }
      if (path == '/residents' && key == 'status') continue;
      if (path == '/meters' && key == 'account_id') {
        if (!_matchesAccount(row, value)) return false;
        continue;
      }
      if ('${row[key]}' != value) return false;
    }
    if (q.containsKey('date_from') || q.containsKey('date_to')) {
      final date = DateTime.tryParse("${row['timestamp'] ?? row['started_at'] ?? row['created_at']}");
      final from = DateTime.tryParse(q['date_from'] ?? '');
      final to = DateTime.tryParse(q['date_to'] ?? '');
      if (date == null || (from != null && date.isBefore(from)) || (to != null && date.isAfter(to))) {
        return false;
      }
    }
    if (search.isEmpty) return true;
    if (path == '/telemetry/events' &&
        search.matches(row['boiler_house_address']?.toString() ?? '')) {
      return true;
    }
    return _matches(row, search);
  }

  static bool _matchesAccount(_Row row, String id) =>
      '${row['account_id']}' == id ||
      (row['accounts'] as List? ?? const []).whereType<Map>().any((a) => '${a['account_id']}' == id);

  static Future<Object?> resolve(OfflineCacheStore store, String path, Map<String, String> query) async {
    final parts = path.split('/').skip(1).toList();
    final search = _search(query);
    if (parts.isEmpty) return null;
    if (path == '/payment-documents/periods' || path == '/payment-documents/locations') {
      // Даже для частичного снимка применяем тот же фильтр, что и к списку ПД.
      if (await store.warmedAt('payment_documents_full') == null &&
          !await store.hasCollection(OfflineCollections.paymentDocument) &&
          await store.warmedAt('all') == null) {
        return null;
      }
      return _documentCatalog(store, path, query);
    }
    if (parts.first == 'meters') return _meters(store, parts, query);
    if (path == '/tariffs/billing-periods') return OfflineBillingHistory.periods(store, query);
    if (path == '/activity-monitor') return _activity(store, query);
    if (path == '/receipts/stats' || path == '/receipts/batch-data') {
      return _receipts(store, path, query);
    }
    if (path == '/accounts/bulk-generate/candidates') {
      if (!await store.hasSavedLocations() &&
          await store.warmedAt('locations') == null &&
          await store.warmedAt('all') == null &&
          await store.warmedAt('accounts') == null) {
        return null;
      }
      final ready = await store.warmedAt('accounts') != null;
      final rows = await store.database.customSelect('''
        WITH counts AS (
          SELECT parent_id, count(*) AS n FROM cached_records
          WHERE collection='account' GROUP BY parent_id
        )
        SELECT h.backend_id AS id, h.name, h.boiler_house_id, b.name AS boiler_house_name,
               h.rooms AS apartments, h.cadastral_number,
               coalesce(c.n, ${ready ? '0' : 'h.accounts'}, 0) AS accounts_count
        FROM saved_locations h
        LEFT JOIN counts c ON c.parent_id=h.backend_id
        LEFT JOIN boiler_houses b ON b.backend_id=h.boiler_house_id
        WHERE h.backend_id>0 AND h.is_stub=0 AND (${store.houseOffBalanceSql})=0
          AND (h.boiler_house_id IS NOT NULL OR accounts_count>0)
        ORDER BY h.name COLLATE NOCASE, h.backend_id
      ''').get();
      final orphans = await store.database.customSelect(
        "SELECT count(*) AS n FROM cached_records WHERE collection='account' AND parent_id IS NULL",
      ).getSingle();
      return <String, dynamic>{
        'houses': [for (final row in rows) {...row.data, 'is_orphan': row.data['boiler_house_id'] == null}],
        'total': rows.length,
        'orphan_accounts': orphans.read<int>('n'),
      };
    }
    if (path == '/house-works/summary' ||
        (const {'house-works', 'work-plans', 'work-reports'}.contains(parts.first) &&
            parts.length == 3 &&
            parts[1] == 'templates' &&
            parts[2] == 'house-options')) {
      if (!await store.hasSavedLocations() &&
          await store.warmedAt('locations') == null &&
          await store.warmedAt('all') == null) {
        return null;
      }
      if (parts.last == 'house-options') {
        final houses = await store.activeHouseOptions(
          query: query['q'] ?? '',
          limit: (_int(query['limit']) ?? 30).clamp(1, 100),
        );
        return {'items': [for (final h in houses) {'id': h['id'], 'name': h['name']}]};
      }
      if (!await store.hasCollection(OfflineCollections.houseWork)) return null;
      final works = await store.getRecords(OfflineCollections.houseWork);
      final counts = <int, int>{};
      for (final r in works) {
        final id = _int(r['location_id']);
        if (id != null) counts[id] = (counts[id] ?? 0) + 1;
      }
      for (final r in works) {
        final id = _int(r['location_id']);
        if (id != null && r['_local_pending'] == true && r['items'] is List) {
          counts[id] = (r['items'] as List).length;
        }
      }
      final houses = await store.activeHouseOptions(ids: counts.keys);
      final items = [
        for (final h in houses)
          if ((counts[h['id']] ?? 0) > 0)
            {
              'location_id': h['id'],
              'name': h['name'],
              'works': counts[h['id']],
              'has_fias': '${h['fias_house_guid'] ?? ''}'.trim().isNotEmpty,
            },
      ];
      return {'houses': items.length, 'items': items};
    }
    if (path == '/gis/details/house-summary' && _int(query['location_id']) != null) {
      return _houseSummary(store, _int(query['location_id'])!, gis: true);
    }
    if (path == '/resident-dossiers/queue') return _dossierQueue(store, query);
    if (path == '/residents/pending-count') {
      if (!await store.hasCollection(OfflineCollections.resident)) return null;
      final rows = await store.getRecords(OfflineCollections.resident);
      final count = rows.where((r) => _residentMatches(r, 'PENDING')).length;
      return <String, dynamic>{'pending_count': count, 'count': count};
    }
    if (path == '/subsidies/stats') {
      if (!await store.hasCollection(OfflineCollections.subsidy)) return null;
      final rows = (await store.getRecords(
        OfflineCollections.subsidy,
      )).where((r) => _accept('/subsidies', r, query, search));
      final byStatus = <String, _Row>{};
      var total = 0.0;
      for (final r in rows) {
        final status = byStatus.putIfAbsent('${r['status']}', () => {'label': r['status_label'], 'count': 0});
        status['count']++;
        total += _num(r['amount_total']);
      }
      return <String, dynamic>{
        'total_count': rows.length,
        'total_amount': _money(total),
        'by_status': byStatus,
      };
    }
    if (path == '/heating-network/full') {
      if (!await store.hasCollection(OfflineCollections.networkNode) ||
          !await store.hasCollection(OfflineCollections.pipeSegment)) {
        return null;
      }
      final nodes = await store.getRecords(OfflineCollections.networkNode);
      final segments = await store.getRecords(OfflineCollections.pipeSegment);
      return <String, dynamic>{
        'nodes': nodes.where((r) => _accept(path, r, query, search)).toList(),
        'segments': segments.where((r) => _accept(path, r, query, search)).toList(),
      };
    }

    final id = parts.length >= 2 ? _int(parts[1]) : null;
    if (id != null && parts.length == 3) {
      switch ((parts.first, parts.last)) {
        case ('incidents', 'attachments'):
          final rows = await store.getRecords(OfflineCollections.incidentAttachment, parentId: id);
          if (rows.isEmpty &&
              id > 0 &&
              await store.warmedAt('incident_attachments') == null &&
              await store.warmedAt('incident_attachments:$id') == null) {
            return null;
          }
          _sort(rows, 'id', desc: false);
          return rows;
        case ('locations', 'computed-stats'):
          return _houseSummary(store, id);
        case ('accounts', 'dossier-360'):
          return _account360(store, id);
        case ('accounts', 'phones'):
          if (!await store.hasCollection(OfflineCollections.accountPhone)) {
            return null;
          }
          final rows = await store.getRecords(OfflineCollections.accountPhone, parentId: id);
          return <String, dynamic>{'account_id': id, ..._page(rows, query)};
        case ('payment-documents', 'operations'):
          final rows = await store.cashierOperations(docId: id);
          if (rows.isEmpty && !await store.hasCollection(OfflineCollections.cashierOperation)) {
            return null;
          }
          _sort(rows, 'created_at');
          final offset = _offset(query);
          final limit = _limit(query, 200);
          final ops = rows.skip(offset).take(limit).toList();
          return <String, dynamic>{
            'doc_id': id,
            'count': ops.length,
            'total': rows.length,
            'offset': offset,
            'limit': limit,
            'truncated': offset + ops.length < rows.length,
            'operations': ops,
          };
        case ('payment-documents', 'receipt-data'):
          // Не подменяем чек конкретной оплаты сводным документом.
          if (query.containsKey('tx_group_id') || query.containsKey('operation_id')) {
            return null;
          }
          final row = await store.getRecord(OfflineCollections.paymentDocument, '$id');
          if (row == null) return null;
          final data = await _receipts(store, path, query, document: row);
          return (data?['items'] as List?)?.firstOrNull;
      }
    }
    if (id != null && parts.length == 4 && parts.first == 'boiler-houses') {
      if (parts[2] == 'telemetry' && parts[3] == 'events') {
        if (!await store.hasCollection(OfflineCollections.telemetryEvent)) {
          return null;
        }
        final rows = await store.getRecords(OfflineCollections.telemetryEvent, parentId: id);
        _sort(rows, 'id');
        return _slice(rows.where((r) => _accept(path, r, query, search)).toList(), query);
      }
      if (parts[2] == 'maintenance' && parts[3] == 'overview') {
        if (!await store.hasCollection(OfflineCollections.maintenanceTask)) {
          return null;
        }
        final tasks = await store.getRecords(OfflineCollections.maintenanceTask, parentId: id);
        return <String, dynamic>{
          'boiler_house_id': id,
          'tasks': tasks,
          for (final status in ['overdue', 'due_soon', 'scheduled', 'completed'])
            '${status}_count': _count(tasks, 'status', status),
        };
      }
    }
    if (parts.length == 4 &&
        parts[0] == 'heating-network' &&
        parts[1] == 'segments' &&
        parts[3] == 'inspections' &&
        _int(parts[2]) != null) {
      if (!await store.hasCollection(OfflineCollections.pipeInspection)) {
        return null;
      }
      return store.getRecords(OfflineCollections.pipeInspection, parentId: _int(parts[2]));
    }
    if (id != null && parts.length == 2) {
      if (parts.first == 'accounts') {
        return store.getRecord(OfflineCollections.account, '$id');
      }
      if (parts.first == 'resident-dossiers') return _dossier(store, id);
      final collection = const {
        'work-plans': OfflineCollections.workPlan,
        'work-reports': OfflineCollections.workReport,
        'house-works': OfflineCollections.houseWork,
      }[parts.first];
      if (collection != null) {
        if (!await store.hasCollection(collection)) return null;
        final rows = await store.getRecords(collection, parentId: id);
        final selected = rows.where((r) => _accept(path, r, query, search)).toList();
        final local = selected.where((r) => r['items'] is List && r['_local_pending'] == true).firstOrNull;
        if (local != null) return local;
        _sort(selected, 'updated_at');
        return <String, dynamic>{
          'location_id': id,
          'items': selected,
          'updated_at': selected.firstOrNull?['updated_at'],
        };
      }
    }
    if (parts.length == 3 && _int(parts[2]) != null) {
      final parent = _int(parts[2])!;
      switch ((parts[0], parts[1])) {
        case ('house-documents', 'by-location'):
          if (!await store.hasCollection(OfflineCollections.houseDocument)) {
            return null;
          }
          return store.getRecords(OfflineCollections.houseDocument, parentId: parent);
        case ('extra-services', 'accounts'):
          if (!await store.hasCollection(OfflineCollections.accountExtraService)) {
            return null;
          }
          final rows = await store.getRecords(OfflineCollections.accountExtraService, parentId: parent);
          return <String, dynamic>{
            'account_id': parent,
            'items': [
              for (final r in rows) <String, dynamic>{...r, 'id': r['service_id'] ?? r['id']},
            ],
          };
        case ('legal-cases', 'account'):
          if (!await store.hasCollection(OfflineCollections.legalCase)) {
            return null;
          }
          final cases = await store.getRecords(OfflineCollections.legalCase, parentId: parent);
          if (cases.isNotEmpty) return cases.first;
          final account = await store.getRecord(OfflineCollections.account, '$parent');
          if (account == null) return null;
          return <String, dynamic>{
            'account_id': parent,
            'account_number': account['account_number'],
            'stage': 'none',
            'fio': account['fio'],
            'address': account['address'],
            'events': [],
          };
      }
    }
    if (parts.length >= 2 && _int(parts.last) != null) {
      final collection = _routes[path.substring(0, path.lastIndexOf('/'))];
      if (collection != null) return store.getRecord(collection, parts.last);
    }
    final collection = _routes[path];
    if (collection == null || !await store.hasCollection(collection)) {
      return null;
    }
    final all = collection == OfflineCollections.gisParam
        ? await _gisParams(store)
        : await store.getRecords(
            collection,
            parentId: path.startsWith('/gis/details/pd/') ? _int(query['payment_document_id']) : null,
          );
    final rows = all.where((r) => _accept(path, r, query, search)).toList();
    if (path == '/action-logs') {
      // В кэше могут одновременно быть даты с Z и разными смещениями.
      final instants = {
        for (final row in rows) row: ActionLogEntry.parseTimestamp(row['timestamp'])?.microsecondsSinceEpoch,
      };
      rows.sort((a, b) {
        final byTime = (instants[b] ?? -1).compareTo(instants[a] ?? -1);
        return byTime == 0 ? _compare(b['id'], a['id']) : byTime;
      });
      return _slice(rows, query);
    }
    final sortBy = switch (path) {
      '/subsidies' => 'period_start',
      '/tariffs' => 'effective_from',
      '/extra-services' => 'name',
      '/gis/executors' => 'is_default',
      _ => 'id',
    };
    _sort(rows, sortBy, desc: path != '/extra-services' && !path.startsWith('/gis/details/'));
    if (path == '/announcements') {
      final tab = query['tab'] ?? 'active';
      final filtered = tab == 'all' ? rows : rows.where((r) => r['status'] == tab).toList();
      return <String, dynamic>{
        ..._page(filtered, query),
        'counts': {
          for (final status in ['active', 'scheduled', 'expired']) status: _count(all, 'status', status),
        },
      };
    }
    if (path == '/legal-cases') {
      return <String, dynamic>{
        ..._page(rows, query),
        'counts': {
          'total': rows.length,
          'in_work': rows.where((r) => r['stage'] != 'none' && r['is_recovered'] != true).length,
          'active_court_decision': _count(rows, 'is_active_court_decision', true),
          'recovered_total': _count(rows, 'is_recovered', true),
          for (final stage in ['pretrial_sent', 'pretrial_delivered', 'court_filed', 'court_decision'])
            stage: _count(rows, 'stage', stage),
        },
      };
    }
    if (path == '/telemetry/events') {
      return <String, dynamic>{
        ..._page(rows, query),
        'active_count': _count(rows, 'status', 'active'),
        'escalated_count': rows.where((r) => r['escalated_at'] != null).length,
        for (final level in ['warning', 'alarm', 'critical'])
          '${level}_count': _count(rows, 'severity', level),
      };
    }
    return _pages.contains(path) ? _page(rows, query) : _slice(rows, query);
  }

  /// На первом открытии карточки сводка собирается из листа ГИС. Для
  /// ранее открытого документа оставляем более свежий серверный ответ.
  static Future<void> applyPenalties(
    OfflineCacheStore store,
    int docId,
    Map<String, dynamic> details, {
    DateTime? savedAt,
  }) async {
    final rows = await store.getRecords('gis_pd_penalty', parentId: docId);
    final snapshot = await store.warmedAt('gis_pd_penalties');
    final refreshed = await store.warmedAt('gis_pd_penalties:$docId');
    if (rows.isEmpty && snapshot == null && refreshed == null) return;
    if (savedAt != null &&
        !(snapshot?.isAfter(savedAt) ?? false) &&
        !(refreshed?.isAfter(savedAt) ?? false) &&
        !rows.any((r) => r['_local_pending'] == true)) {
      return;
    }
    _sort(rows, 'id', desc: false);
    details['penalties_summary'] = <String, dynamic>{
      'count': rows.length,
      'total': rows.fold<int>(0, (sum, r) => sum + (_num(r['amount']) * 100).round()) / 100,
      'items': [
        for (final r in rows)
          <String, dynamic>{
            'id': r['id'],
            'kind': r['kind'],
            'reason': r['reason'],
            'amount': _money(_num(r['amount'])),
          },
      ],
    };
  }

  /// Обновление открытых онлайн разделов поверх снимка. Отдельная страница
  /// не заменяет всю коллекцию и не даёт ей метку полной загрузки.
  static Future<void> absorb(
    OfflineCacheStore store,
    String path,
    Map<String, String> query,
    Object? data,
  ) async {
    final attachment = RegExp(r'^/incidents/(-?\d+)/attachments$').firstMatch(path);
    if (attachment != null && data is List) {
      final id = int.parse(attachment[1]!);
      await store.replaceRecords(OfflineCollections.incidentAttachment, [
        for (final item in data.whereType<_Row>())
          if (item['id'] is int) OfflineRecord('${item['id']}', {...item, 'incident_id': id}, parentId: id),
      ], parentId: id);
      await store.markWarmed('incident_attachments:$id');
      return;
    }
    final pdCollection = _routes[path];
    final doc = _int(query['payment_document_id']);
    if (path.startsWith('/gis/details/pd/') && pdCollection != null && doc != null && data is List) {
      await store.replaceRecords(pdCollection, [
        for (final row in data.whereType<_Row>())
          if (row['id'] is int)
            OfflineRecord('${row['id']}', {...row, 'payment_document_id': doc}, parentId: doc),
      ], parentId: doc);
      if (pdCollection == 'gis_pd_penalty') await store.markWarmed('gis_pd_penalties:$doc');
      return;
    }
    final operation = RegExp(r'^/payment-documents/(\d+)/operations$').firstMatch(path);
    final values = RegExp(r'^/meters/(\d+)/values$').firstMatch(path);
    final collection = operation != null
        ? OfflineCollections.cashierOperation
        : values != null
        ? OfflineCollections.meterValue
        : _routes[path];
    if (collection == null || path == '/tariffs' || path == '/extra-services') {
      return;
    }
    final items = data is Map ? data[operation == null ? 'items' : 'operations'] : data;
    if (items is! List || items.isEmpty) return;
    final dirty = await store.pendingMutationIds(collection);
    final records = <OfflineRecord>[];
    for (final item in items.whereType<_Row>()) {
      final row = <String, dynamic>{
        ...item,
        if (operation != null) 'payment_document_id': _int(operation[1]),
        if (values != null) 'meter_id': _int(values[1]),
      };
      final id = _int(collection == OfflineCollections.legalCase ? row['account_id'] : row['id']);
      if (id == null || dirty.contains(id)) continue;
      // В GET операций конкретного ПД отсутствуют данные о доме и ЛС.
      // Не теряем связь с отчётами при повторном открытии карточки.
      if (operation != null) {
        final existing = await store.getRecord(collection, '$id');
        if (existing != null) {
          for (final entry in existing.entries) {
            row.putIfAbsent(entry.key, () => entry.value);
          }
        }
      }
      records.add(OfflineRecord('$id', row, parentId: OfflineCacheStore.parentFor(collection, row)));
    }
    await store.putRecords(collection, records);
  }

  /// Фильтруем по текущему дому до подсчёта и разбивки на страницы. При
  /// открытии конкретного дома по-прежнему доступны старые долги.
  static Future<List<Map<String, dynamic>>> accountsInScope(
    OfflineCacheStore store,
    Map<String, String> q, {
    bool page = false,
  }) async {
    final location = _int(q['location_id']);
    final balance = q['off_balance'] ?? (location == null ? 'exclude' : 'all');
    final term = (q['search'] ?? q['q'] ?? '').trim();
    final search = OfflineCacheStore.addressSearchSql(
      term,
      address: "coalesce(h.name, json_extract(a.body, '\$.location_name'), '') || ', ' "
          "|| coalesce(json_extract(a.body, '\$.address_with_apt'), json_extract(a.body, '\$.address'), '')",
      extra: const [
        r"json_extract(a.body, '$.fio')",
        r"json_extract(a.body, '$.address')",
      ],
      identifiers: const [
        r"json_extract(a.body, '$.account_number')",
        r"json_extract(a.body, '$.jku_identifier')",
        r"json_extract(a.body, '$.gis_els')",
        r"json_extract(a.body, '$.gis_premises_number')",
        r"json_extract(a.body, '$.gis_premise_unique_number')",
        r"json_extract(a.body, '$.phone')",
      ],
      identifierMinLength: 1,
    );
    final rows = await store.database.customSelect('''
      SELECT a.body, h.name AS location_name,
             coalesce((${store.houseOffBalanceSql}),json_extract(a.body,'\$.is_off_balance'),0) AS off
      FROM cached_records a
      LEFT JOIN saved_locations h ON h.is_stub=0 AND
        h.backend_id=coalesce(a.parent_id,json_extract(a.body,'\$.location_id'))
      WHERE a.collection='account' AND json_valid(a.body)
        ${location == null ? '' : 'AND a.parent_id=?'}
        ${balance == 'all' ? '' : 'AND off = ${balance == 'only' ? 1 : 0}'}
        AND ${search.whereClause}
      ORDER BY ${search.orderBy}, cast(a.record_id AS INTEGER)
      ${page ? 'LIMIT ? OFFSET ?' : ''}
    ''', variables: [
      if (location != null) Variable.withInt(location),
      ...search.whereArgs, ...search.orderArgs,
      if (page) ...[Variable.withInt(_limit(q)), Variable.withInt(_offset(q))],
    ]).get();
    return [
      for (final row in rows)
        if (jsonDecode(row.read<String>('body')) case final _Row account)
          <String, dynamic>{
            ...account,
            if (term.isNotEmpty && row.data['location_name'] != null)
              'location_name': row.data['location_name'],
            'is_off_balance': row.data['off'] == 1,
          },
    ];
  }

  static String _docVisibility(OfflineCacheStore store, _Query q, {bool scoped = false}) {
    final balance = q['off_balance'] ?? (!scoped ? 'exclude' : 'all');
    final filters = <String>[
      "d.collection = 'payment_document'",
      if (q['include_backfill'] != 'true')
        "coalesce(json_extract(d.body,'\$.import_source'),'') NOT GLOB 'debt_backfill_*'",
      if (balance != 'all') "${store.documentOffBalanceSql} = ${balance == 'only' ? 1 : 0}",
    ];
    return filters.join(' AND ');
  }

  static Future<Object> _documentCatalog(OfflineCacheStore store, String path, _Query q) async {
    final source =
        '''
      ${OfflineCacheStore.documentSourceSql}
      WHERE ${_docVisibility(store, q)}
    ''';
    if (path.endsWith('/periods')) {
      final rows = await store.database.customSelect('''
        SELECT DISTINCT json_extract(d.body, '\$.period_date') AS period
        $source AND period IS NOT NULL ORDER BY period DESC
      ''').get();
      return [for (final r in rows) r.read<String>('period')];
    }
    final kind = OfflineCacheStore.houseKindCondition(q['gis_house_kind']);
    final search = OfflineCacheStore.addressSearchSql(q['q'] ?? '', address: 'name');
    final kindsOnly = q['house_kinds_only'] == 'true';
    if (kindsOnly && (q['q'] ?? '').trim().isEmpty) {
      return store.distinctHouseKinds(
        '$source AND ${OfflineCacheStore.documentLocationSql} IS NOT NULL AND ${kind.sql}', kind.args,
      );
    }
    final scope = '''
      FROM (SELECT ${OfflineCacheStore.documentLocationSql} AS loc,
             max(coalesce(h.name, json_extract(d.body,'\$.location_name'), json_extract(a.body,'\$.location_name'))) AS name,
             max(h.gis_house_kind) AS gis_house_kind, count(*) AS docs_count
      $source AND loc IS NOT NULL AND ${kind.sql} GROUP BY loc) h
      WHERE ${search.whereClause}
    ''';
    final args = [...kind.args, ...search.whereArgs];
    if (kindsOnly) return store.distinctHouseKinds(scope, args);
    final rows = await store.database.customSelect('''
      SELECT * $scope
      ORDER BY ${search.orderBy}, name COLLATE NOCASE, loc LIMIT ? OFFSET ?
    ''', variables: [
      ...args, ...search.orderArgs,
      Variable.withInt(_limit(q)), Variable.withInt(_offset(q)),
    ]).get();
    final result = [
      for (final r in rows)
        <String, dynamic>{
          'id': r.data['loc'],
          'name': r.data['name'] ?? 'Дом №${r.data['loc']}',
          'docs_count': r.data['docs_count'],
          'gis_house_kind': r.data['gis_house_kind'],
        },
    ];
    return result;
  }

  // Отбор документов выполняется в SQLite, чтобы при первом открытии ПД
  // на слабом устройстве не декодировать в Dart все годы сразу.
  static Future<List<Map<String, dynamic>>> paymentDocuments(
    OfflineCacheStore store,
    Map<String, String> q,
  ) async {
    final account = _int(q['account_id']);
    final location = _int(q['location_id']);
    final period = (q['period_date'] ?? q['period'] ?? '').trim();
    final from = period.isEmpty ? q['period_from'] : null;
    final to = period.isEmpty ? q['period_to'] : null;
    final boiler = _int(q['boiler_house_id']);
    final latest = period.isEmpty && from == null && to == null && q['latest_only'] != 'false';
    final filters = <String>[
      _docVisibility(store, q, scoped: location != null || account != null),
      if (account != null) 'd.parent_id = ?',
      if (location != null) "${OfflineCacheStore.documentLocationSql} = ?",
      if (period.isNotEmpty) "substr(json_extract(d.body,'\$.period_date'),1,7) = ?",
      if (from != null) "substr(json_extract(d.body,'\$.period_date'),1,7) >= substr(?,1,7)",
      if (to != null) "substr(json_extract(d.body,'\$.period_date'),1,7) <= substr(?,1,7)",
      if (boiler != null) "coalesce(h.boiler_house_id,json_extract(d.body,'\$.boiler_house_id')) = ?",
    ];
    final selected =
        '''
      SELECT d.rowid AS row_key
          ${latest ? ", row_number() OVER (PARTITION BY coalesce(d.parent_id,d.record_id) ORDER BY json_extract(d.body,'\$.period_date') DESC, CAST(d.record_id AS INT) DESC) AS rn" : ""}
      ${OfflineCacheStore.documentSourceSql}
      WHERE ${filters.join(' AND ')}
    ''';
    final rows = await store.database
        .customSelect(
          '''
      SELECT body FROM cached_records
      WHERE rowid IN (SELECT row_key FROM ($selected) ${latest ? 'WHERE rn = 1' : ''})
    ''',
          variables: [
            if (account != null) Variable.withInt(account),
            if (location != null) Variable.withInt(location),
            if (period.isNotEmpty) Variable.withString(period.length >= 7 ? period.substring(0, 7) : period),
            if (from != null) Variable.withString(from),
            if (to != null) Variable.withString(to),
            if (boiler != null) Variable.withInt(boiler),
          ],
        )
        .get();
    final docs = [for (final row in rows) jsonDecode(row.read<String>('body')) as _Row];
    if (q['has_court_decision'] == 'true') {
      docs.removeWhere(
        (row) =>
            row['has_court_decision'] != true &&
            !(row['legal_case'] is Map && row['legal_case']['is_active_court_decision'] == true),
      );
    }
    return docs;
  }

  // PUT заменяет целую группу, включая снятые в форме значения.
  // Группы с более поздним отрицательным id перекрывают предыдущие.
  static Future<List<_Row>> _gisParams(OfflineCacheStore store) async {
    final rows = await store.getRecords(OfflineCollections.gisParam);
    final pending = rows.where((r) => r['_local_pending'] == true && r['params'] is List).toList();
    if (pending.isEmpty) return rows;
    _sort(pending, 'id');
    for (final group in pending) {
      rows.removeWhere(
        (r) =>
            r['owner_id'] == group['owner_id'] &&
            r['owner_type'] == group['owner_type'] &&
            r['group_key'] == group['group_key'],
      );
      for (final param in (group['params'] as List).whereType<_Row>()) {
        rows.add({...group, ...param}..remove('params'));
      }
    }
    return rows;
  }

  static Future<_Row?> _houseSummary(OfflineCacheStore store, int id, {bool gis = false}) async {
    if (!await store.hasCollection(OfflineCollections.gisEntrance)) return null;
    final entrances = await store.getRecords(OfflineCollections.gisEntrance, parentId: id);
    if (gis) {
      final lifts = await store.getRecords(OfflineCollections.gisLift, parentId: id);
      final groups = <String, int>{};
      for (final param in await _gisParams(store)) {
        if (param['owner_id'] != id || param['owner_type'] != 'house') continue;
        groups.update('${param['group_key']}', (n) => n + 1, ifAbsent: () => 1);
      }
      return {
        'location_id': id,
        'entrances': entrances.length,
        'lifts': lifts.length,
        'lifts_without_entrance': lifts.where((r) => r['entrance_id'] == null).length,
        'groups': [
          for (final entry in groups.entries)
            <String, dynamic>{'group_key': entry.key, 'filled': entry.value},
        ],
      };
    }
    if (!await store.hasCollection(OfflineCollections.account)) return null;
    final accounts = await store.getRecords(OfflineCollections.account, parentId: id);
    final location = await store.locationResponse(const {}, id: id);
    final nonliving = accounts.where((r) => r['gis_premises_type'] == 'Нежилое помещение');
    final area = nonliving.fold(0.0, (sum, r) => sum + _num(r['area']));
    return {
      'entrances': entrances.length,
      'entrances_in_card': location?['entrances_count'],
      'living_count': accounts.length - nonliving.length,
      'nonliving_count': nonliving.length,
      'living_area': _money(accounts.fold(0.0, (sum, r) => sum + _num(r['area'])) - area),
      'nonliving_area': _money(area),
    };
  }

  static Future<_Row?> _dossier(OfflineCacheStore store, int accountId) async {
    if (!await store.hasCollection(OfflineCollections.residentProfile)) {
      return null;
    }
    final account = await store.getRecord(OfflineCollections.account, '$accountId');
    if (account == null) return null;
    final profiles = await store.getRecords(OfflineCollections.residentProfile, parentId: accountId);
    final documents = await store.getRecords(OfflineCollections.residentDocument, parentId: accountId);
    return {
      'account': account,
      'profile': <String, dynamic>{
        'account_id': accountId,
        'exists': profiles.isNotEmpty,
        ...?profiles.firstOrNull,
      },
      'documents': documents,
      'unverified_warning': profiles.firstOrNull?['review_status'] != 'verified',
    };
  }

  static Future<_Row?> _dossierQueue(OfflineCacheStore store, _Query q) async {
    if (!await store.hasCollection(OfflineCollections.residentProfile)) {
      return null;
    }
    final accounts = {for (final a in await store.getRecords(OfflineCollections.account)) a['id']: a};
    final profiles = {
      for (final p in await store.getRecords(OfflineCollections.residentProfile)) p['account_id']: p,
    };
    final docs = <int, List<_Row>>{};
    for (final doc in await store.getRecords(OfflineCollections.residentDocument)) {
      final id = _int(doc['account_id']);
      if (id != null) (docs[id] ??= []).add(doc);
    }
    final search = _search(q);
    var pendingProfiles = 0, pendingDocuments = 0, pending = 0;
    final items = <_Row>[];
    for (final id in {...profiles.keys, ...docs.keys}) {
      if (id is! int) continue;
      final profile = profiles[id];
      final status = profile?['review_status'] ?? 'draft';
      final documents = docs[id] ?? [];
      final waiting = _count(documents, 'status', 'pending');
      final isPending = status == 'pending_review' || waiting > 0;
      if (isPending) pending++;
      if (status == 'pending_review') pendingProfiles++;
      if (waiting > 0) pendingDocuments++;
      final filter = q['status'] ?? 'pending';
      if (filter == 'pending' ? !isPending : filter != 'all' && status != filter) {
        continue;
      }
      final item = <String, dynamic>{
        ...?accounts[id],
        'account_id': id,
        'review_status': status,
        'docs_count': documents.length,
        'pending_docs_count': waiting,
        'pd_consent_accepted': profile?['pd_consent_accepted'],
        'updated_by_resident_at': profile?['updated_by_resident_at'],
      };
      if (_matches(item, search)) items.add(item);
    }
    _sort(items, 'updated_by_resident_at');
    return {
      ..._page(items, q),
      'counts': {
        'pending_profiles': pendingProfiles,
        'pending_documents_accounts': pendingDocuments,
        'total_pending_accounts': pending,
      },
    };
  }

  static Future<_Row?> _account360(OfflineCacheStore store, int id) async {
    final account = await store.getRecord(OfflineCollections.account, '$id');
    if (account == null) return null;
    final docs = await paymentDocuments(store, {'account_id': '$id', 'latest_only': 'false'});
    _sort(docs, 'period_date');
    final months = docs.take(12).toList();
    final charged = months.fold(0.0, (sum, d) => sum + _num(d['total_charged']));
    final paid = months.fold(0.0, (sum, d) => sum + _num(d['total_paid']));
    final debt = _num(months.firstOrNull?['total_debt_end']);
    final profile = await store.getRecord(OfflineCollections.residentProfile, '$id');
    final payments = await store.getRecords(
      OfflineCollections.cashierOperation,
      parentIds: docs.map((d) => _int(d['id'])).whereType<int>(),
    );
    payments.removeWhere((r) => r['operation_type'] != 'payment' || r['is_undone'] == true);
    _sort(payments, 'payment_date');
    return {
      'account': <String, dynamic>{
        ...account,
        'extra_phones': await store.getRecords(OfflineCollections.accountPhone, parentId: id),
      },
      'resident_profile': profile,
      'payment_discipline': <String, dynamic>{
        'status_label': months.isEmpty
            ? 'Нет данных'
            : debt > 0.01
            ? 'Есть задолженность'
            : 'Без задолженности',
        'current_debt': debt,
        'latest_period': months.firstOrNull?['period_date'],
        'total_charged_12m': _money(charged),
        'total_paid_12m': _money(paid),
        'collection_rate_12m': charged > 0 ? paid * 100 / charged : 0,
        'months_analyzed': months.length,
        'months_with_payment_12m': months.where((d) => _num(d['total_paid']) > 0.01).length,
        'consecutive_unpaid_months': months
            .takeWhile((d) => _num(d['total_paid']) <= 0.01 && _num(d['total_debt_end']) > 0.01)
            .length,
        'last_payment_date': payments.firstOrNull?['payment_date'],
        'last_payment_amount': payments.firstOrNull?['amount'],
        'recent_payments': [
          for (final op in payments.take(20)) <String, dynamic>{...op, 'date': op['payment_date']},
        ],
        'monthly_history': [
          for (final d in months)
            <String, dynamic>{
              'id': d['id'],
              'period_date': d['period_date'],
              'period_label': d['period_date'],
              for (final key in ['charged', 'paid', 'recalc', 'debt_start', 'debt_end'])
                key: _num(d['total_$key']),
            },
        ],
      },
      'benefits': await store.getRecords(OfflineCollections.benefit, parentId: id),
      'subsidies': await store.getRecords(OfflineCollections.subsidy, parentId: id),
      'legal_case': await store.getRecord(OfflineCollections.legalCase, '$id'),
      'meters': (await store.getRecords(
        OfflineCollections.meter,
        parentId: _int(account['location_id']),
      )).where((m) => _matchesAccount(m, '$id')).toList(),
    };
  }

  static Future<Object?> _meters(OfflineCacheStore store, List<String> parts, _Query q) async {
    final search = _search(q);
    final op = parts.length > 1 ? parts[1] : '';
    final id = _int(op);
    if (id != null && parts.length == 3 && parts[2] == 'values') {
      if (!await store.hasCollection(OfflineCollections.meterValue)) {
        return null;
      }
      final values = await store.getRecords(OfflineCollections.meterValue, parentId: id);
      values.removeWhere(
        (v) =>
            q['include_inactive'] != 'true' && (v['status'] ?? 'active') != 'active' ||
            !_accept('/meters/values', v, q, search),
      );
      _sort(values, 'period');
      return _slice(values, q);
    }
    if (id != null && parts.length == 2) {
      return store.getRecord(OfflineCollections.meter, '$id');
    }
    if (!const {
      '',
      'verification-due',
      'stats',
      'by-account',
      'bulk-sheet',
      'balance',
      'house-balance',
    }.contains(op)) {
      return null;
    }
    if (!await store.hasCollection(OfflineCollections.meter)) return null;
    final meters = await store.getRecords(OfflineCollections.meter, parentId: _int(q['location_id']));
    bool isOdpu(_Row meter) => meter['meter_kind'] == 'collective';
    bool needsGis(_Row meter) =>
        meter['gis_archive_pending'] == true || const {'dirty', 'error'}.contains(meter['gis_sync_status']);
    final active = meters.where((m) => (m['status'] ?? 'active') == 'active').toList();
    if (op == 'stats') {
      return <String, dynamic>{
        'total': meters.length,
        'active': active.length,
        'archived': _count(meters, 'status', 'archived'),
        'ipu_active': active.where((m) => !isOdpu(m)).length,
        'odpu_active': active.where(isOdpu).length,
        for (final status in ['ok', 'expired', 'expiring', 'unknown'])
          'verification_$status': _count(active, 'verification_status', status),
        'verification_due': active
            .where((m) => const {'expired', 'expiring'}.contains(m['verification_status']))
            .length,
        'without_gis_number': active.where((m) => m['has_gis_number'] != true).length,
        'gis_error': _count(meters, 'gis_sync_status', 'error'),
        'gis_dirty': _count(meters, 'gis_sync_status', 'dirty'),
        'gis_archive_pending': _count(meters, 'gis_archive_pending', true),
        'gis_needs_action': meters.where(needsGis).length,
      };
    }
    if (op == 'by-account' && parts.length == 3) {
      final account = await store.getRecord(OfflineCollections.account, parts[2]);
      final rows = (q['include_archived'] == 'true' ? meters : active)
          .where((m) => _matchesAccount(m, parts[2]))
          .toList();
      return <String, dynamic>{
        ..._page(rows, q),
        'account_id': _int(parts[2]),
        'account_number': account?['account_number'],
        'location_id': account?['location_id'],
        'expiring_count': _count(rows, 'verification_status', 'expiring'),
        'expired_count': _count(rows, 'verification_status', 'expired'),
      };
    }
    if (const {'bulk-sheet', 'balance', 'house-balance'}.contains(op)) {
      if (!await store.hasCollection(OfflineCollections.meterValue)) {
        return null;
      }
      return _meterSheet(store, active, q);
    }
    final rows = meters.where((m) {
      if (!_accept('/meters', {...m, 'gis_needs_action': needsGis(m)}, q, search)) {
        return false;
      }
      if (q['scope'] == 'ipu' && isOdpu(m) || q['scope'] == 'odpu' && !isOdpu(m)) {
        return false;
      }
      if (q['resource'] != null &&
          !(m['resources'] as List? ?? []).whereType<Map>().any((r) => r['resource'] == q['resource'])) {
        return false;
      }
      final verification = m['verification_status'];
      if (op == 'verification-due') {
        if (m['status'] != 'active') return false;
        if (verification == 'expired') return q['include_expired'] != 'false';
        if (q['days_ahead'] != null && m['days_until_verification'] != null) {
          return _num(m['days_until_verification']) <= _num(q['days_ahead']);
        }
        return verification == 'expiring';
      }
      if (q['verification'] == 'due') {
        return const {'expired', 'expiring'}.contains(verification);
      }
      return q['verification'] == null || q['verification'] == verification;
    }).toList();
    _sort(rows, q['sort_by'] ?? 'id', desc: q['sort_dir'] != 'asc');
    return _page(rows, q);
  }

  static Future<_Row> _meterSheet(OfflineCacheStore store, List<_Row> meters, _Query q) async {
    final period = q['period'] ?? '';
    final scope = q['scope'] ?? 'ipu';
    final values = await store.getRecords(
      OfflineCollections.meterValue,
      parentIds: meters.map((m) => _int(m['id'])).whereType<int>(),
    );
    const priority = {'base': 0, 'verification': 1, 'current': 2, 'control': 3};
    values.removeWhere((v) => (v['status'] ?? 'active') != 'active' || _compare(v['period'], period) > 0);
    values.sort((a, b) {
      for (final result in [
        _compare(b['period'], a['period']),
        _compare(priority[b['reading_type']], priority[a['reading_type']]),
        _compare(b['reading_date'], a['reading_date']),
        _compare(b['id'], a['id']),
      ]) {
        if (result != 0) return result;
      }
      return 0;
    });
    final previous = <int, _Row>{}, current = <int, _Row>{};
    for (final value in values) {
      final id = _int(value['meter_resource_id']);
      if (id == null) continue;
      if (value['period'] == period && value['reading_type'] != 'base') {
        current.putIfAbsent(id, () => value);
      } else if (value['period'] != period) {
        previous.putIfAbsent(id, () => value);
      }
    }
    for (final value in values) {
      final id = _int(value['meter_resource_id']);
      if (id != null && value['period'] == period && value['reading_type'] == 'base') {
        previous.putIfAbsent(id, () => value);
      }
    }
    final rows = <_Row>[];
    final buckets = <String, _Row>{};
    for (final m in meters) {
      final type = m['meter_kind'] == 'collective' ? 'odpu' : 'ipu';
      final accounts = (m['accounts'] as List? ?? []).whereType<_Row>();
      final account = accounts.where((a) => a['is_primary'] == true).firstOrNull ?? accounts.firstOrNull;
      for (final r in (m['resources'] as List? ?? []).whereType<_Row>()) {
        final key = '${r['resource']}';
        final value = current[r['id']];
        final bucket = buckets.putIfAbsent(
          key,
          () => {
            'resource': key,
            'resource_label': r['resource_label'],
            'ipu_count': 0,
            'ipu_with_reading': 0,
            'ipu_delta': 0.0,
            'odpu_count': 0,
            'odpu_with_reading': 0,
            'odpu_delta': 0.0,
          },
        );
        bucket['${type}_count']++;
        if (value != null) {
          bucket['${type}_with_reading']++;
          final divisor = key == 'heat'
              ? const {
                      'A056': 4.1868,
                      'A058': 4186.8,
                      '271': 4186800000.0,
                      '245': 1163.0,
                      '246': 1.163,
                    }['${r['unit_code']}'] ??
                    1.0
              : r['unit_code'] == '112'
              ? 1000.0
              : 1.0;
          final delta =
              (_num(value['delta_t1']) + _num(value['delta_t2']) + _num(value['delta_t3'])) / divisor;
          bucket['${type}_delta'] += delta;
        }
        if (scope != 'all' && type != scope) continue;
        rows.add({
          ...m,
          ...?account,
          ...r,
          'meter_id': m['id'],
          'meter_resource_id': r['id'],
          'tariff_count': key == 'electricity' ? m['tariff_count'] : 1,
          'previous': previous[r['id']],
          'current': value,
        });
      }
    }
    for (final b in buckets.values) {
      b['ipu_missing'] = b['ipu_count'] - b['ipu_with_reading'];
      if (b['odpu_with_reading'] == 0) {
        b['odpu_delta'] = null;
      } else {
        b['diff'] = b['odpu_delta'] - b['ipu_delta'];
        if (b['odpu_delta'] > 0) {
          b['diff_pct'] = _money(b['diff'] * 100 / b['odpu_delta']);
        }
      }
    }
    rows.sort(
      (a, b) =>
          '${a['apartment'] ?? ''}'.padLeft(8, '0').compareTo('${b['apartment'] ?? ''}'.padLeft(8, '0')),
    );
    return {
      'location_id': _int(q['location_id']),
      'location_name': meters.firstOrNull?['location_name'],
      'period': period,
      'scope': scope,
      'rows_count': rows.length,
      'rows': rows,
      'balance': buckets.values.toList(),
      'resources': buckets.values.toList(),
    };
  }

  static Future<_Row?> _receipts(OfflineCacheStore store, String path, _Query q, {_Row? document}) async {
    if (document == null && await store.warmedAt('payment_documents_full') == null) return null;
    final query = <String, String>{...q, 'include_backfill': 'true'};
    final byId = <int, _Row>{};
    final stats = path == '/receipts/stats';
    if (document != null) {
      final id = _int(document['account_id']);
      if (id != null) {
        final account = await store.getRecord(OfflineCollections.account, '$id');
        if (account != null) byId[id] = account;
      }
    } else if (q['account_id'] case final String target) {
      // Приоритет у ЛС: его номер может совпасть с внутренним ID другого счёта.
      final row = await store.database.customSelect(
        r"""SELECT body FROM cached_records WHERE collection='account'
            AND (json_extract(body,'$.account_number')=? OR record_id=?)
            ORDER BY (json_extract(body,'$.account_number')=?) DESC LIMIT 1""",
        variables: List.filled(3, Variable.withString(target)),
      ).getSingleOrNull();
      if (row == null) return null;
      final account = jsonDecode(row.read<String>('body')) as _Row;
      final id = _int(account['id']);
      if (id == null) return null;
      byId[id] = account;
      query['account_id'] = '$id';
    } else if (!stats) {
      final location = _int(q['location_id']);
      if (location == null) return null;
      for (final account in await store.getRecords(OfflineCollections.account, parentId: location)) {
        final id = _int(account['id']);
        if (id != null) byId[id] = account;
      }
    }
    final pending = <int, List<OfflineOutboxDb>>{};
    for (final op in await store.pendingCashierOperations()) {
      (pending[op.docId!] ??= []).add(op);
    }
    final docs = document == null ? await paymentDocuments(store, query) : [document];
    for (final doc in docs) {
      if (stats && !pending.containsKey(doc['id']) && doc['total_debt_end'] != null) continue;
      final account = byId[doc['account_id']];
      for (final field in ['account_number', 'fio', 'address', 'area']) {
        if (account?[field] != null) doc[field] = account![field];
      }
      doc['account_qr_invite_token'] ??= account?['qr_invite_token'];
      final ops = pending[doc['id']];
      final details = CashierDocumentDetails.fromJson(
        OfflineResolver.buildFallbackDocDetails(doc),
      ).withPendingOutbox(ops ?? []);
      final totals = details.totals;
      doc.addAll({
        'is_offline_pending': ops != null,
        'total_debt_start': totals.debtStart,
        'total_debt_end': totals.debtEnd,
        'total_charged': totals.charged,
        'total_paid': totals.paid,
        'total_recalc': totals.recalc,
        'services': [
          for (final r in details.services)
            if (!r.isAllZero || details.receiptBreakdown(r) != null)
              {
                'key': r.key,
                'label': r.label,
                'breakdown': ?details.receiptBreakdown(r),
                'is_extra': r.isExtra,
                'debt_start': r.debtStart,
                'charged': r.charged,
                'paid': r.paid,
                'recalc': r.recalc,
                'debt_end': r.debtEnd,
              },
        ],
      });
    }
    final debtors = docs.where((r) => _num(r['total_debt_end']) >= 0.005).toList();
    if (path == '/receipts/stats') {
      return {
        'total_accounts': docs.length,
        'with_debt': debtors.length,
        'without_debt': docs.length - debtors.length,
        'total_debt': _money(debtors.fold(0.0, (sum, r) => sum + _num(r['total_debt_end']))),
      };
    }
    final org = q['org_id'] == null
        ? await store.getDefaultOrgRequisites()
        : await store.getRecord(OfflineCollections.orgRequisites, q['org_id']!);
    final byDoc = <int, List<_Row>>{}, byAccount = <int, List<_Row>>{};
    final docIds = docs.map((d) => d['id']).whereType<int>().toSet();
    final accountIds = docs.map((d) => d['account_id']).whereType<int>().toSet();
    for (final r in await store.getRecords(
      'gis_pd_penalty',
      parentIds: docIds.length <= 500 ? docIds : null,
    )) {
      if (r['payment_document_id'] is int) {
        (byDoc[r['payment_document_id']] ??= []).add(r);
      }
    }
    for (final r in await store.getRecords(
      OfflineCollections.subsidy,
      parentIds: accountIds.length <= 500 ? accountIds : null,
    )) {
      if (r['account_id'] is int &&
          r['is_active'] != false &&
          const {'assigned', 'applied'}.contains(r['status'])) {
        (byAccount[r['account_id']] ??= []).add(r);
      }
    }
    final items = <_Row>[];
    final orgForReceipt = org == null
        ? null
        : <String, dynamic>{...org, 'name': org['org_name'] ?? org['name']};
    final qrConfig = GostQrBuilder.build(orgRequisites: org, accountNumber: '', amountRub: 0);
    for (final doc in q['only_debtors'] == 'true' ? debtors : docs) {
      final sub = byAccount[doc['account_id']]
          ?.where(
            (r) =>
                _compare(doc['period_date'], r['period_start']) >= 0 &&
                _compare(doc['period_date'], r['period_end'] ?? r['period_start']) <= 0,
          )
          .firstOrNull;
      final debt = _num(doc['total_debt_end']);
      final number = '${doc['account_number'] ?? ''}'.trim();
      final qr = debt < 0.005
          ? null
          : number.isEmpty
          ? const OfflineQrResult(error: 'Не задан номер лицевого счёта')
          : GostQrBuilder.build(
              orgRequisites: org,
              accountNumber: number,
              amountRub: debt,
              periodDateIso: doc['period_date'],
            );
      final penalties = byDoc[doc['id']] ?? [];
      final services = doc['services'] as List<_Row>;
      for (final row in services) {
        row['subsidy'] = _num(sub?['amount_${row['key']}']);
      }
      items.add({
        ...doc,
        'doc_id': doc['id'],
        'receipt_number': 'ПД-${doc['id']}',
        'receipt_scope': 'document',
        'period_label': formatPeriodRu(doc['period_date']),
        'total_debt': debt > 0 ? debt : 0.0,
        'overpayment': debt < 0 ? -debt : 0.0,
        'penalties_total': _money(penalties.fold(0.0, (sum, r) => sum + _num(r['amount']))),
        'penalties': penalties,
        'subsidy_total': _money(services.fold(0.0, (sum, r) => sum + _num(r['subsidy']))),
        'totals': {
          for (final key in ['charged', 'paid', 'recalc', 'debt_start', 'debt_end'])
            key: _num(doc['total_$key']),
        },
        'org': orgForReceipt,
        'qr_string': qr?.qrString,
        'qr_bytes': qr?.qrBytesBase64,
        'qr_error': qr?.error,
      });
    }
    items.sort((a, b) {
      final x = '${a['account_number'] ?? ''}', y = '${b['account_number'] ?? ''}';
      final i = int.tryParse(x), j = int.tryParse(y);
      return i != null && j != null ? i.compareTo(j) : x.compareTo(y);
    });
    final qrError = qrConfig.error ?? items.map((i) => i['qr_error']).whereType<String>().firstOrNull;
    final requested = (_int(q['per_page']) ?? 1).clamp(1, 8);
    final perPage = q['template'] == 'compact' && requested == 1 ? 2 : requested;
    return {
      'items': items,
      'total_receipts': items.length,
      'total_pages': (items.length / perPage).ceil(),
      'template': q['template'],
      'per_page': perPage,
      'org': org,
      'period_date': items.firstOrNull?['period_date'],
      'qr_ready': qrError == null,
      'qr_valid': qrError == null,
      'qr_error': qrError,
    };
  }

  static Future<_Row?> _activity(OfflineCacheStore store, _Query q) async {
    if (await store.warmedAt('payment_documents_full') == null ||
        !await store.hasCollection(OfflineCollections.account) ||
        !await store.hasCollection(OfflineCollections.paymentPromise)) {
      return null;
    }
    final accounts = await accountsInScope(store, q);
    final legal = {
      for (final row in await store.getRecords(OfflineCollections.legalCase)) row['account_id']: row,
    };
    final promises = <int, List<_Row>>{};
    final promiseRows = await store.getRecords(OfflineCollections.paymentPromise);
    _sort(promiseRows, 'created_at');
    for (final row in promiseRows) {
      if (row['account_id'] is int) {
        (promises[row['account_id']] ??= []).add(row);
      }
    }

    // Суммы рассчитываются в копейках. Завершающий долг берётся только
    // из последнего месяца ЛС, в том числе при авансе.
    final totals = await store.database.customSelect(r'''
      WITH docs AS (
        SELECT d.parent_id AS account_id,
          json_extract(d.body,'$.period_date') AS period,
          round(coalesce(json_extract(d.body,'$.total_paid'),0)*100) AS paid,
          round(coalesce(json_extract(d.body,'$.total_charged'),0)*100) AS charged,
          round(coalesce(json_extract(d.body,'$.total_debt_end'),0)*100) AS debt
        FROM cached_records d WHERE d.collection='payment_document'
      ), ordered AS (
        SELECT *, row_number() OVER (PARTITION BY account_id ORDER BY period DESC) AS rn FROM docs
      )
      SELECT account_id, count(*) AS periods,
        sum(paid > 1) AS paid_count, sum(paid) AS paid, sum(charged) AS charged,
        max(CASE WHEN rn=1 THEN debt END) AS debt,
        max(CASE WHEN paid>1 THEN period END) AS last_paid,
        coalesce(min(CASE WHEN debt<=1 OR paid>1 THEN rn-1 END),count(*)) AS streak
      FROM ordered GROUP BY account_id
    ''').get();
    final byId = {for (final record in totals) record.data['account_id']: record.data};
    final categories = <String, List<_Row>>{
      for (final name in ['stable', 'irregular', 'chronic', 'promised', 'court_decision', 'legal_in_work'])
        name: [],
    };
    final summary = <String, dynamic>{
      'total_accounts': accounts.length,
      'total_debt': 0.0,
      'total_overpayment': 0.0,
      'net_debt': 0.0,
      'pretrial_sent_count': 0,
      'pretrial_delivered_count': 0,
      'court_filed_count': 0,
      'recovered_count': 0,
    };
    for (final a in accounts) {
      final id = a['id'];
      final data = byId[id];
      if (data == null) continue;
      final periods = data['periods'] as int;
      final paidCount = data['paid_count'] as int;
      final debt = _num(data['debt']) / 100;
      final streak = data['streak'] as int;
      final ratio = paidCount / periods;
      final neverPaid = debt > 0.01 && paidCount == 0 && periods >= 2;
      final promiseList = promises[id] ?? [];
      final hasPromise = promiseList.any((p) => p['status'] == 'pending');
      final lc = legal[id];
      final stage = lc?['stage'] ?? 'none';
      final court = lc?['is_active_court_decision'] == true;
      final (name, label) = debt <= 0.01 || ratio >= 0.7 && streak <= 1
          ? ('stable', 'Стабильный')
          : streak >= 6 || neverPaid || ratio < 0.3
          ? ('chronic', 'Злостный неплательщик')
          : ('irregular', 'Нерегулярный');
      final entry = <String, dynamic>{
        'account_id': id,
        'account_number': a['account_number'],
        'fio': a['fio'] ?? 'Не указано',
        'address': a['address'],
        'current_debt': debt,
        'total_periods': periods,
        'paid_periods': paidCount,
        'unpaid_streak': streak,
        'never_paid': neverPaid,
        'last_paid_period': data['last_paid'],
        'pay_ratio': (ratio * 1000).round() / 10,
        'total_paid': _num(data['paid']) / 100,
        'total_charged': _num(data['charged']) / 100,
        'promises': promiseList,
        'has_active_promise': hasPromise,
        'legal_case': lc,
        'has_court_decision': court,
        'category': name,
        'category_label': label,
      };
      if (debt > 0.01) summary['total_debt'] += debt;
      if (debt < -0.01) summary['total_overpayment'] -= debt;
      summary['net_debt'] += debt;
      categories[name]!.add(entry);
      if (hasPromise) categories['promised']!.add(entry);
      if (court) categories['court_decision']!.add(entry);
      if (lc?['is_recovered'] == true) {
        summary['recovered_count']++;
      } else if (stage != 'none') {
        categories['legal_in_work']!.add(entry);
      }
      if (const {'pretrial_sent', 'pretrial_delivered', 'court_filed'}.contains(stage)) {
        summary['${stage}_count']++;
      }
    }
    for (final item in categories.entries) {
      _sort(item.value, 'current_debt');
      summary['${item.key}_count'] = item.value.length;
    }
    for (final name in ['total_debt', 'total_overpayment', 'net_debt']) {
      summary[name] = _money(summary[name]);
    }
    return {'summary': summary, 'categories': categories};
  }
}
