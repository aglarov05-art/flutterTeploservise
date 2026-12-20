import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/organization_models.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/ai_analytics_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';

const areaQuery = 'Общая площадь квартир';
const scalarValue = '123 456,7 м²';

Map<String, dynamic> pulsePreview({
  String view = 'number',
  String format = 'answer',
  String? mode,
  String? reformulation,
  int groups = 3,
}) {
  final clarify = mode != null;
  final scalar = !clarify && view == 'number';
  final trend = !clarify && view == 'line';
  final count = clarify
      ? 0
      : scalar
      ? 1
      : trend
      ? 12
      : groups;
  final title = clarify
      ? 'Уточните запрос'
      : trend
      ? 'Оплаты по месяцам'
      : scalar
      ? areaQuery
      : 'Площадь квартир по домам';
  final values = [61, 52, 72, 81, 92, 82, 83, 106, 92, 131, 118, 148];
  const months = [
    'Янв',
    'Фев',
    'Мар',
    'Апр',
    'Май',
    'Июн',
    'Июл',
    'Авг',
    'Сен',
    'Окт',
    'Ноя',
    'Дек',
  ];
  String group(int i) => trend ? months[i] : 'Дом ${i + 1}';
  num value(int i) => scalar
      ? 123456.7
      : trend
      ? values[i] * 1000
      : count == 3
      ? [76891.4, 35162.2, 11403.1][i]
      : 1000 + (count - i) * 613.5;
  final answer = clarify
      ? 'Площадь каких объектов посчитать?'
      : scalar
      ? '$areaQuery — $scalarValue.'
      : trend
      ? 'С января по декабрь сумма оплат выросла с 61 000 ₽ до 148 000 ₽.'
      : 'Больше всего площади у дома 1. Всего домов — $count.';
  return {
    'title': title,
    'period': trend ? '2026 год' : 'Вся история',
    'assistant': {'format': format, 'question': 'Расчёт показателей'},
    'topics': [],
    'metrics': {if (!clarify) title: scalar ? scalarValue : '$count'},
    'notes': [],
    'prepared_at': '2026-12-20T14:00:00+03:00',
    'has_data': !clarify,
    if (!clarify) 'snapshot': 'query-snapshot',
    'local_answer': answer,
    'local_result': {
      if (reformulation != null) ...{
        'plan_source': 'chromium',
        'reformulation': reformulation,
      },
      'kind': clarify
          ? 'clarify'
          : scalar
          ? 'scalar'
          : trend
          ? 'series'
          : 'table',
      'view': clarify ? 'auto' : view,
      'columns': [
        if (!clarify && !scalar)
          {'id': 'g0', 'type': 'text', 'label': trend ? 'Месяц' : 'Дом'},
        if (!clarify)
          {
            'id': 'm0',
            'type': trend ? 'money' : 'area',
            'unit': trend ? '₽' : 'м²',
            'label': trend ? 'Оплачено' : 'Площадь',
          },
      ],
      'rows': [
        for (var i = 0; i < count; i++) [if (!scalar) group(i), value(i)],
      ],
      'display_rows': [
        for (var i = 0; i < count; i++)
          [
            if (!scalar) group(i),
            scalar
                ? scalarValue
                : trend
                ? '${values[i]} 000 ₽'
                : count == 3
                ? ['76 891,4 м²', '35 162,2 м²', '11 403,1 м²'][i]
                : '${value(i).toString().replaceAll('.', ',')} м²',
          ],
      ],
      'coverage': {
        'counted': clarify ? 0 : 2345,
        'missing': clarify ? 0 : 12,
        'field': clarify
            ? ''
            : trend
            ? 'Оплачено'
            : 'Площадь',
      },
      'explanation': [
        if (trend)
          'Учтены оплаты через кассу и банк.'
        else ...[
          'Только действующие лицевые счета.',
          'Доли одного помещения учтены один раз.',
        ],
      ],
      if (!clarify) 'plan_token': 'query-token',
      'log_id': 9,
      'followups': [if (scalar) 'По домам', if (!trend) 'Средняя площадь'],
      if (clarify)
        'clarify': {
          'question': answer,
          'options': ['Площадь квартир', 'Площадь домов'],
          'needs_llm': mode != 'off',
          'mode': mode,
        },
    },
  };
}

Future<List<RequestOptions>> startPulse(
  WidgetTester tester, {
  String? mode,
  String? queryMode,
  String? reformulation,
  bool legacy = false,
  bool private = false,
  bool forbid = false,
  bool expire = false,
  Size size = const Size(340, 620),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final requests = <RequestOptions>[];
  final dio = Dio();
  addTearDown(dio.close);
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (request, handler) {
        final path = request.path;
        requests.add(request);
        final Object data;
        if (path.endsWith('/catalog')) {
          data = {
            'today': '2026-12-20',
            'organization_function': 'both',
            'direct': true,
            'assistant': true,
            'query_engine': !legacy,
            'pulse_query_llm_mode': ?(queryMode ?? mode),
            'record_search': true,
            'reports': [],
          };
        } else if (path.endsWith('/generate')) {
          data = {
            'style': 'analysis',
            'provider': 'local',
            'result_source': 'local',
            'analysis_available': true,
            'warnings': [],
            'text': 'Документ. $areaQuery — $scalarValue.',
          };
        } else if (path.endsWith('/feedback')) {
          data = {'ok': true};
        } else if (path.endsWith('/export')) {
          data = [80, 75];
        } else {
          final task = request.data['assistant'];
          final question = task['question'] as String;
          final continuation = request.data['continuation'] != null;
          if ((forbid && continuation) || (expire && path.endsWith('/plan'))) {
            handler.reject(
              DioException(
                requestOptions: request,
                type: DioExceptionType.badResponse,
                response: Response(
                  requestOptions: request,
                  statusCode: forbid ? 403 : 409,
                ),
              ),
            );
            return;
          }
          final page = pulsePreview(
            format: task['format'],
            reformulation: !continuation ? reformulation : null,
            mode: question == 'площадь' && !path.endsWith('/plan')
                ? mode
                : null,
            view: question == 'По домам'
                ? 'bar'
                : question.contains('Динамика')
                ? 'line'
                : task['view'] ?? 'number',
          );
          if (private) page['local_result']['contains_pii'] = true;
          if (legacy) page.remove('local_result');
          data = page;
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
        isOfflineProvider.overrideWithValue(false),
        currentOrganizationFunctionProvider.overrideWithBuild(
          (_, _) => OrganizationFunction.both,
        ),
        permissionStateProvider.overrideWithBuild(
          (_, _) => PermissionSnapshot(
            isLoaded: true,
            isAdmin: true,
            permissions: {
              'scope.all_objects': true,
              'account.read': true,
              'report.read': true,
            },
          ),
        ),
      ],
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        home: const AiAnalyticsScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tapPulse(tester, find.text('Pulse AI'));
  return requests;
}

Future<void> tapPulse(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> askPulse(WidgetTester tester, String question) async {
  await tester.enterText(
    find.byKey(const ValueKey('pulse_question')),
    question,
  );
  await tester.pumpAndSettle();
  await tapPulse(tester, find.text('Найти в базе'));
}
