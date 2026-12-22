/// HTTP-сервис ГИС-графа тепловых сетей (`/api/v1/heating-network/*`).
///
/// ВАЖНО: кроссплатформенный клиент — 100% совместим с Flutter Web (фото через `Uint8List`).
library;

import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/heating_network_models.dart';
import '../models/incident_models.dart';
import '../repositories/sync_repository.dart';
import '../utils/offline_write.dart';
import 'base_api_service.dart';
import 'device_id_service.dart';
import 'offline_cache_interceptor.dart';

final heatingNetworkServiceProvider = Provider<HeatingNetworkService>((ref) {
  final dio = ref.watch(dioProvider);
  final syncRepo = ref.watch(syncRepositoryProvider);
  final deviceIdService = ref.watch(deviceIdServiceProvider);
  return HeatingNetworkService(dio, syncRepo, deviceIdService);
});

typedef _NetworkSnapshot = ({List<NetworkNodeModel> nodes, List<PipeSegmentModel> segments});

class HeatingNetworkService {
  final Dio _dio;
  final SyncRepository _syncRepository;
  final DeviceIdService? _deviceIdService;
  final SnapshotLoader<_NetworkSnapshot> _fullFetchFlight;

  HeatingNetworkService(
    this._dio,
    this._syncRepository, [
    this._deviceIdService,
    Duration singleFlightTtl = const Duration(seconds: 3),
  ]) : _fullFetchFlight = SnapshotLoader(_syncRepository, 'heating_network', ttl: singleFlightTtl);

  void invalidateCache() => _fullFetchFlight.invalidate();

  void _invalidateSnapshotAndCache() {
    _syncRepository.invalidateSnapshot('heating_network');
    invalidateCache();
  }

  Future<String?> _getDeviceId() async {
    try {
      return await _deviceIdService?.getDeviceId();
    } catch (_) {
      return null;
    }
  }

  String _resolveMediaUrl(String path) {
    if (path.startsWith('http://') || path.startsWith('https://') || path.startsWith('file:')) {
      return path;
    }
    final root = _dio.options.baseUrl.replaceFirst(RegExp(r'/api/v1/?$'), '');
    if (root.isEmpty) return path;
    return path.startsWith('/') ? '$root$path' : '$root/$path';
  }

  HeatingNetworkPhotoModel _normalizePhoto(HeatingNetworkPhotoModel p) {
    return HeatingNetworkPhotoModel(
      id: p.id,
      targetType: p.targetType,
      networkNodeId: p.networkNodeId,
      pipeSegmentId: p.pipeSegmentId,
      url: _resolveMediaUrl(p.url),
      thumbnailUrl: (p.thumbnailUrl != null && p.thumbnailUrl!.isNotEmpty)
          ? _resolveMediaUrl(p.thumbnailUrl!)
          : null,
      caption: p.caption,
      documentType: p.documentType,
      fileName: p.fileName,
      contentType: p.contentType,
      createdBy: p.createdBy,
      createdAt: p.createdAt,
    );
  }

  /// Полная выгрузка графа теплосети организации с сохранением в Drift
  /// (не затирая локальные `pending`-изменения).
  Future<({List<NetworkNodeModel> nodes, List<PipeSegmentModel> segments})> fetchFullNetwork({
    int? boilerHouseId,
    bool forceRefresh = false,
  }) {
    final full = boilerHouseId == null;
    final loader = full
        ? _fullFetchFlight
        : SnapshotLoader<_NetworkSnapshot>(_syncRepository, 'heating_network');
    return loader.run(
      fetch: (checkCurrent) => _fetchFullNetworkImpl(checkCurrent, boilerHouseId: boilerHouseId),
      install: (data) => _syncRepository.upsertServerNetworkGraph(
        data.nodes,
        data.segments,
        reconcileMissing: full,
      ),
      complete: full,
      forceRefresh: forceRefresh,
    );
  }

  Options _buildWriteOptions({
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

  Future<_NetworkSnapshot> _fetchFullNetworkImpl(
    void Function() checkCurrent, {
    int? boilerHouseId,
  }) async {
    final resp = await _dio.get(
      '/heating-network/full',
      queryParameters: {
        'boiler_house_id': ?boilerHouseId,
      },
    );
    checkCurrent();
    final data = Map<String, dynamic>.from(resp.data as Map);
    if (resp.extra[offlineCacheExtraKey] == true) {
      throw StateError('Offline response is not an authoritative snapshot');
    }
    final nodes = (data['nodes'] as List)
        .map((e) => NetworkNodeModel.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    final segments = (data['segments'] as List)
        .map((e) => PipeSegmentModel.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    return (nodes: nodes, segments: segments);
  }

  /// Атомарная пакетная синхронизация узлов и сегментов (`Nodes -> Segments -> Soft-delete`).
  Future<NetworkBatchSyncResult> batchSync({
    List<NetworkNodeModel> nodes = const [],
    List<PipeSegmentModel> segments = const [],
    List<String> deletedNodeUuids = const [],
    List<String> deletedSegmentUuids = const [],
    String? idempotencyKey,
  }) async {
    final devId = await _getDeviceId();
    final opts = _buildWriteOptions(idempotencyKey: idempotencyKey, deviceId: devId);

    final versions = await _syncRepository.networkBatchVersions(idempotencyKey);
    final resp = await _dio.post(
      '/heating-network/batch-sync',
      data: {
        'nodes': [for (final node in nodes) {
          ...node.toBatchJson(),
          'if_unmodified_since': ?versions.nodes[node.localUuid],
        }],
        'segments': [for (final segment in segments) {
          ...segment.toBatchJson(),
          'if_unmodified_since': ?versions.segments[segment.localUuid],
        }],
        'deleted_node_uuids': deletedNodeUuids,
        'deleted_segment_uuids': deletedSegmentUuids,
        'deleted_node_versions': {for (final id in deletedNodeUuids) id: ?versions.nodes[id]},
        'deleted_segment_versions': {for (final id in deletedSegmentUuids) id: ?versions.segments[id]},
        if (devId != null && devId.isNotEmpty) 'device_id': devId,
      },
      options: opts,
    );
    final result = NetworkBatchSyncResult.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
    _invalidateSnapshotAndCache();
    await _syncRepository.reconcileBatchSyncResult(
      result,
      sentNodes: {for (final node in nodes) node.localUuid: node.updatedAt},
      sentSegments: {for (final seg in segments) seg.localUuid: seg.updatedAt},
      deletedNodeUuids: deletedNodeUuids,
      deletedSegmentUuids: deletedSegmentUuids,
    );
    return result;
  }

  /// Обновление узла (ТК/Стыка) с оптимистичной блокировкой `If-Unmodified-Since`.
  Future<NetworkNodeModel> updateNode(
    int nodeId,
    Map<String, dynamic> patch, {
    String? ifUnmodifiedSince,
    String? idempotencyKey,
  }) async {
    final devId = await _getDeviceId();
    final opts = _buildWriteOptions(
      idempotencyKey: idempotencyKey,
      ifUnmodifiedSince: ifUnmodifiedSince,
      deviceId: devId,
    );

    final resp = await _dio.put(
      '/heating-network/nodes/$nodeId',
      data: patch,
      options: opts,
    );
    final updated = NetworkNodeModel.fromJson(Map<String, dynamic>.from(resp.data as Map));
    _invalidateSnapshotAndCache();
    await _syncRepository.upsertSingleServerNetworkNode(updated);
    return updated;
  }

  /// Обновление участка теплотрассы с оптимистичной блокировкой `If-Unmodified-Since`.
  Future<PipeSegmentModel> updateSegment(
    int segmentId,
    Map<String, dynamic> patch, {
    String? ifUnmodifiedSince,
    String? idempotencyKey,
  }) async {
    final devId = await _getDeviceId();
    final opts = _buildWriteOptions(
      idempotencyKey: idempotencyKey,
      ifUnmodifiedSince: ifUnmodifiedSince,
      deviceId: devId,
    );

    final resp = await _dio.put(
      '/heating-network/segments/$segmentId',
      data: patch,
      options: opts,
    );
    final updated = PipeSegmentModel.fromJson(Map<String, dynamic>.from(resp.data as Map));
    _invalidateSnapshotAndCache();
    await _syncRepository.upsertSingleServerPipeSegment(updated);
    return updated;
  }

  /// Серверный разрез участка («Ножницы» на 2 или 3 независимых сегмента).
  Future<({List<NetworkNodeModel> createdNodes, List<PipeSegmentModel> createdSegments})>
      splitSegment({
    required int segmentId,
    required List<Map<String, dynamic>> cuts,
    List<String>? newSegmentUuids,
    String? idempotencyKey,
    String? ifUnmodifiedSince,
  }) async {
    final devId = await _getDeviceId();
    final opts = _buildWriteOptions(idempotencyKey: idempotencyKey,
        ifUnmodifiedSince: ifUnmodifiedSince, deviceId: devId);

    final resp = await _dio.post(
      '/heating-network/segments/$segmentId/split',
      data: {
        'cuts': cuts,
        'new_segment_uuids': ?newSegmentUuids,
        if (devId != null && devId.isNotEmpty) 'device_id': devId,
      },
      options: opts,
    );
    final data = Map<String, dynamic>.from(resp.data as Map);
    final createdNodes = (data['created_nodes'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => NetworkNodeModel.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    final createdSegments = (data['created_segments'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => PipeSegmentModel.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    final updatedEndpointNodes = (data['updated_endpoint_nodes'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => NetworkNodeModel.fromJson(Map<String, dynamic>.from(e)))
        .toList();

    _invalidateSnapshotAndCache();
    await _syncRepository.applyServerSplitResult(
      deletedSegmentId: segmentId,
      createdNodes: createdNodes,
      createdSegments: createdSegments,
      updatedEndpointNodes: updatedEndpointNodes,
    );
    return (createdNodes: createdNodes, createdSegments: createdSegments);
  }

  /// Расчёт затронутых домов вниз по графу теплотрассы (BFS).
  Future<DownstreamImpactModel> getDownstreamImpact({
    int? pipeSegmentId,
    int? networkNodeId,
    bool respectClosedValves = true,
    PipeContour? contour,
  }) async {
    final resp = await _dio.get(
      '/heating-network/downstream-impact',
      queryParameters: {
        'pipe_segment_id': ?pipeSegmentId,
        'network_node_id': ?networkNodeId,
        'respect_closed_valves': respectClosedValves,
        if (contour != null) 'contour': contour.wire,
      },
    );
    return DownstreamImpactModel.fromJson(Map<String, dynamic>.from(resp.data as Map));
  }

  /// Реестр временных ремонтов (хомуты / латки / времянки для плана подготовки к ОЗП).
  Future<List<TemporaryRepairItemModel>> listTemporaryRepairs({
    bool activeOnly = true,
    int? boilerHouseId,
  }) async {
    final resp = await _dio.get(
      '/heating-network/temporary-repairs',
      queryParameters: {
        'active_only': activeOnly,
        'boiler_house_id': ?boilerHouseId,
      },
    );
    final data = Map<String, dynamic>.from(resp.data as Map);
    return (data['items'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => TemporaryRepairItemModel.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  /// Отмечает временный ремонт (хомут/латку) снятым (участок переложен).
  Future<IncidentResponse> resolveTemporaryRepair(
    int incidentId, {
    String? note,
    String? idempotencyKey,
  }) async {
    final devId = await _getDeviceId();
    final opts = _buildWriteOptions(deviceId: devId, idempotencyKey: idempotencyKey);
    final resp = await _dio.post(
      '/incidents/$incidentId/resolve-temporary-repair',
      data: {
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
        if (idempotencyKey == null && devId != null && devId.isNotEmpty) 'device_id': devId,
      },
      options: opts,
    );
    final updated = IncidentResponse.fromJson(Map<String, dynamic>.from(resp.data as Map));
    if (updated.id != incidentId) throw const FormatException('Unexpected incident id');
    _syncRepository.invalidateSnapshot('incident');
    if (!isOfflineReplay) await _syncRepository.upsertIncidents([updated]);
    return updated;
  }

  /// Рейтинг самых аварийных участков («больных» мест) за N лет.
  Future<List<EmergencySegmentAnalyticsModel>> getEmergencySegmentsAnalytics({
    int years = 3,
    int? boilerHouseId,
    int limit = 100,
  }) async {
    final resp = await _dio.get(
      '/heating-network/analytics/emergency-segments',
      queryParameters: {
        'years': years,
        'boiler_house_id': ?boilerHouseId,
        'limit': limit,
      },
    );
    final data = Map<String, dynamic>.from(resp.data as Map);
    return (data['items'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => EmergencySegmentAnalyticsModel.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  /// История инцидентов на конкретном участке за N лет.
  Future<({int count, List<Map<String, dynamic>> items})> getSegmentIncidentsHistory(
    int segmentId, {
    int years = 3,
  }) async {
    final resp = await _dio.get(
      '/heating-network/segments/$segmentId/incidents',
      queryParameters: {'years': years},
    );
    final data = Map<String, dynamic>.from(resp.data as Map);
    final items = (data['items'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final count = (data['incidents_count'] as num?)?.toInt() ?? items.length;
    return (count: count, items: items);
  }

  // ---------------------------------------------------------------------------
  // Фото шурфов, вскрытий и тепловых камер (Web + Mobile через Uint8List)
  // ---------------------------------------------------------------------------

  Future<List<HeatingNetworkPhotoModel>> listNodePhotos(
    int nodeId, {
    NetworkDocumentType? documentType,
  }) async {
    final resp = await _dio.get(
      '/heating-network/nodes/$nodeId/photos',
      queryParameters: {
        if (documentType != null) 'document_type': documentType.wire,
      },
    );
    return (resp.data as List? ?? const [])
        .whereType<Map>()
        .map((e) => _normalizePhoto(HeatingNetworkPhotoModel.fromJson(Map<String, dynamic>.from(e))))
        .toList();
  }

  Future<List<HeatingNetworkPhotoModel>> listSegmentPhotos(int segmentId) async {
    final resp = await _dio.get('/heating-network/segments/$segmentId/photos');
    return (resp.data as List? ?? const [])
        .whereType<Map>()
        .map((e) => _normalizePhoto(HeatingNetworkPhotoModel.fromJson(Map<String, dynamic>.from(e))))
        .toList();
  }

  Future<HeatingNetworkPhotoModel> uploadNodePhotoBytes({
    required int nodeId,
    required Uint8List bytes,
    required String filename,
    String? caption,
    NetworkDocumentType documentType = NetworkDocumentType.photo,
  }) async {
    final devId = await _getDeviceId();
    final formData = FormData.fromMap({
      'file': MultipartFile.fromBytes(bytes, filename: filename),
      'document_type': documentType.wire,
      if (caption != null && caption.trim().isNotEmpty) 'caption': caption.trim(),
      if (devId != null && devId.isNotEmpty) 'device_id': devId,
    });
    final resp = await _dio.post('/heating-network/nodes/$nodeId/photos', data: formData);
    return _normalizePhoto(
      HeatingNetworkPhotoModel.fromJson(Map<String, dynamic>.from(resp.data as Map)),
    );
  }

  Future<HeatingNetworkPhotoModel> uploadSegmentPhotoBytes({
    required int segmentId,
    required Uint8List bytes,
    required String filename,
    String? caption,
  }) async {
    final devId = await _getDeviceId();
    final formData = FormData.fromMap({
      'file': MultipartFile.fromBytes(bytes, filename: filename),
      if (caption != null && caption.trim().isNotEmpty) 'caption': caption.trim(),
      if (devId != null && devId.isNotEmpty) 'device_id': devId,
    });
    final resp = await _dio.post('/heating-network/segments/$segmentId/photos', data: formData);
    return _normalizePhoto(
      HeatingNetworkPhotoModel.fromJson(Map<String, dynamic>.from(resp.data as Map)),
    );
  }

  Future<void> deletePhoto(int photoId) async {
    final devId = await _getDeviceId();
    await _dio.delete(
      '/heating-network/photos/$photoId',
      queryParameters: {
        if (devId != null && devId.isNotEmpty) 'device_id': devId,
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Журнал опрессовок и шурфовок участков (PipeInspection)
  // ---------------------------------------------------------------------------

  Future<List<PipeInspectionModel>> listSegmentInspections(
    int segmentId, {
    String segmentLocalUuid = '',
  }) async {
    final version = _syncRepository.snapshotVersion('heating_network');
    final resp = await _dio.get('/heating-network/segments/$segmentId/inspections');
    if (resp.extra[offlineCacheExtraKey] == true) {
      throw StateError('Authoritative inspection snapshot required');
    }
    final list = (resp.data as List)
        .cast<Map>()
        .map(
          (e) => PipeInspectionModel.fromJson(
            Map<String, dynamic>.from(e),
            pipeSegmentLocalUuid: segmentLocalUuid,
          ),
        )
        .toList();
    await _syncRepository.applySnapshotIfCurrent('heating_network', version,
        () => _syncRepository.upsertServerPipeInspections(
          segmentId,
          list,
          segmentLocalUuid: segmentLocalUuid,
        ));
    return list;
  }

  Future<PipeInspectionModel> createSegmentInspection(
    int segmentId,
    PipeInspectionModel inspection, {
    String segmentLocalUuid = '',
  }) async {
    final devId = await _getDeviceId();
    final opts = _buildWriteOptions(deviceId: devId);
    final resp = await _dio.post(
      '/heating-network/segments/$segmentId/inspections',
      data: inspection.toCreateJson(deviceId: devId),
      options: opts,
    );
    final created = PipeInspectionModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
      pipeSegmentLocalUuid: segmentLocalUuid,
    );
    await _syncRepository.upsertSinglePipeInspection(created);
    return created;
  }

  Future<void> deleteSegmentInspection(int segmentId, int inspectionId) async {
    final devId = await _getDeviceId();
    await _dio.delete(
      '/heating-network/segments/$segmentId/inspections/$inspectionId',
      queryParameters: {
        if (devId != null && devId.isNotEmpty) 'device_id': devId,
      },
    );
    await _syncRepository.deletePipeInspectionByBackendId(inspectionId);
  }

  // ---------------------------------------------------------------------------
  // Фаза 3 (РСО v2): Ведомость 1-ТЕП, экспорт Excel/GeoJSON/KML/PDF и нагрузки
  // ---------------------------------------------------------------------------

  Future<Summary1TepModel> getSummary1Tep({int? boilerHouseId}) async {
    final resp = await _dio.get(
      '/heating-network/analytics/summary-1tep',
      queryParameters: {'boiler_house_id': ?boilerHouseId},
    );
    return Summary1TepModel.fromJson(Map<String, dynamic>.from(resp.data as Map));
  }

  Future<Uint8List> downloadSummary1TepXlsxBytes({int? boilerHouseId}) async {
    final resp = await _dio.get<List<int>>(
      '/heating-network/export/summary-1tep.xlsx',
      queryParameters: {'boiler_house_id': ?boilerHouseId},
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(resp.data ?? const <int>[]);
  }

  Future<Uint8List> downloadGeoJsonBytes({
    int? boilerHouseId,
    PipeContour? contour,
  }) async {
    final resp = await _dio.get<List<int>>(
      '/heating-network/export/geojson',
      queryParameters: {
        'boiler_house_id': ?boilerHouseId,
        if (contour != null) 'contour': contour.wire,
      },
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(resp.data ?? const <int>[]);
  }

  Future<Uint8List> downloadKmlBytes({
    int? boilerHouseId,
    PipeContour? contour,
  }) async {
    final resp = await _dio.get<List<int>>(
      '/heating-network/export/kml',
      queryParameters: {
        'boiler_house_id': ?boilerHouseId,
        if (contour != null) 'contour': contour.wire,
      },
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(resp.data ?? const <int>[]);
  }

  Future<Uint8List> downloadSegmentWorkOrderPdfBytes(int segmentId) async {
    final resp = await _dio.get<List<int>>(
      '/heating-network/segments/$segmentId/work-order.pdf',
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(resp.data ?? const <int>[]);
  }

  Future<NetworkLoadsAnalyticsModel> getNetworkHeatLoads({
    int? boilerHouseId,
    bool onlyBottlenecks = false,
  }) async {
    final resp = await _dio.get(
      '/heating-network/analytics/loads',
      queryParameters: {
        'boiler_house_id': ?boilerHouseId,
        'only_bottlenecks': onlyBottlenecks,
      },
    );
    return NetworkLoadsAnalyticsModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }
}
