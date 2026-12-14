import 'dart:convert';
import 'package:flutter/material.dart';

/// Коэффициент перевода тепловой мощности: 1 МВт = 0.859845 Гкал/ч.
const double kMwToGcalH = 0.859845;

double mwToGcalH(double mw) =>
    double.parse((mw * kMwToGcalH).toStringAsFixed(4));

double gcalHToMw(double gcalH) =>
    double.parse((gcalH / kMwToGcalH).toStringAsFixed(4));

/// Справочники (русские подписи, цвета, шаблоны характеристик) — работают и офлайн.
class EquipmentCatalogs {
  static const Map<String, String> unitTypeLabels = {
    'boiler': 'Котёл',
    'pump_group': 'Насосная группа',
    'heat_exchanger_group': 'Теплообменный узел',
    'water_treatment': 'ХВО (химводоподготовка)',
    'gas_unit': 'ГРУ / ГРПШ',
    'automation_electrical': 'Автоматика / ЩУ / ПЧ / АВР',
    'auxiliary': 'Вспомогательное оборудование',
  };

  static const Map<String, String> unitStatusLabels = {
    'active': 'В работе',
    'standby': 'В резерве',
    'maintenance': 'В ремонте / ТО',
    'faulty': 'Аварийный останов',
    'decommissioned': 'Выведен из эксплуатации',
  };

  static const Map<String, String> fuelTypeLabels = {
    'natural_gas': 'Природный газ',
    'diesel': 'Дизельное топливо',
    'coal': 'Уголь',
    'electric': 'Электроэнергия',
    'combo_gas_diesel': 'Комби (газ/дизель)',
    'other': 'Прочее',
  };

  static const Map<String, String> componentCategoryLabels = {
    'burner': 'Горелка',
    'heat_exchanger_sections': 'Теплообменник / секции',
    'pump': 'Насос',
    'fan_exhauster': 'Дымосос / вентилятор',
    'electric_motor': 'Электродвигатель',
    'vfd_inverter': 'Частотник (ПЧ)',
    'gas_ramp_valves': 'Газовая рампа / клапаны',
    'safety_armature': 'Предохранительная арматура',
    'automation': 'Автоматика / щиты',
    'instrumentation': 'КИПиА / поверка',
    'consumables': 'Расходники',
    'other': 'Прочее',
  };

  static const Map<String, String> componentStatusLabels = {
    'installed': 'Установлена',
    'faulty': 'Неисправна',
    'in_repair': 'В ремонте',
    'replaced': 'Заменена (архив)',
    'decommissioned': 'Списана',
  };

  static const Map<String, String> changeEventLabels = {
    'installed': 'Установка',
    'replaced': 'Замена (аналог)',
    'upgraded': 'Усиление / модернизация',
    'downgraded': 'Снижение мощности',
    'specs_updated': 'Уточнение характеристик',
    'maintenance': 'Ремонт / ТО',
    'verified': 'Поверка',
    'dismantled': 'Демонтаж',
  };

  static const Map<String, String> changeReasonLabels = {
    'emergency': 'Авария',
    'wear': 'Износ',
    'upgrade_power': 'Увеличение мощности',
    'downgrade_power': 'Снижение мощности',
    'scheduled': 'Плановая замена',
    'verification': 'Поверка / срок',
    'other': 'Прочее',
  };

  static const Map<String, String> dispositionLabels = {
    'scrapped': 'Списана',
    'to_repair': 'В ремонт',
    'to_warehouse': 'На склад (резерв)',
    'returned_vendor': 'Возврат поставщику',
  };

  static const Map<String, String> documentTypeLabels = {
    'schematic': 'Технологическая схема',
    'electrical_scheme': 'Схема автоматики / электрики',
    'passport': 'Паспорт (PDF)',
    'nameplate_photo': 'Фото шильдика',
    'replacement_photo': 'Фото замены',
  };

  static const Map<String, String> boilerOperatingModeLabels = {
    'stopped': 'Аварийный останов (−100%)',
    'reduced_power': 'Снижена мощность',
    'standby_switched': 'Переведён на резерв',
    'running_with_defect': 'В работе с дефектом',
  };

  static const Map<String, String> affectedPropertyLabels = {
    'thermal_power': 'Тепловая мощность',
    'gas_pressure': 'Давление газа / топлива',
    'water_pressure': 'Давление теплоносителя',
    'supply_temperature': 'Температура подачи',
    'draft_combustion': 'Тяга / горение / дымосос',
    'tightness_leak': 'Герметичность / течь',
    'electrical_drive': 'Электрика / двигатель / ПЧ',
    'automation_control': 'Автоматика / датчики / КИПиА',
    'heat_exchange_sections': 'Секции / теплообмен / накипь',
    'safety_valve': 'Арматура / клапаны',
  };

  static const Map<String, String> urgencyLabels = {
    'emergency': 'Аварийно (сейчас)',
    'urgent': 'Срочно (24 ч)',
    'planned': 'Планово',
  };

  static const List<String> rootCauseQuickPresets = [
    'Скачок напряжения',
    'Падение давления газа',
    'Гидроудар',
    'Износ детали',
    'Накипь / зашлаковка',
    'Отказ автоматики',
    'Прогар / течь',
  ];

  static const Map<String, String> failureModeLabels = {
    'leak_rupture': 'Течь / свищ / разрыв',
    'burnout_crack': 'Прогар / трещина / обмуровка',
    'ignition_flame_failure': 'Срыв пламени / нерозжиг / тяга',
    'electrical_short': 'Отказ электрики / КЗ / ПЧ',
    'mechanical_jam': 'Заклинивание / вибрация / подшипники',
    'clogging_scale': 'Забитие / накипь / зашлаковка',
    'gas_valve_leak': 'Утечка газа / негерметичность клапана',
    'automation_sensor_fault': 'Отказ автоматики / датчика',
    'verification_expired': 'Просрочена поверка',
    'other': 'Прочее',
  };

  static const Map<String, String> requiredActionLabels = {
    'replace': 'Под замену',
    'repair': 'В ремонт',
    'adjust_clean': 'Чистка / настройка / ревизия',
    'temporary_bypass': 'Временное решение / глушение',
  };

  /// Цвета статусов: красный (#DC2626) строго ТОЛЬКО для аварии (`faulty`).
  static Color unitStatusColor(String status) {
    switch (status) {
      case 'active':
        return const Color(0xFF0D9488); // teal-600
      case 'standby':
        return const Color(0xFF2563EB); // blue-600
      case 'maintenance':
        return const Color(0xFFD97706); // amber-600
      case 'faulty':
        return const Color(0xFFDC2626); // red-600 — ТОЛЬКО авария
      case 'decommissioned':
        return const Color(0xFF64748B); // slate-500
      default:
        return const Color(0xFF475569);
    }
  }

  static Color componentStatusColor(String status) {
    switch (status) {
      case 'installed':
        return const Color(0xFF0D9488);
      case 'faulty':
        return const Color(0xFFDC2626); // red-600 — ТОЛЬКО неисправность
      case 'in_repair':
        return const Color(0xFFD97706);
      case 'replaced':
      case 'decommissioned':
        return const Color(0xFF64748B);
      default:
        return const Color(0xFF475569);
    }
  }

  static Color eventTypeColor(String eventType) {
    switch (eventType) {
      case 'upgraded':
        return const Color(0xFF059669); // emerald-600
      case 'downgraded':
        return const Color(0xFFD97706); // amber-600
      case 'replaced':
        return const Color(0xFF2563EB); // blue-600
      case 'maintenance':
      case 'verified':
        return const Color(0xFF0D9488);
      case 'specs_updated':
        return const Color(0xFF7C3AED);
      default:
        return const Color(0xFF475569);
    }
  }

  static IconData unitTypeIcon(String unitType) {
    switch (unitType) {
      case 'boiler':
        return Icons.local_fire_department_rounded;
      case 'pump_group':
        return Icons.water_drop_rounded;
      case 'heat_exchanger_group':
        return Icons.swap_horiz_rounded;
      case 'water_treatment':
        return Icons.science_rounded;
      case 'gas_unit':
        return Icons.gas_meter_rounded;
      case 'automation_electrical':
        return Icons.electrical_services_rounded;
      default:
        return Icons.precision_manufacturing_rounded;
    }
  }

  static IconData componentCategoryIcon(String category) {
    switch (category) {
      case 'burner':
        return Icons.local_fire_department_rounded;
      case 'heat_exchanger_sections':
        return Icons.view_module_rounded;
      case 'pump':
        return Icons.water_rounded;
      case 'fan_exhauster':
        return Icons.air_rounded;
      case 'electric_motor':
      case 'vfd_inverter':
        return Icons.electric_bolt_rounded;
      case 'gas_ramp_valves':
      case 'safety_armature':
        return Icons.tune_rounded;
      case 'automation':
        return Icons.memory_rounded;
      case 'instrumentation':
        return Icons.speed_rounded;
      default:
        return Icons.build_circle_outlined;
    }
  }
}

double? _toDouble(dynamic v) {
  if (v == null) return null;
  if (v is num) return v.toDouble();
  return double.tryParse(v.toString());
}

int? _toInt(dynamic v) {
  if (v == null) return null;
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse(v.toString());
}

Map<String, dynamic> _toMap(dynamic v) {
  if (v is Map<String, dynamic>) return v;
  if (v is Map) return Map<String, dynamic>.from(v);
  if (v is String && v.isNotEmpty) {
    try {
      final d = jsonDecode(v);
      if (d is Map) return Map<String, dynamic>.from(d);
    } catch (_) {}
  }
  return <String, dynamic>{};
}

/// Компактная сводка котла внутри ответа инцидента.
class EquipmentUnitBrief {
  final int id;
  final String localUuid;
  final String unitType;
  final int? boilerNumber;
  final String name;
  final String? model;
  final String status;
  final double? actualThermalPowerMw;
  final double? actualThermalPowerGcalH;
  final String? primarySchematicUrl;

  const EquipmentUnitBrief({
    required this.id,
    required this.localUuid,
    required this.unitType,
    this.boilerNumber,
    required this.name,
    this.model,
    required this.status,
    this.actualThermalPowerMw,
    this.actualThermalPowerGcalH,
    this.primarySchematicUrl,
  });

  factory EquipmentUnitBrief.fromJson(Map<String, dynamic> json) {
    return EquipmentUnitBrief(
      id: _toInt(json['id']) ?? 0,
      localUuid: (json['local_uuid'] ?? '').toString(),
      unitType: (json['unit_type'] ?? 'boiler').toString(),
      boilerNumber: _toInt(json['boiler_number']),
      name: (json['name'] ?? '').toString(),
      model: json['model']?.toString(),
      status: (json['status'] ?? 'active').toString(),
      actualThermalPowerMw: _toDouble(json['actual_thermal_power_mw']),
      actualThermalPowerGcalH: _toDouble(json['actual_thermal_power_gcal_h']),
      primarySchematicUrl: json['primary_schematic_url']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'local_uuid': localUuid,
        'unit_type': unitType,
        'boiler_number': boilerNumber,
        'name': name,
        'model': model,
        'status': status,
        'actual_thermal_power_mw': actualThermalPowerMw,
        'actual_thermal_power_gcal_h': actualThermalPowerGcalH,
        'primary_schematic_url': primarySchematicUrl,
      };
}

/// Полная модель агрегата (котла или общекотельной группы).
class BoilerEquipmentUnitModel {
  final int? id;
  final String localUuid;
  final int boilerHouseId;
  final String unitType;
  final int? boilerNumber;
  final String name;
  final String? manufacturer;
  final String? model;
  final String? serialNumber;
  final int? manufactureYear;
  final int? commissionedYear;
  final String status;
  final String? statusBeforeFault;
  final String? fuelType;
  final double? ratedThermalPowerMw;
  final double? ratedThermalPowerGcalH;
  final double? actualThermalPowerMw;
  final double? actualThermalPowerGcalH;
  final double? actualElectricPowerKw;
  final double? efficiencyPercent;
  final double? workingPressureMpa;
  final int? sectionsCount;
  final int? operatingHours;
  final String? nextInspectionAt;
  final Map<String, dynamic> specs;
  final String? notes;
  final int componentsCount;
  final int faultyComponentsCount;
  final int documentsCount;
  final int? primarySchematicId;
  final String? primarySchematicUrl;
  final String? createdAt;
  final String? updatedAt;
  final String syncStatus;

  const BoilerEquipmentUnitModel({
    this.id,
    required this.localUuid,
    required this.boilerHouseId,
    required this.unitType,
    this.boilerNumber,
    required this.name,
    this.manufacturer,
    this.model,
    this.serialNumber,
    this.manufactureYear,
    this.commissionedYear,
    this.status = 'active',
    this.statusBeforeFault,
    this.fuelType,
    this.ratedThermalPowerMw,
    this.ratedThermalPowerGcalH,
    this.actualThermalPowerMw,
    this.actualThermalPowerGcalH,
    this.actualElectricPowerKw,
    this.efficiencyPercent,
    this.workingPressureMpa,
    this.sectionsCount,
    this.operatingHours,
    this.nextInspectionAt,
    this.specs = const {},
    this.notes,
    this.componentsCount = 0,
    this.faultyComponentsCount = 0,
    this.documentsCount = 0,
    this.primarySchematicId,
    this.primarySchematicUrl,
    this.createdAt,
    this.updatedAt,
    this.syncStatus = 'synced',
  });

  bool get isBoiler => unitType == 'boiler';

  double get effectivePowerMw =>
      actualThermalPowerMw ??
      (actualThermalPowerGcalH != null ? gcalHToMw(actualThermalPowerGcalH!) : null) ??
      ratedThermalPowerMw ??
      (ratedThermalPowerGcalH != null ? gcalHToMw(ratedThermalPowerGcalH!) : 0.0);

  double get effectivePowerGcalH =>
      actualThermalPowerGcalH ??
      (actualThermalPowerMw != null ? mwToGcalH(actualThermalPowerMw!) : null) ??
      ratedThermalPowerGcalH ??
      (ratedThermalPowerMw != null ? mwToGcalH(ratedThermalPowerMw!) : 0.0);

  factory BoilerEquipmentUnitModel.fromJson(Map<String, dynamic> json) {
    return BoilerEquipmentUnitModel(
      id: _toInt(json['id']),
      localUuid: (json['local_uuid'] ?? '').toString(),
      boilerHouseId: _toInt(json['boiler_house_id']) ?? 0,
      unitType: (json['unit_type'] ?? 'boiler').toString(),
      boilerNumber: _toInt(json['boiler_number']),
      name: (json['name'] ?? '').toString(),
      manufacturer: json['manufacturer']?.toString(),
      model: json['model']?.toString(),
      serialNumber: json['serial_number']?.toString(),
      manufactureYear: _toInt(json['manufacture_year']),
      commissionedYear: _toInt(json['commissioned_year']),
      status: (json['status'] ?? 'active').toString(),
      statusBeforeFault: json['status_before_fault']?.toString(),
      fuelType: json['fuel_type']?.toString(),
      ratedThermalPowerMw: _toDouble(json['rated_thermal_power_mw']),
      ratedThermalPowerGcalH: _toDouble(json['rated_thermal_power_gcal_h']),
      actualThermalPowerMw: _toDouble(json['actual_thermal_power_mw']),
      actualThermalPowerGcalH: _toDouble(json['actual_thermal_power_gcal_h']),
      actualElectricPowerKw: _toDouble(json['actual_electric_power_kw']),
      efficiencyPercent: _toDouble(json['efficiency_percent']),
      workingPressureMpa: _toDouble(json['working_pressure_mpa']),
      sectionsCount: _toInt(json['sections_count']),
      operatingHours: _toInt(json['operating_hours']),
      nextInspectionAt: json['next_inspection_at']?.toString(),
      specs: _toMap(json['specs']),
      notes: json['notes']?.toString(),
      componentsCount: _toInt(json['components_count']) ?? 0,
      faultyComponentsCount: _toInt(json['faulty_components_count']) ?? 0,
      documentsCount: _toInt(json['documents_count']) ?? 0,
      primarySchematicId: _toInt(json['primary_schematic_id']),
      primarySchematicUrl: json['primary_schematic_url']?.toString(),
      createdAt: json['created_at']?.toString(),
      updatedAt: json['updated_at']?.toString(),
    );
  }

  Map<String, dynamic> toCreateJson({String? deviceId}) => {
        'local_uuid': localUuid,
        'boiler_house_id': boilerHouseId,
        'unit_type': unitType,
        'boiler_number': ?boilerNumber,
        'name': name,
        'manufacturer': ?manufacturer,
        'model': ?model,
        'serial_number': ?serialNumber,
        'manufacture_year': ?manufactureYear,
        'commissioned_year': ?commissionedYear,
        'status': status,
        'fuel_type': ?fuelType,
        'rated_thermal_power_mw': ?ratedThermalPowerMw,
        'rated_thermal_power_gcal_h': ?ratedThermalPowerGcalH,
        'actual_thermal_power_mw': ?actualThermalPowerMw,
        'actual_thermal_power_gcal_h': ?actualThermalPowerGcalH,
        'actual_electric_power_kw': ?actualElectricPowerKw,
        'efficiency_percent': ?efficiencyPercent,
        'working_pressure_mpa': ?workingPressureMpa,
        'sections_count': ?sectionsCount,
        'operating_hours': ?operatingHours,
        'next_inspection_at': ?nextInspectionAt,
        'specs': specs,
        'notes': ?notes,
        'device_id': ?deviceId,
      };
}

/// Узел / запчасть внутри котла или общекотельной группы.
class EquipmentComponentModel {
  final int? id;
  final String localUuid;
  final int boilerHouseId;
  final int? equipmentUnitId;
  final String? equipmentUnitLocalUuid;
  final String slotName;
  final String category;
  final String? manufacturer;
  final String? model;
  final String? articleSku;
  final String? serialNumber;
  final String status;
  final int quantity;
  final double? thermalPowerKw;
  final double? electricPowerKw;
  final double? flowRateM3H;
  final double? headM;
  final int? dnMm;
  final double? pressureMpa;
  final Map<String, dynamic> specs;
  final String? installedAt;
  final String? dismantledAt;
  final String? lastMaintenanceAt;
  final String? nextVerificationAt;
  final int? replacedByComponentId;
  final int? schematicDocumentId;
  final double? schematicX;
  final double? schematicY;
  final String? notes;
  final int failuresCount1y;
  final String? createdAt;
  final String? updatedAt;
  final String syncStatus;

  const EquipmentComponentModel({
    this.id,
    required this.localUuid,
    required this.boilerHouseId,
    this.equipmentUnitId,
    this.equipmentUnitLocalUuid,
    required this.slotName,
    this.category = 'other',
    this.manufacturer,
    this.model,
    this.articleSku,
    this.serialNumber,
    this.status = 'installed',
    this.quantity = 1,
    this.thermalPowerKw,
    this.electricPowerKw,
    this.flowRateM3H,
    this.headM,
    this.dnMm,
    this.pressureMpa,
    this.specs = const {},
    this.installedAt,
    this.dismantledAt,
    this.lastMaintenanceAt,
    this.nextVerificationAt,
    this.replacedByComponentId,
    this.schematicDocumentId,
    this.schematicX,
    this.schematicY,
    this.notes,
    this.failuresCount1y = 0,
    this.createdAt,
    this.updatedAt,
    this.syncStatus = 'synced',
  });

  bool get isArchived => status == 'replaced' || status == 'decommissioned';

  bool get hasSchematicPin =>
      schematicDocumentId != null && schematicX != null && schematicY != null;

  bool get isVerificationOverdue {
    if (nextVerificationAt == null || nextVerificationAt!.isEmpty || isArchived) {
      return false;
    }
    final dt = DateTime.tryParse(nextVerificationAt!);
    return dt != null && dt.isBefore(DateTime.now());
  }

  bool get isVerificationDueSoon {
    if (nextVerificationAt == null || nextVerificationAt!.isEmpty || isArchived) {
      return false;
    }
    final dt = DateTime.tryParse(nextVerificationAt!);
    if (dt == null) return false;
    final now = DateTime.now();
    return !dt.isBefore(now) &&
        dt.isBefore(now.add(const Duration(days: 30)));
  }

  /// Короткая техническая сводка для карточки списка запчастей.
  String get specsSummaryLine {
    final parts = <String>[];
    if (thermalPowerKw != null) {
      parts.add('${thermalPowerKw!.toStringAsFixed(0)} кВт тепл.');
    }
    if (electricPowerKw != null) {
      parts.add('${electricPowerKw!.toStringAsFixed(1)} кВт эл.');
    }
    if (flowRateM3H != null) {
      parts.add('${flowRateM3H!.toStringAsFixed(1)} м³/ч');
    }
    if (headM != null) {
      parts.add('H ${headM!.toStringAsFixed(0)} м');
    }
    if (dnMm != null) {
      parts.add('Ду $dnMm');
    }
    if (pressureMpa != null) {
      parts.add('${pressureMpa!.toStringAsFixed(2)} МПа');
    }
    if (quantity > 1) {
      parts.add('×$quantity шт.');
    }
    return parts.join(' • ');
  }

  factory EquipmentComponentModel.fromJson(Map<String, dynamic> json) {
    return EquipmentComponentModel(
      id: _toInt(json['id']),
      localUuid: (json['local_uuid'] ?? '').toString(),
      boilerHouseId: _toInt(json['boiler_house_id']) ?? 0,
      equipmentUnitId: _toInt(json['equipment_unit_id']),
      slotName: (json['slot_name'] ?? '').toString(),
      category: (json['category'] ?? 'other').toString(),
      manufacturer: json['manufacturer']?.toString(),
      model: json['model']?.toString(),
      articleSku: json['article_sku']?.toString(),
      serialNumber: json['serial_number']?.toString(),
      status: (json['status'] ?? 'installed').toString(),
      quantity: _toInt(json['quantity']) ?? 1,
      thermalPowerKw: _toDouble(json['thermal_power_kw']),
      electricPowerKw: _toDouble(json['electric_power_kw']),
      flowRateM3H: _toDouble(json['flow_rate_m3_h']),
      headM: _toDouble(json['head_m']),
      dnMm: _toInt(json['dn_mm']),
      pressureMpa: _toDouble(json['pressure_mpa']),
      specs: _toMap(json['specs']),
      installedAt: json['installed_at']?.toString(),
      dismantledAt: json['dismantled_at']?.toString(),
      lastMaintenanceAt: json['last_maintenance_at']?.toString(),
      nextVerificationAt: json['next_verification_at']?.toString(),
      replacedByComponentId: _toInt(json['replaced_by_component_id']),
      schematicDocumentId: _toInt(json['schematic_document_id']),
      schematicX: _toDouble(json['schematic_x']),
      schematicY: _toDouble(json['schematic_y']),
      notes: json['notes']?.toString(),
      failuresCount1y: _toInt(json['failures_count_1y']) ?? 0,
      createdAt: json['created_at']?.toString(),
      updatedAt: json['updated_at']?.toString(),
    );
  }

  Map<String, dynamic> toCreateJson({
    bool recalculateUnitPower = true,
    String? deviceId,
  }) =>
      {
        'local_uuid': localUuid,
        'boiler_house_id': boilerHouseId,
        'equipment_unit_id': ?equipmentUnitId,
        if (equipmentUnitLocalUuid != null && equipmentUnitLocalUuid!.isNotEmpty)
          'equipment_unit_local_uuid': equipmentUnitLocalUuid,
        'slot_name': slotName,
        'category': category,
        'manufacturer': ?manufacturer,
        'model': ?model,
        'article_sku': ?articleSku,
        'serial_number': ?serialNumber,
        'status': status,
        'quantity': quantity,
        'thermal_power_kw': ?thermalPowerKw,
        'electric_power_kw': ?electricPowerKw,
        'flow_rate_m3_h': ?flowRateM3H,
        'head_m': ?headM,
        'dn_mm': ?dnMm,
        'pressure_mpa': ?pressureMpa,
        'specs': specs,
        'next_verification_at': ?nextVerificationAt,
        'notes': ?notes,
        'recalculate_unit_power': recalculateUnitPower,
        'device_id': ?deviceId,
      };
}

/// Элемент дельты «Было → Стало».
class EquipmentChangeDiffItem {
  final String field;
  final String label;
  final dynamic oldValue;
  final dynamic newValue;
  final String? unit;
  final double? deltaPercent;

  const EquipmentChangeDiffItem({
    required this.field,
    required this.label,
    this.oldValue,
    this.newValue,
    this.unit,
    this.deltaPercent,
  });

  factory EquipmentChangeDiffItem.fromJson(Map<String, dynamic> json) {
    return EquipmentChangeDiffItem(
      field: (json['field'] ?? '').toString(),
      label: (json['label'] ?? '').toString(),
      oldValue: json['old'],
      newValue: json['new'],
      unit: json['unit']?.toString(),
      deltaPercent: _toDouble(json['delta_percent']),
    );
  }

  Map<String, dynamic> toJson() => {
        'field': field,
        'label': label,
        'old': oldValue,
        'new': newValue,
        'unit': unit,
        'delta_percent': deltaPercent,
      };

  String formatText() {
    final u = (unit != null && unit!.isNotEmpty) ? ' $unit' : '';
    final pct = deltaPercent != null
        ? ' (${deltaPercent! > 0 ? '+' : ''}${deltaPercent!.toStringAsFixed(1)}%)'
        : '';
    return '$label: ${oldValue ?? '—'} → ${newValue ?? '—'}$u$pct';
  }
}

/// Запись журнала замен и модернизаций.
class EquipmentChangeLogModel {
  final int id;
  final String localUuid;
  final int boilerHouseId;
  final int? equipmentUnitId;
  final String? equipmentUnitName;
  final int? oldComponentId;
  final int? newComponentId;
  final String? componentSlotName;
  final int? incidentId;
  final String eventType;
  final String? reason;
  final String? oldPartDisposition;
  final List<EquipmentChangeDiffItem> changesDiff;
  final String? powerImpactSummary;
  final String? notes;
  final int? performedBy;
  final String? performedByName;
  final String performedAt;
  final String? createdAt;

  const EquipmentChangeLogModel({
    required this.id,
    required this.localUuid,
    required this.boilerHouseId,
    this.equipmentUnitId,
    this.equipmentUnitName,
    this.oldComponentId,
    this.newComponentId,
    this.componentSlotName,
    this.incidentId,
    required this.eventType,
    this.reason,
    this.oldPartDisposition,
    this.changesDiff = const [],
    this.powerImpactSummary,
    this.notes,
    this.performedBy,
    this.performedByName,
    required this.performedAt,
    this.createdAt,
  });

  factory EquipmentChangeLogModel.fromJson(Map<String, dynamic> json) {
    final rawDiff = json['changes_diff'];
    final diffList = rawDiff is List
        ? rawDiff
            .whereType<Map>()
            .map((e) =>
                EquipmentChangeDiffItem.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : <EquipmentChangeDiffItem>[];
    return EquipmentChangeLogModel(
      id: _toInt(json['id']) ?? 0,
      localUuid: (json['local_uuid'] ?? '').toString(),
      boilerHouseId: _toInt(json['boiler_house_id']) ?? 0,
      equipmentUnitId: _toInt(json['equipment_unit_id']),
      equipmentUnitName: json['equipment_unit_name']?.toString(),
      oldComponentId: _toInt(json['old_component_id']),
      newComponentId: _toInt(json['new_component_id']),
      componentSlotName: json['component_slot_name']?.toString(),
      incidentId: _toInt(json['incident_id']),
      eventType: (json['event_type'] ?? 'replaced').toString(),
      reason: json['reason']?.toString(),
      oldPartDisposition: json['old_part_disposition']?.toString(),
      changesDiff: diffList,
      powerImpactSummary: json['power_impact_summary']?.toString(),
      notes: json['notes']?.toString(),
      performedBy: _toInt(json['performed_by']),
      performedByName: json['performed_by_name']?.toString(),
      performedAt: (json['performed_at'] ?? '').toString(),
      createdAt: json['created_at']?.toString(),
    );
  }
}

/// Документ / схема котла (PNG/JPG/WEBP/PDF).
class EquipmentDocumentModel {
  final int id;
  final String localUuid;
  final int boilerHouseId;
  final int? equipmentUnitId;
  final int? componentId;
  final int? changeLogId;
  final String documentType;
  final String? title;
  final String url;
  final String? thumbnailUrl;
  final String? fileName;
  final String? contentType;
  final bool isPrimarySchematic;
  final int? createdBy;
  final String? createdAt;
  final String? updatedAt;

  const EquipmentDocumentModel({
    required this.id,
    required this.localUuid,
    required this.boilerHouseId,
    this.equipmentUnitId,
    this.componentId,
    this.changeLogId,
    required this.documentType,
    this.title,
    required this.url,
    this.thumbnailUrl,
    this.fileName,
    this.contentType,
    this.isPrimarySchematic = false,
    this.createdBy,
    this.createdAt,
    this.updatedAt,
  });

  bool get isPdf =>
      (contentType ?? '').toLowerCase().contains('pdf') ||
      url.toLowerCase().endsWith('.pdf') ||
      (fileName ?? '').toLowerCase().endsWith('.pdf');

  bool get isImage => !isPdf;

  factory EquipmentDocumentModel.fromJson(Map<String, dynamic> json) {
    return EquipmentDocumentModel(
      id: _toInt(json['id']) ?? 0,
      localUuid: (json['local_uuid'] ?? '').toString(),
      boilerHouseId: _toInt(json['boiler_house_id']) ?? 0,
      equipmentUnitId: _toInt(json['equipment_unit_id']),
      componentId: _toInt(json['component_id']),
      changeLogId: _toInt(json['change_log_id']),
      documentType: (json['document_type'] ?? 'schematic').toString(),
      title: json['title']?.toString(),
      url: (json['url'] ?? '').toString(),
      thumbnailUrl: json['thumbnail_url']?.toString(),
      fileName: json['file_name']?.toString(),
      contentType: json['content_type']?.toString(),
      isPrimarySchematic: json['is_primary_schematic'] == true,
      createdBy: _toInt(json['created_by']),
      createdAt: json['created_at']?.toString(),
      updatedAt: json['updated_at']?.toString(),
    );
  }
}

/// Дефект оборудования внутри инцидента (приходит с сервера и кэшируется в Drift).
class IncidentEquipmentDefectModel {
  final int id;
  final String localUuid;
  final int incidentId;
  final int? equipmentUnitId;
  final String? equipmentUnitName;
  final int? componentId;
  final String? componentSlotName;
  final String componentCategory;
  final String? customPartName;
  final String? manufacturer;
  final String? model;
  final String? articleSku;
  final String failureMode;
  final String requiredAction;
  final String? defectNotes;
  final String? affectedProperty;
  final String? propertyBefore;
  final String? propertyAfter;
  final double? powerLossPercent;
  final double? powerLossMw;
  final String? urgency;
  final String? replacementNeededSpec;
  final double? replacementQuantity;
  final bool isResolved;
  final String? resolvedAt;
  final int? resolvedChangeLogId;

  const IncidentEquipmentDefectModel({
    required this.id,
    required this.localUuid,
    required this.incidentId,
    this.equipmentUnitId,
    this.equipmentUnitName,
    this.componentId,
    this.componentSlotName,
    this.componentCategory = 'other',
    this.customPartName,
    this.manufacturer,
    this.model,
    this.articleSku,
    this.failureMode = 'other',
    this.requiredAction = 'repair',
    this.defectNotes,
    this.affectedProperty,
    this.propertyBefore,
    this.propertyAfter,
    this.powerLossPercent,
    this.powerLossMw,
    this.urgency,
    this.replacementNeededSpec,
    this.replacementQuantity,
    this.isResolved = false,
    this.resolvedAt,
    this.resolvedChangeLogId,
  });

  String get displayPartName =>
      (componentSlotName != null && componentSlotName!.isNotEmpty)
          ? componentSlotName!
          : (customPartName != null && customPartName!.isNotEmpty)
              ? customPartName!
              : (EquipmentCatalogs.componentCategoryLabels[componentCategory] ??
                  componentCategory);

  factory IncidentEquipmentDefectModel.fromJson(Map<String, dynamic> json) {
    return IncidentEquipmentDefectModel(
      id: _toInt(json['id']) ?? 0,
      localUuid: (json['local_uuid'] ?? '').toString(),
      incidentId: _toInt(json['incident_id']) ?? 0,
      equipmentUnitId: _toInt(json['equipment_unit_id']),
      equipmentUnitName: json['equipment_unit_name']?.toString(),
      componentId: _toInt(json['component_id']),
      componentSlotName: json['component_slot_name']?.toString(),
      componentCategory: (json['component_category'] ?? 'other').toString(),
      customPartName: json['custom_part_name']?.toString(),
      manufacturer: json['manufacturer']?.toString(),
      model: json['model']?.toString(),
      articleSku: json['article_sku']?.toString(),
      failureMode: (json['failure_mode'] ?? 'other').toString(),
      requiredAction: (json['required_action'] ?? 'repair').toString(),
      defectNotes: json['defect_notes']?.toString(),
      affectedProperty: json['affected_property']?.toString(),
      propertyBefore: json['property_before']?.toString(),
      propertyAfter: json['property_after']?.toString(),
      powerLossPercent: _toDouble(json['power_loss_percent']),
      powerLossMw: _toDouble(json['power_loss_mw']),
      urgency: json['urgency']?.toString(),
      replacementNeededSpec: json['replacement_needed_spec']?.toString(),
      replacementQuantity: _toDouble(json['replacement_quantity']),
      isResolved: json['is_resolved'] == true,
      resolvedAt: json['resolved_at']?.toString(),
      resolvedChangeLogId: _toInt(json['resolved_change_log_id']),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'local_uuid': localUuid,
        'incident_id': incidentId,
        'equipment_unit_id': equipmentUnitId,
        'equipment_unit_name': equipmentUnitName,
        'component_id': componentId,
        'component_slot_name': componentSlotName,
        'component_category': componentCategory,
        'custom_part_name': customPartName,
        'manufacturer': manufacturer,
        'model': model,
        'article_sku': articleSku,
        'failure_mode': failureMode,
        'required_action': requiredAction,
        'defect_notes': defectNotes,
        'affected_property': affectedProperty,
        'property_before': propertyBefore,
        'property_after': propertyAfter,
        'power_loss_percent': powerLossPercent,
        'power_loss_mw': powerLossMw,
        'urgency': urgency,
        'replacement_needed_spec': replacementNeededSpec,
        'replacement_quantity': replacementQuantity,
        'is_resolved': isResolved,
        'resolved_at': resolvedAt,
        'resolved_change_log_id': resolvedChangeLogId,
      };
}

/// Индивидуальное состояние, режим и снижение мощности конкретного котла / общекотельной группы в инциденте.
class IncidentEquipmentUnitImpact {
  final int? equipmentUnitId;
  final String? equipmentUnitLocalUuid;
  final int? boilerNumber;
  final String? unitName;
  final String unitType;
  final String? operatingMode;
  final bool boilerStopped;
  final double? powerLossPercent;
  final double? powerLossMw;
  final double? powerLossGcalH;
  final String? rootCause;

  const IncidentEquipmentUnitImpact({
    this.equipmentUnitId,
    this.equipmentUnitLocalUuid,
    this.boilerNumber,
    this.unitName,
    this.unitType = 'boiler',
    this.operatingMode,
    this.boilerStopped = false,
    this.powerLossPercent,
    this.powerLossMw,
    this.powerLossGcalH,
    this.rootCause,
  });

  /// Стабильный ключ агрегата для сопоставления в форме (работает и до загрузки паспорта).
  String get stableKey {
    if (equipmentUnitId != null && equipmentUnitId! > 0) {
      return 'id:$equipmentUnitId';
    }
    if (equipmentUnitLocalUuid != null && equipmentUnitLocalUuid!.isNotEmpty) {
      return 'uuid:$equipmentUnitLocalUuid';
    }
    if (boilerNumber != null && boilerNumber! > 0) {
      return 'boiler:$boilerNumber';
    }
    return 'name:${unitName ?? unitType}';
  }

  bool get isStopped => boilerStopped || operatingMode == 'stopped';

  String get displayName {
    if (unitName != null && unitName!.trim().isNotEmpty) return unitName!.trim();
    if (boilerNumber != null && boilerNumber! > 0) return 'Котёл №$boilerNumber';
    return EquipmentCatalogs.unitTypeLabels[unitType] ?? 'Агрегат';
  }

  bool matchesUnit(BoilerEquipmentUnitModel u) {
    if (equipmentUnitId != null && u.id != null && equipmentUnitId == u.id) {
      return true;
    }
    if (equipmentUnitLocalUuid != null &&
        equipmentUnitLocalUuid!.isNotEmpty &&
        equipmentUnitLocalUuid == u.localUuid) {
      return true;
    }
    if (unitType == 'boiler' &&
        u.isBoiler &&
        boilerNumber != null &&
        u.boilerNumber != null &&
        boilerNumber == u.boilerNumber) {
      return true;
    }
    return false;
  }

  bool matchesDefect(IncidentEquipmentDefectDraft d) {
    if (equipmentUnitId != null &&
        d.equipmentUnitId != null &&
        equipmentUnitId == d.equipmentUnitId) {
      return true;
    }
    if (equipmentUnitLocalUuid != null &&
        equipmentUnitLocalUuid!.isNotEmpty &&
        d.equipmentUnitLocalUuid == equipmentUnitLocalUuid) {
      return true;
    }
    if (d.unitKeyHint != null && d.unitKeyHint == stableKey) {
      return true;
    }
    if (boilerNumber != null && d.unitKeyHint == 'boiler:$boilerNumber') {
      return true;
    }
    return false;
  }

  factory IncidentEquipmentUnitImpact.fromJson(Map<String, dynamic> json) {
    final opMode = json['operating_mode']?.toString();
    final stopped = json['boiler_stopped'] == true || opMode == 'stopped';
    return IncidentEquipmentUnitImpact(
      equipmentUnitId: _toInt(json['equipment_unit_id']),
      equipmentUnitLocalUuid: json['equipment_unit_local_uuid']?.toString(),
      boilerNumber: _toInt(json['boiler_number']),
      unitName: json['unit_name']?.toString(),
      unitType: (json['unit_type'] ?? 'boiler').toString(),
      operatingMode: opMode ?? (stopped ? 'stopped' : null),
      boilerStopped: stopped,
      powerLossPercent: _toDouble(json['power_loss_percent']),
      powerLossMw: _toDouble(json['power_loss_mw']),
      powerLossGcalH: _toDouble(json['power_loss_gcal_h']),
      rootCause: json['root_cause']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'equipment_unit_id': ?equipmentUnitId,
        if (equipmentUnitLocalUuid != null && equipmentUnitLocalUuid!.isNotEmpty)
          'equipment_unit_local_uuid': equipmentUnitLocalUuid,
        'boiler_number': ?boilerNumber,
        if (unitName != null && unitName!.isNotEmpty) 'unit_name': unitName,
        'unit_type': unitType,
        if (operatingMode != null && operatingMode!.isNotEmpty)
          'operating_mode': operatingMode,
        'boiler_stopped': isStopped,
        if (powerLossPercent != null) 'power_loss_percent': powerLossPercent,
        if (powerLossMw != null) 'power_loss_mw': powerLossMw,
        if (powerLossGcalH != null) 'power_loss_gcal_h': powerLossGcalH,
        if (rootCause != null && rootCause!.isNotEmpty) 'root_cause': rootCause,
      };

  static const Object _keep = Object();

  IncidentEquipmentUnitImpact copyWith({
    Object? equipmentUnitId = _keep,
    Object? equipmentUnitLocalUuid = _keep,
    Object? boilerNumber = _keep,
    Object? unitName = _keep,
    String? unitType,
    Object? operatingMode = _keep,
    bool? boilerStopped,
    Object? powerLossPercent = _keep,
    Object? powerLossMw = _keep,
    Object? powerLossGcalH = _keep,
    Object? rootCause = _keep,
  }) {
    return IncidentEquipmentUnitImpact(
      equipmentUnitId: identical(equipmentUnitId, _keep)
          ? this.equipmentUnitId
          : equipmentUnitId as int?,
      equipmentUnitLocalUuid: identical(equipmentUnitLocalUuid, _keep)
          ? this.equipmentUnitLocalUuid
          : equipmentUnitLocalUuid as String?,
      boilerNumber: identical(boilerNumber, _keep)
          ? this.boilerNumber
          : boilerNumber as int?,
      unitName: identical(unitName, _keep) ? this.unitName : unitName as String?,
      unitType: unitType ?? this.unitType,
      operatingMode: identical(operatingMode, _keep)
          ? this.operatingMode
          : operatingMode as String?,
      boilerStopped: boilerStopped ?? this.boilerStopped,
      powerLossPercent: identical(powerLossPercent, _keep)
          ? this.powerLossPercent
          : powerLossPercent as double?,
      powerLossMw: identical(powerLossMw, _keep)
          ? this.powerLossMw
          : powerLossMw as double?,
      powerLossGcalH: identical(powerLossGcalH, _keep)
          ? this.powerLossGcalH
          : powerLossGcalH as double?,
      rootCause:
          identical(rootCause, _keep) ? this.rootCause : rootCause as String?,
    );
  }
}

/// Черновик дефекта для создания/редактирования инцидента (в т.ч. офлайн с local_uuid).
class IncidentEquipmentDefectDraft {
  final String localUuid;
  final int? equipmentUnitId;
  final String? equipmentUnitLocalUuid;
  final int? componentId;
  final String? componentLocalUuid;
  final String componentCategory;
  final String? customPartName;
  final bool addToPassport;
  final String failureMode;
  final String requiredAction;
  final String? defectNotes;
  final String? affectedProperty;
  final String? propertyBefore;
  final String? propertyAfter;
  final double? powerLossPercent;
  final double? powerLossMw;
  final String? urgency;
  final String? replacementNeededSpec;
  final double? replacementQuantity;
  // Подсказки для UI (не отправляются в POST, но видны в форме)
  final String? displaySlotName;
  final String? modelHint;
  final String? articleSkuHint;
  final String? unitKeyHint;

  const IncidentEquipmentDefectDraft({
    required this.localUuid,
    this.equipmentUnitId,
    this.equipmentUnitLocalUuid,
    this.componentId,
    this.componentLocalUuid,
    this.componentCategory = 'other',
    this.customPartName,
    this.addToPassport = false,
    this.failureMode = 'other',
    this.requiredAction = 'repair',
    this.defectNotes,
    this.affectedProperty,
    this.propertyBefore,
    this.propertyAfter,
    this.powerLossPercent,
    this.powerLossMw,
    this.urgency,
    this.replacementNeededSpec,
    this.replacementQuantity,
    this.displaySlotName,
    this.modelHint,
    this.articleSkuHint,
    this.unitKeyHint,
  });

  factory IncidentEquipmentDefectDraft.fromJson(Map<String, dynamic> json) {
    return IncidentEquipmentDefectDraft(
      localUuid: (json['local_uuid'] ?? '').toString(),
      equipmentUnitId: _toInt(json['equipment_unit_id']),
      equipmentUnitLocalUuid: json['equipment_unit_local_uuid']?.toString(),
      componentId: _toInt(json['component_id']),
      componentLocalUuid: json['component_local_uuid']?.toString(),
      componentCategory: (json['component_category'] ?? 'other').toString(),
      customPartName: json['custom_part_name']?.toString(),
      addToPassport: json['add_to_passport'] == true,
      failureMode: (json['failure_mode'] ?? 'other').toString(),
      requiredAction: (json['required_action'] ?? 'repair').toString(),
      defectNotes: json['defect_notes']?.toString(),
      affectedProperty: json['affected_property']?.toString(),
      propertyBefore: json['property_before']?.toString(),
      propertyAfter: json['property_after']?.toString(),
      powerLossPercent: _toDouble(json['power_loss_percent']),
      powerLossMw: _toDouble(json['power_loss_mw']),
      urgency: json['urgency']?.toString(),
      replacementNeededSpec: json['replacement_needed_spec']?.toString(),
      replacementQuantity: _toDouble(json['replacement_quantity']),
    );
  }

  Map<String, dynamic> toJson() => {
        'local_uuid': localUuid,
        'equipment_unit_id': ?equipmentUnitId,
        if (equipmentUnitLocalUuid != null && equipmentUnitLocalUuid!.isNotEmpty)
          'equipment_unit_local_uuid': equipmentUnitLocalUuid,
        'component_id': ?componentId,
        if (componentLocalUuid != null && componentLocalUuid!.isNotEmpty)
          'component_local_uuid': componentLocalUuid,
        'component_category': componentCategory,
        if (customPartName != null && customPartName!.isNotEmpty)
          'custom_part_name': customPartName,
        'add_to_passport': addToPassport,
        'failure_mode': failureMode,
        'required_action': requiredAction,
        if (defectNotes != null && defectNotes!.isNotEmpty)
          'defect_notes': defectNotes,
        if (affectedProperty != null && affectedProperty!.isNotEmpty)
          'affected_property': affectedProperty,
        if (propertyBefore != null && propertyBefore!.isNotEmpty)
          'property_before': propertyBefore,
        if (propertyAfter != null && propertyAfter!.isNotEmpty)
          'property_after': propertyAfter,
        if (powerLossPercent != null) 'power_loss_percent': powerLossPercent,
        if (powerLossMw != null) 'power_loss_mw': powerLossMw,
        if (urgency != null && urgency!.isNotEmpty) 'urgency': urgency,
        if (replacementNeededSpec != null && replacementNeededSpec!.isNotEmpty)
          'replacement_needed_spec': replacementNeededSpec,
        if (replacementQuantity != null && replacementQuantity! > 0)
          'replacement_quantity': replacementQuantity,
      };

  static const Object _keep = Object();

  IncidentEquipmentDefectDraft copyWith({
    int? equipmentUnitId,
    String? equipmentUnitLocalUuid,
    int? componentId,
    String? componentLocalUuid,
    String? componentCategory,
    String? customPartName,
    bool? addToPassport,
    String? failureMode,
    String? requiredAction,
    Object? defectNotes = _keep,
    Object? affectedProperty = _keep,
    Object? propertyBefore = _keep,
    Object? propertyAfter = _keep,
    Object? powerLossPercent = _keep,
    Object? powerLossMw = _keep,
    Object? urgency = _keep,
    Object? replacementNeededSpec = _keep,
    Object? replacementQuantity = _keep,
    String? displaySlotName,
    String? modelHint,
    String? articleSkuHint,
    String? unitKeyHint,
  }) {
    return IncidentEquipmentDefectDraft(
      localUuid: localUuid,
      equipmentUnitId: equipmentUnitId ?? this.equipmentUnitId,
      equipmentUnitLocalUuid:
          equipmentUnitLocalUuid ?? this.equipmentUnitLocalUuid,
      componentId: componentId ?? this.componentId,
      componentLocalUuid: componentLocalUuid ?? this.componentLocalUuid,
      componentCategory: componentCategory ?? this.componentCategory,
      customPartName: customPartName ?? this.customPartName,
      addToPassport: addToPassport ?? this.addToPassport,
      failureMode: failureMode ?? this.failureMode,
      requiredAction: requiredAction ?? this.requiredAction,
      defectNotes:
          identical(defectNotes, _keep) ? this.defectNotes : defectNotes as String?,
      affectedProperty: identical(affectedProperty, _keep)
          ? this.affectedProperty
          : affectedProperty as String?,
      propertyBefore: identical(propertyBefore, _keep)
          ? this.propertyBefore
          : propertyBefore as String?,
      propertyAfter: identical(propertyAfter, _keep)
          ? this.propertyAfter
          : propertyAfter as String?,
      powerLossPercent: identical(powerLossPercent, _keep)
          ? this.powerLossPercent
          : powerLossPercent as double?,
      powerLossMw: identical(powerLossMw, _keep)
          ? this.powerLossMw
          : powerLossMw as double?,
      urgency: identical(urgency, _keep) ? this.urgency : urgency as String?,
      replacementNeededSpec: identical(replacementNeededSpec, _keep)
          ? this.replacementNeededSpec
          : replacementNeededSpec as String?,
      replacementQuantity: identical(replacementQuantity, _keep)
          ? this.replacementQuantity
          : replacementQuantity as double?,
      displaySlotName: displaySlotName ?? this.displaySlotName,
      modelHint: modelHint ?? this.modelHint,
      articleSkuHint: articleSkuHint ?? this.articleSkuHint,
      unitKeyHint: unitKeyHint ?? this.unitKeyHint,
    );
  }
}

/// Офлайн-описание частичной потери мощности из активного инцидента
/// (для паритета `BoilerHouseEquipmentSummaryModel.computeOffline` с серверным `power_engine.py`).
class OfflineIncidentPowerImpact {
  final int? equipmentUnitId;
  final bool boilerStopped;
  final double? powerLossPercent;
  final double? powerLossMw;
  final double? powerLossGcalH;
  final List<IncidentEquipmentUnitImpact> unitImpacts;

  const OfflineIncidentPowerImpact({
    this.equipmentUnitId,
    this.boilerStopped = false,
    this.powerLossPercent,
    this.powerLossMw,
    this.powerLossGcalH,
    this.unitImpacts = const [],
  });
}

/// Сводка оборудования котельной + баланс мощности с подключёнными домами.
class BoilerHouseEquipmentSummaryModel {
  final int boilerHouseId;
  final int boilersTotal;
  final Map<String, int> boilersByStatus;
  final int groupsCount;
  final int componentsTotal;
  final double installedThermalPowerMw;
  final double installedThermalPowerGcalH;
  final double availableThermalPowerMw;
  final double availableThermalPowerGcalH;
  final double runningThermalPowerMw;
  final double runningThermalPowerGcalH;
  final int connectedHousesCount;
  final double housesHeatLoadHeatingGcalH;
  final double housesHeatLoadDhwGcalH;
  final double housesTotalHeatLoadGcalH;
  final double powerMarginGcalH;
  final double runningMarginGcalH;
  final double? loadCoveragePercent;
  final bool hasPowerDeficit;
  final bool needsStandbyStart;
  final int faultyComponentsCount;
  final int verificationsDue30dCount;
  final int verificationsOverdueCount;
  final List<BoilerEquipmentUnitModel> units;
  final List<EquipmentComponentModel> boilerHouseComponents;

  const BoilerHouseEquipmentSummaryModel({
    required this.boilerHouseId,
    this.boilersTotal = 0,
    this.boilersByStatus = const {},
    this.groupsCount = 0,
    this.componentsTotal = 0,
    this.installedThermalPowerMw = 0,
    this.installedThermalPowerGcalH = 0,
    this.availableThermalPowerMw = 0,
    this.availableThermalPowerGcalH = 0,
    this.runningThermalPowerMw = 0,
    this.runningThermalPowerGcalH = 0,
    this.connectedHousesCount = 0,
    this.housesHeatLoadHeatingGcalH = 0,
    this.housesHeatLoadDhwGcalH = 0,
    this.housesTotalHeatLoadGcalH = 0,
    this.powerMarginGcalH = 0,
    this.runningMarginGcalH = 0,
    this.loadCoveragePercent,
    this.hasPowerDeficit = false,
    this.needsStandbyStart = false,
    this.faultyComponentsCount = 0,
    this.verificationsDue30dCount = 0,
    this.verificationsOverdueCount = 0,
    this.units = const [],
    this.boilerHouseComponents = const [],
  });

  List<BoilerEquipmentUnitModel> get boilers =>
      units.where((u) => u.isBoiler).toList();

  List<BoilerEquipmentUnitModel> get groups =>
      units.where((u) => !u.isBoiler).toList();

  factory BoilerHouseEquipmentSummaryModel.fromJson(Map<String, dynamic> json) {
    final byStatusRaw = _toMap(json['boilers_by_status']);
    final byStatus = <String, int>{};
    for (final e in byStatusRaw.entries) {
      byStatus[e.key] = _toInt(e.value) ?? 0;
    }
    final unitsRaw = json['units'] is List ? json['units'] as List : const [];
    final bhCompsRaw = json['boiler_house_components'] is List
        ? json['boiler_house_components'] as List
        : const [];

    return BoilerHouseEquipmentSummaryModel(
      boilerHouseId: _toInt(json['boiler_house_id']) ?? 0,
      boilersTotal: _toInt(json['boilers_total']) ?? 0,
      boilersByStatus: byStatus,
      groupsCount: _toInt(json['groups_count']) ?? 0,
      componentsTotal: _toInt(json['components_total']) ?? 0,
      installedThermalPowerMw: _toDouble(json['installed_thermal_power_mw']) ?? 0,
      installedThermalPowerGcalH:
          _toDouble(json['installed_thermal_power_gcal_h']) ?? 0,
      availableThermalPowerMw: _toDouble(json['available_thermal_power_mw']) ?? 0,
      availableThermalPowerGcalH:
          _toDouble(json['available_thermal_power_gcal_h']) ?? 0,
      runningThermalPowerMw: _toDouble(json['running_thermal_power_mw']) ?? 0,
      runningThermalPowerGcalH:
          _toDouble(json['running_thermal_power_gcal_h']) ?? 0,
      connectedHousesCount: _toInt(json['connected_houses_count']) ?? 0,
      housesHeatLoadHeatingGcalH:
          _toDouble(json['houses_heat_load_heating_gcal_h']) ?? 0,
      housesHeatLoadDhwGcalH:
          _toDouble(json['houses_heat_load_dhw_gcal_h']) ?? 0,
      housesTotalHeatLoadGcalH:
          _toDouble(json['houses_total_heat_load_gcal_h']) ?? 0,
      powerMarginGcalH: _toDouble(json['power_margin_gcal_h']) ?? 0,
      runningMarginGcalH: _toDouble(json['running_margin_gcal_h']) ?? 0,
      loadCoveragePercent: _toDouble(json['load_coverage_percent']),
      hasPowerDeficit: json['has_power_deficit'] == true,
      needsStandbyStart: json['needs_standby_start'] == true,
      faultyComponentsCount: _toInt(json['faulty_components_count']) ?? 0,
      verificationsDue30dCount: _toInt(json['verifications_due_30d_count']) ?? 0,
      verificationsOverdueCount:
          _toInt(json['verifications_overdue_count']) ?? 0,
      units: unitsRaw
          .whereType<Map>()
          .map((e) =>
              BoilerEquipmentUnitModel.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      boilerHouseComponents: bhCompsRaw
          .whereType<Map>()
          .map((e) =>
              EquipmentComponentModel.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
    );
  }

  /// Офлайн-расчёт сводки котельной из локального кэша Drift
  /// (с вычетом частичных потерь мощности по активным инцидентам — паритет с `power_engine.py`).
  factory BoilerHouseEquipmentSummaryModel.computeOffline({
    required int boilerHouseId,
    required List<BoilerEquipmentUnitModel> units,
    required List<EquipmentComponentModel> components,
    required int connectedHousesCount,
    required double housesHeatLoadHeatingGcalH,
    required double housesHeatLoadDhwGcalH,
    List<OfflineIncidentPowerImpact> activeIncidentImpacts = const [],
  }) {
    final byStatus = <String, int>{
      'active': 0,
      'standby': 0,
      'maintenance': 0,
      'faulty': 0,
      'decommissioned': 0,
    };
    int boilersTotal = 0;
    int groupsCount = 0;
    double instMw = 0, instGcal = 0;
    double availMw = 0, availGcal = 0;
    double runMw = 0, runGcal = 0;

    // Считаем частичные потери мощности на котел / на всю котельную из активных инцидентов
    double unattachedPartialLossMw = 0.0;
    final partialImpactsByUnit = <String, List<({double? mw, double? gcal, double? pct})>>{};
    for (final inc in activeIncidentImpacts) {
      if (inc.unitImpacts.isNotEmpty) {
        for (final imp in inc.unitImpacts) {
          if (imp.isStopped) continue;
          final key = imp.equipmentUnitId != null
              ? 'id:${imp.equipmentUnitId}'
              : (imp.equipmentUnitLocalUuid != null && imp.equipmentUnitLocalUuid!.isNotEmpty
                  ? 'uuid:${imp.equipmentUnitLocalUuid}'
                  : (imp.boilerNumber != null ? 'num:${imp.boilerNumber}' : ''));
          if (key.isEmpty) {
            final loss = imp.powerLossMw ??
                (imp.powerLossGcalH != null ? gcalHToMw(imp.powerLossGcalH!) : 0.0);
            if (loss > 0) unattachedPartialLossMw += loss;
          } else {
            (partialImpactsByUnit[key] ??= []).add((
              mw: imp.powerLossMw,
              gcal: imp.powerLossGcalH,
              pct: imp.powerLossPercent,
            ));
          }
        }
      } else if (!inc.boilerStopped) {
        if (inc.equipmentUnitId != null) {
          (partialImpactsByUnit['id:${inc.equipmentUnitId}'] ??= []).add((
            mw: inc.powerLossMw,
            gcal: inc.powerLossGcalH,
            pct: inc.powerLossPercent,
          ));
        } else {
          final loss = inc.powerLossMw ??
              (inc.powerLossGcalH != null ? gcalHToMw(inc.powerLossGcalH!) : 0.0);
          if (loss > 0) unattachedPartialLossMw += loss;
        }
      }
    }

    for (final u in units) {
      if (u.isBoiler) {
        boilersTotal++;
        final st = byStatus.containsKey(u.status) ? u.status : 'active';
        byStatus[st] = (byStatus[st] ?? 0) + 1;
        final rMw = u.ratedThermalPowerMw ??
            (u.ratedThermalPowerGcalH != null
                ? gcalHToMw(u.ratedThermalPowerGcalH!)
                : 0.0);
        final rGcal = u.ratedThermalPowerGcalH ?? mwToGcalH(rMw);
        final aMw = u.actualThermalPowerMw ??
            (u.actualThermalPowerGcalH != null
                ? gcalHToMw(u.actualThermalPowerGcalH!)
                : rMw);

        // Вычитаем частичное снижение мощности этого котла по активным инцидентам
        double unitLossMw = 0.0;
        final unitKeys = <String>[
          if (u.id != null) 'id:${u.id}',
          if (u.localUuid.isNotEmpty) 'uuid:${u.localUuid}',
          if (u.boilerNumber != null) 'num:${u.boilerNumber}',
        ];
        final seenEntries = <({double? mw, double? gcal, double? pct})>{};
        for (final k in unitKeys) {
          for (final entry in partialImpactsByUnit[k] ?? const []) {
            if (!seenEntries.add(entry)) continue;
            if (entry.mw != null && entry.mw! > 0) {
              unitLossMw += entry.mw!;
            } else if (entry.gcal != null && entry.gcal! > 0) {
              unitLossMw += gcalHToMw(entry.gcal!);
            } else if (entry.pct != null && entry.pct! > 0 && aMw > 0) {
              unitLossMw += aMw * (entry.pct!.clamp(0.0, 100.0) / 100.0);
            }
          }
        }
        final effMw = (aMw - unitLossMw).clamp(0.0, aMw);
        final effGcal = unitLossMw > 0
            ? mwToGcalH(effMw)
            : (u.actualThermalPowerGcalH ?? mwToGcalH(aMw));

        if (u.status != 'decommissioned') {
          instMw += rMw;
          instGcal += rGcal;
        }
        if (u.status == 'active' || u.status == 'standby') {
          availMw += effMw;
          availGcal += effGcal;
        }
        if (u.status == 'active') {
          runMw += effMw;
          runGcal += effGcal;
        }
      } else {
        groupsCount++;
      }
    }

    if (unattachedPartialLossMw > 0) {
      availMw = (availMw - unattachedPartialLossMw).clamp(0.0, availMw);
      runMw = (runMw - unattachedPartialLossMw).clamp(0.0, runMw);
      availGcal = mwToGcalH(availMw);
      runGcal = mwToGcalH(runMw);
    }

    final activeComps = components.where((c) => !c.isArchived).toList();
    final faultyCount = activeComps.where((c) => c.status == 'faulty').length;
    final overdueCount =
        activeComps.where((c) => c.isVerificationOverdue).length;
    final due30Count = activeComps
        .where((c) => c.isVerificationOverdue || c.isVerificationDueSoon)
        .length;

    final totalLoad = housesHeatLoadHeatingGcalH + housesHeatLoadDhwGcalH;
    final margin = availGcal - totalLoad;
    final runMargin = runGcal - totalLoad;
    final coverage = totalLoad > 0 ? (availGcal / totalLoad) * 100.0 : null;

    return BoilerHouseEquipmentSummaryModel(
      boilerHouseId: boilerHouseId,
      boilersTotal: boilersTotal,
      boilersByStatus: byStatus,
      groupsCount: groupsCount,
      componentsTotal: activeComps.length,
      installedThermalPowerMw: double.parse(instMw.toStringAsFixed(3)),
      installedThermalPowerGcalH: double.parse(instGcal.toStringAsFixed(3)),
      availableThermalPowerMw: double.parse(availMw.toStringAsFixed(3)),
      availableThermalPowerGcalH: double.parse(availGcal.toStringAsFixed(3)),
      runningThermalPowerMw: double.parse(runMw.toStringAsFixed(3)),
      runningThermalPowerGcalH: double.parse(runGcal.toStringAsFixed(3)),
      connectedHousesCount: connectedHousesCount,
      housesHeatLoadHeatingGcalH:
          double.parse(housesHeatLoadHeatingGcalH.toStringAsFixed(3)),
      housesHeatLoadDhwGcalH:
          double.parse(housesHeatLoadDhwGcalH.toStringAsFixed(3)),
      housesTotalHeatLoadGcalH: double.parse(totalLoad.toStringAsFixed(3)),
      powerMarginGcalH: double.parse(margin.toStringAsFixed(3)),
      runningMarginGcalH: double.parse(runMargin.toStringAsFixed(3)),
      loadCoveragePercent:
          coverage != null ? double.parse(coverage.toStringAsFixed(1)) : null,
      hasPowerDeficit: totalLoad > 0 && availGcal < totalLoad,
      needsStandbyStart:
          totalLoad > 0 && runGcal < totalLoad && availGcal >= totalLoad,
      faultyComponentsCount: faultyCount,
      verificationsDue30dCount: due30Count,
      verificationsOverdueCount: overdueCount,
      units: units,
      boilerHouseComponents:
          activeComps.where((c) => c.equipmentUnitId == null).toList(),
    );
  }
}

/// Подробная карточка одного котла / группы.
class EquipmentUnitDetailModel {
  final BoilerEquipmentUnitModel unit;
  final List<EquipmentComponentModel> components;
  final List<EquipmentDocumentModel> documents;
  final List<EquipmentChangeLogModel> changeLogs;

  const EquipmentUnitDetailModel({
    required this.unit,
    this.components = const [],
    this.documents = const [],
    this.changeLogs = const [],
  });

  EquipmentDocumentModel? get primarySchematic {
    for (final d in documents) {
      if (d.isPrimarySchematic && d.isImage) return d;
    }
    for (final d in documents) {
      if (d.isImage) return d;
    }
    return null;
  }

  factory EquipmentUnitDetailModel.fromJson(Map<String, dynamic> json) {
    return EquipmentUnitDetailModel(
      unit: BoilerEquipmentUnitModel.fromJson(_toMap(json['unit'])),
      components: (json['components'] is List ? json['components'] as List : const [])
          .whereType<Map>()
          .map((e) =>
              EquipmentComponentModel.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      documents: (json['documents'] is List ? json['documents'] as List : const [])
          .whereType<Map>()
          .map((e) =>
              EquipmentDocumentModel.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      changeLogs: (json['change_logs'] is List ? json['change_logs'] as List : const [])
          .whereType<Map>()
          .map((e) =>
              EquipmentChangeLogModel.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
    );
  }
}

/// Ответ на транзакционную замену / модернизацию запчасти.
class ComponentReplaceResponseModel {
  final EquipmentComponentModel oldComponent;
  final EquipmentComponentModel newComponent;
  final EquipmentChangeLogModel changeLog;
  final BoilerEquipmentUnitModel? updatedUnit;
  final List<int> resolvedDefectIds;
  final Map<String, dynamic> powerImpact;

  const ComponentReplaceResponseModel({
    required this.oldComponent,
    required this.newComponent,
    required this.changeLog,
    this.updatedUnit,
    this.resolvedDefectIds = const [],
    this.powerImpact = const {},
  });

  factory ComponentReplaceResponseModel.fromJson(Map<String, dynamic> json) {
    return ComponentReplaceResponseModel(
      oldComponent: EquipmentComponentModel.fromJson(_toMap(json['old_component'])),
      newComponent: EquipmentComponentModel.fromJson(_toMap(json['new_component'])),
      changeLog: EquipmentChangeLogModel.fromJson(_toMap(json['change_log'])),
      updatedUnit: json['updated_unit'] is Map
          ? BoilerEquipmentUnitModel.fromJson(_toMap(json['updated_unit']))
          : null,
      resolvedDefectIds: (json['resolved_defect_ids'] is List
              ? json['resolved_defect_ids'] as List
              : const [])
          .map((e) => _toInt(e) ?? 0)
          .where((id) => id > 0)
          .toList(),
      powerImpact: _toMap(json['power_impact']),
    );
  }
}

/// Ответ на пакетную синхронизацию оборудования.
class EquipmentBatchSyncResult {
  final Map<String, int> unitIdMap;
  final Map<String, int> componentIdMap;
  final List<BoilerEquipmentUnitModel> units;
  final List<EquipmentComponentModel> components;
  final List<int> deletedUnitIds;
  final List<int> deletedComponentIds;

  const EquipmentBatchSyncResult({
    this.unitIdMap = const {},
    this.componentIdMap = const {},
    this.units = const [],
    this.components = const [],
    this.deletedUnitIds = const [],
    this.deletedComponentIds = const [],
  });

  factory EquipmentBatchSyncResult.fromJson(Map<String, dynamic> json) {
    final uMap = <String, int>{};
    for (final e in _toMap(json['unit_id_map']).entries) {
      final v = _toInt(e.value);
      if (v != null) uMap[e.key] = v;
    }
    final cMap = <String, int>{};
    for (final e in _toMap(json['component_id_map']).entries) {
      final v = _toInt(e.value);
      if (v != null) cMap[e.key] = v;
    }
    return EquipmentBatchSyncResult(
      unitIdMap: uMap,
      componentIdMap: cMap,
      units: (json['units'] is List ? json['units'] as List : const [])
          .whereType<Map>()
          .map((e) =>
              BoilerEquipmentUnitModel.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      components:
          (json['components'] is List ? json['components'] as List : const [])
              .whereType<Map>()
              .map((e) =>
                  EquipmentComponentModel.fromJson(Map<String, dynamic>.from(e)))
              .toList(),
      deletedUnitIds: (json['deleted_unit_ids'] is List
              ? json['deleted_unit_ids'] as List
              : const [])
          .map((e) => _toInt(e) ?? 0)
          .where((id) => id > 0)
          .toList(),
      deletedComponentIds: (json['deleted_component_ids'] is List
              ? json['deleted_component_ids'] as List
              : const [])
          .map((e) => _toInt(e) ?? 0)
          .where((id) => id > 0)
          .toList(),
    );
  }
}
