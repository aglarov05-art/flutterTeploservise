import 'package:json_annotation/json_annotation.dart';
import '../utils/api_json.dart' show asDoubleOrNull;
import 'equipment_models.dart';

part 'incident_models.g.dart';

bool isWithdrawnGisStatus(String? status) =>
    status?.trim().toLowerCase() == 'отозвано';

/// Старые записи и обращения из ГИС содержат словесную степень серьёзности.
/// В Drift и в форме инцидента используется числовой код.
int? incidentSeverityCode(String? raw) => switch (raw?.trim().toLowerCase()) {
  'critical' => 1,
  'high' => 2,
  'normal' || 'medium' => 3,
  'low' => 4,
  final value? => int.tryParse(value),
  null => null,
};

enum IncidentStatus {
  @JsonValue('open')
  open,
  @JsonValue('in_progress')
  inProgress,
  @JsonValue('resolved')
  resolved,
  @JsonValue('closed')
  closed;

  String get title {
    return switch (this) {
      IncidentStatus.open => 'Открыт',
      IncidentStatus.inProgress => 'В работе',
      IncidentStatus.resolved => 'Решен',
      IncidentStatus.closed => 'Закрыт',
    };
  }

  static IncidentStatus fromAny(dynamic value) {
    if (value is String) {
      final normalized = value.toLowerCase();
      return switch (normalized) {
        'open' => IncidentStatus.open,
        'in_progress' || 'inprogress' => IncidentStatus.inProgress,
        'resolved' => IncidentStatus.resolved,
        'closed' => IncidentStatus.closed,
        _ => IncidentStatus.open,
      };
    } else if (value is Map<String, dynamic> && value.containsKey('value')) {
      return fromAny(value['value']);
    }
    return IncidentStatus.open;
  }
}

enum AudienceType {
  @JsonValue('broadcast')
  broadcast,
  @JsonValue('role_based')
  roleBased,
  @JsonValue('user_based')
  userBased;

  static AudienceType fromAny(dynamic value) {
    if (value is String) {
      final normalized = value.toLowerCase().replaceAll('_', '');
      return switch (normalized) {
        'broadcast' => AudienceType.broadcast,
        'rolebased' => AudienceType.roleBased,
        'userbased' => AudienceType.userBased,
        _ => AudienceType.broadcast,
      };
    }
    return AudienceType.broadcast;
  }
}

@JsonSerializable(fieldRename: FieldRename.snake)
class NotificationConfig {
  @JsonKey(fromJson: AudienceType.fromAny)
  final AudienceType type;
  final List<String>? roleIds;
  final List<int>? userIds;

  NotificationConfig({
    required this.type,
    this.roleIds,
    this.userIds,
  });

  factory NotificationConfig.fromJson(Map<String, dynamic> json) => _$NotificationConfigFromJson(json);
  Map<String, dynamic> toJson() => _$NotificationConfigToJson(this);
}

@JsonSerializable(fieldRename: FieldRename.snake)
class SavedLocationInfo {
  @JsonKey(fromJson: _idFromJson)
  final int id;
  final String name;
  final double latitude;
  final double longitude;
  final int? floors;
  final int? rooms;
  final double? totalArea;
  final int? residentsCount;
  final int? yearBuilt;

  SavedLocationInfo({
    required this.id,
    required this.name,
    required this.latitude,
    required this.longitude,
    this.floors,
    this.rooms,
    this.totalArea,
    this.residentsCount,
    this.yearBuilt,
  });

  factory SavedLocationInfo.fromJson(Map<String, dynamic> json) => _$SavedLocationInfoFromJson(json);
  Map<String, dynamic> toJson() => _$SavedLocationInfoToJson(this);
  
  static int _idFromJson(dynamic id) {
    if (id is int) return id;
    if (id is String) return int.tryParse(id) ?? 0;
    return 0;
  }
}

@JsonSerializable(fieldRename: FieldRename.snake)
class AffectedHouseDetail {
  final int savedLocationId;
  final double? area;
  final String? status;
  final int? residentsCount;
  final String? notes;
  final SavedLocationInfo? savedLocation;

  AffectedHouseDetail({
    required this.savedLocationId,
    this.area,
    this.status,
    this.residentsCount,
    this.notes,
    this.savedLocation,
  });

  factory AffectedHouseDetail.fromJson(Map<String, dynamic> json) => _$AffectedHouseDetailFromJson(json);
  Map<String, dynamic> toJson() => _$AffectedHouseDetailToJson(this);
}

@JsonSerializable(fieldRename: FieldRename.snake)
class BoilerHouseSummary {
  final int id;
  final String address;
  final double latitude;
  final double longitude;
  final int activeIncidentsCount;
  final int hasActiveIncidents;
  final String? siteNumber;
  final String? siteManager;
  final int? totalBoilersCount;
  final String? boilerHouseColorStatus; // "normal", "partial", "full"

  BoilerHouseSummary({
    required this.id,
    required this.address,
    required this.latitude,
    required this.longitude,
    required this.activeIncidentsCount,
    required this.hasActiveIncidents,
    this.siteNumber,
    this.siteManager,
    this.totalBoilersCount,
    this.boilerHouseColorStatus,
  });

  bool get hasActiveIncidentsBool => hasActiveIncidents > 0;

  factory BoilerHouseSummary.fromJson(Map<String, dynamic> json) => _$BoilerHouseSummaryFromJson(json);
  Map<String, dynamic> toJson() => _$BoilerHouseSummaryToJson(this);
}

@JsonSerializable(fieldRename: FieldRename.snake)
class IncidentResponse {
  final int id;
  final int? boilerHouseId;
  final String? title;
  final String? description;
  
  @JsonKey(fromJson: IncidentStatus.fromAny)
  final IncidentStatus? status;
  
  final String? severity;
  final int? resourceHotWaterStopped;
  final int? resourceHeatingStopped;
  final int? reportedBy;
  final int? assignedTo;
  final String? createdAt;
  final String? updatedAt;
  final String? resolvedAt;
  
  // Поля для запланированных инцидентов
  final String? startedAt;
  final String? finishedAt;
  @JsonKey(name: 'is_scheduled', defaultValue: false)
  final bool isScheduled;
  
  @JsonKey(name: 'local_uuid')
  final String? localUUID;
  
  final bool? localPendingAck;
  
  final List<int>? affectedHouseIds;
  final List<AffectedHouseDetail>? affectedHouseDetails;
  final BoilerHouseSummary? boilerHouse;
  final List<PhotoInfo>? photos;
  final NotificationConfig? notificationConfig;
  
  // Поля для управления котлами
  final List<int>? inactiveBoilerNumbers; // [1, 3] — номера неработающих котлов
  final bool? supplyFullyStopped;          // тумблер "Не поступает полностью"
  final String? colorStatus;               // "normal", "partial", "full"
  
  /// Автоматически завершить инцидент по наступлении finishedAt
  final bool autoResolveOnFinish;

  /// Последнее сообщение из чата инцидента (если есть)
  final IncidentComment? lastComment;

  // ─── ГИС ЖКХ: обращение с портала ───
  //
  // Заполнено ТОЛЬКО у инцидентов, загруженных из выгрузки обращений.
  // У созданного в приложении все поля null, и блок ГИС в карточке не
  // показывается: `isGisAppeal` — единственная проверка.
  final String? gisAppealGuid;
  final String? gisAppealNumber;
  final String? gisAppealDate;
  final String? gisThemeCode;
  final String? gisThemeName;
  final String? gisAddress;
  final String? gisPremisesNumber;
  final String? gisApplicantLastName;
  final String? gisApplicantFirstName;
  final String? gisApplicantMiddleName;
  final String? gisApplicantOrg;
  final String? gisApplicantEmail;
  final String? gisApplicantPhone;
  final String? gisAppealStatus;
  final String? gisText;
  final String? gisTopic;
  final String? gisSummary;
  final String? gisBriefSource;
  final String? gisDueDate;
  final bool gisAnswerNotRequired;
  final String? gisCollective;
  final String? gisAnswerText;
  final String? gisAnswerExecutorGuid;
  final String? gisAnswerExecutorName;
  final bool? gisAnswerMarkDone;
  final bool? gisAnswerAutoSend;
  final String? gisAnswerAt;

  // Снимок уведомления с сервера. Не включается автоматически в PUT.
  final int? accountId;
  final bool gisAnswerPretrialEnabled;
  final int? gisAnswerPretrialAttachmentId;
  final int? gisAnswerPretrialDebtNoticeId;
  final String? gisAnswerPretrialDeadline;
  @JsonKey(fromJson: asDoubleOrNull)
  final double? gisAnswerPretrialAmount;
  final String? gisAnswerPretrialText;
  final String? gisAnswerPretrialGeneratedAt;
  final String? gisAnswerFullText;
  final bool gisAnswerPretrialIncludeBreakdown;
  final String? gisAnswerPretrialPeriodDate;
  final String? gisAnswerPretrialPdfSha256;
  final String? gisAnswerPretrialStatus;

  // ─── ГИС тепловых сетей: привязка инцидента к участку/узлу ───
  final int? pipeSegmentId;
  final int? networkNodeId;
  final double? defectLatitude;
  final double? defectLongitude;

  // ─── Временный ремонт (хомуты / латки / времянки для плана ОЗП) ───
  @JsonKey(defaultValue: false)
  final bool isTemporaryRepair;
  final String? temporaryRepairType; // clamp | patch | bypass
  final String? temporaryRepairResolvedAt;

  // ─── Оборудование котельной: аварийный котёл и дефектные узлы/запчасти ───
  final int? equipmentUnitId;
  @JsonKey(defaultValue: false)
  final bool boilerStopped;
  final double? powerLossPercent;
  final double? powerLossMw;
  final double? powerLossGcalH;
  final String? boilerOperatingMode;
  final String? rootCauseSummary;
  final EquipmentUnitBrief? equipmentUnit;
  @JsonKey(defaultValue: <IncidentEquipmentUnitImpact>[])
  final List<IncidentEquipmentUnitImpact> equipmentUnitImpacts;
  @JsonKey(defaultValue: <IncidentEquipmentDefectModel>[])
  final List<IncidentEquipmentDefectModel> equipmentDefects;

  /// Установлен ли активный временный ремонт (хомут/латка ещё не снят).
  bool get hasActiveTemporaryRepair =>
      isTemporaryRepair &&
      (temporaryRepairResolvedAt == null || temporaryRepairResolvedAt!.isEmpty);

  /// Инцидент пришёл из ГИС ЖКХ — только такие отвечаются и выгружаются.
  bool get isGisAppeal =>
      gisAppealGuid != null && gisAppealGuid!.isNotEmpty;

  /// ГИС передаёт серверное время с часовым поясом. Старые снимки без
  /// смещения содержат московское время, включая дату без часов (00:00 МСК).
  /// Время импорта не подменяет отсутствующую дату регистрации.
  DateTime? get gisRegisteredAt => _gisRegisteredAt;
  late final DateTime? _gisRegisteredAt =
      isGisAppeal ? _parseGisRegistration(gisAppealDate) : null;

  static DateTime? _parseGisRegistration(String? raw) {
    final text = raw?.trim();
    if (text == null || text.isEmpty) return null;
    final parsed = DateTime.tryParse(text);
    if (parsed == null) return null;
    if (parsed.isUtc) return parsed.toLocal();
    final local = text.length == 10 ? '${text}T00:00:00' : text;
    return DateTime.tryParse('$local+03:00')?.toLocal();
  }

  /// Ровно 240 часов с регистрации. Отдельная колонка AD в файле ГИС
  /// содержит справочную дату портала и не меняет этот срок.
  DateTime? get gisReplyDeadline => gisAnswerNotRequired || isGisWithdrawn
      ? null
      : gisRegisteredAt?.add(const Duration(days: 10));

  late final String? _portalStatus =
      isGisAppeal ? gisAppealStatus?.trim().toLowerCase().replaceAll('ё', 'е') : null;

  bool get isGisCompletionConfirmed => switch (_portalStatus) {
    'исполнено' || 'закрыто' => true,
    _ => false,
  };

  /// Отзыв прекращает ожидание ответа, но не подтверждает его отправку.
  late final bool isGisWithdrawn = isGisAppeal && isWithdrawnGisStatus(gisAppealStatus);

  /// Старые снимки отозванного обращения могут содержать open. Для
  /// синхронизации сохраняем исходный status, для работы используем closed.
  IncidentStatus? get effectiveStatus =>
      isGisWithdrawn ? IncidentStatus.closed : status;

  bool get isClosedInApp =>
      effectiveStatus == IncidentStatus.resolved ||
      effectiveStatus == IncidentStatus.closed;

  /// Сохранение черновика может локально закрыть инцидент. Даже отметка
  /// выгрузки XLSX ещё не подтверждает, что портал принял ответ.
  bool get needsGisReply =>
      isGisAppeal &&
      !gisAnswerNotRequired &&
      !isGisCompletionConfirmed &&
      !isGisWithdrawn;

  /// Вкладка журнала отражает завершение работ в Teplo4. Срок ответа на
  /// портале проверяется отдельно, в том числе у завершённых инцидентов.
  bool get isDoneInJournal => isClosedInApp || isGisCompletionConfirmed;

  /// На карте показываем только текущие работы из журнала. У отозванного
  /// обращения ГИС внутренний статус может по-прежнему быть open.
  bool get isActiveNow => !isDoneInJournal && !isScheduledLocal;

  String? get journalStatusTitle {
    if (isGisWithdrawn || isGisCompletionConfirmed) return gisAppealStatus!.trim();
    if (status == IncidentStatus.resolved) return 'Решён';
    return status?.title;
  }

  bool gisReplyOverdueAt(DateTime now) {
    if (!needsGisReply) return false;
    final deadline = gisReplyDeadline;
    return deadline != null && !now.isBefore(deadline);
  }

  /// ФИО заявителя или название организации (у обращений от ЮЛ ФИО пустое).
  String? get gisApplicantName {
    final fio = [gisApplicantLastName, gisApplicantFirstName, gisApplicantMiddleName]
        .nonNulls
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty)
        .join(' ');
    if (fio.isNotEmpty) return fio;
    final org = gisApplicantOrg?.trim();
    return org == null || org.isEmpty ? null : org;
  }

  static final _premises = RegExp(
    r'(?:^|[,\s])(?:кв(?:артира)?|пом(?:ещение)?)(?=[.\s№\d])\.?\s*№?\s*(.+)$',
    caseSensitive: false,
  );

  /// ГИС передаёт дом и помещение отдельно. В некоторых выгрузках
  /// обозначение квартиры уже есть в адресе или в самом номере.
  String? gisAddressWithPremises({String? house}) {
    final address = (house ?? gisAddress)?.trim() ?? '';
    final number = gisPremisesNumber?.trim() ?? '';
    if (number.isEmpty) return address.isEmpty ? null : address;
    final prefixed = _premises.matchAsPrefix(number);
    final existing = _premises.firstMatch(address)?[1];
    if (existing?.toLowerCase() == (prefixed?[1] ?? number).toLowerCase()) return address;
    final label = prefixed == null ? 'пом. $number' : number;
    return address.isEmpty ? label : '$address, $label';
  }

  IncidentResponse({
    required this.id,
    this.boilerHouseId,
    this.title,
    this.description,
    this.status,
    this.severity,
    this.resourceHotWaterStopped,
    this.resourceHeatingStopped,
    this.reportedBy,
    this.assignedTo,
    this.createdAt,
    this.updatedAt,
    this.resolvedAt,
    this.startedAt,
    this.finishedAt,
    this.isScheduled = false,
    this.localUUID,
    this.localPendingAck,
    this.affectedHouseIds,
    this.affectedHouseDetails,
    this.boilerHouse,
    this.photos,
    this.notificationConfig,
    this.inactiveBoilerNumbers,
    this.supplyFullyStopped,
    this.colorStatus,
    this.autoResolveOnFinish = false,
    this.lastComment,
    this.gisAppealGuid,
    this.gisAppealNumber,
    this.gisAppealDate,
    this.gisThemeCode,
    this.gisThemeName,
    this.gisAddress,
    this.gisPremisesNumber,
    this.gisApplicantLastName,
    this.gisApplicantFirstName,
    this.gisApplicantMiddleName,
    this.gisApplicantOrg,
    this.gisApplicantEmail,
    this.gisApplicantPhone,
    this.gisAppealStatus,
    this.gisText,
    this.gisTopic,
    this.gisSummary,
    this.gisBriefSource,
    this.gisDueDate,
    this.gisAnswerNotRequired = false,
    this.gisCollective,
    this.gisAnswerText,
    this.gisAnswerExecutorGuid,
    this.gisAnswerExecutorName,
    this.gisAnswerMarkDone,
    this.gisAnswerAutoSend,
    this.gisAnswerAt,
    this.accountId,
    this.gisAnswerPretrialEnabled = false,
    this.gisAnswerPretrialAttachmentId,
    this.gisAnswerPretrialDebtNoticeId,
    this.gisAnswerPretrialDeadline,
    this.gisAnswerPretrialAmount,
    this.gisAnswerPretrialText,
    this.gisAnswerPretrialGeneratedAt,
    this.gisAnswerFullText,
    this.gisAnswerPretrialIncludeBreakdown = true,
    this.gisAnswerPretrialPeriodDate,
    this.gisAnswerPretrialPdfSha256,
    this.gisAnswerPretrialStatus,
    this.pipeSegmentId,
    this.networkNodeId,
    this.defectLatitude,
    this.defectLongitude,
    this.isTemporaryRepair = false,
    this.temporaryRepairType,
    this.temporaryRepairResolvedAt,
    this.equipmentUnitId,
    this.boilerStopped = false,
    this.powerLossPercent,
    this.powerLossMw,
    this.powerLossGcalH,
    this.boilerOperatingMode,
    this.rootCauseSummary,
    this.equipmentUnit,
    this.equipmentUnitImpacts = const [],
    this.equipmentDefects = const [],
  });

  /// Проверяет локально, запланирован ли инцидент (startedAt в будущем).
  /// НЕ используем серверный isScheduled — он не обновляется при наступлении startedAt.
  /// Аналогично iOS-версии: проверяем только по локальному времени.
  bool get isScheduledLocal {
    if (isGisAppeal) return false;
    if (status == IncidentStatus.resolved || status == IncidentStatus.closed) return false;
    if (startedAt == null) return false;
    final parsed = DateTime.tryParse(startedAt!);
    if (parsed == null) return false;
    return parsed.toLocal().isAfter(DateTime.now());
  }

  /// Для ГИС срок ответа не зависит от локального завершения инцидента.
  bool get isOverdue {
    if (isGisAppeal) return gisReplyOverdueAt(DateTime.now());
    if (finishedAt == null) return false;
    if (status == IncidentStatus.resolved || status == IncidentStatus.closed) return false;
    final parsed = DateTime.tryParse(finishedAt!);
    if (parsed == null) return false;
    return parsed.toLocal().isBefore(DateTime.now());
  }

  factory IncidentResponse.fromJson(Map<String, dynamic> json) => _$IncidentResponseFromJson(json);
  Map<String, dynamic> toJson() => _$IncidentResponseToJson(this);
}

@JsonSerializable(fieldRename: FieldRename.snake)
class PhotoInfo {
  final int id;
  final String url;
  @JsonKey(name: 'thumbnail_url')
  final String? thumbnailUrl;
  @JsonKey(name: 'created_at')
  final String? createdAt;

  PhotoInfo({
    required this.id,
    required this.url,
    this.thumbnailUrl,
    this.createdAt,
  });

  factory PhotoInfo.fromJson(Map<String, dynamic> json) => _$PhotoInfoFromJson(json);
  Map<String, dynamic> toJson() => _$PhotoInfoToJson(this);
}

@JsonSerializable(fieldRename: FieldRename.snake)
class AffectedHouseCreate {
  final int savedLocationId;
  final double? area;
  final String? status;
  final int? residentsCount;
  final String? notes;

  AffectedHouseCreate({
    required this.savedLocationId,
    this.area,
    this.status,
    this.residentsCount,
    this.notes,
  });

  factory AffectedHouseCreate.fromJson(Map<String, dynamic> json) => _$AffectedHouseCreateFromJson(json);
  Map<String, dynamic> toJson() => _$AffectedHouseCreateToJson(this);
}

@JsonSerializable(fieldRename: FieldRename.snake)
class IncidentCreate {
  final int? boilerHouseId;
  final String title;
  final String? description;
  final IncidentStatus? status;
  final String? severity;
  final int? resourceHotWaterStopped;
  final int? resourceHeatingStopped;
  final int? assignedTo;
  final List<int>? affectedHouseIds;
  final List<AffectedHouseCreate>? affectedHouseDetails;
  @JsonKey(name: 'notification_config')
  final NotificationConfig? notificationConfig;
  final String? createdAt;
  final List<int>? inactiveBoilerNumbers;
  final bool? supplyFullyStopped;
  final String? startedAt;
  final String? finishedAt;
  final bool? autoResolveOnFinish;
  final int? pipeSegmentId;
  final int? networkNodeId;
  final String? pipeSegmentLocalUuid;
  final String? networkNodeLocalUuid;
  final double? defectLatitude;
  final double? defectLongitude;
  final bool? isTemporaryRepair;
  final String? temporaryRepairType;
  final String? temporaryRepairResolvedAt;
  final int? equipmentUnitId;
  final String? equipmentUnitLocalUuid;
  final bool? boilerStopped;
  final double? powerLossPercent;
  final double? powerLossMw;
  final double? powerLossGcalH;
  final String? boilerOperatingMode;
  final String? rootCauseSummary;
  final List<IncidentEquipmentUnitImpact>? equipmentUnitImpacts;
  final List<IncidentEquipmentDefectDraft>? equipmentDefects;

  IncidentCreate({
    this.boilerHouseId,
    required this.title,
    this.description,
    this.status,
    this.severity,
    this.resourceHotWaterStopped,
    this.resourceHeatingStopped,
    this.assignedTo,
    this.affectedHouseIds,
    this.affectedHouseDetails,
    this.notificationConfig,
    this.createdAt,
    this.inactiveBoilerNumbers,
    this.supplyFullyStopped,
    this.startedAt,
    this.finishedAt,
    this.autoResolveOnFinish,
    this.pipeSegmentId,
    this.networkNodeId,
    this.pipeSegmentLocalUuid,
    this.networkNodeLocalUuid,
    this.defectLatitude,
    this.defectLongitude,
    this.isTemporaryRepair,
    this.temporaryRepairType,
    this.temporaryRepairResolvedAt,
    this.equipmentUnitId,
    this.equipmentUnitLocalUuid,
    this.boilerStopped,
    this.powerLossPercent,
    this.powerLossMw,
    this.powerLossGcalH,
    this.boilerOperatingMode,
    this.rootCauseSummary,
    this.equipmentUnitImpacts,
    this.equipmentDefects,
  });

  factory IncidentCreate.fromJson(Map<String, dynamic> json) => _$IncidentCreateFromJson(json);
  Map<String, dynamic> toJson() => _$IncidentCreateToJson(this);
}

@JsonSerializable(fieldRename: FieldRename.snake, includeIfNull: false)
class IncidentUpdate {
  final int? id;
  final int? boilerHouseId;
  final String? title;
  final String? description;
  final IncidentStatus? status;
  final String? severity;
  final int? resourceHotWaterStopped;
  final int? resourceHeatingStopped;
  final int? assignedTo;
  final List<int>? affectedHouseIds;
  final List<AffectedHouseCreate>? affectedHouseDetails;
  @JsonKey(name: 'notification_config')
  final NotificationConfig? notificationConfig;
  final String? createdAt;
  final String? resolvedAt;
  final List<int>? inactiveBoilerNumbers;
  final bool? supplyFullyStopped;
  final String? startedAt;
  final String? finishedAt;
  final bool? autoResolveOnFinish;

  // ─── Ответ на обращение ГИС ЖКХ ───
  //
  // Передаются только изменённые настройки. Сумму, текст и PDF создаёт сервер.
  final int? accountId;
  final bool? gisAnswerPretrialEnabled;
  final String? gisAnswerPretrialDeadline;
  final bool? gisAnswerPretrialIncludeBreakdown;
  final bool? gisAnswerPretrialRegenerate;
  final bool? gisAnswerPretrialConfirmRecipient;
  final String? gisAnswerPretrialExpectedTextSha256;
  @JsonKey(includeFromJson: false, includeToJson: false)
  final bool clearAccount;
  final String? gisAnswerText;
  final String? gisAnswerExecutorGuid;
  final String? gisAnswerExecutorName;
  final bool? gisAnswerMarkDone;
  final bool? gisAnswerAutoSend;
  final bool? gisAnswerDraftOnly;
  final int? pipeSegmentId;
  final int? networkNodeId;
  final String? pipeSegmentLocalUuid;
  final String? networkNodeLocalUuid;
  final double? defectLatitude;
  final double? defectLongitude;
  final bool? isTemporaryRepair;
  final String? temporaryRepairType;
  final String? temporaryRepairResolvedAt;
  final int? equipmentUnitId;
  final String? equipmentUnitLocalUuid;
  final bool? boilerStopped;
  final double? powerLossPercent;
  final double? powerLossMw;
  final double? powerLossGcalH;
  final String? boilerOperatingMode;
  final String? rootCauseSummary;
  final List<IncidentEquipmentUnitImpact>? equipmentUnitImpacts;
  final List<IncidentEquipmentDefectDraft>? equipmentDefects;
  @JsonKey(includeFromJson: false, includeToJson: false)
  final bool clearBoilerHouse;
  @JsonKey(includeFromJson: false, includeToJson: false)
  final bool clearPipeSegment;
  @JsonKey(includeFromJson: false, includeToJson: false)
  final bool clearNetworkNode;
  @JsonKey(includeFromJson: false, includeToJson: false)
  final bool clearEquipmentUnit;
  @JsonKey(includeFromJson: false, includeToJson: false)
  final bool clearPowerLoss;
  @JsonKey(includeFromJson: false, includeToJson: false)
  final bool clearBoilerOperatingMode;
  @JsonKey(includeFromJson: false, includeToJson: false)
  final bool clearRootCauseSummary;
  @JsonKey(includeFromJson: false, includeToJson: false)
  final bool clearTemporaryRepair;

  IncidentUpdate({
    this.id,
    this.boilerHouseId,
    this.clearBoilerHouse = false,
    this.clearAccount = false,
    this.accountId,
    this.gisAnswerPretrialEnabled,
    this.gisAnswerPretrialDeadline,
    this.gisAnswerPretrialIncludeBreakdown,
    this.gisAnswerPretrialRegenerate,
    this.gisAnswerPretrialConfirmRecipient,
    this.gisAnswerPretrialExpectedTextSha256,
    this.clearPipeSegment = false,
    this.clearNetworkNode = false,
    this.clearEquipmentUnit = false,
    this.clearPowerLoss = false,
    this.clearBoilerOperatingMode = false,
    this.clearRootCauseSummary = false,
    this.clearTemporaryRepair = false,
    this.title,
    this.description,
    this.status,
    this.severity,
    this.resourceHotWaterStopped,
    this.resourceHeatingStopped,
    this.assignedTo,
    this.affectedHouseIds,
    this.affectedHouseDetails,
    this.notificationConfig,
    this.createdAt,
    this.resolvedAt,
    this.inactiveBoilerNumbers,
    this.supplyFullyStopped,
    this.startedAt,
    this.finishedAt,
    this.autoResolveOnFinish,
    this.gisAnswerText,
    this.gisAnswerExecutorGuid,
    this.gisAnswerExecutorName,
    this.gisAnswerMarkDone,
    this.gisAnswerAutoSend,
    this.gisAnswerDraftOnly,
    this.pipeSegmentId,
    this.networkNodeId,
    this.pipeSegmentLocalUuid,
    this.networkNodeLocalUuid,
    this.defectLatitude,
    this.defectLongitude,
    this.isTemporaryRepair,
    this.temporaryRepairType,
    this.temporaryRepairResolvedAt,
    this.equipmentUnitId,
    this.equipmentUnitLocalUuid,
    this.boilerStopped,
    this.powerLossPercent,
    this.powerLossMw,
    this.powerLossGcalH,
    this.boilerOperatingMode,
    this.rootCauseSummary,
    this.equipmentUnitImpacts,
    this.equipmentDefects,
  });

  factory IncidentUpdate.fromJson(Map<String, dynamic> json) {
    final base = _$IncidentUpdateFromJson(json);
    bool isExplicitNull(String key) => json.containsKey(key) && json[key] == null;
    final clearBh = isExplicitNull('boiler_house_id');
    final clearAccount = isExplicitNull('account_id');
    final clearSeg = isExplicitNull('pipe_segment_id');
    final clearNode = isExplicitNull('network_node_id');
    final clearUnit = isExplicitNull('equipment_unit_id');
    final clearLoss = isExplicitNull('power_loss_percent') ||
        isExplicitNull('power_loss_mw') ||
        isExplicitNull('power_loss_gcal_h');
    final clearMode = isExplicitNull('boiler_operating_mode');
    final clearCause = isExplicitNull('root_cause_summary');
    final clearTemp = isExplicitNull('temporary_repair_type') &&
        json['is_temporary_repair'] == false;
    if (!clearBh &&
        !clearAccount &&
        !clearSeg &&
        !clearNode &&
        !clearUnit &&
        !clearLoss &&
        !clearMode &&
        !clearCause &&
        !clearTemp) {
      return base;
    }
    return IncidentUpdate(
      id: base.id,
      boilerHouseId: base.boilerHouseId,
      clearBoilerHouse: clearBh,
      clearAccount: clearAccount,
      accountId: base.accountId,
      gisAnswerPretrialEnabled: base.gisAnswerPretrialEnabled,
      gisAnswerPretrialDeadline: base.gisAnswerPretrialDeadline,
      gisAnswerPretrialIncludeBreakdown: base.gisAnswerPretrialIncludeBreakdown,
      gisAnswerPretrialRegenerate: base.gisAnswerPretrialRegenerate,
      gisAnswerPretrialConfirmRecipient: base.gisAnswerPretrialConfirmRecipient,
      gisAnswerPretrialExpectedTextSha256: base.gisAnswerPretrialExpectedTextSha256,
      clearPipeSegment: clearSeg,
      clearNetworkNode: clearNode,
      clearEquipmentUnit: clearUnit,
      clearPowerLoss: clearLoss,
      clearBoilerOperatingMode: clearMode,
      clearRootCauseSummary: clearCause,
      clearTemporaryRepair: clearTemp,
      title: base.title,
      description: base.description,
      status: base.status,
      severity: base.severity,
      resourceHotWaterStopped: base.resourceHotWaterStopped,
      resourceHeatingStopped: base.resourceHeatingStopped,
      assignedTo: base.assignedTo,
      affectedHouseIds: base.affectedHouseIds,
      affectedHouseDetails: base.affectedHouseDetails,
      notificationConfig: base.notificationConfig,
      createdAt: base.createdAt,
      resolvedAt: base.resolvedAt,
      inactiveBoilerNumbers: base.inactiveBoilerNumbers,
      supplyFullyStopped: base.supplyFullyStopped,
      startedAt: base.startedAt,
      finishedAt: base.finishedAt,
      autoResolveOnFinish: base.autoResolveOnFinish,
      gisAnswerText: base.gisAnswerText,
      gisAnswerExecutorGuid: base.gisAnswerExecutorGuid,
      gisAnswerExecutorName: base.gisAnswerExecutorName,
      gisAnswerMarkDone: base.gisAnswerMarkDone,
      gisAnswerAutoSend: base.gisAnswerAutoSend,
      gisAnswerDraftOnly: base.gisAnswerDraftOnly,
      pipeSegmentId: base.pipeSegmentId,
      networkNodeId: base.networkNodeId,
      pipeSegmentLocalUuid: base.pipeSegmentLocalUuid,
      networkNodeLocalUuid: base.networkNodeLocalUuid,
      defectLatitude: base.defectLatitude,
      defectLongitude: base.defectLongitude,
      isTemporaryRepair: base.isTemporaryRepair,
      temporaryRepairType: base.temporaryRepairType,
      temporaryRepairResolvedAt: base.temporaryRepairResolvedAt,
      equipmentUnitId: base.equipmentUnitId,
      equipmentUnitLocalUuid: base.equipmentUnitLocalUuid,
      boilerStopped: base.boilerStopped,
      powerLossPercent: base.powerLossPercent,
      powerLossMw: base.powerLossMw,
      powerLossGcalH: base.powerLossGcalH,
      boilerOperatingMode: base.boilerOperatingMode,
      rootCauseSummary: base.rootCauseSummary,
      equipmentUnitImpacts: base.equipmentUnitImpacts,
      equipmentDefects: base.equipmentDefects,
    );
  }

  Map<String, dynamic> toJson() {
    final map = _$IncidentUpdateToJson(this);
    if (clearAccount && accountId == null) map['account_id'] = null;
    if (clearBoilerHouse && boilerHouseId == null) {
      map['boiler_house_id'] = null;
    }
    if (clearPipeSegment &&
        pipeSegmentId == null &&
        (pipeSegmentLocalUuid == null || pipeSegmentLocalUuid!.isEmpty)) {
      map['pipe_segment_id'] = null;
      map['defect_latitude'] = null;
      map['defect_longitude'] = null;
    }
    if (clearNetworkNode &&
        networkNodeId == null &&
        (networkNodeLocalUuid == null || networkNodeLocalUuid!.isEmpty)) {
      map['network_node_id'] = null;
    }
    if (clearEquipmentUnit &&
        equipmentUnitId == null &&
        (equipmentUnitLocalUuid == null || equipmentUnitLocalUuid!.isEmpty)) {
      map['equipment_unit_id'] = null;
    }
    if (clearPowerLoss) {
      if (powerLossPercent == null) map['power_loss_percent'] = null;
      if (powerLossMw == null) map['power_loss_mw'] = null;
      if (powerLossGcalH == null) map['power_loss_gcal_h'] = null;
    }
    if (clearBoilerOperatingMode && boilerOperatingMode == null) {
      map['boiler_operating_mode'] = null;
    }
    if (clearRootCauseSummary &&
        (rootCauseSummary == null || rootCauseSummary!.trim().isEmpty)) {
      map['root_cause_summary'] = null;
    }
    if (clearTemporaryRepair && isTemporaryRepair != true) {
      map['is_temporary_repair'] = false;
      map['temporary_repair_type'] = null;
      map['temporary_repair_resolved_at'] = null;
    }
    return map;
  }
}

@JsonSerializable(fieldRename: FieldRename.snake)
class IncidentCommentAuthor {
  final int id;
  @JsonKey(name: 'full_name')
  final String? fullName;

  @JsonKey(name: 'first_name')
  final String? firstName;
  @JsonKey(name: 'last_name')
  final String? lastName;
  @JsonKey(name: 'middle_name')
  final String? middleName;
  @JsonKey(name: 'avatar_url')
  final String? avatarUrl;

  IncidentCommentAuthor({
    required this.id,
    this.fullName,
    this.firstName,
    this.lastName,
    this.middleName,
    this.avatarUrl,
  });

  String get formattedDisplayName {
    final first = firstName?.trim() ?? '';
    final last = lastName?.trim() ?? '';
    final middle = middleName?.trim() ?? '';

    final fioArray = [last, first, middle].where((s) => s.isNotEmpty).toList();
    if (fioArray.isNotEmpty) {
      return fioArray.join(' ');
    }
    return fullName ?? 'ID $id';
  }

  factory IncidentCommentAuthor.fromJson(Map<String, dynamic> json) => _$IncidentCommentAuthorFromJson(json);
  Map<String, dynamic> toJson() => _$IncidentCommentAuthorToJson(this);
}

@JsonSerializable(fieldRename: FieldRename.snake)
class IncidentComment {
  final int id;
  @JsonKey(name: 'incident_id')
  final int incidentId;
  final String text;
  @JsonKey(name: 'created_at')
  final String createdAt;
  @JsonKey(name: 'updated_at')
  final String? updatedAt;
  @JsonKey(name: 'user_id')
  final int? userId;
  final IncidentCommentAuthor? author;
  /// Жилец-автор. Сервер отдаёт `resident_author` с самого начала, но модель
  /// его не читала — поэтому сообщения жильцов подписывались «Unknown».
  @JsonKey(name: 'resident_author')
  final IncidentCommentAuthor? residentAuthor;
  /// ID жильца — отличает жильца от сотрудника, у которого user_id.
  @JsonKey(name: 'resident_id')
  final int? residentId;
  @JsonKey(name: 'sender_name')
  final String? senderName;
  @JsonKey(name: 'is_system_message', defaultValue: false)
  final bool isSystemMessage;

  @JsonKey(name: 'client_message_id')
  final String? clientMessageId;

  @JsonKey(name: 'attachment_url')
  final String? attachmentUrl;

  @JsonKey(name: 'attachment_name')
  final String? attachmentName;

  @JsonKey(name: 'attachment_size')
  final int? attachmentSize;

  @JsonKey(name: 'attachment_content_type')
  final String? attachmentContentType;

  /// Локальный статус Optimistic UI для сообщений из `offline_outbox`
  /// (`pending` | `syncing` | `failed_needs_review`). Null для серверных.
  @JsonKey(includeFromJson: false, includeToJson: false)
  final String? localOutboxStatus;

  /// ID строки в `offline_outbox` (для «Повторить» / «Удалить»).
  @JsonKey(includeFromJson: false, includeToJson: false)
  final int? localOutboxId;

  /// Текст ошибки доставки (для красной иконки ❗).
  @JsonKey(includeFromJson: false, includeToJson: false)
  final String? localOutboxError;

  /// Путь к постоянной локальной копии вложения до отправки на сервер.
  @JsonKey(includeFromJson: false, includeToJson: false)
  final String? localAttachmentPath;

  IncidentComment({
    required this.id,
    required this.incidentId,
    required this.text,
    required this.createdAt,
    this.updatedAt,
    this.userId,
    this.author,
    this.residentAuthor,
    this.residentId,
    this.senderName,
    this.isSystemMessage = false,
    this.clientMessageId,
    this.attachmentUrl,
    this.attachmentName,
    this.attachmentSize,
    this.attachmentContentType,
    this.localOutboxStatus,
    this.localOutboxId,
    this.localOutboxError,
    this.localAttachmentPath,
  });

  bool get isEdited => updatedAt != null && updatedAt!.isNotEmpty;

  bool get isPendingLocal =>
      localOutboxStatus == 'pending' ||
      localOutboxStatus == 'syncing' ||
      (localOutboxStatus == null && id < 0);

  bool get isFailedLocal => localOutboxStatus == 'failed_needs_review';

  bool get hasAttachment =>
      (attachmentUrl != null && attachmentUrl!.isNotEmpty) ||
      (localAttachmentPath != null && localAttachmentPath!.isNotEmpty) ||
      (attachmentName != null && attachmentName!.isNotEmpty);

  bool get isImageAttachment {
    final ct = (attachmentContentType ?? '').toLowerCase();
    if (ct.startsWith('image/')) return true;
    final name = (attachmentName ?? localAttachmentPath ?? attachmentUrl ?? '').toLowerCase();
    return name.endsWith('.jpg') ||
        name.endsWith('.jpeg') ||
        name.endsWith('.png') ||
        name.endsWith('.webp') ||
        name.endsWith('.gif') ||
        name.endsWith('.heic');
  }

  /// Имя автора для подписи сообщения.
  ///
  /// Порядок: сотрудник → жилец → имя, сохранённое в самом сообщении.
  /// Раньше `resident_author` не читался вовсе, а последним шагом стояло
  /// «Unknown» — английское слово в русском интерфейсе, по которому к тому
  /// же нельзя понять, кто написал.
  String get displayName {
    if (author != null) return author!.formattedDisplayName;
    if (residentAuthor != null) return residentAuthor!.formattedDisplayName;
    if (senderName != null && senderName!.isNotEmpty) return senderName!;
    if (isResidentComment) return 'Жилец';
    return userId != null ? 'Сотрудник №$userId' : 'Неизвестный автор';
  }

  /// Сообщение от жильца, а не от сотрудника.
  ///
  /// Признак — наличие resident_id / resident_author. Прежняя проверка
  /// «user_id пустой» ошибалась на системных сообщениях (их тоже пишут без
  /// user_id) и считала их сообщениями жильцов.
  bool get isResidentComment =>
      residentId != null || residentAuthor != null ||
      (!isSystemMessage && (userId == null || userId == 0));

  factory IncidentComment.fromJson(Map<String, dynamic> json) => _$IncidentCommentFromJson(json);
  Map<String, dynamic> toJson() => _$IncidentCommentToJson(this);
}
