import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/ai_report.dart';
import 'package:teploservice_flutter/models/organization_models.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/ai_analytics_screen.dart';
import 'package:teploservice_flutter/screens/reports_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/incident_dictation.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';

import 'package:teploservice_flutter/widgets/ai_report_sheet.dart';

import 'ai_dictation_fake.dart';

const _reports = {
  'executive': 'Сводка руководителя',
  'collection': 'Собираемость платежей',
  'charges': 'Проверка начислений',
  'appeals': 'Обращения ГИС ЖКХ',
  'meters': 'Приборы учёта',
  'recovery': 'Работа с должниками',
  'audit': 'Аудит финансовых операций',
  'benefits': 'Льготы и субсидии',
  'works': 'Выполнение работ по домам',
  'houses': 'Рейтинг проблемных домов',
  'efficiency': 'Эффективность котельных',
  'maintenance': 'Техническое обслуживание',
  'debt_forecast': 'Прогноз задолженности',
  'heat_forecast': 'Прогноз потребления тепла',
};

Future<List<RequestOptions>> _open(
  WidgetTester tester, {
  bool offline = false,
  bool dashboard = false,
  bool meterOnly = false,
  bool assistant = false,
  bool direct = false,
  bool recordSearch = false,
  PermissionSnapshot Function()? rights,
  Map<String, dynamic> Function(int offset)? page,
  bool cacheable = false,
  int? generationError,
  bool requiresObject = false,
  bool objectRevoked = false,
  bool dropTask = false,
  AiDictationFake? speech,
}) async {
  tester.view.physicalSize = const Size(340, 620);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final requests = <RequestOptions>[];
  final dio = Dio();
  addTearDown(dio.close);
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (request, handler) {
        final path = request.path;
        if (path.startsWith('/ai-reports/')) requests.add(request);
        final kind = path.split('/').length > 2 ? path.split('/')[2] : '';
        final Object data;
        if (path.endsWith('/catalog')) {
          data = {
            'today': '2026-12-16',
            'organization_function': 'both',
            if (assistant) 'assistant': true,
            if (direct) 'direct': true,
            if (recordSearch) 'record_search': true,
            if (recordSearch)
              'record_sources': ['Сотрудники', 'Жильцы', 'Лицевые счета'],
            'reports': [
              for (final e in _reports.entries)
                {
                  'kind': e.key,
                  'title': e.value,
                  'description': 'Проверка показателей',
                  'monthly': const {
                    'executive',
                    'collection',
                    'charges',
                    'benefits',
                    'works',
                    'houses',
                    'debt_forecast',
                    'heat_forecast',
                  }.contains(e.key),
                  'scope': const {'efficiency', 'maintenance'}.contains(e.key)
                      ? 'boilers'
                      : 'objects',
                  'can_filter': e.key != 'audit',
                  if (requiresObject) 'requires_object': true,
                  'rights': [
                    [
                      const {'meters', 'heat_forecast'}.contains(e.key)
                          ? 'meter.read'
                          : 'report.read',
                    ],
                  ],
                },
            ],
          };
        } else if (path == '/ai-reports/search/export') {
          data = [80, 75];
        } else if (path.endsWith('/filters')) {
          data = {
            'locations': [
              {'id': 22, 'name': 'ул. Летняя, д. 4'},
            ],
            'boiler_houses': [
              {'id': 7, 'name': 'Северная'},
            ],
          };
        } else if (path.endsWith('/generate')) {
          if (generationError != null) {
            handler.resolve(
              Response(
                requestOptions: request,
                statusCode: 200,
                data: {
                  'ai_error_status': generationError,
                  'detail': 'Google не подтвердил результаты.',
                },
              ),
            );
            return;
          }
          if (objectRevoked &&
              requests.where((r) => r.path == path).length > 1) {
            handler.resolve(
              Response(
                requestOptions: request,
                statusCode: 200,
                data: {'ai_error_status': 404, 'detail': 'Дом недоступен.'},
              ),
            );
            return;
          }
          data = {
            'style': request.data['style'],
            'text': 'По дому А необходимо сверить показатели.',
            'provider': 'google_chromium',
            if (kind == 'direct') ...{
              'continuation': 'signed_history',
              'question': request.data['follow_up'] ?? 'Первый вопрос',
              'format': request.data['follow_up'] == null ? 'report' : 'answer',
            },
            'warnings': [],
          };
        } else if (path.endsWith('/preview')) {
          final task = request.data['assistant'];
          data = {
            if (task != null && !dropTask)
              'assistant': {
                'question': (task['question'] as String).replaceAll(
                  'Иванова',
                  '[ФИО]',
                ),
                'format': task['format'],
                if (cacheable) 'cacheable': true,
              },
            'title': kind == 'direct'
                ? 'Показания и обращения'
                : _reports[kind],
            if (kind == 'direct') 'topics': request.data['topics'],
            'period': 'Ноябрь 2026',
            'organization_function': 'both',
            'metrics': {'Дом А': '3'},
            'local_labels': {'Дом А': 'ул. Летняя, д. 4'},
            'notes': [],
            'has_data': true,
            'snapshot': 'locked',
            'prepared_at': '2026-12-16T08:30:00+03:00',
            ...?page?.call(request.data['offset'] as int? ?? 0),
          };
        } else {
          data = [
            {'period': '2026-11-01', 'is_closed': true},
          ];
        }
        handler.resolve(
          Response(requestOptions: request, data: data, statusCode: 200),
        );
      },
    ),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        dioProvider.overrideWithValue(dio),
        if (speech != null) incidentDictationProvider.overrideWithValue(speech),
        isOfflineProvider.overrideWithValue(offline),
        currentOrganizationFunctionProvider.overrideWithBuild(
          (_, _) => OrganizationFunction.both,
        ),
        permissionStateProvider.overrideWithBuild(
          (_, _) =>
              rights?.call() ??
              PermissionSnapshot(
                isLoaded: true,
                isAdmin: recordSearch,
                permissions: {
                  if (recordSearch) 'scope.all_objects': true,
                  if (!meterOnly) 'report.read': true,
                  'meter.read': true,
                },
              ),
        ),
      ],
      child: MaterialApp(
        home: dashboard ? const ReportsScreen() : const AiAnalyticsScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return requests;
}

Future<void> _tap(WidgetTester tester, String title) async {
  final finder = find.text(title);
  if (finder.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      finder,
      175,
      scrollable: find.byType(Scrollable).last,
    );
  }
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Map<String, dynamic> _records(int offset) => {
  'title': 'Обещания оплаты',
  'local_answer': 'Нет оплаты по двум обещаниям.',
  'local_records': [
    if (offset == 0)
      {'ФИО': 'Иванов Иван', 'ЛС': '12345', 'Телефон': '+7 (000) 000-00-01'}
    else
      {'ФИО': 'Петров Пётр', 'ЛС': '67890', 'Срок': '10.11.2026'},
  ],
  'local_total': 2,
  'next_offset': offset == 0 ? 1 : null,
};

Future<void> _recordQuestion(WidgetTester tester, String question) async {
  await _tap(tester, 'Pulse AI');
  await tester.enterText(
    find.byKey(const ValueKey('pulse_question')),
    question,
  );
  await tester.pumpAndSettle();
}

Future<void> _showRecords(WidgetTester tester) async {
  await _tap(tester, 'К записям · 2');
}

List<String> _clipboard(WidgetTester tester) {
  final values = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'Clipboard.setData') {
        values.add(call.arguments['text'] as String);
      }
      return null;
    },
  );
  return values;
}

void main() {
  testWidgets(
    'Явный тип дома идёт в поиск без тем, старый direct использует экспорт v2',
    (tester) async {
      final files = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('miguelruivo.flutter.plugins.filepicker'),
        (call) async {
          files.add(call.arguments['fileName']);
          return '/saved';
        },
      );
      final requests = await _open(
        tester,
        assistant: true,
        direct: true,
        recordSearch: true,
        page: (offset) => {
          ..._records(offset),
          'local_search_continuation': 'category-search',
          'snapshot': null,
          'unavailable':
              'Результат доступен в приложении без передачи данных внешнему ИИ.',
        },
      );
      const question = 'Сколько домов МКД?';
      await _recordQuestion(tester, question);
      await _tap(tester, 'Найти в базе');
      expect(requests.last.data, {
        'topics': [],
        'assistant': {'format': 'answer', 'question': question},
      });
      expect(find.text('Pulse AI недоступен.'), findsNothing);
      await _showRecords(tester);
      await _tap(tester, 'Показать ещё');
      await _tap(tester, 'Выгрузить список');
      await _tap(tester, 'XLSX');
      await _tap(tester, 'Продолжить');
      expect(requests.last.path, '/ai-reports/search/export');
      expect(requests.last.data, {
        'continuation': 'category-search',
        'format': 'xlsx',
        'limit': 100,
      });
      expect(files.single, endsWith('.xlsx'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'AiReportSheet игнорирует autoSend для поиска и сохраняет его для документа',
    (tester) async {
      final requests = await _open(
        tester,
        assistant: true,
        direct: true,
        recordSearch: true,
        page: _records,
      );
      for (final format in [AssistantFormat.answer, AssistantFormat.report]) {
        final closed = showDirectPulse(
          tester.element(find.byType(AiAnalyticsScreen)),
          topics: [],
          task: AssistantTask('Кто обещал заплатить?', format),
          scope: null,
          send: true,
        );
        await tester.pumpAndSettle();
        expect(find.text('Нет оплаты по двум обещаниям.'), findsOneWidget);
        if (format == AssistantFormat.answer) {
          expect(requests, hasLength(2));
          expect(requests.last.path, '/ai-reports/direct/preview');
          expect(find.text('Отправить в Pulse AI'), findsOneWidget);
        } else {
          expect(requests, hasLength(4));
          expect(requests.last.data, {
            'snapshot': 'locked',
            'style': 'analysis',
          });
        }
        await tester.tap(find.byTooltip('Закрыть'));
        await tester.pumpAndSettle();
        await closed;
      }
    },
  );

  testWidgets(
    'Только подтверждение копирует все страницы. Телефон копируется отдельно',
    (tester) async {
      final copied = _clipboard(tester);
      final requests = await _open(
        tester,
        assistant: true,
        direct: true,
        recordSearch: true,
        page: _records,
      );
      await _recordQuestion(tester, 'Просроченные обещания оплаты');
      await _tap(tester, 'Найти в базе');
      await _showRecords(tester);
      expect(find.byTooltip('Позвонить'), findsOneWidget);
      final phone = find.byTooltip('Скопировать телефон');
      await tester.ensureVisible(phone);
      await tester.tap(phone);
      await tester.pumpAndSettle();
      expect(copied, ['+7 (000) 000-00-01']);
      await _tap(tester, 'Скопировать список');
      expect(find.textContaining('персональные данные'), findsOneWidget);
      await _tap(tester, 'Отмена');
      expect(requests, hasLength(2));
      expect(copied, hasLength(1));
      await _tap(tester, 'Скопировать список');
      await _tap(tester, 'Скопировать все записи');
      expect(requests, hasLength(3));
      expect(requests.last.path, '/ai-reports/direct/preview');
      expect(requests.last.data['offset'], 1);
      expect(copied, hasLength(2));
      expect(copied.last, contains('Иванов Иван'));
      expect(copied.last, contains('Петров Пётр'));
      expect(copied.last, isNot(contains('locked')));
    },
  );

  testWidgets(
    'ADMIN выбирает файл до загрузки страниц. Только подтверждённый CSV передаётся локальному диалогу',
    (tester) async {
      final saved = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('miguelruivo.flutter.plugins.filepicker'),
        (call) async {
          expect(call.method, 'save');
          expect(call.arguments['fileName'], endsWith('.csv'));
          saved.add(utf8.decode(call.arguments['bytes'] as Uint8List));
          return '/saved.csv';
        },
      );
      final requests = await _open(
        tester,
        assistant: true,
        direct: true,
        recordSearch: true,
        page: _records,
      );
      await _recordQuestion(tester, 'Просроченные обещания оплаты');
      await _tap(tester, 'Найти в базе');
      await _showRecords(tester);
      await _tap(tester, 'Экспорт с записями');
      await _tap(tester, 'Список в PDF');
      await _tap(tester, 'Отмена');
      expect(requests, hasLength(2));
      expect(saved, isEmpty);
      await _tap(tester, 'Экспорт с записями');
      await _tap(tester, 'Список в CSV');
      await _tap(tester, 'Сохранить CSV');
      expect(requests, hasLength(3));
      expect(requests.last.path, '/ai-reports/direct/preview');
      expect(requests.last.data['offset'], 1);
      expect(saved.single, contains('Иванов Иван'));
      expect(saved.single, contains('Петров Пётр'));
    },
  );

  testWidgets(
    'Несогласованные страницы не копируются даже после подтверждения',
    (tester) async {
      final copied = _clipboard(tester);
      final requests = await _open(
        tester,
        assistant: true,
        direct: true,
        recordSearch: true,
        page: (offset) => {
          ..._records(offset),
          if (offset > 0) 'title': 'Лицевые счета',
        },
      );
      await _recordQuestion(tester, 'Просроченные обещания оплаты');
      await _tap(tester, 'Найти в базе');
      await _showRecords(tester);
      await _tap(tester, 'Скопировать список');
      await _tap(tester, 'Скопировать все записи');
      expect(requests, hasLength(3));
      expect(find.textContaining('Данные изменились'), findsOneWidget);
      expect(find.text('Скопировать список'), findsNothing);
      expect(copied, isEmpty);
    },
  );

  testWidgets(
    'После потери прав диалог не может открыть данные или скопировать список',
    (tester) async {
      var admin = true;
      final copied = _clipboard(tester);
      final requests = await _open(
        tester,
        assistant: true,
        direct: true,
        recordSearch: true,
        page: _records,
        rights: () => PermissionSnapshot(
          isAdmin: admin,
          isLoaded: true,
          permissions: const {'report.read': true, 'scope.all_objects': true},
        ),
      );
      await _recordQuestion(tester, 'Просроченные обещания оплаты');
      await _tap(tester, 'Найти в базе');
      await _showRecords(tester);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(BottomSheet)),
        listen: false,
      );
      await _tap(tester, 'Скопировать список');
      admin = false;
      container.invalidate(permissionStateProvider);
      await tester.pumpAndSettle();
      await _tap(tester, 'Скопировать все записи');
      // Changing permissions refreshes the catalog, but cannot fetch page 2.
      expect(requests.map((request) => request.path), [
        '/ai-reports/catalog',
        '/ai-reports/direct/preview',
        '/ai-reports/catalog',
      ]);
      expect(find.textContaining('Доступ изменился'), findsOneWidget);
      expect(find.text('Скопировать список'), findsNothing);
      expect(copied, isEmpty);
    },
  );

  testWidgets('Директор ищет сведения о людях и ЛС с исходным текстом', (
    tester,
  ) async {
    final requests = await _open(
      tester,
      assistant: true,
      direct: true,
      recordSearch: true,
    );
    await _tap(tester, 'Pulse AI');
    for (final question in [
      'Всё о сотруднике Иванове',
      'Полная информация о жильце Петрове',
      'все данные по ЛС 00125',
      'покажи всех жильцов и сотрудников',
    ]) {
      await tester.enterText(
        find.byKey(const ValueKey('pulse_question')),
        question,
      );
      await tester.pumpAndSettle();
      await _tap(tester, 'Найти в базе');
      expect(requests.last.path, '/ai-reports/direct/preview');
      expect(requests.last.data, {
        'topics': [],
        'assistant': {'question': question, 'format': 'answer'},
      });
      await tester.tap(find.byTooltip('Закрыть'));
      await tester.pumpAndSettle();
    }
    expect(requests, hasLength(5));
  });

  testWidgets('Директор видит строки своего поиска даже при ошибке генерации', (
    tester,
  ) async {
    final requests = await _open(
      tester,
      assistant: true,
      direct: true,
      recordSearch: true,
      generationError: 503,
      page: (_) => {
        'title': 'Должники',
        'local_answer': 'Найдено две записи.',
        'local_records': [
          {
            'ФИО': 'Иванов Иван',
            'ЛС': '100234',
            'Телефон': '+7 (000) 000-00-01',
            'Адрес': 'ул. Вымышленная 15, кв. 8',
            'Долг': '123,10 ₽',
          },
          {
            'ФИО': 'Иванова Анна',
            'ЛС': '100235',
            'Телефон': '+7 (000) 000-00-02',
            'Адрес': 'ул. Вымышленная 15, кв. 9',
            'Долг': '456,20 ₽',
          },
        ],
        'local_total': 2,
      },
    );
    const text = 'должники на Вымышленной 15 дай телефоны и суммы';
    await _recordQuestion(tester, text);
    await _tap(tester, 'Найти в базе');
    expect(requests[1].data, {
      'topics': [],
      'assistant': {'question': text, 'format': 'answer'},
    });
    expect(requests, hasLength(2));
    expect(find.text('Найдено две записи.'), findsOneWidget);
    await _tap(tester, 'Отправить в Pulse AI');
    expect(requests[2].data, {'snapshot': 'locked', 'style': 'analysis'});
    expect(find.text('Найдено две записи.'), findsOneWidget);
    expect(find.text('Pulse AI не подтвердил результаты.'), findsOneWidget);
    expect(find.text('Уточнить у Pulse AI'), findsNothing);
    await _showRecords(tester);
    for (final (name, number, phone, apartment, amount) in [
      ('Иванов Иван', '100234', '01', '8', '123,10 ₽'),
      ('Иванова Анна', '100235', '02', '9', '456,20 ₽'),
    ]) {
      final row = tester
          .widget<EditableText>(find.textContaining(name, skipOffstage: false))
          .controller
          .text;
      expect(row, contains('ЛС · $number'));
      expect(row, contains('+7 (000) 000-00-$phone'));
      expect(row, contains('ул. Вымышленная 15, кв. $apartment'));
      expect(row, contains(amount));
    }
  });

  testWidgets('В автоподборе директора сводка сочетает тепло и обращения', (
    tester,
  ) async {
    final requests = await _open(
      tester,
      assistant: true,
      direct: true,
      recordSearch: true,
    );
    const text = 'Рост тепла за прошлый месяц + обращения + отчёт директору';
    await _recordQuestion(tester, text);
    await _tap(tester, 'Сначала посмотреть показатели');
    expect(requests.last.data, {
      'topics': ['appeals', 'meters'],
      'assistant': {'question': text, 'format': 'report'},
    });
  });

  testWidgets(
    'В прямом поиске вопрос можно отредактировать и вернуться к вариантам',
    (tester) async {
      final requests = await _open(
        tester,
        assistant: true,
        direct: true,
        recordSearch: true,
        rights: () => const PermissionSnapshot(
          isLoaded: true,
          isAdmin: true,
          permissions: {'scope.all_objects': true, 'user.read': true},
        ),
        page: (_) => {
          'local_answer': 'Уточните вопрос.',
          'has_data': false,
          'options': ['Покажи сотрудников'],
        },
      );
      await _tap(tester, 'Pulse AI');
      await _tap(tester, 'Все доступные разделы');
      await _tap(tester, 'Сотрудники');
      await _tap(tester, 'Найти в базе');
      await _tap(tester, 'Изменить вопрос');
      await tester.enterText(
        find.byKey(const ValueKey('pulse_suggestion_question')),
        'Сколько сотрудников?',
      );
      await tester.pumpAndSettle();
      expect(requests, hasLength(2));
      await _tap(tester, 'Получить ответ');
      expect(requests, hasLength(3));
      expect(requests.last.path, '/ai-reports/direct/preview');
      expect(requests.last.data, {
        'topics': [],
        'local_only': true,
        'assistant': {
          'question': 'Раздел: Сотрудники. Сколько сотрудников?',
          'format': 'answer',
        },
      });
      await tester.tap(find.byTooltip('Закрыть').last);
      await tester.pumpAndSettle();
      expect(find.text('Покажи сотрудников'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Поиск и выбор раздела, даже если доступных тем отчётов нет', (
    tester,
  ) async {
    final requests = await _open(
      tester,
      assistant: true,
      direct: true,
      recordSearch: true,
      rights: () => const PermissionSnapshot(
        isLoaded: true,
        isAdmin: true,
        permissions: {
          'scope.all_objects': true,
          'user.read': true,
          'resident.read': true,
        },
      ),
    );
    await _tap(tester, 'Pulse AI');
    await _tap(tester, 'Все доступные разделы');
    await tester.enterText(find.byType(TextField).last, 'СОТРУД');
    await tester.pumpAndSettle();
    expect(find.text('Жильцы'), findsNothing);
    await _tap(tester, 'Сотрудники');
    await _tap(tester, 'Найти в базе');
    expect(requests, hasLength(2));
    expect(requests.last.data, {
      'topics': [],
      'assistant': {'question': 'Раздел: Сотрудники.', 'format': 'answer'},
    });
    await tester.tap(find.byTooltip('Закрыть'));
    await tester.pumpAndSettle();
    await _tap(tester, 'Сотрудники');
    await _tap(tester, 'Жильцы');
    await tester.enterText(
      find.byKey(const ValueKey('pulse_question')),
      'ЛС 12345',
    );
    await tester.pumpAndSettle();
    await _tap(tester, 'Найти в базе');
    expect(requests, hasLength(3));
    expect(requests.last.data, {
      'topics': [],
      'assistant': {'question': 'Раздел: Жильцы. ЛС 12345', 'format': 'answer'},
    });
  });

  testWidgets(
    'Вопрос об обещаниях открывает список, догрузка не повторяет генерацию',
    (tester) async {
      var admin = true;
      final requests = await _open(
        tester,
        assistant: true,
        direct: true,
        recordSearch: true,
        page: _records,
        rights: () => PermissionSnapshot(
          isAdmin: admin,
          isLoaded: true,
          permissions: const {'report.read': true, 'scope.all_objects': true},
        ),
      );
      const question =
          'у меня есть обещавшие заплатить жильцы  кто из них мне не заплатил дай мне их данные';
      await _recordQuestion(tester, question);
      expect(find.textContaining('обещания за всё время'), findsOneWidget);
      expect(find.text('Спросить Pulse AI'), findsNothing);
      await _tap(tester, 'Найти в базе');
      expect(requests, hasLength(2));
      expect(find.text('Нет оплаты по двум обещаниям.'), findsOneWidget);
      await _tap(tester, 'Отправить в Pulse AI');
      expect(requests, hasLength(3));
      expect(requests[1].data['topics'], isEmpty);
      expect(requests[2].data, {'snapshot': 'locked', 'style': 'analysis'});
      expect(find.text('Нет оплаты по двум обещаниям.'), findsOneWidget);
      expect(find.text('Уточнить у Pulse AI'), findsNothing);
      await _showRecords(tester);
      expect(find.textContaining('Иванов Иван'), findsOneWidget);
      expect(find.textContaining('+7 (000) 000-00-01'), findsOneWidget);
      await _tap(tester, 'Показать ещё');
      expect(requests, hasLength(4));
      expect(requests.last.path, '/ai-reports/direct/preview');
      expect(requests.last.data, {
        'topics': [],
        'assistant': {'question': question, 'format': 'answer'},
        'offset': 1,
      });
      expect(find.text('Записи из базы · 2 из 2'), findsOneWidget);
      expect(find.textContaining('Петров Пётр'), findsOneWidget);
      expect(find.text('Показать ещё'), findsNothing);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(BottomSheet)),
        listen: false,
      );
      admin = false;
      container.invalidate(permissionStateProvider);
      await tester.pumpAndSettle();
      expect(find.textContaining('Доступ изменился'), findsOneWidget);
      expect(find.textContaining('Иванов Иван'), findsNothing);
      expect(find.textContaining('Петров Пётр'), findsNothing);
    },
  );

  testWidgets(
    'Поиск без темы и доступа к отчётам показывает данные без обращения к внешнему сервису',
    (tester) async {
      final requests = await _open(
        tester,
        assistant: true,
        direct: true,
        meterOnly: true,
        recordSearch: true,
        page: (offset) => {
          ..._records(offset),
          'snapshot': null,
          'unavailable': 'Браузер Google недоступен.',
        },
      );
      await _recordQuestion(tester, 'Найди Иванова');
      await _tap(tester, 'Найти в базе');
      expect(requests, hasLength(2));
      expect(requests.last.data['topics'], isEmpty);
      expect(find.text('Pulse AI недоступен.'), findsOneWidget);
      expect(find.textContaining(RegExp('Google|Chromium')), findsNothing);
      expect(find.text('Нет оплаты по двум обещаниям.'), findsOneWidget);
      await _showRecords(tester);
      expect(find.textContaining('Иванов Иван'), findsOneWidget);
    },
  );

  testWidgets(
    'Ручной поиск обходит автоподбор темы и показывает пустой ответ',
    (tester) async {
      final requests = await _open(
        tester,
        assistant: true,
        direct: true,
        recordSearch: true,
        page: (_) => {
          'has_data': false,
          'snapshot': null,
          'metrics': <String, String>{},
          'local_answer': 'Совпадений по заданным условиям нет.',
          'notes': ['Совпадений по заданным условиям нет.'],
          'local_records': [],
          'local_total': 0,
        },
      );
      await _recordQuestion(tester, 'Покажи обращения');
      await _tap(tester, 'Поиск по базе');
      await _tap(tester, 'Найти в базе');
      expect(requests, hasLength(2));
      expect(requests.last.data['topics'], isEmpty);
      expect(find.text('Совпадений по заданным условиям нет.'), findsOneWidget);
      expect(
        find.text('Данные не передавались во внешний сервис ИИ.'),
        findsOneWidget,
      );
    },
  );

  testWidgets('Ручной выбор дат сохраняется при догрузке обещаний', (
    tester,
  ) async {
    final requests = await _open(
      tester,
      assistant: true,
      direct: true,
      recordSearch: true,
      page: _records,
    );
    await _recordQuestion(tester, 'Кто обещал и не заплатил за прошлый месяц?');
    await _tap(tester, 'Одна тема с ручным выбором дат и объекта');
    await _tap(tester, 'Уточнить параметры');
    await _tap(tester, 'Проверить показатели');
    expect(requests.last.path, '/ai-reports/recovery/preview');
    final first = requests.last.data as Map;
    expect(first['date_from'], '2026-11-01');
    expect(first['date_to'], '2026-11-30');
    await _showRecords(tester);
    await _tap(tester, 'Показать ещё');
    expect(requests.last.path, '/ai-reports/recovery/preview');
    expect(requests.last.data, {...first, 'offset': 1});
  });

  testWidgets('Список из неожиданного ответа сотруднику не отображается', (
    tester,
  ) async {
    final requests = await _open(
      tester,
      assistant: true,
      direct: true,
      page: _records,
    );
    await _recordQuestion(tester, 'Кто обещал и не заплатил?');
    await _tap(tester, 'Спросить Pulse AI');
    expect(requests.last.data['topics'], ['recovery']);
    expect(find.textContaining('Доступ изменился'), findsOneWidget);
    expect(find.textContaining('Нет оплаты по двум обещаниям.'), findsNothing);
    expect(
      find.textContaining('Иванов Иван', skipOffstage: false),
      findsNothing,
    );
    expect(requests, hasLength(2));
  });

  testWidgets('Смена раздела между страницами не смешивает две выдачи', (
    tester,
  ) async {
    final requests = await _open(
      tester,
      assistant: true,
      direct: true,
      recordSearch: true,
      page: (offset) => {
        ..._records(offset),
        if (offset > 0) 'title': 'Лицевые счета',
      },
    );
    await _recordQuestion(tester, 'Просроченные обещания оплаты');
    await _tap(tester, 'Найти в базе');
    await _showRecords(tester);
    await _tap(tester, 'Показать ещё');
    expect(requests, hasLength(3));
    expect(find.textContaining('Данные изменились'), findsOneWidget);
    expect(
      find.textContaining('Петров Пётр', skipOffstage: false),
      findsNothing,
    );
    expect(find.text('Показать ещё'), findsNothing);
  });

  testWidgets('Без полного доступа к объектам поиск по базе закрыт', (
    tester,
  ) async {
    final requests = await _open(
      tester,
      assistant: true,
      direct: true,
      recordSearch: true,
      rights: () => const PermissionSnapshot(
        isLoaded: true,
        isAdmin: true,
        permissions: {'report.read': true},
      ),
    );
    await _recordQuestion(tester, 'Найди Иванова');
    expect(find.text('Поиск по базе'), findsNothing);
    expect(find.textContaining('Уточните вопрос'), findsOneWidget);
    await _tap(tester, 'Спросить Pulse AI');
    expect(requests, hasLength(1));
  });

  testWidgets(
    'Составное поручение за одно нажатие и уточнение по тому же снимку',
    (tester) async {
      final requests = await _open(tester, assistant: true, direct: true);
      await _tap(tester, 'Pulse AI');
      const text =
          'Покажи дома с ростом расхода тепла больше 20% за последний месяц, '
          'проверь обращения жителей и подготовь отчёт директору';
      await tester.enterText(
        find.byKey(const ValueKey('pulse_question')),
        text,
      );
      await tester.pumpAndSettle();
      expect(requests, hasLength(1));
      await _tap(tester, 'Спросить Pulse AI');
      expect(requests[1].path, '/ai-reports/direct/preview');
      expect(
        requests[1].data['topics'],
        unorderedEquals(['meters', 'appeals']),
      );
      expect(requests[1].data['assistant'], {
        'question': text,
        'format': 'report',
      });
      expect(requests[2].path, '/ai-reports/direct/generate');
      expect(requests[2].data, {'snapshot': 'locked', 'style': 'analysis'});
      const more = 'Какие показатели нужно сверить?';
      final field = find.byKey(const ValueKey('pulse_follow_up'));
      await tester.ensureVisible(field);
      await tester.enterText(field, more);
      await tester.pumpAndSettle();
      await _tap(tester, 'Уточнить у Pulse AI');
      expect(requests, hasLength(4));
      expect(requests.last.data, {
        'snapshot': 'signed_history',
        'style': 'analysis',
        'follow_up': more,
      });
      expect(find.text('Предыдущие ответы'), findsOneWidget);
      expect(find.text(more), findsOneWidget);
    },
  );

  testWidgets(
    'Предпросмотр не отправляет данные во внешний сервис, выбираются только доступные темы',
    (tester) async {
      final requests = await _open(
        tester,
        assistant: true,
        direct: true,
        meterOnly: true,
      );
      await _tap(tester, 'Pulse AI');
      await tester.enterText(
        find.byKey(const ValueKey('pulse_question')),
        'Покажи расход тепла и обращения жителей',
      );
      await tester.pumpAndSettle();
      await _tap(tester, 'Сначала посмотреть показатели');
      expect(requests, hasLength(2));
      expect(requests.last.data['topics'], ['meters']);
      expect(find.text('Отправить в Pulse AI'), findsOneWidget);
    },
  );

  testWidgets(
    'Pulse AI предлагает тему и формат. Перед отправкой показываем обработанный вопрос',
    (tester) async {
      final requests = await _open(tester, assistant: true);
      await _tap(tester, 'Pulse AI');
      const text =
          'Составь служебную записку по обращениям за прошлый месяц для Иванова';
      await tester.enterText(
        find.byKey(const ValueKey('pulse_question')),
        text,
      );
      await tester.pumpAndSettle();
      expect(find.text('Обращения ГИС ЖКХ'), findsOneWidget);
      await _tap(tester, 'Уточнить параметры');
      expect(requests, hasLength(1));
      await _tap(tester, 'Проверить показатели');
      expect(requests.last.path, '/ai-reports/appeals/preview');
      expect(requests.last.data, {
        'date_from': '2026-11-01',
        'date_to': '2026-11-30',
        'compare': true,
        'assistant': {'question': text, 'format': 'memo'},
      });
      expect(find.textContaining('[ФИО]'), findsOneWidget);
      expect(
        find.textContaining('Маскировка может пропустить'),
        findsOneWidget,
      );
      expect(find.text('Обновить промпт'), findsNothing);
      expect(find.text('Текст для Pulse AI'), findsOneWidget);
      expect(find.textContaining(RegExp('Google|Chromium')), findsNothing);
      expect(requests, hasLength(2));
      await _tap(tester, 'Отправить в Pulse AI');
      expect(requests.last.path, '/ai-reports/appeals/generate');
      expect(requests.last.data, {'snapshot': 'locked', 'style': 'analysis'});
      expect(find.text('Сохранить PDF'), findsOneWidget);
      expect(find.text('Сохранить DOCX'), findsOneWidget);
      expect(find.text('Сохранить Markdown'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Если доступ ограничен, нельзя проверить показатели всей организации',
    (tester) async {
      final requests = await _open(
        tester,
        assistant: true,
        requiresObject: true,
      );
      await _tap(tester, 'Прогноз задолженности');
      await _tap(tester, 'Проверить показатели');
      expect(requests, hasLength(1));
      expect(find.text('Выберите доступный объект'), findsOneWidget);
      await _tap(tester, 'Объект');
      expect(find.text('Вся организация'), findsNothing);
      await _tap(tester, 'ул. Летняя, д. 4');
      await _tap(tester, 'Проверить показатели');
      expect(requests.last.path, '/ai-reports/debt_forecast/preview');
      expect(requests.last.data['location_id'], 22);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('Если дом стал недоступен, прежние данные и экспорт очищаются', (
    tester,
  ) async {
    await _open(
      tester,
      assistant: true,
      requiresObject: true,
      objectRevoked: true,
    );
    await _tap(tester, 'Прогноз задолженности');
    await _tap(tester, 'Объект');
    await _tap(tester, 'ул. Летняя, д. 4');
    await _tap(tester, 'Проверить показатели');
    await _tap(tester, 'Отправить в Pulse AI');
    expect(find.text('Сохранить DOCX'), findsOneWidget);
    await _tap(tester, 'Отправить в Pulse AI');
    expect(find.textContaining('Объект или отчёт недоступен'), findsOneWidget);
    expect(find.text('Сохранить DOCX'), findsNothing);
    expect(find.text('Сохранить PDF'), findsNothing);
    expect(find.text('Копировать'), findsNothing);
    expect(find.text('Отправить в Pulse AI'), findsNothing);
    expect(find.textContaining('сверить показатели'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'Для документа обновление промпта по выбору сотрудника действует один раз',
    (tester) async {
      final requests = await _open(tester, assistant: true, cacheable: true);
      await _tap(tester, 'Pulse AI');
      await tester.enterText(
        find.byKey(const ValueKey('pulse_question')),
        'У каких счётчиков скачки расхода?',
      );
      await tester.pumpAndSettle();
      await _tap(tester, 'Официальное письмо');
      await _tap(tester, 'Акт');
      await _tap(tester, 'Справка');
      await _tap(tester, 'Уточнить параметры');
      await _tap(tester, 'Проверить показатели');
      expect(requests.last.data['assistant']['format'], 'certificate');
      await _tap(tester, 'Обновить промпт');
      expect(requests, hasLength(2));
      await _tap(tester, 'Отправить в Pulse AI');
      expect(requests.last.data, {
        'snapshot': 'locked',
        'style': 'analysis',
        'force_regenerate': true,
      });
      await _tap(tester, 'Отправить в Pulse AI');
      expect(requests.last.data, {'snapshot': 'locked', 'style': 'analysis'});
      final container = ProviderScope.containerOf(
        tester.element(find.text('Сохранить DOCX')),
        listen: false,
      );
      container.read(currentOrganizationProvider.notifier).set(42);
      await tester.pumpAndSettle();
      expect(find.text('Сохранить DOCX'), findsNothing);
      expect(find.text('Сохранить Markdown'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'Диктовка локально подбирает разрешённую тему, сама ничего не отправляет',
    (tester) async {
      final speech = AiDictationFake();
      final requests = await _open(
        tester,
        assistant: true,
        meterOnly: true,
        speech: speech,
      );
      await _tap(tester, 'Pulse AI');
      await tester.tap(find.byKey(const ValueKey('pulse_question_mic')));
      await tester.pump();
      const text = 'Покажи аномалии в показаниях счётчиков';
      speech.words(text);
      speech.done();
      await tester.pumpAndSettle();
      expect(find.text('Приборы учёта'), findsOneWidget);
      await _tap(tester, 'Уточнить параметры');
      expect(requests, hasLength(1));
      await _tap(tester, 'Проверить показатели');
      expect(requests.last.path, '/ai-reports/meters/preview');
      expect(requests.last.data['assistant'], {
        'question': text,
        'format': 'answer',
      });
      expect(requests.last.extra[offlineNoStoreExtraKey], isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Смена организации прерывает диктовку и очищает вопрос', (
    tester,
  ) async {
    final speech = AiDictationFake();
    final requests = await _open(tester, assistant: true, speech: speech);
    await _tap(tester, 'Pulse AI');
    final microphone = find.byKey(const ValueKey('pulse_question_mic'));
    await tester.tap(microphone);
    await tester.pump();
    speech.words('Показания за месяц');
    await tester.pump();
    final container = ProviderScope.containerOf(
      tester.element(microphone),
      listen: false,
    );
    container.read(currentOrganizationProvider.notifier).set(42);
    await tester.pumpAndSettle();
    expect(speech.cancellations, 1);
    speech.words('Из прежней организации');
    speech.done();
    await tester.pumpAndSettle();
    expect(find.text('Откройте каталог заново.'), findsOneWidget);
    expect(find.byKey(const ValueKey('pulse_question')), findsNothing);
    expect(requests.every((item) => item.path.endsWith('/catalog')), isTrue);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'Закрытая тема не подставляется. Для отчёта доступен ручной выбор без вопроса',
    (tester) async {
      final requests = await _open(tester, assistant: true, meterOnly: true);
      await _tap(tester, 'Pulse AI');
      final field = find.byKey(const ValueKey('pulse_question'));
      await tester.enterText(field, 'Сделай прогноз долга');
      await tester.pumpAndSettle();
      expect(find.text('Прогноз задолженности'), findsNothing);
      await tester.enterText(field, '');
      await tester.pumpAndSettle();
      await _tap(tester, 'Отчёт');
      await tester.tap(find.byIcon(Icons.arrow_drop_down));
      await tester.pumpAndSettle();
      expect(find.text('Прогноз задолженности'), findsNothing);
      await tester.tap(find.text('Приборы учёта').last);
      await tester.pumpAndSettle();
      await _tap(tester, 'Уточнить параметры');
      await _tap(tester, 'Проверить показатели');
      expect(requests.last.path, '/ai-reports/meters/preview');
      expect(requests.last.data['assistant'], {
        'question': '',
        'format': 'report',
      });
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Прогноз из каталога использует 12 полных месяцев. Без задачи в снимке отправка закрыта',
    (tester) async {
      final requests = await _open(tester, assistant: true, dropTask: true);
      await _tap(tester, 'Прогноз потребления тепла');
      expect(find.text('Сравнить с предыдущим периодом'), findsNothing);
      await _tap(tester, 'Проверить показатели');
      expect(requests.last.path, '/ai-reports/heat_forecast/preview');
      expect(requests.last.data, {
        'date_from': '2025-12-01',
        'date_to': '2026-11-01',
        'compare': false,
        'assistant': {'question': '', 'format': 'report'},
      });
      expect(find.textContaining('Сервер не подтвердил'), findsOneWidget);
      expect(find.text('Отправить в Pulse AI'), findsNothing);
      expect(find.text('Сформировать отчёт'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Из реестров открывается месячный отчёт по дому, Pulse AI только после подтверждения',
    (tester) async {
      final r = await _open(tester, dashboard: true);
      await tester.tap(find.byTooltip('ИИ-аналитика'));
      await tester.pumpAndSettle();
      expect(r.single.path, '/ai-reports/catalog');
      await _tap(tester, 'Собираемость платежей');
      expect(find.text('Сегодня'), findsNothing);
      await _tap(tester, 'Объект');
      await _tap(tester, 'ул. Летняя, д. 4');
      await _tap(tester, 'Проверить показатели');
      expect(r.last.path, '/ai-reports/collection/preview');
      expect(r.last.data, {
        'date_from': '2026-11-01',
        'date_to': '2026-11-01',
        'compare': true,
        'location_id': 22,
      });
      expect(find.text('УК + РСО — Собираемость платежей'), findsOneWidget);
      expect(find.text('Дом по адресу ул. Летняя, д. 4'), findsOneWidget);
      expect(r.any((q) => q.path.endsWith('/generate')), isFalse);
      await _tap(tester, 'Кратко');
      await _tap(tester, 'Сформировать отчёт');
      expect(r.last.path, '/ai-reports/collection/generate');
      expect(r.last.data, {'style': 'brief', 'snapshot': 'locked'});
      expect(find.text('Сохранить PDF'), findsOneWidget);
      for (final q in r) {
        expect(q.data.toString(), isNot(contains('Летняя')));
        expect(q.extra[offlineBypassExtraKey], isTrue);
        expect(q.extra[offlineNoStoreExtraKey], isTrue);
      }
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('Дневной отчёт по котельной с отключённым сравнением', (
    tester,
  ) async {
    final r = await _open(tester);
    await _tap(tester, 'Эффективность котельных');
    await _tap(tester, 'Сегодня');
    await _tap(tester, 'Котельная');
    await _tap(tester, 'Котельная · Северная');
    await _tap(tester, 'Сравнить с предыдущим периодом');
    await _tap(tester, 'Проверить показатели');
    expect(r.last.path, '/ai-reports/efficiency/preview');
    expect(r.last.data, {
      'date_from': '2026-12-16',
      'date_to': '2026-12-16',
      'compare': false,
      'boiler_house_id': 7,
    });
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'Права на приборы позволяют сформировать сводку без доступа к финансовым отчётам',
    (tester) async {
      final r = await _open(tester, meterOnly: true);
      expect(find.text('Сводка руководителя'), findsNothing);
      await _tap(tester, 'Приборы учёта');
      await _tap(tester, 'Проверить показатели');
      expect(r.last.data, {
        'date_from': '2026-12-10',
        'date_to': '2026-12-16',
        'compare': true,
      });
      await _tap(tester, 'Сформировать отчёт');
      expect(r.last.path, '/ai-reports/meters/generate');
    },
  );
  testWidgets('Нет запроса каталога без подключения', (tester) async {
    expect(await _open(tester, offline: true), isEmpty);
    expect(find.textContaining('подключение'), findsOneWidget);
  });
}
