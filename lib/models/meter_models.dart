/// Модели данных модуля приборов учёта (ИПУ / ОДПУ), показаний и обмена с ГИС ЖКХ.
///
/// Все числовые показания, расходы и коэффициенты хранятся как точные строки (`String?`)
/// для совместимости с серверным `Numeric(22, 7)` и клиентским [MeterNumber].
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../utils/meter_number.dart';

// ─────────────────────────── хелперы парсинга ───────────────────────────

int? _asInt(dynamic v) {
  if (v == null) return null;
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse(v.toString());
}

String? _asStr(dynamic v) {
  if (v == null) return null;
  final s = v.toString();
  return s.isEmpty ? null : s;
}

String? _asNumStr(dynamic v) {
  if (v == null) return null;
  final s = v.toString().trim();
  return s.isEmpty ? null : s;
}

bool _asBool(dynamic v, {bool fallback = false}) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) {
    final lower = v.trim().toLowerCase();
    if (lower == 'true' || lower == '1' || lower == 'да') return true;
    if (lower == 'false' || lower == '0' || lower == 'нет') return false;
  }
  return fallback;
}

List<String> _asStringList(dynamic v) {
  if (v is List) {
    return v.map((e) => e.toString()).where((s) => s.isNotEmpty).toList();
  }
  return const [];
}

// ─────────────────────────── UI-справочники и форматирование ───────────────────────────

class MeterUiHelper {
  MeterUiHelper._();

  static const List<String> resourceCodes = [
    'cold_water',
    'hot_water',
    'electricity',
    'gas',
    'heat',
    'wastewater',
  ];

  static const List<String> meterKindCodes = [
    'individual',
    'collective',
    'common_flat',
    'room',
  ];

  static const List<String> archiveReasonCodes = [
    'replacement',
    'malfunction',
    'verification_expired',
    'dismantled',
    'other',
  ];

  static String resourceLabel(String code) => switch (code) {
        'cold_water' => 'Холодная вода',
        'hot_water' => 'Горячая вода',
        'electricity' => 'Электроэнергия',
        'gas' => 'Газ',
        'heat' || 'heating' => 'Тепловая энергия',
        'wastewater' => 'Сточные воды',
        _ => code,
      };

  static String resourceShortLabel(String code) => switch (code) {
        'cold_water' => 'ХВС',
        'hot_water' => 'ГВС',
        'electricity' => 'ЭЭ',
        'gas' => 'Газ',
        'heat' || 'heating' => 'Тепло',
        'wastewater' => 'Стоки',
        _ => code,
      };

  static String defaultUnitLabel(String resource) => switch (resource) {
        'cold_water' || 'hot_water' || 'gas' || 'wastewater' => 'м³',
        'electricity' => 'кВт·ч',
        'heat' || 'heating' => 'Гкал',
        _ => '',
      };

  static String unitLabel(String resource, String? unitCode) => switch (unitCode) {
        '112' => 'л',
        '113' => 'м³',
        '233' => 'Гкал',
        '245' => 'кВт·ч',
        '246' => 'МВт·ч',
        '271' => 'Дж',
        'A056' => 'ГДж',
        'A058' => 'МДж',
        _ => defaultUnitLabel(resource),
      };

  static IconData resourceIcon(String code) => switch (code) {
        'cold_water' => Icons.water_drop_rounded,
        'hot_water' => Icons.hot_tub_rounded,
        'electricity' => Icons.bolt_rounded,
        'gas' => Icons.local_fire_department_rounded,
        'heat' || 'heating' => Icons.thermostat_rounded,
        'wastewater' => Icons.waves_rounded,
        _ => Icons.speed_rounded,
      };

  static Color resourceColor(String code) => switch (code) {
        'cold_water' => const Color(0xFF0A84FF),
        'hot_water' => const Color(0xFFFF453A),
        'electricity' => const Color(0xFFFF9F0A),
        'gas' => const Color(0xFF00C7BE),
        'heat' || 'heating' => const Color(0xFFFF375F),
        'wastewater' => const Color(0xFF5E5CE6),
        _ => const Color(0xFF8E8E93),
      };

  static String meterKindLabel(String kind) => switch (kind) {
        'individual' => 'Индивидуальный (ИПУ)',
        'collective' => 'Общедомовой (ОДПУ)',
        'common_flat' => 'Общий (квартирный)',
        'room' => 'Комнатный',
        _ => kind,
      };

  static String meterKindShort(String kind) => switch (kind) {
        'individual' => 'ИПУ',
        'collective' => 'ОДПУ',
        'common_flat' => 'Общ. кв.',
        'room' => 'Комн.',
        _ => kind,
      };

  static String readingTypeLabel(String type) => switch (type) {
        'current' => 'Текущее',
        'control' => 'Контрольное',
        'verification' => 'Поверочное',
        'base' => 'Базовое',
        _ => type,
      };

  static String valueSourceLabel(String source) => switch (source) {
        'cashier' => 'Касса',
        'bulk' => 'Ведомость',
        'resident' => 'Жилец (/jkh)',
        'gis_import' => 'Импорт ГИС',
        'legacy' || 'legacy_backfill' => 'Перенос',
        'api' => 'Оператор',
        _ => source,
      };

  static String archiveReasonLabel(String reason) => switch (reason) {
        'replacement' => 'Замена ПУ',
        'malfunction' || 'broken' => 'Неисправность',
        'verification_expired' || 'expired' => 'Истекла поверка',
        'dismantled' => 'Демонтаж',
        'other' => 'Прочее',
        _ => reason,
      };

  static String gisSyncStatusLabel(String status) => switch (status) {
        'accepted' => 'В ГИС',
        'sent' => 'Отправлен в ГИС',
        'error' => 'Ошибка ГИС',
        'dirty' => 'Требует выгрузки',
        'not_sent' => 'Не выгружался',
        _ => status,
      };

  static String anomalyLabel(String code) => switch (code.toUpperCase()) {
        'VERIFICATION_EXPIRED' => 'Просрочена поверка',
        'SPIKE' => 'Аномальный скачок расхода',
        'ABS_LIMIT' || 'ABS_LIMIT_EXCEEDED' => 'Превышен предельный расход',
        'ZERO_CONSUMPTION' => 'Нулевой расход',
        'OUT_OF_WINDOW' || 'OUT_OF_RESIDENT_WINDOW' => 'Вне окна передачи жильцом',
        'ROLLOVER' => 'Переход через 0',
        _ => code,
      };

  static String verificationShortLabel(String status, int? daysLeft) {
    switch (status) {
      case 'ok':
        return 'Поверка ОК';
      case 'expiring':
        if (daysLeft != null) {
          return daysLeft == 0 ? 'Поверка сегодня' : 'Поверка ≤ $daysLeft дн.';
        }
        return 'Истекает поверка';
      case 'expired':
        if (daysLeft != null) {
          return 'Просрочена (${daysLeft.abs()} дн.)';
        }
        return 'Поверка просрочена';
      default:
        return 'Нет даты поверки';
    }
  }

  /// Форматирует ISO-дату (`"2026-10-15"` или DateTime ISO) в `"15.10.2026"`.
  static String formatIsoDateRu(String? iso) {
    if (iso == null || iso.isEmpty) return '—';
    final d = DateTime.tryParse(iso);
    if (d == null) return iso;
    final dd = d.day.toString().padLeft(2, '0');
    final mm = d.month.toString().padLeft(2, '0');
    return '$dd.$mm.${d.year}';
  }

  /// Форматирует дату в ISO `"YYYY-MM-DD"`.
  static String toIsoDate(DateTime d) {
    final mm = d.month.toString().padLeft(2, '0');
    final dd = d.day.toString().padLeft(2, '0');
    return '${d.year}-$mm-$dd';
  }

  /// Форматирует период `"YYYY-MM-01"` в `"Октябрь 2026"`.
  static String formatPeriodRu(String? iso) {
    if (iso == null || iso.isEmpty) return '—';
    final d = DateTime.tryParse(iso);
    if (d == null) return iso;
    const months = [
      'Январь',
      'Февраль',
      'Март',
      'Апрель',
      'Май',
      'Июнь',
      'Июль',
      'Август',
      'Сентябрь',
      'Октябрь',
      'Ноябрь',
      'Декабрь',
    ];
    return '${months[d.month - 1]} ${d.year}';
  }

  /// Отображение числовой строки с русской запятой.
  static String displayNumber(String? numStr) {
    if (numStr == null || numStr.isEmpty) return '—';
    final parsed = MeterNumber.tryParse(numStr);
    return parsed != null ? parsed.toDisplayString() : numStr.replaceAll('.', ',');
  }
}

// ─────────────────────────── Показание ПУ ───────────────────────────

class MeterValueModel {
  final int id;
  final int meterId;
  final int meterResourceId;
  final String? resource;
  final String? period;
  final String? readingDate;
  final String readingType;
  final String? purpose;
  final String valueT1;
  final String? valueT2;
  final String? valueT3;
  final String? deltaT1;
  final String? deltaT2;
  final String? deltaT3;
  final bool volumeMode;
  final bool isRollover;
  final String? rolloverNote;
  final List<String> anomalyFlags;
  final int? previousValueId;
  final String source;
  final String status;
  final int? createdBy;
  final int? createdByResidentId;
  final int? gisBatchId;
  final String? exportedToGisAt;
  final String? gisStatus;
  final String? gisStatusText;
  final String? note;
  final String? createdAt;
  final String? updatedAt;

  const MeterValueModel({
    required this.id,
    required this.meterId,
    required this.meterResourceId,
    this.resource,
    this.period,
    this.readingDate,
    this.readingType = 'current',
    this.purpose,
    required this.valueT1,
    this.valueT2,
    this.valueT3,
    this.deltaT1,
    this.deltaT2,
    this.deltaT3,
    this.volumeMode = false,
    this.isRollover = false,
    this.rolloverNote,
    this.anomalyFlags = const [],
    this.previousValueId,
    this.source = 'api',
    this.status = 'active',
    this.createdBy,
    this.createdByResidentId,
    this.gisBatchId,
    this.exportedToGisAt,
    this.gisStatus,
    this.gisStatusText,
    this.note,
    this.createdAt,
    this.updatedAt,
  });

  factory MeterValueModel.fromJson(Map<String, dynamic> json) {
    return MeterValueModel(
      id: _asInt(json['id']) ?? 0,
      meterId: _asInt(json['meter_id']) ?? 0,
      meterResourceId: _asInt(json['meter_resource_id']) ?? 0,
      resource: _asStr(json['resource']),
      period: _asStr(json['period']),
      readingDate: _asStr(json['reading_date']),
      readingType: _asStr(json['reading_type']) ?? 'current',
      purpose: _asStr(json['purpose']),
      valueT1: _asNumStr(json['value_t1']) ?? '0',
      valueT2: _asNumStr(json['value_t2']),
      valueT3: _asNumStr(json['value_t3']),
      deltaT1: _asNumStr(json['delta_t1']),
      deltaT2: _asNumStr(json['delta_t2']),
      deltaT3: _asNumStr(json['delta_t3']),
      volumeMode: _asBool(json['volume_mode']),
      isRollover: _asBool(json['is_rollover']),
      rolloverNote: _asStr(json['rollover_note']),
      anomalyFlags: _asStringList(json['anomaly_flags']),
      previousValueId: _asInt(json['previous_value_id']),
      source: _asStr(json['source']) ?? 'api',
      status: _asStr(json['status']) ?? 'active',
      createdBy: _asInt(json['created_by']),
      createdByResidentId: _asInt(json['created_by_resident_id']),
      gisBatchId: _asInt(json['gis_batch_id']),
      exportedToGisAt: _asStr(json['exported_to_gis_at']),
      gisStatus: _asStr(json['gis_status']),
      gisStatusText: _asStr(json['gis_status_text']),
      note: _asStr(json['note']),
      createdAt: _asStr(json['created_at']),
      updatedAt: _asStr(json['updated_at']),
    );
  }

  /// Краткое форматированное значение: `"123,45"` или `"Т1 120 · Т2 45"`.
  String formatValuesSummary({int tariffCount = 1}) {
    final t1 = MeterUiHelper.displayNumber(valueT1);
    if (tariffCount <= 1 || (valueT2 == null && valueT3 == null)) {
      return t1;
    }
    final parts = <String>['Т1 $t1'];
    if (valueT2 != null) parts.add('Т2 ${MeterUiHelper.displayNumber(valueT2)}');
    if (tariffCount >= 3 && valueT3 != null) {
      parts.add('Т3 ${MeterUiHelper.displayNumber(valueT3)}');
    }
    return parts.join(' · ');
  }

  /// Суммарный расход по всем тарифам (через [MeterNumber]).
  MeterNumber? get totalDelta {
    MeterNumber? sum;
    for (final raw in [deltaT1, deltaT2, deltaT3]) {
      final parsed = MeterNumber.tryParse(raw);
      if (parsed != null) {
        sum = sum == null ? parsed : sum + parsed;
      }
    }
    return sum;
  }
}

// ─────────────────────────── Дочерние сущности ПУ ───────────────────────────

typedef MeterPreviousReading = ({
  String? date,
  String? t1,
  String? t2,
  String? t3,
  MeterNumber? delta,
});

class MeterResourceModel {
  final int id;
  final String resource;
  final String resourceLabel;
  final String? unitCode;
  final String? effectiveUnitCode;
  final String effectiveUnitLabel;
  final bool isPrimary;
  final int sortOrder;
  final String? baseValueT1;
  final String? baseValueT2;
  final String? baseValueT3;
  final String? baseReadingDate;
  final MeterValueModel? latestValue;
  final MeterValueModel? previousValue;
  final String? previousForPeriod;

  const MeterResourceModel({
    required this.id,
    required this.resource,
    required this.resourceLabel,
    this.unitCode,
    this.effectiveUnitCode,
    this.effectiveUnitLabel = '',
    this.isPrimary = false,
    this.sortOrder = 0,
    this.baseValueT1,
    this.baseValueT2,
    this.baseValueT3,
    this.baseReadingDate,
    this.latestValue,
    this.previousValue,
    this.previousForPeriod,
  });

  factory MeterResourceModel.fromJson(Map<String, dynamic> json) {
    final res = _asStr(json['resource']) ?? 'cold_water';
    final latestRaw = json['latest_value'];
    final previousRaw = json['previous_value'];
    return MeterResourceModel(
      id: _asInt(json['id']) ?? 0,
      resource: res,
      resourceLabel:
          _asStr(json['resource_label']) ?? MeterUiHelper.resourceLabel(res),
      unitCode: _asStr(json['unit_code']),
      effectiveUnitCode: _asStr(json['effective_unit_code']),
      effectiveUnitLabel: _asStr(json['effective_unit_label']) ??
          MeterUiHelper.unitLabel(
            res, _asStr(json['effective_unit_code']) ?? _asStr(json['unit_code']),
          ),
      isPrimary: _asBool(json['is_primary']),
      sortOrder: _asInt(json['sort_order']) ?? 0,
      baseValueT1: _asNumStr(json['base_value_t1']),
      baseValueT2: _asNumStr(json['base_value_t2']),
      baseValueT3: _asNumStr(json['base_value_t3']),
      baseReadingDate: _asStr(json['base_reading_date']),
      latestValue: latestRaw is Map<String, dynamic>
          ? MeterValueModel.fromJson(latestRaw)
          : null,
      previousValue: previousRaw is Map<String, dynamic>
          ? MeterValueModel.fromJson(previousRaw)
          : null,
      previousForPeriod: _asStr(json['previous_for_period']),
    );
  }

  /// При исправлении текущего месяца расход считается от предыдущего
  /// периода. Пустой ответ сервера тоже значим — это первое показание.
  MeterPreviousReading previousReading(
    DateTime date, {
    Iterable<MeterValueModel> history = const [],
  }) {
    final period = DateTime(date.year, date.month);
    final serverPeriod = DateTime.tryParse(previousForPeriod ?? '');
    final useServer = serverPeriod == period;
    MeterValueModel? value;
    if (useServer) {
      value = previousValue;
    } else {
      // История приходит по убыванию периода, даты и ID. Внутри
      // одного месяца контрольное приоритетнее текущего.
      const priority = ['base', 'verification', 'current', 'control'];
      DateTime? bestMonth;
      MeterValueModel? sameMonthBase;
      for (final v in [?latestValue, ...history]) {
        if (v.meterResourceId != id || v.status != 'active') continue;
        final d = DateTime.tryParse(v.period ?? v.readingDate ?? '');
        if (d == null) continue;
        final month = DateTime(d.year, d.month);
        if (month == period && v.readingType == 'base') sameMonthBase ??= v;
        if (!month.isBefore(period)) continue;
        if (bestMonth == null ||
            month.isAfter(bestMonth) ||
            (month == bestMonth &&
                priority.indexOf(v.readingType) >
                    priority.indexOf(value!.readingType))) {
          value = v;
          bestMonth = month;
        }
      }
      value ??= sameMonthBase;
    }
    final base = DateTime.tryParse(baseReadingDate ?? '');
    final useBase = !useServer && value == null &&
        (base == null || !DateTime(base.year, base.month).isAfter(period));
    return (
      date: useBase ? baseReadingDate : value?.readingDate,
      t1: useBase ? baseValueT1 : value?.valueT1,
      t2: useBase ? baseValueT2 : value?.valueT2,
      t3: useBase ? baseValueT3 : value?.valueT3,
      delta: value?.totalDelta,
    );
  }

  /// Последнее известное значение T1 (активное показание или базовое).
  String? get lastKnownT1 => latestValue?.valueT1 ?? baseValueT1;
  String? get lastKnownT2 => latestValue?.valueT2 ?? baseValueT2;
  String? get lastKnownT3 => latestValue?.valueT3 ?? baseValueT3;
  String? get lastKnownDate => latestValue?.readingDate ?? baseReadingDate;

  String get shortUnit {
    if (effectiveUnitLabel.isNotEmpty) {
      // Нормализуем длинные названия из ОКЕИ для компактного UI.
      final l = effectiveUnitLabel.toLowerCase();
      if (l.contains('куб') && l.contains('метр')) return 'м³';
      if (l.contains('киловатт')) return 'кВт·ч';
      if (l.contains('гигакалор')) return 'Гкал';
      if (l.contains('гигаджоул')) return 'ГДж';
      if (l.contains('литр')) return 'л';
      return effectiveUnitLabel;
    }
    return MeterUiHelper.unitLabel(resource, effectiveUnitCode ?? unitCode);
  }
}

class MeterAccountModel {
  final int id;
  final int accountId;
  final bool isPrimary;
  final String? accountNumber;
  final String? fio;
  final String? address;
  final String? apartment;
  final String? gisEls;
  final String? jkuIdentifier;
  final String? gisPremiseUniqueNumber;

  const MeterAccountModel({
    required this.id,
    required this.accountId,
    this.isPrimary = false,
    this.accountNumber,
    this.fio,
    this.address,
    this.apartment,
    this.gisEls,
    this.jkuIdentifier,
    this.gisPremiseUniqueNumber,
  });

  factory MeterAccountModel.fromJson(Map<String, dynamic> json) {
    return MeterAccountModel(
      id: _asInt(json['id']) ?? 0,
      accountId: _asInt(json['account_id']) ?? 0,
      isPrimary: _asBool(json['is_primary']),
      accountNumber: _asStr(json['account_number']),
      fio: _asStr(json['fio']),
      address: _asStr(json['address']),
      apartment: _asStr(json['apartment']),
      gisEls: _asStr(json['gis_els']),
      jkuIdentifier: _asStr(json['jku_identifier']),
      gisPremiseUniqueNumber: _asStr(json['gis_premise_unique_number']),
    );
  }
}

class MeterRoomModel {
  final int id;
  final int? roomId;
  final String? roomNumber;
  final String? gisRoomUniqueNumber;
  final bool isPrimary;

  const MeterRoomModel({
    required this.id,
    this.roomId,
    this.roomNumber,
    this.gisRoomUniqueNumber,
    this.isPrimary = false,
  });

  factory MeterRoomModel.fromJson(Map<String, dynamic> json) {
    return MeterRoomModel(
      id: _asInt(json['id']) ?? 0,
      roomId: _asInt(json['room_id']),
      roomNumber: _asStr(json['room_number']),
      gisRoomUniqueNumber: _asStr(json['gis_room_unique_number']),
      isPrimary: _asBool(json['is_primary']),
    );
  }
}

class MeterLinkModel {
  final int id;
  final int? linkedMeterId;
  final String? linkedGisMeterNumber;
  final bool isPrimary;

  const MeterLinkModel({
    required this.id,
    this.linkedMeterId,
    this.linkedGisMeterNumber,
    this.isPrimary = false,
  });

  factory MeterLinkModel.fromJson(Map<String, dynamic> json) {
    return MeterLinkModel(
      id: _asInt(json['id']) ?? 0,
      linkedMeterId: _asInt(json['linked_meter_id']),
      linkedGisMeterNumber: _asStr(json['linked_gis_meter_number']),
      isPrimary: _asBool(json['is_primary']),
    );
  }
}

// ─────────────────────────── Карточка ПУ ───────────────────────────

class MeterModel {
  final int id;
  final int organizationId;
  final String meterKind;
  final String meterKindLabel;
  final int? locationId;
  final String? locationName;
  final String? locationGisUniqueNumber;
  final String? locationGisHouseKind;
  final String serialNumber;
  final String brand;
  final String model;
  final String? gisMeterNumber;
  final bool hasGisNumber;
  final String status;
  final int tariffCount;
  final String? transformationCoeff;
  final int? digitCapacity;
  final bool remoteReading;
  final String? remoteSystemInfo;
  final bool multiMeterVolume;
  final String? installPlace;
  final bool hasTempSensor;
  final String? tempSensorInfo;
  final bool hasPressureSensor;
  final String? pressureSensorInfo;
  final bool autoCalcVolume;
  final String? installDate;
  final String? commissioningDate;
  final String? lastVerificationDate;
  final String? factorySealDate;
  final int? verificationIntervalYears;
  final String? nextVerificationDate;
  final String verificationStatus; // ok | expiring | expired | unknown
  final int? daysUntilVerification;
  final String? archiveDate;
  final String? archiveReason;
  final int? replacedByMeterId;
  final int? replacesMeterId;
  final String gisSyncStatus; // not_sent | sent | accepted | error | dirty
  final String? gisStatusText;
  final String? gisSyncedAt;
  final bool gisReadingsLocked;
  final bool gisArchivePending;
  final String? notes;
  final int? createdBy;
  final String? createdAt;
  final String? updatedAt;
  final List<MeterResourceModel> resources;
  final List<MeterAccountModel> accounts;
  final List<MeterRoomModel> rooms;
  final List<MeterLinkModel> links;

  const MeterModel({
    required this.id,
    this.organizationId = 0,
    required this.meterKind,
    required this.meterKindLabel,
    this.locationId,
    this.locationName,
    this.locationGisUniqueNumber,
    this.locationGisHouseKind,
    required this.serialNumber,
    required this.brand,
    required this.model,
    this.gisMeterNumber,
    this.hasGisNumber = false,
    this.status = 'active',
    this.tariffCount = 1,
    this.transformationCoeff,
    this.digitCapacity,
    this.remoteReading = false,
    this.remoteSystemInfo,
    this.multiMeterVolume = false,
    this.installPlace,
    this.hasTempSensor = false,
    this.tempSensorInfo,
    this.hasPressureSensor = false,
    this.pressureSensorInfo,
    this.autoCalcVolume = false,
    this.installDate,
    this.commissioningDate,
    this.lastVerificationDate,
    this.factorySealDate,
    this.verificationIntervalYears,
    this.nextVerificationDate,
    this.verificationStatus = 'unknown',
    this.daysUntilVerification,
    this.archiveDate,
    this.archiveReason,
    this.replacedByMeterId,
    this.replacesMeterId,
    this.gisSyncStatus = 'not_sent',
    this.gisStatusText,
    this.gisSyncedAt,
    this.gisReadingsLocked = false,
    this.gisArchivePending = false,
    this.notes,
    this.createdBy,
    this.createdAt,
    this.updatedAt,
    this.resources = const [],
    this.accounts = const [],
    this.rooms = const [],
    this.links = const [],
  });

  factory MeterModel.fromJson(Map<String, dynamic> json) {
    final kind = _asStr(json['meter_kind']) ?? 'individual';
    final gisNum = _asStr(json['gis_meter_number']);
    final resourcesList = (json['resources'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(MeterResourceModel.fromJson)
        .toList();
    final accountsList = (json['accounts'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(MeterAccountModel.fromJson)
        .toList();
    final roomsList = (json['rooms'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(MeterRoomModel.fromJson)
        .toList();
    final linksList = (json['links'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(MeterLinkModel.fromJson)
        .toList();

    return MeterModel(
      id: _asInt(json['id']) ?? 0,
      organizationId: _asInt(json['organization_id']) ?? 0,
      meterKind: kind,
      meterKindLabel:
          _asStr(json['meter_kind_label']) ?? MeterUiHelper.meterKindLabel(kind),
      locationId: _asInt(json['location_id']),
      locationName: _asStr(json['location_name']),
      locationGisUniqueNumber: _asStr(json['location_gis_unique_number']),
      locationGisHouseKind: _asStr(json['location_gis_house_kind']),
      serialNumber: _asStr(json['serial_number']) ?? '',
      brand: _asStr(json['brand']) ?? '',
      model: _asStr(json['model']) ?? '',
      gisMeterNumber: gisNum,
      hasGisNumber: _asBool(json['has_gis_number'], fallback: gisNum != null),
      status: _asStr(json['status']) ?? 'active',
      tariffCount: _asInt(json['tariff_count']) ?? 1,
      transformationCoeff: _asNumStr(json['transformation_coeff']),
      digitCapacity: _asInt(json['digit_capacity']),
      remoteReading: _asBool(json['remote_reading']),
      remoteSystemInfo: _asStr(json['remote_system_info']),
      multiMeterVolume: _asBool(json['multi_meter_volume']),
      installPlace: _asStr(json['install_place']),
      hasTempSensor: _asBool(json['has_temp_sensor']),
      tempSensorInfo: _asStr(json['temp_sensor_info']),
      hasPressureSensor: _asBool(json['has_pressure_sensor']),
      pressureSensorInfo: _asStr(json['pressure_sensor_info']),
      autoCalcVolume: _asBool(json['auto_calc_volume']),
      installDate: _asStr(json['install_date']),
      commissioningDate: _asStr(json['commissioning_date']),
      lastVerificationDate: _asStr(json['last_verification_date']),
      factorySealDate: _asStr(json['factory_seal_date']),
      verificationIntervalYears: _asInt(json['verification_interval_years']),
      nextVerificationDate: _asStr(json['next_verification_date']),
      verificationStatus: _asStr(json['verification_status']) ?? 'unknown',
      daysUntilVerification: _asInt(json['days_until_verification']),
      archiveDate: _asStr(json['archive_date']),
      archiveReason: _asStr(json['archive_reason']),
      replacedByMeterId: _asInt(json['replaced_by_meter_id']),
      replacesMeterId: _asInt(json['replaces_meter_id']),
      gisSyncStatus: _asStr(json['gis_sync_status']) ?? 'not_sent',
      gisStatusText: _asStr(json['gis_status_text']),
      gisSyncedAt: _asStr(json['gis_synced_at']),
      gisReadingsLocked: _asBool(json['gis_readings_locked']),
      gisArchivePending: _asBool(json['gis_archive_pending']),
      notes: _asStr(json['notes']),
      createdBy: _asInt(json['created_by']),
      createdAt: _asStr(json['created_at']),
      updatedAt: _asStr(json['updated_at']),
      resources: resourcesList,
      accounts: accountsList,
      rooms: roomsList,
      links: linksList,
    );
  }

  bool get isActive => status == 'active';
  bool get isArchived => status == 'archived';
  bool get isOdpu => meterKind == 'collective';
  bool get isVerificationExpired => verificationStatus == 'expired';
  bool get isVerificationExpiring => verificationStatus == 'expiring';

  MeterResourceModel? get primaryResource {
    if (resources.isEmpty) return null;
    for (final r in resources) {
      if (r.isPrimary) return r;
    }
    return resources.first;
  }

  MeterAccountModel? get primaryAccount {
    if (accounts.isEmpty) return null;
    for (final a in accounts) {
      if (a.isPrimary) return a;
    }
    return accounts.first;
  }

  /// Эффективная тарифность для указанного ресурса (Т2/Т3 — только у электроэнергии).
  int effectiveTariffCountFor(MeterResourceModel res) =>
      res.resource == 'electricity' ? tariffCount.clamp(1, 3) : 1;
}

// ─────────────────────────── Ответы списков, кассы и KPI ───────────────────────────

class AccountMetersSummary {
  final int accountId;
  final String? accountNumber;
  final int? locationId;
  final int total;
  final int expiringCount;
  final int expiredCount;
  final List<MeterModel> items;

  const AccountMetersSummary({
    required this.accountId,
    this.accountNumber,
    this.locationId,
    required this.total,
    this.expiringCount = 0,
    this.expiredCount = 0,
    this.items = const [],
  });

  factory AccountMetersSummary.fromJson(Map<String, dynamic> json) {
    final list = (json['items'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(MeterModel.fromJson)
        .toList();
    return AccountMetersSummary(
      accountId: _asInt(json['account_id']) ?? 0,
      accountNumber: _asStr(json['account_number']),
      locationId: _asInt(json['location_id']),
      total: _asInt(json['total']) ?? list.length,
      expiringCount: _asInt(json['expiring_count']) ?? 0,
      expiredCount: _asInt(json['expired_count']) ?? 0,
      items: list,
    );
  }

  int get verificationAlertCount => expiringCount + expiredCount;
}

class MeterListPage {
  final int total;
  final int limit;
  final int offset;
  final List<MeterModel> items;

  const MeterListPage({
    required this.total,
    required this.limit,
    required this.offset,
    required this.items,
  });

  factory MeterListPage.fromJson(Map<String, dynamic> json) {
    final list = (json['items'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(MeterModel.fromJson)
        .toList();
    return MeterListPage(
      total: _asInt(json['total']) ?? list.length,
      limit: _asInt(json['limit']) ?? 50,
      offset: _asInt(json['offset']) ?? 0,
      items: list,
    );
  }
}

class MeterStatsModel {
  final int total;
  final int active;
  final int archived;
  final int ipuActive;
  final int odpuActive;
  final int verificationOk;
  final int verificationExpiring;
  final int verificationExpired;
  final int verificationUnknown;
  final int verificationDue;
  final int withoutGisNumber;
  final int gisError;
  final int gisDirty;
  final int gisArchivePending;
  final int gisNeedsAction;

  const MeterStatsModel({
    this.total = 0,
    this.active = 0,
    this.archived = 0,
    this.ipuActive = 0,
    this.odpuActive = 0,
    this.verificationOk = 0,
    this.verificationExpiring = 0,
    this.verificationExpired = 0,
    this.verificationUnknown = 0,
    this.verificationDue = 0,
    this.withoutGisNumber = 0,
    this.gisError = 0,
    this.gisDirty = 0,
    this.gisArchivePending = 0,
    this.gisNeedsAction = 0,
  });

  factory MeterStatsModel.fromJson(Map<String, dynamic> json) {
    return MeterStatsModel(
      total: _asInt(json['total']) ?? 0,
      active: _asInt(json['active']) ?? 0,
      archived: _asInt(json['archived']) ?? 0,
      ipuActive: _asInt(json['ipu_active']) ?? 0,
      odpuActive: _asInt(json['odpu_active']) ?? 0,
      verificationOk: _asInt(json['verification_ok']) ?? 0,
      verificationExpiring: _asInt(json['verification_expiring']) ?? 0,
      verificationExpired: _asInt(json['verification_expired']) ?? 0,
      verificationUnknown: _asInt(json['verification_unknown']) ?? 0,
      verificationDue: _asInt(json['verification_due']) ?? 0,
      withoutGisNumber: _asInt(json['without_gis_number']) ?? 0,
      gisError: _asInt(json['gis_error']) ?? 0,
      gisDirty: _asInt(json['gis_dirty']) ?? 0,
      gisArchivePending: _asInt(json['gis_archive_pending']) ?? 0,
      gisNeedsAction: _asInt(json['gis_needs_action']) ?? 0,
    );
  }
}

class MeterSettingsModel {
  final int id;
  final int verificationWarnDays;
  final String spikeMultiplier;
  final int spikeHistoryMonths;
  final Map<String, String> absLimits;
  final int residentWindowStartDay;
  final int residentWindowEndDay;
  final bool residentSubmissionEnabled;
  final bool blockResidentOnExpiredVerification;
  final String? updatedAt;

  const MeterSettingsModel({
    this.id = 0,
    this.verificationWarnDays = 60,
    this.spikeMultiplier = '3',
    this.spikeHistoryMonths = 6,
    this.absLimits = const {},
    this.residentWindowStartDay = 15,
    this.residentWindowEndDay = 25,
    this.residentSubmissionEnabled = true,
    this.blockResidentOnExpiredVerification = false,
    this.updatedAt,
  });

  factory MeterSettingsModel.fromJson(Map<String, dynamic> json) {
    final rawLimits = json['abs_limits'];
    final limits = <String, String>{};
    if (rawLimits is Map) {
      for (final e in rawLimits.entries) {
        limits[e.key.toString()] = e.value.toString();
      }
    }
    return MeterSettingsModel(
      id: _asInt(json['id']) ?? 0,
      verificationWarnDays: _asInt(json['verification_warn_days']) ?? 60,
      spikeMultiplier: _asNumStr(json['spike_multiplier']) ?? '3',
      spikeHistoryMonths: _asInt(json['spike_history_months']) ?? 6,
      absLimits: limits,
      residentWindowStartDay: _asInt(json['resident_window_start_day']) ?? 15,
      residentWindowEndDay: _asInt(json['resident_window_end_day']) ?? 25,
      residentSubmissionEnabled:
          _asBool(json['resident_submission_enabled'], fallback: true),
      blockResidentOnExpiredVerification:
          _asBool(json['block_resident_on_expired_verification']),
      updatedAt: _asStr(json['updated_at']),
    );
  }
}

// ─────────────────────────── Предпросмотр, ведомость, баланс ───────────────────────────

class MeterValuePreview {
  final int meterId;
  final int meterResourceId;
  final String resource;
  final String period;
  final String readingDate;
  final bool volumeMode;
  final int? previousValueId;
  final String? previousT1;
  final String? previousT2;
  final String? previousT3;
  final String? previousPeriod;
  final String? deltaT1;
  final String? deltaT2;
  final String? deltaT3;
  final List<String> anomalyFlags;

  const MeterValuePreview({
    required this.meterId,
    required this.meterResourceId,
    required this.resource,
    required this.period,
    required this.readingDate,
    this.volumeMode = false,
    this.previousValueId,
    this.previousT1,
    this.previousT2,
    this.previousT3,
    this.previousPeriod,
    this.deltaT1,
    this.deltaT2,
    this.deltaT3,
    this.anomalyFlags = const [],
  });

  factory MeterValuePreview.fromJson(Map<String, dynamic> json) {
    return MeterValuePreview(
      meterId: _asInt(json['meter_id']) ?? 0,
      meterResourceId: _asInt(json['meter_resource_id']) ?? 0,
      resource: _asStr(json['resource']) ?? '',
      period: _asStr(json['period']) ?? '',
      readingDate: _asStr(json['reading_date']) ?? '',
      volumeMode: _asBool(json['volume_mode']),
      previousValueId: _asInt(json['previous_value_id']),
      previousT1: _asNumStr(json['previous_t1']),
      previousT2: _asNumStr(json['previous_t2']),
      previousT3: _asNumStr(json['previous_t3']),
      previousPeriod: _asStr(json['previous_period']),
      deltaT1: _asNumStr(json['delta_t1']),
      deltaT2: _asNumStr(json['delta_t2']),
      deltaT3: _asNumStr(json['delta_t3']),
      anomalyFlags: _asStringList(json['anomaly_flags']),
    );
  }
}

class MeterBalanceResource {
  final String resource;
  final String resourceLabel;
  final String? defaultUnitCode;
  final String defaultUnitLabel;
  final int odpuCount;
  final int odpuWithReading;
  final String? odpuDelta;
  final int ipuCount;
  final int ipuWithReading;
  final int ipuMissing;
  final String ipuDelta;
  final String? diff;
  final String? diffPct;

  const MeterBalanceResource({
    required this.resource,
    required this.resourceLabel,
    this.defaultUnitCode,
    this.defaultUnitLabel = '',
    this.odpuCount = 0,
    this.odpuWithReading = 0,
    this.odpuDelta,
    this.ipuCount = 0,
    this.ipuWithReading = 0,
    this.ipuMissing = 0,
    this.ipuDelta = '0',
    this.diff,
    this.diffPct,
  });

  factory MeterBalanceResource.fromJson(Map<String, dynamic> json) {
    final res = _asStr(json['resource']) ?? '';
    return MeterBalanceResource(
      resource: res,
      resourceLabel:
          _asStr(json['resource_label']) ?? MeterUiHelper.resourceLabel(res),
      defaultUnitCode: _asStr(json['default_unit_code']),
      defaultUnitLabel: _asStr(json['default_unit_label']) ??
          MeterUiHelper.defaultUnitLabel(res),
      odpuCount: _asInt(json['odpu_count']) ?? 0,
      odpuWithReading: _asInt(json['odpu_with_reading']) ?? 0,
      odpuDelta: _asNumStr(json['odpu_delta']),
      ipuCount: _asInt(json['ipu_count']) ?? 0,
      ipuWithReading: _asInt(json['ipu_with_reading']) ?? 0,
      ipuMissing: _asInt(json['ipu_missing']) ?? 0,
      ipuDelta: _asNumStr(json['ipu_delta']) ?? '0',
      diff: _asNumStr(json['diff']),
      diffPct: _asNumStr(json['diff_pct']),
    );
  }
}

class MeterHouseBalance {
  final int locationId;
  final String? locationName;
  final String period;
  final List<MeterBalanceResource> resources;

  const MeterHouseBalance({
    required this.locationId,
    this.locationName,
    required this.period,
    this.resources = const [],
  });

  factory MeterHouseBalance.fromJson(Map<String, dynamic> json) {
    return MeterHouseBalance(
      locationId: _asInt(json['location_id']) ?? 0,
      locationName: _asStr(json['location_name']),
      period: _asStr(json['period']) ?? '',
      resources: (json['resources'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(MeterBalanceResource.fromJson)
          .toList(),
    );
  }
}

class MeterBulkSheetRow {
  final int meterId;
  final int meterResourceId;
  final String meterKind;
  final String serialNumber;
  final String brand;
  final String model;
  final String? gisMeterNumber;
  final String resource;
  final String resourceLabel;
  final String? unitCode;
  final int tariffCount;
  final String? transformationCoeff;
  final int? digitCapacity;
  final bool autoCalcVolume;
  final int? accountId;
  final String? accountNumber;
  final String? apartment;
  final String? address;
  final String? fio;
  final String verificationStatus;
  final int? daysUntilVerification;
  final String? nextVerificationDate;
  final MeterValueModel? previous;
  final MeterValueModel? current;

  const MeterBulkSheetRow({
    required this.meterId,
    required this.meterResourceId,
    required this.meterKind,
    required this.serialNumber,
    required this.brand,
    required this.model,
    this.gisMeterNumber,
    required this.resource,
    required this.resourceLabel,
    this.unitCode,
    this.tariffCount = 1,
    this.transformationCoeff,
    this.digitCapacity,
    this.autoCalcVolume = false,
    this.accountId,
    this.accountNumber,
    this.apartment,
    this.address,
    this.fio,
    this.verificationStatus = 'unknown',
    this.daysUntilVerification,
    this.nextVerificationDate,
    this.previous,
    this.current,
  });

  factory MeterBulkSheetRow.fromJson(Map<String, dynamic> json) {
    final res = _asStr(json['resource']) ?? '';
    return MeterBulkSheetRow(
      meterId: _asInt(json['meter_id']) ?? 0,
      meterResourceId: _asInt(json['meter_resource_id']) ?? 0,
      meterKind: _asStr(json['meter_kind']) ?? 'individual',
      serialNumber: _asStr(json['serial_number']) ?? '',
      brand: _asStr(json['brand']) ?? '',
      model: _asStr(json['model']) ?? '',
      gisMeterNumber: _asStr(json['gis_meter_number']),
      resource: res,
      resourceLabel:
          _asStr(json['resource_label']) ?? MeterUiHelper.resourceLabel(res),
      unitCode: _asStr(json['unit_code']),
      tariffCount: _asInt(json['tariff_count']) ?? 1,
      transformationCoeff: _asNumStr(json['transformation_coeff']),
      digitCapacity: _asInt(json['digit_capacity']),
      autoCalcVolume: _asBool(json['auto_calc_volume']),
      accountId: _asInt(json['account_id']),
      accountNumber: _asStr(json['account_number']),
      apartment: _asStr(json['apartment']),
      address: _asStr(json['address']),
      fio: _asStr(json['fio']),
      verificationStatus: _asStr(json['verification_status']) ?? 'unknown',
      daysUntilVerification: _asInt(json['days_until_verification']),
      nextVerificationDate: _asStr(json['next_verification_date']),
      previous: json['previous'] is Map<String, dynamic>
          ? MeterValueModel.fromJson(json['previous'] as Map<String, dynamic>)
          : null,
      current: json['current'] is Map<String, dynamic>
          ? MeterValueModel.fromJson(json['current'] as Map<String, dynamic>)
          : null,
    );
  }
}

class MeterBulkSheet {
  final int locationId;
  final String? locationName;
  final String period;
  final String scope;
  final int rowsCount;
  final List<MeterBulkSheetRow> rows;
  final List<MeterBalanceResource> balance;

  const MeterBulkSheet({
    required this.locationId,
    this.locationName,
    required this.period,
    required this.scope,
    required this.rowsCount,
    this.rows = const [],
    this.balance = const [],
  });

  factory MeterBulkSheet.fromJson(Map<String, dynamic> json) {
    final rows = (json['rows'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(MeterBulkSheetRow.fromJson)
        .toList();
    final balance = (json['balance'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(MeterBalanceResource.fromJson)
        .toList();
    return MeterBulkSheet(
      locationId: _asInt(json['location_id']) ?? 0,
      locationName: _asStr(json['location_name']),
      period: _asStr(json['period']) ?? '',
      scope: _asStr(json['scope']) ?? 'ipu',
      rowsCount: _asInt(json['rows_count']) ?? rows.length,
      rows: rows,
      balance: balance,
    );
  }
}

class MeterBulkSaveItemResult {
  final int index;
  final int meterId;
  final int? meterResourceId;
  final String status; // saved | error
  final int? valueId;
  final String? code;
  final String? message;
  final MeterValueModel? value;

  const MeterBulkSaveItemResult({
    required this.index,
    required this.meterId,
    this.meterResourceId,
    required this.status,
    this.valueId,
    this.code,
    this.message,
    this.value,
  });

  factory MeterBulkSaveItemResult.fromJson(Map<String, dynamic> json) {
    return MeterBulkSaveItemResult(
      index: _asInt(json['index']) ?? 0,
      meterId: _asInt(json['meter_id']) ?? 0,
      meterResourceId: _asInt(json['meter_resource_id']),
      status: _asStr(json['status']) ?? 'error',
      valueId: _asInt(json['value_id']),
      code: _asStr(json['code']),
      message: _asStr(json['message']),
      value: json['value'] is Map<String, dynamic>
          ? MeterValueModel.fromJson(json['value'] as Map<String, dynamic>)
          : null,
    );
  }

  bool get isSaved => status == 'saved';
}

class MeterBulkSaveResult {
  final String period;
  final int savedCount;
  final int errorCount;
  final List<MeterBulkSaveItemResult> results;

  const MeterBulkSaveResult({
    required this.period,
    required this.savedCount,
    required this.errorCount,
    this.results = const [],
  });

  factory MeterBulkSaveResult.fromJson(Map<String, dynamic> json) {
    return MeterBulkSaveResult(
      period: _asStr(json['period']) ?? '',
      savedCount: _asInt(json['saved_count']) ?? 0,
      errorCount: _asInt(json['error_count']) ?? 0,
      results: (json['results'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(MeterBulkSaveItemResult.fromJson)
          .toList(),
    );
  }
}

// ─────────────────────────── Обмен с ГИС ЖКХ ───────────────────────────

class MeterValidationIssue {
  final int meterId;
  final int? meterResourceId;
  final String serialNumber;
  final String address;
  final String? accountNumber;
  final String column;
  final String code;
  final String severity; // error | warning
  final String message;
  final String fixHint;

  const MeterValidationIssue({
    required this.meterId,
    this.meterResourceId,
    required this.serialNumber,
    required this.address,
    this.accountNumber,
    required this.column,
    required this.code,
    required this.severity,
    required this.message,
    required this.fixHint,
  });

  factory MeterValidationIssue.fromJson(Map<String, dynamic> json) {
    return MeterValidationIssue(
      meterId: _asInt(json['meter_id']) ?? 0,
      meterResourceId: _asInt(json['meter_resource_id']),
      serialNumber: _asStr(json['serial_number']) ?? '',
      address: _asStr(json['address']) ?? '',
      accountNumber: _asStr(json['account_number']),
      column: _asStr(json['column']) ?? '',
      code: _asStr(json['code']) ?? '',
      severity: _asStr(json['severity']) ?? 'error',
      message: _asStr(json['message']) ?? '',
      fixHint: _asStr(json['fix_hint']) ?? '',
    );
  }

  bool get isError => severity == 'error';
  bool get isWarning => severity == 'warning';
}

class MeterValidationReport {
  final String mode;
  final String? period;
  final int totalChecked;
  final int readyCount;
  final int errorCount;
  final int warningCount;
  final List<int> validMeterIds;
  final List<int> invalidMeterIds;
  final Map<String, int> byCode;
  final List<MeterValidationIssue> items;

  const MeterValidationReport({
    required this.mode,
    this.period,
    this.totalChecked = 0,
    this.readyCount = 0,
    this.errorCount = 0,
    this.warningCount = 0,
    this.validMeterIds = const [],
    this.invalidMeterIds = const [],
    this.byCode = const {},
    this.items = const [],
  });

  factory MeterValidationReport.fromJson(Map<String, dynamic> json) {
    final byCodeRaw = json['by_code'];
    final byCodeMap = <String, int>{};
    if (byCodeRaw is Map) {
      for (final e in byCodeRaw.entries) {
        byCodeMap[e.key.toString()] = _asInt(e.value) ?? 0;
      }
    }
    return MeterValidationReport(
      mode: _asStr(json['mode']) ?? 'info',
      period: _asStr(json['period']),
      totalChecked: _asInt(json['total_checked']) ?? 0,
      readyCount: _asInt(json['ready_count']) ?? 0,
      errorCount: _asInt(json['error_count']) ?? 0,
      warningCount: _asInt(json['warning_count']) ?? 0,
      validMeterIds: (json['valid_meter_ids'] as List<dynamic>? ?? const [])
          .map(_asInt)
          .whereType<int>()
          .toList(),
      invalidMeterIds: (json['invalid_meter_ids'] as List<dynamic>? ?? const [])
          .map(_asInt)
          .whereType<int>()
          .toList(),
      byCode: byCodeMap,
      items: (json['items'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(MeterValidationIssue.fromJson)
          .toList(),
    );
  }
}

class MeterGisBatchModel {
  final int id;
  final String kind;
  final String? period;
  final String? fileName;
  final int filesCount;
  final int rowsTotal;
  final int rowsOk;
  final int rowsError;
  final bool dryRun;
  final Map<String, dynamic>? summary;
  final int? createdBy;
  final String? createdAt;

  const MeterGisBatchModel({
    required this.id,
    required this.kind,
    this.period,
    this.fileName,
    this.filesCount = 1,
    this.rowsTotal = 0,
    this.rowsOk = 0,
    this.rowsError = 0,
    this.dryRun = false,
    this.summary,
    this.createdBy,
    this.createdAt,
  });

  factory MeterGisBatchModel.fromJson(Map<String, dynamic> json) {
    return MeterGisBatchModel(
      id: _asInt(json['id']) ?? 0,
      kind: _asStr(json['kind']) ?? '',
      period: _asStr(json['period']),
      fileName: _asStr(json['file_name']),
      filesCount: _asInt(json['files_count']) ?? 1,
      rowsTotal: _asInt(json['rows_total']) ?? 0,
      rowsOk: _asInt(json['rows_ok']) ?? 0,
      rowsError: _asInt(json['rows_error']) ?? 0,
      dryRun: _asBool(json['dry_run']),
      summary: json['summary'] is Map
          ? Map<String, dynamic>.from(json['summary'] as Map)
          : null,
      createdBy: _asInt(json['created_by']),
      createdAt: _asStr(json['created_at']),
    );
  }
}

class MeterGisImportRow {
  final int row;
  final String? sheet;
  final String status;
  final int? meterId;
  final int? entityId;
  final String message;

  const MeterGisImportRow({
    required this.row,
    this.sheet,
    required this.status,
    this.meterId,
    this.entityId,
    this.message = '',
  });

  factory MeterGisImportRow.fromJson(Map<String, dynamic> json) {
    return MeterGisImportRow(
      row: _asInt(json['row']) ?? 0,
      sheet: _asStr(json['sheet']),
      status: _asStr(json['status']) ?? '',
      meterId: _asInt(json['meter_id']),
      entityId: _asInt(json['entity_id']),
      message: _asStr(json['message']) ?? '',
    );
  }
}

class MeterGisImportReport {
  final String kind;
  final bool dryRun;
  final int? batchId;
  final String? fileName;
  final int created;
  final int updated;
  final int skipped;
  final int errorsTotal;
  final List<String> errors;
  final int warningsTotal;
  final List<String> warnings;
  final int rowsTotal;
  final List<MeterGisImportRow> rows;

  const MeterGisImportReport({
    required this.kind,
    required this.dryRun,
    this.batchId,
    this.fileName,
    this.created = 0,
    this.updated = 0,
    this.skipped = 0,
    this.errorsTotal = 0,
    this.errors = const [],
    this.warningsTotal = 0,
    this.warnings = const [],
    this.rowsTotal = 0,
    this.rows = const [],
  });

  factory MeterGisImportReport.fromJson(Map<String, dynamic> json) {
    return MeterGisImportReport(
      kind: _asStr(json['kind']) ?? '',
      dryRun: _asBool(json['dry_run'], fallback: true),
      batchId: _asInt(json['batch_id']),
      fileName: _asStr(json['file_name']),
      created: _asInt(json['created']) ?? 0,
      updated: _asInt(json['updated']) ?? 0,
      skipped: _asInt(json['skipped']) ?? 0,
      errorsTotal: _asInt(json['errors_total']) ?? 0,
      errors: _asStringList(json['errors']),
      warningsTotal: _asInt(json['warnings_total']) ?? 0,
      warnings: _asStringList(json['warnings']),
      rowsTotal: _asInt(json['rows_total']) ?? 0,
      rows: (json['rows'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(MeterGisImportRow.fromJson)
          .toList(),
    );
  }
}

class MeterGisManualAction {
  final int meterId;
  final String actionKind; // archive_in_gis | fix_gis_error | locked_key_changed
  final String serialNumber;
  final String? gisMeterNumber;
  final String status;
  final String? archiveDate;
  final String? archiveReason;
  final String gisSyncStatus;
  final String? gisStatusText;
  final int? locationId;
  final String? locationName;
  final String? accountNumber;
  final String instruction;

  const MeterGisManualAction({
    required this.meterId,
    required this.actionKind,
    required this.serialNumber,
    this.gisMeterNumber,
    required this.status,
    this.archiveDate,
    this.archiveReason,
    required this.gisSyncStatus,
    this.gisStatusText,
    this.locationId,
    this.locationName,
    this.accountNumber,
    required this.instruction,
  });

  factory MeterGisManualAction.fromJson(Map<String, dynamic> json) {
    return MeterGisManualAction(
      meterId: _asInt(json['meter_id']) ?? 0,
      actionKind: _asStr(json['action_kind']) ?? '',
      serialNumber: _asStr(json['serial_number']) ?? '',
      gisMeterNumber: _asStr(json['gis_meter_number']),
      status: _asStr(json['status']) ?? 'active',
      archiveDate: _asStr(json['archive_date']),
      archiveReason: _asStr(json['archive_reason']),
      gisSyncStatus: _asStr(json['gis_sync_status']) ?? '',
      gisStatusText: _asStr(json['gis_status_text']),
      locationId: _asInt(json['location_id']),
      locationName: _asStr(json['location_name']),
      accountNumber: _asStr(json['account_number']),
      instruction: _asStr(json['instruction']) ?? '',
    );
  }
}

class MeterGisTemplateInfo {
  final String kind;
  final String title;
  final String template;
  final bool available;
  final String? type;
  final String? version;

  const MeterGisTemplateInfo({
    required this.kind,
    required this.title,
    required this.template,
    this.available = false,
    this.type,
    this.version,
  });

  factory MeterGisTemplateInfo.fromJson(Map<String, dynamic> json) {
    return MeterGisTemplateInfo(
      kind: _asStr(json['kind']) ?? '',
      title: _asStr(json['title']) ?? '',
      template: _asStr(json['template']) ?? '',
      available: _asBool(json['available']),
      type: _asStr(json['type']),
      version: _asStr(json['version']),
    );
  }
}

class MeterExportDownloadResult {
  final Uint8List bytes;
  final String fileName;
  final String mimeType;
  final int? batchId;
  final int rowsCount;
  final int filesCount;

  const MeterExportDownloadResult({
    required this.bytes,
    required this.fileName,
    required this.mimeType,
    this.batchId,
    this.rowsCount = 0,
    this.filesCount = 1,
  });
}

class MeterReplaceResult {
  final MeterModel oldMeter;
  final MeterModel newMeter;
  final List<MeterValueModel> finalValues;
  final List<MeterValueModel> initialValues;

  const MeterReplaceResult({
    required this.oldMeter,
    required this.newMeter,
    this.finalValues = const [],
    this.initialValues = const [],
  });

  factory MeterReplaceResult.fromJson(Map<String, dynamic> json) {
    return MeterReplaceResult(
      oldMeter: MeterModel.fromJson(json['old'] as Map<String, dynamic>),
      newMeter: MeterModel.fromJson(json['new'] as Map<String, dynamic>),
      finalValues: (json['final_values'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(MeterValueModel.fromJson)
          .toList(),
      initialValues: (json['initial_values'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(MeterValueModel.fromJson)
          .toList(),
    );
  }
}

class MeterVerifyResult {
  final MeterModel meter;
  final List<MeterValueModel> values;

  const MeterVerifyResult({
    required this.meter,
    this.values = const [],
  });

  factory MeterVerifyResult.fromJson(Map<String, dynamic> json) {
    return MeterVerifyResult(
      meter: MeterModel.fromJson(json['meter'] as Map<String, dynamic>),
      values: (json['values'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(MeterValueModel.fromJson)
          .toList(),
    );
  }
}

class MeterArchiveResult {
  final MeterModel meter;
  final List<MeterValueModel> finalValues;

  const MeterArchiveResult({
    required this.meter,
    this.finalValues = const [],
  });

  factory MeterArchiveResult.fromJson(Map<String, dynamic> json) {
    return MeterArchiveResult(
      meter: MeterModel.fromJson(json['meter'] as Map<String, dynamic>),
      finalValues: (json['final_values'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(MeterValueModel.fromJson)
          .toList(),
    );
  }
}

/// Лёгкая сводка по ИПУ лицевого счёта для чипа в шапке кассы (без перестройки всей формы).
class AccountMetersChipSummary {
  final int total;
  final int expiredCount;
  final int expiringCount;

  const AccountMetersChipSummary({
    required this.total,
    this.expiredCount = 0,
    this.expiringCount = 0,
  });

  int get alertCount => expiredCount + expiringCount;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is AccountMetersChipSummary &&
          total == other.total &&
          expiredCount == other.expiredCount &&
          expiringCount == other.expiringCount);

  @override
  int get hashCode => Object.hash(total, expiredCount, expiringCount);
}
