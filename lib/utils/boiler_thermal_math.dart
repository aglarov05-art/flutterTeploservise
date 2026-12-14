/// Точный теплотехнический, гидравлический и электротехнический расчётный движок
/// для экрана «Параметры и тренды» Цифрового двойника котельной.
///
/// Основан на нормативах:
/// - ГОСТ 5542-2014: природный газ, низшая теплота сгорания $Q_н^р = 8\,000\text{ ккал/м}^3 = 0{,}0080\text{ Гкал/м}^3$;
/// - ПП РФ №1034: отпуск тепловой энергии $Q = G \cdot (T_1 - T_2) / 1000\text{ Гкал/ч}$, $1\text{ Гкал/ч} = 1{,}163\text{ МВт}$;
/// - ГОСТ 32144-2013: 3-фазная сеть 0,4 кВ, $f = 50{,}0\text{ Гц}$, $I = P \cdot 1000 / (\sqrt{3} \cdot U \cdot \cos\varphi)$;
/// - Температурные графики РСО `95/70`, `105/70`, `115/70` со срезом ГВС (100% паритет с `temp_curves.py`).
///
/// 100% Web-совместимый, 0 `dart:io`, без синтетической подстановки отсутствующих датчиков.
library;

import 'dart:math' as math;

import '../models/telemetry_models.dart';

/// Прямой тепловой баланс и КПД котельной.
class DirectHeatBalanceResult {
  final double? gasHeatInputGcalH;
  final double? networkThermalOutputGcalH;
  final double? effectiveOutputGcalH;
  final double? effectiveOutputMw;
  final double? directBalanceEfficiencyPct;
  final bool isBalanceAnomaly;
  final double? runningBoilersAvgEfficiencyPct;
  final double? boilerHouseAvgEfficiencyPct;
  final int runningBoilersCount;
  final int totalBoilersCount;

  const DirectHeatBalanceResult({
    this.gasHeatInputGcalH,
    this.networkThermalOutputGcalH,
    this.effectiveOutputGcalH,
    this.effectiveOutputMw,
    this.directBalanceEfficiencyPct,
    this.isBalanceAnomaly = false,
    this.runningBoilersAvgEfficiencyPct,
    this.boilerHouseAvgEfficiencyPct,
    this.runningBoilersCount = 0,
    this.totalBoilersCount = 0,
  });
}

/// Гидравлический баланс расхода (подача = обратка + подпитка) и контроль утечек.
class HydraulicBalanceResult {
  final double? supplyFlowTH;
  final double? returnFlowTH;
  final double? makeupFlowTH;
  final double? imbalanceTH;
  final double maxMakeupFlowTH;
  final bool isLeakExceeded;
  final bool isNearThreshold;
  final bool isMeteringDiscrepancy;
  final double? makeupPressureKgf;
  final double? makeupPumpLoadPct;

  const HydraulicBalanceResult({
    this.supplyFlowTH,
    this.returnFlowTH,
    this.makeupFlowTH,
    this.imbalanceTH,
    required this.maxMakeupFlowTH,
    this.isLeakExceeded = false,
    this.isNearThreshold = false,
    this.isMeteringDiscrepancy = false,
    this.makeupPressureKgf,
    this.makeupPumpLoadPct,
  });

  bool get hasFlowBalance =>
      supplyFlowTH != null && returnFlowTH != null && makeupFlowTH != null;
}

/// Отклонение фактической температуры подачи от утверждённого температурного графика.
class TempCurveDeviationResult {
  final String curveCode;
  final String curveLabel;
  final double? outdoorTempC;
  final double? supplyTempC;
  final double? targetSupplyC;
  final double? targetReturnC;
  final double? deviationC;
  final double warnLimitC;
  final bool isExceedingLimit;

  const TempCurveDeviationResult({
    required this.curveCode,
    required this.curveLabel,
    this.outdoorTempC,
    this.supplyTempC,
    this.targetSupplyC,
    this.targetReturnC,
    this.deviationC,
    required this.warnLimitC,
    this.isExceedingLimit = false,
  });

  bool get hasComparison => supplyTempC != null && targetSupplyC != null && deviationC != null;
}

/// Показатели одного ввода электрощита ГРЩ-0,4 кВ.
class ElectricalInputMetrics {
  final String title;
  final String statusLabel;
  final bool isActiveLoad;
  final bool isFault;
  final double? voltageV;
  final double? currentA;
  final double? powerKw;

  const ElectricalInputMetrics({
    required this.title,
    required this.statusLabel,
    required this.isActiveLoad,
    this.isFault = false,
    this.voltageV,
    this.currentA,
    this.powerKw,
  });
}

/// Полный 3-фазный баланс ГРЩ-0,4 кВ с сохранением $P_1 + P_2 = P_\Sigma$ и $I_1 + I_2 = I_\Sigma$.
class ElectricalBalanceResult {
  final bool hasData;
  final bool avrOnReserve;
  final ElectricalInputMetrics input1;
  final ElectricalInputMetrics input2;
  final double? totalPowerKw;
  final double? totalCurrentA;
  final double? gridVoltageV;
  final double? frequencyHz;
  final double? cosPhi;

  const ElectricalBalanceResult({
    required this.hasData,
    required this.avrOnReserve,
    required this.input1,
    required this.input2,
    this.totalPowerKw,
    this.totalCurrentA,
    this.gridVoltageV,
    this.frequencyHz,
    this.cosPhi,
  });
}

class BoilerThermalMath {
  /// Низшая теплота сгорания природного газа по ГОСТ 5542-2014:
  /// $Q_н^р = 8\,000\text{ ккал/м}^3 = 0{,}0080\text{ Гкал/м}^3$.
  static const double gasLowerHeatingValueGcalPerM3 = 0.0080;

  /// Перевод тепловой мощности: $1\text{ Гкал/ч} = 1{,}163\text{ МВт}$.
  static const double gcalHToMw = 1.163;

  /// $Q = G \cdot c_p \cdot \Delta T$, где $c_p = 1{,}0\text{ ккал/(кг}\cdot^\circ\text{C)} \Rightarrow 0{,}001\text{ Гкал/(т}\cdot^\circ\text{C)}$.
  static const double waterFlowDtToGcalH = 0.001;

  /// $1\text{ кгс/см}^2 \approx 10{,}0\text{ м вод. ст.}$
  static const double metersHeadPerKgfCm2 = 10.0;

  /// Номинальная частота ПЧ насосов и сети (ГОСТ 32144-2013).
  static const double gridFrequencyHz = 50.0;

  /// Типовой коэффициент мощности двигателей котельной с ПЧ.
  static const double defaultCosPhi = 0.92;

  static final double _sqrt3 = math.sqrt(3.0);

  /// Стандартные температурные графики (100% паритет с `app/services/telemetry/temp_curves.py`).
  /// Каждая точка: `(outdoorC, supplyC, returnC)`.
  static const Map<String, List<(double, double, double)>> standardTempCurves = {
    '95_70': [
      (-30.0, 95.0, 70.0),
      (-25.0, 95.0, 70.0),
      (-20.0, 88.0, 65.5),
      (-15.0, 81.0, 61.0),
      (-10.0, 74.0, 56.5),
      (-5.0, 67.5, 52.0),
      (0.0, 62.0, 48.0),
      (5.0, 60.0, 46.5),
      (8.0, 60.0, 46.0),
      (15.0, 60.0, 45.0),
    ],
    '105_70': [
      (-30.0, 105.0, 70.0),
      (-25.0, 105.0, 70.0),
      (-20.0, 96.5, 65.5),
      (-15.0, 88.0, 61.0),
      (-10.0, 79.5, 56.5),
      (-5.0, 71.5, 52.0),
      (0.0, 65.0, 48.5),
      (5.0, 65.0, 48.0),
      (8.0, 65.0, 47.5),
      (15.0, 65.0, 46.5),
    ],
    '115_70': [
      (-30.0, 115.0, 70.0),
      (-25.0, 115.0, 70.0),
      (-20.0, 105.0, 65.5),
      (-15.0, 95.5, 61.0),
      (-10.0, 86.0, 56.5),
      (-5.0, 76.5, 52.0),
      (0.0, 70.0, 49.0),
      (5.0, 70.0, 48.5),
      (8.0, 70.0, 48.0),
      (15.0, 70.0, 47.0),
    ],
  };

  static double _round(double v, int decimals) {
    final factor = math.pow(10, decimals).toDouble();
    final res = (v * factor).round() / factor;
    return res == 0.0 ? 0.0 : res; // убираем -0.0
  }

  /// Нормативные `(targetSupplyC, targetReturnC)` по утверждённому температурному графику.
  static (double?, double?) computeTargetTemperatures(
    double? outdoorTempC, {
    String curveCode = '95_70',
  }) {
    if (outdoorTempC == null || !outdoorTempC.isFinite) return (null, null);
    final points = standardTempCurves[curveCode] ?? standardTempCurves['95_70']!;

    if (outdoorTempC <= points.first.$1) {
      return (_round(points.first.$2, 1), _round(points.first.$3, 1));
    }
    if (outdoorTempC >= points.last.$1) {
      return (_round(points.last.$2, 1), _round(points.last.$3, 1));
    }

    for (int i = 0; i < points.length - 1; i++) {
      final (x0, s0, r0) = points[i];
      final (x1, s1, r1) = points[i + 1];
      if (outdoorTempC >= x0 && outdoorTempC <= x1) {
        if ((x1 - x0).abs() < 1e-9) {
          return (_round(s0, 1), _round(r0, 1));
        }
        final ratio = (outdoorTempC - x0) / (x1 - x0);
        return (
          _round(s0 + ratio * (s1 - s0), 1),
          _round(r0 + ratio * (r1 - r0), 1),
        );
      }
    }
    return (_round(points.last.$2, 1), _round(points.last.$3, 1));
  }

  /// Отклонение фактической температуры подачи от графика.
  static TempCurveDeviationResult computeCurveDeviation({
    required double? supplyTempC,
    required double? outdoorTempC,
    double? supplyTempTargetC,
    double? returnTempTargetC,
    String curveCode = '95_70',
    double warnLimitC = 3.0,
  }) {
    final (calcSupply, calcReturn) = computeTargetTemperatures(
      outdoorTempC,
      curveCode: curveCode,
    );
    final targetS = supplyTempTargetC ?? calcSupply;
    final targetR = returnTempTargetC ?? calcReturn;
    final dev = (supplyTempC != null && targetS != null)
        ? _round(supplyTempC - targetS, 1)
        : null;
    final isExceeding = dev != null && dev.abs() > warnLimitC;

    return TempCurveDeviationResult(
      curveCode: curveCode,
      curveLabel: curveCode.replaceAll('_', '/'),
      outdoorTempC: outdoorTempC,
      supplyTempC: supplyTempC,
      targetSupplyC: targetS,
      targetReturnC: targetR,
      deviationC: dev,
      warnLimitC: warnLimitC,
      isExceedingLimit: isExceeding,
    );
  }

  /// Тепловая мощность сетевого контура по уравнению $Q = G \cdot (T_1 - T_2) / 1000$.
  static double? computeNetworkHeatPowerGcalH({
    required double? supplyFlowTH,
    required double? supplyTempC,
    required double? returnTempC,
  }) {
    if (supplyFlowTH == null || supplyTempC == null || returnTempC == null) {
      return null;
    }
    final dt = supplyTempC - returnTempC;
    if (dt <= 0 || supplyFlowTH < 0) return 0.0;
    return _round(supplyFlowTH * dt * waterFlowDtToGcalH, 2);
  }

  /// Прямой тепловой баланс котельной по газу и котлам.
  static DirectHeatBalanceResult computeDirectBalance({
    double? thermalPowerGcalH,
    double? gasFlowM3H,
    double? supplyFlowTH,
    double? supplyTempC,
    double? returnTempC,
    double? reportedEfficiencyPct,
    List<UnitTelemetryModel> boilers = const [],
  }) {
    final gasHeatGcal = (gasFlowM3H != null && gasFlowM3H >= 0)
        ? _round(gasFlowM3H * gasLowerHeatingValueGcalPerM3, 2)
        : null;

    final networkHeatGcal = computeNetworkHeatPowerGcalH(
      supplyFlowTH: supplyFlowTH,
      supplyTempC: supplyTempC,
      returnTempC: returnTempC,
    );

    final runningBoilers = boilers
        .where((b) => b.kind == 'boiler' && b.isRunning && (b.flameOn ?? true))
        .toList();

    double? boilersSumGcal;
    if (boilers.isNotEmpty) {
      final powers = boilers
          .where((b) => b.powerGcalH != null)
          .map((b) => b.powerGcalH!)
          .toList();
      if (powers.isNotEmpty) {
        boilersSumGcal = _round(powers.fold<double>(0.0, (a, b) => a + b), 2);
      }
    }

    final effectiveGcal = thermalPowerGcalH ?? networkHeatGcal ?? boilersSumGcal;
    final effectiveMw = effectiveGcal != null ? _round(effectiveGcal * gcalHToMw, 2) : null;

    double? directEff;
    bool isAnomaly = false;
    if (gasHeatGcal != null && gasHeatGcal > 0.001 && effectiveGcal != null && effectiveGcal >= 0) {
      directEff = _round((effectiveGcal / gasHeatGcal) * 100.0, 1);
      if (directEff > 100.0) {
        isAnomaly = true;
      }
    } else if (gasFlowM3H != null && gasFlowM3H == 0.0 && effectiveGcal != null && effectiveGcal == 0.0) {
      directEff = 0.0;
    }

    // Средневзвешенный КПД работающих котлов (по мощности; если мощностей нет — арифметическое)
    double? runningAvgEff;
    if (runningBoilers.isNotEmpty) {
      final withEff = runningBoilers.where((b) => b.efficiencyPct != null).toList();
      if (withEff.isNotEmpty) {
        final weightedPowerSum = withEff.fold<double>(
          0.0,
          (sum, b) => sum + ((b.powerGcalH ?? 0.0) > 0 ? b.powerGcalH! : 0.0),
        );
        if (weightedPowerSum > 0.001) {
          final numerator = withEff.fold<double>(
            0.0,
            (sum, b) => sum + ((b.powerGcalH ?? 0.0) * b.efficiencyPct!),
          );
          runningAvgEff = _round(numerator / weightedPowerSum, 1);
        } else {
          final avg = withEff.fold<double>(0.0, (s, b) => s + b.efficiencyPct!) / withEff.length;
          runningAvgEff = _round(avg, 1);
        }
      }
    }

    // Средний КПД котельной (включая остановленные аварийные котлы с 0%, но не резервные)
    double? houseAvgEff = reportedEfficiencyPct;
    if (houseAvgEff == null && boilers.isNotEmpty) {
      final activeOrFault = boilers
          .where(
            (b) =>
                (b.state == 'running' || b.state == 'stopped_fault') &&
                b.efficiencyPct != null,
          )
          .toList();
      if (activeOrFault.isNotEmpty) {
        final sum = activeOrFault.fold<double>(0.0, (s, b) => s + b.efficiencyPct!);
        houseAvgEff = _round(sum / activeOrFault.length, 1);
      }
    }

    return DirectHeatBalanceResult(
      gasHeatInputGcalH: gasHeatGcal,
      networkThermalOutputGcalH: networkHeatGcal,
      effectiveOutputGcalH: effectiveGcal,
      effectiveOutputMw: effectiveMw,
      directBalanceEfficiencyPct: directEff,
      isBalanceAnomaly: isAnomaly,
      runningBoilersAvgEfficiencyPct: runningAvgEff,
      boilerHouseAvgEfficiencyPct: houseAvgEff,
      runningBoilersCount: runningBoilers.length,
      totalBoilersCount: boilers.length,
    );
  }

  /// Гидравлический баланс расхода $G_{\text{под}} = G_{\text{обр}} + G_{\text{подп}}$ и статус утечек.
  static HydraulicBalanceResult computeHydraulicBalance({
    double? supplyFlowTH,
    double? returnFlowTH,
    double? makeupFlowTH,
    double? makeupPressureKgf,
    double maxMakeupFlowTH = 3.5,
    UnitTelemetryModel? makeupPump,
  }) {
    final effectiveMakeup = makeupFlowTH ??
        (supplyFlowTH != null && returnFlowTH != null
            ? _round(math.max(0.0, supplyFlowTH - returnFlowTH), 2)
            : null);

    double? imbalance;
    if (supplyFlowTH != null && returnFlowTH != null && effectiveMakeup != null) {
      imbalance = _round(supplyFlowTH - (returnFlowTH + effectiveMakeup), 2);
    }

    final isLeak = effectiveMakeup != null && effectiveMakeup > maxMakeupFlowTH;
    final isNear = effectiveMakeup != null &&
        !isLeak &&
        maxMakeupFlowTH > 0 &&
        effectiveMakeup >= maxMakeupFlowTH * 0.85;
    final isDiscrepancy = imbalance != null && imbalance.abs() > 0.5;

    double? makeupPressure = makeupPressureKgf;
    if (makeupPressure == null && makeupPump?.headM != null && makeupPump!.headM! >= 0) {
      makeupPressure = _round(makeupPump.headM! / metersHeadPerKgfCm2, 2);
    }

    double? makeupLoadPct;
    if (makeupPump?.vfdHz != null && makeupPump!.vfdHz! >= 0) {
      makeupLoadPct = _round(
        ((makeupPump.vfdHz! / gridFrequencyHz) * 100.0).clamp(0.0, 100.0),
        0,
      );
    }

    return HydraulicBalanceResult(
      supplyFlowTH: supplyFlowTH,
      returnFlowTH: returnFlowTH,
      makeupFlowTH: effectiveMakeup,
      imbalanceTH: imbalance,
      maxMakeupFlowTH: maxMakeupFlowTH,
      isLeakExceeded: isLeak,
      isNearThreshold: isNear,
      isMeteringDiscrepancy: isDiscrepancy,
      makeupPressureKgf: makeupPressure,
      makeupPumpLoadPct: makeupLoadPct,
    );
  }

  /// 3-фазный электротехнический баланс ГРЩ-0,4 кВ ($I = P \cdot 1000 / (\sqrt{3} \cdot U \cdot \cos\varphi)$).
  ///
  /// Строго сохраняет $P_1 + P_2 = P_\Sigma$ и $I_1 + I_2 = I_\Sigma$.
  /// Если телеметрия электрощита отсутствует — возвращает `hasData = false` (без фейковых чисел).
  static ElectricalBalanceResult computeElectricalBalance({
    double? electricPowerKw,
    double? gridVoltageV,
    bool avrOnReserve = false,
    UnitTelemetryModel? electricalUnit,
    double? cosPhi,
    double? gridFrequencyHz,
    double? input1VoltageV,
    double? input1CurrentA,
    double? input1PowerKw,
    double? input2VoltageV,
    double? input2CurrentA,
    double? input2PowerKw,
  }) {
    final effectiveCosPhi = (cosPhi != null && cosPhi > 0.1 && cosPhi <= 1.0)
        ? cosPhi
        : defaultCosPhi;
    final onReserve = avrOnReserve || electricalUnit?.inputSource == 'reserve_avr';
    final isOff = electricalUnit?.inputSource == 'off';
    final hasPerInputMeters = input1PowerKw != null || input2PowerKw != null ||
        input1CurrentA != null || input2CurrentA != null ||
        input1VoltageV != null || input2VoltageV != null;
    final power = electricPowerKw ?? electricalUnit?.powerKw ??
        (input1PowerKw != null && input2PowerKw != null ? input1PowerKw + input2PowerKw : null);
    final voltage = gridVoltageV ??
        (onReserve ? input2VoltageV : input1VoltageV) ??
        electricalUnit?.voltageV;
    final hasData = isOff || hasPerInputMeters || power != null || voltage != null ||
        cosPhi != null || gridFrequencyHz != null;

    double? totalCurrent;
    if (input1CurrentA != null && input2CurrentA != null) {
      totalCurrent = _round(input1CurrentA + input2CurrentA, 1);
    } else if (power != null && voltage != null && voltage > 50.0) {
      totalCurrent = _round((power * 1000.0) / (_sqrt3 * voltage * effectiveCosPhi), 1);
    } else if (power != null && power == 0.0) {
      totalCurrent = 0.0;
    }

    // При раздельном учёте пропуск канала не равен нулевому показанию.
    ElectricalInputMetrics measuredInput(int number, double? volts, double? amps, double? kw) {
      final active = (kw != null && kw > 0.1) || (amps != null && amps > 0.1);
      final missing = volts == null && amps == null && kw == null;
      return ElectricalInputMetrics(
        title: 'Ввод $number',
        statusLabel: isOff ? 'Обесточен' : missing ? 'Нет данных' : active ? 'В работе' : 'Нет данных о нагрузке',
        isActiveLoad: active && !isOff,
        isFault: isOff || (number == 1 && onReserve && volts != null && volts < 50),
        voltageV: volts,
        currentA: amps,
        powerKw: kw,
      );
    }

    final useMeasurements = hasPerInputMeters || isOff || (power == null && voltage == null);
    final input1 = useMeasurements
        ? measuredInput(1, input1VoltageV, input1CurrentA, input1PowerKw)
        : (onReserve
            ? const ElectricalInputMetrics(
                title: 'Ввод 1',
                statusLabel: 'Отключён (АВР)',
                isActiveLoad: false,
                isFault: true,
                voltageV: 0.0,
                currentA: 0.0,
                powerKw: 0.0,
              )
            : ElectricalInputMetrics(
                title: 'Ввод 1',
                statusLabel: 'Основной · в работе',
                isActiveLoad: true,
                voltageV: voltage,
                currentA: totalCurrent,
                powerKw: power,
              ));

    final input2 = useMeasurements
        ? measuredInput(2, input2VoltageV, input2CurrentA, input2PowerKw)
        : (onReserve
            ? ElectricalInputMetrics(
                title: 'Ввод 2',
                statusLabel: 'Резерв АВР · в работе',
                isActiveLoad: true,
                voltageV: voltage,
                currentA: totalCurrent,
                powerKw: power,
              )
            : ElectricalInputMetrics(
                title: 'Ввод 2',
                statusLabel: 'Резерв АВР (дежурный)',
                isActiveLoad: false,
                voltageV: voltage,
                currentA: 0.0,
                powerKw: 0.0,
              ));

    return ElectricalBalanceResult(
      hasData: hasData,
      avrOnReserve: onReserve && !isOff,
      input1: input1,
      input2: input2,
      totalPowerKw: power,
      totalCurrentA: totalCurrent,
      gridVoltageV: voltage,
      frequencyHz: gridFrequencyHz,
      cosPhi: cosPhi,
    );
  }

  /// Форматирует строку проверки гидравлического баланса как на инженерной панели:
  /// `Баланс: подача 235,4 т/ч = обратка 233,6 т/ч + подпитка 1,8 т/ч (невязка 0,0 т/ч)`.
  static String formatHydraulicBalanceLine(HydraulicBalanceResult h) {
    if (!h.hasFlowBalance) {
      return 'Баланс расхода: ожидаются данные расходомеров подачи и обратки';
    }
    final sup = TelemetryFormat.numRu(h.supplyFlowTH, decimals: 1);
    final ret = TelemetryFormat.numRu(h.returnFlowTH, decimals: 1);
    final mk = TelemetryFormat.numRu(h.makeupFlowTH, decimals: 1);
    final imb = TelemetryFormat.numRu(h.imbalanceTH?.abs() ?? 0.0, decimals: 1);
    final prefix = (h.imbalanceTH ?? 0.0) < -0.05 ? '−' : '';
    final suffix = h.isMeteringDiscrepancy ? ' — проверить расходомеры' : '';
    return 'Баланс: подача $sup т/ч = обратка $ret т/ч + подпитка $mk т/ч (невязка $prefix$imb т/ч$suffix)';
  }

  /// Форматирует строку проверки температурного графика:
  /// `График 95/70: подача 61,0°C при наружной +7,0°C · задание по графику 60,0°C · отклонение +1,0°C`.
  static String formatTempCurveLine(TempCurveDeviationResult c) {
    if (!c.hasComparison) {
      return 'График ${c.curveLabel}: недостаточно данных датчиков температуры подачи / наружного воздуха';
    }
    final sup = '${TelemetryFormat.numRu(c.supplyTempC)}°C';
    final out = c.outdoorTempC != null ? TelemetryFormat.signedTemp(c.outdoorTempC) : '—';
    final tgt = '${TelemetryFormat.numRu(c.targetSupplyC)}°C';
    final dev = TelemetryFormat.signedTemp(c.deviationC);
    final lim = TelemetryFormat.numRu(c.warnLimitC);
    final note = c.isExceedingLimit
        ? ' — отклонение свыше $lim°C, требуется проверка режима'
        : ' (в пределах ±$lim°C)';
    return 'График ${c.curveLabel}: подача $sup при наружной $out · задание по графику $tgt · отклонение $dev$note';
  }

  /// Перевод удельного расхода газа (`м³/Гкал`) в условное топливо (`кг у.т./Гкал`).
  /// Калорийность 1 кг у.т. = 7000 ккал (Приказ Минэнерго №323 / ГОСТ 5542-2014).
  static double gasM3ToKgce(double specificGasM3PerGcal, {double gasLhvKcalM3 = 8000.0}) {
    return _round(specificGasM3PerGcal * (gasLhvKcalM3 / 7000.0), 1);
  }

  /// Интегральный КПД по прямому балансу (`%`) за период: `Q / (V * Qнр/1e6) * 100`.
  static double? computeIntegralEfficiencyPct({
    required double totalHeatGcal,
    required double totalGasM3,
    double gasLhvKcalM3 = 8000.0,
  }) {
    if (totalHeatGcal <= 0 || totalGasM3 <= 0.001 || gasLhvKcalM3 <= 0) return null;
    final lhvGcalM3 = gasLhvKcalM3 / 1000000.0;
    return _round((totalHeatGcal / (totalGasM3 * lhvGcalM3)) * 100.0, 1);
  }

  /// Финансовый эффект (`₽`, `+` перерасход / `−` экономия) относительно нормативов.
  static double computeResourceOverrunRub({
    required double totalHeatGcal,
    required double specificGasM3PerGcal,
    required double normGasM3PerGcal,
    required double gasTariffRubM3,
    required double specificElectricKwhPerGcal,
    required double normElectricKwhPerGcal,
    required double electricTariffRubKwh,
    required double specificWaterM3PerGcal,
    required double normWaterM3PerGcal,
    required double waterTariffRubM3,
  }) {
    final gasOver = totalHeatGcal * (specificGasM3PerGcal - normGasM3PerGcal) * gasTariffRubM3;
    final elOver =
        totalHeatGcal * (specificElectricKwhPerGcal - normElectricKwhPerGcal) * electricTariffRubKwh;
    final waterOver =
        totalHeatGcal * (specificWaterM3PerGcal - normWaterM3PerGcal) * waterTariffRubM3;
    return (gasOver + elOver + waterOver).roundToDouble();
  }
}
