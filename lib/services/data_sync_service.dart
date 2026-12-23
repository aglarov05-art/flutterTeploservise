import 'dart:async';
import 'package:dio/dio.dart';
import 'dart:developer' as dev;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../repositories/sync_repository.dart';
import '../models/api_models.dart';
import '../models/incident_models.dart';
import '../models/boiler_house_models.dart';
import '../models/heating_network_models.dart';
import '../models/equipment_models.dart';
import '../models/location_models.dart';
import '../models/permission_key.dart';
import 'avatar_cache_service.dart';
import 'base_api_service.dart';
import 'comment_service.dart';
import 'equipment_service.dart';
import 'offline_cache_interceptor.dart';
import 'offline_cache_service.dart';
import 'realtime_scopes.dart';
import 'telemetry_service.dart';
import 'boiler_house_service.dart';
import 'heating_network_service.dart';
import 'incident_service.dart';
import 'offline_auth_vault_service.dart';
import 'permission_service.dart';
import 'realtime_event_bus.dart';
import 'realtime_service.dart';
import 'device_id_service.dart';
import 'sync_service.dart';
import 'tenant_service.dart';
import 'user_cache_service.dart';

import '../services/user_service.dart';
import 'chat_read_service.dart';
import 'location_service.dart';
import '../utils/constants.dart';
import 'offline_cache_store.dart';

final dataSyncServiceProvider = Provider<DataSyncService>((ref) {
  ref.keepAlive();
  final syncRepo = ref.watch(syncRepositoryProvider);
  final realtimeService = ref.watch(realtimeServiceProvider);
  final deviceService = ref.watch(deviceIdServiceProvider);
  final service = DataSyncService(ref, syncRepo, realtimeService, deviceService);

  // Auto-start listening
  service.start();

  // При переключении организации (суперадмин / вход) уведомляем WS-сервер
  // без пересоздания сокета.
  ref.listen<int?>(currentOrganizationProvider, (prev, next) {
    if (prev != next && realtimeService.isConnected) {
      realtimeService.sendSwitchOrganization(next);
    }
  });

  ref.onDispose(() => service.dispose());
  return service;
});

// Only independent domains can overtake each other. A reset, permission
// change or a write spanning domains waits on both and blocks both.
class _SyncOrder {
  Future<void> _incidents = Future.value();
  Future<void> _other = Future.value();

  static const _independent = {
    'account', 'account_phone', 'payment_document', 'xls_payment_detail',
    'receipt_reconcile', 'receipt_reconcile_batch', 'cashier_operation',
    'cashier_shift', 'action_log', 'operation_job', 'resident_profile',
  };

  Future<T> run<T>(Set<String> scopes, Future<T> Function() body) {
    final incidentOnly = scopes.length == 1 && scopes.contains('incident');
    final independent = scopes.isNotEmpty && scopes.every(_independent.contains);
    final previous = incidentOnly
        ? _incidents
        : independent
            ? _other
            : Future.wait([_incidents, _other]).then<void>((_) {});
    final result = previous.then((_) => body());
    final done = result.then<void>((_) {}, onError: (Object _) {});
    if (!independent) _incidents = done;
    if (!incidentOnly) _other = done;
    return result;
  }
}

/// Processes incoming WebSocket `action_sync` messages and applies them to the
/// local Drift database, OfflineCacheStore, and typed [RealtimeEventBus].
class DataSyncService {
  final Ref _ref;
  final SyncRepository _syncRepo;
  final RealtimeService _realtimeService;
  final DeviceIdService _deviceService;

  StreamSubscription? _messageSubscription;
  StreamSubscription? _permissionSubscription;
  Future<void>? _starting;
  int _generation = 0;
  String? _myDeviceId;

  // This is a diagnostic high-water mark, never proof of a complete replay.
  int _lastWSActionLogId = 0;
  int get lastWSActionLogId => _lastWSActionLogId;
  final _recovery = StreamController<void>.broadcast();
  Stream<void> get recoveryRequests => _recovery.stream;
  final _processedMsgIds = <String>{};
  final _knownProjections = <String>{};
  String? _appliedAccess;
  final _inFlightMsgIds = <String>{};
  final _processingQueue = _SyncOrder();

  Future<T> _serialize<T>(Future<T> Function() body, {Set<String> scopes = const {}}) {
    final generation = _generation;
    return _processingQueue.run(scopes, () async {
      // Replay and live changes share ordering. Do not invalidate the
      // initial pages while they are being fetched. Wait outside Drift,
      // before advancing any cursor, and check ownership again on wakeup.
      while (_syncRepo.openingMap != null) {
        await _syncRepo.openingMap;
      }
      if (generation != _generation || _batchAppliedController.isClosed) {
        throw StateError('Realtime session changed');
      }
      return body();
    });
  }

  // BATCH MODE: suppress per-action batch completion notifications during bulk sync
  bool _batchMode = false;
  int _batchAppliedCount = 0;
  bool _batchPendingCurrentUserRefresh = false;
  final _batchAppliedController = StreamController<int>.broadcast();

  /// Поток завершения пакетной синхронизации (эмитит `appliedCount` строго при `appliedCount > 0`).
  Stream<int> get onBatchApplied => _batchAppliedController.stream;

  /// Enter batch mode — suppresses individual batch notifications.
  /// Call exitBatchMode() when done to fire a single event only when applied > 0.
  void enterBatchMode() {
    _batchMode = true;
    _batchAppliedCount = 0;
    _batchPendingCurrentUserRefresh = false;
  }

  /// Exit batch mode — fires one batch-applied event ONLY when actions were applied (`applied > 0`).
  void exitBatchMode() {
    final applied = _batchAppliedCount;
    final refreshCurrentUser = _batchPendingCurrentUserRefresh;
    _batchMode = false;
    _batchAppliedCount = 0;
    _batchPendingCurrentUserRefresh = false;
    if (refreshCurrentUser && !_batchAppliedController.isClosed) {
      _ref.invalidate(currentUserProvider);
    }
    if (applied > 0 && !_batchAppliedController.isClosed) {
      _batchAppliedController.add(applied);
    }
  }

  DataSyncService(this._ref, this._syncRepo, this._realtimeService, this._deviceService);

  /// Синхронизирует локальный монотонный курсор после HTTP `/sync/incremental`.
  void syncCursorFromHttp(int cursor) {
    if (cursor > _lastWSActionLogId) {
      _lastWSActionLogId = cursor;
    }
  }

  Future<void> start() {
    if (_batchAppliedController.isClosed) return Future.value();
    final generation = _generation;
    return _starting ??= _listen(generation).catchError((Object error, StackTrace stack) {
      if (_generation != generation) return;
      stop();
      Error.throwWithStackTrace(error, stack);
    });
  }

  Future<void> _listen(int generation) async {
    final deviceId = await _deviceService.getDeviceId();
    if (_generation != generation) return;
    final cursor = await _syncRepo.getSyncCursor(SyncService.cursorKey);
    if (_generation != generation) return;

    _myDeviceId = deviceId;
    syncCursorFromHttp(cursor ?? 0);
    dev.log(
      '[DataSync] Starting listener, deviceId=$_myDeviceId, lastCursor=$_lastWSActionLogId',
      name: 'SYNC',
    );

    _messageSubscription = _realtimeService.messages.listen(
      (message) => unawaited(_handleMessage(message)),
      onError: (e) => dev.log('[DataSync] Stream error: $e', name: 'SYNC'),
      onDone: () => dev.log('[DataSync] Stream closed', name: 'SYNC'),
    );

    _permissionSubscription = _realtimeService.onPermissionUpdate.listen((payload) {
      _publishBusEvent(
        RealtimeDomainEvent(
          entityType: 'user_permission',
          action: RealtimeAction.update,
          rawAction: 'update',
          entityId: payload['user_id']?.toString(),
          entityIdInt: _parseInt(payload['user_id']),
          entityData: payload,
          receivedAt: DateTime.now(),
        ),
      );
    });
  }

  void stop() {
    _generation++;
    _starting = null;
    _appliedAccess = null;
    _knownProjections.clear();
    _processedMsgIds.clear();
    _inFlightMsgIds.clear();
    _messageSubscription?.cancel();
    _messageSubscription = null;
    _permissionSubscription?.cancel();
    _permissionSubscription = null;
  }

  /// An action marker and its Drift projection commit together. A deleted
  /// entity retains its marker so older HTTP pages cannot resurrect it.
  Future<bool> processAction(Map<String, dynamic> actionData) async {
    try {
      final generation = _syncRepo.replayGeneration;
      final event = RealtimeDomainEvent.fromActionMap(actionData);
      return await _serialize(() async {
        if (generation != _syncRepo.replayGeneration) {
          _recovery.add(null);
          return false;
        }
        return _applyAction(actionData, event);
      }, scopes: {event.entityType, ...event.affectedScopes});
    } catch (error, stack) {
      dev.log('Realtime apply failed', error: error, stackTrace: stack, name: 'SYNC');
      return false;
    }
  }

  Future<bool> _applyAction(Map<String, dynamic> actionData, RealtimeDomainEvent event) async {
    final entityType = event.entityType;
    if (entityType.isEmpty || event.rawAction.isEmpty) return false;
    final actionId = event.actionLogId;
    final entityIdRaw = actionData['entity_id'];
    final id = event.entityId ?? event.entityData?['id']?.toString();
    final durable = actionId != null && actionId > 0;
    final generation = _generation;
    final scope = entityType == 'comment' ? 'incident_comment' : entityType;
    final rowKey = !event.isBulkReload && id != null && id.isNotEmpty && id != '0'
        ? 'realtime:row:$scope:$id'
        : null;
    final recentKey = 'realtime:action:$actionId';

    if (durable && (await _syncRepo.getSyncCursor('realtime:reset') ?? 0) >= actionId) {
      return true;
    }
    if (durable && event.isBulkReload && await _syncRepo.getSyncCursor(recentKey) != null) {
      return true;
    }
    // A reload can require network I/O. Never hold SQLite while awaiting it.
    if (event.isBulkReload) {
      final scopes = {...event.affectedScopes, if (!event.isSystemReload) entityType};
      final appeal = event.changes?['gis_appeal_import'] == true &&
          const {'incident', 'account'}.contains(entityType) &&
          scopes.every(const {'incident', 'account', 'account_phone'}.contains);
      // The GIS reload is a compatibility notification for the same committed
      // changes. v3 owns its own durable cursor and retries incomplete pages.
      // Never advance that cursor or mark the projection as installed here.
      if (appeal && _realtimeService.transport?.replayActive == true) return true;
      if (appeal && scopes.contains('account')) scopes.add('account_phone');
      await _refreshScopes(scopes, recovery: true, entityIds: const {}, appeal: appeal);
    } else if (entityType == 'incident' &&
        event.action != RealtimeAction.delete &&
        event.entityData?['gis_pretrial_refresh'] == true) {
      // Общий WS-канал не содержит данных о долге. Читаем только эту карточку
      // с правами подписчика, до начала транзакции Drift. Повтор не требует GET.
      final incidentId = int.tryParse(id ?? '');
      if (incidentId == null || incidentId <= 0) return false;
      if (durable && rowKey != null &&
          ((await _syncRepo.getSyncCursor(rowKey) ?? 0) >= actionId ||
              (await _syncRepo.getSyncCursor('realtime:scope:incident') ?? 0) >= actionId)) {
        return true;
      }
      event = await _readGisIncidentAction(incidentId, actionData);
    }

    final actionType = event.rawAction;
    final entityData = event.entityData;
    final changed = await _syncRepo.transaction(() async {
      if (generation != _generation) throw StateError('Stale session');
      if (durable) {
        final last = rowKey == null
            ? await _syncRepo.getSyncCursor(recentKey)
            : await _syncRepo.getSyncCursor(rowKey);
        if ((last ?? 0) >= actionId) return false;
        if (scope.endsWith('_photo')) {
          final base = scope.substring(0, scope.length - '_photo'.length);
          final parent =
              event.parentId ??
              _parseInt(entityData?['entity_id']) ??
              _parseInt(entityData?['incident_id']) ??
              _parseInt(entityData?['boiler_house_id']) ??
              _parseInt(entityData?['location_id']);
          if (parent != null &&
              (await _syncRepo.getSyncCursor('realtime:photos:$base:$parent') ?? 0) >= actionId) {
            return false;
          }
        }
        if (scope == 'incident_comment') {
          final parent = event.parentId ?? _parseInt(entityData?['incident_id']);
          if (parent != null && (await _syncRepo.getSyncCursor('realtime:chat:$parent') ?? 0) >= actionId) {
            return false;
          }
        }
        final snapshot = await _syncRepo.getSyncCursor('realtime:scope:$scope');
        if (!event.isBulkReload && snapshot != null && snapshot >= actionId) {
          return false;
        }
      }
      if (!event.isBulkReload) {
        _syncRepo.invalidateSnapshot(scope);
        if (scope.endsWith('_photo')) {
          _syncRepo.invalidateSnapshot(scope.substring(0, scope.length - '_photo'.length));
        }
        if (scope == 'incident_comment') _syncRepo.invalidateSnapshot('incident');
        if (scope == 'incident' && actionType == 'delete') {
          _syncRepo.invalidateSnapshot('incident_comment');
        }
        if (equipmentScopes.contains(scope)) _syncRepo.invalidateSnapshot('equipment');
        if (networkScopes.contains(scope)) {
          _syncRepo.invalidateSnapshot('heating_network');
          _ref.read(heatingNetworkServiceProvider).invalidateCache();
        }
        final paths = <String>{};
        _pendingHttpPaths = paths;
        try {
          await _applyEntity(entityType, actionType, entityIdRaw, entityData, event);
          await _ref.read(offlineCacheStoreProvider).invalidateHttpPrefixes(paths);
        } finally {
          _pendingHttpPaths = null;
        }
      }
      if (generation != _generation) throw StateError('Stale session');
      if (durable) {
        // Preserve the pre-live cursor until replay has actually scanned it.
        if (await _syncRepo.getSyncCursor(SyncService.replayKey) == null) {
          await _syncRepo.updateSyncCursor(
            SyncService.replayKey,
            await _syncRepo.getSyncCursor(SyncService.cursorKey) ?? 0,
          );
        }
        await _syncRepo.updateSyncCursor(rowKey ?? recentKey, actionId);
        await _syncRepo.updateSyncCursor(SyncService.cursorKey, actionId);
      }
      return true;
    });
    if (generation != _generation) return false;
    if (durable) syncCursorFromHttp(actionId);
    if (changed) {
      if (_batchMode) _batchAppliedCount++;
      _publishBusEvent(_enrichPublishedEvent(entityType, entityIdRaw, entityData, event));
    }
    return true;
  }

  Future<RealtimeDomainEvent> _readGisIncidentAction(
    int id,
    Map<String, dynamic> action,
  ) async {
    try {
      final response = await _ref.read(dioProvider).get<Map<String, dynamic>>(
        '/incidents/$id',
        options: Options(extra: const {offlineNoStoreExtraKey: true}),
      );
      final data = response.data;
      if (response.extra[offlineCacheExtraKey] == true || data == null || data['id'] != id) {
        throw StateError('Не удалось обновить обращение ГИС ЖКХ');
      }
      return RealtimeDomainEvent.fromActionMap({
        ...action,
        'entity_data': data,
        'updated_at': data['updated_at'],
      });
    } on DioException catch (e) {
      // Между рассылкой и чтением карточку могли удалить или закрыть доступ.
      if (!_unavailable(e) || (await _syncRepo.pendingIds('incident')).contains(id)) rethrow;
      return RealtimeDomainEvent.fromActionMap({
        ...action,
        'action_type': 'delete',
        'entity_data': {'id': id},
      });
    }
  }

  Future<void> _applyEntity(
    String entityType,
    String actionType,
    dynamic entityIdRaw,
    Map<String, dynamic>? entityData,
    RealtimeDomainEvent domainEvent,
  ) async {
    switch (entityType) {
      case 'incident':
        await _handleIncident(actionType, entityIdRaw, entityData);
        await _invalidateHttp('/incidents');
        break;
      case 'boiler_house':
        await _handleBoilerHouse(actionType, entityIdRaw, entityData);
        await _invalidateHttp('/boiler-houses');
        break;
      case 'saved_location':
        await _handleSavedLocation(actionType, entityIdRaw, entityData);
        await _invalidateHttp('/locations');
        break;
      case 'network_node':
        await _handleNetworkNode(actionType, entityIdRaw, entityData);
        break;
      case 'pipe_segment':
        await _handlePipeSegment(actionType, entityIdRaw, entityData);
        break;
      case 'pipe_inspection':
        await _handlePipeInspection(actionType, entityIdRaw, entityData);
        break;
      case 'heating_network_photo':
        await _invalidateHttp('/heating-network');
        break;
      case 'boiler_equipment_unit':
        await _handleEquipmentUnit(actionType, entityIdRaw, entityData);
        break;
      case 'equipment_component':
        await _handleEquipmentComponent(actionType, entityIdRaw, entityData);
        break;
      case 'equipment_document':
        await _handleEquipmentDocument(actionType, entityIdRaw, entityData);
        break;
      case 'equipment_change_log':
        await _handleEquipmentChangeLog(actionType, entityIdRaw, entityData);
        break;
      case 'incident_equipment_defect':
        await _invalidateHttp('/equipment');
        await _invalidateHttp('/incidents');
        break;
      case 'incident_photo':
      case 'saved_location_photo':
      case 'boiler_house_photo':
        await _handlePhoto(actionType, entityType, entityIdRaw, entityData);
        for (final prefix in realtimeHttpPrefixes(entityType)) {
          await _invalidateHttp(prefix);
        }
        break;
      case 'incident_comment':
      case 'comment':
        await _handleComment(actionType, entityIdRaw, entityData);
        await _invalidateHttp('/incidents');
        break;
      case 'incident_attachment':
        await _invalidateHttp('/incidents');
        break;
      case 'management_company':
        await _applyToOfflineRecords(
          OfflineCollections.managementCompany,
          actionType,
          entityIdRaw,
          entityData,
        );
        await _invalidateHttp('/management-companies');
        break;
      case 'account':
        await _applyToOfflineRecords(OfflineCollections.account, actionType, entityIdRaw, entityData);
        await _invalidateHttp('/accounts');
        await _invalidateHttp('/action-logs');
        _notifyReload('account', entityIdRaw);
        break;
      case 'payment_document':
        await _applyToOfflineRecords(OfflineCollections.paymentDocument, actionType, entityIdRaw, entityData);
        await _invalidateHttp('/payment-documents');
        await _invalidateHttp('/billing');
        await _invalidateHttp('/reports');
        await _invalidateHttp('/action-logs');
        await _invalidateHttp('/archives');
        await _invalidateHttp('/receipts');
        break;
      case 'cashier_operation':
        await _invalidateHttp('/payment-documents');
        await _invalidateHttp('/billing');
        await _invalidateHttp('/reports');
        await _invalidateHttp('/action-logs');
        await _invalidateHttp('/receipts');
        break;
      case 'cashier_shift':
        await _applyToOfflineRecords(OfflineCollections.cashierShift, actionType, entityIdRaw, entityData);
        await _invalidateHttp('/payment-documents/reports/cashier-shift');
        await _invalidateHttp('/reports');
        await _invalidateHttp('/action-logs');
        break;
      case 'tariff':
        await _applyToOfflineRecords(OfflineCollections.tariff, actionType, entityIdRaw, entityData);
        await _invalidateHttp('/tariffs');
        await _invalidateHttp('/action-logs');
        await _invalidateHttp('/archives');
        await _invalidateHttp('/receipts');
        break;
      case 'extra_service':
      case 'account_extra_service':
      case 'extra_service_subscriber':
        if (entityType == 'extra_service') {
          await _applyToOfflineRecords(OfflineCollections.extraService, actionType, entityIdRaw, entityData);
        }
        await _invalidateHttp('/extra-services');
        await _invalidateHttp('/payment-documents');
        await _invalidateHttp('/action-logs');
        await _invalidateHttp('/receipts');
        break;
      case 'benefit':
        await _applyToOfflineRecords(OfflineCollections.benefit, actionType, entityIdRaw, entityData);
        await _invalidateHttp('/benefits');
        await _invalidateHttp('/action-logs');
        break;
      case 'subsidy':
        await _applyToOfflineRecords(OfflineCollections.subsidy, actionType, entityIdRaw, entityData);
        await _invalidateHttp('/subsidies');
        await _invalidateHttp('/action-logs');
        await _invalidateHttp('/receipts');
        break;
      case 'debt_notice':
        await _applyToOfflineRecords(OfflineCollections.debtNotice, actionType, entityIdRaw, entityData);
        await _invalidateHttp('/debt-notices');
        await _invalidateHttp('/action-logs');
        break;
      case 'payment_promise':
        await _applyToOfflineRecords(OfflineCollections.paymentPromise, actionType, entityIdRaw, entityData);
        await _invalidateHttp('/activity-monitor');
        await _invalidateHttp('/action-logs');
        break;
      case 'legal_case':
        await _handleLegalCase(actionType, entityIdRaw, entityData, domainEvent);
        break;
      case 'receipt_reconcile':
        await _handleReceiptReconcile(actionType, entityIdRaw, entityData, domainEvent);
        break;
      case 'meter_reading':
        await _applyToOfflineRecords(OfflineCollections.meterReading, actionType, entityIdRaw, entityData);
        await _invalidateHttp('/meter-readings');
        await _invalidateHttp('/meters');
        await _invalidateHttp('/action-logs');
        break;
      case 'meter':
        await _applyToOfflineRecords(OfflineCollections.meter, actionType, entityIdRaw, entityData);
        await _invalidateHttp('/meters');
        await _invalidateHttp('/action-logs');
        break;
      case 'meter_value':
        await _applyToOfflineRecords(OfflineCollections.meterValue, actionType, entityIdRaw, entityData);
        await _invalidateHttp('/meters');
        await _invalidateHttp('/meter-readings');
        await _invalidateHttp('/action-logs');
        break;
      case 'house_document':
        await _applyToOfflineRecords(OfflineCollections.houseDocument, actionType, entityIdRaw, entityData);
        await _invalidateHttp('/house-documents');
        break;
      case 'gis_contacts':
        // Экспорт оставляет только запись журнала. Импорт приходит отдельным
        // account.reload, не сохраняем файл или телефоны из журнала в кэш.
        await _invalidateHttp('/action-logs');
        break;
      case 'gis_entrance':
      case 'gis_lift':
      case 'gis_room':
      case 'gis_account_basis':
      case 'gis_pd_penalty':
      case 'gis_pd_service_status':
      case 'gis_pd_payment_notice':
      case 'gis_pd_debt':
      case 'gis_pd_energy':
      case 'gis_pd_requisite':
      case 'gis_parameter':
        await _invalidateHttp('/gis-details');
        await _invalidateHttp('/gis');
        await _invalidateHttp('/action-logs');
        if (entityType.startsWith('gis_pd_')) {
          await _invalidateHttp('/payment-documents');
        }
        break;
      case 'gis_executor':
        await _applyToOfflineRecords(OfflineCollections.gisExecutor, actionType, entityIdRaw, entityData);
        await _invalidateHttp('/gis/executors');
        break;
      case 'house_work':
        await _invalidateHttp('/house-works');
        break;
      case 'work_plan':
        await _invalidateHttp('/work-plans');
        break;
      case 'work_report':
        await _invalidateHttp('/work-reports');
        break;
      case 'resident':
        await _applyToOfflineRecords(OfflineCollections.resident, actionType, entityIdRaw, entityData);
        await _invalidateHttp('/residents');
        _notifyReload('resident', entityIdRaw);
        break;
      case 'resident_profile':
      case 'resident_document':
        await _invalidateHttp('/resident-dossiers');
        break;
      case 'resident_announcement':
        await _applyToOfflineRecords(
          OfflineCollections.residentAnnouncement,
          actionType,
          entityIdRaw,
          entityData,
        );
        await _invalidateHttp('/announcements');
        break;
      case 'org_requisites':
        await _applyToOfflineRecords(OfflineCollections.orgRequisites, actionType, entityIdRaw, entityData);
        await _invalidateHttp('/org-requisites');
        break;
      case 'organization':
        await _invalidateHttp('/organizations');
        break;
      case 'whatsapp_campaign':
        await _invalidateHttp('/whatsapp/campaigns');
        await _invalidateHttp('/whatsapp/recipients');
        await _invalidateHttp('/whatsapp/monthly-report');
        break;
      case 'whatsapp_settings':
        await _invalidateHttp('/whatsapp/bot/settings');
        await _invalidateHttp('/whatsapp/dialogs');
        await _invalidateHttp('/whatsapp/recipients');
        await _invalidateHttp('/whatsapp/monthly-report');
        break;
      case 'whatsapp_proxy':
        await _invalidateHttp('/whatsapp/proxy');
        await _invalidateHttp('/whatsapp/session');
        break;
      case 'backup':
        await _invalidateHttp('/backups');
        break;
      case 'pulse_query':
        // Аудит выгрузки не меняет записи. Результаты поиска не кэшируются.
        break;
      case 'session_event':
        await _invalidateHttp('/users');
        await _invalidateHttp('/activity-monitor');
        break;
      case 'user_location':
        await _invalidateHttp('/users');
        break;
      case 'user':
        // Аудит-события login/logout не меняют поля профиля (роль, права, аватар,
        // can_edit_offline). При пакетном `/sync/incremental` их могут быть сотни:
        // инвалидация `currentUserProvider` на каждое вызывала шторм из 100+
        // запросов `GET /users/me` и параллельных перезаписей `OfflineAuthVault`.
        final isSessionAuditOnly = actionType == 'login' || actionType == 'logout';
        if (isSessionAuditOnly) {
          break;
        }
        final myId = _ref.read(currentUserIdProvider);
        final targetUserId = _parseInt(entityIdRaw);
        final avatarUrl = entityData?['avatar_url'] as String?;
        if (avatarUrl != null && avatarUrl.isNotEmpty) {
          _ref.read(avatarCacheServiceProvider).invalidateAvatar(avatarUrl).ignore();
        }
        if (myId != null && targetUserId == myId) {
          if (entityData != null) {
            try {
              final prevCached = await UserCacheService.getCachedUser();
              final updatedMe = APIUserResponse.fromJson(entityData);
              if (prevCached?.avatarUrl != null &&
                  prevCached!.avatarUrl!.isNotEmpty &&
                  prevCached.avatarUrl != updatedMe.avatarUrl) {
                _ref.read(avatarCacheServiceProvider).invalidateAvatar(prevCached.avatarUrl!).ignore();
              }
              await UserCacheService.saveUser(updatedMe);
              await _ref
                  .read(offlineAuthVaultProvider)
                  .updateUserProfile(serverBaseUrl: AppConstants.baseUrl, user: updatedMe);
            } catch (e) {
              dev.log('⚠️ [DataSync] Failed to update UserCacheService for current user: $e', name: 'SYNC');
            }
          }
          if (_batchMode) {
            _batchPendingCurrentUserRefresh = true;
          } else {
            _ref.invalidate(currentUserProvider);
          }
        }
        await _applyToOfflineRecords(OfflineCollections.user, actionType, entityIdRaw, entityData);
        await _invalidateHttp('/users');
        _notifyReload('user', entityIdRaw);
        break;
      case 'user_permission':
        await _invalidateHttp('/permissions');
        break;
      case 'address_matcher_session':
      case 'address_matcher_rule':
        // Доставляется напрямую через RealtimeEventBus
        break;
      default:
        for (final path in realtimeHttpPrefixes(entityType)) {
          await _invalidateHttp(path);
        }
    }
  }

  void _publishBusEvent(RealtimeDomainEvent event) {
    try {
      _ref.read(realtimeEventBusProvider).publish(event);
    } catch (e) {
      dev.log('⚠️ [DataSync] Failed to publish to RealtimeEventBus: $e', name: 'SYNC');
    }
  }

  // Drift serializes the projection transactions even during parallel network reads.
  Set<String>? _pendingHttpPaths;
  Future<void> _invalidateHttp(String pathPrefix) async {
    final pending = _pendingHttpPaths;
    if (pending != null) {
      pending.add(pathPrefix);
      return;
    }
    await _ref.read(offlineCacheStoreProvider).invalidateHttpByPathPrefix(pathPrefix);
  }

  /// OFFLINE: событие сервера → запись офлайн-кэша (если коллекция
  /// предзагружена). Данные события накладываются на сохранённую запись:
  /// в событии бывают не все поля полного ответа API.
  Future<void> _applyToOfflineRecords(
    String collection,
    String actionType,
    dynamic entityIdRaw,
    dynamic entityData,
  ) async {
    final idStr = entityIdRaw?.toString() ?? '';
    if (idStr.isEmpty || idStr == '0') return;
    try {
      final store = _ref.read(offlineCacheStoreProvider);
      if (collection == OfflineCollections.account &&
          (await _syncRepo.pendingIds('account')).contains(_parseInt(idStr))) {
        return;
      }
      if (actionType == 'delete') {
        await store.deleteRecord(collection, idStr);
        return;
      }
      if (entityData is! Map) return;
      final changes = Map<String, dynamic>.from(entityData);
      final merged = await store.mergeRecord(collection, idStr, changes);
      if (merged == null &&
          (actionType == 'create' || actionType == 'update') &&
          await store.hasCollection(collection)) {
        final parentId = OfflineCacheStore.parentFor(collection, changes);
        await store.putRecords(collection, [
          OfflineRecord(idStr, {...changes, 'id': _parseInt(idStr) ?? idStr}, parentId: parentId),
        ]);
      }
    } catch (e) {
      dev.log('⚠️ [DataSync] offline record update failed: $e', name: 'SYNC');
      rethrow;
    }
  }

  static bool _isActiveCourtDecisionMap(Map<String, dynamic> data) {
    if (data['is_active_court_decision'] is bool) {
      return data['is_active_court_decision'] == true;
    }
    final stage = (data['stage'] ?? '').toString().toLowerCase();
    final hasDecision = data['has_court_decision'] == true;
    final rec = (data['recovery_status'] ?? 'unrecovered').toString().toLowerCase();
    return stage == 'court_decision' && hasDecision && rec == 'unrecovered';
  }

  Future<void> _invalidateLegalCaseHttpCaches() async {
    await _invalidateHttp('/legal-cases');
    await _invalidateHttp('/activity-monitor');
    await _invalidateHttp('/accounts');
    await _invalidateHttp('/payment-documents');
    await _invalidateHttp('/residents');
    await _invalidateHttp('/debt-notices');
    await _invalidateHttp('/action-logs');
  }

  /// Обработка WS-события `legal_case`:
  /// - сохраняет снимок `LegalCaseSummary` в `CachedRecords('legal_case', accountId)`;
  /// - мержит `legal_case` и `has_court_decision` в `CachedRecords('account', accountId)`;
  /// - инвалидирует HTTP-кэш всех затронутых экранов.
  Future<void> _handleLegalCase(
    String actionType,
    dynamic entityIdRaw,
    Map<String, dynamic>? entityData,
    RealtimeDomainEvent domainEvent,
  ) async {
    final accountId = _parseInt(entityData?['account_id']) ?? domainEvent.parentId ?? _parseInt(entityIdRaw);

    try {
      final store = _ref.read(offlineCacheStoreProvider);
      if (actionType == 'delete') {
        if (accountId != null && accountId > 0) {
          await store.deleteRecord(OfflineCollections.legalCase, accountId.toString());
          await store.mergeRecord(OfflineCollections.account, accountId.toString(), {
            'legal_case': null,
            'has_court_decision': false,
          });
        }
      } else if (entityData != null && accountId != null && accountId > 0) {
        final summaryJson = Map<String, dynamic>.from(entityData);
        summaryJson['account_id'] ??= accountId;
        final isActive = _isActiveCourtDecisionMap(summaryJson);
        summaryJson['is_active_court_decision'] = isActive;

        await store.putRecords(OfflineCollections.legalCase, [
          OfflineRecord(accountId.toString(), summaryJson, parentId: accountId),
        ]);
        await store.mergeRecord(OfflineCollections.account, accountId.toString(), {
          'legal_case': summaryJson,
          'has_court_decision': isActive,
        });
      }
    } catch (e) {
      dev.log('⚠️ [DataSync] legal_case cache update failed: $e', name: 'SYNC');
      rethrow;
    }

    await _invalidateLegalCaseHttpCaches();
    _notifyReload('legal_case', accountId ?? entityIdRaw);
  }

  Future<void> _invalidateReceiptReconcileHttpCaches() async {
    await _invalidateHttp('/receipt-reconcile');
    await _invalidateHttp('/payment-documents');
    await _invalidateHttp('/accounts');
    await _invalidateHttp('/activity-monitor');
    await _invalidateHttp('/action-logs');
    await _invalidateHttp('/legal-cases');
    await _invalidateHttp('/receipts');
  }

  /// Обработка WS-события `receipt_reconcile`:
  /// - сохраняет снимок элемента сверки в `CachedRecords('receipt_reconcile', itemId)`;
  /// - точечно инвалидирует HTTP-кэш связанных экранов.
  Future<void> _handleReceiptReconcile(
    String actionType,
    dynamic entityIdRaw,
    Map<String, dynamic>? entityData,
    RealtimeDomainEvent domainEvent,
  ) async {
    final itemId = _parseInt(entityData?['id']) ?? _parseInt(entityIdRaw);
    final accountId = _parseInt(entityData?['account_id']) ?? domainEvent.parentId;

    try {
      final store = _ref.read(offlineCacheStoreProvider);
      if (actionType == 'delete') {
        if (itemId != null && itemId > 0) {
          await store.deleteRecord(OfflineCollections.receiptReconcile, itemId.toString());
        }
      } else if (entityData != null && itemId != null && itemId > 0) {
        final itemJson = Map<String, dynamic>.from(entityData);
        itemJson['id'] ??= itemId;
        if (accountId != null) itemJson['account_id'] ??= accountId;
        await store.putRecords(OfflineCollections.receiptReconcile, [
          OfflineRecord(itemId.toString(), itemJson, parentId: accountId),
        ]);
      }
    } catch (e) {
      dev.log('⚠️ [DataSync] receipt_reconcile cache update failed: $e', name: 'SYNC');
      rethrow;
    }

    await _invalidateReceiptReconcileHttpCaches();
    _notifyReload('receipt_reconcile', itemId ?? entityIdRaw);
  }

  RealtimeDomainEvent _enrichPublishedEvent(
    String entityType,
    dynamic entityIdRaw,
    Map<String, dynamic>? entityData,
    RealtimeDomainEvent base,
  ) {
    if (entityType != 'legal_case' && entityType != 'receipt_reconcile') {
      return base;
    }
    final accountId =
        base.parentId ??
        _parseInt(entityData?['account_id']) ??
        (entityType == 'legal_case' ? _parseInt(entityIdRaw) : null);
    if (accountId == null || (base.parentId == accountId && base.parentType == 'account')) {
      return base;
    }
    return RealtimeDomainEvent(
      entityType: base.entityType,
      action: base.action,
      rawAction: base.rawAction,
      entityId: base.entityId,
      entityIdInt: base.entityIdInt,
      entityData: base.entityData,
      changes: base.changes,
      parentType: 'account',
      parentId: accountId,
      locationId: base.locationId,
      affectedIds: base.affectedIds,
      affectedScopes: base.affectedScopes,
      organizationId: base.organizationId,
      userId: base.userId,
      actorName: base.actorName,
      loggedAt: base.loggedAt,
      message: base.message,
      messageDetails: base.messageDetails,
      updatedAt: base.updatedAt,
      deviceId: base.deviceId,
      actionLogId: base.actionLogId,
      receivedAt: base.receivedAt,
    );
  }

  // ---------------------------------------------------------------------------
  // WS message handler
  // ---------------------------------------------------------------------------

  Future<void> _handleMessage(Map<String, dynamic> message) async {
    final generation = _generation;
    final msgId = message['msg_id']?.toString();
    final raw = message['type'] == 'action_sync' ? message['data'] : message;
    // Reserve the action in the same order as v3 and HTTP immediately.
    // A second queue could let v3 overtake an already received permission reset.
    if (msgId != null && msgId.isNotEmpty && !_inFlightMsgIds.add(msgId)) return;
    try {
      if (msgId != null && _processedMsgIds.contains(msgId)) {
        _realtimeService.ackMessage(msgId);
        return;
      }
      final type = message['type'];
      if (type == 'action_sync' || message.containsKey('action_type')) {
        if (raw is! Map || !await processAction(Map<String, dynamic>.from(raw))) {
          if (generation == _generation) _recovery.add(null);
          return;
        }
      } else if (type == 'user_location') {
        final locData = message['data'] as Map<String, dynamic>? ?? message;
        _publishBusEvent(
          RealtimeDomainEvent(
            entityType: 'user_location',
            action: RealtimeAction.update,
            rawAction: 'update',
            entityId: locData['user_id']?.toString(),
            entityIdInt: _parseInt(locData['user_id']),
            entityData: locData,
            receivedAt: DateTime.now(),
          ),
        );
      }
      if (generation != _generation || msgId == null || msgId.isEmpty) return;
      if (_processedMsgIds.length >= 1000) _processedMsgIds.remove(_processedMsgIds.first);
      _processedMsgIds.add(msgId);
      _realtimeService.ackMessage(msgId);
    } catch (e, stack) {
      dev.log('Realtime delivery failed', error: e, stackTrace: stack, name: 'SYNC');
      if (generation == _generation) _recovery.add(null);
    } finally {
      if (generation == _generation && msgId != null) _inFlightMsgIds.remove(msgId);
    }
  }

  /// Committed notifications share ordering with replay. The
  /// caller advances the server sequence only after this future succeeds.
  Future<void> applyCommittedScopes(
    Set<String> scopes, {
    required bool recovery,
    Map<String, Set<String>> entityIds = const {},
    int? actionHead,
    bool gisAppealImport = false,
  }) {
    if (scopes.isEmpty) return Future.value();
    return _serialize(() async {
      final generation = _generation;
      final selected = scopes.map((s) => s.toLowerCase()).toSet();
      final reset = selected.contains('system') || selected.contains('all');
      String? access;
      if (reset || selected.contains('user_permission')) {
        await _ref.read(permissionStateProvider.notifier).ensureLoaded();
        if (generation != _generation) throw StateError('Session changed during recovery');
        final grants = _ref.read(permissionStateProvider);
        if (!grants.isLoaded) throw StateError('Missing permissions');
        final keys = grants.permissions.keys.where(grants.hasPermission).toList()..sort();
        access = keys.join('|');
      }
      final permissionsChanged = !reset && access != null && access != _appliedAccess;
      final notifications = reset ? const {'system'} : {...selected, if (permissionsChanged) 'system'};
      final eventIds = reset || permissionsChanged ? const <String, Set<String>>{} : entityIds;
      final events = [for (final scope in notifications) _committedEvent(scope, eventIds)];
      final bus = _ref.read(realtimeEventBusProvider);
      // Never read ahead while permissions or the local epoch are changing.
      final readAhead = !recovery && !reset && access == null;
      await _refreshScopes(
        permissionsChanged ? {'system'} : selected,
        recovery: recovery,
        entityIds: entityIds,
        appeal: gisAppealImport,
        resetReplay: reset,
        actionHead: actionHead,
        onInvalidated: readAhead ? () => events.forEach(bus.publishForRemoteReaders) : null,
      );
      if (generation != _generation) throw StateError('Session changed during recovery');
      if (access != null) _appliedAccess = access;
      for (final event in events) {
        bus.publish(event, includeRemoteReaders: !readAhead);
      }
    }, scopes: scopes);
  }

  RealtimeDomainEvent _committedEvent(String scope, Map<String, Set<String>> entityIds) {
    final raw = entityIds[scope];
    final ids = scope == 'management_company' && raw != null && raw.isNotEmpty && raw.length <= 100
        ? List<Object>.unmodifiable(raw)
        : realtimePointIds(raw)?.toList(growable: false);
    final primary = ids?.length == 1 ? ids!.single.toString() : '0';
    final meterIds = scope == 'meter_value' ? realtimePointIds(entityIds['meter']) : null;
    final boilers = equipmentScopes.contains(scope) && scope != 'incident_equipment_defect'
        ? realtimePointIds(entityIds['equipment_boiler'])
        : null;
    final units = boilers == null ? null : realtimePointIds(entityIds['boiler_equipment_unit']);
    final changes = <String, dynamic>{
      if (ids != null) 'point_reload': true,
      if (meterIds != null) 'affected_meter_ids': meterIds.toList(growable: false),
      if (boilers != null) 'affected_boiler_house_ids': boilers.toList(growable: false),
      if (units != null) 'affected_unit_ids': units.toList(growable: false),
    };
    return RealtimeDomainEvent(
      entityType: scope,
      action: RealtimeAction.reload,
      rawAction: 'reload',
      entityId: primary,
      entityIdInt: int.tryParse(primary),
      affectedIds: ids,
      changes: changes.isEmpty ? null : changes,
      affectedScopes: [scope == 'system' ? 'all' : scope],
      receivedAt: DateTime.now(),
    );
  }

  Future<void> performSystemReload({
    List<String> scopes = const [],
    int? organizationId,
    bool publishEvent = true,
  }) => _serialize(() async {
    await _refreshScopes(scopes.toSet(), recovery: true, entityIds: const {});
    if (publishEvent) {
      _publishBusEvent(
        RealtimeDomainEvent(
          entityType: 'system',
          action: RealtimeAction.reload,
          rawAction: 'reload',
          affectedScopes: scopes,
          organizationId: organizationId,
          receivedAt: DateTime.now(),
        ),
      );
    }
  }, scopes: scopes.toSet());

  Future<void> _refreshScopes(
    Set<String> scopes, {
    required bool recovery,
    required Map<String, Set<String>> entityIds,
    bool resetReplay = false,
    bool appeal = false,
    int? actionHead,
    void Function()? onInvalidated,
  }) async {
    final generation = _generation;
    void ensureActive() {
      if (generation != _generation || _batchAppliedController.isClosed) {
        throw StateError('Stale recovery');
      }
    }

    final full = scopes.isEmpty || scopes.contains('all') || scopes.contains('system');
    final store = _ref.read(offlineCacheStoreProvider);
    if (full) {
      await store.invalidateAllHttp();
    } else {
      await store.invalidateHttpPrefixes(scopes.expand(realtimeHttpPrefixes));
    }
    ensureActive();
    onInvalidated?.call();
    final installed = await store.installedProjections(scopes, full: full);
    // These partial collections are reconstructed from GET results on demand.
    // A missed deletion cannot be repaired by the full-list warmer.
    const partial = {
      'benefit',
      'subsidy',
      'debt_notice',
      'payment_promise',
      'meter_reading',
      'meter',
      'meter_value',
      'resident',
      'resident_announcement',
      'gis_executor',
      'house_document',
      'legal_case',
      'receipt_reconcile',
    };
    const mapScopes = {
      'boiler_house': PermissionKey.boilerHouseRead,
      'saved_location': PermissionKey.savedLocationRead,
      'incident': PermissionKey.incidentRead,
    };
    const warmable = {
      'account',
      'payment_document',
      'cashier_shift',
      'user',
      'org_requisites',
      'management_company',
      'tariff',
      'extra_service',
    };
    final requested = {
      if (full) ...warmable,
      ...scopes.where(warmable.contains),
      if (scopes.contains('cashier_operation')) ...{'cashier_shift', 'payment_document'},
      if (scopes.contains('legal_case')) 'account',
      if (scopes.contains('receipt_reconcile') || scopes.contains('account')) 'payment_document',
    };
    final known = <String>{...installed, if (full) ..._knownProjections};
    final partialCandidates = {
      for (final type in partial)
        if (!installed.contains(type) && (full || scopes.contains(type))) type,
    };
    final present = await store.knownCollections({...requested.difference(known), ...partialCandidates});
    for (final type in present.intersection(partialCandidates)) {
      await store.invalidateRecords(type, preserve: await _syncRepo.pendingIds(type));
    }
    known.addAll(requested.intersection(present));
    _knownProjections.addAll(known);
    final companyUpdate = !full && scopes.contains('management_company');
    if (companyUpdate) {
      _syncRepo.invalidateSnapshot('saved_location');
      known.add(OfflineCollections.managementCompany);
    }
    final chat = full || scopes.any(const {'comment', 'incident_comment', 'incident_attachment'}.contains);
    final network = full || scopes.any(networkScopes.contains);
    final equipment = full || scopes.any(equipmentScopes.contains);
    final telemetry = full || scopes.any(telemetryScopes.contains);
    final map = mapScopes.keys
        .where((scope) => full || scopes.contains(scope) || scopes.contains('${scope}_photo'))
        .toSet();
    ensureActive();
    if (known.isEmpty && !chat && !network && !equipment && !telemetry && map.isEmpty) return;

    await _ref.read(permissionStateProvider.notifier).ensureLoaded();
    ensureActive();
    final permissions = _ref.read(permissionStateProvider);
    if (!permissions.isLoaded) throw StateError('Permissions unavailable during recovery');
    // Snapshot watermark and action ids share the v2 namespace. Never compare
    // a v3 sequence to an ActionLog id.
    var watermark = actionHead ?? _lastWSActionLogId;
    var hasServerCursor = actionHead != null;
    var bootstrapIds = actionHead != null;
    Map? manifest;
    // A broad bootstrap requires the manifest anyway. Read its watermark
    // in the same roundtrip instead of asking for cursor_only first.
    final needManifest = installed.any((name) {
      if (full) return true;
      final scope = realtimePointScope(name);
      if (scope == null) return true;
      return scopes.contains(scope) && realtimePointIds(entityIds[scope]) == null;
    });
    if (needManifest || (actionHead == null &&
        (recovery || full || map.isNotEmpty || known.isNotEmpty || network || equipment || chat))) {
      try {
        final status = await _ref
            .read(dioProvider)
            .get(
              '/sync/status',
              queryParameters: {if (!needManifest) 'cursor_only': true, 'capabilities': true},
              options: Options(extra: const {offlineBypassExtraKey: true}),
            );
        final data = status.data as Map;
        bootstrapIds = data['bootstrap_ids'] == true;
        if (data['sections'] is Map) manifest = data['sections'] as Map;
        hasServerCursor = data.containsKey('last_action_id');
        if (hasServerCursor) watermark = _parseInt(data['last_action_id']) ?? 0;
      } on DioException catch (e) {
        if (!_unavailable(e)) rethrow;
      }
    }
    ensureActive();
    final rebuilt = <String>{};
    final rows = <String>{};
    final pool = RealtimeRefreshPool(ensureActive);
    Future<void> refreshMapAndChats() async {
      // Parent deletions can cascade. Preserve the dependency order across
      // map types and hydrate chat history only after applying incident rows.
      for (final type in map) {
        _syncRepo.invalidateSnapshot(type);
        if (!permissions.hasPermission(mapScopes[type]!)) {
          await _dropMapScope(type);
          rebuilt.add(type);
          continue;
        }
        final ids = full ? null : realtimePointIds(entityIds[type], limit: 12);
        if (ids != null) {
          await pool.each(ids, (id) async {
            await _refreshMapRow(type, id);
            rows.add('realtime:row:$type:$id');
            rows.add('realtime:photos:$type:$id');
          });
        } else {
          await pool.run(() async {
            try {
              switch (type) {
                case 'boiler_house':
                  await _ref.read(boilerHouseServiceProvider).getAllBoilerHouses(forceRefresh: true);
                case 'saved_location':
                  await _ref.read(locationServiceProvider).refreshMapLocations(forceRefresh: true);
                case 'incident':
                  await _ref.read(incidentServiceProvider).getAllIncidents();
              }
            } on DioException catch (e) {
              if (!_unavailable(e)) rethrow;
              await _dropMapScope(type);
            }
            rebuilt.add(type);
            rebuilt.add('${type}_photo');
          });
        }
      }
      ensureActive();
      if (chat) {
        _syncRepo.invalidateSnapshot('incident_comment');
        final target = full ? null : entityIds['incident'];
        final parents = target == null || target.isEmpty
            ? await _syncRepo.cachedChats()
            : target.map(int.tryParse).whereType<int>().where((id) => id > 0).toSet();
        await pool.each(parents, (id) async {
          var unavailable =
              !permissions.hasPermission(PermissionKey.incidentCommentRead) ||
              !permissions.hasPermission(PermissionKey.incidentRead);
          var comments = const <IncidentComment>[];
          if (!unavailable) {
            try {
              comments = await _ref.read(commentServiceProvider).getComments(id);
            } on DioException catch (e) {
              if (!_unavailable(e)) rethrow;
              unavailable = true;
            }
          }
          ensureActive();
          await _syncRepo.replaceChatHistory(id, comments, unavailable: unavailable);
          rows.add('realtime:chat:$id');
        });
      }
    }

    Future<bool> fetchNetworkOrClear(HeatingNetworkService service) async {
      if (!permissions.hasPermission(PermissionKey.heatingNetworkRead)) return true;
      try {
        await pool.run(() => service.fetchFullNetwork(forceRefresh: true));
        return false;
      } on DioException catch (e) {
        // /heating-network/full — коллекционный эндпоинт (пустой граф = 200 []).
        // 404/410 здесь означают временную недоступность маршрута, а не удаление графа.
        if (e.response?.statusCode != 403) rethrow;
        return true;
      }
    }

    Future<void> refreshNetwork() async {
      _syncRepo.invalidateSnapshot('heating_network');
      final service = _ref.read(heatingNetworkServiceProvider);
      service.invalidateCache();
      // Держим `clear` неизменяемым (`final`): при мутации captured-`bool`
      // внутри `try/await/catch` dart2js (Dart 3.11) не обновляет SSA-регистр
      // на ветке успешного `try`, и `if (clear)` в Web очищает граф после 200.
      final clear = await fetchNetworkOrClear(service);
      if (clear) {
        await _syncRepo.upsertServerNetworkGraph(const [], const [], reconcileMissing: true);
      }
      if (clear || full || scopes.contains('pipe_inspection') || scopes.contains('pipe_segment')) {
        final entries = (await _syncRepo.cachedInspectionSegments()).entries;
        final ids = clear || full || scopes.contains('pipe_inspection')
            ? null
            : realtimePointIds(entityIds['pipe_segment']);
        await pool.each(entries.where((entry) => ids == null || ids.contains(entry.key)), (entry) async {
          var remove = clear;
          if (!remove) {
            try {
              await service.listSegmentInspections(entry.key, segmentLocalUuid: entry.value);
            } on DioException catch (e) {
              if (!_unavailable(e)) rethrow;
              remove = true;
            }
          }
          if (remove) await _syncRepo.upsertServerPipeInspections(entry.key, const []);
        });
      }
      rebuilt.addAll(const {'network_node', 'pipe_segment'});
    }

    Future<void> refreshEquipment() async {
      _syncRepo.invalidateSnapshot('equipment');
      final service = _ref.read(equipmentServiceProvider);
      final allowed = permissions.hasPermission(PermissionKey.equipmentRead);
      // Only detailed triggers guarantee both ends of moves. Old servers,
      // wide reloads and defects without their equipment parent stay broad.
      final targeted =
          allowed &&
          !full &&
          scopes.contains('equipment_boiler') &&
          !scopes.contains('incident_equipment_defect');
      final boilers = targeted ? realtimePointIds(entityIds['equipment_boiler']) : null;
      final units = boilers == null ? null : realtimePointIds(entityIds['boiler_equipment_unit']);
      final detailIds = await _syncRepo.cachedEquipmentDetails();
      final summaries = boilers ?? await _syncRepo.cachedEquipmentBoilers();
      await pool.each(summaries, (id) async {
        if (!allowed) {
          await _syncRepo.removeCachedEquipment(id);
          return;
        }
        try {
          await service.getBoilerHouseSummary(id, allowOfflineFallback: false);
        } on DioException catch (e) {
          if (!_unavailable(e)) rethrow;
          await _syncRepo.removeCachedEquipment(id);
        }
      });
      // Summaries can remove children of moved units. Apply details only
      // after all source and destination summaries have committed.
      await pool.each(units == null ? detailIds : detailIds.intersection(units), (id) async {
        if (!allowed) {
          await _syncRepo.deleteEquipmentUnitByBackendId(id);
          return;
        }
        try {
          await service.getUnitDetail(id, includeArchived: true, allowOfflineFallback: false);
        } on DioException catch (e) {
          if (!_unavailable(e)) rethrow;
          await _syncRepo.deleteEquipmentUnitByBackendId(id);
        }
      });
      if (boilers == null) {
        rebuilt.addAll(equipmentScopes);
      } else {
        for (final scope in scopes.where(equipmentScopes.contains)) {
          for (final id in realtimePointIds(entityIds[scope]) ?? const <int>{}) {
            rows.add('realtime:row:$scope:$id');
          }
        }
      }
    }

    Future<void> refreshTelemetry() async {
      final service = _ref.read(telemetryServiceProvider);
      await pool.each(await service.getCachedOverview(), (row) async {
        if (!permissions.hasPermission(PermissionKey.boilerHouseRead)) {
          await service.clearCachedLatest(row.boilerHouseId);
          return;
        }
        try {
          final twin = await service.fetchDigitalTwin(row.boilerHouseId);
          if (twin.latest == null) await service.clearCachedLatest(row.boilerHouseId);
        } on DioException catch (e) {
          if (!_unavailable(e)) rethrow;
          await service.clearCachedLatest(row.boilerHouseId);
        }
      });
    }

    Future<void> refreshCaches() async {
      // A large GIS import or an object-level restriction can hide all IDs.
      // The journal may also have folded unrelated writes into this page:
      // always honour an explicit billing change and repair moved accounts.
      final checkDocumentParents = !full &&
          (appeal || scopes.contains('incident')) &&
          scopes.contains('account') &&
          realtimePointIds(entityIds['account'], limit: 12) == null &&
          !scopes.any(const {'payment_document', 'cashier_operation', 'receipt_reconcile'}.contains) &&
          permissions.hasPermission(PermissionKey.accountRead) &&
          known.remove('payment_document');
      if (!full && bootstrapIds) {
        // New servers emit these child changes explicitly. A parent edit by
        // itself does not require copying every phone or XLS payment again.
        for (final child in const {'account_phone', 'xls_payment_detail', 'receipt_reconcile_batch'}) {
          if (!scopes.contains(child)) known.remove(child);
        }
      }
      if (!full && permissions.hasPermission(PermissionKey.accountRead)) {
        // A complete archive can replace a document by id. A latest-only
        // legacy cache still needs the previous period when the last row goes.
        final directDocument =
            bootstrapIds &&
            installed.contains('payment_document') &&
            realtimePointIds(entityIds['payment_document']) != null &&
            !scopes.any(const {'receipt_reconcile', 'account', 'legal_case'}.contains);
        if (directDocument) known.remove('payment_document');
        await pool.run(() => _refreshFinancialRows(store, scopes, entityIds, known, rows, ensureActive));
        if (directDocument) known.add('payment_document');
      }
      if (known.isNotEmpty) {
        ensureActive();
        rebuilt.addAll(
          await _ref
              .read(offlineCacheServiceProvider)
              .refreshKnownCollections(
                known,
                pool: pool,
                installed: installed,
                manifest: manifest,
                bootstrapIds: bootstrapIds,
                entityIds: full ? const {} : entityIds,
                rowMarkers: rows,
                updateCompanyLabels:
                    companyUpdate && permissions.hasPermission(PermissionKey.savedLocationRead),
              ),
        );
      }
      if (checkDocumentParents && known.contains('account')) {
        final affected = await store.staleDocumentAccounts();
        await pool.each(affected, (id) => _refreshFinancialRows(
          store, const {'account'}, {'account': {'$id'}}, {'payment_document'}, rows, ensureActive,
        ));
      }
    }

    await Future.wait([
      refreshMapAndChats(),
      if (network) refreshNetwork(),
      if (equipment) refreshEquipment(),
      if (telemetry) refreshTelemetry(),
      if (known.isNotEmpty) refreshCaches(),
    ]);
    ensureActive();
    await _syncRepo.transaction(() async {
      if (resetReplay && hasServerCursor) {
        await _syncRepo.resetReplay(watermark, SyncService.cursorKey, SyncService.replayKey);
      }
      for (final key in {...rows, for (final type in rebuilt) 'realtime:scope:$type'}) {
        if (watermark > 0) await _syncRepo.updateSyncCursor(key, watermark);
      }
      ensureActive();
    });
    if (resetReplay && hasServerCursor) {
      _lastWSActionLogId = watermark;
      _processedMsgIds.clear();
    }
  }

  static bool _unavailable(DioException error) => const {403, 404, 410}.contains(error.response?.statusCode);

  Future<void> _dropMapScope(String type) async {
    switch (type) {
      case 'incident':
        await _syncRepo.reconcileIncidents(const []);
      case 'saved_location':
        await _syncRepo.reconcileSavedLocations(const []);
        await _syncRepo.saveMapDirectory(null);
      case 'boiler_house':
        await _syncRepo.reconcileBoilerHouses(const [], cascade: false);
    }
  }

  Future<void> _refreshMapRow(String type, int id) async {
    try {
      switch (type) {
        case 'incident':
          await _ref.read(incidentServiceProvider).getIncident(id, requireServer: true);
        case 'saved_location':
          await _ref.read(locationServiceProvider).getSavedLocation(id, requireServer: true);
        case 'boiler_house':
          await _ref.read(boilerHouseServiceProvider).getBoilerHouse(id, requireServer: true);
      }
    } on DioException catch (e) {
      if (!_unavailable(e)) rethrow;
      if ((await _syncRepo.pendingIds(type)).contains(id)) return;
      if (type == 'saved_location') await _syncRepo.deleteSavedLocation(id);
      if (type == 'incident') await _syncRepo.deleteIncident(id);
      if (type == 'boiler_house') {
        if (e.response?.statusCode == 403) {
          await _syncRepo.deleteBoilerHouse(id);
        } else {
          await _syncRepo.deleteBoilerHouseCascade(id);
        }
      }
    }
  }

  /// An operation id belongs to the cash journal. It must never be used as
  /// the id of a payment document. Resolve the latest period per account,
  /// including the previous period when a newer document disappeared.
  Future<void> _refreshFinancialRows(
    OfflineCacheStore store,
    Set<String> scopes,
    Map<String, Set<String>> entityIds,
    Set<String> known,
    Set<String> rows,
    void Function() ensureActive,
  ) async {
    const account = OfflineCollections.account;
    const document = OfflineCollections.paymentDocument;
    if (!known.contains(account) && !known.contains(document)) return;
    Set<int>? target(String scope) {
      final ids = entityIds[scope];
      if (ids == null || ids.isEmpty || ids.length > 12) return null;
      final result = ids.map(int.tryParse).whereType<int>().where((id) => id > 0).toSet();
      return result.length == ids.length ? result : null;
    }

    final accounts = target(account);
    final docs = target(document);
    final dio = _ref.read(dioProvider);
    Future<dynamic> fetch(String path, {Map<String, dynamic>? query}) async {
      ensureActive();
      try {
        final response = await dio.get(
          path,
          queryParameters: query,
          options: Options(extra: const {offlineNoStoreExtraKey: true, offlineBypassExtraKey: true}),
        );
        ensureActive();
        if (response.extra[offlineCacheExtraKey] == true || response.data == null) {
          throw StateError('Server response required for $path');
        }
        return response.data;
      } on DioException catch (e) {
        if (!_unavailable(e)) rethrow;
        ensureActive();
        return null;
      }
    }

    if (known.contains(account) && accounts != null && !scopes.contains('legal_case')) {
      for (final id in accounts) {
        final data = await fetch('/accounts/$id');
        if (data != null && (data is! Map || _parseInt(data['id']) != id)) {
          throw const FormatException('Invalid account id');
        }
        await _syncRepo.transaction(() async {
          await store.replaceKeys(
            account,
            {'$id'},
            data == null ? const [] : OfflineResolver.accountRecords([data]),
            preserve: await _syncRepo.pendingIds(account),
          );
        });
        rows.add('realtime:row:$account:$id');
      }
      known.remove(account);
    }
    if (!known.contains(document) ||
        scopes.contains('receipt_reconcile') ||
        (scopes.contains(account) && accounts == null) ||
        ((scopes.contains(document) || scopes.contains('cashier_operation')) && docs == null)) {
      return;
    }
    final parents = <int>{...?accounts};
    for (final id in docs ?? const <int>{}) {
      final old = await store.getRecord(document, '$id');
      final previousParent = _parseInt(old?['account_id']);
      if (previousParent != null) parents.add(previousParent);
      final data = await fetch('/payment-documents/$id');
      if (data != null) {
        if (data is! Map || _parseInt(data['id']) != id || _parseInt(data['account_id']) == null) {
          throw const FormatException('Invalid payment document');
        }
        parents.add(_parseInt(data['account_id'])!);
      } else if (previousParent == null) {
        // A legacy delete may already have removed the cached parent id.
        return;
      }
      rows.add('realtime:row:$document:$id');
    }
    if (parents.isEmpty) return;
    final history = await store.warmedAt('payment_documents_full') != null;
    for (final id in parents) {
      // Старые клиенты сохраняли только последний период. Если уже получен
      // полный архив, обновление одного ЛС не должно стирать прошлые месяцы.
      final records = <OfflineRecord>[];
      final seen = <String>{};
      const limit = 100;
      int? expected;
      do {
        final result = await fetch(
          '/payment-documents/',
          query: {
            'account_id': id,
            'latest_only': !history,
            if (history) ...{
              'include_backfill': true,
              'off_balance': 'all',
              'sort_by': 'period',
              'sort_order': 'asc',
              'limit': limit,
              'skip': records.length,
            },
          },
        );
        final items = result == null ? const [] : (result as Map)['items'] as List;
        final page = OfflineResolver.paymentDocRecords(items);
        if (page.length != items.length || page.any((r) => r.parentId != id || !seen.add(r.id))) {
          throw const FormatException('Invalid payment document account or repeated page');
        }
        records.addAll(page);
        if (!history) break;
        final total = result == null ? 0 : _parseInt(result['total']);
        expected ??= total;
        if (total != expected || (total != null && records.length > total)) {
          throw StateError('Payment history changed during refresh');
        }
        if (expected == null ? page.length < limit : records.length == expected) break;
        if (page.isEmpty) throw StateError('Incomplete payment history');
      } while (true);
      ensureActive();
      await _syncRepo.transaction(() async {
        if (!history && await store.warmedAt('payment_documents_full') != null) {
          throw StateError('Full payment history loaded during refresh');
        }
        ensureActive();
        await store.replaceRecords(
          document,
          records,
          parentId: id,
          preserve: await _syncRepo.pendingIds(document),
        );
      });
      for (final record in records) {
        rows.add('realtime:row:$document:${record.id}');
      }
    }
    known.remove(document);
  }

  void _notifyReload(String entityType, dynamic entityId) {
    dev.log('[DataSync] $entityType изменился (id=$entityId)', name: 'SYNC');
  }

  Future<void> _handleIncident(String actionType, dynamic entityId, Map<String, dynamic>? entityData) async {
    if (actionType == 'delete') {
      final id = _parseInt(entityId);
      if (id != null) {
        await _syncRepo.deleteIncident(id);
        _fireRefreshIfNotBatch();
      }
      return;
    }

    if (entityData != null) {
      try {
        final cleanData = Map<String, dynamic>.from(entityData);
        cleanData.remove('boiler_house');
        cleanData.remove('affected_house_details');
        // Фото обрабатываются отдельными WS-событиями incident_photo (create/delete)
        cleanData.remove('photos');

        final incident = IncidentResponse.fromJson(cleanData);
        await _syncRepo.upsertIncidents([incident]);
        _fireRefreshIfNotBatch();
      } catch (e) {
        dev.log('[DataSync] Failed to parse incident entity_data: $e', name: 'SYNC');
        rethrow;
      }
    }
  }

  Future<void> _handleBoilerHouse(
    String actionType,
    dynamic entityId,
    Map<String, dynamic>? entityData,
  ) async {
    if (actionType == 'delete') {
      final id = _parseInt(entityId);
      if (id != null) {
        await _syncRepo.deleteBoilerHouseCascade(id);
        _fireRefreshIfNotBatch();
      }
      return;
    }

    if (entityData != null) {
      try {
        final normalized = _normalizeEntityKeys(entityData);
        final bh = BoilerHouseResponse.fromJson(normalized);
        await _syncRepo.upsertBoilerHouses([bh]);
        _fireRefreshIfNotBatch();
        dev.log('✅ [DataSync] Upserted boiler_house id=${bh.id}', name: 'SYNC');
      } catch (e, stack) {
        dev.log('[DataSync] Failed to parse boiler_house entity_data: $e\n$stack', name: 'SYNC');
        rethrow;
      }
    }
  }

  Future<void> _handleSavedLocation(
    String actionType,
    dynamic entityId,
    Map<String, dynamic>? entityData,
  ) async {
    if (actionType == 'delete') {
      final id = _parseInt(entityId);
      if (id != null) {
        await _syncRepo.deleteSavedLocation(id);
        _fireRefreshIfNotBatch();
      }
      return;
    }

    if (entityData != null) {
      try {
        final normalized = _normalizeEntityKeys(entityData);
        final loc = SavedLocationResponse.fromJson(normalized);
        await _syncRepo.upsertSavedLocations([loc]);
        _fireRefreshIfNotBatch();
        dev.log('✅ [DataSync] Upserted saved_location id=${loc.id}', name: 'SYNC');
      } catch (e, stack) {
        dev.log('[DataSync] Failed to parse saved_location entity_data: $e\n$stack', name: 'SYNC');
        rethrow;
      }
    }
  }

  Future<void> _handleComment(String actionType, dynamic entityId, Map<String, dynamic>? entityData) async {
    if (actionType == 'delete') {
      final id = _parseInt(entityId) ?? _parseInt(entityData?['id']);
      if (id != null && id > 0) {
        final affectedIncidentId = await _syncRepo.deleteComment(id);
        final incId = affectedIncidentId ?? _parseInt(entityData?['incident_id']);
        if (incId != null && (_ref.read(unreadCountsProvider)[incId] ?? 0) > 0) {
          _ref.read(unreadCountsProvider.notifier).fetchAll().ignore();
        }
        _fireRefreshIfNotBatch();
      }
      return;
    }

    if (entityData != null) {
      try {
        final comment = IncidentComment.fromJson(entityData);
        await _syncRepo.upsertComments(comment.incidentId, [comment]);
        _fireRefreshIfNotBatch();

        if (actionType == 'create' && !comment.isSystemMessage) {
          final myId = _ref.read(currentUserIdProvider);
          final isFromResident = comment.residentId != null;
          final isFromOtherStaff = comment.userId != null && (myId == null || comment.userId != myId);
          if (isFromResident || isFromOtherStaff) {
            _ref.read(unreadCountsProvider.notifier).handleIncomingComment(comment.incidentId);
          }
        }
      } catch (e) {
        dev.log('[DataSync] Failed to parse comment entity_data: $e', name: 'SYNC');
        rethrow;
      }
    }
  }

  Future<void> _handlePhoto(
    String actionType,
    String entityType,
    dynamic entityId,
    Map<String, dynamic>? entityData,
  ) async {
    dev.log(
      '📸 [DataSync] _handlePhoto: actionType=$actionType, entityType=$entityType, entityId=$entityId',
      name: 'SYNC',
    );
    if (actionType == 'delete') {
      final id = _parseInt(entityId);
      if (id != null) {
        switch (entityType) {
          case 'incident_photo':
            await _syncRepo.deleteIncidentPhoto(id);
            _fireRefreshIfNotBatch();
            break;
          case 'saved_location_photo':
            await _syncRepo.deleteLocationPhoto(id);
            break;
          case 'boiler_house_photo':
            await _syncRepo.deleteBoilerPhoto(id);
            break;
        }
      }
    } else if (entityData != null) {
      try {
        final photoId = _parseInt(entityData['id']) ?? _parseInt(entityId) ?? 0;
        final parentId =
            _parseInt(entityData['entity_id']) ??
            _parseInt(entityData['location_id']) ??
            _parseInt(entityData['boiler_house_id']) ??
            _parseInt(entityData['incident_id']) ??
            0;
        final url = (entityData['url'] ?? entityData['file_url']) as String? ?? '';
        final thumbnailUrl = entityData['thumbnail_url'] as String?;
        final createdAt = entityData['created_at'] as String?;
        if (parentId <= 0) return;

        final photo = PhotoInfo(id: photoId, url: url, thumbnailUrl: thumbnailUrl, createdAt: createdAt);

        if (entityType == 'incident_photo') {
          await _syncRepo.upsertIncidentPhotos(parentId, [photo]);
          _fireRefreshIfNotBatch();
        } else if (entityType == 'saved_location_photo') {
          await _syncRepo.upsertLocationPhotos(parentId, [photo]);
        } else if (entityType == 'boiler_house_photo') {
          await _syncRepo.upsertBoilerPhotos(parentId, [photo]);
        }
      } catch (e) {
        dev.log('[DataSync] Failed to upsert photo: $e', name: 'SYNC');
        rethrow;
      }
    }
  }

  Future<void> _handleNetworkNode(
    String actionType,
    dynamic entityIdRaw,
    Map<String, dynamic>? entityData,
  ) async {
    final id = _parseInt(entityIdRaw) ?? _parseInt(entityData?['id']);
    if (actionType == 'delete' || entityData?['deleted_at'] != null) {
      if (id != null && id > 0) {
        await _syncRepo.deleteServerNetworkNodeById(id);
      }
      await _invalidateHttp('/heating-network');
      return;
    }
    if (entityData != null && (entityData['local_uuid'] ?? '').toString().isNotEmpty) {
      try {
        final node = NetworkNodeModel.fromJson(entityData);
        await _syncRepo.upsertSingleServerNetworkNode(node);
      } catch (e) {
        dev.log('[DataSync] Failed to upsert network_node: $e', name: 'SYNC');
        rethrow;
      }
    }
    await _invalidateHttp('/heating-network');
  }

  Future<void> _handlePipeSegment(
    String actionType,
    dynamic entityIdRaw,
    Map<String, dynamic>? entityData,
  ) async {
    final id = _parseInt(entityIdRaw) ?? _parseInt(entityData?['id']);
    if (actionType == 'delete' || entityData?['deleted_at'] != null) {
      if (id != null && id > 0) {
        await _syncRepo.deleteServerPipeSegmentById(id);
      }
      await _invalidateHttp('/heating-network');
      return;
    }
    if (entityData != null && (entityData['local_uuid'] ?? '').toString().isNotEmpty) {
      try {
        final seg = PipeSegmentModel.fromJson(entityData);
        await _syncRepo.upsertSingleServerPipeSegment(seg);
      } catch (e) {
        dev.log('[DataSync] Failed to upsert pipe_segment: $e', name: 'SYNC');
        rethrow;
      }
    }
    await _invalidateHttp('/heating-network');
  }

  Future<void> _handlePipeInspection(
    String actionType,
    dynamic entityIdRaw,
    Map<String, dynamic>? entityData,
  ) async {
    final id = _parseInt(entityIdRaw) ?? _parseInt(entityData?['id']);
    if (actionType == 'delete' || entityData?['deleted_at'] != null) {
      if (id != null && id > 0) {
        await _syncRepo.deletePipeInspectionByBackendId(id);
      }
      await _invalidateHttp('/heating-network');
      return;
    }
    if (entityData != null && (entityData['local_uuid'] ?? '').toString().isNotEmpty) {
      final insp = PipeInspectionModel.fromJson(
        entityData,
        pipeSegmentLocalUuid: entityData['pipe_segment_local_uuid']?.toString() ?? '',
      );
      await _syncRepo.upsertSinglePipeInspection(insp);
    }
    await _invalidateHttp('/heating-network');
  }

  Future<void> _handleEquipmentUnit(
    String actionType,
    dynamic entityIdRaw,
    Map<String, dynamic>? entityData,
  ) async {
    final id = _parseInt(entityIdRaw) ?? _parseInt(entityData?['id']);
    if (actionType == 'delete' || entityData?['deleted_at'] != null) {
      if (id != null && id > 0) {
        await _syncRepo.deleteEquipmentUnitByBackendId(id);
      }
      await _invalidateHttp('/equipment');
      _notifyReload('boiler_equipment_unit', entityIdRaw);
      return;
    }
    if (entityData != null && (entityData['local_uuid'] ?? '').toString().isNotEmpty) {
      try {
        final unit = BoilerEquipmentUnitModel.fromJson(entityData);
        await _syncRepo.upsertSingleEquipmentUnit(unit);
      } catch (e) {
        dev.log('[DataSync] Failed to upsert boiler_equipment_unit: $e', name: 'SYNC');
        rethrow;
      }
    }
    await _invalidateHttp('/equipment');
    _notifyReload('boiler_equipment_unit', entityIdRaw);
  }

  Future<void> _handleEquipmentComponent(
    String actionType,
    dynamic entityIdRaw,
    Map<String, dynamic>? entityData,
  ) async {
    final id = _parseInt(entityIdRaw) ?? _parseInt(entityData?['id']);
    if (actionType == 'delete' || entityData?['deleted_at'] != null) {
      if (id != null && id > 0) {
        await _syncRepo.deleteEquipmentComponentByBackendId(id);
      }
      await _invalidateHttp('/equipment');
      _notifyReload('equipment_component', entityIdRaw);
      return;
    }
    if (entityData != null && (entityData['local_uuid'] ?? '').toString().isNotEmpty) {
      try {
        final comp = EquipmentComponentModel.fromJson(entityData);
        await _syncRepo.upsertSingleEquipmentComponent(comp);
      } catch (e) {
        dev.log('[DataSync] Failed to upsert equipment_component: $e', name: 'SYNC');
        rethrow;
      }
    }
    await _invalidateHttp('/equipment');
    _notifyReload('equipment_component', entityIdRaw);
  }

  Future<void> _handleEquipmentDocument(
    String actionType,
    dynamic entityIdRaw,
    Map<String, dynamic>? entityData,
  ) async {
    final id = _parseInt(entityIdRaw) ?? _parseInt(entityData?['id']);
    if (actionType == 'delete' || entityData?['deleted_at'] != null) {
      if (id != null && id > 0) {
        await _syncRepo.deleteEquipmentDocumentByBackendId(id);
      }
      await _invalidateHttp('/equipment');
      _notifyReload('equipment_document', entityIdRaw);
      return;
    }
    if (entityData != null && (entityData['local_uuid'] ?? '').toString().isNotEmpty) {
      try {
        final doc = EquipmentDocumentModel.fromJson(entityData);
        await _syncRepo.upsertSingleEquipmentDocument(doc);
      } catch (e) {
        dev.log('[DataSync] Failed to upsert equipment_document: $e', name: 'SYNC');
        rethrow;
      }
    }
    await _invalidateHttp('/equipment');
    _notifyReload('equipment_document', entityIdRaw);
  }

  Future<void> _handleEquipmentChangeLog(
    String actionType,
    dynamic entityIdRaw,
    Map<String, dynamic>? entityData,
  ) async {
    if (entityData != null && (entityData['local_uuid'] ?? '').toString().isNotEmpty) {
      try {
        final log = EquipmentChangeLogModel.fromJson(entityData);
        await _syncRepo.upsertSingleEquipmentChangeLog(log);
      } catch (e) {
        dev.log('[DataSync] Failed to upsert equipment_change_log: $e', name: 'SYNC');
        rethrow;
      }
    }
    await _invalidateHttp('/equipment');
    _notifyReload('equipment_change_log', entityIdRaw);
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  void _fireRefreshIfNotBatch() {
    // UI обновляется реактивно через Drift-потоки и RealtimeEventBus.
  }

  int? _parseInt(dynamic value) {
    if (value is int) return value;
    if (value is String) return int.tryParse(value);
    return null;
  }

  Map<String, dynamic> _normalizeEntityKeys(Map<String, dynamic> data) {
    final result = Map<String, dynamic>.from(data);
    result['created_at'] ??= DateTime.now().toIso8601String();
    return result;
  }

  void dispose() {
    stop();
    _recovery.close();
    if (!_batchAppliedController.isClosed) {
      _batchAppliedController.close();
    }
  }
}
