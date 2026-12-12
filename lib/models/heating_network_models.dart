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
  boilerHouse('boiler_house', 'Котельная', 'Источник'),
  ctp('ctp', 'ЦТП (Тепловой пункт)', 'ЦТП'),
  pns('pns', 'ПНС (Насосная станция)', 'ПНС'),
  heatChamber('heat_chamber', 'Тепловая камера (ТК)', 'ТК'),
  pavilion('pavilion', 'Тепловой павильон', 'Пав.'),
  junction('junction', 'Узел перехода (Стык)', 'Стык'),
  tee('tee', 'Бескамерный тройник', 'Тройник'),
  fixedSupport('fixed_support', 'Неподвижная опора (НО)', 'НО'),
  compensator('compensator', 'Компенсатор', 'Комп.'),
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

enum CompensatorType {
  gland('gland', 'Сальниковый'),
  bellows('bellows', 'Сильфонный'),
  uBend('u_bend', 'П-образный');

  final String wire;
  final String title;
  const CompensatorType(this.wire, this.title);

  static CompensatorType? fromWire(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return null;
  }
}

enum CasingMaterial {
  steel('steel', 'Сталь'),
  concrete('concrete', 'Железобетон (ж/б)'),
  hdpe('hdpe', 'ПНД');

  final String wire;
  final String title;
  const CasingMaterial(this.wire, this.title);

  static CasingMaterial? fromWire(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return null;
  }
}

enum CrossingUtilityType {
  powerCable('power_cable', 'Силовой кабель', true),
  gas('gas', 'Газопровод', true),
  water('water', 'Водопровод', false),
  sewer('sewer', 'Канализация', false),
  telecom('telecom', 'Связь / ВОЛС', false);

  final String wire;
  final String title;
  final bool isHighRisk;
  const CrossingUtilityType(this.wire, this.title, this.isHighRisk);

  static CrossingUtilityType fromWire(String? raw) {
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return CrossingUtilityType.water;
  }
}

enum NetworkDocumentType {
  photo('photo', 'Фото'),
  balanceAct('balance_act', 'Акт БП/ЭО');

  final String wire;
  final String title;
  const NetworkDocumentType(this.wire, this.title);

  static NetworkDocumentType fromWire(String? raw) {
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return NetworkDocumentType.photo;
  }
}

enum PipeInspectionType {
  pressureTest('pressure_test', 'Опрессовка'),
  excavation('excavation', 'Шурфовка');

  final String wire;
  final String title;
  const PipeInspectionType(this.wire, this.title);

  static PipeInspectionType fromWire(String? raw) {
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return PipeInspectionType.pressureTest;
  }
}

enum PipeInspectionResult {
  passed('passed', 'Выдержал / норма'),
  burst('burst', 'Порыв'),
  leaks('leaks', 'Свищ / течь');

  final String wire;
  final String title;
  const PipeInspectionResult(this.wire, this.title);

  static PipeInspectionResult fromWire(String? raw) {
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return PipeInspectionResult.passed;
  }
}

enum CorrosionState {
  none('none', 'Нет'),
  surface('surface', 'Поверхностная'),
  pitting('pitting', 'Язвенная'),
  critical('critical', 'Критическая');

  final String wire;
  final String title;
  const CorrosionState(this.wire, this.title);

  static CorrosionState? fromWire(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return null;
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

/// Труба, на которой установлена задвижка: подача / обратка / пара.
enum ValveLineRole {
  supply('supply', 'Подача', 'Под.'),
  returnLine('return', 'Обратка', 'Обр.'),
  both('both', 'Пара (под.+обр.)', 'Пара');

  final String wire;
  final String title;
  final String shortTitle;
  const ValveLineRole(this.wire, this.title, this.shortTitle);

  static ValveLineRole fromWire(String? raw) {
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return ValveLineRole.both;
  }
}

/// Контур тепловой сети: отопление / ГВС / 4-трубная совмещённая.
enum PipeContour {
  heating('heating', 'Отопление', 'Отопл.'),
  dhw('dhw', 'ГВС', 'ГВС'),
  combined('combined', '4-трубная (Отопл. + ГВС)', '4-тр.');

  final String wire;
  final String title;
  final String shortTitle;
  const PipeContour(this.wire, this.title, this.shortTitle);

  static PipeContour fromWire(String? raw) {
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return PipeContour.heating;
  }

  static PipeContour? fromWireNullable(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return null;
  }

  bool matchesFilter(PipeContour? filter) {
    if (filter == null || filter == PipeContour.combined) return true;
    if (this == PipeContour.combined) return true;
    return this == filter;
  }
}

/// Тип временного ремонта на участке теплосети (план перекладки к ОЗП).
enum TemporaryRepairType {
  clamp('clamp', 'Хомут'),
  patch('patch', 'Латка'),
  bypass('bypass', 'Времянка');

  final String wire;
  final String title;
  const TemporaryRepairType(this.wire, this.title);

  static TemporaryRepairType fromWire(String? raw) {
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return TemporaryRepairType.clamp;
  }

  static TemporaryRepairType? fromWireNullable(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return null;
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
  final int? pipeSegmentId;
  final String? pipeSegmentLocalUuid;
  final ValveLineRole lineRole;
  final PipeContour? contour;

  const ValveItem({
    required this.id,
    required this.type,
    required this.dnMm,
    this.state = ValveState.holds,
    this.isOpen = true,
    this.label,
    this.pipeSegmentId,
    this.pipeSegmentLocalUuid,
    this.lineRole = ValveLineRole.both,
    this.contour,
  });

  bool get hasSegmentBinding =>
      pipeSegmentId != null ||
      (pipeSegmentLocalUuid != null && pipeSegmentLocalUuid!.isNotEmpty);

  factory ValveItem.fromJson(Map<String, dynamic> json) {
    final segUuidRaw = json['pipe_segment_local_uuid']?.toString();
    return ValveItem(
      id: (json['id'] ?? '').toString(),
      type: ValveType.fromWire(json['type']?.toString()),
      dnMm: _toInt(json['dn_mm']) ?? 100,
      state: ValveState.fromWire(json['state']?.toString()),
      isOpen: json['is_open'] == null ? true : json['is_open'] == true,
      label: json['label']?.toString(),
      pipeSegmentId: _toInt(json['pipe_segment_id']),
      pipeSegmentLocalUuid: (segUuidRaw != null && segUuidRaw.isNotEmpty) ? segUuidRaw : null,
      lineRole: ValveLineRole.fromWire(json['line_role']?.toString()),
      contour: PipeContour.fromWireNullable(json['contour']?.toString()),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type.wire,
        'dn_mm': dnMm,
        'state': state.wire,
        'is_open': isOpen,
        if (label != null && label!.isNotEmpty) 'label': label,
        if (pipeSegmentId != null) 'pipe_segment_id': pipeSegmentId,
        if (pipeSegmentLocalUuid != null && pipeSegmentLocalUuid!.isNotEmpty)
          'pipe_segment_local_uuid': pipeSegmentLocalUuid,
        'line_role': lineRole.wire,
        if (contour != null) 'contour': contour!.wire,
      };

  ValveItem copyWith({
    String? id,
    ValveType? type,
    int? dnMm,
    ValveState? state,
    bool? isOpen,
    String? label,
    int? pipeSegmentId,
    String? pipeSegmentLocalUuid,
    bool clearSegmentRef = false,
    ValveLineRole? lineRole,
    PipeContour? contour,
    bool clearContour = false,
  }) {
    return ValveItem(
      id: id ?? this.id,
      type: type ?? this.type,
      dnMm: dnMm ?? this.dnMm,
      state: state ?? this.state,
      isOpen: isOpen ?? this.isOpen,
      label: label ?? this.label,
      pipeSegmentId: clearSegmentRef ? null : (pipeSegmentId ?? this.pipeSegmentId),
      pipeSegmentLocalUuid:
          clearSegmentRef ? null : (pipeSegmentLocalUuid ?? this.pipeSegmentLocalUuid),
      lineRole: lineRole ?? this.lineRole,
      contour: clearContour ? null : (contour ?? this.contour),
    );
  }
}

class NodeEquipment {
  final bool hasDrains;
  final bool hasAirVents;
  final bool hasGauges;
  final ChamberStructureState structureState;
  final CompensatorType? compensatorType;
  final String? lastServiceDate;

  const NodeEquipment({
    this.hasDrains = false,
    this.hasAirVents = false,
    this.hasGauges = false,
    this.structureState = ChamberStructureState.normal,
    this.compensatorType,
    this.lastServiceDate,
  });

  factory NodeEquipment.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const NodeEquipment();
    return NodeEquipment(
      hasDrains: json['has_drains'] == true,
      hasAirVents: json['has_air_vents'] == true,
      hasGauges: json['has_gauges'] == true,
      structureState: ChamberStructureState.fromWire(json['structure_state']?.toString()),
      compensatorType: CompensatorType.fromWire(json['compensator_type']?.toString()),
      lastServiceDate: json['last_service_date']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'has_drains': hasDrains,
        'has_air_vents': hasAirVents,
        'has_gauges': hasGauges,
        'structure_state': structureState.wire,
        if (compensatorType != null) 'compensator_type': compensatorType!.wire,
        if (lastServiceDate != null && lastServiceDate!.isNotEmpty)
          'last_service_date': lastServiceDate,
      };

  NodeEquipment copyWith({
    bool? hasDrains,
    bool? hasAirVents,
    bool? hasGauges,
    ChamberStructureState? structureState,
    CompensatorType? compensatorType,
    bool clearCompensatorType = false,
    String? lastServiceDate,
    bool clearLastServiceDate = false,
  }) {
    return NodeEquipment(
      hasDrains: hasDrains ?? this.hasDrains,
      hasAirVents: hasAirVents ?? this.hasAirVents,
      hasGauges: hasGauges ?? this.hasGauges,
      structureState: structureState ?? this.structureState,
      compensatorType:
          clearCompensatorType ? null : (compensatorType ?? this.compensatorType),
      lastServiceDate:
          clearLastServiceDate ? null : (lastServiceDate ?? this.lastServiceDate),
    );
  }
}

/// Привязка люка/узла к ориентиру (углу здания) для поиска зимой под снегом.
class AbrisItem {
  final String reference;
  final double distanceM;
  final String? note;

  const AbrisItem({
    required this.reference,
    required this.distanceM,
    this.note,
  });

  factory AbrisItem.fromJson(Map<String, dynamic> json) {
    return AbrisItem(
      reference: (json['reference'] ?? '').toString(),
      distanceM: _toDouble(json['distance_m']) ?? 0.0,
      note: json['note']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'reference': reference,
        'distance_m': distanceM,
        if (note != null && note!.isNotEmpty) 'note': note,
      };
}

/// Опасная пересекаемая коммуникация на участке теплотрассы.
class CrossingItem {
  final CrossingUtilityType utilityType;
  final String? voltageOrDn;
  final String? note;

  const CrossingItem({
    required this.utilityType,
    this.voltageOrDn,
    this.note,
  });

  factory CrossingItem.fromJson(Map<String, dynamic> json) {
    return CrossingItem(
      utilityType: CrossingUtilityType.fromWire(json['utility_type']?.toString()),
      voltageOrDn: json['voltage_or_dn']?.toString(),
      note: json['note']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'utility_type': utilityType.wire,
        if (voltageOrDn != null && voltageOrDn!.isNotEmpty) 'voltage_or_dn': voltageOrDn,
        if (note != null && note!.isNotEmpty) 'note': note,
      };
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
  final List<AbrisItem> abris;
  final String? abrisNotes;
  final String? balanceBoundaryPoint;
  final NetworkNodeCondition? condition;
  final String? notes;
  final int photosCount;
  final int balanceActsCount;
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
    this.abris = const [],
    this.abrisNotes,
    this.balanceBoundaryPoint,
    this.condition,
    this.notes,
    this.photosCount = 0,
    this.balanceActsCount = 0,
    this.syncStatus = 'synced',
    this.createdAt,
    this.updatedAt,
    this.isDeleted = false,
  });

  LatLng get latLng => LatLng(latitude, longitude);
  bool get isPendingSync => syncStatus != 'synced';
  bool get hasClosedValves => valves.any((v) => !v.isOpen);
  bool get isFullyClosedByValves {
    final unscoped = valves.where((v) => !v.hasSegmentBinding).toList();
    return unscoped.isNotEmpty &&
        unscoped.every((v) => !v.isOpen && v.state == ValveState.holds);
  }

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
    final rawAbris = json['abris_data'];
    final abris = <AbrisItem>[];
    if (rawAbris is List) {
      for (final item in rawAbris) {
        if (item is Map) {
          abris.add(AbrisItem.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }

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
      abris: abris,
      abrisNotes: json['abris_notes']?.toString(),
      balanceBoundaryPoint: json['balance_boundary_point']?.toString(),
      condition: NetworkNodeCondition.fromWire(json['condition']?.toString()),
      notes: json['notes']?.toString(),
      photosCount: _toInt(json['photos_count']) ?? 0,
      balanceActsCount: _toInt(json['balance_acts_count']) ?? 0,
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
        'abris_data': abris.map((a) => a.toJson()).toList(),
        if (abrisNotes != null) 'abris_notes': abrisNotes,
        if (balanceBoundaryPoint != null) 'balance_boundary_point': balanceBoundaryPoint,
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
    List<AbrisItem>? abris,
    String? abrisNotes,
    bool clearAbrisNotes = false,
    String? balanceBoundaryPoint,
    bool clearBalanceBoundaryPoint = false,
    NetworkNodeCondition? condition,
    String? notes,
    int? photosCount,
    int? balanceActsCount,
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
      abris: abris ?? this.abris,
      abrisNotes: clearAbrisNotes ? null : (abrisNotes ?? this.abrisNotes),
      balanceBoundaryPoint:
          clearBalanceBoundaryPoint ? null : (balanceBoundaryPoint ?? this.balanceBoundaryPoint),
      condition: condition ?? this.condition,
      notes: notes ?? this.notes,
      photosCount: photosCount ?? this.photosCount,
      balanceActsCount: balanceActsCount ?? this.balanceActsCount,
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
  final PipeContour contour;
  final int pipeCount;
  final int? dnSupplyMm;
  final int? dnReturnMm;
  final int? dhwDnSupplyMm;
  final int? dhwDnReturnMm;
  final PipeMaterial? dhwMaterial;
  final InsulationType? dhwInsulationType;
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
  final bool hasCasing;
  final double? casingLengthM;
  final int? casingDiameterMm;
  final CasingMaterial? casingMaterial;
  final List<CrossingItem> crossings;
  final bool isDraft;
  final String? notes;
  final int photosCount;
  final int incidentsCount3y;
  final int inspectionsCount;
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
    this.contour = PipeContour.heating,
    this.pipeCount = 2,
    this.dnSupplyMm,
    this.dnReturnMm,
    this.dhwDnSupplyMm,
    this.dhwDnReturnMm,
    this.dhwMaterial,
    this.dhwInsulationType,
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
    this.hasCasing = false,
    this.casingLengthM,
    this.casingDiameterMm,
    this.casingMaterial,
    this.crossings = const [],
    this.isDraft = false,
    this.notes,
    this.photosCount = 0,
    this.incidentsCount3y = 0,
    this.inspectionsCount = 0,
    this.syncStatus = 'synced',
    this.createdAt,
    this.updatedAt,
    this.isDeleted = false,
  });

  double get effectiveLengthM => manualLengthM ?? calculatedLengthM;
  double get singlePipeLengthM => double.parse((effectiveLengthM * pipeCount).toStringAsFixed(2));
  bool get isManualLength => manualLengthM != null;
  bool get isPendingSync => syncStatus != 'synced';
  bool get hasHighRiskCrossings => crossings.any((c) => c.utilityType.isHighRisk);

  /// Аккуратно форматирует длину в метрах: целые без `.0` (`152`), дробные с 1 знаком (`152.5`).
  static String formatLengthMeters(double meters) {
    final fixed = meters.toStringAsFixed(1);
    return fixed.endsWith('.0') ? fixed.substring(0, fixed.length - 2) : fixed;
  }

  /// Форматирует длину для компактного отображения (`152 м`, `152.5 м`, `1.25 км`).
  static String formatLengthCompact(double meters) {
    if (meters >= 1000) {
      return '${(meters / 1000).toStringAsFixed(2)} км';
    }
    return '${formatLengthMeters(meters)} м';
  }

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
      final lenStr = formatLengthMeters(effectiveLengthM);
      return isDraft ? 'Черновик ($lenStr м)' : '$lenStr м';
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
      contour: PipeContour.fromWire(json['contour']?.toString()),
      pipeCount: _toInt(json['pipe_count']) ?? 2,
      dnSupplyMm: _toInt(json['dn_supply_mm']),
      dnReturnMm: _toInt(json['dn_return_mm']),
      dhwDnSupplyMm: _toInt(json['dhw_dn_supply_mm']),
      dhwDnReturnMm: _toInt(json['dhw_dn_return_mm']),
      dhwMaterial: PipeMaterial.fromWire(json['dhw_material']?.toString()),
      dhwInsulationType: InsulationType.fromWire(json['dhw_insulation_type']?.toString()),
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
      hasCasing: json['has_casing'] == true,
      casingLengthM: _toDouble(json['casing_length_m']),
      casingDiameterMm: _toInt(json['casing_diameter_mm']),
      casingMaterial: CasingMaterial.fromWire(json['casing_material']?.toString()),
      crossings: (json['crossings_data'] as List? ?? const [])
          .whereType<Map>()
          .map((e) => CrossingItem.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      isDraft: json['is_draft'] == true,
      notes: json['notes']?.toString(),
      photosCount: _toInt(json['photos_count']) ?? 0,
      incidentsCount3y: _toInt(json['incidents_count_3y']) ?? 0,
      inspectionsCount: _toInt(json['inspections_count']) ?? 0,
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
        'manual_length_m': manualLengthM,
        'network_role': networkRole.wire,
        'contour': contour.wire,
        'pipe_count': pipeCount,
        if (dnSupplyMm != null) 'dn_supply_mm': dnSupplyMm,
        if (dnReturnMm != null) 'dn_return_mm': dnReturnMm,
        if (dhwDnSupplyMm != null) 'dhw_dn_supply_mm': dhwDnSupplyMm,
        if (dhwDnReturnMm != null) 'dhw_dn_return_mm': dhwDnReturnMm,
        if (dhwMaterial != null) 'dhw_material': dhwMaterial!.wire,
        if (dhwInsulationType != null) 'dhw_insulation_type': dhwInsulationType!.wire,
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
        'has_casing': hasCasing,
        if (casingLengthM != null) 'casing_length_m': casingLengthM,
        if (casingDiameterMm != null) 'casing_diameter_mm': casingDiameterMm,
        if (casingMaterial != null) 'casing_material': casingMaterial!.wire,
        'crossings_data': crossings.map((c) => c.toJson()).toList(),
        'is_draft': isDraft,
        if (notes != null) 'notes': notes,
      };

  PipeSegmentModel copyWith({
    int? backendId,
    bool clearBackendId = false,
    String? localUuid,
    int? boilerHouseId,
    int? startNodeId,
    bool clearStartNodeId = false,
    int? endNodeId,
    bool clearEndNodeId = false,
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
    PipeContour? contour,
    int? pipeCount,
    int? dnSupplyMm,
    int? dnReturnMm,
    bool clearDnReturn = false,
    int? dhwDnSupplyMm,
    int? dhwDnReturnMm,
    PipeMaterial? dhwMaterial,
    InsulationType? dhwInsulationType,
    bool clearDhwSpecs = false,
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
    bool? hasCasing,
    double? casingLengthM,
    int? casingDiameterMm,
    CasingMaterial? casingMaterial,
    bool clearCasingSpecs = false,
    List<CrossingItem>? crossings,
    bool? isDraft,
    String? notes,
    int? photosCount,
    int? incidentsCount3y,
    int? inspectionsCount,
    String? syncStatus,
    String? createdAt,
    String? updatedAt,
    bool? isDeleted,
  }) {
    return PipeSegmentModel(
      backendId: clearBackendId ? null : (backendId ?? this.backendId),
      localUuid: localUuid ?? this.localUuid,
      boilerHouseId: boilerHouseId ?? this.boilerHouseId,
      startNodeId: clearStartNodeId ? null : (startNodeId ?? this.startNodeId),
      endNodeId: clearEndNodeId ? null : (endNodeId ?? this.endNodeId),
      parentSegmentId: parentSegmentId ?? this.parentSegmentId,
      parentSegmentLocalUuid: parentSegmentLocalUuid ?? this.parentSegmentLocalUuid,
      startNodeLocalUuid: startNodeLocalUuid ?? this.startNodeLocalUuid,
      endNodeLocalUuid: endNodeLocalUuid ?? this.endNodeLocalUuid,
      name: name ?? this.name,
      coordinates: coordinates ?? this.coordinates,
      calculatedLengthM: calculatedLengthM ?? this.calculatedLengthM,
      manualLengthM: clearManualLength ? null : (manualLengthM ?? this.manualLengthM),
      networkRole: networkRole ?? this.networkRole,
      contour: contour ?? this.contour,
      pipeCount: pipeCount ?? this.pipeCount,
      dnSupplyMm: dnSupplyMm ?? this.dnSupplyMm,
      dnReturnMm: clearDnReturn ? null : (dnReturnMm ?? this.dnReturnMm),
      dhwDnSupplyMm: clearDhwSpecs ? null : (dhwDnSupplyMm ?? this.dhwDnSupplyMm),
      dhwDnReturnMm: clearDhwSpecs ? null : (dhwDnReturnMm ?? this.dhwDnReturnMm),
      dhwMaterial: clearDhwSpecs ? null : (dhwMaterial ?? this.dhwMaterial),
      dhwInsulationType: clearDhwSpecs ? null : (dhwInsulationType ?? this.dhwInsulationType),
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
      hasCasing: hasCasing ?? this.hasCasing,
      casingLengthM: clearCasingSpecs ? null : (casingLengthM ?? this.casingLengthM),
      casingDiameterMm: clearCasingSpecs ? null : (casingDiameterMm ?? this.casingDiameterMm),
      casingMaterial: clearCasingSpecs ? null : (casingMaterial ?? this.casingMaterial),
      crossings: crossings ?? this.crossings,
      isDraft: isDraft ?? this.isDraft,
      notes: notes ?? this.notes,
      photosCount: photosCount ?? this.photosCount,
      incidentsCount3y: incidentsCount3y ?? this.incidentsCount3y,
      inspectionsCount: inspectionsCount ?? this.inspectionsCount,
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
  final NetworkDocumentType documentType;
  final String? fileName;
  final String? contentType;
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
    this.documentType = NetworkDocumentType.photo,
    this.fileName,
    this.contentType,
    this.createdBy,
    this.createdAt,
  });

  bool get isPdf =>
      (contentType ?? '').toLowerCase().contains('pdf') ||
      url.toLowerCase().endsWith('.pdf') ||
      (fileName ?? '').toLowerCase().endsWith('.pdf');

  factory HeatingNetworkPhotoModel.fromJson(Map<String, dynamic> json) {
    return HeatingNetworkPhotoModel(
      id: _toInt(json['id']) ?? 0,
      targetType: (json['target_type'] ?? '').toString(),
      networkNodeId: _toInt(json['network_node_id']),
      pipeSegmentId: _toInt(json['pipe_segment_id']),
      url: (json['url'] ?? '').toString(),
      thumbnailUrl: json['thumbnail_url']?.toString(),
      caption: json['caption']?.toString(),
      documentType: NetworkDocumentType.fromWire(json['document_type']?.toString()),
      fileName: json['file_name']?.toString(),
      contentType: json['content_type']?.toString(),
      createdBy: _toInt(json['created_by']),
      createdAt: json['created_at']?.toString(),
    );
  }
}

/// Запись журнала опрессовок и шурфовок участка теплотрассы.
class PipeInspectionModel {
  final int? backendId;
  final String localUuid;
  final int? pipeSegmentId;
  final String pipeSegmentLocalUuid;
  final PipeInspectionType inspectionType;
  final String inspectedAt;
  final double? testPressureMpa;
  final PipeInspectionResult result;
  final double? residualWallMm;
  final double? residualWallPercent;
  final CorrosionState? corrosionState;
  final String? insulationState;
  final String? notes;
  final int? createdBy;
  final String? createdAt;
  final String? updatedAt;
  final String syncStatus;
  final bool isDeleted;

  const PipeInspectionModel({
    this.backendId,
    required this.localUuid,
    this.pipeSegmentId,
    this.pipeSegmentLocalUuid = '',
    required this.inspectionType,
    required this.inspectedAt,
    this.testPressureMpa,
    this.result = PipeInspectionResult.passed,
    this.residualWallMm,
    this.residualWallPercent,
    this.corrosionState,
    this.insulationState,
    this.notes,
    this.createdBy,
    this.createdAt,
    this.updatedAt,
    this.syncStatus = 'synced',
    this.isDeleted = false,
  });

  /// Остаточная толщина стенки в % от номинальной (сначала берём расчёт сервера, затем считаем локально).
  double? effectiveResidualWallPercent(double? nominalWallMm) {
    if (residualWallPercent != null) return residualWallPercent;
    if (residualWallMm == null || nominalWallMm == null || nominalWallMm <= 0) {
      return null;
    }
    final pct = (residualWallMm! / nominalWallMm) * 100.0;
    return double.parse(pct.clamp(0.0, 200.0).toStringAsFixed(1));
  }

  factory PipeInspectionModel.fromJson(
    Map<String, dynamic> json, {
    String pipeSegmentLocalUuid = '',
    String syncStatus = 'synced',
  }) {
    return PipeInspectionModel(
      backendId: _toInt(json['id']),
      localUuid: (json['local_uuid'] ?? '').toString(),
      pipeSegmentId: _toInt(json['pipe_segment_id']),
      pipeSegmentLocalUuid: pipeSegmentLocalUuid,
      inspectionType: PipeInspectionType.fromWire(json['inspection_type']?.toString()),
      inspectedAt: (json['inspected_at'] ?? '').toString(),
      testPressureMpa: _toDouble(json['test_pressure_mpa']),
      result: PipeInspectionResult.fromWire(json['result']?.toString()),
      residualWallMm: _toDouble(json['residual_wall_mm']),
      residualWallPercent: _toDouble(json['residual_wall_percent']),
      corrosionState: CorrosionState.fromWire(json['corrosion_state']?.toString()),
      insulationState: json['insulation_state']?.toString(),
      notes: json['notes']?.toString(),
      createdBy: _toInt(json['created_by']),
      createdAt: json['created_at']?.toString(),
      updatedAt: json['updated_at']?.toString(),
      syncStatus: syncStatus,
      isDeleted: json['deleted_at'] != null,
    );
  }

  Map<String, dynamic> toCreateJson({String? deviceId}) => {
        'local_uuid': localUuid,
        'inspection_type': inspectionType.wire,
        'inspected_at': inspectedAt,
        if (testPressureMpa != null) 'test_pressure_mpa': testPressureMpa,
        'result': result.wire,
        if (residualWallMm != null) 'residual_wall_mm': residualWallMm,
        if (corrosionState != null) 'corrosion_state': corrosionState!.wire,
        if (insulationState != null && insulationState!.isNotEmpty)
          'insulation_state': insulationState,
        if (notes != null && notes!.isNotEmpty) 'notes': notes,
        if (deviceId != null && deviceId.isNotEmpty) 'device_id': deviceId,
      };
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
  final double? heatLoadHeatingGcalH;
  final double? heatLoadDhwGcalH;

  const DownstreamLocationModel({
    required this.id,
    required this.name,
    required this.latitude,
    required this.longitude,
    this.residentsCount,
    this.totalArea,
    this.boilerHouseId,
    this.heatLoadHeatingGcalH,
    this.heatLoadDhwGcalH,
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
      heatLoadHeatingGcalH: _toDouble(json['heat_load_heating_gcal_h']),
      heatLoadDhwGcalH: _toDouble(json['heat_load_dhw_gcal_h']),
    );
  }
}

class DownstreamImpactModel {
  final bool hasSource;
  final int? sourceBoilerHouseId;
  final int? pipeSegmentId;
  final int? networkNodeId;
  final PipeContour? contour;
  final List<int> affectedHouseIds;
  final List<DownstreamLocationModel> affectedLocations;
  final int totalResidents;
  final double totalArea;
  final List<int> traversedSegmentIds;
  final List<int> blockedByClosedValves;
  final List<int> blockedSegmentIdsByValves;

  const DownstreamImpactModel({
    this.hasSource = true,
    this.sourceBoilerHouseId,
    this.pipeSegmentId,
    this.networkNodeId,
    this.contour,
    this.affectedHouseIds = const [],
    this.affectedLocations = const [],
    this.totalResidents = 0,
    this.totalArea = 0.0,
    this.traversedSegmentIds = const [],
    this.blockedByClosedValves = const [],
    this.blockedSegmentIdsByValves = const [],
  });

  factory DownstreamImpactModel.fromJson(Map<String, dynamic> json) {
    return DownstreamImpactModel(
      hasSource: json['has_source'] != false,
      sourceBoilerHouseId: _toInt(json['source_boiler_house_id']),
      pipeSegmentId: _toInt(json['pipe_segment_id']),
      networkNodeId: _toInt(json['network_node_id']),
      contour: PipeContour.fromWireNullable(json['contour']?.toString()),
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
      blockedSegmentIdsByValves: (json['blocked_segment_ids_by_valves'] as List? ?? const [])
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
  final PipeContour contour;
  final PipeMaterial? material;
  final InsulationType? insulationType;
  final LayingMethod layingMethod;
  final int? installYear;
  final int? wearPercent;
  final SegmentCondition? conditionStatus;
  final int incidentsCount;
  final double incidentsPer100m;
  final int activeTemporaryRepairsCount;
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
    this.contour = PipeContour.heating,
    this.material,
    this.insulationType,
    required this.layingMethod,
    this.installYear,
    this.wearPercent,
    this.conditionStatus,
    required this.incidentsCount,
    required this.incidentsPer100m,
    this.activeTemporaryRepairsCount = 0,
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
      contour: PipeContour.fromWire(json['contour']?.toString()),
      material: PipeMaterial.fromWire(json['material']?.toString()),
      insulationType: InsulationType.fromWire(json['insulation_type']?.toString()),
      layingMethod: LayingMethod.fromWire(json['laying_method']?.toString()),
      installYear: _toInt(json['install_year']),
      wearPercent: _toInt(json['wear_percent']),
      conditionStatus: SegmentCondition.fromWire(json['condition_status']?.toString()),
      incidentsCount: _toInt(json['incidents_count']) ?? 0,
      incidentsPer100m: _toDouble(json['incidents_per_100m']) ?? 0.0,
      activeTemporaryRepairsCount: _toInt(json['active_temporary_repairs_count']) ?? 0,
      lastIncidentAt: json['last_incident_at']?.toString(),
    );
  }
}

/// Запись реестра временных ремонтов (хомуты / латки / времянки для плана ОЗП).
class TemporaryRepairItemModel {
  final int incidentId;
  final String title;
  final String status;
  final int? boilerHouseId;
  final String? boilerHouseAddress;
  final int? pipeSegmentId;
  final String? pipeSegmentName;
  final int? dnSupplyMm;
  final PipeContour? contour;
  final double? defectLatitude;
  final double? defectLongitude;
  final TemporaryRepairType temporaryRepairType;
  final String? installedAt;
  final String? temporaryRepairResolvedAt;

  const TemporaryRepairItemModel({
    required this.incidentId,
    required this.title,
    required this.status,
    this.boilerHouseId,
    this.boilerHouseAddress,
    this.pipeSegmentId,
    this.pipeSegmentName,
    this.dnSupplyMm,
    this.contour,
    this.defectLatitude,
    this.defectLongitude,
    this.temporaryRepairType = TemporaryRepairType.clamp,
    this.installedAt,
    this.temporaryRepairResolvedAt,
  });

  bool get isActive =>
      temporaryRepairResolvedAt == null || temporaryRepairResolvedAt!.isEmpty;

  factory TemporaryRepairItemModel.fromJson(Map<String, dynamic> json) {
    return TemporaryRepairItemModel(
      incidentId: _toInt(json['incident_id']) ?? 0,
      title: (json['title'] ?? '').toString(),
      status: (json['status'] ?? 'open').toString(),
      boilerHouseId: _toInt(json['boiler_house_id']),
      boilerHouseAddress: json['boiler_house_address']?.toString(),
      pipeSegmentId: _toInt(json['pipe_segment_id']),
      pipeSegmentName: json['pipe_segment_name']?.toString(),
      dnSupplyMm: _toInt(json['dn_supply_mm']),
      contour: PipeContour.fromWireNullable(json['contour']?.toString()),
      defectLatitude: _toDouble(json['defect_latitude']),
      defectLongitude: _toDouble(json['defect_longitude']),
      temporaryRepairType:
          TemporaryRepairType.fromWire(json['temporary_repair_type']?.toString()),
      installedAt: json['installed_at']?.toString(),
      temporaryRepairResolvedAt: json['temporary_repair_resolved_at']?.toString(),
    );
  }
}

// -----------------------------------------------------------------------------
// Фаза 3 (РСО v2): Ведомость 1-ТЕП и гидравлические тепловые нагрузки (Гкал/ч)
// -----------------------------------------------------------------------------

class Summary1TepBreakdownRow {
  final String key;
  final String label;
  final int segmentsCount;
  final double routeLengthM;
  final double singlePipeLengthM;
  final double dilapidatedRouteLengthM;
  final double dilapidatedSinglePipeLengthM;

  const Summary1TepBreakdownRow({
    required this.key,
    required this.label,
    this.segmentsCount = 0,
    this.routeLengthM = 0.0,
    this.singlePipeLengthM = 0.0,
    this.dilapidatedRouteLengthM = 0.0,
    this.dilapidatedSinglePipeLengthM = 0.0,
  });

  factory Summary1TepBreakdownRow.fromJson(Map<String, dynamic> json) {
    return Summary1TepBreakdownRow(
      key: (json['key'] ?? '').toString(),
      label: (json['label'] ?? '').toString(),
      segmentsCount: _toInt(json['segments_count']) ?? 0,
      routeLengthM: _toDouble(json['route_length_m']) ?? 0.0,
      singlePipeLengthM: _toDouble(json['single_pipe_length_m']) ?? 0.0,
      dilapidatedRouteLengthM: _toDouble(json['dilapidated_route_length_m']) ?? 0.0,
      dilapidatedSinglePipeLengthM: _toDouble(json['dilapidated_single_pipe_length_m']) ?? 0.0,
    );
  }
}

class Summary1TepBoilerHouseRow {
  final int? boilerHouseId;
  final String boilerHouseName;
  final int segmentsCount;
  final double routeLengthM;
  final double singlePipeLengthM;
  final double dilapidatedRouteLengthM;
  final double dilapidatedSharePercent;
  final int activeClampsCount;
  final double totalHeatLoadGcalH;

  const Summary1TepBoilerHouseRow({
    this.boilerHouseId,
    required this.boilerHouseName,
    this.segmentsCount = 0,
    this.routeLengthM = 0.0,
    this.singlePipeLengthM = 0.0,
    this.dilapidatedRouteLengthM = 0.0,
    this.dilapidatedSharePercent = 0.0,
    this.activeClampsCount = 0,
    this.totalHeatLoadGcalH = 0.0,
  });

  factory Summary1TepBoilerHouseRow.fromJson(Map<String, dynamic> json) {
    return Summary1TepBoilerHouseRow(
      boilerHouseId: _toInt(json['boiler_house_id']),
      boilerHouseName: (json['boiler_house_name'] ?? '').toString(),
      segmentsCount: _toInt(json['segments_count']) ?? 0,
      routeLengthM: _toDouble(json['route_length_m']) ?? 0.0,
      singlePipeLengthM: _toDouble(json['single_pipe_length_m']) ?? 0.0,
      dilapidatedRouteLengthM: _toDouble(json['dilapidated_route_length_m']) ?? 0.0,
      dilapidatedSharePercent: _toDouble(json['dilapidated_share_percent']) ?? 0.0,
      activeClampsCount: _toInt(json['active_clamps_count']) ?? 0,
      totalHeatLoadGcalH: _toDouble(json['total_heat_load_gcal_h']) ?? 0.0,
    );
  }
}

class Summary1TepNodeCountRow {
  final String nodeType;
  final String label;
  final int count;

  const Summary1TepNodeCountRow({
    required this.nodeType,
    required this.label,
    this.count = 0,
  });

  factory Summary1TepNodeCountRow.fromJson(Map<String, dynamic> json) {
    return Summary1TepNodeCountRow(
      nodeType: (json['node_type'] ?? '').toString(),
      label: (json['label'] ?? '').toString(),
      count: _toInt(json['count']) ?? 0,
    );
  }
}

class Summary1TepModel {
  final String? generatedAt;
  final int? boilerHouseId;
  final int segmentsCount;
  final int nodesCount;
  final double totalRouteLengthM;
  final double totalSinglePipeLengthM;
  final double dilapidatedRouteLengthM;
  final double dilapidatedSinglePipeLengthM;
  final double dilapidatedSharePercent;
  final int casingSegmentsCount;
  final double casingRouteLengthM;
  final int activeTemporaryRepairsCount;
  final double totalHeatLoadHeatingGcalH;
  final double totalHeatLoadDhwGcalH;
  final double totalHeatLoadGcalH;
  final List<Summary1TepBreakdownRow> byDnBand;
  final List<Summary1TepBreakdownRow> byDnExact;
  final List<Summary1TepBreakdownRow> byLayingMethod;
  final List<Summary1TepBreakdownRow> byInsulation;
  final List<Summary1TepBreakdownRow> byContour;
  final List<Summary1TepBreakdownRow> byOwnerBalance;
  final List<Summary1TepBoilerHouseRow> byBoilerHouse;
  final List<Summary1TepNodeCountRow> nodesByType;

  const Summary1TepModel({
    this.generatedAt,
    this.boilerHouseId,
    this.segmentsCount = 0,
    this.nodesCount = 0,
    this.totalRouteLengthM = 0.0,
    this.totalSinglePipeLengthM = 0.0,
    this.dilapidatedRouteLengthM = 0.0,
    this.dilapidatedSinglePipeLengthM = 0.0,
    this.dilapidatedSharePercent = 0.0,
    this.casingSegmentsCount = 0,
    this.casingRouteLengthM = 0.0,
    this.activeTemporaryRepairsCount = 0,
    this.totalHeatLoadHeatingGcalH = 0.0,
    this.totalHeatLoadDhwGcalH = 0.0,
    this.totalHeatLoadGcalH = 0.0,
    this.byDnBand = const [],
    this.byDnExact = const [],
    this.byLayingMethod = const [],
    this.byInsulation = const [],
    this.byContour = const [],
    this.byOwnerBalance = const [],
    this.byBoilerHouse = const [],
    this.nodesByType = const [],
  });

  static List<Summary1TepBreakdownRow> _parseRows(dynamic raw) {
    return (raw as List? ?? const [])
        .whereType<Map>()
        .map((e) => Summary1TepBreakdownRow.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  factory Summary1TepModel.fromJson(Map<String, dynamic> json) {
    return Summary1TepModel(
      generatedAt: json['generated_at']?.toString(),
      boilerHouseId: _toInt(json['boiler_house_id']),
      segmentsCount: _toInt(json['segments_count']) ?? 0,
      nodesCount: _toInt(json['nodes_count']) ?? 0,
      totalRouteLengthM: _toDouble(json['total_route_length_m']) ?? 0.0,
      totalSinglePipeLengthM: _toDouble(json['total_single_pipe_length_m']) ?? 0.0,
      dilapidatedRouteLengthM: _toDouble(json['dilapidated_route_length_m']) ?? 0.0,
      dilapidatedSinglePipeLengthM: _toDouble(json['dilapidated_single_pipe_length_m']) ?? 0.0,
      dilapidatedSharePercent: _toDouble(json['dilapidated_share_percent']) ?? 0.0,
      casingSegmentsCount: _toInt(json['casing_segments_count']) ?? 0,
      casingRouteLengthM: _toDouble(json['casing_route_length_m']) ?? 0.0,
      activeTemporaryRepairsCount: _toInt(json['active_temporary_repairs_count']) ?? 0,
      totalHeatLoadHeatingGcalH: _toDouble(json['total_heat_load_heating_gcal_h']) ?? 0.0,
      totalHeatLoadDhwGcalH: _toDouble(json['total_heat_load_dhw_gcal_h']) ?? 0.0,
      totalHeatLoadGcalH: _toDouble(json['total_heat_load_gcal_h']) ?? 0.0,
      byDnBand: _parseRows(json['by_dn_band']),
      byDnExact: _parseRows(json['by_dn_exact']),
      byLayingMethod: _parseRows(json['by_laying_method']),
      byInsulation: _parseRows(json['by_insulation']),
      byContour: _parseRows(json['by_contour']),
      byOwnerBalance: _parseRows(json['by_owner_balance']),
      byBoilerHouse: (json['by_boiler_house'] as List? ?? const [])
          .whereType<Map>()
          .map((e) => Summary1TepBoilerHouseRow.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      nodesByType: (json['nodes_by_type'] as List? ?? const [])
          .whereType<Map>()
          .map((e) => Summary1TepNodeCountRow.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
    );
  }
}

class SegmentHeatLoadModel {
  final int segmentId;
  final String localUuid;
  final String? name;
  final int? boilerHouseId;
  final PipeContour contour;
  final int? dnSupplyMm;
  final String? tempSchedule;
  final int downstreamHousesCount;
  final double heatingLoadGcalH;
  final double dhwLoadGcalH;
  final double totalLoadGcalH;
  final double? maxCapacityGcalH;
  final double? loadRatioPercent;
  final bool isBottleneck;
  final bool hasSource;

  const SegmentHeatLoadModel({
    required this.segmentId,
    required this.localUuid,
    this.name,
    this.boilerHouseId,
    this.contour = PipeContour.heating,
    this.dnSupplyMm,
    this.tempSchedule,
    this.downstreamHousesCount = 0,
    this.heatingLoadGcalH = 0.0,
    this.dhwLoadGcalH = 0.0,
    this.totalLoadGcalH = 0.0,
    this.maxCapacityGcalH,
    this.loadRatioPercent,
    this.isBottleneck = false,
    this.hasSource = true,
  });

  factory SegmentHeatLoadModel.fromJson(Map<String, dynamic> json) {
    return SegmentHeatLoadModel(
      segmentId: _toInt(json['segment_id']) ?? 0,
      localUuid: (json['local_uuid'] ?? '').toString(),
      name: json['name']?.toString(),
      boilerHouseId: _toInt(json['boiler_house_id']),
      contour: PipeContour.fromWire(json['contour']?.toString()),
      dnSupplyMm: _toInt(json['dn_supply_mm']),
      tempSchedule: json['temp_schedule']?.toString(),
      downstreamHousesCount: _toInt(json['downstream_houses_count']) ?? 0,
      heatingLoadGcalH: _toDouble(json['heating_load_gcal_h']) ?? 0.0,
      dhwLoadGcalH: _toDouble(json['dhw_load_gcal_h']) ?? 0.0,
      totalLoadGcalH: _toDouble(json['total_load_gcal_h']) ?? 0.0,
      maxCapacityGcalH: _toDouble(json['max_capacity_gcal_h']),
      loadRatioPercent: _toDouble(json['load_ratio_percent']),
      isBottleneck: json['is_bottleneck'] == true,
      hasSource: json['has_source'] != false,
    );
  }
}

class BoilerHouseHeatLoadSummaryModel {
  final int? boilerHouseId;
  final String boilerHouseName;
  final int connectedHousesCount;
  final double heatingLoadGcalH;
  final double dhwLoadGcalH;
  final double totalLoadGcalH;
  final int bottlenecksCount;

  const BoilerHouseHeatLoadSummaryModel({
    this.boilerHouseId,
    required this.boilerHouseName,
    this.connectedHousesCount = 0,
    this.heatingLoadGcalH = 0.0,
    this.dhwLoadGcalH = 0.0,
    this.totalLoadGcalH = 0.0,
    this.bottlenecksCount = 0,
  });

  factory BoilerHouseHeatLoadSummaryModel.fromJson(Map<String, dynamic> json) {
    return BoilerHouseHeatLoadSummaryModel(
      boilerHouseId: _toInt(json['boiler_house_id']),
      boilerHouseName: (json['boiler_house_name'] ?? '').toString(),
      connectedHousesCount: _toInt(json['connected_houses_count']) ?? 0,
      heatingLoadGcalH: _toDouble(json['heating_load_gcal_h']) ?? 0.0,
      dhwLoadGcalH: _toDouble(json['dhw_load_gcal_h']) ?? 0.0,
      totalLoadGcalH: _toDouble(json['total_load_gcal_h']) ?? 0.0,
      bottlenecksCount: _toInt(json['bottlenecks_count']) ?? 0,
    );
  }
}

class NetworkLoadsAnalyticsModel {
  final int? boilerHouseId;
  final bool onlyBottlenecks;
  final int totalSegments;
  final int bottlenecksCount;
  final double totalHeatingLoadGcalH;
  final double totalDhwLoadGcalH;
  final double totalLoadGcalH;
  final List<SegmentHeatLoadModel> segments;
  final List<BoilerHouseHeatLoadSummaryModel> boilerHouses;

  const NetworkLoadsAnalyticsModel({
    this.boilerHouseId,
    this.onlyBottlenecks = false,
    this.totalSegments = 0,
    this.bottlenecksCount = 0,
    this.totalHeatingLoadGcalH = 0.0,
    this.totalDhwLoadGcalH = 0.0,
    this.totalLoadGcalH = 0.0,
    this.segments = const [],
    this.boilerHouses = const [],
  });

  factory NetworkLoadsAnalyticsModel.fromJson(Map<String, dynamic> json) {
    return NetworkLoadsAnalyticsModel(
      boilerHouseId: _toInt(json['boiler_house_id']),
      onlyBottlenecks: json['only_bottlenecks'] == true,
      totalSegments: _toInt(json['total_segments']) ?? 0,
      bottlenecksCount: _toInt(json['bottlenecks_count']) ?? 0,
      totalHeatingLoadGcalH: _toDouble(json['total_heating_load_gcal_h']) ?? 0.0,
      totalDhwLoadGcalH: _toDouble(json['total_dhw_load_gcal_h']) ?? 0.0,
      totalLoadGcalH: _toDouble(json['total_load_gcal_h']) ?? 0.0,
      segments: (json['segments'] as List? ?? const [])
          .whereType<Map>()
          .map((e) => SegmentHeatLoadModel.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      boilerHouses: (json['boiler_houses'] as List? ?? const [])
          .whereType<Map>()
          .map((e) => BoilerHouseHeatLoadSummaryModel.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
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
