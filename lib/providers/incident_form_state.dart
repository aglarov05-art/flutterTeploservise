import 'package:freezed_annotation/freezed_annotation.dart';
import '../models/equipment_models.dart';
import '../models/incident_models.dart';

part 'incident_form_state.freezed.dart';

@freezed
abstract class IncidentFormState with _$IncidentFormState {
  const factory IncidentFormState({
    required int? id,
    required int? boilerHouseId,
    @Default('') String title,
    @Default('') String description,
    @Default(IncidentStatus.open) IncidentStatus status,
    @Default('1') String severity,
    @Default(false) bool stopHotWater,
    @Default(false) bool stopHeating,
    @Default({}) Set<int> affectedHouseIds,
    required DateTime createdAt,
    DateTime? resolvedAt,
    /// Время начала инцидента (может быть в будущем для запланированных)
    DateTime? startedAt,
    /// Время завершения инцидента (опционально)
    DateTime? finishedAt,
    /// Авто-завершение по окончании finishedAt
    @Default(false) bool autoResolveOnFinish,
    int? assignedTo,
    NotificationConfig? notificationConfig,
    @Default(false) bool isSaving,
    String? errorMessage,
    /// Номера неработающих котлов (напр. {1, 3})
    @Default({}) Set<int> inactiveBoilers,
    /// Подача теплоносителя прекращена полностью — форсирует статус КРАСНЫЙ
    @Default(false) bool supplyFullyStopped,
    /// Полная остановка ВЫВЕДЕНА из котлов (все нерабочие), а не поставлена
    /// пользователем вручную.
    ///
    /// Нужно, чтобы возврат одного котла снимал только автоматически
    /// выставленную остановку. Ручную (авария на трассе — котлы работают, а
    /// подачи нет) трогать нельзя: иначе выбор пользователя молча
    /// отменяется при любом клике по котлу.
    @Default(false) bool supplyFullyStoppedIsDerived,
    /// Локальные пути к фото, выбранным до сохранения инцидента
    @Default([]) List<String> pendingPhotoPaths,
    /// Привязка к графу теплосети (участок трубы / узел ТК и координаты порыва)
    int? pipeSegmentId,
    int? networkNodeId,
    String? pipeSegmentLocalUuid,
    String? networkNodeLocalUuid,
    double? defectLatitude,
    double? defectLongitude,
    /// Выполняется ли сейчас расчёт затронутых домов вниз по графу теплосети
    @Default(false) bool isComputingDownstream,
    /// Информативный баннер с результатом графового расчёта зоны отключения
    String? downstreamSummary,
    int? downstreamHousesCount,
    int? downstreamResidentsCount,
    /// Временный ремонт (хомут / латка / времянка для плана ОЗП)
    @Default(false) bool isTemporaryRepair,
    String? temporaryRepairType,
    String? temporaryRepairResolvedAt,
    /// Привязка к котлу / общекотельной группе и дефектным запчастям
    int? equipmentUnitId,
    String? equipmentUnitLocalUuid,
    @Default(false) bool boilerStopped,
    /// Режим работы котла и снижение мощности (опционально)
    double? powerLossPercent,
    double? powerLossMw,
    double? powerLossGcalH,
    String? boilerOperatingMode,
    String? rootCauseSummary,
    /// Индивидуальные состояния, режимы и потери мощности по каждому выбранному котлу/группе
    @Default([]) List<IncidentEquipmentUnitImpact> unitImpacts,
    @Default([]) List<IncidentEquipmentDefectDraft> equipmentDefects,
  }) = _IncidentFormState;
}

