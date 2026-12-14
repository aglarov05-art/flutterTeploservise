import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/whatsapp_dialog_chat_sheet.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/retry_interceptor.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';

import 'incident_ai_verification_fixture.dart';

const _dialog = '/whatsapp/dialogs/17';
const _providers = '/whatsapp/ai/providers';
const _generate = '$_dialog/ai-draft-reply';
const _verify = '$_dialog/ai-verification';
const _question = 'Как передать показания?';
const _answer = 'Уточните, пожалуйста, тип счётчика.';
const _button = 'Подготовить ответ';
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
  bool conflict = false;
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
          'providers': [
            {'id': 'groq', 'label': 'Groq', 'available': true},
            {'id': 'gigachat', 'label': 'GigaChat', 'available': true},
            if (verifyGoogle) {'id': 'google_chromium', 'available': true},
          ],
        });
      case ('POST', _verify):
        return json(fakeGoogleFrame);
      case ('POST', _generate):
        if (conflict) return json({'detail': 'Новый вопрос'}, 409);
        if (wait != null) {
          cancelFuture?.then((_) => cancelled = true);
          await wait!.future;
        }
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
        isOfflineProvider.overrideWithValue(offline),
        currentOrganizationProvider.overrideWithBuild((_, _) => 7),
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

void main() {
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
      for (final request in api.aiCalls) {
        expect(request.headers['Cache-Control'], 'no-store');
        expect(request.extra[offlineNoStoreExtraKey], isTrue);
        expect(request.extra[offlineBypassExtraKey], isTrue);
        expect(request.extra[offlineSkipFallbackExtraKey], isTrue);
        expect(request.extra[retrySkipExtraKey], isTrue);
      }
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
      final api = _Api()..variants = [_answer, second];
      await _open(tester, api);
      await tester.enterText(find.byKey(_field), 'Здравствуйте!');
      await _tap(tester, _button);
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
    'Новый вопрос прерывает генерацию и проверку Google в открытом чате',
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
      expect(find.text('Проверка Google'), findsNothing);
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
