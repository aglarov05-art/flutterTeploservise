import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/organization_models.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/ai_analytics_screen.dart';
import 'package:teploservice_flutter/screens/reports_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/incident_dictation.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';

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
  bool cacheable = false,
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
          (_, _) => PermissionSnapshot(
            isLoaded: true,
            permissions: {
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

void main() {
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
      await _tap(tester, 'Спросить в Google');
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
      await _tap(tester, 'Уточнить в Google');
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
    'Предпросмотр не отправляет данные в Google, выбираются только доступные темы',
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
      expect(find.text('Отправить в Google'), findsOneWidget);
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
      expect(requests, hasLength(2));
      await _tap(tester, 'Отправить в Google');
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
    await _tap(tester, 'Отправить в Google');
    expect(find.text('Сохранить DOCX'), findsOneWidget);
    await _tap(tester, 'Отправить в Google');
    expect(find.textContaining('Объект или отчёт недоступен'), findsOneWidget);
    expect(find.text('Сохранить DOCX'), findsNothing);
    expect(find.text('Сохранить PDF'), findsNothing);
    expect(find.text('Копировать'), findsNothing);
    expect(find.text('Отправить в Google'), findsNothing);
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
      await _tap(tester, 'Отправить в Google');
      expect(requests.last.data, {
        'snapshot': 'locked',
        'style': 'analysis',
        'force_regenerate': true,
      });
      await _tap(tester, 'Отправить в Google');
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
      expect(find.text('Отправить в Google'), findsNothing);
      expect(find.text('Сформировать отчёт'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Из реестров открывается месячный отчёт по дому, Google только после подтверждения',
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
