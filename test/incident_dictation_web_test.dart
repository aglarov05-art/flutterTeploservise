@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/services/incident_dictation.dart';
import 'package:teploservice_flutter/widgets/incident_ai_dictation.dart';

// Подменяем только распознаватель браузера, оставляем реальный web-плагин.
// Никакие тесты не должны запрашивать доступ к аудиоустройствам.
class _Recognizer {
  int starts = 0;
  int stops = 0;
  int aborts = 0;
  late final object = JSObject()
    ..['start'] = (() {
      starts++;
    }).toJS
    ..['stop'] = (() {
      stops++;
    }).toJS
    ..['abort'] = (() {
      aborts++;
    }).toJS;

  void install() {
    globalContext['webkitSpeechRecognition'] = (() => object).toJS;
  }

  void event(String name, [JSObject? event]) {
    object.callMethod<JSAny?>(name.toJS, event ?? JSObject());
  }

  void words(String value) {
    final alt = JSObject()
      ..['transcript'] = value.toJS
      ..['confidence'] = .9.toJS;
    JSObject list(JSObject item) => JSObject()
      ..['length'] = 1.toJS
      ..['item'] = ((int index) => item).toJS;
    event('onresult', JSObject()..['results'] = list(list(alt)));
  }
}

void main() {
  setUp(() {
    for (final name in ['SpeechRecognition', 'webkitSpeechRecognition']) {
      if (!globalContext.has(name)) continue;
      final saved = globalContext[name];
      addTearDown(() => globalContext[name] = saved);
      expect(globalContext.delete(name.toJS).toDart, isTrue);
    }
    addTearDown(() => globalContext.delete('webkitSpeechRecognition'.toJS));
  });

  testWidgets(
    'Диктовка в браузере ждёт разрешения и последней фразы после остановки',
    (tester) async {
      final service = ProviderContainer.test().read(incidentDictationProvider);
      final browser = _Recognizer()..install();
      final events = <String>[];
      final started = service.start(
        onText: events.add,
        onDone: () => events.add('done'),
        onError: events.add,
      );
      await tester.pump(const Duration(seconds: 9));
      expect(events, isEmpty);
      expect(browser.starts, 1);
      expect(browser.object['lang']?.dartify(), 'ru-RU');
      expect(browser.object['interimResults']?.dartify(), isTrue);
      expect(browser.object['continuous']?.dartify(), isTrue);
      browser.event('onstart');
      await started;
      browser.words('Работы');
      await service.stop();
      expect(browser.stops, 1);
      expect(events, ['Работы']);
      browser.words('Работы завершены');
      browser.event('onend');
      expect(events, ['Работы', 'Работы завершены', 'done']);
      await tester.pump(const Duration(seconds: 4));
      expect(events, hasLength(3));
    },
  );

  testWidgets(
    'Отмена до предоставления доступа отбрасывает запоздалые слова при повторном входе',
    (tester) async {
      final service = ProviderContainer.test().read(incidentDictationProvider);
      final events = <String>[];
      Future<void> start() => service.start(
        onText: events.add,
        onDone: () => events.add('done'),
        onError: events.add,
      );
      final previous = _Recognizer()..install();
      final cancelled = start();
      await tester.pump();
      await service.cancel();
      await cancelled;
      expect(previous.aborts, 1);
      final browser = _Recognizer()..install();
      final started = start();
      await tester.pump();
      browser.event('onstart');
      await started;
      previous.event('onstart');
      previous.words('Старая фраза');
      previous.event('onend');
      browser.words('Новая фраза');
      await service.cancel();
      browser.words('Запоздалый результат');
      browser.event('onend');
      expect(browser.aborts, 1);
      expect(events, ['Новая фраза']);
    },
  );

  testWidgets('Без API и при запрете микрофона остаётся ручной ввод', (
    tester,
  ) async {
    final input = TextEditingController(text: 'Набросок');
    addTearDown(input.dispose);
    final active = <bool>[];
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: IncidentAiDictation.inline(
              fieldId: 'instructions',
              controller: input,
              enabled: true,
              onRecording: active.add,
            ),
          ),
        ),
      ),
    );
    final microphone = find.byKey(const Key('instructions_mic'));
    await tester.tap(microphone);
    await tester.pumpAndSettle();
    expect(
      find.textContaining('не поддерживает распознавание'),
      findsOneWidget,
    );
    expect(input.text, 'Набросок');
    expect(active, [true, false]);
    final browser = _Recognizer()..install();
    await tester.tap(microphone);
    await tester.pump();
    browser.event('onerror', JSObject()..['error'] = 'not-allowed'.toJS);
    await tester.pumpAndSettle();
    expect(find.textContaining('Разрешите сайту доступ'), findsOneWidget);
    expect(input.text, 'Набросок');
    expect(active, [true, false, true, false]);
    await tester.enterText(find.byType(TextField), 'Ответить вручную');
    await tester.pumpAndSettle();
    expect(input.text, 'Ответить вручную');
    expect(find.textContaining('Разрешите сайту доступ'), findsNothing);
  });
}
