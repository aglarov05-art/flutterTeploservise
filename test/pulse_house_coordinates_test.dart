import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/ai_analytics_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/incident_dictation.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/pulse_intent.dart';
import 'package:teploservice_flutter/services/retry_interceptor.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';

import 'ai_dictation_fake.dart';

const _path = '/ai-reports/house-coordinates';
const _intent = '$_path/intent';
const _understand = 'Понять поручение с Pulse AI';
const _freeText =
    'Хочу, чтобы все наши многоэтажки появились на карте там, где они стоят';
const _command = 'Заполни координаты всех домов организации через 2ГИС';
const _start = 'Найти и записать координаты';

class _Server {
  final requests = <RequestOptions>[];
  Iterable<RequestOptions> get writes => requests.where(
    (request) => request.method == 'POST' && request.path != _intent,
  );
  bool available = true;
  bool hasReports = true;
  bool supportsIntent = true;
  bool recordSearch = false;
  bool offline = false;
  String intent = 'house_coordinates';
  bool pending = false;
  RequestInterceptorHandler? pendingHandler;
  int? intentError;
  String city = '';
  Map<String, dynamic>? job;
  int? startError;

  void handle(RequestOptions request, RequestInterceptorHandler handler) {
    requests.add(request);
    if (request.path == '/ai-reports/catalog') {
      handler.resolve(
        Response(
          requestOptions: request,
          statusCode: 200,
          data: {
            'today': '2026-12-17',
            'organization_function': 'both',
            'assistant': true,
            'direct': true,
            if (available) 'house_coordinates': true,
            if (supportsIntent) 'house_coordinate_intent': true,
            if (recordSearch) 'record_search': true,
            'reports': [
              if (hasReports)
                {
                  'kind': 'houses',
                  'title': 'Дома',
                  'description': 'Показатели',
                  'monthly': false,
                  'can_filter': true,
                  'rights': [
                    ['saved_location.read'],
                  ],
                },
            ],
          },
        ),
      );
      return;
    }
    if (request.path == _intent) {
      expect(request.method, 'POST');
      if (pending) {
        pendingHandler = handler;
      } else if (intentError case final code?) {
        handler.reject(
          DioException.badResponse(
            statusCode: code,
            requestOptions: request,
            response: Response(requestOptions: request, statusCode: code),
          ),
        );
      } else {
        handler.resolve(
          Response(
            requestOptions: request,
            data: {
              'intent': intent,
              'overwrite': true,
              'city': 'Фальшивый город',
            },
            statusCode: 200,
          ),
        );
      }
      return;
    }
    if (request.method == 'POST' && request.path == _path) {
      job = {
        'id': 'job-10',
        'status': 'running',
        'city': request.data['city'],
        'overwrite': request.data['overwrite'],
        'total': 3,
        'processed': 0,
        'saved': 0,
        'skipped': 0,
        'errors': 0,
        'issues': [],
      };
      if (startError case final code?) {
        handler.reject(
          DioException.badResponse(
            statusCode: code,
            requestOptions: request,
            response: Response(requestOptions: request, statusCode: code),
          ),
        );
        return;
      }
    } else if (request.method == 'POST' &&
        request.path == '$_path/job-10/cancel') {
      job!['status'] = 'cancelled';
    } else {
      expect(request.method, 'GET');
      expect(request.path, _path);
    }
    handler.resolve(
      Response(
        requestOptions: request,
        statusCode: request.method == 'POST' && request.path == _path
            ? 202
            : 200,
        data: {if (request.method == 'GET') 'default_city': city, 'job': job},
      ),
    );
  }
}

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label);
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _type(WidgetTester tester, String text) async {
  await tester.enterText(find.byKey(const ValueKey('pulse_question')), text);
  await tester.pumpAndSettle();
}

Future<void> _open(
  WidgetTester tester,
  _Server server, {
  bool canEdit = true,
  AiDictationFake? speech,
}) async {
  tester.view.physicalSize = const Size(340, 620);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final dio = Dio()
    ..interceptors.add(InterceptorsWrapper(onRequest: server.handle));
  addTearDown(dio.close);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        dioProvider.overrideWithValue(dio),
        if (speech != null) incidentDictationProvider.overrideWithValue(speech),
        isOfflineProvider.overrideWith((_) => server.offline),
        permissionStateProvider.overrideWithBuild(
          (_, _) => PermissionSnapshot(
            isLoaded: true,
            isAdmin: server.recordSearch,
            permissions: {
              'saved_location.read': true,
              'saved_location.update': canEdit,
              'scope.all_objects': true,
            },
          ),
        ),
      ],
      child: const MaterialApp(home: AiAnalyticsScreen()),
    ),
  );
  await tester.pumpAndSettle();
  await _tap(tester, 'Pulse AI');
}

void main() {
  testWidgets(
    'Произвольная фраза уходит только по кнопке, Pulse AI может лишь открыть настройки',
    (tester) async {
      final server = _Server()..city = 'Каспийск';
      await _open(tester, server);
      expect(find.text(_understand), findsNothing);
      expect(isPulseHouseCoordinates(_freeText), isFalse);
      await _type(tester, _freeText);
      expect(find.textContaining('фразу после маскировки'), findsOneWidget);
      expect(
        find.textContaining('Карточки останутся без изменений'),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 10));
      expect(server.requests, hasLength(1));
      await _tap(tester, _understand);
      expect(server.requests.map((r) => r.path), [
        '/ai-reports/catalog',
        _intent,
        _path,
      ]);
      final request = server.requests[1];
      expect(request.data, {'question': _freeText});
      expect(request.receiveTimeout, const Duration(seconds: 165));
      expect(request.headers, isNot(contains('X-AI-Wait')));
      expect(request.extra[offlineBypassExtraKey], isTrue);
      expect(request.extra[offlineNoStoreExtraKey], isTrue);
      expect(request.extra[offlineSkipFallbackExtraKey], isTrue);
      expect(request.extra[retrySkipExtraKey], isTrue);
      expect(request.headers['Cache-Control'], 'no-store');
      expect(server.writes, isEmpty);
      expect(find.text('Каспийск'), findsOneWidget);
      expect(find.text('Фальшивый город'), findsNothing);
      expect(find.textContaining('включая снятые с баланса'), findsOneWidget);
      expect(find.textContaining('Только дома без координат'), findsOneWidget);
      expect(find.text(_start), findsOneWidget);
    },
  );

  testWidgets('Диктовка без ключевых слов, уточнение и другое поручение', (
    tester,
  ) async {
    final server = _Server()..intent = 'clarify';
    final speech = AiDictationFake();
    await _open(tester, server, speech: speech);
    await tester.tap(find.byKey(const ValueKey('pulse_question_mic')));
    await tester.pump();
    speech.words(_freeText);
    speech.done();
    await tester.pumpAndSettle();
    expect(server.requests, hasLength(1));
    await _tap(tester, _understand);
    expect(server.requests.last.data, {'question': _freeText});
    expect(find.textContaining('Уточните, хотите ли вы'), findsOneWidget);
    await _type(tester, 'Покажи задолженность');
    expect(find.textContaining('Уточните, хотите ли вы'), findsNothing);
    server.intent = 'other';
    await _tap(tester, _understand);
    expect(find.textContaining('Pulse AI не распознал запрос'), findsOneWidget);
    expect(find.text(_start), findsNothing);
    expect(server.requests, hasLength(3));
    expect(server.writes, isEmpty);
  });

  testWidgets(
    'Поиск по базе и ручной выбор темы обходят распознавание поручения',
    (tester) async {
      final server = _Server()..recordSearch = true;
      await _open(tester, server);
      await _type(tester, _freeText);
      expect(find.text(_understand), findsOneWidget);
      await _tap(tester, 'Поиск по базе');
      expect(find.text(_understand), findsNothing);
      expect(find.text('Найти в базе'), findsOneWidget);
      await _tap(tester, 'Автоподбор');
      await _tap(tester, 'Автоподбор по вопросу · до трёх доступных тем');
      await _tap(tester, 'Дома');
      expect(find.text(_understand), findsNothing);
      await _tap(tester, 'Подобрать по вопросу');
      expect(find.text(_understand), findsOneWidget);
      await _tap(tester, 'Одна тема с ручным выбором дат и объекта');
      expect(find.text(_understand), findsNothing);
      expect(server.requests, hasLength(1));
    },
  );

  testWidgets('У старого сервера остаются локальные команды домов', (
    tester,
  ) async {
    final server = _Server()..supportsIntent = false;
    await _open(tester, server);
    await _type(tester, _command);
    expect(find.text(_understand), findsNothing);
    expect(find.text('Настроить поиск координат'), findsOneWidget);
    expect(server.requests, hasLength(1));
  });

  testWidgets('Ошибка сети и неизвестный ответ оставляют форму ввода', (
    tester,
  ) async {
    final server = _Server()..intentError = 504;
    await _open(tester, server);
    await _type(tester, _command);
    await _tap(tester, _understand);
    expect(find.textContaining('Сервис не успел ответить'), findsOneWidget);
    expect(server.requests, hasLength(2));
    server.intentError = null;
    server.intent = 'start';
    await _tap(tester, _understand);
    expect(find.text('Некорректный ответ сервера.'), findsOneWidget);
    expect(find.text('Настроить поиск координат'), findsOneWidget);
    expect(server.requests, hasLength(3));
    expect(server.writes, isEmpty);
  });

  for (final change in ['Отмена', 'Смена организации', 'Потеря сети']) {
    testWidgets('$change исключает переход по запоздалому ответу', (
      tester,
    ) async {
      final server = _Server()..pending = true;
      await _open(tester, server);
      await _type(tester, _freeText);
      await _tap(tester, _understand);
      final request = server.requests.last;
      final container = ProviderScope.containerOf(
        tester.element(find.text('Отменить запрос')),
        listen: false,
      );
      if (change == 'Отмена') {
        await _tap(tester, 'Отменить запрос');
        await _type(tester, 'Совсем другой вопрос');
      } else if (change == 'Смена организации') {
        container.read(currentOrganizationProvider.notifier).set(42);
      } else {
        server.offline = true;
        container.invalidate(isOfflineProvider);
      }
      await tester.pumpAndSettle();
      expect(request.cancelToken!.isCancelled, isTrue);
      server.pendingHandler!.resolve(
        Response(
          requestOptions: request,
          statusCode: 200,
          data: {'intent': 'house_coordinates'},
        ),
      );
      await tester.pumpAndSettle();
      expect(server.requests.where((r) => r.path == _path), isEmpty);
      expect(find.text(_start), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  test('Команда на всю организацию отличается от вопроса об одном доме', () {
    for (final question in [
      _command,
      'Внеси широту и долготу в карточки домов',
      'Занеси координаты всех домов в базу',
      'Найди координаты по всем адресам',
      'Координаты домов',
    ]) {
      expect(isPulseHouseCoordinates(question), isTrue, reason: question);
    }
    for (final question in [
      'Покажи список домов без координат',
      'Найди дома без координат',
      'Найди координаты дома на Студенческой, 34',
      'Заполни карточки домов',
      'Найди координаты котельных',
    ]) {
      expect(isPulseHouseCoordinates(question), isFalse, reason: question);
    }
  });

  testWidgets(
    'Поручение открывает настройки, запуск отправляет только параметры',
    (tester) async {
      final server = _Server();
      await _open(tester, server);
      await tester.enterText(
        find.byKey(const ValueKey('pulse_question')),
        _command,
      );
      await tester.pumpAndSettle();
      expect(find.text('Спросить Pulse AI'), findsNothing);
      expect(server.requests, hasLength(1));
      await _tap(tester, 'Настроить поиск координат');
      expect(server.requests.last.path, _path);
      expect(server.writes, isEmpty);
      expect(
        find.textContaining(
          'Pulse AI передаст во внешний сервис только адреса домов',
        ),
        findsOneWidget,
      );
      expect(find.textContaining(RegExp('Google|Chromium')), findsNothing);
      expect(find.textContaining('проверит, один ли это дом'), findsOneWidget);
      expect(
        find.textContaining('При сомнениях координаты не изменятся'),
        findsOneWidget,
      );
      expect(find.textContaining('не более чем на 30 м'), findsOneWidget);
      expect(find.textContaining('API 2ГИС'), findsOneWidget);
      expect(find.textContaining('Только дома без координат'), findsOneWidget);
      await tester.enterText(find.byType(TextField), ' Махачкала ');
      await _tap(tester, _start);
      expect(server.writes.single.data, {
        'city': 'Махачкала',
        'overwrite': false,
      });
      expect(find.text('Идёт поиск'), findsOneWidget);
      expect(find.text(_start), findsNothing);
      expect(find.text('Последний обновлённый дом'), findsNothing);
      server.job!.addAll({
        'status': 'completed',
        'processed': 3,
        'saved': 2,
        'skipped': 1,
        'last_saved': {
          'name': 'ул. Тестовая, 7',
          'latitude': 42.9865438,
          'longitude': 47.51,
        },
        'issues': [
          {'name': 'ул. Студенческая, 34', 'reason': 'Адрес неоднозначен'},
        ],
      });
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(find.text('Поиск завершён'), findsOneWidget);
      expect(find.text('Обработано 3 из 3 домов'), findsOneWidget);
      expect(find.text('Записано 2 · Пропущено 1 · Ошибок 0'), findsOneWidget);
      expect(find.text('Последний обновлённый дом'), findsOneWidget);
      expect(
        tester.widget<SelectableText>(find.byType(SelectableText)).data,
        'ул. Тестовая, 7\nШирота 42.986544\nДолгота 47.510000',
      );
      await _tap(tester, 'Последние проблемы');
      expect(find.text('ул. Студенческая, 34'), findsOneWidget);
      expect(find.text('Адрес неоднозначен'), findsOneWidget);
      await tester.pump(const Duration(seconds: 10));
      expect(server.requests, hasLength(4));
      for (final request in server.requests) {
        expect(request.headers['Cache-Control'], 'no-store');
        expect(request.extra[offlineBypassExtraKey], isTrue);
        expect(request.extra[offlineNoStoreExtraKey], isTrue);
        expect(request.extra[offlineSkipFallbackExtraKey], isTrue);
        expect(request.extra[retrySkipExtraKey], isTrue);
      }
    },
  );

  testWidgets('Поиск и запуск доступны даже без тем отчётов и поиска по базе', (
    tester,
  ) async {
    final server = _Server()..hasReports = false;
    await _open(tester, server);
    expect(find.text('Координаты домов'), findsOneWidget);
    expect(find.text('Спросить Pulse AI'), findsNothing);
    expect(find.text('Уточнить параметры'), findsNothing);
    await _tap(tester, 'Настроить поиск координат');
    expect(server.writes, isEmpty);
    await _tap(tester, _start);
    expect(server.writes.single.data, {'city': '', 'overwrite': false});
    expect(find.text('Идёт поиск'), findsOneWidget);
    await _tap(tester, 'Остановить поиск');
  });

  testWidgets('При повторном входе поиск продолжается до явной остановки', (
    tester,
  ) async {
    final server = _Server()..city = 'Каспийск';
    await _open(tester, server);
    await _tap(tester, 'Координаты домов');
    expect(find.text('Каспийск'), findsOneWidget);
    await _tap(tester, 'Заменить имеющиеся координаты');
    expect(find.textContaining('установленные вручную'), findsOneWidget);
    await _tap(tester, 'Обновить координаты всех домов');
    expect(server.writes.single.data, {'city': 'Каспийск', 'overwrite': true});
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 10));
    expect(server.requests, hasLength(3));
    await _tap(tester, 'Координаты домов');
    expect(server.writes, hasLength(1));
    expect(find.text('Каспийск · Все дома'), findsOneWidget);
    await _tap(tester, 'Остановить поиск');
    expect(server.writes.last.path, '$_path/job-10/cancel');
    expect(find.text('Поиск остановлен'), findsOneWidget);
    expect(find.textContaining('Только дома без координат'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    expect(server.requests, hasLength(5));
  });

  testWidgets('Диктовка не запускает запись и не отправляет текст в ИИ', (
    tester,
  ) async {
    final server = _Server();
    final speech = AiDictationFake();
    await _open(tester, server, speech: speech);
    await tester.tap(find.byKey(const ValueKey('pulse_question_mic')));
    await tester.pump();
    speech.words(_command);
    speech.done();
    await tester.pumpAndSettle();
    expect(find.text('Настроить поиск координат'), findsOneWidget);
    expect(server.requests, hasLength(1));
  });

  for (final legacy in [true, false]) {
    testWidgets(legacy ? 'Старый сервер без флага' : 'Нет права на запись', (
      tester,
    ) async {
      final server = _Server()..available = !legacy;
      await _open(tester, server, canEdit: legacy);
      expect(find.text('Координаты домов'), findsNothing);
      await tester.enterText(
        find.byKey(const ValueKey('pulse_question')),
        _command,
      );
      await tester.pumpAndSettle();
      expect(find.text('Настроить поиск координат'), findsNothing);
      expect(find.text(_understand), findsNothing);
      expect(server.requests, hasLength(1));
    });
  }

  for (final status in [409, 504]) {
    testWidgets(
      'HTTP $status требует проверки статуса без повторного запуска',
      (tester) async {
        final server = _Server()..startError = status;
        await _open(tester, server);
        await _tap(tester, 'Координаты домов');
        await _tap(tester, _start);
        if (status == 504) {
          expect(find.text(_start), findsNothing);
          await _tap(tester, 'Обновить статус');
        }
        expect(server.requests.last.method, 'GET');
        expect(server.writes, hasLength(1));
        expect(find.text('Идёт поиск'), findsOneWidget);
        final container = ProviderScope.containerOf(
          tester.element(find.text('Идёт поиск')),
          listen: false,
        );
        container.read(currentOrganizationProvider.notifier).set(42);
        await tester.pumpAndSettle();
        expect(find.text('Идёт поиск'), findsNothing);
        expect(find.text('Остановить поиск'), findsNothing);
        await tester.pump(const Duration(seconds: 10));
        expect(server.requests.where((r) => r.path == _path), hasLength(3));
      },
    );
  }
}
