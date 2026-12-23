/// Модели Цифрового двойника котельной и Онлайн-телеметрии.
///
/// 100% Web-совместимые, без `dart:io`.
library;

import 'package:flutter/material.dart';
import 'incident_models.dart' show isWithdrawnGisStatus;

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
      state: (json['state'] ?? 'offline').toString(),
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
  final double? gasTempC;
  final bool? gasValveOpen;
  final bool gasCh4Alarm;
  final bool gasCoAlarm;

  final double? makeupFlowTH;
  final double? makeupPressureKgf;
  final double? makeupTempC;
  final double? rawWaterFlowM3H;
  final double? rawWaterPressureKgf;
  final double? rawWaterTempC;
  final double? panelTempC;
  final double? deltaTC;
  final double? deltaPKgf;
  final double? electricPowerKw;
  final double? gridVoltageV;
  final double? cosPhi;
  final double? gridFrequencyHz;
  final double? input1VoltageV;
  final double? input1CurrentA;
  final double? input1PowerKw;
  final double? input2VoltageV;
  final double? input2CurrentA;
  final double? input2PowerKw;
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
    this.gasTempC,
    this.gasValveOpen,
    this.gasCh4Alarm = false,
    this.gasCoAlarm = false,
    this.makeupFlowTH,
    this.makeupPressureKgf,
    this.makeupTempC,
    this.rawWaterFlowM3H,
    this.rawWaterPressureKgf,
    this.rawWaterTempC,
    this.panelTempC,
    this.deltaTC,
    this.deltaPKgf,
    this.electricPowerKw,
    this.gridVoltageV,
    this.cosPhi,
    this.gridFrequencyHz,
    this.input1VoltageV,
    this.input1CurrentA,
    this.input1PowerKw,
    this.input2VoltageV,
    this.input2CurrentA,
    this.input2PowerKw,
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
      case 'passport':
        return 'Реальные данные (паспорт и инциденты)';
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
      gasTempC: _asDouble(json['gas_temp_c']),
      gasValveOpen: json['gas_valve_open'] as bool?,
      gasCh4Alarm: json['gas_ch4_alarm'] == true,
      gasCoAlarm: json['gas_co_alarm'] == true,
      makeupFlowTH: _asDouble(json['makeup_flow_t_h']),
      makeupPressureKgf: _asDouble(json['makeup_pressure_kgf']),
      makeupTempC: _asDouble(json['makeup_temp_c']),
      rawWaterFlowM3H: _asDouble(json['raw_water_flow_m3_h']),
      rawWaterPressureKgf: _asDouble(json['raw_water_pressure_kgf']),
      rawWaterTempC: _asDouble(json['raw_water_temp_c']),
      panelTempC: _asDouble(json['panel_temp_c']),
      deltaTC: _asDouble(json['delta_t_c']),
      deltaPKgf: _asDouble(json['delta_p_kgf']),
      electricPowerKw: _asDouble(json['electric_power_kw']),
      gridVoltageV: _asDouble(json['grid_voltage_v']),
      cosPhi: _asDouble(json['cos_phi']),
      gridFrequencyHz: _asDouble(json['grid_frequency_hz']),
      input1VoltageV: _asDouble(json['input1_voltage_v']),
      input1CurrentA: _asDouble(json['input1_current_a']),
      input1PowerKw: _asDouble(json['input1_power_kw']),
      input2VoltageV: _asDouble(json['input2_voltage_v']),
      input2CurrentA: _asDouble(json['input2_current_a']),
      input2PowerKw: _asDouble(json['input2_power_kw']),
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
        if (gasTempC != null) 'gas_temp_c': gasTempC,
        if (gasValveOpen != null) 'gas_valve_open': gasValveOpen,
        'gas_ch4_alarm': gasCh4Alarm,
        'gas_co_alarm': gasCoAlarm,
        if (makeupFlowTH != null) 'makeup_flow_t_h': makeupFlowTH,
        if (makeupPressureKgf != null) 'makeup_pressure_kgf': makeupPressureKgf,
        if (makeupTempC != null) 'makeup_temp_c': makeupTempC,
        if (rawWaterFlowM3H != null) 'raw_water_flow_m3_h': rawWaterFlowM3H,
        if (rawWaterPressureKgf != null) 'raw_water_pressure_kgf': rawWaterPressureKgf,
        if (rawWaterTempC != null) 'raw_water_temp_c': rawWaterTempC,
        if (panelTempC != null) 'panel_temp_c': panelTempC,
        if (deltaTC != null) 'delta_t_c': deltaTC,
        if (deltaPKgf != null) 'delta_p_kgf': deltaPKgf,
        if (electricPowerKw != null) 'electric_power_kw': electricPowerKw,
        if (gridVoltageV != null) 'grid_voltage_v': gridVoltageV,
        if (cosPhi != null) 'cos_phi': cosPhi,
        if (gridFrequencyHz != null) 'grid_frequency_hz': gridFrequencyHz,
        if (input1VoltageV != null) 'input1_voltage_v': input1VoltageV,
        if (input1CurrentA != null) 'input1_current_a': input1CurrentA,
        if (input1PowerKw != null) 'input1_power_kw': input1PowerKw,
        if (input2VoltageV != null) 'input2_voltage_v': input2VoltageV,
        if (input2CurrentA != null) 'input2_current_a': input2CurrentA,
        if (input2PowerKw != null) 'input2_power_kw': input2PowerKw,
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
  final String severity; // critical | alarm | warning | info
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
  final String? ackComment;
  final DateTime? escalatedAt;
  final int escalationLevel;
  final int? escalatedToUserId;
  final int? mttaSeconds;
  final int? mttrSeconds;
  final String? boilerHouseAddress;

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
    this.ackComment,
    this.escalatedAt,
    this.escalationLevel = 0,
    this.escalatedToUserId,
    this.mttaSeconds,
    this.mttrSeconds,
    this.boilerHouseAddress,
  });

  bool get isActive => status == 'active' || status == 'acknowledged';
  bool get isSevere => severity == 'critical' || severity == 'alarm';
  bool get isEscalated => escalationLevel > 0;

  String get severityLabel {
    switch (severity) {
      case 'critical':
        return 'Критическая';
      case 'alarm':
        return 'Авария';
      case 'warning':
        return 'Предупреждение';
      default:
        return 'Инфо';
    }
  }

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
      ackComment: json['ack_comment']?.toString(),
      escalatedAt: _asDate(json['escalated_at']),
      escalationLevel: _asInt(json['escalation_level']) ?? 0,
      escalatedToUserId: _asInt(json['escalated_to_user_id']),
      mttaSeconds: _asInt(json['mtta_seconds']),
      mttrSeconds: _asInt(json['mttr_seconds']),
      boilerHouseAddress: json['boiler_house_address']?.toString(),
    );
  }
}

class TelemetryEventsJournalModel {
  final int total;
  final int warningCount;
  final int alarmCount;
  final int criticalCount;
  final int activeCount;
  final int escalatedCount;
  final int? avgMttaSeconds;
  final int? avgMttrSeconds;
  final List<BoilerTelemetryEventModel> items;

  const TelemetryEventsJournalModel({
    this.total = 0,
    this.warningCount = 0,
    this.alarmCount = 0,
    this.criticalCount = 0,
    this.activeCount = 0,
    this.escalatedCount = 0,
    this.avgMttaSeconds,
    this.avgMttrSeconds,
    this.items = const [],
  });

  factory TelemetryEventsJournalModel.fromJson(Map<String, dynamic> json) {
    final raw = json['items'] as List<dynamic>? ?? const [];
    return TelemetryEventsJournalModel(
      total: _asInt(json['total']) ?? 0,
      warningCount: _asInt(json['warning_count']) ?? 0,
      alarmCount: _asInt(json['alarm_count']) ?? 0,
      criticalCount: _asInt(json['critical_count']) ?? 0,
      activeCount: _asInt(json['active_count']) ?? 0,
      escalatedCount: _asInt(json['escalated_count']) ?? 0,
      avgMttaSeconds: _asInt(json['avg_mtta_seconds']),
      avgMttrSeconds: _asInt(json['avg_mttr_seconds']),
      items: raw
          .whereType<Map<String, dynamic>>()
          .map(BoilerTelemetryEventModel.fromJson)
          .toList(),
    );
  }
}

class BoilerTelemetryConfigModel {
  final String? updatedAt;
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
  final String pressureUnit; // kgf | bar | mpa
  final String twinVisualMode; // auto_25d | custom_image
  final String? customSchematicUrl;
  final Map<String, dynamic>? twinLayoutJson;
  final bool autoCreateIncident;
  final int autoCreateIncidentDelaySec;
  final int escalationDelaySec;
  final List<String> escalationRoleIds;
  final List<int> escalationUserIds;
  final bool pushOnAlarm;
  final bool pushOnCritical;
  final String? activeScenarioCode;

  const BoilerTelemetryConfigModel({
    this.updatedAt,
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
    this.tempDeviationWarnC = 3.0,
    this.offlineTimeoutSeconds = 60,
    this.pressureUnit = 'kgf',
    this.twinVisualMode = 'auto_25d',
    this.customSchematicUrl,
    this.twinLayoutJson,
    this.autoCreateIncident = false,
    this.autoCreateIncidentDelaySec = 180,
    this.escalationDelaySec = 300,
    this.escalationRoleIds = const [],
    this.escalationUserIds = const [],
    this.pushOnAlarm = true,
    this.pushOnCritical = true,
    this.activeScenarioCode,
  });

  String get tempCurveLabel => tempCurveCode.replaceAll('_', '/');

  factory BoilerTelemetryConfigModel.fromJson(Map<String, dynamic> json) {
    final rawRoles = json['escalation_role_ids'] as List<dynamic>? ?? const [];
    final rawUsers = json['escalation_user_ids'] as List<dynamic>? ?? const [];
    return BoilerTelemetryConfigModel(
      updatedAt: json['updated_at']?.toString(),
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
      tempDeviationWarnC: _asDouble(json['temp_deviation_warn_c']) ?? 3.0,
      offlineTimeoutSeconds: _asInt(json['offline_timeout_seconds']) ?? 60,
      pressureUnit: (json['pressure_unit'] ?? 'kgf').toString(),
      twinVisualMode: (json['twin_visual_mode'] ?? 'auto_25d').toString(),
      customSchematicUrl: json['custom_schematic_url']?.toString(),
      twinLayoutJson: json['twin_layout_json'] is Map<String, dynamic>
          ? Map<String, dynamic>.from(json['twin_layout_json'] as Map)
          : null,
      autoCreateIncident: json['auto_create_incident'] == true,
      autoCreateIncidentDelaySec: _asInt(json['auto_create_incident_delay_sec']) ?? 180,
      escalationDelaySec: _asInt(json['escalation_delay_sec']) ?? 300,
      escalationRoleIds: rawRoles.map((e) => e.toString().toUpperCase()).toList(),
      escalationUserIds: rawUsers.map(_asInt).whereType<int>().toList(),
      pushOnAlarm: json['push_on_alarm'] != false,
      pushOnCritical: json['push_on_critical'] != false,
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
  final double? gasTempC;
  final double? makeupFlowTH;
  final double? makeupPressureKgf;
  final double? makeupTempC;
  final double? rawWaterFlowM3H;
  final double? rawWaterPressureKgf;
  final double? rawWaterTempC;
  final double? panelTempC;
  final double? electricPowerKw;
  final double? cosPhi;
  final double? gridFrequencyHz;
  final double? input1VoltageV;
  final double? input1CurrentA;
  final double? input1PowerKw;
  final double? input2VoltageV;
  final double? input2CurrentA;
  final double? input2PowerKw;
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
    this.gasTempC,
    this.makeupFlowTH,
    this.makeupPressureKgf,
    this.makeupTempC,
    this.rawWaterFlowM3H,
    this.rawWaterPressureKgf,
    this.rawWaterTempC,
    this.panelTempC,
    this.electricPowerKw,
    this.cosPhi,
    this.gridFrequencyHz,
    this.input1VoltageV,
    this.input1CurrentA,
    this.input1PowerKw,
    this.input2VoltageV,
    this.input2CurrentA,
    this.input2PowerKw,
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
      gasTempC: _asDouble(json['gas_temp_c']),
      makeupFlowTH: _asDouble(json['makeup_flow_t_h']),
      makeupPressureKgf: _asDouble(json['makeup_pressure_kgf']),
      makeupTempC: _asDouble(json['makeup_temp_c']),
      rawWaterFlowM3H: _asDouble(json['raw_water_flow_m3_h']),
      rawWaterPressureKgf: _asDouble(json['raw_water_pressure_kgf']),
      rawWaterTempC: _asDouble(json['raw_water_temp_c']),
      panelTempC: _asDouble(json['panel_temp_c']),
      electricPowerKw: _asDouble(json['electric_power_kw']),
      cosPhi: _asDouble(json['cos_phi']),
      gridFrequencyHz: _asDouble(json['grid_frequency_hz']),
      input1VoltageV: _asDouble(json['input1_voltage_v']),
      input1CurrentA: _asDouble(json['input1_current_a']),
      input1PowerKw: _asDouble(json['input1_power_kw']),
      input2VoltageV: _asDouble(json['input2_voltage_v']),
      input2CurrentA: _asDouble(json['input2_current_a']),
      input2PowerKw: _asDouble(json['input2_power_kw']),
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

  bool get isLive => isOnline && source != 'simulator' &&
      source != 'manual_shift' && overallStatus != 'offline';

  String get sourceLabel => switch (source) {
    'simulator' => 'Тренажёр',
    'manual_shift' => 'Замер смены',
    _ => isLive ? 'LIVE' : 'Нет связи',
  };

  TelemetryOverviewModel asOffline() => !isOnline ? this : TelemetryOverviewModel(
    boilerHouseId: boilerHouseId,
    isOnline: false,
    source: source,
    overallStatus: 'offline',
    statusHeadline: 'Нет связи с сервером · последний замер',
    thermalPowerGcalH: thermalPowerGcalH,
    efficiencyPct: efficiencyPct,
    supplyTempC: supplyTempC,
    returnTempC: returnTempC,
    activeAlertsCount: activeAlertsCount,
    measuredAt: measuredAt,
  );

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

/// Строка экрана «Сравнение котельных» по организации.
class BoilerHouseComparisonItemModel {
  final int boilerHouseId;
  final String address;
  final String? siteNumber;
  final bool isOnline;
  final String source;
  final String overallStatus;
  final String? statusHeadline;

  final int totalBoilersCount;
  final int runningBoilersCount;
  final int faultyBoilersCount;
  final int connectedHousesCount;

  final double? thermalPowerGcalH;
  final double? installedPowerGcalH;
  final double? installedPowerPct;
  final double? efficiencyPct;

  final double? supplyTempC;
  final double? supplyTempTargetC;
  final double? tempDeviationC;
  final double? returnTempC;
  final double? deltaPKgf;
  final double? makeupFlowTH;
  final double maxMakeupFlowTH;
  final double? gasFlowM3H;
  final double? specificGasM3PerGcal;
  final double? electricPowerKw;

  final int activeAlertsCount;
  final int activeIncidentsCount;
  final int devicesCount;
  final String pressureUnit;
  final double tempDeviationWarnC;
  final double targetEfficiencyPct;
  final DateTime? measuredAt;

  const BoilerHouseComparisonItemModel({
    required this.boilerHouseId,
    required this.address,
    this.siteNumber,
    this.isOnline = false,
    this.source = 'passport',
    this.overallStatus = 'normal',
    this.statusHeadline,
    this.totalBoilersCount = 0,
    this.runningBoilersCount = 0,
    this.faultyBoilersCount = 0,
    this.connectedHousesCount = 0,
    this.thermalPowerGcalH,
    this.installedPowerGcalH,
    this.installedPowerPct,
    this.efficiencyPct,
    this.supplyTempC,
    this.supplyTempTargetC,
    this.tempDeviationC,
    this.returnTempC,
    this.deltaPKgf,
    this.makeupFlowTH,
    this.maxMakeupFlowTH = 3.5,
    this.gasFlowM3H,
    this.specificGasM3PerGcal,
    this.electricPowerKw,
    this.activeAlertsCount = 0,
    this.activeIncidentsCount = 0,
    this.devicesCount = 0,
    this.pressureUnit = 'kgf',
    this.tempDeviationWarnC = 3.0,
    this.targetEfficiencyPct = 90.0,
    this.measuredAt,
  });

  factory BoilerHouseComparisonItemModel.fromJson(Map<String, dynamic> json) {
    return BoilerHouseComparisonItemModel(
      boilerHouseId: _asInt(json['boiler_house_id']) ?? 0,
      address: (json['address'] ?? '').toString(),
      siteNumber: json['site_number']?.toString(),
      isOnline: json['is_online'] == true,
      source: (json['source'] ?? 'passport').toString(),
      overallStatus: (json['overall_status'] ?? 'normal').toString(),
      statusHeadline: json['status_headline']?.toString(),
      totalBoilersCount: _asInt(json['total_boilers_count']) ?? 0,
      runningBoilersCount: _asInt(json['running_boilers_count']) ?? 0,
      faultyBoilersCount: _asInt(json['faulty_boilers_count']) ?? 0,
      connectedHousesCount: _asInt(json['connected_houses_count']) ?? 0,
      thermalPowerGcalH: _asDouble(json['thermal_power_gcal_h']),
      installedPowerGcalH: _asDouble(json['installed_power_gcal_h']),
      installedPowerPct: _asDouble(json['installed_power_pct']),
      efficiencyPct: _asDouble(json['efficiency_pct']),
      supplyTempC: _asDouble(json['supply_temp_c']),
      supplyTempTargetC: _asDouble(json['supply_temp_target_c']),
      tempDeviationC: _asDouble(json['temp_deviation_c']),
      returnTempC: _asDouble(json['return_temp_c']),
      deltaPKgf: _asDouble(json['delta_p_kgf']),
      makeupFlowTH: _asDouble(json['makeup_flow_t_h']),
      maxMakeupFlowTH: _asDouble(json['max_makeup_flow_t_h']) ?? 3.5,
      gasFlowM3H: _asDouble(json['gas_flow_m3_h']),
      specificGasM3PerGcal: _asDouble(json['specific_gas_m3_per_gcal']),
      electricPowerKw: _asDouble(json['electric_power_kw']),
      activeAlertsCount: _asInt(json['active_alerts_count']) ?? 0,
      activeIncidentsCount: _asInt(json['active_incidents_count']) ?? 0,
      devicesCount: _asInt(json['devices_count']) ?? 0,
      pressureUnit: (json['pressure_unit'] ?? 'kgf').toString(),
      tempDeviationWarnC: _asDouble(json['temp_deviation_warn_c']) ?? 3.0,
      targetEfficiencyPct: _asDouble(json['target_efficiency_pct']) ?? 90.0,
      measuredAt: _asDate(json['measured_at']),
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
      code: 'diurnal_cycle',
      title: 'Суточный ход (24 ч)',
      subtitle: 'Имитация суточного изменения наружной температуры и тепловой нагрузки',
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
      code: 'gas_leak_alarm',
      title: 'Загазованность и останов всех котлов',
      subtitle: 'Сигнал CH₄, закрытие клапана и прекращение выработки тепла',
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

  static String valveLabel(bool? open) => switch (open) {
    true => 'Открыт',
    false => 'Перекрыт',
    null => '—',
  };

  static String inputLabel(String? source) => switch (source) {
    'main' => 'Основной',
    'reserve_avr' => 'Резерв АВР',
    'diesel' => 'ДГУ',
    'off' => 'Отключён',
    _ => '—',
  };

  static String signedTemp(double? value) {
    if (value == null) return '—';
    final prefix = value > 0 ? '+' : '';
    return '$prefix${value.toStringAsFixed(1).replaceAll('.', ',')}°C';
  }

  /// Числовая конвертация давления из `кгс/см²` в выбранную единицу (`kgf | bar | mpa`).
  static double? convertPressure(double? kgf, {String unit = 'kgf'}) {
    if (kgf == null) return null;
    switch (unit) {
      case 'bar':
        return kgf * 0.980665;
      case 'mpa':
        return kgf * 0.0980665;
      case 'kgf':
      default:
        return kgf;
    }
  }

  /// Конвертирует давление из `кгс/см²` в выбранную единицу (`kgf | bar | mpa`).
  static String formatPressure(double? kgf, {String unit = 'kgf', bool includeUnit = true}) {
    final v = convertPressure(kgf, unit: unit);
    if (v == null) return '—';
    switch (unit) {
      case 'bar':
        return includeUnit ? '${numRu(v, decimals: 2)} бар' : numRu(v, decimals: 2);
      case 'mpa':
        return includeUnit ? '${numRu(v, decimals: 3)} МПа' : numRu(v, decimals: 3);
      case 'kgf':
      default:
        return includeUnit ? '${numRu(v, decimals: 2)} кгс/см²' : numRu(v, decimals: 2);
    }
  }

  static String pressureUnitLabel(String unit) {
    switch (unit) {
      case 'bar':
        return 'бар';
      case 'mpa':
        return 'МПа';
      case 'kgf':
      default:
        return 'кгс/см²';
    }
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
      case 'alarm':
        return isDark ? const Color(0xFFFF6938) : const Color(0xFFEA580C);
      case 'warning':
      case 'maintenance':
        return isDark ? const Color(0xFFFFD60A) : const Color(0xFFD97706);
      case 'standby':
        return isDark ? const Color(0xFF0A84FF) : const Color(0xFF007AFF);
      case 'offline':
        return const Color(0xFF8E8E93);
      default:
        return isDark ? const Color(0xFF30D158) : const Color(0xFF14B8A6);
    }
  }

  /// Форматирует длительность MTTA/MTTR в секундах (`45 с`, `4 мин 12 с`, `1 ч 18 мин`).
  static String durationRu(int? seconds) {
    if (seconds == null || seconds < 0) return '—';
    if (seconds < 60) return '$seconds с';
    final mins = seconds ~/ 60;
    final remSec = seconds % 60;
    if (mins < 60) {
      return remSec > 0 ? '$mins мин $remSec с' : '$mins мин';
    }
    final hours = mins ~/ 60;
    final remMin = mins % 60;
    return remMin > 0 ? '$hours ч $remMin мин' : '$hours ч';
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
            ev.eventCode == 'gas_valve_closed' ||
            ev.nodeKey == 'pipe_gas';
      case 'electrical_panel':
        return ev.eventCode == 'power_avr_reserve' ||
            ev.eventCode == 'telemetry_channel_offline' ||
            ev.nodeKey == 'electrical';
      case 'network_pump':
        return ev.eventCode == 'low_delta_p';
      default:
        return false;
    }
  }

  static int _severityRank(String sev) {
    switch (sev) {
      case 'critical':
        return 3;
      case 'alarm':
        return 2;
      case 'warning':
        return 1;
      default:
        return 0;
    }
  }

  /// Возвращает самое серьёзное активное событие для данного узла (critical > alarm > warning).
  static BoilerTelemetryEventModel? matchEventForUnit(
    UnitTelemetryModel unit,
    List<BoilerTelemetryEventModel> activeEvents,
  ) {
    BoilerTelemetryEventModel? best;
    for (final ev in activeEvents) {
      if (!eventMatchesUnit(ev, unit)) continue;
      if (best == null || _severityRank(ev.severity) > _severityRank(best.severity)) {
        best = ev;
      }
    }
    return best;
  }

  /// Итоговая серьёзность узла: `'critical'` (красный: critical/alarm), `'warning'` (янтарный) или `null`.
  static String? resolveUnitSeverity(
    UnitTelemetryModel unit,
    List<BoilerTelemetryEventModel> activeEvents,
  ) {
    if (unit.isFault) return 'critical';
    final ev = matchEventForUnit(unit, activeEvents);
    if (ev != null) {
      if (ev.severity == 'critical' || ev.severity == 'alarm') return 'critical';
      if (ev.severity == 'warning') return 'warning';
    }
    if (unit.isWarning) return 'warning';
    return null;
  }
}

// =============================================================================
// Фаза 3: Энергоэффективность и удельные расходы ресурсов на 1 Гкал
// =============================================================================

class BoilerEfficiencyBenchmarkModel {
  final int? boilerHouseId;
  final double normEfficiencyPct;
  final double normGasM3PerGcal;
  final double normElectricKwhPerGcal;
  final double normWaterM3PerGcal;
  final double gasLhvKcalM3;
  final double gasTariffRubM3;
  final double electricTariffRubKwh;
  final double waterTariffRubM3;
  final DateTime? updatedAt;

  const BoilerEfficiencyBenchmarkModel({
    this.boilerHouseId,
    this.normEfficiencyPct = 90.0,
    this.normGasM3PerGcal = 139.0,
    this.normElectricKwhPerGcal = 22.0,
    this.normWaterM3PerGcal = 0.6,
    this.gasLhvKcalM3 = 8000.0,
    this.gasTariffRubM3 = 7.5,
    this.electricTariffRubKwh = 6.8,
    this.waterTariffRubM3 = 45.0,
    this.updatedAt,
  });

  double get normGasKgcePerGcal => normGasM3PerGcal * (gasLhvKcalM3 / 7000.0);

  factory BoilerEfficiencyBenchmarkModel.fromJson(Map<String, dynamic> json) {
    return BoilerEfficiencyBenchmarkModel(
      boilerHouseId: _asInt(json['boiler_house_id']),
      normEfficiencyPct: _asDouble(json['norm_efficiency_pct']) ?? 90.0,
      normGasM3PerGcal: _asDouble(json['norm_gas_m3_per_gcal']) ?? 139.0,
      normElectricKwhPerGcal: _asDouble(json['norm_electric_kwh_per_gcal']) ?? 22.0,
      normWaterM3PerGcal: _asDouble(json['norm_water_m3_per_gcal']) ?? 0.6,
      gasLhvKcalM3: _asDouble(json['gas_lhv_kcal_m3']) ?? 8000.0,
      gasTariffRubM3: _asDouble(json['gas_tariff_rub_m3']) ?? 7.5,
      electricTariffRubKwh: _asDouble(json['electric_tariff_rub_kwh']) ?? 6.8,
      waterTariffRubM3: _asDouble(json['water_tariff_rub_m3']) ?? 45.0,
      updatedAt: _asDate(json['updated_at']),
    );
  }

  Map<String, dynamic> toUpdateJson() => {
        'norm_efficiency_pct': normEfficiencyPct,
        'norm_gas_m3_per_gcal': normGasM3PerGcal,
        'norm_electric_kwh_per_gcal': normElectricKwhPerGcal,
        'norm_water_m3_per_gcal': normWaterM3PerGcal,
        'gas_lhv_kcal_m3': gasLhvKcalM3,
        'gas_tariff_rub_m3': gasTariffRubM3,
        'electric_tariff_rub_kwh': electricTariffRubKwh,
        'water_tariff_rub_m3': waterTariffRubM3,
      };
}

class EfficiencyDailyPointModel {
  final String date;
  final double heatGcal;
  final double gasM3;
  final double electricKwh;
  final double waterM3;
  final double? efficiencyPct;
  final double? specificGasM3Gcal;
  final double? specificGasKgceGcal;
  final double? specificElectricKwhGcal;
  final double? specificWaterM3Gcal;
  final double? overrunRub;
  final int samplesCount;
  final double coveredHours;

  const EfficiencyDailyPointModel({
    required this.date,
    this.heatGcal = 0,
    this.gasM3 = 0,
    this.electricKwh = 0,
    this.waterM3 = 0,
    this.efficiencyPct,
    this.specificGasM3Gcal,
    this.specificGasKgceGcal,
    this.specificElectricKwhGcal,
    this.specificWaterM3Gcal,
    this.overrunRub,
    this.samplesCount = 0,
    this.coveredHours = 0,
  });

  factory EfficiencyDailyPointModel.fromJson(Map<String, dynamic> json) {
    return EfficiencyDailyPointModel(
      date: (json['date'] ?? '').toString(),
      heatGcal: _asDouble(json['heat_gcal']) ?? 0,
      gasM3: _asDouble(json['gas_m3']) ?? 0,
      electricKwh: _asDouble(json['electric_kwh']) ?? 0,
      waterM3: _asDouble(json['water_m3']) ?? 0,
      efficiencyPct: _asDouble(json['efficiency_pct']),
      specificGasM3Gcal: _asDouble(json['specific_gas_m3_gcal']),
      specificGasKgceGcal: _asDouble(json['specific_gas_kgce_gcal']),
      specificElectricKwhGcal: _asDouble(json['specific_electric_kwh_gcal']),
      specificWaterM3Gcal: _asDouble(json['specific_water_m3_gcal']),
      overrunRub: _asDouble(json['overrun_rub']),
      samplesCount: _asInt(json['samples_count']) ?? 0,
      coveredHours: _asDouble(json['covered_hours']) ?? 0,
    );
  }
}

class BoilerEfficiencyReportModel {
  final int boilerHouseId;
  final String boilerHouseAddress;
  final String period;
  final DateTime dateFrom;
  final DateTime dateTo;
  final bool hasData;
  final String sourceMode;
  final int samplesCount;
  final double coveredHours;

  final double totalHeatGcal;
  final double totalGasM3;
  final double totalElectricKwh;
  final double totalWaterM3;

  final double? efficiencyPct;
  final double? specificGasM3PerGcal;
  final double? specificGasKgcePerGcal;
  final double? specificElectricKwhPerGcal;
  final double? specificWaterM3PerGcal;

  final double? efficiencyDeltaPct;
  final double? gasDeltaM3PerGcal;
  final double? electricDeltaKwhPerGcal;
  final double? waterDeltaM3PerGcal;

  final double gasCostRub;
  final double electricCostRub;
  final double waterCostRub;
  final double totalCostRub;
  final double? gasOverrunRub;
  final double? electricOverrunRub;
  final double? waterOverrunRub;
  final double? totalOverrunRub;

  final BoilerEfficiencyBenchmarkModel benchmark;
  final List<EfficiencyDailyPointModel> dailySeries;

  const BoilerEfficiencyReportModel({
    required this.boilerHouseId,
    this.boilerHouseAddress = '',
    this.period = '7d',
    required this.dateFrom,
    required this.dateTo,
    this.hasData = false,
    this.sourceMode = 'real',
    this.samplesCount = 0,
    this.coveredHours = 0,
    this.totalHeatGcal = 0,
    this.totalGasM3 = 0,
    this.totalElectricKwh = 0,
    this.totalWaterM3 = 0,
    this.efficiencyPct,
    this.specificGasM3PerGcal,
    this.specificGasKgcePerGcal,
    this.specificElectricKwhPerGcal,
    this.specificWaterM3PerGcal,
    this.efficiencyDeltaPct,
    this.gasDeltaM3PerGcal,
    this.electricDeltaKwhPerGcal,
    this.waterDeltaM3PerGcal,
    this.gasCostRub = 0,
    this.electricCostRub = 0,
    this.waterCostRub = 0,
    this.totalCostRub = 0,
    this.gasOverrunRub,
    this.electricOverrunRub,
    this.waterOverrunRub,
    this.totalOverrunRub,
    this.benchmark = const BoilerEfficiencyBenchmarkModel(),
    this.dailySeries = const [],
  });

  factory BoilerEfficiencyReportModel.fromJson(Map<String, dynamic> json) {
    final seriesRaw = json['daily_series'] as List<dynamic>? ?? const [];
    return BoilerEfficiencyReportModel(
      boilerHouseId: _asInt(json['boiler_house_id']) ?? 0,
      boilerHouseAddress: (json['boiler_house_address'] ?? '').toString(),
      period: (json['period'] ?? '7d').toString(),
      dateFrom: _asDate(json['date_from']) ?? DateTime.now(),
      dateTo: _asDate(json['date_to']) ?? DateTime.now(),
      hasData: json['has_data'] == true,
      sourceMode: (json['source_mode'] ?? 'real').toString(),
      samplesCount: _asInt(json['samples_count']) ?? 0,
      coveredHours: _asDouble(json['covered_hours']) ?? 0,
      totalHeatGcal: _asDouble(json['total_heat_gcal']) ?? 0,
      totalGasM3: _asDouble(json['total_gas_m3']) ?? 0,
      totalElectricKwh: _asDouble(json['total_electric_kwh']) ?? 0,
      totalWaterM3: _asDouble(json['total_water_m3']) ?? 0,
      efficiencyPct: _asDouble(json['efficiency_pct']),
      specificGasM3PerGcal: _asDouble(json['specific_gas_m3_per_gcal']),
      specificGasKgcePerGcal: _asDouble(json['specific_gas_kgce_per_gcal']),
      specificElectricKwhPerGcal: _asDouble(json['specific_electric_kwh_per_gcal']),
      specificWaterM3PerGcal: _asDouble(json['specific_water_m3_per_gcal']),
      efficiencyDeltaPct: _asDouble(json['efficiency_delta_pct']),
      gasDeltaM3PerGcal: _asDouble(json['gas_delta_m3_per_gcal']),
      electricDeltaKwhPerGcal: _asDouble(json['electric_delta_kwh_per_gcal']),
      waterDeltaM3PerGcal: _asDouble(json['water_delta_m3_per_gcal']),
      gasCostRub: _asDouble(json['gas_cost_rub']) ?? 0,
      electricCostRub: _asDouble(json['electric_cost_rub']) ?? 0,
      waterCostRub: _asDouble(json['water_cost_rub']) ?? 0,
      totalCostRub: _asDouble(json['total_cost_rub']) ?? 0,
      gasOverrunRub: _asDouble(json['gas_overrun_rub']),
      electricOverrunRub: _asDouble(json['electric_overrun_rub']),
      waterOverrunRub: _asDouble(json['water_overrun_rub']),
      totalOverrunRub: _asDouble(json['total_overrun_rub']),
      benchmark: json['benchmark'] is Map
          ? BoilerEfficiencyBenchmarkModel.fromJson(
              Map<String, dynamic>.from(json['benchmark'] as Map),
            )
          : const BoilerEfficiencyBenchmarkModel(),
      dailySeries: seriesRaw
          .whereType<Map<String, dynamic>>()
          .map(EfficiencyDailyPointModel.fromJson)
          .toList(),
    );
  }
}

class BoilerEfficiencySummaryItemModel {
  final int boilerHouseId;
  final String address;
  final String? siteNumber;
  final bool hasData;
  final double coveredHours;
  final double totalHeatGcal;
  final double? efficiencyPct;
  final double normEfficiencyPct;
  final double? specificGasM3PerGcal;
  final double? specificGasKgcePerGcal;
  final double normGasM3PerGcal;
  final double? specificElectricKwhPerGcal;
  final double normElectricKwhPerGcal;
  final double? specificWaterM3PerGcal;
  final double normWaterM3PerGcal;
  final double? totalOverrunRub;
  final String status;

  const BoilerEfficiencySummaryItemModel({
    required this.boilerHouseId,
    required this.address,
    this.siteNumber,
    this.hasData = false,
    this.coveredHours = 0,
    this.totalHeatGcal = 0,
    this.efficiencyPct,
    this.normEfficiencyPct = 90.0,
    this.specificGasM3PerGcal,
    this.specificGasKgcePerGcal,
    this.normGasM3PerGcal = 139.0,
    this.specificElectricKwhPerGcal,
    this.normElectricKwhPerGcal = 22.0,
    this.specificWaterM3PerGcal,
    this.normWaterM3PerGcal = 0.6,
    this.totalOverrunRub,
    this.status = 'no_data',
  });

  factory BoilerEfficiencySummaryItemModel.fromJson(Map<String, dynamic> json) {
    return BoilerEfficiencySummaryItemModel(
      boilerHouseId: _asInt(json['boiler_house_id']) ?? 0,
      address: (json['address'] ?? '').toString(),
      siteNumber: json['site_number']?.toString(),
      hasData: json['has_data'] == true,
      coveredHours: _asDouble(json['covered_hours']) ?? 0,
      totalHeatGcal: _asDouble(json['total_heat_gcal']) ?? 0,
      efficiencyPct: _asDouble(json['efficiency_pct']),
      normEfficiencyPct: _asDouble(json['norm_efficiency_pct']) ?? 90.0,
      specificGasM3PerGcal: _asDouble(json['specific_gas_m3_per_gcal']),
      specificGasKgcePerGcal: _asDouble(json['specific_gas_kgce_per_gcal']),
      normGasM3PerGcal: _asDouble(json['norm_gas_m3_per_gcal']) ?? 139.0,
      specificElectricKwhPerGcal: _asDouble(json['specific_electric_kwh_per_gcal']),
      normElectricKwhPerGcal: _asDouble(json['norm_electric_kwh_per_gcal']) ?? 22.0,
      specificWaterM3PerGcal: _asDouble(json['specific_water_m3_per_gcal']),
      normWaterM3PerGcal: _asDouble(json['norm_water_m3_per_gcal']) ?? 0.6,
      totalOverrunRub: _asDouble(json['total_overrun_rub']),
      status: (json['status'] ?? 'no_data').toString(),
    );
  }
}

// =============================================================================
// Фаза 4: Регламентное обслуживание ТО/ППР по моточасам и поверки КИПиА
// =============================================================================

class MaintenanceTaskModel {
  final int id;
  final int boilerHouseId;
  final int? equipmentUnitId;
  final String? equipmentUnitName;
  final int? componentId;
  final String? componentSlotName;
  final String taskType; // to_hours | to_calendar | verification | seasonal_prep
  final String title;
  final int? intervalHours;
  final int? intervalDays;
  final int? dueAtHours;
  final DateTime? dueAtDate;
  final int? currentOperatingHours;
  final int? hoursRemaining;
  final int? daysRemaining;
  final double? progressPct;
  final String status; // scheduled | due_soon | overdue | completed
  final DateTime? completedAt;
  final int? changeLogId;
  final String? notes;
  final DateTime createdAt;

  const MaintenanceTaskModel({
    required this.id,
    required this.boilerHouseId,
    this.equipmentUnitId,
    this.equipmentUnitName,
    this.componentId,
    this.componentSlotName,
    required this.taskType,
    required this.title,
    this.intervalHours,
    this.intervalDays,
    this.dueAtHours,
    this.dueAtDate,
    this.currentOperatingHours,
    this.hoursRemaining,
    this.daysRemaining,
    this.progressPct,
    this.status = 'scheduled',
    this.completedAt,
    this.changeLogId,
    this.notes,
    required this.createdAt,
  });

  String get taskTypeLabel {
    switch (taskType) {
      case 'to_hours':
        return 'ТО по моточасам';
      case 'to_calendar':
        return 'Календарное ТО';
      case 'verification':
        return 'Поверка КИПиА';
      case 'seasonal_prep':
        return 'Подготовка к сезону';
      default:
        return taskType;
    }
  }

  String get statusLabel {
    switch (status) {
      case 'overdue':
        return 'Просрочено';
      case 'due_soon':
        return 'Скоро срок';
      case 'completed':
        return 'Выполнено';
      default:
        return 'В графике';
    }
  }

  factory MaintenanceTaskModel.fromJson(Map<String, dynamic> json) {
    return MaintenanceTaskModel(
      id: _asInt(json['id']) ?? 0,
      boilerHouseId: _asInt(json['boiler_house_id']) ?? 0,
      equipmentUnitId: _asInt(json['equipment_unit_id']),
      equipmentUnitName: json['equipment_unit_name']?.toString(),
      componentId: _asInt(json['component_id']),
      componentSlotName: json['component_slot_name']?.toString(),
      taskType: (json['task_type'] ?? 'to_hours').toString(),
      title: (json['title'] ?? '').toString(),
      intervalHours: _asInt(json['interval_hours']),
      intervalDays: _asInt(json['interval_days']),
      dueAtHours: _asInt(json['due_at_hours']),
      dueAtDate: _asDate(json['due_at_date']),
      currentOperatingHours: _asInt(json['current_operating_hours']),
      hoursRemaining: _asInt(json['hours_remaining']),
      daysRemaining: _asInt(json['days_remaining']),
      progressPct: _asDouble(json['progress_pct']),
      status: (json['status'] ?? 'scheduled').toString(),
      completedAt: _asDate(json['completed_at']),
      changeLogId: _asInt(json['change_log_id']),
      notes: json['notes']?.toString(),
      createdAt: _asDate(json['created_at']) ?? DateTime.now(),
    );
  }
}

class MaintenanceUnitProgressModel {
  final int unitId;
  final String unitName;
  final String unitType;
  final int? boilerNumber;
  final String status;
  final int operatingHours;
  final int? nextTaskId;
  final String? nextTaskTitle;
  final int? nextDueHours;
  final int? hoursRemaining;
  final double progressPct;
  final String healthStatus;
  final DateTime? lastMaintenanceAt;

  const MaintenanceUnitProgressModel({
    required this.unitId,
    required this.unitName,
    required this.unitType,
    this.boilerNumber,
    this.status = 'active',
    this.operatingHours = 0,
    this.nextTaskId,
    this.nextTaskTitle,
    this.nextDueHours,
    this.hoursRemaining,
    this.progressPct = 0.0,
    this.healthStatus = 'scheduled',
    this.lastMaintenanceAt,
  });

  factory MaintenanceUnitProgressModel.fromJson(Map<String, dynamic> json) {
    return MaintenanceUnitProgressModel(
      unitId: _asInt(json['unit_id']) ?? 0,
      unitName: (json['unit_name'] ?? '').toString(),
      unitType: (json['unit_type'] ?? 'boiler').toString(),
      boilerNumber: _asInt(json['boiler_number']),
      status: (json['status'] ?? 'active').toString(),
      operatingHours: _asInt(json['operating_hours']) ?? 0,
      nextTaskId: _asInt(json['next_task_id']),
      nextTaskTitle: json['next_task_title']?.toString(),
      nextDueHours: _asInt(json['next_due_hours']),
      hoursRemaining: _asInt(json['hours_remaining']),
      progressPct: _asDouble(json['progress_pct']) ?? 0.0,
      healthStatus: (json['health_status'] ?? 'scheduled').toString(),
      lastMaintenanceAt: _asDate(json['last_maintenance_at']),
    );
  }
}

class VerificationDueModel {
  final int componentId;
  final int boilerHouseId;
  final int? equipmentUnitId;
  final String? equipmentUnitName;
  final String slotName;
  final String category;
  final String? model;
  final String? serialNumber;
  final DateTime nextVerificationAt;
  final int daysLeft;
  final bool isOverdue;

  const VerificationDueModel({
    required this.componentId,
    required this.boilerHouseId,
    this.equipmentUnitId,
    this.equipmentUnitName,
    required this.slotName,
    required this.category,
    this.model,
    this.serialNumber,
    required this.nextVerificationAt,
    required this.daysLeft,
    required this.isOverdue,
  });

  factory VerificationDueModel.fromJson(Map<String, dynamic> json) {
    return VerificationDueModel(
      componentId: _asInt(json['component_id']) ?? 0,
      boilerHouseId: _asInt(json['boiler_house_id']) ?? 0,
      equipmentUnitId: _asInt(json['equipment_unit_id']),
      equipmentUnitName: json['equipment_unit_name']?.toString(),
      slotName: (json['slot_name'] ?? '').toString(),
      category: (json['category'] ?? 'other').toString(),
      model: json['model']?.toString(),
      serialNumber: json['serial_number']?.toString(),
      nextVerificationAt: _asDate(json['next_verification_at']) ?? DateTime.now(),
      daysLeft: _asInt(json['days_left']) ?? 0,
      isOverdue: json['is_overdue'] == true,
    );
  }
}

class MaintenanceHistoryItemModel {
  final int id;
  final String eventType;
  final String? equipmentUnitName;
  final String? componentSlotName;
  final String? notes;
  final String? performedByName;
  final DateTime performedAt;

  const MaintenanceHistoryItemModel({
    required this.id,
    required this.eventType,
    this.equipmentUnitName,
    this.componentSlotName,
    this.notes,
    this.performedByName,
    required this.performedAt,
  });

  factory MaintenanceHistoryItemModel.fromJson(Map<String, dynamic> json) {
    return MaintenanceHistoryItemModel(
      id: _asInt(json['id']) ?? 0,
      eventType: (json['event_type'] ?? 'maintenance').toString(),
      equipmentUnitName: json['equipment_unit_name']?.toString(),
      componentSlotName: json['component_slot_name']?.toString(),
      notes: json['notes']?.toString(),
      performedByName: json['performed_by_name']?.toString(),
      performedAt: _asDate(json['performed_at']) ?? DateTime.now(),
    );
  }
}

class BoilerHouseMaintenanceOverviewModel {
  final int boilerHouseId;
  final int overdueCount;
  final int dueSoonCount;
  final int scheduledCount;
  final int completedCount;
  final int verificationsOverdueCount;
  final int verificationsDue30dCount;
  final List<MaintenanceTaskModel> tasks;
  final List<MaintenanceUnitProgressModel> unitProgress;
  final List<VerificationDueModel> verificationsDue;
  final List<MaintenanceHistoryItemModel> recentHistory;

  const BoilerHouseMaintenanceOverviewModel({
    required this.boilerHouseId,
    this.overdueCount = 0,
    this.dueSoonCount = 0,
    this.scheduledCount = 0,
    this.completedCount = 0,
    this.verificationsOverdueCount = 0,
    this.verificationsDue30dCount = 0,
    this.tasks = const [],
    this.unitProgress = const [],
    this.verificationsDue = const [],
    this.recentHistory = const [],
  });

  factory BoilerHouseMaintenanceOverviewModel.fromJson(Map<String, dynamic> json) {
    final tasksRaw = json['tasks'] as List<dynamic>? ?? const [];
    final progRaw = json['unit_progress'] as List<dynamic>? ?? const [];
    final verifRaw = json['verifications_due'] as List<dynamic>? ?? const [];
    final histRaw = json['recent_history'] as List<dynamic>? ?? const [];
    return BoilerHouseMaintenanceOverviewModel(
      boilerHouseId: _asInt(json['boiler_house_id']) ?? 0,
      overdueCount: _asInt(json['overdue_count']) ?? 0,
      dueSoonCount: _asInt(json['due_soon_count']) ?? 0,
      scheduledCount: _asInt(json['scheduled_count']) ?? 0,
      completedCount: _asInt(json['completed_count']) ?? 0,
      verificationsOverdueCount: _asInt(json['verifications_overdue_count']) ?? 0,
      verificationsDue30dCount: _asInt(json['verifications_due_30d_count']) ?? 0,
      tasks: tasksRaw
          .whereType<Map<String, dynamic>>()
          .map(MaintenanceTaskModel.fromJson)
          .toList(),
      unitProgress: progRaw
          .whereType<Map<String, dynamic>>()
          .map(MaintenanceUnitProgressModel.fromJson)
          .toList(),
      verificationsDue: verifRaw
          .whereType<Map<String, dynamic>>()
          .map(VerificationDueModel.fromJson)
          .toList(),
      recentHistory: histRaw
          .whereType<Map<String, dynamic>>()
          .map(MaintenanceHistoryItemModel.fromJson)
          .toList(),
    );
  }
}

// =============================================================================
// Фаза 5: 5-шаговый замкнутый контур «Обращения жителей (Заявки) ↔ Телеметрия»
// =============================================================================

class IncidentTelemetryVerificationModel {
  final String? updatedAt;
  final int id;
  final int incidentId;
  final int? boilerHouseId;
  final String? boilerHouseAddress;
  final int? pipeSegmentId;
  final int? networkNodeId;
  final int analysisWindowMinutes;
  final DateTime? checkedFromAt;
  final DateTime? checkedToAt;
  final String verdict; // confirmed | not_confirmed | insufficient_data
  final String? verdictSummary;
  final Map<String, dynamic> telemetryEvidence;
  final List<int> matchedEventIds;
  final String? disclaimerText;
  final String? draftResidentReply;
  final String? dispatchDecision;
  final String dispatchJustification;
  final DateTime? firstResponseAt;
  final int? responseSlaMinutes;
  final int? resolutionSlaMinutes;
  final int recoveryCheckAfterMinutes;
  final DateTime? recoveryDueAt;
  final String recoveryStatus; // not_started | pending | verified | relapse | insufficient_data
  final DateTime? recoveryCheckedAt;
  final Map<String, dynamic> recoveryEvidence;
  final DateTime? relapseNotifiedAt;

  const IncidentTelemetryVerificationModel({
    this.updatedAt,
    required this.id,
    required this.incidentId,
    this.boilerHouseId,
    this.boilerHouseAddress,
    this.pipeSegmentId,
    this.networkNodeId,
    this.analysisWindowMinutes = 120,
    this.checkedFromAt,
    this.checkedToAt,
    this.verdict = 'insufficient_data',
    this.verdictSummary,
    this.telemetryEvidence = const {},
    this.matchedEventIds = const [],
    this.disclaimerText,
    this.draftResidentReply,
    this.dispatchDecision,
    this.dispatchJustification = 'pending',
    this.firstResponseAt,
    this.responseSlaMinutes,
    this.resolutionSlaMinutes,
    this.recoveryCheckAfterMinutes = 45,
    this.recoveryDueAt,
    this.recoveryStatus = 'not_started',
    this.recoveryCheckedAt,
    this.recoveryEvidence = const {},
    this.relapseNotifiedAt,
  });

  bool get isTraining => telemetryEvidence['include_simulator'] == true;

  String? get residentReplyForUse =>
      isTraining || (draftResidentReply?.trim().isEmpty ?? true)
          ? null
          : draftResidentReply;

  String get verdictLabel {
    switch (verdict) {
      case 'confirmed':
        return 'Подтверждено данными';
      case 'not_confirmed':
        return 'Не подтверждено';
      default:
        return 'Недостаточно данных';
    }
  }

  String get recoveryLabel {
    switch (recoveryStatus) {
      case 'pending':
        return 'Ожидает пост-контроля';
      case 'verified':
        return 'Восстановление подтверждено';
      case 'relapse':
        return 'Повторное отклонение (рецидив)!';
      case 'insufficient_data':
        return 'Пост-контроль: нет данных';
      default:
        return 'Контроль после закрытия';
    }
  }

  factory IncidentTelemetryVerificationModel.fromJson(Map<String, dynamic> json) {
    final evIdsRaw = json['matched_event_ids'] as List<dynamic>? ?? const [];
    return IncidentTelemetryVerificationModel(
      updatedAt: json['updated_at']?.toString(),
      id: _asInt(json['id']) ?? 0,
      incidentId: _asInt(json['incident_id']) ?? 0,
      boilerHouseId: _asInt(json['boiler_house_id']),
      boilerHouseAddress: json['boiler_house_address']?.toString(),
      pipeSegmentId: _asInt(json['pipe_segment_id']),
      networkNodeId: _asInt(json['network_node_id']),
      analysisWindowMinutes: _asInt(json['analysis_window_minutes']) ?? 120,
      checkedFromAt: _asDate(json['checked_from_at']),
      checkedToAt: _asDate(json['checked_to_at']),
      verdict: (json['verdict'] ?? 'insufficient_data').toString(),
      verdictSummary: json['verdict_summary']?.toString(),
      telemetryEvidence: json['telemetry_evidence_json'] is Map
          ? Map<String, dynamic>.from(json['telemetry_evidence_json'] as Map)
          : const {},
      matchedEventIds: evIdsRaw.map(_asInt).whereType<int>().toList(),
      disclaimerText: json['disclaimer_text']?.toString(),
      draftResidentReply: json['draft_resident_reply']?.toString(),
      dispatchDecision: json['dispatch_decision']?.toString(),
      dispatchJustification: (json['dispatch_justification'] ?? 'pending').toString(),
      firstResponseAt: _asDate(json['first_response_at']),
      responseSlaMinutes: _asInt(json['response_sla_minutes']),
      resolutionSlaMinutes: _asInt(json['resolution_sla_minutes']),
      recoveryCheckAfterMinutes: _asInt(json['recovery_check_after_minutes']) ?? 45,
      recoveryDueAt: _asDate(json['recovery_due_at']),
      recoveryStatus: (json['recovery_status'] ?? 'not_started').toString(),
      recoveryCheckedAt: _asDate(json['recovery_checked_at']),
      recoveryEvidence: json['recovery_evidence_json'] is Map
          ? Map<String, dynamic>.from(json['recovery_evidence_json'] as Map)
          : const {},
      relapseNotifiedAt: _asDate(json['relapse_notified_at']),
    );
  }
}

class AppealVerificationItemModel {
  final int incidentId;
  final String title;
  final String? description;
  final String status;
  final String? severity;
  final DateTime createdAt;
  final DateTime? resolvedAt;
  final bool isGisAppeal;
  final String? gisAppealNumber;
  final String? gisAppealStatus;
  final String? gisAddress;
  final String? gisPremisesNumber;
  final String? gisAnswerText;
  final List<String> houseAddresses;
  final IncidentTelemetryVerificationModel? verification;

  bool get isGisWithdrawn => isGisAppeal && isWithdrawnGisStatus(gisAppealStatus);
  String get effectiveStatus => isGisWithdrawn ? 'closed' : status;

  const AppealVerificationItemModel({
    required this.incidentId,
    required this.title,
    this.description,
    required this.status,
    this.severity,
    required this.createdAt,
    this.resolvedAt,
    this.isGisAppeal = false,
    this.gisAppealNumber,
    this.gisAppealStatus,
    this.gisAddress,
    this.gisPremisesNumber,
    this.gisAnswerText,
    this.houseAddresses = const [],
    this.verification,
  });

  factory AppealVerificationItemModel.fromJson(Map<String, dynamic> json) {
    final housesRaw = json['house_addresses'] as List<dynamic>? ?? const [];
    return AppealVerificationItemModel(
      incidentId: _asInt(json['incident_id']) ?? 0,
      title: (json['title'] ?? '').toString(),
      description: json['description']?.toString(),
      status: (json['status'] ?? 'open').toString(),
      severity: json['severity']?.toString(),
      createdAt: _asDate(json['created_at']) ?? DateTime.now(),
      resolvedAt: _asDate(json['resolved_at']),
      isGisAppeal: json['is_gis_appeal'] == true,
      gisAppealNumber: json['gis_appeal_number']?.toString(),
      gisAppealStatus: json['gis_appeal_status']?.toString(),
      gisAddress: json['gis_address']?.toString(),
      gisPremisesNumber: json['gis_premises_number']?.toString(),
      gisAnswerText: json['gis_answer_text']?.toString(),
      houseAddresses: housesRaw.map((e) => e.toString()).toList(),
      verification: json['verification'] is Map
          ? IncidentTelemetryVerificationModel.fromJson(
              Map<String, dynamic>.from(json['verification'] as Map),
            )
          : null,
    );
  }
}

class BoilerHouseAppealsModel {
  final int boilerHouseId;
  final int total;
  final int confirmedCount;
  final int notConfirmedCount;
  final int insufficientCount;
  final int inProgressCount;
  final int resolvedCount;
  final int verifiedRecoveryCount;
  final int relapseCount;
  final int? avgResponseSlaMinutes;
  final int? avgResolutionSlaMinutes;
  final List<AppealVerificationItemModel> items;

  const BoilerHouseAppealsModel({
    required this.boilerHouseId,
    this.total = 0,
    this.confirmedCount = 0,
    this.notConfirmedCount = 0,
    this.insufficientCount = 0,
    this.inProgressCount = 0,
    this.resolvedCount = 0,
    this.verifiedRecoveryCount = 0,
    this.relapseCount = 0,
    this.avgResponseSlaMinutes,
    this.avgResolutionSlaMinutes,
    this.items = const [],
  });

  factory BoilerHouseAppealsModel.fromJson(Map<String, dynamic> json) {
    final itemsRaw = json['items'] as List<dynamic>? ?? const [];
    return BoilerHouseAppealsModel(
      boilerHouseId: _asInt(json['boiler_house_id']) ?? 0,
      total: _asInt(json['total']) ?? 0,
      confirmedCount: _asInt(json['confirmed_count']) ?? 0,
      notConfirmedCount: _asInt(json['not_confirmed_count']) ?? 0,
      insufficientCount: _asInt(json['insufficient_count']) ?? 0,
      inProgressCount: _asInt(json['in_progress_count']) ?? 0,
      resolvedCount: _asInt(json['resolved_count']) ?? 0,
      verifiedRecoveryCount: _asInt(json['verified_recovery_count']) ?? 0,
      relapseCount: _asInt(json['relapse_count']) ?? 0,
      avgResponseSlaMinutes: _asInt(json['avg_response_sla_minutes']),
      avgResolutionSlaMinutes: _asInt(json['avg_resolution_sla_minutes']),
      items: itemsRaw
          .whereType<Map<String, dynamic>>()
          .map(AppealVerificationItemModel.fromJson)
          .toList(),
    );
  }
}

// =============================================================================
// Фаза 6: Дооснащение (4 этапа), Качество данных (Data Quality) и Пилотные KPI
// =============================================================================

class CommissioningPointModel {
  final String key;
  final String group;
  final String label;
  final String status; // missing | planned | installed | verified
  final String? sensorModel;
  final String? installedAt;
  final String? note;

  const CommissioningPointModel({
    required this.key,
    required this.group,
    required this.label,
    this.status = 'missing',
    this.sensorModel,
    this.installedAt,
    this.note,
  });

  CommissioningPointModel copyWith({String? status, String? sensorModel}) {
    return CommissioningPointModel(
      key: key,
      group: group,
      label: label,
      status: status ?? this.status,
      sensorModel: sensorModel ?? this.sensorModel,
      installedAt: installedAt,
      note: note,
    );
  }

  factory CommissioningPointModel.fromJson(Map<String, dynamic> json) {
    return CommissioningPointModel(
      key: (json['key'] ?? '').toString(),
      group: (json['group'] ?? '').toString(),
      label: (json['label'] ?? '').toString(),
      status: (json['status'] ?? 'missing').toString(),
      sensorModel: json['sensor_model']?.toString(),
      installedAt: json['installed_at']?.toString(),
      note: json['note']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'key': key,
        'group': group,
        'label': label,
        'status': status,
        if (sensorModel != null) 'sensor_model': sensorModel,
        if (installedAt != null) 'installed_at': installedAt,
        if (note != null) 'note': note,
      };
}

class BoilerTelemetryCommissioningModel {
  final String? updatedAt;
  final int boilerHouseId;
  final String boilerHouseAddress;
  final int currentStage;
  final String stageCode;
  final String stageLabel;
  final double readinessPct;
  final int installedPointsCount;
  final int verifiedPointsCount;
  final int totalPointsCount;
  final List<CommissioningPointModel> points;
  final String? hardwareSpecNotes;
  final DateTime? verifiedAt;

  const BoilerTelemetryCommissioningModel({
    this.updatedAt,
    required this.boilerHouseId,
    this.boilerHouseAddress = '',
    this.currentStage = 1,
    this.stageCode = 'survey',
    this.stageLabel = '01. Обследование котельной',
    this.readinessPct = 0.0,
    this.installedPointsCount = 0,
    this.verifiedPointsCount = 0,
    this.totalPointsCount = 0,
    this.points = const [],
    this.hardwareSpecNotes,
    this.verifiedAt,
  });

  factory BoilerTelemetryCommissioningModel.fromJson(Map<String, dynamic> json) {
    final pts = json['points'] as List<dynamic>? ?? const [];
    return BoilerTelemetryCommissioningModel(
      updatedAt: json['updated_at']?.toString(),
      boilerHouseId: _asInt(json['boiler_house_id']) ?? 0,
      boilerHouseAddress: (json['boiler_house_address'] ?? '').toString(),
      currentStage: _asInt(json['current_stage']) ?? 1,
      stageCode: (json['stage_code'] ?? 'survey').toString(),
      stageLabel: (json['stage_label'] ?? '').toString(),
      readinessPct: _asDouble(json['readiness_pct']) ?? 0.0,
      installedPointsCount: _asInt(json['installed_points_count']) ?? 0,
      verifiedPointsCount: _asInt(json['verified_points_count']) ?? 0,
      totalPointsCount: _asInt(json['total_points_count']) ?? 0,
      points: pts
          .whereType<Map<String, dynamic>>()
          .map(CommissioningPointModel.fromJson)
          .toList(),
      hardwareSpecNotes: json['hardware_spec_notes']?.toString(),
      verifiedAt: _asDate(json['verified_at']),
    );
  }
}

class DataQualityIssueModel {
  final String code;
  final String severity;
  final String? channel;
  final String message;
  final String recommendation;

  const DataQualityIssueModel({
    required this.code,
    required this.severity,
    this.channel,
    required this.message,
    required this.recommendation,
  });

  factory DataQualityIssueModel.fromJson(Map<String, dynamic> json) {
    return DataQualityIssueModel(
      code: (json['code'] ?? '').toString(),
      severity: (json['severity'] ?? 'warning').toString(),
      channel: json['channel']?.toString(),
      message: (json['message'] ?? '').toString(),
      recommendation: (json['recommendation'] ?? '').toString(),
    );
  }
}

class TelemetryDataQualityModel {
  final int boilerHouseId;
  final String boilerHouseAddress;
  final int score;
  final String grade; // excellent | good | degraded | no_data
  final int samples24h;
  final double packetsUptimePct;
  final int? lastPacketAgeSeconds;
  final List<String> flatlineChannels;
  final bool flowImbalanceDetected;
  final double? maxFlowImbalanceTH;
  final bool efficiencyAnomalyDetected;
  final double? maxEfficiencyPct;
  final List<DataQualityIssueModel> issues;
  final Map<String, dynamic> gatewayConfigs;

  const TelemetryDataQualityModel({
    required this.boilerHouseId,
    this.boilerHouseAddress = '',
    this.score = 0,
    this.grade = 'no_data',
    this.samples24h = 0,
    this.packetsUptimePct = 0.0,
    this.lastPacketAgeSeconds,
    this.flatlineChannels = const [],
    this.flowImbalanceDetected = false,
    this.maxFlowImbalanceTH,
    this.efficiencyAnomalyDetected = false,
    this.maxEfficiencyPct,
    this.issues = const [],
    this.gatewayConfigs = const {},
  });

  factory TelemetryDataQualityModel.fromJson(Map<String, dynamic> json) {
    final flatRaw = json['flatline_channels'] as List<dynamic>? ?? const [];
    final issRaw = json['issues'] as List<dynamic>? ?? const [];
    return TelemetryDataQualityModel(
      boilerHouseId: _asInt(json['boiler_house_id']) ?? 0,
      boilerHouseAddress: (json['boiler_house_address'] ?? '').toString(),
      score: _asInt(json['score']) ?? 0,
      grade: (json['grade'] ?? 'no_data').toString(),
      samples24h: _asInt(json['samples_24h']) ?? 0,
      packetsUptimePct: _asDouble(json['packets_uptime_pct']) ?? 0.0,
      lastPacketAgeSeconds: _asInt(json['last_packet_age_seconds']),
      flatlineChannels: flatRaw.map((e) => e.toString()).toList(),
      flowImbalanceDetected: json['flow_imbalance_detected'] == true,
      maxFlowImbalanceTH: _asDouble(json['max_flow_imbalance_t_h']),
      efficiencyAnomalyDetected: json['efficiency_anomaly_detected'] == true,
      maxEfficiencyPct: _asDouble(json['max_efficiency_pct']),
      issues: issRaw
          .whereType<Map<String, dynamic>>()
          .map(DataQualityIssueModel.fromJson)
          .toList(),
      gatewayConfigs: json['gateway_configs'] is Map
          ? Map<String, dynamic>.from(json['gateway_configs'] as Map)
          : const {},
    );
  }
}

class PilotKpiMonitoringModel {
  final int totalEvents;
  final int? warningsCount;
  final int earlyWarningsCount;
  final int alarmsCount;
  final int criticalsCount;
  final int escalatedCount;
  final int? avgMttaSeconds;
  final int? avgMttrSeconds;
  final double? avgDataQualityScore;

  const PilotKpiMonitoringModel({
    this.totalEvents = 0,
    this.warningsCount,
    this.earlyWarningsCount = 0,
    this.alarmsCount = 0,
    this.criticalsCount = 0,
    this.escalatedCount = 0,
    this.avgMttaSeconds,
    this.avgMttrSeconds,
    this.avgDataQualityScore,
  });

  factory PilotKpiMonitoringModel.fromJson(Map<String, dynamic> json) {
    return PilotKpiMonitoringModel(
      totalEvents: _asInt(json['total_events']) ?? 0,
      warningsCount: _asInt(json['warnings_count']),
      earlyWarningsCount: _asInt(json['early_warnings_count']) ?? 0,
      alarmsCount: _asInt(json['alarms_count']) ?? 0,
      criticalsCount: _asInt(json['criticals_count']) ?? 0,
      escalatedCount: _asInt(json['escalated_count']) ?? 0,
      avgMttaSeconds: _asInt(json['avg_mtta_seconds']),
      avgMttrSeconds: _asInt(json['avg_mttr_seconds']),
      avgDataQualityScore: _asDouble(json['avg_data_quality_score']),
    );
  }
}

class PilotKpiAppealsModel {
  final int totalAppeals;
  final int confirmedCount;
  final double confirmedPct;
  final int notConfirmedCount;
  final double notConfirmedPct;
  final int insufficientCount;
  final double insufficientPct;
  final int verifiedRecoveryCount;
  final double verifiedRecoveryPct;
  final int relapseCount;
  final double? relapsePct;
  final int? avgResponseSlaMinutes;
  final int? avgResolutionSlaMinutes;

  const PilotKpiAppealsModel({
    this.totalAppeals = 0,
    this.confirmedCount = 0,
    this.confirmedPct = 0.0,
    this.notConfirmedCount = 0,
    this.notConfirmedPct = 0.0,
    this.insufficientCount = 0,
    this.insufficientPct = 0.0,
    this.verifiedRecoveryCount = 0,
    this.verifiedRecoveryPct = 0.0,
    this.relapseCount = 0,
    this.relapsePct,
    this.avgResponseSlaMinutes,
    this.avgResolutionSlaMinutes,
  });

  factory PilotKpiAppealsModel.fromJson(Map<String, dynamic> json) {
    return PilotKpiAppealsModel(
      totalAppeals: _asInt(json['total_appeals']) ?? 0,
      confirmedCount: _asInt(json['confirmed_count']) ?? 0,
      confirmedPct: _asDouble(json['confirmed_pct']) ?? 0.0,
      notConfirmedCount: _asInt(json['not_confirmed_count']) ?? 0,
      notConfirmedPct: _asDouble(json['not_confirmed_pct']) ?? 0.0,
      insufficientCount: _asInt(json['insufficient_count']) ?? 0,
      insufficientPct: _asDouble(json['insufficient_pct']) ?? 0.0,
      verifiedRecoveryCount: _asInt(json['verified_recovery_count']) ?? 0,
      verifiedRecoveryPct: _asDouble(json['verified_recovery_pct']) ?? 0.0,
      relapsePct: _asDouble(json['relapse_pct']),
      relapseCount: _asInt(json['relapse_count']) ?? 0,
      avgResponseSlaMinutes: _asInt(json['avg_response_sla_minutes']),
      avgResolutionSlaMinutes: _asInt(json['avg_resolution_sla_minutes']),
    );
  }
}

class PilotKpiOperationsModel {
  final int confirmedNetworkDispatches;
  final int inHouseUkDispatches;
  final int falseCallsCount;
  final int pendingDispatches;
  final double avoidedFalseVisitsPct;

  const PilotKpiOperationsModel({
    this.confirmedNetworkDispatches = 0,
    this.inHouseUkDispatches = 0,
    this.falseCallsCount = 0,
    this.pendingDispatches = 0,
    this.avoidedFalseVisitsPct = 0.0,
  });

  factory PilotKpiOperationsModel.fromJson(Map<String, dynamic> json) {
    return PilotKpiOperationsModel(
      confirmedNetworkDispatches: _asInt(json['confirmed_network_dispatches']) ?? 0,
      inHouseUkDispatches: _asInt(json['in_house_uk_dispatches']) ?? 0,
      falseCallsCount: _asInt(json['false_calls_count']) ?? 0,
      pendingDispatches: _asInt(json['pending_dispatches']) ?? 0,
      avoidedFalseVisitsPct: _asDouble(json['avoided_false_visits_pct']) ?? 0.0,
    );
  }
}

class PilotKpiEfficiencyModel {
  final bool hasData;
  final List<EfficiencyDailyPointModel> dailySeries;

  bool get hasFinancialData => hasData &&
      (avgSpecificGasM3Gcal != null || avgSpecificElectricKwhGcal != null || avgSpecificWaterM3Gcal != null);

  final double totalHeatGcal;
  final double? weightedEfficiencyPct;
  final double? avgSpecificGasM3Gcal;
  final double? avgSpecificGasKgceGcal;
  final double? avgSpecificElectricKwhGcal;
  final double? avgSpecificWaterM3Gcal;
  final double totalOverrunRub;
  final double estimatedSavingsRub;

  const PilotKpiEfficiencyModel({
    this.hasData = false,
    this.dailySeries = const [],
    this.totalHeatGcal = 0.0,
    this.weightedEfficiencyPct,
    this.avgSpecificGasM3Gcal,
    this.avgSpecificGasKgceGcal,
    this.avgSpecificElectricKwhGcal,
    this.avgSpecificWaterM3Gcal,
    this.totalOverrunRub = 0.0,
    this.estimatedSavingsRub = 0.0,
  });

  factory PilotKpiEfficiencyModel.fromJson(Map<String, dynamic> json) {
    return PilotKpiEfficiencyModel(
      hasData: json['has_data'] == true ||
          (json['has_data'] == null && (_asDouble(json['total_heat_gcal']) ?? 0) > 0),
      dailySeries: (json['daily_series'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(EfficiencyDailyPointModel.fromJson)
          .toList(),
      totalHeatGcal: _asDouble(json['total_heat_gcal']) ?? 0.0,
      weightedEfficiencyPct: _asDouble(json['weighted_efficiency_pct']),
      avgSpecificGasM3Gcal: _asDouble(json['avg_specific_gas_m3_gcal']),
      avgSpecificGasKgceGcal: _asDouble(json['avg_specific_gas_kgce_gcal']),
      avgSpecificElectricKwhGcal: _asDouble(json['avg_specific_electric_kwh_gcal']),
      avgSpecificWaterM3Gcal: _asDouble(json['avg_specific_water_m3_gcal']),
      totalOverrunRub: _asDouble(json['total_overrun_rub']) ?? 0.0,
      estimatedSavingsRub: _asDouble(json['estimated_savings_rub']) ?? 0.0,
    );
  }
}

class PilotKpiBoilerHouseRowModel {
  final bool hasData;
  final double? specificElectricKwhGcal;
  final double? specificWaterM3Gcal;

  bool get hasFinancialData => hasData &&
      (specificGasM3Gcal != null || specificElectricKwhGcal != null || specificWaterM3Gcal != null);

  final int boilerHouseId;
  final String address;
  final int commissioningStage;
  final int dataQualityScore;
  final int eventsCount;
  final int? avgMttaSeconds;
  final int appealsCount;
  final double appealsConfirmedPct;
  final double? efficiencyPct;
  final double? specificGasM3Gcal;
  final double overrunRub;

  const PilotKpiBoilerHouseRowModel({
    this.hasData = false,
    this.specificElectricKwhGcal,
    this.specificWaterM3Gcal,
    required this.boilerHouseId,
    required this.address,
    this.commissioningStage = 1,
    this.dataQualityScore = 0,
    this.eventsCount = 0,
    this.avgMttaSeconds,
    this.appealsCount = 0,
    this.appealsConfirmedPct = 0.0,
    this.efficiencyPct,
    this.specificGasM3Gcal,
    this.overrunRub = 0.0,
  });

  factory PilotKpiBoilerHouseRowModel.fromJson(Map<String, dynamic> json) {
    return PilotKpiBoilerHouseRowModel(
      hasData: json['has_data'] == true ||
          (json['has_data'] == null && json['specific_gas_m3_gcal'] != null),
      specificElectricKwhGcal: _asDouble(json['specific_electric_kwh_gcal']),
      specificWaterM3Gcal: _asDouble(json['specific_water_m3_gcal']),
      boilerHouseId: _asInt(json['boiler_house_id']) ?? 0,
      address: (json['address'] ?? '').toString(),
      commissioningStage: _asInt(json['commissioning_stage']) ?? 1,
      dataQualityScore: _asInt(json['data_quality_score']) ?? 0,
      eventsCount: _asInt(json['events_count']) ?? 0,
      avgMttaSeconds: _asInt(json['avg_mtta_seconds']),
      appealsCount: _asInt(json['appeals_count']) ?? 0,
      appealsConfirmedPct: _asDouble(json['appeals_confirmed_pct']) ?? 0.0,
      efficiencyPct: _asDouble(json['efficiency_pct']),
      specificGasM3Gcal: _asDouble(json['specific_gas_m3_gcal']),
      overrunRub: _asDouble(json['overrun_rub']) ?? 0.0,
    );
  }
}

class PilotKpiReportModel {
  final String period;
  final DateTime dateFrom;
  final DateTime dateTo;
  final int? boilerHouseId;
  final int boilerHousesCount;
  final int connectedBoilerHousesCount;
  final PilotKpiMonitoringModel monitoring;
  final PilotKpiAppealsModel appeals;
  final PilotKpiOperationsModel operations;
  final PilotKpiEfficiencyModel efficiency;
  final List<PilotKpiBoilerHouseRowModel> byBoilerHouse;

  const PilotKpiReportModel({
    this.period = '30d',
    required this.dateFrom,
    required this.dateTo,
    this.boilerHouseId,
    this.boilerHousesCount = 0,
    this.connectedBoilerHousesCount = 0,
    this.monitoring = const PilotKpiMonitoringModel(),
    this.appeals = const PilotKpiAppealsModel(),
    this.operations = const PilotKpiOperationsModel(),
    this.efficiency = const PilotKpiEfficiencyModel(),
    this.byBoilerHouse = const [],
  });

  factory PilotKpiReportModel.fromJson(Map<String, dynamic> json) {
    final rows = json['by_boiler_house'] as List<dynamic>? ?? const [];
    return PilotKpiReportModel(
      period: (json['period'] ?? '30d').toString(),
      dateFrom: _asDate(json['date_from']) ?? DateTime.now(),
      dateTo: _asDate(json['date_to']) ?? DateTime.now(),
      boilerHouseId: _asInt(json['boiler_house_id']),
      boilerHousesCount: _asInt(json['boiler_houses_count']) ?? 0,
      connectedBoilerHousesCount: _asInt(json['connected_boiler_houses_count']) ?? 0,
      monitoring: json['monitoring'] is Map
          ? PilotKpiMonitoringModel.fromJson(Map<String, dynamic>.from(json['monitoring'] as Map))
          : const PilotKpiMonitoringModel(),
      appeals: json['appeals'] is Map
          ? PilotKpiAppealsModel.fromJson(Map<String, dynamic>.from(json['appeals'] as Map))
          : const PilotKpiAppealsModel(),
      operations: json['operations'] is Map
          ? PilotKpiOperationsModel.fromJson(Map<String, dynamic>.from(json['operations'] as Map))
          : const PilotKpiOperationsModel(),
      efficiency: json['efficiency'] is Map
          ? PilotKpiEfficiencyModel.fromJson(Map<String, dynamic>.from(json['efficiency'] as Map))
          : const PilotKpiEfficiencyModel(),
      byBoilerHouse: rows
          .whereType<Map<String, dynamic>>()
          .map(PilotKpiBoilerHouseRowModel.fromJson)
          .toList(),
    );
  }
}

/// Компактная сводка верификации инцидента по телеметрии для журнала и фильтров.
class IncidentTelemetryVerificationSummaryModel {
  final int incidentId;
  final int? boilerHouseId;
  final String? boilerHouseAddress;
  final String verdict; // confirmed | not_confirmed | insufficient_data
  final String recoveryStatus; // not_started | pending | verified | relapse | insufficient_data
  final String? dispatchDecision;
  final String dispatchJustification;
  final int? responseSlaMinutes;
  final int? resolutionSlaMinutes;
  final DateTime? checkedToAt;

  const IncidentTelemetryVerificationSummaryModel({
    required this.incidentId,
    this.boilerHouseId,
    this.boilerHouseAddress,
    this.verdict = 'insufficient_data',
    this.recoveryStatus = 'not_started',
    this.dispatchDecision,
    this.dispatchJustification = 'pending',
    this.responseSlaMinutes,
    this.resolutionSlaMinutes,
    this.checkedToAt,
  });

  bool get isConfirmed => verdict == 'confirmed';
  bool get isNotConfirmed => verdict == 'not_confirmed';
  bool get isRelapse => recoveryStatus == 'relapse';
  bool get isRecoveryVerified => recoveryStatus == 'verified';
  bool get isRecoveryPending => recoveryStatus == 'pending';

  String get verdictLabel => switch (verdict) {
        'confirmed' => 'Подтв. телеметрией',
        'not_confirmed' => 'На котельной норма',
        _ => 'Нет данных телем.',
      };

  String? get recoveryShortLabel => switch (recoveryStatus) {
        'verified' => 'Пост-контроль OK',
        'relapse' => 'Рецидив!',
        'pending' => 'Пост-контроль...',
        _ => null,
      };

  factory IncidentTelemetryVerificationSummaryModel.fromJson(
    Map<String, dynamic> json,
  ) {
    return IncidentTelemetryVerificationSummaryModel(
      incidentId: _asInt(json['incident_id']) ?? 0,
      boilerHouseId: _asInt(json['boiler_house_id']),
      boilerHouseAddress: json['boiler_house_address']?.toString(),
      verdict: (json['verdict'] ?? 'insufficient_data').toString(),
      recoveryStatus: (json['recovery_status'] ?? 'not_started').toString(),
      dispatchDecision: json['dispatch_decision']?.toString(),
      dispatchJustification:
          (json['dispatch_justification'] ?? 'pending').toString(),
      responseSlaMinutes: _asInt(json['response_sla_minutes']),
      resolutionSlaMinutes: _asInt(json['resolution_sla_minutes']),
      checkedToAt: _asDate(json['checked_to_at']),
    );
  }

  factory IncidentTelemetryVerificationSummaryModel.fromFull(
    IncidentTelemetryVerificationModel v,
  ) {
    return IncidentTelemetryVerificationSummaryModel(
      incidentId: v.incidentId,
      boilerHouseId: v.boilerHouseId,
      boilerHouseAddress: v.boilerHouseAddress,
      verdict: v.verdict,
      recoveryStatus: v.recoveryStatus,
      dispatchDecision: v.dispatchDecision,
      dispatchJustification: v.dispatchJustification,
      responseSlaMinutes: v.responseSlaMinutes,
      resolutionSlaMinutes: v.resolutionSlaMinutes,
      checkedToAt: v.checkedToAt,
    );
  }
}
