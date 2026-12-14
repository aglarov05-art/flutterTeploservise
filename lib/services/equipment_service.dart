/// HTTP-сервис модуля «Паспорт оборудования котельных, запчасти, замены и схемы».
///
/// Кроссплатформенный (Web/Wasm-совместимый, без прямого файлового IO).
library;

import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../database/offline_identity.dart';
import '../models/equipment_models.dart';
import '../models/incident_models.dart';
import '../repositories/sync_repository.dart';
import '../utils/offline_write.dart';
import 'base_api_service.dart';
import 'device_id_service.dart';
import 'offline_cache_interceptor.dart';
import 'realtime_event_bus.dart';
import 'tenant_service.dart';

final equipmentServiceProvider = Provider<EquipmentService>((ref) {
  final dio = ref.watch(dioProvider);
  final syncRepo = ref.watch(syncRepositoryProvider);
  final deviceIdService = ref.watch(deviceIdServiceProvider);
  return EquipmentService(dio, syncRepo, deviceIdService);
});

/// Перенос агрегата затрагивает обе котельные. Для старого события без
/// владельца перечитываются только открытые карточки.
bool affectsBoilerHouse(RealtimeDomainEvent event, int boilerHouseId) {
  if (event.isSystemReload) return true;
  final ids = event.changes?['affected_boiler_house_ids'];
  if (ids is List && ids.isNotEmpty) {
    return ids.any((id) => '$id' == '$boilerHouseId');
  }
  if (event.entityType == 'boiler_house') return event.affectsId(boilerHouseId);
  final owner = event.entityData?['boiler_house_id'] ?? event.changes?['boiler_house_id'] ??
      (event.parentType == 'boiler_house' ? event.parentId : null);
  return owner == null || owner.toString() == '$boilerHouseId';
}

const equipmentEvents = {
  'boiler_equipment_unit', 'equipment_component', 'equipment_document',
  'equipment_change_log', 'incident_equipment_defect', 'maintenance_task',
};

bool affectsEquipmentUnit(RealtimeDomainEvent event, int unitId, int boilerHouseId) {
  if (event.entityType == 'boiler_equipment_unit') return event.affectsId(unitId);
  final owner = event.entityData?['equipment_unit_id'] ?? event.changes?['equipment_unit_id'] ??
      event.entityData?['unit_id'] ?? event.changes?['unit_id'] ??
      (event.parentType == 'boiler_equipment_unit' ? event.parentId : null);
  if (owner != null) return owner.toString() == '$unitId';
  return affectsBoilerHouse(event, boilerHouseId);
}

/// Реактивная сводка оборудования котельной (онлайн с авто-кэшем в Drift,
/// офлайн-фолбэком и авто-инвалидацией по WebSocket / смене организации).
final boilerHouseEquipmentSummaryProvider = FutureProvider.autoDispose
    .family<BoilerHouseEquipmentSummaryModel, int>((ref, boilerHouseId) async {
  ref.watch(offlineIdentityProvider);
  ref.watch(currentOrganizationProvider);
  final bus = ref.read(realtimeEventBusProvider);
  final sub = bus
      .onEntitiesCoalesced(
        const {
          ...equipmentEvents,
          'incident',
          'saved_location',
          'boiler_house',
        },
        where: (e) => affectsBoilerHouse(e, boilerHouseId),
      )
      .listen((_) { if (ref.mounted) ref.invalidateSelf(); });
  ref.onDispose(sub.cancel);
  final service = ref.watch(equipmentServiceProvider);
  return service.getBoilerHouseSummary(boilerHouseId);
});

class EquipmentService {
  final Dio _dio;
  final SyncRepository _syncRepository;
  final DeviceIdService? _deviceIdService;

  EquipmentService(
    this._dio,
    this._syncRepository, [
    this._deviceIdService,
  ]);

  Future<String?> _getDeviceId() async {
    try {
      return await _deviceIdService?.getDeviceId();
    } catch (_) {
      return null;
    }
  }

  String resolveMediaUrl(String path) {
    if (path.startsWith('http://') ||
        path.startsWith('https://') ||
        path.startsWith('file:')) {
      return path;
    }
    final root = _dio.options.baseUrl.replaceFirst(RegExp(r'/api/v1/?$'), '');
    if (root.isEmpty) return path;
    return path.startsWith('/') ? '$root$path' : '$root/$path';
  }

  EquipmentDocumentModel _normalizeDoc(EquipmentDocumentModel d) {
    return EquipmentDocumentModel(
      id: d.id,
      localUuid: d.localUuid,
      boilerHouseId: d.boilerHouseId,
      equipmentUnitId: d.equipmentUnitId,
      componentId: d.componentId,
      changeLogId: d.changeLogId,
      documentType: d.documentType,
      title: d.title,
      url: resolveMediaUrl(d.url),
      thumbnailUrl: (d.thumbnailUrl != null && d.thumbnailUrl!.isNotEmpty)
          ? resolveMediaUrl(d.thumbnailUrl!)
          : null,
      fileName: d.fileName,
      contentType: d.contentType,
      isPrimarySchematic: d.isPrimarySchematic,
      createdBy: d.createdBy,
      createdAt: d.createdAt,
      updatedAt: d.updatedAt,
    );
  }

  Options _writeOptions({
    String? idempotencyKey,
    String? ifUnmodifiedSince,
    String? deviceId,
  }) {
    final base = offlineWriteOptions(
      idempotencyKey: idempotencyKey,
      ifUnmodifiedSince: ifUnmodifiedSince,
    );
    final headers = <String, dynamic>{...?base?.headers};
    if (deviceId != null && deviceId.isNotEmpty) {
      headers['X-Device-Id'] = deviceId;
    }
    return Options(
      headers: headers.isEmpty ? null : headers,
      extra: base?.extra,
    );
  }

  // ---------------------------------------------------------------------------
  // 1. Сводка котельной (онлайн + офлайн из Drift) и экспорт Excel
  // ---------------------------------------------------------------------------

  Future<BoilerHouseEquipmentSummaryModel> getBoilerHouseSummary(
    int boilerHouseId, {
    bool allowOfflineFallback = true,
  }) async {
    final version = _syncRepository.snapshotVersion('equipment');
    try {
      final resp = await _dio.get('/equipment/boiler-houses/$boilerHouseId/summary');
      final model = BoilerHouseEquipmentSummaryModel.fromJson(
        Map<String, dynamic>.from(resp.data as Map),
      );
      if (resp.extra[offlineCacheExtraKey] == true || model.boilerHouseId != boilerHouseId) {
        throw StateError('Authoritative boiler summary required');
      }
      await _syncRepository.applySnapshotIfCurrent('equipment', version,
          () => _syncRepository.upsertBoilerHouseEquipmentSummary(model));
      return model;
    } catch (e) {
      if (!allowOfflineFallback ||
          (e is DioException && const [403, 404, 410].contains(e.response?.statusCode))) {
        rethrow;
      }
      return _syncRepository.computeOfflineBoilerHouseSummary(boilerHouseId);
    }
  }

  Future<Uint8List> downloadBoilerHousePassportXlsx(int boilerHouseId) async {
    final resp = await _dio.get<List<int>>(
      '/equipment/boiler-houses/$boilerHouseId/passport.xlsx',
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(resp.data ?? const <int>[]);
  }

  // ---------------------------------------------------------------------------
  // 2. Агрегаты и общекотельные группы (BoilerEquipmentUnit)
  // ---------------------------------------------------------------------------

  Future<EquipmentUnitDetailModel> getUnitDetail(
    int unitId, {
    bool includeArchived = false,
    bool allowOfflineFallback = true,
  }) async {
    try {
      final version = _syncRepository.snapshotVersion('equipment');
      final resp = await _dio.get(
        '/equipment/units/$unitId',
        queryParameters: {'include_archived': includeArchived},
      );
      final raw = EquipmentUnitDetailModel.fromJson(
        Map<String, dynamic>.from(resp.data as Map),
      );
      final normalized = EquipmentUnitDetailModel(
        unit: raw.unit,
        components: raw.components,
        documents: raw.documents.map(_normalizeDoc).toList(),
        changeLogs: raw.changeLogs,
      );
      if (resp.extra[offlineCacheExtraKey] == true || normalized.unit.id != unitId) {
        throw StateError('Authoritative equipment detail required');
      }
      await _syncRepository.applySnapshotIfCurrent('equipment', version,
          () => _syncRepository.upsertUnitDetail(normalized, includeArchived: includeArchived));
      return normalized;
    } catch (e) {
      if (!allowOfflineFallback ||
          (e is DioException && const [403, 404, 410].contains(e.response?.statusCode))) {
        rethrow;
      }
      final offline = await _syncRepository.getOfflineUnitDetail(
        unitId,
        includeArchived: includeArchived,
      );
      if (offline != null) return offline;
      rethrow;
    }
  }

  Future<BoilerEquipmentUnitModel> createUnit(
    BoilerEquipmentUnitModel unit, {
    String? idempotencyKey,
  }) async {
    final devId = await _getDeviceId();
    try {
      final resp = await _dio.post(
        '/equipment/units',
        data: unit.toCreateJson(deviceId: devId),
        options: _writeOptions(idempotencyKey: idempotencyKey, deviceId: devId),
      );
      final created = BoilerEquipmentUnitModel.fromJson(
        Map<String, dynamic>.from(resp.data as Map),
      );
      await _syncRepository.upsertSingleEquipmentUnit(created);
      return created;
    } on DioException catch (e) {
      if (_isConnectivityIssue(e)) {
        await _syncRepository.saveEquipmentUnitOffline(unit);
        return unit;
      }
      rethrow;
    }
  }

  Future<BoilerEquipmentUnitModel> updateUnit(
    int unitId,
    Map<String, dynamic> patch, {
    String? ifUnmodifiedSince,
    String? idempotencyKey,
  }) async {
    final devId = await _getDeviceId();
    try {
      final resp = await _dio.put(
        '/equipment/units/$unitId',
        data: {
          ...patch,
          if (devId != null && devId.isNotEmpty) 'device_id': devId,
        },
        options: _writeOptions(
          idempotencyKey: idempotencyKey,
          ifUnmodifiedSince: ifUnmodifiedSince,
          deviceId: devId,
        ),
      );
      final updated = BoilerEquipmentUnitModel.fromJson(
        Map<String, dynamic>.from(resp.data as Map),
      );
      await _syncRepository.upsertSingleEquipmentUnit(updated);
      return updated;
    } on DioException catch (e) {
      if (_isConnectivityIssue(e)) {
        final offline = await _syncRepository.updateEquipmentUnitOffline(unitId, patch);
        if (offline != null) return offline;
      }
      rethrow;
    }
  }

  Future<void> deleteUnit(int unitId) async {
    final devId = await _getDeviceId();
    try {
      await _dio.delete(
        '/equipment/units/$unitId',
        queryParameters: {
          if (devId != null && devId.isNotEmpty) 'device_id': devId,
        },
        options: _writeOptions(deviceId: devId),
      );
      await _syncRepository.deleteEquipmentUnitByBackendId(unitId);
    } on DioException catch (e) {
      if (_isConnectivityIssue(e)) {
        await _syncRepository.deleteEquipmentUnitOffline(unitId);
        return;
      }
      rethrow;
    }
  }

  // ---------------------------------------------------------------------------
  // 3. Запчасти / узлы, замена «Было → Стало» и пины на схеме
  // ---------------------------------------------------------------------------

  Future<EquipmentComponentModel> createComponent(
    EquipmentComponentModel comp, {
    bool recalculateUnitPower = true,
    String? idempotencyKey,
  }) async {
    final devId = await _getDeviceId();
    try {
      final resp = await _dio.post(
        '/equipment/components',
        data: comp.toCreateJson(
          recalculateUnitPower: recalculateUnitPower,
          deviceId: devId,
        ),
        options: _writeOptions(idempotencyKey: idempotencyKey, deviceId: devId),
      );
      final created = EquipmentComponentModel.fromJson(
        Map<String, dynamic>.from(resp.data as Map),
      );
      await _syncRepository.upsertSingleEquipmentComponent(created);
      return created;
    } on DioException catch (e) {
      if (_isConnectivityIssue(e)) {
        await _syncRepository.saveEquipmentComponentOffline(comp);
        return comp;
      }
      rethrow;
    }
  }

  Future<EquipmentComponentModel> updateComponent(
    int componentId,
    Map<String, dynamic> patch, {
    String? ifUnmodifiedSince,
    String? idempotencyKey,
  }) async {
    final devId = await _getDeviceId();
    try {
      final resp = await _dio.put(
        '/equipment/components/$componentId',
        data: {
          ...patch,
          if (devId != null && devId.isNotEmpty) 'device_id': devId,
        },
        options: _writeOptions(
          idempotencyKey: idempotencyKey,
          ifUnmodifiedSince: ifUnmodifiedSince,
          deviceId: devId,
        ),
      );
      final updated = EquipmentComponentModel.fromJson(
        Map<String, dynamic>.from(resp.data as Map),
      );
      await _syncRepository.upsertSingleEquipmentComponent(updated);
      return updated;
    } on DioException catch (e) {
      if (_isConnectivityIssue(e)) {
        final offline =
            await _syncRepository.updateEquipmentComponentOffline(componentId, patch);
        if (offline != null) return offline;
      }
      rethrow;
    }
  }

  Future<void> deleteComponent(int componentId) async {
    final devId = await _getDeviceId();
    try {
      await _dio.delete(
        '/equipment/components/$componentId',
        queryParameters: {
          if (devId != null && devId.isNotEmpty) 'device_id': devId,
        },
        options: _writeOptions(deviceId: devId),
      );
      await _syncRepository.deleteEquipmentComponentByBackendId(componentId);
    } on DioException catch (e) {
      if (_isConnectivityIssue(e)) {
        await _syncRepository.deleteEquipmentComponentOffline(componentId);
        return;
      }
      rethrow;
    }
  }

  /// Транзакционная замена / модернизация запчасти («Было → Стало»).
  Future<ComponentReplaceResponseModel> replaceComponent(
    int componentId, {
    String? slotName,
    String? manufacturer,
    String? model,
    String? articleSku,
    String? serialNumber,
    int? quantity,
    double? thermalPowerKw,
    double? electricPowerKw,
    double? flowRateM3H,
    double? headM,
    int? dnMm,
    double? pressureMpa,
    Map<String, dynamic>? specs,
    String? nextVerificationAt,
    String reason = 'wear',
    String oldPartDisposition = 'scrapped',
    int? incidentId,
    int? incidentDefectId,
    bool recalculateUnitPower = true,
    String? notes,
  }) async {
    final devId = await _getDeviceId();
    final resp = await _dio.post(
      '/equipment/components/$componentId/replace',
      data: {
        'new_local_uuid': const Uuid().v4(),
        if (slotName != null && slotName.isNotEmpty) 'slot_name': slotName,
        'manufacturer': ?manufacturer,
        'model': ?model,
        'article_sku': ?articleSku,
        'serial_number': ?serialNumber,
        'quantity': ?quantity,
        'thermal_power_kw': ?thermalPowerKw,
        'electric_power_kw': ?electricPowerKw,
        'flow_rate_m3_h': ?flowRateM3H,
        'head_m': ?headM,
        'dn_mm': ?dnMm,
        'pressure_mpa': ?pressureMpa,
        'specs': ?specs,
        'next_verification_at': ?nextVerificationAt,
        'reason': reason,
        'old_part_disposition': oldPartDisposition,
        'incident_id': ?incidentId,
        'incident_defect_id': ?incidentDefectId,
        'recalculate_unit_power': recalculateUnitPower,
        if (notes != null && notes.isNotEmpty) 'notes': notes,
        if (devId != null && devId.isNotEmpty) 'device_id': devId,
      },
      options: _writeOptions(deviceId: devId),
    );
    final result = ComponentReplaceResponseModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
    await _syncRepository.upsertSingleEquipmentComponent(result.oldComponent);
    await _syncRepository.upsertSingleEquipmentComponent(result.newComponent);
    await _syncRepository.upsertSingleEquipmentChangeLog(result.changeLog);
    if (result.updatedUnit != null) {
      await _syncRepository.upsertSingleEquipmentUnit(result.updatedUnit!);
    }
    return result;
  }

  /// Установка / снятие пина запчасти на схеме котла (координаты 0..1).
  Future<EquipmentComponentModel> updateSchematicPin(
    int componentId, {
    int? schematicDocumentId,
    double? schematicX,
    double? schematicY,
    String? ifUnmodifiedSince,
  }) async {
    final devId = await _getDeviceId();
    final resp = await _dio.put(
      '/equipment/components/$componentId/schematic-pin',
      data: {
        'schematic_document_id': schematicDocumentId,
        'schematic_x': schematicX,
        'schematic_y': schematicY,
        if (devId != null && devId.isNotEmpty) 'device_id': devId,
      },
      options: _writeOptions(deviceId: devId, ifUnmodifiedSince: ifUnmodifiedSince),
    );
    final updated = EquipmentComponentModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
    await _syncRepository.upsertSingleEquipmentComponent(updated);
    return updated;
  }

  // ---------------------------------------------------------------------------
  // 4. Схемы и документы котла (строго через Uint8List — Web/Mobile compatible)
  // ---------------------------------------------------------------------------

  Future<EquipmentDocumentModel> uploadUnitDocumentBytes({
    required int unitId,
    required Uint8List bytes,
    required String filename,
    String documentType = 'schematic',
    String? title,
    bool isPrimarySchematic = false,
    int? componentId,
    int? changeLogId,
  }) async {
    final devId = await _getDeviceId();
    final formData = FormData.fromMap({
      'file': MultipartFile.fromBytes(bytes, filename: filename),
      'document_type': documentType,
      if (title != null && title.isNotEmpty) 'title': title,
      'is_primary_schematic': isPrimarySchematic.toString(),
      if (componentId != null) 'component_id': componentId.toString(),
      if (changeLogId != null) 'change_log_id': changeLogId.toString(),
      if (devId != null && devId.isNotEmpty) 'device_id': devId,
    });
    final resp = await _dio.post(
      '/equipment/units/$unitId/documents',
      data: formData,
      options: _writeOptions(deviceId: devId),
    );
    final doc = _normalizeDoc(
      EquipmentDocumentModel.fromJson(Map<String, dynamic>.from(resp.data as Map)),
    );
    await _syncRepository.upsertSingleEquipmentDocument(doc);
    return doc;
  }

  /// Передавать версию агрегата, так как выбор затрагивает все его схемы.
  Future<EquipmentDocumentModel> setPrimarySchematic(
    int documentId, {
    String? ifUnmodifiedSince,
  }) async {
    final devId = await _getDeviceId();
    final resp = await _dio.put(
      '/equipment/documents/$documentId/set-primary',
      queryParameters: {
        if (devId != null && devId.isNotEmpty) 'device_id': devId,
      },
      options: _writeOptions(deviceId: devId, ifUnmodifiedSince: ifUnmodifiedSince),
    );
    final doc = _normalizeDoc(
      EquipmentDocumentModel.fromJson(Map<String, dynamic>.from(resp.data as Map)),
    );
    await _syncRepository.upsertSingleEquipmentDocument(doc);
    return doc;
  }

  Future<void> deleteDocument(int documentId) async {
    final devId = await _getDeviceId();
    await _dio.delete(
      '/equipment/documents/$documentId',
      queryParameters: {
        if (devId != null && devId.isNotEmpty) 'device_id': devId,
      },
      options: _writeOptions(deviceId: devId),
    );
    await _syncRepository.deleteEquipmentDocumentByBackendId(documentId);
  }

  // ---------------------------------------------------------------------------
  // 5. Ремонт дефекта инцидента без замены + Offline batch-sync
  // ---------------------------------------------------------------------------

  Future<IncidentResponse> markDefectRepaired({
    required int incidentId,
    required int defectId,
    String? notes,
    String? restoreBoilerStatus,
  }) async {
    final devId = await _getDeviceId();
    final resp = await _dio.post(
      '/incidents/$incidentId/defects/$defectId/mark-repaired',
      data: {
        if (notes != null && notes.isNotEmpty) 'notes': notes,
        if (restoreBoilerStatus != null && restoreBoilerStatus.isNotEmpty)
          'restore_boiler_status': restoreBoilerStatus,
        if (devId != null && devId.isNotEmpty) 'device_id': devId,
      },
      options: _writeOptions(deviceId: devId),
    );
    final body = Map<String, dynamic>.from(resp.data as Map);
    if (body['component'] is Map) {
      await _syncRepository.upsertSingleEquipmentComponent(
        EquipmentComponentModel.fromJson(
          Map<String, dynamic>.from(body['component'] as Map),
        ),
      );
    }
    if (body['unit'] is Map) {
      await _syncRepository.upsertSingleEquipmentUnit(
        BoilerEquipmentUnitModel.fromJson(
          Map<String, dynamic>.from(body['unit'] as Map),
        ),
      );
    }
    if (body['change_log'] is Map) {
      await _syncRepository.upsertSingleEquipmentChangeLog(
        EquipmentChangeLogModel.fromJson(
          Map<String, dynamic>.from(body['change_log'] as Map),
        ),
      );
    }
    final inc = IncidentResponse.fromJson(
      Map<String, dynamic>.from(body['incident'] as Map),
    );
    await _syncRepository.upsertIncidents([inc]);
    return inc;
  }

  Future<EquipmentBatchSyncResult> batchSync({
    List<BoilerEquipmentUnitModel> units = const [],
    List<EquipmentComponentModel> components = const [],
    List<String> deletedUnitUuids = const [],
    List<String> deletedComponentUuids = const [],
    String? idempotencyKey,
  }) async {
    final devId = await _getDeviceId();
    final resp = await _dio.post(
      '/equipment/batch-sync',
      data: {
        'units': units.map((u) => u.toCreateJson(deviceId: devId)).toList(),
        'components':
            components.map((c) => c.toCreateJson(deviceId: devId)).toList(),
        'deleted_unit_uuids': deletedUnitUuids,
        'deleted_component_uuids': deletedComponentUuids,
        if (devId != null && devId.isNotEmpty) 'device_id': devId,
      },
      options: _writeOptions(idempotencyKey: idempotencyKey, deviceId: devId),
    );
    final result = EquipmentBatchSyncResult.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
    await _syncRepository.applyEquipmentBatchSyncResult(result);
    return result;
  }

  bool _isConnectivityIssue(DioException e) {
    return e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout ||
        e.type == DioExceptionType.sendTimeout ||
        e.response == null;
  }
}
