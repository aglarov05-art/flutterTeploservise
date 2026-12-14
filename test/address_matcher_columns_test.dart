import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/address_matcher_models.dart';

MatcherSideState _read(
  List<String> headers, [
  List<Map<String, dynamic>>? rows,
]) {
  return MatcherSideState.fromFile(
    InspectedFileInfo(
      fileId: 'data',
      filename: 'file.csv',
      fileType: 'csv',
      sheets: [
        MatcherSheetInfo(
          name: 'Данные',
          columns: headers,
          rowCount: 1,
          previewRows: rows ?? [],
        ),
      ],
    ),
    kind: 'upload',
  );
}

void main() {
  test('Из отдельных колонок собираются город, улица, дом и уточнения', () {
    final side = _read([
      'ЛС',
      'Код дома',
      'Населённый пункт',
      'Улица',
      '№ дома',
      'Корп.',
      'Строение',
      'Литера',
      'Кв.',
    ]);
    expect(side.columnMode, 'multi');
    expect(side.isReady, isTrue);
    expect(
      side.toApiJson(),
      containsPair('locality_column', 'Населённый пункт'),
    );
    expect(side.toApiJson(), containsPair('street_column', 'Улица'));
    expect(side.toApiJson(), containsPair('house_column', '№ дома'));
    expect(side.toApiJson(), containsPair('corpus_column', 'Корп.'));
    expect(side.toApiJson(), containsPair('building_column', 'Строение'));
    expect(side.toApiJson(), containsPair('letter_column', 'Литера'));
    expect(side.toApiJson(), containsPair('apartment_column', 'Кв.'));
    expect(side.toApiJson(), isNot(contains('address_column')));
    expect(side.copyWith(clearStreetColumn: true).isReady, isFalse);
    expect(side.copyWith(houseColumn: 'Улица').isReady, isFalse);
    expect(
      side.copyWith(columnMode: 'single').toApiJson(),
      isNot(contains('house_column')),
    );
  });

  test('Выбор адреса и номера квартиры не зависит от соседних полей', () {
    final side = _read(
      [
        'Адрес электронной почты',
        'GUID',
        'ФИАС АО GUID',
        'ФИАС улицы',
        'Квартал',
        'Квартир',
        'Кв. м',
        'Площадь помещения',
        'Кадастровый номер помещения',
        'Номер квартиры',
        'Адрес дома',
        'Помещение',
        'ФИАС GUID',
      ],
      [
        {'Помещение': '0', 'Номер квартиры': '—', 'Адрес дома': 'Мира 7'},
      ],
    );
    expect(side.addressColumn, 'Адрес дома');
    expect(side.fiasColumn, 'ФИАС GUID');
    expect(side.apartmentColumn, 'Помещение');
    expect(
      side.copyWith(clearApartmentColumn: true).toApiJson(),
      isNot(contains('apartment_column')),
    );
    expect(
      _read([
        'Адрес',
        'Квартал',
        'Площадь помещения',
        'Тип помещения',
      ]).apartmentColumn,
      isNull,
    );
    expect(_read(['Адрес', 'GUID']).fiasColumn, isNull);
    expect(_read(['Адрес', 'ФИАС улицы', 'ФИАС АО GUID']).fiasColumn, isNull);
    expect(_read(['ЛС', 'Адрес абонента']).addressColumn, 'Адрес абонента');
  });

  test('Выбор листа с адресом сбрасывает поля предыдущего листа', () {
    const info = InspectedFileInfo(
      fileId: 'book',
      filename: 'book.xlsx',
      fileType: 'xlsx',
      sheets: [
        MatcherSheetInfo(
          name: 'Основные сведения',
          columns: ['ЛС', 'ЕЛС'],
          rowCount: 5,
          previewRows: [],
        ),
        MatcherSheetInfo(
          name: 'Помещения',
          columns: ['ЛС', 'Адрес помещения', 'Номер помещения/блока'],
          rowCount: 5,
          previewRows: [],
        ),
        MatcherSheetInfo(
          name: 'Дома',
          columns: ['Улица', 'Дом'],
          rowCount: 5,
          previewRows: [],
        ),
      ],
    );
    final side = MatcherSideState.fromFile(info, kind: 'upload');
    expect(side.sheetName, 'Помещения');
    expect(side.apartmentColumn, 'Номер помещения/блока');
    expect(side.addressColumn, 'Адрес помещения');
    final other = MatcherSideState.fromFile(
      info,
      kind: 'upload',
      sheet: info.sheets.last,
    );
    expect(other.apartmentColumn, isNull);
    expect(other.columnMode, 'multi');
    expect(other.houseColumn, 'Дом');
  });
}
