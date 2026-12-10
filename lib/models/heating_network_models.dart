/// Доменные модели и справочники ГИС-графа тепловых сетей (СП 124.13330.2012, ГОСТ 30732-2020).
///
/// ВАЖНО: чистый кроссплатформенный Dart — 100% совместим с Flutter Web.
library;

import 'package:latlong2/latlong.dart';

/// Стандартный ряд условных диаметров (Ду / DN, мм).
const List<int> kAllowedDnMm = [
  25, 32, 40, 50, 65, 80, 100, 125, 150, 200,
  250, 300, 350, 400, 500, 600, 700, 800, 1000,
];

/// Быстрый ряд чипов диаметров для полевого ввода (5–6 кликов).
const List<int> kQuickDnMm = [32, 50, 65, 80, 100, 125, 150, 200, 250, 300, 400, 500];

/// Допустимая трубность схемы прокладки.
const List<int> kAllowedPipeCounts = [1, 2, 4];

enum NetworkNodeType {
  boilerHouse('boiler_house', 'Котельная / ЦТП', 'Источник'),
  heatChamber('heat_chamber', 'Тепловая камера (ТК)', 'ТК'),
  pavilion('pavilion', 'Тепловой павильон', 'Пав.'),
  junction('junction', 'Узел перехода (Стык)', 'Стык'),
  tee('tee', 'Бескамерный тройник', 'Тройник'),
  buildingEntry('building_entry', 'Ввод в дом', 'Ввод');

  final String wire;
  final String title;
  final String shortTitle;
  const NetworkNodeType(this.wire, this.title, this.shortTitle);

  static NetworkNodeType fromWire(String? raw) {
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return NetworkNodeType.junction;
  }
}

enum NetworkNodeCondition {
  good('good', 'Хорошее'),
  satisfactory('satisfactory', 'Удовлетворительное'),
  dilapidated('dilapidated', 'Ветхое'),
  critical('critical', 'Аварийное');

  final String wire;
  final String title;
  const NetworkNodeCondition(this.wire, this.title);

  static NetworkNodeCondition? fromWire(String? raw) {
    if (raw == null) return null;
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return null;
  }
}

enum ValveType {
  gateValve('gate_valve', 'Задвижка клиновая'),
  ballValve('ball_valve', 'Шаровой кран'),
  butterflyValve('butterfly_valve', 'Поворотный затвор');

  final String wire;
  final String title;
  const ValveType(this.wire, this.title);

  static ValveType fromWire(String? raw) {
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return ValveType.gateValve;
  }
}

enum ValveState {
  holds('holds', 'Держит'),
  leaks('leaks', 'Пропускает'),
  stuck('stuck', 'Закисла');

  final String wire;
  final String title;
  const ValveState(this.wire, this.title);

  static ValveState fromWire(String? raw) {
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return ValveState.holds;
  }
}

enum ChamberStructureState {
  normal('normal', 'Сухая / исправна'),
  flooded('flooded', 'Затоплена'),
  slabDamaged('slab_damaged', 'Разрушена плита');

  final String wire;
  final String title;
  const ChamberStructureState(this.wire, this.title);

  static ChamberStructureState fromWire(String? raw) {
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return ChamberStructureState.normal;
  }
}

enum NetworkRole {
  trunk('trunk', 'Магистральная', 'Магистраль'),
  distribution('distribution', 'Распределительная', 'Квартальная'),
  branch('branch', 'Ввод к дому', 'Ввод');

  final String wire;
  final String title;
  final String shortTitle;
  const NetworkRole(this.wire, this.title, this.shortTitle);

  static NetworkRole fromWire(String? raw) {
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return NetworkRole.distribution;
  }
}

enum PipeMaterial {
  steelWelded('steel_welded', 'Сталь электросварная', 'Сталь э/с'),
  steelSeamless('steel_seamless', 'Сталь бесшовная', 'Сталь б/ш'),
  pexFlex('pex_flex', 'Полимер PEX (Изопрофлекс)', 'PEX'),
  stainlessCorrugated('stainless_corrugated', 'Гофрированная нержавейка', 'Нерж.'),
  pp('pp', 'Полипропилен (ГВС)', 'ПП');

  final String wire;
  final String title;
  final String shortTitle;
  const PipeMaterial(this.wire, this.title, this.shortTitle);

  static PipeMaterial? fromWire(String? raw) {
    if (raw == null) return null;
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return null;
  }
}

enum InsulationType {
  ppuPe('ppu_pe', 'ППУ-ПЭ (полиэтилен)', 'ППУ-ПЭ'),
  ppuOc('ppu_oc', 'ППУ-ОЦ (оцинковка)', 'ППУ-ОЦ'),
  ppm('ppm', 'ППМ-изоляция', 'ППМ'),
  mineralWool('mineral_wool', 'Минвата / стекловата', 'Минвата'),
  apb('apb', 'Армопенобетон', 'АПБ'),
  none('none', 'Без изоляции', 'Без изол.');

  final String wire;
  final String title;
  final String shortTitle;
  const InsulationType(this.wire, this.title, this.shortTitle);

  static InsulationType? fromWire(String? raw) {
    if (raw == null) return null;
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return null;
  }
}

enum LayingMethod {
  channelless('channelless', 'Подземная бесканальная', 'Бескан.'),
  channel('channel', 'Подземная канальная (ж/б лоток)', 'Канал'),
  tunnel('tunnel', 'Проходной тоннель', 'Тоннель'),
  aboveground('aboveground', 'Надземная (на опорах)', 'Надзем.'),
  basement('basement', 'Транзит по подвалу', 'Подвал');

  final String wire;
  final String title;
  final String shortTitle;
  const LayingMethod(this.wire, this.title, this.shortTitle);

  static LayingMethod fromWire(String? raw) {
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return LayingMethod.channelless;
  }
}

enum OdkStatus {
  working('working', 'Есть (исправна)'),
  faulty('faulty', 'Есть (неисправна)'),
  none('none', 'Отсутствует');

  final String wire;
  final String title;
  const OdkStatus(this.wire, this.title);

  static OdkStatus fromWire(String? raw) {
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return OdkStatus.none;
  }
}

enum SurfaceType {
  asphalt('asphalt', 'Асфальт (дорога)'),
  tiles('tiles', 'Тротуар (плитка)'),
  lawn('lawn', 'Газон'),
  dirt('dirt', 'Грунт');

  final String wire;
  final String title;
  const SurfaceType(this.wire, this.title);

  static SurfaceType? fromWire(String? raw) {
    if (raw == null) return null;
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return null;
  }
}

enum SegmentCondition {
  excellent('excellent', 'Отличное'),
  satisfactory('satisfactory', 'Удовлетворительное'),
  dilapidated('dilapidated', 'Ветхое'),
  preEmergency('pre_emergency', 'Предаварийное');

  final String wire;
  final String title;
  const SegmentCondition(this.wire, this.title);

  static SegmentCondition? fromWire(String? raw) {
    if (raw == null) return null;
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return null;
  }
}

enum PressureClass {
  light('L_1.0', 'Лёгкий (до 1,0 МПа)'),
  medium('M_1.6', 'Средний (до 1,6 МПа)'),
  heavy('H_2.5', 'Тяжёлый (до 2,5 МПа)');

  final String wire;
  final String title;
  const PressureClass(this.wire, this.title);

  static PressureClass? fromWire(String? raw) {
    if (raw == null) return null;
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return null;
  }
}

enum TempSchedule {
  t95('95/70', '95/70 °C'),
  t115('115/70', '115/70 °C'),
  t130('130/70', '130/70 °C'),
  t150('150/70', '150/70 °C');

  final String wire;
  final String title;
  const TempSchedule(this.wire, this.title);

  static TempSchedule? fromWire(String? raw) {
    if (raw == null) return null;
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return null;
  }
}

enum OwnerBalance {
  rso('rso', 'Собственность РСО'),
  municipal('municipal', 'Аренда (муниципальные)'),
  ownerless('ownerless', 'Бесхозяйные'),
  ukTszh('uk_tszh', 'Баланс УК / ТСЖ');

  final String wire;
  final String title;
  const OwnerBalance(this.wire, this.title);

  static OwnerBalance? fromWire(String? raw) {
    if (raw == null) return null;
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return null;
  }
}

class ValveItem {
  final String id;
  final ValveType type;
  final int dnMm;
  final ValveState state;
  final bool isOpen;
  final String? label;

  const ValveItem({
    required this.id,
    required this.type,
    required this.dnMm,
    this.state = ValveState.holds,
    this.isOpen = true,
    this.label,
  });

  factory ValveItem.fromJson(Map<String, dynamic> json) {
    return ValveItem(
      id: (json['id'] ?? '').toString(),
      type: ValveType.fromWire(json['type']?.toString()),
      dnMm: _toInt(json['dn_mm']) ?? 100,
      state: ValveState.fromWire(json['state']?.toString()),
      isOpen: json['is_open'] == null ? true : json['is_open'] == true,
      label: json['label']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type.wire,
        'dn_mm': dnMm,
        'state': state.wire,
        'is_open': isOpen,
        if (label != null && label!.isNotEmpty) 'label': label,
      };

  ValveItem copyWith({
    String? id,
    ValveType? type,
    int? dnMm,
    ValveState? state,
    bool? isOpen,
    String? label,
  }) {
    return ValveItem(
      id: id ?? this.id,
      type: type ?? this.type,
      dnMm: dnMm ?? this.dnMm,
      state: state ?? this.state,
      isOpen: isOpen ?? this.isOpen,
      label: label ?? this.label,
    );
  }
}

class NodeEquipment {
  final bool hasDrains;
  final bool hasAirVents;
  final bool hasGauges;
  final ChamberStructureState structureState;

  const NodeEquipment({
    this.hasDrains = false,
    this.hasAirVents = false,
    this.hasGauges = false,
    this.structureState = ChamberStructureState.normal,
  });

  factory NodeEquipment.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const NodeEquipment();
    return NodeEquipment(
      hasDrains: json['has_drains'] == true,
      hasAirVents: json['has_air_vents'] == true,
      hasGauges: json['has_gauges'] == true,
      structureState: ChamberStructureState.fromWire(json['structure_state']?.toString()),
    );
  }

  Map<String, dynamic> toJson() => {
        'has_drains': hasDrains,
        'has_air_vents': hasAirVents,
        'has_gauges': hasGauges,
        'structure_state': structureState.wire,
      };

  NodeEquipment copyWith({
    bool? hasDrains,
    bool? hasAirVents,
    bool? hasGauges,
    ChamberStructureState? structureState,
  }) {
    return NodeEquipment(
      hasDrains: hasDrains ?? this.hasDrains,
      hasAirVents: hasAirVents ?? this.hasAirVents,
      hasGauges: hasGauges ?? this.hasGauges,
      structureState: structureState ?? this.structureState,
    );
  }
}

class NetworkNodeModel {
  final int? backendId;
  final String localUuid;
  final NetworkNodeType nodeType;
  final String? name;
  final int? boilerHouseId;
  final int? locationId;
  final double latitude;
  final double longitude;
  final List<ValveItem> valves;
  final NodeEquipment equipment;
  final NetworkNodeCondition? condition;
  final String? notes;
  final int photosCount;
  final String syncStatus; // 'synced' | 'pending' | 'failed'
  final String? createdAt;
  final String? updatedAt;
  final bool isDeleted;

  const NetworkNodeModel({
    this.backendId,
    required this.localUuid,
    required this.nodeType,
    this.name,
    this.boilerHouseId,
    this.locationId,
    required this.latitude,
    required this.longitude,
    this.valves = const [],
    this.equipment = const NodeEquipment(),
    this.condition,
    this.notes,
    this.photosCount = 0,
    this.syncStatus = 'synced',
    this.createdAt,
    this.updatedAt,
    this.isDeleted = false,
  });

  LatLng get latLng => LatLng(latitude, longitude);
  bool get isPendingSync => syncStatus != 'synced';
  bool get hasClosedValves => valves.any((v) => !v.isOpen);
  bool get isFullyClosedByValves =>
      valves.isNotEmpty && valves.every((v) => !v.isOpen && v.state == ValveState.holds);

  String get displayName {
    final trimmed = (name ?? '').trim();
    if (trimmed.isNotEmpty) return trimmed;
    return nodeType.shortTitle;
  }

  factory NetworkNodeModel.fromJson(Map<String, dynamic> json, {String syncStatus = 'synced'}) {
    final rawValves = json['valves_data'];
    final valves = <ValveItem>[];
    if (rawValves is List) {
      for (final item in rawValves) {
        if (item is Map) {
          valves.add(ValveItem.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    final rawEquip = json['equipment_data'];
    final equipment = rawEquip is Map
        ? NodeEquipment.fromJson(Map<String, dynamic>.from(rawEquip))
        : const NodeEquipment();

    return NetworkNodeModel(
      backendId: _toInt(json['id']),
      localUuid: (json['local_uuid'] ?? '').toString(),
      nodeType: NetworkNodeType.fromWire(json['node_type']?.toString()),
      name: json['name']?.toString(),
      boilerHouseId: _toInt(json['boiler_house_id']),
      locationId: _toInt(json['location_id']),
      latitude: _toDouble(json['latitude']) ?? 0.0,
      longitude: _toDouble(json['longitude']) ?? 0.0,
      valves: valves,
      equipment: equipment,
      condition: NetworkNodeCondition.fromWire(json['condition']?.toString()),
      notes: json['notes']?.toString(),
      photosCount: _toInt(json['photos_count']) ?? 0,
      syncStatus: syncStatus,
      createdAt: json['created_at']?.toString(),
      updatedAt: json['updated_at']?.toString(),
      isDeleted: json['deleted_at'] != null,
    );
  }

  Map<String, dynamic> toBatchJson() => {
        'local_uuid': localUuid,
        'node_type': nodeType.wire,
        if (name != null) 'name': name,
        if (boilerHouseId != null) 'boiler_house_id': boilerHouseId,
        if (locationId != null) 'location_id': locationId,
        'latitude': latitude,
        'longitude': longitude,
        'valves_data': valves.map((v) => v.toJson()).toList(),
        'equipment_data': equipment.toJson(),
        if (condition != null) 'condition': condition!.wire,
        if (notes != null) 'notes': notes,
      };

  NetworkNodeModel copyWith({
    int? backendId,
    String? localUuid,
    NetworkNodeType? nodeType,
    String? name,
    int? boilerHouseId,
    int? locationId,
    double? latitude,
    double? longitude,
    List<ValveItem>? valves,
    NodeEquipment? equipment,
    NetworkNodeCondition? condition,
    String? notes,
    int? photosCount,
    String? syncStatus,
    String? createdAt,
    String? updatedAt,
    bool? isDeleted,
  }) {
    return NetworkNodeModel(
      backendId: backendId ?? this.backendId,
      localUuid: localUuid ?? this.localUuid,
      nodeType: nodeType ?? this.nodeType,
      name: name ?? this.name,
      boilerHouseId: boilerHouseId ?? this.boilerHouseId,
      locationId: locationId ?? this.locationId,
      latitude: latitude ?? this.latitude,
      longitude: longitude ?? this.longitude,
      valves: valves ?? this.valves,
      equipment: equipment ?? this.equipment,
      condition: condition ?? this.condition,
      notes: notes ?? this.notes,
      photosCount: photosCount ?? this.photosCount,
      syncStatus: syncStatus ?? this.syncStatus,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      isDeleted: isDeleted ?? this.isDeleted,
    );
  }
}

class PipeSegmentModel {
  final int? backendId;
  final String localUuid;
  final int? boilerHouseId;
  final int? startNodeId;
  final int? endNodeId;
  final int? parentSegmentId;
  final String? parentSegmentLocalUuid;
  final String startNodeLocalUuid;
  final String endNodeLocalUuid;
  final String? name;
  final List<LatLng> coordinates;
  final double calculatedLengthM;
  final double? manualLengthM;
  final NetworkRole networkRole;
  final int pipeCount;
  final int? dnSupplyMm;
  final int? dnReturnMm;
  final double? wallThicknessMm;
  final PipeMaterial? material;
  final InsulationType? insulationType;
  final LayingMethod layingMethod;
  final OdkStatus hasOdk;
  final double? depthM;
  final SurfaceType? surfaceType;
  final int? installYear;
  final int? overhaulYear;
  final SegmentCondition? conditionStatus;
  final int? wearPercent;
  final PressureClass? pressureClass;
  final TempSchedule? tempSchedule;
  final OwnerBalance? ownerBalance;
  final bool isDraft;
  final String? notes;
  final int photosCount;
  final int incidentsCount3y;
  final String syncStatus; // 'synced' | 'pending' | 'failed'
  final String? createdAt;
  final String? updatedAt;
  final bool isDeleted;

  const PipeSegmentModel({
    this.backendId,
    required this.localUuid,
    this.boilerHouseId,
    this.startNodeId,
    this.endNodeId,
    this.parentSegmentId,
    this.parentSegmentLocalUuid,
    required this.startNodeLocalUuid,
    required this.endNodeLocalUuid,
    this.name,
    required this.coordinates,
    required this.calculatedLengthM,
    this.manualLengthM,
    this.networkRole = NetworkRole.distribution,
    this.pipeCount = 2,
    this.dnSupplyMm,
    this.dnReturnMm,
    this.wallThicknessMm,
    this.material,
    this.insulationType,
    this.layingMethod = LayingMethod.channelless,
    this.hasOdk = OdkStatus.none,
    this.depthM,
    this.surfaceType,
    this.installYear,
    this.overhaulYear,
    this.conditionStatus,
    this.wearPercent,
    this.pressureClass,
    this.tempSchedule,
    this.ownerBalance,
    this.isDraft = false,
    this.notes,
    this.photosCount = 0,
    this.incidentsCount3y = 0,
    this.syncStatus = 'synced',
    this.createdAt,
    this.updatedAt,
    this.isDeleted = false,
  });

  double get effectiveLengthM => manualLengthM ?? calculatedLengthM;
  double get singlePipeLengthM => double.parse((effectiveLengthM * pipeCount).toStringAsFixed(2));
  bool get isPendingSync => syncStatus != 'synced';

  /// Компактная этикетка для отрисовки вдоль линии на zoom >= 16: `Ду150 • ППУ-ПЭ • 2019`.
  String get shortMapLabel {
    final parts = <String>[];
    if (dnSupplyMm != null) {
      if (dnReturnMm != null && dnReturnMm != dnSupplyMm) {
        parts.add('Ду$dnSupplyMm/$dnReturnMm');
      } else {
        parts.add('Ду$dnSupplyMm');
      }
    }
    if (material == PipeMaterial.pexFlex) {
      parts.add('PEX');
    } else if (insulationType != null) {
      parts.add(insulationType!.shortTitle);
    } else if (material != null) {
      parts.add(material!.shortTitle);
    }
    if (installYear != null) {
      parts.add('$installYear');
    }
    if (parts.isEmpty) {
      return isDraft ? 'Черновик (${effectiveLengthM.round()} м)' : '${effectiveLengthM.round()} м';
    }
    return parts.join(' • ');
  }

  /// Расчётный возраст трубы (лет) на базе года капремонта или прокладки.
  int? ageYears([int? currentYear]) {
    final baseYear = overhaulYear ?? installYear;
    if (baseYear == null) return null;
    final nowY = currentYear ?? DateTime.now().year;
    final diff = nowY - baseYear;
    return diff < 0 ? 0 : diff;
  }

  factory PipeSegmentModel.fromJson(Map<String, dynamic> json, {String syncStatus = 'synced'}) {
    final rawCoords = json['coordinates'];
    final coords = <LatLng>[];
    if (rawCoords is List) {
      for (final p in rawCoords) {
        if (p is List && p.length >= 2) {
          final lat = _toDouble(p[0]);
          final lon = _toDouble(p[1]);
          if (lat != null && lon != null) {
            coords.add(LatLng(lat, lon));
          }
        }
      }
    }

    return PipeSegmentModel(
      backendId: _toInt(json['id']),
      localUuid: (json['local_uuid'] ?? '').toString(),
      boilerHouseId: _toInt(json['boiler_house_id']),
      startNodeId: _toInt(json['start_node_id']),
      endNodeId: _toInt(json['end_node_id']),
      parentSegmentId: _toInt(json['parent_segment_id']),
      parentSegmentLocalUuid: json['parent_segment_local_uuid']?.toString(),
      startNodeLocalUuid: (json['start_node_local_uuid'] ?? '').toString(),
      endNodeLocalUuid: (json['end_node_local_uuid'] ?? '').toString(),
      name: json['name']?.toString(),
      coordinates: coords,
      calculatedLengthM: _toDouble(json['calculated_length_m']) ?? 0.0,
      manualLengthM: _toDouble(json['manual_length_m']),
      networkRole: NetworkRole.fromWire(json['network_role']?.toString()),
      pipeCount: _toInt(json['pipe_count']) ?? 2,
      dnSupplyMm: _toInt(json['dn_supply_mm']),
      dnReturnMm: _toInt(json['dn_return_mm']),
      wallThicknessMm: _toDouble(json['wall_thickness_mm']),
      material: PipeMaterial.fromWire(json['material']?.toString()),
      insulationType: InsulationType.fromWire(json['insulation_type']?.toString()),
      layingMethod: LayingMethod.fromWire(json['laying_method']?.toString()),
      hasOdk: OdkStatus.fromWire(json['has_odk']?.toString()),
      depthM: _toDouble(json['depth_m']),
      surfaceType: SurfaceType.fromWire(json['surface_type']?.toString()),
      installYear: _toInt(json['install_year']),
      overhaulYear: _toInt(json['overhaul_year']),
      conditionStatus: SegmentCondition.fromWire(json['condition_status']?.toString()),
      wearPercent: _toInt(json['wear_percent']),
      pressureClass: PressureClass.fromWire(json['pressure_class']?.toString()),
      tempSchedule: TempSchedule.fromWire(json['temp_schedule']?.toString()),
      ownerBalance: OwnerBalance.fromWire(json['owner_balance']?.toString()),
      isDraft: json['is_draft'] == true,
      notes: json['notes']?.toString(),
      photosCount: _toInt(json['photos_count']) ?? 0,
      incidentsCount3y: _toInt(json['incidents_count_3y']) ?? 0,
      syncStatus: syncStatus,
      createdAt: json['created_at']?.toString(),
      updatedAt: json['updated_at']?.toString(),
      isDeleted: json['deleted_at'] != null,
    );
  }

  Map<String, dynamic> toBatchJson() => {
        'local_uuid': localUuid,
        if (boilerHouseId != null) 'boiler_house_id': boilerHouseId,
        if (startNodeId != null && startNodeId! > 0) 'start_node_id': startNodeId,
        if (endNodeId != null && endNodeId! > 0) 'end_node_id': endNodeId,
        if (parentSegmentId != null && parentSegmentId! > 0) 'parent_segment_id': parentSegmentId,
        if (parentSegmentLocalUuid != null && parentSegmentLocalUuid!.isNotEmpty)
          'parent_segment_local_uuid': parentSegmentLocalUuid,
        if (startNodeLocalUuid.isNotEmpty) 'start_node_local_uuid': startNodeLocalUuid,
        if (endNodeLocalUuid.isNotEmpty) 'end_node_local_uuid': endNodeLocalUuid,
        if (name != null) 'name': name,
        'coordinates': coordinates.map((p) => [p.latitude, p.longitude]).toList(),
        if (manualLengthM != null) 'manual_length_m': manualLengthM,
        'network_role': networkRole.wire,
        'pipe_count': pipeCount,
        if (dnSupplyMm != null) 'dn_supply_mm': dnSupplyMm,
        if (dnReturnMm != null) 'dn_return_mm': dnReturnMm,
        if (wallThicknessMm != null) 'wall_thickness_mm': wallThicknessMm,
        if (material != null) 'material': material!.wire,
        if (insulationType != null) 'insulation_type': insulationType!.wire,
        'laying_method': layingMethod.wire,
        'has_odk': hasOdk.wire,
        if (depthM != null) 'depth_m': depthM,
        if (surfaceType != null) 'surface_type': surfaceType!.wire,
        if (installYear != null) 'install_year': installYear,
        if (overhaulYear != null) 'overhaul_year': overhaulYear,
        if (conditionStatus != null) 'condition_status': conditionStatus!.wire,
        if (wearPercent != null) 'wear_percent': wearPercent,
        if (pressureClass != null) 'pressure_class': pressureClass!.wire,
        if (tempSchedule != null) 'temp_schedule': tempSchedule!.wire,
        if (ownerBalance != null) 'owner_balance': ownerBalance!.wire,
        'is_draft': isDraft,
        if (notes != null) 'notes': notes,
      };

  PipeSegmentModel copyWith({
    int? backendId,
    String? localUuid,
    int? boilerHouseId,
    int? startNodeId,
    int? endNodeId,
    int? parentSegmentId,
    String? parentSegmentLocalUuid,
    String? startNodeLocalUuid,
    String? endNodeLocalUuid,
    String? name,
    List<LatLng>? coordinates,
    double? calculatedLengthM,
    double? manualLengthM,
    bool clearManualLength = false,
    NetworkRole? networkRole,
    int? pipeCount,
    int? dnSupplyMm,
    int? dnReturnMm,
    bool clearDnReturn = false,
    double? wallThicknessMm,
    PipeMaterial? material,
    InsulationType? insulationType,
    LayingMethod? layingMethod,
    OdkStatus? hasOdk,
    double? depthM,
    SurfaceType? surfaceType,
    int? installYear,
    int? overhaulYear,
    SegmentCondition? conditionStatus,
    int? wearPercent,
    PressureClass? pressureClass,
    TempSchedule? tempSchedule,
    OwnerBalance? ownerBalance,
    bool? isDraft,
    String? notes,
    int? photosCount,
    int? incidentsCount3y,
    String? syncStatus,
    String? createdAt,
    String? updatedAt,
    bool? isDeleted,
  }) {
    return PipeSegmentModel(
      backendId: backendId ?? this.backendId,
      localUuid: localUuid ?? this.localUuid,
      boilerHouseId: boilerHouseId ?? this.boilerHouseId,
      startNodeId: startNodeId ?? this.startNodeId,
      endNodeId: endNodeId ?? this.endNodeId,
      parentSegmentId: parentSegmentId ?? this.parentSegmentId,
      parentSegmentLocalUuid: parentSegmentLocalUuid ?? this.parentSegmentLocalUuid,
      startNodeLocalUuid: startNodeLocalUuid ?? this.startNodeLocalUuid,
      endNodeLocalUuid: endNodeLocalUuid ?? this.endNodeLocalUuid,
      name: name ?? this.name,
      coordinates: coordinates ?? this.coordinates,
      calculatedLengthM: calculatedLengthM ?? this.calculatedLengthM,
      manualLengthM: clearManualLength ? null : (manualLengthM ?? this.manualLengthM),
      networkRole: networkRole ?? this.networkRole,
      pipeCount: pipeCount ?? this.pipeCount,
      dnSupplyMm: dnSupplyMm ?? this.dnSupplyMm,
      dnReturnMm: clearDnReturn ? null : (dnReturnMm ?? this.dnReturnMm),
      wallThicknessMm: wallThicknessMm ?? this.wallThicknessMm,
      material: material ?? this.material,
      insulationType: insulationType ?? this.insulationType,
      layingMethod: layingMethod ?? this.layingMethod,
      hasOdk: hasOdk ?? this.hasOdk,
      depthM: depthM ?? this.depthM,
      surfaceType: surfaceType ?? this.surfaceType,
      installYear: installYear ?? this.installYear,
      overhaulYear: overhaulYear ?? this.overhaulYear,
      conditionStatus: conditionStatus ?? this.conditionStatus,
      wearPercent: wearPercent ?? this.wearPercent,
      pressureClass: pressureClass ?? this.pressureClass,
      tempSchedule: tempSchedule ?? this.tempSchedule,
      ownerBalance: ownerBalance ?? this.ownerBalance,
      isDraft: isDraft ?? this.isDraft,
      notes: notes ?? this.notes,
      photosCount: photosCount ?? this.photosCount,
      incidentsCount3y: incidentsCount3y ?? this.incidentsCount3y,
      syncStatus: syncStatus ?? this.syncStatus,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      isDeleted: isDeleted ?? this.isDeleted,
    );
  }
}

class HeatingNetworkPhotoModel {
  final int id;
  final String targetType;
  final int? networkNodeId;
  final int? pipeSegmentId;
  final String url;
  final String? thumbnailUrl;
  final String? caption;
  final int? createdBy;
  final String? createdAt;

  const HeatingNetworkPhotoModel({
    required this.id,
    required this.targetType,
    this.networkNodeId,
    this.pipeSegmentId,
    required this.url,
    this.thumbnailUrl,
    this.caption,
    this.createdBy,
    this.createdAt,
  });

  factory HeatingNetworkPhotoModel.fromJson(Map<String, dynamic> json) {
    return HeatingNetworkPhotoModel(
      id: _toInt(json['id']) ?? 0,
      targetType: (json['target_type'] ?? '').toString(),
      networkNodeId: _toInt(json['network_node_id']),
      pipeSegmentId: _toInt(json['pipe_segment_id']),
      url: (json['url'] ?? '').toString(),
      thumbnailUrl: json['thumbnail_url']?.toString(),
      caption: json['caption']?.toString(),
      createdBy: _toInt(json['created_by']),
      createdAt: json['created_at']?.toString(),
    );
  }
}

class NetworkBatchSyncResult {
  final Map<String, int> nodeIdMap;
  final Map<String, int> segmentIdMap;
  final List<NetworkNodeModel> nodes;
  final List<PipeSegmentModel> segments;
  final List<int> deletedNodeIds;
  final List<int> deletedSegmentIds;
  final String? serverTime;

  const NetworkBatchSyncResult({
    required this.nodeIdMap,
    required this.segmentIdMap,
    required this.nodes,
    required this.segments,
    required this.deletedNodeIds,
    required this.deletedSegmentIds,
    this.serverTime,
  });

  factory NetworkBatchSyncResult.fromJson(Map<String, dynamic> json) {
    final nodeMap = <String, int>{};
    if (json['node_id_map'] is Map) {
      (json['node_id_map'] as Map).forEach((k, v) {
        final id = _toInt(v);
        if (id != null) nodeMap[k.toString()] = id;
      });
    }
    final segMap = <String, int>{};
    if (json['segment_id_map'] is Map) {
      (json['segment_id_map'] as Map).forEach((k, v) {
        final id = _toInt(v);
        if (id != null) segMap[k.toString()] = id;
      });
    }
    return NetworkBatchSyncResult(
      nodeIdMap: nodeMap,
      segmentIdMap: segMap,
      nodes: (json['nodes'] as List? ?? const [])
          .whereType<Map>()
          .map((e) => NetworkNodeModel.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      segments: (json['segments'] as List? ?? const [])
          .whereType<Map>()
          .map((e) => PipeSegmentModel.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      deletedNodeIds: (json['deleted_node_ids'] as List? ?? const [])
          .map(_toInt)
          .whereType<int>()
          .toList(),
      deletedSegmentIds: (json['deleted_segment_ids'] as List? ?? const [])
          .map(_toInt)
          .whereType<int>()
          .toList(),
      serverTime: json['server_time']?.toString(),
    );
  }
}

class DownstreamLocationModel {
  final int id;
  final String name;
  final double latitude;
  final double longitude;
  final int? residentsCount;
  final double? totalArea;
  final int? boilerHouseId;

  const DownstreamLocationModel({
    required this.id,
    required this.name,
    required this.latitude,
    required this.longitude,
    this.residentsCount,
    this.totalArea,
    this.boilerHouseId,
  });

  factory DownstreamLocationModel.fromJson(Map<String, dynamic> json) {
    return DownstreamLocationModel(
      id: _toInt(json['id']) ?? 0,
      name: (json['name'] ?? '').toString(),
      latitude: _toDouble(json['latitude']) ?? 0.0,
      longitude: _toDouble(json['longitude']) ?? 0.0,
      residentsCount: _toInt(json['residents_count']),
      totalArea: _toDouble(json['total_area']),
      boilerHouseId: _toInt(json['boiler_house_id']),
    );
  }
}

class DownstreamImpactModel {
  final bool hasSource;
  final int? sourceBoilerHouseId;
  final int? pipeSegmentId;
  final int? networkNodeId;
  final List<int> affectedHouseIds;
  final List<DownstreamLocationModel> affectedLocations;
  final int totalResidents;
  final double totalArea;
  final List<int> traversedSegmentIds;
  final List<int> blockedByClosedValves;

  const DownstreamImpactModel({
    this.hasSource = true,
    this.sourceBoilerHouseId,
    this.pipeSegmentId,
    this.networkNodeId,
    this.affectedHouseIds = const [],
    this.affectedLocations = const [],
    this.totalResidents = 0,
    this.totalArea = 0.0,
    this.traversedSegmentIds = const [],
    this.blockedByClosedValves = const [],
  });

  factory DownstreamImpactModel.fromJson(Map<String, dynamic> json) {
    return DownstreamImpactModel(
      hasSource: json['has_source'] != false,
      sourceBoilerHouseId: _toInt(json['source_boiler_house_id']),
      pipeSegmentId: _toInt(json['pipe_segment_id']),
      networkNodeId: _toInt(json['network_node_id']),
      affectedHouseIds: (json['affected_house_ids'] as List? ?? const [])
          .map(_toInt)
          .whereType<int>()
          .toList(),
      affectedLocations: (json['affected_locations'] as List? ?? const [])
          .whereType<Map>()
          .map((e) => DownstreamLocationModel.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      totalResidents: _toInt(json['total_residents']) ?? 0,
      totalArea: _toDouble(json['total_area']) ?? 0.0,
      traversedSegmentIds: (json['traversed_segment_ids'] as List? ?? const [])
          .map(_toInt)
          .whereType<int>()
          .toList(),
      blockedByClosedValves: (json['blocked_by_closed_valves'] as List? ?? const [])
          .map(_toInt)
          .whereType<int>()
          .toList(),
    );
  }
}

class EmergencySegmentAnalyticsModel {
  final int segmentId;
  final String localUuid;
  final String? name;
  final int? boilerHouseId;
  final String? boilerHouseAddress;
  final double effectiveLengthM;
  final double singlePipeLengthM;
  final int? dnSupplyMm;
  final PipeMaterial? material;
  final InsulationType? insulationType;
  final LayingMethod layingMethod;
  final int? installYear;
  final int? wearPercent;
  final SegmentCondition? conditionStatus;
  final int incidentsCount;
  final double incidentsPer100m;
  final String? lastIncidentAt;

  const EmergencySegmentAnalyticsModel({
    required this.segmentId,
    required this.localUuid,
    this.name,
    this.boilerHouseId,
    this.boilerHouseAddress,
    required this.effectiveLengthM,
    required this.singlePipeLengthM,
    this.dnSupplyMm,
    this.material,
    this.insulationType,
    required this.layingMethod,
    this.installYear,
    this.wearPercent,
    this.conditionStatus,
    required this.incidentsCount,
    required this.incidentsPer100m,
    this.lastIncidentAt,
  });

  factory EmergencySegmentAnalyticsModel.fromJson(Map<String, dynamic> json) {
    return EmergencySegmentAnalyticsModel(
      segmentId: _toInt(json['segment_id']) ?? 0,
      localUuid: (json['local_uuid'] ?? '').toString(),
      name: json['name']?.toString(),
      boilerHouseId: _toInt(json['boiler_house_id']),
      boilerHouseAddress: json['boiler_house_address']?.toString(),
      effectiveLengthM: _toDouble(json['effective_length_m']) ?? 0.0,
      singlePipeLengthM: _toDouble(json['single_pipe_length_m']) ?? 0.0,
      dnSupplyMm: _toInt(json['dn_supply_mm']),
      material: PipeMaterial.fromWire(json['material']?.toString()),
      insulationType: InsulationType.fromWire(json['insulation_type']?.toString()),
      layingMethod: LayingMethod.fromWire(json['laying_method']?.toString()),
      installYear: _toInt(json['install_year']),
      wearPercent: _toInt(json['wear_percent']),
      conditionStatus: SegmentCondition.fromWire(json['condition_status']?.toString()),
      incidentsCount: _toInt(json['incidents_count']) ?? 0,
      incidentsPer100m: _toDouble(json['incidents_per_100m']) ?? 0.0,
      lastIncidentAt: json['last_incident_at']?.toString(),
    );
  }
}

int? _toInt(dynamic v) {
  if (v == null) return null;
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse(v.toString());
}

double? _toDouble(dynamic v) {
  if (v == null) return null;
  if (v is double) return v;
  if (v is num) return v.toDouble();
  return double.tryParse(v.toString());
}
