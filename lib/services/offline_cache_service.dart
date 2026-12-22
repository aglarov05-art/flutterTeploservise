import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:uuid/uuid.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/permission_key.dart';
import '../models/location_directory.dart';
import '../models/location_models.dart';
import '../utils/api_json.dart';
import '../repositories/sync_repository.dart';
import '../utils/app_logger.dart';
import 'background_process_gate.dart';
import 'base_api_service.dart';
import 'offline_billing.dart';
import 'boiler_house_service.dart';
import 'incident_service.dart';
import 'equipment_service.dart';
import 'heating_network_service.dart';
import 'retry_interceptor.dart';
import 'realtime_scopes.dart';
import 'tenant_service.dart';
import 'location_service.dart';
import 'offline_cache_interceptor.dart';
import 'snapshot_pagination.dart';
import 'offline_cache_store.dart';
import 'permission_service.dart';
import 'user_service.dart';

typedef _LocationManifest = ({
  int count,
  String? revision,
  String? legacy,
  bool delta,
  int? ids,
});
typedef _LocationProbe = ({
  bool current,
  Map<String, dynamic>? saved,
  _LocationManifest? manifest,
});

class _IncompleteLocationDelta implements Exception {
  const _IncompleteLocationDelta();
}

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

  double? get fraction => totalSections > 0 ? (doneSections / totalSections).clamp(0.0, 1.0) : null;
}

final Provider<OfflineCacheService> offlineCacheServiceProvider = Provider<OfflineCacheService>((ref) {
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
      await ref.read(locationServiceProvider).refreshMapLocations();
    },
    warmNetwork: () async {
      await ref.read(heatingNetworkServiceProvider).fetchFullNetwork();
    },
    warmEquipment: (id) async {
      await ref.read(equipmentServiceProvider).getBoilerHouseSummary(id, allowOfflineFallback: false);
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
/// на устройство котельные, дома, инциденты, лицевые счета, все платёжные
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
  final Future<void> Function()? warmNetwork;
  final Future<void> Function(int)? warmEquipment;

  final ValueNotifier<OfflineWarmProgress> progress = ValueNotifier(const OfflineWarmProgress());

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
    this.warmNetwork,
    this.warmEquipment,
  }) : _dio = dio,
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
  CancelToken? _token;
  bool _disposed = false;
  int _downloadedAccounts = 0;
  int _downloadedDocs = 0;
  int _doneSections = 0;
  int _totalSections = 0;
  String? _lastError;

  /// Немедленно прерывает текущий прогрев (при обрыве сети или logout).
  void cancel() {
    _locationCancellation++;
    _locationProbe = null;
    _cancelled = true;
    _token?.cancel('Остановлена предзагрузка');
  }

  bool get _hasReportAccess =>
      _hasPermission(PermissionKey.reportRead) ||
      _hasPermission(PermissionKey.accountRead) ||
      _hasPermission(PermissionKey.analyticsRead);

  bool get _isAborted => _disposed || _cancelled || !_isBackgroundAllowed();

  /// [force] — не смотреть на [minInterval] (кнопка «Обновить сейчас»,
  /// восстановление сети или включение офлайн-права).
  Future<void> warmCache({bool force = false}) {
    if (_disposed) return Future.value();
    final active = _running;
    if (active != null) {
      // При быстром переподключении предыдущая загрузка ещё завершает
      // очистку временных страниц, но уже не может продолжиться.
      if (_cancelled && force) return active.then((_) => warmCache(force: true));
      return active;
    }
    return _running = _warm(force).catchError((Object error, StackTrace trace) {
      _lastError = 'Загрузка прервана. Проверьте соединение и свободное место.';
      logDebug('⚠️ [OfflineCache] Не удалось завершить обновление: $error\n$trace');
    }).whenComplete(() {
      if (!_disposed && progress.value.running) {
        _lastError ??= 'Загрузка прервана';
        _emitProgress('', running: false);
      }
      _token = null;
      _running = null;
    });
  }

  bool get isRunning => _running != null;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    cancel();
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
    _token = CancelToken();
    final stopwatch = Stopwatch()..start();
    _downloadedAccounts = 0;
    _downloadedDocs = 0;
    _doneSections = 0;
    _totalSections = 0;
    _lastError = null;
    _emitProgress('Проверка изменений');
    Map? status;
    try {
      final response = await _dio.get('/sync/status', options: _noStore, cancelToken: _token);
      if (response.data is! Map || response.extra[offlineCacheExtraKey] == true) {
        throw const FormatException('Некорректный ответ /sync/status');
      }
      status = response.data as Map;
    } catch (e) {
      // Старые серверы не поддерживают /sync/status — используем обычные GET.
      if (e is! DioException || e.response?.statusCode != 404) {
        _lastError = 'Не удалось проверить изменения на сервере';
        logDebug('⚠️ [OfflineCache] /sync/status failed: $e');
      }
    }
    if (_isAborted || status == null && _lastError != null) {
      _emitProgress('', running: false);
      return;
    }
    final sections = status?['sections'] is Map ? status!['sections'] as Map : null;
    final changes = <String>{};
    if (sections != null) {
      // Разрешённые разделы определяет сервер по правам в текущей организации.
      await _store.checkAccess({
        for (final entry in OfflineCollections.bootstrap.entries) entry.value.$1: sections[entry.key] is Map,
        OfflineCollections.tariff: sections['tariffs'] is Map,
        OfflineCollections.extraService: sections['extra_services'] is Map,
        OfflineCollections.orgRequisites: sections['org_requisites'] is Map,
        OfflineCollections.user: _hasPermission(PermissionKey.userRead),
        OfflineCollections.managementCompany: _hasPermission(PermissionKey.managementCompanyRead),
        OfflineCollections.cashierShift: _hasReportAccess,
        'custom_report_preset': _hasReportAccess,
      });
      for (final name in OfflineCollections.bootstrap.keys) {
        if (_isAborted) break;
        final info = sections[name];
        // force обходит таймер. Неизменные годы ПД при переподключении
        // повторно передавать не нужно.
        if (info is Map && !await _store.matchesRevision(name, info)) changes.add(name);
      }
    }
    if (!force && changes.isEmpty && _lastError == null) {
      final last = await _store.warmedAt(allKey);
      if (last != null &&
          DateTime.now().difference(last) < minInterval &&
          (sections != null || !await _legacyDiffers(status))) {
        _emitProgress('', running: false);
        return;
      }
    }

    final steps = <(String, String, Future<void> Function())>[
      ('profile', 'Профиль', _refreshProfile),
      if (_warmBoilerHousesFn != null && _hasPermission(PermissionKey.boilerHouseRead))
        ('boiler_houses', 'Котельные', _warmBoilerHousesFn),
      if (_warmLocationsFn != null && _hasPermission(PermissionKey.savedLocationRead))
        ('locations', 'Дома', warmLocations),
      if (_warmIncidentsFn != null && _hasPermission(PermissionKey.incidentRead))
        ('incidents', 'Инциденты', _warmIncidentsFn),
      if (_hasPermission(PermissionKey.accountRead)) ...[
        ('org_requisites', 'Реквизиты', _warmOrgRequisites),
        ('tariffs', 'Тарифы и услуги', _warmTariffs),
      ],
      if (_hasReportAccess) ('cashier_shift', 'Кассовая смена', _warmCashierShift),
      if (_hasReportAccess) ...[('billing_periods', 'Расчётные периоды', _warmPeriods)],
      if (sections == null && _hasPermission(PermissionKey.accountRead)) ...[
        ('accounts', 'Лицевые счета', _warmAccounts),
        ('payment_documents', 'Платёжные документы', _warmPaymentDocs),
      ],
      for (final name in changes)
        (name, OfflineCollections.bootstrap[name]!.$3, () => _bootstrap(name, sections![name] as Map)),
      if (_hasPermission(PermissionKey.managementCompanyRead))
        ('management_companies', 'Управляющие компании', _warmManagementCompanies),
      if (_hasPermission(PermissionKey.userRead)) ('users', 'Сотрудники', _warmUsers),
      ('catalogs', 'Справочники и настройки разделов', _warmCatalogs),
      if (sections?['incident_comments'] != null && _hasPermission(PermissionKey.incidentCommentRead))
        ('unread', 'Непрочитанные сообщения', () => _warmExact('/chat/unread-counts')),
      // Клиент карты читает граф и оборудование из своих таблиц Drift.
      if (warmNetwork != null &&
          _hasPermission(PermissionKey.heatingNetworkRead) &&
          (sections == null ||
              changes.contains('network_nodes') ||
              changes.contains('pipe_segments') ||
              await _store.warmedAt('heating_network') == null))
        ('heating_network', 'Карта теплосетей', warmNetwork!),
      if (_hasPermission(PermissionKey.heatingNetworkRead) || _hasPermission(PermissionKey.incidentRead))
        ('network_reports', 'Дежурства и аварийность', _warmNetworkReports),
      // Старые серверы не отдают паспорта постранично.
      if (warmEquipment != null &&
          sections?['equipment_components'] == null &&
          _hasPermission(PermissionKey.equipmentRead) &&
          (sections == null ||
              changes.contains('boiler_equipment') ||
              await _store.warmedAt('equipment') == null))
        ('equipment', 'Паспорта оборудования', () => _eachBoiler(warmEquipment!)),
      if (_hasPermission(PermissionKey.boilerHouseRead) || _hasPermission(PermissionKey.equipmentRead))
        ('digital_twin', 'Цифровые двойники', () => _warmTwins(changes, force: force)),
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
    if (!_isAborted && _lastError == null && results.length == steps.length && results.every((ok) => ok)) {
      final revision = status?['billing_revision'];
      if (revision is String && revision.isNotEmpty) {
        await _store.putRecords(OfflineBilling.revisionKey, [
          OfflineRecord('complete', {
            'revision': revision,
            'billing_resource_scopes': status?['billing_resource_scopes'],
          }),
        ]);
      } else {
        await _store.deleteRecord(OfflineBilling.revisionKey, 'complete');
      }
      await _store.markWarmed(allKey);
    }

    if (_isAborted) _lastError ??= 'Загрузка прервана';
    _emitProgress('', running: false);
    logDebug(
      '📦 [OfflineCache] Warm finished in ${stopwatch.elapsedMilliseconds} ms '
      '(${results.where((ok) => ok).length}/${results.length} sections, '
      'accounts=$_downloadedAccounts, docs=$_downloadedDocs)',
    );
  }

  /// Лёгкий прогрев справочников кассы (реквизиты организации для чеков/QR,
  /// тарифы, допуслуги и текущая смена) — выполняется для ВСЕХ авторизованных
  /// пользователей (Resilient Online-First), независимо от `canEditOffline`.
  Future<void> warmResilientEssentials() async {
    if (!_permissionsLoaded() || _disposed || !_isBackgroundAllowed()) return;
    if (_cancelled && _running != null) return;
    if (_cancelled) {
      _token = CancelToken();
      _cancelled = false;
    }
    try {
      await Future.wait([
        if (_hasPermission(PermissionKey.accountRead)) ...[
          _section('org_requisites', _warmOrgRequisites),
          _section('tariffs', _warmTariffs),
        ],
        if (_hasReportAccess) _section('cashier_shift', _warmCashierShift),
      ]);
    } catch (e) {
      logDebug('⚠️ [OfflineCache] Essentials warm failed: $e');
    }
  }

  // Only a complete snapshot has a checkpoint. A map-only refresh must never
  // advance it, even if it already applied some of the same websocket events.
  static const _locationSnapshots = 'offline_location_snapshots';
  static const _locationSnapshotId = 'directory-v1';
  static const _locationScope = 'saved_location';
  static const _locationPageSize = 500;
  Future<_LocationProbe>? _locationProbe;
  int _locationCancellation = 0;

  Future<_LocationManifest> _locationManifest({bool legacy = false}) async {
    final response = await _dio.get(
      '/locations/count',
      queryParameters: {
        'off_balance': 'all',
        'with_revision': true,
        'with_delta': true,
        if (legacy) 'with_legacy_revision': true,
      },
      options: _locationOptions,
      cancelToken: _locationToken,
    );
    _requireLocationServer(response);
    final data = response.data;
    final count = parseApiCount(data);
    final revision = data is Map ? data['revision'] : null;
    final delta = data is Map && data['supports_delta'] == true;
    final ids = delta ? data['ids'] : null;
    if (delta &&
        (revision is! String || revision.isEmpty || ids is! int || ids < 0 || (count == 0) != (ids == 0))) {
      throw const FormatException('Invalid house revision');
    }
    return (
      count: count,
      revision: revision is String && revision.isNotEmpty ? revision : null,
      legacy: delta && legacy ? data['legacy_revision'] as String? : null,
      delta: delta,
      ids: ids as int?,
    );
  }

  Options get _locationOptions => _noStore.copyWith(headers: const {'Cache-Control': 'no-store, no-cache'});

  CancelToken? get _locationToken => _token?.isCancelled == true ? null : _token;

  void _requireLocationServer(Response response) {
    if (response.extra[offlineCacheExtraKey] == true) {
      throw const SnapshotSuperseded(_locationScope);
    }
    if (response.statusCode != null && response.statusCode != 200) {
      throw DioException.badResponse(
        statusCode: response.statusCode!,
        requestOptions: response.requestOptions,
        response: response,
      );
    }
  }

  Future<({int count, int sum})> _storedLocationIds() async {
    // Exclude local creations and incident placeholders. SQLite computes both
    // values without transferring the list of IDs to the UI isolate.
    final row = await _store.database
        .customSelect(
          'SELECT COUNT(*) AS n, COALESCE(SUM(backend_id), 0) AS ids '
          'FROM saved_locations WHERE backend_id > 0 AND is_stub = 0',
        )
        .getSingle();
    return (count: row.read<int>('n'), sum: row.read<int>('ids'));
  }

  Future<Map<String, dynamic>?> _locationCheckpoint() =>
      _store.getRecord(_locationSnapshots, _locationSnapshotId);

  Future<void> _saveLocationCheckpoint(_LocationManifest manifest, int sum) =>
      _store.putRecords(_locationSnapshots, [
        OfflineRecord(_locationSnapshotId, {
          'revision': manifest.revision,
          'count': manifest.count,
          'ids': sum,
          if (manifest.delta) 'supports_delta': true,
        }),
      ]);

  /// Called inside the same transaction that installed all small-map rows.
  /// The caller already checked both server manifests around the full GET.
  Future<bool> recordSmallLocationSnapshot({
    required String revision,
    required int count,
    required int ids,
  }) async {
    if (_disposed ||
        !_permissionsLoaded() ||
        !_hasPermission(PermissionKey.savedLocationRead) ||
        revision.isEmpty ||
        count < 0 ||
        count > LocationDirectory.pageThreshold ||
        ids < 0) {
      return false;
    }
    final checkCurrent = _locationGuard(_repository.snapshotVersion(_locationScope));
    if ((await _repository.pendingIds(_locationScope)).any((id) => id > 0) ||
        await _storedLocationIds() != (count: count, sum: ids)) {
      return false;
    }
    checkCurrent();
    await _saveLocationCheckpoint((
      count: count,
      revision: revision,
      legacy: null,
      delta: true,
      ids: ids,
    ), ids);
    checkCurrent();
    return true;
  }

  void Function() _locationGuard(int version) {
    final session = TenantService.sessionGeneration;
    final cancellation = _locationCancellation;
    return () {
      if (_disposed ||
          !_isBackgroundAllowed() ||
          cancellation != _locationCancellation ||
          session != TenantService.sessionGeneration ||
          _repository.snapshotVersion(_locationScope) != version ||
          !_permissionsLoaded() ||
          !_hasPermission(PermissionKey.savedLocationRead)) {
        throw const SnapshotSuperseded(_locationScope);
      }
    };
  }

  /// The foreground can share a pending revision check with warmLocations.
  /// It never starts or waits for a full download on a cold device.
  Future<bool> tryRefreshLocationDelta() async {
    if (_disposed ||
        !_isBackgroundAllowed() ||
        (_cancelled && _running != null) ||
        !_permissionsLoaded() ||
        !_hasPermission(PermissionKey.savedLocationRead)) {
      return false;
    }
    final version = _repository.snapshotVersion(_locationScope);
    final checkCurrent = _locationGuard(version);
    final probe = await _probeLocations(version, checkCurrent);
    checkCurrent();
    return probe.current && probe.manifest?.delta == true;
  }

  Future<void> warmLocations() async {
    if (_isAborted) return;
    final version = _repository.snapshotVersion(_locationScope);
    final checkCurrent = _locationGuard(version);
    final probe = await _probeLocations(version, checkCurrent);
    checkCurrent();
    if (probe.current) return;
    if (probe.manifest == null && await _repository.watchMapDirectory().first == null) {
      // The map service handles small organisations on its own.
      checkCurrent();
      await _warmLocationsFn?.call();
      checkCurrent();
      if (await _repository.watchMapDirectory().first == null) return;
    }
    checkCurrent();
    final manifest = probe.manifest ?? await _locationManifest();
    checkCurrent();
    await _downloadLocations(version, checkCurrent, probe.saved, manifest);
  }

  Future<_LocationProbe> _probeLocations(int version, void Function() checkCurrent) {
    final active = _locationProbe;
    if (active != null) return active;
    late final Future<_LocationProbe> flight;
    flight = _checkLocationChanges(version, checkCurrent).whenComplete(() {
      if (identical(_locationProbe, flight)) _locationProbe = null;
    });
    return _locationProbe = flight;
  }

  Future<void> _requireNoLocalLocationEdits() async {
    if ((await _repository.pendingIds(_locationScope)).any((id) => id > 0)) {
      throw const SnapshotSuperseded(_locationScope);
    }
  }

  Future<_LocationProbe> _checkLocationChanges(int version, void Function() checkCurrent) async {
    final saved = await _locationCheckpoint();
    checkCurrent();
    final since = saved?['revision'];
    if (saved == null ||
        since is! String ||
        since.isEmpty ||
        saved['count'] is! int ||
        saved['ids'] is! int) {
      return (current: false, saved: saved, manifest: null);
    }
    final hasCursor = saved['supports_delta'] == true;
    for (var attempt = 0; ; attempt++) {
      late final _LocationManifest manifest;
      try {
        manifest = await _locationManifest(legacy: !hasCursor);
      } on DioException catch (error) {
        checkCurrent();
        if (error.response?.statusCode != 409 || attempt != 0) rethrow;
        continue;
      }
      checkCurrent();
      final sameRevision = hasCursor == manifest.delta
          ? since == manifest.revision
          : !hasCursor && since == manifest.legacy;
      if (sameRevision &&
          manifest.count == saved['count'] &&
          (!manifest.delta || manifest.ids == saved['ids'])) {
        final valid = await _repository.transaction(() async {
          final local = await _storedLocationIds();
          checkCurrent();
          if (local.count != manifest.count || local.sum != saved['ids']) {
            await _requireNoLocalLocationEdits();
            return false;
          }
          if (!mapEquals(saved, await _locationCheckpoint())) {
            throw const SnapshotSuperseded(_locationScope);
          }
          if (manifest.delta) {
            await _repository.refreshLocalMapDirectory(manifest.count, onlyIfMissing: hasCursor);
            if (!hasCursor) await _saveLocationCheckpoint(manifest, local.sum);
          }
          checkCurrent();
          return true;
        });
        return (current: valid, saved: saved, manifest: manifest);
      }
      if (!hasCursor || !manifest.delta || since == manifest.revision) {
        return (current: false, saved: saved, manifest: manifest);
      }
      // A concurrent websocket update can have changed local IDs already.
      // Compare only after replaying idempotent upserts and tombstones.
      try {
        await _downloadLocations(version, checkCurrent, saved, manifest, since: since);
        return (current: true, saved: saved, manifest: manifest);
      } on _IncompleteLocationDelta {
        // The failed transaction has rolled back. Only repair a demonstrably
        // damaged base. A bad page, pending edit or moving server revision
        // must never turn a short refresh into an unbounded download.
        checkCurrent();
        final local = await _storedLocationIds();
        if (local.count == saved['count'] && local.sum == saved['ids']) {
          throw const FormatException('Incomplete house changes');
        }
        await _requireNoLocalLocationEdits();
        if (await _locationManifest() != manifest || !mapEquals(saved, await _locationCheckpoint())) {
          throw const SnapshotSuperseded(_locationScope);
        }
        checkCurrent();
        return (current: false, saved: saved, manifest: manifest);
      } on DioException catch (error) {
        checkCurrent();
        if (error.response?.statusCode == 410) {
          return (current: false, saved: saved, manifest: manifest);
        }
        // Start over at the committed cursor, never at the last staged page.
        if (error.response?.statusCode != 409 || attempt != 0) rethrow;
      }
    }
  }

  /// A page is the sorted union of updated and removed IDs. Each array
  /// preserves that order, but IDs in the two arrays can interleave.
  int _validateLocationChanges(Map page, int after, String revision) {
    final items = page['items'];
    final deleted = page['deleted_ids'];
    final more = page['has_more'];
    if (page['revision'] != revision ||
        items is! List ||
        deleted is! List ||
        more is! bool ||
        items.length + deleted.length > _locationPageSize) {
      throw const FormatException('Invalid house changes');
    }
    final seen = <int>{};
    var last = after;
    for (final ids in [items.map((e) => e is Map ? e['id'] : null), deleted]) {
      var previous = after;
      for (final id in ids) {
        if (id is! int || id <= previous || !seen.add(id)) {
          throw const FormatException('Invalid order of house changes');
        }
        previous = id;
        if (id > last) last = id;
      }
    }
    if (page['next_after_id'] is! int || page['next_after_id'] != last || (more && last == after)) {
      throw const FormatException('Invalid house changes cursor');
    }
    return last;
  }

  Future<void> _downloadLocations(
    int version,
    void Function() checkCurrent,
    Map<String, dynamic>? saved,
    _LocationManifest manifest, {
    String? since,
  }) async {
    final delta = since != null;
    final stage = 'stage:${const Uuid().v4()}';
    final cursor = SnapshotCursor(limit: _locationPageSize);
    final ids = <int>[];
    int pages = 0, after = 0;
    try {
      while (true) {
        checkCurrent();
        final response = await _dio.get(
          delta ? '/locations/changes' : '/locations/',
          queryParameters: delta
              ? {'since': since, 'until': manifest.revision, 'after_id': after, 'limit': _locationPageSize}
              : {...cursor.parameters, 'off_balance': 'all', 'compact': true},
          options: _locationOptions,
          cancelToken: _locationToken,
        );
        checkCurrent();
        _requireLocationServer(response);
        final data = response.data;
        late final List items;
        late final List deleted;
        late final bool more;
        if (delta) {
          if (data is! Map) throw const FormatException('Invalid house changes');
          after = _validateLocationChanges(data, after, manifest.revision!);
          items = data['items'] as List;
          deleted = data['deleted_ids'] as List;
          more = data['has_more'] as bool;
        } else {
          if (data is! List) throw const FormatException('Invalid house snapshot');
          items = data;
          deleted = const [];
          more = cursor.advance(items);
          ids.addAll(items.map((r) => r['id'] as int));
          _emitProgress('Дома (${ids.length} из ${manifest.count})');
        }
        await _store.putRecords(stage, [
          OfflineRecord('${pages++}', {'items': items, if (delta) 'deleted_ids': deleted}),
        ]);
        if (!more) break;
        await Future<void>.delayed(_pageYield);
      }
      checkCurrent();
      if (!delta) {
        if (ids.length != manifest.count) {
          throw StateError('Неполный список домов (${ids.length} из ${manifest.count})');
        }
        if (manifest.revision != null) {
          final finalManifest = await _locationManifest();
          if (finalManifest.revision != manifest.revision ||
              finalManifest.count != manifest.count ||
              finalManifest.delta != manifest.delta ||
              finalManifest.ids != manifest.ids) {
            throw const SnapshotSuperseded(_locationScope);
          }
        }
      }
      checkCurrent();
      final installed = await _repository.applyLocationPagesIfCurrent(
        version,
        pages,
        (i) async {
          checkCurrent();
          final staged = await _store.getRecord(stage, '$i');
          if (staged == null) throw StateError('Missing staged house page');
          return (
            items: (staged['items'] as List)
                .cast<Map<String, dynamic>>()
                .map(SavedLocationResponse.fromJson)
                .toList(),
            deleted: delta ? (staged['deleted_ids'] as List).cast<int>() : const <int>[],
          );
        },
        () async {
          checkCurrent();
          if (!mapEquals(saved, await _locationCheckpoint())) {
            throw const SnapshotSuperseded(_locationScope);
          }
          if (!delta) await _repository.reconcileSavedLocations(ids);
          if (manifest.revision != null &&
              (delta || !(await _repository.pendingIds(_locationScope)).any((id) => id > 0))) {
            final local = await _storedLocationIds();
            final expected = manifest.ids ?? ids.fold<int>(0, (a, b) => a + b);
            if (local.count != manifest.count || local.sum != expected) {
              if (delta) throw const _IncompleteLocationDelta();
              throw StateError('Неполная локальная копия домов');
            }
            if (manifest.delta) await _repository.refreshLocalMapDirectory(manifest.count);
            await _saveLocationCheckpoint(manifest, local.sum);
          } else {
            await _store.deleteRecord(_locationSnapshots, _locationSnapshotId);
          }
          checkCurrent();
        },
        delta: delta,
      );
      if (!installed) throw const SnapshotSuperseded(_locationScope);
    } finally {
      await _store.discardStaged(stage);
    }
  }

  Future<bool> _legacyDiffers(Map? status) async {
    if (!_hasPermission(PermissionKey.accountRead)) return false;
    final counts = status?['entity_counts'];
    if (counts is! Map) return false;
    return (counts['accounts'] is int &&
            counts['accounts'] != await _store.countServerRecords(OfflineCollections.account)) ||
        (counts['payment_documents_total'] is int &&
            counts['payment_documents_total'] !=
                await _store.countServerRecords(OfflineCollections.paymentDocument));
  }

  /// Читаем строго по возрастающему ключу. До последней страницы старое
  /// состояние полностью доступно, в том числе во время перезапуска без сети.
  Future<void> _bootstrap(String section, Map info) async {
    final (collection, path, label) = OfflineCollections.bootstrap[section]!;
    final typedScope = collection == OfflineCollections.incidentComment
        ? 'incident_comment'
        : OfflineCollections.equipmentTables.contains(collection) ? 'equipment' : null;
    final version = typedScope == null ? 0 : _repository.snapshotVersion(typedScope);
    final token = _store.version(path);
    final stage = 'stage:${const Uuid().v4()}';
    var cursor = 0;
    var count = 0;
    try {
      do {
        if (_isAborted) return;
        final response = await _dio.get(
          '/sync/bootstrap',
          queryParameters: {'section': section, 'cursor': cursor, 'limit': 1000},
          options: _noStore,
          cancelToken: _token,
        );
        if (_isAborted) return;
        if (response.extra[offlineCacheExtraKey] == true || token != _store.version(path)) {
          throw StateError('Снимок $section устарел');
        }
        final page = response.data;
        if (page is! Map ||
            page['section'] != section ||
            page['items'] is! List ||
            page['has_more'] is! bool) {
          throw FormatException('Недопустимый ответ для $section');
        }
        final records = <OfflineRecord>[];
        for (final item in page['items'] as List) {
          if (item is! Map || item['id'] is! int || (item['id'] as int) <= cursor) {
            throw FormatException('Нарушена последовательность $section');
          }
          cursor = item['id'] as int;
          final row = Map<String, dynamic>.from(item);
          final parent = OfflineCacheStore.parentFor(collection, row);
          final id =
              (collection == OfflineCollections.legalCase || collection == OfflineCollections.residentProfile)
              ? parent ?? cursor
              : cursor;
          records.add(OfflineRecord('$id', row, parentId: parent));
        }
        await _store.putRecords(stage, records);
        count += records.length;
        if (collection == OfflineCollections.account) _downloadedAccounts = count;
        if (collection == OfflineCollections.paymentDocument) _downloadedDocs = count;
        _emitProgress('$label ($count)');
        if (page['has_more'] == false) break;
        if (records.isEmpty || page['next_cursor'] != cursor) {
          throw FormatException('Некорректный курсор $section');
        }
        await Future<void>.delayed(_pageYield);
      } while (!_isAborted);
      if (_isAborted) return;
      if (info['count'] != count || await _store.countServerRecords(stage) != count) {
        throw StateError('Неполный снимок $section ($count из ${info['count']})');
      }
      final saved = await _store.saveIfCurrent(path, token, () async {
        if (_isAborted) return;
        if (typedScope != null) {
          if (typedScope == 'equipment') {
            await _repository.installEquipmentSnapshot(stage, section, version);
          } else {
            await _repository.installChatSnapshot(stage, version);
          }
          await _store.markWarmed(section);
        } else {
          final dirty = await _repository.pendingIds(collection);
          await _store.publishStaged(stage, collection, dirty);
        }
        await _store.saveRevision(section, info);
        if (collection == OfflineCollections.paymentDocument) {
          await _store.markWarmed('payment_documents_full');
        }
      });
      if (!saved) throw StateError('Снимок $section устарел');
    } on DioException catch (e) {
      if (e.response?.statusCode == 403 && !_isAborted) {
        await _store.purgeRevoked({collection});
      }
      rethrow;
    } finally {
      await _store.discardStaged(stage);
    }
  }

  Future<void> _eachBoiler(Future<void> Function(int) load) async {
    final boilers = await _store.getBoilerHousesAsApiJson();
    for (final row in boilers) {
      if (_isAborted) return;
      final id = row['id'];
      if (id is int && id > 0) await load(id);
    }
  }

  Future<void> _warmNetworkReports() => _warmBatch([
    for (final years in const [3, 1, 5])
      ('/heating-network/analytics/emergency-segments', {'years': years, 'limit': 100}),
    ('/heating-network/temporary-repairs', {'active_only': true}),
    ('/heating-network/analytics/summary-1tep', null),
    ('/heating-network/analytics/loads', {'only_bottlenecks': false}),
  ]);

  /// Тяжёлые отчёты и вкладки не запрашиваем на каждый новый замер.
  /// Очередь общая для всей организации, одновременно не более трёх GET.
  Future<void> _warmTwins(Set<String> changes, {required bool force}) async {
    final boilers = await _store.getBoilerHousesAsApiJson();
    final ids = <int>{
      ...boilers.map((b) => b['id']).whereType<int>().where((id) => id > 0),
      // Механику могут разрешить equipment.read без списка boiler_house.read.
      if (!_hasPermission(PermissionKey.boilerHouseRead)) ...[
        ...await _repository.cachedEquipmentBoilers(),
        for (final row in await _store.getRecords(OfflineCollections.telemetryLatest))
          if (row['boiler_house_id'] is int) row['boiler_house_id'] as int,
      ],
    }.toList()..sort();
    final coverage = 'twin_tabs:${ids.join(",")}';
    final last = await _store.warmedAt(coverage);
    final full = force || last == null || DateTime.now().difference(last) >= minInterval;
    final maintenance = changes.contains('maintenance_tasks') || changes.contains('boiler_equipment') ||
        changes.contains('equipment_components') || changes.contains('equipment_change_logs');
    final events = changes.contains('telemetry_events');
    final tasks = <(String, Map<String, dynamic>?)>[
      if (full) ...[
        ('/telemetry/efficiency/summary', {'period': '7d'}),
        ('/telemetry/pilot-kpi', {'period': '30d'}),
      ],
      if ((full || events) && _hasPermission(PermissionKey.incidentRead))
        ('/incidents/telemetry-verifications/summary', {'limit': 500}),
      if (full || maintenance || events || changes.contains('telemetry_latest'))
        for (final id in ids) ('/boiler-houses/$id/digital-twin', null),
      for (final id in ids) ...[
        if (full || maintenance) ('/boiler-houses/$id/maintenance/overview', null),
        if (full || events) ('/boiler-houses/$id/appeals', null),
        if (full) ...[
          ('/boiler-houses/$id/telemetry/efficiency', {'period': '7d'}),
          ('/boiler-houses/$id/telemetry/trends', {'range': '1h'}),
          ('/boiler-houses/$id/telemetry/commissioning', null),
          ('/boiler-houses/$id/telemetry/data-quality', null),
        ],
      ],
    ];
    await _warmBatch(tasks);
    if (full && !_isAborted) await _store.markWarmed(coverage);
  }

  Future<void> _warmBatch(List<(String, Map<String, dynamic>?)> tasks) async {
    var cursor = 0;
    Object? error;
    Future<void> worker() async {
      while (!_isAborted && cursor < tasks.length) {
        final (path, query) = tasks[cursor++];
        try {
          await _warmExact(path, query);
        } on DioException catch (e) {
          error = e;
          if (e.response == null) return;
        } catch (e) {
          error = e;
        }
      }
    }

    await Future.wait(List.generate(3, (_) => worker()));
    if (error != null) throw error!;
  }

  /// Точные ответы справочников, для которых нет таблицы bootstrap.
  /// Пишем синхронно с прогрессом: при сообщении «обновлено» данные уже на диске.
  Future<void> _warmExact(String path, [Map<String, dynamic>? query]) async {
    if (_isAborted) return;
    final token = _store.version(path);
    try {
      final response = await _dio.get(path, queryParameters: query, options: _noStore, cancelToken: _token);
      if (_isAborted || response.extra[offlineCacheExtraKey] == true) {
        throw StateError('Не получен свежий ответ $path');
      }
      final request = response.requestOptions;
      final key = OfflineCacheInterceptor.cacheKey(request);
      final body = jsonEncode(response.data);
      final saved = await _store.saveIfCurrent(path, token, () async {
        await _store.putHttp(
          key,
          OfflineCacheInterceptor.normalizePath(request),
          body,
          response.statusCode ?? 200,
        );
        if (path == '/payment-documents/reports/presets') {
          await OfflineResolver.absorb(_store, path, const {}, response.data);
        }
      });
      if (!saved) throw StateError('Справочник изменился во время загрузки $path');
    } on DioException catch (e) {
      // Часть модулей отсутствует на старых серверах или закрыта по роли.
      if (e.response?.statusCode == 403 && !_isAborted) await _store.invalidateHttpByPathPrefix(path);
      if (!const {403, 404}.contains(e.response?.statusCode)) rethrow;
    }
  }

  Future<void> _warmPeriods() async {
    for (final (limit, include) in const [(240, false), (24, false), (200, true)]) {
      await _warmExact('/tariffs/billing-periods', {'limit': limit, 'include_backfill': include});
    }
  }

  Future<void> _warmCatalogs() async {
    final paths = [
      '/organizations/current',
      if (_hasReportAccess) '/payment-documents/reports/presets',
      if (_hasPermission(PermissionKey.accountRead)) ...[
        '/benefits/categories',
        '/subsidies/sources',
        '/subsidies/statuses',
        '/extra-services/portal-catalog',
        '/receipts/templates',
        // Analytics is computed on demand. The offline resolver already has
        // the account, payment and promise rows from the incremental feed.
      ],
      if (_hasPermission(PermissionKey.meterRead)) ...[
        '/meters/catalog',
        '/meters/settings',
        '/meters/gis/templates',
      ],
      if (_hasPermission(PermissionKey.savedLocationRead)) ...[
        '/house-documents/types',
        '/house-works/catalog',
        '/gis/details/catalog',
        '/house-works/templates-status',
        '/work-plans/templates-status',
        '/work-reports/templates-status',
        '/house-works/summary',
      ],
      if (_hasPermission(PermissionKey.dataExport)) '/gis/templates',
      if (_hasPermission(PermissionKey.receiptReconcileRead)) '/receipt-reconcile/diagnostics',
      if (_hasPermission(PermissionKey.dataImport)) ...[
        '/import/policy-schema',
        '/import/status-overview',
        '/import/history',
      ],
      if (_hasPermission(PermissionKey.actionLogRead)) '/action-logs/users',
      if (_hasPermission(PermissionKey.boilerHouseRead) || _hasPermission(PermissionKey.equipmentRead)) ...[
        '/telemetry/overview',
        '/telemetry/comparison',
        '/telemetry/scenarios',
      ],
      if (_hasPermission(PermissionKey.announcementRead)) '/whatsapp/groups',
    ];
    Object? error;
    Future<void> warmOne(String path, [Map<String, dynamic>? query]) async {
      if (_isAborted) return;
      try {
        await _warmExact(path, query);
      } catch (e) {
        error = e;
        logDebug('⚠️ [OfflineCache] $path failed: $e');
      }
    }

    for (final path in paths) {
      await warmOne(path);
    }
    if (_hasPermission(PermissionKey.announcementRead)) {
      await warmOne('/whatsapp/bot/settings', {'residents_only': true});
      // Начальный фильтр экрана рассылок. История и диалоги идут через bootstrap.
      await warmOne('/whatsapp/recipients', {
        'only_with_phone': true,
        'only_debtors': false,
        'only_not_sent_this_month': false,
        'sort_by': 'debt_desc',
        'skip': 0,
        'limit': 250,
      });
    }
    if (TenantService.isSuperadmin) {
      await warmOne('/organizations/', {'include_inactive': true});
      final orgId = _store.organizationId;
      if (orgId != null) await warmOne('/backups/$orgId');
    }
    if (error != null) throw error!;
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
    extra: const {offlineNoStoreExtraKey: true, retrySkipExtraKey: true},
  );

  void _requireLive() {
    if (_isAborted || !_permissionsLoaded()) throw StateError('Interrupted realtime refresh');
  }

  Future<bool> _patchBootstrap(String section, Set<int> ids) async {
    final (collection, path, _) = OfflineCollections.bootstrap[section]!;
    final token = _store.version(path);
    final Response response;
    try {
      response = await _dio.get(
        '/sync/bootstrap',
        queryParameters: {'section': section, 'ids': ids.join(','), 'cursor': 0, 'limit': 1000},
        options: _noStore,
        cancelToken: _token,
      );
    } on DioException catch (e) {
      if (e.response?.statusCode != 403) rethrow;
      _requireLive();
      await _store.purgeRevoked({collection});
      return true;
    }
    _requireLive();
    final page = response.data;
    if (response.extra[offlineCacheExtraKey] == true ||
        page is! Map ||
        page['section'] != section ||
        page['items'] is! List ||
        page['has_more'] != false ||
        page['ids'] is! List) {
      throw FormatException('Invalid point snapshot for $section');
    }
    final echo = page['ids'] as List;
    if (echo.length != ids.length || !echo.toSet().containsAll(ids)) {
      throw FormatException('Unconfirmed keys for $section');
    }
    final records = <OfflineRecord>[];
    final missing = {...ids};
    for (final item in page['items'] as List) {
      if (item is! Map || item['id'] is! int || !missing.remove(item['id'])) {
        throw FormatException('Invalid or repeated $section id');
      }
      final row = Map<String, dynamic>.from(item);
      records.add(
        OfflineRecord('${item['id']}', row, parentId: OfflineCacheStore.parentFor(collection, row)),
      );
    }
    // Removing a recent action from a full sliding window reveals its
    // previous neighbour. In this exceptional case rebuild the window.
    if (collection == OfflineCollections.actionLog &&
        missing.isNotEmpty &&
        await _store.countServerRecords(collection) >= 5000) {
      return false;
    }
    final saved = await _store.saveIfCurrent(path, token, () async {
      _requireLive();
      await _store.replaceKeys(
        collection,
        ids.map((id) => '$id').toSet(),
        records,
        preserve: await _repository.pendingIds(collection),
      );
      _requireLive();
    });
    if (!saved) throw StateError('Stale point snapshot for $section');
    return true;
  }

  /// PostgreSQL serializes UUIDs with hyphens, SQLite triggers see 32 hex digits.
  String? _companyId(String raw) {
    final value = raw.replaceAll('-', '').toLowerCase();
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(value)) return null;
    return '${value.substring(0, 8)}-${value.substring(8, 12)}-${value.substring(12, 16)}-'
        '${value.substring(16, 20)}-${value.substring(20)}';
  }

  Future<Set<String>?> _patchDirectory(String name, Set<String>? rawIds, bool updateLabels) async {
    if (rawIds == null || rawIds.isEmpty || rawIds.length > 12) return null;
    final company = name == OfflineCollections.managementCompany;
    final path = company ? '/management-companies' : '/users';
    final ids = company
        ? rawIds.map(_companyId).whereType<String>().toSet()
        : realtimePointIds(rawIds)?.map((i) => '$i').toSet();
    if (ids == null || ids.length != rawIds.length) return null;
    final token = _store.version(path);
    final records = <OfflineRecord>[];
    final labels = <String, String?>{};
    for (final id in ids) {
      _requireLive();
      try {
        final response = await _dio.get('$path/$id', options: _noStore, cancelToken: _token);
        final data = response.data;
        if (response.extra[offlineCacheExtraKey] == true ||
            data is! Map ||
            (company ? _companyId('${data['id']}') : '${data['id']}') != id) {
          throw FormatException('Invalid $name record');
        }
        if (company) labels[id] = data['name'] as String;
        records.add(OfflineRecord(id, Map<String, dynamic>.from(data)));
      } on DioException catch (e) {
        if (e.response?.statusCode == 403) {
          _requireLive();
          await _store.purgeRevoked({name});
          return ids;
        }
        if (!const {404, 410}.contains(e.response?.statusCode)) rethrow;
        if (company) labels[id] = null;
      }
    }
    final saved = await _store.saveIfCurrent(path, token, () async {
      _requireLive();
      // A house can reference a company without the full directory having
      // been opened. A single label lookup must not create a partial list.
      if (!company || await _store.hasCollection(name)) {
        await _store.replaceKeys(name, ids, records, preserve: await _repository.pendingIds(name));
      }
      if (company && updateLabels) await _store.updateCompanyLabels(labels);
      _requireLive();
    });
    if (!saved) throw StateError('Stale directory: $name');
    return ids;
  }

  /// Only refresh projections that are already stored on this device.
  /// Network failures propagate to the committed-changes reader for retry.
  Future<Set<String>> refreshKnownCollections(
    Set<String> collections, {
    RealtimeRefreshPool? pool,
    Set<String>? installed,
    Map? manifest,
    bool bootstrapIds = false,
    Map<String, Set<String>> entityIds = const {},
    Set<String>? rowMarkers,
    bool updateCompanyLabels = false,
  }) async {
    final refreshed = <String>{};
    if (_disposed || !_isBackgroundAllowed()) throw StateError('Warm paused');
    if (_cancelled && _running != null) throw StateError('Warm paused');
    if (_cancelled) _token = CancelToken();
    _cancelled = false;
    final done = <String>{};
    final active = installed ?? await _store.installedProjections(collections, full: false);
    Future<Map> loadManifest() async {
      final status = await _dio.get('/sync/status', options: _noStore);
      _requireLive();
      final sections = (status.data as Map)['sections'];
      if (sections is! Map || status.extra[offlineCacheExtraKey] == true) {
        throw StateError('Server bootstrap manifest unavailable');
      }
      return sections;
    }

    Future<Map>? pendingManifest;
    final readers = pool ?? RealtimeRefreshPool(_requireLive);

    // A revoked section invalidates all HTTP generations. Purge it before
    // starting parallel snapshots, not halfway through an unrelated read.
    final revoked = <String>{};
    for (final name in collections) {
      final section = OfflineCacheStore.warmSection(name);
      if (section == null) continue;
      if (OfflineCollections.bootstrap.containsKey(section) &&
          (active.contains(name) || !const {'accounts', 'payment_documents'}.contains(section))) {
        if (manifest != null && manifest[section] is! Map) revoked.add(name);
      } else {
        final allowed = switch (name) {
          OfflineCollections.managementCompany => _hasPermission(PermissionKey.managementCompanyRead),
          OfflineCollections.user => _hasPermission(PermissionKey.userRead),
          OfflineCollections.cashierShift => _hasReportAccess,
          _ => _hasPermission(PermissionKey.accountRead),
        };
        if (!allowed) revoked.add(name);
      }
    }
    if (revoked.isNotEmpty) {
      await _store.purgeRevoked(revoked);
      refreshed.addAll(revoked);
    }

    await readers.each(collections.difference(revoked), (name) async {
      _requireLive();
      final section = OfflineCacheStore.warmSection(name);
      if (section == null) return;
      if (OfflineCollections.bootstrap.containsKey(section) &&
          (active.contains(name) || !const {'accounts', 'payment_documents'}.contains(section))) {
        final scope = realtimePointScope(name);
        final ids = bootstrapIds && scope != null ? realtimePointIds(entityIds[scope]) : null;
        if (ids != null && await _patchBootstrap(section, ids)) {
          for (final id in ids) {
            rowMarkers?.add('realtime:row:$scope:$id');
          }
          return;
        }
        final sections = manifest ?? await (pendingManifest ??= loadManifest());
        final info = sections[section];
        if (info is Map) {
          if (!name.startsWith('whatsapp_') || !await _store.matchesRevision(section, info)) {
            await _bootstrap(section, info);
          }
          _requireLive();
        } else {
          await _store.purgeRevoked({name});
        }
        refreshed.add(name);
        return;
      }
      final (permission, reload) = switch (name) {
        OfflineCollections.account => (PermissionKey.accountRead, _warmAccounts),
        OfflineCollections.paymentDocument => (PermissionKey.accountRead, () => _warmPaged(name)),
        OfflineCollections.managementCompany => (
          PermissionKey.managementCompanyRead,
          _warmManagementCompanies,
        ),
        OfflineCollections.user => (PermissionKey.userRead, _warmUsers),
        OfflineCollections.orgRequisites => (PermissionKey.accountRead, _warmOrgRequisites),
        OfflineCollections.cashierShift => (PermissionKey.reportRead, _warmCashierShift),
        _ => (PermissionKey.accountRead, _warmTariffs),
      };
      if (name == OfflineCollections.cashierShift ? !_hasReportAccess : !_hasPermission(permission)) {
        await _store.purgeRevoked({name});
        refreshed.add(name);
        return;
      }
      if (name == OfflineCollections.managementCompany || name == OfflineCollections.user) {
        final ids = await _patchDirectory(name, entityIds[name], updateCompanyLabels);
        if (ids != null) {
          for (final id in ids) {
            rowMarkers?.add('realtime:row:$name:$id');
          }
          return;
        }
      }
      if (done.add(section)) {
        try {
          await reload();
          if (name == OfflineCollections.managementCompany && updateCompanyLabels) {
            await _store.updateCompanyLabels({
              for (final item in await _store.getRecords(name)) '${item['id']}': item['name'] as String,
            });
          }
          if (_isAborted) throw StateError('Interrupted realtime refresh');
          await _store.markWarmed(section);
        } on DioException catch (e) {
          if (!const {403, 404}.contains(e.response?.statusCode)) rethrow;
          if (e.response?.statusCode == 403) {
            await _store.purgeRevoked({name});
          } else {
            await _store.invalidateRecords(name, preserve: await _repository.pendingIds(name));
          }
          done.remove(section);
        }
      }
      refreshed.add(name);
    });
    _requireLive();
    return refreshed;
  }

  Future<void> _warmAccounts() => _warmPaged(OfflineCollections.account);

  Future<void> _warmPaged(String collection) async {
    final (path, permission, limit) = switch (collection) {
      OfflineCollections.account => ('/accounts/', PermissionKey.accountRead, _accountsPage),
      OfflineCollections.paymentDocument => ('/payment-documents/', PermissionKey.accountRead, _docsPage),
      OfflineCollections.managementCompany => (
        '/management-companies/',
        PermissionKey.managementCompanyRead,
        1000,
      ),
      OfflineCollections.user => ('/users/', PermissionKey.userRead, 1000),
      _ => throw ArgumentError.value(collection),
    };
    if (!_hasPermission(permission)) return;
    final accounts = collection == OfflineCollections.account;
    final docs = collection == OfflineCollections.paymentDocument;
    final companyCursor = collection == OfflineCollections.managementCompany
        ? SnapshotCursor(limit: limit, company: true) : null;
    final token = _store.version(path);
    final stage = 'stage:${const Uuid().v4()}';
    final seen = <String>{};
    try {
      for (var skip = 0; ; skip += limit) {
        if (_isAborted) return;
        final response = await _dio.get(
          path,
          queryParameters: {
            if (accounts || docs) 'off_balance': 'all',
            if (docs) ...{
              'latest_only': false,
              'include_backfill': true,
              'sort_by': 'account_number',
              'sort_order': 'asc',
            },
            ...companyCursor?.parameters ?? {'skip': skip, 'limit': limit},
          },
          options: _noStore,
          cancelToken: _token,
        );
        if (_isAborted) return;
        if (response.extra[offlineCacheExtraKey] == true || _store.version(path) != token) {
          throw StateError('Stale snapshot: $collection');
        }
        final data = response.data;
        final items = docs && data is Map ? data['items'] : data;
        if (items is! List) throw FormatException('Invalid $collection page');
        companyCursor?.advance(items);
        final records = switch (collection) {
          OfflineCollections.account => OfflineResolver.accountRecords(items),
          OfflineCollections.paymentDocument => OfflineResolver.paymentDocRecords(items),
          _ => OfflineResolver.idRecords(items),
        };
        if (records.length != items.length || records.any((row) => !seen.add(row.id))) {
          throw FormatException('Invalid or repeated $collection id');
        }
        await _store.putRecords(stage, records);
        if (accounts) {
          _downloadedAccounts += items.length;
          _emitProgress('Лицевые счета ($_downloadedAccounts)');
        } else if (docs) {
          _downloadedDocs += items.length;
          _emitProgress('Платёжные документы ($_downloadedDocs)');
        }
        if (items.length < limit) break;
        await Future<void>.delayed(_pageYield);
      }
      if (_isAborted) return;
      final saved = await _store.saveIfCurrent(path, token, () async {
        final dirty = await _repository.pendingIds(collection);
        await _store.publishStaged(stage, collection, dirty);
        if (docs) await _store.markWarmed('payment_documents_full');
      });
      if (!saved) throw StateError('Stale snapshot: $collection');
    } finally {
      await _store.discardStaged(stage);
    }
  }

  Future<void> _warmPaymentDocs() async {
    if (!_hasPermission(PermissionKey.accountRead)) return;
    await _warmPaged(OfflineCollections.paymentDocument);
    if (_isAborted) return;
    // Заодно прогреваем справочники фильтров экрана «Платёжные документы» в HTTP-кэш.
    try {
      await _dio.get('/payment-documents/periods');
    } catch (_) {}
    try {
      // Full data is already in Drift. Cache only the first picker page.
      await _dio.get('/payment-documents/locations',
          queryParameters: const {'skip': 0, 'limit': 150});
    } catch (_) {}
  }

  Future<void> _reloadCollection(
    String path,
    String collection, {
    String? fixedId,
    bool replace = true,
  }) async {
    final token = _store.version(path);
    final response = await _dio.get(
      path,
      options: _noStore,
      cancelToken: _token,
      queryParameters: collection == OfflineCollections.tariff ? {'active_only': false} : null,
    );
    if (_isAborted || response.extra[offlineCacheExtraKey] == true) {
      throw StateError('Offline or cancelled: $path');
    }
    final raw = response.data;
    final items = raw is Map ? raw['items'] : raw;
    final records = fixedId != null
        ? [OfflineRecord(fixedId, Map<String, dynamic>.from(raw as Map))]
        : OfflineResolver.idRecords(items as List);
    final saved = await _store.saveIfCurrent(path, token, () async {
      if (replace) {
        await _store.replaceRecords(collection, records);
      } else {
        await _store.putRecords(collection, records);
      }
    });
    if (!saved) throw StateError('Stale response: $path');
  }

  Future<void> _warmManagementCompanies() async {
    if (!_hasPermission(PermissionKey.managementCompanyRead)) return;
    await _warmPaged(OfflineCollections.managementCompany);
  }

  Future<void> _warmUsers() async {
    if (!_hasPermission(PermissionKey.userRead)) return;
    await _warmPaged(OfflineCollections.user);
  }

  Future<void> _warmOrgRequisites() async {
    if (!_hasPermission(PermissionKey.accountRead)) return;
    const path = '/org-requisites/';
    final token = _store.version(path);
    final list = await _dio.get(path, options: _noStore);
    final primary = await _dio.get('${path}default', options: _noStore);
    if (_isAborted ||
        list.extra[offlineCacheExtraKey] == true ||
        primary.extra[offlineCacheExtraKey] == true) {
      throw StateError('Offline or cancelled: $path');
    }
    final records = [
      ...OfflineResolver.idRecords(list.data as List),
      OfflineRecord('default', Map<String, dynamic>.from(primary.data as Map)),
    ];
    final saved = await _store.saveIfCurrent(
      path,
      token,
      () => _store.replaceRecords(OfflineCollections.orgRequisites, records),
    );
    if (!saved) throw StateError('Stale response: $path');
  }

  Future<void> _warmTariffs() async {
    if (!_hasPermission(PermissionKey.accountRead)) return;
    await _reloadCollection('/tariffs/', OfflineCollections.tariff);
    await _reloadCollection('/extra-services/', OfflineCollections.extraService);
  }

  Future<void> _warmCashierShift() async {
    if (!_hasReportAccess) return;
    await _reloadCollection(
      '/payment-documents/reports/cashier-shift',
      OfflineCollections.cashierShift,
      fixedId: 'today',
      replace: false,
    );
    try {
      await _dio.get('/payment-documents/reports/payments-register', queryParameters: {'limit': 100});
    } catch (_) {}
  }
}
