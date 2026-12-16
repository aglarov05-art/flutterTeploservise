import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:dio/dio.dart';
import 'package:uuid/uuid.dart';
import '../models/equipment_models.dart';
import '../models/incident_models.dart';
import '../models/heating_network_models.dart';
import '../models/location_models.dart';
import '../services/heating_network_service.dart';
import '../services/incident_service.dart';
import '../services/tenant_service.dart';
import '../providers/boiler_digital_twin_provider.dart';
import '../providers/offline_edit_permission.dart';
import '../providers/connectivity_provider.dart';
import '../repositories/sync_repository.dart';
import '../utils/global_snack.dart';
import '../utils/heating_network_geometry.dart';
import '../models/permission_key.dart';
import '../services/permission_service.dart';
import '../utils/network_errors.dart';
import '../utils/offline_write.dart';
import 'incident_form_state.dart';
import '../utils/app_logger.dart';
export 'incident_form_state.dart';

part 'incident_form_controller.g.dart';



@riverpod
class IncidentFormController extends _$IncidentFormController {
  static const _uuid = Uuid();
  final Map<String, ({Uint8List bytes, String name})> _webPendingPhotos = {};
  // Предыдущие состояния ГВС/отопления до автоматической или ручной полной остановки,
  // чтобы при отмене полной остановки (или запуске котла) не терять выбор инженера.
  bool? _hotWaterBeforeFullStop;
  bool? _heatingBeforeFullStop;

  // В локальном снимке время округлено до секунд, а medium хранится как 3.
  // При правке других полей оставляем на сервере его исходные значения.
  String? _savedSeverity;
  DateTime? _savedStart;
  DateTime? _savedFinish;

  static String _severityOption(String value) =>
      incidentSeverityCode(value)?.toString() ?? value;

  static String? _changedTime(DateTime? value, DateTime? saved) {
    if (value == null || (saved != null && value.isAtSameMomentAs(saved))) {
      return null;
    }
    return value.toUtc().toIso8601String();
  }

  @override
  IncidentFormState build(IncidentResponse? initialIncident) {
    if (initialIncident != null) {
      // Сервер хранит только факт полной остановки, без признака «откуда».
      // Восстанавливаем его по котлам: все нерабочие → остановка выведена,
      // иначе считаем ручной и не сбрасываем при клике по котлу.
      final inactive = initialIncident.inactiveBoilerNumbers?.toSet() ?? <int>{};
      final total = initialIncident.boilerHouse?.totalBoilersCount ?? 0;
      final derived = total > 0 && inactive.length >= total;
      final hydratedImpacts = _hydrateInitialUnitImpacts(initialIncident, inactive);
      final initial = IncidentFormState(
        supplyFullyStoppedIsDerived: derived,
        id: initialIncident.id,
        boilerHouseId: initialIncident.boilerHouseId,
        title: initialIncident.title ?? '',
        description: initialIncident.description ?? '',
        status: initialIncident.status ?? IncidentStatus.open,
        severity: _severityOption(initialIncident.severity ?? '1'),
        stopHotWater: initialIncident.resourceHotWaterStopped == 1,
        stopHeating: initialIncident.resourceHeatingStopped == 1,
        affectedHouseIds: initialIncident.affectedHouseIds?.toSet() ?? {},
        createdAt: initialIncident.gisRegisteredAt ??
            DateTime.tryParse(initialIncident.createdAt ?? '') ?? DateTime.now(),
        resolvedAt: DateTime.tryParse(initialIncident.resolvedAt ?? ''),
        startedAt: initialIncident.isGisAppeal
            ? initialIncident.gisRegisteredAt
            : DateTime.tryParse(initialIncident.startedAt ?? ''),
        finishedAt: initialIncident.isGisAppeal
            ? initialIncident.gisReplyDeadline
            : DateTime.tryParse(initialIncident.finishedAt ?? ''),
        autoResolveOnFinish: !initialIncident.isGisAppeal && initialIncident.autoResolveOnFinish,
        assignedTo: initialIncident.assignedTo,
        notificationConfig: initialIncident.notificationConfig,
        inactiveBoilers: inactive,
        supplyFullyStopped: initialIncident.supplyFullyStopped ?? false,
        pipeSegmentId: initialIncident.pipeSegmentId,
        networkNodeId: initialIncident.networkNodeId,
        defectLatitude: initialIncident.defectLatitude,
        defectLongitude: initialIncident.defectLongitude,
        isTemporaryRepair: initialIncident.isTemporaryRepair,
        temporaryRepairType: initialIncident.temporaryRepairType,
        temporaryRepairResolvedAt: initialIncident.temporaryRepairResolvedAt,
        equipmentUnitId: initialIncident.equipmentUnitId,
        boilerStopped: initialIncident.boilerStopped,
        powerLossPercent: initialIncident.powerLossPercent,
        powerLossMw: initialIncident.powerLossMw,
        powerLossGcalH: initialIncident.powerLossGcalH,
        boilerOperatingMode: initialIncident.boilerOperatingMode,
        rootCauseSummary: initialIncident.rootCauseSummary,
        unitImpacts: hydratedImpacts,
        equipmentDefects: initialIncident.equipmentDefects
            .map(
              (d) => IncidentEquipmentDefectDraft(
                localUuid: d.localUuid.isNotEmpty ? d.localUuid : _uuid.v4(),
                equipmentUnitId: d.equipmentUnitId,
                componentId: d.componentId,
                componentCategory: d.componentCategory,
                customPartName: d.customPartName,
                failureMode: d.failureMode,
                requiredAction: d.requiredAction,
                defectNotes: d.defectNotes,
                affectedProperty: d.affectedProperty,
                propertyBefore: d.propertyBefore,
                propertyAfter: d.propertyAfter,
                powerLossPercent: d.powerLossPercent,
                powerLossMw: d.powerLossMw,
                urgency: d.urgency,
                replacementNeededSpec: d.replacementNeededSpec,
                replacementQuantity: d.replacementQuantity,
                displaySlotName: d.componentSlotName,
                modelHint: d.model,
                articleSkuHint: d.articleSku,
                unitKeyHint: d.equipmentUnitId != null ? 'id:${d.equipmentUnitId}' : null,
              ),
            )
            .toList(),
      );
      _savedSeverity = initial.severity;
      _savedStart = initial.startedAt;
      _savedFinish = initial.finishedAt;
      return initial;
    }
    return IncidentFormState(
      id: null,
      boilerHouseId: null,
      createdAt: DateTime.now(),
      startedAt: DateTime.now(),
    );
  }

  void updateTitle(String value) => state = state.copyWith(title: value);
  void updateDescription(String value) => state = state.copyWith(description: value);
  void updateStatus(IncidentStatus value) {
    // «Закрыт» — тоже завершение: раньше resolvedAt ставился только для
    // «Решён», и у закрытых инцидентов время решения оставалось пустым,
    // хотя форма показывает для них поле «Время решения».
    final isFinished =
        value == IncidentStatus.resolved || value == IncidentStatus.closed;
    state = state.copyWith(
      status: value,
      resolvedAt: isFinished ? (state.resolvedAt ?? DateTime.now()) : null,
    );
  }
  void updateSeverity(String value, {bool fromServer = false}) {
    final severity = state.id == null ? value : _severityOption(value);
    if (fromServer) _savedSeverity = severity;
    state = state.copyWith(severity: severity);
  }
  // ─────────────────────────────────────────────────────────────────────
  // Инженерная связка: ресурсы (ГВС / Отопление) ↔ подача ↔ котлы:
  //
  //   1. Все котлы остановлены (allBoilersInactive) →
  //      подача прекращена полностью, ГВС и отопление остановлены (заблокированы
  //      в ON, пока хотя бы один котёл не возвращён в работу).
  //   2. Возврат хотя бы одного котла (когда остановка была выведена из котлов) →
  //      снимает полную остановку и возвращает ГВС/отопление в прежнее состояние.
  //   3. Подача теплоносителя прекращена = ON (вручную, напр. авария на трассе
  //      при исправных котлах) → автоматически включает останов ГВС и отопления,
  //      но НЕ отмечает котлы сломанными.
  //   4. Подача теплоносителя прекращена = OFF → снимает полный останов и
  //      возвращает ГВС/отопление (если оба были остановлены — включает подачу).
  //   5. Остановить ГВС = ON И Остановить отопление = ON → подача прекращена
  //      полностью (supplyFullyStopped = true), котлы не затрагиваются.
  //   6. Снятие останова ГВС ИЛИ отопления → если подача была полностью
  //      прекращена (и не все котлы стоят), автоматически снимает полный останов.
  //   7. Инцидент без отключения (все котлы рабочие, ГВС и отопление подаются,
  //      напр. временный хомут, утечка, дефект узла) — валидный штатный сценарий.
  // ─────────────────────────────────────────────────────────────────────

  void updateStopHotWater(bool value, {int totalBoilers = 0}) {
    final allInactive =
        totalBoilers > 0 && state.inactiveBoilers.length >= totalBoilers;
    if (!value && allInactive) return;

    final nextHeating = state.stopHeating;
    if (value && nextHeating) {
      if (!state.supplyFullyStopped) {
        _hotWaterBeforeFullStop = state.stopHotWater;
        _heatingBeforeFullStop = state.stopHeating;
      }
      state = state.copyWith(
        stopHotWater: true,
        supplyFullyStopped: true,
        supplyFullyStoppedIsDerived: allInactive,
      );
      return;
    }

    if (!value && state.supplyFullyStopped) {
      _hotWaterBeforeFullStop = null;
      _heatingBeforeFullStop = null;
      state = state.copyWith(
        stopHotWater: false,
        supplyFullyStopped: false,
        supplyFullyStoppedIsDerived: false,
      );
      return;
    }

    state = state.copyWith(stopHotWater: value);
  }

  void updateStopHeating(bool value, {int totalBoilers = 0}) {
    final allInactive =
        totalBoilers > 0 && state.inactiveBoilers.length >= totalBoilers;
    if (!value && allInactive) return;

    final nextHotWater = state.stopHotWater;
    if (value && nextHotWater) {
      if (!state.supplyFullyStopped) {
        _hotWaterBeforeFullStop = state.stopHotWater;
        _heatingBeforeFullStop = state.stopHeating;
      }
      state = state.copyWith(
        stopHeating: true,
        supplyFullyStopped: true,
        supplyFullyStoppedIsDerived: allInactive,
      );
      return;
    }

    if (!value && state.supplyFullyStopped) {
      _hotWaterBeforeFullStop = null;
      _heatingBeforeFullStop = null;
      state = state.copyWith(
        stopHeating: false,
        supplyFullyStopped: false,
        supplyFullyStoppedIsDerived: false,
      );
      return;
    }

    state = state.copyWith(stopHeating: value);
  }

  void updateTemporaryRepair(bool value) {
    state = state.copyWith(
      isTemporaryRepair: value,
      temporaryRepairType: value ? (state.temporaryRepairType ?? TemporaryRepairType.clamp.wire) : null,
    );
  }

  void updateTemporaryRepairType(String typeWire) {
    state = state.copyWith(
      isTemporaryRepair: true,
      temporaryRepairType: typeWire,
    );
  }
  void updateBoilerHouse(int? id) {
    final changed = state.boilerHouseId != id;
    if (changed) {
      _hotWaterBeforeFullStop = null;
      _heatingBeforeFullStop = null;
    }
    state = state.copyWith(
      boilerHouseId: id,
      inactiveBoilers: changed ? const {} : state.inactiveBoilers,
      supplyFullyStopped: changed ? false : state.supplyFullyStopped,
      supplyFullyStoppedIsDerived:
          changed ? false : state.supplyFullyStoppedIsDerived,
      pipeSegmentId: changed ? null : state.pipeSegmentId,
      networkNodeId: changed ? null : state.networkNodeId,
      pipeSegmentLocalUuid: changed ? null : state.pipeSegmentLocalUuid,
      networkNodeLocalUuid: changed ? null : state.networkNodeLocalUuid,
      downstreamSummary: changed ? null : state.downstreamSummary,
      downstreamHousesCount: changed ? null : state.downstreamHousesCount,
      downstreamResidentsCount: changed ? null : state.downstreamResidentsCount,
      equipmentUnitId: changed ? null : state.equipmentUnitId,
      equipmentUnitLocalUuid: changed ? null : state.equipmentUnitLocalUuid,
      boilerStopped: changed ? false : state.boilerStopped,
      powerLossPercent: changed ? null : state.powerLossPercent,
      powerLossMw: changed ? null : state.powerLossMw,
      powerLossGcalH: changed ? null : state.powerLossGcalH,
      boilerOperatingMode: changed ? null : state.boilerOperatingMode,
      unitImpacts: changed ? const [] : state.unitImpacts,
      equipmentDefects: changed ? const [] : state.equipmentDefects,
      errorMessage: null,
    );
  }

  static List<IncidentEquipmentUnitImpact> _hydrateInitialUnitImpacts(
    IncidentResponse inc,
    Set<int> inactiveBoilers,
  ) {
    if (inc.equipmentUnitImpacts.isNotEmpty) {
      return inc.equipmentUnitImpacts;
    }
    final out = <IncidentEquipmentUnitImpact>[];
    final coveredBoilerNums = <int>{};
    if (inc.equipmentUnit != null || inc.equipmentUnitId != null) {
      final u = inc.equipmentUnit;
      final bNum = u?.boilerNumber;
      if (bNum != null) coveredBoilerNums.add(bNum);
      final stopped = inc.boilerStopped ||
          inc.boilerOperatingMode == 'stopped' ||
          (bNum != null && inactiveBoilers.contains(bNum));
      out.add(
        IncidentEquipmentUnitImpact(
          equipmentUnitId: u?.id ?? inc.equipmentUnitId,
          equipmentUnitLocalUuid: u?.localUuid,
          boilerNumber: bNum,
          unitName: u?.name,
          unitType: u?.unitType ?? 'boiler',
          operatingMode: inc.boilerOperatingMode ?? (stopped ? 'stopped' : null),
          boilerStopped: stopped,
          powerLossPercent: inc.powerLossPercent ?? (stopped ? 100.0 : null),
          powerLossMw: inc.powerLossMw,
          powerLossGcalH: inc.powerLossGcalH,
        ),
      );
    }
    final sortedNums = inactiveBoilers.toList()..sort();
    for (final num in sortedNums) {
      if (coveredBoilerNums.contains(num)) continue;
      out.add(
        IncidentEquipmentUnitImpact(
          boilerNumber: num,
          unitName: 'Котёл №$num',
          unitType: 'boiler',
          operatingMode: 'stopped',
          boilerStopped: true,
          powerLossPercent: 100.0,
        ),
      );
    }
    return out;
  }

  /// Переключает участие конкретного котла или общекотельной группы в инциденте.
  ///
  /// При первом клике по котлу сразу добавляет его в список с режимом
  /// «Аварийный останов» (`stopped`) и 100% потерей его мощности (быстрый 1-тап),
  /// а пользователь прямо под чипами может переключить режим на «Снижена мощность»
  /// или «В работе с дефектом» и добавить детали именно для ЭТОГО котла.
  void toggleUnitImpact({
    int? unitId,
    String? unitLocalUuid,
    int? boilerNumber,
    String? unitName,
    String unitType = 'boiler',
    double? unitPowerMw,
    int totalBoilers = 0,
  }) {
    final existingIdx = _findUnitImpactIndex(
      unitId: unitId,
      unitLocalUuid: unitLocalUuid,
      boilerNumber: boilerNumber,
      unitName: unitName,
      unitType: unitType,
    );
    if (existingIdx >= 0) {
      final removed = state.unitImpacts[existingIdx];
      final nextImpacts = List<IncidentEquipmentUnitImpact>.from(state.unitImpacts)
        ..removeAt(existingIdx);
      final nextDefects = state.equipmentDefects
          .where((d) => !removed.matchesDefect(d))
          .toList();
      _applyUnitImpactsState(
        nextImpacts,
        nextDefects: nextDefects,
        totalBoilers: totalBoilers,
      );
      return;
    }

    final isBoiler = unitType == 'boiler';
    final hasPow = unitPowerMw != null && unitPowerMw > 0;
    final created = IncidentEquipmentUnitImpact(
      equipmentUnitId: unitId,
      equipmentUnitLocalUuid: unitLocalUuid,
      boilerNumber: boilerNumber,
      unitName: unitName ?? (boilerNumber != null ? 'Котёл №$boilerNumber' : null),
      unitType: unitType,
      operatingMode: isBoiler ? 'stopped' : 'running_with_defect',
      boilerStopped: isBoiler,
      powerLossPercent: isBoiler ? 100.0 : null,
      powerLossMw: isBoiler && hasPow
          ? double.parse(unitPowerMw.toStringAsFixed(3))
          : null,
      powerLossGcalH: isBoiler && hasPow ? mwToGcalH(unitPowerMw) : null,
    );
    final nextImpacts = [...state.unitImpacts, created];
    _applyUnitImpactsState(nextImpacts, totalBoilers: totalBoilers);
  }

  /// Удаляет конкретный котёл/группу из инцидента вместе с привязанными дефектами.
  void removeUnitImpact(String unitKey, {int totalBoilers = 0}) {
    final idx = state.unitImpacts.indexWhere((u) => u.stableKey == unitKey);
    if (idx < 0) return;
    final removed = state.unitImpacts[idx];
    final nextImpacts = List<IncidentEquipmentUnitImpact>.from(state.unitImpacts)
      ..removeAt(idx);
    final nextDefects = state.equipmentDefects
        .where((d) => !removed.matchesDefect(d))
        .toList();
    _applyUnitImpactsState(
      nextImpacts,
      nextDefects: nextDefects,
      totalBoilers: totalBoilers,
    );
  }

  /// Меняет режим работы ТОЛЬКО выбранного котла и пересчитывает общие итоги.
  void updateUnitImpactMode(
    String unitKey,
    String? mode, {
    double? unitPowerMw,
    int totalBoilers = 0,
  }) {
    final idx = state.unitImpacts.indexWhere((u) => u.stableKey == unitKey);
    if (idx < 0) return;
    final cur = state.unitImpacts[idx];
    final isStopped = mode == 'stopped';

    double? nextPct;
    double? nextMw;
    double? nextGcal;
    if (mode == 'stopped') {
      nextPct = 100.0;
      if (unitPowerMw != null && unitPowerMw > 0) {
        nextMw = double.parse(unitPowerMw.toStringAsFixed(3));
        nextGcal = mwToGcalH(nextMw);
      }
    } else if (mode == 'reduced_power') {
      nextPct = (cur.powerLossPercent != null &&
              cur.powerLossPercent! > 0 &&
              cur.powerLossPercent! < 100)
          ? cur.powerLossPercent
          : 25.0;
      if (unitPowerMw != null && unitPowerMw > 0) {
        nextMw = double.parse((unitPowerMw * nextPct! / 100.0).toStringAsFixed(3));
        nextGcal = mwToGcalH(nextMw);
      }
    } else {
      nextPct = null;
      nextMw = null;
      nextGcal = null;
    }

    final updated = cur.copyWith(
      operatingMode: mode,
      boilerStopped: isStopped,
      powerLossPercent: nextPct,
      powerLossMw: nextMw,
      powerLossGcalH: nextGcal,
    );
    final nextImpacts = List<IncidentEquipmentUnitImpact>.from(state.unitImpacts);
    nextImpacts[idx] = updated;
    _applyUnitImpactsState(nextImpacts, totalBoilers: totalBoilers);
  }

  /// Меняет потерю мощности (% ↔ МВт ↔ Гкал/ч) ТОЛЬКО для конкретного котла.
  void updateUnitImpactPowerLoss(
    String unitKey, {
    double? percent,
    double? mw,
    double? gcalH,
    double? unitPowerMw,
    bool clear = false,
    int totalBoilers = 0,
  }) {
    final idx = state.unitImpacts.indexWhere((u) => u.stableKey == unitKey);
    if (idx < 0) return;
    final cur = state.unitImpacts[idx];
    if (clear) {
      final updated = cur.copyWith(
        powerLossPercent: null,
        powerLossMw: null,
        powerLossGcalH: null,
        boilerStopped: false,
        operatingMode:
            cur.operatingMode == 'stopped' ? 'running_with_defect' : cur.operatingMode,
      );
      final nextImpacts = List<IncidentEquipmentUnitImpact>.from(state.unitImpacts);
      nextImpacts[idx] = updated;
      _applyUnitImpactsState(nextImpacts, totalBoilers: totalBoilers);
      return;
    }

    double? nextPct = percent;
    double? nextMw = mw;
    double? nextGcal = gcalH;

    if (nextPct != null) {
      nextPct = nextPct.clamp(0.0, 100.0);
      if (unitPowerMw != null && unitPowerMw > 0) {
        nextMw = double.parse((unitPowerMw * nextPct / 100.0).toStringAsFixed(3));
        nextGcal = mwToGcalH(nextMw);
      }
    } else if (nextMw != null) {
      nextMw = nextMw < 0 ? 0.0 : double.parse(nextMw.toStringAsFixed(3));
      nextGcal = mwToGcalH(nextMw);
      if (unitPowerMw != null && unitPowerMw > 0) {
        nextPct = double.parse(
          ((nextMw / unitPowerMw) * 100.0).clamp(0.0, 100.0).toStringAsFixed(1),
        );
      }
    } else if (nextGcal != null) {
      nextGcal = nextGcal < 0 ? 0.0 : double.parse(nextGcal.toStringAsFixed(3));
      nextMw = gcalHToMw(nextGcal);
      if (unitPowerMw != null && unitPowerMw > 0) {
        nextPct = double.parse(
          ((nextMw / unitPowerMw) * 100.0).clamp(0.0, 100.0).toStringAsFixed(1),
        );
      }
    }

    final isFullStop = nextPct != null && nextPct >= 99.9;
    final nextMode = isFullStop
        ? 'stopped'
        : ((nextPct != null && nextPct > 0) || (nextMw != null && nextMw > 0))
            ? (cur.operatingMode == 'stopped'
                ? 'reduced_power'
                : (cur.operatingMode ?? 'reduced_power'))
            : cur.operatingMode;

    final updated = cur.copyWith(
      powerLossPercent: nextPct,
      powerLossMw: nextMw,
      powerLossGcalH: nextGcal,
      operatingMode: nextMode,
      boilerStopped: isFullStop,
    );
    final nextImpacts = List<IncidentEquipmentUnitImpact>.from(state.unitImpacts);
    nextImpacts[idx] = updated;
    _applyUnitImpactsState(nextImpacts, totalBoilers: totalBoilers);
  }

  /// Обновляет краткую причину для конкретного котла.
  void updateUnitImpactRootCause(String unitKey, String? cause) {
    final idx = state.unitImpacts.indexWhere((u) => u.stableKey == unitKey);
    if (idx < 0) return;
    final trimmed = cause?.trim();
    final nextImpacts = List<IncidentEquipmentUnitImpact>.from(state.unitImpacts);
    nextImpacts[idx] = nextImpacts[idx].copyWith(
      rootCause: (trimmed == null || trimmed.isEmpty) ? null : trimmed,
    );
    _applyUnitImpactsState(nextImpacts);
  }

  /// Подтягивает паспортные ID, UUID и расчётную мощность (МВт / Гкал/ч) для
  /// котлов, выбранных до загрузки сводки оборудования котельной.
  void rebindUnitImpactsFromPassport(List<BoilerEquipmentUnitModel> units) {
    if (units.isEmpty || state.unitImpacts.isEmpty) return;
    var changed = false;
    final nextImpacts = <IncidentEquipmentUnitImpact>[];
    final keyRebind = <String, BoilerEquipmentUnitModel>{};

    for (final imp in state.unitImpacts) {
      final match = units.where((u) => imp.matchesUnit(u)).firstOrNull;
      if (match == null) {
        nextImpacts.add(imp);
        continue;
      }
      final oldKey = imp.stableKey;
      final needId = imp.equipmentUnitId == null && match.id != null;
      final needUuid =
          (imp.equipmentUnitLocalUuid == null || imp.equipmentUnitLocalUuid!.isEmpty) &&
              match.localUuid.isNotEmpty;
      final needName = (imp.unitName == null || imp.unitName!.isEmpty) &&
          match.name.isNotEmpty;
      final needMw = imp.powerLossMw == null &&
          imp.powerLossPercent != null &&
          match.effectivePowerMw > 0;
      if (needId || needUuid || needName || needMw) {
        changed = true;
        final calcMw = needMw
            ? double.parse(
                (match.effectivePowerMw * imp.powerLossPercent! / 100.0)
                    .toStringAsFixed(3),
              )
            : imp.powerLossMw;
        final rebound = imp.copyWith(
          equipmentUnitId: imp.equipmentUnitId ?? match.id,
          equipmentUnitLocalUuid:
              (imp.equipmentUnitLocalUuid?.isNotEmpty ?? false)
                  ? imp.equipmentUnitLocalUuid
                  : match.localUuid,
          boilerNumber: imp.boilerNumber ?? match.boilerNumber,
          unitName: needName ? match.name : imp.unitName,
          powerLossMw: calcMw,
          powerLossGcalH: needMw ? mwToGcalH(calcMw!) : imp.powerLossGcalH,
        );
        keyRebind[oldKey] = match;
        nextImpacts.add(rebound);
      } else {
        nextImpacts.add(imp);
      }
    }

    if (!changed) return;
    final nextDefects = state.equipmentDefects.map((d) {
      if (d.equipmentUnitId != null || d.unitKeyHint == null) return d;
      final match = keyRebind[d.unitKeyHint];
      if (match == null) return d;
      return d.copyWith(
        equipmentUnitId: match.id,
        equipmentUnitLocalUuid: match.localUuid,
        unitKeyHint: match.id != null ? 'id:${match.id}' : d.unitKeyHint,
      );
    }).toList();
    _applyUnitImpactsState(nextImpacts, nextDefects: nextDefects);
  }

  int _findUnitImpactIndex({
    int? unitId,
    String? unitLocalUuid,
    int? boilerNumber,
    String? unitName,
    String unitType = 'boiler',
  }) {
    for (int i = 0; i < state.unitImpacts.length; i++) {
      final imp = state.unitImpacts[i];
      if (unitId != null && imp.equipmentUnitId != null && imp.equipmentUnitId == unitId) {
        return i;
      }
      if (unitLocalUuid != null &&
          unitLocalUuid.isNotEmpty &&
          imp.equipmentUnitLocalUuid == unitLocalUuid) {
        return i;
      }
      if (unitType == 'boiler' &&
          imp.unitType == 'boiler' &&
          boilerNumber != null &&
          imp.boilerNumber == boilerNumber) {
        return i;
      }
      if (unitId == null &&
          boilerNumber == null &&
          unitName != null &&
          imp.unitName == unitName) {
        return i;
      }
    }
    return -1;
  }

  void _applyUnitImpactsState(
    List<IncidentEquipmentUnitImpact> nextImpacts, {
    List<IncidentEquipmentDefectDraft>? nextDefects,
    int totalBoilers = 0,
  }) {
    final stoppedImpacts = nextImpacts.where((u) => u.isStopped).toList();
    final nextInactive = <int>{
      for (final u in stoppedImpacts)
        if (u.boilerNumber != null && u.boilerNumber! > 0) u.boilerNumber!,
    };
    final allInactive = totalBoilers > 0 && nextInactive.length >= totalBoilers;
    final bool newSupplyFullyStopped;
    bool nextStopHotWater = state.stopHotWater;
    bool nextStopHeating = state.stopHeating;

    if (allInactive) {
      if (!state.supplyFullyStopped) {
        _hotWaterBeforeFullStop = state.stopHotWater;
        _heatingBeforeFullStop = state.stopHeating;
      }
      newSupplyFullyStopped = true;
      nextStopHotWater = true;
      nextStopHeating = true;
    } else if (state.supplyFullyStoppedIsDerived) {
      newSupplyFullyStopped = false;
      nextStopHotWater = _hotWaterBeforeFullStop ?? false;
      nextStopHeating = _heatingBeforeFullStop ?? false;
      if (nextStopHotWater && nextStopHeating) {
        nextStopHotWater = false;
        nextStopHeating = false;
      }
      _hotWaterBeforeFullStop = null;
      _heatingBeforeFullStop = null;
    } else {
      newSupplyFullyStopped = state.supplyFullyStopped;
    }

    final primary = stoppedImpacts.firstOrNull ?? nextImpacts.firstOrNull;
    final anyStopped = stoppedImpacts.isNotEmpty;
    final totalMw = nextImpacts.fold<double>(
      0.0,
      (sum, u) => sum + (u.powerLossMw ?? 0.0),
    );
    final totalGcal = nextImpacts.fold<double>(
      0.0,
      (sum, u) => sum + (u.powerLossGcalH ?? 0.0),
    );
    double? aggPct;
    if (nextImpacts.length == 1) {
      aggPct = nextImpacts.first.powerLossPercent;
    } else {
      final pcts = nextImpacts
          .map((u) => u.powerLossPercent)
          .whereType<double>()
          .toList();
      if (pcts.isNotEmpty) {
        aggPct = double.parse(
          (pcts.reduce((a, b) => a + b) / pcts.length).toStringAsFixed(1),
        );
      }
    }
    String? aggMode;
    if (nextImpacts.length == 1) {
      aggMode = nextImpacts.first.operatingMode;
    } else if (anyStopped) {
      aggMode = 'stopped';
    } else if (nextImpacts.any((u) => u.operatingMode == 'reduced_power')) {
      aggMode = 'reduced_power';
    } else {
      aggMode = nextImpacts
          .map((u) => u.operatingMode)
          .whereType<String>()
          .firstOrNull;
    }

    final unitCauseLines = nextImpacts
        .where((u) => (u.rootCause ?? '').trim().isNotEmpty)
        .map((u) => nextImpacts.length == 1
            ? u.rootCause!.trim()
            : '${u.displayName}: ${u.rootCause!.trim()}')
        .toList();

    state = state.copyWith(
      unitImpacts: nextImpacts,
      equipmentDefects: nextDefects ?? state.equipmentDefects,
      inactiveBoilers: nextInactive,
      stopHotWater: nextStopHotWater,
      stopHeating: nextStopHeating,
      supplyFullyStopped: newSupplyFullyStopped,
      supplyFullyStoppedIsDerived: allInactive,
      equipmentUnitId: primary?.equipmentUnitId,
      equipmentUnitLocalUuid: primary?.equipmentUnitLocalUuid,
      boilerStopped: anyStopped,
      boilerOperatingMode: aggMode,
      powerLossPercent: aggPct,
      powerLossMw: totalMw > 0 ? double.parse(totalMw.toStringAsFixed(3)) : null,
      powerLossGcalH: totalGcal > 0
          ? double.parse(totalGcal.toStringAsFixed(3))
          : (totalMw > 0 ? mwToGcalH(totalMw) : null),
      rootCauseSummary:
          unitCauseLines.isNotEmpty ? unitCauseLines.join('; ') : state.rootCauseSummary,
    );
  }

  void updateEquipmentUnit(int? unitId, {String? localUuid}) {
    final cleared = unitId == null && (localUuid == null || localUuid.isEmpty);
    state = state.copyWith(
      equipmentUnitId: unitId,
      equipmentUnitLocalUuid: localUuid,
      boilerStopped: cleared ? false : state.boilerStopped,
      boilerOperatingMode: cleared ? null : state.boilerOperatingMode,
      powerLossPercent: cleared ? null : state.powerLossPercent,
      powerLossMw: cleared ? null : state.powerLossMw,
      powerLossGcalH: cleared ? null : state.powerLossGcalH,
    );
  }

  void updateBoilerStopped(bool stopped, {int? boilerNumber}) {
    final nextInactive = Set<int>.from(state.inactiveBoilers);
    if (boilerNumber != null && boilerNumber > 0) {
      if (stopped) {
        nextInactive.add(boilerNumber);
      } else {
        nextInactive.remove(boilerNumber);
      }
    }
    state = state.copyWith(
      boilerStopped: stopped,
      boilerOperatingMode: stopped
          ? 'stopped'
          : (state.boilerOperatingMode == 'stopped'
              ? null
              : state.boilerOperatingMode),
      powerLossPercent: stopped
          ? 100.0
          : (state.boilerOperatingMode == 'stopped'
              ? null
              : state.powerLossPercent),
      inactiveBoilers: nextInactive,
    );
  }

  /// Выбирает режим работы аварийного котла и автоматически пересчитывает потерю мощности.
  void updateBoilerOperatingMode(
    String? mode, {
    int? boilerNumber,
    double? unitPowerMw,
  }) {
    final nextInactive = Set<int>.from(state.inactiveBoilers);
    final isStopped = mode == 'stopped';
    if (boilerNumber != null && boilerNumber > 0) {
      if (isStopped) {
        nextInactive.add(boilerNumber);
      } else {
        nextInactive.remove(boilerNumber);
      }
    }
    double? nextPct;
    double? nextMw;
    double? nextGcal;
    if (mode == 'stopped') {
      nextPct = 100.0;
      if (unitPowerMw != null && unitPowerMw > 0) {
        nextMw = double.parse(unitPowerMw.toStringAsFixed(3));
        nextGcal = mwToGcalH(nextMw);
      }
    } else if (mode == 'reduced_power') {
      nextPct = (state.powerLossPercent != null &&
              state.powerLossPercent! > 0 &&
              state.powerLossPercent! < 100)
          ? state.powerLossPercent
          : 25.0;
      if (unitPowerMw != null && unitPowerMw > 0) {
        nextMw = double.parse((unitPowerMw * nextPct! / 100.0).toStringAsFixed(3));
        nextGcal = mwToGcalH(nextMw);
      }
    } else {
      nextPct = null;
      nextMw = null;
      nextGcal = null;
    }

    state = state.copyWith(
      boilerOperatingMode: mode,
      boilerStopped: isStopped,
      inactiveBoilers: nextInactive,
      powerLossPercent: nextPct,
      powerLossMw: nextMw,
      powerLossGcalH: nextGcal,
    );
  }

  /// Обновляет снижение мощности (синхронизирует `% ↔ МВт ↔ Гкал/ч`).
  void updatePowerLoss({
    double? percent,
    double? mw,
    double? gcalH,
    double? unitPowerMw,
    bool clear = false,
  }) {
    if (clear) {
      state = state.copyWith(
        powerLossPercent: null,
        powerLossMw: null,
        powerLossGcalH: null,
      );
      return;
    }
    double? nextPct = percent;
    double? nextMw = mw;
    double? nextGcal = gcalH;

    if (nextPct != null) {
      nextPct = nextPct.clamp(0.0, 100.0);
      if (unitPowerMw != null && unitPowerMw > 0) {
        nextMw = double.parse((unitPowerMw * nextPct / 100.0).toStringAsFixed(3));
        nextGcal = mwToGcalH(nextMw);
      }
    } else if (nextMw != null) {
      nextMw = nextMw < 0 ? 0.0 : double.parse(nextMw.toStringAsFixed(3));
      nextGcal = mwToGcalH(nextMw);
      if (unitPowerMw != null && unitPowerMw > 0) {
        nextPct = double.parse(((nextMw / unitPowerMw) * 100.0).clamp(0.0, 100.0).toStringAsFixed(1));
      }
    } else if (nextGcal != null) {
      nextGcal = nextGcal < 0 ? 0.0 : double.parse(nextGcal.toStringAsFixed(3));
      nextMw = gcalHToMw(nextGcal);
      if (unitPowerMw != null && unitPowerMw > 0) {
        nextPct = double.parse(((nextMw / unitPowerMw) * 100.0).clamp(0.0, 100.0).toStringAsFixed(1));
      }
    }

    state = state.copyWith(
      powerLossPercent: nextPct,
      powerLossMw: nextMw,
      powerLossGcalH: nextGcal,
      boilerOperatingMode: (nextPct != null && nextPct >= 99.9)
          ? 'stopped'
          : ((nextPct != null && nextPct > 0) || (nextMw != null && nextMw > 0))
              ? (state.boilerOperatingMode == 'stopped'
                  ? 'reduced_power'
                  : (state.boilerOperatingMode ?? 'reduced_power'))
              : state.boilerOperatingMode,
      boilerStopped: (nextPct != null && nextPct >= 99.9)
          ? true
          : (state.boilerOperatingMode == 'stopped' ? false : state.boilerStopped),
    );
  }

  void updateRootCauseSummary(String? summary) {
    final trimmed = summary?.trim();
    state = state.copyWith(
      rootCauseSummary: (trimmed == null || trimmed.isEmpty) ? null : trimmed,
    );
  }

  void addEquipmentDefect(IncidentEquipmentDefectDraft defect) {
    state = state.copyWith(
      equipmentDefects: [...state.equipmentDefects, defect],
    );
  }

  void updateEquipmentDefect(int index, IncidentEquipmentDefectDraft defect) {
    if (index < 0 || index >= state.equipmentDefects.length) return;
    final list = List<IncidentEquipmentDefectDraft>.from(state.equipmentDefects);
    list[index] = defect;
    state = state.copyWith(equipmentDefects: list);
  }

  void removeEquipmentDefect(int index) {
    if (index < 0 || index >= state.equipmentDefects.length) return;
    final list = List<IncidentEquipmentDefectDraft>.from(state.equipmentDefects);
    list.removeAt(index);
    state = state.copyWith(equipmentDefects: list);
  }

  void updatePipeSegment(
    int? segmentId, {
    String? localUuid,
    double? defectLatitude,
    double? defectLongitude,
  }) {
    final hasAny = segmentId != null || (localUuid != null && localUuid.isNotEmpty);
    state = state.copyWith(
      pipeSegmentId: segmentId,
      pipeSegmentLocalUuid: localUuid,
      networkNodeId: hasAny ? null : state.networkNodeId,
      networkNodeLocalUuid: hasAny ? null : state.networkNodeLocalUuid,
      defectLatitude: defectLatitude ?? state.defectLatitude,
      defectLongitude: defectLongitude ?? state.defectLongitude,
      downstreamSummary: null,
      downstreamHousesCount: null,
      downstreamResidentsCount: null,
    );
  }

  void updateNetworkNode(
    int? nodeId, {
    String? localUuid,
    double? defectLatitude,
    double? defectLongitude,
  }) {
    final hasAny = nodeId != null || (localUuid != null && localUuid.isNotEmpty);
    state = state.copyWith(
      networkNodeId: nodeId,
      networkNodeLocalUuid: localUuid,
      pipeSegmentId: hasAny ? null : state.pipeSegmentId,
      pipeSegmentLocalUuid: hasAny ? null : state.pipeSegmentLocalUuid,
      defectLatitude: defectLatitude ?? state.defectLatitude,
      defectLongitude: defectLongitude ?? state.defectLongitude,
      downstreamSummary: null,
      downstreamHousesCount: null,
      downstreamResidentsCount: null,
    );
  }

  void applyNetworkPreset({
    int? boilerHouseId,
    int? pipeSegmentId,
    String? pipeSegmentLocalUuid,
    int? networkNodeId,
    String? networkNodeLocalUuid,
    double? defectLatitude,
    double? defectLongitude,
    Set<int>? affectedHouseIds,
    String? downstreamSummary,
    int? downstreamHousesCount,
    int? downstreamResidentsCount,
  }) {
    state = state.copyWith(
      boilerHouseId: boilerHouseId ?? state.boilerHouseId,
      pipeSegmentId: pipeSegmentId ?? state.pipeSegmentId,
      pipeSegmentLocalUuid: pipeSegmentLocalUuid ?? state.pipeSegmentLocalUuid,
      networkNodeId: networkNodeId ?? state.networkNodeId,
      networkNodeLocalUuid: networkNodeLocalUuid ?? state.networkNodeLocalUuid,
      defectLatitude: defectLatitude ?? state.defectLatitude,
      defectLongitude: defectLongitude ?? state.defectLongitude,
      affectedHouseIds: affectedHouseIds ?? state.affectedHouseIds,
      downstreamSummary: downstreamSummary ?? state.downstreamSummary,
      downstreamHousesCount: downstreamHousesCount ?? state.downstreamHousesCount,
      downstreamResidentsCount: downstreamResidentsCount ?? state.downstreamResidentsCount,
    );
  }

  /// Подбирает дома вниз по потоку от выбранного участка трубы или узла ТК.
  /// Онлайн: `GET /api/v1/heating-network/downstream-impact`;
  /// Офлайн / при обрыве связи: мгновенный локальный BFS `findDownstreamImpactLocal`.
  Future<DownstreamImpactModel?> pickDownstreamAffectedHouses({
    required List<NetworkNodeModel> localNodes,
    required List<PipeSegmentModel> localSegments,
    required List<SavedLocationResponse> localLocations,
    String? pipeSegmentLocalUuid,
    String? networkNodeLocalUuid,
    bool respectClosedValves = true,
    PipeContour? contour,
  }) async {
    final segId = state.pipeSegmentId;
    final nodeId = state.networkNodeId;
    final segUuid = pipeSegmentLocalUuid ?? state.pipeSegmentLocalUuid;
    final nodeUuid = networkNodeLocalUuid ?? state.networkNodeLocalUuid;
    if (segId == null && nodeId == null && segUuid == null && nodeUuid == null) {
      return null;
    }

    // Определяем контур расчёта: явный → по тумблерам услуг → по типу сегмента (если ГВС-only)
    PipeContour? effectiveContour = contour;
    if (effectiveContour == null) {
      if (state.stopHotWater && !state.stopHeating) {
        effectiveContour = PipeContour.dhw;
      } else if (state.stopHeating && !state.stopHotWater) {
        effectiveContour = PipeContour.heating;
      } else {
        for (final s in localSegments) {
          if ((segUuid != null && s.localUuid == segUuid) ||
              (segId != null && s.backendId == segId)) {
            if (s.contour == PipeContour.dhw) {
              effectiveContour = PipeContour.dhw;
            }
            break;
          }
        }
      }
    }

    state = state.copyWith(isComputingDownstream: true);
    try {
      DownstreamImpactModel? impact;
      final isOffline = ref.read(isOfflineProvider);

      if (!isOffline &&
          ((segId != null && segId > 0) || (nodeId != null && nodeId > 0))) {
        try {
          impact = await ref.read(heatingNetworkServiceProvider).getDownstreamImpact(
                pipeSegmentId: segId != null && segId > 0 ? segId : null,
                networkNodeId: nodeId != null && nodeId > 0 ? nodeId : null,
                respectClosedValves: respectClosedValves,
                contour: effectiveContour,
              );
        } catch (e) {
          logDebug('⚠️ [IncidentForm] downstream-impact online failed, fallback to local BFS: $e');
        }
      }

      if (impact == null) {
        final localRes = findDownstreamImpactLocal(
          nodes: localNodes,
          segments: localSegments,
          locations: localLocations,
          pipeSegmentId: segId,
          pipeSegmentLocalUuid: segUuid,
          networkNodeId: nodeId,
          networkNodeLocalUuid: nodeUuid,
          respectClosedValves: respectClosedValves,
          contour: effectiveContour,
        );
        final locById = {for (final l in localLocations) l.id: l};
        // Вводы остаются в графе даже после снятия дома с баланса. В форму
        // инцидента на теплосети включаем только активные дома из списка карты.
        final isRsoOnly = ref.read(currentOrganizationFunctionProvider).isRsoOnly;
        final activeIds = localRes.houseIds.where((id) {
          final house = locById[id];
          if (house == null || house.isOffBalanceFor(isRsoOnly: isRsoOnly)) return false;
          // Дом на балансе УК может уже не получать тепло от котельной.
          return state.boilerHouseId == null || (house.boilerHouseId ?? 0) > 0;
        }).toList();
        int residents = 0;
        for (final id in activeIds) {
          residents += locById[id]?.residentsCount ?? 0;
        }
        impact = DownstreamImpactModel(
          hasSource: localRes.hasSource,
          sourceBoilerHouseId: state.boilerHouseId,
          pipeSegmentId: segId,
          networkNodeId: nodeId,
          contour: effectiveContour,
          affectedHouseIds: activeIds,
          totalResidents: residents,
        );
      }

      final housesCount = impact.affectedHouseIds.length;
      final residentsCount = impact.totalResidents;
      final noSourceNote = impact.hasSource
          ? ''
          : ' (в ветке нет привязанной котельной — резервный обход)';
      final contourNote = switch (effectiveContour) {
        PipeContour.dhw => ' · контур ГВС (отопление не отключается)',
        PipeContour.heating => ' · контур отопления',
        _ => '',
      };
      final summary = housesCount > 0
          ? 'По графу теплотрассы ниже участка затронуто: $housesCount ${_pluralHouses(housesCount)}'
              '${residentsCount > 0 ? ' ($residentsCount чел.)' : ''}$contourNote$noSourceNote'
          : 'По графу теплотрассы отключённых домов нет (резервное питание / кольцо или нет подключённых домов)$contourNote$noSourceNote';

      state = state.copyWith(
        isComputingDownstream: false,
        boilerHouseId: state.boilerHouseId ?? impact.sourceBoilerHouseId,
        affectedHouseIds: impact.affectedHouseIds.isNotEmpty
            ? impact.affectedHouseIds.toSet()
            : state.affectedHouseIds,
        downstreamSummary: summary,
        downstreamHousesCount: housesCount,
        downstreamResidentsCount: residentsCount,
      );
      return impact;
    } catch (e) {
      state = state.copyWith(isComputingDownstream: false);
      return null;
    }
  }

  static String _pluralHouses(int n) {
    final mod100 = n % 100;
    final mod10 = n % 10;
    if (mod100 >= 11 && mod100 <= 14) return 'домов';
    if (mod10 == 1) return 'дом';
    if (mod10 >= 2 && mod10 <= 4) return 'дома';
    return 'домов';
  }
  void updateCreatedAt(DateTime time) => state = state.copyWith(createdAt: time);
  void updateResolvedAt(DateTime? time) => state = state.copyWith(resolvedAt: time);
  void updateStartedAt(DateTime time, {bool fromServer = false}) {
    if (fromServer) _savedStart = time;
    state = state.copyWith(startedAt: time);
  }
  void updateFinishedAt(DateTime? time, {bool fromServer = false}) {
    if (fromServer) _savedFinish = time;
    // Убрали время завершения → авто-завершению нечего ждать. Тумблер в UI
    // при этом скрывается, поэтому включённым он оставался невидимо: форма
    // отправляла autoResolveOnFinish=true для бессрочного инцидента.
    state = state.copyWith(
      finishedAt: time,
      autoResolveOnFinish: time == null ? false : state.autoResolveOnFinish,
    );
  }
  void updateAutoResolveOnFinish(bool value) => state = state.copyWith(autoResolveOnFinish: value);
  void updateAssignedTo(int? userId) {
    // Назначение ответственного НЕ меняет аудиторию уведомления.
    //
    // Раньше выбор ответственного молча переписывал notificationConfig на
    // userBased=[он один]. Пользователь выставлял «Всем пользователям»,
    // затем назначал ответственного — и рассылка превращалась в адресную
    // одному человеку, причём выпадающий список продолжал показывать
    // «Выбранным пользователям» только после возврата на поле.
    //
    // Ответственный и так получает push гарантированно: push_service
    // добавляет assignee в получатели для любого типа рассылки
    // (см. «Mandatory Inclusion (Assignee)»), так что терять аудиторию
    // не нужно ни для доставки, ни для чего-либо ещё.
    state = state.copyWith(assignedTo: userId);
  }
  void updateNotificationConfig(NotificationConfig? config) => state = state.copyWith(notificationConfig: config);
  
  void updateNotificationRoles(List<String> roleIds) {
    final current = state.notificationConfig ?? NotificationConfig(type: AudienceType.roleBased);
    state = state.copyWith(notificationConfig: NotificationConfig(
      type: current.type,
      userIds: current.userIds,
      roleIds: roleIds,
    ));
  }
  
  void setError(String message) {
    state = state.copyWith(errorMessage: message);
  }

  void toggleHouse(int houseId) {
    final newSet = Set<int>.from(state.affectedHouseIds);
    if (newSet.contains(houseId)) {
      newSet.remove(houseId);
    } else {
      newSet.add(houseId);
    }
    state = state.copyWith(affectedHouseIds: newSet);
  }

  void toggleAllHouses(List<int> allHouseIds) {
    final newSet = Set<int>.from(state.affectedHouseIds);
    final allIncluded = allHouseIds.every((id) => newSet.contains(id));
    
    if (allIncluded) {
      // If all are selected, deselect all
      newSet.removeAll(allHouseIds);
    } else {
      // Otherwise select all
      newSet.addAll(allHouseIds);
    }
    state = state.copyWith(affectedHouseIds: newSet);
  }

  /// Переключает состояние котла (работает / не работает).
  ///
  /// [totalBoilers] — общее кол-во котлов котельной. Все котлы нерабочие
  /// → подача прекращена полностью (это следствие, а не отдельный ввод).
  void toggleBoiler(int boilerNumber, {int totalBoilers = 0}) {
    final newSet = Set<int>.from(state.inactiveBoilers);
    if (newSet.contains(boilerNumber)) {
      newSet.remove(boilerNumber);
    } else {
      newSet.add(boilerNumber);
    }

    final allInactive = totalBoilers > 0 && newSet.length >= totalBoilers;
    final bool newSupplyFullyStopped;
    bool nextStopHotWater = state.stopHotWater;
    bool nextStopHeating = state.stopHeating;

    if (allInactive) {
      if (!state.supplyFullyStopped) {
        _hotWaterBeforeFullStop = state.stopHotWater;
        _heatingBeforeFullStop = state.stopHeating;
      }
      newSupplyFullyStopped = true;
      nextStopHotWater = true;
      nextStopHeating = true;
    } else if (state.supplyFullyStoppedIsDerived) {
      newSupplyFullyStopped = false;
      nextStopHotWater = _hotWaterBeforeFullStop ?? false;
      nextStopHeating = _heatingBeforeFullStop ?? false;
      if (nextStopHotWater && nextStopHeating) {
        nextStopHotWater = false;
        nextStopHeating = false;
      }
      _hotWaterBeforeFullStop = null;
      _heatingBeforeFullStop = null;
    } else {
      newSupplyFullyStopped = state.supplyFullyStopped;
    }

    state = state.copyWith(
      inactiveBoilers: newSet,
      stopHotWater: nextStopHotWater,
      stopHeating: nextStopHeating,
      supplyFullyStopped: newSupplyFullyStopped,
      supplyFullyStoppedIsDerived: allInactive,
    );
  }

  /// Ручное переключение «подача теплоносителя прекращена полностью».
  ///
  /// - Включение (`true`): автоматически останавливает ГВС и отопление
  ///   (физически без теплоносителя услуги не поступают), НЕ трогая котлы.
  /// - Выключение (`false`): запрещено, пока все котлы отмечены нерабочими;
  ///   при снятии восстанавливает прежние флаги ГВС/отопления (или включает
  ///   обе услуги в подачу, если до этого обе были остановлены).
  void updateSupplyFullyStopped(bool value, {int totalBoilers = 0}) {
    final allInactive =
        totalBoilers > 0 && state.inactiveBoilers.length >= totalBoilers;
    if (!value && allInactive) return;

    if (value) {
      if (!state.supplyFullyStopped) {
        _hotWaterBeforeFullStop = state.stopHotWater;
        _heatingBeforeFullStop = state.stopHeating;
      }
      state = state.copyWith(
        supplyFullyStopped: true,
        supplyFullyStoppedIsDerived: false,
        stopHotWater: true,
        stopHeating: true,
      );
    } else {
      bool nextHotWater = _hotWaterBeforeFullStop ?? false;
      bool nextHeating = _heatingBeforeFullStop ?? false;
      if (nextHotWater && nextHeating) {
        nextHotWater = false;
        nextHeating = false;
      }
      _hotWaterBeforeFullStop = null;
      _heatingBeforeFullStop = null;
      state = state.copyWith(
        supplyFullyStopped: false,
        supplyFullyStoppedIsDerived: allInactive,
        stopHotWater: nextHotWater,
        stopHeating: nextHeating,
      );
    }
  }

  /// Добавить локальный путь к фото (до сохранения инцидента)
  void addPhoto(String path) {
    state = state.copyWith(pendingPhotoPaths: [...state.pendingPhotoPaths, path]);
  }

  /// Добавить фото в байтах (для Web — до сохранения инцидента)
  void addPhotoBytes(Uint8List bytes, {String name = 'photo.jpg'}) {
    final key = 'web-photo://${_uuid.v4()}';
    _webPendingPhotos[key] = (bytes: bytes, name: name);
    state = state.copyWith(pendingPhotoPaths: [...state.pendingPhotoPaths, key]);
  }

  /// Получить байты pending-фото для превью на Web (null для IO-путей)
  Uint8List? pendingPhotoBytes(String key) => _webPendingPhotos[key]?.bytes;

  /// Удалить фото из списка pending по индексу
  void removePhoto(int index) {
    final newList = List<String>.from(state.pendingPhotoPaths);
    if (index >= 0 && index < newList.length) {
      final removed = newList.removeAt(index);
      _webPendingPhotos.remove(removed);
      state = state.copyWith(pendingPhotoPaths: newList);
    }
  }

  Future<bool> save({
    String? ifUnmodifiedSince,
    bool Function(Object error)? onConflict,
  }) async {
    debugPrint('🔘 [save] ENTER id=${state.id} boilerHouseId=${state.boilerHouseId} title="${state.title}" '
        'affectedHouses=${state.affectedHouseIds.length} supplyFullyStopped=${state.supplyFullyStopped} '
        'inactiveBoilers=${state.inactiveBoilers}');
    if (state.title.trim().isEmpty) {
      debugPrint('🔘 [save] FAIL: title is empty');
      state = state.copyWith(errorMessage: 'Укажите тип или название инцидента');
      return false;
    }

    // Инцидент БЕЗ остановки услуг — нормальный случай, а не ошибка.
    // Для инцидентов УК (без котельной) дома тоже можно не выбирать или
    // выбрать произвольно из списка домов.
    if (state.boilerHouseId != null && state.affectedHouseIds.isEmpty) {
      debugPrint('🔘 [save] FAIL: affectedHouseIds empty for boiler house incident');
      state = state.copyWith(errorMessage: 'Выберите затронутые дома');
      return false;
    }

    // Завершение раньше начала: сервер такое принимает, а инцидент сразу
    // становится просроченным и (при авто-завершении) закрывается в тот же
    // момент, в который создан. Для пользователя это выглядит как «инцидент
    // исчез сразу после сохранения».
    final effectiveStart = state.startedAt ?? state.createdAt;
    if (state.finishedAt != null && !state.finishedAt!.isAfter(effectiveStart)) {
      debugPrint('🔘 [save] FAIL: finishedAt=${state.finishedAt} <= start=$effectiveStart');
      state = state.copyWith(
        errorMessage: 'Время завершения должно быть позже времени начала',
      );
      return false;
    }

    // Offline permission check
    final canWrite = ref.read(writeAccessProvider);
    if (!canWrite) {
      debugPrint('🔘 [save] FAIL: canWrite=false (offline, no permission)');
      state = state.copyWith(errorMessage: offlineNotPermittedMessage);
      return false;
    }

    debugPrint('🔘 [save] All checks passed, proceeding to network request...');
    state = state.copyWith(isSaving: true);
    try {
      final service = ref.read(incidentServiceProvider);
      final syncRepo = ref.read(syncRepositoryProvider);
      WriteOutcome outcome;
      final hasBoilerHouse = state.boilerHouseId != null;
      if (state.id != null) {
        final orig = initialIncident;
        final gis = orig?.isGisAppeal == true;
        final segEmpty = !hasBoilerHouse ||
            (state.pipeSegmentId == null &&
                (state.pipeSegmentLocalUuid == null ||
                    state.pipeSegmentLocalUuid!.isEmpty));
        final nodeEmpty = !hasBoilerHouse ||
            (state.networkNodeId == null &&
                (state.networkNodeLocalUuid == null ||
                    state.networkNodeLocalUuid!.isEmpty));
        final unitEmpty = !hasBoilerHouse ||
            (state.equipmentUnitId == null &&
                (state.equipmentUnitLocalUuid == null ||
                    state.equipmentUnitLocalUuid!.isEmpty));
        final lossEmpty = !hasBoilerHouse ||
            (state.powerLossPercent == null &&
                state.powerLossMw == null &&
                state.powerLossGcalH == null);
        final modeEmpty = !hasBoilerHouse || state.boilerOperatingMode == null;
        final causeEmpty =
            state.rootCauseSummary == null || state.rootCauseSummary!.trim().isEmpty;
        final tempCleared = !hasBoilerHouse || !state.isTemporaryRepair;

        final update = IncidentUpdate(
          id: state.id,
          boilerHouseId: state.boilerHouseId,
          clearBoilerHouse: !hasBoilerHouse,
          clearPipeSegment: segEmpty && (!hasBoilerHouse || orig?.pipeSegmentId != null),
          clearNetworkNode: nodeEmpty && (!hasBoilerHouse || orig?.networkNodeId != null),
          clearEquipmentUnit: unitEmpty && (!hasBoilerHouse || orig?.equipmentUnitId != null),
          clearPowerLoss: lossEmpty &&
              (!hasBoilerHouse ||
                  orig?.powerLossPercent != null ||
                  orig?.powerLossMw != null ||
                  orig?.powerLossGcalH != null),
          clearBoilerOperatingMode:
              modeEmpty && (!hasBoilerHouse || orig?.boilerOperatingMode != null),
          clearRootCauseSummary:
              causeEmpty && (orig?.rootCauseSummary?.trim().isNotEmpty == true),
          clearTemporaryRepair:
              tempCleared && (!hasBoilerHouse || orig?.isTemporaryRepair == true),
          title: state.title,
          description: state.description,
          status: state.status,
          severity: state.severity == _savedSeverity ? null : state.severity,
          resourceHotWaterStopped: state.stopHotWater ? 1 : 0,
          resourceHeatingStopped: state.stopHeating ? 1 : 0,
          affectedHouseIds: state.affectedHouseIds.toList(),
          affectedHouseDetails: state.affectedHouseIds.map((id) => AffectedHouseCreate(savedLocationId: id)).toList(),
          assignedTo: state.assignedTo,
          notificationConfig: state.notificationConfig,
          createdAt: gis ? null : state.createdAt.toUtc().toIso8601String(),
          resolvedAt: state.resolvedAt?.toUtc().toIso8601String(),
          startedAt: gis ? null : _changedTime(state.startedAt, _savedStart),
          finishedAt: gis ? null : _changedTime(state.finishedAt, _savedFinish),
          autoResolveOnFinish: gis ? null : state.autoResolveOnFinish,
          inactiveBoilerNumbers: hasBoilerHouse ? state.inactiveBoilers.toList() : const [],
          supplyFullyStopped: hasBoilerHouse ? state.supplyFullyStopped : false,
          pipeSegmentId: hasBoilerHouse ? state.pipeSegmentId : null,
          networkNodeId: hasBoilerHouse ? state.networkNodeId : null,
          pipeSegmentLocalUuid: hasBoilerHouse ? state.pipeSegmentLocalUuid : null,
          networkNodeLocalUuid: hasBoilerHouse ? state.networkNodeLocalUuid : null,
          defectLatitude: hasBoilerHouse ? state.defectLatitude : null,
          defectLongitude: hasBoilerHouse ? state.defectLongitude : null,
          isTemporaryRepair: hasBoilerHouse ? state.isTemporaryRepair : false,
          temporaryRepairType: hasBoilerHouse && state.isTemporaryRepair
              ? (state.temporaryRepairType ?? TemporaryRepairType.clamp.wire)
              : null,
          temporaryRepairResolvedAt: hasBoilerHouse ? state.temporaryRepairResolvedAt : null,
          equipmentUnitId: hasBoilerHouse ? state.equipmentUnitId : null,
          equipmentUnitLocalUuid: hasBoilerHouse ? state.equipmentUnitLocalUuid : null,
          boilerStopped: hasBoilerHouse ? state.boilerStopped : false,
          powerLossPercent: hasBoilerHouse ? state.powerLossPercent : null,
          powerLossMw: hasBoilerHouse ? state.powerLossMw : null,
          powerLossGcalH: hasBoilerHouse ? state.powerLossGcalH : null,
          boilerOperatingMode: hasBoilerHouse ? state.boilerOperatingMode : null,
          rootCauseSummary: state.rootCauseSummary,
          equipmentUnitImpacts: hasBoilerHouse ? state.unitImpacts : const [],
          equipmentDefects: hasBoilerHouse ? state.equipmentDefects : const [],
        );

        // OFFLINE: без сети (или связь пропала в момент сохранения) правка
        // ложится в очередь и сразу видна в локальной БД.
        outcome = await offlineAwareWrite(
          isOffline: ref.read(isOfflineProvider),
          canEditOffline: ref.read(canEditOfflineProvider),
          online: () => service.updateIncident(
            state.id!,
            update,
            ifUnmodifiedSince: ifUnmodifiedSince,
          ),
          offline: () => syncRepo.updateIncidentOffline(update),
        );
      } else {
        final create = IncidentCreate(
          boilerHouseId: state.boilerHouseId,
          title: state.title,
          description: state.description,
          status: state.status,
          severity: state.severity,
          resourceHotWaterStopped: state.stopHotWater ? 1 : 0,
          resourceHeatingStopped: state.stopHeating ? 1 : 0,
          affectedHouseIds: state.affectedHouseIds.toList(),
          affectedHouseDetails: state.affectedHouseIds.map((id) => AffectedHouseCreate(savedLocationId: id)).toList(),
          assignedTo: state.assignedTo,
          notificationConfig: state.notificationConfig,
          createdAt: state.createdAt.toUtc().toIso8601String(),
          startedAt: (state.startedAt ?? state.createdAt).toUtc().toIso8601String(),
          finishedAt: state.finishedAt?.toUtc().toIso8601String(),
          autoResolveOnFinish: state.autoResolveOnFinish,
          inactiveBoilerNumbers: hasBoilerHouse && state.inactiveBoilers.isNotEmpty
              ? state.inactiveBoilers.toList()
              : null,
          supplyFullyStopped: hasBoilerHouse ? state.supplyFullyStopped : false,
          pipeSegmentId: hasBoilerHouse ? state.pipeSegmentId : null,
          networkNodeId: hasBoilerHouse ? state.networkNodeId : null,
          pipeSegmentLocalUuid: hasBoilerHouse ? state.pipeSegmentLocalUuid : null,
          networkNodeLocalUuid: hasBoilerHouse ? state.networkNodeLocalUuid : null,
          defectLatitude: hasBoilerHouse ? state.defectLatitude : null,
          defectLongitude: hasBoilerHouse ? state.defectLongitude : null,
          isTemporaryRepair: hasBoilerHouse ? state.isTemporaryRepair : false,
          temporaryRepairType: hasBoilerHouse && state.isTemporaryRepair
              ? (state.temporaryRepairType ?? TemporaryRepairType.clamp.wire)
              : null,
          temporaryRepairResolvedAt: hasBoilerHouse ? state.temporaryRepairResolvedAt : null,
          equipmentUnitId: hasBoilerHouse ? state.equipmentUnitId : null,
          equipmentUnitLocalUuid: hasBoilerHouse ? state.equipmentUnitLocalUuid : null,
          boilerStopped: hasBoilerHouse ? state.boilerStopped : false,
          powerLossPercent: hasBoilerHouse ? state.powerLossPercent : null,
          powerLossMw: hasBoilerHouse ? state.powerLossMw : null,
          powerLossGcalH: hasBoilerHouse ? state.powerLossGcalH : null,
          boilerOperatingMode: hasBoilerHouse ? state.boilerOperatingMode : null,
          rootCauseSummary: state.rootCauseSummary,
          equipmentUnitImpacts: hasBoilerHouse && state.unitImpacts.isNotEmpty
              ? state.unitImpacts
              : null,
          equipmentDefects: hasBoilerHouse && state.equipmentDefects.isNotEmpty
              ? state.equipmentDefects
              : null,
        );

        IncidentResponse? createdIncident;
        int? offlineId;
        outcome = await offlineAwareWrite(
          isOffline: ref.read(isOfflineProvider),
          canEditOffline: ref.read(canEditOfflineProvider),
          online: () async => createdIncident = await service.createIncident(create),
          offline: () async => offlineId = await syncRepo.saveIncidentOffline(create: create),
        );

        // Загружаем pending фото после успешного создания инцидента
        if (state.pendingPhotoPaths.isNotEmpty) {
          for (final photoPath in state.pendingPhotoPaths) {
            try {
              final webPhoto = _webPendingPhotos[photoPath];
              final parent = createdIncident?.id ?? offlineId!;
              final key = _uuid.v4();
              if (createdIncident != null) {
                try {
                  if (webPhoto != null) {
                    await service.uploadIncidentPhotoBytes(
                      parent, webPhoto.bytes, filename: webPhoto.name, idempotencyKey: key,
                    );
                  } else {
                    await service.uploadIncidentPhoto(parent, photoPath, idempotencyKey: key);
                  }
                  continue;
                } catch (error) {
                  if (!isNetworkError(error) || !ref.read(canEditOfflineProvider)) rethrow;
                }
              }
              if (!ref.read(canEditOfflineProvider) ||
                  !ref.read(permissionStateProvider).hasPermission(PermissionKey.photoCreate)) {
                throw const OfflineWriteNotPermitted();
              }
              if (webPhoto != null) {
                await syncRepo.savePhotoBytesOffline(
                  incidentId: parent, bytes: webPhoto.bytes, name: webPhoto.name,
                  idempotencyKey: key,
                );
              } else {
                await syncRepo.savePhotoOffline(
                  incidentId: parent, sourcePath: photoPath,
                  idempotencyKey: key,
                );
              }
              outcome = WriteOutcome.queued;
            } catch (e) {
              debugPrint('⚠️ [IncidentFormController] Failed to upload photo $photoPath: $e');
              showGlobalSnack('Инцидент сохранён. Одно из фото не удалось добавить.',
                  color: Colors.red);
            }
          }
        }
      }
      if (outcome == WriteOutcome.queued) {
        showGlobalSnack(
          ref.read(isOfflineProvider) ? offlineSavedMessage : offlineLostMessage,
          color: Colors.orange,
        );
      } else if (outcome == WriteOutcome.sent) {
        // Синхронизируем Цифровой двойник, обзорную телеметрию и верификацию после создания/редактирования
        try {
          ref.read(telemetryOverviewProvider.notifier).refresh();
        } catch (_) {}
        try {
          ref.read(incidentVerificationsSummaryProvider.notifier).refresh();
        } catch (_) {}
        final touchedBhIds = <int>{
          if (state.boilerHouseId != null && state.boilerHouseId! > 0)
            state.boilerHouseId!,
          if (initialIncident?.boilerHouseId != null &&
              initialIncident!.boilerHouseId! > 0)
            initialIncident!.boilerHouseId!,
        };
        for (final bhId in touchedBhIds) {
          try {
            ref.invalidate(boilerDigitalTwinProvider(bhId));
          } catch (_) {}
        }
      }
      _webPendingPhotos.clear();
      state = state.copyWith(isSaving: false, pendingPhotoPaths: []);
      return true;
    } on OfflineWriteNotPermitted {
      state = state.copyWith(isSaving: false, errorMessage: offlineNotPermittedMessage);
      return false;
    } on DioException catch (e) {
      if (onConflict != null && onConflict(e)) {
        state = state.copyWith(isSaving: false, errorMessage: null);
        return false;
      }
      final statusCode = e.response?.statusCode;
      final detail = e.response?.data;
      logDebug('❌ [IncidentFormController] DioException: $statusCode, data: $detail');
      state = state.copyWith(isSaving: false, errorMessage: 'Ошибка $statusCode: $detail');
      return false;
    } catch (e) {
      state = state.copyWith(isSaving: false, errorMessage: 'Ошибка сохранения: $e');
      return false;
    }
  }

  // Удалён _saveAutoResolveLocally: он нигде не вызывался, а autoResolveOnFinish
  // и так уходит на сервер в IncidentCreate/IncidentUpdate выше, локальная копия
  // в Drift обновляется при следующей синхронизации.
  // syncRepo.updateAutoResolveOnFinish остаётся доступен, если понадобится
  // оптимистичное локальное обновление.
}
