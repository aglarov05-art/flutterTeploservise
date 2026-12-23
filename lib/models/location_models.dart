import 'package:json_annotation/json_annotation.dart';
import '../utils/api_json.dart';
import 'incident_models.dart';

part 'location_models.g.dart';

const noBoilerBalanceReason = 'auto_no_boiler';

/// Правило сервера для старого снимка и смены режима организации.
/// Ручной возврат сохраняет силу и при удалении котельной.
({bool off, String? reason, String? since}) houseBalance({
  required bool isRsoOnly,
  required int? boilerHouseId,
  required bool? isOffBalance,
  required bool? manual,
  required String? reason,
  required String? since,
}) {
  final off = isOffBalance == true;
  if (manual == true || (off && reason != noBoilerBalanceReason)) {
    return (off: off, reason: reason, since: since);
  }
  if (isRsoOnly && (boilerHouseId ?? 0) == 0) {
    return (off: true, reason: noBoilerBalanceReason, since: off ? since : null);
  }
  return (off: false, reason: null, since: null);
}

@JsonSerializable(fieldRename: FieldRename.snake)
class SavedLocationResponse {
  final int id;
  final int? userId;
  final String name;
  final double latitude;
  final double longitude;
  final String? managementCompanyId;
  final int? boilerHouseId;
  final int? floors;
  final int? residentsCount;
  final int? rooms;
  final double? totalArea;
  final int? yearBuilt;
  final String? fiasHouseGuid;
  @JsonKey(name: 'fias_ao_guid', readValue: readApiIdentifier)
  final String? fiasAOGuid;
  @JsonKey(name: 'location_uuid', readValue: readApiIdentifier)
  final String? locationUUID;
  final bool? providesHeating;
  final bool? providesHotWater;
  final double? heatLoadHeatingGcalH;
  final double? heatLoadDhwGcalH;
  final String? cadastralNumber;
  final String? commissioningDate;
  final String? managementCompanyName;
  final int? accountsCount;
  final int? tariffsCount;
  final bool? canDelete;
  final String? stoveType;
  final String? housingType;
  final int? entrancesCount;
  // Нежилые помещения: `rooms` — это КВАРТИРЫ, нежилые в него не входят.
  // Параметры 11532 и 14532 листа «Информация о МКД» шаблона ГИС.
  final int? nonlivingCount;
  final double? nonlivingArea;
  // ГИС ЖКХ — лист «Характеристики МКД» шаблона импорта сведений о МКД.
  final String? gisOktmo;
  final String? gisState;
  final String? gisLifecycleStage;
  final int? undergroundFloors;
  final String? gisTimezone;
  final bool? gisCulturalHeritage;
  final bool? gisFederalProperty;
  final bool? gisMunicipalProperty;
  final String? gisHostelType;
  final String? gisStatus;
  final bool? isOffBalance;
  final String? offBalanceReason;
  final bool? offBalanceManual;
  final String? offBalanceSince;
  final String? gisHouseKind;
  final String? gisUniqueNumber;
  final Map<String, dynamic>? additionalData;
  final String createdAt;
  final String? updatedAt;
  final List<PhotoInfo>? photos;
  final List<AccountResponse>? accounts;

  SavedLocationResponse({
    required this.id,
    this.userId,
    required this.name,
    required this.latitude,
    required this.longitude,
    this.managementCompanyId,
    this.boilerHouseId,
    this.floors,
    this.residentsCount,
    this.rooms,
    this.totalArea,
    this.yearBuilt,
    this.fiasHouseGuid,
    this.fiasAOGuid,
    this.locationUUID,
    this.providesHeating,
    this.providesHotWater,
    this.heatLoadHeatingGcalH,
    this.heatLoadDhwGcalH,
    this.cadastralNumber,
    this.commissioningDate,
    this.managementCompanyName,
    this.accountsCount,
    this.tariffsCount,
    this.canDelete,
    this.stoveType,
    this.housingType,
    this.entrancesCount,
    this.nonlivingCount,
    this.nonlivingArea,
    this.gisOktmo,
    this.gisState,
    this.gisLifecycleStage,
    this.undergroundFloors,
    this.gisTimezone,
    this.gisCulturalHeritage,
    this.gisFederalProperty,
    this.gisMunicipalProperty,
    this.gisHostelType,
    this.gisStatus,
    this.isOffBalance,
    this.offBalanceReason,
    this.offBalanceManual,
    this.offBalanceSince,
    this.gisHouseKind,
    this.gisUniqueNumber,
    this.additionalData,
    required this.createdAt,
    this.updatedAt,
    this.photos,
    this.accounts,
  });

  factory SavedLocationResponse.fromJson(Map<String, dynamic> json) => _$SavedLocationResponseFromJson(json);
  Map<String, dynamic> toJson() => _$SavedLocationResponseToJson(this);

  bool isOffBalanceFor({required bool isRsoOnly}) => houseBalance(
    isRsoOnly: isRsoOnly,
    boilerHouseId: boilerHouseId,
    isOffBalance: isOffBalance,
    manual: offBalanceManual,
    reason: offBalanceReason,
    since: offBalanceSince,
  ).off;
}

@JsonSerializable(fieldRename: FieldRename.snake)
class SavedLocationCreate {
  final String name;
  final double latitude;
  final double longitude;
  final String? managementCompanyId;
  final int? boilerHouseId;
  final int? floors;
  final int? residentsCount;
  final int? rooms;
  final double? totalArea;
  final int? yearBuilt;
  final String? fiasHouseGuid;
  @JsonKey(name: 'fias_ao_guid', readValue: readApiIdentifier)
  final String? fiasAOGuid;
  @JsonKey(name: 'location_uuid', readValue: readApiIdentifier)
  final String? locationUUID;
  final bool? providesHeating;
  final bool? providesHotWater;
  final double? heatLoadHeatingGcalH;
  final double? heatLoadDhwGcalH;
  final String? cadastralNumber;
  final String? commissioningDate;
  final String? stoveType;
  final String? housingType;
  final int? entrancesCount;
  // Нежилые помещения: `rooms` — это КВАРТИРЫ, нежилые в него не входят.
  // Параметры 11532 и 14532 листа «Информация о МКД» шаблона ГИС.
  final int? nonlivingCount;
  final double? nonlivingArea;
  // ГИС ЖКХ — лист «Характеристики МКД» шаблона импорта сведений о МКД.
  final String? gisOktmo;
  final String? gisState;
  final String? gisLifecycleStage;
  final int? undergroundFloors;
  final String? gisTimezone;
  final bool? gisCulturalHeritage;
  final bool? gisFederalProperty;
  final bool? gisMunicipalProperty;
  final String? gisHostelType;
  final String? gisStatus;
  final bool? isOffBalance;
  final String? offBalanceReason;
  final bool? offBalanceManual;
  final String? offBalanceSince;
  final String? gisHouseKind;
  final Map<String, dynamic>? additionalData;

  SavedLocationCreate({
    required this.name,
    required this.latitude,
    required this.longitude,
    this.managementCompanyId,
    this.boilerHouseId,
    this.floors,
    this.residentsCount,
    this.rooms,
    this.totalArea,
    this.yearBuilt,
    this.fiasHouseGuid,
    this.fiasAOGuid,
    this.locationUUID,
    this.providesHeating,
    this.providesHotWater,
    this.heatLoadHeatingGcalH,
    this.heatLoadDhwGcalH,
    this.cadastralNumber,
    this.commissioningDate,
    this.stoveType,
    this.housingType,
    this.entrancesCount,
    this.nonlivingCount,
    this.nonlivingArea,
    this.gisOktmo,
    this.gisState,
    this.gisLifecycleStage,
    this.undergroundFloors,
    this.gisTimezone,
    this.gisCulturalHeritage,
    this.gisFederalProperty,
    this.gisMunicipalProperty,
    this.gisHostelType,
    this.gisStatus,
    this.isOffBalance,
    this.offBalanceReason,
    this.offBalanceManual,
    this.offBalanceSince,
    this.gisHouseKind,
    this.additionalData,
  });

  factory SavedLocationCreate.fromJson(Map<String, dynamic> json) => _$SavedLocationCreateFromJson(json);
  Map<String, dynamic> toJson() => _$SavedLocationCreateToJson(this);
}

// includeIfNull: false — иначе null-поля ГИС уехали бы на сервер как
// «присланные» и затёрли уже заполненные значения.
@JsonSerializable(fieldRename: FieldRename.snake, includeIfNull: false)
class SavedLocationUpdate {
  final String? name;
  final double? latitude;
  final double? longitude;
  final String? managementCompanyId;
  final int? boilerHouseId;
  final int? floors;
  final int? residentsCount;
  final int? rooms;
  final double? totalArea;
  final int? yearBuilt;
  final String? fiasHouseGuid;
  @JsonKey(name: 'fias_ao_guid', readValue: readApiIdentifier)
  final String? fiasAOGuid;
  @JsonKey(name: 'location_uuid', readValue: readApiIdentifier)
  final String? locationUUID;
  final bool? providesHeating;
  final bool? providesHotWater;
  final double? heatLoadHeatingGcalH;
  final double? heatLoadDhwGcalH;
  final String? cadastralNumber;
  final String? commissioningDate;
  final String? stoveType;
  final String? housingType;
  final int? entrancesCount;
  // Нежилые помещения: `rooms` — это КВАРТИРЫ, нежилые в него не входят.
  // Параметры 11532 и 14532 листа «Информация о МКД» шаблона ГИС.
  final int? nonlivingCount;
  final double? nonlivingArea;
  // ГИС ЖКХ — лист «Характеристики МКД» шаблона импорта сведений о МКД.
  final String? gisOktmo;
  final String? gisState;
  final String? gisLifecycleStage;
  final int? undergroundFloors;
  final String? gisTimezone;
  final bool? gisCulturalHeritage;
  final bool? gisFederalProperty;
  final bool? gisMunicipalProperty;
  final String? gisHostelType;
  final String? gisStatus;
  final bool? isOffBalance;
  final String? offBalanceReason;
  final bool? offBalanceManual;
  final String? offBalanceSince;
  final String? gisHouseKind;
  final Map<String, dynamic>? additionalData;

  // В частичном PUT отсутствие ключа сохраняет прежний тип. Явный null
  // передаём только при сбросе, в том числе при отправке отложенной правки.
  @JsonKey(includeFromJson: false, includeToJson: false)
  bool clearHouseKind;

  SavedLocationUpdate({
    this.clearHouseKind = false,
    this.name,
    this.latitude,
    this.longitude,
    this.managementCompanyId,
    this.boilerHouseId,
    this.floors,
    this.residentsCount,
    this.rooms,
    this.totalArea,
    this.yearBuilt,
    this.fiasHouseGuid,
    this.fiasAOGuid,
    this.locationUUID,
    this.providesHeating,
    this.providesHotWater,
    this.heatLoadHeatingGcalH,
    this.heatLoadDhwGcalH,
    this.cadastralNumber,
    this.commissioningDate,
    this.stoveType,
    this.housingType,
    this.entrancesCount,
    this.nonlivingCount,
    this.nonlivingArea,
    this.gisOktmo,
    this.gisState,
    this.gisLifecycleStage,
    this.undergroundFloors,
    this.gisTimezone,
    this.gisCulturalHeritage,
    this.gisFederalProperty,
    this.gisMunicipalProperty,
    this.gisHostelType,
    this.gisStatus,
    this.isOffBalance,
    this.offBalanceReason,
    this.offBalanceManual,
    this.offBalanceSince,
    this.gisHouseKind,
    this.additionalData,
  });

  factory SavedLocationUpdate.fromJson(Map<String, dynamic> json) =>
      _$SavedLocationUpdateFromJson(json)
        ..clearHouseKind = json.containsKey('gis_house_kind') && json['gis_house_kind'] == null;
  Map<String, dynamic> toJson() {
    final json = _$SavedLocationUpdateToJson(this);
    if (clearHouseKind && gisHouseKind == null) json['gis_house_kind'] = null;
    return json;
  }
}

@JsonSerializable(fieldRename: FieldRename.snake)
class AccountResponse {
  final int id;
  final int? locationId;
  final String accountNumber;
  final String? address;
  @JsonKey(includeIfNull: false)
  final String? notes;
  final String? fio;
  final String? phone;
  final String? email;
  final double? area;
  final String? serviceType;
  final String? status;
  final String? jkuIdentifier;
  final String? openDate;
  final String? closeDate;
  final String? cadastralNumber;
  final int? roomsCount;
  // ГИС ЖКХ — листы «Основные сведения» и «Помещения» шаблона импорта ЛС.
  final String? gisEls;
  final String? gisAccountType;
  final bool? gisIsTenant;
  final bool? gisIsSplit;
  final String? gisLastName;
  final String? gisFirstName;
  final String? gisMiddleName;
  final String? gisSnils;
  final String? gisDocType;
  final String? gisDocNumber;
  final String? gisDocSeries;
  final String? gisDocDate;
  final String? gisOgrn;
  final String? gisNza;
  final String? gisKpp;
  final double? livingArea;
  final double? heatedArea;
  final int? residentsCount;
  final String? gisPremisesType;
  final String? gisPremisesNumber;
  final String? gisPremiseUniqueNumber;
  final String? gisPremiseGuid;
  final String? gisRegistrySource;
  final String? gisRegistryDate;
  final String? gisRoomNumber;
  final double? gisPaymentShare;
  // Листы «Жилые помещения» и «Нежилые помещения» шаблона МКД.
  // Характеристика помещения обязательна при «Информация подтверждена
  // поставщиком» = «Да»: без неё портал отклоняет строку (INT004144).
  final String? gisPremisesCharacteristic;
  final String? gisEntranceNumber;
  final bool? gisCommonProperty;
  final bool? gisConfirmed;
  // Лист «Доп критерии поиска в ЕГРП» шаблона МКД: нужен, когда
  // привязать помещение по кадастровому номеру не удалось.
  final String? gisEgrpConditionalNumber;
  final String? gisEgrpRegistrationNumber;
  final String? gisEgrpRegistrationDate;
  final String? gisStatus;
  final String createdAt;
  final String? updatedAt;
  @JsonKey(name: 'location_uuid', readValue: readApiIdentifier)
  final String? locationUUID;

  AccountResponse({
    required this.id,
    this.locationId,
    required this.accountNumber,
    this.address,
    this.notes,
    this.fio,
    this.phone,
    this.email,
    this.area,
    this.serviceType,
    this.status,
    this.jkuIdentifier,
    this.openDate,
    this.closeDate,
    this.cadastralNumber,
    this.roomsCount,
    this.gisEls,
    this.gisAccountType,
    this.gisIsTenant,
    this.gisIsSplit,
    this.gisLastName,
    this.gisFirstName,
    this.gisMiddleName,
    this.gisSnils,
    this.gisDocType,
    this.gisDocNumber,
    this.gisDocSeries,
    this.gisDocDate,
    this.gisOgrn,
    this.gisNza,
    this.gisKpp,
    this.livingArea,
    this.heatedArea,
    this.residentsCount,
    this.gisPremisesType,
    this.gisPremisesNumber,
    this.gisPremiseUniqueNumber,
    this.gisPremiseGuid,
    this.gisRegistrySource,
    this.gisRegistryDate,
    this.gisRoomNumber,
    this.gisPaymentShare,
    this.gisPremisesCharacteristic,
    this.gisEntranceNumber,
    this.gisCommonProperty,
    this.gisConfirmed,
    this.gisEgrpConditionalNumber,
    this.gisEgrpRegistrationNumber,
    this.gisEgrpRegistrationDate,
    this.gisStatus,
    required this.createdAt,
    this.updatedAt,
    this.locationUUID,
  });

  // В старом офлайн-снимке у помещения без ЛС может быть null.
  factory AccountResponse.fromJson(Map<String, dynamic> json) =>
      _$AccountResponseFromJson(json['account_number'] == null
          ? {...json, 'account_number': ''}
          : json);
  Map<String, dynamic> toJson() => _$AccountResponseToJson(this);
}

@JsonSerializable(fieldRename: FieldRename.snake)
class AccountCreate {
  final int locationId;
  final String accountNumber;
  final String? address;
  final String? fio;
  final String? phone;
  final String? email;
  final double? area;
  final String? serviceType;
  final String? status;
  final String? jkuIdentifier;
  final String? openDate;
  final String? closeDate;
  final String? cadastralNumber;
  final int? roomsCount;
  // Помещение в ГИС — это лицевой счёт, поэтому тип, номер помещения и
  // подъезд нужны уже при создании. Раньше их собирала форма, но
  // AccountCreate этих полей не знал, и введённое оператором терялось:
  // счёт приходилось открывать заново и заполнять второй раз.
  @JsonKey(includeIfNull: false)
  final String? gisAccountType;
  @JsonKey(includeIfNull: false)
  final String? gisPremisesCharacteristic;
  @JsonKey(includeIfNull: false)
  final double? gisPaymentShare;
  final String? gisPremisesType;
  final String? gisPremisesNumber;
  final String? gisEntranceNumber;

  AccountCreate({
    required this.locationId,
    required this.accountNumber,
    this.address,
    this.fio,
    this.phone,
    this.email,
    this.area,
    this.serviceType,
    this.status,
    this.jkuIdentifier,
    this.openDate,
    this.closeDate,
    this.cadastralNumber,
    this.roomsCount,
    this.gisAccountType,
    this.gisPremisesCharacteristic,
    this.gisPaymentShare,
    this.gisPremisesType,
    this.gisPremisesNumber,
    this.gisEntranceNumber,
  });

  factory AccountCreate.fromJson(Map<String, dynamic> json) => _$AccountCreateFromJson(json);
  Map<String, dynamic> toJson() => _$AccountCreateToJson(this);
}

// includeIfNull: false — КРИТИЧНО для полей ГИС. По умолчанию toJson()
// отправляет все null, сервер считает их присланными и обнуляет то, что
// в базе уже заполнено (например ЕЛС, который правили в другом экране).
@JsonSerializable(fieldRename: FieldRename.snake, includeIfNull: false)
class AccountUpdate {
  final int? locationId;
  final String? accountNumber;
  final String? address;
  final String? fio;
  final String? phone;
  final String? email;
  final double? area;
  final String? serviceType;
  final String? status;
  final String? jkuIdentifier;
  final String? openDate;
  final String? closeDate;
  final String? cadastralNumber;
  final int? roomsCount;
  // ГИС ЖКХ.
  final String? gisEls;
  final String? gisAccountType;
  final bool? gisIsTenant;
  final bool? gisIsSplit;
  final String? gisLastName;
  final String? gisFirstName;
  final String? gisMiddleName;
  final String? gisSnils;
  final String? gisDocType;
  final String? gisDocNumber;
  final String? gisDocSeries;
  final String? gisDocDate;
  final String? gisOgrn;
  final String? gisNza;
  final String? gisKpp;
  final double? livingArea;
  final double? heatedArea;
  final int? residentsCount;
  final String? gisPremisesType;
  final String? gisPremisesNumber;
  final String? gisRoomNumber;
  final double? gisPaymentShare;
  // Листы «Жилые/Нежилые помещения» шаблона МКД.
  final String? gisPremisesCharacteristic;
  final String? gisEntranceNumber;
  final bool? gisCommonProperty;
  final bool? gisConfirmed;
  // Лист «Доп критерии поиска в ЕГРП» шаблона МКД: нужен, когда
  // привязать помещение по кадастровому номеру не удалось.
  final String? gisEgrpConditionalNumber;
  final String? gisEgrpRegistrationNumber;
  final String? gisEgrpRegistrationDate;

  /// Изменённые пользователем поля, которые нужно явно очистить.
  @JsonKey(includeFromJson: false, includeToJson: false)
  final Set<String> clearedFields;

  AccountUpdate({
    this.clearedFields = const {},
    this.locationId,
    this.accountNumber,
    this.address,
    this.fio,
    this.phone,
    this.email,
    this.area,
    this.serviceType,
    this.status,
    this.jkuIdentifier,
    this.openDate,
    this.closeDate,
    this.cadastralNumber,
    this.roomsCount,
    this.gisEls,
    this.gisAccountType,
    this.gisIsTenant,
    this.gisIsSplit,
    this.gisLastName,
    this.gisFirstName,
    this.gisMiddleName,
    this.gisSnils,
    this.gisDocType,
    this.gisDocNumber,
    this.gisDocSeries,
    this.gisDocDate,
    this.gisOgrn,
    this.gisNza,
    this.gisKpp,
    this.livingArea,
    this.heatedArea,
    this.residentsCount,
    this.gisPremisesType,
    this.gisPremisesNumber,
    this.gisRoomNumber,
    this.gisPaymentShare,
    this.gisPremisesCharacteristic,
    this.gisEntranceNumber,
    this.gisCommonProperty,
    this.gisConfirmed,
    this.gisEgrpConditionalNumber,
    this.gisEgrpRegistrationNumber,
    this.gisEgrpRegistrationDate,
  });

  factory AccountUpdate.fromJson(Map<String, dynamic> json) => _$AccountUpdateFromJson(json);
  Map<String, dynamic> toJson() => {
        for (final name in clearedFields) name: null,
        ..._$AccountUpdateToJson(this),
      };
}

/// Explicit ordering for the address book. Omit for the default search ranking.
enum HouseDirectorySort {
  nameAsc('name_asc'),
  nameDesc('name_desc'),
  areaAsc('area_asc'),
  areaDesc('area_desc'),
  floorsAsc('floors_asc'),
  floorsDesc('floors_desc');

  final String code;
  const HouseDirectorySort(this.code);
}

/// Тип объекта в реестре. Высота, число квартир и старое оформление
/// 3D-контура не определяют, относится ли дом к ИЖС.
enum HouseBuildingKind {
  mkd('МКД', 'mkd', 'MKD'),
  privateHouse('ИЖС', 'private', 'ZHD'),
  block('Дом блокированной застройки', 'block', 'BLOCK'),
  unknown('Не определён', 'unknown', null);

  final String label;
  final String additionalDataKey;
  final String? gisCode;
  const HouseBuildingKind(this.label, this.additionalDataKey, this.gisCode);

  /// UNKNOWN is only a query value. An unclassified house is stored as null.
  String get filterCode => gisCode ?? 'UNKNOWN';

  static HouseBuildingKind fromGis(Object? code) =>
      switch (code?.toString().trim().toUpperCase()) {
        'MKD' => mkd,
        'ZHD' => privateHouse,
        'BLOCK' => block,
        _ => unknown,
      };
}

/// Ключ оформления 3D-контура, совместимый с прежними версиями клиента.
const String kHouseBuildingKindKey = 'building_kind';

HouseBuildingKind resolveHouseBuildingKind(SavedLocationResponse loc) =>
    HouseBuildingKind.fromGis(loc.gisHouseKind);

/// В одном адресе могут быть разные объекты реестра.
String houseRegistryLabel(SavedLocationResponse house) =>
    houseRegistryText(house.gisHouseKind, house.gisUniqueNumber);

String houseRegistryText(Object? kind, Object? uniqueNumber) {
  final label = HouseBuildingKind.fromGis(kind).label;
  final number = uniqueNumber?.toString().trim() ?? '';
  return number.isEmpty ? label : '$label · ГИС № $number';
}

/// Рекомендуемая высота 3D-здания дома (м) по этажности и типу (МКД vs частный дом).
double resolveHouseDefaultHeightM(SavedLocationResponse loc) {
  final floors = loc.floors;
  if (floors != null && floors >= 1) {
    return (floors * 3.0).clamp(3.0, 75.0);
  }
  return resolveHouseBuildingKind(loc) == HouseBuildingKind.privateHouse ? 5.5 : 12.0;
}
