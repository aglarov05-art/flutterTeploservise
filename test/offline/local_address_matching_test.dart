import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/services/local_address_compare.dart';

void main() {
  AddressMatch compare(String source, String reference, {bool flats = false}) =>
      compareLocalAddresses(([source], [reference], flats)).single.status;

  test('В книге ГИС читаются «Помещения» с двумя строками заголовка', () {
    final book = Archive()
      ..addFile(
        ArchiveFile.string(
          'xl/workbook.xml',
          '<workbook><sheets>'
              '<sheet name="Основные сведения" r:id="r1"/>'
              '<sheet name="Помещения" r:id="r2"/>'
              '</sheets></workbook>',
        ),
      )
      ..addFile(
        ArchiveFile.string(
          'xl/_rels/workbook.xml.rels',
          '<Relationships>'
              '<Relationship Id="r1" Target="worksheets/sheet1.xml"/>'
              '<Relationship Id="r2" Target="/xl/worksheets/sheet2.xml"/>'
              '</Relationships>',
        ),
      )
      ..addFile(
        ArchiveFile.string(
          'xl/worksheets/sheet1.xml',
          '<worksheet><sheetData><row><c r="A1"><v>№ записи</v></c></row>'
              '<row><c r="A2"><v>1</v></c></row></sheetData></worksheet>',
        ),
      )
      ..addFile(
        ArchiveFile.string(
          'xl/worksheets/sheet2.xml',
          '<worksheet><sheetData>'
              '<row><c r="A1"><v>№ записи лицевого счета</v></c>'
              '<c r="B1"><v>Адрес помещения</v></c>'
              '<c r="C1"><v>Адрес дома, помещения, комнаты</v></c></row>'
              '<row><c r="C2"><v>Код</v></c><c r="D2"><v>Тип помещения/блок</v></c>'
              '<c r="E2"><v>Номер помещения/блока</v></c><c r="F2"><v>Номер комнаты</v></c></row>'
              '<row><c r="B3"><v>Мира 7, кв. 5</v></c><c r="E3"><v>05</v></c></row>'
              '<row><c r="B4"><v>Мира 7</v></c><c r="E4"><v>12</v></c></row>'
              '</sheetData></worksheet>',
        ),
      );
    final table = readAddressTable((
      'ГИС.xlsx',
      Uint8List.fromList(ZipEncoder().encode(book)),
    ));
    expect(table.header, isTrue);
    expect(table.column, 1);
    expect(table.apartment, 4);
    expect(table.addresses(true), ['Мира 7, кв. 5', 'Мира 7, пом. 12']);
    expect(table.addresses(false), ['Мира 7, кв. 5', 'Мира 7']);
  });

  test('Повторённый номер в выгрузке ЛС не приписывается дважды', () {
    const address =
        '367003, Дагестан Респ, г. Махачкала, ул. Мира, д. 17Б, кв. 5.';
    final table = AddressTable([
      ['Адрес дома', 'Номер помещения'],
      [address, '5.'],
      [address, '6'],
    ]);
    expect(table.addresses(true).first, address);
    expect(
      compare(table.addresses(true).first, 'Мира 17Б кв. 5', flats: true),
      AddressMatch.equal,
    );
    expect(
      compare(table.addresses(true).last, 'Мира 17Б кв. 5', flats: true),
      AddressMatch.invalid,
    );
  });

  test('Выгрузка ЛС различает жильё, нежилые и неоднозначные помещения', () {
    final table = AddressTable([
      ['Адрес помещения', 'Тип помещения/блок', 'Номер помещения/блока'],
      ['Мира, д. 8, 1/.Н', 'Нежилое помещение', '1/.Н'],
      ['Мира, д. 8, 7 А', 'Нежилое помещение', '7 А'],
      ['Мира, д. 8, 1', 'Нежилое помещение', '1'],
      ['Мира, д. 8, кв. 3/', 'Жилое помещение', '3/'],
      ['Мира, д. 8, 42, 43, 44', 'Нежилое помещение', '42, 43, 44'],
    ]);
    final rows = table.addresses(true);
    expect(rows[0], 'Мира, д. 8, нежилое помещение 1/.Н');
    expect(
      compare(rows[0], 'Мира 8 нежил. пом. 1Н', flats: true),
      AddressMatch.equal,
    );
    expect(compare(rows[1], 'Мира 8 пом. 7А', flats: true), AddressMatch.equal);
    expect(compare(rows[2], 'Мира 8 кв. 1', flats: true), AddressMatch.missing);
    for (final address in rows.skip(3)) {
      expect(compare(address, address, flats: true), AddressMatch.invalid);
    }
    for (final address in [...rows, ...table.addresses(false)]) {
      expect(compare(address, 'Мира 8'), AddressMatch.equal);
    }
  });

  test(
    'Инициал перед фамилией сохраняется, литера строения отделена от дома',
    () {
      for (final left in ['Г. Гаджиева 7', 'Г.Гаджиева, 7']) {
        expect(compare(left, 'ул. Г. Гаджиева, д.7'), AddressMatch.equal);
        expect(compare(left, 'М. Гаджиева 7'), AddressMatch.missing);
      }
      expect(
        compare('Мира 7 стр. 1 А', 'Мира 7 строение 1A'),
        AddressMatch.equal,
      );
      expect(
        compare('Мира 7 стр. 1 А', 'Мира 7 А стр.1'),
        AddressMatch.missing,
      );
    },
  );

  test('Литера Г или Д не исчезает вместе с префиксами города и дома', () {
    for (final letter in ['Г', 'Д']) {
      final address = 'ул. Мира, д. 10 $letter';
      expect(compare(address, 'Мира 10'), AddressMatch.missing);
      expect(compare(address, 'Мира 10$letter'), AddressMatch.equal);
    }
    expect(compare('ул. Г. Гаджиева, 7', 'Гаджиева 7'), AddressMatch.missing);
  });

  test('Квартира не обрезает следующие за ней корпус и город', () {
    const source = 'Мира 10, кв. 7, корп. 2, г. Каспийск';
    for (final flats in [true, false]) {
      expect(
        compare(source, 'г. Каспийск, ул. Мира 10к2 кв 7', flats: flats),
        AddressMatch.equal,
      );
      for (final other in [
        'Мира 10, кв. 7, корп. 3, г. Каспийск',
        'Мира 10, кв. 7, корп. 2, г. Махачкала',
        'Мира 10, кв. 7',
      ]) {
        expect(compare(source, other, flats: flats), AddressMatch.missing);
      }
    }
  });

  test('Если город не указан, одноимённые дома остаются спорными', () {
    final matches = compareLocalAddresses((
      ['Мира 10', 'г. Каспийск, ул.Мира, 10', 'г. Дербент, Мира 10'],
      ['Каспийск ул.Мира 10', 'г. Махачкала, ул. Мира 10'],
      false,
    ));
    expect(matches.map((m) => m.status), [
      AddressMatch.ambiguous,
      AddressMatch.equal,
      AddressMatch.missing,
    ]);
    expect(matches[1].reference, 'Каспийск ул.Мира 10');
  });

  test('Разбор дома, литеры, дроби, корпуса и строения', () {
    for (final pair in [
      ('ул. Мира, д. 0010.0, корп.0', 'Мира 10'),
      ('Мира 19А к.1', 'Мира 19корп.01A'),
      ('Мира 10 (корп. А)', 'Мира 10 лит. A'),
      ('Мира 10 к 2', 'Мира 10к2'),
      ('Мира 10, стр. 2', 'Мира, д.10 строение 02'),
      ('Мира 10 / 02А', 'Мира, д. 10/2a'),
      ('пер.Мира, дом 7', 'переулок Мира 7'),
      ('пр-т. Победы 8', 'проспект Победы, 8'),
      ('ул. 8 Марта, д. 7', '8 марта, 7'),
      ('367000, Респ. Дагестан, г. Махачкала, ул.Мира, 10', 'Мира 10'),
      ('ул.АБДУЛХАМИДАЮСУПОВА,6', 'МАХАЧКАЛА ул.АБДУЛХАМИДА ЮСУПОВА 6 корп.0'),
      ('ул. КВ-Л Нефтекачка Буровая, 9', 'квартал Нефтекачка Буровая 9'),
    ]) {
      expect(compare(pair.$1, pair.$2), AddressMatch.equal, reason: '$pair');
    }
    final distinct = [
      'Мира 10',
      'Мира 10а',
      'Мира 10/2',
      'Мира 10к2',
      'Мира 10 стр.2',
      'Мира 10к2 стр.1',
      'Мира 102',
      'переулок Мира 10',
      'Мира 10к2А',
      'Мира 10-2',
    ];
    for (final address in distinct) {
      for (final other in distinct) {
        expect(
          compare(address, other),
          address == other ? AddressMatch.equal : AddressMatch.missing,
          reason: '$address — $other',
        );
      }
    }
  });

  test('Номер квартиры, литера и индекс сравниваются целиком', () {
    for (final (left, right) in [
      ('кв. 003a', 'квартира №3-А'),
      ('помещение 3 А', 'кв. 3А'),
      ('кв.005/01A', 'кв.5-1А'),
      ('кв. 29 1', 'кв. 29/1'),
      ('кв. 12.0', '(12 кв.)'),
      ('(кв.0)', 'кв.00'),
      ('кв-ра 8', 'кв. 8'),
      ('помещение "10"', 'кв.10'),
      ('помещ. 01а/02', 'кв. 1А-2'),
    ]) {
      expect(
        compare('Мира 10 $left', 'Мира 10 $right', flats: true),
        AddressMatch.equal,
        reason: '$left — $right',
      );
    }
    for (final suffix in [
      'кв. 3Б',
      'кв. 3',
      'кв. 3/1',
      'кв. 30',
      '',
      'оф. 3А',
      'комн. 3А',
    ]) {
      expect(compare('Мира 10 кв.3а', 'Мира 10 $suffix'), AddressMatch.equal);
      expect(
        compare('Мира 10 кв.3а', 'Мира 10 $suffix', flats: true),
        AddressMatch.missing,
      );
    }
  });

  test('Номера помещений в шаблонах и слитные обозначения', () {
    for (final (left, right) in [
      ('Мира д. 8, 1/Н', 'Мира 8 пом. 1Н'),
      ('Мира д. 21, 41', 'Мира 21 кв.41'),
      ('Мира 10Акв.5', 'Мира 10А кв.5'),
      ('Мира 10 кв.5 к 2', 'Мира 10к2 кв.5'),
    ]) {
      for (final flats in [true, false]) {
        expect(
          compare(left, right, flats: flats),
          AddressMatch.equal,
          reason: '$left — $right',
        );
      }
    }
    expect(
      compare('Мира 10/2', 'Мира 10 кв.2', flats: true),
      AddressMatch.invalid,
    );
  });

  test('Неполные адреса и противоречивые квартиры требуют проверки', () {
    for (final address in [
      'ул. 8 Марта',
      'д. 10 к. 1',
      'ул. Мира, корп. 2',
      'г. Каспийск, дом 10',
      'ул. Мира кв. 5',
      'Мира 10, корп.',
    ]) {
      expect(compare(address, address), AddressMatch.invalid, reason: address);
    }
    for (final address in ['Мира 10', 'Мира 10 кв. 3, кв. 4']) {
      expect(compare(address, address, flats: true), AddressMatch.invalid);
    }
  });

  test('Запятая перед домом или квартирой в адресах без заголовка', () {
    final table = readAddressTable((
      'список.csv',
      utf8.encode('Мира, дом 10, кв. 5\nМира 11, кв.5'),
    ));
    expect(table.width, 1);
    expect(table.header, isFalse);
    expect(
      compare(table.addresses(true)[0], 'Мира 10 кв.5', flats: true),
      AddressMatch.equal,
    );
    expect(
      compare(table.addresses(true)[1], 'Мира 11 кв.5', flats: true),
      AddressMatch.equal,
    );
  });

  test('Обозначения в отдельных полях не дублируются', () {
    final table = AddressTable([
      ['Город', 'Улица', 'Дом', 'Корпус', 'Строение', '№ квартиры'],
      ['г. Каспийск', 'Мира', 'д. 10', 'корп. 2', 'стр. 1', 'кв. 05'],
    ]);
    expect(
      compare(
        table.addresses(true).single,
        'Каспийск, Мира 10к2 стр.1 кв.5',
        flats: true,
      ),
      AddressMatch.equal,
    );
  });

  test(
    'CSV с отдельными колонками сохраняет дом, корпус, город и помещение',
    () {
      final table = readAddressTable((
        'список.csv',
        utf8.encode(
          'Город;Улица;Дом;Корпус;Строение;Помещение\n'
          'Махачкала;Мира;10;2;1;03-A\nКаспийск;Мира;10;3;1;4',
        ),
      ));
      const reference = 'г.Махачкала, ул.Мира, д.10к2 стр.1 кв.3А';
      for (final flats in [true, false]) {
        final matches = compareLocalAddresses((
          table.addresses(flats),
          [reference],
          flats,
        ));
        expect(matches.map((r) => r.status), [
          AddressMatch.equal,
          AddressMatch.missing,
        ]);
      }
    },
  );

  test(
    'Пустая или повторённая отдельная квартира не теряет номер в адресе',
    () {
      final table = AddressTable([
        ['Адрес', '№ квартиры'],
        ['Мира 10 кв. 3', ''],
        ['Мира 10 кв. 3', 'кв. 03'],
        ['Мира 10 кв. 3', '4'],
      ]);
      for (final address in table.addresses(true).take(2)) {
        expect(
          compare(address, 'Мира 10 кв.3', flats: true),
          AddressMatch.equal,
        );
      }
      final rows = compareLocalAddresses((
        table.addresses(true),
        ['Мира 10 кв.3'],
        true,
      ));
      expect(rows.map((r) => r.status), [
        AddressMatch.ambiguous,
        AddressMatch.ambiguous,
        AddressMatch.invalid,
      ]);
      expect(rows.every((r) => r.reference.isEmpty), isTrue);
    },
  );

  test(
    'При обратной сверке все претенденты на один ЛС остаются без привязки',
    () {
      const target = 'ул. Гагарина, д. 62, кв. 110Б';
      const duplicates = [
        'Гагарина 62 кв. 110-б',
        'Гагарина 62 кв. 110Б',
        'г. Махачкала, Гагарина 62 пом. 0110 Б',
      ];
      for (final group in [duplicates, duplicates.reversed]) {
        final rows = compareLocalAddresses((
          [group.first, 'Мира 12 кв. 1', ...group.skip(1), 'Мира 12 кв. 2'],
          [target, 'Мира 12 кв. 1'],
          true,
        ));
        expect(rows.map((row) => row.status), [
          AddressMatch.ambiguous,
          AddressMatch.equal,
          AddressMatch.ambiguous,
          AddressMatch.ambiguous,
          AddressMatch.missing,
        ]);
        expect(rows.map((row) => row.reference), [
          '',
          'Мира 12 кв. 1',
          '',
          '',
          '',
        ]);
        final csv = utf8.decode(exportLocalMatches(rows));
        expect(csv, isNot(contains(target)));
        expect(csv, contains('Несколько строк претендуют на одну запись'));
      }
      expect(
        compareLocalAddresses(([target], duplicates, true)).single.status,
        AddressMatch.ambiguous,
      );
    },
  );

  test('Одинаковый номер у разных типов помещений или городов допустим', () {
    final addresses = [
      'г. Каспийск, Мира 10 кв. 1',
      'г. Махачкала, Мира 10 кв. 1',
      'г. Махачкала, Мира 10 нежилое помещение 1',
    ];
    final results = compareLocalAddresses((
      addresses,
      addresses.reversed.toList(),
      true,
    ));
    expect(results.every((row) => row.status == AddressMatch.equal), isTrue);
    expect(results.map((row) => row.reference), addresses);
  });

  test('ЛС в разных строках эталона уникален, пустые ЛС не склеиваются', () {
    for (final name in [
      'Номер лицевого счёта',
      'Номер ЛС (иной идентификатор)',
      '№ записи лицевого счета',
      'Л/С',
    ]) {
      final reference = AddressTable([
        ['Адрес', name],
        ['Мира 10 кв. 1', 'A007'],
        ['Мира 10 кв. 2', ''],
        ['Мира 10 кв. 3', ' a 007 '],
        ['Мира 10 кв. 4'],
        ['Мира 10 кв. 5', 'A7'],
      ]);
      final addresses = reference.addresses(true);
      final rows = compareLocalAddresses((
        addresses,
        addresses,
        true,
      ), referenceAccounts: reference.accountNumbers);
      expect(rows.map((row) => row.status), [
        AddressMatch.ambiguous,
        AddressMatch.equal,
        AddressMatch.ambiguous,
        AddressMatch.equal,
        AddressMatch.equal,
      ], reason: name);
      expect(rows[0].reference, isEmpty);
      expect(rows[2].reference, isEmpty);
      expect(utf8.decode(exportLocalMatches(rows)), isNot(contains('A007')));
    }
  });

  test('По домам несколько квартир по-прежнему могут найти один дом', () {
    final rows = compareLocalAddresses((
      ['Мира 10 кв. 1', 'Мира 10 кв. 2', 'Мира 10 кв. 02'],
      ['Мира 10'],
      false,
    ));
    expect(rows.every((row) => row.status == AddressMatch.equal), isTrue);
    expect(rows.map((r) => r.reference), everyElement('Мира 10'));
  });
}
