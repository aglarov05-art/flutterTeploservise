import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml_events.dart';

/// Чтение и сверка выполняются без Dio, серверных сессий и внешних геокодеров.
class AddressTable {
  AddressTable(this.rows) {
    if (rows.isEmpty) throw const FormatException('В файле нет строк');
    final captions = rows.first.map((v) => v.trim().toLowerCase()).toList();
    var i = captions.indexWhere(
      (v) => RegExp(
        r'^(адрес($|[ ,(])|address$|улица$|наименование дома$)',
      ).hasMatch(v),
    );
    header =
        i >= 0 || captions.any((v) => {'лс', 'номер', 'id', 'фио'}.contains(v));
    if (i < 0) {
      i = rows.first.indexWhere((v) => RegExp(r'[а-яА-ЯёЁ]').hasMatch(v));
    }
    column = i < 0 ? 0 : i;
    house = captions.indexWhere(
      (v) => {'дом', 'номер дома', '№ дома'}.contains(v),
    );
    apartment = captions.indexWhere(
      (v) => {'квартира', 'кв.', 'кв', 'номер квартиры'}.contains(v),
    );
  }

  final List<List<String>> rows;
  late final int width = rows.fold<int>(
    0,
    (n, row) => n > row.length ? n : row.length,
  );
  late bool header;
  late int column;
  late final int house;
  late final int apartment;

  List<String> addresses(bool withApartment) {
    return [
      for (final row in rows.skip(header ? 1 : 0))
        [
          row.elementAtOrNull(column) ?? '',
          if (header &&
              house >= 0 &&
              house != column &&
              (row.elementAtOrNull(house) ?? '').isNotEmpty)
            'д. ${row[house]}',
          if (header &&
              withApartment &&
              apartment >= 0 &&
              apartment != column &&
              (row.elementAtOrNull(apartment) ?? '').isNotEmpty)
            'кв. ${row[apartment]}',
        ].join(', '),
    ];
  }
}

const maxAddressFileBytes = 60 * 1024 * 1024;

AddressTable readAddressTable((String, Uint8List) file) {
  if (file.$2.length > maxAddressFileBytes) {
    throw const FormatException('Файл больше 60 МБ');
  }
  switch (file.$1.toLowerCase().split('.').last) {
    case 'csv':
      return AddressTable(_csv(file.$2));
    case 'xlsx':
      return AddressTable(_xlsx(file.$2));
    default:
      throw const FormatException('Выберите файл CSV или XLSX');
  }
}

String _decodeCsv(Uint8List data) {
  try {
    return utf8.decode(data);
  } on FormatException {
    // Справочники и выгрузки старых версий Excel часто приходят в CP1251.
    const cp =
        'ЂЃ‚ѓ„…†‡€‰Љ‹ЊЌЋЏђ‘’“”•–—�™љ›њќћџ'
        '\u00a0ЎўЈ¤Ґ¦§Ё©Є«¬\u00ad®Ї°±Ііґµ¶·ё№є»јЅѕї';
    return String.fromCharCodes(
      data.map(
        (b) => b < 128
            ? b
            : b < 192
            ? cp.codeUnitAt(b - 128)
            : b - 192 + 0x410,
      ),
    );
  }
}

List<List<String>> _csv(Uint8List data) {
  final input = _decodeCsv(data);
  final first = RegExp(r'[^\s][^\n\r]*').stringMatch(input) ?? '';
  final delimiter = first.contains(';')
      ? ';'
      : first.contains('\t')
      ? '\t'
      : ',';
  final rows = <List<String>>[];
  var row = <String>[];
  final value = StringBuffer();
  bool quoted = false;
  for (int i = 0; i <= input.length; i++) {
    final ch = i == input.length ? '\n' : input[i];
    if (ch == '"' && (quoted || value.isEmpty)) {
      if (quoted && i + 1 < input.length && input[i + 1] == '"') {
        value.write('"');
        i++;
      } else {
        quoted = !quoted;
      }
    } else if (!quoted && (ch == delimiter || ch == '\r' || ch == '\n')) {
      row.add(value.toString().trim());
      value.clear();
      if (ch != delimiter) {
        if (row.any((v) => v.isNotEmpty)) rows.add(row);
        row = <String>[];
      }
    } else {
      value.write(ch);
    }
  }
  if (quoted) throw const FormatException('Незакрытая кавычка в CSV');
  // В одноколоночном CSV адреса могут содержать запятые без кавычек.
  final startsWithAddress = RegExp(
    r'^(?:ул(?:ица|\.)|проспект|пр-т|пер(?:еулок|\.)|г\.)[^"]*,\s*(?:(?:дом|д\.?)\s*)?\d',
    caseSensitive: false,
  ).hasMatch(first);
  if (delimiter == ',' &&
      rows.isNotEmpty &&
      (rows.first.length == 1 || startsWithAddress)) {
    return [
      for (final row in rows) [row.join(', ')],
    ];
  }
  return rows;
}

String? _attr(XmlStartElementEvent tag, String name) =>
    tag.attributes.where((a) => a.localName == name).firstOrNull?.value;

List<List<String>> _xlsx(Uint8List data) {
  final archive = ZipDecoder().decodeBytes(data);
  var remaining = 96 * 1024 * 1024;
  Iterable<XmlEvent> events(ArchiveFile? file) {
    if (file == null) return const [];
    remaining -= file.size;
    if (remaining < 0) {
      throw const FormatException('Таблица слишком велика. Сохраните её в CSV');
    }
    return parseEvents(utf8.decode(file.content), validateNesting: true);
  }

  // Порядок листов задаётся книгой, а не именами файлов внутри ZIP.
  final sheet = events(archive.find('xl/workbook.xml'))
      .whereType<XmlStartElementEvent>()
      .where(
        (e) =>
            e.localName == 'sheet' &&
            (_attr(e, 'state') ?? 'visible') == 'visible',
      )
      .firstOrNull;
  final link = events(archive.find('xl/_rels/workbook.xml.rels'))
      .whereType<XmlStartElementEvent>()
      .where(
        (e) =>
            sheet != null &&
            e.localName == 'Relationship' &&
            _attr(e, 'Id') == _attr(sheet, 'id'),
      )
      .firstOrNull;
  final target = link == null
      ? 'worksheets/sheet1.xml'
      : _attr(link, 'Target') ?? '';
  final xml = archive.find(
    target.startsWith('/') ? target.substring(1) : 'xl/$target',
  );
  if (xml == null) throw const FormatException('В книге не найден первый лист');

  final shared = <String>[];
  final value = StringBuffer();
  var text = false;
  for (final event in events(archive.find('xl/sharedStrings.xml'))) {
    if (event is XmlStartElementEvent && event.localName == 't') {
      text = !event.isSelfClosing;
    } else if (event is XmlTextEvent && text) {
      value.write(event.value);
    } else if (event is XmlEndElementEvent) {
      if (event.localName == 't') text = false;
      if (event.localName == 'si') {
        shared.add(value.toString());
        value.clear();
      }
    }
  }

  final rows = <List<String>>[];
  var row = <String>[];
  var column = 0;
  var remainingCells = 5000000;
  var isShared = false;
  final letters = RegExp(r'^[A-Z]+');
  for (final event in events(xml)) {
    if (event is XmlStartElementEvent) {
      if (event.localName == 'c') {
        final ref = letters.stringMatch(_attr(event, 'r') ?? '');
        column = ref == null
            ? row.length
            : ref.codeUnits.fold<int>(0, (a, b) => a * 26 + b - 64) - 1;
        if (column >= 16384 || column < 0) {
          throw const FormatException('Неверный номер колонки');
        }
        isShared = _attr(event, 't') == 's';
        value.clear();
      } else if (event.localName == 't' || event.localName == 'v') {
        text = !event.isSelfClosing;
      }
    } else if (event is XmlTextEvent && text) {
      value.write(event.value);
    } else if (event is XmlEndElementEvent) {
      if (event.localName == 't' || event.localName == 'v') text = false;
      if (event.localName == 'c' && value.isNotEmpty) {
        if (column >= row.length) {
          remainingCells -= column + 1 - row.length;
          if (remainingCells < 0) {
            throw const FormatException(
              'Таблица слишком велика. Оставьте только столбцы с адресами',
            );
          }
        }
        while (row.length <= column) {
          row.add('');
        }
        final raw = value.toString().trim();
        row[column] = isShared ? shared[int.parse(raw)].trim() : raw;
      } else if (event.localName == 'row') {
        if (row.any((v) => v.isNotEmpty)) rows.add(row);
        row = [];
      }
    }
  }
  return rows;
}

enum AddressMatch {
  equal('Совпадает'),
  missing('Нет в эталоне'),
  ambiguous('Несколько совпадений'),
  invalid('Проверьте адрес');

  const AddressMatch(this.label);
  final String label;
}

typedef LocalMatch = ({String source, String reference, AddressMatch status});

final _apartment = RegExp(r'(?:^|[\s,;])(?:квартира|кв)\.?\s*№?\s*(?=\d)');
final _prefix = RegExp(
  r'(^|[\s,;])(?:улица|ул|город|г|дом|д)(?:\.|(?=\s|\d|$))',
);
final _streetKind = RegExp(
  r'(^|[\s,;])(?:проспект|просп|пр-т|пр-кт)\.?(?=\s|$)',
);
final _building = RegExp(r'(^|[\s,;])(?:корпус|корп|к)\.?\s*(?=\d)');
final _space = RegExp(r'[\s,;.№]+');
final _digits = RegExp(r'\d');
final _letters = RegExp(r'[а-яa-z]');
final _postalCode = RegExp(r'^\s*\d{6}[,\s]+');

String _key(String address, bool apartments) {
  var value = address
      .toLowerCase()
      .replaceAll('ё', 'е')
      .replaceFirst(_postalCode, '');
  final apt = _apartment.firstMatch(value);
  if (apartments && apt == null) return '';
  final suffix = apartments ? ' кв ${value.substring(apt!.end)}' : '';
  if (apt != null) value = value.substring(0, apt.start);
  value = value
      .replaceAll(_prefix, ' ')
      .replaceAll(_streetKind, ' проспект ')
      .replaceAll(_building, ' корпус ')
      .replaceAll(_space, ' ')
      .trim();
  return _digits.hasMatch(value) && _letters.hasMatch(value)
      ? value + suffix.trimRight()
      : '';
}

List<LocalMatch> compareLocalAddresses(
  (List<String>, List<String>, bool) data,
) {
  final index = <String, List<String>>{};
  for (final address in data.$2) {
    final key = _key(address, data.$3);
    if (key.isNotEmpty) (index[key] ??= []).add(address);
  }
  return data.$1.map((address) {
    final key = _key(address, data.$3);
    final hits = index[key] ?? const <String>[];
    return (
      source: address,
      reference: hits.take(3).join(' / '),
      status: key.isEmpty
          ? AddressMatch.invalid
          : hits.isEmpty
          ? AddressMatch.missing
          : hits.length == 1
          ? AddressMatch.equal
          : AddressMatch.ambiguous,
    );
  }).toList();
}

Uint8List exportLocalMatches(List<LocalMatch> rows) {
  String cell(String value) {
    final safe = RegExp(r'^\s*[=+@-]').hasMatch(value) ? "'$value" : value;
    return '"${safe.replaceAll('"', '""')}"';
  }

  final buffer = StringBuffer('\ufeffПроверяемый адрес;Эталон;Результат\r\n');
  for (final row in rows) {
    buffer.write(
      '${cell(row.source)};${cell(row.reference)};${cell(row.status.label)}\r\n',
    );
  }
  return utf8.encode(buffer.toString());
}
