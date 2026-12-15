import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/services/incident_dictation.dart';

const _channel = MethodChannel('plugin.csdcorp.com/speech_to_text');

class _Phone {
  _Phone(WidgetTester tester)
    : messenger = tester.binding.defaultBinaryMessenger {
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      if (call.method == 'has_permission') return permission;
      if (call.method == 'listen' && !deferListening) {
        await emit('notifyStatus', 'listening');
      }
      return true;
    });
  }

  final TestDefaultBinaryMessenger messenger;
  final service = ProviderContainer.test().read(incidentDictationProvider);
  final calls = <MethodCall>[];
  final events = <String>[];
  FutureOr<bool> permission = true;
  bool deferListening = false;

  Future<void> start() => service.start(
    onText: events.add,
    onDone: () => events.add('done'),
    onError: (message) => events.add('error $message'),
  );

  Future<void> emit(String method, String data) async {
    await messenger.handlePlatformMessage(
      _channel.name,
      _channel.codec.encodeMethodCall(MethodCall(method, data)),
      (_) {},
    );
  }

  Future<void> text(String words, {bool finalResult = false}) => emit(
    'textRecognition',
    jsonEncode({
      'resultType': finalResult ? 2 : 0,
      'alternates': [
        {'recognizedWords': words, 'confidence': .8},
      ],
    }),
  );
}

void main() {
  group('Системное распознавание речи', () {
    testWidgets('дожидается старта и финального текста после stop', (
      tester,
    ) async {
      final phone = _Phone(tester)..deferListening = true;
      expect(phone.calls, isEmpty);
      await phone.start();
      for (final call in phone.calls.where((c) => c.method == 'initialize')) {
        expect(call.arguments['noBluetooth'], isTrue);
      }
      final listen = phone.calls.singleWhere((c) => c.method == 'listen');
      expect(listen.arguments['localeId'], 'ru_RU');
      expect(listen.arguments['partialResults'], isTrue);
      expect(listen.arguments['pauseFor'], 6000);
      await tester.pump(const Duration(milliseconds: 100));
      await phone.emit('notifyStatus', 'listening');
      await phone.text('Работы');
      await phone.service.stop();
      await phone.emit('notifyStatus', 'notListening');
      await phone.emit('notifyStatus', 'done');
      expect(phone.events, ['Работы']);
      await phone.text('Работы завершены.', finalResult: true);
      await tester.pump(const Duration(seconds: 4));
      expect(phone.events, ['Работы', 'Работы завершены.', 'done']);
    });

    testWidgets('отмена при запросе доступа не включает микрофон', (
      tester,
    ) async {
      final permission = Completer<bool>();
      final phone = _Phone(tester)..permission = permission.future;
      final starting = phone.start();
      await tester.pump();
      await phone.service.cancel();
      permission.complete(true);
      await starting;
      expect(phone.calls.any((c) => c.method == 'listen'), isFalse);
      expect(phone.events, isEmpty);
    });

    testWidgets('можно начать заново после отказа и отмены записи', (
      tester,
    ) async {
      final phone = _Phone(tester)..permission = false;
      await phone.start();
      expect(phone.events.single, contains('микрофону'));
      phone.events.clear();
      phone.permission = true;
      await phone.start();
      final cancelled = phone.service.cancel();
      final next = _Phone(tester)..deferListening = true;
      final restarting = next.start();
      await phone.text('Старая запись', finalResult: true);
      await cancelled;
      await restarting;
      await next.emit('notifyStatus', 'listening');
      await next.text('Сделай короче', finalResult: true);
      await tester.pump();
      expect(phone.events, isEmpty);
      expect(next.events, ['Сделай короче', 'done']);
    });

    testWidgets('пустая запись завершается без зависания', (tester) async {
      final phone = _Phone(tester);
      await phone.start();
      await phone.service.stop();
      await tester.pump(const Duration(seconds: 4));
      expect(phone.events, ['done']);
    });

    testWidgets('при ошибке телефона даёт подсказку и игнорирует хвост', (
      tester,
    ) async {
      final phone = _Phone(tester);
      await phone.start();
      await phone.emit('notifyStatus', 'doneNoResult');
      await phone.emit(
        'notifyError',
        jsonEncode({'errorMsg': 'error_network', 'permanent': true}),
      );
      await phone.text('Поздний текст', finalResult: true);
      await tester.pump(const Duration(seconds: 4));
      expect(phone.events.single, contains('интернету'));
    });
  }, skip: kIsWeb);
}
