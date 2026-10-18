import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/utils/gis_validators.dart';

void main() {
  group('ОКТМО — 8 или 11 цифр', () {
    test('пусто — не ошибка: поле заполняют не всегда', () {
      expect(gisOktmoError(null), isNull);
      expect(gisOktmoError('  '), isNull);
    });
    test('8 и 11 цифр проходят', () {
      expect(gisOktmoError('82701000'), isNull);
      expect(gisOktmoError('82701000001'), isNull);
    });
    test('съеденный Excel ведущий ноль виден', () {
      expect(gisOktmoError('8270100'), contains('8 или 11'));
      expect(gisOktmoError('8270100000'), contains('8 или 11'));
    });
    test('буквы не проходят', () {
      expect(gisOktmoError('8270100a'), 'Только цифры');
    });
  });

  group('Год — 1600..2215', () {
    test('границы допустимы', () {
      expect(gisYearError('1600'), isNull);
      expect(gisYearError('2215'), isNull);
    });
    test('за границами — ошибка', () {
      expect(gisYearError('1599'), contains('1600'));
      expect(gisYearError('2216'), contains('2215'));
    });
    test('не число', () => expect(gisYearError('20x0'), isNotNull));
  });

  group('Целое', () {
    test('до 9 цифр', () => expect(gisIntError('123456789'), isNull));
    test('10 цифр — ошибка', () => expect(gisIntError('1234567890'), isNotNull));
    test('свой предел', () {
      expect(gisIntError('1234', maxDigits: 3), isNotNull);
      expect(gisIntError('123', maxDigits: 3), isNull);
    });
  });

  group('Десятичное — 4 знака после запятой', () {
    test('точка и запятая равноправны', () {
      expect(gisDecimalError('150.5'), isNull);
      expect(gisDecimalError('150,5'), isNull);
    });
    test('пять знаков после запятой — ошибка', () {
      expect(gisDecimalError('1.23456'), contains('4 знак'));
    });
    test('два разделителя — ошибка', () {
      expect(gisDecimalError('1.2.3'), isNotNull);
    });
    test('парсинг с запятой не теряет значение', () {
      expect(parseGisDecimal('150,5'), 150.5);
      expect(parseGisDecimal('150.5'), 150.5);
      expect(parseGisDecimal(''), isNull);
    });
  });

  group('ФИАС', () {
    test('36 символов проходят', () {
      expect(gisGuidError('11111111-2222-3333-4444-555555555555'), isNull);
    });
    test('обрезанный — ошибка', () {
      expect(gisGuidError('11111111-2222'), isNotNull);
    });
  });

  group('Дата', () {
    test('ДД.ММ.ГГГГ — формат портала', () {
      expect(gisDateError('04.05.2011'), isNull);
      expect(parseGisDate('04.05.2011'), DateTime(2011, 5, 4));
    });
    test('ГГГГ-ММ-ДД приходит с сервера и тоже разбирается', () {
      expect(parseGisDate('2011-05-04'), DateTime(2011, 5, 4));
    });
    test('несуществующая дата не превращается в соседнюю', () {
      expect(parseGisDate('31.02.2024'), isNull);
      expect(gisDateError('31.02.2024'), isNotNull);
    });
    test('обратно в формат портала', () {
      expect(formatGisDate(DateTime(2011, 5, 4)), '04.05.2011');
      expect(formatGisDate(DateTime(2024, 12, 31)), '31.12.2024');
    });
  });
}
