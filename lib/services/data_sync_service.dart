import 'dart:async';
import 'dart:convert';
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
import '../utils/app_logger.dart';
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

class _EntityCacheEntry {
  final String dataHash;
  final DateTime timestamp;
  _EntityCacheEntry(this.dataHash, this.timestamp);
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
  String? _myDeviceId;

  /// Tracks the highest action_log ID received via WebSocket.
  /// Unified with [SyncService.cursorKey] (`global_sync_cursor`).
  final Set<String> _processedActionHashes = {};
  int _lastWSActionLogId = 0;
  int get lastWSActionLogId => _lastWSActionLogId;

  /// Tracks recently processed msg_id to prevent redelivery storms
  final Set<String> _processedMsgIds = {};

  // Deduplication cache for identical updates
  final Map<String, _EntityCacheEntry> _recentUpdatesData = {};

  // SERIAL QUEUE for processing incoming events strictly in order
  Future<void> _processingQueue = Future.value();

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
    if (refreshCurrentUser) {
      _ref.invalidate(currentUserProvider);
    }
    if (applied > 0 && !_batchAppliedController.isClosed) {
      _batchAppliedController.add(applied);
    }
  }

  DataSyncService(
    this._ref,
    this._syncRepo,
    this._realtimeService,
    this._deviceService,
  );

  /// Синхронизирует локальный монотонный курсор после HTTP `/sync/incremental`.
  void syncCursorFromHttp(int cursor) {
    if (cursor > _lastWSActionLogId) {
      _lastWSActionLogId = cursor;
    }
  }

  Future<void> start() async {
    if (_messageSubscription != null) return; // Already started

    _myDeviceId = await _deviceService.getDeviceId();

    _lastWSActionLogId = await _syncRepo.getSyncCursor(SyncService.cursorKey) ?? 0;
    dev.log(
      '[DataSync] Starting listener, deviceId=$_myDeviceId, lastCursor=$_lastWSActionLogId',
      name: 'SYNC',
    );

    _messageSubscription = _realtimeService.messages.listen(
      (message) => _handleMessage(message),
      onError: (e) => dev.log('[DataSync] Stream error: $e', name: 'SYNC'),
      onDone: () => dev.log('[DataSync] Stream closed', name: 'SYNC'),
    );

    _permissionSubscription = _realtimeService.onPermissionUpdate.listen((payload) {
      _publishBusEvent(RealtimeDomainEvent(
        entityType: 'user_permission',
        action: RealtimeAction.update,
        rawAction: 'update',
        entityId: payload['user_id']?.toString(),
        entityIdInt: _parseInt(payload['user_id']),
        entityData: payload,
        receivedAt: DateTime.now(),
      ));
    });
  }

  void stop() {
    _messageSubscription?.cancel();
    _messageSubscription = null;
    _permissionSubscription?.cancel();
    _permissionSubscription = null;
  }

  /// Process a single action (from WS or from incremental sync).
  /// Returns true if the action was applied successfully.
  Future<bool> processAction(Map<String, dynamic> actionData) async {
    final hashStr = actionData.toString();
    if (_processedActionHashes.contains(hashStr)) {
      final actionId = actionData['id'];
      dev.log(
        '📥 [DataSync] IGNORING DUPLICATE ACTION (already processed): id=$actionId, type=${actionData['entity_type']}',
        name: 'SYNC',
      );
      return true;
    }

    if (_processedActionHashes.length >= 1000) {
      _processedActionHashes.remove(_processedActionHashes.first);
    }
    _processedActionHashes.add(hashStr);

    final actionType = (actionData['action_type'] as String?)?.toLowerCase();
    final entityType = (actionData['entity_type'] as String?)?.toLowerCase();
    final entityIdRaw = actionData['entity_id'];
    final actionId = actionData['id'];
    final deviceId = actionData['device_id'] as String?;
    final entityData = actionData['entity_data'] is Map
        ? Map<String, dynamic>.from(actionData['entity_data'] as Map)
        : null;

    if (actionType == null || entityType == null) {
      dev.log('[DataSync] Skipping malformed action: missing type fields', name: 'SYNC');
      return false;
    }

    final domainEvent = RealtimeDomainEvent.fromActionMap(actionData);

    // Echo suppression: skip DB write for own device without payload,
    // EXCEPT delete/reload events and always publish to EventBus so sibling screens update.
    if (deviceId != null &&
        deviceId == _myDeviceId &&
        entityData == null &&
        actionType != 'delete' &&
        actionType != 'reload') {
      dev.log('[DataSync] Echo suppressed (no data): $entityType.$actionType', name: 'SYNC');
      _publishBusEvent(domainEvent);
      await _trackActionId(actionId);
      return true;
    }

    // Hard deduplication for identical updates within 5s (excluding photos, cashier, legal cases & reconcile)
    const nonDedupEntities = {
      'incident_photo',
      'saved_location_photo',
      'boiler_house_photo',
      'cashier_operation',
      'payment_document',
      'address_matcher_session',
      'legal_case',
      'receipt_reconcile',
    };
    if (actionType == 'update' &&
        entityData != null &&
        !nonDedupEntities.contains(entityType)) {
      final cacheKey = '${entityType}_$entityIdRaw';
      final dataHash = jsonEncode(entityData);
      final now = DateTime.now();

      final existing = _recentUpdatesData[cacheKey];
      if (existing != null &&
          existing.dataHash == dataHash &&
          now.difference(existing.timestamp).inSeconds < 5) {
        dev.log(
          '📥 [DataSync] HARD DEDUPLICATION: Identical update for $cacheKey within 5s, skipping DB write.',
          name: 'SYNC',
        );
        await _trackActionId(actionId);
        return true;
      }

      _recentUpdatesData[cacheKey] = _EntityCacheEntry(dataHash, now);

      if (_recentUpdatesData.length > 100) {
        _recentUpdatesData.removeWhere(
          (key, value) => now.difference(value.timestamp).inSeconds > 60,
        );
      }
    }

    // System full reload (backup restore, admin clear-data, full dump import)
    if (entityType == 'system' && actionType == 'reload') {
      await _handleSystemReload(domainEvent);
      await _trackActionId(actionId);
      return true;
    }

    // Mass reload for any entity type (GIS imports, bulk operations, period close, etc.)
    if (actionType == 'reload' ||
        actionType == 'delete_all' ||
        actionType == 'clear_data' ||
        actionType == 'close_period' ||
        actionType == 'period_close' ||
        actionType == 'undo_close_period' ||
        actionType == 'period_close_undo' ||
        actionType == 'delete_selected_periods' ||
        actionType == 'period_delete' ||
        actionType == 'debt_backfill' ||
        actionType == 'debt_backfill_undo' ||
        actionType == 'fix_declared_periods') {
      await _handleBulkReload(entityType, domainEvent);
      await _trackActionId(actionId);
      return true;
    }

    try {
      logDebug('💾 [DataSyncService] Обработка: $actionType $entityType (id: $entityIdRaw)');
      switch (entityType) {
        case 'incident':
          await _handleIncident(actionType, entityIdRaw, entityData);
          break;
        case 'boiler_house':
          await _handleBoilerHouse(actionType, entityIdRaw, entityData);
          break;
        case 'saved_location':
          await _handleSavedLocation(actionType, entityIdRaw, entityData);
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
        case 'incident_photo':
        case 'saved_location_photo':
        case 'boiler_house_photo':
          await _handlePhoto(actionType, entityType, entityIdRaw, entityData);
          break;
        case 'incident_comment':
        case 'comment':
          await _handleComment(actionType, entityIdRaw, entityData);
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
          await _applyToOfflineRecords(
            OfflineCollections.account,
            actionType,
            entityIdRaw,
            entityData,
          );
          await _invalidateHttp('/accounts');
          await _invalidateHttp('/action-logs');
          _notifyReload('account', entityIdRaw);
          break;
        case 'payment_document':
          await _applyToOfflineRecords(
            OfflineCollections.paymentDocument,
            actionType,
            entityIdRaw,
            entityData,
          );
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
          await _applyToOfflineRecords(
            OfflineCollections.cashierShift,
            actionType,
            entityIdRaw,
            entityData,
          );
          await _invalidateHttp('/payment-documents/reports/cashier-shift');
          await _invalidateHttp('/reports');
          await _invalidateHttp('/action-logs');
          break;
        case 'tariff':
          await _applyToOfflineRecords(
            OfflineCollections.tariff,
            actionType,
            entityIdRaw,
            entityData,
          );
          await _invalidateHttp('/tariffs');
          await _invalidateHttp('/action-logs');
          await _invalidateHttp('/archives');
          await _invalidateHttp('/receipts');
          break;
        case 'extra_service':
        case 'account_extra_service':
        case 'extra_service_subscriber':
          if (entityType == 'extra_service') {
            await _applyToOfflineRecords(
              OfflineCollections.extraService,
              actionType,
              entityIdRaw,
              entityData,
            );
          }
          await _invalidateHttp('/extra-services');
          await _invalidateHttp('/payment-documents');
          await _invalidateHttp('/action-logs');
          await _invalidateHttp('/receipts');
          break;
        case 'benefit':
          await _applyToOfflineRecords(
            OfflineCollections.benefit,
            actionType,
            entityIdRaw,
            entityData,
          );
          await _invalidateHttp('/benefits');
          await _invalidateHttp('/action-logs');
          break;
        case 'subsidy':
          await _applyToOfflineRecords(
            OfflineCollections.subsidy,
            actionType,
            entityIdRaw,
            entityData,
          );
          await _invalidateHttp('/subsidies');
          await _invalidateHttp('/action-logs');
          await _invalidateHttp('/receipts');
          break;
        case 'debt_notice':
          await _applyToOfflineRecords(
            OfflineCollections.debtNotice,
            actionType,
            entityIdRaw,
            entityData,
          );
          await _invalidateHttp('/debt-notices');
          await _invalidateHttp('/action-logs');
          break;
        case 'payment_promise':
          await _applyToOfflineRecords(
            OfflineCollections.paymentPromise,
            actionType,
            entityIdRaw,
            entityData,
          );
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
          await _applyToOfflineRecords(
            OfflineCollections.meterReading,
            actionType,
            entityIdRaw,
            entityData,
          );
          await _invalidateHttp('/meter-readings');
          await _invalidateHttp('/meters');
          await _invalidateHttp('/action-logs');
          break;
        case 'meter':
          await _applyToOfflineRecords(
            OfflineCollections.meter,
            actionType,
            entityIdRaw,
            entityData,
          );
          await _invalidateHttp('/meters');
          await _invalidateHttp('/action-logs');
          break;
        case 'meter_value':
          await _applyToOfflineRecords(
            OfflineCollections.meterValue,
            actionType,
            entityIdRaw,
            entityData,
          );
          await _invalidateHttp('/meters');
          await _invalidateHttp('/meter-readings');
          await _invalidateHttp('/action-logs');
          break;
        case 'house_document':
          await _applyToOfflineRecords(
            OfflineCollections.houseDocument,
            actionType,
            entityIdRaw,
            entityData,
          );
          await _invalidateHttp('/house-documents');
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
          await _applyToOfflineRecords(
            OfflineCollections.gisExecutor,
            actionType,
            entityIdRaw,
            entityData,
          );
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
          await _applyToOfflineRecords(
            OfflineCollections.resident,
            actionType,
            entityIdRaw,
            entityData,
          );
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
          await _applyToOfflineRecords(
            OfflineCollections.orgRequisites,
            actionType,
            entityIdRaw,
            entityData,
          );
          await _invalidateHttp('/org-requisites');
          break;
        case 'organization':
          await _invalidateHttp('/organizations');
          break;
        case 'backup':
          await _invalidateHttp('/backups');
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
          final isSessionAuditOnly =
              actionType == 'login' || actionType == 'logout';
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
                  _ref
                      .read(avatarCacheServiceProvider)
                      .invalidateAvatar(prevCached.avatarUrl!)
                      .ignore();
                }
                await UserCacheService.saveUser(updatedMe);
                await _ref.read(offlineAuthVaultProvider).updateUserProfile(
                      serverBaseUrl: AppConstants.baseUrl,
                      user: updatedMe,
                    );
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
          await _applyToOfflineRecords(
            OfflineCollections.user,
            actionType,
            entityIdRaw,
            entityData,
          );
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
          dev.log('[DataSync] Forwarding unhandled entity type to bus: $entityType', name: 'SYNC');
      }

      if (_batchMode) _batchAppliedCount++;
      final eventToPublish = _enrichPublishedEvent(entityType, entityIdRaw, entityData, domainEvent);
      _publishBusEvent(eventToPublish);
      await _trackActionId(actionId);
      dev.log('✅ [DataSync] Processed $actionType $entityType id=$entityIdRaw', name: 'SYNC');
      return true;
    } catch (e) {
      dev.log('❌ [DataSync] Failed to process $actionType $entityType: $e', name: 'SYNC');
      return false;
    }
  }

  void _publishBusEvent(RealtimeDomainEvent event) {
    try {
      _ref.read(realtimeEventBusProvider).publish(event);
    } catch (e) {
      dev.log('⚠️ [DataSync] Failed to publish to RealtimeEventBus: $e', name: 'SYNC');
    }
  }

  Future<void> _invalidateHttp(String pathPrefix) async {
    try {
      await _ref.read(offlineCacheStoreProvider).invalidateHttpByPathPrefix(pathPrefix);
    } catch (_) {}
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
        final parentId = _resolveOfflineParentId(collection, changes);
        await store.putRecords(collection, [
          OfflineRecord(
            idStr,
            {...changes, 'id': _parseInt(idStr) ?? idStr},
            parentId: parentId,
          ),
        ]);
      }
    } catch (e) {
      dev.log('⚠️ [DataSync] offline record update failed: $e', name: 'SYNC');
    }
  }

  int? _resolveOfflineParentId(String collection, Map<String, dynamic> data) {
    if (collection == OfflineCollections.account ||
        collection == OfflineCollections.houseDocument ||
        collection == OfflineCollections.meter) {
      return _parseInt(data['location_id']);
    }
    if (collection == OfflineCollections.meterValue) {
      return _parseInt(data['meter_id']);
    }
    if (collection == OfflineCollections.paymentDocument ||
        collection == OfflineCollections.benefit ||
        collection == OfflineCollections.subsidy ||
        collection == OfflineCollections.debtNotice ||
        collection == OfflineCollections.paymentPromise ||
        collection == OfflineCollections.meterReading ||
        collection == OfflineCollections.legalCase) {
      return _parseInt(data['account_id']);
    }
    return null;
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
    final accountId = _parseInt(entityData?['account_id']) ??
        domainEvent.parentId ??
        _parseInt(entityIdRaw);

    try {
      final store = _ref.read(offlineCacheStoreProvider);
      if (actionType == 'delete') {
        if (accountId != null && accountId > 0) {
          await store.deleteRecord(OfflineCollections.legalCase, accountId.toString());
          await store.mergeRecord(
            OfflineCollections.account,
            accountId.toString(),
            {'legal_case': null, 'has_court_decision': false},
          );
        }
      } else if (entityData != null && accountId != null && accountId > 0) {
        final summaryJson = Map<String, dynamic>.from(entityData);
        summaryJson['account_id'] ??= accountId;
        final isActive = _isActiveCourtDecisionMap(summaryJson);
        summaryJson['is_active_court_decision'] = isActive;

        await store.putRecords(OfflineCollections.legalCase, [
          OfflineRecord(
            accountId.toString(),
            summaryJson,
            parentId: accountId,
          ),
        ]);
        await store.mergeRecord(
          OfflineCollections.account,
          accountId.toString(),
          {
            'legal_case': summaryJson,
            'has_court_decision': isActive,
          },
        );
      }
    } catch (e) {
      dev.log('⚠️ [DataSync] legal_case cache update failed: $e', name: 'SYNC');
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
          await store.deleteRecord(
            OfflineCollections.receiptReconcile,
            itemId.toString(),
          );
        }
      } else if (entityData != null && itemId != null && itemId > 0) {
        final itemJson = Map<String, dynamic>.from(entityData);
        itemJson['id'] ??= itemId;
        if (accountId != null) itemJson['account_id'] ??= accountId;
        await store.putRecords(OfflineCollections.receiptReconcile, [
          OfflineRecord(
            itemId.toString(),
            itemJson,
            parentId: accountId,
          ),
        ]);
      }
    } catch (e) {
      dev.log('⚠️ [DataSync] receipt_reconcile cache update failed: $e', name: 'SYNC');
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
    final accountId = base.parentId ??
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
      updatedAt: base.updatedAt,
      deviceId: base.deviceId,
      actionLogId: base.actionLogId,
      receivedAt: base.receivedAt,
    );
  }

  // ---------------------------------------------------------------------------
  // WS message handler
  // ---------------------------------------------------------------------------

  void _handleMessage(Map<String, dynamic> message) {
    final msgId = message['msg_id'] as String?;

    // HARD DROP BEFORE QUEUEING (but still ACK so server stops redelivery)
    if (msgId != null && msgId.isNotEmpty) {
      if (_processedMsgIds.contains(msgId)) {
        dev.log('📥 [DataSync] HARD DROP: Duplicate or redelivery msg_id=$msgId', name: 'SYNC');
        _realtimeService.ackMessage(msgId);
        return;
      }
      if (_processedMsgIds.length >= 500) {
        _processedMsgIds.remove(_processedMsgIds.first);
      }
      _processedMsgIds.add(msgId);
    }

    _processingQueue = _processingQueue.then((_) async {
      try {
        final type = message['type'];
        final timestamp = DateTime.now().toIso8601String();

        if (type == 'action_sync') {
          final actionData = message['data'] as Map<String, dynamic>?;
          if (actionData != null) {
            final actionId = actionData['id'];
            dev.log('📥 [DataSync] QUEUED PROCESSING: Action $actionId ($timestamp)', name: 'SYNC');
            await processAction(actionData);
          } else {
            dev.log('[DataSync] action_sync message has no valid data field', name: 'SYNC');
          }
        } else if (message.containsKey('action_type')) {
          dev.log('📥 [DataSync] QUEUED PROCESSING: Direct Action ($timestamp)', name: 'SYNC');
          await processAction(message);
        } else if (type == 'user_location') {
          final locData = message['data'] as Map<String, dynamic>? ?? message;
          _publishBusEvent(RealtimeDomainEvent(
            entityType: 'user_location',
            action: RealtimeAction.update,
            rawAction: 'update',
            entityId: locData['user_id']?.toString(),
            entityIdInt: _parseInt(locData['user_id']),
            entityData: locData,
            receivedAt: DateTime.now(),
          ));
        } else if (type == 'ping' ||
            type == 'pong' ||
            type == 'connection_established' ||
            type == 'presence' ||
            type == 'presence_snapshot' ||
            type == 'force_logout' ||
            type == 'organization_switched') {
          // Handled by RealtimeService / UserPresenceProvider
        } else {
          dev.log('[DataSync] Unhandled WS message type: $type', name: 'SYNC');
        }
      } catch (e, stack) {
        dev.log(
          '❌ [DataSync] Error in serial queue processing: $e',
          name: 'SYNC',
          error: e,
          stackTrace: stack,
        );
      }
    });

    // Подтверждаем доставку строго ПОСЛЕ постановки сообщения в _processingQueue
    // (батч-ACK 100 мс в RealtimeService).
    if (msgId != null && msgId.isNotEmpty) {
      _realtimeService.ackMessage(msgId);
    }
  }

  // ---------------------------------------------------------------------------
  // Entity handlers
  // ---------------------------------------------------------------------------

  /// Полная или скоупированная очистка локального Drift + OfflineCacheStore
  /// и перезагрузка актуального состояния с сервера.
  ///
  /// Используется при `system.reload` из WebSocket И вызывается напрямую после
  /// локальных операций (`BackupsScreen._restore`, `SettingsScreen._confirmDeleteAllDocs`,
  /// `ImportCenterScreen._run`), гарантируя сохранение `pending_changes` и `offline_outbox`.
  Future<void> performSystemReload({
    List<String> scopes = const [],
    int? organizationId,
    bool publishEvent = true,
  }) async {
    final normalized = scopes.map((s) => s.toLowerCase()).toSet();
    final isFull = normalized.isEmpty || normalized.contains('all');
    dev.log(
      '🔄 [DataSync] performSystemReload (scopes=${isFull ? 'ALL' : normalized.join(',')})',
      name: 'SYNC',
    );

    try {
      await _syncRepo.clearAllDomainCacheTables(scopes: scopes);
      final cacheStore = _ref.read(offlineCacheStoreProvider);
      if (isFull) {
        await cacheStore.clearAll();
      } else {
        if (normalized.contains('payment_document') ||
            normalized.contains('cashier_operation')) {
          await cacheStore.replaceRecords(OfflineCollections.paymentDocument, const []);
          await cacheStore.replaceRecords(OfflineCollections.cashierShift, const []);
          await cacheStore.invalidateHttpByPathPrefix('/payment-documents');
          await cacheStore.invalidateHttpByPathPrefix('/billing');
          await cacheStore.invalidateHttpByPathPrefix('/reports');
          await cacheStore.invalidateHttpByPathPrefix('/activity-monitor');
        }
        if (normalized.contains('account')) {
          await cacheStore.replaceRecords(OfflineCollections.account, const []);
          await cacheStore.invalidateHttpByPathPrefix('/accounts');
        }
        if (normalized.contains('tariff')) {
          await cacheStore.replaceRecords(OfflineCollections.tariff, const []);
          await cacheStore.invalidateHttpByPathPrefix('/tariffs');
        }
        if (normalized.contains('saved_location')) {
          await cacheStore.invalidateHttpByPathPrefix('/locations');
        }
        if (normalized.contains('boiler_house')) {
          await cacheStore.invalidateHttpByPathPrefix('/boiler-houses');
        }
        if (normalized.contains('incident')) {
          await cacheStore.invalidateHttpByPathPrefix('/incidents');
        }
        if (normalized.contains('legal_case')) {
          await cacheStore.replaceRecords(OfflineCollections.legalCase, const []);
          await _invalidateLegalCaseHttpCaches();
        }
        if (normalized.contains('receipt_reconcile')) {
          await cacheStore.replaceRecords(OfflineCollections.receiptReconcile, const []);
          await _invalidateReceiptReconcileHttpCaches();
        }
      }

      if (isFull || normalized.contains('boiler_house')) {
        try {
          await _ref.read(boilerHouseServiceProvider).getAllBoilerHouses();
        } catch (e) {
          dev.log('⚠️ [DataSync] Reload boiler houses failed: $e', name: 'SYNC');
        }
      }
      if (isFull || normalized.contains('saved_location')) {
        try {
          await _ref.read(locationServiceProvider).getAllSavedLocations(forceRefresh: true);
        } catch (e) {
          dev.log('⚠️ [DataSync] Reload saved locations failed: $e', name: 'SYNC');
        }
      }
      if (isFull || normalized.contains('incident')) {
        try {
          await _ref.read(incidentServiceProvider).getAllIncidents();
        } catch (e) {
          dev.log('⚠️ [DataSync] Reload incidents failed: $e', name: 'SYNC');
        }
      }
      if (isFull ||
          normalized.contains('heating_network') ||
          normalized.contains('pipe_segment') ||
          normalized.contains('network_node')) {
        try {
          final perms = _ref.read(permissionStateProvider);
          if (!perms.isLoaded || perms.hasPermission(PermissionKey.heatingNetworkRead)) {
            await _ref.read(heatingNetworkServiceProvider).fetchFullNetwork();
          }
        } catch (e) {
          dev.log('⚠️ [DataSync] Reload heating network failed: $e', name: 'SYNC');
        }
      }
    } catch (e) {
      dev.log('⚠️ [DataSync] performSystemReload partial error: $e', name: 'SYNC');
    }

    if (publishEvent) {
      _publishBusEvent(RealtimeDomainEvent(
        entityType: 'system',
        action: RealtimeAction.reload,
        rawAction: 'reload',
        affectedScopes: scopes,
        organizationId: organizationId,
        receivedAt: DateTime.now(),
      ));
    }
    if (_batchMode) {
      _batchAppliedCount++;
    } else {
      _fireRefreshIfNotBatch();
    }
  }

  Future<void> _handleSystemReload(RealtimeDomainEvent event) async {
    await performSystemReload(
      scopes: event.affectedScopes,
      organizationId: event.organizationId,
      publishEvent: false,
    );
    _publishBusEvent(event);
  }

  /// Перечитать раздел после массовой операции на сервере.
  Future<void> _handleBulkReload(String entityType, RealtimeDomainEvent event) async {
    dev.log('[DataSync] Массовое обновление «$entityType» — перечитываю', name: 'SYNC');
    try {
      final scopes = <String>{entityType, ...event.affectedScopes};
      if (scopes.contains('saved_location')) {
        await _ref
            .read(locationServiceProvider)
            .getAllSavedLocations(forceRefresh: true);
      }
      if (scopes.contains('boiler_house')) {
        await _ref.read(boilerHouseServiceProvider).getAllBoilerHouses();
      }
      if (scopes.contains('incident')) {
        await _ref.read(incidentServiceProvider).getAllIncidents();
      }
      if (scopes.contains('payment_document') ||
          scopes.contains('cashier_operation')) {
        if (event.rawAction == 'delete_all') {
          await _syncRepo.clearAllDomainCacheTables(
            scopes: const ['payment_document', 'cashier_operation'],
          );
          await _ref
              .read(offlineCacheStoreProvider)
              .replaceRecords(OfflineCollections.paymentDocument, const []);
          await _ref
              .read(offlineCacheStoreProvider)
              .replaceRecords(OfflineCollections.cashierShift, const []);
        }
        await _invalidateHttp('/payment-documents');
        await _invalidateHttp('/billing');
        await _invalidateHttp('/reports');
        await _invalidateHttp('/activity-monitor');
      }
      if (scopes.contains('account')) {
        await _invalidateHttp('/accounts');
      }
      if (scopes.contains('tariff')) {
        await _invalidateHttp('/tariffs');
      }
      if (scopes.contains('subsidy')) {
        await _invalidateHttp('/subsidies');
      }
      if (scopes.contains('debt_notice')) {
        await _invalidateHttp('/debt-notices');
      }
      if (scopes.contains('resident_announcement')) {
        await _invalidateHttp('/announcements');
      }
      if (scopes.contains('legal_case')) {
        await _invalidateLegalCaseHttpCaches();
      }
      if (scopes.contains('receipt_reconcile')) {
        await _invalidateReceiptReconcileHttpCaches();
      }
    } catch (e) {
      dev.log('[DataSync] Не удалось перечитать $entityType: $e', name: 'SYNC');
    }
    if (_batchMode) _batchAppliedCount++;
    _publishBusEvent(event);
    _notifyReload(entityType, 0);
    _fireRefreshIfNotBatch();
  }

  void _notifyReload(String entityType, dynamic entityId) {
    dev.log('[DataSync] $entityType изменился (id=$entityId)', name: 'SYNC');
  }

  Future<void> _handleIncident(
    String actionType,
    dynamic entityId,
    Map<String, dynamic>? entityData,
  ) async {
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
      }
    }
  }

  Future<void> _handleComment(
    String actionType,
    dynamic entityId,
    Map<String, dynamic>? entityData,
  ) async {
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
          final isFromOtherStaff =
              comment.userId != null && (myId == null || comment.userId != myId);
          if (isFromResident || isFromOtherStaff) {
            _ref
                .read(unreadCountsProvider.notifier)
                .handleIncomingComment(comment.incidentId);
          }
        }
      } catch (e) {
        dev.log('[DataSync] Failed to parse comment entity_data: $e', name: 'SYNC');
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
        final parentId = _parseInt(entityData['entity_id']) ??
            _parseInt(entityData['location_id']) ??
            _parseInt(entityData['boiler_house_id']) ??
            _parseInt(entityData['incident_id']) ??
            0;
        final url = (entityData['url'] ?? entityData['file_url']) as String? ?? '';
        final thumbnailUrl = entityData['thumbnail_url'] as String?;
        final createdAt = entityData['created_at'] as String?;
        if (parentId <= 0) return;

        final photo = PhotoInfo(
          id: photoId,
          url: url,
          thumbnailUrl: thumbnailUrl,
          createdAt: createdAt,
        );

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
      try {
        final insp = PipeInspectionModel.fromJson(entityData);
        await _syncRepo.upsertSinglePipeInspection(insp);
      } catch (e) {
        dev.log('[DataSync] Failed to upsert pipe_inspection: $e', name: 'SYNC');
      }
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
    if (entityData != null &&
        (entityData['local_uuid'] ?? '').toString().isNotEmpty) {
      try {
        final unit = BoilerEquipmentUnitModel.fromJson(entityData);
        await _syncRepo.upsertSingleEquipmentUnit(unit);
      } catch (e) {
        dev.log('[DataSync] Failed to upsert boiler_equipment_unit: $e', name: 'SYNC');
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
    if (entityData != null &&
        (entityData['local_uuid'] ?? '').toString().isNotEmpty) {
      try {
        final comp = EquipmentComponentModel.fromJson(entityData);
        await _syncRepo.upsertSingleEquipmentComponent(comp);
      } catch (e) {
        dev.log('[DataSync] Failed to upsert equipment_component: $e', name: 'SYNC');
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
    if (entityData != null &&
        (entityData['local_uuid'] ?? '').toString().isNotEmpty) {
      try {
        final doc = EquipmentDocumentModel.fromJson(entityData);
        await _syncRepo.upsertSingleEquipmentDocument(doc);
      } catch (e) {
        dev.log('[DataSync] Failed to upsert equipment_document: $e', name: 'SYNC');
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
    if (entityData != null &&
        (entityData['local_uuid'] ?? '').toString().isNotEmpty) {
      try {
        final log = EquipmentChangeLogModel.fromJson(entityData);
        await _syncRepo.upsertSingleEquipmentChangeLog(log);
      } catch (e) {
        dev.log('[DataSync] Failed to upsert equipment_change_log: $e', name: 'SYNC');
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

  Future<void> _trackActionId(dynamic actionId) async {
    final id = _parseInt(actionId);
    if (id != null && id > _lastWSActionLogId) {
      _lastWSActionLogId = id;
      await _syncRepo.updateSyncCursor(SyncService.cursorKey, id);
    }
  }

  int? _parseInt(dynamic value) {
    if (value is int) return value;
    if (value is String) return int.tryParse(value);
    return null;
  }

  Map<String, dynamic> _normalizeEntityKeys(Map<String, dynamic> data) {
    final result = Map<String, dynamic>.from(data);

    const keyMap = {
      'boiler_house_uuid': 'boiler_house_u_u_i_d',
      'location_uuid': 'location_u_u_i_d',
      'fias_ao_guid': 'fias_a_o_guid',
    };
    for (final entry in keyMap.entries) {
      if (result.containsKey(entry.key) && !result.containsKey(entry.value)) {
        result[entry.value] = result.remove(entry.key);
      }
    }

    result['created_at'] ??= DateTime.now().toIso8601String();
    return result;
  }

  void dispose() {
    stop();
    if (!_batchAppliedController.isClosed) {
      _batchAppliedController.close();
    }
  }
}
