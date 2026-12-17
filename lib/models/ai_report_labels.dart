/// Восстанавливаем названия только в исходном тексте. В названии организации
/// тоже может встретиться «Дом А» — повторно его разбирать нельзя.
String restoreReportLabels(String text, Map<String, String> labels) {
  if (labels.isEmpty) return text;
  final output = StringBuffer();
  var cursor = 0;
  for (final match in _object.allMatches(text)) {
    var start = match.start + match[1]!.length;
    if (start < cursor) continue;
    var noun = match[2]!;
    final lower = noun.toLowerCase();
    final kind = lower.startsWith('дом')
        ? 'Дом'
        : lower.startsWith('котельн')
        ? 'Котельная'
        : 'УК';
    final first = _readLabel(text, match.end, kind, labels);
    if (first == null) continue;
    final names = [first.name];
    final joins = <String>[];
    var end = first.end;
    if (_plural.contains(lower)) {
      while (true) {
        final join = _separator.matchAsPrefix(text, end);
        if (join == null) break;
        final next = _readLabel(text, join.end, kind, labels);
        if (next == null) break;
        names.add(next.name);
        joins.add(join[0]!);
        end = next.end;
      }
    }
    // Кавычки могут обрамлять и букву, и всё обозначение.
    if (start > cursor &&
        end < text.length &&
        _quotes[text[start - 1]] == text[end]) {
      start--;
      end++;
    }
    var preceding = text.substring(cursor, start);
    // В обороте «к объекту Дом А» падеж уже задан словом «объект».
    // Убираем его только после успешной расшифровки одиночной метки.
    if (kind == 'Дом' && names.length == 1) {
      final site = _siteBeforeHouse.firstMatch(preceding);
      if (site != null) {
        final preposition = switch (site[2]) {
          null => '',
          'на' => 'в ',
          _ => 'В ',
        };
        preceding =
            '${preceding.substring(0, site.start)}${site[1]}$preposition';
        noun = '${site[3]!.startsWith('О') ? 'Дом' : 'дом'}${site[4] ?? ''}';
      }
    }
    output.write(preceding);
    final legal = kind == 'УК' && names.every(_company.hasMatch);
    final address = kind == 'Дом' && names.any(_address.hasMatch);
    final afterPo = address && _afterPo.hasMatch(preceding);
    final numbered = address && (names.length > 1 || afterPo)
        ? _numberedHouses(names, joins)
        : null;
    // В ответе иногда остаётся именительный падеж кода, например «У Дом А».
    if (!legal && (!afterPo || numbered != null)) {
      final genitive = lower == 'дом' && _afterU.hasMatch(preceding);
      output.write(genitive ? 'дома ' : '$noun ');
    }
    if (numbered != null) {
      output.write(numbered);
      cursor = end;
      continue;
    }
    if (address) {
      final multiple =
          names.length > 1 || (_plural.contains(lower) && lower != 'дома');
      if (!afterPo) output.write('по ');
      output.write(multiple ? 'адресам ' : 'адресу ');
    }
    for (var i = 0; i < names.length; i++) {
      if (i > 0) output.write(joins[i - 1]);
      var name = names[i];
      if (kind == 'Котельная') name = name.replaceFirst(_boilerPrefix, '');
      if (kind == 'Дом' && !address) {
        name = name.replaceFirst(_houseNumberPrefix, '');
      }
      if (legal ||
          (address && names.length == 1) ||
          _number.hasMatch(name) ||
          _company.hasMatch(name) ||
          _quotes[name[0]] == name[name.length - 1] ||
          (name.contains('«') && name.endsWith('»'))) {
        output.write(name);
      } else {
        output.write('«$name»');
      }
    }
    cursor = end;
  }
  if (cursor == 0) return text;
  output.write(text.substring(cursor));
  return output.toString();
}

// Если адреса различаются только номером, не повторяем весь путь до улицы.
// При разных корпусах, неоднозначной записи или совпадении номеров ничего
// не сокращаем. В таблице каждая строка по-прежнему содержит полный адрес.
final _streetAndNumber = RegExp(
  r'^(.+),\s*(?:д\.|дом)\s*№?\s*(\d+[а-яa-z]?)$',
  caseSensitive: false,
);

String? _numberedHouses(List<String> names, List<String> joins) {
  String? street;
  final numbers = <String>{};
  for (final name in names) {
    final parts = _streetAndNumber.firstMatch(name);
    if (parts == null || !numbers.add(parts[2]!)) return null;
    street ??= parts[1]!;
    if (street != parts[1]) return null;
  }
  final result = StringBuffer('№ ');
  var index = 0;
  for (final number in numbers) {
    if (index > 0) result.write(joins[index - 1]);
    result.write(number);
    index++;
  }
  return '$result ($street)';
}

const _quotes = {'«': '»', '„': '“', '“': '”', '"': '"'};
const _plural = {
  'дома',
  'домов',
  'домам',
  'домами',
  'домах',
  'котельные',
  'котельных',
  'котельным',
  'котельными',
  'ук',
};

final _object = RegExp(
  r'(^|[^\p{L}\p{N}_])(дом(?:а|у|ом|е|ов|ам|ами|ах)?|котельн(?:ая|ой|ою|ую|ые|ых|ым|ыми)|УК)[ \t\u00a0\u202f]+',
  caseSensitive: false,
  unicode: true,
);
final _separator = RegExp(
  r'(?:[ \t\u00a0\u202f]*,[ \t\u00a0\u202f]*|[ \t\u00a0\u202f]+(?:и|или|либо)[ \t\u00a0\u202f]+)',
);
final _code = RegExp(
  r'([«„“"]?)([А-ЯЁ]+)(?![\p{L}\p{N}_]|[-/][\p{L}\p{N}])',
  unicode: true,
);
final _initials = RegExp(r'\.\s*[А-ЯЁ]\.');
final _siteBeforeHouse = RegExp(
  r'(^|[^\p{L}\p{N}_])(?:(на)[ \t\u00a0\u202f]+(?=объекте))?(объект)(а|у|е|ом)?[ \t\u00a0\u202f]+$',
  unicode: true,
  caseSensitive: false,
);
final _afterU = RegExp(
  r'(?:^|[^\p{L}\p{N}_])[Уу][ \t\u00a0\u202f]+$',
  unicode: true,
);
final _afterPo = RegExp(
  r'(?:^|[^\p{L}\p{N}_])по[ \t\u00a0\u202f]+$',
  unicode: true,
  caseSensitive: false,
);
final _company = RegExp(
  r'^(?:ООО|АО|ОАО|ПАО|ЗАО|ИП|МУП|ГУП|ТСЖ|УК|ЖСК)(?=[\s«"])',
);
final _address = RegExp(
  r'(?:^|[\s,])(?:ул|пер|просп|пр-т|ш|пл|мкр|г|пос|д|б-р)\.|(?:^|\s)(?:улица|переулок|проспект|микрорайон|бульвар|шоссе|площадь|набережная)\s|,\s*\d',
  caseSensitive: false,
);
final _number = RegExp(r'^(?:№|\d)');
final _boilerPrefix = RegExp(r'^котельная\s+(?=\S)', caseSensitive: false);
final _houseNumberPrefix = RegExp(
  r'^(?:дом|д\.)\s+(?=№|\d)',
  caseSensitive: false,
);

({String name, int end})? _readLabel(
  String text,
  int start,
  String kind,
  Map<String, String> labels,
) {
  final token = _code.matchAsPrefix(text, start);
  if (token == null) return null;
  final name = labels['$kind ${token[2]}']?.trim();
  if (name == null || name.isEmpty) return null;
  var end = token.end;
  final close = _quotes[token[1]];
  if (close != null) {
    if (end == text.length || text[end] != close) return null;
    end++;
  } else if (_initials.matchAsPrefix(text, end) != null) {
    return null;
  }
  return (name: name, end: end);
}
