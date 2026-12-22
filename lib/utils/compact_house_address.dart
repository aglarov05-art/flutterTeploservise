/// Presentation only. Keep the original name for identity, matching, sorting,
/// copying, editing and documents. The locality must travel with the title.
class CompactHouseAddress {
  const CompactHouseAddress(this.title, [this.locality = '', this.distinction]);

  final String title;
  final String locality;

  /// Distinct part of a nearly identical given name, e.g. «кима» vs «лима».
  final String? distinction;

  String get label => locality.isEmpty ? title : '$title · $locality';
}

// Only explicit, reversible contractions. Never infer that a given name is
// unique from the current page. E.g. three different streets would become
// «А. Исмаилова». Unknown names and ambiguous initial/surname pairs stay whole.
const _streetNames = <String, List<String>>{
  'а. исмаилова': ['абдулхакима', 'абдулхалима', 'абдурахмана'],
  'а. алиева': ['али', 'азиза', 'абдуллы'],
  'а. абдуллаева': ['ацы', 'абдурахмана'],
  'д. далгата': ['джамала', 'дженнет'],
  'м. исаева': ['магомеда', 'магомедхана'],
  'а. акушинского': ['али-гаджи'],
  'а. султана': ['амет-хана'],
  'а. кадырова': ['ахмата-хаджи'],
  'а. сулейманова': ['абдул-вагаба'],
  'а. юсупова': ['абдулхамида'],
  'а. шахбанова': ['абдуразака'],
  'а. атаева': ['абу-муслима'],
  'д. атаева': ['джамалутдина'],
  'ж. гаджимурадова': ['жамидина'],
  'з. космодемьянской': ['зои'],
  'и. урадинского': ['ибрагима-хаджи'],
  'к. темирбулатовой': ['кадрии'],
  'м. ахвахского': ['муртузали'],
  'м. гаджиева': ['магомета'],
  'м. гамзатова': ['магомеда'],
  'м. ибрагимова': ['магомеда'],
  'м. ярагского': ['магомеда'],
  'н. магомедова': ['нигматулы'],
  'р. гамзатова': ['расула'],
  'с. стальского': ['сулеймана'],
  'х. магомедова': ['хизри'],
};

const _streets = {
  'улица': 'ул.',
  'ул': 'ул.',
  'проспект': 'пр-т',
  'просп': 'пр-т',
  'пр-кт': 'пр-кт',
  'пр-т': 'пр-т',
  'проезд': 'пр-д',
  'пр-д': 'пр-д',
  'переулок': 'пер.',
  'пер': 'пер.',
  'тупик': 'туп.',
  'туп': 'туп.',
  'шоссе': 'ш.',
  'площадь': 'пл.',
  'набережная': 'наб.',
  'бульвар': 'б-р',
  'линия': 'линия',
};
const _parts = {
  'микрорайон': 'мкр',
  'мкр': 'мкр',
  'квартал': 'кв-л',
  'территория': 'тер.',
  'район': 'р-н',
  'посёлок': 'пос.',
  'поселок': 'пос.',
  'село': 'с.',
  'деревня': 'дер.',
  'станица': 'ст-ца',
  'город': 'г.',
  'дом': 'д.',
  'владение': 'вл.',
  'домовладение': 'домовл.',
  'строение': 'стр.',
  'корпус': 'корп.',
  'литера': 'лит.',
  'квартира': 'кв.',
};
final _postal = RegExp(r'^\d{6}$');
final _region = RegExp(
  r'^(?:республика|респ\.?)\s+.+$|^.+\s+(?:республика|респ\.?|область|обл\.?|край)$',
  caseSensitive: false,
);
final _city = RegExp(
  r'^(?:городской округ\s+)?(?:город|г\.?)\s+(.+)$',
  caseSensitive: false,
);
final _settlement = RegExp(
  r'^пос[её]лок\s+городского\s+типа\s+',
  caseSensitive: false,
);
final _village = RegExp(r'^насел[её]нный пункт\s+', caseSensitive: false);
final _house = RegExp(
  r'^(?:дом|домовладение|владение|строение|д\.?|стр\.?)\s*№?\s*\d',
  caseSensitive: false,
);
final _inlineHouse = RegExp(
  r'\s+(?:дом\s+|д\.\s*)(?=№?\s*\d)',
  caseSensitive: false,
);
final _personalName = RegExp(
  r'^((?:\d+-[йяе]\s+)?)([а-яё-]+)\s+([а-яё-]+)((?:\s+\d+-[йяе])?)$',
  caseSensitive: false,
);

// These comparisons are local to a small group of homonyms. No database
// scan and no dependency on whether the other street is on this page.
(String, String?) _streetName(String text, String query) {
  if (!text.contains(' ')) return (text, null);
  final m = _personalName.firstMatch(text);
  if (m == null) return (text, null);
  final given = m[2]!;
  final lower = given.toLowerCase();
  final contracted = '${given[0].toUpperCase()}. ${m[3]}';
  final names = _streetNames[contracted.toLowerCase()];
  if (names == null || !names.contains(lower)) return (text, null);
  if (names.length > 1) {
    var common = 0;
    for (final other in names) {
      if (other == lower) continue;
      var i = 0;
      while (i < lower.length && i < other.length && lower[i] == other[i]) {
        i++;
      }
      if (i > common) common = i;
    }
    // Highlight a distinctive suffix only for easily confused spellings.
    final start = common >= 4 && common < lower.length ? common : 0;
    return (text, given.substring(start));
  }
  final title = '${m[1]}$contracted${m[4]}';
  if (query.isNotEmpty &&
      (query.contains(lower) ||
          (text.toLowerCase().contains(query) &&
              !title.toLowerCase().contains(query)))) {
    return (text, null);
  }
  return (title, null);
}

String _prefix(String field) {
  final i = field.indexOf(' ');
  return i < 1 ? '' : field.substring(0, i).toLowerCase().replaceFirst('.', '');
}

String _abbreviate(String field) {
  final prefix = _prefix(field);
  if (_settlement.hasMatch(field)) {
    return field.replaceFirst(_settlement, 'пгт ');
  }
  if (_village.hasMatch(field)) return field.replaceFirst(_village, 'нп ');
  final short = _parts[prefix];
  return short == null ? field : '$short${field.substring(field.indexOf(' '))}';
}

/// Fast, per-visible-row formatting. A house number can have a fraction, letter,
/// block or building after it. Keep the entire tail and never parse it as an int.
CompactHouseAddress compactHouseAddress(String name, {String query = ''}) {
  final raw = name.trim();
  final fields = raw
      .split(',')
      .map((field) => field.trim())
      .where((field) => field.isNotEmpty)
      .toList();
  if (fields.isEmpty) return CompactHouseAddress(raw);
  final street = fields.indexWhere(
    (field) => _streets.containsKey(_prefix(field)),
  );
  final building = fields.indexWhere(_house.hasMatch);
  if (street < 0 && building < 1) {
    return CompactHouseAddress(
      _settlement.hasMatch(raw) || _village.hasMatch(raw)
          ? _abbreviate(raw)
          : raw,
    );
  }
  // Unstructured addresses and initials such as «Г. Гаджиева, 7» are not
  // administrative prefixes. Never leave just a house number behind.
  final start = street >= 0 ? street : building - 1;
  final needle = query.trim().toLowerCase();
  final context = <String>[];
  for (var i = 0; i < start; i++) {
    final field = fields[i];
    final city = _city.firstMatch(field);
    final searched = needle.isNotEmpty && field.toLowerCase().contains(needle);
    if (_postal.hasMatch(field) || _region.hasMatch(field)) {
      if (searched && needle.length >= 3) context.add(field);
      continue;
    }
    if (city != null) {
      // Keep other towns distinct even when the operator sees one page only.
      final town = city[1]!;
      if (town.toLowerCase() != 'махачкала' ||
          (searched && needle.length >= 3)) {
        context.add('г. $town');
      }
      continue;
    }
    context.add(_abbreviate(field));
  }
  final parts = <String>[];
  String? distinction;
  for (var i = start; i < fields.length; i++) {
    final field = fields[i];
    if (i != street) {
      parts.add(_abbreviate(field));
      continue;
    }
    final address = field.substring(field.indexOf(' ') + 1).trimLeft();
    final inline = _inlineHouse.firstMatch(address);
    final (label, emphasis) = _streetName(
      address.substring(0, inline?.start),
      needle,
    );
    distinction = emphasis;
    parts.add('${_streets[_prefix(field)]} $label');
    if (inline != null) parts.add('д. ${address.substring(inline.end)}');
  }
  return CompactHouseAddress(parts.join(', '), context.join(', '), distinction);
}
