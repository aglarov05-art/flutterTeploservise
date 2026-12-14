import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/chat_providers.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/incident_ai_settings_screen.dart';
import 'package:teploservice_flutter/screens/incident_chat_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/chat_read_service.dart';
import 'package:teploservice_flutter/services/gis_executor_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/retry_interceptor.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/widgets/incident_ai_controls.dart';
import 'package:teploservice_flutter/widgets/incident_detail/gis_appeal_card.dart';
import 'package:teploservice_flutter/widgets/incident_detail/incident_chat_card.dart';

import 'incident_ai_verification_fixture.dart';

const _permission = PermissionSnapshot(
  isLoaded: true,
  permissions: {
    PermissionKey.incidentRead: true,
    PermissionKey.incidentUpdate: true,
    PermissionKey.incidentCommentRead: true,
    PermissionKey.incidentCommentCreate: true,
  },
);

const _openLabel = 'Сформировать ответ (ИИ)';
const _officialTone = 'Официальный ответ директора';
const _directorHint = 'ответ заявителю от имени директора';
const _unavailable = 'Браузер отключён администратором';
const _initialText = 'Текст сотрудника';
const _draft = 'Мы проверим указанные сведения.';
const _nextDraft = 'Спасибо за обращение.';
const _verification = '/incidents/21/ai-verification';
const _verificationHeader = 'X-AI-Verification';
const _settings = {
  'default_provider': 'auto',
  'fallback_order': ['gemini_api', 'gigachat', 'groq', 'google_chromium'],
  'gemini_model': 'gemini-3.8-flash',
  'gigachat_model': 'GigaChat-2',
  'groq_model': 'openai/gpt-oss-120b',
  'groq_key_configured': true,
  'mask_pii': true,
  'allow_user_override': true,
  'default_tone': 'official',
  'can_configure': true,
  'providers': [
    {
      'id': 'gemini_api',
      'label': 'Gemini 3.8 API',
      'available': true,
      'model': 'gemini-3.8-flash',
    },
    {
      'id': 'gigachat',
      'label': 'GigaChat (Сбер)',
      'available': true,
      'model': 'GigaChat-2',
    },
    {
      'id': 'groq',
      'label': 'Groq',
      'available': true,
      'model': 'openai/gpt-oss-120b',
    },
    {
      'id': 'google_chromium',
      'label': 'Браузер Google',
      'available': false,
      'reason': _unavailable,
    },
  ],
};

class _Unread extends UnreadCountsNotifier {
  @override
  Map<int, int> build() => const {};

  @override
  Future<void> enterIncident(int incidentId) async {}
}

class _Api implements HttpClientAdapter {
  _Api();
  _Api.google() {
    settings['default_provider'] = 'google_chromium';
    settings['providers'] = [
      ...(_settings['providers'] as List).take(3),
      {'id': 'google_chromium', 'label': 'Браузер Google', 'available': true},
    ];
    wait = Completer<void>();
  }

  Map<String, dynamic> settings = {..._settings};
  Completer<void>? wait;
  Map<String, Object>? verification = fakeGoogleFrame;
  Completer<void>? waitVerification;
  bool timeoutVerification = false;
  bool failDraft = false;
  bool rejectKey = false;
  final groqKeyWrites = <int>[];
  final gigachatKeyWrites = <int>[];
  bool fallback = false;
  String draft = _draft;
  List<String> alternatives = const [];
  bool cancelled = false;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancel,
  ) async {
    requests.add(options);
    ResponseBody json(Object body, [int status = 200]) =>
        ResponseBody.fromString(
          jsonEncode(body),
          status,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
    if (options.method == 'GET' && options.path == '/incidents/ai/providers') {
      return json(settings);
    }
    if (options.method == 'POST' && options.path == _verification) {
      if (timeoutVerification) {
        timeoutVerification = false;
        throw DioException(
          requestOptions: options,
          type: DioExceptionType.receiveTimeout,
        );
      }
      await waitVerification?.future;
      return verification == null ? json({}, 404) : json(verification!);
    }
    if (options.method == 'PUT' && options.path == '/incidents/ai/settings') {
      final changes = Map<String, dynamic>.of(
        options.data as Map<String, dynamic>,
      );
      if (changes.containsKey('gigachat_auth_key')) {
        final key = changes.remove('gigachat_auth_key') as String;
        gigachatKeyWrites.add(key.length);
        if (rejectKey) return json({'detail': 'Ошибка в поле $key'}, 422);
        settings['gigachat_key_configured'] = key.isNotEmpty;
      }
      if (changes.containsKey('groq_api_key')) {
        final key = changes.remove('groq_api_key') as String;
        groqKeyWrites.add(key.length);
        if (rejectKey) return json({'detail': 'Ошибка в поле $key'}, 422);
        settings['groq_key_configured'] = key.isNotEmpty;
      }
      settings.addAll(changes);
      return json(settings);
    }
    if (options.method != 'POST' ||
        options.path != '/incidents/21/ai-draft-reply') {
      return json({'detail': 'Неожиданный запрос'}, 400);
    }
    if (wait != null) {
      cancel?.then((_) => cancelled = true);
      await wait!.future;
    }
    if (failDraft) {
      return json({
        'code': 'AI_UNAVAILABLE',
        'detail': 'Сервис временно занят',
      }, 503);
    }
    final data = options.data as Map;
    final next = data['force_regenerate'] == true;
    final text = next ? _nextDraft : draft;
    final choice = data['provider'] ?? settings['default_provider'];
    final order = settings['fallback_order'] as List;
    final selected = choice == 'auto' ? order[fallback ? 1 : 0] : choice;
    return json({
      'draft_text': text,
      'draft_variants': alternatives.isEmpty ? [] : [text, ...alternatives],
      'provider_used': selected,
      'model_used': switch (selected) {
        'gemini_api' => settings['gemini_model'],
        'gigachat' => settings['gigachat_model'],
        'groq' => settings['groq_model'],
        _ => 'google.com AI',
      },
      'cached': !next,
      'fallback_from': choice == 'auto' && fallback ? order.first : null,
      'elapsed_ms': 150,
      'pii_masked_count': 1,
      'warnings': ['Проверьте срок выполнения'],
    });
  }

  @override
  void close({bool force = false}) {}
}

// Dio в веб-тесте завершает чтение ответа в очереди событий браузера.
// pumpAndSettle сам по себе прокручивает только тестовые часы, и индикатор
// загрузки остаётся активным. Даём браузеру выполнить события между кадрами.
Future<void> _settle(WidgetTester tester) async {
  if (kIsWeb) {
    for (var frame = 0; frame < 8; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      if (!tester.binding.hasScheduledFrame) break;
    }
  }
  await tester.pumpAndSettle();
}

Future<_Api> _open(
  WidgetTester tester, {
  _Api? server,
  Widget? page,
  PermissionSnapshot rights = _permission,
  String text = '',
  bool offline = false,
  double width = 390,
  ThemeData? theme,
}) async {
  SharedPreferences.setMockInitialValues({});
  final api = server ?? _Api();
  final dio = Dio(BaseOptions(baseUrl: 'https://example.invalid/api/v1'))
    ..httpClientAdapter = api;
  addTearDown(() => dio.close(force: true));
  tester.view.physicalSize = Size(width, 760);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        dioProvider.overrideWithValue(dio),
        isOfflineProvider.overrideWithValue(offline),
        permissionStateProvider.overrideWithBuild((_, _) => rights),
        currentOrganizationProvider.overrideWithBuild((_, _) => 7),
        currentUserIdProvider.overrideWithValue(1),
        unreadCountsProvider.overrideWith(_Unread.new),
        gisExecutorsProvider.overrideWith((_) async => <GisExecutor>[]),
        incidentChatProvider(
          21,
        ).overrideWithBuild((_, _) => Stream.value(<IncidentComment>[])),
        chatFreshnessProvider(21).overrideWith((_) async => null),
      ],
      child: MaterialApp(
        theme: theme,
        home:
            page ??
            Scaffold(
              body: SingleChildScrollView(
                child: GisAppealCard(
                  incident: IncidentResponse(
                    id: 21,
                    gisAppealGuid: 'test',
                    gisAnswerText: text,
                    gisAnswerAutoSend: true,
                    updatedAt: '2026-12-14T00:00:00Z',
                  ),
                ),
              ),
            ),
      ),
    ),
  );
  await _settle(tester);
  return api;
}

Future<void> _tap(
  WidgetTester tester,
  String label, {
  String? keySection,
}) async {
  await _settle(tester);
  final chip = find.widgetWithText(ChoiceChip, label);
  final target = keySection == null
      ? (chip.evaluate().isEmpty ? find.text(label) : chip)
      : find.descendant(
          of: _key('incident_ai_${keySection}_credentials'),
          matching: find.text(label),
        );
  await tester.ensureVisible(target);
  await _settle(tester);
  await tester.tap(target);
  await _settle(tester);
}

Finder _key(String key) => find.byKey(ValueKey(key));

Finder _sheetAction(String key) =>
    find.descendant(of: find.byType(BottomSheet), matching: _key(key));

String _text(WidgetTester tester) =>
    tester.widget<TextField>(find.byType(TextField).first).controller!.text;

bool _autoSend(WidgetTester tester) => tester
    .widget<SwitchListTile>(
      find.widgetWithText(
        SwitchListTile,
        'Отправить ответ заявителю автоматически',
      ),
    )
    .value;

Future<void> _insert(WidgetTester tester) async {
  await _tap(tester, _openLabel);
  await _tap(tester, 'Сформировать');
  await _tap(tester, 'Вставить');
}

Future<void> _startPending(WidgetTester tester, _Api api) async {
  await _tap(tester, _openLabel);
  await tester.ensureVisible(find.text('Сформировать'));
  await tester.tap(find.text('Сформировать'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
  expect(api.requests, hasLength(2));
  expect(find.byType(LinearProgressIndicator), findsOneWidget);
}

// Тот же размер и ревизия, другие байты JPEG за счёт сегмента комментария.
final _refreshedFrame = {
  ...fakeGoogleFrame,
  'image': base64Encode([
    0xff,
    0xd8,
    0xff,
    0xfe,
    0,
    3,
    65,
    ...base64Decode(fakeGoogleFrame['image'] as String).skip(2),
  ]),
};

void main() {
  testWidgets(
    'Перерисовка в одной ревизии сохраняет жест и не разрешает второе нажатие',
    (tester) async {
      final api = _Api.google();
      await _open(tester, server: api);
      await _startPending(tester, api);
      final image = _key('incident_ai_verification_image');
      final pixels = find.descendant(
        of: image,
        matching: find.byType(RawImage),
      );
      await tester.pump(const Duration(seconds: 1));
      await pumpVerificationUntil(tester, () => pixels.evaluate().isNotEmpty);
      final first = tester.widget<RawImage>(pixels).image!;
      final gesture = await tester.startGesture(tester.getCenter(image));
      api.verification = _refreshedFrame;
      await tester.pump(const Duration(milliseconds: 600));
      await pumpVerificationUntil(
        tester,
        () => tester.widget<RawImage>(pixels).image != first,
      );
      final second = tester.widget<RawImage>(pixels).image!;
      await gesture.up();
      await pumpVerificationUntil(tester, () => api.requests.length == 5);
      expect(api.requests.last.data, containsPair('action', 'tap'));
      expect(api.requests.last.data, containsPair('revision', 'da7a'));

      api.verification = fakeGoogleFrame;
      await tester.pump(const Duration(milliseconds: 120));
      await pumpVerificationUntil(
        tester,
        () => tester.widget<RawImage>(pixels).image != second,
      );
      expect(api.requests.last.data, containsPair('action', 'status'));
      await tester.tap(image);
      await tester.pump(const Duration(milliseconds: 200));
      expect(api.requests, hasLength(6));
      api.wait!.complete();
      await _settle(tester);
    },
  );

  testWidgets(
    'При обновлении JPEG во время опроса уходит ровно одно ожидающее нажатие',
    (tester) async {
      final api = _Api.google();
      await _open(tester, server: api);
      await _startPending(tester, api);
      final image = _key('incident_ai_verification_image');
      await tester.pump(const Duration(seconds: 1));
      await pumpVerificationUntil(
        tester,
        () => image.hitTestable().evaluate().isNotEmpty,
      );
      api.waitVerification = Completer<void>();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(image);
      await tester.tap(image);
      await tester.pump(const Duration(seconds: 1));
      expect(api.requests, hasLength(4));
      api.verification = _refreshedFrame;
      api.waitVerification!.complete();
      await pumpVerificationUntil(tester, () => api.requests.length == 5);
      expect(api.requests.last.data, {
        'request_id': api.requests[1].headers[_verificationHeader],
        'action': 'tap',
        'revision': 'da7a',
        'x': .5,
        'y': .5,
      });
      await tester.tap(image);
      await tester.pump(const Duration(milliseconds: 40));
      expect(api.requests, hasLength(5));
      api.wait!.complete();
      await _settle(tester);
    },
  );

  testWidgets(
    'Проверка Google обновляет картинку без пустого кадра и переноса нажатия',
    (tester) async {
      final api = _Api.google();
      await _open(tester, server: api);
      await _startPending(tester, api);
      final image = _key('incident_ai_verification_image');
      final pixels = find.descendant(
        of: image,
        matching: find.byType(RawImage),
      );
      await tester.pump(const Duration(seconds: 1));
      await pumpVerificationUntil(tester, () => pixels.evaluate().isNotEmpty);
      final first = tester.widget<RawImage>(pixels).image!;
      final start = tester.getSize(image);
      final gesture = await tester.startGesture(tester.getCenter(image));
      api.verification = {
        ...fakeGoogleFrame,
        'revision': 'a1',
        // Однопиксельная картинка отличается от первого тестового JPEG.
        'image':
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      };
      bool swapped() {
        expect(pixels, findsOneWidget);
        expect(tester.getSize(image), start);
        final current = tester.widget<RawImage>(pixels).image;
        expect(current, isNotNull);
        return current != first;
      }

      await tester.pump(const Duration(milliseconds: 600));
      if (!swapped()) await pumpVerificationUntil(tester, swapped);
      await gesture.up();
      await tester.pump();
      expect(api.requests, hasLength(4));
      await tester.tap(image);
      await pumpVerificationUntil(tester, () => api.requests.length == 5);
      expect((api.requests.last.data as Map)['revision'], 'a1');
      api.wait!.complete();
      await _settle(tester);
    },
  );

  testWidgets(
    'Google на 320 px принимает одно ручное нажатие на кадр и возвращает черновик',
    (tester) async {
      final api = _Api.google();
      await _open(tester, server: api, width: 320, text: _initialText);
      await _startPending(tester, api);
      final draft = api.requests.last;
      final id = draft.headers[_verificationHeader];
      expect(id, matches(RegExp(r'^[a-f0-9]{32}$')));
      expect(api.requests.first.headers, isNot(contains(_verificationHeader)));
      expect(draft.receiveTimeout, const Duration(seconds: 70));
      expect((draft.data as Map)['provider'], 'google_chromium');

      final image = _key('incident_ai_verification_image');
      await tester.pump(const Duration(seconds: 1));
      await pumpVerificationUntil(
        tester,
        () => image.hitTestable().evaluate().isNotEmpty,
      );
      expect(api.requests.last.path, _verification);
      expect(api.requests.last.data, {'request_id': id, 'action': 'status'});
      final pixels = find.descendant(
        of: image,
        matching: find.byType(RawImage),
      );
      final first = tester.widget<RawImage>(pixels).image!;
      final bounds = tester.getRect(image);
      expect(bounds.width, lessThan(304));
      expect(bounds.width / bounds.height, closeTo(4, .001));
      await tester.tapAt(
        bounds.topLeft + Offset(bounds.width / 4, bounds.height * .75),
      );
      await pumpVerificationUntil(tester, () => api.requests.length == 4);
      await tester.tap(image);
      await tester.pump(Duration.zero);
      expect(api.requests, hasLength(4));
      expect(api.requests.last.data, {
        'request_id': id,
        'action': 'tap',
        'revision': 'da7a',
        'x': .25,
        'y': .75,
      });
      for (final call in api.requests.skip(2)) {
        expect(call.path, _verification);
        expect(call.receiveTimeout, const Duration(seconds: 4));
        expect(call.headers['Cache-Control'], 'no-store');
        expect(call.extra[offlineNoStoreExtraKey], isTrue);
        expect(call.extra[offlineBypassExtraKey], isTrue);
        expect(call.extra[offlineSkipFallbackExtraKey], isTrue);
        expect(call.extra[retrySkipExtraKey], isTrue);
      }
      api.verification = {
        ...fakeGoogleFrame,
        'revision': 'abc0',
        'width': 400,
        'height': 580,
      };
      await tester.pump(const Duration(milliseconds: 600));
      await pumpVerificationUntil(tester, () {
        // Те же байты, но новая версия с другими размерами и новым нажатием.
        expect(tester.widget<RawImage>(pixels).image, same(first));
        return tester.getSize(image).height > 300;
      });
      await tester.tap(image);
      await pumpVerificationUntil(tester, () => api.requests.length == 6);
      expect((api.requests.last.data as Map)['revision'], 'abc0');
      api.verification = {'state': 'idle'};
      await tester.pump(const Duration(milliseconds: 600));
      await pumpVerificationUntil(
        tester,
        () => find.text('Проверка Google').evaluate().isEmpty,
      );
      expect(find.text('Вставить'), findsNothing);
      api.wait!.complete();
      await _settle(tester);
      expect(find.text(_draft), findsOneWidget);
      expect(_text(tester), _initialText);
      expect(_autoSend(tester), isTrue);
      final count = api.requests.length;
      await tester.pump(const Duration(seconds: 3));
      expect(api.requests, hasLength(count));
      await _tap(tester, 'Новый вариант');
      expect(api.requests.last.headers[_verificationHeader], isNot(id));
      expect(
        api.requests.last.headers[_verificationHeader],
        matches(RegExp(r'^[a-f0-9]{32}$')),
      );
    },
  );

  testWidgets('Отмена закрывает проверку Google и прерывает оба запроса', (
    tester,
  ) async {
    final api = _Api.google()
      ..settings['default_provider'] = 'auto'
      ..settings['fallback_order'] = ['groq', 'google_chromium']
      ..settings['allow_user_override'] = false;
    await _open(tester, server: api, text: _initialText);
    await _startPending(tester, api);
    final draft = api.requests.last;
    expect((draft.data as Map)['provider'], isNull);
    expect(draft.headers[_verificationHeader], isNotNull);
    await tester.pump(const Duration(seconds: 1));
    await pumpVerificationUntil(
      tester,
      () => find.text('Проверка Google').evaluate().isNotEmpty,
    );
    api.waitVerification = Completer<void>();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 2));
    expect(api.requests, hasLength(4));
    final status = api.requests.last;
    await tester.tap(find.text('Отмена'));
    await _settle(tester);
    expect(draft.cancelToken?.isCancelled, isTrue);
    expect(status.cancelToken?.isCancelled, isTrue);
    api.waitVerification!.complete();
    api.wait!.complete();
    await tester.pump(const Duration(seconds: 2));
    await _settle(tester);
    expect(api.requests, hasLength(4));
    expect(find.text('Проверка Google'), findsNothing);
    expect(_text(tester), _initialText);
  });

  testWidgets(
    'После таймаута повторяется только запрос статуса, нажатие не повторяется',
    (tester) async {
      final api = _Api.google()..timeoutVerification = true;
      await _open(tester, server: api);
      await _startPending(tester, api);
      await tester.pump(const Duration(seconds: 1));
      expect(api.requests, hasLength(3));
      expect(find.text('Проверка Google'), findsNothing);
      await tester.pump(const Duration(milliseconds: 1500));
      final image = _key('incident_ai_verification_image');
      await pumpVerificationUntil(
        tester,
        () => image.hitTestable().evaluate().isNotEmpty,
      );
      api.timeoutVerification = true;
      await tester.tap(image);
      await pumpVerificationUntil(
        tester,
        () => find.text('Проверка Google').evaluate().isEmpty,
      );
      await tester.pump(const Duration(seconds: 4));
      expect(api.requests.skip(2).map((r) => (r.data as Map)['action']), [
        'status',
        'status',
        'tap',
      ]);
      api.wait!.complete();
      await _settle(tester);
      expect(find.text(_draft), findsOneWidget);
    },
  );

  testWidgets(
    'Новый кадр отменяет ожидающее нажатие, завершение генерации закрывает проверку',
    (tester) async {
      final api = _Api.google();
      await _open(tester, server: api);
      await _startPending(tester, api);
      final image = _key('incident_ai_verification_image');
      await tester.pump(const Duration(seconds: 1));
      await pumpVerificationUntil(
        tester,
        () => image.hitTestable().evaluate().isNotEmpty,
      );
      api.waitVerification = Completer<void>();
      await tester.pump(const Duration(milliseconds: 600));
      expect(api.requests, hasLength(4));
      await tester.tap(image);
      await tester.pump(const Duration(seconds: 1));
      expect(api.requests, hasLength(4));
      api.verification = {...fakeGoogleFrame, 'revision': 'a1', 'height': 400};
      api.waitVerification!.complete();
      await pumpVerificationUntil(
        tester,
        () => image.evaluate().isNotEmpty && tester.getSize(image).height > 300,
      );
      expect(api.requests, hasLength(4));
      api.wait!.complete();
      await _settle(tester);
      expect(find.text('Проверка Google'), findsNothing);
      expect(find.text(_draft), findsOneWidget);
      expect(api.requests.last.cancelToken?.isCancelled, isTrue);
    },
  );

  testWidgets(
    'Авто не запрашивает проверку, если Google идёт третьим или дальше',
    (tester) async {
      final api = _Api.google()..settings['default_provider'] = 'auto';
      await _open(tester, server: api);
      await _startPending(tester, api);
      await tester.pump(const Duration(seconds: 3));
      expect(api.requests, hasLength(2));
      expect(api.requests.last.headers, isNot(contains(_verificationHeader)));
      api.wait!.complete();
      await _settle(tester);
      expect(find.text(_draft), findsOneWidget);
    },
  );

  testWidgets(
    'Старый сервер без проверки не прерывает генерацию и не получает повторных запросов',
    (tester) async {
      final api = _Api.google()..verification = null;
      await _open(tester, server: api);
      await _startPending(tester, api);
      await tester.pump(const Duration(seconds: 1));
      await pumpVerificationUntil(
        tester,
        () => api.requests.last.cancelToken?.isCancelled == true,
      );
      await tester.pump(const Duration(seconds: 4));
      expect(api.requests, hasLength(3));
      api.wait!.complete();
      await _settle(tester);
      expect(find.text(_draft), findsOneWidget);
      expect(find.text('Проверка Google'), findsNothing);
    },
  );

  testWidgets(
    'Шит 320 px, доступность, выбор, новый вариант и подстановка в ГИС без сохранения',
    (tester) async {
      final api = await _open(tester, width: 320);
      expect(api.requests, isEmpty);
      expect(_autoSend(tester), isTrue);
      await _tap(tester, _openLabel);
      expect(api.requests.single.path, '/incidents/ai/providers');
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, _officialTone))
            .selected,
        isTrue,
      );
      expect(find.textContaining(_directorHint), findsOneWidget);
      expect(find.textContaining('Проверьте черновик'), findsOneWidget);
      expect(
        tester.widget<ChoiceChip>(_key('incident_ai_engine_auto')).selected,
        isTrue,
      );
      expect(
        tester
            .widgetList<IncidentAiDot>(find.byType(IncidentAiDot))
            .map((e) => e.available),
        [true, true, true, true, false],
      );
      await _tap(tester, 'Браузер Google');
      expect(find.text(_unavailable), findsOneWidget);
      expect(
        tester.widget<ChoiceChip>(_key('incident_ai_engine_auto')).selected,
        isTrue,
      );
      await _tap(tester, 'Gemini 3.8');
      await _tap(tester, 'GigaChat');
      await _tap(tester, 'Кратко жильцу');
      expect(find.textContaining(_directorHint), findsNothing);
      await tester.enterText(
        _key('incident_ai_instruction'),
        ' Уточнить сроки ',
      );
      await _tap(tester, 'Сформировать');
      expect(api.requests.last.data, {
        'provider': 'gigachat',
        'model': null,
        'tone': 'short_resident',
        'extra_instruction': 'Уточнить сроки',
        'source_text': null,
        'force_regenerate': false,
      });
      expect(find.text(_draft), findsOneWidget);
      expect(find.textContaining('резервный сервис'), findsNothing);
      expect(
        find.textContaining('GigaChat (Сбер) · GigaChat-2'),
        findsOneWidget,
      );
      expect(find.text('Проверьте срок выполнения'), findsOneWidget);
      expect(_text(tester), isEmpty);
      expect(_autoSend(tester), isTrue);
      await _tap(tester, 'Новый вариант');
      expect((api.requests.last.data as Map)['force_regenerate'], isTrue);
      expect(find.text(_nextDraft), findsOneWidget);
      await _tap(tester, 'Вставить');
      expect(_text(tester), _nextDraft);
      expect(_autoSend(tester), isFalse);
      expect(
        find.textContaining('Черновик от GigaChat (Сбер) готов'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Сохранить ответ'),
            )
            .onPressed,
        isNotNull,
      );
      expect(api.requests.map((r) => r.method), ['GET', 'POST', 'POST']);
      for (final request in api.requests) {
        expect(request.receiveTimeout, const Duration(seconds: 70));
        expect(request.headers['Cache-Control'], 'no-store');
        expect(request.extra[offlineNoStoreExtraKey], isTrue);
        expect(request.extra[offlineBypassExtraKey], isTrue);
        expect(request.extra[offlineSkipFallbackExtraKey], isTrue);
        expect(request.extra[retrySkipExtraKey], isTrue);
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'На 320 px можно стереть ответ, скопировать всю правку и закрыть без вставки',
    (tester) async {
      final api = await _open(tester, width: 320, text: _initialText);
      await _tap(tester, _openLabel);
      await _tap(tester, 'Сформировать');
      final editor = _key('incident_ai_reply_text');
      final insert = find.widgetWithText(FilledButton, 'Вставить');
      final controller = tester.widget<TextField>(editor).controller!;
      expect(controller.text, _draft);
      expect(tester.testTextInput.isVisible, isFalse);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await tester.enterText(editor, ' \n ');
      await _settle(tester);
      expect(tester.widget<FilledButton>(insert).onPressed, isNull);
      final text = 'Здравствуйте!\n\n${'$_draft\n' * 40}Хорошего дня!';
      await tester.enterText(editor, text);
      controller.selection = const TextSelection(
        baseOffset: 0,
        extentOffset: 5,
      );
      await _settle(tester);
      expect(tester.widget<FilledButton>(insert).onPressed, isNotNull);
      String? copied;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = call.arguments['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final copy = _sheetAction('incident_text_copy');
      await tester.ensureVisible(copy);
      await _settle(tester);
      await tester.tap(copy);
      await _settle(tester);
      expect(copied, text);
      expect(_text(tester), _initialText);
      await _tap(tester, 'Отмена');
      expect(_text(tester), _initialText);
      expect(_autoSend(tester), isTrue);
      expect(api.requests, hasLength(2));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Правка в развёрнутом редакторе остаётся в черновике до вставки',
    (tester) async {
      final api = await _open(tester, width: 1280);
      await _tap(tester, _openLabel);
      await _tap(tester, 'Сформировать');
      final editor = _key('incident_ai_reply_text');
      await tester.enterText(editor, 'Здравствуйте!\n\n$_draft');
      final expand = _sheetAction('incident_text_expand');
      await tester.ensureVisible(expand);
      await _settle(tester);
      await tester.tap(expand);
      await _settle(tester);
      final expanded = _key('incident_text_expanded_field');
      expect(
        tester.widget<TextField>(expanded).controller!.text,
        'Здравствуйте!\n\n$_draft',
      );
      const edited = 'Здравствуйте!\n\nПроверим сведения.';
      await tester.enterText(expanded, edited);
      await _tap(tester, 'Готово');
      expect(tester.widget<TextField>(editor).controller!.text, edited);
      expect(_text(tester), isEmpty);
      expect(_autoSend(tester), isTrue);
      await _tap(tester, 'Вставить');
      expect(_text(tester), edited);
      expect(_autoSend(tester), isFalse);
      final reopen = _key('incident_composer_expand');
      await tester.ensureVisible(reopen);
      await _settle(tester);
      await tester.tap(reopen);
      await _settle(tester);
      expect(tester.widget<TextField>(expanded).controller!.text, edited);
      expect(find.text('Выделить всё'), findsOneWidget);
      const finalText = 'Здравствуйте! Проверим сведения и сообщим результат.';
      await tester.enterText(expanded, finalText);
      await _tap(tester, 'Готово');
      expect(_text(tester), finalText);
      expect(_autoSend(tester), isFalse);
      expect(api.requests, hasLength(2));
    },
  );

  testWidgets(
    'ГИС на 320 px требует явный выбор, сбрасывает его и вставляет только выбранный ответ',
    (tester) async {
      const second = 'Здравствуйте!\n\nУточните, пожалуйста, адрес дома.';
      final api = _Api()..alternatives = [second];
      await _open(
        tester,
        server: api,
        text: _initialText,
        width: 320,
        theme: ThemeData.dark(),
      );
      await _tap(tester, _openLabel);
      await _tap(tester, 'Сформировать');
      final insert = find.widgetWithText(FilledButton, 'Вставить');
      expect(find.text('Выберите вариант ответа'), findsOneWidget);
      expect(find.text('Вариант 1'), findsOneWidget);
      expect(find.text('Вариант 2'), findsOneWidget);
      expect(find.text(_draft), findsOneWidget);
      expect(find.text(second), findsOneWidget);
      expect(tester.widget<FilledButton>(insert).onPressed, isNull);
      final editor = _key('incident_ai_reply_text');
      expect(editor, findsNothing);
      await _tap(tester, second);
      expect(tester.widget<FilledButton>(insert).onPressed, isNotNull);
      await tester.enterText(editor, 'Старая правка');
      expect(_text(tester), _initialText);
      await _tap(tester, 'Новый вариант');
      expect(editor, findsNothing);
      expect(find.text('Старая правка'), findsNothing);
      expect(find.text(_draft), findsNothing);
      expect(find.text(_nextDraft), findsOneWidget);
      expect(tester.widget<FilledButton>(insert).onPressed, isNull);
      await _tap(tester, 'Вариант 1');
      await tester.enterText(editor, 'Первая правка');
      await _tap(tester, second);
      expect(tester.widget<TextField>(editor).controller!.text, second);
      const edited = 'Уточните, пожалуйста, адрес дома.';
      await tester.enterText(editor, edited);
      const selected = TextSelection(baseOffset: 10, extentOffset: 20);
      tester.widget<TextField>(editor).controller!.selection = selected;
      await _tap(tester, 'Вариант 1');
      expect(
        tester.widget<TextField>(editor).controller!.text,
        'Первая правка',
      );
      await tester.enterText(editor, '');
      await _settle(tester);
      expect(tester.widget<FilledButton>(insert).onPressed, isNull);
      await _tap(tester, 'Вариант 2');
      expect(tester.widget<TextField>(editor).controller!.text, edited);
      expect(tester.widget<TextField>(editor).controller!.selection, selected);
      expect(_sheetAction('incident_text_copy'), findsOneWidget);
      await _tap(tester, 'Вставить');
      expect(_text(tester), _initialText);
      await _tap(tester, 'Заменить');
      expect(_text(tester), edited);
      expect(_autoSend(tester), isFalse);
      expect(api.requests.map((r) => r.method), ['GET', 'POST', 'POST']);
      expect(tester.takeException(), isNull);
    },
  );

  for (final (label, expected) in [
    ('Отмена', _initialText),
    ('Заменить', _draft),
    ('Добавить ниже', '$_initialText\n\n$_draft'),
  ]) {
    testWidgets('Заполненный ответ ГИС — $label', (tester) async {
      final api = await _open(tester, text: _initialText);
      await _insert(tester);
      expect(_text(tester), _initialText);
      await _tap(tester, label);
      expect(_text(tester), expected);
      expect(_autoSend(tester), label == 'Отмена');
      expect(api.requests, hasLength(2));
      expect(jsonEncode(api.requests.last.data), isNot(contains(_initialText)));
    });
  }

  testWidgets(
    'Сотрудник без права редактировать ГИС может получить черновик комментария, но чат сам не отправляется',
    (tester) async {
      final api = await _open(
        tester,
        rights: _permission.copyWith(
          permissions: {
            ..._permission.permissions,
            PermissionKey.incidentUpdate: false,
          },
        ),
        page: const Scaffold(
          body: SingleChildScrollView(child: IncidentChatCard(incidentId: 21)),
        ),
      );
      await _insert(tester);
      expect(_text(tester), _draft);
      expect(
        find.text(
          'Черновик готов (Gemini 3.8 API) — проверьте и нажмите „Отправить“',
        ),
        findsOneWidget,
      );
      expect(api.requests.map((r) => r.path), [
        '/incidents/ai/providers',
        '/incidents/21/ai-draft-reply',
      ]);
    },
  );

  testWidgets('Нет права отвечать ГИС — нет кнопки и запросов', (tester) async {
    final api = await _open(
      tester,
      rights: _permission.copyWith(
        permissions: {
          ..._permission.permissions,
          PermissionKey.incidentUpdate: false,
        },
      ),
    );
    expect(find.text(_openLabel), findsNothing);
    expect(api.requests, isEmpty);
  });

  testWidgets(
    'Полноэкранный чат, браузер Google и ручная правка без отправки',
    (tester) async {
      final api = _Api();
      api.settings['providers'] = [
        ...(_settings['providers'] as List).take(3),
        {
          'id': 'google_chromium',
          'label': 'Браузер Google',
          'available': true,
          'model': 'google.com AI',
        },
      ];
      await _open(
        tester,
        server: api,
        width: 320,
        page: const IncidentChatScreen(incidentId: 21),
      );
      await _tap(tester, _openLabel);
      await _tap(tester, 'Браузер Google');
      expect(
        tester
            .widget<ChoiceChip>(_key('incident_ai_engine_google_chromium'))
            .selected,
        isTrue,
      );
      await _tap(tester, 'Сформировать');
      expect((api.requests.last.data as Map)['provider'], 'google_chromium');
      await tester.enterText(
        _key('incident_ai_reply_text'),
        'Проверим сведения.',
      );
      await _tap(tester, 'Вставить');
      expect(_text(tester), 'Проверим сведения.');
      expect(
        find.textContaining('Черновик готов (Браузер Google)'),
        findsOneWidget,
      );
      await tester.enterText(find.byType(TextField), _initialText);
      await _settle(tester);
      expect(_text(tester), _initialText);
      expect(api.requests.map((r) => r.path), [
        '/incidents/ai/providers',
        '/incidents/21/ai-draft-reply',
      ]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Groq на 320 px показывает модель и прокси, черновик остаётся на проверку',
    (tester) async {
      final api = await _open(tester, width: 320);
      await _tap(tester, _openLabel);
      await _tap(tester, 'Groq');
      expect(find.text('openai/gpt-oss-120b'), findsOneWidget);
      expect(find.textContaining('прокси WhatsApp'), findsOneWidget);
      await _tap(tester, 'Сформировать');
      expect(api.requests.last.path, '/incidents/21/ai-draft-reply');
      expect((api.requests.last.data as Map)['provider'], 'groq');
      expect((api.requests.last.data as Map)['model'], isNull);
      expect(find.textContaining('Groq · openai/gpt-oss-120b'), findsOneWidget);
      expect(_text(tester), isEmpty);
      await _tap(tester, 'Вставить');
      expect(_text(tester), _draft);
      expect(_autoSend(tester), isFalse);
      expect(api.requests.map((r) => r.method), ['GET', 'POST']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('В режиме «Авто» Groq доступен как резервный сервис', (
    tester,
  ) async {
    final api = _Api()
      ..fallback = true
      ..settings['fallback_order'] = ['gigachat', 'groq']
      ..settings['groq_model'] = 'qwen/qwen3.8-27b';
    await _open(tester, server: api);
    await _tap(tester, _openLabel);
    expect(find.text('Сначала GigaChat, при сбое — Groq'), findsOneWidget);
    expect(find.textContaining('прокси WhatsApp'), findsOneWidget);
    await _tap(tester, 'Сформировать');
    expect((api.requests.last.data as Map)['provider'], 'auto');
    expect(find.textContaining('Groq · qwen/qwen3.8-27b'), findsOneWidget);
    expect(find.textContaining('резервный сервис'), findsOneWidget);
  });

  testWidgets(
    'Groq недоступен — показываем причину сервера и блокируем генерацию',
    (tester) async {
      const reason = 'Для Groq нужен прокси WhatsApp организации.';
      final api = _Api()
        ..settings['default_provider'] = 'groq'
        ..settings['providers'] = [
          ...(_settings['providers'] as List).where((p) => p['id'] != 'groq'),
          {'id': 'groq', 'label': 'Groq', 'available': false, 'reason': reason},
        ];
      await _open(tester, server: api);
      await _tap(tester, _openLabel);
      expect(find.text(reason), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Сформировать'),
            )
            .onPressed,
        isNull,
      );
      expect(api.requests.single.method, 'GET');
    },
  );

  testWidgets(
    'Авто показывает фактический резервный сервис и сохраняет черновик при повторном нажатии на чип',
    (tester) async {
      final api = _Api()
        ..fallback = true
        ..settings.remove('default_tone');
      await _open(tester, server: api);
      await _tap(tester, _openLabel);
      expect(
        find.text('Сначала Gemini 3.8, при сбое — GigaChat'),
        findsOneWidget,
      );
      await _tap(tester, 'Сформировать');
      expect((api.requests.last.data as Map)['provider'], 'auto');
      expect((api.requests.last.data as Map)['tone'], 'official');
      expect(find.textContaining('резервный сервис'), findsOneWidget);
      await _tap(tester, 'Авто');
      await _tap(tester, _officialTone);
      expect(find.text(_draft), findsOneWidget);
      await _tap(tester, 'Вставить');
      expect(
        find.textContaining('Черновик от GigaChat (Сбер) готов'),
        findsOneWidget,
      );
      expect(api.requests, hasLength(2));
      expect(_autoSend(tester), isFalse);
    },
  );

  testWidgets(
    'Другая модель Gemini и длинный черновик. Сначала видны предупреждения',
    (tester) async {
      const model = 'gemini-3.5-flash-lite';
      final api = _Api()
        ..draft = '$_draft\n' * 70
        ..settings['gemini_model'] = model;
      api.settings['providers'] = [
        {
          'id': 'gemini_api',
          'label': 'Gemini API ($model)',
          'available': true,
          'model': model,
        },
        ...(_settings['providers'] as List).skip(1),
      ];
      await _open(tester, server: api, width: 320);
      await _tap(tester, _openLabel);
      expect(find.text('Gemini 3.8'), findsNothing);
      await _tap(tester, 'Gemini');
      expect(find.text(model), findsOneWidget);
      await _tap(tester, 'Сформировать');
      expect((api.requests.last.data as Map)['provider'], 'gemini_api');
      expect(
        find.textContaining('Gemini API ($model) · из кэша'),
        findsOneWidget,
      );
      expect(
        find.text('Проверьте срок выполнения').hitTestable(),
        findsOneWidget,
      );
      await _tap(tester, 'Новый вариант');
      expect((api.requests.last.data as Map)['force_regenerate'], isTrue);
      expect(find.text(_nextDraft), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Без сети нет обращения к ИИ и нет отложенных запросов', (
    tester,
  ) async {
    final api = await _open(tester, offline: true);
    await _tap(tester, _openLabel);
    expect(find.textContaining('подключитесь к серверу'), findsOneWidget);
    expect(api.requests, isEmpty);
  });

  testWidgets(
    'Если администратор запретил выбор сервиса, отправляем null и его стиль',
    (tester) async {
      final api = _Api()
        ..settings.addAll({
          'default_provider': 'gemini_api',
          'allow_user_override': false,
          'default_tone': 'short_resident',
          'mask_pii': false,
        });
      await _open(tester, server: api);
      await _tap(tester, _openLabel);
      expect(
        find.textContaining('Маскировка персональных данных отключена'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<ChoiceChip>(_key('incident_ai_engine_gigachat'))
            .onSelected,
        isNull,
      );
      await _tap(tester, 'Сформировать');
      final body = api.requests.last.data as Map;
      expect(body['provider'], isNull);
      expect(body['tone'], 'short_resident');
      expect(_text(tester), isEmpty);
    },
  );

  testWidgets('Отмена прерывает запрос и не меняет локальный текст', (
    tester,
  ) async {
    final api = _Api()..wait = Completer<void>();
    await _open(tester, server: api, text: _initialText);
    await _startPending(tester, api);
    await tester.tap(find.text('Отмена'));
    await _settle(tester);
    expect(api.requests.last.cancelToken?.isCancelled, isTrue);
    expect(api.cancelled, isTrue);
    api.wait!.complete();
    await _settle(tester);
    expect(_text(tester), _initialText);
    expect(_autoSend(tester), isTrue);
  });

  testWidgets('Ошибка API не удаляет текст и допускает повторную попытку', (
    tester,
  ) async {
    final api = _Api()..failDraft = true;
    await _open(tester, server: api, text: _initialText);
    await _tap(tester, _openLabel);
    await _tap(tester, 'Сформировать');
    expect(find.text('Сервис временно занят'), findsOneWidget);
    expect(_text(tester), _initialText);
    api.failDraft = false;
    await _tap(tester, 'Сформировать');
    expect(find.text(_draft), findsOneWidget);
    await tester.enterText(_key('incident_ai_reply_text'), 'Правка сотрудника');
    api.failDraft = true;
    await _tap(tester, 'Новый вариант');
    expect(find.text('Сервис временно занят'), findsOneWidget);
    expect(find.text('Правка сотрудника'), findsOneWidget);
    expect(_text(tester), _initialText);
  });

  testWidgets('Настройки недоступны сотруднику даже при прямом открытии', (
    tester,
  ) async {
    final api = await _open(tester, page: const IncidentAiSettingsScreen());
    expect(find.text('Сохранить настройки'), findsNothing);
    expect(api.requests, isEmpty);
  });

  testWidgets('Настройки учитывают серверный can_configure', (tester) async {
    final api = _Api()
      ..settings['gigachat_key_configured'] = true
      ..settings['can_configure'] = false;
    await _open(
      tester,
      server: api,
      rights: _permission.copyWith(isAdmin: true),
      page: const IncidentAiSettingsScreen(),
    );
    expect(find.text('Сохранить настройки'), findsNothing);
    expect(find.text('Ключ API Groq'), findsNothing);
    expect(find.text('Ключ API GigaChat'), findsNothing);
    expect(api.requests.single.method, 'GET');
  });

  testWidgets('Старому серверу нельзя отправить ключ GigaChat', (tester) async {
    final api = await _open(
      tester,
      rights: _permission.copyWith(isAdmin: true),
      page: const IncidentAiSettingsScreen(),
    );
    expect(find.textContaining('обновите сервер Teplo4'), findsOneWidget);
    expect(_key('incident_ai_gigachat_credentials'), findsNothing);
    await _tap(tester, 'Сохранить настройки');
    expect(api.gigachatKeyWrites, isEmpty);
    expect(api.requests.last.data, isNot(contains('gigachat_key_configured')));
    expect(find.text('Настройки ИИ сохранены'), findsOneWidget);
  });

  testWidgets(
    'Ввод и замена ключа GigaChat на 320 px, без повторной отправки',
    (tester) async {
      final api = _Api()..settings['gigachat_key_configured'] = false;
      await _open(
        tester,
        server: api,
        width: 320,
        rights: _permission.copyWith(isAdmin: true),
        page: const IncidentAiSettingsScreen(),
      );
      await _tap(tester, 'Добавить ключ', keySection: 'gigachat');
      final field = _key('incident_ai_gigachat_auth_key');
      final input = tester.widget<TextField>(
        find.descendant(of: field, matching: find.byType(TextField)),
      );
      expect(input.obscureText, isTrue);
      expect(input.autocorrect, isFalse);
      expect(input.enableSuggestions, isFalse);
      expect(input.enableIMEPersonalizedLearning, isFalse);
      expect(input.autofillHints, isNull);
      String encoded(String pair) => base64Encode(utf8.encode(pair));
      for (final invalid in [
        '',
        'Basic ',
        'a' * 17,
        encoded('no delimiter here'),
        encoded('nodelimiterhere'),
        encoded(':empty-client'),
        encoded('empty-secret:'),
        encoded('demo:has spaces'),
        encoded('demo:проверка'),
        encoded('demo:${'x' * 380}'),
        'gsk_${'z' * 32}',
      ]) {
        await tester.enterText(field, invalid);
        await _tap(tester, 'Сохранить настройки');
        expect(find.textContaining('Введите ключ авторизации'), findsOneWidget);
        expect(api.requests, hasLength(1));
      }
      final first = encoded('demo:temporary');
      await tester.enterText(field, '  bAsIc  ${first.replaceAll('=', '')}  ');
      await _tap(tester, 'Сохранить настройки');
      expect(input.controller!.text, isEmpty);
      expect(field, findsNothing);
      expect(api.gigachatKeyWrites, [first.length]);
      expect(api.groqKeyWrites, isEmpty);
      final request = api.requests.last;
      expect(request.method, 'PUT');
      expect(request.path, '/incidents/ai/settings');
      expect(request.headers['Cache-Control'], 'no-store');
      expect(request.headers.containsKey('Idempotency-Key'), isFalse);
      expect(request.extra[offlineBypassExtraKey], isTrue);
      expect(request.extra[offlineNoStoreExtraKey], isTrue);
      expect(request.extra[offlineSkipFallbackExtraKey], isTrue);
      expect(request.extra[retrySkipExtraKey], isTrue);
      expect(request.data, isNot(contains('gigachat_auth_key')));
      expect(request.data, isNot(contains('gigachat_key_configured')));
      await _tap(tester, 'Заменить ключ', keySection: 'gigachat');
      expect(tester.widget<TextFormField>(field).controller!.text, isEmpty);
      final next = encoded('demo:longer:secret');
      await tester.enterText(field, next);
      await _tap(tester, 'Сохранить настройки');
      await _tap(tester, 'Кратко жильцу');
      await _tap(tester, 'Сохранить настройки');
      expect(api.gigachatKeyWrites, [first.length, next.length]);
      expect(api.settings['gigachat_key_configured'], isTrue);
      expect(api.groqKeyWrites, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Удаление GigaChat и замена Groq независимы в одном запросе', (
    tester,
  ) async {
    final api = _Api()..settings['gigachat_key_configured'] = true;
    await _open(
      tester,
      server: api,
      rights: _permission.copyWith(isAdmin: true),
      page: const IncidentAiSettingsScreen(),
    );
    await _tap(tester, 'Заменить ключ', keySection: 'groq');
    await tester.enterText(_key('incident_ai_groq_api_key'), 'gsk_${'a' * 32}');
    await _tap(tester, 'Удалить ключ', keySection: 'gigachat');
    expect(find.text('Удалить ключ GigaChat?'), findsOneWidget);
    await _tap(tester, 'Отмена');
    expect(find.text('Отменить удаление'), findsNothing);
    await _tap(tester, 'Удалить ключ', keySection: 'gigachat');
    await _tap(tester, 'Удалить');
    await _tap(tester, 'Отменить удаление');
    await _tap(tester, 'Удалить ключ', keySection: 'gigachat');
    await _tap(tester, 'Удалить');
    expect(api.gigachatKeyWrites, isEmpty);
    expect(api.groqKeyWrites, isEmpty);
    await _tap(tester, 'Сохранить настройки');
    expect(api.gigachatKeyWrites, [0]);
    expect(api.groqKeyWrites, [36]);
    expect(api.requests.map((r) => r.method), ['GET', 'PUT']);
    expect(api.settings['gigachat_key_configured'], isFalse);
    expect(api.settings['groq_key_configured'], isTrue);
    expect(api.requests.last.data, isNot(contains('gigachat_auth_key')));
    expect(api.requests.last.data, isNot(contains('groq_api_key')));
  });

  testWidgets('Ошибка сохранения GigaChat скрывает ключ и очищает поле', (
    tester,
  ) async {
    final api = _Api()
      ..settings['gigachat_key_configured'] = false
      ..rejectKey = true;
    await _open(
      tester,
      server: api,
      rights: _permission.copyWith(isAdmin: true),
      page: const IncidentAiSettingsScreen(),
    );
    await _tap(tester, 'Добавить ключ', keySection: 'gigachat');
    final field = _key('incident_ai_gigachat_auth_key');
    final controller = tester.widget<TextFormField>(field).controller!;
    final value = base64Encode(utf8.encode('demo:temporary'));
    await tester.enterText(field, value);
    await _tap(tester, 'Сохранить настройки');
    expect(api.gigachatKeyWrites, [value.length]);
    expect(controller.text, isEmpty);
    expect(find.textContaining(value), findsNothing);
    expect(api.requests.last.data, isNot(contains('gigachat_auth_key')));
    expect(find.textContaining('Сервис ИИ недоступен'), findsOneWidget);
  });

  testWidgets(
    'Ключ Groq вводится скрыто, проверяется и меняется только по запросу администратора',
    (tester) async {
      final api = _Api()..settings['groq_key_configured'] = false;
      await _open(
        tester,
        server: api,
        width: 320,
        rights: _permission.copyWith(isAdmin: true),
        page: const IncidentAiSettingsScreen(),
      );
      expect(find.textContaining('ключ не задан'), findsOneWidget);
      expect(find.text('Удалить ключ'), findsNothing);
      await _tap(tester, 'Добавить ключ');
      final field = _key('incident_ai_groq_api_key');
      final input = tester.widget<TextField>(
        find.descendant(of: field, matching: find.byType(TextField)),
      );
      expect(input.obscureText, isTrue);
      expect(input.autocorrect, isFalse);
      expect(input.enableSuggestions, isFalse);
      expect(input.enableIMEPersonalizedLearning, isFalse);
      expect(input.autofillHints, isNull);
      for (final invalid in [
        '',
        'gsk_${'a' * 31}',
        'gsk_${'a' * 151}',
        'gsk_${'a' * 32}/',
        'bad_${'a' * 32}',
      ]) {
        await tester.enterText(field, invalid);
        await _tap(tester, 'Сохранить настройки');
        expect(find.textContaining('Введите ключ Groq'), findsOneWidget);
        expect(api.requests, hasLength(1));
      }
      await tester.enterText(field, ' gsk_${'a' * 32} ');
      await _tap(tester, 'Сохранить настройки');
      expect(input.controller!.text, isEmpty);
      expect(field, findsNothing);
      expect(api.groqKeyWrites, [36]);
      expect(find.textContaining('ключ настроен'), findsOneWidget);
      final request = api.requests.last;
      expect(request.path, '/incidents/ai/settings');
      expect(request.method, 'PUT');
      expect(request.headers['Cache-Control'], 'no-store');
      expect(request.headers.containsKey('Idempotency-Key'), isFalse);
      expect(request.extra[offlineBypassExtraKey], isTrue);
      expect(request.extra[offlineNoStoreExtraKey], isTrue);
      expect(request.extra[offlineSkipFallbackExtraKey], isTrue);
      expect(request.extra[retrySkipExtraKey], isTrue);
      expect(request.data, isNot(contains('groq_api_key')));
      expect(request.data, isNot(contains('groq_key_configured')));
      await _tap(tester, 'Заменить ключ');
      expect(tester.widget<TextFormField>(field).controller!.text, isEmpty);
      await tester.enterText(field, 'gsk_${'Ab3_-' * 30}');
      await _tap(tester, 'Сохранить настройки');
      expect(api.groqKeyWrites, [36, 154]);
      await _tap(tester, 'Кратко жильцу');
      await _tap(tester, 'Сохранить настройки');
      expect(api.groqKeyWrites, [36, 154]);
      expect(api.settings['groq_key_configured'], isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Удаление ключа Groq требует подтверждения и сохранения', (
    tester,
  ) async {
    final api = await _open(
      tester,
      rights: _permission.copyWith(isAdmin: true),
      page: const IncidentAiSettingsScreen(),
    );
    await _tap(tester, 'Удалить ключ');
    await _tap(tester, 'Отмена');
    expect(find.text('Отменить удаление'), findsNothing);
    await _tap(tester, 'Удалить ключ');
    await _tap(tester, 'Удалить');
    await _tap(tester, 'Отменить удаление');
    await _tap(tester, 'Сохранить настройки');
    expect(api.groqKeyWrites, isEmpty);
    await _tap(tester, 'Удалить ключ');
    await _tap(tester, 'Удалить');
    expect(api.groqKeyWrites, isEmpty);
    await _tap(tester, 'Сохранить настройки');
    expect(api.groqKeyWrites, [0]);
    expect(find.textContaining('ключ не задан'), findsOneWidget);
    expect(find.text('Удалить ключ'), findsNothing);
    expect(find.text('Добавить ключ'), findsOneWidget);
  });

  testWidgets('Ошибка сервера не раскрывает введённый ключ Groq', (
    tester,
  ) async {
    final api = _Api()..rejectKey = true;
    await _open(
      tester,
      server: api,
      rights: _permission.copyWith(isAdmin: true),
      page: const IncidentAiSettingsScreen(),
    );
    await _tap(tester, 'Заменить ключ');
    final field = _key('incident_ai_groq_api_key');
    final controller = tester.widget<TextFormField>(field).controller!;
    final value = 'gsk_${'a' * 32}';
    await tester.enterText(field, value);
    await _tap(tester, 'Сохранить настройки');
    expect(api.groqKeyWrites, [36]);
    expect(controller.text, isEmpty);
    expect(find.textContaining(value), findsNothing);
    expect(api.requests.last.data, isNot(contains('groq_api_key')));
    expect(find.textContaining('Сервис ИИ недоступен'), findsOneWidget);
  });

  testWidgets('Смена организации очищает несохранённые ключи Groq и GigaChat', (
    tester,
  ) async {
    final api = _Api()..settings['gigachat_key_configured'] = false;
    await _open(
      tester,
      server: api,
      rights: _permission.copyWith(isAdmin: true),
      page: const IncidentAiSettingsScreen(),
    );
    await _tap(tester, 'Добавить ключ', keySection: 'gigachat');
    final gigaField = _key('incident_ai_gigachat_auth_key');
    final gigaInput = tester.widget<TextFormField>(gigaField).controller!;
    await tester.enterText(
      gigaField,
      base64Encode(utf8.encode('demo:temporary')),
    );
    await _tap(tester, 'Заменить ключ');
    final field = _key('incident_ai_groq_api_key');
    final controller = tester.widget<TextFormField>(field).controller!;
    await tester.enterText(field, 'gsk_${'a' * 32}');
    final scope = ProviderScope.containerOf(
      tester.element(find.byType(IncidentAiSettingsScreen)),
      listen: false,
    );
    scope.read(currentOrganizationProvider.notifier).set(8);
    await _settle(tester);
    expect(gigaInput.text, isEmpty);
    expect(gigaField, findsNothing);
    expect(controller.text, isEmpty);
    expect(field, findsNothing);
    expect(find.text('Сохранить настройки'), findsNothing);
    expect(find.textContaining('Доступ изменился'), findsOneWidget);
    expect(api.requests.single.method, 'GET');
  });

  testWidgets('Администратор без прав на ответы может настраивать ИИ', (
    tester,
  ) async {
    const rights = PermissionSnapshot(isLoaded: true, isAdmin: true);
    expect(rights.canDraftIncidentReply(gis: true), isFalse);
    expect(rights.canDraftIncidentReply(gis: false), isFalse);
    final api = await _open(
      tester,
      rights: rights,
      page: const IncidentAiSettingsScreen(),
    );
    await _tap(tester, 'GigaChat');
    await _tap(tester, 'Сохранить настройки');
    expect(api.requests.map((r) => r.method), ['GET', 'PUT']);
    expect((api.requests.last.data as Map)['default_provider'], 'gigachat');
  });

  testWidgets(
    'Настройки на 320 px, смена порядка, моделей, стиля, флагов, PUT только изменяемых полей',
    (tester) async {
      final api = await _open(
        tester,
        width: 320,
        rights: _permission.copyWith(isAdmin: true),
        page: const IncidentAiSettingsScreen(),
      );
      expect(find.text(_unavailable), findsOneWidget);
      await _tap(tester, 'GigaChat');
      final up = _key('incident_ai_move_gigachat_-1');
      await tester.ensureVisible(up);
      await tester.tap(up);
      await _settle(tester);
      await _tap(tester, 'gemini-3.8-flash');
      expect(find.text('gemini-3.5-flash-lite'), findsWidgets);
      expect(find.text('gemini-4-hydrogen'), findsWidgets);
      await _tap(tester, 'Своя модель');
      await tester.enterText(_key('incident_ai_custom_gemini'), 'bad..name');
      await _tap(tester, 'Сохранить настройки');
      expect(find.textContaining('От 1 до 64'), findsOneWidget);
      expect(api.requests, hasLength(1));
      await tester.enterText(
        _key('incident_ai_custom_gemini'),
        'gemini-custom',
      );
      await tester.enterText(_key('incident_ai_gigachat'), 'GigaChat-2-Pro');
      expect(find.text(_officialTone), findsOneWidget);
      expect(find.text('Ответы с ИИ'), findsOneWidget);
      expect(find.text('Стиль ответа в инцидентах'), findsOneWidget);
      expect(find.textContaining('отдельная инструкция'), findsOneWidget);
      expect(find.textContaining(_directorHint), findsOneWidget);
      await _tap(tester, 'Кратко жильцу');
      expect(find.textContaining(_directorHint), findsNothing);
      await _tap(tester, 'Маскировать ПДн');
      expect(
        find.textContaining('В WhatsApp сервер всегда маскирует'),
        findsOneWidget,
      );
      expect(
        find.textContaining('поиск Google без маскировки'),
        findsOneWidget,
      );
      await _tap(tester, 'Разрешить сотрудникам менять провайдер');
      await _tap(tester, 'Сохранить настройки');
      expect(api.requests.last.path, '/incidents/ai/settings');
      expect(api.requests.last.method, 'PUT');
      expect(api.requests.last.data, {
        'default_provider': 'gigachat',
        'fallback_order': ['gigachat', 'gemini_api', 'groq', 'google_chromium'],
        'gemini_model': 'gemini-custom',
        'gigachat_model': 'GigaChat-2-Pro',
        'groq_model': 'openai/gpt-oss-120b',
        'default_tone': 'short_resident',
        'mask_pii': false,
        'allow_user_override': false,
      });
      expect(find.text('Настройки ИИ сохранены'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Администратор выбирает Groq по умолчанию, добавляет его в Авто и меняет модель',
    (tester) async {
      final api = _Api()
        ..settings.remove('groq_model')
        ..settings['fallback_order'] = ['gemini_api'];
      await _open(
        tester,
        server: api,
        width: 320,
        rights: _permission.copyWith(isAdmin: true),
        page: const IncidentAiSettingsScreen(),
      );
      expect(find.textContaining('прокси WhatsApp'), findsOneWidget);
      await _tap(tester, 'Groq');
      final include = _key('incident_ai_include_groq');
      expect(tester.widget<Checkbox>(include).value, isFalse);
      await tester.ensureVisible(include);
      await tester.tap(include);
      await _settle(tester);
      final up = _key('incident_ai_move_groq_-1');
      await tester.ensureVisible(up);
      await tester.tap(up);
      await _settle(tester);
      await _tap(tester, 'openai/gpt-oss-120b');
      await _tap(tester, 'qwen/qwen3.8-27b');
      await _tap(tester, 'Сохранить настройки');
      expect(api.requests.map((r) => r.method), ['GET', 'PUT']);
      final body = api.requests.last.data as Map;
      expect(body['default_provider'], 'groq');
      expect(body['fallback_order'], ['groq', 'gemini_api']);
      expect(body['groq_model'], 'qwen/qwen3.8-27b');
      expect(find.text('qwen/qwen3.8-27b'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Авто не учитывает доступные сервисы вне цепочки, выбор вручную работает',
    (tester) async {
      final api = _Api()..settings['fallback_order'] = ['google_chromium'];
      await _open(tester, server: api);
      await _tap(tester, _openLabel);
      expect(find.textContaining('нет доступных сервисов'), findsOneWidget);
      expect(
        find.textContaining('передаёт запрос в поиск Google'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Сформировать'),
            )
            .onPressed,
        isNull,
      );
      expect(api.requests, hasLength(1));
      await _tap(tester, 'Gemini 3.8');
      expect(
        find.textContaining('передаёт запрос в поиск Google'),
        findsNothing,
      );
      await _tap(tester, 'Сформировать');
      expect((api.requests.last.data as Map)['provider'], 'gemini_api');
    },
  );

  testWidgets(
    'Смена стиля сохраняет серверную модель Groq и порядок Авто без отключённых сервисов',
    (tester) async {
      final api = _Api()
        ..settings['groq_model'] = 'vendor/existing-model'
        ..settings['fallback_order'] = ['gigachat', 'gemini_api'];
      await _open(
        tester,
        server: api,
        rights: _permission.copyWith(isAdmin: true),
        page: const IncidentAiSettingsScreen(),
      );
      final google = _key('incident_ai_include_google_chromium');
      expect(tester.widget<Checkbox>(google).value, isFalse);
      expect(
        tester.widget<Checkbox>(_key('incident_ai_include_groq')).value,
        isFalse,
      );
      await _tap(tester, 'Кратко жильцу');
      await _tap(tester, 'Сохранить настройки');
      expect(
        (api.requests.last.data as Map)['groq_model'],
        'vendor/existing-model',
      );
      expect((api.requests.last.data as Map)['fallback_order'], [
        'gigachat',
        'gemini_api',
      ]);
      final gemini = _key('incident_ai_include_gemini_api');
      await tester.ensureVisible(gemini);
      await tester.tap(gemini);
      await _settle(tester);
      expect(
        tester.widget<Checkbox>(_key('incident_ai_include_gigachat')).onChanged,
        isNull,
      );
      await _tap(tester, 'Сохранить настройки');
      expect((api.requests.last.data as Map)['fallback_order'], ['gigachat']);
    },
  );

  testWidgets(
    'При повторном входе в ту же организацию запоздалый ответ не показывается',
    (tester) async {
      final api = _Api()..wait = Completer<void>();
      await _open(tester, server: api);
      await _startPending(tester, api);
      await TenantService.setOrganization(7);
      addTearDown(TenantService.clear);
      api.wait!.complete();
      await _settle(tester);
      expect(find.text(_draft), findsNothing);
      expect(find.textContaining('Доступ изменился'), findsOneWidget);
      expect(find.text('Вставить'), findsNothing);
      expect(_text(tester), isEmpty);
    },
  );

  testWidgets(
    'После смены организации нельзя вставить черновик из прошлой сессии',
    (tester) async {
      final api = await _open(tester);
      await _tap(tester, _openLabel);
      await _tap(tester, 'Сформировать');
      expect(find.text(_draft), findsOneWidget);
      final scope = ProviderScope.containerOf(
        tester.element(find.byType(GisAppealCard)),
        listen: false,
      );
      scope.read(currentOrganizationProvider.notifier).set(8);
      await _settle(tester);
      expect(find.text(_draft), findsNothing);
      expect(find.text('Вставить'), findsNothing);
      expect(find.textContaining('Доступ изменился'), findsOneWidget);
      expect(api.requests, hasLength(2));
      expect(_text(tester), isEmpty);
    },
  );
}
