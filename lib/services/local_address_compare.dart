import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml_events.dart';

/// Чтение и сверка выполняются без Dio, серверных сессий и внешних геокодеров.
class AddressTable {
  AddressTable(this.rows) {
    if (rows.isEmpty) throw const FormatException('В файле нет строк');
    final captions = rows.first
        .map(
          (v) => v
              .trim()
              .toLowerCase()
              .replaceAll('ё', 'е')
              .replaceFirst(RegExp(r'\.$'), ''),
        )
        .toList();
    int field(Set<String> names) => captions.indexWhere(names.contains);
    var i = captions.indexWhere(
      (v) => RegExp(
        r'^(?:адрес($|[ ,(])|полный адрес$|address$|наименование дома$)',
      ).hasMatch(v),
    );
    if (i < 0) i = field({'улица', 'ул', 'наименование улицы'});
    header = i >= 0 || field({'лс', 'номер', 'id', 'фио'}) >= 0;
    if (i < 0) {
      i = rows.first.indexWhere((v) => RegExp(r'[а-яА-ЯёЁ]').hasMatch(v));
    }
    column = i < 0 ? 0 : i;
    locality = field({'город', 'населенный пункт', 'н.п'});
    house = field({'дом', 'д', 'номер дома', '№ дома'});
    letter = field({'лит', 'литера', 'литер'});
    corpus = field({'корп', 'корпус', 'номер корпуса', '№ корпуса'});
    building = field({'стр', 'строение', 'номер строения', '№ строения'});
    _unitKind = field({'тип помещения', 'тип помещения/блок'});
    _account = captions.indexWhere(
      (v) => const {
        'лс',
        'номерлс',
        'лицевойсчет',
        'номерлицевогосчета',
        'accountnumber',
      }.contains(v.split('(').first.replaceAll(RegExp(r'[\s_./№-]+'), '')),
    );
    // В ГИС на листе «Помещения» связь с ЛС задаёт номер записи.
    if (_account < 0) _account = field({'№ записи лицевого счета'});
    apartment = field({
      'квартира',
      'кв',
      'номер квартиры',
      '№ квартиры',
      '№ кв',
      'помещение',
      'пом',
      'номер помещения',
      'номер помещения/блока',
      '№ помещения',
      'комната',
      'комн',
      'офис',
      'оф',
    });
    final caption = apartment < 0 ? '' : captions[apartment];
    _unitPrefix = caption.contains('пом')
        ? 'пом.'
        : caption.startsWith('оф')
        ? 'оф.'
        : caption.startsWith('комн')
        ? 'комн.'
        : 'кв.';
  }

  final List<List<String>> rows;
  late final int width = rows.fold<int>(
    0,
    (n, row) => n > row.length ? n : row.length,
  );
  late bool header;
  late int column;
  late final int locality;
  late final int house;
  late final int letter;
  late final int corpus;
  late final int building;
  late final int apartment;
  late final int _unitKind;
  late int _account;
  late final String _unitPrefix;

  List<String>? get accountNumbers {
    if (!header || _account < 0) return null;
    return [
      for (final row in rows.skip(1)) row.elementAtOrNull(_account) ?? '',
    ];
  }

  List<String> addresses(bool withApartment) {
    return rows.skip(header ? 1 : 0).map((row) {
      final address = row.elementAtOrNull(column) ?? '';
      if (!header) return address;
      String part(int index, String prefix) {
        if (index < 0 || index == column) return '';
        final value = row.elementAtOrNull(index)?.trim() ?? '';
        if (value.isEmpty || value == '-' || value == '—') return '';
        if (_fieldPrefix.hasMatch(value)) return value;
        return '$prefix $value';
      }

      final base = [
        part(locality, 'г.'),
        address,
        part(house, 'д.'),
        part(letter, 'лит.'),
        part(corpus, 'корп.'),
        part(building, 'стр.'),
      ].where((v) => v.isNotEmpty).join(', ');
      if (!withApartment) return base;
      final type = _unitKind < 0
          ? null
          : row.elementAtOrNull(_unitKind)?.toLowerCase();
      final prefix = switch (type) {
        'жилое помещение' => 'кв.',
        'нежилое помещение' => 'нежилое помещение',
        _ => _unitPrefix,
      };
      return _withUnit(base, part(apartment, prefix));
    }).toList();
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
    r'^(?:(?:ул(?:ица|\.)|проспект|пр-т|пер(?:еулок|\.)|г\.)[^"]*,\s*\d|'
    r'[а-яё][^"]*,\s*(?:дом|д|кв(?:артира)?|пом(?:ещение)?)\.?\s*№?\s*\d)',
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
  final sheets = events(archive.find('xl/workbook.xml'))
      .whereType<XmlStartElementEvent>()
      .where(
        (e) =>
            e.localName == 'sheet' &&
            (_attr(e, 'state') ?? 'visible') == 'visible',
      )
      .toList();
  String name(XmlStartElementEvent sheet) =>
      _attr(sheet, 'name')?.trim().toLowerCase() ?? '';
  // В экспорте ЛС ГИС ЖКХ первый лист описывает потребителя. Адреса
  // находятся на листе «Помещения». Остальные книги читаем как обычно.
  final gis = sheets.isNotEmpty && name(sheets.first) == 'основные сведения';
  final sheet = gis
      ? sheets.where((s) => name(s) == 'помещения').firstOrNull ?? sheets.first
      : sheets.firstOrNull;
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
  if (xml == null) {
    throw const FormatException('В книге не найден лист с данными');
  }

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
  // Два уровня заголовка в «Помещениях». Вложенные названия имеют приоритет
  // над общим «Адрес дома, помещения, комнаты», под которым идут коды и номера.
  if (rows.length >= 2 &&
      rows.first.any((v) => v.toLowerCase() == 'адрес помещения') &&
      rows[1].any((v) => v.toLowerCase() == 'номер помещения/блока')) {
    final header = rows.first;
    final fields = rows.removeAt(1);
    for (var i = 0; i < fields.length; i++) {
      if (i == header.length) header.add('');
      if (fields[i].isNotEmpty) header[i] = fields[i];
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

extension LocalMatchLabel on LocalMatch {
  String get label => status == AddressMatch.ambiguous && reference.isEmpty
      ? 'Несколько строк претендуют на одну запись'
      : status.label;
}

// Поля сопоставляются отдельно. Г. и Д. в середине улицы могут быть
// инициалами, а после номера дома — литерами, поэтому не стираем их глобально.
const _unitMarker =
    r'(кв(?:артира|-ра)?|(?:(?:не)?жил(?:ое|\.)?\s*)?пом(?:ещ(?:ение)?)?|комн(?:ата)?|оф(?:ис)?)';
final _fieldPrefix = RegExp(
  r'^(?:д(?:ом)?|г(?:ород)?|пгт|пос(?:елок)?|село|с|п|лит(?:ера)?|корп(?:ус)?|к|стр(?:оение)?|'
  '$_unitMarker'
  r')(?=[\s.\d№])',
  caseSensitive: false,
);
final _reverseUnit = RegExp(r'\(\s*(\d+[а-яa-z]?)\s*кв\.?\s*\)');
// Формат шаблонов «д. 8, 1/Н». Без явного маркера дома такое разделение
// ненадёжно. В частности, дробь в «Мира 8/1» остаётся частью номера дома.
final _bareUnit = RegExp(
  r'((?:^|[\s,])д(?:ом)?\.?\s*\d+[а-яa-z]?)\s*,\s*'
  r'(\d+(?:\s*[-/]?\.?[а-яa-z]|[-/]\d+)?(?:\s*[,;]\s*\d+[а-яa-z]*)*)$',
  caseSensitive: false,
);
final _quotes = RegExp(r'[«»"]');
final _finalDot = RegExp(r'(?<=\d)\.(?=$|[,;])');
final _unit = RegExp(
  r'(?:^|(?<=[\s,;(\d])|(?<=\d[а-яa-z]))'
  '$_unitMarker'
  r'\.?\s*-?\s*№?\s*(\d+)(?:\.0+)?'
  r'(?:([а-яa-z]?)(?:\s*[-/]\s*|\s+)(\d+))?'
  r'(?:\s*(?:-|/\.?)?\s*(?![ксд]\s+\d)([а-яa-z])(?![а-яa-z.\d]))?'
  r'((?:\s*[,;]\s*\d+[а-яa-z]*)+|/)?(?=$|[\s,;.)])',
);
const _localityMarker =
    r'(?:г(?:ород)?|пгт|пос(?:елок)?|село|с|п)(?:\.\s*|\s+)';
final _locality = RegExp(
  r'(?:^|,\s*)'
  '$_localityMarker'
  r'([а-я-]+(?:\s+[а-я-]+)?(?=,|$)|[а-я-]+)(?=,|\s|$)',
);
final _afterInitial = RegExp(r'^[,\s]+(?:(?:д|дом)\.?\s*)?№?\s*\d');
final _knownCity = RegExp(
  r'^(махачкала|каспийск|дербент|избербаш|хасавюрт|буйнакск|кизляр|кизилюрт|'
  r'ленинкент|шамхал-термен|шамхал|тарки|богатыревка|сулак|(?:новый )?кяхулай|'
  r'(?:новый )?хушет|альбурикент|семендер|красноармейское|турали)(?=,|\s|$)',
);
final _region = RegExp(
  r'^(?:\d{6}[,\s]+)?(?:(?:респ(?:ублика)?\.?\s*дагестан|дагестан респ\.?|рд)[,\s]+)?',
);
final _street = RegExp(r'(?:^|\s)(?:ул(?:ица)?)(?:\.|(?=\s|$))');
final _quarter = RegExp(r'(?:^|\s)кв-л\.?');
final _nameSpace = RegExp(r'(?<=[а-яa-z])\s+(?=[а-яa-z])');
final _streetKind = RegExp(
  r'(?:^|\s)(просп(?:ект)?|пр-т|пр-кт|пер(?:еулок)?|пр-д|проезд|туп(?:ик)?)(?:\.|(?=\s|$))',
);
final _house = RegExp(
  r'(?:^|[\s.])(?:(?:дом|д)\.?\s*)?№?\s*(\d+(?:-\d+)?)(?:\.0+)?'
  r'(?:\s*(?:-|лит(?:ера)?\.?)?\s*([а-яa-z]))?'
  r'(?:\s*/\s*(\d+)([а-яa-z]?))?'
  r'(?:\s*(?:корп(?:ус)?|к)\.?\s*(?=[\dа-яa-z])(\d+(?:\.0+)?)?\s*([а-яa-z])?)?'
  r'(?:\s*(?:стр(?:оение)?|с)\.?\s*(\d+)(?:\.0+)?\s*([а-яa-z]?))?$',
);
final _missingHouse = RegExp(
  r'(?:^|\s)(?:корп(?:ус)?|к|стр(?:оение)?|лит(?:ера)?|д(?:ом)?|кв(?:артира)?)\.?$',
);
final _spaces = RegExp(r'\s+');
final _separators = RegExp(r'[,;()]+');
final _letters = RegExp(r'[а-яa-z]');
final _zeroes = RegExp(r'^0+(?=\d)');
final _decimal = RegExp(r'\.0+$');
final _dash = RegExp(r'[‑–—]');
const _lookalikes = 'abcehkmoptxy';
const _cyrillic = 'авсенкмортху';

String _letter(String? s) {
  if (s == null || s.isEmpty) return '';
  final i = _lookalikes.indexOf(s);
  return i < 0 ? s : _cyrillic[i];
}

String _number(String? s) =>
    (s ?? '').replaceFirst(_decimal, '').replaceFirst(_zeroes, '');

String _prepare(String address) => address
    .trim()
    .toLowerCase()
    .replaceAll('ё', 'е')
    .replaceAll(_quotes, '')
    .replaceAll(_finalDot, '')
    .replaceAll(_dash, '-')
    .replaceAll(_spaces, ' ')
    .replaceFirst(_region, '')
    .replaceAllMapped(_reverseUnit, (m) => ' кв. ${m[1]}')
    .replaceFirstMapped(_bareUnit, (m) => '${m[1]}, пом. ${m[2]}');

({String type, String number}) _unitValue(Match m) {
  final type = switch (m[1]!.substring(0, 2)) {
    'по' => '',
    'жи' => 'кв',
    final prefix => prefix,
  };
  final index = m[4] == null ? '' : '${_letter(m[3])}/${_number(m[4])}';
  final number = _number(m[2]) + index + _letter(m[5]);
  return (type: type, number: number);
}

// Одинаковый номер уже может быть в адресе. Разные номера сохраняем
// для проверки конфликта, даже если одна колонка называется «Помещение».
String _withUnit(String address, String unit) {
  if (unit.isEmpty) return address;
  if (address.isEmpty) return unit;
  final inline = _unit.firstMatch(_prepare(address));
  final separate = _unit.firstMatch(_prepare(unit));
  if (inline != null && separate != null) {
    final a = _unitValue(inline);
    final b = _unitValue(separate);
    if (a.number == b.number && inline[6] == separate[6]) {
      if (b.type.isEmpty || a.type == b.type) return address;
      if (a.type.isEmpty && _bareUnit.hasMatch(address)) {
        return address.replaceFirstMapped(_bareUnit, (m) => '${m[1]}, $unit');
      }
    }
  }
  final explicit = address.replaceFirstMapped(
    _bareUnit,
    (m) => '${m[1]}, пом. ${m[2]}',
  );
  return '$explicit, $unit';
}

typedef _Key = ({String address, String locality, String unitType});

_Key? _key(String address, bool apartments) {
  var value = _prepare(address);
  var city = _locality.firstMatch(value) ?? _knownCity.firstMatch(value);
  // «Г. Гаджиева 7» — инициал, если за фамилией сразу идёт номер дома.
  if (city != null &&
      city.start == 0 &&
      !_knownCity.hasMatch(city[1]!) &&
      _afterInitial.hasMatch(value.substring(city.end))) {
    city = null;
  }
  if (city != null) value = value.replaceRange(city.start, city.end, ' ');

  String unit = '', unitType = '';
  bool conflict = false;
  value = value.replaceAllMapped(_unit, (m) {
    if (apartments) {
      final (:type, :number) = _unitValue(m);
      // Перечень номеров или оборванная дробь не определяют одну квартиру.
      if (m[6] != null ||
          unit.isNotEmpty && unit != number ||
          type.isNotEmpty && unitType.isNotEmpty && type != unitType) {
        conflict = true;
      }
      unit = number;
      if (type.isNotEmpty) unitType = type;
    }
    // Сохраняем все остальные части адреса, даже если они идут после квартиры.
    return ' ';
  });
  if (apartments && (unit.isEmpty || conflict)) return null;
  value = value.replaceAll(_separators, ' ').replaceAll(_spaces, ' ').trim();
  final house = _house.firstMatch(value);
  if (house == null) return null;
  var street = value.substring(0, house.start).trim().replaceAll(_street, ' ');
  if (_missingHouse.hasMatch(street)) return null;
  var kind = '';
  street = street
      .replaceAllMapped(_streetKind, (m) {
        kind = switch (m[1]!) {
          'пер' || 'переулок' => 'пер',
          'пр-д' || 'проезд' => 'проезд',
          'туп' || 'тупик' => 'тупик',
          _ => 'проспект',
        };
        return ' ';
      })
      .replaceAll('.', ' ')
      .replaceAll(_quarter, ' квартал ')
      .replaceAll(_nameSpace, '')
      .replaceAll(_spaces, ' ')
      .trim();
  if (!_letters.hasMatch(street)) return null;
  final corpus = _number(house[5]);
  final prefix = _letter(house[2]);
  final suffix = _letter(house[6]);
  if (prefix.isNotEmpty && suffix.isNotEmpty && prefix != suffix) return null;
  final key = [
    street,
    kind,
    _number(house[1]),
    prefix.isEmpty ? suffix : prefix,
    _number(house[3]) + _letter(house[4]),
    corpus == '0' ? '' : corpus,
    _number(house[7]) + _letter(house[8]),
    unit,
  ].join('|');
  return (address: key, locality: city?[1] ?? '', unitType: unitType);
}

List<LocalMatch> compareLocalAddresses(
  (List<String>, List<String>, bool) data, {
  List<String>? referenceAccounts,
}) {
  final index = <String, List<(_Key, int)>>{};
  for (final (i, address) in data.$2.indexed) {
    final key = _key(address, data.$3);
    if (key != null) (index[key.address] ??= []).add((key, i));
  }
  bool compatible(String a, String b) => a.isEmpty || b.isEmpty || a == b;
  final results = <LocalMatch>[];
  final firstByTarget = <Object, int>{};
  final accountSpaces = RegExp(r'\s+');
  LocalMatch conflict(String source) =>
      (source: source, reference: '', status: AddressMatch.ambiguous);
  for (final address in data.$1) {
    final key = _key(address, data.$3);
    final hits = <int>[];
    if (key != null) {
      for (final (ref, i) in index[key.address] ?? const <(_Key, int)>[]) {
        if (compatible(key.locality, ref.locality) &&
            compatible(key.unitType, ref.unitType)) {
          hits.add(i);
          if (hits.length == 3) break;
        }
      }
    }
    if (data.$3 && hits.length == 1) {
      // У разных строк эталона может быть один ЛС. Когда ЛС не указан,
      // проверяем уникальность самой строки. Первая строка не имеет приоритета.
      final i = hits.single;
      final account = referenceAccounts
          ?.elementAtOrNull(i)
          ?.replaceAll(accountSpaces, '')
          .toUpperCase();
      final target = account == null || const {'', '-', '—'}.contains(account)
          ? i
          : account;
      final first = firstByTarget.putIfAbsent(target, () => results.length);
      if (first < results.length) {
        results[first] = conflict(results[first].source);
        results.add(conflict(address));
        continue;
      }
    }
    results.add((
      source: address,
      reference: hits.map((i) => data.$2[i]).join(' / '),
      status: key == null
          ? AddressMatch.invalid
          : hits.isEmpty
          ? AddressMatch.missing
          : hits.length == 1
          ? AddressMatch.equal
          : AddressMatch.ambiguous,
    ));
  }
  return results;
}

Uint8List exportLocalMatches(List<LocalMatch> rows) {
  String cell(String value) {
    final safe = RegExp(r'^\s*[=+@-]').hasMatch(value) ? "'$value" : value;
    return '"${safe.replaceAll('"', '""')}"';
  }

  final buffer = StringBuffer('\ufeffПроверяемый адрес;Эталон;Результат\r\n');
  for (final row in rows) {
    buffer.write(
      '${cell(row.source)};${cell(row.reference)};${cell(row.label)}\r\n',
    );
  }
  return utf8.encode(buffer.toString());
}
