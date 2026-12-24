import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:drift/drift.dart';
import '../services/tenant_service.dart';
import 'connection.dart';
import 'offline_identity.dart';

part 'database.g.dart';

// ----------------------------------------------------------------------
// Exact 1-to-1 Mapping of iOS Swift CoreData Entities
// ----------------------------------------------------------------------

@DataClassName('ActionLogDb')
class ActionLogs extends Table {
  TextColumn get id => text()(); // UUID attributeType="UUID"
  IntColumn get actionIdRaw => integer().nullable()();
  TextColumn get boilerHouseID => text().nullable()();
  TextColumn get locationID => text().nullable()();
  TextColumn get message => text()();
  BlobColumn get metadata => blob().nullable()();
  TextColumn get scope => text().nullable()();
  TextColumn get screen => text().nullable()();
  DateTimeColumn get timestamp => dateTime()();
  TextColumn get type => text()();
  TextColumn get userId => text().nullable()();
  TextColumn get userName => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('AppUserDb')
class AppUsers extends Table {
  TextColumn get activeStatus => text().nullable()();
  DateTimeColumn get blockedAt => dateTime().nullable()();
  TextColumn get blockedBy => text().nullable()();
  TextColumn get blockedReason => text().nullable()();
  DateTimeColumn get createdAt => dateTime().nullable()();
  TextColumn get createdBy => text().nullable()();
  // using Text for Transformable (JSON string representation of NSDictionary)
  TextColumn get customPermissions => text().nullable()(); 
  DateTimeColumn get deactivatedAt => dateTime().nullable()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get deletedBy => text().nullable()();
  TextColumn get displayName => text().nullable()();
  BoolColumn get emailVerified => boolean().withDefault(const Constant(false))();
  TextColumn get fullName => text().nullable()();
  DateTimeColumn get inviteSentAt => dateTime().nullable()();
  TextColumn get inviteToken => text().nullable()();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();
  BoolColumn get isAdmin => boolean().withDefault(const Constant(false))();
  BoolColumn get isBlocked => boolean().withDefault(const Constant(false))();
  BoolColumn get isInvitePending => boolean().withDefault(const Constant(false))();
  BoolColumn get isOnline => boolean().withDefault(const Constant(false))();
  BoolColumn get isSoftDeleted => boolean().withDefault(const Constant(false))();
  BoolColumn get isSystem => boolean().withDefault(const Constant(false))();
  DateTimeColumn get lastActiveAt => dateTime().nullable()();
  DateTimeColumn get lastLoginAt => dateTime().nullable()();
  DateTimeColumn get lastPasswordResetAt => dateTime().nullable()();
  BlobColumn get metadata => blob().nullable()();
  BoolColumn get needsPasswordReset => boolean().withDefault(const Constant(false))();
  TextColumn get notes => text().nullable()();
  TextColumn get passwordHash => text()();
  TextColumn get passwordSalt => text().nullable()();
  DateTimeColumn get passwordUpdatedAt => dateTime().nullable()();
  TextColumn get phone => text().nullable()();
  BoolColumn get phoneVerified => boolean().withDefault(const Constant(false))();
  TextColumn get role => text().nullable()();
  TextColumn get roleId => text().nullable()();
  // using Text for Transformable
  TextColumn get roleSnapshot => text().nullable()();
  DateTimeColumn get statusChangedAt => dateTime().nullable()();
  TextColumn get statusReason => text().nullable()();
  DateTimeColumn get updatedAt => dateTime().nullable()();
  TextColumn get updatedBy => text().nullable()();
  TextColumn get userEmail => text().nullable()();
  TextColumn get userId => text().nullable()();
  TextColumn get username => text().nullable().unique()();
  TextColumn get verificationCode => text().nullable()();
  RealColumn get lastLatitude => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get lastLongitude => real().nullable().withDefault(const Constant(0.0))();
  BoolColumn get canEditOffline => boolean().withDefault(const Constant(false))();

  // CoreData allows an AppUser object to not have a clear primary key except username or objectID. 
  // We can use username as the PK or an auto-incrementing ID. Since username has a unique constraint, let's just let Drift auto-create an id for rowid, but 'username' is our unique identifier if we need one.
  // Actually drift requires ID if we don't define one, it uses rowid. We'll add an auto increment ID for safety.
  IntColumn get id => integer().autoIncrement()();
}

@DataClassName('BoilerHouseDb')
class BoilerHouses extends Table {
  IntColumn get backendId => integer().withDefault(const Constant(0))();
  TextColumn get boilerHouseUUID => text().nullable()();
  RealColumn get latitude => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get longitude => real().nullable().withDefault(const Constant(0.0))();
  TextColumn get name => text().nullable()();
  TextColumn get siteManager => text().nullable()();
  IntColumn get siteManagerId => integer().nullable().withDefault(const Constant(0))();
  TextColumn get siteNumber => text().nullable()();
  DateTimeColumn get updatedAt => dateTime().nullable()();
  // Количество котлов у котельной (для секции котлов в форме инцидента)
  IntColumn get totalBoilersCount => integer().nullable().withDefault(const Constant(1))();
  // Произвольные доп. поля котельной (JSON: 3D-полигон здания building_polygon, высота building_height_m и др.)
  TextColumn get additionalDataJson => text().nullable()();

  @override
  Set<Column> get primaryKey => {backendId};
}

@DataClassName('BoilerPhotoDb')
class BoilerPhotos extends Table {
  IntColumn get backendId => integer().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime().nullable()();
  TextColumn get fileName => text()();
  IntColumn get fileSize => integer().nullable().withDefault(const Constant(0))();
  IntColumn get height => integer().nullable().withDefault(const Constant(0))();
  TextColumn get id => text()(); // UUID
  TextColumn get sha256 => text().nullable()();
  BlobColumn get thumbJPEG => blob().nullable()();
  TextColumn get thumbnailUrl => text().nullable()();
  TextColumn get url => text().nullable()();
  IntColumn get width => integer().nullable().withDefault(const Constant(0))();
  
  // Relationship
  IntColumn get boilerHouseId => integer().nullable().references(BoilerHouses, #backendId)();

  @override
  Set<Column> get primaryKey => {backendId};
}

@DataClassName('HousePhotoDb')
class HousePhotos extends Table {
  IntColumn get backendId => integer().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime()();
  TextColumn get fileName => text()();
  IntColumn get fileSize => integer().nullable().withDefault(const Constant(0))();
  IntColumn get height => integer().nullable().withDefault(const Constant(0))();
  TextColumn get id => text()(); // UUID
  TextColumn get sha256 => text()();
  BlobColumn get thumbJPEG => blob().nullable()();
  TextColumn get thumbnailUrl => text().nullable()();
  TextColumn get url => text().nullable()();
  IntColumn get width => integer().nullable().withDefault(const Constant(0))();
  
  // Relationship
  IntColumn get houseId => integer().nullable().references(SavedLocations, #backendId)();

  @override
  Set<Column> get primaryKey => {backendId};
}

@TableIndex(name: 'incidents_bh_status', columns: {#boilerHouseId, #status})
@TableIndex(name: 'incidents_pipe_seg', columns: {#pipeSegmentId})
@TableIndex(name: 'incidents_eq_unit', columns: {#equipmentUnitId})
@DataClassName('IncidentDb')
class Incidents extends Table {
  IntColumn get backendId => integer().withDefault(const Constant(0))();
  IntColumn get assignedTo => integer().nullable().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime().nullable()();
  TextColumn get details => text().nullable()();
  DateTimeColumn get finishedAt => dateTime().nullable()();
  TextColumn get incidentUUID => text().nullable()();
  DateTimeColumn get lastLocalEditAt => dateTime().nullable()();
  DateTimeColumn get lastServerUpdateAt => dateTime().nullable()();
  BoolColumn get localPendingAck => boolean().nullable().withDefault(const Constant(false))();
  TextColumn get notificationConfigRoleIds => text().nullable()();
  TextColumn get notificationConfigType => text().nullable()();
  TextColumn get notificationConfigUserIds => text().nullable()();
  BoolColumn get resourceHeatingStopped => boolean().nullable()();
  BoolColumn get resourceHotWaterStopped => boolean().nullable()();
  IntColumn get severity => integer().nullable().withDefault(const Constant(0))();
  DateTimeColumn get resolvedAt => dateTime().nullable()();
  DateTimeColumn get startedAt => dateTime().nullable()();
  TextColumn get status => text().nullable()();
  TextColumn get type => text().nullable()();
  BoolColumn get autoResolveOnFinish => boolean().nullable().withDefault(const Constant(false))();
  // Управление котлами: JSON-список неработающих котлов, напр. "[1,3]"
  TextColumn get inactiveBoilerNumbers => text().nullable()();
  // Тумблер «Теплоноситель не поступает полностью»
  BoolColumn get supplyFullyStopped => boolean().nullable().withDefault(const Constant(false))();
  // Вычисленный цветовой статус: "normal" | "partial" | "full"
  TextColumn get colorStatus => text().nullable()();

  // ─── ГИС ЖКХ: обращение с портала ───
  TextColumn get gisAppealGuid => text().nullable()();
  TextColumn get gisAppealNumber => text().nullable()();
  TextColumn get gisAppealDate => text().nullable()();
  TextColumn get gisThemeCode => text().nullable()();
  TextColumn get gisThemeName => text().nullable()();
  TextColumn get gisAddress => text().nullable()();
  TextColumn get gisPremisesNumber => text().nullable()();
  TextColumn get gisApplicantLastName => text().nullable()();
  TextColumn get gisApplicantFirstName => text().nullable()();
  TextColumn get gisApplicantMiddleName => text().nullable()();
  TextColumn get gisApplicantOrg => text().nullable()();
  TextColumn get gisApplicantEmail => text().nullable()();
  TextColumn get gisApplicantPhone => text().nullable()();
  TextColumn get gisAppealStatus => text().nullable()();
  TextColumn get gisText => text().nullable()();
  TextColumn get gisTopic => text().nullable()();
  TextColumn get gisSummary => text().nullable()();
  TextColumn get gisBriefSource => text().nullable()();
  TextColumn get gisDueDate => text().nullable()();
  BoolColumn get gisAnswerNotRequired => boolean().withDefault(const Constant(false))();
  TextColumn get gisCollective => text().nullable()();
  // Ответ оператора
  TextColumn get gisAnswerText => text().nullable()();
  TextColumn get gisAnswerExecutorGuid => text().nullable()();
  TextColumn get gisAnswerExecutorName => text().nullable()();
  BoolColumn get gisAnswerMarkDone => boolean().nullable().withDefault(const Constant(true))();
  BoolColumn get gisAnswerAutoSend => boolean().nullable().withDefault(const Constant(true))();
  TextColumn get gisAnswerAt => text().nullable()();

  // If-Unmodified-Since требует точность сервера, а dateTime() округляет до секунд.
  TextColumn get gisServerUpdatedAt => text().nullable()();
  IntColumn get accountId => integer().nullable()();
  BoolColumn get gisAnswerPretrialEnabled => boolean().withDefault(const Constant(false))();
  IntColumn get gisAnswerPretrialAttachmentId => integer().nullable()();
  IntColumn get gisAnswerPretrialDebtNoticeId => integer().nullable()();
  TextColumn get gisAnswerPretrialDeadline => text().nullable()();
  RealColumn get gisAnswerPretrialAmount => real().nullable()();
  TextColumn get gisAnswerPretrialText => text().nullable()();
  TextColumn get gisAnswerPretrialGeneratedAt => text().nullable()();
  TextColumn get gisAnswerFullText => text().nullable()();
  BoolColumn get gisAnswerPretrialIncludeBreakdown => boolean().withDefault(const Constant(true))();
  TextColumn get gisAnswerPretrialPeriodDate => text().nullable()();
  TextColumn get gisAnswerPretrialPdfSha256 => text().nullable()();
  TextColumn get gisAnswerPretrialStatus => text().nullable()();

  // ─── ГИС тепловых сетей: привязка инцидента к участку/узлу ───
  IntColumn get pipeSegmentId => integer().nullable()();
  IntColumn get networkNodeId => integer().nullable()();
  RealColumn get defectLatitude => real().nullable()();
  RealColumn get defectLongitude => real().nullable()();

  // ─── Временный ремонт (хомуты / латки / времянки для плана ОЗП) ───
  BoolColumn get isTemporaryRepair => boolean().withDefault(const Constant(false))();
  TextColumn get temporaryRepairType => text().nullable()();
  TextColumn get temporaryRepairResolvedAt => text().nullable()();

  // ─── Оборудование котельной: котёл и дефектные узлы/запчасти ───
  IntColumn get equipmentUnitId => integer().nullable()();
  BoolColumn get boilerStopped => boolean().withDefault(const Constant(false))();
  RealColumn get powerLossPercent => real().nullable()();
  RealColumn get powerLossMw => real().nullable()();
  RealColumn get powerLossGcalH => real().nullable()();
  TextColumn get boilerOperatingMode => text().nullable()();
  TextColumn get rootCauseSummary => text().nullable()();
  TextColumn get equipmentUnitJson => text().nullable()();
  TextColumn get equipmentUnitImpactsJson => text().nullable()();
  TextColumn get equipmentDefectsJson => text().nullable()();

  // Relationship
  IntColumn get boilerHouseId => integer().nullable().references(BoilerHouses, #backendId)();

  @override
  Set<Column> get primaryKey => {backendId};
}

// Intersect table for AffectedHouses relationship (Incident <-> SavedLocation)
// Индекс по incident_id ускоряет join и удаление по инциденту.
// BUGFIX: раньше индекс объявлялся через `@override List<Index> get indexes`,
// но у drift Table такого геттера нет — код компилировался как обычный
// неиспользуемый метод, и индекс НЕ попадал в схему (проверено: имени не было
// в database.g.dart). Правильный API — аннотация @TableIndex.
@TableIndex(name: 'affected_houses_incident_id', columns: {#incidentId})
@DataClassName('AffectedHouseDb')
class AffectedHouses extends Table {
  IntColumn get incidentId => integer().references(Incidents, #backendId)();
  IntColumn get savedLocationId => integer().references(SavedLocations, #backendId)();

  @override
  Set<Column> get primaryKey => {incidentId, savedLocationId};
}

@TableIndex(name: 'incident_comments_incident_created', columns: {#incidentId, #createdAt})
@TableIndex(name: 'incident_comments_client_msg', columns: {#clientMessageId})
@DataClassName('IncidentCommentDb')
class IncidentComments extends Table {
  IntColumn get backendId => integer().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime().nullable()();
  TextColumn get id => text()(); // UUID
  BoolColumn get isSystemMessage => boolean().withDefault(const Constant(false))();
  TextColumn get commentText => text()();
  IntColumn get userId => integer().nullable().withDefault(const Constant(0))();
  TextColumn get authorName => text().nullable()();
  TextColumn get authorPosition => text().nullable()();
  TextColumn get authorAvatarUrl => text().nullable()();
  // RESILIENT CHAT: дедупликация по client_message_id и метаданные вложения
  TextColumn get clientMessageId => text().nullable()();
  TextColumn get attachmentUrl => text().nullable()();
  TextColumn get attachmentName => text().nullable()();
  IntColumn get attachmentSize => integer().nullable()();
  TextColumn get attachmentContentType => text().nullable()();
  
  // Relationship
  IntColumn get incidentId => integer().nullable().references(Incidents, #backendId)();

  @override
  Set<Column> get primaryKey => {backendId};
}

// Индекс по incident_id — см. комментарий у AffectedHouses: предыдущее
// объявление через геттер indexes не создавало индекс.
@TableIndex(name: 'incident_photos_incident_id', columns: {#incidentId})
@DataClassName('IncidentPhotoDb')
class IncidentPhotos extends Table {
  IntColumn get backendId => integer().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime().nullable()();
  TextColumn get fileName => text()();
  IntColumn get fileSize => integer().nullable().withDefault(const Constant(0))();
  IntColumn get height => integer().nullable().withDefault(const Constant(0))();
  TextColumn get id => text()(); // UUID
  TextColumn get sha256 => text().nullable()();
  BlobColumn get thumbJPEG => blob().nullable()();
  TextColumn get thumbnailUrl => text().nullable()();
  TextColumn get url => text().nullable()();
  IntColumn get width => integer().nullable().withDefault(const Constant(0))();
  
  // Relationship
  IntColumn get incidentId => integer().nullable().references(Incidents, #backendId)();

  @override
  Set<Column> get primaryKey => {backendId};
}

@DataClassName('ManagementCompanyDb')
class ManagementCompanies extends Table {
  TextColumn get address => text().nullable()();
  TextColumn get companyUUID => text().nullable()();
  TextColumn get director => text().nullable()();
  TextColumn get email => text().nullable()();
  TextColumn get id => text()(); // UUID
  TextColumn get name => text()(); // also uniquely constrained in CoreData
  TextColumn get normalizedName => text().nullable()();
  TextColumn get notes => text().nullable()();
  TextColumn get phone => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@TableIndex(name: 'my_accounts_backend_id', columns: {#backendId})
@TableIndex(name: 'my_accounts_location_id', columns: {#locationId})
@TableIndex(name: 'my_accounts_loc_uuid_num', columns: {#locationUUID, #accountNumber})
@DataClassName('MyAccountDb')
class MyAccounts extends Table {
  TextColumn get accountNumber => text().nullable()();
  TextColumn get address => text().nullable()();
  RealColumn get area => real().nullable().withDefault(const Constant(0.0))();
  DateTimeColumn get closeDate => dateTime().nullable()();
  TextColumn get email => text().nullable()();
  TextColumn get fio => text().nullable()();
  TextColumn get jkuIdentifier => text().nullable()();
  TextColumn get locationUUID => text()(); // UUID
  DateTimeColumn get openDate => dateTime().nullable()();
  TextColumn get phone => text().nullable()();
  TextColumn get serviceType => text().nullable()();
  TextColumn get status => text().nullable()();

  // Поля ГИС ЖКХ и характеристики помещения — по той же причине, что и
  // у домов: без них введённое вручную не возвращалось в карточку.
  IntColumn get backendId => integer().nullable()();
  IntColumn get locationId => integer().nullable()();
  TextColumn get cadastralNumber => text().nullable()();
  IntColumn get roomsCount => integer().nullable()();
  TextColumn get gisEls => text().nullable()();
  TextColumn get gisAccountType => text().nullable()();
  BoolColumn get gisIsTenant => boolean().nullable()();
  BoolColumn get gisIsSplit => boolean().nullable()();
  TextColumn get gisLastName => text().nullable()();
  TextColumn get gisFirstName => text().nullable()();
  TextColumn get gisMiddleName => text().nullable()();
  TextColumn get gisSnils => text().nullable()();
  TextColumn get gisDocType => text().nullable()();
  TextColumn get gisDocNumber => text().nullable()();
  TextColumn get gisDocSeries => text().nullable()();
  TextColumn get gisDocDate => text().nullable()();
  TextColumn get gisOgrn => text().nullable()();
  TextColumn get gisNza => text().nullable()();
  TextColumn get gisKpp => text().nullable()();
  RealColumn get livingArea => real().nullable()();
  RealColumn get heatedArea => real().nullable()();
  IntColumn get residentsCount => integer().nullable()();
  TextColumn get gisPremisesType => text().nullable()();
  TextColumn get gisPremisesNumber => text().nullable()();
  TextColumn get gisRoomNumber => text().nullable()();
  RealColumn get gisPaymentShare => real().nullable()();
  // Листы «Жилые/Нежилые помещения» шаблона МКД. Характеристика
  // помещения обязательна при «Информация подтверждена поставщиком»:
  // без неё портал отклоняет строку (INT004144).
  TextColumn get gisPremisesCharacteristic => text().nullable()();
  TextColumn get gisEntranceNumber => text().nullable()();
  BoolColumn get gisCommonProperty => boolean().nullable()();
  BoolColumn get gisConfirmed => boolean().nullable()();
  TextColumn get gisStatus => text().nullable()();

  // We add an auto id to serve as simple PK. The unique constraint is on (locationUUID, accountNumber)
  IntColumn get id => integer().autoIncrement()();
}

@TableIndex(name: 'pending_changes_status_prio', columns: {#syncStatus, #priority, #createdAt})
@TableIndex(name: 'pending_changes_entity', columns: {#entityType, #entityId})
@DataClassName('PendingChangeDb')
class PendingChanges extends Table {
  IntColumn get id => integer().autoIncrement()(); // SQLite requires a PK
  TextColumn get actionType => text()();
  DateTimeColumn get createdAt => dateTime()();
  IntColumn get entityId => integer().nullable().withDefault(const Constant(0))();
  TextColumn get entityType => text()();
  BlobColumn get payload => blob().nullable()();
  IntColumn get priority => integer().nullable().withDefault(const Constant(1))();
  IntColumn get retryCount => integer().nullable().withDefault(const Constant(0))();
  TextColumn get syncStatus => text().withDefault(const Constant('pending'))();
  // OFFLINE: причина последней неудачи — показывается в «Очереди
  // синхронизации», чтобы было понятно, почему изменение не ушло.
  TextColumn get lastError => text().nullable()();
  // Когда была последняя попытка — от неё отсчитывается backoff.
  DateTimeColumn get lastAttemptAt => dateTime().nullable()();
}

/// OFFLINE: ответы GET-запросов для работы без сети.
///
/// Большинство экранов (лицевые счета, платёжные документы, тарифы,
/// справочники) читают сервер напрямую через Dio, а не из Drift. Чтобы
/// они открывались без сети, ответ каждого успешного GET сохраняется
/// здесь и отдаётся [OfflineCacheInterceptor], когда сервер недоступен.
@TableIndex(name: 'http_cache_path', columns: {#path})
@TableIndex(name: 'http_cache_saved_at', columns: {#savedAt})
@DataClassName('HttpCacheEntryDb')
class HttpCacheEntries extends Table {
  // Метод + путь + отсортированные query-параметры.
  TextColumn get cacheKey => text()();
  TextColumn get path => text()();
  TextColumn get body => text()();
  IntColumn get statusCode => integer().withDefault(const Constant(200))();
  DateTimeColumn get savedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {cacheKey};
}

/// OFFLINE: записи, предзагруженные целиком (cache warming).
///
/// Хранится исходный JSON сервера — экраны работают с `Map` из API, и
/// разбор по колонкам потерял бы поля. `parentId` — то, по чему экран
/// фильтрует: дом для лицевого счёта, лицевой счёт для платёжного документа.
@TableIndex(name: 'cached_records_parent', columns: {#collection, #parentId})
@DataClassName('CachedRecordDb')
class CachedRecords extends Table {
  TextColumn get collection => text()();
  TextColumn get recordId => text()();
  IntColumn get parentId => integer().nullable()();
  TextColumn get body => text()();
  DateTimeColumn get savedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {collection, recordId};
}

@TableIndex(name: 'saved_locations_backend_id', columns: {#backendId}, unique: true)
@DataClassName('SavedLocationDb')
class SavedLocations extends Table {
  IntColumn get accounts => integer().nullable().withDefault(const Constant(0))();
  IntColumn get backendId => integer().nullable()(); // Notice it's optional in CoreData, but it's constrained unique
  TextColumn get fiasAOGuid => text().nullable()();
  TextColumn get fiasHouseGuid => text().nullable()();
  IntColumn get floors => integer().nullable().withDefault(const Constant(0))();
  BoolColumn get isStub => boolean().withDefault(const Constant(false))();
  RealColumn get latitude => real().nullable().withDefault(const Constant(0.0))();
  TextColumn get locationUUID => text().nullable()();
  RealColumn get longitude => real().nullable().withDefault(const Constant(0.0))();
  TextColumn get managementCompany => text().nullable()();
  TextColumn get name => text().nullable()();
  BoolColumn get providesHeating => boolean().nullable()();
  BoolColumn get providesHotWater => boolean().nullable()();
  RealColumn get heatLoadHeatingGcalH => real().nullable()();
  RealColumn get heatLoadDhwGcalH => real().nullable()();
  IntColumn get residentsCount => integer().nullable().withDefault(const Constant(0))();
  IntColumn get rooms => integer().nullable().withDefault(const Constant(0))();
  RealColumn get totalArea => real().nullable().withDefault(const Constant(0.0))();
  DateTimeColumn get updatedAt => dateTime().nullable()();
  IntColumn get yearBuilt => integer().nullable().withDefault(const Constant(0))();
  TextColumn get managementCompanyName => text().nullable()();
  RealColumn get tariff => real().nullable()();

  // Характеристики дома и поля ГИС ЖКХ.
  //
  // Без них введённое в карточке дома пропадало с экрана: форма читает
  // дом из локального кэша, а в кэше этих колонок не было — сервер
  // сохранял значения, но обратно они не приходили.
  TextColumn get cadastralNumber => text().nullable()();
  DateTimeColumn get commissioningDate => dateTime().nullable()();
  TextColumn get stoveType => text().nullable()();
  TextColumn get housingType => text().nullable()();
  IntColumn get entrancesCount => integer().nullable()();
  // Нежилые помещения: `rooms` — это КВАРТИРЫ, нежилые в него не входят.
  IntColumn get nonlivingCount => integer().nullable()();
  RealColumn get nonlivingArea => real().nullable()();
  TextColumn get gisOktmo => text().nullable()();
  TextColumn get gisState => text().nullable()();
  TextColumn get gisLifecycleStage => text().nullable()();
  IntColumn get undergroundFloors => integer().nullable()();
  TextColumn get gisTimezone => text().nullable()();
  BoolColumn get gisCulturalHeritage => boolean().nullable()();
  BoolColumn get gisFederalProperty => boolean().nullable()();
  BoolColumn get gisMunicipalProperty => boolean().nullable()();
  TextColumn get gisHostelType => text().nullable()();
  TextColumn get gisStatus => text().nullable()();

  // Снятые с баланса дома
  BoolColumn get isOffBalance => boolean().withDefault(const Constant(false))();
  TextColumn get offBalanceReason => text().nullable()();
  BoolColumn get offBalanceManual => boolean().withDefault(const Constant(false))();
  TextColumn get offBalanceSince => text().nullable()();

  // Тип дома (MKD / ZHD / BLOCK) и 3D-контур на карте (building_polygon, building_height_m, building_kind)
  TextColumn get gisHouseKind => text().nullable()();
  TextColumn get gisUniqueNumber => text().nullable()();
  TextColumn get additionalDataJson => text().nullable()();

  // Relationships
  IntColumn get boilerHouseId => integer().nullable().references(BoilerHouses, #backendId)();
  TextColumn get managementCompanyRefId => text().nullable().references(ManagementCompanies, #id)();

  // We should make backendId primary key if it's there. 
  // However since backendId is nullable in iOS SavedLocation, we'll assign an auto-incremental primary key locally over it.
  IntColumn get id => integer().autoIncrement()();
}

// ----------------------------------------------------------------------
// New Table requested for Phase 7
// ----------------------------------------------------------------------
@DataClassName('SyncMetadataDb')
class SyncMetadata extends Table {
  TextColumn get syncKey => text()(); // e.g. "incidents", "boiler_houses"
  IntColumn get lastActionId => integer().withDefault(const Constant(0))();
  DateTimeColumn get lastQueriedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {syncKey};
}

// ----------------------------------------------------------------------
// Платежные документы
// ----------------------------------------------------------------------
@TableIndex(name: 'payment_docs_account_period', columns: {#accountId, #periodDate})
@DataClassName('PaymentDocumentDb')
class PaymentDocumentsLocal extends Table {
  IntColumn get backendId => integer().withDefault(const Constant(0))();
  IntColumn get accountId => integer().withDefault(const Constant(0))();
  TextColumn get periodDate => text().nullable()();
  
  // Отопление
  RealColumn get debtHeatingStart => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get chargedHeating => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get paidHeating => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get recalcHeating => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get debtHeatingEnd => real().nullable().withDefault(const Constant(0.0))();
  
  // ГВС
  RealColumn get debtHotWaterStart => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get chargedHotWater => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get paidHotWater => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get recalcHotWater => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get debtHotWaterEnd => real().nullable().withDefault(const Constant(0.0))();
  
  // Техобслуживание
  RealColumn get debtMaintenanceStart => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get chargedMaintenance => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get paidMaintenance => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get recalcMaintenance => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get debtMaintenanceEnd => real().nullable().withDefault(const Constant(0.0))();
  
  // ТБО
  RealColumn get debtWasteStart => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get chargedWaste => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get paidWaste => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get recalcWaste => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get debtWasteEnd => real().nullable().withDefault(const Constant(0.0))();
  
  // ОДН Электричество
  RealColumn get debtOdnElectricityStart => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get chargedOdnElectricity => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get paidOdnElectricity => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get recalcOdnElectricity => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get debtOdnElectricityEnd => real().nullable().withDefault(const Constant(0.0))();
  
  // ОДН Вода
  RealColumn get debtOdnWaterStart => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get chargedOdnWater => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get paidOdnWater => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get recalcOdnWater => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get debtOdnWaterEnd => real().nullable().withDefault(const Constant(0.0))();
  
  // Дополнительные услуги
  RealColumn get debtExtraStart => real().withDefault(const Constant(0.0))();
  RealColumn get chargedExtra => real().withDefault(const Constant(0.0))();
  RealColumn get paidExtra => real().withDefault(const Constant(0.0))();
  RealColumn get recalcExtra => real().withDefault(const Constant(0.0))();
  RealColumn get debtExtraEnd => real().withDefault(const Constant(0.0))();
  TextColumn get updatedAt => text().nullable()();

  // Температура
  RealColumn get t30 => real().nullable().withDefault(const Constant(0.0))();
  RealColumn get t31 => real().nullable().withDefault(const Constant(0.0))();
  
  // Доп. данные
  IntColumn get residentsCount => integer().nullable()();
  RealColumn get fsValue => real().nullable()();
  TextColumn get importSource => text().nullable()();
  
  // Вычисляемые
  RealColumn get totalDebtStart => real().nullable()();
  RealColumn get totalDebtEnd => real().nullable()();
  RealColumn get totalCharged => real().nullable()();
  RealColumn get totalPaid => real().nullable()();
  
  // Данные из Account
  TextColumn get accountNumber => text().nullable()();
  TextColumn get fio => text().nullable()();
  TextColumn get accountAddress => text().nullable()();

  @override
  Set<Column> get primaryKey => {backendId};
}

/// OFFLINE OUTBOX: персистентная транзакционная очередь кассовых операций.
///
/// Хранит платежи и операции кассы, принятые без интернета, строго изолированно
/// по `(organization_id, user_id)`. НИКОГДА не удаляется при обновлении схемы БД
/// и при выходе из аккаунта — при повторном входе под тем же пользователем и
/// организацией очередь восстанавливается и синхронизируется с тем же Idempotency-Key.
@TableIndex(
  name: 'offline_outbox_scope_status',
  columns: {#organizationId, #userId, #status, #clientCreatedAt},
)
@DataClassName('OfflineOutboxDb')
class OfflineOutbox extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get organizationId => integer().withDefault(const Constant(0))();
  IntColumn get userId => integer().withDefault(const Constant(0))();
  TextColumn get idempotencyKey => text().unique()();
  TextColumn get operationType => text()(); // cashier_payment, cashier_pay_auto, cashier_refund, etc.
  TextColumn get title => text()(); // «Платёж 1 500 ₽ · л/с 12345»
  TextColumn get endpoint => text()();
  TextColumn get method => text().withDefault(const Constant('POST'))();
  TextColumn get payloadJson => text()();
  // pending | syncing | synced | failed_needs_review
  TextColumn get status => text().withDefault(const Constant('pending'))();
  IntColumn get retryCount => integer().withDefault(const Constant(0))();
  TextColumn get lastErrorRu => text().nullable()();
  DateTimeColumn get clientCreatedAt => dateTime()();
  DateTimeColumn get nextRetryAt => dateTime().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  // Индексные метаданные для быстрого Optimistic UI и промежуточного итога смены
  IntColumn get docId => integer().nullable()();
  RealColumn get amount => real().nullable()();
  TextColumn get accountNumber => text().nullable()();
}

// ----------------------------------------------------------------------
// ГИС-граф тепловых сетей (Offline-First таблицы узлов, участков и фото)
// ----------------------------------------------------------------------

@TableIndex(name: 'network_nodes_backend_id', columns: {#backendId})
@TableIndex(name: 'network_nodes_bh_deleted', columns: {#boilerHouseId, #isDeleted})
@TableIndex(name: 'network_nodes_loc_deleted', columns: {#locationId, #isDeleted})
@DataClassName('NetworkNodeDb')
class NetworkNodes extends Table {
  TextColumn get localUuid => text()();
  IntColumn get backendId => integer().nullable()();
  TextColumn get nodeType => text()();
  TextColumn get name => text().nullable()();
  IntColumn get boilerHouseId => integer().nullable()();
  IntColumn get locationId => integer().nullable()();
  RealColumn get latitude => real()();
  RealColumn get longitude => real()();
  TextColumn get valvesJson => text().withDefault(const Constant('[]'))();
  TextColumn get equipmentJson => text().withDefault(const Constant('{}'))();
  TextColumn get abrisJson => text().withDefault(const Constant('[]'))();
  TextColumn get abrisNotes => text().nullable()();
  TextColumn get balanceBoundaryPoint => text().nullable()();
  TextColumn get condition => text().nullable()();
  TextColumn get notes => text().nullable()();
  IntColumn get photosCount => integer().withDefault(const Constant(0))();
  IntColumn get balanceActsCount => integer().withDefault(const Constant(0))();
  TextColumn get syncStatus => text().withDefault(const Constant('synced'))();
  TextColumn get createdAt => text().nullable()();
  TextColumn get updatedAt => text().nullable()();
  BoolColumn get isDeleted => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {localUuid};
}

@TableIndex(name: 'pipe_segments_backend_id', columns: {#backendId})
@TableIndex(name: 'pipe_segments_bh_deleted', columns: {#boilerHouseId, #isDeleted})
@TableIndex(name: 'pipe_segments_nodes', columns: {#startNodeLocalUuid, #endNodeLocalUuid})
@DataClassName('PipeSegmentDb')
class PipeSegments extends Table {
  TextColumn get localUuid => text()();
  IntColumn get backendId => integer().nullable()();
  IntColumn get boilerHouseId => integer().nullable()();
  IntColumn get startNodeId => integer().nullable()();
  IntColumn get endNodeId => integer().nullable()();
  IntColumn get parentSegmentId => integer().nullable()();
  TextColumn get parentSegmentLocalUuid => text().nullable()();
  TextColumn get startNodeLocalUuid => text()();
  TextColumn get endNodeLocalUuid => text()();
  TextColumn get name => text().nullable()();
  TextColumn get coordinatesJson => text()();
  RealColumn get calculatedLengthM => real().withDefault(const Constant(0.0))();
  RealColumn get manualLengthM => real().nullable()();
  TextColumn get networkRole => text().withDefault(const Constant('distribution'))();
  TextColumn get contour => text().withDefault(const Constant('heating'))();
  IntColumn get pipeCount => integer().withDefault(const Constant(2))();
  IntColumn get dnSupplyMm => integer().nullable()();
  IntColumn get dnReturnMm => integer().nullable()();
  IntColumn get dhwDnSupplyMm => integer().nullable()();
  IntColumn get dhwDnReturnMm => integer().nullable()();
  TextColumn get dhwMaterial => text().nullable()();
  TextColumn get dhwInsulationType => text().nullable()();
  RealColumn get wallThicknessMm => real().nullable()();
  TextColumn get material => text().nullable()();
  TextColumn get insulationType => text().nullable()();
  TextColumn get layingMethod => text().withDefault(const Constant('channelless'))();
  TextColumn get hasOdk => text().withDefault(const Constant('none'))();
  RealColumn get depthM => real().nullable()();
  TextColumn get surfaceType => text().nullable()();
  IntColumn get installYear => integer().nullable()();
  IntColumn get overhaulYear => integer().nullable()();
  TextColumn get conditionStatus => text().nullable()();
  IntColumn get wearPercent => integer().nullable()();
  TextColumn get pressureClass => text().nullable()();
  TextColumn get tempSchedule => text().nullable()();
  TextColumn get ownerBalance => text().nullable()();
  BoolColumn get hasCasing => boolean().withDefault(const Constant(false))();
  RealColumn get casingLengthM => real().nullable()();
  IntColumn get casingDiameterMm => integer().nullable()();
  TextColumn get casingMaterial => text().nullable()();
  TextColumn get crossingsJson => text().withDefault(const Constant('[]'))();
  BoolColumn get isDraft => boolean().withDefault(const Constant(false))();
  TextColumn get notes => text().nullable()();
  IntColumn get photosCount => integer().withDefault(const Constant(0))();
  IntColumn get incidentsCount3y => integer().withDefault(const Constant(0))();
  IntColumn get inspectionsCount => integer().withDefault(const Constant(0))();
  TextColumn get syncStatus => text().withDefault(const Constant('synced'))();
  TextColumn get createdAt => text().nullable()();
  TextColumn get updatedAt => text().nullable()();
  BoolColumn get isDeleted => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {localUuid};
}

@TableIndex(name: 'hn_photos_target', columns: {#targetType, #targetLocalUuid})
@DataClassName('HeatingNetworkPhotoDb')
class HeatingNetworkPhotosLocal extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get backendId => integer().nullable()();
  TextColumn get targetType => text()(); // 'network_node' | 'pipe_segment'
  TextColumn get targetLocalUuid => text()();
  IntColumn get targetBackendId => integer().nullable()();
  TextColumn get url => text().nullable()();
  TextColumn get thumbnailUrl => text().nullable()();
  TextColumn get caption => text().nullable()();
  TextColumn get documentType => text().withDefault(const Constant('photo'))();
  TextColumn get fileName => text().nullable()();
  TextColumn get contentType => text().nullable()();
  BlobColumn get localBytes => blob().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant('synced'))();
  TextColumn get createdAt => text().nullable()();
}

@TableIndex(name: 'pipe_inspections_seg', columns: {#pipeSegmentId, #pipeSegmentLocalUuid, #isDeleted})
@DataClassName('PipeInspectionDb')
class PipeInspectionsLocal extends Table {
  TextColumn get localUuid => text()();
  IntColumn get backendId => integer().nullable()();
  IntColumn get pipeSegmentId => integer().nullable()();
  TextColumn get pipeSegmentLocalUuid => text().withDefault(const Constant(''))();
  TextColumn get inspectionType => text()(); // 'pressure_test' | 'excavation'
  TextColumn get inspectedAt => text()();
  RealColumn get testPressureMpa => real().nullable()();
  TextColumn get result => text().withDefault(const Constant('passed'))();
  RealColumn get residualWallMm => real().nullable()();
  RealColumn get residualWallPercent => real().nullable()();
  TextColumn get corrosionState => text().nullable()();
  TextColumn get insulationState => text().nullable()();
  TextColumn get notes => text().nullable()();
  IntColumn get createdBy => integer().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant('synced'))();
  TextColumn get createdAt => text().nullable()();
  TextColumn get updatedAt => text().nullable()();
  BoolColumn get isDeleted => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {localUuid};
}

// ----------------------------------------------------------------------
// Паспорт оборудования котельных, узлы/запчасти, замены и схемы (v29)
// ----------------------------------------------------------------------

@TableIndex(name: 'eq_units_bh_del', columns: {#boilerHouseId, #isDeleted})
@TableIndex(name: 'eq_units_backend_id', columns: {#backendId})
@DataClassName('BoilerEquipmentUnitDb')
class BoilerEquipmentUnitsLocal extends Table {
  TextColumn get localUuid => text()();
  IntColumn get backendId => integer().nullable()();
  IntColumn get boilerHouseId => integer()();
  TextColumn get unitType => text().withDefault(const Constant('boiler'))();
  IntColumn get boilerNumber => integer().nullable()();
  TextColumn get name => text()();
  TextColumn get manufacturer => text().nullable()();
  TextColumn get model => text().nullable()();
  TextColumn get serialNumber => text().nullable()();
  IntColumn get manufactureYear => integer().nullable()();
  IntColumn get commissionedYear => integer().nullable()();
  TextColumn get status => text().withDefault(const Constant('active'))();
  TextColumn get statusBeforeFault => text().nullable()();
  TextColumn get fuelType => text().nullable()();
  RealColumn get ratedThermalPowerMw => real().nullable()();
  RealColumn get ratedThermalPowerGcalH => real().nullable()();
  RealColumn get actualThermalPowerMw => real().nullable()();
  RealColumn get actualThermalPowerGcalH => real().nullable()();
  RealColumn get actualElectricPowerKw => real().nullable()();
  RealColumn get efficiencyPercent => real().nullable()();
  RealColumn get workingPressureMpa => real().nullable()();
  IntColumn get sectionsCount => integer().nullable()();
  IntColumn get operatingHours => integer().nullable()();
  TextColumn get nextInspectionAt => text().nullable()();
  TextColumn get specsJson => text().withDefault(const Constant('{}'))();
  TextColumn get notes => text().nullable()();
  IntColumn get componentsCount => integer().withDefault(const Constant(0))();
  IntColumn get faultyComponentsCount => integer().withDefault(const Constant(0))();
  IntColumn get documentsCount => integer().withDefault(const Constant(0))();
  IntColumn get primarySchematicId => integer().nullable()();
  TextColumn get primarySchematicUrl => text().nullable()();
  TextColumn get syncStatus => text().withDefault(const Constant('synced'))();
  TextColumn get createdAt => text().nullable()();
  TextColumn get updatedAt => text().nullable()();
  BoolColumn get isDeleted => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {localUuid};
}

@TableIndex(name: 'eq_comps_bh_unit_del', columns: {#boilerHouseId, #equipmentUnitId, #isDeleted})
@TableIndex(name: 'eq_comps_backend_id', columns: {#backendId})
@DataClassName('EquipmentComponentDb')
class EquipmentComponentsLocal extends Table {
  TextColumn get localUuid => text()();
  IntColumn get backendId => integer().nullable()();
  IntColumn get boilerHouseId => integer()();
  IntColumn get equipmentUnitId => integer().nullable()();
  TextColumn get equipmentUnitLocalUuid => text().nullable()();
  TextColumn get slotName => text()();
  TextColumn get category => text().withDefault(const Constant('other'))();
  TextColumn get manufacturer => text().nullable()();
  TextColumn get model => text().nullable()();
  TextColumn get articleSku => text().nullable()();
  TextColumn get serialNumber => text().nullable()();
  TextColumn get status => text().withDefault(const Constant('installed'))();
  IntColumn get quantity => integer().withDefault(const Constant(1))();
  RealColumn get thermalPowerKw => real().nullable()();
  RealColumn get electricPowerKw => real().nullable()();
  RealColumn get flowRateM3H => real().nullable()();
  RealColumn get headM => real().nullable()();
  IntColumn get dnMm => integer().nullable()();
  RealColumn get pressureMpa => real().nullable()();
  TextColumn get specsJson => text().withDefault(const Constant('{}'))();
  TextColumn get installedAt => text().nullable()();
  TextColumn get dismantledAt => text().nullable()();
  TextColumn get lastMaintenanceAt => text().nullable()();
  TextColumn get nextVerificationAt => text().nullable()();
  IntColumn get replacedByComponentId => integer().nullable()();
  IntColumn get schematicDocumentId => integer().nullable()();
  RealColumn get schematicX => real().nullable()();
  RealColumn get schematicY => real().nullable()();
  TextColumn get notes => text().nullable()();
  IntColumn get failuresCount1y => integer().withDefault(const Constant(0))();
  TextColumn get syncStatus => text().withDefault(const Constant('synced'))();
  TextColumn get createdAt => text().nullable()();
  TextColumn get updatedAt => text().nullable()();
  BoolColumn get isDeleted => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {localUuid};
}

@TableIndex(name: 'eq_logs_bh_unit', columns: {#boilerHouseId, #equipmentUnitId})
@DataClassName('EquipmentChangeLogDb')
class EquipmentChangeLogsLocal extends Table {
  TextColumn get localUuid => text()();
  IntColumn get backendId => integer().nullable()();
  IntColumn get boilerHouseId => integer()();
  IntColumn get equipmentUnitId => integer().nullable()();
  TextColumn get equipmentUnitName => text().nullable()();
  IntColumn get oldComponentId => integer().nullable()();
  IntColumn get newComponentId => integer().nullable()();
  TextColumn get componentSlotName => text().nullable()();
  IntColumn get incidentId => integer().nullable()();
  TextColumn get eventType => text()();
  TextColumn get reason => text().nullable()();
  TextColumn get oldPartDisposition => text().nullable()();
  TextColumn get changesDiffJson => text().withDefault(const Constant('[]'))();
  TextColumn get powerImpactSummary => text().nullable()();
  TextColumn get notes => text().nullable()();
  IntColumn get performedBy => integer().nullable()();
  TextColumn get performedByName => text().nullable()();
  TextColumn get performedAt => text()();
  TextColumn get createdAt => text().nullable()();

  @override
  Set<Column> get primaryKey => {localUuid};
}

@TableIndex(name: 'eq_docs_bh_unit_del', columns: {#boilerHouseId, #equipmentUnitId, #isDeleted})
@DataClassName('EquipmentDocumentDb')
class EquipmentDocumentsLocal extends Table {
  TextColumn get localUuid => text()();
  IntColumn get backendId => integer().nullable()();
  IntColumn get boilerHouseId => integer()();
  IntColumn get equipmentUnitId => integer().nullable()();
  IntColumn get componentId => integer().nullable()();
  IntColumn get changeLogId => integer().nullable()();
  TextColumn get documentType => text().withDefault(const Constant('schematic'))();
  TextColumn get title => text().nullable()();
  TextColumn get url => text()();
  TextColumn get thumbnailUrl => text().nullable()();
  TextColumn get fileName => text().nullable()();
  TextColumn get contentType => text().nullable()();
  BoolColumn get isPrimarySchematic => boolean().withDefault(const Constant(false))();
  IntColumn get createdBy => integer().nullable()();
  TextColumn get createdAt => text().nullable()();
  BoolColumn get isDeleted => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {localUuid};
}

/// Локальный Offline-First кэш последних снимков Цифрового двойника и телеметрии котельных.
class BoilerTelemetryLatestLocal extends Table {
  IntColumn get boilerHouseId => integer()();
  TextColumn get source => text().withDefault(const Constant('manual_shift'))();
  TextColumn get overallStatus => text().withDefault(const Constant('normal'))();
  TextColumn get statusHeadline => text().nullable()();
  RealColumn get thermalPowerGcalH => real().nullable()();
  RealColumn get efficiencyPct => real().nullable()();
  RealColumn get supplyTempC => real().nullable()();
  RealColumn get returnTempC => real().nullable()();
  IntColumn get activeAlertsCount => integer().withDefault(const Constant(0))();
  TextColumn get payloadJson => text()();
  TextColumn get measuredAt => text().nullable()();
  DateTimeColumn get cachedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column> get primaryKey => {boilerHouseId};
}

// ----------------------------------------------------------------------
// Database Definition
// ----------------------------------------------------------------------
@DriftDatabase(tables: [
  ActionLogs,
  AppUsers,
  BoilerHouses,
  BoilerPhotos,
  HousePhotos,
  Incidents,
  AffectedHouses,
  IncidentComments,
  IncidentPhotos,
  ManagementCompanies,
  MyAccounts,
  PendingChanges,
  SavedLocations,
  SyncMetadata,
  PaymentDocumentsLocal,
  HttpCacheEntries,
  CachedRecords,
  OfflineOutbox,
  NetworkNodes,
  PipeSegments,
  HeatingNetworkPhotosLocal,
  PipeInspectionsLocal,
  BoilerEquipmentUnitsLocal,
  EquipmentComponentsLocal,
  EquipmentChangeLogsLocal,
  EquipmentDocumentsLocal,
  BoilerTelemetryLatestLocal,
])
class AppDatabase extends _$AppDatabase {
  AppDatabase() : this.scoped(TenantService.currentOrganizationId, '_guest');
  AppDatabase.scoped(int? org, String suffix) : super(openAppDatabaseConnection(org, suffix));

  /// Конструктор для тестов: позволяет подсунуть in-memory sqlite вместо файла
  /// в каталоге документов, который в тестовой среде недоступен.
  AppDatabase.forTesting(super.executor);

  @override
  // 15: добавлены индексы affected_houses_incident_id и
  // incident_photos_incident_id. Бамп нужен, чтобы уже установленные копии
  // прошли onUpgrade и пересоздали схему с индексами.
  // 17: у лицевого счёта появились колонки листов «Жилые/Нежилые
  // помещения» шаблона МКД (характеристика помещения, номер подъезда,
  // общее имущество, признак подтверждения).
  // 18: у дома — количество и площадь НЕЖИЛЫХ помещений (поле rooms
  // означает квартиры, нежилые в него не входят).
  // 19: ГИС ЖКХ: 23 колонки обращения и ответа оператора в таблице incidents.
  // 20: OFFLINE: кэш GET-ответов, предзагруженные записи, у очереди
  // изменений — причина ошибки и время последней попытки.
  // 21: RESILIENT ONLINE-FIRST: таблица offline_outbox для транзакционной
  // очереди кассовых операций.
  // 22: RESILIENT CHAT: client_message_id и поля вложений в incident_comments.
  // 23: REALTIME: уникальный индекс saved_locations_backend_id для атомарного upsert без DELETE+INSERT.
  // 24: OFF-BALANCE: поля is_off_balance, off_balance_reason, off_balance_manual, off_balance_since в saved_locations.
  // 25: HEATING NETWORK GIS: таблицы network_nodes, pipe_segments, heating_network_photos_local + привязка инцидентов.
  // 26: HEATING NETWORK RSO PHASE 1: контуры отопления/ГВС (4-трубная) в pipe_segments и временные ремонты (хомуты ОЗП) в incidents.
  // 27: HEATING NETWORK RSO PHASE 2: абрисы/граница БП в network_nodes, футляры/пересечения в pipe_segments, documentType в фото, таблица pipe_inspections_local.
  // 28: HEATING NETWORK RSO PHASE 3: тепловые нагрузки (Гкал/ч) в saved_locations.
  // 29: BOILER EQUIPMENT & DEFECTS: таблицы boiler_equipment_units_local, equipment_components_local,
  //     equipment_change_logs_local, equipment_documents_local + поля дефектов котла в incidents.
  // 30: INCIDENT POWER LOSS & BOILER MODE: поля power_loss_percent/mw/gcal_h, boiler_operating_mode, root_cause_summary в incidents.
  // 31: INCIDENT MULTI-BOILER UNIT IMPACTS: поле equipment_unit_impacts_json в incidents.
  // 32: BOILER DIGITAL TWIN & TELEMETRY: локальный кэш boiler_telemetry_latest_local.
  // 33: 3D BOILER BUILDING FOOTPRINT: колонка additional_data_json в boiler_houses.
  // 34: 3D HOUSE BUILDING FOOTPRINT: колонки gis_house_kind и additional_data_json в saved_locations.
  // 35: суммы допуслуг и версия ПД, индексы для офлайн-запросов и очередей.
  // 36: привязка ЛС и снимок досудебного уведомления в ответе ГИС ЖКХ.
  // 37: редактирование комментариев чата (updated_at) и дефолт gis_answer_mark_done=true.
  // 38: отметка ГИС «Ответ не требуется». Остальные данные и очереди сохраняются.
  // 39: номер дома из реестра ГИС, отдельно от кода адреса ФИАС.
  // 40: тема и краткая суть обращения, полученные при загрузке.
  int get schemaVersion => 40;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (Migrator m) => m.createAll(),
    onUpgrade: (Migrator m, int from, int to) => transaction(() async {
      if (from > to) {
        throw StateError('База версии $from требует более новой версии приложения');
      }

      // До v24 схемы кэша несовместимы. Обе очереди сохраняем на всех версиях.
      for (final table in allTables) {
        if (from < 24 && table != pendingChanges && table != offlineOutbox) {
          await m.deleteTable(table.actualTableName);
          await m.createTable(table);
        } else {
          await _upgradeTableColumns(m, table);
        }
      }

      // Drift генерирует CREATE INDEX без IF NOT EXISTS. Досоздаём только
      // отсутствующие индексы после обновления всех зависимых колонок.
      final rows = await customSelect(
        "SELECT name FROM sqlite_master WHERE type = 'index'",
      ).get();
      final existing = rows.map((row) => row.read<String>('name')).toSet();
      for (final index in allSchemaEntities.whereType<Index>()) {
        if (!existing.contains(index.entityName)) await m.createIndex(index);
      }
    }),
  );

  /// Добавляет отсутствующие колонки, сохраняя строки текущей таблицы.
  Future<void> _upgradeTableColumns(Migrator m, TableInfo table) async {
    final rows = await customSelect(
      'PRAGMA table_info(${table.actualTableName})',
    ).get();
    if (rows.isEmpty) {
      await m.createTable(table);
      return;
    }
    final existing = rows.map((r) => r.read<String>('name')).toSet();
    for (final column in table.$columns) {
      if (!existing.contains(column.name)) {
        await m.addColumn(table, column);
      }
    }
  }
}

final databaseProvider = Provider<AppDatabase>((ref) {
  final identity = ref.watch(offlineIdentityProvider);
  final db = AppDatabase.scoped(identity.org, identity.suffix);
  ref.onDispose(() => db.close());
  return db;
});
