/// Модели Цифрового двойника котельной и Онлайн-телеметрии.
///
/// 100% Web-совместимые, без `dart:io`.
library;

import 'package:flutter/material.dart';

double? _asDouble(dynamic v) {
  if (v == null) return null;
  if (v is num) return v.toDouble();
  return double.tryParse(v.toString());
}

int? _asInt(dynamic v) {
  if (v == null) return null;
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse(v.toString());
}

DateTime? _asDate(dynamic v) {
  if (v == null) return null;
  if (v is DateTime) return v;
  return DateTime.tryParse(v.toString());
}

/// Узел / агрегат на интерактивной схеме котельной (`1..N`, `Н`, `П`, `Г`, `Э`, `Т`, `Х`).
class UnitTelemetryModel {
  final String nodeKey;
  final String kind; // boiler | network_pump | makeup_pump | gas_unit | electrical_panel | heat_exchanger | water_treatment
  final String badge; // "1", "2", "3", "Н", "П", "Г", "Э"
  final String label;
  final int? equipmentUnitId;
  final int? boilerNumber;
  final String state; // running | standby | stopped_fault | maintenance | offline

  // Котёл
  final bool? flameOn;
  final double? loadPct;
  final double? powerGcalH;
  final double? powerMw;
  final double? efficiencyPct;
  final double? outletTempC;
  final double? flueGasTempC;
  final double? gasRampPressureKpa;

  // Насосы (Н, П)
  final double? vfdHz;
  final double? powerKw;
  final double? currentA;
  final double? flowM3H;
  final double? headM;
  final double? vibrationMmS;

  // Электрика (Э) и Газ (Г)
  final String? inputSource; // main | reserve_avr | diesel | off
  final double? voltageV;
  final bool? valveOpen;
  final double? gasPressureKgf;
  final double? gasFlowM3H;
  final bool? ch4Alarm;
  final bool? coAlarm;

  // Паспорт и эксплуатация
  final String? inventoryNumber;
  final String? modelName;
  final int? operatingHours;
  final DateTime? lastMaintenanceAt;
  final int? nextMaintenanceHoursLeft;
  final DateTime? nextInspectionAt;

  // Авария узла
  final String? faultCode;
  final String? faultText;

  const UnitTelemetryModel({
    required this.nodeKey,
    required this.kind,
    required this.badge,
    required this.label,
    this.equipmentUnitId,
    this.boilerNumber,
    this.state = 'running',
    this.flameOn,
    this.loadPct,
    this.powerGcalH,
    this.powerMw,
    this.efficiencyPct,
    this.outletTempC,
    this.flueGasTempC,
    this.gasRampPressureKpa,
    this.vfdHz,
    this.powerKw,
    this.currentA,
    this.flowM3H,
    this.headM,
    this.vibrationMmS,
    this.inputSource,
    this.voltageV,
    this.valveOpen,
    this.gasPressureKgf,
    this.gasFlowM3H,
    this.ch4Alarm,
    this.coAlarm,
    this.inventoryNumber,
    this.modelName,
    this.operatingHours,
    this.lastMaintenanceAt,
    this.nextMaintenanceHoursLeft,
    this.nextInspectionAt,
    this.faultCode,
    this.faultText,
  });

  bool get isFault =>
      state == 'stopped_fault' ||
      (kind == 'boiler' && state == 'running' && flameOn == false) ||
      (kind == 'gas_unit' && valveOpen == false) ||
      ch4Alarm == true ||
      coAlarm == true ||
      inputSource == 'off';

  bool get isWarning =>
      !isFault &&
      (state == 'maintenance' ||
          inputSource == 'reserve_avr' ||
          inputSource == 'diesel' ||
          (faultCode != null && faultCode!.isNotEmpty));

  bool get isRunning => state == 'running' && !isFault;

  String get stateLabel {
    if (isFault) return 'Авария · остановка';
    switch (state) {
      case 'running':
        if (inputSource == 'reserve_avr') return 'Резервный ввод АВР';
        if (inputSource == 'diesel') return 'Питание от ДГУ';
        return 'В работе';
      case 'standby':
        return 'В резерве';
      case 'maintenance':
        return 'Ремонт / ТО';
      case 'offline':
        return 'Нет данных';
      default:
        return state;
    }
  }

  String get kindSubtitle {
    switch (kind) {
      case 'boiler':
        return modelName != null && modelName!.isNotEmpty
            ? 'Водогрейный котёл · $modelName'
            : 'Водогрейный газовый котёл';
      case 'network_pump':
        return 'Сетевой циркуляционный насос';
      case 'makeup_pump':
        return 'Подпиточный насос контура ХВО';
      case 'gas_unit':
        return 'Газорегуляторная установка (ГРУ)';
      case 'electrical_panel':
        return 'Распределительный щит · АВР';
      case 'heat_exchanger':
        return 'Теплообменный узел';
      case 'water_treatment':
        return 'Химводоподготовка (ХВО)';
      default:
        return 'Технологический узел';
    }
  }

  factory UnitTelemetryModel.fromJson(Map<String, dynamic> json) {
    return UnitTelemetryModel(
      nodeKey: (json['node_key'] ?? '').toString(),
      kind: (json['kind'] ?? 'boiler').toString(),
      badge: (json['badge'] ?? '?').toString(),
      label: (json['label'] ?? '').toString(),
      equipmentUnitId: _asInt(json['equipment_unit_id']),
      boilerNumber: _asInt(json['boiler_number']),
      state: (json['state'] ?? 'running').toString(),
      flameOn: json['flame_on'] as bool?,
      loadPct: _asDouble(json['load_pct']),
      powerGcalH: _asDouble(json['power_gcal_h']),
      powerMw: _asDouble(json['power_mw']),
      efficiencyPct: _asDouble(json['efficiency_pct']),
      outletTempC: _asDouble(json['outlet_temp_c']),
      flueGasTempC: _asDouble(json['flue_gas_temp_c']),
      gasRampPressureKpa: _asDouble(json['gas_ramp_pressure_kpa']),
      vfdHz: _asDouble(json['vfd_hz']),
      powerKw: _asDouble(json['power_kw']),
      currentA: _asDouble(json['current_a']),
      flowM3H: _asDouble(json['flow_m3_h']),
      headM: _asDouble(json['head_m']),
      vibrationMmS: _asDouble(json['vibration_mm_s']),
      inputSource: json['input_source']?.toString(),
      voltageV: _asDouble(json['voltage_v']),
      valveOpen: json['valve_open'] as bool?,
      gasPressureKgf: _asDouble(json['gas_pressure_kgf']),
      gasFlowM3H: _asDouble(json['gas_flow_m3_h']),
      ch4Alarm: json['ch4_alarm'] as bool?,
      coAlarm: json['co_alarm'] as bool?,
      inventoryNumber: json['inventory_number']?.toString(),
      modelName: json['model_name']?.toString(),
      operatingHours: _asInt(json['operating_hours']),
      lastMaintenanceAt: _asDate(json['last_maintenance_at']),
      nextMaintenanceHoursLeft: _asInt(json['next_maintenance_hours_left']),
      nextInspectionAt: _asDate(json['next_inspection_at']),
      faultCode: json['fault_code']?.toString(),
      faultText: json['fault_text']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'node_key': nodeKey,
        'kind': kind,
        'badge': badge,
        'label': label,
        if (equipmentUnitId != null) 'equipment_unit_id': equipmentUnitId,
        if (boilerNumber != null) 'boiler_number': boilerNumber,
        'state': state,
        if (flameOn != null) 'flame_on': flameOn,
        if (loadPct != null) 'load_pct': loadPct,
        if (powerGcalH != null) 'power_gcal_h': powerGcalH,
        if (powerMw != null) 'power_mw': powerMw,
        if (efficiencyPct != null) 'efficiency_pct': efficiencyPct,
        if (outletTempC != null) 'outlet_temp_c': outletTempC,
        if (flueGasTempC != null) 'flue_gas_temp_c': flueGasTempC,
        if (gasRampPressureKpa != null) 'gas_ramp_pressure_kpa': gasRampPressureKpa,
        if (vfdHz != null) 'vfd_hz': vfdHz,
        if (powerKw != null) 'power_kw': powerKw,
        if (currentA != null) 'current_a': currentA,
        if (flowM3H != null) 'flow_m3_h': flowM3H,
        if (headM != null) 'head_m': headM,
        if (vibrationMmS != null) 'vibration_mm_s': vibrationMmS,
        if (inputSource != null) 'input_source': inputSource,
        if (voltageV != null) 'voltage_v': voltageV,
        if (valveOpen != null) 'valve_open': valveOpen,
        if (gasPressureKgf != null) 'gas_pressure_kgf': gasPressureKgf,
        if (gasFlowM3H != null) 'gas_flow_m3_h': gasFlowM3H,
        if (ch4Alarm != null) 'ch4_alarm': ch4Alarm,
        if (coAlarm != null) 'co_alarm': coAlarm,
        if (inventoryNumber != null) 'inventory_number': inventoryNumber,
        if (modelName != null) 'model_name': modelName,
        if (operatingHours != null) 'operating_hours': operatingHours,
        if (lastMaintenanceAt != null) 'last_maintenance_at': lastMaintenanceAt!.toIso8601String(),
        if (nextMaintenanceHoursLeft != null) 'next_maintenance_hours_left': nextMaintenanceHoursLeft,
        if (nextInspectionAt != null) 'next_inspection_at': nextInspectionAt!.toIso8601String(),
        if (faultCode != null) 'fault_code': faultCode,
        if (faultText != null) 'fault_text': faultText,
      };
}

class BoilerTelemetryLatestModel {
  final int boilerHouseId;
  final int? deviceId;
  final String source; // iot_push | simulator | manual_shift
  final String? scenarioCode;
  final DateTime measuredAt;
  final bool isOnline;
  final int ageSeconds;
  final String overallStatus; // normal | warning | critical | offline
  final String? statusHeadline;

  final double? thermalPowerGcalH;
  final double? thermalPowerMw;
  final double? installedPowerPct;
  final double? efficiencyPct;
  final double? outdoorTempC;

  final double? supplyTempC;
  final double? supplyTempTargetC;
  final double? supplyPressureKgf;
  final double? supplyFlowTH;

  final double? returnTempC;
  final double? returnTempTargetC;
  final double? returnPressureKgf;
  final double? returnFlowTH;

  final double? gasPressureKgf;
  final double? gasFlowM3H;
  final bool? gasValveOpen;
  final bool gasCh4Alarm;
  final bool gasCoAlarm;

  final double? makeupFlowTH;
  final double? deltaTC;
  final double? deltaPKgf;
  final double? electricPowerKw;
  final double? gridVoltageV;
  final bool avrOnReserve;

  final List<UnitTelemetryModel> units;

  const BoilerTelemetryLatestModel({
    required this.boilerHouseId,
    this.deviceId,
    required this.source,
    this.scenarioCode,
    required this.measuredAt,
    required this.isOnline,
    this.ageSeconds = 0,
    required this.overallStatus,
    this.statusHeadline,
    this.thermalPowerGcalH,
    this.thermalPowerMw,
    this.installedPowerPct,
    this.efficiencyPct,
    this.outdoorTempC,
    this.supplyTempC,
    this.supplyTempTargetC,
    this.supplyPressureKgf,
    this.supplyFlowTH,
    this.returnTempC,
    this.returnTempTargetC,
    this.returnPressureKgf,
    this.returnFlowTH,
    this.gasPressureKgf,
    this.gasFlowM3H,
    this.gasValveOpen,
    this.gasCh4Alarm = false,
    this.gasCoAlarm = false,
    this.makeupFlowTH,
    this.deltaTC,
    this.deltaPKgf,
    this.electricPowerKw,
    this.gridVoltageV,
    this.avrOnReserve = false,
    this.units = const [],
  });

  List<UnitTelemetryModel> get boilers =>
      units.where((u) => u.kind == 'boiler').toList()
        ..sort((a, b) => (a.boilerNumber ?? 0).compareTo(b.boilerNumber ?? 0));

  List<UnitTelemetryModel> get networkPumps =>
      units.where((u) => u.kind == 'network_pump').toList();

  UnitTelemetryModel? get makeupPump =>
      units.cast<UnitTelemetryModel?>().firstWhere(
            (u) => u?.kind == 'makeup_pump',
            orElse: () => null,
          );

  UnitTelemetryModel? get gasUnit =>
      units.cast<UnitTelemetryModel?>().firstWhere(
            (u) => u?.kind == 'gas_unit',
            orElse: () => null,
          );

  UnitTelemetryModel? get electricalPanel =>
      units.cast<UnitTelemetryModel?>().firstWhere(
            (u) => u?.kind == 'electrical_panel',
            orElse: () => null,
          );

  String get sourceLabel {
    switch (source) {
      case 'iot_push':
        return isOnline ? 'LIVE · Контроллер' : 'Контроллер (офлайн)';
      case 'simulator':
        return 'Тренажёр (Live)';
      case 'manual_shift':
        return 'Замер смены';
      default:
        return source;
    }
  }

  factory BoilerTelemetryLatestModel.fromJson(Map<String, dynamic> json) {
    final rawUnits = json['units_telemetry'] as List<dynamic>? ?? const [];
    return BoilerTelemetryLatestModel(
      boilerHouseId: _asInt(json['boiler_house_id']) ?? 0,
      deviceId: _asInt(json['device_id']),
      source: (json['source'] ?? 'manual_shift').toString(),
      scenarioCode: json['scenario_code']?.toString(),
      measuredAt: _asDate(json['measured_at']) ?? DateTime.now(),
      isOnline: json['is_online'] == true,
      ageSeconds: _asInt(json['age_seconds']) ?? 0,
      overallStatus: (json['overall_status'] ?? 'normal').toString(),
      statusHeadline: json['status_headline']?.toString(),
      thermalPowerGcalH: _asDouble(json['thermal_power_gcal_h']),
      thermalPowerMw: _asDouble(json['thermal_power_mw']),
      installedPowerPct: _asDouble(json['installed_power_pct']),
      efficiencyPct: _asDouble(json['efficiency_pct']),
      outdoorTempC: _asDouble(json['outdoor_temp_c']),
      supplyTempC: _asDouble(json['supply_temp_c']),
      supplyTempTargetC: _asDouble(json['supply_temp_target_c']),
      supplyPressureKgf: _asDouble(json['supply_pressure_kgf']),
      supplyFlowTH: _asDouble(json['supply_flow_t_h']),
      returnTempC: _asDouble(json['return_temp_c']),
      returnTempTargetC: _asDouble(json['return_temp_target_c']),
      returnPressureKgf: _asDouble(json['return_pressure_kgf']),
      returnFlowTH: _asDouble(json['return_flow_t_h']),
      gasPressureKgf: _asDouble(json['gas_pressure_kgf']),
      gasFlowM3H: _asDouble(json['gas_flow_m3_h']),
      gasValveOpen: json['gas_valve_open'] as bool?,
      gasCh4Alarm: json['gas_ch4_alarm'] == true,
      gasCoAlarm: json['gas_co_alarm'] == true,
      makeupFlowTH: _asDouble(json['makeup_flow_t_h']),
      deltaTC: _asDouble(json['delta_t_c']),
      deltaPKgf: _asDouble(json['delta_p_kgf']),
      electricPowerKw: _asDouble(json['electric_power_kw']),
      gridVoltageV: _asDouble(json['grid_voltage_v']),
      avrOnReserve: json['avr_on_reserve'] == true,
      units: rawUnits
          .whereType<Map<String, dynamic>>()
          .map(UnitTelemetryModel.fromJson)
          .toList(),
    );
  }

  Map<String, dynamic> toJson() => {
        'boiler_house_id': boilerHouseId,
        if (deviceId != null) 'device_id': deviceId,
        'source': source,
        if (scenarioCode != null) 'scenario_code': scenarioCode,
        'measured_at': measuredAt.toIso8601String(),
        'is_online': isOnline,
        'age_seconds': ageSeconds,
        'overall_status': overallStatus,
        if (statusHeadline != null) 'status_headline': statusHeadline,
        if (thermalPowerGcalH != null) 'thermal_power_gcal_h': thermalPowerGcalH,
        if (thermalPowerMw != null) 'thermal_power_mw': thermalPowerMw,
        if (installedPowerPct != null) 'installed_power_pct': installedPowerPct,
        if (efficiencyPct != null) 'efficiency_pct': efficiencyPct,
        if (outdoorTempC != null) 'outdoor_temp_c': outdoorTempC,
        if (supplyTempC != null) 'supply_temp_c': supplyTempC,
        if (supplyTempTargetC != null) 'supply_temp_target_c': supplyTempTargetC,
        if (supplyPressureKgf != null) 'supply_pressure_kgf': supplyPressureKgf,
        if (supplyFlowTH != null) 'supply_flow_t_h': supplyFlowTH,
        if (returnTempC != null) 'return_temp_c': returnTempC,
        if (returnTempTargetC != null) 'return_temp_target_c': returnTempTargetC,
        if (returnPressureKgf != null) 'return_pressure_kgf': returnPressureKgf,
        if (returnFlowTH != null) 'return_flow_t_h': returnFlowTH,
        if (gasPressureKgf != null) 'gas_pressure_kgf': gasPressureKgf,
        if (gasFlowM3H != null) 'gas_flow_m3_h': gasFlowM3H,
        if (gasValveOpen != null) 'gas_valve_open': gasValveOpen,
        'gas_ch4_alarm': gasCh4Alarm,
        'gas_co_alarm': gasCoAlarm,
        if (makeupFlowTH != null) 'makeup_flow_t_h': makeupFlowTH,
        if (deltaTC != null) 'delta_t_c': deltaTC,
        if (deltaPKgf != null) 'delta_p_kgf': deltaPKgf,
        if (electricPowerKw != null) 'electric_power_kw': electricPowerKw,
        if (gridVoltageV != null) 'grid_voltage_v': gridVoltageV,
        'avr_on_reserve': avrOnReserve,
        'units_telemetry': units.map((u) => u.toJson()).toList(),
      };
}

class BoilerTelemetryEventModel {
  final int id;
  final int boilerHouseId;
  final int? equipmentUnitId;
  final String? nodeKey;
  final String eventCode;
  final String severity; // critical | warning | info
  final String status; // active | acknowledged | resolved
  final String title;
  final String? description;
  final String? recommendation;
  final Map<String, dynamic>? metricsSnapshot;
  final int? linkedIncidentId;
  final String source;
  final DateTime triggeredAt;
  final DateTime? acknowledgedAt;
  final DateTime? resolvedAt;

  const BoilerTelemetryEventModel({
    required this.id,
    required this.boilerHouseId,
    this.equipmentUnitId,
    this.nodeKey,
    required this.eventCode,
    required this.severity,
    required this.status,
    required this.title,
    this.description,
    this.recommendation,
    this.metricsSnapshot,
    this.linkedIncidentId,
    required this.source,
    required this.triggeredAt,
    this.acknowledgedAt,
    this.resolvedAt,
  });

  bool get isActive => status == 'active' || status == 'acknowledged';

  factory BoilerTelemetryEventModel.fromJson(Map<String, dynamic> json) {
    return BoilerTelemetryEventModel(
      id: _asInt(json['id']) ?? 0,
      boilerHouseId: _asInt(json['boiler_house_id']) ?? 0,
      equipmentUnitId: _asInt(json['equipment_unit_id']),
      nodeKey: json['node_key']?.toString(),
      eventCode: (json['event_code'] ?? '').toString(),
      severity: (json['severity'] ?? 'warning').toString(),
      status: (json['status'] ?? 'active').toString(),
      title: (json['title'] ?? '').toString(),
      description: json['description']?.toString(),
      recommendation: json['recommendation']?.toString(),
      metricsSnapshot: json['metrics_snapshot'] is Map<String, dynamic>
          ? Map<String, dynamic>.from(json['metrics_snapshot'] as Map)
          : null,
      linkedIncidentId: _asInt(json['linked_incident_id']),
      source: (json['source'] ?? 'iot_push').toString(),
      triggeredAt: _asDate(json['triggered_at']) ?? DateTime.now(),
      acknowledgedAt: _asDate(json['acknowledged_at']),
      resolvedAt: _asDate(json['resolved_at']),
    );
  }
}

class BoilerTelemetryConfigModel {
  final int? id;
  final int boilerHouseId;
  final String tempCurveCode;
  final double minSupplyPressureKgf;
  final double maxSupplyPressureKgf;
  final double minReturnPressureKgf;
  final double minDeltaPKgf;
  final double maxMakeupFlowTH;
  final double minGasPressureKgf;
  final double maxGasPressureKgf;
  final double targetEfficiencyPct;
  final double tempDeviationWarnC;
  final int offlineTimeoutSeconds;
  final String twinVisualMode; // auto_25d | custom_image
  final String? customSchematicUrl;
  final Map<String, dynamic>? twinLayoutJson;
  final bool autoCreateIncident;
  final int autoCreateIncidentDelaySec;
  final String? activeScenarioCode;

  const BoilerTelemetryConfigModel({
    this.id,
    required this.boilerHouseId,
    this.tempCurveCode = '95_70',
    this.minSupplyPressureKgf = 3.0,
    this.maxSupplyPressureKgf = 9.5,
    this.minReturnPressureKgf = 1.8,
    this.minDeltaPKgf = 0.8,
    this.maxMakeupFlowTH = 3.5,
    this.minGasPressureKgf = 1.0,
    this.maxGasPressureKgf = 3.0,
    this.targetEfficiencyPct = 90.0,
    this.tempDeviationWarnC = 3.5,
    this.offlineTimeoutSeconds = 60,
    this.twinVisualMode = 'auto_25d',
    this.customSchematicUrl,
    this.twinLayoutJson,
    this.autoCreateIncident = false,
    this.autoCreateIncidentDelaySec = 180,
    this.activeScenarioCode,
  });

  String get tempCurveLabel => tempCurveCode.replaceAll('_', '/');

  factory BoilerTelemetryConfigModel.fromJson(Map<String, dynamic> json) {
    return BoilerTelemetryConfigModel(
      id: _asInt(json['id']),
      boilerHouseId: _asInt(json['boiler_house_id']) ?? 0,
      tempCurveCode: (json['temp_curve_code'] ?? '95_70').toString(),
      minSupplyPressureKgf: _asDouble(json['min_supply_pressure_kgf']) ?? 3.0,
      maxSupplyPressureKgf: _asDouble(json['max_supply_pressure_kgf']) ?? 9.5,
      minReturnPressureKgf: _asDouble(json['min_return_pressure_kgf']) ?? 1.8,
      minDeltaPKgf: _asDouble(json['min_delta_p_kgf']) ?? 0.8,
      maxMakeupFlowTH: _asDouble(json['max_makeup_flow_t_h']) ?? 3.5,
      minGasPressureKgf: _asDouble(json['min_gas_pressure_kgf']) ?? 1.0,
      maxGasPressureKgf: _asDouble(json['max_gas_pressure_kgf']) ?? 3.0,
      targetEfficiencyPct: _asDouble(json['target_efficiency_pct']) ?? 90.0,
      tempDeviationWarnC: _asDouble(json['temp_deviation_warn_c']) ?? 3.5,
      offlineTimeoutSeconds: _asInt(json['offline_timeout_seconds']) ?? 60,
      twinVisualMode: (json['twin_visual_mode'] ?? 'auto_25d').toString(),
      customSchematicUrl: json['custom_schematic_url']?.toString(),
      twinLayoutJson: json['twin_layout_json'] is Map<String, dynamic>
          ? Map<String, dynamic>.from(json['twin_layout_json'] as Map)
          : null,
      autoCreateIncident: json['auto_create_incident'] == true,
      autoCreateIncidentDelaySec: _asInt(json['auto_create_incident_delay_sec']) ?? 180,
      activeScenarioCode: json['active_scenario_code']?.toString(),
    );
  }
}

class BoilerTelemetrySampleModel {
  final DateTime recordedAt;
  final double? thermalPowerGcalH;
  final double? efficiencyPct;
  final double? outdoorTempC;
  final double? supplyTempC;
  final double? supplyTempTargetC;
  final double? supplyPressureKgf;
  final double? supplyFlowTH;
  final double? returnTempC;
  final double? returnPressureKgf;
  final double? returnFlowTH;
  final double? gasPressureKgf;
  final double? gasFlowM3H;
  final double? makeupFlowTH;
  final double? electricPowerKw;
  final Map<String, dynamic>? unitsCompact;

  const BoilerTelemetrySampleModel({
    required this.recordedAt,
    this.thermalPowerGcalH,
    this.efficiencyPct,
    this.outdoorTempC,
    this.supplyTempC,
    this.supplyTempTargetC,
    this.supplyPressureKgf,
    this.supplyFlowTH,
    this.returnTempC,
    this.returnPressureKgf,
    this.returnFlowTH,
    this.gasPressureKgf,
    this.gasFlowM3H,
    this.makeupFlowTH,
    this.electricPowerKw,
    this.unitsCompact,
  });

  factory BoilerTelemetrySampleModel.fromJson(Map<String, dynamic> json) {
    return BoilerTelemetrySampleModel(
      recordedAt: _asDate(json['recorded_at']) ?? DateTime.now(),
      thermalPowerGcalH: _asDouble(json['thermal_power_gcal_h']),
      efficiencyPct: _asDouble(json['efficiency_pct']),
      outdoorTempC: _asDouble(json['outdoor_temp_c']),
      supplyTempC: _asDouble(json['supply_temp_c']),
      supplyTempTargetC: _asDouble(json['supply_temp_target_c']),
      supplyPressureKgf: _asDouble(json['supply_pressure_kgf']),
      supplyFlowTH: _asDouble(json['supply_flow_t_h']),
      returnTempC: _asDouble(json['return_temp_c']),
      returnPressureKgf: _asDouble(json['return_pressure_kgf']),
      returnFlowTH: _asDouble(json['return_flow_t_h']),
      gasPressureKgf: _asDouble(json['gas_pressure_kgf']),
      gasFlowM3H: _asDouble(json['gas_flow_m3_h']),
      makeupFlowTH: _asDouble(json['makeup_flow_t_h']),
      electricPowerKw: _asDouble(json['electric_power_kw']),
      unitsCompact: json['units_compact'] is Map<String, dynamic>
          ? Map<String, dynamic>.from(json['units_compact'] as Map)
          : null,
    );
  }
}

class BoilerTelemetryDeviceModel {
  final int id;
  final int boilerHouseId;
  final String name;
  final String protocolProfile;
  final String apiKeyPrefix;
  final bool isActive;
  final DateTime? lastSeenAt;
  final String? lastIp;
  final int packetsReceived;
  final String? plainApiKey; // Заполнен только единожды после создания

  const BoilerTelemetryDeviceModel({
    required this.id,
    required this.boilerHouseId,
    required this.name,
    required this.protocolProfile,
    required this.apiKeyPrefix,
    required this.isActive,
    this.lastSeenAt,
    this.lastIp,
    this.packetsReceived = 0,
    this.plainApiKey,
  });

  factory BoilerTelemetryDeviceModel.fromJson(Map<String, dynamic> json) {
    return BoilerTelemetryDeviceModel(
      id: _asInt(json['id']) ?? 0,
      boilerHouseId: _asInt(json['boiler_house_id']) ?? 0,
      name: (json['name'] ?? '').toString(),
      protocolProfile: (json['protocol_profile'] ?? 'json_standard').toString(),
      apiKeyPrefix: (json['api_key_prefix'] ?? '').toString(),
      isActive: json['is_active'] != false,
      lastSeenAt: _asDate(json['last_seen_at']),
      lastIp: json['last_ip']?.toString(),
      packetsReceived: _asInt(json['packets_received']) ?? 0,
      plainApiKey: json['plain_api_key']?.toString(),
    );
  }
}

class TelemetryOverviewModel {
  final int boilerHouseId;
  final bool isOnline;
  final String source;
  final String overallStatus;
  final String? statusHeadline;
  final double? thermalPowerGcalH;
  final double? efficiencyPct;
  final double? supplyTempC;
  final double? returnTempC;
  final int activeAlertsCount;
  final DateTime measuredAt;

  const TelemetryOverviewModel({
    required this.boilerHouseId,
    required this.isOnline,
    required this.source,
    required this.overallStatus,
    this.statusHeadline,
    this.thermalPowerGcalH,
    this.efficiencyPct,
    this.supplyTempC,
    this.returnTempC,
    this.activeAlertsCount = 0,
    required this.measuredAt,
  });

  factory TelemetryOverviewModel.fromJson(Map<String, dynamic> json) {
    return TelemetryOverviewModel(
      boilerHouseId: _asInt(json['boiler_house_id']) ?? 0,
      isOnline: json['is_online'] == true,
      source: (json['source'] ?? 'manual_shift').toString(),
      overallStatus: (json['overall_status'] ?? 'normal').toString(),
      statusHeadline: json['status_headline']?.toString(),
      thermalPowerGcalH: _asDouble(json['thermal_power_gcal_h']),
      efficiencyPct: _asDouble(json['efficiency_pct']),
      supplyTempC: _asDouble(json['supply_temp_c']),
      returnTempC: _asDouble(json['return_temp_c']),
      activeAlertsCount: _asInt(json['active_alerts_count']) ?? 0,
      measuredAt: _asDate(json['measured_at']) ?? DateTime.now(),
    );
  }
}

class BoilerDigitalTwinModel {
  final int boilerHouseId;
  final String boilerHouseAddress;
  final String? siteNumber;
  final BoilerTelemetryConfigModel config;
  final BoilerTelemetryLatestModel? latest;
  final List<BoilerTelemetryEventModel> activeEvents;
  final List<BoilerTelemetryEventModel> recentEvents;
  final Map<String, dynamic> equipmentSummary;
  final int devicesCount;
  final int activeIncidentsCount;

  const BoilerDigitalTwinModel({
    required this.boilerHouseId,
    required this.boilerHouseAddress,
    this.siteNumber,
    required this.config,
    this.latest,
    this.activeEvents = const [],
    this.recentEvents = const [],
    this.equipmentSummary = const {},
    this.devicesCount = 0,
    this.activeIncidentsCount = 0,
  });

  BoilerDigitalTwinModel copyWith({
    BoilerTelemetryConfigModel? config,
    BoilerTelemetryLatestModel? latest,
    List<BoilerTelemetryEventModel>? activeEvents,
    List<BoilerTelemetryEventModel>? recentEvents,
    int? devicesCount,
    int? activeIncidentsCount,
  }) {
    return BoilerDigitalTwinModel(
      boilerHouseId: boilerHouseId,
      boilerHouseAddress: boilerHouseAddress,
      siteNumber: siteNumber,
      config: config ?? this.config,
      latest: latest ?? this.latest,
      activeEvents: activeEvents ?? this.activeEvents,
      recentEvents: recentEvents ?? this.recentEvents,
      equipmentSummary: equipmentSummary,
      devicesCount: devicesCount ?? this.devicesCount,
      activeIncidentsCount: activeIncidentsCount ?? this.activeIncidentsCount,
    );
  }

  factory BoilerDigitalTwinModel.fromJson(Map<String, dynamic> json) {
    final activeRaw = json['active_events'] as List<dynamic>? ?? const [];
    final recentRaw = json['recent_events'] as List<dynamic>? ?? const [];
    return BoilerDigitalTwinModel(
      boilerHouseId: _asInt(json['boiler_house_id']) ?? 0,
      boilerHouseAddress: (json['boiler_house_address'] ?? '').toString(),
      siteNumber: json['site_number']?.toString(),
      config: BoilerTelemetryConfigModel.fromJson(
        Map<String, dynamic>.from((json['config'] as Map?) ?? const {}),
      ),
      latest: json['latest'] is Map<String, dynamic>
          ? BoilerTelemetryLatestModel.fromJson(
              Map<String, dynamic>.from(json['latest'] as Map),
            )
          : null,
      activeEvents: activeRaw
          .whereType<Map<String, dynamic>>()
          .map(BoilerTelemetryEventModel.fromJson)
          .toList(),
      recentEvents: recentRaw
          .whereType<Map<String, dynamic>>()
          .map(BoilerTelemetryEventModel.fromJson)
          .toList(),
      equipmentSummary: json['equipment_summary'] is Map
          ? Map<String, dynamic>.from(json['equipment_summary'] as Map)
          : const {},
      devicesCount: _asInt(json['devices_count']) ?? 0,
      activeIncidentsCount: _asInt(json['active_incidents_count']) ?? 0,
    );
  }
}

class TelemetryScenarioInfo {
  final String code;
  final String title;
  final String subtitle;
  final String severity;

  const TelemetryScenarioInfo({
    required this.code,
    required this.title,
    required this.subtitle,
    required this.severity,
  });

  factory TelemetryScenarioInfo.fromJson(Map<String, dynamic> json) {
    return TelemetryScenarioInfo(
      code: (json['code'] ?? 'normal').toString(),
      title: (json['title'] ?? '').toString(),
      subtitle: (json['subtitle'] ?? '').toString(),
      severity: (json['severity'] ?? 'info').toString(),
    );
  }

  static const List<TelemetryScenarioInfo> defaults = [
    TelemetryScenarioInfo(
      code: 'normal',
      title: 'Штатный режим',
      subtitle: 'Стабильная работа по температурному графику, КПД ≥ 91%',
      severity: 'info',
    ),
    TelemetryScenarioInfo(
      code: 'boiler_flame_out',
      title: 'Остановка котла (погас факел)',
      subtitle: 'Показатели деградируют — следите за мощностью, КПД и подачей',
      severity: 'critical',
    ),
    TelemetryScenarioInfo(
      code: 'network_pipe_leak',
      title: 'Порыв теплотрассы (подпитка)',
      subtitle: 'Рост подпитки П и падение давления в обратном коллекторе',
      severity: 'critical',
    ),
    TelemetryScenarioInfo(
      code: 'gas_pressure_drop',
      title: 'Падение давления газа (ГРУ)',
      subtitle: 'Просадка давления на вводе Г и разгрузка горелок',
      severity: 'warning',
    ),
    TelemetryScenarioInfo(
      code: 'network_pump_trip',
      title: 'Авария насоса Н-1 → АВР Н-2',
      subtitle: 'Отключение привода Н-1 и автоматический переход на резерв',
      severity: 'warning',
    ),
    TelemetryScenarioInfo(
      code: 'avr_power_reserve',
      title: 'Переход ГРЩ (Э) на АВР',
      subtitle: 'Пропадание основного ввода 0,4 кВ, питание от резервной линии',
      severity: 'warning',
    ),
  ];
}

/// Утилиты форматирования и цветовой семантики телеметрии (iOS 27.2.1).
class TelemetryFormat {
  static String numRu(double? value, {int decimals = 1, String fallback = '—'}) {
    if (value == null) return fallback;
    return value.toStringAsFixed(decimals).replaceAll('.', ',');
  }

  static String signedTemp(double? value) {
    if (value == null) return '—';
    final prefix = value > 0 ? '+' : '';
    return '$prefix${value.toStringAsFixed(1).replaceAll('.', ',')}°C';
  }

  static String hoursRu(int? hours) {
    if (hours == null) return '—';
    final s = hours.toString();
    final buf = StringBuffer();
    for (int i = 0; i < s.length; i++) {
      final fromRight = s.length - i;
      if (i > 0 && fromRight % 3 == 0) buf.write(' ');
      buf.write(s[i]);
    }
    return '${buf.toString()} ч';
  }

  static Color statusColor(String status, Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    switch (status) {
      case 'critical':
      case 'stopped_fault':
        return isDark ? const Color(0xFFFF453A) : const Color(0xFFFF3B30);
      case 'warning':
      case 'maintenance':
        return isDark ? const Color(0xFFFF9F0A) : const Color(0xFFFF9500);
      case 'standby':
        return isDark ? const Color(0xFF0A84FF) : const Color(0xFF007AFF);
      case 'offline':
        return const Color(0xFF8E8E93);
      default:
        return isDark ? const Color(0xFF30D158) : const Color(0xFF14B8A6);
    }
  }
}

/// Единый резолвер активных аварий/предупреждений по узлам (`1..N`, `Н`, `П`, `Г`, `Э`)
/// и контурам труб — гарантирует, что пины, 3D-свечение, мини-карточка и карточка объекта
/// всегда синхронно подсвечивают нужный агрегат красным (`critical`) или янтарным (`warning`).
class TelemetryAlertResolver {
  static bool eventMatchesUnit(
    BoilerTelemetryEventModel ev,
    UnitTelemetryModel unit,
  ) {
    if (!ev.isActive) return false;
    if (ev.nodeKey != null && ev.nodeKey == unit.nodeKey) return true;
    if (unit.equipmentUnitId != null && ev.equipmentUnitId == unit.equipmentUnitId) {
      return true;
    }
    switch (unit.kind) {
      case 'makeup_pump':
        return ev.eventCode == 'network_leak_suspected' ||
            ev.nodeKey == 'pipe_return' ||
            ev.nodeKey == 'pipe_makeup';
      case 'gas_unit':
        return ev.eventCode == 'gas_pressure_low' ||
            ev.eventCode == 'gas_pressure_high' ||
            ev.eventCode == 'gas_leak_alarm' ||
            ev.nodeKey == 'pipe_gas';
      case 'electrical_panel':
        return ev.eventCode == 'power_avr_reserve' || ev.nodeKey == 'electrical';
      case 'network_pump':
        return ev.eventCode == 'low_delta_p';
      default:
        return false;
    }
  }

  /// Возвращает самое серьёзное активное событие для данного узла (critical приоритетнее warning).
  static BoilerTelemetryEventModel? matchEventForUnit(
    UnitTelemetryModel unit,
    List<BoilerTelemetryEventModel> activeEvents,
  ) {
    BoilerTelemetryEventModel? best;
    for (final ev in activeEvents) {
      if (!eventMatchesUnit(ev, unit)) continue;
      if (best == null || (ev.severity == 'critical' && best.severity != 'critical')) {
        best = ev;
      }
    }
    return best;
  }

  /// Итоговая серьёзность узла: `'critical'` (красный), `'warning'` (янтарный) или `null` (штатно).
  static String? resolveUnitSeverity(
    UnitTelemetryModel unit,
    List<BoilerTelemetryEventModel> activeEvents,
  ) {
    if (unit.isFault) return 'critical';
    final ev = matchEventForUnit(unit, activeEvents);
    if (ev != null) {
      if (ev.severity == 'critical') return 'critical';
      if (ev.severity == 'warning') return 'warning';
    }
    if (unit.isWarning) return 'warning';
    return null;
  }
}
