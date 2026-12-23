// Единое форматирование сумм, периодов, дат и плюрализации в биллинге и кассе.

const List<String> monthsRu = [
  '',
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

const List<String> monthsRuGen = [
  '',
  'Января',
  'Февраля',
  'Марта',
  'Апреля',
  'Мая',
  'Июня',
  'Июля',
  'Августа',
  'Сентября',
  'Октября',
  'Ноября',
  'Декабря',
];

/// Подпись месяца в родительном падеже: `Ноября 2026` (для «в счёт Ноября 2026»).
String? formatPeriodGenitiveRu(DateTime? d, {String? fallbackLabel}) {
  if (d != null && d.month >= 1 && d.month <= 12) {
    return '${monthsRuGen[d.month]} ${d.year}';
  }
  if (fallbackLabel != null && fallbackLabel.trim().isNotEmpty) {
    final parts = fallbackLabel.trim().split(RegExp(r'\s+'));
    if (parts.length == 2) {
      final low = parts[0].toLowerCase();
      for (var m = 1; m <= 12; m++) {
        if (monthsRu[m].toLowerCase() == low) {
          return '${monthsRuGen[m]} ${parts[1]}';
        }
      }
    }
    return fallbackLabel;
  }
  return null;
}

const List<String> shortMonthsRu = [
  '',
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

/// Форматирует число с пробелом на разрядах и запятой на копейках: `12 500,50`.
/// Если [trimZeroCents] == true, целое число выводится без `,00` (`12 500`).
String formatMoneyNumber(
  num value, {
  bool showSign = false,
  bool trimZeroCents = false,
}) {
  final d = value.toDouble();
  final isNeg = d < -0.0049;
  final absVal = d.abs();
  final rounded = (absVal * 100).round();
  final whole = rounded ~/ 100;
  final cents = rounded % 100;

  final wholeStr = _groupThousands(whole);
  final sign = isNeg ? '−' : (showSign && rounded > 0 ? '+' : '');
  if (trimZeroCents && cents == 0) {
    return '$sign$wholeStr';
  }
  final centsStr = cents.toString().padLeft(2, '0');
  return '$sign$wholeStr,$centsStr';
}

/// Форматирует сумму в рублях: `12 500,50 ₽`.
String formatRub(
  num value, {
  bool showSign = false,
  bool trimZeroCents = false,
}) {
  return '${formatMoneyNumber(value, showSign: showSign, trimZeroCents: trimZeroCents)} ₽';
}

/// Суммы в карточках и диалогах не должны переноситься между разрядами
/// или перед знаком рубля. В текстовых выгрузках сохраняем обычные пробелы.
String formatMoneyNumberForUi(
  num value, {
  bool showSign = false,
  bool trimZeroCents = false,
}) => formatMoneyNumber(
  value,
  showSign: showSign,
  trimZeroCents: trimZeroCents,
).replaceAll(' ', '\u00A0');

String formatRubForUi(
  num value, {
  bool showSign = false,
  bool trimZeroCents = false,
}) => '${formatMoneyNumberForUi(value, showSign: showSign, trimZeroCents: trimZeroCents)}\u00A0₽';

/// Компактный формат для совместимости с legacy-бэйджами и тестами
/// (`500 ₽`, `2000 ₽`, `1500.50 ₽` — без разрядных пробелов).
String formatLegacyCompactNum(num value) {
  final d = value.toDouble();
  if ((d - d.roundToDouble()).abs() < 0.005) {
    return d.round().toString();
  }
  return d.toStringAsFixed(2);
}

String formatLegacyCompactRub(num value) => '${formatLegacyCompactNum(value)} ₽';

String _groupThousands(int whole) {
  final s = whole.toString();
  if (s.length <= 3) return s;
  final buf = StringBuffer();
  final rem = s.length % 3;
  if (rem > 0) {
    buf.write(s.substring(0, rem));
    if (s.length > rem) buf.write(' ');
  }
  for (var i = rem; i < s.length; i += 3) {
    buf.write(s.substring(i, i + 3));
    if (i + 3 < s.length) buf.write(' ');
  }
  return buf.toString();
}

/// Парсит денежную строку с точкой или запятой (`"1 250,50"` -> `1250.5`).
double? parseMoneyInput(String raw) {
  final cleaned = raw
      .replaceAll('\u00A0', '')
      .replaceAll(' ', '')
      .replaceAll(',', '.')
      .replaceAll('−', '-')
      .trim();
  if (cleaned.isEmpty) return null;
  final v = double.tryParse(cleaned);
  if (v == null || !v.isFinite) return null;
  return v;
}

/// `2026-10-01` -> `Октябрь 2026`.
String formatPeriodRu(String? iso) {
  if (iso == null || iso.trim().isEmpty) return '—';
  final dt = DateTime.tryParse(iso.trim());
  if (dt == null) return iso;
  return '${monthsRu[dt.month]} ${dt.year}';
}

/// `2026-10-01` -> `Окт 2026`.
String formatShortPeriodRu(String? iso) {
  if (iso == null || iso.trim().isEmpty) return '—';
  final dt = DateTime.tryParse(iso.trim());
  if (dt == null) return iso;
  return '${shortMonthsRu[dt.month]} ${dt.year}';
}

/// `2026-10-15` -> `15.10.2026`.
String formatDateRu(String? iso) {
  if (iso == null || iso.trim().isEmpty) return '—';
  final dt = DateTime.tryParse(iso.trim());
  if (dt == null) return iso;
  final d = dt.day.toString().padLeft(2, '0');
  final m = dt.month.toString().padLeft(2, '0');
  return '$d.$m.${dt.year}';
}

/// `2026-10-15T14:05:00` -> `15.10.2026 14:05`.
String formatDateTimeRu(String? iso) {
  if (iso == null || iso.trim().isEmpty) return '';
  final dt = DateTime.tryParse(iso.trim());
  if (dt == null) return iso;
  final local = dt.isUtc ? dt.toLocal() : dt;
  final d = local.day.toString().padLeft(2, '0');
  final m = local.month.toString().padLeft(2, '0');
  final h = local.hour.toString().padLeft(2, '0');
  final min = local.minute.toString().padLeft(2, '0');
  return '$d.$m.${local.year} $h:$min';
}

/// Склонение русских существительных: `pluralRu(2, 'запись', 'записи', 'записей')`.
String pluralRu(int count, String one, String few, String many) {
  final n = count.abs() % 100;
  final n1 = n % 10;
  if (n > 10 && n < 20) return '$count $many';
  if (n1 > 1 && n1 < 5) return '$count $few';
  if (n1 == 1) return '$count $one';
  return '$count $many';
}
