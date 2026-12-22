import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/ai_report.dart';
import 'package:teploservice_flutter/models/incident_ai_reply.dart';
import 'package:teploservice_flutter/models/pulse_query_result.dart';
import 'package:teploservice_flutter/services/ai_report_export.dart';
import 'package:teploservice_flutter/services/incident_ai_reply_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/pulse_query_export.dart';
import 'package:teploservice_flutter/widgets/pulse_query/number_card.dart';
import 'package:teploservice_flutter/widgets/pulse_query/result_table.dart';
import 'package:teploservice_flutter/widgets/pulse_query/result_view.dart';

import 'support/pulse_query.dart';

void main() {
  test('Разбор результата проверяет форму и размеры таблицы', () {
    final preview = pulsePreview();
    expect(
      AiReportPreview.fromJson(preview).queryResult!.rows.single.single,
      123456.7,
    );
    for (final fields in [
      {'view': 'sql'},
      {
        'rows': [
          [1, 2],
        ],
      },
      {'display_rows': []},
      {
        'rows': [
          [double.infinity],
        ],
      },
      {
        'rows': [
          [{}],
        ],
      },
      {'log_id': -1},
      {'total_rows': 0},
      {'plan_token': ''},
      {'columns': []},
      {
        'coverage': {'counted': -1, 'missing': 0, 'field': 'Площадь'},
      },
      {
        'clarify': {'question': 'Что?', 'options': []},
      },
    ]) {
      expect(
        () => PulseQueryResult.fromJson({
          ...preview['local_result'] as Map,
          ...fields,
        }),
        throwsFormatException,
        reason: fields.toString(),
      );
    }
  });

  test(
    'При обновлении настроек старый сервер не получает неизвестное поле',
    () {
      final data = {
        'providers': [],
        'fallback_order': ['google_chromium'],
        'mask_pii': true,
        'allow_user_override': true,
        'default_tone': 'official',
      };
      expect(
        IncidentAiSettings.fromJson(data).toJson(),
        isNot(contains('pulse_query_llm_mode')),
      );
      for (final mode in QueryMode.values) {
        final settings = IncidentAiSettings.fromJson({
          ...data,
          'pulse_query_llm_mode': mode.name,
        });
        expect(settings.queryMode, mode);
        expect(settings.toJson()['pulse_query_llm_mode'], mode.name);
      }
    },
  );

  testWidgets('Сумма, продолжение с токеном, график и сортировка чисел', (
    tester,
  ) async {
    final requests = await startPulse(tester);
    await tapPulse(tester, find.text(areaQuery));
    await tapPulse(tester, find.text('Найти в базе'));
    expect(find.text(scalarValue), findsOneWidget);
    expect(find.text('Отправить в Pulse AI'), findsNothing);
    expect(requests, hasLength(2));
    await tapPulse(tester, find.text('Как посчитано'));
    expect(find.textContaining('Доли одного помещения'), findsOneWidget);
    await tapPulse(tester, find.text('По домам'));
    expect(requests.last.data, {
      'topics': [],
      'assistant': {'format': 'answer', 'question': 'По домам'},
      'continuation': 'query-token',
    });
    expect(find.byType(BarChart), findsOneWidget);
    await tapPulse(tester, find.text('Круговая').last);
    expect(find.byType(PieChart), findsOneWidget);
    await tapPulse(tester, find.text('Таблица').last);
    expect(find.byType(DataTable), findsOneWidget);
    await tapPulse(tester, find.text('Площадь'));
    expect(
      tester.getTopLeft(find.text('Дом 3')).dy,
      lessThan(tester.getTopLeft(find.text('Дом 1')).dy),
    );
    await tapPulse(tester, find.text('Список').last);
    expect(find.text('Дом · Дом 1'), findsOneWidget);
    expect(requests, hasLength(3));
  });

  testWidgets('Вид и график динамики', (tester) async {
    final requests = await startPulse(tester);
    await tapPulse(tester, find.text('Линия'));
    await askPulse(tester, 'Динамика оплат за год по месяцам');
    expect(requests.last.data['assistant']['view'], 'line');
    final chart = tester.widget<LineChart>(find.byType(LineChart));
    expect(chart.data.lineBarsData.single.spots, hasLength(12));
  });

  testWidgets('Уточнение без модели отправляется локально', (tester) async {
    final requests = await startPulse(tester, mode: 'off');
    expect(find.textContaining('Google Поиск'), findsNothing);
    await askPulse(tester, 'площадь');
    expect(find.text('Уточнить с Gemini'), findsNothing);
    expect(find.text('Уточнить с Ollama'), findsNothing);
    await tapPulse(tester, find.text('Площадь квартир'));
    expect(requests.last.path, '/ai-reports/direct/preview');
    expect(requests.last.data['assistant']['question'], 'Площадь квартир');
    expect(find.byType(QueryNumberCard), findsOneWidget);
  });

  testWidgets('Google в режиме ИИ уточняет фразу в одном запросе к серверу', (
    tester,
  ) async {
    const phrase = 'Сумма площадей квартир';
    final requests = await startPulse(
      tester,
      queryMode: 'chromium',
      reformulation: phrase,
    );
    expect(find.textContaining('автоматически отправит'), findsOneWidget);
    expect(find.textContaining('без цифр и записей из базы'), findsOneWidget);
    const question = 'А сколько у нас выходит квадратов по всем квартирам?';
    await askPulse(tester, question);
    expect(requests, hasLength(2));
    expect(requests.last.path, '/ai-reports/direct/preview');
    expect(requests.last.data, {
      'topics': [],
      'assistant': {'format': 'answer', 'question': question},
    });
    expect(requests.last.receiveTimeout, const Duration(seconds: 165));
    expect(requests.last.extra[offlineBypassExtraKey], isTrue);
    expect(requests.last.headers['Cache-Control'], 'no-store');
    expect(find.text('Понял вопрос так'), findsOneWidget);
    expect(find.text(phrase), findsOneWidget);
    expect(find.text(scalarValue), findsOneWidget);
    expect(find.textContaining('не поймёт уточнение'), findsOneWidget);
    expect(find.textContaining('Уточнить с '), findsNothing);
    final result = tester.widget<PulseQueryResultView>(
      find.byType(PulseQueryResultView),
    );
    expect(queryClipboard(result.preview), isNot(contains(phrase)));
    await tapPulse(tester, find.text('По домам'));
    expect(requests.last.data['continuation'], 'query-token');
    expect(find.text('Понял вопрос так'), findsNothing);
    expect(find.textContaining('не поймёт уточнение'), findsOneWidget);
  });

  for (final mode in ['off', 'chromium']) {
    testWidgets('Нет повторной отправки при неудаче в Chromium ($mode)', (
      tester,
    ) async {
      final requests = await startPulse(
        tester,
        queryMode: 'chromium',
        mode: mode,
      );
      await askPulse(tester, 'площадь');
      expect(find.text('Понял вопрос так'), findsNothing);
      expect(find.textContaining('Уточнить с '), findsNothing);
      expect(find.text('Площадь квартир'), findsOneWidget);
      expect(requests, hasLength(2));
      expect(requests.last.path, '/ai-reports/direct/preview');
    });
  }

  for (final mode in ['local', 'external']) {
    testWidgets('Модель только после отдельного нажатия ($mode)', (
      tester,
    ) async {
      final requests = await startPulse(tester, mode: mode);
      await askPulse(tester, 'площадь');
      expect(requests, hasLength(2));
      await tapPulse(
        tester,
        find.text(
          mode == 'external' ? 'Уточнить с Gemini' : 'Уточнить с Ollama',
        ),
      );
      expect(requests.last.path, '/ai-reports/query/plan');
      expect(requests.last.data, {...requests[1].data as Map, 'mode': mode});
      expect(requests.last.extra[offlineBypassExtraKey], isTrue);
      expect(requests.last.headers['Cache-Control'], 'no-store');
      expect(find.text(scalarValue), findsOneWidget);
    });
  }

  testWidgets('Новый текст не отправляет исходный вопрос модели', (
    tester,
  ) async {
    final requests = await startPulse(tester, mode: 'external');
    await askPulse(tester, 'площадь');
    await tester.enterText(
      find.byKey(const ValueKey('pulse_query_follow_up')),
      'Общая площадь квартир',
    );
    await tester.pumpAndSettle();
    final button = tester.widget<OutlinedButton>(
      find.ancestor(
        of: find.text('Уточнить с Gemini'),
        matching: find.byType(OutlinedButton),
      ),
    );
    expect(button.onPressed, isNull);
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pumpAndSettle();
    expect(requests.last.path, '/ai-reports/direct/preview');
    expect(
      requests.last.data['assistant']['question'],
      'Общая площадь квартир',
    );
  });

  testWidgets('Смена режима исключает автоматический повтор', (tester) async {
    final requests = await startPulse(tester, mode: 'local', expire: true);
    await askPulse(tester, 'площадь');
    await tapPulse(tester, find.text('Уточнить с Ollama'));
    await tapPulse(tester, find.text('Повторить'));
    expect(requests.last.path, '/ai-reports/direct/preview');
    expect(requests.last.data, isNot(contains('mode')));
  });

  testWidgets('Отзыв прав закрывает новый результат', (tester) async {
    await startPulse(tester, forbid: true);
    await askPulse(tester, areaQuery);
    await tapPulse(tester, find.text('По домам'));
    expect(find.text(scalarValue), findsNothing);
    expect(find.byType(PulseQueryResultView), findsNothing);
  });

  testWidgets('Оценка и документ из готового расчёта', (tester) async {
    final requests = await startPulse(tester);
    await askPulse(tester, areaQuery);
    await tapPulse(tester, find.byTooltip('Полезно'));
    expect(requests.last.path, '/ai-reports/query/feedback');
    expect(requests.last.data, {'log_id': 9, 'feedback': 1});
    await tapPulse(tester, find.text('Документ'));
    await tapPulse(tester, find.text('Справка').last);
    expect(requests[3].data['assistant']['format'], 'certificate');
    expect(requests[3].data['continuation'], 'query-token');
    expect(requests.last.path, '/ai-reports/direct/generate');
    expect(requests.last.data, {
      'snapshot': 'query-snapshot',
      'style': 'analysis',
    });
    expect(find.text('Документ. $areaQuery — $scalarValue.'), findsOneWidget);
    expect(find.text('Сохранить DOCX'), findsOneWidget);
    expect(find.textContaining('анализ ИИ недоступен'), findsNothing);
  });

  testWidgets('Старый сервер без local_result показывает текст', (
    tester,
  ) async {
    final requests = await startPulse(tester, legacy: true);
    expect(find.text('Линия'), findsNothing);
    await askPulse(tester, areaQuery);
    expect(requests.last.data['assistant'], isNot(contains('view')));
    expect(find.byType(PulseQueryResultView), findsNothing);
    expect(find.text('$areaQuery — $scalarValue.'), findsOneWidget);
  });

  testWidgets('Пагинация не теряет последние строки', (tester) async {
    final result = AiReportPreview.fromJson(
      pulsePreview(view: 'table', groups: 101),
    ).queryResult!;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: QueryTable(result, asList: false)),
        ),
      ),
    );
    expect(find.text('Дом 101'), findsNothing);
    await tapPulse(tester, find.byTooltip('Следующая страница'));
    expect(find.text('Дом 101'), findsOneWidget);
  });

  testWidgets(
    'Выгрузка не содержит токенов, текст локального документа без предупреждения ИИ',
    (tester) async {
      final preview = AiReportPreview.fromJson(pulsePreview(view: 'table'));
      final text = queryClipboard(preview);
      expect(text, contains('Дом 1'));
      expect(text, isNot(contains('query-token')));
      final report = AiReportResult.fromJson({
        'provider': 'local',
        'result_source': 'local',
        'analysis_available': true,
        'format': 'certificate',
        'style': 'brief',
        'warnings': [],
        'text': 'Справка\nОбщая площадь квартир — 424,9 м².',
      });
      final result = await tester.runAsync(() async {
        final pdf = await buildQueryPdf(preview, null);
        final document = await AiReportExport.pdf.build(preview, report);
        expect(ascii.decode(document.take(4).toList()), '%PDF');
        final markdown = await AiReportExport.markdown.build(preview, report);
        return (ascii.decode(pdf.take(4).toList()), utf8.decode(markdown));
      });
      expect(result!.$1, '%PDF');
      expect(result.$2, contains('Документ составлен по данным организации'));
      expect(result.$2, isNot(contains('подготовлен ИИ')));
      expect(result.$2, isNot(contains('Исходные показатели')));
      expect(report.forClipboard(preview, null), report.text);
    },
  );

  testWidgets('Выгрузка с личными данными только после подтверждения', (
    tester,
  ) async {
    final files = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('miguelruivo.flutter.plugins.filepicker'),
      (call) async {
        expect(call.method, 'save');
        expect(call.arguments['bytes'], [80, 75]);
        files.add(call.arguments['fileName']);
        return '/saved.xlsx';
      },
    );
    final requests = await startPulse(tester, private: true);
    await askPulse(tester, areaQuery);
    await tapPulse(tester, find.byTooltip('Экспорт результата'));
    await tapPulse(tester, find.text('XLSX · пересчитать'));
    await tapPulse(tester, find.text('Отмена'));
    expect(files, isEmpty);
    expect(requests, hasLength(2));
    await tapPulse(tester, find.byTooltip('Экспорт результата'));
    await tapPulse(tester, find.text('XLSX · пересчитать'));
    await tapPulse(tester, find.text('Продолжить'));
    expect(files.single, endsWith('.xlsx'));
    expect(requests.last.data, {
      'plan_token': 'query-token',
      'format': 'xlsx',
      'limit': 100,
    });
    expect(requests.last.receiveTimeout, const Duration(minutes: 5));
    await tapPulse(tester, find.byTooltip('Экспорт результата'));
    await tapPulse(tester, find.text('CSV · пересчитать'));
    await tapPulse(tester, find.text('Все результаты'));
    await tapPulse(tester, find.text('Продолжить'));
    expect(files.last, endsWith('.csv'));
    expect(requests.last.data, {'plan_token': 'query-token', 'format': 'csv'});
  });

  test('Серверная выгрузка использует токен и формат', () async {
    final dio = Dio();
    addTearDown(dio.close);
    late RequestOptions request;
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          request = options;
          handler.resolve(Response(requestOptions: options, data: [80, 75]));
        },
      ),
    );
    final api = IncidentAiReplyService(dio);
    expect(await api.exportQuery('query-token', 'xlsx', CancelToken()), [
      80,
      75,
    ]);
    expect(request.path, '/ai-reports/query/export');
    expect(request.responseType, ResponseType.bytes);
    expect(request.data, {'plan_token': 'query-token', 'format': 'xlsx'});
    expect(request.extra[offlineNoStoreExtraKey], isTrue);
  });
}
