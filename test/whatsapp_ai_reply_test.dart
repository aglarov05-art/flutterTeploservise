import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/offline_identity.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/whatsapp_dialog_chat_sheet.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/incident_dictation.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/retry_interceptor.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/services/whatsapp_drafts.dart';

import 'ai_dictation_fake.dart';
import 'incident_ai_verification_fixture.dart';

const _dialog = '/whatsapp/dialogs/17';
const _providers = '/whatsapp/ai/providers';
const _generate = '$_dialog/ai-draft-reply';
const _verify = '$_dialog/ai-verification';
const _sessions = '$_dialog/ai-letter/sessions';
const _sessionId = 'c4a4f6c1-3b73-47db-8f91-88874f3c08fe';
const _session = '$_sessions/$_sessionId';
const _suggestion = 'Спросить о модели счётчика';
const _question = 'Как передать показания?';
const _answer = 'Уточните, пожалуйста, тип счётчика.';
const _button = 'Сформировать ответ (ИИ)';
const _accept = 'Принять и использовать ответ';
const _draftField = Key('incident_ai_reply_text');
const _field = Key('wa_dialog_reply_input');
const _send = Key('wa_dialog_reply_send_btn');

Map<String, Object> _incoming(int id, String text) => {
  'id': id,
  'sender_type': 'resident',
  'direction': 'in',
  'text': text,
};

class _Api implements HttpClientAdapter {
  final calls = <RequestOptions>[];
  Iterable<RequestOptions> get aiCalls =>
      calls.where((r) => r.path == _providers || r.path == _generate);
  Iterable<RequestOptions> get sessionCalls =>
      calls.where((r) => r.path.startsWith(_sessions));
  Iterable<RequestOptions> get sent =>
      calls.where((r) => r.path == '$_dialog/reply');
  final messages = [
    _incoming(9, _question),
    _incoming(1, 'Старый вопрос'),
    {'id': 10, 'sender_type': 'bot', 'direction': 'out', 'text': 'Получено'},
    {..._incoming(11, 'Отменено'), 'delivery_status': 'superseded'},
  ];
  bool allowOverride = true;
  List<String>? variants;
  bool verifyGoogle = false;
  bool letterSessions = false;
  bool pulseAssistant = false;
  bool pulseSession = false;
  bool browserEnabled = true;
  int? refusedStatus;
  final history = <Map<String, dynamic>>[];
  bool conflict = false;
  bool lateConflict = false;
  Completer<void>? wait;
  bool cancelled = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls.add(options);
    ResponseBody json(Object data, [int status = 200]) =>
        ResponseBody.fromString(
          jsonEncode(data),
          status,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
    if (wait != null &&
        const {
          _generate,
          _sessions,
          '$_session/refine',
        }.contains(options.path)) {
      cancelFuture?.then((_) => cancelled = true);
      await wait!.future;
      if (options.cancelToken?.isCancelled == true) return json({}, 499);
    }
    switch ((options.method, options.path)) {
      case ('GET', _dialog):
      case ('POST', '$_dialog/reply'):
        return json({'id': 17, 'contact_name': 'Жилец', 'messages': messages});
      case ('GET', _providers):
        return json({
          'default_provider': verifyGoogle ? 'google_chromium' : 'gigachat',
          'fallback_order': ['gigachat', 'groq'],
          'mask_pii': false,
          'allow_user_override': allowOverride,
          if (letterSessions) 'ai_letter_sessions': true,
          if (pulseAssistant) 'pulse_assistant': true,
          'providers': [
            {'id': 'groq', 'label': 'Groq', 'available': true},
            {'id': 'gigachat', 'label': 'GigaChat', 'available': true},
            if (verifyGoogle || letterSessions)
              {'id': 'google_chromium', 'available': browserEnabled},
          ],
        });
      case ('POST', _verify):
        return json(fakeGoogleFrame);
      case ('POST', '$_session/close'):
        return ResponseBody.fromString('', 204);
      case ('GET', _session):
      case ('POST', _sessions):
      case ('POST', '$_session/refine'):
        if (options.method == 'POST') {
          final data = options.data as Map;
          if (refusedStatus case final status?) {
            return json({'detail': 'Доступ отозван'}, status);
          }
          if (options.path == _sessions) {
            pulseSession = data['pulse_assistant'] == true;
          }
          if (lateConflict) {
            return json({
              'ai_error_status': 409,
              'code': 'whatsapp_message_changed',
              'detail': 'Новый вопрос',
            });
          }
          if (conflict) {
            return json({'detail': 'Новый вопрос'}, 409)
              ..headers['x-ai-error'] = ['whatsapp_message_changed'];
          }
          if (options.path == '$_session/refine' &&
              data['expected_version'] != history.length) {
            return json({'detail': 'Обновите историю'}, 409);
          }
          final current = data['current_letter_text'];
          final edited =
              history.isNotEmpty && current != history.last['letter_text'];
          final n = history.length + 1;
          history.add({
            'version': n,
            'instruction': data['instruction'] ?? data['extra_instruction'],
            'ai_mode': data['ai_mode'],
            'letter_text': 'Ответ №$n',
            'ai_comment': 'Комментарий №$n',
            'suggested_actions': [_suggestion],
            'manually_edited': edited,
            if (edited) 'current_letter_text': current,
          });
        }
        return json({
          'session_id': _sessionId,
          if (pulseSession) 'pulse_assistant': true,
          'provider': 'google_chromium',
          'provider_used': 'google_chromium',
          'tone': 'short_resident',
          'history': history,
          ...history.last,
        });
      case ('POST', _generate):
        if (conflict) return json({'detail': 'Новый вопрос'}, 409);
        return json({
          'draft_text': _answer,
          'draft_variants': ?variants,
          'provider_used': (options.data as Map)['provider'] ?? 'gigachat',
        });
      default:
        throw StateError('Неожиданный запрос ${options.path}');
    }
  }

  @override
  void close({bool force = false}) {}
}

Future<void> _settle(WidgetTester tester) async {
  if (kIsWeb) {
    for (var frame = 0; frame < 10; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      if (!tester.binding.hasScheduledFrame) break;
    }
  }
  await tester.pumpAndSettle();
}

Future<void> _open(
  WidgetTester tester,
  _Api api, {
  bool canCreate = true,
  bool offline = false,
  bool authorized = true,
  IncidentDictation? dictation,
}) async {
  SharedPreferences.setMockInitialValues({});
  final dio = Dio(BaseOptions(baseUrl: 'https://example.invalid/api/v1'))
    ..httpClientAdapter = api;
  addTearDown(() => dio.close(force: true));
  tester.view.physicalSize = const Size(320, 760);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        dioProvider.overrideWithValue(dio),
        if (dictation != null)
          incidentDictationProvider.overrideWithValue(dictation),
        isOfflineProvider.overrideWithValue(offline),
        currentOrganizationProvider.overrideWithBuild((_, _) => 7),
        whatsappDraftsProvider.overrideWithValue(null),
        if (api.letterSessions)
          offlineIdentityProvider.overrideWithBuild(
            (_, _) => (org: 7, user: 1, suffix: '_1', folder: 'server_7_1'),
          ),
        permissionStateProvider.overrideWithBuild(
          (_, _) => PermissionSnapshot(
            isLoaded: true,
            permissions: {
              PermissionKey.announcementRead: true,
              PermissionKey.announcementCreate: authorized,
            },
          ),
        ),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Consumer(
            builder: (_, ref, _) => WhatsappDialogChatSheet(
              ref: ref,
              conversationId: 17,
              canCreate: canCreate,
            ),
          ),
        ),
      ),
    ),
  );
  await _settle(tester);
}

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label);
  await tester.ensureVisible(target);
  await _settle(tester);
  await tester.tap(target);
  await _settle(tester);
}

String _text(WidgetTester tester) =>
    tester.widget<TextField>(find.byKey(_field)).controller!.text;

Future<_Api> _openGoogle(WidgetTester tester, {String? existing}) async {
  final api = _Api()
    ..verifyGoogle = true
    ..letterSessions = true;
  await _open(tester, api);
  if (existing != null) await tester.enterText(find.byKey(_field), existing);
  await _tap(tester, _button);
  await _tap(tester, 'Сформировать');
  return api;
}

void _expectNoStore(Iterable<RequestOptions> requests) {
  for (final request in requests) {
    expect(request.headers['Cache-Control'], 'no-store');
    expect(request.extra[offlineBypassExtraKey], isTrue);
    expect(request.extra[offlineNoStoreExtraKey], isTrue);
    expect(request.extra[offlineSkipFallbackExtraKey], isTrue);
    expect(request.extra[retrySkipExtraKey], isTrue);
  }
}

void main() {
  testWidgets('Pulse AI в чате обновляет текст и этап до отправки', (tester) async {
    final api = _Api();
    final message = {
      'id': 42,
      'direction': 'out',
      'sender_type': 'bot',
      'intent': 'pulse_pending',
      'delivery_status': 'queued',
      'text': 'Локальный запасной вариант',
      'created_at': '2026-12-10T12:05:00Z',
    };
    api.messages
      ..clear()
      ..add(message);
    await _open(tester, api);
    final copy = find.byKey(const Key('wa_msg_copy_btn_42'));
    Finder body(String value) => find.byWidgetPredicate(
      (w) => w is SelectableText && w.data == value,
    );
    Future<void> refresh(String intent, String text, {String status = 'queued'}) async {
      message['intent'] = intent;
      message['text'] = text;
      message['delivery_status'] = status;
      await tester.pump(const Duration(seconds: 5));
      await _settle(tester);
    }

    expect(find.textContaining('В очереди на подготовку'), findsOneWidget);
    expect(body('Локальный запасной вариант'), findsNothing);
    expect(copy, findsNothing);
    await refresh('pulse_generating', 'Локальный запасной вариант');
    expect(find.textContaining('Ответ готовится'), findsOneWidget);
    expect(body('Локальный запасной вариант'), findsNothing);
    expect(copy, findsNothing);
    await refresh('pulse_reply', 'Первый вариант ответа');
    expect(find.text('Pulse AI'), findsOneWidget);
    expect(body('Первый вариант ответа'), findsOneWidget);
    expect(copy, findsOneWidget);
    await refresh('pulse_reply', 'Уточнённый текст');
    expect(body('Уточнённый текст'), findsOneWidget);
    await refresh('pulse_reply', 'Уточнённый текст', status: 'sent');
    expect(find.byTooltip('Отправлено'), findsOneWidget);
    expect(find.text('Pulse AI'), findsOneWidget);
    await refresh('local_help', 'Справочный ответ', status: 'sent');
    expect(find.text('Бот · справка'), findsOneWidget);
    await refresh('local_clarify', 'Вопрос бота', status: 'sent');
    expect(find.text('Бот · уточнение'), findsOneWidget);
    expect(api.sent, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Pulse AI по переписке создаёт только черновик в режиме ИИ',
    (tester) async {
      final api = _Api()
        ..letterSessions = true
        ..pulseAssistant = true;
      await _open(tester, api);
      await _tap(tester, _button);
      await _tap(tester, 'Pulse AI по переписке');
      expect(api.sessionCalls, isEmpty);
      expect(
        find.textContaining('Проверьте переписку и указания'),
        findsOneWidget,
      );
      expect(find.text('Сервис ИИ'), findsNothing);
      await tester.enterText(
        find.byKey(const Key('wa_dialog_ai_instruction')),
        'Не повторяй прошлый ответ',
      );
      await _settle(tester);
      await _tap(tester, 'Сформировать');
      final request = api.sessionCalls.single;
      expect(request.path, _sessions);
      expect(request.headers['X-AI-Wait'], 'manual');
      expect(request.data, {
        'message_id': 9,
        'provider': 'google_chromium',
        'ai_mode': true,
        'pulse_assistant': true,
        'extra_instruction': 'Не повторяй прошлый ответ',
        'force_regenerate': false,
      });
      expect(find.text('Ответ №1'), findsOneWidget);
      expect(find.text('Режим ИИ'), findsNothing);
      expect(find.text('Pulse AI · правки по переписке'), findsOneWidget);
      expect(_text(tester), isEmpty);
      await _tap(tester, _accept);
      expect(_text(tester), 'Ответ №1');
      expect(api.sent, isEmpty);
      _expectNoStore(api.sessionCalls);
    },
  );

  testWidgets('Pulse AI недоступен при запрете смены GigaChat', (tester) async {
    final api = _Api()
      ..allowOverride = false
      ..letterSessions = true
      ..pulseAssistant = true;
    await _open(tester, api);
    await _tap(tester, _button);
    expect(find.text('Pulse AI по переписке'), findsNothing);
    await _tap(tester, 'Сформировать');
    expect(api.sessionCalls, isEmpty);
    expect(api.aiCalls.last.data['provider'], isNull);
  });

  testWidgets('Личный выбор сервиса сохраняется и учитывает запрет организации', (
    tester,
  ) async {
    final api = _Api()..letterSessions = true;
    await _open(tester, api);
    bool selected(String label) =>
        tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, label)).selected;

    await _tap(tester, _button);
    expect(selected('Pulse AI'), isTrue);
    await _tap(tester, 'Groq');
    await _tap(tester, 'Отмена');

    api.allowOverride = false;
    await _tap(tester, _button);
    expect(selected('GigaChat'), isTrue);
    await _tap(tester, 'Отмена');

    api.allowOverride = true;
    await _tap(tester, _button);
    expect(selected('Groq'), isTrue);
    await _tap(tester, 'Сформировать');
    expect(api.aiCalls.last.data['provider'], 'groq');
    expect(api.sessionCalls, isEmpty);
    expect(api.sent, isEmpty);
  });

  for (final scenario in ['policy', 'offline', 'preferred']) {
    testWidgets(
      'История Pulse не меняет сервис для нового черновика ($scenario)',
      (tester) async {
        final api = _Api()
          ..letterSessions = true
          ..pulseAssistant = true;
        await _open(tester, api);
        await _tap(tester, _button);
        if (scenario == 'preferred') await _tap(tester, 'Groq');
        await _tap(tester, 'Pulse AI по переписке');
        await _tap(tester, 'Сформировать');
        await _tap(tester, 'Отмена');
        api.allowOverride = scenario != 'policy';
        api.browserEnabled = scenario != 'offline';
        await _tap(tester, _button);
        await _tap(tester, 'Продолжить диалог с ИИ');
        expect(find.text('Ответ №1'), findsOneWidget);
        await _tap(tester, 'Новый черновик');
        expect(
          find.text('Pulse AI по переписке'),
          scenario == 'preferred' ? findsOneWidget : findsNothing,
        );
        expect(find.text('Сервис ИИ'), findsOneWidget);
        await _tap(tester, 'Сформировать');
        expect(api.aiCalls.last.path, _generate);
        expect(
          api.aiCalls.last.data['provider'],
          switch (scenario) {
            'preferred' => 'groq',
            'offline' => 'gigachat',
            _ => null,
          },
        );
        expect(api.aiCalls.last.data.containsKey('pulse_assistant'), isFalse);
        expect(find.text(_answer), findsOneWidget);
        expect(api.sent, isEmpty);
      },
    );
  }

  for (final code in [401, 403]) {
    testWidgets('Отказ в доступе при правке Pulse скрывает ответ ($code)', (
      tester,
    ) async {
      final api = _Api()
        ..letterSessions = true
        ..pulseAssistant = true;
      await _open(tester, api);
      await _tap(tester, _button);
      await _tap(tester, 'Pulse AI по переписке');
      await _tap(tester, 'Сформировать');
      api.refusedStatus = code;
      await _tap(tester, 'Короче');
      expect(find.textContaining('Доступ изменился'), findsOneWidget);
      expect(find.byKey(_draftField), findsNothing);
      expect(find.text(_accept), findsNothing);
      expect(api.sent, isEmpty);
    });
  }

  group('Диктовка в WhatsApp', () {
    const instruction = 'wa_dialog_ai_instruction';
    const refine = 'incident_ai_refine_instruction';

    TextField field(WidgetTester tester, String name) =>
        tester.widget<TextField>(find.byKey(Key(name)));

    Future<void> start(WidgetTester tester, String name) async {
      final mic = find.byKey(Key('${name}_mic'));
      await _settle(tester);
      await tester.ensureVisible(mic);
      await _settle(tester);
      await tester.tap(mic);
      await tester.pump(const Duration(milliseconds: 200));
    }

    testWidgets(
      'Микрофон заполняет указания и правку в той же сессии Google без отправки жильцу',
      (tester) async {
        final speech = AiDictationFake();
        final api = _Api()
          ..verifyGoogle = true
          ..letterSessions = true;
        await _open(tester, api, dictation: speech);
        await _tap(tester, _button);
        await _tap(tester, 'Режим ИИ');
        expect(speech.starts, 0);
        await start(tester, instruction);
        expect(speech.starts, 1);
        expect(speech.stops, 0);
        speech.words('Уточни');
        await tester.pump();
        expect(field(tester, instruction).controller!.text, 'Уточни');
        speech.words('Уточни тип счётчика');
        speech.done();
        await _settle(tester);
        expect(
          field(tester, instruction).controller!.text,
          'Уточни тип счётчика',
        );
        expect(field(tester, instruction).readOnly, isFalse);
        expect(api.sessionCalls, isEmpty);
        await tester.enterText(
          find.byKey(const Key(instruction)),
          'Уточни тип счётчика воды',
        );
        await _tap(tester, 'Сформировать');
        expect(api.sessionCalls.single.path, _sessions);
        expect(api.sessionCalls.single.data, {
          'message_id': 9,
          'provider': 'google_chromium',
          'extra_instruction': 'Уточни тип счётчика воды',
          'force_regenerate': false,
          'ai_mode': false,
        });

        const manual = 'Подскажите, пожалуйста, модель прибора.';
        await tester.enterText(find.byKey(_draftField), manual);
        await start(tester, refine);
        expect(speech.starts, 2);
        speech.words('Сделай ответ');
        await tester.pump();
        expect(field(tester, refine).controller!.text, 'Сделай ответ');
        const edit = 'Сделай ответ короче';
        speech.words(edit);
        speech.done();
        await _settle(tester);
        expect(field(tester, refine).controller!.text, edit);
        expect(field(tester, refine).readOnly, isFalse);
        expect(api.sessionCalls, hasLength(1));
        await _tap(tester, 'Доработать');
        expect(api.sessionCalls, hasLength(2));
        expect(api.sessionCalls.last.path, '$_session/refine');
        expect(api.sessionCalls.last.data, {
          'ai_mode': false,
          'expected_version': 1,
          'instruction': edit,
          'current_letter_text': manual,
        });
        expect(_text(tester), isEmpty);
        await _tap(tester, _accept);
        expect(_text(tester), 'Ответ №2');
        expect(api.sent, isEmpty);
        _expectNoStore(api.sessionCalls);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
      }),
    );

    testWidgets(
      'Надиктовать правки в WhatsApp сохраняет выбранный режим и письмо',
      (tester) async {
        final speech = AiDictationFake();
        final api = _Api()
          ..verifyGoogle = true
          ..letterSessions = true;
        await _open(tester, api, dictation: speech);
        await _tap(tester, _button);
        await _tap(tester, 'Режим ИИ');
        await _tap(tester, 'Сформировать');
        await _tap(tester, 'Надиктовать правки');
        expect(speech.starts, 1);
        speech.words('Сделай тон более деловым');
        speech.done();
        await _settle(tester);
        expect(api.sessionCalls, hasLength(1));
        await _tap(tester, 'Доработать ответ');
        expect(api.sessionCalls.last.path, '$_session/refine');
        expect(api.sessionCalls.last.data, {
          'ai_mode': false,
          'expected_version': 1,
          'instruction': 'Сделай тон более деловым',
          'current_letter_text': 'Ответ №1',
        });
        expect(find.text('Ответ №2'), findsOneWidget);
        expect(api.sent, isEmpty);
        await _tap(tester, 'Отмена');
      },
    );

    for (final (name, stage) in [
      (instruction, 'указаний'),
      (refine, 'правок'),
    ]) {
      testWidgets(
        'Новый вопрос отменяет диктовку $stage и отбрасывает запоздалый результат',
        (tester) async {
          final speech = AiDictationFake();
          final api = _Api()
            ..verifyGoogle = true
            ..letterSessions = true;
          await _open(tester, api, dictation: speech);
          await tester.enterText(find.byKey(_field), 'Текст оператора');
          await _tap(tester, _button);
          if (name == refine) await _tap(tester, 'Сформировать');
          await start(tester, name);
          speech.words('Для старого вопроса');
          await tester.pump();
          expect(field(tester, name).controller!.text, 'Для старого вопроса');
          api.messages.add(_incoming(20, 'Новый вопрос'));
          await tester.pump(const Duration(seconds: 5));
          await _settle(tester);
          expect(speech.cancellations, 1);
          expect(
            find.textContaining('Сообщение жильца изменилось'),
            findsOneWidget,
          );
          expect(find.byKey(Key(name)), findsNothing);
          await _tap(tester, 'Отмена');
          await _tap(tester, _button);
          speech.words('Запоздалый результат');
          speech.done();
          await _settle(tester);
          expect(field(tester, instruction).controller!.text, isEmpty);
          expect(_text(tester), 'Текст оператора');
          expect(api.sessionCalls.map((r) => r.path), [
            if (name == refine) ...[_sessions, '$_session/close'],
          ]);
          expect(api.sent, isEmpty);
          expect(tester.takeException(), isNull);
        },
      );
    }
  });

  testWidgets(
    'WhatsApp и Pulse AI на 320 px: две правки, смена режима, восстановление и откат без отправки',
    (tester) async {
      final api = _Api()..letterSessions = true;
      await _open(tester, api);
      await _tap(tester, _button);
      final pulse = find.widgetWithText(ChoiceChip, 'Pulse AI');
      expect(tester.widget<ChoiceChip>(pulse).selected, isTrue);
      expect(find.textContaining(RegExp('Google|Chromium')), findsNothing);
      await _tap(tester, 'GigaChat');
      expect(find.text('Режим ИИ'), findsNothing);
      await _tap(tester, 'Pulse AI');
      expect(find.text('Режим ИИ'), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('wa_dialog_ai_instruction')),
        ' Уточнить тип ',
      );
      await _tap(tester, 'Сформировать');
      expect(api.sessionCalls.single.data, {
        'message_id': 9,
        'provider': 'google_chromium',
        'extra_instruction': 'Уточнить тип',
        'force_regenerate': false,
        'ai_mode': true,
      });
      expect(find.text('Ответ №1'), findsOneWidget);
      expect(find.textContaining('Комментарий №1'), findsOneWidget);
      expect(_text(tester), isEmpty);

      const manual = 'Уточните тип прибора учёта.';
      await tester.enterText(find.byKey(_draftField), manual);
      await _tap(tester, 'Режим ИИ');
      await _tap(tester, _suggestion);
      expect(api.sessionCalls.last.data, {
        'ai_mode': false,
        'expected_version': 1,
        'instruction': _suggestion,
        'current_letter_text': manual,
      });
      expect(find.text('Ответ №2'), findsOneWidget);
      expect(find.textContaining('С учётом ручных правок'), findsOneWidget);
      await _tap(tester, 'Режим ИИ');
      await tester.enterText(
        find.byKey(const Key('incident_ai_refine_instruction')),
        'Сократи ответ',
      );
      await _tap(tester, 'Доработать');
      expect(api.sessionCalls.last.data, {
        'ai_mode': true,
        'expected_version': 2,
        'instruction': 'Сократи ответ',
        'current_letter_text': 'Ответ №2',
      });
      expect(find.text('Ответ №3'), findsOneWidget);
      for (final request in api.sessionCalls) {
        expect(request.headers['X-AI-Wait'], 'manual');
        expect(request.receiveTimeout, Duration.zero);
      }
      for (final header in ['X-AI-Request-ID', 'X-AI-Verification']) {
        final ids = api.sessionCalls.map((r) => r.headers[header]).toSet();
        expect(ids, hasLength(3));
        expect(ids, isNot(contains(null)));
      }

      await _tap(tester, 'Отмена');
      expect(_text(tester), isEmpty);
      final prefs = await SharedPreferences.getInstance();
      final keys = prefs.getKeys().where((k) => k.startsWith('ai_letter_'));
      expect(keys, ['ai_letter_server_7_1_whatsapp_17_9']);
      expect(prefs.getString(keys.single), _sessionId);
      await _tap(tester, _button);
      await _tap(tester, 'Продолжить диалог с ИИ');
      expect(find.text('Ответ №3'), findsOneWidget);
      await _tap(tester, 'v2');
      expect(find.text('Ответ №2'), findsOneWidget);
      await _tap(tester, _accept);
      expect(_text(tester), 'Ответ №2');
      expect(api.sent, isEmpty);
      expect(api.sessionCalls.map((r) => (r.method, r.path)), [
        ('POST', _sessions),
        ('POST', '$_session/refine'),
        ('POST', '$_session/refine'),
        ('POST', '$_session/close'),
        ('GET', _session),
        ('POST', '$_session/close'),
      ]);
      _expectNoStore(api.sessionCalls);
      await tester.tap(find.byKey(_send));
      await _settle(tester);
      expect(api.sent.single.data, {'text': 'Ответ №2'});
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Новый вопрос отменяет правку Google и не предлагает старую историю WhatsApp',
    (tester) async {
      final api = await _openGoogle(tester, existing: 'Текст оператора');
      api.wait = Completer<void>();
      final chip = find.text('Короче');
      await tester.ensureVisible(chip);
      await _settle(tester);
      await tester.tap(chip);
      await tester.pump(const Duration(milliseconds: 200));
      expect(api.sessionCalls.last.path, '$_session/refine');
      expect(find.text(_accept), findsNothing);
      expect(find.text('ИИ дорабатывает ответ…'), findsOneWidget);
      api.messages.add(_incoming(20, 'Новый вопрос'));
      await tester.pump(const Duration(seconds: 5));
      await _settle(tester);
      api.wait!.complete();
      await _settle(tester);
      expect(api.cancelled, isTrue);
      expect(api.sessionCalls.last.path, '$_session/close');
      expect(
        find.textContaining('Сообщение жильца изменилось'),
        findsOneWidget,
      );
      expect(find.text('Ответ №1'), findsNothing);
      await _tap(tester, 'Отмена');
      await _tap(tester, _button);
      expect(find.text('Продолжить диалог с ИИ'), findsNothing);
      expect(_text(tester), 'Текст оператора');
      expect(api.sent, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'WhatsApp различает новую версию ответа и смену входящего сообщения на сервере',
    (tester) async {
      final api = await _openGoogle(tester);
      await tester.enterText(find.byKey(_draftField), 'Моя правка');
      // После ручного ввода появляются кнопки возврата к версии письма.
      await _settle(tester);
      api.history.add({
        ...api.history.single,
        'version': 2,
        'letter_text': 'Версия с другого устройства',
      });
      await _tap(tester, 'Короче');
      expect(find.text('Моя правка'), findsOneWidget);
      await _tap(tester, 'Обновить историю');
      expect(find.text('Версия с другого устройства'), findsOneWidget);
      await _tap(tester, 'v1');
      expect(find.text('Моя правка'), findsOneWidget);
      api.conflict = true;
      await _tap(tester, 'Мягче');
      expect(find.byKey(_draftField), findsNothing);
      expect(find.text(_accept), findsNothing);
      expect(_text(tester), isEmpty);
      expect(api.sent, isEmpty);
    },
  );

  testWidgets(
    'Поздняя ошибка Google о смене вопроса WhatsApp закрывает редактор',
    (tester) async {
      final api = await _openGoogle(tester, existing: 'Текст оператора');
      api.lateConflict = true;
      await _tap(tester, 'Короче');
      expect(find.textContaining('Диалог изменился'), findsOneWidget);
      expect(find.byKey(_draftField), findsNothing);
      expect(_text(tester), 'Текст оператора');
      expect(api.sent, isEmpty);
    },
  );

  testWidgets(
    'WhatsApp считает лимит в символах и оставляет длинный ответ для правки',
    (tester) async {
      final api = await _openGoogle(tester, existing: 'Было');
      final accept = find.widgetWithText(FilledButton, _accept);
      final limit = '${'я' * 3999}📩';
      await tester.enterText(find.byKey(_draftField), '$limit!');
      await _settle(tester);
      expect(tester.widget<FilledButton>(accept).onPressed, isNull);
      expect(find.textContaining('Сократите ответ до 4000'), findsOneWidget);
      expect(_text(tester), 'Было');
      await tester.enterText(find.byKey(_draftField), limit);
      await _settle(tester);
      expect(tester.widget<FilledButton>(accept).onPressed, isNotNull);
      await _tap(tester, _accept);
      final append = find.widgetWithText(TextButton, 'Добавить ниже');
      expect(tester.widget<TextButton>(append).onPressed, isNull);
      expect(_text(tester), 'Было');
      await _tap(tester, 'Заменить');
      expect(_text(tester), limit);
      expect(api.sent, isEmpty);
    },
  );

  testWidgets(
    'WhatsApp на 320 px: выбор сервиса, ответ на последний вопрос, правка и ручная отправка',
    (tester) async {
      final api = _Api();
      await _open(tester, api);
      expect(api.calls.single.path, _dialog);
      await _tap(tester, _button);
      expect(api.aiCalls.last.path, _providers);
      expect(
        tester
            .widget<Text>(find.byKey(const Key('wa_dialog_ai_question')))
            .data,
        _question,
      );
      expect(find.textContaining('инцидент'), findsNothing);
      expect(
        find.textContaining('Сервер маскирует персональные данные'),
        findsOneWidget,
      );
      expect(find.textContaining('Официальный ответ'), findsNothing);
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'GigaChat'))
            .selected,
        isTrue,
      );
      await _tap(tester, 'Groq');
      await tester.enterText(
        find.byKey(const Key('wa_dialog_ai_instruction')),
        ' Уточнить тип ',
      );
      await _tap(tester, 'Сформировать');
      expect(api.aiCalls.last.path, _generate);
      expect(api.aiCalls.last.headers, isNot(contains('X-AI-Wait')));
      expect(api.aiCalls.last.receiveTimeout, const Duration(seconds: 70));
      expect(api.aiCalls.last.data, {
        'message_id': 9,
        'provider': 'groq',
        'extra_instruction': 'Уточнить тип',
        'force_regenerate': false,
      });
      expect(find.text(_answer), findsOneWidget);
      expect(_text(tester), isEmpty);
      await tester.enterText(find.byKey(_draftField), 'Первая правка');
      await _tap(tester, 'Новый вариант');
      expect((api.aiCalls.last.data as Map)['force_regenerate'], isTrue);
      expect(find.text('Первая правка'), findsNothing);
      expect(find.text(_answer), findsOneWidget);
      expect(
        jsonEncode(api.aiCalls.last.data),
        isNot(contains('Первая правка')),
      );
      const edited = 'Здравствуйте!\nКакой у вас счётчик?';
      await tester.enterText(find.byKey(_draftField), edited);
      expect(_text(tester), isEmpty);
      await _tap(tester, 'Вставить');
      expect(_text(tester), edited);
      expect(api.calls.where((r) => r.method == 'POST').map((r) => r.path), [
        _generate,
        _generate,
      ]);
      _expectNoStore(api.aiCalls);
      await tester.enterText(find.byKey(_field), 'Изменённый ответ');
      await tester.tap(find.byKey(_send));
      await _settle(tester);
      expect(api.sent.single.method, 'POST');
      expect(api.sent.single.data, {'text': 'Изменённый ответ'});
      expect(_text(tester), isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'WhatsApp сбрасывает выбор при смене сервиса и добавляет только один ответ без отправки',
    (tester) async {
      const second = 'Пришлите фото счётчика, пожалуйста.';
      final api = _Api()
        ..letterSessions = true
        ..variants = [_answer, second];
      await _open(tester, api);
      await tester.enterText(find.byKey(_field), 'Здравствуйте!');
      await _tap(tester, _button);
      await _tap(tester, 'GigaChat');
      await _tap(tester, 'Сформировать');
      final insert = find.widgetWithText(FilledButton, 'Вставить');
      expect(tester.widget<FilledButton>(insert).onPressed, isNull);
      await _tap(tester, 'Вариант 2');
      expect(tester.widget<FilledButton>(insert).onPressed, isNotNull);
      await tester.enterText(find.byKey(_draftField), 'Исправлено');
      expect(_text(tester), 'Здравствуйте!');
      await _tap(tester, 'Groq');
      expect(find.byKey(_draftField), findsNothing);
      expect(find.text('Исправлено'), findsNothing);
      expect(find.text(second), findsNothing);
      expect(insert, findsNothing);
      await _tap(tester, 'Сформировать');
      expect(tester.widget<FilledButton>(insert).onPressed, isNull);
      await _tap(tester, _answer);
      const edited = 'Уточните тип счётчика.';
      await tester.enterText(find.byKey(_draftField), edited);
      await _tap(tester, 'Вставить');
      await _tap(tester, 'Добавить ниже');
      expect(_text(tester), 'Здравствуйте!\n\n$edited');
      expect(api.sessionCalls, isEmpty);
      expect(api.sent, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  for (final (name, canCreate, authorized, incoming) in [
    ('режим чтения', false, true, true),
    ('нет прав', true, false, true),
    ('нет входящих сообщений', true, true, false),
    ('последнее сообщение пустое', true, true, true),
  ]) {
    testWidgets('WhatsApp: $name — кнопка ИИ скрыта', (tester) async {
      final api = _Api();
      if (!incoming) {
        api.messages.removeWhere((m) => m['sender_type'] == 'resident');
      } else if (canCreate && authorized) {
        api.messages.add(_incoming(12, ' '));
      }
      await _open(tester, api, canCreate: canCreate, authorized: authorized);
      expect(find.text(_button), findsNothing);
      expect(api.calls.single.path, _dialog);
    });
  }

  testWidgets('WhatsApp без сети не запускает генерацию', (tester) async {
    final api = _Api();
    await _open(tester, api, offline: true);
    await _tap(tester, _button);
    expect(find.textContaining('подключитесь к серверу'), findsOneWidget);
    expect(api.calls.single.path, _dialog);
  });

  testWidgets(
    'Запрещена смена сервиса, добавление к тексту оператора без отправки',
    (tester) async {
      final api = _Api()..allowOverride = false;
      await _open(tester, api);
      await tester.enterText(find.byKey(_field), 'Здравствуйте!');
      await _tap(tester, _button);
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Groq'))
            .onSelected,
        isNull,
      );
      await _tap(tester, 'Сформировать');
      expect((api.aiCalls.last.data as Map)['provider'], isNull);
      await _tap(tester, 'Вставить');
      await _tap(tester, 'Добавить ниже');
      expect(_text(tester), 'Здравствуйте!\n\n$_answer');
      expect(api.sent, isEmpty);
    },
  );

  testWidgets(
    'Новый вопрос прерывает генерацию и проверку Pulse AI в открытом чате',
    (tester) async {
      final api = _Api()
        ..wait = Completer<void>()
        ..verifyGoogle = true;
      await _open(tester, api);
      await _tap(tester, _button);
      final generate = find.text('Сформировать');
      await tester.ensureVisible(generate);
      await _settle(tester);
      await tester.tap(generate);
      await tester.pump(const Duration(milliseconds: 200));
      expect(api.aiCalls.last.path, _generate);
      expect(api.aiCalls.last.headers['X-AI-Wait'], 'manual');
      expect(api.aiCalls.last.receiveTimeout, Duration.zero);
      final id = api.aiCalls.last.headers['X-AI-Verification'];
      expect(id, matches(RegExp(r'^[0-9a-f]{32}$')));
      final image = find.byKey(const Key('incident_ai_verification_image'));
      await tester.pump(const Duration(seconds: 1));
      await pumpVerificationUntil(
        tester,
        () => image.hitTestable().evaluate().isNotEmpty,
      );
      expect(api.calls.last.path, _verify);
      expect(api.calls.last.data, {'request_id': id, 'action': 'status'});
      await tester.tap(image);
      await pumpVerificationUntil(
        tester,
        () => api.calls.where((call) => call.path == _verify).length == 2,
      );
      expect(api.calls.last.path, _verify);
      expect(api.calls.last.data, {
        'request_id': id,
        'action': 'tap',
        'revision': 'da7a',
        'x': .5,
        'y': .5,
      });
      api.messages.add(_incoming(20, 'Новый вопрос'));
      await tester.pump(const Duration(seconds: 5));
      await _settle(tester);
      api.wait!.complete();
      await _settle(tester);
      expect(api.cancelled, isTrue);
      expect(find.text('Проверка Pulse AI'), findsNothing);
      expect(api.sent, isEmpty);
      expect(
        find.textContaining('Сообщение жильца изменилось'),
        findsOneWidget,
      );
      expect(find.text('Вставить'), findsNothing);
      expect(_text(tester), isEmpty);
    },
  );

  testWidgets('Новый вопрос закрывает развёрнутый редактор ответа ИИ', (
    tester,
  ) async {
    final api = _Api();
    await _open(tester, api);
    await tester.enterText(find.byKey(_field), 'Оператор');
    await _tap(tester, _button);
    await _tap(tester, 'Сформировать');
    final expand = find.descendant(
      of: find.byType(BottomSheet),
      matching: find.byKey(const Key('incident_text_expand')),
    );
    await tester.ensureVisible(expand);
    await _settle(tester);
    await tester.tap(expand);
    await _settle(tester);
    final editor = find.byKey(const Key('incident_text_expanded_field'));
    await tester.enterText(editor, 'Старая правка');
    api.messages.add(_incoming(20, 'Новый вопрос'));
    await tester.pump(const Duration(seconds: 5));
    await _settle(tester);
    expect(editor, findsNothing);
    expect(find.text('Старая правка'), findsNothing);
    expect(find.textContaining('Сообщение жильца изменилось'), findsOneWidget);
    expect(find.text('Вставить'), findsNothing);
    expect(_text(tester), 'Оператор');
    expect(api.sent, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Новый вопрос в момент выбора замены сохраняет прежний текст', (
    tester,
  ) async {
    final api = _Api();
    await _open(tester, api);
    await tester.enterText(find.byKey(_field), 'Оператор');
    await _tap(tester, _button);
    await _tap(tester, 'Сформировать');
    await _tap(tester, 'Вставить');
    api.messages.add(_incoming(20, 'Другой вопрос'));
    await tester.pump(const Duration(seconds: 5));
    await _settle(tester);
    await _tap(tester, 'Заменить');
    expect(_text(tester), 'Оператор');
    expect(api.sent, isEmpty);
  });

  testWidgets('Смена организации скрывает готовый черновик WhatsApp', (
    tester,
  ) async {
    await _open(tester, _Api());
    await _tap(tester, _button);
    await _tap(tester, 'Сформировать');
    final scope = ProviderScope.containerOf(
      tester.element(find.byType(WhatsappDialogChatSheet)),
      listen: false,
    );
    scope.read(currentOrganizationProvider.notifier).set(8);
    await _settle(tester);
    expect(find.text(_answer), findsNothing);
    expect(find.text('Вставить'), findsNothing);
    expect(_text(tester), isEmpty);
  });

  testWidgets(
    'Конфликт при повторной генерации исключает вставку старого варианта',
    (tester) async {
      final api = _Api();
      await _open(tester, api);
      await _tap(tester, _button);
      await _tap(tester, 'Сформировать');
      api.conflict = true;
      await _tap(tester, 'Новый вариант');
      expect(find.textContaining('Диалог изменился'), findsOneWidget);
      expect(find.text('Вставить'), findsNothing);
      expect(find.text(_answer), findsNothing);
      expect(_text(tester), isEmpty);
    },
  );

  testWidgets(
    'Длинный ответ остаётся доступен для ручной правки без отправки',
    (tester) async {
      final api = _Api();
      await _open(tester, api);
      final text = 'я' * 4001;
      await tester.enterText(find.byKey(_field), text);
      await tester.tap(find.byKey(_send));
      await _settle(tester);
      expect(find.textContaining('Сократите ответ до 4000'), findsOneWidget);
      expect(_text(tester), text);
      expect(api.sent, isEmpty);
    },
  );
}
