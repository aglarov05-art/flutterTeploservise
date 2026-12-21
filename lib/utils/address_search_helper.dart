/// Утилита для нечёткого поиска адресов с нормализацией.
/// Dart-аналог iOS AddressSearchHelper.
/// Используется для in-memory фильтрации локальной БД (Drift).
class AddressSearchHelper {
  AddressSearchHelper._();

  // Стоп-слова для нормализации адресов (от длинных к коротким)
  static const List<String> _stopWords = [
    'улица', 'ул.', 'ул',
    'проспект', 'просп.', 'пр-кт', 'пр-т', 'пр.',
    'переулок', 'пер.', 'пер',
    'бульвар', 'бул.', 'б-р',
    'площадь', 'пл.',
    'шоссе', 'ш.',
    'набережная', 'наб.',
    'проезд', 'пр-д',
    'тупик', 'туп.',
    'аллея', 'ал.',
    'дом', 'д.', 'д',
    'корпус', 'корп.', 'к.',
    'строение', 'стр.', 'с.',
    'квартира', 'кв.', 'кв',
    'город', 'г.', 'г',
    'село', 'с.',
    'посёлок', 'поселок', 'пос.', 'п.',
    'район', 'р-н',
    'республика', 'респ.',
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
    return RegExp(r'(?<![\p{L}\p{N}])(?:' + escaped + r')(?![\p{L}])', unicode: true);
  })();

  /// Нормализует адресную строку: lowercase, удаление стоп-слов, пунктуации и лишних пробелов.
  static String normalize(String address) {
    var result = address.toLowerCase();

    result = result.replaceAll(_stopWordsRegex, ' ');

    // Удаление пунктуации (оставляем только буквы, цифры, пробелы)
    result = result.replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ');

    // Схлопывание пробелов
    result = result.split(RegExp(r'\s+'))
        .where((s) => s.isNotEmpty)
        .join(' ')
        .trim();

    return result;
  }

  /// Разбивает нормализованную строку на токены.
  static List<String> tokenize(String text) {
    return normalize(text)
        .split(' ')
        .where((s) => s.isNotEmpty)
        .toList();
  }

  /// Проверяет, что **все** токены запроса содержатся в кандидате.
  /// Устойчиво к перестановке слов.
  static bool fuzzyMatch(String query, String candidate) {
    final queryTokens = tokenize(query);
    if (queryTokens.isEmpty) return true;

    final normalizedCandidate = normalize(candidate);

    for (final token in queryTokens) {
      if (!normalizedCandidate.contains(token)) {
        return false;
      }
    }
    return true;
  }

  /// Подходит ли дом под поисковый запрос.
  ///
  /// Адрес сверяется нечётко (`fuzzyMatch`): оператор набирает
  /// «Айвазовского 2», а дом назван «ул. Айвазовского, д. 2А».
  /// Название УК и кадастровый номер — простой подстрокой: в них нет
  /// адресных сокращений, а нормализация выбрасывала бы из
  /// кадастрового номера двоеточия.
  ///
  /// Пустой запрос подходит всем: вызывающий решает сам, показывать ли
  /// полный список.
  static bool matchesHouse(
    String query, {
    required String name,
    String? managementCompany,
    String? cadastralNumber,
    String? fiasHouseGuid,
  }) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return true;

    if (fuzzyMatch(trimmed, name)) return true;

    final lower = trimmed.toLowerCase();
    if (lower.length >= 5 && (fiasHouseGuid?.toLowerCase().contains(lower) ?? false)) {
      return true;
    }
    if (managementCompany != null &&
        managementCompany.toLowerCase().contains(lower)) {
      return true;
    }
    if (cadastralNumber != null &&
        cadastralNumber.toLowerCase().contains(lower)) {
      return true;
    }
    return false;
  }

  /// Оценка совпадения (0.0 — нет, 1.0 — полное). Для сортировки по релевантности.
  static double matchScore(String query, String candidate) {
    final queryTokens = tokenize(query);
    if (queryTokens.isEmpty) return 1.0;

    final normalizedCandidate = normalize(candidate);
    int matched = 0;

    for (final token in queryTokens) {
      if (normalizedCandidate.contains(token)) {
        matched++;
      }
    }

    return matched / queryTokens.length;
  }
}
