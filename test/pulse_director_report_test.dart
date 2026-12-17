import 'package:flutter_test/flutter_test.dart';

import '../tool/eval_pulse_report.dart';

const _trace = {
  'case': {'synthetic': true, 'channel': 'director', 'id': 'demo'},
  'predicted': {'format': 'memo'},
  'preview': {
    'title': 'Дома',
    'period': 'Март 2026',
    'metrics': {'Дом А': '11', 'Дом Б': '12'},
    'local_labels': {
      'Дом А': 'ул. Вымышленная, д. 7',
      'Дом Б': 'ул. Вымышленная, д. 8',
    },
    'assistant': {'format': 'memo', 'question': 'Подготовь записку'},
    'notes': [],
    'has_data': true,
    'prepared_at': '2026-03-30T22:52:00Z',
  },
};
const _answer = {
  'provider': 'google_chromium',
  'style': 'analysis',
  'format': 'answer',
  'text': 'У дома Б больше обращений, чем у дома А.',
  'warnings': [],
};

void main() {
  test('Предпросмотр без ответа, затем раскрытие меток в обратном порядке', () {
    final dry = renderPulseTrace(_trace);
    expect(dry['text'], isNull);
    expect(dry['flags'], isEmpty);
    final live = renderPulseTrace({..._trace, 'answer': _answer});
    expect(live['format'], 'memo');
    expect(
      live['text'],
      'У дома по адресу ул. Вымышленная, д. 8 больше обращений, чем у дома по адресу ул. Вымышленная, д. 7.',
    );
    expect(live['metrics'], [
      ['Дом по адресу ул. Вымышленная, д. 7', '11'],
      ['Дом по адресу ул. Вымышленная, д. 8', '12'],
    ]);
    expect(live['flags'], isEmpty);
  });

  test('Невосстановленный код и несинтетический ввод не считаются успехом', () {
    final result = renderPulseTrace({
      ..._trace,
      'answer': {..._answer, 'text': 'Дом В не идентифицирован.'},
    });
    expect(result['flags'], ['unresolved_label']);
    expect(
      () => renderPulseTrace({
        ..._trace,
        'case': {'channel': 'director'},
      }),
      throwsFormatException,
    );
  });
}
