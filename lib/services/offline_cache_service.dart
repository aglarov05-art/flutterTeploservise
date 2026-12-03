import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/permission_key.dart';
import '../repositories/sync_repository.dart';
import '../utils/app_logger.dart';
import 'background_process_gate.dart';
import 'base_api_service.dart';
import 'boiler_house_service.dart';
import 'incident_service.dart';
import 'location_service.dart';
import 'offline_cache_interceptor.dart';
import 'offline_cache_store.dart';
import 'permission_service.dart';
import 'user_service.dart';

/// Прогресс фоновой предзагрузки базы на устройство для работы без интернета.
class OfflineWarmProgress {
  final bool running;
  final int doneSections;
  final int totalSections;
  final String currentLabel;
  final int downloadedAccounts;
  final int downloadedDocs;
  final String? lastError;

  const OfflineWarmProgress({
    this.running = false,
    this.doneSections = 0,
    this.totalSections = 0,
    this.currentLabel = '',
    this.downloadedAccounts = 0,
    this.downloadedDocs = 0,
    this.lastError,
  });

  double? get fraction =>
      totalSections > 0 ? (doneSections / totalSections).clamp(0.0, 1.0) : null;
}

final offlineCacheServiceProvider = Provider<OfflineCacheService>((ref) {
  final gate = ref.read(backgroundProcessGateProvider);
  final service = OfflineCacheService(
    dio: ref.watch(dioProvider),
    store: ref.watch(offlineCacheStoreProvider),
    repository: ref.watch(syncRepositoryProvider),
    hasPermission: (key) => ref.read(permissionStateProvider).hasPermission(key),
    permissionsLoaded: () => ref.read(permissionStateProvider).isLoaded,
    isBackgroundAllowed: () => gate.isBackgroundWorkAllowed,
    refreshProfile: () async {
      ref.invalidate(currentUserProvider);
      await ref.read(currentUserProvider.future);
    },
    warmBoilerHouses: () async {
      await ref.read(boilerHouseServiceProvider).getAllBoilerHouses();
    },
    warmLocations: () async {
      await ref.read(locationServiceProvider).getAllSavedLocations();
    },
    warmIncidents: () async {
      await ref.read(incidentServiceProvider).getAllIncidents();
    },
  );
  gate.registerPauseHook('offline_cache_service', (_) => service.cancel());
  ref.onDispose(() {
    gate.unregisterPauseHook('offline_cache_service');
    service.dispose();
  });
  return service;
});

/// Когда офлайн-данные последний раз полностью обновлялись (null — ни
/// разу). Для баннера «Данные актуальны на …».
final offlineCacheFreshnessProvider = StreamProvider<DateTime?>((ref) {
  return ref.watch(offlineCacheStoreProvider).watchWarmedAt(OfflineCacheService.allKey);
});

/// Предзагрузка данных для работы без сети.
///
/// Порционно (с паузами между страницами, не нагружая UI и сервер) скачивает
/// на устройство котельные, дома, инциденты, лицевые счета, последние платёжные
/// документы, справочники кассы, УК и сотрудников.
/// Каждый раздел независим: отказ одного (нет права, ошибка сервера) не
/// мешает остальным.
class OfflineCacheService {
  final Dio _dio;
  final OfflineCacheStore _store;
  final SyncRepository _repository;
  final bool Function(String key) _hasPermission;
  final bool Function() _permissionsLoaded;
  final bool Function() _isBackgroundAllowed;
  final Future<void> Function() _refreshProfile;
  final Future<void> Function()? _warmBoilerHousesFn;
  final Future<void> Function()? _warmLocationsFn;
  final Future<void> Function()? _warmIncidentsFn;

  final ValueNotifier<OfflineWarmProgress> progress =
      ValueNotifier(const OfflineWarmProgress());

  OfflineCacheService({
    required Dio dio,
    required OfflineCacheStore store,
    required SyncRepository repository,
    required bool Function(String key) hasPermission,
    bool Function()? permissionsLoaded,
    bool Function()? isBackgroundAllowed,
    required Future<void> Function() refreshProfile,
    Future<void> Function()? warmBoilerHouses,
    Future<void> Function()? warmLocations,
    Future<void> Function()? warmIncidents,
  })  : _dio = dio,
        _store = store,
        _repository = repository,
        _hasPermission = hasPermission,
        _permissionsLoaded = permissionsLoaded ?? (() => true),
        _isBackgroundAllowed = isBackgroundAllowed ?? (() => true),
        _refreshProfile = refreshProfile,
        _warmBoilerHousesFn = warmBoilerHouses,
        _warmLocationsFn = warmLocations,
        _warmIncidentsFn = warmIncidents;

  static const allKey = 'all';

  /// Чаще не обновляем автоматически, если число записей не изменилось.
  static const minInterval = Duration(minutes: 30);

  /// Старше этого офлайн-данные считаются устаревшими (предупреждение).
  static const staleAfter = Duration(hours: 24);

  /// Размер порций при фоновой загрузке («потихоньку», без таймаутов и фризов).
  static const _accountsPage = 1000;
  static const _docsPage = 500;
  static const _pageYield = Duration(milliseconds: 60);

  Future<void>? _running;
  bool _cancelled = false;
  bool _disposed = false;
  int _downloadedAccounts = 0;
  int _downloadedDocs = 0;
  int _doneSections = 0;
  int _totalSections = 0;
  String? _lastError;

  /// Немедленно прерывает текущий прогрев (при обрыве сети или logout).
  void cancel() {
    _cancelled = true;
  }

  bool get _isAborted => _disposed || _cancelled || !_isBackgroundAllowed();

  /// [force] — не смотреть на [minInterval] (кнопка «Обновить сейчас»,
  /// восстановление сети или включение офлайн-права).
  Future<void> warmCache({bool force = false}) {
    return _running ??= _warm(force).whenComplete(() => _running = null);
  }

  bool get isRunning => _running != null;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _cancelled = true;
    progress.dispose();
  }

  void _emitProgress(String label, {bool running = true}) {
    if (_disposed) return;
    progress.value = OfflineWarmProgress(
      running: running,
      doneSections: _doneSections,
      totalSections: _totalSections,
      currentLabel: label,
      downloadedAccounts: _downloadedAccounts,
      downloadedDocs: _downloadedDocs,
      lastError: _lastError,
    );
  }

  Future<void> _warm(bool force) async {
    // КРИТИЧНО: нельзя прогревать кэш, пока права не загружены!
    // Иначе каждый `_hasPermission(...)` вернёт false, все разделы молча
    // пропустятся с 0 записей, а `markWarmed('all')` пометит пустой кэш
    // «актуальным» на 30 минут.
    if (!_permissionsLoaded()) {
      logDebug('📦 [OfflineCache] Warm deferred — permissions not loaded yet');
      return;
    }
    if (!_isBackgroundAllowed()) {
      logDebug('📦 [OfflineCache] Warm skipped — BackgroundProcessGate paused');
      return;
    }

    _cancelled = false;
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
    _downloadedAccounts = 0;
    _downloadedDocs = 0;
    _doneSections = 0;
    _lastError = null;

    final steps = <(String key, String label, Future<void> Function() body)>[
      ('profile', 'Профиль', _refreshProfile),
      if (_warmBoilerHousesFn != null)
        ('boiler_houses', 'Котельные', _warmBoilerHousesFn),
      if (_warmLocationsFn != null)
        ('locations', 'Дома', _warmLocationsFn),
      if (_warmIncidentsFn != null)
        ('incidents', 'Инциденты', _warmIncidentsFn),
      ('org_requisites', 'Реквизиты', _warmOrgRequisites),
      ('tariffs', 'Тарифы и услуги', _warmTariffs),
      ('cashier_shift', 'Кассовая смена', _warmCashierShift),
      ('accounts', 'Лицевые счета', _warmAccounts),
      ('payment_documents', 'Платёжные документы', _warmPaymentDocs),
      ('management_companies', 'Управляющие компании', _warmManagementCompanies),
      ('users', 'Сотрудники', _warmUsers),
    ];

    _totalSections = steps.length;
    logDebug('📦 [OfflineCache] Warming (${steps.length} sections, force=$force)...');

    final results = <bool>[];
    for (final (key, label, body) in steps) {
      if (_isAborted) {
        logDebug('📦 [OfflineCache] Warm aborted before section "$key"');
        results.add(false);
        break;
      }
      _emitProgress(label);
      final ok = await _section(key, body);
      results.add(ok);
      _doneSections++;
      _emitProgress(label);
    }

    if (!_isAborted) {
      await _store.pruneHttp();
    }

    // «Обновлено» ставится, только если всё, что положено пользователю,
    // загрузилось без прерывания: иначе баннер обещал бы актуальность, которой нет.
    if (!_isAborted && results.length == steps.length && results.every((ok) => ok)) {
      await _store.markWarmed(allKey);
    }

    _emitProgress('', running: false);
    logDebug('📦 [OfflineCache] Warm finished in ${stopwatch.elapsedMilliseconds} ms '
        '(${results.where((ok) => ok).length}/${results.length} sections, '
        'accounts=$_downloadedAccounts, docs=$_downloadedDocs)');
  }

  /// Лёгкий прогрев справочников кассы (реквизиты организации для чеков/QR,
  /// тарифы, допуслуги и текущая смена) — выполняется для ВСЕХ авторизованных
  /// пользователей (Resilient Online-First), независимо от `canEditOffline`.
  Future<void> warmResilientEssentials() async {
    if (!_permissionsLoaded()) return;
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
  /// [minInterval] не стоит.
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
      final localDocs = await _store.countServerRecords(OfflineCollections.paymentDocument);
      final serverDocs = counts['payment_document_accounts'];
      if (serverDocs is int && serverDocs != localDocs && (localDocs > 0 || serverDocs > 0)) {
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
      if (_isAborted) return false;
      await _store.markWarmed(name);
      return true;
    } catch (e) {
      _lastError = '$name: $e';
      logDebug('⚠️ [OfflineCache] $name failed: $e');
      return false;
    }
  }

  Options get _noStore => Options(
        receiveTimeout: const Duration(seconds: 60),
        extra: const {offlineNoStoreExtraKey: true},
      );

  Future<void> _warmAccounts() async {
    if (!_hasPermission(PermissionKey.accountRead)) return;
    final startedAt = DateTime.now();
    // Счета с неотправленной правкой не перезаписываем: на экране должна
    // оставаться правка, пока она не ушла на сервер.
    final dirty = await _pendingIds('account');
    var skip = 0;
    while (true) {
      if (_isAborted) return;
      final response = await _dio.get(
        '/accounts/',
        queryParameters: {'skip': skip, 'limit': _accountsPage},
        options: _noStore,
      );
      if (_isAborted) return;
      if (response.extra[offlineCacheExtraKey] == true) {
        throw StateError('Offline cache response during accounts warm');
      }
      if (response.data is! List) {
        throw const FormatException('Invalid accounts warm payload');
      }
      final page = response.data as List;
      final records = OfflineResolver.accountRecords(page)
          .where((r) => !dirty.contains(int.tryParse(r.id)))
          .toList();
      await _store.putRecords(OfflineCollections.account, records);
      _downloadedAccounts += page.length;
      _emitProgress('Лицевые счета ($_downloadedAccounts)');
      if (page.length < _accountsPage) break;
      skip += _accountsPage;
      await Future<void>.delayed(_pageYield);
    }
    if (_isAborted) return;
    // Пропущенные «грязные» счета освежаем отметкой времени, чтобы очистка
    // ниже их не тронула.
    for (final id in dirty) {
      await _store.mergeRecord(OfflineCollections.account, '$id', const {});
    }
    // Всё, что не обновилось в этом проходе, на сервере удалено.
    // Запас 2 сек защищает от округления DateTime до секунд в SQLite/Drift.
    await _store.replaceRecords(
      OfflineCollections.account,
      const [],
      olderThan: startedAt.subtract(const Duration(seconds: 2)),
    );
  }

  /// Только последний период каждого счёта: это и есть текущий долг,
  /// а вся история по всем счетам — сотни тысяч строк.
  Future<void> _warmPaymentDocs() async {
    if (!_hasPermission(PermissionKey.accountRead)) return;
    final startedAt = DateTime.now();
    var skip = 0;
    while (true) {
      if (_isAborted) return;
      final response = await _dio.get(
        '/payment-documents/',
        queryParameters: {
          'latest_only': true,
          'sort_by': 'account_number',
          'sort_order': 'asc',
          'skip': skip,
          'limit': _docsPage,
        },
        options: _noStore,
      );
      if (_isAborted) return;
      if (response.extra[offlineCacheExtraKey] == true) {
        throw StateError('Offline cache response during payment_documents warm');
      }
      final data = response.data;
      if (data is! Map || data['items'] is! List) {
        throw const FormatException('Invalid payment_documents warm payload');
      }
      final items = data['items'] as List;
      await _store.putRecords(
        OfflineCollections.paymentDocument,
        OfflineResolver.paymentDocRecords(items),
      );
      _downloadedDocs += items.length;
      _emitProgress('Платёжные документы ($_downloadedDocs)');
      if (items.length < _docsPage) break;
      skip += _docsPage;
      await Future<void>.delayed(_pageYield);
    }
    if (_isAborted) return;
    await _store.replaceRecords(
      OfflineCollections.paymentDocument,
      const [],
      olderThan: startedAt.subtract(const Duration(seconds: 2)),
    );

    // Заодно прогреваем справочники фильтров экрана «Платёжные документы» в HTTP-кэш.
    try {
      await _dio.get('/payment-documents/periods');
    } catch (_) {}
    try {
      await _dio.get('/payment-documents/locations');
    } catch (_) {}
  }

  Future<void> _warmManagementCompanies() async {
    if (!_hasPermission(PermissionKey.managementCompanyRead)) return;
    final response = await _dio.get('/management-companies/', options: _noStore);
    await _store.replaceRecords(
      OfflineCollections.managementCompany,
      OfflineResolver.idRecords(response.data as List),
    );
  }

  Future<void> _warmUsers() async {
    if (!_hasPermission(PermissionKey.userRead)) return;
    final response = await _dio.get('/users/', options: _noStore);
    await _store.replaceRecords(
      OfflineCollections.user,
      OfflineResolver.idRecords(response.data as List),
    );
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
      final raw = resp.data;
      final List<dynamic>? items = raw is List
          ? raw
          : (raw is Map && raw['items'] is List ? raw['items'] as List : null);
      if (items != null) {
        await _store.replaceRecords(
          OfflineCollections.extraService,
          OfflineResolver.idRecords(items),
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
