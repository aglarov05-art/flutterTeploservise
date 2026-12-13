/// Единая инженерная логика оценки отключённых ресурсов (ГВС / Отопление)
/// и пострадавших жильцов по активным инцидентам.
///
/// Гарантирует согласованность между:
/// - мини-карточкой дома на карте (`MapScreen._buildHouseCallout`),
/// - метриками котельной (`BoilerHouseMetrics`),
/// - карточкой инцидента в журнале (`IncidentListScreen` / `IncidentCard`),
/// - шапкой просмотра инцидента (`IncidentHeaderCard`).
///
/// Инженерные инварианты:
/// - Если `supplyFullyStopped == true` → остановлены И отопление, И ГВС.
/// - Если тепло и ГВС подаются (`!heatingStopped && !hotWaterStopped`),
///   количество жильцов «без тепла / без ГВС / без услуг» ВСЕГДА равно `0`,
///   даже если по дому открыт активный инцидент (напр. временный хомут, утечка, жалоба).
/// - По котельной каждый дом учитывается максимум 1 раз (без двойного подсчёта
///   при нескольких одновременных инцидентах на одном доме).
library;

import '../models/heating_network_models.dart';
import '../models/incident_models.dart';

/// Фактически остановлено ли ГВС в рамках данного инцидента.
bool isIncidentHotWaterStopped(IncidentResponse inc) =>
    inc.resourceHotWaterStopped == 1 || inc.supplyFullyStopped == true;

/// Фактически остановлено ли отопление в рамках данного инцидента.
bool isIncidentHeatingStopped(IncidentResponse inc) =>
    inc.resourceHeatingStopped == 1 || inc.supplyFullyStopped == true;

/// Сводка по отключению ресурсов для одного инцидента.
class IncidentOutageSummary {
  final bool hotWaterStopped;
  final bool heatingStopped;
  final int residentsWithoutServices;
  final String? stoppedServicesText;
  final String? affectedResidentsLabel;
  final String? workingServicesLabel;

  const IncidentOutageSummary({
    required this.hotWaterStopped,
    required this.heatingStopped,
    required this.residentsWithoutServices,
    this.stoppedServicesText,
    this.affectedResidentsLabel,
    this.workingServicesLabel,
  });

  bool get isFullOutage => hotWaterStopped && heatingStopped;
  bool get hasAnyOutage => hotWaterStopped || heatingStopped;

  factory IncidentOutageSummary.fromIncident(
    IncidentResponse inc, {
    required int totalResidentsInAffectedHouses,
  }) {
    final hw = isIncidentHotWaterStopped(inc);
    final heat = isIncidentHeatingStopped(inc);
    final affected = (hw || heat) ? totalResidentsInAffectedHouses : 0;

    final stopped = <String>[
      if (hw) 'ГВС',
      if (heat) 'Отопление',
    ];
    final stoppedText = stopped.isEmpty ? null : stopped.join(', ');

    String? residentsLabel;
    if (affected > 0) {
      if (hw && heat) {
        residentsLabel = 'Без отопления и ГВС: $affected чел.';
      } else if (heat) {
        residentsLabel = 'Без отопления: $affected чел.';
      } else {
        residentsLabel = 'Без ГВС: $affected чел.';
      }
    }

    String? workingLabel;
    if (!hw && !heat) {
      workingLabel = inc.boilerHouseId != null ? 'Отопление и ГВС подаются' : null;
    } else if (!heat && hw) {
      workingLabel = 'Отопление подаётся';
    } else if (heat && !hw) {
      workingLabel = 'ГВС подаётся';
    }

    return IncidentOutageSummary(
      hotWaterStopped: hw,
      heatingStopped: heat,
      residentsWithoutServices: affected,
      stoppedServicesText: stoppedText,
      affectedResidentsLabel: residentsLabel,
      workingServicesLabel: workingLabel,
    );
  }
}

/// Агрегированная сводка по дому (для мини-карточки на карте).
class HouseOutageSummary {
  final int activeIncidentsCount;
  final bool hotWaterStopped;
  final bool heatingStopped;
  final int residentsWithoutHeating;
  final int residentsWithoutHotWater;
  final int residentsAffected;
  final bool hasActiveTemporaryRepair;
  final String? temporaryRepairTitle;

  const HouseOutageSummary({
    required this.activeIncidentsCount,
    required this.hotWaterStopped,
    required this.heatingStopped,
    required this.residentsWithoutHeating,
    required this.residentsWithoutHotWater,
    required this.residentsAffected,
    required this.hasActiveTemporaryRepair,
    this.temporaryRepairTitle,
  });

  bool get isFullOutage => hotWaterStopped && heatingStopped;
  bool get hasAnyOutage => hotWaterStopped || heatingStopped;
  bool get allServicesProvided => !hotWaterStopped && !heatingStopped;

  /// Подпись по жильцам без услуг — строго только при фактическом отключении.
  String? get affectedResidentsLabel {
    if (residentsAffected <= 0 || !hasAnyOutage) return null;
    if (heatingStopped && hotWaterStopped) {
      return 'Без отопления и ГВС: $residentsAffected чел.';
    }
    if (heatingStopped) {
      return 'Без отопления: $residentsAffected чел.';
    }
    return 'Без ГВС: $residentsAffected чел.';
  }

  /// Подпись по работающим услугам (чтобы при частичном отключении или
  /// инциденте без отключения было явно видно, что подача идёт).
  String? get workingServicesLabel {
    if (!heatingStopped && !hotWaterStopped) {
      return 'Отопление и ГВС подаются';
    }
    if (!heatingStopped && hotWaterStopped) {
      return 'Отопление подаётся';
    }
    if (heatingStopped && !hotWaterStopped) {
      return 'ГВС подаётся';
    }
    return null;
  }

  factory HouseOutageSummary.fromActiveIncidents(
    List<IncidentResponse> activeIncidents, {
    required int residentsCount,
  }) {
    var hw = false;
    var heat = false;
    var hasTempRepair = false;
    String? tempTitle;

    for (final inc in activeIncidents) {
      if (isIncidentHotWaterStopped(inc)) hw = true;
      if (isIncidentHeatingStopped(inc)) heat = true;
      if (inc.hasActiveTemporaryRepair) {
        hasTempRepair = true;
        tempTitle ??=
            TemporaryRepairType.fromWire(inc.temporaryRepairType).title;
      }
    }

    final safeResidents = residentsCount > 0 ? residentsCount : 0;
    return HouseOutageSummary(
      activeIncidentsCount: activeIncidents.length,
      hotWaterStopped: hw,
      heatingStopped: heat,
      residentsWithoutHeating: heat ? safeResidents : 0,
      residentsWithoutHotWater: hw ? safeResidents : 0,
      residentsAffected: (hw || heat) ? safeResidents : 0,
      hasActiveTemporaryRepair: hasTempRepair,
      temporaryRepairTitle: tempTitle,
    );
  }
}
