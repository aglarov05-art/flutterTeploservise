/// A single, precompiled query shared by the map, pickers and Drift's
/// regexp_moor_ffi function. Patterns never contain unescaped user input.
class AddressSearchQuery {
  AddressSearchQuery(String query, {this.identifierMinLength = 5})
    : text = query.trim().toLowerCase(),
      terms = _parse(query.trim().toLowerCase());

  final String text;
  final int identifierMinLength;
  final List<AddressSearchTerm> terms;
  bool get isEmpty => text.isEmpty;
  bool get partialIdentifier =>
      text.length >= identifierMinLength ||
      text.length >= 2 && (text.contains(':') || text.contains('-'));

  bool matches(
    String address, {
    Iterable<String?> extra = const [],
    Iterable<String?> identifiers = const [],
  }) => score(address, extra: extra, identifiers: identifiers) > 0;

  /// Score once per row. Every word and every explicitly typed number must
  /// match. A house suffix is optional only when the query omits it.
  double score(
    String address, {
    Iterable<String?> extra = const [],
    Iterable<String?> identifiers = const [],
  }) {
    if (isEmpty) return 1;
    var best = _score(address);
    if (best == 100) return 1;
    for (final id in identifiers) {
      if (id == null || id.isEmpty) continue;
      final literal = id.toLowerCase();
      if (literal == text) return 1;
      if (partialIdentifier && literal.contains(text) && best < 95) best = 95;
    }
    if (extra.isNotEmpty) {
      for (final field in extra) {
        if (field == null || field.isEmpty) continue;
        final secondary = _score(field);
        if (secondary > 0 && secondary - 5 > best) best = secondary - 5;
      }
      // A person and their address may be in different fields.
      if (best == 0 && terms.length > 1) {
        final combined = _score(
          [address, ...extra.whereType<String>()].join('; '),
        );
        if (combined > 0) best = combined - 10;
      }
    }
    return best / 100;
  }

  int _score(String value) {
    if (value.isEmpty) return 0;
    var penalty = 0;
    for (final term in terms) {
      if (term.precise?.hasMatch(value) ?? false) continue;
      if (!term.accepts.hasMatch(value)) return 0;
      penalty += term.penalty;
    }
    return 100 - penalty.clamp(0, 80);
  }

  /// Stable within the same rank. No repeated parsing in a sort comparator.
  List<T> ranked<T>(
    Iterable<T> items,
    String Function(T) address, {
    Iterable<String?> Function(T)? extra,
    Iterable<String?> Function(T)? identifiers,
    int? limit,
  }) {
    if (limit != null && limit <= 0) return [];
    if (isEmpty) return (limit == null ? items : items.take(limit)).toList();
    final buckets = <double, List<T>>{};
    for (final item in items) {
      final match = score(
        address(item),
        extra: extra?.call(item) ?? const [],
        identifiers: identifiers?.call(item) ?? const [],
      );
      if (match <= 0) continue;
      final bucket = buckets[match] ??= [];
      if (limit == null || bucket.length < limit) bucket.add(item);
      if (match == 1 && bucket.length == limit) break;
    }
    final ranks = buckets.keys.toList()..sort((a, b) => b.compareTo(a));
    final result = ranks.expand((rank) => buckets[rank]!);
    return (limit == null ? result : result.take(limit)).toList();
  }
}

/// [requiredDigits] is a cheap SQLite prefilter, never a match by itself.
class AddressSearchTerm {
  AddressSearchTerm(
    String accepted, {
    String? exact,
    this.requiredDigits,
    this.wordGlobs = const [],
    this.typoGlobs = const [],
    this.addressOnly = false,
    this.penalty = 0,
  }) : accepts = RegExp(accepted, caseSensitive: false),
       precise = exact == null ? null : RegExp(exact, caseSensitive: false);

  final RegExp accepts;
  final RegExp? precise;
  final String? requiredDigits;
  final List<String> wordGlobs;
  final List<String> typoGlobs;
  final bool addressOnly;
  final int penalty;
}

const _letters = 'а-яёa-z';
const _unit =
    r'(?:кв(?:артира|-ра)?|пом(?:ещ(?:ение)?)?|комн(?:ата)?|оф(?:ис)?)';
const _corp = r'(?:кор(?:п(?:ус)?)?|блок|[кk])';
const _building = r'(?:стр(?:оение)?|[сc])';
const _house = r'(?:д(?:ом)?|вл(?:адение)?)';
const _gap = r'[\s.№]*';
const _mark = '(?:$_house|$_unit|$_corp|$_building)';
const _partStart = '(?:(?<![$_letters])|(?<=\\d[$_letters]))';
const _partEnd = '(?![$_letters]|\\d)';
const _suffixEnd =
    '(?:(?![$_letters]|\\d)|(?=(?:$_corp|$_building|$_unit)$_gap\\d))';
const _singleLetter = '(?![ксck]$_gap\\d)[$_letters]$_suffixEnd';
const _letterGap =
    '(?:\\s*[-–—/]\\s*|[ ,]*(?:(?:лит(?:ера?)?|$_corp|$_building|линия)(?![$_letters])$_gap)?)';
const _numberEnd = r'(?!\d)';
const _streetNumber =
    r'(?:лет(?:ия)?|года|января|февраля|марта|апреля|мая|июня|июля|августа|'
    r'сентября|октября|ноября|декабря|бакин[а-яё]*|мкр|микрорайон|квартал|проезд|переулок|тупик|км)';
const _streetOrder = r'(?:линия|лн|проезд|пр-д|тупик|туп|пер|мкр)';
final _streetBefore = RegExp(
  '(?<![$_letters])$_streetOrder'
  r'\.?\s*$',
);
final _ordinal = RegExp(r'\d\s*[-–—]\s*[яйе]$');
const _numberedStreet =
    r'(?:\d+\s*[-–—]\s*[яйе]|линия|лн|проезд|пр-д|тупик|туп)(?![а-яё])';
const _cities = {
  'махачкала',
  'каспийск',
  'дербент',
  'избербаш',
  'хасавюрт',
  'буйнакск',
  'кизляр',
  'кизилюрт',
  'ленинкент',
  'шамхал',
  'тарки',
  'богатыревка',
  'сулак',
  'кяхулай',
  'хушет',
  'альбурикент',
  'семендер',
  'красноармейское',
  'турали',
};
final _locality =
    '(?<![$_letters])(?:${_cities.join('|')}|г|город|пгт|село|поселок|пос)(?![$_letters])';
final _numbers = RegExp(
  '(?:$_partStart($_mark)$_gap)?'
  r'(\d+)(?:\s*[-–—]\s*(\d+))?'
  '(?:$_letterGap($_singleLetter))?'
  r'(?:\s*/\s*(\d+)([а-яёa-z]?))?',
);
final _streetSuffix = RegExp(
  '^\\s*[-–—]?\\s*(?:$_streetNumber|линия)$_partEnd',
);
final _word = RegExp(r'[а-яёa-z]+');
final _zeroes = RegExp(r'^0+(?=\d)');
final _prefix = RegExp(
  r'^(?:\d{6}[,\s]+(?=[а-яё]))?(?:(?:респ(?:ублика)?\.?\s*дагестан|дагестан респ\.?|рд)[,\s]+)?',
);
final _aliases = RegExp(
  r'пр-кт|пр-т|пр-д|б-р|кв-л|мк-рн|мкр-н|р-н|амед[- ]хана|амет[- ]?хана|шам[- ]тер(?:мен)?|портшоссе',
);
const _expanded = {
  'пр-кт': 'проспект',
  'пр-т': 'проспект',
  'пр-д': 'проезд',
  'б-р': 'бульвар',
  'кв-л': 'квартал',
  'мк-рн': 'микрорайон',
  'мкр-н': 'микрорайон',
  'р-н': 'район',
  'портшоссе': 'порт шоссе',
};
const _ignore = {
  'ул',
  'улица',
  'проспект',
  'просп',
  'пр',
  'бульвар',
  'бул',
  'пл',
  'площадь',
  'набережная',
  'наб',
  'аллея',
  'ал',
  'город',
  'г',
  'респ',
  'республика',
  'пос',
  'поселок',
  'п',
  'село',
  'с',
  'пгт',
  'район',
  'имени',
  'им',
  'д',
  'дом',
  'корп',
  'корпус',
  'кв',
  'квартира',
  'лит',
  'литера',
  'стр',
  'строение',
};
const _kinds = {
  'пер': 'пер(?:еулок)?',
  'переулок': 'пер(?:еулок)?',
  'проезд': 'пр(?:оезд|-?д)',
  'прд': 'пр(?:оезд|-?д)',
  'ш': 'ш(?:оссе)?',
  'шоссе': 'ш(?:оссе)?',
  'туп': 'туп(?:ик)?',
  'тупик': 'туп(?:ик)?',
  'линия': '(?:линия|лн)',
  'лн': '(?:линия|лн)',
  'квартал': '(?:квартал|кв-л)',
  'мкр': '(?:мк-?р-?н?|микрорайон)',
  'микрорайон': '(?:мк-?р-?н?|микрорайон)',
};
// Local address comparison uses the same Latin/Cyrillic pairs.
const _latin = 'abcehkmoptxy';
const _russian = 'авсенкмортху';
String _letter(String value) {
  final index = _latin.indexOf(value);
  final i = index >= 0 ? index : _russian.indexOf(value);
  if (i < 0) return value;
  return '[${_latin[i]}${_russian[i]}${i == 3 ? 'ё' : ''}]';
}

const _keys = 'qwertyuiop[]asdfghjkl;\'zxcvbnm,.';
const _layout = 'йцукенгшщзхъфывапролджэячсмитьбю';
final _english = RegExp(r'^[a-z]{3,}$');
String _spell(String word) => word.split('').map(_letter).join();

// Only known letters are passed here. SQLite NOCASE folds ASCII only.
String _glob(String word) => word.split('').map((ch) {
  final chars = _letter(ch).replaceAll('[', '').replaceAll(']', '');
  return '[$chars${chars.toUpperCase()}]';
}).join();

// A single edit is either in one half, or swaps the middle pair. Factoring
// common fragments keeps the SQL parameter O(n log n) instead of O(n²).
String _oneEdit(String word) {
  if (word.length == 1) return '(?:[$_letters]?|[$_letters]${_letter(word)})';
  final mid = word.length ~/ 2;
  final left = word.substring(0, mid), right = word.substring(mid);
  final swap =
      word.substring(0, mid - 1) +
      word[mid] +
      word[mid - 1] +
      word.substring(mid + 1);
  return '(?:${_oneEdit(left)}${_spell(right)}|${_spell(left)}${_oneEdit(right)}|${_spell(swap)})';
}

AddressSearchTerm _textTerm(String word) {
  final kind = _kinds[word];
  if (kind != null) {
    return AddressSearchTerm('(?<![$_letters])$kind(?![$_letters])');
  }
  if (const {'ма', 'мах', 'маха'}.contains(word)) {
    // The common city prefix must not drown out Магомедтагирова.
    return AddressSearchTerm(
      '(?<![$_letters])(?!махачкала(?![$_letters]))${_spell(word)}',
    );
  }
  final names = <String>{word};
  if (_english.hasMatch(word)) {
    names.add(word.split('').map((ch) => _layout[_keys.indexOf(ch)]).join());
  }
  final variants = names.map(_spell).toSet();
  if (word == 'амет') variants.add('аме[тд]');
  if (word == 'шамхал') variants.add('шам(?=[- ]тер)');
  final literal = '(?:${variants.join('|')})';
  final whole = '(?<![$_letters])$literal(?![$_letters])';
  // Limit expansion on identifiers and long pasted strings.
  final fuzzy = word.length >= 6 && word.length <= 20;
  final accepted = fuzzy
      ? '$literal|(?<![$_letters])${_oneEdit(word)}(?![$_letters])'
      : literal;
  // One edit (including a swap) leaves the first or the last fragment
  // untouched. Leave one letter between them to cover a swap in the middle.
  final width = (word.length - 1) ~/ 2;
  return AddressSearchTerm(
    accepted,
    exact: whole,
    penalty: 12,
    wordGlobs: variants.length == names.length
        ? names.map(_glob).toList()
        : const [],
    typoGlobs: !fuzzy
        ? const []
        : [
            _glob(word.substring(0, width)),
            _glob(word.substring(word.length - width)),
          ],
  );
}

AddressSearchTerm _numberTerm(
  RegExpMatch m,
  String field,
  Set<String> explicit,
) {
  final main = m[2]!.replaceFirst(_zeroes, '');
  String number(String n) => '0*${n.replaceFirst(_zeroes, '')}$_numberEnd';
  var value = number(main);
  if (m[3] != null) value += '\\s*[-–—]\\s*${number(m[3]!)}';
  if (m[4] != null) {
    value += '$_letterGap(?![ксck]$_gap\\d)${_letter(m[4]!)}$_suffixEnd';
  }
  if (m[5] != null) {
    value += '\\s*/\\s*${number(m[5]!)}';
    if (m[6]!.isNotEmpty) value += _letter(m[6]!);
  }
  final String lead;
  final String end;
  switch (field) {
    case 'house':
      // A bare house must not be a fraction, apartment, block or street
      // number. Explicit «д.2» is also accepted without a space.
      lead =
          '(?:$_partStart$_house$_gap|'
          '(?:^|(?<=[\\s,;.№])|(?<=[$_letters]{3}))'
          '(?<!$_partStart(?:$_unit|$_corp|$_building|лит(?:ера?)?|$_streetOrder)$_gap)'
          r'(?<!\d\s*[/\-]\s*)(?<!\d[а-яёa-z]?[\s,.;]+))';
      end =
          '(?!\\s*[-–—]?\\s*(?:$_streetNumber|[йя]|линия(?!\\s+$_singleLetter))$_partEnd)';
    case 'unit':
      lead =
          '(?:$_partStart$_unit$_gap|'
          r'(?<=\d[а-яёa-z]?\s*[,.;]\s*)|(?<=\d[а-яёa-z]?\s+))';
      end = '';
    case 'corp':
      lead = '$_partStart$_corp$_gap';
      end = '';
    case 'building':
      lead = '$_partStart$_building$_gap';
      end = '';
    default:
      lead = r'(?<!\d)';
      end = '';
  }
  final accepted = '$lead$value$end';
  final more =
      '(?!$_letterGap$_singleLetter|\\s*[/–—-]\\s*\\d'
      '${field == 'house' && !explicit.contains('corp') ? '|[ ,]*$_corp$_gap\\d' : ''}'
      '${field == 'house' && !explicit.contains('building') ? '|[ ,]*$_building$_gap\\d' : ''})';
  return AddressSearchTerm(
    accepted,
    exact: '$accepted$more',
    requiredDigits: main,
    penalty: 20,
  );
}

List<AddressSearchTerm> _parse(String text) {
  if (text.isEmpty) return const [];
  final raw = text.replaceAll('ё', 'е').replaceFirst(_prefix, '');
  // Keep SQL size and pattern expansion bounded even for pasted documents.
  if (raw.length > 256 || raw.contains(':')) {
    return [AddressSearchTerm(RegExp.escape(text))];
  }
  final parts = <AddressSearchTerm>[];
  final numbers = <(RegExpMatch, String)>[];
  var haveHouse = false;
  final withoutNumbers = raw.replaceAllMapped(_numbers, (match) {
    final m = match as RegExpMatch;
    final tag = m[1] ?? '';
    final String field;
    if (tag.startsWith('кв') ||
        tag.startsWith('пом') ||
        tag.startsWith('комн') ||
        tag.startsWith('оф')) {
      field = 'unit';
    } else if (tag.startsWith('к') || tag == 'k' || tag == 'блок') {
      field = 'corp';
    } else if (tag.startsWith('с') || tag == 'c') {
      field = 'building';
    } else if (tag.isEmpty &&
        (_streetSuffix.hasMatch(raw.substring(m.end)) ||
            _ordinal.hasMatch(m[0]!) ||
            _streetBefore.hasMatch(raw.substring(0, m.start)))) {
      field = 'street';
    } else if (tag.isEmpty && haveHouse) {
      field = 'unit';
    } else {
      field = 'house';
      haveHouse = true;
    }
    numbers.add((m, field));
    return ' ';
  });
  final explicit = numbers.map((n) => n.$2).toSet();
  for (final (match, role) in numbers) {
    parts.add(_numberTerm(match, role, explicit));
  }
  final prepared = withoutNumbers.replaceAllMapped(_aliases, (m) {
    final key = m[0]!;
    return _expanded[key] ??
        (key.startsWith('ам') ? 'амет хана' : 'шамхал термен');
  });
  final words = _word.allMatches(prepared).map((m) => m[0]!).toSet();
  final hasStreet = words.any(
    (word) =>
        word.length >= 2 &&
        !_ignore.contains(word) &&
        !_cities.contains(word) &&
        !_kinds.containsKey(word),
  );
  for (final word in words) {
    if (_cities.contains(word)) {
      final city = '(?<![$_letters])${_spell(word)}(?![$_letters])';
      parts.add(
        hasStreet || haveHouse
            ? AddressSearchTerm(
                '$city|^(?!.*$_locality)',
                exact: city,
                penalty: 6,
                addressOnly: true,
              )
            : _textTerm(word),
      );
    } else if (hasStreet && word.length == 1 && !_ignore.contains(word)) {
      parts.add(
        AddressSearchTerm(
          '',
          exact: '(?<![$_letters])${_letter(word)}',
          penalty: 4,
        ),
      );
    } else if (!_ignore.contains(word)) {
      parts.add(_textTerm(word));
    }
  }
  if (hasStreet && haveHouse && !explicit.contains('street')) {
    parts.add(
      AddressSearchTerm('', exact: '^(?!.*$_numberedStreet)', penalty: 4),
    );
  }
  if (hasStreet && words.any(const {'проспект', 'просп', 'пр'}.contains)) {
    parts.add(
      AddressSearchTerm(
        '',
        exact: r'(?<![а-яё])пр(?:осп(?:ект)?|-?к?т)?(?![а-яё]|-д)',
        penalty: 4,
      ),
    );
  }
  // A marker on its own (e.g. «ул») must not select the entire directory.
  if (parts.isEmpty && words.isNotEmpty) return [AddressSearchTerm('(?!)')];
  if (parts.isEmpty || parts.length > 16) {
    return [AddressSearchTerm(RegExp.escape(text))];
  }
  return List.unmodifiable(parts);
}

class AddressSearchHelper {
  AddressSearchHelper._();

  // Стоп-слова для нормализации адресов (от длинных к коротким)
  static const List<String> _stopWords = [
    'улица',
    'ул.',
    'ул',
    'проспект',
    'просп.',
    'пр-кт',
    'пр-т',
    'пр.',
    'переулок',
    'пер.',
    'пер',
    'бульвар',
    'бул.',
    'б-р',
    'площадь',
    'пл.',
    'шоссе',
    'ш.',
    'набережная',
    'наб.',
    'проезд',
    'пр-д',
    'тупик',
    'туп.',
    'аллея',
    'ал.',
    'дом',
    'д.',
    'д',
    'корпус',
    'корп.',
    'к.',
    'строение',
    'стр.',
    'с.',
    'квартира',
    'кв.',
    'кв',
    'город',
    'г.',
    'г',
    'село',
    'с.',
    'посёлок',
    'поселок',
    'пос.',
    'п.',
    'район',
    'р-н',
    'республика',
    'респ.',
  ];

  /// Регулярка удаления стоп-слов строго по границе слова:
  /// - `(?<![\p{L}\p{N}])` не даёт вырезать «д»/«г»/«ул» из середины слов
  ///   (иначе «Даганова» ломалась в «а анова», а «Булача» в «б ача»);
  /// - `(?![\p{L}])` позволяет снимать слитные сокращения перед цифрами
  ///   (например, «д.19б» → «19б», «к.2» → «2»).
  static final RegExp _stopWordsRegex = (() {
    final sorted = _stopWords.toSet().toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    final escaped = sorted.map(RegExp.escape).join('|');
    return RegExp(
      r'(?<![\p{L}\p{N}])(?:' + escaped + r')(?![\p{L}])',
      unicode: true,
    );
  })();

  /// Нормализует адресную строку: lowercase, удаление стоп-слов, пунктуации и лишних пробелов.
  static String normalize(String address) {
    var result = address.toLowerCase().replaceAll('ё', 'е');

    result = result.replaceAll(_stopWordsRegex, ' ');

    // Удаление пунктуации (оставляем только буквы, цифры, пробелы)
    result = result.replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ');

    // Схлопывание пробелов
    result = result
        .split(RegExp(r'\s+'))
        .where((s) => s.isNotEmpty)
        .join(' ')
        .trim();

    return result;
  }

  /// Разбивает нормализованную строку на токены.
  static List<String> tokenize(String text) {
    return normalize(text).split(' ').where((s) => s.isNotEmpty).toList();
  }

  static bool fuzzyMatch(String query, String candidate) =>
      AddressSearchQuery(query).matches(candidate);

  static bool matchesHouse(
    String query, {
    required String name,
    String? managementCompany,
    String? cadastralNumber,
    String? fiasHouseGuid,
  }) => AddressSearchQuery(query).matches(
    name,
    extra: [managementCompany],
    identifiers: [cadastralNumber, fiasHouseGuid],
  );

  static double matchScore(String query, String candidate) =>
      AddressSearchQuery(query).score(candidate);
}
