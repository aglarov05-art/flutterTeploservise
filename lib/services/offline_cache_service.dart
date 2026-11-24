import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/permission_key.dart';
import '../repositories/sync_repository.dart';
import '../utils/app_logger.dart';
import 'base_api_service.dart';
import 'offline_cache_interceptor.dart';
import 'offline_cache_store.dart';
import 'permission_service.dart';
import 'user_service.dart';

final offlineCacheServiceProvider = Provider<OfflineCacheService>((ref) {
  return OfflineCacheService(
    dio: ref.watch(dioProvider),
    store: ref.watch(offlineCacheStoreProvider),
    repository: ref.watch(syncRepositoryProvider),
    hasPermission: (key) => ref.read(permissionStateProvider).hasPermission(key),
    refreshProfile: () async {
      ref.invalidate(currentUserProvider);
      await ref.read(currentUserProvider.future);
    },
  );
});

/// Когда офлайн-данные последний раз полностью обновлялись (null — ни
/// разу). Для баннера «Данные актуальны на …».
final offlineCacheFreshnessProvider = StreamProvider<DateTime?>((ref) {
  return ref.watch(offlineCacheStoreProvider).watchWarmedAt(OfflineCacheService.allKey);
});

/// Предзагрузка данных для работы без сети (фаза 2).
///
/// Инциденты, котельные и дома уже живут в Drift и обновляются WebSocket
/// и догоняющей синхронизацией. Здесь — то, что экраны читают напрямую из
/// API: лицевые счета, последние платёжные документы, УК и пользователи.
/// Каждый раздел независим: отказ одного (нет права, ошибка сервера) не
/// мешает остальным.
class OfflineCacheService {
  final Dio _dio;
  final OfflineCacheStore _store;
  final SyncRepository _repository;
  final bool Function(String key) _hasPermission;
  final Future<void> Function() _refreshProfile;

  OfflineCacheService({
    required Dio dio,
    required OfflineCacheStore store,
    required SyncRepository repository,
    required bool Function(String key) hasPermission,
    required Future<void> Function() refreshProfile,
  })  : _dio = dio,
        _store = store,
        _repository = repository,
        _hasPermission = hasPermission,
        _refreshProfile = refreshProfile;

  static const allKey = 'all';

  /// Чаще не обновляем: полная выгрузка счетов — тысячи строк.
  static const minInterval = Duration(minutes: 30);

  /// Старше этого офлайн-данные считаются устаревшими (предупреждение).
  static const staleAfter = Duration(hours: 24);

  static const _accountsPage = 5000;
  static const _docsPage = 2000;

  Future<void>? _running;

  /// [force] — не смотреть на [minInterval] (кнопка «Обновить сейчас»).
  Future<void> warmCache({bool force = false}) {
    return _running ??= _warm(force).whenComplete(() => _running = null);
  }

  bool get isRunning => _running != null;

  Future<void> _warm(bool force) async {
    if (!force) {
      final last = await _store.warmedAt(allKey);
      if (last != null &&
          DateTime.now().difference(last) < minInterval &&
          !await _serverDiffers()) {
        logDebug('📦 [OfflineCache] Warm skipped — fresh (${last.toLocal()})');
        return;
      }
    }

    final stopwatch = Stopwatch()..start();
    logDebug('📦 [OfflineCache] Warming...');
    final results = await Future.wait([
      _section('profile', _refreshProfile),
      _section('org_requisites', _warmOrgRequisites),
      _section('tariffs', _warmTariffs),
      _section('cashier_shift', _warmCashierShift),
      _section('accounts', _warmAccounts),
      _section('payment_documents', _warmPaymentDocs),
      _section('management_companies', _warmManagementCompanies),
      _section('users', _warmUsers),
    ]);
    await _store.pruneHttp();

    // «Обновлено» ставится, только если всё, что положено пользователю,
    // загрузилось: иначе баннер обещал бы актуальность, которой нет.
    if (results.every((ok) => ok)) await _store.markWarmed(allKey);
    logDebug('📦 [OfflineCache] Warm finished in ${stopwatch.elapsedMilliseconds} ms '
        '(${results.where((ok) => ok).length}/${results.length} sections)');
  }

  /// Лёгкий прогрев справочников кассы (реквизиты организации для чеков/QR,
  /// тарифы, допуслуги и текущая смена) — выполняется для ВСЕХ авторизованных
  /// пользователей (Resilient Online-First), независимо от `canEditOffline`.
  Future<void> warmResilientEssentials() async {
    try {
      await Future.wait([
        _section('org_requisites', _warmOrgRequisites),
        _section('tariffs', _warmTariffs),
        _section('cashier_shift', _warmCashierShift),
      ]);
    } catch (e) {
      logDebug('⚠️ [OfflineCache] Essentials warm failed: $e');
    }
  }

  /// Сверка с /sync/status (фаза 8): число счетов на сервере не совпадает
  /// с предзагруженным — кто-то добавил или удалил счета, ждать
  /// [minInterval] не стоит. Сводка — один лёгкий запрос вместо выгрузки.
  /// Ошибка сверки (старый сервер без /sync/status) — «не отличается».
  Future<bool> _serverDiffers() async {
    if (!_hasPermission(PermissionKey.accountRead)) return false;
    try {
      final response = await _dio.get('/sync/status', options: _noStore);
      final counts = (response.data as Map)['entity_counts'] as Map?;
      if (counts == null) return false;
      final serverAccounts = counts['accounts'];
      final localAccounts = await _store.countServerRecords(OfflineCollections.account);
      if (serverAccounts is int && serverAccounts != localAccounts) {
        logDebug('📦 [OfflineCache] Accounts changed on server: $serverAccounts vs $localAccounts');
        return true;
      }
      // Документы сверяем, только если они вообще предзагружаются: роли без
      // доступа к начислениям сервер отдаёт пустой список, и счётчики не
      // сойдутся никогда.
      final localDocs = await _store.countServerRecords(OfflineCollections.paymentDocument);
      final serverDocs = counts['payment_document_accounts'];
      if (localDocs > 0 && serverDocs is int && serverDocs != localDocs) {
        logDebug('📦 [OfflineCache] Payment documents changed: $serverDocs vs $localDocs');
        return true;
      }
    } catch (e) {
      logDebug('⚠️ [OfflineCache] /sync/status check failed: $e');
    }
    return false;
  }

  Future<bool> _section(String name, Future<void> Function() body) async {
    try {
      await body();
      await _store.markWarmed(name);
      return true;
    } catch (e) {
      logDebug('⚠️ [OfflineCache] $name failed: $e');
      return false;
    }
  }

  Options get _noStore => Options(extra: {offlineNoStoreExtraKey: true});

  Future<void> _warmAccounts() async {
    if (!_hasPermission(PermissionKey.accountRead)) return;
    final startedAt = DateTime.now();
    // Счета с неотправленной правкой не перезаписываем: на экране должна
    // оставаться правка, пока она не ушла на сервер.
    final dirty = await _pendingIds('account');
    var skip = 0;
    while (true) {
      final response = await _dio.get('/accounts/',
          queryParameters: {'skip': skip, 'limit': _accountsPage}, options: _noStore);
      final page = response.data as List;
      final records = OfflineResolver.accountRecords(page)
          .where((r) => !dirty.contains(int.tryParse(r.id)))
          .toList();
      await _store.putRecords(OfflineCollections.account, records);
      if (page.length < _accountsPage) break;
      skip += _accountsPage;
    }
    // Пропущенные «грязные» счета освежаем отметкой времени, чтобы очистка
    // ниже их не тронула.
    for (final id in dirty) {
      await _store.mergeRecord(OfflineCollections.account, '$id', const {});
    }
    // Всё, что не обновилось в этом проходе, на сервере удалено.
    await _store.replaceRecords(OfflineCollections.account, const [], olderThan: startedAt);
  }

  /// Только последний период каждого счёта: это и есть текущий долг,
  /// а вся история по всем счетам — сотни тысяч строк.
  Future<void> _warmPaymentDocs() async {
    if (!_hasPermission(PermissionKey.accountRead)) return;
    final startedAt = DateTime.now();
    var skip = 0;
    while (true) {
      final response = await _dio.get('/payment-documents/',
          queryParameters: {
            'latest_only': true,
            'sort_by': 'account_number',
            'sort_order': 'asc',
            'skip': skip,
            'limit': _docsPage,
          },
          options: _noStore);
      final data = response.data;
      // Для ролей без доступа к начислениям сервер отвечает пустым списком.
      if (data is! Map) break;
      final items = (data['items'] as List?) ?? const [];
      await _store.putRecords(
          OfflineCollections.paymentDocument, OfflineResolver.paymentDocRecords(items));
      if (items.length < _docsPage) break;
      skip += _docsPage;
    }
    await _store.replaceRecords(OfflineCollections.paymentDocument, const [],
        olderThan: startedAt);
  }

  Future<void> _warmManagementCompanies() async {
    if (!_hasPermission(PermissionKey.managementCompanyRead)) return;
    final response = await _dio.get('/management-companies/', options: _noStore);
    await _store.replaceRecords(OfflineCollections.managementCompany,
        OfflineResolver.idRecords(response.data as List));
  }

  Future<void> _warmUsers() async {
    if (!_hasPermission(PermissionKey.userRead)) return;
    final response = await _dio.get('/users/', options: _noStore);
    await _store.replaceRecords(
        OfflineCollections.user, OfflineResolver.idRecords(response.data as List));
  }

  Future<void> _warmOrgRequisites() async {
    if (!_hasPermission(PermissionKey.accountRead)) return;
    final defResp = await _dio.get('/org-requisites/default', options: _noStore);
    if (defResp.data is Map<String, dynamic>) {
      await _store.putRecords(
        OfflineCollections.orgRequisites,
        [OfflineRecord('default', defResp.data as Map<String, dynamic>)],
      );
    }
    try {
      final listResp = await _dio.get('/org-requisites/', options: _noStore);
      if (listResp.data is List) {
        await _store.putRecords(
          OfflineCollections.orgRequisites,
          OfflineResolver.idRecords(listResp.data as List),
        );
      }
    } catch (_) {
      // /org-requisites/default уже сохранён
    }
  }

  Future<void> _warmTariffs() async {
    if (!_hasPermission(PermissionKey.accountRead)) return;
    try {
      final resp = await _dio.get('/tariffs/', options: _noStore);
      if (resp.data is List) {
        await _store.replaceRecords(
          OfflineCollections.tariff,
          OfflineResolver.idRecords(resp.data as List),
        );
      }
    } catch (_) {}
    try {
      final resp = await _dio.get('/extra-services/', options: _noStore);
      if (resp.data is List) {
        await _store.replaceRecords(
          OfflineCollections.extraService,
          OfflineResolver.idRecords(resp.data as List),
        );
      }
    } catch (_) {}
  }

  Future<void> _warmCashierShift() async {
    if (!_hasPermission(PermissionKey.reportRead)) return;
    try {
      final resp = await _dio.get(
        '/payment-documents/reports/cashier-shift',
        options: _noStore,
      );
      if (resp.data is Map<String, dynamic>) {
        await _store.putRecords(
          OfflineCollections.cashierShift,
          [OfflineRecord('today', resp.data as Map<String, dynamic>)],
        );
      }
    } catch (_) {}
    try {
      // Последние платежи тоже лягут в HTTP-кэш для офлайн-просмотра.
      await _dio.get(
        '/payment-documents/reports/payments-register',
        queryParameters: {'limit': 100},
      );
    } catch (_) {}
  }

  Future<Set<int>> _pendingIds(String entityType) async {
    final changes = await _repository.getPendingChanges();
    return {
      for (final c in changes)
        if (c.entityType == entityType && c.entityId != null) c.entityId!,
    };
  }
}
