import 'dart:convert';
import 'dart:math';

import '../models/ai_report.dart';

part 'pulse_intent_weights.dart';

final _words = RegExp('[а-яa-z]+');
final _maintenanceAbbreviation = RegExp(
  r'(^|[^А-Яа-яЁёA-Za-z])ТО($|[^А-Яа-яЁёA-Za-z])',
);
final _weights = base64Decode(_packed).buffer.asInt8List();
final _support = base64Decode(_topicMasks).buffer.asByteData();
final _row = {for (var i = 0; i < _vocabulary.length; i++) _vocabulary[i]: i};
final _sentences = RegExp(r'\.(?!\d)|[!?;\n]');
final _parts = RegExp(
  r',(?!\d)|\+|(?:^|\s)(?:и|плюс|а также|затем|потом|далее)\s+',
  caseSensitive: false,
);
final _plannedWorks = RegExp(
  r'(^|[^а-я])работ(?:ам|ами|ах)'
  r'(?=\s+(?:по|согласно)\s+(?:утвержденному\s+)?плану(?![а-я]))',
);
final _forecast = RegExp(
  r'прогноз|ожида[ею]|потреб(?:ят|ит|им)(?![а-я])|через (?:\S+ )?месяц|'
  r'следующ[а-я]* (?:месяц|квартал)|'
  r'будет|будут|будущ|вперед|выраст(?:ет|ут)|понадобится|потребуется',
);
final _newTask = RegExp(
  r'покаж|провер|сравн|сопостав|фактич|изуч|проанализ|оцени|вырос|прошл|последн|'
  r'найди|выдели|посчитай|реальн|сейчас|было|текущ|сегодня',
);
final _consumption = RegExp(
  r'расход|потреб|гкал|теплоэнерг|(?:рост|вырос|увелич)\S*\s+тепл[ао](?![а-я])|'
  r'тепл[ао]\s+(?:вырос|увелич)',
);
final _usageTotal = RegExp(
  r'\s+(?:расход|объем|итог\s+по\s+(?:расходу|потреблению|(?:всем\s+)?домам))(?![а-я])',
);
final _heat = RegExp(r'тепл|отоплен|гкал');
final _resources = RegExp(r'газ|топлив|затрат|ресурс|себестоимост');
final _appeals = RegExp(r'обращен|жалоб|заяв(?:ок|к)');
final _debt = RegExp(
  r'(^|[^а-я])(?:долг(?:а|ов|ом|и|ах|ам|ами|у|е)?(?![а-я])|задолжен|дебитор)',
);
final _recovery = RegExp(r'обеща|уведомлен|погаси|погаш|взыск|должник');
final _promiseContext = RegExp(
  r'плат|оплач|погас|погаш|задолж|долг|должник|просроч|нарушенн|невыполненн|ден[ье]г|обещани',
);
final _promise = RegExp(
  r'(^|[^а-я])(?:(?:по)?обещ|(?:обязал|договорил)[а-я]*\s+(?:за|о|вы)?плат)',
);
final _noDeadlinePromise = RegExp(
  r'без\s+обещаний\s+(?:(?:о|по)\s+)?срок(?:ов|ах|ам)(?![а-я])',
  caseSensitive: false,
);
final _byAccount = RegExp(r'по\s+лицевым\s+счетам(?![а-я])');
final _collection = RegExp(r'собираем|поступлен|динамик|сбор[аовуы]');

// Классификатор знает только темы сводок. Тема «Платежи» сама по себе
// не означает, что достаточно сводки без записей из базы.
final _summary = RegExp(
  r'сводк|сводн|статистик|динамик|сравн|сопостав|прогноз|собираем|'
  r'рейтинг|риски|тенденц|аналитик|аномал|расхожден|задвоенн|'
  r'массов\S*\s+(?:исправлен|операци)|выполнен\S*\s+план|'
  r'проверк\S*\s+начислен|объем|результат\S*\s+взыскан|'
  r'техобслуживан|техническ\S*\s+обслуживан|'
  r'удельн|кпд|эффективност|выработк|(?:расход|потреблен)\S*\s+(?:тепл|газ|топлив)|'
  r'гкал|дол[яю]|процент|рост\s|вырос|сколько|посчитай|количеств|итог[аи]?\s|'
  r'всего|средн|общая сумма',
);
final _details = RegExp(
  r'(^|[^а-я])(?:кто|кого|кому|кем|чьи|чей|фио|л\s*[./]?\s*с|'
  r'поименно|поштучно|(?:за|о)?платил[а]?|погасил[а]?|должен|должна)(?![а-я])|'
  r'карточк|контакт|телефон|фамил|имена|сотрудник|работник|'
  r'реквизит|лицев\S*\s+счет|квартир|улиц|проспект|переул|'
  r'\d{5}|@|№\s*\d|(?:^|\s)(?:д|кв|ул)\.|'
  r'(?:(?:\+?[78][ ()-]*)?\d{3}[ ()-]*\d{3}[ -]*\d{2}[ -]*\d{2})|'
  r'(?:^|\s)(?:у|по|на)\s+[а-я-]+(?:(?:ов|ев|ин)(?:у|а|ой)|ской|скому|\s*\d{1,3}(?!\d))',
);
final _recordList = RegExp(r'спис(?:ок|к)|перечень|адрес');
final _person = RegExp(
  r'\s[А-ЯЁ][а-яё-]{2,}(?:(?:ов|ев|ин)(?:ой|[ау])?|ск(?:ая|ий|ой|ого))(?![а-яё])',
);

/// Только для автоподбора при разрешённом сервером поиске. Пустой список
/// означает запрос к записям. Право на каждую запись проверяет сервер.
List<String> predictPulseDirectorTopics(
  String question,
  Iterable<String> allowed,
) {
  final request = question.replaceAll(_noDeadlinePromise, ' ');
  final text = request.toLowerCase().replaceAll('ё', 'е');
  // A breakdown by account is also used to ask about aggregate coverage.
  final coverage = RegExp(r'охват|пересека|пересеч|общая сумма|какие суммы');
  final detailText = coverage.hasMatch(text)
      ? text.replaceAll(_byAccount, ' ')
      : text;
  if (_details.hasMatch(detailText) || _person.hasMatch(request)) {
    return const [];
  }
  if (_promise.hasMatch(text) && !text.contains('собираем')) return const [];
  // Показатели ОДПУ уже содержат привязку домов к строкам сводки.
  final heat = _heat.hasMatch(text) && _consumption.hasMatch(text);
  if (_recordList.hasMatch(text) && !heat) return const [];
  final topics = predictPulseTopics(request, allowed);
  if (topics.length == 1 &&
      !heat &&
      !_summary.hasMatch(text) &&
      !_maintenanceAbbreviation.hasMatch(question) &&
      predictPulseFormat(question) == AssistantFormat.answer &&
      !topics.single.endsWith('_forecast')) {
    return const [];
  }
  return allowed.where(topics.contains).toList();
}

AssistantFormat predictPulseFormat(String question) {
  final text = question.toLowerCase().replaceAll('ё', 'е');
  if (text.contains('записк') || text.contains('служебк')) {
    return AssistantFormat.memo;
  }
  if (text.contains('письм')) return AssistantFormat.letter;
  if (text.contains('справк')) return AssistantFormat.certificate;
  if (RegExp(r'(^|[^а-я])акт(ы|а|ом)?([^а-я]|$)').hasMatch(text)) {
    return AssistantFormat.act;
  }
  if (RegExp(r'(^|[^а-я])отчет(?![а-я])|сводк').hasMatch(text)) {
    return AssistantFormat.report;
  }
  return AssistantFormat.answer;
}

bool isPulsePaymentPromise(String question) {
  final text = question
      .toLowerCase()
      .replaceAll('ё', 'е')
      .replaceAll(_noDeadlinePromise, ' ');
  return _promise.hasMatch(text) && _promiseContext.hasMatch(text);
}

/// Подсказка отдельного действия для всей организации. Сам вопрос
/// не отправляется в Google и не запускает запись в карточки.
bool isPulseHouseCoordinates(String question) {
  final text = question.trim().toLowerCase().replaceAll('ё', 'е');
  if (!text.contains('координат') &&
      !(text.contains('широт') && text.contains('долгот'))) {
    return false;
  }
  if (!RegExp(
    r'(^|[^а-я])(?:дом(?:ов|ам|ах)|мкд|зданий|адрес(?:ов|ам)|объект(?:ов|ам|ы)|'
    r'(?:все|наши|мои)\s+(?:дома|адреса))(?![а-я])',
  ).hasMatch(text)) {
    return false;
  }
  if (text == 'координаты домов') return true;
  final write = RegExp(
    r'(^|[^а-я])(?:заполни|запиши|записать|простав|внеси|внести|обнови|добав|'
    r'занеси|занести|впиши|сохрани|укажи|запусти)',
  );
  if (write.hasMatch(text)) return true;
  return !text.contains('без координат') &&
      RegExp(
        r'(^|[^а-я])(?:найди|найти|определи|получи|подбери)',
      ).hasMatch(text);
}

/// Модель обучена выбирать одну тему. Разбираем составные поручения по
/// частям, сохраняя различие между фактическими показаниями и прогнозом.
List<String> predictPulseTopics(String question, Iterable<String> allowed) {
  final candidates = <String>{};
  for (final sentence in question.split(_sentences)) {
    // «Кто обещал и так и не заплатил?» — одна задача, даже когда
    // модель отнесла «не заплатил» к общей собираемости платежей.
    final promises = isPulsePaymentPromise(sentence);
    if (promises) candidates.add('recovery');
    // «Прогноз» распространяется на перечисление, но не на новый вопрос.
    var forecast = false;
    for (final part in sentence.split(_parts)) {
      final text = part.toLowerCase().replaceAll('ё', 'е');
      if (_newTask.hasMatch(text)) forecast = false;
      if (_forecast.hasMatch(text)) forecast = true;
      final topic = predictPulseIntent(part);
      // Затраты топлива на Гкал относятся к КПД, а не к расходу дома.
      final unitCost = text.contains('гкал') && _resources.hasMatch(text);
      if (unitCost) candidates.add('efficiency');
      final heat =
          !unitCost &&
          topic != 'efficiency' &&
          _consumption.hasMatch(text) &&
          _heat.hasMatch(text) &&
          !text.contains('выработ');
      final debt = _debt.hasMatch(text) && !_recovery.hasMatch(text);
      if (heat) candidates.add(forecast ? 'heat_forecast' : 'meters');
      if (debt) candidates.add(forecast ? 'debt_forecast' : 'collection');
      if (_appeals.hasMatch(text)) candidates.add('appeals');
      if (topic == null) continue;
      if (promises && topic == 'collection' && !_collection.hasMatch(text)) {
        continue;
      }
      if ((heat || unitCost) &&
          (topic == 'heat_forecast' || topic == 'meters')) {
        continue;
      }
      if (debt &&
          const {'recovery', 'debt_forecast', 'collection'}.contains(topic)) {
        continue;
      }
      candidates.add(topic);
    }
  }
  if (candidates.isEmpty) {
    final whole = predictPulseIntent(question);
    if (whole != null) candidates.add(whole);
  }
  return candidates.where(allowed.toSet().contains).take(3).toList();
}

/// Подсказка темы, не решение о доступе. Вызывающая сторона сверяет её с
/// каталогом сотрудника. При неуверенном ответе тему выбирают вручную.
String? predictPulseIntent(String question) {
  if (isPulsePaymentPromise(question)) return 'recovery';
  final text = question.toLowerCase().replaceAll('ё', 'е');
  final maintenance = _maintenanceAbbreviation.hasMatch(question);
  final topic = _classify(text, maintenance);
  if (topic != null || !_plannedWorks.hasMatch(text)) return topic;
  // «Работам» и «работает» дают один префикс. Пробуем «работы» только
  // в контексте плана и только если модель ещё не выбрала тему.
  final normalized = text.replaceAllMapped(
    _plannedWorks,
    (m) => '${m[1]}работы',
  );
  return _classify(normalized, maintenance) == 'works' ? 'works' : null;
}

String? _classify(String text, bool maintenance) {
  final rows = <int>{};
  for (final match in _words.allMatches(text)) {
    final word = match[0]!;
    if (word.length < 3) continue;
    // В «общий расход» слово «общий» обозначает сумму. Оставляем
    // остальные признаки, включая явно запрошенную сводку руководителя.
    if (word == 'общий' && _usageTotal.matchAsPrefix(text, match.end) != null) {
      continue;
    }
    final prefix = word.substring(0, min(word.length, _prefix));
    final stem = _shortStems.where(word.startsWith).firstOrNull;
    final key =
        stem ??
        word.substring(0, min(word.length, _longPrefixes[prefix] ?? _prefix));
    if (_row[key] case final index?) rows.add(index);
  }
  if (maintenance) rows.add(_row['ТО']!);
  if (rows.isEmpty) return null;

  // В первой строке смещения. Складываем только ненулевые признаки.
  final norm = sqrt(rows.length);
  final scores = List<double>.filled(_kinds.length, 0);
  final output = (_vocabulary.length + 1) * _width;
  for (var unit = 0; unit < _width; unit++) {
    var sum = 0;
    for (final row in rows) {
      sum += _weights[(row + 1) * _width + unit];
    }
    final activation = _weights[unit] + sum / norm;
    if (activation <= 0) continue;
    for (var k = 0; k < scores.length; k++) {
      scores[k] += activation * _weights[output + unit * scores.length + k];
    }
  }

  final best = scores.reduce(max);
  final index = scores.indexOf(best);
  final kind = _kinds[index];
  if (kind.isEmpty) return null;
  // Хотя бы один признак должен встречаться у выбранной темы при обучении.
  // Иначе даже уточнение статуса может открыть лишний раздел сводки.
  if (!rows.any((row) => (_support.getUint16(2 * row) & (1 << index)) != 0)) {
    return null;
  }
  // «Потери» или «отопление» без вопроса о будущем не повод
  // запрашивать исторический ряд для расчёта прогноза.
  if ((kind == 'heat_forecast' || kind == 'debt_forecast') &&
      !_forecast.hasMatch(text)) {
    return null;
  }
  final denominator = scores.fold<double>(
    0,
    (sum, score) => sum + exp((score - best) * _scale),
  );
  // Порог для подсказки выбран на синтетических примерах. Оценка
  // softmax не измеряет точность на реальных вопросах сотрудников.
  return 1 / denominator >= 0.85 ? kind : null;
}
