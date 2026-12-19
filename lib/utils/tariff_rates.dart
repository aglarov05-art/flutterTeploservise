/// Утилиты для тарифов с помесячными ставками (`monthly_rates`).
library;

const List<String> tariffMonthShortNames = [
  'Янв',
  'Фев',
  'Мар',
  'Апр',
  'Май',
  'Июн',
  'Июл',
  'Авг',
  'Сен',
  'Окт',
  'Ноя',
  'Дек',
];

const List<String> tariffMonthNames = [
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

/// Парсит `monthly_rates` из ответа API (`{'1': 60, ...}`) в `{1: 60.0, ...}`.
/// Возвращает `null`, если помесячных ставок нет или словарь пустой.
Map<int, double>? parseMonthlyRates(Object? raw) {
  if (raw is! Map || raw.isEmpty) return null;
  final out = <int, double>{};
  for (final entry in raw.entries) {
    final month = int.tryParse(entry.key.toString().trim());
    if (month == null || month < 1 || month > 12) continue;
    final val = entry.value is num
        ? (entry.value as num).toDouble()
        : double.tryParse(entry.value.toString().replaceAll(',', '.').trim());
    if (val != null && val.isFinite && val > 0) {
      out[month] = val;
    }
  }
  return out.isEmpty ? null : out;
}

/// Сериализует `{1: 60.0, ...}` в JSON-формат API `{'1': 60.0, ...}`.
Map<String, double>? serializeMonthlyRates(Map<int, double> rates) {
  final out = <String, double>{};
  for (var m = 1; m <= 12; m++) {
    final v = rates[m];
    if (v != null && v.isFinite && v > 0) {
      out['$m'] = v;
    }
  }
  return out.isEmpty ? null : out;
}

/// Ставка тарифа на конкретный календарный месяц (1..12).
///
/// Для обычного тарифа (`monthly_rates == null`) возвращает базовую `rate`.
/// Для помесячного возвращает ставку указанного месяца или `0.0`, если месяц
/// не задан (в несезонные месяцы услуга не начисляется).
double resolveTariffRate(Map<String, dynamic>? tariff, int month) {
  if (tariff == null) return 0.0;
  final monthly = parseMonthlyRates(tariff['monthly_rates']);
  if (monthly != null) {
    return monthly[month] ?? 0.0;
  }
  final raw = tariff['rate'];
  final base = raw is num
      ? raw.toDouble()
      : double.tryParse('${raw ?? ''}'.replaceAll(',', '.')) ?? 0.0;
  return base.isFinite && base > 0 ? base : 0.0;
}

/// Средняя ставка по активным месяцам — используется как fallback-значение `rate`.
double meanMonthlyRate(Map<int, double> rates) {
  final active = rates.values.where((v) => v.isFinite && v > 0).toList();
  if (active.isEmpty) return 0.0;
  final avg = active.reduce((a, b) => a + b) / active.length;
  return (avg * 100).round() / 100;
}

String formatTariffRateCompact(double value) {
  if (value == value.roundToDouble()) return value.toInt().toString();
  final fixed = value.toStringAsFixed(2);
  return fixed.endsWith('0') ? value.toStringAsFixed(1) : fixed;
}

/// Заголовок ставки в карточке: `50 – 60 ₽` для разных помесячных ставок или `55.00 ₽`.
String formatTariffHeadline(Map<String, dynamic> tariff) {
  final monthly = parseMonthlyRates(tariff['monthly_rates']);
  if (monthly != null && monthly.isNotEmpty) {
    final values = monthly.values.toList()..sort();
    final minVal = values.first;
    final maxVal = values.last;
    if ((maxVal - minVal).abs() < 0.0001) {
      return '${minVal.toStringAsFixed(2)} ₽';
    }
    return '${formatTariffRateCompact(minVal)} – ${formatTariffRateCompact(maxVal)} ₽';
  }
  final raw = tariff['rate'];
  final rate = raw is num
      ? raw.toDouble()
      : double.tryParse('${raw ?? ''}') ?? 0.0;
  return '${rate.toStringAsFixed(2)} ₽';
}

/// Упорядоченный список пар `(короткий месяц, форматированная ставка)` для отображения.
List<({int month, String label, double rate})> sortedMonthlyRateEntries(
  Map<int, double> rates,
) {
  final out = <({int month, String label, double rate})>[];
  for (var m = 1; m <= 12; m++) {
    final v = rates[m];
    if (v != null && v > 0) {
      out.add((month: m, label: tariffMonthShortNames[m - 1], rate: v));
    }
  }
  return out;
}
