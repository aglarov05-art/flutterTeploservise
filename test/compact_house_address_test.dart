import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/utils/compact_house_address.dart';

void main() {
  const town = '367902, Республика Дагестан, городской округ город Махачкала';
  test('пгт, посёлок и село различаются даже при одной улице и номере', () {
    for (final (source, short) in [
      ('посёлок городского типа', 'пгт'),
      ('поселок городского типа', 'пгт'),
      ('Поселок  городского типа', 'пгт'),
      ('посёлок', 'пос.'),
      ('село', 'с.'),
      ('населённый пункт', 'нп'),
    ]) {
      final result = compactHouseAddress(
        '$town, $source Сулак, улица Базарная, дом 70',
      );
      expect(result.title, 'ул. Базарная, д. 70');
      expect(result.locality, '$short Сулак');
      expect(result.label, 'ул. Базарная, д. 70 · $short Сулак');
    }
    expect(
      compactHouseAddress('поселок городского типа Сулак').title,
      'пгт Сулак',
    );
    expect(
      compactHouseAddress('$town, посёлок городского типа Тарки, дом 12').label,
      'пгт Тарки, д. 12',
    );
  });

  test('сокращение не скрывает корпус, дробь, букву, строение и литеру', () {
    final address = compactHouseAddress(
      '$town, микрорайон Научный городок, квартал Г-2, улица Мира, дом 12А/3, корпус 2, строение Б, литера а',
    );
    expect(address.title, 'ул. Мира, д. 12А/3, корп. 2, стр. Б, лит. а');
    expect(address.locality, 'мкр Научный городок, кв-л Г-2');
    expect(
      compactHouseAddress('$town, территория СНТ Водник-1, дом 8').label,
      'тер. СНТ Водник-1, д. 8',
    );
  });

  test('в заголовке остаются тип улицы, линия и номер проезда', () {
    expect(
      compactHouseAddress('$town, улица Акушинского 13-я линия, дом 2').title,
      'ул. Акушинского 13-я линия, д. 2',
    );
    expect(
      compactHouseAddress('$town, линия Акушинского 12-я, дом 2').title,
      'линия Акушинского 12-я, д. 2',
    );
    expect(
      compactHouseAddress(
        '$town, посёлок Новый Кяхулай, проезд 2-й Хизри Магомедова, дом 6',
      ).label,
      'пр-д 2-й Х. Магомедова, д. 6 · пос. Новый Кяхулай',
    );
    expect(
      compactHouseAddress(
        '$town, проспект Али-Гаджи Акушинского, дом 25А',
      ).title,
      'пр-т А. Акушинского, д. 25А',
    );
  });

  test('дома с запятыми, без запятых и с готовыми сокращениями', () {
    for (final tail in [', дом 25А', ' дом 25А', ' д. 25А', ' д.25А']) {
      expect(
        compactHouseAddress('ул. Али-Гаджи Акушинского$tail').label,
        'ул. А. Акушинского, д. 25А',
      );
    }
    for (final name in [
      'ул. А. Акушинского, д. 25А',
      'Г. Гаджиева, 7',
      'Котельная 2',
      'Мира, 7',
      '',
    ]) {
      expect(compactHouseAddress(name).label, name);
    }
  });

  test('созвучные улицы различимы независимо от соседей на странице', () {
    for (final (name, emphasis) in [
      ('Абдулхакима', 'кима'),
      ('Абдулхалима', 'лима'),
      ('Абдурахмана', 'рахмана'),
      ('Али', null),
    ]) {
      final value = compactHouseAddress('$town, улица $name Исмаилова, дом 25');
      expect(value.title, 'ул. $name Исмаилова, д. 25');
      expect(value.distinction, emphasis);
    }
    expect(
      compactHouseAddress('улица Арсена Акушинского, дом 25А').title,
      'ул. Арсена Акушинского, д. 25А',
    );
  });

  test('запрос раскрывает совпадение в имени, городе, регионе или индексе', () {
    const source = '$town, улица Али-Гаджи Акушинского, дом 25А';
    for (final query in ['али-гаджи', 'Гаджи Акушинского', 'ГАДЖИ']) {
      expect(
        compactHouseAddress(source, query: query).title,
        'ул. Али-Гаджи Акушинского, д. 25А',
      );
    }
    expect(
      compactHouseAddress(source, query: 'Акушинского').title,
      'ул. А. Акушинского, д. 25А',
    );
    for (final query in ['Махачкала', 'Дагестан', '367902']) {
      expect(
        compactHouseAddress(source, query: query).locality,
        contains(query),
      );
    }
    expect(
      compactHouseAddress('город Каспийск, улица Мира, дом 12').locality,
      'г. Каспийск',
    );
  });
}
