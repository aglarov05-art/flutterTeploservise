import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:record/record.dart';
import 'package:teploservice_flutter/models/ai_analytics.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/pulse_microphone.dart';
import 'package:teploservice_flutter/services/pulse_voice_service.dart';
import 'package:teploservice_flutter/services/retry_interceptor.dart';
import 'package:teploservice_flutter/widgets/pulse_assistant_composer.dart';
import 'package:teploservice_flutter/widgets/pulse_voice_input.dart';

class _Microphone extends Fake implements AudioRecorder {
  final stream = StreamController<Uint8List>();
  bool disposed = false;

  @override
  Future<bool> hasPermission({bool request = true}) async => true;

  @override
  Future<Stream<Uint8List>> startStream(RecordConfig config) async {
    expect(config.encoder, AudioEncoder.pcm16bits);
    expect(config.sampleRate, 16000);
    expect(config.numChannels, 1);
    return stream.stream;
  }

  @override
  Future<String?> stop() async {
    await stream.close();
    return null;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

Future<void> _confirmUpload(WidgetTester tester) async {
  await tester.tap(find.text('Отправить запись'));
  await tester.pumpAndSettle();
  // On web Dio also schedules callbacks on the browser event loop.
  final pending = find.text('Отменить распознавание');
  for (var turn = 0; turn < 8 && pending.evaluate().isNotEmpty; turn++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
  }
  expect(pending, findsNothing);
}

void main() {
  testWidgets(
    'Запись отправляется только после согласия, текст можно изменить',
    (tester) async {
      final requests = <RequestOptions>[];
      final dio = Dio();
      addTearDown(dio.close);
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            requests.add(request);
            handler.resolve(
              Response(
                requestOptions: request,
                statusCode: 200,
                data: {'text': 'сколько обращений'},
              ),
            );
          },
        ),
      );
      final catalog = AiAnalyticsCatalog.fromJson({
        'today': '2026-12-16',
        'organization_function': 'both',
        'assistant': true,
        'voice': true,
        'reports': [
          {
            'kind': 'appeals',
            'title': 'Обращения',
            'description': 'Ответы',
            'monthly': false,
            'can_filter': false,
            'scope': 'objects',
            'rights': [
              ['incident.read'],
            ],
          },
        ],
      });
      String? next;
      final bytes = Uint8List(48)
        ..setAll(0, 'RIFF'.codeUnits)
        ..setAll(8, 'WAVE'.codeUnits);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [dioProvider.overrideWithValue(dio)],
          child: MaterialApp(
            home: Scaffold(
              body: PulseAssistantComposer(
                voice: catalog.voice,
                topics: catalog.reports,
                pickVoice: () async => PlatformFile(
                  name: 'private.wav',
                  size: bytes.length,
                  readStream: Stream.value(bytes),
                ),
                onContinue: (_, task) => next = task.question,
              ),
            ),
          ),
        ),
      );
      final pick = find.text('Выбрать аудиофайл');
      await tester.tap(pick);
      await tester.pumpAndSettle();
      expect(requests, isEmpty);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(requests, isEmpty);
      await tester.tap(pick);
      await tester.pumpAndSettle();
      await _confirmUpload(tester);
      final request = requests.single;
      expect(request.path, '/ai-reports/voice');
      expect(request.contentType, 'audio/wav');
      expect(request.data, orderedEquals(bytes));
      expect(request.headers.toString(), isNot(contains('private')));
      for (final flag in [
        offlineBypassExtraKey,
        offlineNoStoreExtraKey,
        offlineSkipFallbackExtraKey,
        retrySkipExtraKey,
      ]) {
        expect(request.extra[flag], isTrue);
      }
      expect(find.text('сколько обращений'), findsOneWidget);
      expect(find.text('Предложенная тема'), findsOneWidget);
      expect(next, isNull);
      await tester.enterText(
        find.byKey(const ValueKey('pulse_question')),
        'сколько обращений просрочено',
      );
      await tester.pumpAndSettle();
      final button = find.text('Уточнить параметры');
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(next, 'сколько обращений просрочено');
      expect(requests, hasLength(1));
      final mp3 = Uint8List.fromList('ID3'.codeUnits);
      await tester.runAsync(
        () => PulseVoiceService.transcribe(
          dio,
          PlatformFile(name: 'audio.MP3', size: mp3.length, bytes: mp3),
          CancelToken(),
        ),
      );
      expect(requests.last.contentType, 'audio/mpeg');
      expect(requests.last.data, orderedEquals(mp3));
    },
  );

  testWidgets('Микрофон Pulse записывает PCM в памяти и ждёт подтверждения', (
    tester,
  ) async {
    final controller = TextEditingController(text: 'Покажи');
    final dio = Dio();
    addTearDown(controller.dispose);
    addTearDown(dio.close);
    final requests = <RequestOptions>[];
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          requests.add(request);
          handler.resolve(
            Response(requestOptions: request, data: {'text': 'обращения'}),
          );
        },
      ),
    );
    late _Microphone mic;
    final busy = <bool>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          pulseRecorderFactory.overrideWithValue(() => mic = _Microphone()),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: PulseVoiceInput(
              controller: controller,
              serverVoice: true,
              enabled: true,
              pickVoice: () =>
                  throw StateError('Не должен открываться выбор файла'),
              onRecording: busy.add,
              onChanged: () {},
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Записать вопрос'));
    await tester.pumpAndSettle();
    mic.stream.add(Uint8List(32000));
    await tester.tap(find.text('Отменить запись'));
    await tester.pumpAndSettle();
    expect(mic.disposed, isTrue);
    expect(controller.text, 'Покажи');
    expect(requests, isEmpty);
    await tester.tap(find.text('Записать вопрос'));
    await tester.pumpAndSettle();
    mic.stream.add(Uint8List.fromList([1, 2, 3, 4]));
    mic.stream.add(Uint8List(31996));
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.textContaining('Остановить'));
    await tester.pumpAndSettle();
    expect(mic.disposed, isTrue);
    expect(requests, isEmpty);
    await _confirmUpload(tester);
    expect(busy, [true, false, true, false]);
    expect(requests.single.contentType, 'audio/wav');
    final bytes = requests.single.data as Uint8List;
    final header = ByteData.sublistView(bytes);
    expect(String.fromCharCodes(bytes, 0, 4), 'RIFF');
    expect(header.getUint32(4, Endian.little), bytes.length - 8);
    expect(String.fromCharCodes(bytes, 8, 16), 'WAVEfmt ');
    expect(header.getUint16(20, Endian.little), 1);
    expect(header.getUint16(22, Endian.little), 1);
    expect(header.getUint32(24, Endian.little), 16000);
    expect(header.getUint16(34, Endian.little), 16);
    expect(header.getUint32(40, Endian.little), 32000);
    expect(bytes.sublist(44, 48), [1, 2, 3, 4]);
    expect(controller.text, 'Покажи обращения');
  });

  test('Отклоняет неподходящие записи до отправки', () async {
    final dio = Dio();
    addTearDown(dio.close);
    for (final bad in [
      PlatformFile(name: 'empty.wav', size: 0),
      PlatformFile(name: 'huge.wav', size: PulseVoiceService.maxBytes + 1),
      PlatformFile(name: 'other.txt', size: 50),
      PlatformFile(name: 'wrong.wav', size: 50, bytes: Uint8List(50)),
      PlatformFile(
        name: 'long.wav',
        size: 50,
        readStream: Stream.value(Uint8List(100)),
      ),
    ]) {
      await expectLater(
        PulseVoiceService.transcribe(dio, bad, CancelToken()),
        throwsFormatException,
      );
    }
  });
}
