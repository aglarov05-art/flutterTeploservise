import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/pulse_suggestion.dart';
import 'package:teploservice_flutter/widgets/pulse_search/suggestions.dart';

import 'support/pulse_query.dart' show tapPulse;

const _example = 'Покажи ЛС с долгом от 10000 на улице Мира';
const _suggestions = {
  'options': [_example],
  'suggestions': [
    {
      'question': _example,
      'parameters': [
        {'kind': 'text', 'label': 'Улица', 'value': 'Мира'},
        {'kind': 'number', 'label': 'Сумма', 'value': '10000'},
      ],
    },
  ],
};

Future<void> _open(
  WidgetTester tester,
  Future<void> Function(String) onRun,
) async {
  tester.view.physicalSize = const Size(320, 568);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: PulseSuggestions(
            items: PulseSuggestion.parse(_suggestions),
            onRun: onRun,
          ),
        ),
      ),
    ),
  );
}

void main() {
  test('Лимит строк проверяется до отправки и принимает разделители тысяч', () {
    final item = PulseSuggestion.parse({
      'suggestions': [
        {
          'question': 'Покажи первые 20 заявок',
          'parameters': [
            {
              'kind': 'number',
              'label': 'Количество строк',
              'value': '20',
              'minimum': 1,
              'maximum': 10000,
              'decimals': 0,
            },
          ],
        },
      ],
    }).single;
    for (final value in ['0', '1,5', '-1', '10001', '1 23']) {
      expect(item.parameters.single.error(value), isNotNull);
    }
    expect(item.render(['1 500']), 'Покажи первые 1500 заявок');
  });
  testWidgets('Редактор закрывается, когда исходная выдача стала недоступна', (
    tester,
  ) async {
    final visible = ValueNotifier(true);
    addTearDown(visible.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder<bool>(
            valueListenable: visible,
            builder: (_, shown, _) => shown
                ? PulseSuggestions(
                    items: PulseSuggestion.parse(_suggestions),
                    onRun: (_) async => fail('Запрос после отзыва прав'),
                  )
                : const SizedBox.shrink(),
          ),
        ),
      ),
    );
    await tapPulse(tester, find.text('Изменить параметры'));
    expect(find.text('Получить ответ'), findsOneWidget);
    visible.value = false;
    await tester.pumpAndSettle();
    expect(find.text('Получить ответ'), findsNothing);
    expect(find.text(_example), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Длинные названия в маленьком окне с увеличенным шрифтом', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const value = 'домов блокированной застройки';
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(1.6)),
          child: child!,
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            child: PulseSuggestions(
              items: PulseSuggestion.parse({
                'suggestions': [
                  {
                    'question': 'Сколько домов блокированной застройки?',
                    'parameters': [
                      {
                        'label': 'Тип дома',
                        'kind': 'choice',
                        'value': value,
                        'choices': ['ИЖС', value],
                      },
                    ],
                  },
                ],
              }),
              onRun: (_) async {},
            ),
          ),
        ),
      ),
    );
    await tapPulse(tester, find.text('Изменить параметры'));
    expect(find.text('Получить ответ'), findsOneWidget);
    final bounds = tester.getRect(
      find.byKey(const ValueKey('pulse_parameter_0')),
    );
    final selected = tester.getRect(find.text(value).first);
    expect(selected.bottom, lessThanOrEqualTo(bounds.bottom));
    expect(selected.top, greaterThanOrEqualTo(bounds.top));
    expect(tester.takeException(), isNull);
  });

  test(
    'Значения заменяются по исходным позициям, сомнительные поля остаются текстом',
    () {
      final suggestion = PulseSuggestion.parse(_suggestions).single;
      expect(
        suggestion.render(['Мира', '10000']),
        'Покажи ЛС с долгом от Мира на улице 10000',
      );
      final items = PulseSuggestion.parse({
        'options': ['', 'МКД', 'МКД', 'а' * 501],
        'suggestions': [
          {
            'question': 'МКД и ещё МКД',
            'parameters': [
              {
                'kind': 'choice',
                'label': 'Тип',
                'value': 'МКД',
                'choices': ['ИЖС'],
              },
            ],
          },
          {
            'question': 'Сумма 15000',
            'parameters': [
              {'kind': 'number', 'label': 'Сумма', 'value': '15000'},
              {'kind': 'number', 'label': 'Часть', 'value': '1500'},
            ],
          },
        ],
      });
      expect(items.map((s) => s.question), [
        'МКД и ещё МКД',
        'Сумма 15000',
        'МКД',
      ]);
      expect(items.every((s) => s.parameters.isEmpty), isTrue);
      expect(PulseSuggestion.parse({}), isEmpty);
    },
  );

  testWidgets(
    'Проверка суммы, предварительный просмотр и редактирование запроса',
    (tester) async {
      final sent = <String>[];
      await _open(tester, (q) async => sent.add(q));
      await tapPulse(tester, find.text('Изменить параметры'));
      final amount = find.byKey(const ValueKey('pulse_parameter_0'));
      final street = find.byKey(const ValueKey('pulse_parameter_1'));
      final question = find.byKey(const ValueKey('pulse_suggestion_question'));
      await tester.enterText(amount, '---');
      await tester.pumpAndSettle();
      expect(find.text('Введите число'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      await tester.enterText(amount, '5 500,45');
      await tester.enterText(street, 'Гагарина');
      await tester.pumpAndSettle();
      const rendered = 'Покажи ЛС с долгом от 5 500,45 на улице Гагарина';
      expect(find.text(rendered), findsOneWidget);
      await tester.enterText(question, 'у' * 501);
      await tester.pumpAndSettle();
      expect(find.text('Сократите вопрос'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      await tapPulse(tester, find.text('Восстановить вопрос из параметров'));
      expect(find.text(rendered), findsOneWidget);
      expect(sent, isEmpty);
      await tapPulse(tester, find.text('Получить ответ'));
      expect(sent, [rendered]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Отмена не отправляет запрос, повторное нажатие не порождает дубликат',
    (tester) async {
      final done = Completer<void>();
      final sent = <String>[];
      await _open(tester, (q) {
        sent.add(q);
        return done.future;
      });
      await tapPulse(tester, find.text('Изменить параметры'));
      await tapPulse(tester, find.text('Отмена'));
      expect(sent, isEmpty);
      await tester.tap(find.text(_example));
      await tester.tap(find.text(_example));
      await tester.pumpAndSettle();
      expect(sent, [_example]);
      done.complete();
      await tester.pumpAndSettle();
    },
  );
}
