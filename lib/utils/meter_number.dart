/// Фиксированная десятичная арифметика на `BigInt` (масштаб 10⁷) для показаний
/// приборов учёта, объёмов и коэффициентов трансформации.
///
/// Полностью исключает `double` и ошибки округления IEEE-754.
/// Зеркалирует серверную логику (`app/services/meters/domain.py` и `gis_format.py`).
library;

enum MeterDeltaErrorCode {
  negativeValue,
  decreased,
  rolloverDigitsRequired,
  rolloverDigitsTooSmall,
}

class MeterDeltaError implements Exception {
  final MeterDeltaErrorCode code;
  final String message;

  const MeterDeltaError(this.code, this.message);

  @override
  String toString() => 'MeterDeltaError(${code.name}): $message';
}

class MeterNumber implements Comparable<MeterNumber> {
  static const int scale = 7;
  static final BigInt scaleFactor = BigInt.from(10000000);
  static final BigInt _halfFactor = BigInt.from(5000000);

  static final MeterNumber zero = MeterNumber._(BigInt.zero);
  static final MeterNumber one = MeterNumber._(scaleFactor);

  /// Целое значение, умноженное на 10⁷.
  final BigInt scaled;

  const MeterNumber._(this.scaled);

  factory MeterNumber.fromScaled(BigInt scaled) => MeterNumber._(scaled);

  factory MeterNumber.fromInt(int value) =>
      MeterNumber._(BigInt.from(value) * scaleFactor);

  bool get isZero => scaled == BigInt.zero;
  bool get isNegative => scaled.isNegative;
  bool get isPositive => scaled > BigInt.zero;

  /// Разбирает строку показания (`"123.45"`, `"123,45"`, `"1 234,567"`).
  /// Возвращает `null`, если строка пустая или не соответствует формату.
  static MeterNumber? tryParse(
    String? raw, {
    int maxInt = 15,
    int maxFrac = scale,
  }) {
    if (raw == null) return null;
    try {
      return parse(raw, maxInt: maxInt, maxFrac: maxFrac);
    } on FormatException {
      return null;
    }
  }

  /// Строгий парсинг строки показания; при ошибке бросает [FormatException].
  static MeterNumber parse(
    String raw, {
    int maxInt = 15,
    int maxFrac = scale,
  }) {
    if (maxFrac < 0 || maxFrac > scale) {
      throw ArgumentError.value(maxFrac, 'maxFrac', 'Должно быть от 0 до $scale');
    }

    var s = raw
        .trim()
        .replaceAll('\u00A0', '')
        .replaceAll('\u202F', '')
        .replaceAll(' ', '')
        .replaceAll(',', '.');

    if (s.isEmpty) {
      throw const FormatException('Пустое числовое значение');
    }

    var negative = false;
    if (s.startsWith('-')) {
      negative = true;
      s = s.substring(1);
    } else if (s.startsWith('+')) {
      s = s.substring(1);
    }

    if (s.isEmpty) {
      throw FormatException('Некорректное число: "$raw"');
    }

    final parts = s.split('.');
    if (parts.length > 2) {
      throw FormatException('Несколько десятичных разделителей: "$raw"');
    }

    final rawInt = parts[0];
    final rawFrac = parts.length == 2 ? parts[1] : '';

    if (rawInt.isEmpty && rawFrac.isEmpty) {
      throw FormatException('Некорректное число: "$raw"');
    }

    final digitRe = RegExp(r'^\d*$');
    if (!digitRe.hasMatch(rawInt) || !digitRe.hasMatch(rawFrac)) {
      throw FormatException('Недопустимые символы в числе: "$raw"');
    }

    // Убираем ведущие нули в целой части для подсчёта значащих разрядов.
    final normInt = rawInt.replaceFirst(RegExp(r'^0+'), '');
    final intDigitsCount = normInt.isEmpty ? 1 : normInt.length;
    if (intDigitsCount > maxInt) {
      throw FormatException(
        'Целая часть превышает $maxInt разрядов: "$raw"',
      );
    }

    // Хвостовые нули сверх maxFrac допускаем только если значащих знаков <= maxFrac,
    // но явную запись длиннее maxFrac (например 8 знаков после запятой) отклоняем,
    // как и на сервере.
    if (rawFrac.length > maxFrac) {
      final significantFrac = rawFrac.replaceFirst(RegExp(r'0+$'), '');
      if (significantFrac.length > maxFrac) {
        throw FormatException(
          'Дробная часть превышает $maxFrac знаков: "$raw"',
        );
      }
    }

    final paddedFrac = rawFrac.length >= scale
        ? rawFrac.substring(0, scale)
        : rawFrac.padRight(scale, '0');

    final intVal = BigInt.parse(normInt.isEmpty ? '0' : normInt);
    final fracVal = BigInt.parse(paddedFrac);
    var total = intVal * scaleFactor + fracVal;
    if (negative && total != BigInt.zero) {
      total = -total;
    }
    return MeterNumber._(total);
  }

  MeterNumber operator +(MeterNumber other) =>
      MeterNumber._(scaled + other.scaled);

  MeterNumber operator -(MeterNumber other) =>
      MeterNumber._(scaled - other.scaled);

  MeterNumber operator -() => MeterNumber._(-scaled);

  /// Точное умножение с банковско-арифметическим округлением HALF_UP до 7 знаков.
  MeterNumber multiply(MeterNumber other) {
    final prod = scaled * other.scaled;
    if (prod == BigInt.zero) return zero;
    final neg = prod.isNegative;
    final absProd = prod.abs();
    final quotient = absProd ~/ scaleFactor;
    final remainder = absProd % scaleFactor;
    final rounded = remainder >= _halfFactor ? quotient + BigInt.one : quotient;
    return MeterNumber._(neg ? -rounded : rounded);
  }

  MeterNumber abs() => scaled.isNegative ? MeterNumber._(-scaled) : this;

  @override
  int compareTo(MeterNumber other) => scaled.compareTo(other.scaled);

  bool operator <(MeterNumber other) => scaled < other.scaled;
  bool operator <=(MeterNumber other) => scaled <= other.scaled;
  bool operator >(MeterNumber other) => scaled > other.scaled;
  bool operator >=(MeterNumber other) => scaled >= other.scaled;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is MeterNumber && scaled == other.scaled);

  @override
  int get hashCode => scaled.hashCode;

  /// Форматирует число в строку без лишних хвостовых нулей.
  /// `comma: true` → `"123,45"` (для отображения в UI РФ),
  /// `comma: false` → `"123.45"` (для JSON API).
  String format({
    bool comma = false,
    int minFrac = 0,
    int maxFrac = scale,
  }) {
    if (maxFrac < 0 || maxFrac > scale) {
      throw ArgumentError.value(maxFrac, 'maxFrac');
    }
    var value = scaled;
    if (maxFrac < scale) {
      final cutFactor = BigInt.from(10).pow(scale - maxFrac);
      final halfCut = cutFactor ~/ BigInt.two;
      final neg = value.isNegative;
      final absVal = value.abs();
      final q = absVal ~/ cutFactor;
      final r = absVal % cutFactor;
      final rounded = r >= halfCut ? q + BigInt.one : q;
      value = (neg ? -rounded : rounded) * cutFactor;
    }

    final neg = value.isNegative;
    final absVal = value.abs();
    final intPart = (absVal ~/ scaleFactor).toString();
    var fracPart = (absVal % scaleFactor).toString().padLeft(scale, '0');

    // Обрезаем хвостовые нули до minFrac.
    var end = maxFrac;
    while (end > minFrac && fracPart[end - 1] == '0') {
      end--;
    }
    fracPart = fracPart.substring(0, end);

    final sign = neg && absVal != BigInt.zero ? '-' : '';
    if (fracPart.isEmpty) {
      return '$sign$intPart';
    }
    final sep = comma ? ',' : '.';
    return '$sign$intPart$sep$fracPart';
  }

  /// Строка для отправки на backend (`"123.45"`).
  String toApiString() => format(comma: false);

  /// Строка для отображения пользователю (`"123,45"`).
  String toDisplayString() => format(comma: true);

  @override
  String toString() => toApiString();

  /// Расчёт расхода (Δ) по правилам `app/services/meters/domain.py`:
  /// - `volumeMode = true` → `current` (прибор с авторасчётом объёма: введено готовое потребление);
  /// - `previous == null` → `null` (нет предыдущего показания);
  /// - `current >= previous` → `(current - previous) × K_transf`;
  /// - `current < previous` и `rollover == true` →
  ///   `((10^digitCapacity - previous) + current) × K_transf`;
  /// - иначе бросает [MeterDeltaError].
  static MeterNumber? computeDelta({
    MeterNumber? previous,
    required MeterNumber current,
    MeterNumber? coeff,
    bool volumeMode = false,
    bool rollover = false,
    int? digitCapacity,
  }) {
    if (current.isNegative) {
      throw const MeterDeltaError(
        MeterDeltaErrorCode.negativeValue,
        'Показание не может быть отрицательным',
      );
    }

    final k = coeff ?? MeterNumber.one;

    if (volumeMode) {
      return current;
    }

    if (previous == null) {
      return null;
    }

    if (current >= previous) {
      return (current - previous).multiply(k);
    }

    if (!rollover) {
      throw MeterDeltaError(
        MeterDeltaErrorCode.decreased,
        'Показание (${current.toDisplayString()}) меньше предыдущего (${previous.toDisplayString()})',
      );
    }

    if (digitCapacity == null || digitCapacity < 1 || digitCapacity > 15) {
      throw const MeterDeltaError(
        MeterDeltaErrorCode.rolloverDigitsRequired,
        'Для перехода через 0 укажите разрядность счётчика (1–15)',
      );
    }

    final cap = MeterNumber._(BigInt.from(10).pow(digitCapacity) * scaleFactor);
    if (previous >= cap || current >= cap) {
      throw MeterDeltaError(
        MeterDeltaErrorCode.rolloverDigitsTooSmall,
        'Разрядность $digitCapacity слишком мала для введённых показаний',
      );
    }

    final rawDelta = (cap - previous) + current;
    return rawDelta.multiply(k);
  }
}
