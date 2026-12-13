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
import 'base_api_service.dart';
import 'device_id_service.dart';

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

  /// Читает последний локальный снимок котельной из Drift (для мгновенного офлайн-старта).
  Future<BoilerTelemetryLatestModel?> getCachedLatest(int boilerHouseId) async {
    final row = await (_db.select(_db.boilerTelemetryLatestLocal)
          ..where((t) => t.boilerHouseId.equals(boilerHouseId)))
        .getSingleOrNull();
    if (row == null) return null;
    try {
      final decoded = jsonDecode(row.payloadJson);
      if (decoded is Map<String, dynamic>) {
        return BoilerTelemetryLatestModel.fromJson(decoded);
      }
    } catch (_) {}
    return null;
  }

  Future<List<TelemetryOverviewModel>> getCachedOverview() async {
    final rows = await _db.select(_db.boilerTelemetryLatestLocal).get();
    return rows
        .map(
          (r) => TelemetryOverviewModel(
            boilerHouseId: r.boilerHouseId,
            isOnline: false,
            source: r.source,
            overallStatus: r.overallStatus,
            statusHeadline: r.statusHeadline,
            thermalPowerGcalH: r.thermalPowerGcalH,
            efficiencyPct: r.efficiencyPct,
            supplyTempC: r.supplyTempC,
            returnTempC: r.returnTempC,
            activeAlertsCount: r.activeAlertsCount,
            measuredAt: DateTime.tryParse(r.measuredAt ?? '') ?? r.cachedAt,
          ),
        )
        .toList();
  }

  Future<List<TelemetryOverviewModel>> fetchOverview() async {
    final resp = await _dio.get<dynamic>('/telemetry/overview');
    final list = resp.data as List<dynamic>? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(TelemetryOverviewModel.fromJson)
        .toList();
  }

  Future<List<BoilerHouseComparisonItemModel>> fetchComparison() async {
    final resp = await _dio.get<dynamic>('/telemetry/comparison');
    final list = resp.data as List<dynamic>? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(BoilerHouseComparisonItemModel.fromJson)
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
    final model = BoilerDigitalTwinModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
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
    Map<String, dynamic> updates,
  ) async {
    final resp = await _dio.put<dynamic>(
      '/boiler-houses/$boilerHouseId/telemetry/config',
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
    BoilerEfficiencyBenchmarkModel benchmark,
  ) async {
    final resp = await _dio.put<dynamic>(
      '/boiler-houses/$boilerHouseId/telemetry/efficiency/benchmarks',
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
  }) async {
    final resp = await _dio.patch<dynamic>(
      '/incidents/$incidentId/telemetry-decision',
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
  }) async {
    final resp = await _dio.put<dynamic>(
      '/boiler-houses/$boilerHouseId/telemetry/commissioning',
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
