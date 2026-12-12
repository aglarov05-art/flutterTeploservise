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
    double outdoorTempC = 7.0,
  }) async {
    final resp = await _dio.post<dynamic>(
      '/boiler-houses/$boilerHouseId/telemetry/scenario',
      data: {
        'scenario_code': scenarioCode,
        'tick_index': tickIndex,
        'seed_history': seedHistory,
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

  Future<List<BoilerTelemetrySampleModel>> fetchTrends(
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
    return pts
        .whereType<Map<String, dynamic>>()
        .map(BoilerTelemetrySampleModel.fromJson)
        .toList();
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

  Future<BoilerTelemetryEventModel> acknowledgeEvent(
    int boilerHouseId,
    int eventId,
  ) async {
    final resp = await _dio.post<dynamic>(
      '/boiler-houses/$boilerHouseId/telemetry/events/$eventId/ack',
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
}
