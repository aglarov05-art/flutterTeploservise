import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import '../utils/app_logger.dart';
import '../utils/io_error_checks.dart';
import '../utils/network_errors.dart';
import 'offline_cache_store.dart';
import 'retry_interceptor.dart';

/// Ответ отдан из офлайн-кэша, а не сервером.
const offlineCacheExtraKey = 'offline_cache';

/// Когда кэшированный ответ был получен с сервера (ISO 8601).
const offlineCacheSavedAtExtraKey = 'offline_cache_saved_at';

/// OFFLINE: чтение без сети для экранов, которые ходят в API напрямую.
///
/// - Успешный GET → ответ сохраняется в [OfflineCacheStore].
/// - GET не дошёл до сервера → отдаётся сохранённый ответ, а если его нет —
///   ответ, собранный [OfflineResolver] из предзагруженных записей.
/// - Сервер уже известен как недоступный → запрос не отправляется вовсе:
///   GET сразу получает кэш, остальные — мгновенную сетевую ошибку. Без
///   этого каждое действие без сети ждало connectTimeout (15 с), прежде чем
///   сработать offline-очередь.
///
/// Перехватчик стоит ПОСЛЕДНИМ: ошибки, которые до него дошли, уже прошли
/// через AuthInterceptor (обновление токена) и учтены в ServerReachability.
class OfflineCacheInterceptor extends Interceptor {
  final OfflineCacheStore Function() _store;
  final bool Function() _isServerUnreachable;

  OfflineCacheInterceptor(this._store, this._isServerUnreachable);

  /// Маршруты, которые в HTTP-кэш не пишутся:
  /// - авторизация и синхронизация — кэшировать нечего и нельзя;
  /// - профиль — у него свой кэш с привязкой к сессии (UserCacheService);
  /// - большие списки, которые и так лежат в Drift (инциденты, дома,
  ///   котельные) — их пересериализация на каждом обновлении карты дорога.
  static const _skipPrefixes = ['/auth', '/sync', '/health', '/users/me'];
  static const _skipExact = {'/incidents', '/locations', '/boiler-houses'};

  /// Ответы крупнее этого не сохраняются (символы JSON).
  static const _maxBodyChars = 4 * 1024 * 1024;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) async {
    if (!_isServerUnreachable() || options.extra[offlineBypassExtraKey] == true) {
      return handler.next(options);
    }
    if (options.method.toUpperCase() == 'GET') {
      final cached = await _lookup(options);
      if (cached != null) return handler.resolve(cached);
    }
    final shortCircuitOpts = options.copyWith(
      extra: {
        ...options.extra,
        offlineShortCircuitExtraKey: true,
      },
    );
    handler.reject(DioException(
      requestOptions: shortCircuitOpts,
      type: DioExceptionType.connectionError,
      error: createOfflineException('Сервер недоступен (offline)'),
      message: 'Нет подключения к интернету',
    ));
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    final options = response.requestOptions;
    if (options.method.toUpperCase() == 'GET' &&
        options.responseType == ResponseType.json &&
        response.extra[offlineCacheExtraKey] != true &&
        options.extra[offlineNoStoreExtraKey] != true &&
        (response.data is Map || response.data is List) &&
        _shouldStore(normalizePath(options))) {
      unawaited(_save(response));
    }
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) async {
    final options = err.requestOptions;
    // Во время промежуточных ретраев RetryInterceptor не подменяем сбой
    // кэшем — даём повторам шанс получить свежие данные с сервера.
    if (options.extra[offlineSkipFallbackExtraKey] == true) {
      return handler.next(err);
    }
    if (options.method.toUpperCase() == 'GET' && isNetworkError(err)) {
      final cached = await _lookup(options);
      if (cached != null) return handler.resolve(cached);
    }
    handler.next(err);
  }

  bool _shouldStore(String path) {
    if (_skipExact.contains(path)) return false;
    for (final p in _skipPrefixes) {
      if (path == p || path.startsWith('$p/')) return false;
    }
    return true;
  }

  Future<void> _save(Response response) async {
    try {
      final options = response.requestOptions;
      final path = normalizePath(options);
      final encoded = jsonEncode(response.data);
      if (encoded.length > _maxBodyChars) return;
      final store = _store();
      await store.putHttp(cacheKey(options), path, encoded, response.statusCode ?? 200);
      await OfflineResolver.absorb(store, path, normalizedQuery(options), response.data);
    } catch (e) {
      logDebug('⚠️ [OfflineCache] save skipped: $e');
    }
  }

  Future<Response?> _lookup(RequestOptions options) async {
    try {
      final store = _store();
      final path = normalizePath(options);
      final query = normalizedQuery(options);

      // Для детальной карточки документа и справочников периодов/домов ПД
      // приоритет у точного HTTP-кэша (в нём полная история / точные периоды),
      // и лишь при его отсутствии собираем ответ из предзагруженных записей.
      final preferHttpFirst = OfflineResolver._docDetailsById.hasMatch(path) ||
          OfflineResolver._docOperationsById.hasMatch(path) ||
          path == '/payment-documents/periods' ||
          path == '/payment-documents/locations';
      if (preferHttpFirst) {
        final exactEntry = await store.getHttp(cacheKey(options));
        if (exactEntry != null) {
          logDebug('📴 [OfflineCache] Served cached exact: $path (saved ${exactEntry.savedAt})');
          return _response(options, jsonDecode(exactEntry.body), exactEntry.savedAt,
              statusCode: exactEntry.statusCode);
        }
      }

      // Сначала — собранное из предзагруженных записей: они обновляются
      // и правками без сети, а сохранённый ответ застыл на момент запроса.
      final resolved = await OfflineResolver.resolve(store, path, query);
      if (resolved != null) {
        final savedAt = await store.warmedAt('all') ??
            await store.warmedAt(OfflineResolver.sectionForPath(path));
        logDebug('📴 [OfflineCache] Resolved offline: $path');
        return _response(options, resolved, savedAt);
      }

      final entry = await store.getHttp(cacheKey(options));
      if (entry != null) {
        logDebug('📴 [OfflineCache] Served cached: $path (saved ${entry.savedAt})');
        return _response(options, jsonDecode(entry.body), entry.savedAt,
            statusCode: entry.statusCode);
      }
    } catch (e) {
      logDebug('⚠️ [OfflineCache] lookup failed: $e');
    }
    return null;
  }

  Response _response(RequestOptions options, Object? data, DateTime? savedAt,
      {int statusCode = 200}) {
    return Response(
      requestOptions: options,
      data: data,
      statusCode: statusCode,
      extra: {
        offlineCacheExtraKey: true,
        if (savedAt != null) offlineCacheSavedAtExtraKey: savedAt.toIso8601String(),
      },
    );
  }

  /// Путь запроса относительно `/api/v1`, без завершающего `/`.
  static String normalizePath(RequestOptions options) {
    final uri = options.uri;
    var path = uri.path;
    final basePath = Uri.tryParse(options.baseUrl)?.path ?? '';
    if (basePath.isNotEmpty && basePath != '/' && path.startsWith(basePath)) {
      path = path.substring(basePath.length);
    }
    while (path.length > 1 && path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    return path.isEmpty ? '/' : path;
  }

  /// Query без служебного `device_id` (его добавляет AuthInterceptor, и он
  /// не влияет на данные).
  static Map<String, String> normalizedQuery(RequestOptions options) {
    final all = options.uri.queryParametersAll;
    final result = <String, String>{};
    for (final key in all.keys.toList()..sort()) {
      if (key == 'device_id') continue;
      result[key] = all[key]!.join(',');
    }
    return result;
  }

  static String cacheKey(RequestOptions options) {
    final host = Uri.tryParse(options.baseUrl)?.host ?? '';
    final query = normalizedQuery(options)
        .entries
        .map((e) => '${e.key}=${e.value}')
        .join('&');
    return 'GET $host${normalizePath(options)}?$query';
  }
}

/// Пометка запроса, ответ на который в HTTP-кэш не пишется — например,
/// страницы предзагрузки: они сохраняются как записи, а не как ответы.
const offlineNoStoreExtraKey = 'offline_no_store';

/// Пометка запроса, который должен идти в сеть даже при известной
/// недоступности сервера (проверки связи, явное «Повторить»).
const offlineBypassExtraKey = 'offline_bypass';

/// Сборка ответов API из предзагруженных записей.
///
/// Повторяет фильтры сервера ровно настолько, насколько их используют
/// экраны. Возвращает `null`, если коллекция не предзагружена — тогда
/// перехватчик пробует HTTP-кэш.
class OfflineResolver {
  static final _accountById = RegExp(r'^/accounts/(\d+)$');
  static final _docsByAccount = RegExp(r'^/payment-documents/by-account/(\d+)$');
  static final _docDetailsById = RegExp(r'^/payment-documents/(\d+)/details$');
  static final _docOperationsById = RegExp(r'^/payment-documents/(\d+)/operations$');
  static final _locationById = RegExp(r'^/locations/(\d+)$');
  static final _boilerHouseById = RegExp(r'^/boiler-houses/(\d+)$');
  static final _mcById = RegExp(r'^/management-companies/([^/]+)$');
  static final _userById = RegExp(r'^/users/(\d+)$');

  static String sectionForPath(String path) {
    if (path.startsWith('/payment-documents')) return 'payment_documents';
    if (path.startsWith('/accounts')) return 'accounts';
    if (path.startsWith('/locations')) return 'locations';
    if (path.startsWith('/boiler-houses')) return 'boiler_houses';
    if (path.startsWith('/management-companies')) return 'management_companies';
    if (path.startsWith('/users')) return 'users';
    return 'all';
  }

  static Future<bool> _hasOrWarmed(
    OfflineCacheStore store,
    String collection,
    String section,
  ) async {
    if (await store.hasCollection(collection)) return true;
    if (await store.warmedAt(section) != null) return true;
    return await store.warmedAt('all') != null;
  }

  static Future<Object?> resolve(
    OfflineCacheStore store,
    String path,
    Map<String, String> query,
  ) async {
    if (path == '/org-requisites/default') {
      return store.getDefaultOrgRequisites();
    }
    if (path == '/org-requisites') {
      if (!await _hasOrWarmed(store, OfflineCollections.orgRequisites, 'org_requisites')) {
        return null;
      }
      final rows = await store.getRecords(OfflineCollections.orgRequisites);
      return rows.where((r) => r['id'] != null).toList();
    }
    if (path == '/tariffs') {
      if (!await _hasOrWarmed(store, OfflineCollections.tariff, 'tariffs')) return null;
      return store.getRecords(OfflineCollections.tariff);
    }
    if (path == '/extra-services') {
      if (!await _hasOrWarmed(store, OfflineCollections.extraService, 'tariffs')) {
        return null;
      }
      final rows = await store.getRecords(OfflineCollections.extraService);
      return {'items': rows, 'total': rows.length};
    }
    if (path == '/payment-documents/reports/cashier-shift') {
      final dateKey = (query['shift_date'] ?? '').isNotEmpty
          ? query['shift_date']!
          : 'today';
      return store.getRecord(OfflineCollections.cashierShift, dateKey);
    }

    if (path == '/accounts/count') {
      if (!await _hasOrWarmed(store, OfflineCollections.account, 'accounts')) return null;
      final locationId = int.tryParse(query['location_id'] ?? '');
      final rows = await store.getRecords(OfflineCollections.account,
          parentId: locationId);
      return rows.length;
    }

    if (path == '/accounts') {
      if (!await _hasOrWarmed(store, OfflineCollections.account, 'accounts')) return null;
      final locationId = int.tryParse(query['location_id'] ?? '');
      final rows = await store.getRecords(OfflineCollections.account,
          parentId: locationId);
      rows.sort((a, b) => _num(a['id']).compareTo(_num(b['id'])));
      return _page(rows, query);
    }

    if (_accountById.firstMatch(path) case final m?) {
      return store.getRecord(OfflineCollections.account, m.group(1)!);
    }

    if (path == '/payment-documents') {
      if (!await store.hasCollection(OfflineCollections.paymentDocument)) {
        return null;
      }
      var rows = await _paymentDocs(store, query);
      final reqPeriod = (query['period_date'] ?? '').trim();
      if (reqPeriod.isNotEmpty) {
        final byPeriod = rows
            .where((d) => _samePeriod(d['period_date']?.toString(), reqPeriod))
            .toList();
        if (byPeriod.isEmpty) return null;
        rows = byPeriod;
      }
      rows = _filterDocs(rows, query);
      if (rows.isEmpty &&
          await _shouldDeferEmptyPaymentDocsToHttpCache(store, query)) {
        return null;
      }
      _sortDocs(rows, query);
      final skip = int.tryParse(query['skip'] ?? '') ?? 0;
      final limit = int.tryParse(query['limit'] ?? '') ?? 100;
      // ВАЖНО: явная типизация <String, dynamic> и <Map<String, dynamic>> —
      // без неё Dart выводит `_Map<String, Object>`, и экраны с
      // `response.data as Map<String, dynamic>` падают в TypeError!
      return <String, dynamic>{
        'items': <Map<String, dynamic>>[...rows.skip(skip).take(limit)],
        'total': rows.length,
        'skip': skip,
        'limit': limit,
      };
    }

    if (_docsByAccount.firstMatch(path) case final m?) {
      if (!await _hasOrWarmed(
          store, OfflineCollections.paymentDocument, 'payment_documents')) {
        return null;
      }
      final accountId = int.parse(m.group(1)!);
      final rows = await store.getRecords(OfflineCollections.paymentDocument,
          parentId: accountId);
      rows.sort((a, b) => '${b['period_date']}'.compareTo('${a['period_date']}'));
      return rows;
    }

    if (path == '/payment-documents/statistics') {
      if (!await store.hasCollection(OfflineCollections.paymentDocument)) {
        return null;
      }
      var rows = await _paymentDocs(store, query);
      final reqPeriod = (query['period_date'] ?? '').trim();
      if (reqPeriod.isNotEmpty) {
        final byPeriod = rows
            .where((d) => _samePeriod(d['period_date']?.toString(), reqPeriod))
            .toList();
        if (byPeriod.isEmpty) return null;
        rows = byPeriod;
      }
      rows = _filterDocs(rows, query);
      if (rows.isEmpty &&
          await _shouldDeferEmptyPaymentDocsToHttpCache(store, query)) {
        return null;
      }
      double totalDebt = 0;
      double totalCharged = 0;
      double totalPaid = 0;
      var debtorsCount = 0;
      var overpaidCount = 0;
      for (final d in rows) {
        final debt = _num(d['total_debt_end']);
        totalDebt += debt;
        totalCharged += _num(d['total_charged']);
        totalPaid += _num(d['total_paid']);
        if (debt > 0.01) debtorsCount++;
        if (debt < -0.01) overpaidCount++;
      }
      return <String, dynamic>{
        'total_count': rows.length,
        'debtors_count': debtorsCount,
        'overpaid_count': overpaidCount,
        'total_debt': totalDebt,
        'total_charged': totalCharged,
        'total_paid': totalPaid,
      };
    }

    if (path == '/payment-documents/periods') {
      if (!await _hasOrWarmed(
          store, OfflineCollections.paymentDocument, 'payment_documents')) {
        return null;
      }
      final rows = await store.getRecords(OfflineCollections.paymentDocument);
      final periods = <String>{
        for (final d in rows)
          if ((d['period_date']?.toString() ?? '').isNotEmpty)
            d['period_date'].toString(),
      }.toList()
        ..sort((a, b) => b.compareTo(a));
      return periods;
    }

    if (path == '/payment-documents/locations') {
      if (!await _hasOrWarmed(
          store, OfflineCollections.paymentDocument, 'payment_documents')) {
        return null;
      }
      final docs = await store.getRecords(OfflineCollections.paymentDocument);
      final accounts = await store.getRecords(OfflineCollections.account);
      final accountToLoc = <int, int>{};
      final locNames = <int, String>{};
      for (final a in accounts) {
        final aid = _int(a['id']);
        final lid = _int(a['location_id']);
        if (aid != null && lid != null) {
          accountToLoc[aid] = lid;
          final nm = (a['location_name'] ?? '').toString().trim();
          if (nm.isNotEmpty) locNames[lid] = nm;
        }
      }
      final driftLocs = await store.getSavedLocationsAsApiJson();
      for (final loc in driftLocs) {
        final lid = _int(loc['id']);
        final nm = (loc['name'] ?? '').toString().trim();
        if (lid != null && nm.isNotEmpty) locNames[lid] = nm;
      }
      final counts = <int, int>{};
      for (final d in docs) {
        final aid = _int(d['account_id']);
        final lid = _int(d['location_id']) ?? (aid != null ? accountToLoc[aid] : null);
        if (lid != null) {
          counts[lid] = (counts[lid] ?? 0) + 1;
          final nm = (d['location_name'] ?? '').toString().trim();
          if (nm.isNotEmpty && !locNames.containsKey(lid)) locNames[lid] = nm;
        }
      }
      final out = <Map<String, dynamic>>[
        for (final e in counts.entries)
          <String, dynamic>{
            'id': e.key,
            'name': locNames[e.key] ?? 'Дом #${e.key}',
            'docs_count': e.value,
          },
      ]..sort((a, b) =>
          '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase()));
      return out;
    }

    if (path == '/locations/count') {
      final rows = await store.getSavedLocationsAsApiJson();
      if (rows.isEmpty) return null;
      return rows.length;
    }

    if (path == '/locations') {
      final rows = await store.getSavedLocationsAsApiJson(
        query: query['q'],
        assignedOnly: query['assigned_only'] == 'true',
        unassignedOnly: query['unassigned_only'] == 'true',
      );
      if (rows.isEmpty) return null;
      return _page(rows, query);
    }
    if (_locationById.firstMatch(path) case final m?) {
      final targetId = int.tryParse(m.group(1)!);
      if (targetId != null) {
        final rows = await store.getSavedLocationsAsApiJson();
        for (final r in rows) {
          if (_int(r['id']) == targetId) return r;
        }
      }
    }

    if (path == '/boiler-houses/count') {
      final rows = await store.getBoilerHousesAsApiJson();
      if (rows.isEmpty) return null;
      return rows.length;
    }

    if (path == '/boiler-houses') {
      final rows = await store.getBoilerHousesAsApiJson();
      if (rows.isEmpty) return null;
      return _page(rows, query);
    }
    if (_boilerHouseById.firstMatch(path) case final m?) {
      final targetId = int.tryParse(m.group(1)!);
      if (targetId != null) {
        final rows = await store.getBoilerHousesAsApiJson();
        for (final r in rows) {
          if (_int(r['id']) == targetId) return r;
        }
      }
    }

    if (_docDetailsById.firstMatch(path) case final m?) {
      final doc = await store.getRecord(OfflineCollections.paymentDocument, m.group(1)!);
      if (doc != null) {
        return _buildFallbackDocDetails(doc);
      }
    }

    if (_docOperationsById.firstMatch(path) case final m?) {
      final doc = await store.getRecord(OfflineCollections.paymentDocument, m.group(1)!);
      if (doc != null) {
        final docId = int.tryParse(m.group(1)!) ?? 0;
        final limit = int.tryParse(query['limit'] ?? '') ?? 200;
        final offset = int.tryParse(query['offset'] ?? '') ?? 0;
        return <String, dynamic>{
          'doc_id': docId,
          'count': 0,
          'total': 0,
          'limit': limit,
          'offset': offset,
          'truncated': false,
          'operations': <Map<String, dynamic>>[],
        };
      }
    }

    if (path == '/management-companies/count') {
      if (!await store.hasCollection(OfflineCollections.managementCompany)) return null;
      final rows = await store.getRecords(OfflineCollections.managementCompany);
      return rows.length;
    }

    if (path == '/management-companies') {
      if (!await store.hasCollection(OfflineCollections.managementCompany)) return null;
      final rows = await store.getRecords(OfflineCollections.managementCompany);
      rows.sort((a, b) => '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase()));
      return rows;
    }
    if (_mcById.firstMatch(path) case final m?) {
      if (m.group(1) == 'count') return null;
      return store.getRecord(OfflineCollections.managementCompany, m.group(1)!);
    }

    if (path == '/users') {
      if (!await store.hasCollection(OfflineCollections.user)) return null;
      final rows = await store.getRecords(OfflineCollections.user);
      rows.sort((a, b) => _num(a['id']).compareTo(_num(b['id'])));
      return rows;
    }
    if (_userById.firstMatch(path) case final m?) {
      return store.getRecord(OfflineCollections.user, m.group(1)!);
    }

    return null;
  }

  /// Обновляет записи по ответам, полученным при обычной работе онлайн:
  /// открыл пользователь дом — его счета в офлайн-кэше стали свежими.
  static Future<void> absorb(
    OfflineCacheStore store,
    String path,
    Map<String, String> query,
    Object? data,
  ) async {
    if (path == '/accounts' && data is List) {
      final locationId = int.tryParse(query['location_id'] ?? '');
      final skip = int.tryParse(query['skip'] ?? '') ?? 0;
      final limit = int.tryParse(query['limit'] ?? '') ?? 5000;
      final records = accountRecords(data);
      // Полный список дома (первая и единственная страница) — заменяем
      // целиком, чтобы ушли счета, удалённые на сервере.
      if (locationId != null && skip == 0 && data.length < limit) {
        await store.replaceRecords(OfflineCollections.account, records,
            parentId: locationId);
      } else {
        await store.putRecords(OfflineCollections.account, records);
      }
    } else if (_accountById.hasMatch(path) && data is Map<String, dynamic>) {
      await store.putRecords(OfflineCollections.account, accountRecords([data]));
    } else if (path == '/management-companies' && data is List) {
      await store.replaceRecords(
          OfflineCollections.managementCompany, idRecords(data));
    } else if (path == '/org-requisites/default' && data is Map<String, dynamic>) {
      await store.putRecords(
          OfflineCollections.orgRequisites, [OfflineRecord('default', data)]);
    } else if (path == '/org-requisites' && data is List) {
      await store.putRecords(OfflineCollections.orgRequisites, idRecords(data));
    } else if (path == '/tariffs' && data is List) {
      await store.replaceRecords(OfflineCollections.tariff, idRecords(data));
    } else if (path == '/extra-services') {
      final List<dynamic>? items = data is List
          ? data
          : (data is Map && data['items'] is List ? data['items'] as List : null);
      if (items != null) {
        await store.replaceRecords(OfflineCollections.extraService, idRecords(items));
      }
    } else if (path == '/payment-documents' &&
        (query['period_date'] ?? '').isEmpty &&
        data is Map &&
        data['items'] is List) {
      await store.putRecords(
        OfflineCollections.paymentDocument,
        paymentDocRecords(data['items'] as List),
      );
    } else if (path == '/payment-documents/reports/cashier-shift' &&
        data is Map<String, dynamic>) {
      final dateKey = (query['shift_date'] ?? '').isNotEmpty
          ? query['shift_date']!
          : 'today';
      await store.putRecords(
          OfflineCollections.cashierShift, [OfflineRecord(dateKey, data)]);
    }
  }

  /// Собирает базовую карточку платёжного документа офлайн, если детальный
  /// эндпоинт `/details` ещё не открывался онлайн, но сам документ предзагружен.
  static Map<String, dynamic> _buildFallbackDocDetails(Map<String, dynamic> doc) {
    const baseServices = [
      ('heating', 'Отопление'),
      ('hot_water', 'Горячая вода'),
      ('maintenance', 'Техобслуживание'),
      ('waste', 'ТБО'),
      ('odn_electricity', 'ОДН Электричество'),
      ('odn_water', 'ОДН Вода'),
    ];
    final services = <Map<String, dynamic>>[];
    double sumDebtStart = 0, sumCharged = 0, sumPaid = 0, sumRecalc = 0, sumDebtEnd = 0;
    for (final (key, label) in baseServices) {
      final ds = _num(doc['debt_${key}_start']);
      final ch = _num(doc['charged_$key']);
      final pd = _num(doc['paid_$key']);
      final rc = _num(doc['recalc_$key']);
      final de = _num(doc['debt_${key}_end']);
      if (ds.abs() > 0.001 ||
          ch.abs() > 0.001 ||
          pd.abs() > 0.001 ||
          rc.abs() > 0.001 ||
          de.abs() > 0.001) {
        services.add({
          'key': key,
          'label': label,
          'debt_start': ds,
          'charged': ch,
          'paid': pd,
          'recalc': rc,
          'debt_end': de,
        });
        sumDebtStart += ds;
        sumCharged += ch;
        sumPaid += pd;
        sumRecalc += rc;
        sumDebtEnd += de;
      }
    }

    // Сохраняем дополнительные услуги в офлайн-fallback:
    // если документ уже хранит массив extra_services / service_charges — восстанавливаем
    // каждую доп. услугу; иначе добавляем сводную строку из *_extra колонок.
    final rawExtras = doc['extra_services'] ?? doc['service_charges'];
    if (rawExtras is List && rawExtras.isNotEmpty) {
      for (final item in rawExtras.whereType<Map>()) {
        final key = (item['key'] ?? item['service'] ?? item['code'] ?? '').toString();
        if (key.isEmpty || services.any((s) => s['key'] == key)) continue;
        final ds = _num(item['debt_start']);
        final ch = _num(item['charged']);
        final pd = _num(item['paid']);
        final rc = _num(item['recalc']);
        final de = _num(item['debt_end']);
        services.add({
          'key': key,
          'label': (item['label'] ?? item['name'] ?? key).toString(),
          'debt_start': ds,
          'charged': ch,
          'paid': pd,
          'recalc': rc,
          'debt_end': de,
          'is_extra': true,
        });
        sumDebtStart += ds;
        sumCharged += ch;
        sumPaid += pd;
        sumRecalc += rc;
        sumDebtEnd += de;
      }
    } else {
      final eds = _num(doc['debt_extra_start']);
      final ech = _num(doc['charged_extra']);
      final epd = _num(doc['paid_extra']);
      final erc = _num(doc['recalc_extra']);
      final ede = _num(doc['debt_extra_end']);
      if (eds.abs() > 0.001 ||
          ech.abs() > 0.001 ||
          epd.abs() > 0.001 ||
          erc.abs() > 0.001 ||
          ede.abs() > 0.001) {
        services.add({
          'key': 'extra_summary',
          'label': 'Дополнительные услуги',
          'debt_start': eds,
          'charged': ech,
          'paid': epd,
          'recalc': erc,
          'debt_end': ede,
          'is_extra': true,
        });
        sumDebtStart += eds;
        sumCharged += ech;
        sumPaid += epd;
        sumRecalc += erc;
        sumDebtEnd += ede;
      }
    }

    // Если документ нулевой (все 6 базовых услуг 0 и допуслуг нет), добавляем
    // базовые строки с нулями, чтобы кассир мог провести начисление или
    // корректировку офлайн (иначе dropdown услуг окажется пустым).
    if (services.isEmpty) {
      for (final (key, label) in baseServices) {
        services.add(<String, dynamic>{
          'key': key,
          'label': label,
          'debt_start': 0.0,
          'charged': 0.0,
          'paid': 0.0,
          'recalc': 0.0,
          'debt_end': 0.0,
        });
      }
    }

    return <String, dynamic>{
      ...doc,
      'services': services,
      'totals': <String, dynamic>{
        'debt_start': doc['total_debt_start'] ?? sumDebtStart,
        'charged': doc['total_charged'] ?? sumCharged,
        'paid': doc['total_paid'] ?? sumPaid,
        'recalc': doc['total_recalc'] ?? sumRecalc,
        'debt_end': doc['total_debt_end'] ?? sumDebtEnd,
      },
      'period_history': <Map<String, dynamic>>[],
      'ledger': <Map<String, dynamic>>[],
    };
  }

  static List<OfflineRecord> accountRecords(List<dynamic> data) => [
        for (final a in data)
          if (a is Map && a['id'] != null)
            OfflineRecord(
              '${a['id']}',
              Map<String, dynamic>.from(a),
              parentId: _int(a['location_id']),
            ),
      ];

  static List<OfflineRecord> paymentDocRecords(List<dynamic> data) => [
        for (final d in data)
          if (d is Map && d['id'] != null)
            OfflineRecord(
              '${d['id']}',
              Map<String, dynamic>.from(d),
              parentId: _int(d['account_id']),
            ),
      ];

  static List<OfflineRecord> idRecords(List<dynamic> data) => [
        for (final d in data)
          if (d is Map && d['id'] != null)
            OfflineRecord('${d['id']}', Map<String, dynamic>.from(d)),
      ];

  /// Если локальный кэш ПД вернул пустой список, не выдаём его за «Документы
  /// не найдены», пока коллекция не прогрета полностью (или нет сужающих фильтров):
  /// пусть перехватчик проверит точный HTTP-кэш или покажет сетевую ошибку.
  static Future<bool> _shouldDeferEmptyPaymentDocsToHttpCache(
    OfflineCacheStore store,
    Map<String, String> query,
  ) async {
    final hasNarrowingFilter = (query['search'] ?? '').trim().isNotEmpty ||
        query['has_debt'] == 'true' ||
        query['has_overpayment'] == 'true' ||
        double.tryParse(query['min_debt'] ?? '') != null ||
        double.tryParse(query['max_debt'] ?? '') != null;
    if (hasNarrowingFilter) return false;
    final hasScopeFilter = int.tryParse(query['account_id'] ?? '') != null ||
        int.tryParse(query['location_id'] ?? '') != null;
    if (!hasScopeFilter) return true;
    final fullyWarmed = (await store.warmedAt('payment_documents')) != null ||
        (await store.warmedAt('all')) != null;
    return !fullyWarmed;
  }

  static Future<List<Map<String, dynamic>>> _paymentDocs(
    OfflineCacheStore store,
    Map<String, String> query,
  ) async {
    final accountId = int.tryParse(query['account_id'] ?? '');
    if (accountId != null) {
      return store.getRecords(OfflineCollections.paymentDocument, parentId: accountId);
    }
    final locationId = int.tryParse(query['location_id'] ?? '');
    if (locationId != null) {
      final accounts = await store.getRecords(OfflineCollections.account,
          parentId: locationId);
      final ids = accounts.map((a) => _int(a['id'])).whereType<int>().toSet();
      if (ids.isNotEmpty) {
        return store.getRecords(OfflineCollections.paymentDocument, parentIds: ids);
      }
      final allDocs = await store.getRecords(OfflineCollections.paymentDocument);
      return allDocs.where((d) => _int(d['location_id']) == locationId).toList();
    }
    return store.getRecords(OfflineCollections.paymentDocument);
  }

  static List<Map<String, dynamic>> _filterDocs(
    List<Map<String, dynamic>> rows,
    Map<String, String> query,
  ) {
    final search = (query['search'] ?? '').trim().toLowerCase();
    final hasDebt = query['has_debt'] == 'true';
    final hasOverpayment = query['has_overpayment'] == 'true';
    final minDebt = double.tryParse(query['min_debt'] ?? '');
    final maxDebt = double.tryParse(query['max_debt'] ?? '');
    return rows.where((d) {
      final debt = _num(d['total_debt_end']);
      if (hasDebt && debt <= 0) return false;
      if (hasOverpayment && debt >= 0) return false;
      if (minDebt != null && debt < minDebt) return false;
      if (maxDebt != null && debt > maxDebt) return false;
      if (search.isNotEmpty) {
        final haystack = '${d['fio'] ?? ''} ${d['account_number'] ?? ''} '
                '${d['address'] ?? ''} ${d['jku_identifier'] ?? ''}'
            .toLowerCase();
        if (!search.split(RegExp(r'\s+')).every(haystack.contains)) return false;
      }
      return true;
    }).toList();
  }

  static void _sortDocs(List<Map<String, dynamic>> rows, Map<String, String> query) {
    final sortBy = query['sort_by'] ?? 'debt_end';
    final desc = (query['sort_order'] ?? 'desc') == 'desc';
    if (sortBy == 'last_payment' || sortBy == 'last_payment_date') {
      rows.sort((a, b) => _compareByLastPayment(a, b, desc: desc));
      return;
    }
    int cmp(Map<String, dynamic> a, Map<String, dynamic> b) {
      switch (sortBy) {
        case 'total_charged':
          return _num(a['total_charged']).compareTo(_num(b['total_charged']));
        case 'total_paid':
          return _num(a['total_paid']).compareTo(_num(b['total_paid']));
        case 'period':
          return '${a['period_date']}'.compareTo('${b['period_date']}');
        case 'account_number':
        case 'fio':
        case 'address':
          return '${a[sortBy] ?? ''}'.compareTo('${b[sortBy] ?? ''}');
        case 'apartment':
          return '${a['address'] ?? ''}'.compareTo('${b['address'] ?? ''}');
        default:
          return _num(a['total_debt_end']).compareTo(_num(b['total_debt_end']));
      }
    }

    rows.sort((a, b) => desc ? cmp(b, a) : cmp(a, b));
  }

  static int _compareByLastPayment(
    Map<String, dynamic> a,
    Map<String, dynamic> b, {
    required bool desc,
  }) {
    final dateA = (a['last_payment_date']?.toString() ?? '').trim();
    final dateB = (b['last_payment_date']?.toString() ?? '').trim();
    final hasDateA = dateA.isNotEmpty;
    final hasDateB = dateB.isNotEmpty;

    if (hasDateA != hasDateB) return hasDateA ? -1 : 1; // NULLS LAST всегда
    if (hasDateA && hasDateB) {
      final dateCmp = dateA.compareTo(dateB);
      if (dateCmp != 0) return desc ? -dateCmp : dateCmp;

      final atA = (a['last_payment_at']?.toString() ?? '').trim();
      final atB = (b['last_payment_at']?.toString() ?? '').trim();
      if (atA.isNotEmpty != atB.isNotEmpty) return atA.isNotEmpty ? -1 : 1;
      if (atA.isNotEmpty && atB.isNotEmpty) {
        final atCmp = atA.compareTo(atB);
        if (atCmp != 0) return desc ? -atCmp : atCmp;
      }
    } else {
      // Fallback: оплаченные документы без точной даты идут выше неоплаченных.
      final paidA = _num(a['total_paid']) > 0;
      final paidB = _num(b['total_paid']) > 0;
      if (paidA != paidB) return paidA ? -1 : 1;
      if (paidA && paidB) {
        final perCmp = '${a['period_date'] ?? ''}'.compareTo('${b['period_date'] ?? ''}');
        if (perCmp != 0) return desc ? -perCmp : perCmp;
      }
    }

    final paidAmtCmp = _num(a['total_paid']).compareTo(_num(b['total_paid']));
    if (paidAmtCmp != 0) return desc ? -paidAmtCmp : paidAmtCmp;
    return (_int(a['id']) ?? 0).compareTo(_int(b['id']) ?? 0);
  }

  static List<Map<String, dynamic>> _page(
    List<Map<String, dynamic>> rows,
    Map<String, String> query,
  ) {
    final skip = int.tryParse(query['skip'] ?? '') ?? 0;
    final limit = int.tryParse(query['limit'] ?? '');
    final paged = rows.skip(skip);
    return (limit == null ? paged : paged.take(limit)).toList();
  }

  static double _num(Object? v) =>
      v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;

  static int? _int(Object? v) => v is int ? v : int.tryParse('${v ?? ''}');

  static bool _samePeriod(String? docPeriod, String requested) {
    if (docPeriod == null || docPeriod.isEmpty) return false;
    final a = docPeriod.trim();
    final b = requested.trim();
    if (a == b) return true;
    // Сравниваем год-месяц (2026-11 vs 2026-11-01)
    if (a.length >= 7 && b.length >= 7) {
      return a.substring(0, 7) == b.substring(0, 7);
    }
    return false;
  }
}
