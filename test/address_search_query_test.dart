import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/utils/address_search_helper.dart';

void main() {
  test('нумерованные улицы, города и инициалы не смешиваются с домом', () {
    for (final (q, address) in const [
      ('Акушинского 13-я 2', 'ул. Акушинского 13-я линия, д. 2'),
      ('26 бакинских 2', 'ул. 26 Бакинских Комиссаров, д. 2'),
      ('Ленинкент Сугури 14', 'Ленинкент пгт. ул. Шейха Ас-Сугури д. 14'),
      ('2 ленина', 'г. Махачкала, ул Ленина д. 2'),
      ('Гамидвоа 2', 'ул. Гамидова д. 2'),
      ('Гмидова 2', 'ул. Гамидова д. 2'),
      ('Магомедтагировва 6', 'Магомедтагирова д. 6'),
      ('Гамзатова Р. 16', 'пр-кт Расула Гамзатова, д. 16'),
    ]) {
      expect(AddressSearchQuery(q).matches(address), isTrue, reason: q);
    }
    const wrong = 'г. Каспийск, ул. Ленина, д.2';
    const same = 'г. Махачкала, ул. Ленина, д.2';
    const noCity = 'ул. Ленина, д. 2';
    expect(
      AddressSearchQuery(
        'Махачкала Ленина 2',
      ).ranked([wrong, noCity, same], (name) => name),
      [same, noCity],
    );
    expect(AddressSearchQuery('ма').matches(same), isFalse);
    expect(
      AddressSearchQuery(
        'ма',
      ).matches('г. Махачкала, ул. Магомедтагирова, д. 2'),
      isTrue,
    );
    expect(AddressSearchQuery('ул.').matches(same), isFalse);
    expect(
      AddressSearchQuery('2').matches('ул. 26 Бакинских Комиссаров, д. 12'),
      isFalse,
    );
    expect(
      AddressSearchQuery('26').matches('ул. 26 Бакинских Комиссаров, д. 2'),
      isFalse,
    );
    expect(AddressSearchQuery('2').matches('Акушинского линия 2'), isFalse);
    expect(
      AddressSearchQuery(
        'Акушинского 2-я',
      ).matches('ул. Акушинского 2-я линия, д. 26'),
      isTrue,
    );
    expect(
      AddressSearchQuery(
        'Акушинского 2-я',
      ).matches('ул. Акушинского 12-я линия, д. 2'),
      isFalse,
    );
    const primary = 'пр-кт Акушинского, д. 2';
    const line = 'ул Акушинского 13-я линия, д. 2';
    expect(
      AddressSearchQuery(
        'Акушинского 2',
      ).ranked([line, primary], (name) => name),
      [primary, line],
    );
  });

  test('дом выше производных, исключены соседние номера и чужие поля', () {
    final search = AddressSearchQuery('МИРА 2');
    const exact = 'ул. Мира, д. 2';
    const near = [
      'Мира, дом 2A',
      'Мира 2/1',
      'Мира д.2к1',
      'Мира д. 2, стр. 3',
    ];
    const other = [
      'Мира 12',
      'Мира д. 20',
      'Мира 12 кв. 2',
      'Мира 12, 2',
      'Мира 12, корпус 2',
      'Мира 12/2',
      'Мира 1, стр.2',
      'Мира 12к2',
      'Мира 12 кв. № 2',
      'Мира 12, помещение 2',
      'Мира 12, комн. 2',
      '2-й проезд Мира, д.12',
      'Мира (2 линия) д. 21',
      'Другая 2',
    ];
    expect(search.score(exact), 1);
    for (final variant in near) {
      expect(
        search.score(variant),
        allOf(greaterThan(0), lessThan(1)),
        reason: variant,
      );
    }
    for (final row in other) {
      expect(search.matches(row), isFalse, reason: row);
    }
    expect(search.ranked([...near, ...other, exact], (s) => s), [
      exact,
      ...near,
    ]);
    expect(search.ranked([...near, ...other, exact], (s) => s, limit: 1), [
      exact,
    ]);
    expect(
      AddressSearchQuery('').ranked(near, (s) => s, limit: 2),
      near.take(2),
    );
  });

  test('литера, дробь, корпус, строение и квартира сверяются раздельно', () {
    const target = 'ул. Ленина д. 25А, корпус 2, стр. 3, кв. 10';
    for (final query in [
      '25a.10',
      'Ленина 25,10',
      'д25А к2 с3 кв10',
      '25Ак2с3',
      'кв.10',
      'к2',
      'стр.3',
      '25А Ленина',
      'Ленина д.25 лит. А, корп. 2',
      'Ленина 25 10',
    ]) {
      expect(AddressSearchQuery(query).matches(target), isTrue, reason: query);
    }
    for (final query in [
      '25Б',
      '25к3',
      '25/2',
      '25 стр. 2',
      '25 1',
      '25,11',
      '25а.1',
      'кв. 2',
      'кв. 3',
      'корп. 10',
      '25к',
      '2',
      '10',
      '3',
    ]) {
      expect(AddressSearchQuery(query).matches(target), isFalse, reason: query);
    }
    expect(AddressSearchQuery('25/2').matches('Ленина 25/20'), isFalse);
    expect(AddressSearchQuery('25/2').matches('Ленина 25 / 02'), isTrue);
    expect(AddressSearchQuery('2к1').matches('Ленина 2К'), isFalse);
    expect(AddressSearchQuery('2к').matches('Ленина 2к1'), isFalse);
    expect(AddressSearchQuery('2к').matches('Ленина 2К'), isTrue);
  });

  test('встречающиеся в ГИС варианты записи литеры', () {
    for (final (query, address) in const [
      ('35б', 'д. 35, к. б'),
      ('78B', 'д. 78/в'),
      ('25б', 'д. 25, стр. Б'),
      ('105к4г', 'д. 105, к. 4, стр. Г'),
      ('12а', 'д. 12, литер а'),
      ('2В', 'д. 2 линия в'),
      ('25а.10', 'д. 25 А, кв. 10'),
      ('25,10', 'д. 25,10'),
      ('25 10', 'д. 25, кв. 10'),
    ]) {
      expect(AddressSearchQuery(query).matches(address), isTrue, reason: query);
    }
  });

  test('опечатки, перестановка, раскладка, сокращения, буквы-двойники', () {
    const name = 'г. Махачкала, пр-кт Али-Гаджи Акушинского, дом 150А';
    for (final q in [
      '150а Акушинского Али',
      'Акушинскго 150',
      'Акушинскрго 150А',
      'Акушинсклого',
      'Акушинскгоо',
      'АКУШИН',
      'Aкушинcкoгo 150a',
    ]) {
      expect(AddressSearchQuery(q).matches(name), isTrue, reason: q);
    }
    expect(
      AddressSearchQuery('Акушинскго').score(name),
      lessThan(AddressSearchQuery('Акушинского').score(name)),
    );
    expect(AddressSearchQuery('Гагарина 150').matches(name), isFalse);
    expect(AddressSearchQuery('Акушинскго 15').matches(name), isFalse);
    expect(AddressSearchQuery('Победы').matches('Побёды, д.2'), isTrue);
    expect(AddressSearchQuery('ktybyf 2').matches('ул. Ленина, д. 2'), isTrue);
    expect(AddressSearchQuery('8 Марта 2').matches('ул.8 Марта, д.2'), isTrue);
    expect(AddressSearchQuery('Ленина 2').matches('Ленина2'), isTrue);
    expect(AddressSearchQuery('Амед-Хана 1').matches('Амет Хана 1'), isTrue);
    expect(
      AddressSearchQuery('школа №40').matches('Даганова 19А, школа №40'),
      isTrue,
    );
  });

  test('дополнительные поля, ФИО и буквальные идентификаторы', () {
    const extra = ['ООО УК Теплосервис', 'Семёнов Пётр Иванович'];
    const ids = ['05:40:000041:1718', 'ABEF-2912-2121', 'ЛС-00045'];
    for (final q in [
      'теплосерв',
      'Семенов Петр',
      'Петр Мира 25',
      '000041:1718',
      'abef-2912',
      '00045',
    ]) {
      expect(
        AddressSearchQuery(
          q,
        ).matches('Мира 25', extra: extra, identifiers: ids),
        isTrue,
        reason: q,
      );
    }
    expect(
      AddressSearchQuery('2').matches('Мира 25', identifiers: ids),
      isFalse,
    );
    expect(
      AddressSearchQuery(
        '2',
        identifierMinLength: 1,
      ).matches('Мира 25', identifiers: ids),
      isTrue,
    );
    expect(
      AddressSearchQuery('[(*)]').matches('Мира, д. 2', identifiers: ids),
      isFalse,
    );
  });
}
