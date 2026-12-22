import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/organization_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/ai_analytics_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/pulse_search_service.dart';
import 'package:teploservice_flutter/services/retry_interceptor.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/widgets/pulse_query/result_chart.dart';

import 'support/pulse_query.dart';

const _permission = 'pulse_search.read';
const _question = 'Найди дом 05:04:0000424:84';
const _home = {
  'title': 'Дом на Летней',
  'ref': {'kind': 'houses', 'id': 14},
  'fields': {'Кадастр': '05:04:0000424:84', 'Телефон': '89995553322'},
  'match': {'type': 'exact', 'field': 'Кадастр'},
};
const _basic = {
  'version': 2,
  'intent': 'lookup',
  'status': 'ok',
  'answer': 'Найдено два дома',
  'total': 2,
  'groups': [],
  'warnings': [],
  'continuation': 'search-only',
};

class _Fake {
  _Fake({this.full = false});
  final bool full;
  bool allowed = true;
  bool owned = true;
  bool canExport = true;
  bool canReadHouse = false;
  bool denyPreview = false;
  bool denyExport = false;
  bool raw = true;
  final requests = <RequestOptions>[];
  Iterable<String> get keys => full
      ? PermissionKey.allKeys.where((k) => k.startsWith('pulse_'))
      : [_permission];

  Object respond(RequestOptions request) {
    final path = request.path;
    final body = request.data;
    if (path == '/ai-reports/search/export') return [80, 75];
    if (path == '/locations/14') {
      return {
        'id': 14,
        'name': 'Переулок Летний, 14',
        'latitude': 55.1,
        'longitude': 33.9,
        'created_at': '2026-01-15T00:00:00Z',
        'cadastral_number': '05:04:0000424:84',
      };
    }
    if (path == '/ai-reports/catalog') {
      return {
        'today': '2026-12-20',
        'organization_function': 'both',
        'search_v2': true,
        'record_search': false,
        'reports': [],
      };
    }
    if (path.endsWith('/search/catalog')) {
      return {
        'sources': [
          {'id': 'houses', 'title': 'Дома'},
          {'id': 'accounts', 'title': 'Лицевые счета'},
        ],
        'permissions': keys.toList(),
        'google_raw': raw,
        'google_enabled': full,
        'can_manage': full,
      };
    }
    if (path.endsWith('/settings')) {
      if (request.method == 'PUT') raw = body['google_raw'];
      return {'google_raw': raw};
    }
    if (path.endsWith('/records/houses/14')) {
      return {
        ..._home,
        'related': [
          {'id': 'accounts', 'title': 'Лицевые счета'},
          {'id': 'phones', 'title': 'Телефоны'},
        ],
      };
    }
    if (path.endsWith('/related')) {
      return {..._basic, 'answer': 'Связанные счета'};
    }
    if (path.endsWith('/drilldown')) {
      return {..._basic, 'answer': 'Расшифровка'};
    }
    if (path.endsWith('/history') || path.endsWith('/saved')) {
      return {
        'items': [
          {
            'id': 89,
            'name': 'Мои дома',
            'shared': !owned,
            'can_edit': owned,
            'can_share': owned,
            'owned': owned,
          },
        ],
      };
    }
    if (path.endsWith('/dashboard')) {
      return {
        'ids': [89],
      };
    }
    if (path.endsWith('/schedules') || path.endsWith('/alerts')) {
      return {
        'items': [
          {
            'id': 7,
            'name': 'Сверка показателей',
            'frequency': 'weekly',
            'weekday': 1,
            'hour': 9,
            'minute': 15,
            'saved_id': 89,
            'enabled': true,
          },
        ],
      };
    }
    if (path.endsWith('/notifications')) {
      return {
        'items': [
          {
            'id': 1,
            'title': 'Сумма изменилась',
            'read': false,
            'created_at': '2026-12-31T23:00:00Z',
            'saved_id': 89,
          },
        ],
      };
    }
    if (path.endsWith('/preview')) {
      if (body['saved_id'] != null || body['question'] == 'Расчёт') {
        final preview = pulsePreview(
          view: body['saved_id'] != null ? 'bar' : 'table',
        );
        return {..._basic, ...preview, 'answer': preview['local_answer']};
      }
      if (body['question'] == 'Переформулировка') {
        return {
          ..._basic,
          'source': 'chromium',
          'reformulation': 'Покажи площадь помещений',
        };
      }
      if (body['question'] == 'Уточнить') {
        return {
          ..._basic,
          'status': 'clarify',
          'options': ['Какие дома без кадастровых номеров?'],
        };
      }
      if (body['question'] == 'Подскажи') {
        const text = 'Сколько домов ИЖС?';
        return {
          ..._basic,
          'status': 'clarify',
          'options': [text],
          'suggestions': [
            {
              'question': text,
              'parameters': [
                {
                  'label': 'Тип дома',
                  'kind': 'choice',
                  'value': 'ИЖС',
                  'choices': ['ИЖС', 'МКД'],
                },
              ],
            },
          ],
        };
      }
      if (body['notification_id'] != null) {
        return {..._basic, 'answer': 'Снимок по расписанию'};
      }
      final page = body['offset'] != null;
      return {
        ..._basic,
        if (!page) 'next_offset': 1,
        'groups': [
          {
            'entity': 'houses',
            'title': 'Дома',
            'total': 2,
            'items': [
              if (!page) _home else {..._home, 'title': 'Второй дом'},
            ],
          },
        ],
      };
    }
    return <String, dynamic>{};
  }

  Future<ProviderContainer> open(
    WidgetTester tester, {
    bool composer = true,
  }) async {
    tester.view.physicalSize = const Size(340, 620);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final dio = Dio();
    addTearDown(dio.close);
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          requests.add(request);
          if ((denyPreview && request.path.endsWith('/preview')) ||
              (denyExport && request.path.endsWith('/export'))) {
            handler.reject(
              DioException(
                requestOptions: request,
                response: Response(requestOptions: request, statusCode: 403),
              ),
            );
            return;
          }
          handler.resolve(
            Response(
              requestOptions: request,
              data: respond(request),
              statusCode: 200,
            ),
          );
        },
      ),
    );
    final container = ProviderContainer(
      overrides: [
        dioProvider.overrideWithValue(dio),
        isOfflineProvider.overrideWithValue(false),
        currentOrganizationFunctionProvider.overrideWithBuild(
          (_, _) => OrganizationFunction.both,
        ),
        permissionStateProvider.overrideWithBuild(
          (_, _) => PermissionSnapshot(
            isLoaded: true,
            isAdmin: full,
            permissions: {
              if (full) PermissionKey.dataExport: canExport,
              if (canReadHouse) PermissionKey.savedLocationRead: true,
              for (final key in keys) key: true,
              _permission: allowed,
            },
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: AiAnalyticsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    if (composer) await tapPulse(tester, find.text('Pulse AI'));
    return container;
  }
}

void main() {
  testWidgets('Уточнение исходного расчёта сохраняет его контекст', (
    tester,
  ) async {
    final api = _Fake(full: true);
    await api.open(tester);
    await askPulse(tester, 'Расчёт');
    await tester.scrollUntilVisible(
      find.text('Средняя площадь'),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tapPulse(tester, find.text('Средняя площадь'));
    expect(api.requests.last.data, {
      'question': 'Средняя площадь',
      'continuation': 'search-only',
      'google_raw': true,
    });
  });
  testWidgets('Пример ИЖС запускает поиск v2 с выбором объёма выгрузки', (
    tester,
  ) async {
    final api = _Fake(full: true);
    await api.open(tester);
    await tapPulse(tester, find.text('Примеры по типу дома'));
    await tapPulse(tester, find.text('Все данные по ИЖС'));
    await tapPulse(tester, find.text('Найти в базе'));
    expect(api.requests.last.path, '/ai-reports/search/preview');
    expect(api.requests.last.data['question'], 'Все данные по ИЖС');
    await tapPulse(tester, find.byTooltip('Экспорт результата'));
    await tapPulse(tester, find.text('XLSX'));
    expect(find.text('Все результаты'), findsOneWidget);
    expect(find.text('Первые 100 строк'), findsOneWidget);
    await tapPulse(tester, find.text('Отмена'));
    expect(tester.takeException(), isNull);
  });

  test(
    'Матрица поиска учитывает отказ администратора и сервер без нового ключа',
    () {
      expect(
        const PermissionSnapshot(
          isLoaded: true,
          isAdmin: true,
          permissions: {'scope.all_objects': true},
        ).canSearchAiRecords,
        isTrue,
      );
      expect(
        const PermissionSnapshot(
          isLoaded: true,
          isAdmin: true,
          permissions: {'scope.all_objects': true, _permission: false},
        ).canSearchAiRecords,
        isFalse,
      );
      expect(
        const PermissionSnapshot(
          isLoaded: true,
          permissions: {_permission: true},
        ).canSearchAiRecords,
        isTrue,
      );
      expect(
        const PermissionSnapshot(
          permissions: {_permission: true},
        ).canSearchAiRecords,
        isFalse,
      );
    },
  );
  testWidgets(
    'Кадастр и раздел передаются отдельно, пагинация и карточка проверяют права',
    (tester) async {
      final api = _Fake();
      final container = await api.open(tester);
      await tapPulse(tester, find.text('Все доступные разделы'));
      await tapPulse(tester, find.text('Дома'));
      await askPulse(tester, _question);
      expect(api.requests.last.path, '/ai-reports/search/preview');
      expect(api.requests.last.data, {
        'source': 'houses',
        'question': _question,
        'view': 'auto',
        'google_raw': false,
      });
      expect(find.text('Кадастр · 05:04:0000424:84'), findsOneWidget);
      expect(find.textContaining('89995553322'), findsNothing);
      expect(find.byTooltip('Экспорт результата'), findsNothing);
      expect(find.text('В избранное'), findsNothing);
      await tapPulse(tester, find.text('Показать ещё'));
      expect(api.requests.last.data, {
        'continuation': 'search-only',
        'offset': 1,
      });
      expect(find.text('Второй дом'), findsOneWidget);
      await tapPulse(tester, find.text('Дом на Летней'));
      expect(api.requests.last.path, '/ai-reports/search/records/houses/14');
      expect(find.text('Телефоны'), findsNothing);
      await tapPulse(tester, find.text('Лицевые счета'));
      expect(api.requests.last.path, '/ai-reports/search/related');
      expect(api.requests.last.data, {
        'continuation': 'search-only',
        'kind': 'houses',
        'id': 14,
        'source': 'accounts',
      });
      expect(find.text('Связанные счета'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Дом на Летней'), findsOneWidget);
      api.allowed = false;
      container.invalidate(permissionStateProvider);
      await tester.pumpAndSettle();
      expect(find.text('Дом на Летней'), findsNothing);
      expect(find.text('Откройте каталог заново.'), findsOneWidget);
      for (final req in api.requests.where(
        (r) => r.path.startsWith('/ai-reports/'),
      )) {
        expect(req.headers['Cache-Control'], 'no-store');
        expect(req.extra[offlineBypassExtraKey], true);
        expect(req.extra[offlineNoStoreExtraKey], true);
        expect(req.extra[offlineSkipFallbackExtraKey], true);
        expect(req.extra[retrySkipExtraKey], true);
      }
    },
  );
  testWidgets('Уточнение, предупреждение и избранное работают через поиск v2', (
    tester,
  ) async {
    final api = _Fake(full: true);
    await api.open(tester);
    expect(find.textContaining('исходный текст целиком'), findsOneWidget);
    await askPulse(tester, 'Уточнить');
    expect(api.requests.last.data['google_raw'], true);
    expect(find.text('Возможно, вы имели в виду…'), findsOneWidget);
    expect(find.text('Изменить вопрос'), findsOneWidget);
    await tapPulse(tester, find.text('Какие дома без кадастровых номеров?'));
    expect(api.requests.last.data, {
      'question': 'Какие дома без кадастровых номеров?',
      'local_only': true,
      'google_raw': false,
    });
    expect(find.byTooltip('Экспорт результата'), findsOneWidget);
    await tapPulse(tester, find.text('В избранное'));
    await tester.enterText(find.byType(TextField).last, 'Номера домов');
    await tapPulse(tester, find.text('Сохранить'));
    expect(api.requests.last.data, {
      'name': 'Номера домов',
      'continuation': 'search-only',
      'shared': false,
    });
  });
  testWidgets('Параметры варианта редактируются локально в выбранном разделе', (
    tester,
  ) async {
    final api = _Fake(full: true);
    await api.open(tester);
    await tapPulse(tester, find.text('Все доступные разделы'));
    await tapPulse(tester, find.text('Дома'));
    await askPulse(tester, 'Подскажи');
    final count = api.requests.length;
    expect(find.text('Сколько домов ИЖС?'), findsOneWidget);
    await tapPulse(tester, find.text('Изменить параметры'));
    await tapPulse(tester, find.text('ИЖС'));
    await tapPulse(tester, find.text('МКД').last);
    expect(find.text('Сколько домов МКД?'), findsOneWidget);
    expect(api.requests, hasLength(count));
    await tapPulse(tester, find.text('Получить ответ'));
    expect(api.requests, hasLength(count + 1));
    expect(api.requests.last.path, '/ai-reports/search/preview');
    expect(api.requests.last.data, {
      'question': 'Сколько домов МКД?',
      'source': 'houses',
      'google_raw': false,
      'local_only': true,
    });
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Сколько домов ИЖС?'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'Выгрузка v2 валидирует число строк и запрашивает весь CSV без limit',
    (tester) async {
      final files = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('miguelruivo.flutter.plugins.filepicker'),
        (call) async {
          expect(call.method, 'save');
          expect(call.arguments['bytes'], [80, 75]);
          files.add(call.arguments['fileName']);
          return '/saved';
        },
      );
      final api = _Fake(full: true);
      await api.open(tester);
      await askPulse(tester, _question);
      await tapPulse(tester, find.byTooltip('Экспорт результата'));
      await tapPulse(tester, find.text('XLSX'));
      expect(find.text('Первые 100 строк'), findsOneWidget);
      final field = find.byKey(const ValueKey('pulse_export_limit'));
      for (final value in ['', '0', '101']) {
        await tester.enterText(field, value);
        await tester.pumpAndSettle();
        expect(find.text('Введите число от 1 до 100'), findsOneWidget);
        expect(
          tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Продолжить'),
              )
              .enabled,
          false,
        );
      }
      await tester.enterText(field, '17');
      await tester.pumpAndSettle();
      await tapPulse(tester, find.text('Продолжить'));
      expect(files.single, endsWith('.xlsx'));
      final export = api.requests.last;
      expect(export.path, '/ai-reports/search/export');
      expect(export.data, {
        'continuation': 'search-only',
        'format': 'xlsx',
        'limit': 17,
      });
      expect(export.receiveTimeout, const Duration(minutes: 5));
      expect(export.extra[offlineBypassExtraKey], true);
      expect(export.extra[offlineNoStoreExtraKey], true);
      await tapPulse(tester, find.byTooltip('Экспорт результата'));
      await tapPulse(tester, find.text('CSV'));
      await tapPulse(tester, find.text('Все результаты'));
      expect(field, findsNothing);
      api.denyExport = true;
      await tapPulse(tester, find.text('Продолжить'));
      expect(find.textContaining('Недостаточно прав'), findsOneWidget);
      expect(files, hasLength(1));
      api.denyExport = false;
      await tapPulse(tester, find.text('Продолжить'));
      expect(files.last, endsWith('.csv'));
      expect(api.requests.last.data, {
        'continuation': 'search-only',
        'format': 'csv',
      });
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('Отзыв прав в v2 закрывает выбор выгрузки до запроса', (
    tester,
  ) async {
    final api = _Fake(full: true);
    final container = await api.open(tester);
    await askPulse(tester, _question);
    await tapPulse(tester, find.byTooltip('Экспорт результата'));
    await tapPulse(tester, find.text('CSV'));
    await tapPulse(tester, find.text('Все результаты'));
    api.allowed = false;
    container.invalidate(permissionStateProvider);
    await tester.pumpAndSettle();
    expect(find.text('Все результаты', skipOffstage: false), findsNothing);
    expect(find.text('Дом на Летней', skipOffstage: false), findsNothing);
    expect(api.requests.any((r) => r.path.endsWith('/export')), false);
    expect(tester.takeException(), isNull);
  });
  testWidgets('История повторно исполняется по id без исходного текста', (
    tester,
  ) async {
    final api = _Fake();
    await api.open(tester);
    await tapPulse(tester, find.text('История'));
    await tapPulse(tester, find.text('Мои дома'));
    expect(api.requests.last.data, {'history_id': 89});
  });
  testWidgets('Панель строит диаграмму из свежего ответа избранного запроса', (
    tester,
  ) async {
    final api = _Fake(full: true);
    await api.open(tester);
    await tapPulse(tester, find.text('Моя панель'));
    expect(api.requests.last.data, {'saved_id': 89});
    expect(find.byType(QueryChart), findsOneWidget);
  });
  testWidgets(
    'Запись после сортировки сохраняет исходный номер строки расчёта',
    (tester) async {
      final api = _Fake(full: true);
      await api.open(tester);
      await askPulse(tester, 'Расчёт');
      await tapPulse(tester, find.text('Площадь').first);
      await tapPulse(tester, find.byTooltip('Показать записи').first);
      expect(api.requests.last.path, '/ai-reports/search/drilldown');
      expect(api.requests.last.data, {'row': 2, 'continuation': 'search-only'});
      expect(api.requests.where((r) => r.path.contains('/query/')), isEmpty);
    },
  );
  testWidgets('Настройка Google требует подтверждения при включении', (
    tester,
  ) async {
    final api = _Fake(full: true)..raw = false;
    await api.open(tester, composer: false);
    await tapPulse(tester, find.text('Настройки поиска'));
    await tapPulse(tester, find.text('Передавать исходный вопрос в Google'));
    expect(api.requests.where((r) => r.method == 'PUT'), isEmpty);
    await tapPulse(tester, find.text('Включить'));
    expect(api.requests.singleWhere((r) => r.method == 'PUT').data, {
      'google_raw': true,
    });
  });
  testWidgets('Уведомление открывает снимок и показывает московское время', (
    tester,
  ) async {
    final api = _Fake(full: true);
    await api.open(tester);
    await tapPulse(tester, find.byTooltip('Разделы поиска'));
    await tapPulse(tester, find.text('Уведомления'));
    expect(find.text('01.01.2027 02:00 МСК'), findsOneWidget);
    await tapPulse(tester, find.text('Сумма изменилась'));
    expect(
      api.requests[api.requests.length - 2].path,
      '/ai-reports/analytics/notifications/1/read',
    );
    expect(api.requests.last.data, {'notification_id': 1});
    expect(find.text('Снимок по расписанию'), findsOneWidget);
  });
  testWidgets(
    'Условия для показателя учитывают время МСК и десятичную запятую',
    (tester) async {
      final api = _Fake(full: true);
      await api.open(tester);
      await tapPulse(tester, find.text('Избранное'));
      await tapPulse(tester, find.byTooltip('Действия с запросом'));
      await tapPulse(tester, find.text('Уведомлять при изменении'));
      await tester.enterText(find.byType(TextField), '133,5');
      await tapPulse(tester, find.text('Сохранить'));
      expect(api.requests.last.path, '/ai-reports/analytics/alerts');
      expect(api.requests.last.data, {
        'saved_id': 89,
        'frequency': 'daily',
        'hour': 9,
        'minute': 0,
        'weekday': 1,
        'day': 1,
        'comparison': 'gt',
        'threshold': 133.5,
      });
    },
  );

  testWidgets(
    'Смена организации закрывает результат, карточку и открытое окно сохранения',
    (tester) async {
      final api = _Fake(full: true);
      final container = await api.open(tester);
      await askPulse(tester, _question);
      await tapPulse(tester, find.text('В избранное'));
      await tester.enterText(
        find.byType(TextField).last,
        'Только для этой организации',
      );
      container.read(currentOrganizationProvider.notifier).set(94001);
      await tester.pumpAndSettle();
      expect(
        find.text('Только для этой организации', skipOffstage: false),
        findsNothing,
      );
      expect(find.text('Дом на Летней', skipOffstage: false), findsNothing);
      expect(find.text(_question, skipOffstage: false), findsNothing);
      expect(api.requests.where((r) => r.path.endsWith('/saved')), isEmpty);
      expect(find.text('Откройте каталог заново.'), findsOneWidget);
    },
  );
  testWidgets('Задания приостанавливаются и удаляются после подтверждения', (
    tester,
  ) async {
    final api = _Fake(full: true);
    await api.open(tester);
    await tapPulse(tester, find.byTooltip('Разделы поиска'));
    await tapPulse(tester, find.text('Расписания'));
    expect(find.text('Каждую неделю · Пн · 09:15 МСК'), findsOneWidget);
    await tapPulse(tester, find.byTooltip('Приостановить'));
    final patch = api.requests.singleWhere((r) => r.method == 'PATCH');
    expect(patch.path, '/ai-reports/analytics/schedules/7');
    expect(patch.data, {'enabled': false});
    await tapPulse(tester, find.byTooltip('Удалить'));
    expect(api.requests.where((r) => r.method == 'DELETE'), isEmpty);
    await tapPulse(tester, find.text('Удалить'));
    expect(
      api.requests.singleWhere((r) => r.method == 'DELETE').path,
      patch.path,
    );
  });
  testWidgets(
    'Изменение названия и общедоступности не передаёт исходный вопрос',
    (tester) async {
      final api = _Fake(full: true);
      await api.open(tester);
      await tapPulse(tester, find.text('Избранное'));
      await tapPulse(tester, find.byTooltip('Действия с запросом'));
      await tapPulse(tester, find.text('Изменить запрос'));
      await tester.enterText(find.byType(TextField), 'Дома участка');
      await tapPulse(tester, find.text('Поделиться с организацией'));
      await tapPulse(tester, find.text('Сохранить'));
      final patch = api.requests.singleWhere((r) => r.method == 'PATCH');
      expect(patch.path, '/ai-reports/search/saved/89');
      expect(patch.data, {'name': 'Дома участка', 'shared': true});
    },
  );
  testWidgets('Очистка истории оставляет избранное и допускает отмену', (
    tester,
  ) async {
    final api = _Fake();
    await api.open(tester);
    await tapPulse(tester, find.text('История'));
    await tapPulse(tester, find.text('Очистить историю'));
    await tapPulse(tester, find.text('Отмена'));
    expect(api.requests.where((r) => r.method == 'DELETE'), isEmpty);
    await tapPulse(tester, find.text('Очистить историю'));
    await tapPulse(tester, find.text('Очистить'));
    expect(
      api.requests.singleWhere((r) => r.method == 'DELETE').path,
      '/ai-reports/search/history',
    );
  });

  test('Право нового поиска не открывает старые маршруты администратора', () {
    expect(
      const PermissionSnapshot(
        isLoaded: true,
        permissions: {_permission: true, 'scope.all_objects': true},
      ).canSearchLegacyAiRecords,
      isFalse,
    );
  });
  testWidgets('Владелец общего запроса не меняется при его открытии коллегой', (
    tester,
  ) async {
    final api = _Fake(full: true)..owned = false;
    await api.open(tester);
    await tapPulse(tester, find.text('Избранное'));
    await tapPulse(tester, find.byTooltip('Действия с запросом'));
    expect(find.text('Удалить'), findsNothing);
    expect(find.text('Изменить запрос'), findsNothing);
    expect(find.text('Запускать по расписанию'), findsOneWidget);
  });
  testWidgets(
    'Выбор строки на графике передаёт исходный индекс и продолжение',
    (tester) async {
      final api = _Fake(full: true);
      await api.open(tester);
      await tapPulse(tester, find.text('Избранное'));
      await tapPulse(tester, find.text('Мои дома'));
      await tapPulse(tester, find.text('Показать записи'));
      await tapPulse(tester, find.text('Дом 2 · 35 162,2 м²'));
      expect(api.requests.last.path, '/ai-reports/search/drilldown');
      expect(api.requests.last.data, {'row': 1, 'continuation': 'search-only'});
    },
  );

  testWidgets(
    'Формулировка от Google показывается отдельно, поиск идёт через сервер',
    (tester) async {
      final api = _Fake(full: true);
      await api.open(tester);
      await askPulse(tester, 'Переформулировка');
      expect(find.text('Понял вопрос так'), findsOneWidget);
      expect(find.text('Покажи площадь помещений'), findsOneWidget);
      expect(
        api.requests.where((r) => r.method == 'POST').single.path,
        '/ai-reports/search/preview',
      );
    },
  );

  testWidgets('Права на сохранение и выгрузку проверяются независимо', (
    tester,
  ) async {
    final api = _Fake(full: true)..canExport = false;
    await api.open(tester);
    await askPulse(tester, _question);
    expect(find.byTooltip('Экспорт результата'), findsNothing);
    await tapPulse(tester, find.text('В избранное'));
    expect(find.text('Поделиться с организацией'), findsNothing);
  });
  testWidgets('Доступ к истории сохраняется без права на избранное', (
    tester,
  ) async {
    await _Fake().open(tester);
    expect(find.text('История'), findsOneWidget);
    expect(find.text('Избранное'), findsNothing);
    expect(find.text('Моя панель'), findsNothing);
    await tapPulse(tester, find.byTooltip('Разделы поиска'));
    expect(find.text('Уведомления'), findsNothing);
    expect(find.text('Настройки поиска'), findsNothing);
  });

  testWidgets(
    'Переход в карточку дома загружает его заново по id без локального кэша',
    (tester) async {
      final api = _Fake()..canReadHouse = true;
      await api.open(tester);
      await askPulse(tester, _question);
      await tapPulse(tester, find.text('Дом на Летней'));
      await tapPulse(tester, find.text('Информация о доме'));
      expect(api.requests.last.path, '/locations/14');
      expect(api.requests.last.extra[offlineNoStoreExtraKey], true);
      expect(find.text('05:04:0000424:84'), findsOneWidget);
    },
  );

  testWidgets(
    'Отказ в доступе при уточнении уничтожает предыдущий ответ без отката к /direct',
    (tester) async {
      final api = _Fake(full: true);
      await api.open(tester);
      await askPulse(tester, _question);
      api.denyPreview = true;
      final input = find.byKey(const ValueKey('pulse_search_follow_up'));
      await tester.drag(find.byType(ListView), const Offset(0, -500));
      await tester.pumpAndSettle();
      await tester.ensureVisible(input);
      await tester.enterText(input, 'Покажи только первые');
      await tapPulse(tester, find.byTooltip('Найти в базе'));
      expect(find.text('Откройте каталог заново.'), findsOneWidget);
      expect(find.text('Дом на Летней', skipOffstage: false), findsNothing);
      expect(api.requests.where((r) => r.path.contains('/direct/')), isEmpty);
    },
  );
  test(
    'Ошибки экспорта и условий показывают подсказки без отражения исходного текста',
    () {
      String message(int code, String detail) {
        final request = RequestOptions(path: '/ai-reports/search/export');
        return pulseSearchError(
          DioException(
            requestOptions: request,
            response: Response(
              requestOptions: request,
              statusCode: code,
              data: {'detail': detail},
            ),
          ),
        );
      }

      expect(message(413, 'приватный текст'), contains('Уточните запрос'));
      expect(
        message(422, 'приватный текст'),
        isNot(contains('приватный текст')),
      );
      expect(
        message(
          422,
          'Для уведомления выберите один показатель или число записей.',
        ),
        contains('один показатель'),
      );
    },
  );
}
