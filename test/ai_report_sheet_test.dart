import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/ai_report.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/reports/report_scope.dart';
import 'package:teploservice_flutter/services/ai_report_pdf.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/retry_interceptor.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/widgets/ai_report_sheet.dart';

import 'incident_ai_verification_fixture.dart';

const _preview = {
  'title': 'Анализ задолженности и собираемости',
  'period': 'Март 2026',
  'metrics': {
    'Валовой долг на конец': '2 750 345,19 ₽',
    'В том числе просрочка': '1 560 432,00 ₽',
    'Долг без просрочки': '1 189 913,19 ₽',
    'Изменение валового долга': '+200,00 ₽',
  },
  'notes': ['Есть пропуски в данных.'],
  'has_data': true,
  'snapshot': 'opaque',
  'prepared_at': '2026-03-30T22:52:00Z',
};
const _text =
    'На конец марта задолженность составила 2 750 345,19 ₽. За месяц она выросла на 200 ₽.';
const _warning = 'Сверьте числа в тексте отчёта.';
final _incidentPreview = {
  ..._preview,
  'title': 'Инциденты за месяц',
  'metrics': {'Отключений': '3', 'Дом А': '2', 'Котельная А': '1'},
  'notes': <String>[],
  'local_labels': {
    'Дом А': 'ул. Садовая, дом 19',
    'Котельная А': 'Центральная',
  },
};
const _incidentText = 'Дом А остался без отопления. Котельная А в работе.';

class _Api {
  Map<String, dynamic> preview = {..._preview};
  String text = _text;
  String? responseFormat;
  String provider = 'google_chromium';
  String? resultSource;
  bool? analysisAvailable;
  List<String> warnings = [_warning];
  int? error;
  bool streaming = false;
  Completer<void>? wait;
  final requests = <RequestOptions>[];
  Iterable<RequestOptions> get generations =>
      requests.where((r) => r.path.endsWith('/generate'));

  void handle(RequestOptions o, RequestInterceptorHandler handler) async {
    requests.add(o);
    final Object data;
    if (o.path.endsWith('/preview')) {
      data = preview;
    } else if (o.path.endsWith('/ai-verification')) {
      data = fakeGoogleFrame;
    } else {
      await wait?.future;
      if (error != null) {
        if (streaming) {
          handler.resolve(
            Response(
              requestOptions: o,
              statusCode: 200,
              data: {'ai_error_status': error, 'detail': 'Данные устарели.'},
            ),
          );
          return;
        }
        handler.reject(
          DioException(
            requestOptions: o,
            type: DioExceptionType.badResponse,
            response: Response(
              requestOptions: o,
              statusCode: error,
              data: {'detail': 'Данные устарели.'},
            ),
          ),
        );
        return;
      }
      data = {
        'text': text,
        'format': ?responseFormat,
        'style': o.data['style'],
        'provider': provider,
        if (resultSource != null) 'result_source': resultSource,
        if (analysisAvailable != null) 'analysis_available': analysisAvailable,
        'warnings': warnings,
      };
    }
    handler.resolve(Response(requestOptions: o, data: data, statusCode: 200));
  }
}

Future<void> _open(
  WidgetTester tester,
  _Api api, {
  bool offline = false,
  bool allowed = true,
  bool incidents = false,
  String? kind,
  AssistantTask? assistant,
}) async {
  tester.view.physicalSize = const Size(340, 620);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final dio = Dio()
    ..interceptors.add(InterceptorsWrapper(onRequest: api.handle));
  addTearDown(dio.close);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        dioProvider.overrideWithValue(dio),
        isOfflineProvider.overrideWithValue(offline),
        permissionStateProvider.overrideWithBuild(
          (_, _) => PermissionSnapshot(
            isLoaded: true,
            permissions: {
              if (incidents)
                'report.read': allowed
              else
                'analytics.read': allowed,
            },
          ),
        ),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              child: const Text('Открыть'),
              onPressed: () => showAiReport(
                context,
                kind: kind ?? (incidents ? 'month' : 'debt'),
                assistant: assistant,
                dateFrom: '2026-03-01',
                dateTo: kind == 'period'
                    ? '2026-03-15'
                    : incidents
                    ? null
                    : '2026-03-01',
                scope: incidents
                    ? null
                    : const ReportScope(
                        locationId: 7,
                        locationName: 'Скрытый адрес',
                      ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Открыть'));
  await tester.pumpAndSettle();
}

Future<void> _tap(
  WidgetTester tester,
  String label, {
  bool settle = true,
}) async {
  final button = find.text(label);
  await tester.ensureVisible(button);
  await tester.pumpAndSettle();
  await tester.tap(button);
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (kind, format) in [
    ('shift', AssistantFormat.report),
    ('month', AssistantFormat.memo),
    ('period', AssistantFormat.certificate),
    ('debt', AssistantFormat.letter),
  ]) {
    testWidgets('Поручение Pulse для $kind сохраняет фильтры и формат', (
      tester,
    ) async {
      final task = AssistantTask(
        'Подготовь документ за выбранный период',
        format,
      );
      final api = _Api()
        ..preview['assistant'] = task.toJson()
        ..responseFormat = 'answer';
      await _open(
        tester,
        api,
        kind: kind,
        incidents: kind != 'debt',
        assistant: task,
      );
      final preview = api.requests.single;
      expect(preview.path, '/ai-reports/$kind/preview');
      expect(preview.data, {
        'date_from': '2026-03-01',
        if (kind == 'period') 'date_to': '2026-03-15',
        if (kind == 'debt') ...{
          'date_to': '2026-03-01',
          'location_id': 7,
          'off_balance': 'exclude',
        },
        'assistant': task.toJson(),
      });
      await _tap(tester, 'Отправить в Pulse AI');
      final generate = api.generations.single;
      expect(generate.path, '/ai-reports/$kind/generate');
      expect(generate.data, {'snapshot': 'opaque', 'style': 'analysis'});
      expect(find.text(format.label), findsOneWidget);
      expect(find.text('Ответ'), findsNothing);
      expect(find.text(_text), findsOneWidget);
    });
  }

  testWidgets(
    'Названия подставляются на устройстве для таблицы, отчёта и копирования',
    (tester) async {
      final api = _Api()
        ..preview = {
          ..._incidentPreview,
          'organization_function': 'rso',
          'period': '01.03.2026 — 31.03.2026 (МСК)',
        }
        ..text = _incidentText;
      await _open(tester, api, incidents: true);
      expect(find.text('РСО — Инциденты за месяц'), findsOneWidget);
      expect(find.text('01.03.2026 — 31.03.2026 (МСК)'), findsOneWidget);
      expect(find.text('Дом по адресу ул. Садовая, дом 19'), findsOneWidget);
      expect(find.text('Котельная «Центральная»'), findsOneWidget);
      expect(find.textContaining('Расшифровка объектов'), findsNothing);
      expect(
        find.textContaining('обезличенные данные об авариях'),
        findsOneWidget,
      );
      expect(find.textContaining('категории причин'), findsOneWidget);
      expect(api.requests.single.data, {'date_from': '2026-03-01'});
      await _tap(tester, 'Сформировать отчёт');
      const displayed =
          'Дом по адресу ул. Садовая, дом 19 остался без отопления. Котельная «Центральная» в работе.';
      expect(find.text(displayed), findsOneWidget);
      expect(find.text(_incidentText), findsNothing);
      expect(
        find.textContaining('подставляет названия и адреса на устройстве'),
        findsOneWidget,
      );
      expect(api.generations.single.data, {
        'snapshot': 'opaque',
        'style': 'analysis',
      });
      String? copied;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await _tap(tester, 'Копировать');
      expect(
        copied,
        startsWith('РСО — Инциденты за месяц\n01.03.2026 — 31.03.2026 (МСК)\n'),
      );
      expect(copied, contains(displayed));
      expect(copied, isNot(contains(_incidentText)));
      api.preview.remove('local_labels');
      await tester.tap(find.byTooltip('Обновить показатели'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Расшифровка объектов'), findsNothing);
      expect(find.textContaining('Садовая'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'УК получает подсказку без котельных и подстановку полного названия',
    (tester) async {
      final api = _Api()
        ..preview = {
          ..._incidentPreview,
          'title': 'Инциденты УК за месяц',
          'organization_function': 'uk',
          'metrics': {'УК А': '3'},
          'local_labels': {'УК А': 'ООО «УК Пример»'},
        }
        ..text = 'Обратитесь в УК А.';
      await _open(tester, api, incidents: true);
      expect(find.text('УК — Инциденты за месяц'), findsOneWidget);
      expect(find.textContaining('котельн'), findsNothing);
      expect(find.textContaining('управляющих компаниях'), findsOneWidget);
      expect(find.text('ООО «УК Пример»'), findsOneWidget);
      await _tap(tester, 'Сформировать отчёт');
      expect(find.text('Обратитесь в ООО «УК Пример».'), findsOneWidget);
      expect(
        api.requests.any((r) => r.data.toString().contains('Пример')),
        isFalse,
      );
    },
  );

  test(
    'Текст сохраняет падежи, заменяет группы, не меняет неизвестные коды, инициалы и названия',
    () {
      final preview = AiReportPreview.fromJson({
        ..._incidentPreview,
        'metrics': {'Дом А': '1', 'Дом Б': '2', 'Затронуты': 'дома А и Б'},
        'local_labels': {
          'Котельная А': 'Центральная',
          'Котельная Б': 'Котельная № 9',
          'Дом А': 'ул. Мира, д. 5',
          'Дом Б': 'ул. Мира, д. 5',
          'Дом В': 'Ленина, 10',
          'Дом Г': 'ул. Мира, д. 4',
          'Дом Д': 'ул. Мира, д. 8а',
          'Дом Е': 'ул. Мира, д. 8, корп. 2',
          'Дом АА': 'ЖК «Лесной»',
          'УК А': 'ООО «Дом А»',
          'УК Б': '«Уют»',
        },
      });
      String show(String text) {
        final report = AiReportResult.fromJson({
          'provider': 'google_chromium',
          'style': 'brief',
          'warnings': [],
          'text': text,
        });
        final shown = report.displayText(preview);
        expect(report.text, text);
        expect(report.forClipboard(preview, null), contains(shown));
        return shown;
      }

      expect(
        show('По котельной А и котельной «Б».'),
        'По котельной «Центральная» и котельной № 9.',
      );
      expect(
        show('Остановили котельную "А".'),
        'Остановили котельную «Центральная».',
      );
      expect(
        show('В домах А, Б и В.'),
        'В домах по адресам «ул. Мира, д. 5», «ул. Мира, д. 5» и «Ленина, 10».',
      );
      expect(show('В домах Г, А и Д.'), 'В домах № 4, 5 и 8а (ул. Мира).');
      expect(
        show('По дому Г открыты 2 заявки, а по дому В — 1.'),
        'По дому № 4 (ул. Мира) открыты 2 заявки, а по адресу Ленина, 10 — 1.',
      );
      expect(
        show(
          'По объекту Дом В есть рост. Обращение привязано к объекту «Дом В». '
          'На объекте Дом В проверьте отопление. По объекту Дом Г данных нет.',
        ),
        'По адресу Ленина, 10 есть рост. Обращение привязано к дому по адресу Ленина, 10. '
        'В доме по адресу Ленина, 10 проверьте отопление. По дому № 4 (ул. Мира) данных нет.',
      );
      expect(show('На объекте Дом Я.'), 'На объекте Дом Я.');
      expect(
        show('У домов Г и Е.'),
        'У домов по адресам «ул. Мира, д. 4» и «ул. Мира, д. 8, корп. 2».',
      );
      expect(
        show('У дома А, в доме АА.'),
        'У дома по адресу ул. Мира, д. 5, в доме ЖК «Лесной».',
      );
      expect(
        show(
          'У Дом А под управлением УК А на конец периода открыт 1 инцидент.',
        ),
        'У дома по адресу ул. Мира, д. 5 под управлением ООО «Дом А» на конец периода открыт 1 инцидент.',
      );
      expect(
        show('В доме А. У «Дом Б» 2 случая. У Дом Я нет данных.'),
        'В доме по адресу ул. Мира, д. 5. У дома по адресу ул. Мира, д. 5 2 случая. У Дом Я нет данных.',
      );
      expect(show('В «УК А» и УК Б.'), 'В ООО «Дом А» и УК «Уют».');
      expect(
        show('  Без воды в домах «А»,\u00a0«Б» и «В».\n'),
        '  Без воды в домах по адресам «ул. Мира, д. 5»,\u00a0«ул. Мира, д. 5» и «Ленина, 10».\n',
      );
      const original =
          'А, Б и В. УК РФ и УК АО. Дом АБ, дом А. С. Пушкина, дом А-1, дом А2, дом Астрахани, дом а.';
      expect(show(original), original);
      expect(preview.displayMetrics.map((row) => row.key).toList(), [
        'Дом по адресу ул. Мира, д. 5',
        'Дом по адресу ул. Мира, д. 5',
        'Затронуты',
      ]);
      expect(
        preview.displayMetrics.last.value,
        'дома по адресам «ул. Мира, д. 5» и «ул. Мира, д. 5»',
      );
      expect(preview.metrics['Затронуты'], 'дома А и Б');
    },
  );

  testWidgets(
    'Проверка данных предшествует генерации, копия содержит период и предупреждение',
    (tester) async {
      final api = _Api();
      await _open(tester, api);
      expect(api.requests.single.path, '/ai-reports/debt/preview');
      expect(api.requests.single.headers, isNot(contains('X-AI-Wait')));
      expect(api.requests.single.receiveTimeout, const Duration(seconds: 70));
      expect(api.generations, isEmpty);
      expect(find.textContaining('31.03.2026 · 01:52 МСК'), findsOneWidget);
      await _tap(tester, 'Все показатели (4)');
      expect(find.text('Есть пропуски в данных.'), findsOneWidget);
      await _tap(tester, 'Кратко');
      await _tap(tester, 'Сформировать отчёт');
      final generated = api.generations.single;
      expect(generated.path, '/ai-reports/debt/generate');
      expect(generated.data, {'snapshot': 'opaque', 'style': 'brief'});
      expect(generated.headers['X-AI-Verification'], hasLength(32));
      expect(generated.headers['X-AI-Wait'], 'manual');
      expect(generated.receiveTimeout, Duration.zero);
      for (final req in api.requests) {
        expect(req.headers['Cache-Control'], 'no-store');
        expect(req.extra[offlineBypassExtraKey], isTrue);
        expect(req.extra[offlineNoStoreExtraKey], isTrue);
        expect(req.extra[retrySkipExtraKey], isTrue);
        expect(req.data.toString(), isNot(contains('Скрытый адрес')));
      }
      expect(find.text(_text), findsOneWidget);
      expect(find.text(_warning), findsOneWidget);
      expect(find.text('Сохранить PDF'), findsOneWidget);
      String? copied;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await _tap(tester, 'Копировать');
      expect(
        copied,
        allOf(contains('Март 2026'), contains(_text), contains(_warning)),
      );
      await _tap(tester, 'С анализом');
      await _tap(tester, 'Сформировать заново');
      expect(api.generations.last.data['style'], 'analysis');
      expect(tester.takeException(), isNull);
    },
  );

  for (final streaming in [false, true]) {
    testWidgets(
      streaming
          ? 'Устаревший снимок требует новой проверки после начала потока'
          : 'Устаревший снимок требует новой проверки',
      (tester) async {
        final api = _Api()
          ..error = 409
          ..streaming = streaming;
        await _open(tester, api);
        await _tap(tester, 'Сформировать отчёт');
        expect(find.text('Данные устарели.'), findsOneWidget);
        expect(find.text('Сформировать отчёт'), findsNothing);
        api.preview['snapshot'] = 'updated';
        api.error = null;
        await _tap(tester, 'Обновить показатели');
        expect(api.generations, hasLength(1));
        await _tap(tester, 'Сформировать отчёт');
        expect(api.generations.last.data['snapshot'], 'updated');
      },
    );
  }

  testWidgets(
    'Проверка Pulse AI привязана к запросу, отмена не показывает поздний результат',
    (tester) async {
      final api = _Api()..wait = Completer<void>();
      await _open(tester, api);
      await _tap(tester, 'Сформировать отчёт', settle: false);
      await tester.pump(const Duration(seconds: 1));
      await pumpVerificationUntil(
        tester,
        () => find
            .byKey(const Key('incident_ai_verification_image'))
            .evaluate()
            .isNotEmpty,
      );
      expect(api.requests.last.path, '/ai-reports/debt/ai-verification');
      expect(api.requests.last.headers, isNot(contains('X-AI-Wait')));
      expect(
        api.requests.last.data['request_id'],
        api.generations.single.headers['X-AI-Verification'],
      );
      await _tap(tester, 'Отменить');
      expect(api.generations.single.cancelToken!.isCancelled, isTrue);
      api.wait!.complete();
      await tester.pumpAndSettle();
      expect(find.text(_text), findsNothing);
      expect(find.text('Сформировать отчёт'), findsOneWidget);
    },
  );

  testWidgets('«Выйти» прерывает генерацию и закрывает окно отчёта', (
    tester,
  ) async {
    final api = _Api()..wait = Completer<void>();
    await _open(tester, api);
    await _tap(tester, 'Сформировать отчёт', settle: false);
    await tester.pump(const Duration(milliseconds: 200));
    final generation = api.generations.single;
    expect(generation.cancelToken!.isCancelled, isFalse);
    await tester.tap(find.text('Выйти'));
    await tester.pumpAndSettle();
    expect(generation.cancelToken!.isCancelled, isTrue);
    expect(find.byType(BottomSheet), findsNothing);
    api.wait!.complete();
    await tester.pump(const Duration(seconds: 2));
    expect(api.requests, hasLength(2));
    expect(find.text(_text), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Смена организации очищает отчёт', (tester) async {
    final api = _Api();
    await _open(tester, api);
    await _tap(tester, 'Сформировать отчёт');
    final container = ProviderScope.containerOf(
      tester.element(find.text(_text)),
      listen: false,
    );
    container.read(currentOrganizationProvider.notifier).set(42);
    await tester.pumpAndSettle();
    expect(find.text(_text), findsNothing);
    expect(find.textContaining('Скрытый адрес'), findsNothing);
    expect(find.textContaining('Доступ изменился'), findsOneWidget);
  });

  for (final mode in ['offline', 'forbidden', 'empty', 'disabled']) {
    testWidgets('ИИ-отчёт не отправляется — $mode', (tester) async {
      final api = _Api();
      if (mode == 'empty') {
        api.preview.addAll({
          'has_data': false,
          'snapshot': null,
          'metrics': <String, String>{},
        });
      }
      if (mode == 'disabled') {
        api.preview.addAll({
          'unavailable': 'Браузер отключён',
          'snapshot': null,
        });
      }
      await _open(
        tester,
        api,
        offline: mode == 'offline',
        allowed: mode != 'forbidden',
      );
      if (mode == 'offline' || mode == 'forbidden') {
        expect(api.requests, isEmpty);
      }
      expect(api.generations, isEmpty);
      if (mode == 'disabled') {
        expect(find.text('Pulse AI отключён'), findsOneWidget);
      }
      expect(find.text('Сформировать отчёт'), findsNothing);
    });
  }

  test('В имени PDF есть режим, обе границы отчёта и фактический стиль', () {
    AiReportResult result(String style) => AiReportResult.fromJson({
      'text': _text,
      'style': style,
      'provider': 'google_chromium',
      'warnings': <String>[],
    });
    AiReportPreview sample(String role, String title, String period) =>
        AiReportPreview.fromJson({
          ..._preview,
          'title': title,
          'period': period,
          'organization_function': role,
        });
    final brief = result('brief');
    final analysis = result('analysis');
    final uk = sample(
      'uk',
      'Инциденты УК за месяц',
      '01.11.2026 — 30.11.2026 (МСК)',
    );
    expect(
      uk.documentTitle,
      'УК — Инциденты за месяц · 01.11.2026 — 30.11.2026 (МСК)',
    );
    expect(
      brief.pdfFileName(uk),
      'УК — Инциденты за месяц — 01.11.2026–30.11.2026 — Кратко.pdf',
    );
    expect(analysis.pdfFileName(uk), endsWith(' — С анализом.pdf'));
    final range = sample(
      'rso',
      'Инциденты за период',
      '24.11.2026 — 07.12.2026 (МСК)',
    );
    expect(
      analysis.pdfFileName(range),
      'РСО — Инциденты за период — 24.11.2026–07.12.2026 — С анализом.pdf',
    );
    final day = sample('rso', 'Инциденты за период', '24.11.2026 (МСК)');
    expect(
      analysis.pdfFileName(day),
      'РСО — Инциденты за период — 24.11.2026 — С анализом.pdf',
    );
    final shift = sample(
      'both',
      'Инциденты за смену',
      '31.12.2026 12:00 — 01.01.2027 08:15 (МСК) · неполный период',
    );
    expect(
      brief.pdfFileName(shift),
      'УК + РСО — Инциденты за смену — 31.12.2026 12-00–01.01.2027 08-15 МСК · неполный — Кратко.pdf',
    );
    expect(
      brief.forClipboard(shift, null),
      startsWith('УК + РСО — Инциденты за смену\n${shift.period}'),
    );
    final filtered = sample(
      'both',
      'Инциденты за период',
      '01.11.2026 00:00 — 30.11.2026 19:30 (МСК) · неполный период · только завершённые на конец периода',
    );
    expect(
      analysis.pdfFileName(filtered),
      endsWith('только завершённые — С анализом.pdf'),
    );
    final debt = sample(
      'both',
      'Анализ задолженности и собираемости',
      'Сентябрь 2026 – сентябрь 2027 · месяцев с данными 11 из 13',
    );
    expect(
      analysis.pdfFileName(debt),
      'УК + РСО — Анализ задолженности и собираемости — Сентябрь 2026 – сентябрь 2027 · данные за 11 из 13 — С анализом.pdf',
    );
    expect(analysis.forClipboard(debt, null), contains(debt.period));
    for (final preview in [uk, range, day, shift, filtered, debt]) {
      final name = analysis.pdfFileName(preview);
      expect(name.length, lessThanOrEqualTo(120));
      expect(utf8.encode(name).length, lessThanOrEqualTo(255));
      expect(name, isNot(contains(':')));
      expect(name, isNot(contains('31.03.2026')));
    }
  });

  test('Многостраничный PDF с длинным русским текстом и таблицей', () async {
    final preview = AiReportPreview.fromJson({
      ..._preview,
      'metrics': {
        for (int i = 1; i <= 22; i++)
          'Задолженность и собираемость за период $i': '2 750 345,19 ₽',
      },
    });
    final report = AiReportResult.fromJson({
      'provider': 'google_chromium',
      'text': List.filled(68, _text).join('\n'),
      'style': 'analysis',
      'warnings': [_warning],
    });
    final bytes = await buildAiReportPdf(preview, report, scope: 'Все дома');
    expect(ascii.decode(bytes.take(5).toList()), '%PDF-');
    expect(bytes.length, greaterThan(5000));
  });

  test('PDF переносит длинные названия в тексте и таблице котельных', () async {
    final report = AiReportResult.fromJson({
      'provider': 'google_chromium',
      'text': _incidentText,
      'style': 'analysis',
      'warnings': <String>[],
    });
    final preview = AiReportPreview.fromJson({
      ..._incidentPreview,
      'metrics': {
        for (final code in 'АБВГДЕЖЗИКЛМНОПРСТУФХЦЧШЭЮЯ'.split(''))
          'Котельная $code': 'Длительность 5 минут',
      },
      'local_labels': {
        'Дом А': 'Улица Длинная ' * 700,
        for (final code in 'АБВГДЕЖЗИКЛМНОПРСТУФХЦЧШЭЮЯ'.split(''))
          'Котельная $code': 'Тепловой участок $code ${'А' * 180}',
      },
    });
    final bytes = await buildAiReportPdf(preview, report);
    final pages = RegExp(r'/Type\s*/Page\b').allMatches(latin1.decode(bytes));
    expect(pages.length, greaterThan(2));
    final huge = AiReportPreview.fromJson({
      ..._incidentPreview,
      'local_labels': {'Дом А': 'Название длинной улицы ' * 700},
    });
    final longPdf = await buildAiReportPdf(huge, report);
    expect(
      RegExp(r'/Type\s*/Page\b').allMatches(latin1.decode(longPdf)).length,
      greaterThan(2),
    );
  });

  testWidgets(
    'Локальный fallback не приписывается Pulse AI в UI и буфере обмена',
    (tester) async {
      final api = _Api()
        ..provider = 'local'
        ..resultSource = 'local_fallback'
        ..analysisAvailable = false
        ..text = 'Валовой долг на конец — 2 750 345,19 ₽.'
        ..warnings = <String>[];
      await _open(tester, api);
      await _tap(tester, 'Сформировать отчёт');
      expect(find.text('Локальные показатели отчёта'), findsOneWidget);
      expect(
        find.text(
          'Текстовый анализ ИИ недоступен. Показаны проверенные локальные показатели.',
        ),
        findsOneWidget,
      );
      expect(find.text('Комментарий Pulse AI'), findsNothing);
      expect(find.textContaining('Pulse AI ·'), findsNothing);

      String? copied;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await _tap(tester, 'Копировать');
      expect(
        copied,
        contains(
          'Текстовый анализ ИИ недоступен. Показаны локальные показатели отчёта.',
        ),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Локальный fallback при наличии local_answer не показывает заголовок «Комментарий Pulse AI»',
    (tester) async {
      final api = _Api()
        ..preview = {..._preview, 'local_answer': 'Найдено 2 записи по долгам.'}
        ..provider = 'local'
        ..text = 'Сводные показатели: Валовой долг — 2 750 345,19 ₽.'
        ..warnings = <String>[];
      tester.view.physicalSize = const Size(340, 620);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final dio = Dio()
        ..interceptors.add(InterceptorsWrapper(onRequest: api.handle));
      addTearDown(dio.close);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
            isOfflineProvider.overrideWithValue(false),
            permissionStateProvider.overrideWithBuild(
              (_, _) => const PermissionSnapshot(
                isLoaded: true,
                isAdmin: true,
                permissions: {
                  'analytics.read': true,
                  'scope.all_objects': true,
                },
              ),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  child: const Text('Открыть'),
                  onPressed: () => showAiReport(
                    context,
                    kind: 'debt',
                    dateFrom: '2026-03-01',
                    dateTo: '2026-03-01',
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Открыть'));
      await tester.pumpAndSettle();
      await _tap(tester, 'Сформировать отчёт');
      expect(find.text('Локальные показатели отчёта'), findsOneWidget);
      expect(
        find.text(
          'Текстовый анализ ИИ недоступен. Показаны проверенные локальные показатели.',
        ),
        findsOneWidget,
      );
      expect(find.text('Комментарий Pulse AI'), findsNothing);
      expect(find.textContaining('Pulse AI ·'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
