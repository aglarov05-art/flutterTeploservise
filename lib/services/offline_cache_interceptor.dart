import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'offline_blob_store.dart';
import 'offline_resolver_domains.dart';
import 'local_reports_engine.dart';
import 'offline_whatsapp.dart';
import 'local_report_exports.dart';
import 'package:dio/dio.dart';
import '../utils/app_logger.dart';
import '../utils/io_error_checks.dart';
import '../utils/network_errors.dart';
import 'offline_cache_store.dart';
import 'retry_interceptor.dart';

/// Ответ отдан из офлайн-кэша, а не сервером.
const offlineCacheExtraKey = 'offline_cache';

/// The caller publishes all pages atomically. Reads from cache are still allowed.
const deferSnapshotSaveKey = 'defer_snapshot_save';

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

  final bool Function()? isUncertain;
  final bool Function()? isActive;
  final Future<void> Function(RequestOptions options)? revalidate;
  // One immediate first paint per list and complete snapshot. A manual
  // refresh, pagination request or reload after a write must see the server.
  final _openedLists = <String, DateTime>{};
  DateTime? _lastWrite;
  static const _initialLists = {
    '/accounts', '/meters', '/meter-readings', '/benefits', '/subsidies',
    '/residents', '/announcements', '/legal-cases', '/debt-notices',
    '/tariffs', '/extra-services', '/org-requisites', '/gis/executors',
    '/house-documents', '/house-works', '/work-plans', '/work-reports',
    '/whatsapp/campaigns', '/whatsapp/dialogs',
  };
  final bool Function(String path)? canRead;

  OfflineCacheInterceptor(this._store, this._isServerUnreachable, {
    this.isUncertain, this.canRead, this.isActive, this.revalidate,
  });

  /// Маршруты, которые в HTTP-кэш не пишутся:
  /// - авторизация и синхронизация — кэшировать нечего и нельзя;
  /// - профиль — у него свой кэш с привязкой к сессии (UserCacheService);
  /// - большие списки, которые и так лежат в Drift (инциденты, дома,
  ///   котельные) — их пересериализация на каждом обновлении карты дорога.
  static const _skipPrefixes = [
    '/auth', '/sync', '/health', '/users/me', '/permissions',
    // Статус может содержать одноразовый QR и устаревает при обрыве связи.
    '/whatsapp/session', '/whatsapp/proxy',
    // Контроль перед отправкой в ГИС и окончательные выгрузки требуют свежей проверки.
    '/gis/preflight', '/gis/export',
  ];
  static const _skipExact = {'/incidents', '/locations', '/boiler-houses'};

  /// Ответы крупнее этого не сохраняются (символы JSON).
  static const _maxBodyChars = 32 * 1024 * 1024;
  static const _snapshotKey = 'offline_cache_snapshot';

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) async {
    if (isActive?.call() == false) {
      return handler.reject(DioException.requestCancelled(
          requestOptions: options, reason: 'Подключение уже закрыто', stackTrace: StackTrace.current));
    }
    final path = normalizePath(options);
    final offline = _isServerUnreachable();
    final bypass = options.extra[offlineBypassExtraKey] == true;
    final read = options.method == 'GET' &&
        options.extra[offlineNoStoreExtraKey] != true &&
        options.extra[offlineSkipFallbackExtraKey] != true;
    if (read && _shouldStore(path)) {
      options.extra[_snapshotKey] = _store().version(path);
    }
    final uncertain = isUncertain?.call() == true;
    if (read && !bypass && (offline || uncertain)) {
      final cached = await lookup(options);
      if (cached != null) return handler.resolve(cached);
    }
    if (read && !bypass && !offline && !uncertain &&
        options.responseType == ResponseType.json && revalidate != null &&
        _initialLists.contains(path) && canRead?.call(path) != false) {
      final local = await _firstPaint(options, path);
      if (local != null) return handler.resolve(local);
    }
    if (!offline || bypass) {
      // The connection can fail between two pings even while Wi-Fi stays
      // connected. Limit only the first attempt of ordinary interactive reads.
      // A cache miss can retry with the original timeout on a reachable server.
      if (!bypass && read && (uncertain ||
          (isUncertain != null && options.extra[retrySkipExtraKey] != true &&
              (_shouldStore(path) || _skipExact.contains(path))))) {
        const fast = Duration(milliseconds: 2200);
        final connect = options.connectTimeout;
        final receive = options.receiveTimeout;
        if (connect != null && connect > fast) {
          options.extra[retryConnectTimeoutKey] = connect;
          options.connectTimeout = fast;
        }
        if (options.responseType == ResponseType.json && receive != null &&
            receive > fast && receive <= const Duration(seconds: 30)) {
          options.extra[retryReceiveTimeoutKey] = receive;
          options.receiveTimeout = fast;
        }
        if (uncertain) options.extra[retrySkipExtraKey] = true;
      }
      return handler.next(options);
    }
    final shortCircuitOpts = options.copyWith(
      extra: {
        ...options.extra,
        offlineShortCircuitExtraKey: true,
      },
    );
    final miss = read && _shouldStore(path) && canRead?.call(path) != false;
    final failure = DioException(
      requestOptions: shortCircuitOpts,
      type: DioExceptionType.connectionError,
      error: createOfflineException('Сервер недоступен (offline)'),
      message: miss ? missingOfflineDataMessage : 'Нет подключения к интернету',
    );
    // Старые экраны могут выводить исключение строкой. Не включать сюда URL
    // и техническое описание ошибки. Тип ошибки сохраняется для очереди.
    failure.stringBuilder = (e) => e.message!;
    handler.reject(failure);
  }

  Future<Response?> _firstPaint(RequestOptions options, String path) async {
    try {
      final store = _store();
      final query = normalizedQuery(options);
      if (query.containsKey('search') || query.containsKey('q') ||
          (query['skip'] ?? query['offset'] ?? '0') != '0') {
        return null;
      }
      final updated = await store.warmedAt('all');
      if (updated == null || updated == _openedLists[path] ||
          DateTime.now().difference(updated) > const Duration(minutes: 30) ||
          (_lastWrite != null && !updated.isAfter(_lastWrite!))) {
        return null;
      }
      _openedLists[path] = updated;
      final result = await OfflineResolver.resolve(store, path, query);
      if (result == null || isActive?.call() == false ||
          options.extra[_snapshotKey] != _store().version(path) ||
          canRead?.call(path) == false) {
        return null;
      }
      if (!_isServerUnreachable()) {
        final refresh = options.copyWith(
          extra: {...options.extra, offlineSkipFallbackExtraKey: true, retrySkipExtraKey: true},
          headers: Map<String,dynamic>.of(options.headers),
        );
        unawaited(revalidate!(refresh).catchError((Object e) {
          logDebug('Не удалось обновить $path в фоне: $e');
        }));
      }
      return _response(options, result, updated);
    } catch (e) {
      logDebug('Первый локальный показ $path пропущен: $e');
      return null;
    }
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) async {
    final options = response.requestOptions;
    if (const {'POST', 'PUT', 'PATCH', 'DELETE'}.contains(options.method) &&
        _initialLists.any((p) => normalizePath(options) == p || normalizePath(options).startsWith('$p/'))) {
      _lastWrite = DateTime.now();
    }
    if (options.method.toUpperCase() == 'GET' &&
        (response.statusCode ?? 0) >= 200 && (response.statusCode ?? 0) < 300 &&
        response.extra[offlineCacheExtraKey] != true &&
        options.extra[deferSnapshotSaveKey] != true &&
        options.extra[offlineNoStoreExtraKey] != true &&
        _shouldStore(normalizePath(options))) {
      if (options.responseType == ResponseType.bytes && response.data is List<int> &&
          response.statusCode == 200 && !options.headers.containsKey('Range')) {
        await _saveBytes(response);
      } else if (options.responseType == ResponseType.json &&
          (response.data is Map || response.data is List)) {
        await _save(response);
      }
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
      final cached = await lookup(options);
      if (cached != null) return handler.resolve(cached);
      if (options.extra[offlineBypassExtraKey] != true &&
          options.extra[offlineNoStoreExtraKey] != true &&
          err.response == null && _shouldStore(normalizePath(options)) &&
          canRead?.call(normalizePath(options)) != false) {
        final failure = err.copyWith(message: missingOfflineDataMessage);
        failure.stringBuilder = (_) => missingOfflineDataMessage;
        return handler.next(failure);
      }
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
      final token = options.extra[_snapshotKey];
      if (token == null) return;
      await store.saveIfCurrent(path, token, () async {
        await store.putHttp(cacheKey(options), path, encoded, response.statusCode ?? 200);
        await OfflineResolver.absorb(store, path, normalizedQuery(options), response.data);
      });
    } catch (e) {
      logDebug('⚠️ [OfflineCache] save skipped: $e');
    }
  }

  Future<void> _saveBytes(Response response) async {
    try {
      final options = response.requestOptions;
      final path = normalizePath(options);
      final store = _store();
      final token = options.extra[_snapshotKey];
      if (token == null) return;
      final bytes = response.data as List<int>;
      await store.saveIfCurrent(path, token, () =>
        OfflineBlobStore(store.database).put('http:${cacheKey(options)}',
          bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
          mimeType: response.headers.value('content-type'),
          name: response.headers.value('content-disposition')));
    } catch (e) {
      logDebug('Offline binary cache write skipped: $e');
    }
  }

  Future<Response?> lookup(RequestOptions options) async {
    try {
      final store = _store();
      final path = normalizePath(options);
      if (options.extra[offlineNoStoreExtraKey] == true ||
          options.extra[offlineBypassExtraKey] == true ||
          _skipPrefixes.any((p) => path == p || path.startsWith('$p/')) ||
          canRead?.call(path) == false) {
        return null;
      }
      final token = options.extra[_snapshotKey];
      if (token != null && token != store.version(path)) return null;
      final query = normalizedQuery(options);
      if (options.responseType == ResponseType.bytes) {
        if (options.headers.containsKey('Range')) return null;
        final generated = await localReportExport(store, path, query);
        if (generated != null) {
          final result = _response(options, generated, await store.warmedAt('all'));
          result.headers.set('content-type', (path.startsWith('/receipts/') || path == '/payment-documents/export/pdf')
              ? 'application/pdf'
              : path.endsWith('/export')
              ? 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
              : switch (query['format']) {
                  'pdf' => 'application/pdf',
                  'csv' => 'text/csv; charset=utf-8',
                  _ => 'application/json',
                });
          return result;
        }
        final blob = await OfflineBlobStore(store.database).get('http:${cacheKey(options)}');
        if (blob == null) return null;
        final response = _response(options, blob.bytes, blob.savedAt);
        if (blob.mimeType != null) response.headers.set('content-type', blob.mimeType!);
        if (blob.name != null) response.headers.set('content-disposition', blob.name!);
        return response;
      }
      if (options.responseType != ResponseType.json) return null;

      // Сохраняем полную историю карточки, пока в списке ПД не появилась
      // более новая версия. Время получения HTTP-ответа не задаёт версию ПД.
      final details = OfflineResolver._docDetailsById.firstMatch(path);
      final preferHttpFirst = details != null ||
          ((path == '/payment-documents/periods' || path == '/payment-documents/locations') &&
            await store.warmedAt('payment_documents_full') == null);
      if (preferHttpFirst) {
        final exactEntry = await store.getHttp(cacheKey(options));
        if (exactEntry != null) {
          final data = jsonDecode(exactEntry.body);
          final stale = details != null && data is Map<String, dynamic> &&
              await _hasNewerPaymentRecord(store, details[1]!, data['updated_at']);
          if (!stale) {
            if (details != null && data is Map<String, dynamic>) {
              await OfflineResolverDomains.applyPenalties(store, int.parse(details[1]!), data,
                  savedAt: exactEntry.savedAt);
            }
            logDebug('📴 [OfflineCache] Served cached exact: $path (saved ${exactEntry.savedAt})');
            return _response(options, data, exactEntry.savedAt, statusCode: exactEntry.statusCode);
          }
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

      if (preferHttpFirst) return null;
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

  static Future<bool> _hasNewerPaymentRecord(
      OfflineCacheStore store, String id, Object? updatedAt) async {
    final cardVersion = DateTime.tryParse(updatedAt?.toString() ?? '');
    if (cardVersion == null) return false;
    final row = await store.getRecord(OfflineCollections.paymentDocument, id);
    final rowVersion = DateTime.tryParse(row?['updated_at']?.toString() ?? '');
    return rowVersion != null && rowVersion.isAfter(cardVersion);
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
    if (path.startsWith('/whatsapp/') && OfflineWhatsapp.supports(path)) {
      return OfflineWhatsapp.resolve(store, path, query);
    }
    final domain = await OfflineResolverDomains.resolve(store, path, query);
    if (domain != null) return domain;
    final report = await LocalReportsEngine.resolve(store, path, query);
    if (report != null) return report;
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
      // Для диапазона и фильтров нужна точная запись HTTP-кэша.
      if (query.keys.any((key) => key != 'shift_date')) return null;
      final dateKey = (query['shift_date'] ?? '').isNotEmpty
          ? query['shift_date']!
          : 'today';
      return store.getRecord(OfflineCollections.cashierShift, dateKey);
    }

    if (path == '/accounts' || path == '/accounts/count') {
      if (!await _hasOrWarmed(store, OfflineCollections.account, 'accounts')) return null;
      final rows = await OfflineResolverDomains.accountsInScope(store, query);
      if (path == '/accounts/count') return rows.length;
      rows.sort((a, b) => _num(a['id']).compareTo(_num(b['id'])));
      return _page(rows, query);
    }

    if (_accountById.firstMatch(path) case final m?) {
      return store.getRecord(OfflineCollections.account, m.group(1)!);
    }

    if (path == '/payment-documents') {
      if (!await store.hasCollection(OfflineCollections.paymentDocument) && await store.warmedAt('payment_documents_full') == null) {
        return null;
      }
      var rows = await OfflineResolverDomains.paymentDocuments(store, query);
      rows = _filterDocs(rows, query);
      if (rows.isEmpty && await store.warmedAt('payment_documents_full') == null &&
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
      if (!await store.hasCollection(OfflineCollections.paymentDocument) && await store.warmedAt('payment_documents_full') == null) {
        return null;
      }
      var rows = await OfflineResolverDomains.paymentDocuments(store, query);
      rows = _filterDocs(rows, query);
      if (rows.isEmpty && await store.warmedAt('payment_documents_full') == null &&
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

    if (path == '/locations' || path == '/locations/count') {
      final rows = await store.getSavedLocationsAsApiJson(
        query: query['q'],
        assignedOnly: query['assigned_only'] == 'true',
        unassignedOnly: query['unassigned_only'] == 'true',
      );
      if (rows.isEmpty && await store.warmedAt('locations') == null &&
          await store.warmedAt('all') == null) {
        return null;
      }
      final balance = query['off_balance'] ?? 'exclude';
      if (balance != 'all') {
        rows.removeWhere((row) => (row['is_off_balance'] == true) != (balance == 'only'));
      }
      if (path == '/locations/count') return rows.length;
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
        final details = buildFallbackDocDetails(doc);
        await OfflineResolverDomains.applyPenalties(store, int.parse(m[1]!), details);
        // В списке ПД нет приглашения. При первом открытии без сети
        // персональный QR берём из отдельно предзагруженного Л/С.
        final accountId = _int(doc['account_id']);
        if (accountId != null && _inviteToken(doc).isEmpty) {
          final account = await store.getRecord(OfflineCollections.account, '$accountId');
          if (account != null && _int(account['id']) == accountId) {
            final token = _inviteToken(account);
            if (token.isNotEmpty) details['account_qr_invite_token'] = token;
          }
        }
        return details;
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
    if (path == '/payment-documents/reports/presets' && data is List) {
      final existing = await store.getRecords('custom_report_preset');
      final dirty = {for (final r in existing) if (r['_local_pending'] == true && r['id'] is int) r['id'] as int};
      await store.replaceRecords('custom_report_preset',
          idRecords(data).where((r) => !dirty.contains(int.tryParse(r.id))).toList(), preserve: dirty);
      await store.markWarmed('presets');
    } else if (path == '/accounts' && data is List) {
      final locationId = int.tryParse(query['location_id'] ?? '');
      final skip = int.tryParse(query['skip'] ?? '') ?? 0;
      final limit = int.tryParse(query['limit'] ?? '') ?? 5000;
      final dirty = await store.pendingAccountIds();
      final records = accountRecords(data)
          .where((r) => !dirty.contains(int.tryParse(r.id))).toList();
      // Полный список дома (первая и единственная страница) — заменяем
      // целиком, чтобы ушли счета, удалённые на сервере.
      final complete = query.keys.every(const {'location_id', 'skip', 'limit'}.contains);
      if (complete && locationId != null && skip == 0 && data.length < limit) {
        await store.replaceRecords(OfflineCollections.account, records,
            parentId: locationId, preserve: dirty);
      } else {
        await store.putRecords(OfflineCollections.account, records);
      }
    } else if (_accountById.hasMatch(path) && data is Map<String, dynamic>) {
      if (!(await store.pendingAccountIds()).contains(_int(data['id']))) {
        await store.putRecords(OfflineCollections.account, accountRecords([data]));
      }
    } else if (path == '/management-companies' && data is List) {
      final skip = int.tryParse(query['skip'] ?? '') ?? 0;
      final limit = int.tryParse(query['limit'] ?? '') ?? 1000;
      if (skip == 0 && data.length < limit && query.keys.every(const {'skip','limit'}.contains)) {
        await store.replaceRecords(OfflineCollections.managementCompany, idRecords(data));
      } else {
        await store.putRecords(OfflineCollections.managementCompany, idRecords(data));
      }
    } else if (path == '/org-requisites/default' && data is Map<String, dynamic>) {
      await store.putRecords(
          OfflineCollections.orgRequisites, [OfflineRecord('default', data)]);
    } else if (path == '/org-requisites' && data is List) {
      await store.putRecords(OfflineCollections.orgRequisites, idRecords(data));
    } else if (path == '/tariffs' && data is List) {
      if (query['active_only'] == 'false' && query.keys.every((k) => k == 'active_only')) {
        await store.replaceRecords(OfflineCollections.tariff, idRecords(data));
      } else {
        await store.putRecords(OfflineCollections.tariff, idRecords(data));
      }
    } else if (path == '/extra-services') {
      final List<dynamic>? items = data is List
          ? data
          : (data is Map && data['items'] is List ? data['items'] as List : null);
      if (items != null) {
        if (query.keys.every((k) => k == 'active_only') && query['active_only'] != 'true' &&
            (data is! Map || data['total'] == items.length)) {
          await store.replaceRecords(OfflineCollections.extraService, idRecords(items));
        } else {
          await store.putRecords(OfflineCollections.extraService, idRecords(items));
        }
      }
    } else if (path == '/payment-documents' &&
        data is Map &&
        data['items'] is List) {
      await store.putRecords(
        OfflineCollections.paymentDocument,
        paymentDocRecords(data['items'] as List),
      );
    } else if (path == '/payment-documents/reports/cashier-shift' &&
        query.keys.every((key) => key == 'shift_date') &&
        data is Map<String, dynamic>) {
      final dateKey = (query['shift_date'] ?? '').isNotEmpty
          ? query['shift_date']!
          : 'today';
      await store.putRecords(
          OfflineCollections.cashierShift, [OfflineRecord(dateKey, data)]);
    }
    await OfflineResolverDomains.absorb(store, path, query, data);
  }

  static String _inviteToken(Map<String, dynamic> data) {
    final token = data['account_qr_invite_token']?.toString().trim() ?? '';
    return token.isNotEmpty ? token : data['qr_invite_token']?.toString().trim() ?? '';
  }

  /// Собирает базовую карточку платёжного документа офлайн, если детальный
  /// эндпоинт `/details` ещё не открывался онлайн, но сам документ предзагружен.
  static Map<String, dynamic> buildFallbackDocDetails(Map<String, dynamic> doc) {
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

}
