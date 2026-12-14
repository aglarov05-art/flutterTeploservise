/// HTTP + Drift Offline-First сервис Цифрового двойника котельной и Онлайн-телеметрии.
///
/// Кроссплатформенный (Web/iOS/Android/macOS/Windows, без `dart:io`).
library;

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/database.dart';
import '../models/telemetry_models.dart';
import '../utils/offline_write.dart';
import 'base_api_service.dart';
import 'device_id_service.dart';
import 'offline_cache_interceptor.dart';
import 'offline_cache_store.dart';

final telemetryServiceProvider = Provider<TelemetryService>((ref) {
  final dio = ref.watch(dioProvider);
  final db = ref.watch(databaseProvider);
  final deviceIdService = ref.watch(deviceIdServiceProvider);
  return TelemetryService(dio, db, deviceIdService);
});

class TelemetryService {
  final Dio _dio;
  final AppDatabase _db;
  final DeviceIdService? _deviceIdService;

  TelemetryService(this._dio, this._db, [this._deviceIdService]);

  String get ingestEndpointAbsoluteUrl {
    final base = _dio.options.baseUrl.replaceFirst(RegExp(r'/$'), '');
    return '$base/telemetry/ingest';
  }

  /// Кэширует последний снимок телеметрии в локальную таблицу Drift v32.
  Future<void> cacheLatestLocally(
    BoilerTelemetryLatestModel latest, {
    int activeAlertsCount = 0,
  }) async {
    // Учебный кадр не должен вытеснять реальный замер при офлайн-старте.
    if (latest.source == 'simulator') return;
    await _db.into(_db.boilerTelemetryLatestLocal).insertOnConflictUpdate(
          BoilerTelemetryLatestLocalCompanion.insert(
            boilerHouseId: Value(latest.boilerHouseId),
            source: Value(latest.source),
            overallStatus: Value(latest.overallStatus),
            statusHeadline: Value(latest.statusHeadline),
            thermalPowerGcalH: Value(latest.thermalPowerGcalH),
            efficiencyPct: Value(latest.efficiencyPct),
            supplyTempC: Value(latest.supplyTempC),
            returnTempC: Value(latest.returnTempC),
            activeAlertsCount: Value(activeAlertsCount),
            payloadJson: jsonEncode(latest.toJson()),
            measuredAt: Value(latest.measuredAt.toIso8601String()),
            cachedAt: Value(DateTime.now()),
          ),
        );
  }

  /// Удаляет локальный кэш телеметрии котельной (например, при остановке тренажёра).
  Future<void> clearCachedLatest(int boilerHouseId) async {
    await (_db.delete(_db.boilerTelemetryLatestLocal)
          ..where((t) => t.boilerHouseId.equals(boilerHouseId)))
        .go();
  }

  // Снимки bootstrap доступны ещё до первого открытия котельной. Уже после
  // прогрева мог прийти более свежий кадр WebSocket, хранящийся отдельно.
  static Map<String, dynamic> _asSnapshot(Map<String, dynamic> item) {
    final measured = DateTime.tryParse(item['measured_at']?.toString() ?? '');
    return {
      ...item,
      'is_online': false,
      if (measured != null)
        'age_seconds': DateTime.now().difference(measured).inSeconds.clamp(0, 0x7fffffff),
    };
  }

  Future<Map<int, Map<String, dynamic>>> _cachedReadings([int? id]) async {
    final result = <int, Map<String, dynamic>>{};
    void merge(Map<String, dynamic> row) {
      final boiler = row['boiler_house_id'];
      final measured = DateTime.tryParse(row['measured_at']?.toString() ?? '');
      if (boiler is! int || row['source'] == 'simulator' || measured == null) return;
      final previous = DateTime.tryParse(result[boiler]?['measured_at']?.toString() ?? '');
      if (previous == null || !measured.isBefore(previous)) result[boiler] = _asSnapshot(row);
    }

    for (final row in await OfflineCacheStore(_db).getRecords(OfflineCollections.telemetryLatest, parentId: id)) {
      merge(row);
    }
    final query = _db.select(_db.boilerTelemetryLatestLocal);
    if (id != null) query.where((t) => t.boilerHouseId.equals(id));
    for (final row in await query.get()) {
      if (row.source == 'simulator') continue;
      try {
        final payload = jsonDecode(row.payloadJson);
        if (payload is Map<String, dynamic>) {
          merge({...payload, 'active_alerts_count': row.activeAlertsCount});
        }
      } on FormatException {
        // Сохраняем исправный снимок bootstrap при повреждении локального кадра.
      }
    }
    return result;
  }

  Future<BoilerTelemetryLatestModel?> getCachedLatest(int boilerHouseId) async {
    final row = (await _cachedReadings(boilerHouseId))[boilerHouseId];
    return row == null ? null : BoilerTelemetryLatestModel.fromJson(row);
  }

  Future<List<TelemetryOverviewModel>> getCachedOverview() async => [
    for (final row in (await _cachedReadings()).values) TelemetryOverviewModel.fromJson(row),
  ];

  Future<List<TelemetryOverviewModel>> fetchOverview() async {
    final resp = await _dio.get<dynamic>('/telemetry/overview');
    final list = resp.data as List<dynamic>? ?? const [];
    final cached = resp.extra[offlineCacheExtraKey] == true;
    final overview = <int, TelemetryOverviewModel>{};
    for (final row in list.whereType<Map<String, dynamic>>()) {
      final reading = TelemetryOverviewModel.fromJson(cached ? _asSnapshot(row) : row);
      overview[reading.boilerHouseId] = reading;
    }
    if (cached) {
      for (final reading in await getCachedOverview()) {
        final previous = overview[reading.boilerHouseId];
        if (previous == null || reading.measuredAt.isAfter(previous.measuredAt)) {
          overview[reading.boilerHouseId] = reading;
        }
      }
    }
    return overview.values.toList();
  }

  Future<List<BoilerHouseComparisonItemModel>> fetchComparison() async {
    final resp = await _dio.get<dynamic>('/telemetry/comparison');
    final list = resp.data as List<dynamic>? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map((row) => BoilerHouseComparisonItemModel.fromJson(
              resp.extra[offlineCacheExtraKey] == true ? _asSnapshot(row) : row,
            ))
        .toList();
  }

  Future<List<TelemetryScenarioInfo>> fetchScenarios() async {
    try {
      final resp = await _dio.get<dynamic>('/telemetry/scenarios');
      final map = resp.data as Map<String, dynamic>? ?? const {};
      final list = map['scenarios'] as List<dynamic>? ?? const [];
      final parsed = list
          .whereType<Map<String, dynamic>>()
          .map(TelemetryScenarioInfo.fromJson)
          .toList();
      if (parsed.isNotEmpty) return parsed;
    } catch (_) {}
    return TelemetryScenarioInfo.defaults;
  }

  Future<BoilerDigitalTwinModel> fetchDigitalTwin(int boilerHouseId) async {
    final resp = await _dio.get<dynamic>('/boiler-houses/$boilerHouseId/digital-twin');
    final data = Map<String, dynamic>.from(resp.data as Map);
    if (resp.extra[offlineCacheExtraKey] == true) {
      final latest = data['latest'];
      if (latest is Map<String, dynamic>) data['latest'] = _asSnapshot(latest);
      final twin = BoilerDigitalTwinModel.fromJson(data);
      final local = await getCachedLatest(boilerHouseId);
      if (local != null && twin.config.activeScenarioCode == null &&
          (twin.latest == null || local.measuredAt.isAfter(twin.latest!.measuredAt))) {
        return twin.copyWith(latest: local);
      }
      return twin;
    }
    final model = BoilerDigitalTwinModel.fromJson(data);
    if (model.latest != null) {
      await cacheLatestLocally(
        model.latest!,
        activeAlertsCount: model.activeEvents.length,
      );
    }
    return model;
  }

  Future<BoilerTelemetryLatestModel> submitManualMeasurement(
    int boilerHouseId,
    Map<String, dynamic> payload,
  ) async {
    final resp = await _dio.post<dynamic>(
      '/boiler-houses/$boilerHouseId/telemetry/manual',
      data: payload,
    );
    final latest = BoilerTelemetryLatestModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
    await cacheLatestLocally(latest);
    return latest;
  }

  Future<({String? activeScenarioCode, BoilerTelemetryLatestModel? latest})> runScenario(
    int boilerHouseId, {
    required String? scenarioCode,
    int tickIndex = 0,
    bool seedHistory = false,
    int seedDays = 1,
    double outdoorTempC = 7.0,
  }) async {
    final resp = await _dio.post<dynamic>(
      '/boiler-houses/$boilerHouseId/telemetry/scenario',
      data: {
        'scenario_code': scenarioCode,
        'tick_index': tickIndex,
        if (tickIndex > 0) 'advance_only': true,
        'seed_history': seedHistory,
        'seed_days': seedDays,
        'outdoor_temp_c': outdoorTempC,
      },
    );
    final map = Map<String, dynamic>.from(resp.data as Map);
    final latest = map['latest'] is Map
        ? BoilerTelemetryLatestModel.fromJson(
            Map<String, dynamic>.from(map['latest'] as Map),
          )
        : null;
    if (latest != null) {
      await cacheLatestLocally(latest);
    }
    return (
      activeScenarioCode: map['active_scenario_code']?.toString(),
      latest: latest,
    );
  }

  Future<({String resolution, List<BoilerTelemetrySampleModel> points})> fetchTrendsWithMeta(
    int boilerHouseId, {
    String range = '1h',
    String? nodeKey,
  }) async {
    final resp = await _dio.get<dynamic>(
      '/boiler-houses/$boilerHouseId/telemetry/trends',
      queryParameters: {
        'range': range,
        if (nodeKey != null && nodeKey.isNotEmpty) 'node_key': nodeKey,
      },
    );
    final map = Map<String, dynamic>.from(resp.data as Map);
    final pts = map['points'] as List<dynamic>? ?? const [];
    return (
      resolution: (map['resolution'] ?? 'raw').toString(),
      points: pts
          .whereType<Map<String, dynamic>>()
          .map(BoilerTelemetrySampleModel.fromJson)
          .toList(),
    );
  }

  Future<List<BoilerTelemetrySampleModel>> fetchTrends(
    int boilerHouseId, {
    String range = '1h',
    String? nodeKey,
  }) async {
    final res = await fetchTrendsWithMeta(
      boilerHouseId,
      range: range,
      nodeKey: nodeKey,
    );
    return res.points;
  }

  Future<List<BoilerTelemetryEventModel>> fetchEvents(
    int boilerHouseId, {
    String? status,
    int limit = 50,
  }) async {
    final resp = await _dio.get<dynamic>(
      '/boiler-houses/$boilerHouseId/telemetry/events',
      queryParameters: {
        'status': ?status,
        'limit': limit,
      },
    );
    final list = resp.data as List<dynamic>? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(BoilerTelemetryEventModel.fromJson)
        .toList();
  }

  Future<TelemetryEventsJournalModel> fetchEventsJournal({
    int? boilerHouseId,
    String? severity,
    String? status,
    bool escalatedOnly = false,
    DateTime? dateFrom,
    DateTime? dateTo,
    String? search,
    int limit = 100,
    int offset = 0,
  }) async {
    final resp = await _dio.get<dynamic>(
      '/telemetry/events',
      queryParameters: {
        'boiler_house_id': ?boilerHouseId,
        if (severity != null && severity.isNotEmpty) 'severity': severity,
        if (status != null && status.isNotEmpty) 'status': status,
        if (escalatedOnly) 'escalated_only': true,
        if (dateFrom != null) 'date_from': dateFrom.toUtc().toIso8601String(),
        if (dateTo != null) 'date_to': dateTo.toUtc().toIso8601String(),
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
        'limit': limit,
        'offset': offset,
      },
    );
    return TelemetryEventsJournalModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  Future<Uint8List> downloadEventsJournalXlsx({
    int? boilerHouseId,
    String? severity,
    String? status,
    bool escalatedOnly = false,
    DateTime? dateFrom,
    DateTime? dateTo,
    String? search,
  }) async {
    final resp = await _dio.get<List<int>>(
      '/telemetry/events/export.xlsx',
      queryParameters: {
        'boiler_house_id': ?boilerHouseId,
        if (severity != null && severity.isNotEmpty) 'severity': severity,
        if (status != null && status.isNotEmpty) 'status': status,
        if (escalatedOnly) 'escalated_only': true,
        if (dateFrom != null) 'date_from': dateFrom.toUtc().toIso8601String(),
        if (dateTo != null) 'date_to': dateTo.toUtc().toIso8601String(),
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
      },
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(resp.data ?? const <int>[]);
  }

  Future<BoilerTelemetryEventModel> acknowledgeEvent(
    int boilerHouseId,
    int eventId, {
    String? comment,
  }) async {
    final resp = await _dio.post<dynamic>(
      '/boiler-houses/$boilerHouseId/telemetry/events/$eventId/ack',
      data: (comment != null && comment.trim().isNotEmpty)
          ? {'comment': comment.trim()}
          : null,
    );
    return BoilerTelemetryEventModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  Future<BoilerTelemetryEventModel> escalateEvent(
    int boilerHouseId,
    int eventId, {
    int? targetUserId,
  }) async {
    final resp = await _dio.post<dynamic>(
      '/boiler-houses/$boilerHouseId/telemetry/events/$eventId/escalate',
      data: targetUserId != null ? {'target_user_id': targetUserId} : const <String, dynamic>{},
    );
    return BoilerTelemetryEventModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  Future<({int incidentId, BoilerTelemetryEventModel event})> createIncidentFromEvent(
    int boilerHouseId,
    int eventId,
  ) async {
    String? devId;
    try {
      devId = await _deviceIdService?.getDeviceId();
    } catch (_) {}
    final resp = await _dio.post<dynamic>(
      '/boiler-houses/$boilerHouseId/telemetry/events/$eventId/create-incident',
      options: Options(
        headers: {
          if (devId != null && devId.isNotEmpty) 'X-Device-ID': devId,
        },
      ),
    );
    final map = Map<String, dynamic>.from(resp.data as Map);
    return (
      incidentId: (map['incident_id'] as num).toInt(),
      event: BoilerTelemetryEventModel.fromJson(
        Map<String, dynamic>.from(map['event'] as Map),
      ),
    );
  }

  Future<BoilerTelemetryConfigModel> updateConfig(
    int boilerHouseId,
    Map<String, dynamic> updates, {
    String? ifUnmodifiedSince,
  }) async {
    final resp = await _dio.put<dynamic>(
      '/boiler-houses/$boilerHouseId/telemetry/config',
      options: offlineWriteOptions(ifUnmodifiedSince: ifUnmodifiedSince),
      data: updates,
    );
    return BoilerTelemetryConfigModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  Future<List<BoilerTelemetryDeviceModel>> fetchDevices(int boilerHouseId) async {
    final resp = await _dio.get<dynamic>(
      '/boiler-houses/$boilerHouseId/telemetry/devices',
    );
    final list = resp.data as List<dynamic>? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(BoilerTelemetryDeviceModel.fromJson)
        .toList();
  }

  Future<BoilerTelemetryDeviceModel> createDevice(
    int boilerHouseId, {
    required String name,
    String protocolProfile = 'json_standard',
  }) async {
    final resp = await _dio.post<dynamic>(
      '/boiler-houses/$boilerHouseId/telemetry/devices',
      data: {
        'name': name,
        'protocol_profile': protocolProfile,
      },
    );
    return BoilerTelemetryDeviceModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  Future<void> revokeDevice(int boilerHouseId, int deviceId) async {
    await _dio.delete<dynamic>(
      '/boiler-houses/$boilerHouseId/telemetry/devices/$deviceId',
    );
  }

  // ---------------------------------------------------------------------------
  // Фаза 3: Энергоэффективность и удельные расходы на 1 Гкал
  // ---------------------------------------------------------------------------

  Future<BoilerEfficiencyReportModel> fetchEfficiencyReport(
    int boilerHouseId, {
    String period = '7d',
    DateTime? dateFrom,
    DateTime? dateTo,
  }) async {
    final resp = await _dio.get<dynamic>(
      '/boiler-houses/$boilerHouseId/telemetry/efficiency',
      queryParameters: {
        'period': period,
        if (dateFrom != null) 'date_from': dateFrom.toUtc().toIso8601String(),
        if (dateTo != null) 'date_to': dateTo.toUtc().toIso8601String(),
      },
    );
    return BoilerEfficiencyReportModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  Future<BoilerEfficiencyBenchmarkModel> updateEfficiencyBenchmarks(
    int boilerHouseId,
    BoilerEfficiencyBenchmarkModel benchmark, {
    String? ifUnmodifiedSince,
  }) async {
    final resp = await _dio.put<dynamic>(
      '/boiler-houses/$boilerHouseId/telemetry/efficiency/benchmarks',
      options: offlineWriteOptions(ifUnmodifiedSince: ifUnmodifiedSince),
      data: benchmark.toUpdateJson(),
    );
    return BoilerEfficiencyBenchmarkModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  Future<Uint8List> downloadEfficiencyXlsx(
    int boilerHouseId, {
    String period = '7d',
    DateTime? dateFrom,
    DateTime? dateTo,
  }) async {
    final resp = await _dio.get<List<int>>(
      '/boiler-houses/$boilerHouseId/telemetry/efficiency/export.xlsx',
      queryParameters: {
        'period': period,
        if (dateFrom != null) 'date_from': dateFrom.toUtc().toIso8601String(),
        if (dateTo != null) 'date_to': dateTo.toUtc().toIso8601String(),
      },
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(resp.data ?? const <int>[]);
  }

  Future<List<BoilerEfficiencySummaryItemModel>> fetchEfficiencySummary({
    String period = '7d',
    DateTime? dateFrom,
    DateTime? dateTo,
  }) async {
    final resp = await _dio.get<dynamic>(
      '/telemetry/efficiency/summary',
      queryParameters: {
        'period': period,
        if (dateFrom != null) 'date_from': dateFrom.toUtc().toIso8601String(),
        if (dateTo != null) 'date_to': dateTo.toUtc().toIso8601String(),
      },
    );
    final list = resp.data as List<dynamic>? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(BoilerEfficiencySummaryItemModel.fromJson)
        .toList();
  }

  // ---------------------------------------------------------------------------
  // Фаза 4: Регламентное обслуживание ТО/ППР по моточасам и поверки КИПиА
  // ---------------------------------------------------------------------------

  Future<BoilerHouseMaintenanceOverviewModel> fetchMaintenanceOverview(
    int boilerHouseId,
  ) async {
    final resp = await _dio.get<dynamic>(
      '/boiler-houses/$boilerHouseId/maintenance/overview',
    );
    return BoilerHouseMaintenanceOverviewModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  Future<MaintenanceTaskModel> createMaintenanceTask(
    int boilerHouseId, {
    int? equipmentUnitId,
    int? componentId,
    required String taskType,
    required String title,
    int? intervalHours,
    int? intervalDays,
    int? dueAtHours,
    DateTime? dueAtDate,
    String? notes,
  }) async {
    final resp = await _dio.post<dynamic>(
      '/boiler-houses/$boilerHouseId/maintenance/tasks',
      data: {
        'equipment_unit_id': ?equipmentUnitId,
        'component_id': ?componentId,
        'task_type': taskType,
        'title': title,
        'interval_hours': ?intervalHours,
        'interval_days': ?intervalDays,
        'due_at_hours': ?dueAtHours,
        if (dueAtDate != null) 'due_at_date': dueAtDate.toUtc().toIso8601String(),
        if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
      },
    );
    return MaintenanceTaskModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  Future<void> completeMaintenanceTask(
    int boilerHouseId,
    int taskId, {
    String? notes,
    bool createNext = true,
    int? actualOperatingHours,
  }) async {
    await _dio.post<dynamic>(
      '/boiler-houses/$boilerHouseId/maintenance/tasks/$taskId/complete',
      data: {
        if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
        'create_next': createNext,
        'actual_operating_hours': ?actualOperatingHours,
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Фаза 5: 5-шаговый замкнутый контур «Обращения жителей ↔ Телеметрия»
  // ---------------------------------------------------------------------------

  Future<BoilerHouseAppealsModel> fetchBoilerHouseAppeals(
    int boilerHouseId, {
    String? verdict,
    String? status,
  }) async {
    final resp = await _dio.get<dynamic>(
      '/boiler-houses/$boilerHouseId/appeals',
      queryParameters: {
        if (verdict != null && verdict.isNotEmpty) 'verdict': verdict,
        if (status != null && status.isNotEmpty) 'status': status,
      },
    );
    return BoilerHouseAppealsModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  Future<IncidentTelemetryVerificationModel?> fetchIncidentTelemetryVerification(
    int incidentId,
  ) async {
    final resp = await _dio.get<dynamic>(
      '/incidents/$incidentId/telemetry-verification',
    );
    if (resp.data == null) return null;
    return IncidentTelemetryVerificationModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  Future<IncidentTelemetryVerificationModel> verifyIncidentTelemetry(
    int incidentId, {
    int? windowMinutes,
    bool includeSimulator = false,
  }) async {
    final resp = await _dio.post<dynamic>(
      '/incidents/$incidentId/verify-telemetry',
      data: {
        'window_minutes': ?windowMinutes,
        'include_simulator': includeSimulator,
      },
    );
    return IncidentTelemetryVerificationModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  Future<List<IncidentTelemetryVerificationSummaryModel>>
      fetchIncidentVerificationsSummary({int limit = 500}) async {
    final resp = await _dio.get<dynamic>(
      '/incidents/telemetry-verifications/summary',
      queryParameters: {'limit': limit},
    );
    final list = resp.data as List<dynamic>? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(IncidentTelemetryVerificationSummaryModel.fromJson)
        .toList();
  }

  Future<IncidentTelemetryVerificationModel> updateAppealTelemetryDecision(
    int incidentId, {
    String? dispatchDecision,
    String? dispatchJustification,
    bool applyDraftToGisAnswer = false,
    String? ifUnmodifiedSince,
  }) async {
    final resp = await _dio.patch<dynamic>(
      '/incidents/$incidentId/telemetry-decision',
      options: offlineWriteOptions(ifUnmodifiedSince: ifUnmodifiedSince),
      data: {
        'dispatch_decision': ?dispatchDecision,
        'dispatch_justification': ?dispatchJustification,
        'apply_draft_to_gis_answer': applyDraftToGisAnswer,
      },
    );
    return IncidentTelemetryVerificationModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  // ---------------------------------------------------------------------------
  // Фаза 6: Дооснащение (4 этапа), Качество данных и Пилотные KPI
  // ---------------------------------------------------------------------------

  Future<BoilerTelemetryCommissioningModel> fetchCommissioning(int boilerHouseId) async {
    final resp = await _dio.get<dynamic>(
      '/boiler-houses/$boilerHouseId/telemetry/commissioning',
    );
    return BoilerTelemetryCommissioningModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  Future<BoilerTelemetryCommissioningModel> updateCommissioning(
    int boilerHouseId, {
    int? currentStage,
    List<CommissioningPointModel>? points,
    String? hardwareSpecNotes,
    String? ifUnmodifiedSince,
  }) async {
    final resp = await _dio.put<dynamic>(
      '/boiler-houses/$boilerHouseId/telemetry/commissioning',
      options: offlineWriteOptions(ifUnmodifiedSince: ifUnmodifiedSince),
      data: {
        'current_stage': ?currentStage,
        if (points != null) 'points': points.map((p) => p.toJson()).toList(),
        'hardware_spec_notes': ?hardwareSpecNotes,
      },
    );
    return BoilerTelemetryCommissioningModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  Future<TelemetryDataQualityModel> fetchDataQuality(int boilerHouseId) async {
    final resp = await _dio.get<dynamic>(
      '/boiler-houses/$boilerHouseId/telemetry/data-quality',
    );
    return TelemetryDataQualityModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  Future<BoilerTelemetryLatestModel> sendTestPacket(int boilerHouseId) async {
    final resp = await _dio.post<dynamic>(
      '/boiler-houses/$boilerHouseId/telemetry/test-packet',
    );
    return BoilerTelemetryLatestModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  Future<PilotKpiReportModel> fetchPilotKpi({
    String period = '30d',
    int? boilerHouseId,
  }) async {
    final resp = await _dio.get<dynamic>(
      '/telemetry/pilot-kpi',
      queryParameters: {
        'period': period,
        'boiler_house_id': ?boilerHouseId,
      },
    );
    return PilotKpiReportModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  Future<Uint8List> downloadPilotKpiXlsx({
    String period = '30d',
    int? boilerHouseId,
  }) async {
    final resp = await _dio.get<List<int>>(
      '/telemetry/pilot-kpi/export.xlsx',
      queryParameters: {
        'period': period,
        'boiler_house_id': ?boilerHouseId,
      },
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(resp.data ?? const <int>[]);
  }

  Future<Uint8List> downloadPilotKpiPdf({
    String period = '30d',
    int? boilerHouseId,
  }) async {
    final resp = await _dio.get<List<int>>(
      '/telemetry/pilot-kpi/export.pdf',
      queryParameters: {
        'period': period,
        'boiler_house_id': ?boilerHouseId,
      },
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(resp.data ?? const <int>[]);
  }
}
