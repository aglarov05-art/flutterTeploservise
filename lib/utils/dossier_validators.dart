/// Клиентские валидаторы и форматтеры полей досье жильца.
///
/// Все проверки срабатывают ТОЛЬКО если поле непустое — это позволяет
/// сохранять анкету частично и дозаполнять данные позже.
class DossierValidators {
  DossierValidators._();

  static String digitsOnly(String input) =>
      input.replaceAll(RegExp(r'\D'), '');

  /// Форматирует 11 цифр СНИЛС в `XXX-XXX-XXX XX`.
  static String formatSnils(String input) {
    final d = digitsOnly(input);
    if (d.length != 11) return input.trim();
    return '${d.substring(0, 3)}-${d.substring(3, 6)}-${d.substring(6, 9)} ${d.substring(9)}';
  }

  /// Проверяет СНИЛС (если заполнен): 11 цифр + контрольная сумма ПФР.
  static String? validateSnils(String? value) {
    final raw = value?.trim() ?? '';
    if (raw.isEmpty) return null;
    final d = digitsOnly(raw);
    if (d.length != 11) {
      return 'СНИЛС: 11 цифр (формат XXX-XXX-XXX XX)';
    }
    final numPart = int.parse(d.substring(0, 9));
    final control = int.parse(d.substring(9));
    if (numPart > 1001998) {
      var sum = 0;
      for (var i = 0; i < 9; i++) {
        sum += int.parse(d[i]) * (9 - i);
      }
      int expected;
      if (sum < 100) {
        expected = sum;
      } else if (sum == 100 || sum == 101) {
        expected = 0;
      } else {
        expected = sum % 101;
        if (expected == 100) expected = 0;
      }
      if (expected != control) {
        return 'Неверная контрольная сумма СНИЛС';
      }
    }
    return null;
  }

  /// Проверяет ИНН физического лица (если заполнен): 12 цифр + 2 контрольные цифры.
  static String? validateInn(String? value) {
    final raw = value?.trim() ?? '';
    if (raw.isEmpty) return null;
    final d = digitsOnly(raw);
    if (d.length != 12) {
      return 'ИНН физлица должен содержать 12 цифр';
    }
    const w11 = [7, 2, 4, 10, 3, 5, 9, 4, 6, 8];
    const w12 = [3, 7, 2, 4, 10, 3, 5, 9, 4, 6, 8];
    var s11 = 0;
    for (var i = 0; i < 10; i++) {
      s11 += int.parse(d[i]) * w11[i];
    }
    final d11 = (s11 % 11) % 10;
    var s12 = 0;
    for (var i = 0; i < 11; i++) {
      s12 += int.parse(d[i]) * w12[i];
    }
    final d12 = (s12 % 11) % 10;
    if (d11 != int.parse(d[10]) || d12 != int.parse(d[11])) {
      return 'Неверная контрольная сумма ИНН';
    }
    return null;
  }

  static String? validatePassportSeries(String? value) {
    final raw = value?.trim() ?? '';
    if (raw.isEmpty) return null;
    if (digitsOnly(raw).length != 4) return 'Серия: 4 цифры';
    return null;
  }

  static String? validatePassportNumber(String? value) {
    final raw = value?.trim() ?? '';
    if (raw.isEmpty) return null;
    if (digitsOnly(raw).length != 6) return 'Номер: 6 цифр';
    return null;
  }

  static String? validateDeptCode(String? value) {
    final raw = value?.trim() ?? '';
    if (raw.isEmpty) return null;
    if (digitsOnly(raw).length != 6) return 'Код: 6 цифр (XXX-XXX)';
    return null;
  }

  static String? validateShare(String? value) {
    final raw = value?.trim() ?? '';
    if (raw.isEmpty) return null;
    final norm = raw.replaceAll(',', '.').replaceAll(' ', '');
    if (norm.contains('/')) {
      final parts = norm.split('/');
      if (parts.length != 2) return 'Формат: 1/1, 1/2';
      final numVal = double.tryParse(parts[0]);
      final denVal = double.tryParse(parts[1]);
      if (numVal == null || denVal == null || denVal <= 0 || numVal <= 0 || numVal > denVal) {
        return 'Некорректная дробь (например 1/2)';
      }
      return null;
    }
    final v = double.tryParse(norm.replaceAll('%', ''));
    if (v == null || v <= 0) return 'Формат: 1/1, 1/2 или 0.5';
    final ratio = norm.endsWith('%') ? v / 100.0 : v;
    if (ratio <= 0 || ratio > 1.0) return 'Доля должна быть от 0 до 1';
    return null;
  }

  static String? validateEmail(String? value) {
    final raw = value?.trim() ?? '';
    if (raw.isEmpty) return null;
    if (!raw.contains('@') || !raw.contains('.')) return 'Некорректный email';
    return null;
  }
}
