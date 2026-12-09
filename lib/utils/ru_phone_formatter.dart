import 'package:flutter/services.dart';

/// Нормализует российский номер телефона для сохранения в API (`+7XXXXXXXXXX`).
///
/// Возвращает `null`, если строка пуста. Если в строке 10 цифр или 11 цифр с
/// ведущей `7`/`8` — приводит к `+7XXXXXXXXXX`.
String? normalizeRuPhoneForApi(String? raw) {
  if (raw == null) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  var digits = trimmed.replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.isEmpty) return null;
  if (digits.length == 11 && digits.startsWith('8')) {
    digits = '7${digits.substring(1)}';
  } else if (digits.length == 10) {
    digits = '7$digits';
  } else if (digits.length == 12 &&
      digits.startsWith('7') &&
      (digits[1] == '7' || digits[1] == '8')) {
    digits = '7${digits.substring(2)}';
  }
  return '+$digits';
}

/// Форматирует номер телефона для отображения (`+7 (988) 208-88-88`).
String formatRuPhoneDisplay(String? raw) {
  if (raw == null || raw.trim().isEmpty) return '';
  var digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.isEmpty) return '';

  if (digits.length == 12 &&
      digits.startsWith('7') &&
      (digits[1] == '7' || digits[1] == '8')) {
    digits = '7${digits.substring(2)}';
  }

  String national;
  if (digits.length == 11 && (digits.startsWith('7') || digits.startsWith('8'))) {
    national = digits.substring(1);
  } else if (digits.length == 10) {
    national = digits;
  } else if (digits.length < 10 &&
      (digits.startsWith('7') || digits.startsWith('8'))) {
    national = digits.substring(1);
  } else if (digits.length < 10) {
    national = digits;
  } else {
    return raw.trim();
  }

  return _formatNationalDigits(national);
}

/// Валидатор опционального поля российского телефона (пустое поле допустимо).
String? validateRuPhoneOptional(String? value) {
  final s = value?.trim() ?? '';
  if (s.isEmpty) return null;
  final digits = s.replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.length == 11 && (digits.startsWith('7') || digits.startsWith('8'))) {
    return null;
  }
  if (digits.length == 10) return null;
  return 'Укажите полный номер (+7 XXX XXX-XX-XX)';
}

String _formatNationalDigits(String national) {
  final n = national.length > 10 ? national.substring(0, 10) : national;
  if (n.isEmpty) return '+7';
  final buf = StringBuffer('+7 (');
  for (var i = 0; i < n.length; i++) {
    if (i == 3) buf.write(') ');
    if (i == 6) buf.write('-');
    if (i == 8) buf.write('-');
    buf.write(n[i]);
  }
  return buf.toString();
}

/// Автоформатирование российского номера телефона при вводе и вставке:
/// - `9882088888` → `+7 (988) 208-88-88`
/// - `89888888888` → `+7 (988) 888-88-88`
/// - `+79888888888` / `79888888888` → `+7 (988) 888-88-88`
/// - Беспрепятственное удаление Backspace через дефисы/скобки вплоть до пустой строки.
class RuPhoneInputFormatter extends TextInputFormatter {
  const RuPhoneInputFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final newText = newValue.text;
    final oldText = oldValue.text;
    final isDeleting = newText.length < oldText.length;

    if (newText.trim().isEmpty) {
      return const TextEditingValue(
        text: '',
        selection: TextSelection.collapsed(offset: 0),
      );
    }

    final rawNewDigits = newText.replaceAll(RegExp(r'[^0-9]'), '');
    final rawOldDigits = oldText.replaceAll(RegExp(r'[^0-9]'), '');

    // Если пользователь нажал Backspace на «+7» (остался «+» без цифр) — очищаем поле.
    if (rawNewDigits.isEmpty) {
      if (isDeleting) {
        return const TextEditingValue(
          text: '',
          selection: TextSelection.collapsed(offset: 0),
        );
      }
      if (newText.contains('+')) {
        return const TextEditingValue(
          text: '+7',
          selection: TextSelection.collapsed(offset: 2),
        );
      }
      return oldValue;
    }

    // Разбираем национальные цифры (до 10 цифр после кода страны +7)
    var national = _toNational(rawNewDigits);
    final oldNational = _toNational(rawOldDigits);

    // Вычисляем, сколько национальных цифр было до курсора в новом вводе
    final cursorOffset = newValue.selection.end.clamp(0, newText.length);
    final digitsBeforeCursor =
        newText.substring(0, cursorOffset).replaceAll(RegExp(r'[^0-9]'), '');
    var targetNationalIndex = _nationalCountBeforeCursor(
      rawNewDigits,
      digitsBeforeCursor,
    );

    // Если пользователь удалил только разделитель (`-`, `)`, пробел) через Backspace —
    // удаляем цифру слева от него, чтобы курсор не застревал.
    if (isDeleting &&
        oldValue.selection.isCollapsed &&
        newValue.selection.isCollapsed &&
        national == oldNational) {
      if (national.isEmpty) {
        return const TextEditingValue(
          text: '',
          selection: TextSelection.collapsed(offset: 0),
        );
      }
      final removeIdx = (targetNationalIndex - 1).clamp(0, national.length - 1);
      national =
          national.substring(0, removeIdx) + national.substring(removeIdx + 1);
      targetNationalIndex = removeIdx;
    }

    // Если удалили последнюю цифру кода страны (`+7` -> ``), даём очистить поле
    if (isDeleting && rawOldDigits == '7' && rawNewDigits.isEmpty) {
      return const TextEditingValue(
        text: '',
        selection: TextSelection.collapsed(offset: 0),
      );
    }

    final formatted = _formatNationalDigits(national);
    final newCursor = _cursorOffsetForNationalIndex(
      formatted,
      targetNationalIndex.clamp(0, national.length),
    );

    return TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: newCursor),
    );
  }

  static String _toNational(String digits) {
    if (digits.isEmpty) return '';
    // Вставка 8988... или 7988... после уже имеющегося +7 (12 цифр: 7 + 8/7 + 10)
    if (digits.length >= 12 &&
        digits.startsWith('7') &&
        (digits[1] == '7' || digits[1] == '8')) {
      final rest = digits.substring(2);
      return rest.length > 10 ? rest.substring(0, 10) : rest;
    }
    if (digits.startsWith('7') || digits.startsWith('8')) {
      final rest = digits.substring(1);
      return rest.length > 10 ? rest.substring(0, 10) : rest;
    }
    // Ввод сразу с 9 (например `9882088888`) -> национальные цифры как есть, +7 подставится спереди
    return digits.length > 10 ? digits.substring(0, 10) : digits;
  }

  static int _nationalCountBeforeCursor(
    String allDigits,
    String digitsBeforeCursor,
  ) {
    if (digitsBeforeCursor.isEmpty) return 0;
    if (allDigits.length >= 12 &&
        allDigits.startsWith('7') &&
        (allDigits[1] == '7' || allDigits[1] == '8')) {
      return (digitsBeforeCursor.length - 2).clamp(0, 10);
    }
    if (allDigits.startsWith('7') || allDigits.startsWith('8')) {
      return (digitsBeforeCursor.length - 1).clamp(0, 10);
    }
    return digitsBeforeCursor.length.clamp(0, 10);
  }

  static int _cursorOffsetForNationalIndex(String formatted, int nationalIdx) {
    if (nationalIdx <= 0) {
      // Если есть открывающая скобка `+7 (` и национальные цифры — ставим после `+7 (` или после `+7`
      return formatted.startsWith('+7 (') ? 4 : formatted.length;
    }
    var seenDigits = 0;
    for (var i = 0; i < formatted.length; i++) {
      final code = formatted.codeUnitAt(i);
      if (code >= 48 && code <= 57) {
        seenDigits++;
        // Первая цифра в `formatted` — это `7` из `+7`, национальные начинаются со 2-й цифры.
        if (seenDigits - 1 == nationalIdx) {
          return i + 1;
        }
      }
    }
    return formatted.length;
  }
}
