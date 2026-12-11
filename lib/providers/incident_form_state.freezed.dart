// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'incident_form_state.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// dart format off
T _$identity<T>(T value) => value;
/// @nodoc
mixin _$IncidentFormState {

 int? get id; int? get boilerHouseId; String get title; String get description; IncidentStatus get status; String get severity; bool get stopHotWater; bool get stopHeating; Set<int> get affectedHouseIds; DateTime get createdAt; DateTime? get resolvedAt;/// Время начала инцидента (может быть в будущем для запланированных)
 DateTime? get startedAt;/// Время завершения инцидента (опционально)
 DateTime? get finishedAt;/// Авто-завершение по окончании finishedAt
 bool get autoResolveOnFinish; int? get assignedTo; NotificationConfig? get notificationConfig; bool get isSaving; String? get errorMessage;/// Номера неработающих котлов (напр. {1, 3})
 Set<int> get inactiveBoilers;/// Подача теплоносителя прекращена полностью — форсирует статус КРАСНЫЙ
 bool get supplyFullyStopped;/// Полная остановка ВЫВЕДЕНА из котлов (все нерабочие), а не поставлена
/// пользователем вручную.
///
/// Нужно, чтобы возврат одного котла снимал только автоматически
/// выставленную остановку. Ручную (авария на трассе — котлы работают, а
/// подачи нет) трогать нельзя: иначе выбор пользователя молча
/// отменяется при любом клике по котлу.
 bool get supplyFullyStoppedIsDerived;/// Локальные пути к фото, выбранным до сохранения инцидента
 List<String> get pendingPhotoPaths;/// Привязка к графу теплосети (участок трубы / узел ТК и координаты порыва)
 int? get pipeSegmentId; int? get networkNodeId; String? get pipeSegmentLocalUuid; String? get networkNodeLocalUuid; double? get defectLatitude; double? get defectLongitude;/// Выполняется ли сейчас расчёт затронутых домов вниз по графу теплосети
 bool get isComputingDownstream;/// Информативный баннер с результатом графового расчёта зоны отключения
 String? get downstreamSummary; int? get downstreamHousesCount; int? get downstreamResidentsCount;/// Временный ремонт (хомут / латка / времянка для плана ОЗП)
 bool get isTemporaryRepair; String? get temporaryRepairType; String? get temporaryRepairResolvedAt;/// Привязка к котлу / общекотельной группе и дефектным запчастям
 int? get equipmentUnitId; String? get equipmentUnitLocalUuid; bool get boilerStopped;/// Режим работы котла и снижение мощности (опционально)
 double? get powerLossPercent; double? get powerLossMw; double? get powerLossGcalH; String? get boilerOperatingMode; String? get rootCauseSummary;/// Индивидуальные состояния, режимы и потери мощности по каждому выбранному котлу/группе
 List<IncidentEquipmentUnitImpact> get unitImpacts; List<IncidentEquipmentDefectDraft> get equipmentDefects;
/// Create a copy of IncidentFormState
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$IncidentFormStateCopyWith<IncidentFormState> get copyWith => _$IncidentFormStateCopyWithImpl<IncidentFormState>(this as IncidentFormState, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is IncidentFormState&&(identical(other.id, id) || other.id == id)&&(identical(other.boilerHouseId, boilerHouseId) || other.boilerHouseId == boilerHouseId)&&(identical(other.title, title) || other.title == title)&&(identical(other.description, description) || other.description == description)&&(identical(other.status, status) || other.status == status)&&(identical(other.severity, severity) || other.severity == severity)&&(identical(other.stopHotWater, stopHotWater) || other.stopHotWater == stopHotWater)&&(identical(other.stopHeating, stopHeating) || other.stopHeating == stopHeating)&&const DeepCollectionEquality().equals(other.affectedHouseIds, affectedHouseIds)&&(identical(other.createdAt, createdAt) || other.createdAt == createdAt)&&(identical(other.resolvedAt, resolvedAt) || other.resolvedAt == resolvedAt)&&(identical(other.startedAt, startedAt) || other.startedAt == startedAt)&&(identical(other.finishedAt, finishedAt) || other.finishedAt == finishedAt)&&(identical(other.autoResolveOnFinish, autoResolveOnFinish) || other.autoResolveOnFinish == autoResolveOnFinish)&&(identical(other.assignedTo, assignedTo) || other.assignedTo == assignedTo)&&(identical(other.notificationConfig, notificationConfig) || other.notificationConfig == notificationConfig)&&(identical(other.isSaving, isSaving) || other.isSaving == isSaving)&&(identical(other.errorMessage, errorMessage) || other.errorMessage == errorMessage)&&const DeepCollectionEquality().equals(other.inactiveBoilers, inactiveBoilers)&&(identical(other.supplyFullyStopped, supplyFullyStopped) || other.supplyFullyStopped == supplyFullyStopped)&&(identical(other.supplyFullyStoppedIsDerived, supplyFullyStoppedIsDerived) || other.supplyFullyStoppedIsDerived == supplyFullyStoppedIsDerived)&&const DeepCollectionEquality().equals(other.pendingPhotoPaths, pendingPhotoPaths)&&(identical(other.pipeSegmentId, pipeSegmentId) || other.pipeSegmentId == pipeSegmentId)&&(identical(other.networkNodeId, networkNodeId) || other.networkNodeId == networkNodeId)&&(identical(other.pipeSegmentLocalUuid, pipeSegmentLocalUuid) || other.pipeSegmentLocalUuid == pipeSegmentLocalUuid)&&(identical(other.networkNodeLocalUuid, networkNodeLocalUuid) || other.networkNodeLocalUuid == networkNodeLocalUuid)&&(identical(other.defectLatitude, defectLatitude) || other.defectLatitude == defectLatitude)&&(identical(other.defectLongitude, defectLongitude) || other.defectLongitude == defectLongitude)&&(identical(other.isComputingDownstream, isComputingDownstream) || other.isComputingDownstream == isComputingDownstream)&&(identical(other.downstreamSummary, downstreamSummary) || other.downstreamSummary == downstreamSummary)&&(identical(other.downstreamHousesCount, downstreamHousesCount) || other.downstreamHousesCount == downstreamHousesCount)&&(identical(other.downstreamResidentsCount, downstreamResidentsCount) || other.downstreamResidentsCount == downstreamResidentsCount)&&(identical(other.isTemporaryRepair, isTemporaryRepair) || other.isTemporaryRepair == isTemporaryRepair)&&(identical(other.temporaryRepairType, temporaryRepairType) || other.temporaryRepairType == temporaryRepairType)&&(identical(other.temporaryRepairResolvedAt, temporaryRepairResolvedAt) || other.temporaryRepairResolvedAt == temporaryRepairResolvedAt)&&(identical(other.equipmentUnitId, equipmentUnitId) || other.equipmentUnitId == equipmentUnitId)&&(identical(other.equipmentUnitLocalUuid, equipmentUnitLocalUuid) || other.equipmentUnitLocalUuid == equipmentUnitLocalUuid)&&(identical(other.boilerStopped, boilerStopped) || other.boilerStopped == boilerStopped)&&(identical(other.powerLossPercent, powerLossPercent) || other.powerLossPercent == powerLossPercent)&&(identical(other.powerLossMw, powerLossMw) || other.powerLossMw == powerLossMw)&&(identical(other.powerLossGcalH, powerLossGcalH) || other.powerLossGcalH == powerLossGcalH)&&(identical(other.boilerOperatingMode, boilerOperatingMode) || other.boilerOperatingMode == boilerOperatingMode)&&(identical(other.rootCauseSummary, rootCauseSummary) || other.rootCauseSummary == rootCauseSummary)&&const DeepCollectionEquality().equals(other.unitImpacts, unitImpacts)&&const DeepCollectionEquality().equals(other.equipmentDefects, equipmentDefects));
}


@override
int get hashCode => Object.hashAll([runtimeType,id,boilerHouseId,title,description,status,severity,stopHotWater,stopHeating,const DeepCollectionEquality().hash(affectedHouseIds),createdAt,resolvedAt,startedAt,finishedAt,autoResolveOnFinish,assignedTo,notificationConfig,isSaving,errorMessage,const DeepCollectionEquality().hash(inactiveBoilers),supplyFullyStopped,supplyFullyStoppedIsDerived,const DeepCollectionEquality().hash(pendingPhotoPaths),pipeSegmentId,networkNodeId,pipeSegmentLocalUuid,networkNodeLocalUuid,defectLatitude,defectLongitude,isComputingDownstream,downstreamSummary,downstreamHousesCount,downstreamResidentsCount,isTemporaryRepair,temporaryRepairType,temporaryRepairResolvedAt,equipmentUnitId,equipmentUnitLocalUuid,boilerStopped,powerLossPercent,powerLossMw,powerLossGcalH,boilerOperatingMode,rootCauseSummary,const DeepCollectionEquality().hash(unitImpacts),const DeepCollectionEquality().hash(equipmentDefects)]);

@override
String toString() {
  return 'IncidentFormState(id: $id, boilerHouseId: $boilerHouseId, title: $title, description: $description, status: $status, severity: $severity, stopHotWater: $stopHotWater, stopHeating: $stopHeating, affectedHouseIds: $affectedHouseIds, createdAt: $createdAt, resolvedAt: $resolvedAt, startedAt: $startedAt, finishedAt: $finishedAt, autoResolveOnFinish: $autoResolveOnFinish, assignedTo: $assignedTo, notificationConfig: $notificationConfig, isSaving: $isSaving, errorMessage: $errorMessage, inactiveBoilers: $inactiveBoilers, supplyFullyStopped: $supplyFullyStopped, supplyFullyStoppedIsDerived: $supplyFullyStoppedIsDerived, pendingPhotoPaths: $pendingPhotoPaths, pipeSegmentId: $pipeSegmentId, networkNodeId: $networkNodeId, pipeSegmentLocalUuid: $pipeSegmentLocalUuid, networkNodeLocalUuid: $networkNodeLocalUuid, defectLatitude: $defectLatitude, defectLongitude: $defectLongitude, isComputingDownstream: $isComputingDownstream, downstreamSummary: $downstreamSummary, downstreamHousesCount: $downstreamHousesCount, downstreamResidentsCount: $downstreamResidentsCount, isTemporaryRepair: $isTemporaryRepair, temporaryRepairType: $temporaryRepairType, temporaryRepairResolvedAt: $temporaryRepairResolvedAt, equipmentUnitId: $equipmentUnitId, equipmentUnitLocalUuid: $equipmentUnitLocalUuid, boilerStopped: $boilerStopped, powerLossPercent: $powerLossPercent, powerLossMw: $powerLossMw, powerLossGcalH: $powerLossGcalH, boilerOperatingMode: $boilerOperatingMode, rootCauseSummary: $rootCauseSummary, unitImpacts: $unitImpacts, equipmentDefects: $equipmentDefects)';
}


}

/// @nodoc
abstract mixin class $IncidentFormStateCopyWith<$Res>  {
  factory $IncidentFormStateCopyWith(IncidentFormState value, $Res Function(IncidentFormState) _then) = _$IncidentFormStateCopyWithImpl;
@useResult
$Res call({
 int? id, int? boilerHouseId, String title, String description, IncidentStatus status, String severity, bool stopHotWater, bool stopHeating, Set<int> affectedHouseIds, DateTime createdAt, DateTime? resolvedAt, DateTime? startedAt, DateTime? finishedAt, bool autoResolveOnFinish, int? assignedTo, NotificationConfig? notificationConfig, bool isSaving, String? errorMessage, Set<int> inactiveBoilers, bool supplyFullyStopped, bool supplyFullyStoppedIsDerived, List<String> pendingPhotoPaths, int? pipeSegmentId, int? networkNodeId, String? pipeSegmentLocalUuid, String? networkNodeLocalUuid, double? defectLatitude, double? defectLongitude, bool isComputingDownstream, String? downstreamSummary, int? downstreamHousesCount, int? downstreamResidentsCount, bool isTemporaryRepair, String? temporaryRepairType, String? temporaryRepairResolvedAt, int? equipmentUnitId, String? equipmentUnitLocalUuid, bool boilerStopped, double? powerLossPercent, double? powerLossMw, double? powerLossGcalH, String? boilerOperatingMode, String? rootCauseSummary, List<IncidentEquipmentUnitImpact> unitImpacts, List<IncidentEquipmentDefectDraft> equipmentDefects
});




}
/// @nodoc
class _$IncidentFormStateCopyWithImpl<$Res>
    implements $IncidentFormStateCopyWith<$Res> {
  _$IncidentFormStateCopyWithImpl(this._self, this._then);

  final IncidentFormState _self;
  final $Res Function(IncidentFormState) _then;

/// Create a copy of IncidentFormState
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') @override $Res call({Object? id = freezed,Object? boilerHouseId = freezed,Object? title = null,Object? description = null,Object? status = null,Object? severity = null,Object? stopHotWater = null,Object? stopHeating = null,Object? affectedHouseIds = null,Object? createdAt = null,Object? resolvedAt = freezed,Object? startedAt = freezed,Object? finishedAt = freezed,Object? autoResolveOnFinish = null,Object? assignedTo = freezed,Object? notificationConfig = freezed,Object? isSaving = null,Object? errorMessage = freezed,Object? inactiveBoilers = null,Object? supplyFullyStopped = null,Object? supplyFullyStoppedIsDerived = null,Object? pendingPhotoPaths = null,Object? pipeSegmentId = freezed,Object? networkNodeId = freezed,Object? pipeSegmentLocalUuid = freezed,Object? networkNodeLocalUuid = freezed,Object? defectLatitude = freezed,Object? defectLongitude = freezed,Object? isComputingDownstream = null,Object? downstreamSummary = freezed,Object? downstreamHousesCount = freezed,Object? downstreamResidentsCount = freezed,Object? isTemporaryRepair = null,Object? temporaryRepairType = freezed,Object? temporaryRepairResolvedAt = freezed,Object? equipmentUnitId = freezed,Object? equipmentUnitLocalUuid = freezed,Object? boilerStopped = null,Object? powerLossPercent = freezed,Object? powerLossMw = freezed,Object? powerLossGcalH = freezed,Object? boilerOperatingMode = freezed,Object? rootCauseSummary = freezed,Object? unitImpacts = null,Object? equipmentDefects = null,}) {
  return _then(_self.copyWith(
id: freezed == id ? _self.id : id // ignore: cast_nullable_to_non_nullable
as int?,boilerHouseId: freezed == boilerHouseId ? _self.boilerHouseId : boilerHouseId // ignore: cast_nullable_to_non_nullable
as int?,title: null == title ? _self.title : title // ignore: cast_nullable_to_non_nullable
as String,description: null == description ? _self.description : description // ignore: cast_nullable_to_non_nullable
as String,status: null == status ? _self.status : status // ignore: cast_nullable_to_non_nullable
as IncidentStatus,severity: null == severity ? _self.severity : severity // ignore: cast_nullable_to_non_nullable
as String,stopHotWater: null == stopHotWater ? _self.stopHotWater : stopHotWater // ignore: cast_nullable_to_non_nullable
as bool,stopHeating: null == stopHeating ? _self.stopHeating : stopHeating // ignore: cast_nullable_to_non_nullable
as bool,affectedHouseIds: null == affectedHouseIds ? _self.affectedHouseIds : affectedHouseIds // ignore: cast_nullable_to_non_nullable
as Set<int>,createdAt: null == createdAt ? _self.createdAt : createdAt // ignore: cast_nullable_to_non_nullable
as DateTime,resolvedAt: freezed == resolvedAt ? _self.resolvedAt : resolvedAt // ignore: cast_nullable_to_non_nullable
as DateTime?,startedAt: freezed == startedAt ? _self.startedAt : startedAt // ignore: cast_nullable_to_non_nullable
as DateTime?,finishedAt: freezed == finishedAt ? _self.finishedAt : finishedAt // ignore: cast_nullable_to_non_nullable
as DateTime?,autoResolveOnFinish: null == autoResolveOnFinish ? _self.autoResolveOnFinish : autoResolveOnFinish // ignore: cast_nullable_to_non_nullable
as bool,assignedTo: freezed == assignedTo ? _self.assignedTo : assignedTo // ignore: cast_nullable_to_non_nullable
as int?,notificationConfig: freezed == notificationConfig ? _self.notificationConfig : notificationConfig // ignore: cast_nullable_to_non_nullable
as NotificationConfig?,isSaving: null == isSaving ? _self.isSaving : isSaving // ignore: cast_nullable_to_non_nullable
as bool,errorMessage: freezed == errorMessage ? _self.errorMessage : errorMessage // ignore: cast_nullable_to_non_nullable
as String?,inactiveBoilers: null == inactiveBoilers ? _self.inactiveBoilers : inactiveBoilers // ignore: cast_nullable_to_non_nullable
as Set<int>,supplyFullyStopped: null == supplyFullyStopped ? _self.supplyFullyStopped : supplyFullyStopped // ignore: cast_nullable_to_non_nullable
as bool,supplyFullyStoppedIsDerived: null == supplyFullyStoppedIsDerived ? _self.supplyFullyStoppedIsDerived : supplyFullyStoppedIsDerived // ignore: cast_nullable_to_non_nullable
as bool,pendingPhotoPaths: null == pendingPhotoPaths ? _self.pendingPhotoPaths : pendingPhotoPaths // ignore: cast_nullable_to_non_nullable
as List<String>,pipeSegmentId: freezed == pipeSegmentId ? _self.pipeSegmentId : pipeSegmentId // ignore: cast_nullable_to_non_nullable
as int?,networkNodeId: freezed == networkNodeId ? _self.networkNodeId : networkNodeId // ignore: cast_nullable_to_non_nullable
as int?,pipeSegmentLocalUuid: freezed == pipeSegmentLocalUuid ? _self.pipeSegmentLocalUuid : pipeSegmentLocalUuid // ignore: cast_nullable_to_non_nullable
as String?,networkNodeLocalUuid: freezed == networkNodeLocalUuid ? _self.networkNodeLocalUuid : networkNodeLocalUuid // ignore: cast_nullable_to_non_nullable
as String?,defectLatitude: freezed == defectLatitude ? _self.defectLatitude : defectLatitude // ignore: cast_nullable_to_non_nullable
as double?,defectLongitude: freezed == defectLongitude ? _self.defectLongitude : defectLongitude // ignore: cast_nullable_to_non_nullable
as double?,isComputingDownstream: null == isComputingDownstream ? _self.isComputingDownstream : isComputingDownstream // ignore: cast_nullable_to_non_nullable
as bool,downstreamSummary: freezed == downstreamSummary ? _self.downstreamSummary : downstreamSummary // ignore: cast_nullable_to_non_nullable
as String?,downstreamHousesCount: freezed == downstreamHousesCount ? _self.downstreamHousesCount : downstreamHousesCount // ignore: cast_nullable_to_non_nullable
as int?,downstreamResidentsCount: freezed == downstreamResidentsCount ? _self.downstreamResidentsCount : downstreamResidentsCount // ignore: cast_nullable_to_non_nullable
as int?,isTemporaryRepair: null == isTemporaryRepair ? _self.isTemporaryRepair : isTemporaryRepair // ignore: cast_nullable_to_non_nullable
as bool,temporaryRepairType: freezed == temporaryRepairType ? _self.temporaryRepairType : temporaryRepairType // ignore: cast_nullable_to_non_nullable
as String?,temporaryRepairResolvedAt: freezed == temporaryRepairResolvedAt ? _self.temporaryRepairResolvedAt : temporaryRepairResolvedAt // ignore: cast_nullable_to_non_nullable
as String?,equipmentUnitId: freezed == equipmentUnitId ? _self.equipmentUnitId : equipmentUnitId // ignore: cast_nullable_to_non_nullable
as int?,equipmentUnitLocalUuid: freezed == equipmentUnitLocalUuid ? _self.equipmentUnitLocalUuid : equipmentUnitLocalUuid // ignore: cast_nullable_to_non_nullable
as String?,boilerStopped: null == boilerStopped ? _self.boilerStopped : boilerStopped // ignore: cast_nullable_to_non_nullable
as bool,powerLossPercent: freezed == powerLossPercent ? _self.powerLossPercent : powerLossPercent // ignore: cast_nullable_to_non_nullable
as double?,powerLossMw: freezed == powerLossMw ? _self.powerLossMw : powerLossMw // ignore: cast_nullable_to_non_nullable
as double?,powerLossGcalH: freezed == powerLossGcalH ? _self.powerLossGcalH : powerLossGcalH // ignore: cast_nullable_to_non_nullable
as double?,boilerOperatingMode: freezed == boilerOperatingMode ? _self.boilerOperatingMode : boilerOperatingMode // ignore: cast_nullable_to_non_nullable
as String?,rootCauseSummary: freezed == rootCauseSummary ? _self.rootCauseSummary : rootCauseSummary // ignore: cast_nullable_to_non_nullable
as String?,unitImpacts: null == unitImpacts ? _self.unitImpacts : unitImpacts // ignore: cast_nullable_to_non_nullable
as List<IncidentEquipmentUnitImpact>,equipmentDefects: null == equipmentDefects ? _self.equipmentDefects : equipmentDefects // ignore: cast_nullable_to_non_nullable
as List<IncidentEquipmentDefectDraft>,
  ));
}

}


/// Adds pattern-matching-related methods to [IncidentFormState].
extension IncidentFormStatePatterns on IncidentFormState {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>(TResult Function( _IncidentFormState value)?  $default,{required TResult orElse(),}){
final _that = this;
switch (_that) {
case _IncidentFormState() when $default != null:
return $default(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>(TResult Function( _IncidentFormState value)  $default,){
final _that = this;
switch (_that) {
case _IncidentFormState():
return $default(_that);case _:
  throw StateError('Unexpected subclass');

}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>(TResult? Function( _IncidentFormState value)?  $default,){
final _that = this;
switch (_that) {
case _IncidentFormState() when $default != null:
return $default(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>(TResult Function( int? id,  int? boilerHouseId,  String title,  String description,  IncidentStatus status,  String severity,  bool stopHotWater,  bool stopHeating,  Set<int> affectedHouseIds,  DateTime createdAt,  DateTime? resolvedAt,  DateTime? startedAt,  DateTime? finishedAt,  bool autoResolveOnFinish,  int? assignedTo,  NotificationConfig? notificationConfig,  bool isSaving,  String? errorMessage,  Set<int> inactiveBoilers,  bool supplyFullyStopped,  bool supplyFullyStoppedIsDerived,  List<String> pendingPhotoPaths,  int? pipeSegmentId,  int? networkNodeId,  String? pipeSegmentLocalUuid,  String? networkNodeLocalUuid,  double? defectLatitude,  double? defectLongitude,  bool isComputingDownstream,  String? downstreamSummary,  int? downstreamHousesCount,  int? downstreamResidentsCount,  bool isTemporaryRepair,  String? temporaryRepairType,  String? temporaryRepairResolvedAt,  int? equipmentUnitId,  String? equipmentUnitLocalUuid,  bool boilerStopped,  double? powerLossPercent,  double? powerLossMw,  double? powerLossGcalH,  String? boilerOperatingMode,  String? rootCauseSummary,  List<IncidentEquipmentUnitImpact> unitImpacts,  List<IncidentEquipmentDefectDraft> equipmentDefects)?  $default,{required TResult orElse(),}) {final _that = this;
switch (_that) {
case _IncidentFormState() when $default != null:
return $default(_that.id,_that.boilerHouseId,_that.title,_that.description,_that.status,_that.severity,_that.stopHotWater,_that.stopHeating,_that.affectedHouseIds,_that.createdAt,_that.resolvedAt,_that.startedAt,_that.finishedAt,_that.autoResolveOnFinish,_that.assignedTo,_that.notificationConfig,_that.isSaving,_that.errorMessage,_that.inactiveBoilers,_that.supplyFullyStopped,_that.supplyFullyStoppedIsDerived,_that.pendingPhotoPaths,_that.pipeSegmentId,_that.networkNodeId,_that.pipeSegmentLocalUuid,_that.networkNodeLocalUuid,_that.defectLatitude,_that.defectLongitude,_that.isComputingDownstream,_that.downstreamSummary,_that.downstreamHousesCount,_that.downstreamResidentsCount,_that.isTemporaryRepair,_that.temporaryRepairType,_that.temporaryRepairResolvedAt,_that.equipmentUnitId,_that.equipmentUnitLocalUuid,_that.boilerStopped,_that.powerLossPercent,_that.powerLossMw,_that.powerLossGcalH,_that.boilerOperatingMode,_that.rootCauseSummary,_that.unitImpacts,_that.equipmentDefects);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>(TResult Function( int? id,  int? boilerHouseId,  String title,  String description,  IncidentStatus status,  String severity,  bool stopHotWater,  bool stopHeating,  Set<int> affectedHouseIds,  DateTime createdAt,  DateTime? resolvedAt,  DateTime? startedAt,  DateTime? finishedAt,  bool autoResolveOnFinish,  int? assignedTo,  NotificationConfig? notificationConfig,  bool isSaving,  String? errorMessage,  Set<int> inactiveBoilers,  bool supplyFullyStopped,  bool supplyFullyStoppedIsDerived,  List<String> pendingPhotoPaths,  int? pipeSegmentId,  int? networkNodeId,  String? pipeSegmentLocalUuid,  String? networkNodeLocalUuid,  double? defectLatitude,  double? defectLongitude,  bool isComputingDownstream,  String? downstreamSummary,  int? downstreamHousesCount,  int? downstreamResidentsCount,  bool isTemporaryRepair,  String? temporaryRepairType,  String? temporaryRepairResolvedAt,  int? equipmentUnitId,  String? equipmentUnitLocalUuid,  bool boilerStopped,  double? powerLossPercent,  double? powerLossMw,  double? powerLossGcalH,  String? boilerOperatingMode,  String? rootCauseSummary,  List<IncidentEquipmentUnitImpact> unitImpacts,  List<IncidentEquipmentDefectDraft> equipmentDefects)  $default,) {final _that = this;
switch (_that) {
case _IncidentFormState():
return $default(_that.id,_that.boilerHouseId,_that.title,_that.description,_that.status,_that.severity,_that.stopHotWater,_that.stopHeating,_that.affectedHouseIds,_that.createdAt,_that.resolvedAt,_that.startedAt,_that.finishedAt,_that.autoResolveOnFinish,_that.assignedTo,_that.notificationConfig,_that.isSaving,_that.errorMessage,_that.inactiveBoilers,_that.supplyFullyStopped,_that.supplyFullyStoppedIsDerived,_that.pendingPhotoPaths,_that.pipeSegmentId,_that.networkNodeId,_that.pipeSegmentLocalUuid,_that.networkNodeLocalUuid,_that.defectLatitude,_that.defectLongitude,_that.isComputingDownstream,_that.downstreamSummary,_that.downstreamHousesCount,_that.downstreamResidentsCount,_that.isTemporaryRepair,_that.temporaryRepairType,_that.temporaryRepairResolvedAt,_that.equipmentUnitId,_that.equipmentUnitLocalUuid,_that.boilerStopped,_that.powerLossPercent,_that.powerLossMw,_that.powerLossGcalH,_that.boilerOperatingMode,_that.rootCauseSummary,_that.unitImpacts,_that.equipmentDefects);case _:
  throw StateError('Unexpected subclass');

}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>(TResult? Function( int? id,  int? boilerHouseId,  String title,  String description,  IncidentStatus status,  String severity,  bool stopHotWater,  bool stopHeating,  Set<int> affectedHouseIds,  DateTime createdAt,  DateTime? resolvedAt,  DateTime? startedAt,  DateTime? finishedAt,  bool autoResolveOnFinish,  int? assignedTo,  NotificationConfig? notificationConfig,  bool isSaving,  String? errorMessage,  Set<int> inactiveBoilers,  bool supplyFullyStopped,  bool supplyFullyStoppedIsDerived,  List<String> pendingPhotoPaths,  int? pipeSegmentId,  int? networkNodeId,  String? pipeSegmentLocalUuid,  String? networkNodeLocalUuid,  double? defectLatitude,  double? defectLongitude,  bool isComputingDownstream,  String? downstreamSummary,  int? downstreamHousesCount,  int? downstreamResidentsCount,  bool isTemporaryRepair,  String? temporaryRepairType,  String? temporaryRepairResolvedAt,  int? equipmentUnitId,  String? equipmentUnitLocalUuid,  bool boilerStopped,  double? powerLossPercent,  double? powerLossMw,  double? powerLossGcalH,  String? boilerOperatingMode,  String? rootCauseSummary,  List<IncidentEquipmentUnitImpact> unitImpacts,  List<IncidentEquipmentDefectDraft> equipmentDefects)?  $default,) {final _that = this;
switch (_that) {
case _IncidentFormState() when $default != null:
return $default(_that.id,_that.boilerHouseId,_that.title,_that.description,_that.status,_that.severity,_that.stopHotWater,_that.stopHeating,_that.affectedHouseIds,_that.createdAt,_that.resolvedAt,_that.startedAt,_that.finishedAt,_that.autoResolveOnFinish,_that.assignedTo,_that.notificationConfig,_that.isSaving,_that.errorMessage,_that.inactiveBoilers,_that.supplyFullyStopped,_that.supplyFullyStoppedIsDerived,_that.pendingPhotoPaths,_that.pipeSegmentId,_that.networkNodeId,_that.pipeSegmentLocalUuid,_that.networkNodeLocalUuid,_that.defectLatitude,_that.defectLongitude,_that.isComputingDownstream,_that.downstreamSummary,_that.downstreamHousesCount,_that.downstreamResidentsCount,_that.isTemporaryRepair,_that.temporaryRepairType,_that.temporaryRepairResolvedAt,_that.equipmentUnitId,_that.equipmentUnitLocalUuid,_that.boilerStopped,_that.powerLossPercent,_that.powerLossMw,_that.powerLossGcalH,_that.boilerOperatingMode,_that.rootCauseSummary,_that.unitImpacts,_that.equipmentDefects);case _:
  return null;

}
}

}

/// @nodoc


class _IncidentFormState implements IncidentFormState {
  const _IncidentFormState({required this.id, required this.boilerHouseId, this.title = '', this.description = '', this.status = IncidentStatus.open, this.severity = '1', this.stopHotWater = false, this.stopHeating = false, final  Set<int> affectedHouseIds = const {}, required this.createdAt, this.resolvedAt, this.startedAt, this.finishedAt, this.autoResolveOnFinish = false, this.assignedTo, this.notificationConfig, this.isSaving = false, this.errorMessage, final  Set<int> inactiveBoilers = const {}, this.supplyFullyStopped = false, this.supplyFullyStoppedIsDerived = false, final  List<String> pendingPhotoPaths = const [], this.pipeSegmentId, this.networkNodeId, this.pipeSegmentLocalUuid, this.networkNodeLocalUuid, this.defectLatitude, this.defectLongitude, this.isComputingDownstream = false, this.downstreamSummary, this.downstreamHousesCount, this.downstreamResidentsCount, this.isTemporaryRepair = false, this.temporaryRepairType, this.temporaryRepairResolvedAt, this.equipmentUnitId, this.equipmentUnitLocalUuid, this.boilerStopped = false, this.powerLossPercent, this.powerLossMw, this.powerLossGcalH, this.boilerOperatingMode, this.rootCauseSummary, final  List<IncidentEquipmentUnitImpact> unitImpacts = const [], final  List<IncidentEquipmentDefectDraft> equipmentDefects = const []}): _affectedHouseIds = affectedHouseIds,_inactiveBoilers = inactiveBoilers,_pendingPhotoPaths = pendingPhotoPaths,_unitImpacts = unitImpacts,_equipmentDefects = equipmentDefects;
  

@override final  int? id;
@override final  int? boilerHouseId;
@override@JsonKey() final  String title;
@override@JsonKey() final  String description;
@override@JsonKey() final  IncidentStatus status;
@override@JsonKey() final  String severity;
@override@JsonKey() final  bool stopHotWater;
@override@JsonKey() final  bool stopHeating;
 final  Set<int> _affectedHouseIds;
@override@JsonKey() Set<int> get affectedHouseIds {
  if (_affectedHouseIds is EqualUnmodifiableSetView) return _affectedHouseIds;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableSetView(_affectedHouseIds);
}

@override final  DateTime createdAt;
@override final  DateTime? resolvedAt;
/// Время начала инцидента (может быть в будущем для запланированных)
@override final  DateTime? startedAt;
/// Время завершения инцидента (опционально)
@override final  DateTime? finishedAt;
/// Авто-завершение по окончании finishedAt
@override@JsonKey() final  bool autoResolveOnFinish;
@override final  int? assignedTo;
@override final  NotificationConfig? notificationConfig;
@override@JsonKey() final  bool isSaving;
@override final  String? errorMessage;
/// Номера неработающих котлов (напр. {1, 3})
 final  Set<int> _inactiveBoilers;
/// Номера неработающих котлов (напр. {1, 3})
@override@JsonKey() Set<int> get inactiveBoilers {
  if (_inactiveBoilers is EqualUnmodifiableSetView) return _inactiveBoilers;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableSetView(_inactiveBoilers);
}

/// Подача теплоносителя прекращена полностью — форсирует статус КРАСНЫЙ
@override@JsonKey() final  bool supplyFullyStopped;
/// Полная остановка ВЫВЕДЕНА из котлов (все нерабочие), а не поставлена
/// пользователем вручную.
///
/// Нужно, чтобы возврат одного котла снимал только автоматически
/// выставленную остановку. Ручную (авария на трассе — котлы работают, а
/// подачи нет) трогать нельзя: иначе выбор пользователя молча
/// отменяется при любом клике по котлу.
@override@JsonKey() final  bool supplyFullyStoppedIsDerived;
/// Локальные пути к фото, выбранным до сохранения инцидента
 final  List<String> _pendingPhotoPaths;
/// Локальные пути к фото, выбранным до сохранения инцидента
@override@JsonKey() List<String> get pendingPhotoPaths {
  if (_pendingPhotoPaths is EqualUnmodifiableListView) return _pendingPhotoPaths;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_pendingPhotoPaths);
}

/// Привязка к графу теплосети (участок трубы / узел ТК и координаты порыва)
@override final  int? pipeSegmentId;
@override final  int? networkNodeId;
@override final  String? pipeSegmentLocalUuid;
@override final  String? networkNodeLocalUuid;
@override final  double? defectLatitude;
@override final  double? defectLongitude;
/// Выполняется ли сейчас расчёт затронутых домов вниз по графу теплосети
@override@JsonKey() final  bool isComputingDownstream;
/// Информативный баннер с результатом графового расчёта зоны отключения
@override final  String? downstreamSummary;
@override final  int? downstreamHousesCount;
@override final  int? downstreamResidentsCount;
/// Временный ремонт (хомут / латка / времянка для плана ОЗП)
@override@JsonKey() final  bool isTemporaryRepair;
@override final  String? temporaryRepairType;
@override final  String? temporaryRepairResolvedAt;
/// Привязка к котлу / общекотельной группе и дефектным запчастям
@override final  int? equipmentUnitId;
@override final  String? equipmentUnitLocalUuid;
@override@JsonKey() final  bool boilerStopped;
/// Режим работы котла и снижение мощности (опционально)
@override final  double? powerLossPercent;
@override final  double? powerLossMw;
@override final  double? powerLossGcalH;
@override final  String? boilerOperatingMode;
@override final  String? rootCauseSummary;
/// Индивидуальные состояния, режимы и потери мощности по каждому выбранному котлу/группе
 final  List<IncidentEquipmentUnitImpact> _unitImpacts;
/// Индивидуальные состояния, режимы и потери мощности по каждому выбранному котлу/группе
@override@JsonKey() List<IncidentEquipmentUnitImpact> get unitImpacts {
  if (_unitImpacts is EqualUnmodifiableListView) return _unitImpacts;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_unitImpacts);
}

 final  List<IncidentEquipmentDefectDraft> _equipmentDefects;
@override@JsonKey() List<IncidentEquipmentDefectDraft> get equipmentDefects {
  if (_equipmentDefects is EqualUnmodifiableListView) return _equipmentDefects;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_equipmentDefects);
}


/// Create a copy of IncidentFormState
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
_$IncidentFormStateCopyWith<_IncidentFormState> get copyWith => __$IncidentFormStateCopyWithImpl<_IncidentFormState>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is _IncidentFormState&&(identical(other.id, id) || other.id == id)&&(identical(other.boilerHouseId, boilerHouseId) || other.boilerHouseId == boilerHouseId)&&(identical(other.title, title) || other.title == title)&&(identical(other.description, description) || other.description == description)&&(identical(other.status, status) || other.status == status)&&(identical(other.severity, severity) || other.severity == severity)&&(identical(other.stopHotWater, stopHotWater) || other.stopHotWater == stopHotWater)&&(identical(other.stopHeating, stopHeating) || other.stopHeating == stopHeating)&&const DeepCollectionEquality().equals(other._affectedHouseIds, _affectedHouseIds)&&(identical(other.createdAt, createdAt) || other.createdAt == createdAt)&&(identical(other.resolvedAt, resolvedAt) || other.resolvedAt == resolvedAt)&&(identical(other.startedAt, startedAt) || other.startedAt == startedAt)&&(identical(other.finishedAt, finishedAt) || other.finishedAt == finishedAt)&&(identical(other.autoResolveOnFinish, autoResolveOnFinish) || other.autoResolveOnFinish == autoResolveOnFinish)&&(identical(other.assignedTo, assignedTo) || other.assignedTo == assignedTo)&&(identical(other.notificationConfig, notificationConfig) || other.notificationConfig == notificationConfig)&&(identical(other.isSaving, isSaving) || other.isSaving == isSaving)&&(identical(other.errorMessage, errorMessage) || other.errorMessage == errorMessage)&&const DeepCollectionEquality().equals(other._inactiveBoilers, _inactiveBoilers)&&(identical(other.supplyFullyStopped, supplyFullyStopped) || other.supplyFullyStopped == supplyFullyStopped)&&(identical(other.supplyFullyStoppedIsDerived, supplyFullyStoppedIsDerived) || other.supplyFullyStoppedIsDerived == supplyFullyStoppedIsDerived)&&const DeepCollectionEquality().equals(other._pendingPhotoPaths, _pendingPhotoPaths)&&(identical(other.pipeSegmentId, pipeSegmentId) || other.pipeSegmentId == pipeSegmentId)&&(identical(other.networkNodeId, networkNodeId) || other.networkNodeId == networkNodeId)&&(identical(other.pipeSegmentLocalUuid, pipeSegmentLocalUuid) || other.pipeSegmentLocalUuid == pipeSegmentLocalUuid)&&(identical(other.networkNodeLocalUuid, networkNodeLocalUuid) || other.networkNodeLocalUuid == networkNodeLocalUuid)&&(identical(other.defectLatitude, defectLatitude) || other.defectLatitude == defectLatitude)&&(identical(other.defectLongitude, defectLongitude) || other.defectLongitude == defectLongitude)&&(identical(other.isComputingDownstream, isComputingDownstream) || other.isComputingDownstream == isComputingDownstream)&&(identical(other.downstreamSummary, downstreamSummary) || other.downstreamSummary == downstreamSummary)&&(identical(other.downstreamHousesCount, downstreamHousesCount) || other.downstreamHousesCount == downstreamHousesCount)&&(identical(other.downstreamResidentsCount, downstreamResidentsCount) || other.downstreamResidentsCount == downstreamResidentsCount)&&(identical(other.isTemporaryRepair, isTemporaryRepair) || other.isTemporaryRepair == isTemporaryRepair)&&(identical(other.temporaryRepairType, temporaryRepairType) || other.temporaryRepairType == temporaryRepairType)&&(identical(other.temporaryRepairResolvedAt, temporaryRepairResolvedAt) || other.temporaryRepairResolvedAt == temporaryRepairResolvedAt)&&(identical(other.equipmentUnitId, equipmentUnitId) || other.equipmentUnitId == equipmentUnitId)&&(identical(other.equipmentUnitLocalUuid, equipmentUnitLocalUuid) || other.equipmentUnitLocalUuid == equipmentUnitLocalUuid)&&(identical(other.boilerStopped, boilerStopped) || other.boilerStopped == boilerStopped)&&(identical(other.powerLossPercent, powerLossPercent) || other.powerLossPercent == powerLossPercent)&&(identical(other.powerLossMw, powerLossMw) || other.powerLossMw == powerLossMw)&&(identical(other.powerLossGcalH, powerLossGcalH) || other.powerLossGcalH == powerLossGcalH)&&(identical(other.boilerOperatingMode, boilerOperatingMode) || other.boilerOperatingMode == boilerOperatingMode)&&(identical(other.rootCauseSummary, rootCauseSummary) || other.rootCauseSummary == rootCauseSummary)&&const DeepCollectionEquality().equals(other._unitImpacts, _unitImpacts)&&const DeepCollectionEquality().equals(other._equipmentDefects, _equipmentDefects));
}


@override
int get hashCode => Object.hashAll([runtimeType,id,boilerHouseId,title,description,status,severity,stopHotWater,stopHeating,const DeepCollectionEquality().hash(_affectedHouseIds),createdAt,resolvedAt,startedAt,finishedAt,autoResolveOnFinish,assignedTo,notificationConfig,isSaving,errorMessage,const DeepCollectionEquality().hash(_inactiveBoilers),supplyFullyStopped,supplyFullyStoppedIsDerived,const DeepCollectionEquality().hash(_pendingPhotoPaths),pipeSegmentId,networkNodeId,pipeSegmentLocalUuid,networkNodeLocalUuid,defectLatitude,defectLongitude,isComputingDownstream,downstreamSummary,downstreamHousesCount,downstreamResidentsCount,isTemporaryRepair,temporaryRepairType,temporaryRepairResolvedAt,equipmentUnitId,equipmentUnitLocalUuid,boilerStopped,powerLossPercent,powerLossMw,powerLossGcalH,boilerOperatingMode,rootCauseSummary,const DeepCollectionEquality().hash(_unitImpacts),const DeepCollectionEquality().hash(_equipmentDefects)]);

@override
String toString() {
  return 'IncidentFormState(id: $id, boilerHouseId: $boilerHouseId, title: $title, description: $description, status: $status, severity: $severity, stopHotWater: $stopHotWater, stopHeating: $stopHeating, affectedHouseIds: $affectedHouseIds, createdAt: $createdAt, resolvedAt: $resolvedAt, startedAt: $startedAt, finishedAt: $finishedAt, autoResolveOnFinish: $autoResolveOnFinish, assignedTo: $assignedTo, notificationConfig: $notificationConfig, isSaving: $isSaving, errorMessage: $errorMessage, inactiveBoilers: $inactiveBoilers, supplyFullyStopped: $supplyFullyStopped, supplyFullyStoppedIsDerived: $supplyFullyStoppedIsDerived, pendingPhotoPaths: $pendingPhotoPaths, pipeSegmentId: $pipeSegmentId, networkNodeId: $networkNodeId, pipeSegmentLocalUuid: $pipeSegmentLocalUuid, networkNodeLocalUuid: $networkNodeLocalUuid, defectLatitude: $defectLatitude, defectLongitude: $defectLongitude, isComputingDownstream: $isComputingDownstream, downstreamSummary: $downstreamSummary, downstreamHousesCount: $downstreamHousesCount, downstreamResidentsCount: $downstreamResidentsCount, isTemporaryRepair: $isTemporaryRepair, temporaryRepairType: $temporaryRepairType, temporaryRepairResolvedAt: $temporaryRepairResolvedAt, equipmentUnitId: $equipmentUnitId, equipmentUnitLocalUuid: $equipmentUnitLocalUuid, boilerStopped: $boilerStopped, powerLossPercent: $powerLossPercent, powerLossMw: $powerLossMw, powerLossGcalH: $powerLossGcalH, boilerOperatingMode: $boilerOperatingMode, rootCauseSummary: $rootCauseSummary, unitImpacts: $unitImpacts, equipmentDefects: $equipmentDefects)';
}


}

/// @nodoc
abstract mixin class _$IncidentFormStateCopyWith<$Res> implements $IncidentFormStateCopyWith<$Res> {
  factory _$IncidentFormStateCopyWith(_IncidentFormState value, $Res Function(_IncidentFormState) _then) = __$IncidentFormStateCopyWithImpl;
@override @useResult
$Res call({
 int? id, int? boilerHouseId, String title, String description, IncidentStatus status, String severity, bool stopHotWater, bool stopHeating, Set<int> affectedHouseIds, DateTime createdAt, DateTime? resolvedAt, DateTime? startedAt, DateTime? finishedAt, bool autoResolveOnFinish, int? assignedTo, NotificationConfig? notificationConfig, bool isSaving, String? errorMessage, Set<int> inactiveBoilers, bool supplyFullyStopped, bool supplyFullyStoppedIsDerived, List<String> pendingPhotoPaths, int? pipeSegmentId, int? networkNodeId, String? pipeSegmentLocalUuid, String? networkNodeLocalUuid, double? defectLatitude, double? defectLongitude, bool isComputingDownstream, String? downstreamSummary, int? downstreamHousesCount, int? downstreamResidentsCount, bool isTemporaryRepair, String? temporaryRepairType, String? temporaryRepairResolvedAt, int? equipmentUnitId, String? equipmentUnitLocalUuid, bool boilerStopped, double? powerLossPercent, double? powerLossMw, double? powerLossGcalH, String? boilerOperatingMode, String? rootCauseSummary, List<IncidentEquipmentUnitImpact> unitImpacts, List<IncidentEquipmentDefectDraft> equipmentDefects
});




}
/// @nodoc
class __$IncidentFormStateCopyWithImpl<$Res>
    implements _$IncidentFormStateCopyWith<$Res> {
  __$IncidentFormStateCopyWithImpl(this._self, this._then);

  final _IncidentFormState _self;
  final $Res Function(_IncidentFormState) _then;

/// Create a copy of IncidentFormState
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? id = freezed,Object? boilerHouseId = freezed,Object? title = null,Object? description = null,Object? status = null,Object? severity = null,Object? stopHotWater = null,Object? stopHeating = null,Object? affectedHouseIds = null,Object? createdAt = null,Object? resolvedAt = freezed,Object? startedAt = freezed,Object? finishedAt = freezed,Object? autoResolveOnFinish = null,Object? assignedTo = freezed,Object? notificationConfig = freezed,Object? isSaving = null,Object? errorMessage = freezed,Object? inactiveBoilers = null,Object? supplyFullyStopped = null,Object? supplyFullyStoppedIsDerived = null,Object? pendingPhotoPaths = null,Object? pipeSegmentId = freezed,Object? networkNodeId = freezed,Object? pipeSegmentLocalUuid = freezed,Object? networkNodeLocalUuid = freezed,Object? defectLatitude = freezed,Object? defectLongitude = freezed,Object? isComputingDownstream = null,Object? downstreamSummary = freezed,Object? downstreamHousesCount = freezed,Object? downstreamResidentsCount = freezed,Object? isTemporaryRepair = null,Object? temporaryRepairType = freezed,Object? temporaryRepairResolvedAt = freezed,Object? equipmentUnitId = freezed,Object? equipmentUnitLocalUuid = freezed,Object? boilerStopped = null,Object? powerLossPercent = freezed,Object? powerLossMw = freezed,Object? powerLossGcalH = freezed,Object? boilerOperatingMode = freezed,Object? rootCauseSummary = freezed,Object? unitImpacts = null,Object? equipmentDefects = null,}) {
  return _then(_IncidentFormState(
id: freezed == id ? _self.id : id // ignore: cast_nullable_to_non_nullable
as int?,boilerHouseId: freezed == boilerHouseId ? _self.boilerHouseId : boilerHouseId // ignore: cast_nullable_to_non_nullable
as int?,title: null == title ? _self.title : title // ignore: cast_nullable_to_non_nullable
as String,description: null == description ? _self.description : description // ignore: cast_nullable_to_non_nullable
as String,status: null == status ? _self.status : status // ignore: cast_nullable_to_non_nullable
as IncidentStatus,severity: null == severity ? _self.severity : severity // ignore: cast_nullable_to_non_nullable
as String,stopHotWater: null == stopHotWater ? _self.stopHotWater : stopHotWater // ignore: cast_nullable_to_non_nullable
as bool,stopHeating: null == stopHeating ? _self.stopHeating : stopHeating // ignore: cast_nullable_to_non_nullable
as bool,affectedHouseIds: null == affectedHouseIds ? _self._affectedHouseIds : affectedHouseIds // ignore: cast_nullable_to_non_nullable
as Set<int>,createdAt: null == createdAt ? _self.createdAt : createdAt // ignore: cast_nullable_to_non_nullable
as DateTime,resolvedAt: freezed == resolvedAt ? _self.resolvedAt : resolvedAt // ignore: cast_nullable_to_non_nullable
as DateTime?,startedAt: freezed == startedAt ? _self.startedAt : startedAt // ignore: cast_nullable_to_non_nullable
as DateTime?,finishedAt: freezed == finishedAt ? _self.finishedAt : finishedAt // ignore: cast_nullable_to_non_nullable
as DateTime?,autoResolveOnFinish: null == autoResolveOnFinish ? _self.autoResolveOnFinish : autoResolveOnFinish // ignore: cast_nullable_to_non_nullable
as bool,assignedTo: freezed == assignedTo ? _self.assignedTo : assignedTo // ignore: cast_nullable_to_non_nullable
as int?,notificationConfig: freezed == notificationConfig ? _self.notificationConfig : notificationConfig // ignore: cast_nullable_to_non_nullable
as NotificationConfig?,isSaving: null == isSaving ? _self.isSaving : isSaving // ignore: cast_nullable_to_non_nullable
as bool,errorMessage: freezed == errorMessage ? _self.errorMessage : errorMessage // ignore: cast_nullable_to_non_nullable
as String?,inactiveBoilers: null == inactiveBoilers ? _self._inactiveBoilers : inactiveBoilers // ignore: cast_nullable_to_non_nullable
as Set<int>,supplyFullyStopped: null == supplyFullyStopped ? _self.supplyFullyStopped : supplyFullyStopped // ignore: cast_nullable_to_non_nullable
as bool,supplyFullyStoppedIsDerived: null == supplyFullyStoppedIsDerived ? _self.supplyFullyStoppedIsDerived : supplyFullyStoppedIsDerived // ignore: cast_nullable_to_non_nullable
as bool,pendingPhotoPaths: null == pendingPhotoPaths ? _self._pendingPhotoPaths : pendingPhotoPaths // ignore: cast_nullable_to_non_nullable
as List<String>,pipeSegmentId: freezed == pipeSegmentId ? _self.pipeSegmentId : pipeSegmentId // ignore: cast_nullable_to_non_nullable
as int?,networkNodeId: freezed == networkNodeId ? _self.networkNodeId : networkNodeId // ignore: cast_nullable_to_non_nullable
as int?,pipeSegmentLocalUuid: freezed == pipeSegmentLocalUuid ? _self.pipeSegmentLocalUuid : pipeSegmentLocalUuid // ignore: cast_nullable_to_non_nullable
as String?,networkNodeLocalUuid: freezed == networkNodeLocalUuid ? _self.networkNodeLocalUuid : networkNodeLocalUuid // ignore: cast_nullable_to_non_nullable
as String?,defectLatitude: freezed == defectLatitude ? _self.defectLatitude : defectLatitude // ignore: cast_nullable_to_non_nullable
as double?,defectLongitude: freezed == defectLongitude ? _self.defectLongitude : defectLongitude // ignore: cast_nullable_to_non_nullable
as double?,isComputingDownstream: null == isComputingDownstream ? _self.isComputingDownstream : isComputingDownstream // ignore: cast_nullable_to_non_nullable
as bool,downstreamSummary: freezed == downstreamSummary ? _self.downstreamSummary : downstreamSummary // ignore: cast_nullable_to_non_nullable
as String?,downstreamHousesCount: freezed == downstreamHousesCount ? _self.downstreamHousesCount : downstreamHousesCount // ignore: cast_nullable_to_non_nullable
as int?,downstreamResidentsCount: freezed == downstreamResidentsCount ? _self.downstreamResidentsCount : downstreamResidentsCount // ignore: cast_nullable_to_non_nullable
as int?,isTemporaryRepair: null == isTemporaryRepair ? _self.isTemporaryRepair : isTemporaryRepair // ignore: cast_nullable_to_non_nullable
as bool,temporaryRepairType: freezed == temporaryRepairType ? _self.temporaryRepairType : temporaryRepairType // ignore: cast_nullable_to_non_nullable
as String?,temporaryRepairResolvedAt: freezed == temporaryRepairResolvedAt ? _self.temporaryRepairResolvedAt : temporaryRepairResolvedAt // ignore: cast_nullable_to_non_nullable
as String?,equipmentUnitId: freezed == equipmentUnitId ? _self.equipmentUnitId : equipmentUnitId // ignore: cast_nullable_to_non_nullable
as int?,equipmentUnitLocalUuid: freezed == equipmentUnitLocalUuid ? _self.equipmentUnitLocalUuid : equipmentUnitLocalUuid // ignore: cast_nullable_to_non_nullable
as String?,boilerStopped: null == boilerStopped ? _self.boilerStopped : boilerStopped // ignore: cast_nullable_to_non_nullable
as bool,powerLossPercent: freezed == powerLossPercent ? _self.powerLossPercent : powerLossPercent // ignore: cast_nullable_to_non_nullable
as double?,powerLossMw: freezed == powerLossMw ? _self.powerLossMw : powerLossMw // ignore: cast_nullable_to_non_nullable
as double?,powerLossGcalH: freezed == powerLossGcalH ? _self.powerLossGcalH : powerLossGcalH // ignore: cast_nullable_to_non_nullable
as double?,boilerOperatingMode: freezed == boilerOperatingMode ? _self.boilerOperatingMode : boilerOperatingMode // ignore: cast_nullable_to_non_nullable
as String?,rootCauseSummary: freezed == rootCauseSummary ? _self.rootCauseSummary : rootCauseSummary // ignore: cast_nullable_to_non_nullable
as String?,unitImpacts: null == unitImpacts ? _self._unitImpacts : unitImpacts // ignore: cast_nullable_to_non_nullable
as List<IncidentEquipmentUnitImpact>,equipmentDefects: null == equipmentDefects ? _self._equipmentDefects : equipmentDefects // ignore: cast_nullable_to_non_nullable
as List<IncidentEquipmentDefectDraft>,
  ));
}


}

// dart format on
