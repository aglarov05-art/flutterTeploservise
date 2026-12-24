import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/offline_identity.dart';
import 'package:teploservice_flutter/models/incident_ai_letter_diff.dart';
import 'package:teploservice_flutter/models/incident_ai_reply.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/chat_providers.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/offline_edit_permission.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/screens/incident_ai_settings_screen.dart';
import 'package:teploservice_flutter/screens/incident_chat_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/chat_read_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/gis_executor_service.dart';
import 'package:teploservice_flutter/services/incident_ai_reply_service.dart';
import 'package:teploservice_flutter/services/incident_dictation.dart';
import 'package:teploservice_flutter/services/incident_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/retry_interceptor.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/widgets/incident_ai_controls.dart';
import 'package:teploservice_flutter/widgets/incident_detail/gis_appeal_card.dart';
import 'package:teploservice_flutter/widgets/incident_detail/incident_chat_card.dart';
import 'package:uuid/uuid.dart';

import 'ai_dictation_fake.dart';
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
  Stream<Uint8List>? draftStream;
  Map<String, Object>? verification = fakeGoogleFrame;
  Completer<void>? waitVerification;
  bool timeoutVerification = false;
  int providerTimeouts = 0;
  int providerConnectionErrors = 0;
  bool draftTimeout = false;
  bool providerForbidden = false;
  Iterable<RequestOptions> get providerCalls => requests.where(
    (r) => r.method == 'GET' && r.path == '/incidents/ai/providers',
  );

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
      if (providerForbidden) return json({}, 403);
      if (providerTimeouts > 0) {
        providerTimeouts--;
        throw DioException(
          requestOptions: options,
          type: DioExceptionType.receiveTimeout,
        );
      }
      if (providerConnectionErrors > 0) {
        providerConnectionErrors--;
        throw DioException(
          requestOptions: options,
          type: DioExceptionType.connectionError,
        );
      }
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
    if (draftStream case final stream?) {
      return ResponseBody(
        stream,
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }
    if (wait != null) {
      cancel?.then((_) => cancelled = true);
      await wait!.future;
    }
    if (draftTimeout) {
      draftTimeout = false;
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.receiveTimeout,
      );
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

const _letters = '/incidents/21/ai-letter/sessions';
const _sessionId = 'c4a4f6c1-3b73-47db-8f91-88874f3c08fe';
const _letter = '$_letters/$_sessionId';
const _requestId = 'X-AI-Request-ID';
const _reviewHeader = 'X-Pulse-Draft-Review';
const _overridePath = '$_letters/override';
const _overrideLabel = 'Обойти блокировку';
const _overrideToken = 'test-opaque-review';
const _rejection =
    'Ответ Pulse не прошёл проверку. В тексте могут быть персональные данные.';
const _reviewWarning =
    'Блокировка обойдена. Ответ не прошёл проверку Pulse. Сверьте сведения и отредактируйте текст перед использованием.';
const _reviewFailure = {
  'code': 'AI_REQUEST_REJECTED',
  'detail': _rejection,
  'draft_override_token': _overrideToken,
};
const _accept = 'Принять и использовать письмо';
const _suggestion = 'Уточнить сроки';

class _LetterApi extends _Api {
  _LetterApi() : super.google() {
    settings['ai_letter_sessions'] = true;
    wait = null;
  }

  bool timeout = false;
  Map<String, Object>? rejection;
  int rejectionStatus = 503;
  final reviewBodies = <Map>[];
  int? reviewError;
  bool manualStarter = false;
  bool draftOnly = false;
  String providerUsed = 'google_chromium';
  String? fallbackFrom;
  bool? canRefine;
  bool? canRefineParagraph;
  bool? returnedMarkDone;
  bool? returnedAutoSend;
  bool conflict = false;
  Iterable<RequestOptions> get updates =>
      requests.where((r) => r.method == 'PUT' && r.path == '/incidents/21');
  String? firstLetterText;
  final history = <Map<String, dynamic>>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancel,
  ) async {
    final saving = options.path == '/incidents/21' && options.method == 'PUT';
    if (!saving && !options.path.startsWith(_letters)) {
      return super.fetch(options, requestStream, cancel);
    }
    requests.add(options);
    ResponseBody json(Object data, [int status = 200]) =>
        ResponseBody.fromString(
          jsonEncode(data),
          status,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
    if (saving) {
      if (conflict) {
        return json({
          'code': 'version_conflict',
          'updated_at': '2026-12-14T00:30:00Z',
          'current_entity': {'gis_answer_text': 'Правка другого сотрудника'},
        }, 409);
      }
      final body = options.data as Map;
      return json({
        'id': 21,
        'gis_appeal_guid': 'test',
        'gis_answer_text': body['gis_answer_text'],
        'gis_answer_mark_done':
            returnedMarkDone ?? body['gis_answer_mark_done'],
        'gis_answer_auto_send':
            returnedAutoSend ?? body['gis_answer_auto_send'],
        'updated_at': '2026-12-14T01:00:00Z',
      });
    }
    if (options.path == '$_letter/close' && options.method == 'POST') {
      return ResponseBody.fromString('', 204);
    }
    final review = options.path == _overridePath;
    if (options.method == 'POST' &&
        (options.path == _letters ||
            options.path == '$_letter/refine' ||
            review)) {
      if (review) {
        reviewBodies.add(Map.of(options.data as Map));
        if (reviewError != null) {
          return json({'detail': 'Срок действия истёк.'}, reviewError!);
        }
      } else if (rejection != null) {
        await wait?.future;
        return json(rejection!, rejectionStatus);
      }
      if (options.path == '$_letter/refine' && canRefine == false) {
        return json({'detail': 'Доработка отключена.'}, 422);
      }
      if (timeout) {
        timeout = false;
        throw DioException(
          requestOptions: options,
          type: DioExceptionType.receiveTimeout,
        );
      }
      if (fallback) {
        return json({'draft_text': _draft, 'provider_used': 'groq'});
      }
      await wait?.future;
      if (options.cancelToken?.isCancelled == true) return json({}, 499);
      final body = options.data as Map;
      final n = history.length + 1;
      if (!review && n > 1 && body['expected_version'] != n - 1) {
        return json({'detail': 'Обновите историю'}, 409);
      }
      history.add({
        'version': n,
        'ai_mode': body['ai_mode'],
        'instruction': review
            ? _overrideLabel
            : manualStarter
            ? 'Ручная подготовка ответа'
            : body['instruction'] ??
                  body['director_notes'] ??
                  body['extra_instruction'],
        'letter_text': n == 1 && firstLetterText != null
            ? firstLetterText!
            : 'Письмо №$n',
        'ai_comment': 'Комментарий №$n',
        if (draftOnly)
          'warnings': [
            review ? _reviewWarning : 'Проверьте неполный ответ №$n',
          ],
        'suggested_actions': [_suggestion, 'Короче'],
        'raw_fallback': n == 2,
        if (n > 1 && body['current_letter_text'] != history.last['letter_text'])
          'current_letter_text': body['current_letter_text'],
        'manually_edited':
            n > 1 && body['current_letter_text'] != history.last['letter_text'],
      });
    } else if (options.method != 'GET' || options.path != _letter) {
      throw StateError('Неожиданный запрос ${options.path}');
    }
    return json({
      'session_id': _sessionId,
      'draft_text': 'Не вставлять в письмо',
      'provider': settings['default_provider'],
      'provider_used': providerUsed,
      'fallback_from': fallbackFrom,
      'tone': 'official',
      'history': history,
      if (draftOnly) 'draft_only': true,
      if (manualStarter) 'model_used': 'pulse-v2-local',
      if (review || canRefine != null) 'can_refine': canRefine ?? false,
      if (canRefineParagraph != null)
        'can_refine_paragraph': canRefineParagraph,
      ...history.last,
    });
  }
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

class _Device extends Fake implements DeviceIdService {}

class _LocalStore extends Fake implements SyncRepository {
  @override
  void invalidateSnapshot(String scope) {}

  @override
  Future<void> upsertIncidents(
    List<IncidentResponse> incidents, {
    bool reconcileLastComments = false,
  }) async {}
}

Future<_Api> _open(
  WidgetTester tester, {
  _Api? server,
  bool? markDone,
  bool? autoSend,
  IncidentDictation? dictation,
  Widget? page,
  PermissionSnapshot rights = _permission,
  String text = '',
  bool offline = false,
  double width = 390,
  ThemeData? theme,
}) async {
  SharedPreferences.setMockInitialValues({});
  final api = server ?? _Api();
  final dio = Dio(
    BaseOptions(
      baseUrl: 'https://example.invalid/api/v1',
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 30),
    ),
  )..httpClientAdapter = api;
  addTearDown(() => dio.close(force: true));
  tester.view.physicalSize = Size(width, 760);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        dioProvider.overrideWithValue(dio),
        if (api is _LetterApi)
          incidentServiceProvider.overrideWithValue(
            IncidentService(dio, _LocalStore(), _Device()),
          ),
        if (dictation != null)
          incidentDictationProvider.overrideWithValue(dictation),
        isOfflineProvider.overrideWithValue(offline),
        canEditOfflineProvider.overrideWithValue(false),
        permissionStateProvider.overrideWithBuild((_, _) => rights),
        currentOrganizationProvider.overrideWithBuild((_, _) => 7),
        if (api is _LetterApi)
          offlineIdentityProvider.overrideWithBuild(
            (_, _) => (org: 7, user: 1, suffix: '_1', folder: 'server_7_1'),
          ),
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
                    gisAnswerMarkDone: markDone,
                    gisAnswerAutoSend: autoSend,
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
  final instruction = _key('incident_ai_instruction');
  const staffNote =
      'Укажи, что задвижку заменили 15.12.2026 и перерасчёт составит 1200 руб';

  group('Ручная проверка отказа ГИС', () {
    final editor = _key('incident_ai_reply_text');
    final action = find.text(_overrideLabel);
    final followUp = _key('incident_ai_refine_instruction');
    _LetterApi rejected() => _LetterApi()
      ..rejection = _reviewFailure
      ..draftOnly = true;

    testWidgets('Явное открытие, правка и вставка без сохранения на 320 px', (
      tester,
    ) async {
      final api = rejected();
      await _open(tester, server: api, width: 320);
      await _tap(tester, _openLabel);
      expect(
        find.textContaining('подтвердить, что вы человек'),
        findsOneWidget,
      );
      await tester.enterText(instruction, staffNote);
      await _tap(tester, 'Сформировать');
      expect(api.requests.last.headers[_reviewHeader], '1');
      expect(api.reviewBodies, isEmpty);
      expect(find.text(_rejection), findsOneWidget);
      expect(find.textContaining('подтвердить, что вы человек'), findsNothing);
      expect(action.hitTestable(), findsOneWidget);
      expect(editor, findsNothing);
      expect(find.textContaining(_overrideToken), findsNothing);
      final generateId = api.requests.last.headers[_requestId];
      await tester.tap(action);
      await tester.tap(action);
      await _settle(tester);
      final call = api.requests.last;
      expect(call.path, _overridePath);
      expect(call.method, 'POST');
      expect(api.reviewBodies, [
        {'token': _overrideToken},
      ]);
      expect(call.data, isEmpty);
      expect(call.headers[_requestId], isNot(generateId));
      expect(Uuid.isValidUUID(fromString: call.headers[_requestId]), isTrue);
      expect(call.headers[_verificationHeader], isNotEmpty);
      expect(call.headers['X-AI-Wait'], 'manual');
      expect(call.headers['Cache-Control'], 'no-store');
      expect(call.extra[offlineBypassExtraKey], isTrue);
      expect(call.extra[offlineNoStoreExtraKey], isTrue);
      expect(call.extra[retrySkipExtraKey], isTrue);
      expect(action, findsNothing);
      expect(find.text(_reviewWarning), findsOneWidget);
      expect(find.textContaining('заготовка'), findsNothing);
      expect(find.textContaining('только для ручной правки'), findsOneWidget);
      expect(followUp, findsNothing);
      expect(_text(tester), isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getKeys().map(prefs.get).join(),
        isNot(contains(_overrideToken)),
      );
      await tester.enterText(editor, 'Проверенный ответ сотрудника');
      await _tap(tester, _accept);
      expect(_text(tester), 'Проверенный ответ сотрудника');
      expect(api.updates, isEmpty);
    });

    testWidgets(
      'После heartbeat и обрыва связи повтор использует тот же ключ',
      (tester) async {
        final api = rejected()
          ..rejectionStatus = 200
          ..rejection = {..._reviewFailure, 'ai_error_status': 503};
        await _open(tester, server: api);
        await _tap(tester, _openLabel);
        await _tap(tester, 'Сформировать');
        api.timeout = true;
        await _tap(tester, _overrideLabel);
        final first = api.requests.last;
        expect(editor, findsNothing);
        expect(api.reviewBodies, hasLength(1));
        for (final status in [503, 429]) {
          api.reviewError = status;
          await _tap(tester, _overrideLabel);
          expect(action, findsOneWidget);
          expect(editor, findsNothing);
        }
        api.reviewError = null;
        await _tap(tester, _overrideLabel);
        final calls = api.requests.where((r) => r.path == _overridePath);
        expect(calls.map((r) => r.headers[_requestId]).toSet(), {
          first.headers[_requestId],
        });
        expect(api.reviewBodies, hasLength(4));
        expect(api.reviewBodies, everyElement({'token': _overrideToken}));
        expect(editor, findsOneWidget);
        await _tap(tester, 'Отмена');
      },
    );

    testWidgets('Изменение указаний, режима и истечение срока убирают кнопку', (
      tester,
    ) async {
      final api = rejected();
      await _open(tester, server: api);
      await _tap(tester, _openLabel);
      await _tap(tester, 'Сформировать');
      expect(action, findsOneWidget);
      await tester.enterText(instruction, staffNote);
      await _settle(tester);
      expect(action, findsNothing);
      await _tap(tester, 'Сформировать');
      expect(action, findsOneWidget);
      await _tap(tester, 'Режим ИИ');
      expect(action, findsNothing);
      await _tap(tester, 'Сформировать');
      expect(api.requests.last.headers[_reviewHeader], isNull);
      expect(action, findsNothing);
      await _tap(tester, 'Режим ИИ');
      await _tap(tester, 'Сформировать');
      api.reviewError = 409;
      await _tap(tester, _overrideLabel);
      expect(action, findsNothing);
      expect(find.text('Срок действия истёк.'), findsOneWidget);
      expect(editor, findsNothing);
    });

    testWidgets('Отказ без разрешения и другой код не открывают черновик', (
      tester,
    ) async {
      final api = rejected();
      await _open(tester, server: api);
      await _tap(tester, _openLabel);
      for (final (status, data) in [
        (503, {'code': 'AI_REQUEST_REJECTED', 'detail': _rejection}),
        (503, {..._reviewFailure, 'draft_override_token': '  '}),
        (503, {..._reviewFailure, 'code': 'AI_UNAVAILABLE'}),
        (403, _reviewFailure),
      ]) {
        api.rejection = data;
        api.rejectionStatus = status;
        await _tap(
          tester,
          api.requests.length == 1 ? 'Сформировать' : 'Повторить',
        );
        expect(action, findsNothing);
        expect(find.text(_rejection), findsOneWidget);
      }
      expect(api.reviewBodies, isEmpty);
    });

    testWidgets('Диктовка сохраняет текст и сбрасывает отказ при изменении', (
      tester,
    ) async {
      final api = rejected()..settings['ai_director_notes'] = true;
      final speech = AiDictationFake();
      await _open(tester, server: api, width: 320, dictation: speech);
      await _tap(tester, _openLabel);
      await _tap(tester, 'Надиктовать письмо');
      speech.words(staffNote);
      speech.done();
      await _tap(tester, 'Сформировать письмо');
      expect(api.requests.last.headers[_reviewHeader], '1');
      expect(action.hitTestable(), findsOneWidget);
      await tester.enterText(
        _key('incident_ai_dictation_text'),
        'Новая версия',
      );
      await _settle(tester);
      expect(action, findsNothing);
      await _tap(tester, 'Сформировать письмо');
      expect(api.requests.last.data['director_notes'], 'Новая версия');
      await _tap(tester, _overrideLabel);
      expect(speech.starts, 1);
      expect(editor, findsOneWidget);
      expect(api.updates, isEmpty);
      await _tap(tester, 'Отмена');
    });

    testWidgets('Доработка закрывает устаревшие разрешения и сохраняет v1', (
      tester,
    ) async {
      final api = _LetterApi()..draftOnly = true;
      await _open(tester, server: api, width: 320);
      await _tap(tester, _openLabel);
      await _tap(tester, 'Сформировать');
      api.rejection = _reviewFailure;
      await _tap(tester, 'Короче');
      expect(api.requests.last.path, '$_letter/refine');
      expect(api.requests.last.headers[_reviewHeader], '1');
      expect(action.hitTestable(), findsOneWidget);
      await tester.enterText(editor, 'Внесены исправления');
      await _settle(tester);
      expect(action, findsNothing);
      await _tap(tester, 'Мягче');
      await tester.enterText(followUp, 'Иное указание');
      await _settle(tester);
      expect(action, findsNothing);
      await _tap(tester, 'Доработать');
      await _tap(tester, _overrideLabel);
      expect(followUp, findsNothing);
      expect(find.text('Письмо №2'), findsOneWidget);
      await _tap(tester, 'v1');
      expect(find.text('Внесены исправления'), findsOneWidget);
      expect(api.updates, isEmpty);
      await _tap(tester, 'Отмена');
    });

    testWidgets(
      'Ручная правка при ожидании отменяет разрешение на старый текст',
      (tester) async {
        final api = _LetterApi()..draftOnly = true;
        await _open(tester, server: api);
        await _tap(tester, _openLabel);
        await _tap(tester, 'Сформировать');
        api.rejection = _reviewFailure;
        api.wait = Completer<void>();
        await tester.ensureVisible(find.text('Короче'));
        await tester.tap(find.text('Короче'));
        await tester.pump();
        await tester.enterText(editor, 'Моя правка');
        api.wait!.complete();
        await _settle(tester);
        expect(find.text(_rejection), findsOneWidget);
        expect(action, findsNothing);
        expect(find.text('Моя правка'), findsOneWidget);
        await _tap(tester, 'Отмена');
      },
    );

    testWidgets('Отклоняет ответ override без ограничений ручной правки', (
      tester,
    ) async {
      final api = rejected()..canRefine = true;
      await _open(tester, server: api);
      await _tap(tester, _openLabel);
      await _tap(tester, 'Сформировать');
      await _tap(tester, _overrideLabel);
      expect(editor, findsNothing);
      expect(action, findsNothing);
      expect(find.text('Некорректный ответ сервера.'), findsOneWidget);
    });

    testWidgets('Интерактивная проверка браузера проходит отдельно', (
      tester,
    ) async {
      final api = rejected();
      await _open(tester, server: api);
      await _tap(tester, _openLabel);
      await _tap(tester, 'Сформировать');
      api.wait = Completer<void>();
      await tester.tap(action);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await pumpVerificationUntil(
        tester,
        () => find.text('Проверка Pulse AI').evaluate().isNotEmpty,
      );
      expect(action, findsNothing);
      final call = api.requests.singleWhere((r) => r.path == _overridePath);
      expect(api.requests.last.path, _verification);
      expect(api.requests.last.data, {
        'request_id': call.headers[_verificationHeader],
        'action': 'status',
      });
      api.wait!.complete();
      await _settle(tester);
      expect(find.text('Проверка Pulse AI'), findsNothing);
      expect(editor, findsOneWidget);
      await _tap(tester, 'Отмена');
    });

    testWidgets('В чате инцидента разрешение ГИС не действует', (tester) async {
      final api = rejected();
      await _open(
        tester,
        server: api,
        page: const IncidentChatScreen(incidentId: 21),
      );
      await _tap(tester, _openLabel);
      await _tap(tester, 'Сформировать');
      expect(api.requests.last.path, _letters);
      expect(api.requests.last.headers[_reviewHeader], isNull);
      expect(action, findsNothing);
      await _tap(tester, 'Отмена');
    });
  });

  testWidgets('Ручные указания целиком передаются и в новый вариант', (
    tester,
  ) async {
    final api = await _open(tester);
    await _tap(tester, _openLabel);
    final note = 'Изложи последовательно. ' * 12 + '\n$staffNote';
    await tester.enterText(instruction, '  $note  ');
    await _tap(tester, 'Сформировать');
    await _tap(tester, 'Новый вариант');
    final requests = api.requests
        .where((r) => r.path == '/incidents/21/ai-draft-reply')
        .toList();
    expect(requests, hasLength(2));
    expect(requests.map((r) => r.data['extra_instruction']), [note, note]);
    expect(requests.map((r) => r.data['force_regenerate']), [false, true]);
    await tester.enterText(instruction, staffNote);
    await _tap(tester, 'Сформировать');
    expect(api.requests.last.data['extra_instruction'], staffNote);
    expect(_text(tester), isEmpty);
    await _tap(tester, 'Отмена');
  });

  testWidgets(
    'Вставка длинных указаний сохраняет конец текста до ручного сокращения',
    (tester) async {
      final api = _LetterApi();
      await _open(tester, server: api);
      await _tap(tester, _openLabel);
      final long = 'а' * 1000 + staffNote;
      await tester.enterText(instruction, long);
      await _tap(tester, 'Сформировать');
      expect(tester.widget<TextField>(instruction).controller!.text, long);
      expect(find.text('Сократите указания до 1000 символов.'), findsOneWidget);
      expect(api.requests.where((r) => r.method == 'POST'), isEmpty);
      final edited = 'а' * (1000 - staffNote.length) + staffNote;
      await tester.enterText(instruction, edited);
      await _tap(tester, 'Сформировать');
      expect(api.requests.last.path, _letters);
      expect(api.requests.last.data['extra_instruction'], edited);
      await _tap(tester, 'Отмена');
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.windows,
    }),
  );

  testWidgets('Повтор ГИС сохраняет указание, правка меняет ключ запроса', (
    tester,
  ) async {
    final api = _LetterApi()..timeout = true;
    await _open(tester, server: api);
    await _tap(tester, _openLabel);
    await tester.enterText(instruction, staffNote);
    await _tap(tester, 'Сформировать');
    expect(tester.widget<TextField>(instruction).controller!.text, staffNote);
    api.timeout = true;
    await _tap(tester, 'Повторить');
    const updated = '$staffNote\nБез приветствия.';
    await tester.enterText(instruction, updated);
    await _tap(tester, 'Сформировать');
    final calls = api.requests.where((r) => r.path == _letters).toList();
    expect(calls.map((r) => r.data['extra_instruction']), [
      staffNote,
      staffNote,
      updated,
    ]);
    final id = calls.first.headers[_requestId];
    expect(id, isNotNull);
    expect(calls[1].headers[_requestId], id);
    expect(calls[2].headers[_requestId], isNot(id));
    expect(api.history.single['instruction'], updated);
    await _tap(tester, 'Новый черновик');
    expect(tester.widget<TextField>(instruction).controller!.text, updated);
    await _tap(tester, 'Отмена');
  });

  testWidgets('Диктовка дополняет ручное указание до повторной генерации', (
    tester,
  ) async {
    final speech = AiDictationFake();
    final api = await _open(tester, dictation: speech);
    await _tap(tester, _openLabel);
    await tester.enterText(instruction, staffNote);
    await _tap(tester, 'Сформировать');
    final mic = _key('incident_ai_instruction_mic');
    await tester.ensureVisible(mic);
    await tester.tap(mic);
    await _settle(tester);
    speech.words('Деловой');
    await _tap(tester, 'Готово');
    expect(find.text('Сформировать'), findsNothing);
    speech.words('Деловой тон.');
    speech.done();
    await _settle(tester);
    await _tap(tester, 'Сформировать');
    expect(api.requests.last.data['extra_instruction'], '$staffNote Деловой тон.');
    expect(api.requests.last.data.containsKey('director_notes'), isFalse);
    await _tap(tester, 'Отмена');
  });

  testWidgets('Набросок принимает сессию Groq только как резерв Chromium', (
    tester,
  ) async {
    final api = _LetterApi()
      ..settings['ai_director_notes'] = true
      ..draftOnly = true
      ..providerUsed = 'groq'
      ..fallbackFrom = 'google_chromium';
    final speech = AiDictationFake();
    await _open(tester, server: api, dictation: speech);
    await _tap(tester, _openLabel);
    await _tap(tester, 'Надиктовать письмо');
    speech.words(staffNote);
    speech.done();
    await _settle(tester);
    await _tap(tester, 'Сформировать письмо');
    expect(api.requests.last.data['director_notes'], staffNote);
    expect(find.text('Письмо №1'), findsOneWidget);
    expect(find.textContaining('Письмо · Groq'), findsOneWidget);
    expect(find.text('Проверьте неполный ответ №1'), findsOneWidget);
    expect(_text(tester), isEmpty);
    await _tap(tester, 'Отмена');
  });

  test('Набросок отклоняет подмену провайдера и ответ без сессии', () async {
    final api = _LetterApi();
    final dio = Dio()..httpClientAdapter = api;
    addTearDown(() => dio.close(force: true));
    final service = IncidentAiReplyService(dio);
    for (final (provider, source, noSession) in [
      ('groq', null, false),
      ('groq', 'gigachat', false),
      ('gigachat', 'google_chromium', false),
      ('groq', 'google_chromium', true),
    ]) {
      api.history.clear();
      api.providerUsed = provider;
      api.fallbackFrom = source;
      api.fallback = noSession;
      await expectLater(
        service.generateFromNotes(
          incidentId: 21,
          notes: staffNote,
          allowUserOverride: true,
          requestId: const Uuid().v4(),
          cancelToken: CancelToken(),
          onVerification: (_) {},
        ),
        throwsFormatException,
      );
    }
  });

  testWidgets('Настройки повторяют GET один раз после таймаута', (
    tester,
  ) async {
    final api = _Api()..providerTimeouts = 1;
    await _open(tester, server: api);
    await _tap(tester, _openLabel);
    expect(api.providerCalls, hasLength(2));
    expect(find.text('Сформировать'), findsOneWidget);
    expect(api.requests.where((r) => r.method == 'POST'), isEmpty);
  });

  testWidgets(
    'Настройки повторяют GET один раз после сетевой ошибки без запуска генерации',
    (tester) async {
      final api = _Api()..providerConnectionErrors = 1;
      await _open(tester, server: api);
      await _tap(tester, _openLabel);
      expect(api.providerCalls, hasLength(2));
      expect(find.text('Сформировать'), findsOneWidget);
      expect(api.requests.where((r) => r.method == 'POST'), isEmpty);
    },
  );

  testWidgets(
    'Два таймаута настроек дают отдельное сообщение этапа настроек и ручной повтор',
    (tester) async {
      final api = _Api()..providerTimeouts = 2;
      await _open(tester, server: api);
      await _tap(tester, _openLabel);
      expect(api.providerCalls, hasLength(2));
      expect(
        find.text(
          'Не удалось загрузить настройки ИИ. Генерация ещё не запускалась.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Сервис не успел ответить'), findsNothing);
      expect(find.textContaining('Истекло время ожидания черновика'), findsNothing);
      expect(find.text('Сформировать'), findsNothing);
      await _tap(tester, 'Повторить загрузку настроек');
      expect(api.providerCalls, hasLength(3));
      expect(find.text('Сформировать'), findsOneWidget);
      expect(api.requests.where((r) => r.method == 'POST'), isEmpty);
    },
  );

  testWidgets(
    'Таймаут генерации никогда не повторяется автоматически и отличается от ошибки настроек',
    (tester) async {
      final api = _Api()..draftTimeout = true;
      await _open(tester, server: api);
      await _tap(tester, _openLabel);
      await _tap(tester, 'Сформировать');
      expect(
        api.requests.where(
          (r) => r.method == 'POST' && r.path == '/incidents/21/ai-draft-reply',
        ),
        hasLength(1),
      );
      expect(
        find.text('Истекло время ожидания черновика. Повторите запрос вручную.'),
        findsOneWidget,
      );
      expect(find.textContaining('Генерация ещё не запускалась'), findsNothing);
    },
  );

  testWidgets('Запрет чтения настроек не повторяется автоматически', (
    tester,
  ) async {
    final api = _Api()..providerForbidden = true;
    await _open(tester, server: api);
    await _tap(tester, _openLabel);
    expect(api.providerCalls, hasLength(1));
    expect(find.textContaining('Недостаточно прав'), findsOneWidget);
  });

  const markDoneLabel = 'Отметить обращение исполненным';
  const autoSendLabel = 'Отправить ответ заявителю автоматически';
  SwitchListTile option(WidgetTester tester, String label) =>
      tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, label));

  testWidgets('ГИС применяет отметку исполнения только по кнопке сохранения', (tester) async {
    final api = _LetterApi()
      ..draftOnly = true
      ..canRefine = false;
    await _open(tester, server: api, width: 320);
    expect(option(tester, markDoneLabel).value, isTrue);
    await _tap(tester, _openLabel);
    await _tap(tester, 'Сформировать');
    final generation = api.requests.singleWhere((r) => r.path == _letters);
    expect(api.updates, isEmpty);
    expect(generation.data.containsKey('gis_answer_mark_done'), isFalse);
    expect(generation.data.containsKey('gis_answer_auto_send'), isFalse);
    expect(generation.data['provider'], 'google_chromium');
    expect(generation.data['ai_mode'], isTrue);
    expect(generation.receiveTimeout, Duration.zero);
    expect(find.text('Доработать'), findsNothing);
    expect(find.text('Проверьте неполный ответ №1'), findsOneWidget);
    await tester.enterText(_key('incident_ai_reply_text'), 'Правка сотрудника');
    await _tap(tester, _accept);
    expect(_text(tester), 'Правка сотрудника');
    expect(find.text('Проверьте неполный ответ №1'), findsOneWidget);
    expect(api.updates, isEmpty);
    for (final label in [markDoneLabel, autoSendLabel]) {
      expect(option(tester, label).value, isTrue);
      expect(option(tester, label).onChanged, isNotNull);
    }
    await tester.enterText(find.byType(TextField).first, 'Правка в карточке');
    expect(api.updates, isEmpty);
    await _tap(tester, 'Сохранить ответ');
    final put = api.updates.single;
    expect(put.headers['If-Unmodified-Since'], '2026-12-14T00:00:00Z');
    final body = put.data as Map<String, dynamic>;
    expect(body['gis_answer_draft_only'], isFalse);
    expect(body['gis_answer_auto_send'], isTrue);
    expect(body['gis_answer_mark_done'], isTrue);
    expect(body['gis_answer_text'], 'Правка в карточке');
    expect(IncidentUpdate.fromJson(body).gisAnswerDraftOnly, isFalse);
    expect(find.text('Проверьте неполный ответ №1'), findsNothing);
    expect(option(tester, markDoneLabel).value, isTrue);
    expect(api.requests.map((r) => r.path), [
      '/incidents/ai/providers',
      _letters,
      '$_letter/close',
      '/incidents/21',
    ]);
    expect(tester.takeException(), isNull);
  });

  for (final (initialDone, initialAuto, changeBefore, changeAfter) in [
    (false, true, false, false),
    (true, false, false, false),
    (true, true, true, false),
    (true, true, false, true),
    (true, true, true, true),
  ]) {
    testWidgets(
      'ГИС сохраняет независимый выбор исполнения и отправки '
      '($initialDone, $initialAuto, $changeBefore, $changeAfter)',
      (tester) async {
        final api = _LetterApi()..draftOnly = true;
        await _open(tester, server: api, markDone: initialDone, autoSend: initialAuto);
        if (changeBefore) await _tap(tester, markDoneLabel);
        await _tap(tester, _openLabel);
        await _tap(tester, 'Сформировать');
        await _tap(tester, _accept);
        final expectedDone = changeBefore ? !initialDone : initialDone;
        final expectedAuto = changeAfter ? !initialAuto : initialAuto;
        expect(option(tester, markDoneLabel).value, expectedDone);
        expect(_autoSend(tester), initialAuto);
        if (changeAfter) await _tap(tester, autoSendLabel);
        expect(api.updates, isEmpty);
        await _tap(tester, 'Сохранить ответ');
        final body = api.updates.single.data;
        expect(body['gis_answer_mark_done'], expectedDone);
        expect(body['gis_answer_auto_send'], expectedAuto);
        expect(body['gis_answer_draft_only'], isFalse);
        expect(option(tester, markDoneLabel).value, expectedDone);
        expect(_autoSend(tester), expectedAuto);
      },
    );
  }

  testWidgets('Ответ сервера не сбрасывает выбор сотрудника без подтверждения', (
    tester,
  ) async {
    final api = _LetterApi()
      ..draftOnly = true
      ..returnedMarkDone = false;
    await _open(tester, server: api);
    await _tap(tester, _openLabel);
    await _tap(tester, 'Сформировать');
    await _tap(tester, _accept);
    await _tap(tester, 'Сохранить ответ');
    expect(find.textContaining('Сервер не подтвердил параметры'), findsOneWidget);
    expect(option(tester, markDoneLabel).value, isTrue);
    expect(find.text('Проверьте неполный ответ №1'), findsOneWidget);
    api.returnedMarkDone = null;
    api.returnedAutoSend = true;
    await _tap(tester, markDoneLabel);
    await _tap(tester, autoSendLabel);
    await _tap(tester, 'Сохранить ответ');
    expect(find.textContaining('Сервер не подтвердил параметры'), findsOneWidget);
    expect(option(tester, markDoneLabel).value, isFalse);
    expect(_autoSend(tester), isFalse);
    expect(api.updates.last.data['gis_answer_mark_done'], isFalse);
    api.returnedAutoSend = null;
    await _tap(tester, 'Сохранить ответ');
    expect(find.text('Проверьте неполный ответ №1'), findsNothing);
    expect(api.updates, hasLength(3));
  });

  testWidgets('При конфликте 409 ГИС сохраняет введённый текст и блокирует повтор', (
    tester,
  ) async {
    final api = _LetterApi()
      ..draftOnly = true
      ..conflict = true;
    await _open(tester, server: api);
    await _tap(tester, _openLabel);
    await _tap(tester, 'Сформировать');
    await _tap(tester, _accept);
    await _tap(tester, markDoneLabel);
    await _tap(tester, 'Сохранить ответ');
    expect(api.updates, hasLength(1));
    expect(_text(tester), 'Письмо №1');
    expect(option(tester, markDoneLabel).value, isFalse);
    expect(find.text('Оставить мой ввод'), findsOneWidget);
    final save = find.widgetWithText(FilledButton, 'Сохранить ответ');
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    api.conflict = false;
    await _tap(tester, 'Оставить мой ввод');
    await _tap(tester, 'Сохранить ответ');
    expect(api.updates, hasLength(2));
    final retry = api.updates.last;
    expect(retry.headers['If-Unmodified-Since'], '2026-12-14T00:30:00Z');
    expect(retry.data['gis_answer_mark_done'], isFalse);
    expect(retry.data['gis_answer_text'], 'Письмо №1');
  });

  testWidgets('Отмена вставки сохраняет настройки, история возвращает предупреждение', (tester) async {
    final api = _LetterApi()..draftOnly = true;
    await _open(tester, server: api, text: _initialText);
    await _tap(tester, _openLabel);
    await _tap(tester, 'Сформировать');
    await _tap(tester, _accept);
    await _tap(tester, 'Отмена');
    expect(_text(tester), _initialText);
    expect(_autoSend(tester), isTrue);
    await _tap(tester, _openLabel);
    await _tap(tester, 'Продолжить диалог с ИИ');
    await _tap(tester, _accept);
    await _tap(tester, 'Добавить ниже');
    expect(_text(tester), '$_initialText\n\nПисьмо №1');
    expect(find.text('Проверьте неполный ответ №1'), findsOneWidget);
    expect(_autoSend(tester), isTrue);
    expect(option(tester, markDoneLabel).value, isTrue);
    expect(api.updates, isEmpty);
    expect(api.requests.where((r) => r.path == _letters), hasLength(1));
  });

  for (final legacy in [true, false]) {
    testWidgets(
      'Ручную заготовку можно править, но не отправлять ИИ ($legacy)',
      (tester) async {
        final api = _LetterApi()
          ..manualStarter = legacy
          ..canRefine = legacy ? null : false;
        await _open(tester, server: api);
        await _tap(tester, _openLabel);
        await _tap(tester, 'Сформировать');
        expect(find.textContaining('только для ручной правки'), findsOneWidget);
        expect(find.text('Комментарий №1'), findsOneWidget);
        expect(find.text('Надиктовать правки'), findsNothing);
        expect(_key('incident_ai_refine_instruction'), findsNothing);
        expect(find.text('Доработать'), findsNothing);
        expect(find.text('Короче'), findsNothing);
        expect(find.text('Новый черновик'), findsOneWidget);
        expect(find.text('Создать новый черновик с ИИ'), findsOneWidget);
        await tester.enterText(
          _key('incident_ai_reply_text'),
          'Ответ, подготовленный сотрудником',
        );
        await _tap(tester, _accept);
        expect(_text(tester), 'Ответ, подготовленный сотрудником');
        expect(api.requests.where((r) => r.path.endsWith('/refine')), isEmpty);
      },
    );
  }

  testWidgets(
    'Кнопка «Создать новый черновик с ИИ» в ручной заготовке возвращает на форму генерации',
    (tester) async {
      final api = _LetterApi()..canRefine = false;
      await _open(tester, server: api);
      await _tap(tester, _openLabel);
      await _tap(tester, 'Сформировать');
      expect(find.text('Надиктовать правки'), findsNothing);
      expect(find.text('Создать новый черновик с ИИ'), findsOneWidget);
      await _tap(tester, 'Создать новый черновик с ИИ');
      expect(find.text('Сформировать'), findsOneWidget);
      expect(api.requests.where((r) => r.path.endsWith('/refine')), isEmpty);
    },
  );

  const scopedLetter =
      'Уважаемый заявитель!\r\n \r\n'
      'Первый абзац.\n\n\n'
      'Второй абзац.\n\n'
      'С уважением,\nДиректор';
  final scope = _key('incident_ai_refine_scope');

  Future<void> chooseScope(WidgetTester tester, String label) async {
    await tester.ensureVisible(scope);
    await _settle(tester);
    await tester.tap(scope);
    await _settle(tester);
    expect(find.text('1. Уважаемый заявитель!'), findsNothing);
    expect(find.text('4. С уважением, Директор'), findsNothing);
    await tester.tap(find.text(label).last);
    await _settle(tester);
  }

  testWidgets('Точечная правка передаёт номер абзаца полного письма', (
    tester,
  ) async {
    final api = _LetterApi()
      ..canRefineParagraph = true
      ..firstLetterText = scopedLetter;
    await _open(tester, server: api);
    await _tap(tester, _openLabel);
    await _tap(tester, 'Сформировать');
    await chooseScope(tester, '3. Второй абзац.');
    expect(
      find.textContaining('изменит только выбранный абзац'),
      findsOneWidget,
    );
    api.timeout = true;
    await _tap(tester, 'Короче');
    final firstAttempt = api.requests.last;
    expect(firstAttempt.path, '$_letter/refine');
    expect(firstAttempt.data['paragraph_index'], 3);
    expect(firstAttempt.data['current_letter_text'], scopedLetter);
    await _tap(tester, 'Повторить');
    final retry = api.requests.last;
    expect(retry.data['paragraph_index'], 3);
    expect(retry.headers[_requestId], firstAttempt.headers[_requestId]);
    expect(find.text('Всё письмо'), findsOneWidget);
    await _tap(tester, _accept);
  });

  testWidgets(
    'Изменение текста не превращает выбранный абзац в правку письма',
    (tester) async {
      final api = _LetterApi()
        ..canRefineParagraph = true
        ..firstLetterText = scopedLetter;
      await _open(tester, server: api);
      await _tap(tester, _openLabel);
      await _tap(tester, 'Сформировать');
      await chooseScope(tester, '3. Второй абзац.');
      final edited = scopedLetter.replaceFirst(
        'Первый абзац.',
        'Вставленный абзац.\n\nПервый абзац.',
      );
      await tester.enterText(_key('incident_ai_reply_text'), edited);
      await _settle(tester);
      expect(
        find.textContaining('Выберите нужный абзац заново'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<ActionChip>(find.widgetWithText(ActionChip, 'Короче'))
            .onPressed,
        isNull,
      );
      expect(api.requests.where((r) => r.path.endsWith('/refine')), isEmpty);
      await chooseScope(tester, '4. Второй абзац.');
      await _tap(tester, 'Короче');
      expect(api.requests.last.data['paragraph_index'], 4);
      expect(api.requests.last.data['current_letter_text'], edited);
      await _tap(tester, _accept);
    },
  );

  testWidgets('Старый сервер получает правку письма без нового поля', (
    tester,
  ) async {
    final api = _LetterApi()..firstLetterText = scopedLetter;
    await _open(tester, server: api);
    await _tap(tester, _openLabel);
    await _tap(tester, 'Сформировать');
    expect(scope, findsNothing);
    await _tap(tester, 'Короче');
    expect(api.requests.last.path, '$_letter/refine');
    expect(api.requests.last.data, isNot(contains('paragraph_index')));
    await _tap(tester, _accept);
  });

  test('IncidentAiLetter.requiresAiMode активен для Pulse WhatsApp и ГИС Pulse v2', () {
    IncidentAiLetter build({
      bool pulseAssistant = false,
      bool canRefineParagraph = false,
    }) => IncidentAiLetter.fromJson({
      'session_id': _sessionId,
      'version': 1,
      'ai_mode': true,
      'pulse_assistant': pulseAssistant,
      'can_refine_paragraph': canRefineParagraph,
      'provider': 'google_chromium',
      'provider_used': 'google_chromium',
      'tone': 'official',
      'letter_text': 'Текст письма.',
      'history': [
        {'version': 1, 'ai_mode': true, 'letter_text': 'Текст письма.'},
      ],
    });

    expect(build().requiresAiMode, isFalse);
    expect(build(pulseAssistant: true).requiresAiMode, isTrue);
    expect(build(canRefineParagraph: true).requiresAiMode, isTrue);
    expect(
      build(pulseAssistant: true, canRefineParagraph: true).requiresAiMode,
      isTrue,
    );
  });

  testWidgets(
    'ГИС Pulse v2 скрывает переключатель режима ИИ при «Всё письмо» и всегда шлёт ai_mode=true',
    (tester) async {
      final api = _LetterApi()
        ..canRefineParagraph = true
        ..firstLetterText = scopedLetter;
      await _open(tester, server: api);
      await _tap(tester, _openLabel);
      // Отключаем режим ИИ до генерации, чтобы убедиться, что для ГИС Pulse v2
      // правка всего письма всё равно фиксирует ai_mode=true.
      await _tap(tester, 'Режим ИИ');
      await _tap(tester, 'Сформировать');
      expect(find.text('Всё письмо'), findsOneWidget);
      expect(_key('incident_ai_google_mode'), findsNothing);
      expect(find.text('Pulse AI · правки в режиме ИИ'), findsOneWidget);
      await _tap(tester, 'Короче');
      final refineRequest = api.requests.last;
      expect(refineRequest.path, '$_letter/refine');
      expect(refineRequest.data['ai_mode'], isTrue);
      expect(refineRequest.data, isNot(contains('paragraph_index')));
      await _tap(tester, _accept);
    },
  );

  testWidgets(
    'Выбор абзаца исключает контактные и адресные футеры УК и сохраняет индексы',
    (tester) async {
      const letterWithContacts =
          'Адресат: Жильцу\n\n'
          'Уважаемый заявитель!\n\n'
          'Первый содержательный абзац.\n\n'
          'Второй содержательный абзац.\n\n'
          'Телефон аварийной службы: +7 (495) 000-00-01\n\n'
          'Телефон офиса УК: +7 (495) 000-00-02\n\n'
          'Адрес офиса УК: г. Москва, ул. Примерная, д. 1\n\n'
          'С уважением,\nДиректор';
      final api = _LetterApi()
        ..canRefineParagraph = true
        ..firstLetterText = letterWithContacts;
      await _open(tester, server: api);
      await _tap(tester, _openLabel);
      await _tap(tester, 'Сформировать');
      await tester.ensureVisible(scope);
      await _settle(tester);
      await tester.tap(scope);
      await _settle(tester);
      expect(find.text('1. Адресат: Жильцу'), findsNothing);
      expect(find.text('2. Уважаемый заявитель!'), findsNothing);
      expect(
        find.text('5. Телефон аварийной службы: +7 (495) 000-00-01'),
        findsNothing,
      );
      expect(
        find.text('6. Телефон офиса УК: +7 (495) 000-00-02'),
        findsNothing,
      );
      expect(
        find.text('7. Адрес офиса УК: г. Москва, ул. Примерная, д. 1'),
        findsNothing,
      );
      expect(find.text('8. С уважением, Директор'), findsNothing);
      expect(find.text('3. Первый содержательный абзац.'), findsWidgets);
      expect(find.text('4. Второй содержательный абзац.'), findsWidgets);
      await tester.tap(find.text('4. Второй содержательный абзац.').last);
      await _settle(tester);
      await _tap(tester, 'Короче');
      final refineRequest = api.requests.last;
      expect(refineRequest.path, '$_letter/refine');
      expect(refineRequest.data['paragraph_index'], 4);
      expect(refineRequest.data['ai_mode'], isTrue);
      await _tap(tester, _accept);
    },
  );

  test('Pulse AI заменяет старое название только в служебных сообщениях', () {
    final settings = IncidentAiSettings.fromJson({..._settings});
    const text = 'Проверьте адрес в Google Картах.';
    final draft = IncidentAiDraft.fromJson({
      'provider_used': 'google_chromium',
      'model_used': 'google.com AI',
      'draft_text': text,
      'warnings': ['В ответе Google нет данных.'],
    });
    expect(draft.previewLabel(settings), 'Pulse AI');
    expect(draft.text, text);
    expect(draft.warnings, ['В ответе Pulse AI нет данных.']);

    final request = RequestOptions(path: '/incidents/21/ai-draft-reply');
    final error = DioException(
      requestOptions: request,
      response: Response(
        requestOptions: request,
        statusCode: 409,
        data: {
          'detail':
              'Нет доступа к браузеру Google. Проверьте подключение Chromium.',
        },
      ),
    );
    expect(
      IncidentAiReplyService.errorMessage(error),
      'Нет доступа к Pulse AI. Проверьте подключение Pulse AI.',
    );
  });

  test(
    'Недоступный личный сервис не мешает выбору Pulse AI и не меняет настройки организации',
    () {
      final api = _Api.google()..settings['default_provider'] = 'auto';
      api.settings['providers'] = [
        for (final item in api.settings['providers'] as List)
          if (item['id'] != 'groq') item,
      ];
      final settings = IncidentAiSettings.fromJson(api.settings);
      expect(
        settings.initialEngine(IncidentAiEngine.groq),
        IncidentAiEngine.browser,
      );
      expect(
        settings.initialEngine(IncidentAiEngine.auto),
        IncidentAiEngine.auto,
      );
      expect(settings.toJson()['default_provider'], 'auto');
      expect(settings.toJson()['fallback_order'], _settings['fallback_order']);
    },
  );

  group('Письмо с ИИ', () {
    final editor = _key('incident_ai_reply_text');
    final refine = _key('incident_ai_refine_instruction');
    final mode = _key('incident_ai_google_mode');
    String body(WidgetTester tester) =>
        tester.widget<TextField>(editor).controller!.text;

    testWidgets('Обновление той же версии после 422 выключает диктовку и сохраняет текст', (tester) async {
      final api = _LetterApi()..draftOnly = true;
      await _open(tester, server: api, dictation: AiDictationFake());
      await _tap(tester, _openLabel);
      await _tap(tester, 'Сформировать');
      expect(find.text('Надиктовать правки'), findsOneWidget);
      await tester.enterText(editor, 'Сотрудник поправил текст');
      api.canRefine = false;
      await _tap(tester, 'Короче');
      expect(find.text('Доработка отключена.'), findsOneWidget);
      await _tap(tester, 'Обновить историю');
      expect(body(tester), 'Сотрудник поправил текст');
      expect(find.text('Надиктовать правки'), findsNothing);
      expect(find.text('Доработать'), findsNothing);
      expect(find.textContaining('только для ручной правки'), findsOneWidget);
      expect(api.requests.where((r) => r.path.endsWith('/refine')), hasLength(1));
      await _tap(tester, _accept);
      expect(_text(tester), 'Сотрудник поправил текст');
      expect(_autoSend(tester), isTrue);
      expect(option(tester, markDoneLabel).value, isTrue);
    });

    group('Диктовка', () {
      const dictate = 'Надиктовать письмо';
      const edit = 'Надиктовать правки';
      const submit = 'Сформировать письмо';
      final transcript = _key('incident_ai_dictation_text');
      String words(WidgetTester tester) =>
          tester.widget<TextField>(transcript).controller!.text;

      final initial = _key('incident_ai_instruction');
      final mic = _key('incident_ai_instruction_mic');

      Future<TestGesture> hold(WidgetTester tester, Finder target) async {
        await _settle(tester);
        await tester.ensureVisible(target);
        await _settle(tester);
        final gesture = await tester.startGesture(tester.getCenter(target));
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump();
        return gesture;
      }

      testWidgets(
        'Удержание распознаёт до отпускания, свайп вверх закрепляет правку в этом же диалоге',
        (tester) async {
          final api = _LetterApi();
          final speech = AiDictationFake();
          await _open(tester, server: api, width: 320, dictation: speech);
          await _tap(tester, _openLabel);
          final input = tester.widget<TextField>(initial).controller!;
          final first = await hold(tester, mic);
          expect(speech.starts, 1);
          expect(find.textContaining('Закрепить'), findsOneWidget);
          speech.words('Проверили');
          await tester.pump(const Duration(seconds: 1));
          expect(find.text('0:01'), findsOneWidget);
          expect(input.text, 'Проверили');
          await first.up();
          await tester.pump();
          expect(speech.stops, 1);
          expect(find.text('Сформировать'), findsNothing);
          speech.words('Проверили подвал.');
          speech.done();
          await _settle(tester);
          expect(input.text, 'Проверили подвал.');
          expect(api.history, isEmpty);
          await _tap(tester, 'Сформировать');
          expect(api.requests.last.data['extra_instruction'], input.text);
          expect(api.requests.last.data.containsKey('director_notes'), isFalse);

          final second = await hold(
            tester,
            _key('incident_ai_refine_instruction_mic'),
          );
          await second.moveBy(const Offset(0, -72));
          await second.up();
          await _settle(tester);
          expect(speech.stops, 1);
          expect(find.textContaining('Закрепить'), findsNothing);
          speech.words('Не обещай выезд');
          await _tap(tester, 'Готово');
          expect(speech.stops, 2);
          expect(api.history, hasLength(1));
          speech.words('Не обещай выезд без заявки');
          speech.done();
          await _settle(tester);
          await _tap(tester, 'Доработать');
          expect(api.requests.last.path, '$_letter/refine');
          expect(
            api.requests.last.data['instruction'],
            'Не обещай выезд без заявки',
          );
          expect(body(tester), 'Письмо №2');
          expect(_text(tester), isEmpty);
          await _tap(tester, 'Отмена');
        },
        variant: TargetPlatformVariant({
          TargetPlatform.android,
          TargetPlatform.iOS,
        }),
      );

      testWidgets(
        'В длинной диктовке видно последнюю строку, превышение лимита не обрезает слова',
        (tester) async {
          final speech = AiDictationFake();
          final api = _LetterApi();
          await _open(tester, server: api, width: 320, dictation: speech);
          await _tap(tester, _openLabel);
          await tester.ensureVisible(mic);
          await tester.tap(mic);
          await _settle(tester);
          final long =
              'Работы по заявке выполнены. ' * 40 + 'Сроки не указывай.';
          speech.words(long);
          await _settle(tester);
          final scroll = tester
              .state<ScrollableState>(
                find.descendant(of: initial, matching: find.byType(Scrollable)),
              )
              .position;
          expect(scroll.maxScrollExtent, greaterThan(0));
          expect(scroll.pixels, closeTo(scroll.maxScrollExtent, 1));
          speech.done();
          await _settle(tester);
          await _tap(tester, 'Сформировать');
          expect(
            find.text('Сократите указания до 1000 символов.'),
            findsOneWidget,
          );
          expect(api.history, isEmpty);
          final input = tester.widget<TextField>(initial).controller!;
          expect(input.text, long);
          await tester.enterText(initial, 'Сроки не указывай.');
          await _tap(tester, 'Сформировать');
          expect(
            api.requests.last.data['extra_instruction'],
            'Сроки не указывай.',
          );
          await _tap(tester, 'Отмена');
        },
      );

      testWidgets(
        'Отпускание до разрешения микрофона не запускает отложенную запись',
        (tester) async {
          final permission = Completer<void>();
          final speech = AiDictationFake()..permission = permission.future;
          final api = _LetterApi();
          await _open(tester, server: api, width: 320, dictation: speech);
          await _tap(tester, _openLabel);
          final input = tester.widget<TextField>(initial).controller!;
          input.text = 'Оставить как есть';
          final gesture = await hold(tester, mic);
          expect(find.text('Подключаем микрофон…'), findsOneWidget);
          await gesture.up();
          permission.complete();
          await _settle(tester);
          speech.words('Лишняя фраза');
          speech.done();
          await _settle(tester);
          expect(speech.cancellations, 1);
          expect(speech.stops, 0);
          expect(input.text, 'Оставить как есть');
          expect(tester.widget<TextField>(initial).readOnly, isFalse);
          expect(api.history, isEmpty);
          await _tap(tester, 'Отмена');
        },
      );

      testWidgets(
        'Свайп влево возвращает исходное выделение, повтор заменяет только выделенный фрагмент',
        (tester) async {
          final api = _LetterApi();
          final speech = AiDictationFake();
          await _open(tester, server: api, width: 320, dictation: speech);
          await _tap(tester, _openLabel);
          final input = tester.widget<TextField>(initial).controller!;
          const original = TextEditingValue(
            text: 'Работы начали вчера.',
            selection: TextSelection(baseOffset: 7, extentOffset: 13),
          );
          input.value = original;
          final first = await hold(tester, mic);
          speech.words('завершили');
          expect(input.text, 'Работы завершили вчера.');
          final delayed = speech.words;
          final end = speech.done;
          await first.moveBy(const Offset(-86, 0));
          await first.up();
          await _settle(tester);
          expect(input.value, original);
          expect(speech.cancellations, 1);
          expect(speech.stops, 0);
          await tester.ensureVisible(mic);
          await tester.tap(mic);
          await _settle(tester);
          speech.words('окончили');
          delayed('Лишняя старая запись');
          end();
          speech.done();
          await _settle(tester);
          expect(input.text, 'Работы окончили вчера.');
          expect(api.history, isEmpty);
          await _tap(tester, 'Отмена');
        },
      );

      testWidgets(
        'После отмены фразы остаётся готовый черновик, после подтверждения — новый запрос',
        (tester) async {
          final speech = AiDictationFake();
          final api = await _open(tester, dictation: speech);
          await _tap(tester, _openLabel);
          await _tap(tester, 'Сформировать');
          await tester.enterText(editor, 'Отредактированный ответ');
          await _settle(tester);
          await tester.ensureVisible(mic);
          await tester.tap(mic);
          await _settle(tester);
          speech.words('Добавь сроки');
          await tester.tap(find.byTooltip('Отменить фразу'));
          await _settle(tester);
          expect(body(tester), 'Отредактированный ответ');
          expect(api.requests, hasLength(2));
          await tester.ensureVisible(mic);
          await tester.tap(mic);
          await _settle(tester);
          speech.words('Короче');
          speech.done();
          await _settle(tester);
          expect(editor, findsNothing);
          await _tap(tester, 'Сформировать');
          expect(api.requests.last.data['extra_instruction'], 'Короче');
          expect(_text(tester), isEmpty);
        },
      );

      testWidgets(
        'Набросок и голосовая правка идут в один диалог Google',
        (tester) async {
          final api = _LetterApi()
            ..settings['ai_director_notes'] = true
            ..settings['default_provider'] = 'groq'
            ..settings['default_tone'] = 'short_resident';
          final speech = AiDictationFake();
          await _open(tester, server: api, width: 320, dictation: speech);
          await _tap(tester, _openLabel);
          expect(speech.starts, 0);
          await tester.enterText(_key('incident_ai_instruction'), 'По заявке.');
          await _tap(tester, dictate);
          expect(speech.starts, 1);
          speech.words('Мастер');
          speech.words('Мастер устранил');
          await _settle(tester);
          expect(words(tester), 'По заявке. Мастер устранил');
          await _tap(tester, submit);
          expect(speech.stops, 1);
          expect(api.requests, hasLength(1));
          speech.words('Мастер устранил течь.');
          speech.done();
          speech.done();
          await _settle(tester);
          final create = api.requests.last;
          expect(create.path, _letters);
          expect(create.data, {
            'provider': 'google_chromium',
            'tone': 'official',
            'ai_mode': true,
            'director_notes': 'По заявке. Мастер устранил течь.',
          });
          expect(create.headers['Cache-Control'], 'no-store');
          expect(create.extra[offlineBypassExtraKey], isTrue);
          expect(create.extra[offlineNoStoreExtraKey], isTrue);
          expect(create.extra[retrySkipExtraKey], isTrue);
          expect(body(tester), 'Письмо №1');
          expect(_text(tester), isEmpty);

          await tester.enterText(editor, 'Письмо с ручной правкой');
          await _tap(tester, edit);
          speech.words('Сделай тон деловым.');
          speech.done();
          await _settle(tester);
          await _tap(tester, 'Диктовать ещё');
          speech.words('Убери слово приложение.');
          await _tap(tester, 'Остановить и проверить');
          speech.done();
          await _settle(tester);
          expect(words(tester), 'Сделай тон деловым. Убери слово приложение.');
          expect(api.history, hasLength(1));
          const correction = 'Сделай тон деловым. Убери слово «приложить».';
          await tester.enterText(transcript, correction);
          await _tap(tester, 'Доработать письмо');
          expect(api.requests.last.path, '$_letter/refine');
          expect(api.requests.last.data, {
            'ai_mode': true,
            'expected_version': 1,
            'instruction': correction,
            'current_letter_text': 'Письмо с ручной правкой',
          });
          expect(
            api.requests.last.headers[_requestId],
            isNot(create.headers[_requestId]),
          );
          expect(body(tester), 'Письмо №2');
          expect(_text(tester), isEmpty);
          await _tap(tester, _accept);
          expect(_text(tester), 'Письмо №2');
          expect(_autoSend(tester), isTrue);
        },
        variant: TargetPlatformVariant({
          TargetPlatform.android,
          TargetPlatform.iOS,
        }),
      );

      testWidgets(
        'Отказ в доступе, лимит, повтор без повторного запуска микрофона',
        (tester) async {
          final api = _LetterApi()
            ..settings['ai_director_notes'] = true
            ..settings['allow_user_override'] = false
            ..timeout = true;
          final speech = AiDictationFake()..denied = 'Нет доступа к микрофону';
          await _open(tester, server: api, dictation: speech);
          await _tap(tester, _openLabel);
          await _tap(tester, dictate);
          expect(find.text(speech.denied!), findsOneWidget);
          await tester.enterText(transcript, 'а' * 4001);
          await _settle(tester);
          final send = _key('incident_ai_dictation_submit');
          expect(tester.widget<FilledButton>(send).onPressed, isNull);
          final long = 'Работы завершены. ' * 90;
          await tester.enterText(transcript, long);
          await _tap(tester, submit);
          expect(find.textContaining('Истекло время ожидания черновика'), findsOneWidget);
          final first = api.requests.last;
          expect(first.data['provider'], isNull);
          expect(first.data['director_notes'], long.trim());
          expect(words(tester).trim(), long.trim());
          expect(speech.starts, 1);
          await _tap(tester, submit);
          expect(
            api.requests.last.headers[_requestId],
            first.headers[_requestId],
          );
          expect(body(tester), 'Письмо №1');
          expect(speech.starts, 1);
          expect(find.text(long.trim()), findsNothing);
          await _tap(tester, 'v1 · Показать указания');
          expect(find.text(long.trim()), findsOneWidget);
          await _tap(tester, 'Отмена');
        },
      );

      testWidgets('Отмена и уход в фон не отправляют поздние результаты', (
        tester,
      ) async {
        final api = _LetterApi()..settings['ai_director_notes'] = true;
        final speech = AiDictationFake();
        await _open(tester, server: api, dictation: speech);
        await _tap(tester, _openLabel);
        await _tap(tester, dictate);
        speech.words('Не отправлять');
        await _tap(tester, submit);
        for (final state in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
        await _settle(tester);
        expect(speech.cancellations, 1);
        speech.done();
        expect(api.requests, hasLength(1));
        await _tap(tester, 'Диктовать ещё');
        await _tap(tester, 'Отменить диктовку');
        speech.words('Опоздавшая расшифровка');
        speech.done();
        await _settle(tester);
        expect(speech.cancellations, 2);
        expect(api.requests, hasLength(1));
        await _tap(tester, 'Сформировать');
        expect(api.requests.last.data.containsKey('director_notes'), isFalse);
        expect(api.requests.last.data['extra_instruction'], isEmpty);
        await tester.enterText(refine, 'Предыдущие указания');
        await _tap(tester, edit);
        speech.words('Случайные слова');
        await _tap(tester, 'Отменить диктовку');
        expect(
          tester.widget<TextField>(refine).controller!.text,
          'Предыдущие указания',
        );
        expect(body(tester), 'Письмо №1');
        expect(api.history, hasLength(1));
        await _tap(tester, 'Отмена');
      });

      testWidgets(
        'На прежнем сервере и при запрете смены провайдера набросок скрыт',
        (tester) async {
          final api = _LetterApi();
          await _open(tester, server: api);
          await _tap(tester, _openLabel);
          expect(find.text(dictate), findsNothing);
          await _tap(tester, 'Отмена');
          api.settings.addAll({
            'ai_director_notes': true,
            'default_provider': 'auto',
            'allow_user_override': false,
            'fallback_order': ['google_chromium', 'groq'],
          });
          await _tap(tester, _openLabel);
          expect(find.text(dictate), findsNothing);
          expect(find.text('Сформировать'), findsOneWidget);
        },
      );
    });

    testWidgets(
      'Режим ИИ сохраняется по сотруднику, переключается без потери текста и учитывается при повторе',
      (tester) async {
        final api = _LetterApi()..timeout = true;
        await _open(tester, server: api, width: 320);
        bool enabled() => tester.widget<SwitchListTile>(mode).value;
        await _tap(tester, _openLabel);
        expect(enabled(), isTrue);
        await _tap(tester, 'Сформировать');
        final create = api.requests.last;
        expect(create.data, containsPair('ai_mode', true));
        await _tap(tester, 'Режим ИИ');
        expect(enabled(), isFalse);
        expect(
          find.textContaining('ответ ИИ доступен не всегда'),
          findsOneWidget,
        );
        await _tap(tester, 'Сформировать');
        expect(api.requests.last.data, containsPair('ai_mode', false));
        expect(
          api.requests.last.headers[_requestId],
          isNot(create.headers[_requestId]),
        );
        expect(find.text('Pulse AI · обычный поиск'), findsOneWidget);
        expect(find.textContaining('к следующей правке'), findsOneWidget);
        await tester.enterText(editor, 'Сохраняем письмо');
        await tester.enterText(refine, 'Сохраняем указания');
        api.timeout = true;
        await _tap(tester, 'Доработать');
        final previous = api.requests.last;
        expect(previous.data, containsPair('ai_mode', false));
        await _tap(tester, 'Режим ИИ');
        expect(body(tester), 'Сохраняем письмо');
        expect(
          tester.widget<TextField>(refine).controller!.text,
          'Сохраняем указания',
        );
        await _tap(tester, 'Доработать');
        expect(
          api.requests.last.headers[_requestId],
          isNot(previous.headers[_requestId]),
        );
        expect(api.requests.last.data, containsPair('ai_mode', true));
        expect(find.text('Pulse AI · режим ИИ'), findsOneWidget);
        await _tap(tester, 'Режим ИИ');
        await _tap(tester, 'Отмена');
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getBool('google_ai_mode_server_7_1'), isFalse);
        await _tap(tester, _openLabel);
        expect(enabled(), isFalse);
        await _tap(tester, 'Продолжить диалог с ИИ');
        expect(enabled(), isTrue);
        await _tap(tester, 'Отмена');
        api.history.last.remove('ai_mode');
        await _tap(tester, _openLabel);
        await _tap(tester, 'Продолжить диалог с ИИ');
        expect(enabled(), isFalse);
        await _tap(tester, 'Отмена');
      },
    );

    testWidgets(
      'Переключатель виден для Авто с Google среди двух кандидатов и скрыт у остальных сервисов',
      (tester) async {
        final api = _LetterApi()
          ..settings['default_provider'] = 'auto'
          ..settings['fallback_order'] = ['groq', 'google_chromium'];
        await _open(tester, server: api);
        await _tap(tester, _openLabel);
        expect(mode, findsOneWidget);
        await _tap(tester, 'Режим ИИ');
        await _tap(tester, 'Groq');
        expect(mode, findsNothing);
        await _tap(tester, 'Сформировать');
        expect(api.requests.last.path, '/incidents/21/ai-draft-reply');
        expect(api.requests.last.data, isNot(contains('ai_mode')));
        expect(api.requests.last.headers, isNot(contains('X-AI-Wait')));
        await _tap(tester, 'Отмена');
        await _tap(tester, _openLabel);
        expect(
          tester.widget<ChoiceChip>(_key('incident_ai_engine_groq')).selected,
          isTrue,
        );
        expect(mode, findsNothing);
        await _tap(tester, 'Авто');
        expect(tester.widget<SwitchListTile>(mode).value, isFalse);
        await _tap(tester, 'Сформировать');
        expect(api.requests.last.data, containsPair('provider', 'auto'));
        expect(api.requests.last.data, containsPair('ai_mode', false));
        expect(api.requests.last.headers['X-AI-Wait'], 'manual');
        expect(api.requests.last.receiveTimeout, Duration.zero);
        await _tap(tester, 'Отмена');
      },
    );

    test(
      'Сравнение сохраняет переносы, слова и обе версии большого письма',
      () {
        for (final (before, after) in [
          ('', ''),
          ('Здравствуйте', ''),
          ('', 'Здравствуйте'),
          ('Отправим  Вам\nзавтра. 🌲', 'Отправим Вам\nв понедельник. 🌲'),
          (
            'Начало\n${'один ' * 5000}\nКонец',
            'Начало\n${'два ' * 5000}\nКонец',
          ),
          ('Было\n' * 6000, 'Стало\n' * 5000),
        ]) {
          final diff = compareLetters(before, after);
          String without(LetterChange kind) =>
              diff.where((p) => p.change != kind).map((p) => p.text).join();
          expect(without(LetterChange.added), before);
          expect(without(LetterChange.removed), after);
          if (before.length > 20000) expect(diff.length, lessThanOrEqualTo(4));
        }
        expect(compareLetters('В срок до мая', 'В срок до июня'), [
          (change: LetterChange.same, text: 'В срок до '),
          (change: LetterChange.removed, text: 'мая'),
          (change: LetterChange.added, text: 'июня'),
        ]);
      },
    );

    testWidgets('Сравнение сохранённых версий не меняет ручную правку', (
      tester,
    ) async {
      await _open(tester, server: _LetterApi(), width: 320);
      await _tap(tester, _openLabel);
      await _tap(tester, 'Сформировать');
      expect(find.textContaining('Сравнить v'), findsNothing);
      await _tap(tester, 'Короче');
      await tester.enterText(editor, 'Собственный текст');
      final diff = _key('incident_ai_letter_diff');
      expect(diff, findsNothing);
      await _tap(tester, 'Сравнить v2 с v1');
      final span = tester.widget<Text>(diff).textSpan! as TextSpan;
      final parts = span.children!.cast<TextSpan>();
      expect(parts.map((s) => s.text), ['Письмо ', '№1', '№2']);
      expect(parts[1].style?.decoration, TextDecoration.lineThrough);
      expect(parts[2].style?.decoration, TextDecoration.underline);
      expect(parts[2].style?.color, isNot(parts[1].style?.color));
      expect(body(tester), 'Собственный текст');
      await _tap(tester, 'Сравнить v2 с v1');
      expect(diff, findsNothing);
      await _tap(tester, _accept);
      expect(_text(tester), 'Собственный текст');
    });

    testWidgets('На 320 px правки, откат, продолжение и вставка без отправки', (
      tester,
    ) async {
      final api = _LetterApi()..settings['mask_pii'] = false;
      await _open(tester, server: api, width: 320);
      await _tap(tester, _openLabel);
      await tester.enterText(
        _key('incident_ai_instruction'),
        'Ответить по существу',
      );
      await _tap(tester, 'Сформировать');
      expect(api.requests.last.path, _letters);
      expect(body(tester), 'Письмо №1');
      expect(
        find.textContaining('Сервер хранит историю и маскирует'),
        findsOneWidget,
      );
      expect(find.textContaining('Комментарий №1'), findsOneWidget);
      expect(find.text('Короче'), findsOneWidget);
      expect(find.text(_suggestion), findsOneWidget);
      expect(find.textContaining('Не вставлять'), findsNothing);
      expect(_text(tester), isEmpty);

      await tester.enterText(editor, 'Первая ручная правка');
      await _tap(tester, _suggestion);
      expect(api.requests.last.path, '$_letter/refine');
      expect(api.requests.last.data, {
        'ai_mode': true,
        'expected_version': 1,
        'instruction': _suggestion,
        'current_letter_text': 'Первая ручная правка',
      });
      expect(body(tester), 'Письмо №2');
      expect(find.textContaining('ИИ не отделил письмо'), findsOneWidget);
      expect(find.textContaining('С учётом ручных правок'), findsOneWidget);
      await _tap(tester, 'v1');
      expect(body(tester), 'Первая ручная правка');
      await _tap(tester, 'Вернуть v1 без ручных правок');
      expect(body(tester), 'Письмо №1');
      await tester.enterText(refine, 'Сократи второй абзац');
      await _tap(tester, 'Доработать');
      expect(api.requests.last.data, {
        'ai_mode': true,
        'expected_version': 2,
        'instruction': 'Сократи второй абзац',
        'current_letter_text': 'Письмо №1',
      });
      expect(body(tester), 'Письмо №3');
      expect(find.textContaining('ИИ не отделил письмо'), findsNothing);
      final requests = api.requests.skip(1).toList();
      for (final header in [_verificationHeader, _requestId]) {
        expect(requests.map((r) => r.headers[header]).toSet(), hasLength(3));
      }
      for (final r in requests) {
        expect(Uuid.isValidUUID(fromString: r.headers[_requestId]), isTrue);
        expect(r.headers['X-AI-Wait'], 'manual');
        expect(r.receiveTimeout, Duration.zero);
      }
      await _tap(tester, 'Отмена');
      expect(api.requests.last.path, '$_letter/close');
      expect(api.requests.last.headers, isNot(contains('X-AI-Wait')));
      expect(api.requests.last.receiveTimeout, const Duration(seconds: 8));
      expect(_text(tester), isEmpty);
      final prefs = await SharedPreferences.getInstance();
      final keys = prefs.getKeys().where((k) => k.startsWith('ai_letter_'));
      expect(keys, ['ai_letter_server_7_1_21_gis']);
      expect(prefs.getString(keys.single), _sessionId);
      await _tap(tester, _openLabel);
      await _tap(tester, 'Продолжить диалог с ИИ');
      expect(api.requests.last.method, 'GET');
      expect(api.requests.last.path, _letter);
      expect(api.requests.last.headers, isNot(contains('X-AI-Wait')));
      expect(body(tester), 'Письмо №3');
      await _tap(tester, 'История изменений (3)');
      expect(find.textContaining('Комментарий №1'), findsOneWidget);
      expect(find.textContaining('Комментарий №2'), findsOneWidget);
      await _tap(tester, 'v2');
      await _tap(tester, 'До правки ИИ');
      expect(body(tester), 'Первая ручная правка');
      await _tap(tester, 'Вернуть v2 без ручных правок');
      expect(body(tester), 'Письмо №2');
      await tester.enterText(editor, 'Итоговое письмо');
      await _tap(tester, _accept);
      expect(api.requests.last.path, '$_letter/close');
      expect(_text(tester), 'Итоговое письмо');
      expect(_autoSend(tester), isTrue);
      for (final r in api.requests) {
        expect(r.headers['Cache-Control'], 'no-store');
        expect(r.extra[offlineBypassExtraKey], isTrue);
        expect(r.extra[offlineNoStoreExtraKey], isTrue);
        expect(r.extra[offlineSkipFallbackExtraKey], isTrue);
        expect(r.extra[retrySkipExtraKey], isTrue);
      }
    });

    testWidgets('Таймаут сохраняет текст и ключ повтора генерации и правки', (
      tester,
    ) async {
      final api = _LetterApi()..timeout = true;
      await _open(tester, server: api);
      await _tap(tester, _openLabel);
      await _tap(tester, 'Сформировать');
      final generation = api.requests.last;
      expect(find.textContaining('Истекло время ожидания черновика'), findsOneWidget);
      expect(find.textContaining('Генерация ещё не запускалась'), findsNothing);
      expect(
        api.requests.where((r) => r.method == 'POST' && r.path == _letters),
        hasLength(1),
      );
      await _tap(tester, 'Повторить');
      expect(
        api.requests.last.headers[_requestId],
        generation.headers[_requestId],
      );
      await tester.enterText(editor, 'Новая версия');
      api.timeout = true;
      await _tap(tester, 'Короче');
      expect(body(tester), 'Новая версия');
      expect(find.textContaining('Сервис не успел ответить'), findsOneWidget);
      final previous = api.requests.last;
      await _tap(tester, 'Повторить');
      expect(
        api.requests.last.headers[_requestId],
        previous.headers[_requestId],
      );
      expect(
        api.requests.last.headers[_verificationHeader],
        isNot(previous.headers[_verificationHeader]),
      );
      expect(api.requests.last.data, previous.data);
      expect(body(tester), 'Письмо №2');
      api.timeout = true;
      await tester.enterText(editor, 'Сохранить даже после обновления');
      await _tap(tester, 'Мягче');
      final retry = api.requests.last;
      await _tap(tester, 'Обновить историю');
      expect(body(tester), 'Сохранить даже после обновления');
      await _tap(tester, 'Доработать');
      expect(api.requests.last.headers[_requestId], retry.headers[_requestId]);
      expect(body(tester), 'Письмо №3');
      await _tap(tester, 'Отмена');
    });

    testWidgets(
      'Отмена, блокировка повторной отправки и правки во время генерации',
      (tester) async {
        final api = _LetterApi();
        await _open(tester, server: api);
        await _tap(tester, _openLabel);
        await _tap(tester, 'Сформировать');
        api.wait = Completer<void>();
        await tester.ensureVisible(find.text('Мягче'));
        await tester.tap(find.text('Мягче'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        final pending = api.requests.last;
        expect(pending.path, '$_letter/refine');
        expect(tester.widget<SwitchListTile>(mode).onChanged, isNull);
        expect(find.text('ИИ дорабатывает письмо…'), findsOneWidget);
        expect(
          tester
              .widget<ActionChip>(find.widgetWithText(ActionChip, 'Короче'))
              .onPressed,
          isNull,
        );
        expect(find.text(_accept), findsNothing);
        expect(find.text('Выйти'), findsOneWidget);
        await tester.ensureVisible(find.text('Остановить'));
        await tester.tap(find.text('Остановить'));
        api.wait!.complete();
        await _settle(tester);
        expect(pending.cancelToken?.isCancelled, isTrue);
        expect(body(tester), 'Письмо №1');
        expect(find.text('Запрос отменён.'), findsOneWidget);
        api.wait = Completer<void>();
        await tester.ensureVisible(find.text('Повторить'));
        await tester.tap(find.text('Повторить'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          api.requests.last.headers[_requestId],
          pending.headers[_requestId],
        );
        await tester.enterText(editor, 'Правка во время генерации');
        api.wait!.complete();
        await _settle(tester);
        expect(body(tester), 'Правка во время генерации');
        await _tap(tester, 'v2');
        expect(body(tester), 'Письмо №2');
        await _tap(tester, 'v1');
        expect(body(tester), 'Правка во время генерации');
        await _tap(tester, 'Отмена');
      },
    );

    testWidgets(
      'Проверка Pulse AI при доработке использует идентификатор нового запроса',
      (tester) async {
        final api = _LetterApi();
        await _open(tester, server: api);
        await _tap(tester, _openLabel);
        await _tap(tester, 'Сформировать');
        api.wait = Completer<void>();
        await tester.ensureVisible(find.text('Короче'));
        await tester.tap(find.text('Короче'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await pumpVerificationUntil(
          tester,
          () => find.text('Проверка Pulse AI').evaluate().isNotEmpty,
        );
        final request = api.requests.firstWhere(
          (r) => r.path == '$_letter/refine',
        );
        expect(api.requests.last.path, _verification);
        expect(
          api.requests.last.data,
          containsPair('request_id', request.headers[_verificationHeader]),
        );
        api.wait!.complete();
        await _settle(tester);
        expect(body(tester), 'Письмо №2');
        expect(find.text('Проверка Pulse AI'), findsNothing);
        await _tap(tester, 'Отмена');
      },
    );

    testWidgets(
      'Конфликт версий загружает историю и оставляет ручную правку доступной',
      (tester) async {
        final api = _LetterApi();
        await _open(tester, server: api);
        await _tap(tester, _openLabel);
        await _tap(tester, 'Сформировать');
        await tester.enterText(editor, 'Моя правка');
        api.history.add({
          ...api.history.single,
          'version': 2,
          'letter_text': 'Другой ответ',
        });
        await _tap(tester, 'Мягче');
        expect(body(tester), 'Моя правка');
        expect(find.text('Обновите историю'), findsOneWidget);
        await _tap(tester, 'Обновить историю');
        expect(body(tester), 'Другой ответ');
        await _tap(tester, 'v1');
        expect(body(tester), 'Моя правка');
        await _tap(tester, 'Доработать');
        expect(api.requests.last.data, containsPair('expected_version', 2));
        expect(body(tester), 'Письмо №3');
        await _tap(tester, 'Отмена');
      },
    );

    testWidgets(
      'Авто с ответом другого провайдера сохраняет одноразовый сценарий',
      (tester) async {
        final api = _LetterApi()
          ..settings['default_provider'] = 'auto'
          ..settings['fallback_order'] = ['groq', 'google_chromium']
          ..fallback = true;
        await _open(tester, server: api);
        await _tap(tester, _openLabel);
        await _tap(tester, 'Авто');
        await _tap(tester, 'Сформировать');
        await _tap(tester, 'Вставить');
        expect(api.requests.last.path, _letters);
        expect(_text(tester), _draft);
        expect(api.history, isEmpty);
      },
    );
  });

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
    'Проверка Pulse AI обновляет картинку без пустого кадра и переноса нажатия',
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
      expect(api.requests.first.headers, isNot(contains('X-AI-Wait')));
      expect(draft.headers['X-AI-Wait'], 'manual');
      expect(draft.receiveTimeout, Duration.zero);
      expect(
        draft.connectTimeout,
        kIsWeb ? Duration.zero : const Duration(seconds: 12),
      );
      expect((draft.data as Map)['provider'], 'google_chromium');
      expect(draft.data, isNot(contains('ai_mode')));
      expect(_key('incident_ai_google_mode'), findsNothing);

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
        expect(call.headers, isNot(contains('X-AI-Wait')));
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
        () => find.text('Проверка Pulse AI').evaluate().isEmpty,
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

  for (final cancel in [false, true]) {
    testWidgets(
      cancel
          ? 'После начала потока Google кнопка «Выйти» закрывает соединение'
          : 'Черновик Google приходит через несколько минут после начала потока',
      (tester) async {
        final stream = StreamController<Uint8List>();
        final api = _Api.google()
          ..verification = null
          ..draftStream = stream.stream;
        await _open(tester, server: api, text: _initialText);
        await _startPending(tester, api);
        final request = api.requests.last;
        stream.add(utf8.encode('\n'));
        await tester.pump(const Duration(minutes: 3));
        expect(stream.hasListener, isTrue);
        expect(request.cancelToken!.isCancelled, isFalse);
        if (cancel) {
          await tester.ensureVisible(find.text('Выйти'));
          await tester.tap(find.text('Выйти'));
          await _settle(tester);
          expect(request.cancelToken!.isCancelled, isTrue);
          expect(stream.hasListener, isFalse);
          expect(find.byType(BottomSheet), findsNothing);
          expect(_text(tester), _initialText);
        } else {
          stream.add(
            utf8.encode(
              ' {"draft_text":"$_draft","provider_used":"google_chromium"}',
            ),
          );
          unawaited(stream.close());
          await _settle(tester);
          expect(find.text(_draft), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('«Выйти» закрывает проверку Pulse AI и прерывает оба запроса', (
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
    expect(draft.headers['X-AI-Wait'], 'manual');
    await tester.pump(const Duration(seconds: 1));
    await pumpVerificationUntil(
      tester,
      () => find.text('Проверка Pulse AI').evaluate().isNotEmpty,
    );
    api.waitVerification = Completer<void>();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 2));
    expect(api.requests, hasLength(4));
    final status = api.requests.last;
    await tester.tap(find.text('Выйти'));
    await _settle(tester);
    expect(draft.cancelToken?.isCancelled, isTrue);
    expect(status.cancelToken?.isCancelled, isTrue);
    api.waitVerification!.complete();
    api.wait!.complete();
    await tester.pump(const Duration(seconds: 2));
    await _settle(tester);
    expect(api.requests, hasLength(4));
    expect(find.text('Проверка Pulse AI'), findsNothing);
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
      expect(find.text('Проверка Pulse AI'), findsNothing);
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
        () => find.text('Проверка Pulse AI').evaluate().isEmpty,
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
      expect(find.text('Проверка Pulse AI'), findsNothing);
      expect(find.text(_draft), findsOneWidget);
      expect(api.requests.last.cancelToken?.isCancelled, isTrue);
    },
  );

  testWidgets(
    'Авто не запрашивает проверку, если Google идёт третьим или дальше',
    (tester) async {
      final api = _Api.google()
        ..settings['default_provider'] = 'auto'
        ..settings['allow_user_override'] = false;
      await _open(tester, server: api);
      await _startPending(tester, api);
      await tester.pump(const Duration(seconds: 3));
      expect(api.requests, hasLength(2));
      expect(api.requests.last.headers, isNot(contains(_verificationHeader)));
      expect(api.requests.last.headers, isNot(contains('X-AI-Wait')));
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
      expect(find.text('Проверка Pulse AI'), findsNothing);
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
        [false, true, true, true, true],
      );
      await _tap(tester, 'Pulse AI');
      expect(find.text('Pulse AI отключён администратором'), findsOneWidget);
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
      expect(_autoSend(tester), isTrue);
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
        expect(
          request.receiveTimeout,
          Duration(seconds: request.method == 'GET' ? 10 : 70),
        );
        expect(request.headers, isNot(contains('X-AI-Wait')));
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
      expect(_autoSend(tester), isTrue);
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
      expect(_autoSend(tester), isTrue);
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
      expect(_autoSend(tester), isTrue);
      expect(api.requests.map((r) => r.method), ['GET', 'POST', 'POST']);
      expect(tester.takeException(), isNull);
    },
  );

  for (final manual in [false, true]) {
    testWidgets(
      'Вставка ИИ сохраняет оба флага ГИС (изменены вручную: $manual)',
      (tester) async {
        final api = await _open(tester);
        const done = 'Отметить обращение исполненным';
        const automatic = 'Отправить ответ заявителю автоматически';
        bool marked() => tester
            .widget<SwitchListTile>(find.widgetWithText(SwitchListTile, done))
            .value;
        expect(marked(), isTrue);
        expect(_autoSend(tester), isTrue);
        if (manual) {
          await _tap(tester, done);
          await _tap(tester, automatic);
        }
        await _insert(tester);
        expect(_text(tester), _draft);
        expect(marked(), !manual);
        expect(_autoSend(tester), !manual);
        expect(api.requests.map((r) => r.method), ['GET', 'POST']);
      },
    );
  }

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
      expect(_autoSend(tester), isTrue);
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
    'Полноэкранный чат, Pulse AI по умолчанию и ручная правка без отправки',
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
      expect(find.textContaining(RegExp('Google|Chromium')), findsNothing);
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
      expect(find.textContaining('Черновик готов (Pulse AI)'), findsOneWidget);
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
      expect(_autoSend(tester), isTrue);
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
      expect(_autoSend(tester), isTrue);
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
    expect(_key('incident_ai_auto_appeal_brief'), findsNothing);
    expect(api.requests, isEmpty);
  });

  testWidgets('Настройки учитывают серверный can_configure', (tester) async {
    final api = _Api()
      ..settings['gigachat_key_configured'] = true
      ..settings['auto_appeal_brief'] = true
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
    expect(_key('incident_ai_auto_appeal_brief'), findsNothing);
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
    'Администратор включает и отключает разбор новых обращений ГИС ЖКХ',
    (tester) async {
      final api = _Api.google()
        ..settings['auto_appeal_brief'] = false
        ..settings['default_provider'] = 'groq'
        ..settings['mask_pii'] = false;
      await _open(
        tester,
        width: 320,
        server: api,
        rights: _permission.copyWith(isAdmin: true),
        page: const IncidentAiSettingsScreen(),
      );
      final toggle = _key('incident_ai_auto_appeal_brief');
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      expect(find.textContaining('архив не отправляется'), findsOneWidget);
      expect(
        find.textContaining('один запрос в режим ИИ Google через Chromium'),
        findsOneWidget,
      );
      expect(
        find.textContaining('маскировка обязательна'),
        findsOneWidget,
      );
      await _tap(tester, 'Определять тему и суть с Pulse AI');
      expect(api.requests.single.method, 'GET');
      await _tap(tester, 'Сохранить настройки');
      expect(api.requests.last.data['auto_appeal_brief'], isTrue);
      expect(api.requests.last.data['mask_pii'], isFalse);
      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
      await _tap(tester, 'Определять тему и суть с Pulse AI');
      await _tap(tester, 'Сохранить настройки');
      expect(api.requests.last.data['auto_appeal_brief'], isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'При запрете смены провайдера для авторазбора нужен явный выбор Pulse AI',
    (tester) async {
      final api = _Api.google()
        ..settings['auto_appeal_brief'] = false
        ..settings['allow_user_override'] = false
        ..settings['default_provider'] = 'auto'
        ..settings['fallback_order'] = ['google_chromium'];
      await _open(
        tester,
        server: api,
        rights: _permission.copyWith(isAdmin: true),
        page: const IncidentAiSettingsScreen(),
      );
      final toggle = _key('incident_ai_auto_appeal_brief');
      expect(tester.widget<SwitchListTile>(toggle).onChanged, isNull);
      expect(find.textContaining('выберите Pulse AI сервисом'), findsOneWidget);
      await _tap(tester, 'Pulse AI');
      await _tap(tester, 'Определять тему и суть с Pulse AI');
      await _tap(tester, 'Сохранить настройки');
      expect(api.requests.last.data['auto_appeal_brief'], isTrue);
      expect(api.requests.last.data['default_provider'], 'google_chromium');
      await _tap(tester, 'Авто');
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      expect(
        find.textContaining('разбор через Google отключится'),
        findsOneWidget,
      );
      await _tap(tester, 'Сохранить настройки');
      expect(api.requests.last.data['auto_appeal_brief'], isFalse);
    },
  );

  testWidgets('Недоступный Pulse AI можно отключить для разбора обращений', (
    tester,
  ) async {
    final api = _Api()..settings['auto_appeal_brief'] = true;
    await _open(
      tester,
      server: api,
      rights: _permission.copyWith(isAdmin: true),
      page: const IncidentAiSettingsScreen(),
    );
    final toggle = _key('incident_ai_auto_appeal_brief');
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    await _tap(tester, 'Определять тему и суть с Pulse AI');
    expect(tester.widget<SwitchListTile>(toggle).onChanged, isNull);
    await _tap(tester, 'Сохранить настройки');
    expect(api.requests.last.data['auto_appeal_brief'], isFalse);
  });

  testWidgets('Администратор выбирает режим разбора сложных вопросов', (
    tester,
  ) async {
    final api = _Api()..settings['pulse_query_llm_mode'] = 'off';
    await _open(
      tester,
      width: 320,
      server: api,
      rights: _permission.copyWith(isAdmin: true),
      page: const IncidentAiSettingsScreen(),
    );
    await _tap(tester, 'Без модели');
    expect(find.text('Режим ИИ Google · автоматически'), findsNothing);
    await _tap(tester, 'Внешний сервис Gemini');
    expect(api.requests.single.method, 'GET');
    expect(find.textContaining('Записи и результаты расчётов'), findsOneWidget);
    await _tap(tester, 'Сохранить настройки');
    expect(api.requests.last.path, '/incidents/ai/settings');
    expect(api.requests.last.data['pulse_query_llm_mode'], 'external');
    await _tap(tester, 'Внешний сервис Gemini');
    await _tap(tester, 'Локальная модель Ollama');
    await _tap(tester, 'Сохранить настройки');
    expect(api.requests.last.data['pulse_query_llm_mode'], 'local');
  });

  testWidgets(
    'Администратор разрешает и отключает автоматическую переформулировку',
    (tester) async {
      final api = _Api()
        ..settings['pulse_query_llm_mode'] = 'off'
        ..settings['pulse_query_chromium'] = true;
      await _open(
        tester,
        width: 320,
        server: api,
        rights: _permission.copyWith(isAdmin: true),
        page: const IncidentAiSettingsScreen(),
      );
      const label = 'Режим ИИ Google · автоматически';
      await _tap(tester, 'Без модели');
      await _tap(tester, label);
      expect(find.textContaining('автоматически отправит'), findsOneWidget);
      expect(
        find.textContaining('Цифры и записи из базы не передаются'),
        findsOneWidget,
      );
      expect(api.requests.single.method, 'GET');
      await _tap(tester, 'Сохранить настройки');
      expect(api.requests.last.data['pulse_query_llm_mode'], 'chromium');
      expect(api.requests.last.data, isNot(contains('pulse_query_chromium')));
      await _tap(tester, label);
      await _tap(tester, 'Без модели');
      await _tap(tester, 'Сохранить настройки');
      expect(api.requests.last.data['pulse_query_llm_mode'], 'off');
    },
  );

  testWidgets(
    'Настройки на 320 px, смена порядка, моделей, стиля, флагов, PUT только изменяемых полей',
    (tester) async {
      final api = await _open(
        tester,
        width: 320,
        rights: _permission.copyWith(isAdmin: true),
        page: const IncidentAiSettingsScreen(),
      );
      expect(find.text('Pulse AI отключён администратором'), findsOneWidget);
      expect(find.text('4. Pulse AI'), findsOneWidget);
      expect(_key('incident_ai_auto_appeal_brief'), findsNothing);
      expect(find.textContaining(RegExp('Google|Chromium')), findsNothing);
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
        find.textContaining('внешнему сервису без маскировки'),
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
        find.textContaining('Поиск Pulse AI передаёт запрос внешнему сервису'),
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
        find.textContaining('Поиск Pulse AI передаёт запрос внешнему сервису'),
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
