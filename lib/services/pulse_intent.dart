import 'dart:convert';
import 'dart:math';

part 'pulse_intent_weights.dart';

final _words = RegExp('[а-яa-z]+');
final _maintenanceAbbreviation = RegExp(
  r'(^|[^А-Яа-яЁёA-Za-z])ТО($|[^А-Яа-яЁёA-Za-z])',
);
final _weights = base64Decode(_packed).buffer.asInt8List();
final _row = {
  for (var i = 0; i < _vocabulary.length; i++) _vocabulary[i]: (i + 1) * _width,
};

/// Модель обучена выбирать одну тему. Разбираем составные поручения по
/// частям, сохраняя различие между фактическими показаниями и прогнозом.
List<String> predictPulseTopics(String question, Iterable<String> allowed) {
  final candidates = <String>{};
  final prediction = RegExp(
    r'прогноз|ожида[ею]|потребят|через месяц|следующ[а-я]* месяц',
  );
  final newTask = RegExp(
    r'покаж|провер|сравн|сопостав|фактич|изуч|проанализ|оцени|вырос|прошл|последн',
  );
  final segments = question.split(
    RegExp(
      r'[,;!?+\n]|(?:^|\s)(?:и|а также|затем|потом)\s+',
      caseSensitive: false,
    ),
  );
  var forecast = false;
  for (final part in segments) {
    final text = part.toLowerCase().replaceAll('ё', 'е');
    if (newTask.hasMatch(text)) forecast = false;
    if (prediction.hasMatch(text)) forecast = true;
    final topic = predictPulseIntent(part);
    final heat =
        RegExp(r'расход|потреб|гкал|теплоэнерг').hasMatch(text) &&
        RegExp(r'тепл|отоплен|гкал').hasMatch(text) &&
        !text.contains('выработк');
    final debt =
        RegExp(r'долг|задолж').hasMatch(text) &&
        !RegExp(r'обещани|уведомлен|погаси|взыскан').hasMatch(text);
    if (heat) candidates.add(forecast ? 'heat_forecast' : 'meters');
    if (debt) candidates.add(forecast ? 'debt_forecast' : 'collection');
    if (RegExp(r'обращен|жалоб|заявк').hasMatch(text)) {
      candidates.add('appeals');
    }
    if (topic == null || topic == 'executive') continue;
    if (heat && (topic == 'heat_forecast' || topic == 'meters')) continue;
    if (debt &&
        const {'recovery', 'debt_forecast', 'collection'}.contains(topic)) {
      continue;
    }
    candidates.add(topic);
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
  final text = question.toLowerCase().replaceAll('ё', 'е');
  final rows = <int>{};
  for (final match in _words.allMatches(text)) {
    final word = match[0]!;
    if (word.length < 3) continue;
    final prefix = word.substring(0, min(word.length, _prefix));
    final key = word.substring(
      0,
      min(word.length, _longPrefixes[prefix] ?? _prefix),
    );
    if (_row[key] case final offset?) rows.add(offset);
  }
  if (_maintenanceAbbreviation.hasMatch(question)) rows.add(_row['ТО']!);
  if (rows.isEmpty) return null;

  // В первой строке смещения. Складываем только ненулевые признаки.
  final norm = sqrt(rows.length);
  final scores = List<double>.filled(_kinds.length, 0);
  final output = (_vocabulary.length + 1) * _width;
  for (var unit = 0; unit < _width; unit++) {
    var sum = 0;
    for (final row in rows) {
      sum += _weights[row + unit];
    }
    final activation = _weights[unit] + sum / norm;
    if (activation <= 0) continue;
    for (var k = 0; k < scores.length; k++) {
      scores[k] += activation * _weights[output + unit * scores.length + k];
    }
  }

  final best = scores.reduce(max);
  final kind = _kinds[scores.indexOf(best)];
  if (kind.isEmpty) return null;
  final denominator = scores.fold<double>(
    0,
    (sum, score) => sum + exp((score - best) * _scale),
  );
  // Порог для подсказки выбран на синтетических примерах. Оценка
  // softmax не измеряет точность на реальных вопросах сотрудников.
  return 1 / denominator >= 0.85 ? kind : null;
}
