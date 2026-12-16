/// Правила заполнения полей ГИС ЖКХ — из «Описание полей шаблона импорта
/// сведений о МКД-16.8.0.0».
///
/// Портал проверяет формат на своей стороне и отклоняет строку целиком,
/// причём в ответе приходит код вроде INT004144 без имени поля. Поэтому
/// формат проверяется здесь, при вводе: «1,5» в площади или семизначный
/// ОКТМО должны быть видны оператору сразу, а не через сутки после
/// загрузки файла в личный кабинет.
///
/// Функции чистые и возвращают текст ошибки или null — их используют и
/// `validator` у полей, и тесты.
library;

import 'package:flutter/services.dart';

/// Год ввода в эксплуатацию: «возможные значения с 1600 по 2215».
const gisYearMin = 1600;
const gisYearMax = 2215;

/// «Целое — заполняется целым числом, не более 9 символов».
const gisMaxIntDigits = 9;

/// Площади: «положительные десятичные числа, 25 знаков, включая 4 после
/// запятой».
const gisMaxAreaFractionDigits = 4;
const gisMaxAreaIntDigits = 21;

/// Строковые поля расширенных сведений: «не более 2500 символов».
const gisMaxStringLength = 2500;

/// ОКТМО: «цифровое поле, ОКТМО нижнего уровня, 8 или 11 символов».
///
/// Excel хранит код числом и съедает ведущий ноль — тогда в файл уходит
/// 7 или 10 цифр, и портал отвечает ошибкой формата. Поэтому проверяем
/// именно длину, а не «похоже на число».
String? gisOktmoError(String? value) {
  final text = (value ?? '').trim();
  if (text.isEmpty) return null;
  if (!RegExp(r'^\d+$').hasMatch(text)) return 'Только цифры';
  if (text.length != 8 && text.length != 11) {
    return '8 или 11 цифр (сейчас ${text.length})';
  }
  return null;
}

/// Год: четыре цифры в допустимом диапазоне.
String? gisYearError(String? value) {
  final text = (value ?? '').trim();
  if (text.isEmpty) return null;
  final year = int.tryParse(text);
  if (year == null) return 'Год в формате ГГГГ';
  if (year < gisYearMin || year > gisYearMax) {
    return 'От $gisYearMin до $gisYearMax';
  }
  return null;
}

/// Целое число с ограничением на число цифр.
String? gisIntError(String? value, {int maxDigits = gisMaxIntDigits}) {
  final text = (value ?? '').trim();
  if (text.isEmpty) return null;
  if (!RegExp(r'^\d+$').hasMatch(text)) return 'Целое число';
  if (text.length > maxDigits) return 'Не больше $maxDigits цифр';
  return null;
}

/// Десятичное число: один разделитель, ограничения по знакам.
///
/// Разделителем принимаем и точку, и запятую: оператор набирает как
/// привычно, а к точке значение приводит сервер.
String? gisDecimalError(
  String? value, {
  int maxIntDigits = gisMaxAreaIntDigits,
  int maxFractionDigits = gisMaxAreaFractionDigits,
}) {
  final text = (value ?? '').trim();
  if (text.isEmpty) return null;
  final match = RegExp(r'^(\d+)(?:[.,](\d+))?$').firstMatch(text);
  if (match == null) return 'Число, разделитель — точка или запятая';
  if (match.group(1)!.length > maxIntDigits) {
    return 'Не больше $maxIntDigits цифр до запятой';
  }
  final fraction = match.group(2);
  if (fraction != null && fraction.length > maxFractionDigits) {
    return 'Не больше $maxFractionDigits знаков после запятой';
  }
  return null;
}

/// Идентификатор дома по ФИАС: «строковое поле, 36 символов».
String? gisGuidError(String? value) {
  final text = (value ?? '').trim();
  if (text.isEmpty) return null;
  if (!RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-'
    r'[0-9a-fA-F]{12}$',
  ).hasMatch(text)) {
    return '36 символов вида 0a1b2c3d-...';
  }
  return null;
}

/// Дата для портала — строго «ДД.ММ.ГГГГ».
String? gisDateError(String? value) {
  final text = (value ?? '').trim();
  if (text.isEmpty) return null;
  return parseGisDate(text) == null ? 'Дата в формате ДД.ММ.ГГГГ' : null;
}

/// Разбор даты поля ГИС.
///
/// Понимает и «ДД.ММ.ГГГГ» (то, что уходит в портал), и «ГГГГ-ММ-ДД»:
/// вторым форматом даты приходят от сервера, и календарь должен
/// открываться на уже сохранённом значении, а не на сегодняшнем дне.
DateTime? parseGisDate(String? value) {
  final text = (value ?? '').trim();
  if (text.isEmpty) return null;

  final dotted = RegExp(r'^(\d{1,2})\.(\d{1,2})\.(\d{4})$').firstMatch(text);
  if (dotted != null) {
    return _buildDate(
      int.parse(dotted.group(3)!),
      int.parse(dotted.group(2)!),
      int.parse(dotted.group(1)!),
    );
  }

  final iso = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})').firstMatch(text);
  if (iso != null) {
    return _buildDate(
      int.parse(iso.group(1)!),
      int.parse(iso.group(2)!),
      int.parse(iso.group(3)!),
    );
  }
  return null;
}

/// Дата, которой не существует («31.02.2024»), — это ошибка ввода.
/// DateTime такую молча переносит на 2 марта, поэтому сверяем части.
DateTime? _buildDate(int year, int month, int day) {
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  final date = DateTime(year, month, day);
  if (date.year != year || date.month != month || date.day != day) return null;
  return date;
}

/// Дата в том виде, в котором её ждёт портал.
String formatGisDate(DateTime date) =>
    '${date.day.toString().padLeft(2, '0')}.'
    '${date.month.toString().padLeft(2, '0')}.'
    '${date.year}';

/// Только цифры, не длиннее `maxDigits`.
List<TextInputFormatter> gisIntFormatters(int maxDigits) => [
      FilteringTextInputFormatter.digitsOnly,
      LengthLimitingTextInputFormatter(maxDigits),
    ];

/// Десятичное число: цифры и ОДИН разделитель.
///
/// Простой `allow(RegExp(r'[0-9.,]'))` пропускает «1.2.3» и «,,» —
/// такое значение портал отклонит, а оператор увидит отказ только из
/// личного кабинета.
class GisDecimalFormatter extends TextInputFormatter {
  final int maxIntDigits;
  final int maxFractionDigits;

  const GisDecimalFormatter({
    this.maxIntDigits = gisMaxAreaIntDigits,
    this.maxFractionDigits = gisMaxAreaFractionDigits,
  });

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final text = newValue.text;
    if (text.isEmpty) return newValue;
    final match = RegExp(r'^(\d*)(?:([.,])(\d*))?$').firstMatch(text);
    if (match == null) return oldValue;
    if (match.group(1)!.length > maxIntDigits) return oldValue;
    final fraction = match.group(3);
    if (fraction != null && fraction.length > maxFractionDigits) {
      return oldValue;
    }
    return newValue;
  }
}

/// Число из поля ввода: запятая — такой же разделитель, как точка.
///
/// `double.tryParse('150,5')` возвращает null, и площадь, набранная с
/// запятой, молча не сохранялась.
double? parseGisDecimal(String? value) {
  final text = (value ?? '').trim();
  if (text.isEmpty) return null;
  return double.tryParse(text.replaceAll(',', '.'));
}

/// ИЖКУ состоит из ЕЛС и двухзначного номера услуги.
String? gisJkuError(String? value) {
  final text = (value ?? '').trim().toUpperCase();
  if (text.isEmpty || RegExp(r'^[0-9]{2}[АВЕКМНОРСТУХ]{2}[0-9]{6}-[0-9]{2}$').hasMatch(text)) {
    return null;
  }
  return 'Формат 75НЕ533315-01, буквы кириллицей';
}

bool gisTenantAllowed(String? type) =>
    !const {'ЛС ТКО', 'ЛС КР', 'ЛС ОГВ/ОМС'}.contains(type);

String? gisAccountAreaError(String? value, String? type) {
  final error = gisDecimalError(value, maxIntDigits: 16);
  if (error != null) return error;
  if ((type == null || type == 'ЛС УО') && (parseGisDecimal(value) ?? 0) <= 0) {
    return 'Для ЛС УО укажите общую площадь больше нуля';
  }
  return null;
}

String? gisShareError(String? value) {
  final text = value?.trim() ?? '';
  if (text.isEmpty) return null;
  final amount = parseGisDecimal(text);
  if (amount == null || amount < 1 || amount > 100 ||
      amount != amount.truncateToDouble()) {
    return 'Доля должна быть целым числом от 1 до 100';
  }
  return null;
}

String? gisEgrpError(String? conditional, String? number, String? date) {
  final code = conditional?.trim() ?? '';
  final registration = number?.trim() ?? '';
  final when = date?.trim() ?? '';
  if (code.length > 255) return 'Условный номер ЕГРП до 255 символов';
  if (registration.length > 45) return 'Номер регистрации до 45 символов';
  if (registration.isEmpty != when.isEmpty) {
    return 'Укажите номер и дату регистрации вместе или оставьте только условный номер';
  }
  return gisDateError(when);
}
