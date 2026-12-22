import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/ai_report.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/ai_analytics_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/retry_interceptor.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';

class _Fixture {
  final requests = <RequestOptions>[];
  bool canQuery = true;
  bool permission = true;
  bool deny = false;
  bool echo = true;
  bool search = true;
  bool searchV2 = false;
  bool holdPage = false;
  bool allowExport = false;
  List<String> options = const [];
  bool holdExport = false;
  String? denyExport;
  final files = <String>[];
  VoidCallback? completePage;
  int total = 2;
  int cursor = 1;
  String? clipboard;

  Future<void> open(
    WidgetTester tester, {
    bool superadmin = true,
    bool noOrganization = false,
  }) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    await TenantService.setOrganization(
      noOrganization ? null : 1,
      isSuperadmin: superadmin,
    );
    addTearDown(TenantService.clear);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('miguelruivo.flutter.plugins.filepicker'),
      (call) async {
        expect(call.method, 'save');
        expect(call.arguments['bytes'], [80, 75]);
        files.add(call.arguments['fileName']);
        return '/saved';
      },
    );
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final dio = Dio();
    addTearDown(dio.close);
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          requests.add(request);
          if (request.path == '/ai-reports/organizations/export') {
            if (denyExport != null) {
              handler.reject(
                DioException.badResponse(
                  statusCode: 403,
                  requestOptions: request,
                  response: Response(
                    requestOptions: request,
                    statusCode: 403,
                    data: utf8.encode(jsonEncode({'detail': denyExport})),
                  ),
                ),
              );
              return;
            }
            void respond() => handler.resolve(
              Response(
                requestOptions: request,
                data: [80, 75],
                statusCode: 200,
              ),
            );
            if (holdExport) {
              completePage = respond;
            } else {
              respond();
            }
            return;
          }
          final catalog = request.path == '/ai-reports/catalog';
          final body = request.data as Map? ?? {};
          final all =
              (catalog ? request.queryParameters : body)['all_organizations'] ==
              true;
          final direct = request.path == '/ai-reports/direct/preview';
          final offset = body['offset'] as int? ?? 0;
          if (deny && !catalog) {
            handler.reject(
              DioException.badResponse(
                statusCode: 403,
                requestOptions: request,
                response: Response(requestOptions: request, statusCode: 403),
              ),
            );
            return;
          }
          final data = <String, dynamic>{
            if (all && echo) 'all_organizations': true,
            if (request.path == '/ai-reports/search/catalog') ...{
              'sources': [
                {'id': 'houses', 'title': 'Дома'},
              ],
              'permissions': ['pulse_search.read', 'pulse_search.save'],
              'google_enabled': true,
            } else if (catalog) ...{
              'search_v2': searchV2 && !all,
              'today': '2026-12-22',
              'organization_function': 'both',
              'can_query_all_organizations': canQuery,
              'assistant': all || !noOrganization,
              'direct': true,
              'record_search': all && search,
              'record_sources': ['Сотрудники', 'Дома', 'Лицевые счета'],
              'reports': [
                if (!noOrganization || all)
                  {
                    'kind': 'executive',
                    'title': all ? 'Общая сводка' : 'Моя сводка',
                    'description': 'Данные за период',
                    'monthly': true,
                    'can_filter': true,
                    'rights': [
                      ['report.read'],
                    ],
                  },
              ],
            } else ...{
              if (direct) ...{
                'assistant': body['assistant'],
                'topics': body['topics'],
                if (body['local_only'] != true) 'options': options,
              },
              'title': 'Тест показателей',
              'period': 'Декабрь',
              'prepared_at': '2026-12-22T09:00:00+03:00',
              'has_data': true,
              'metrics': {'Итого': '18'},
              'notes': [],
              if (!all) 'snapshot': 'local',
              if (all) ...{
                'snapshot': null,
                'unavailable': null,
                'local_answer': 'Сводные данные',
                'local_records': [
                  {
                    'Организация': offset == 0 ? 'Север' : 'Восток',
                    'Дома': '9',
                  },
                ],
                'local_total': total,
                'next_offset': offset == 0 ? cursor : null,
              },
              if (direct &&
                  options.isNotEmpty &&
                  body['local_only'] != true) ...{
                'has_data': false,
                'metrics': {},
                'local_answer': 'Уточните вопрос.',
                'local_records': [],
                'local_total': 0,
                'next_offset': null,
              },
            },
          };
          void resolve() => handler.resolve(
            Response(requestOptions: request, data: data, statusCode: 200),
          );
          if (holdPage && offset != 0) {
            completePage = resolve;
          } else {
            resolve();
          }
        },
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          isOfflineProvider.overrideWithValue(false),
          permissionStateProvider.overrideWithBuild(
            (_, _) => PermissionSnapshot(
              isLoaded: true,
              // Нет legacy-прав администратора. Общий поиск проверяет pulse_search.read.
              permissions: {
                'report.read': permission,
                'pulse_search.read': permission && search,
                'pulse_search.export': allowExport,
                'data.export': allowExport,
              },
            ),
          ),
        ],
        child: const MaterialApp(home: AiAnalyticsScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }
}

Future<void> _tap(WidgetTester tester, String title) async {
  final item = find.text(title);
  if (item.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      item,
      160,
      scrollable: find
          .byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          )
          .hitTestable()
          .first,
    );
  }
  await tester.ensureVisible(item);
  await tester.pumpAndSettle();
  expect(item.hitTestable(), findsOneWidget);
  await tester.tap(item);
  await tester.pumpAndSettle();
}

Future<void> _manual(WidgetTester tester) async {
  await _tap(tester, 'Все организации');
  await _tap(tester, 'Общая сводка');
  expect(find.text('Вся организация'), findsNothing);
  await _tap(tester, 'Проверить показатели');
}

void main() {
  testWidgets(
    'Подсказка сохраняет раздел и все организации при поиске и выгрузке',
    (tester) async {
      const option = 'Сколько домов каждого типа?';
      final app = _Fixture()
        ..allowExport = true
        ..options = [option];
      await app.open(tester);
      await _tap(tester, 'Все организации');
      await _tap(tester, 'Pulse AI');
      await _tap(tester, 'Все доступные разделы');
      await _tap(tester, 'Дома');
      await tester.enterText(
        find.byKey(const ValueKey('pulse_question')),
        'Типы',
      );
      await tester.pumpAndSettle();
      await _tap(tester, 'Показать результат');
      await _tap(tester, option);
      final selection = {
        'topics': [],
        'all_organizations': true,
        'local_only': true,
        'assistant': {'format': 'answer', 'question': 'Раздел: Дома. $option'},
      };
      expect(app.requests.last.path, '/ai-reports/direct/preview');
      expect(app.requests.last.data, selection);
      await _tap(tester, 'Выгрузить список');
      await _tap(tester, 'CSV');
      await _tap(tester, 'Все результаты');
      await _tap(tester, 'Продолжить');
      expect(app.requests.last.path, '/ai-reports/organizations/export');
      expect(app.requests.last.data['selection'], selection);
      expect(app.requests.any((r) => r.path.contains('/generate')), isFalse);
      await tester.tap(find.byTooltip('Закрыть').last);
      await tester.pumpAndSettle();
      expect(find.text(option), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'Общий поиск по ЛС блокированных домов без темы даже при автоподборе',
    (tester) async {
      final app = _Fixture()..allowExport = true;
      await app.open(tester);
      await _tap(tester, 'Все организации');
      await _tap(tester, 'Pulse AI');
      await _tap(tester, 'Автоподбор');
      await _tap(tester, 'Примеры по типу дома');
      const question = 'Все данные по ЛС домов блокированной застройки';
      await _tap(tester, question);
      await _tap(tester, 'Показать результат');
      expect(app.requests.last.path, '/ai-reports/direct/preview');
      expect(app.requests.last.data, {
        'topics': [],
        'all_organizations': true,
        'assistant': {'format': 'answer', 'question': question},
      });
      await _tap(tester, 'Выгрузить список');
      await _tap(tester, 'CSV');
      await _tap(tester, 'Все результаты');
      await _tap(tester, 'Продолжить');
      expect(app.requests.last.path, '/ai-reports/organizations/export');
      expect(app.requests.last.data['selection']['topics'], isEmpty);
      expect(app.requests.last.data, isNot(contains('limit')));
      expect(tester.takeException(), isNull);
    },
  );

  for (final superadmin in [true, false]) {
    testWidgets(
      'Нужны оба разрешения для переключения (superadmin=$superadmin)',
      (tester) async {
        final app = _Fixture()..canQuery = !superadmin;
        await app.open(tester, superadmin: superadmin);
        expect(find.text('Все организации'), findsNothing);
        await _tap(tester, 'Моя сводка');
        await _tap(tester, 'Проверить показатели');
        expect(find.textContaining('Тест показателей'), findsOneWidget);
        for (final request in app.requests) {
          expect(request.queryParameters, isNot(contains('all_organizations')));
          expect(
            request.data as Map? ?? {},
            isNot(contains('all_organizations')),
          );
        }
      },
    );
  }

  testWidgets(
    'Без домашней организации выбор остаётся, отчёт и копирование работают без прав поиска',
    (tester) async {
      final app = _Fixture()..search = false;
      await app.open(tester, noOrganization: true);
      expect(app.requests.single.queryParameters, isEmpty);
      expect(find.text('Нет доступных отчётов.'), findsOneWidget);
      await _manual(tester);
      expect(find.text('Сводные данные'), findsOneWidget);
      expect(find.text('Итого'), findsOneWidget);
      expect(find.text('Pulse AI недоступен.'), findsNothing);
      expect(find.text('Отправить в Pulse AI'), findsNothing);
      expect(find.text('Сформировать отчёт'), findsNothing);
      await _tap(tester, 'Скопировать сводку');
      expect(app.clipboard, contains('Все организации'));
      expect(app.clipboard, contains('Итого: 18'));
      expect(app.clipboard, isNot(contains('Север')));
      await _tap(tester, 'Показать ещё');
      await _tap(tester, 'Скопировать загруженные · 2');
      await _tap(tester, 'Скопировать · 2');
      expect(app.clipboard, contains('Север'));
      expect(app.clipboard, contains('Восток'));
      expect(app.requests.map((r) => r.path), [
        '/ai-reports/catalog',
        '/ai-reports/catalog',
        '/ai-reports/executive/preview',
        '/ai-reports/executive/preview',
      ]);
      expect(app.requests[1].queryParameters, {'all_organizations': true});
      for (final request in app.requests.skip(2)) {
        expect(request.data['all_organizations'], true);
        expect(request.data, isNot(contains('assistant')));
        expect(request.data, isNot(contains('location_id')));
        expect(request.extra[offlineNoStoreExtraKey], true);
      }
      expect(app.requests.last.data['offset'], 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Переключение очищает вопрос, пустые темы и раздел идут только в direct/preview',
    (tester) async {
      final app = _Fixture();
      await app.open(tester);
      await _tap(tester, 'Pulse AI');
      final field = find.byKey(const ValueKey('pulse_question'));
      await tester.enterText(field, 'Локальный вопрос');
      await tester.pumpAndSettle();
      await _tap(tester, 'Все организации');
      expect(find.text('Локальный вопрос'), findsNothing);
      await _tap(tester, 'Все доступные разделы');
      await _tap(tester, 'Сотрудники');
      await tester.enterText(field, 'Составь отчёт');
      await tester.pumpAndSettle();
      expect(find.text('Спросить Pulse AI'), findsNothing);
      await _tap(tester, 'Показать результат');
      expect(find.text('Сводные данные'), findsOneWidget);
      final post = app.requests.last;
      expect(post.path, '/ai-reports/direct/preview');
      expect(post.data, {
        'topics': [],
        'all_organizations': true,
        'assistant': {
          'format': 'answer',
          'question': 'Раздел: Сотрудники. Составь отчёт',
        },
      });
      await _tap(tester, 'Показать ещё');
      expect(app.requests.last.data['offset'], 1);
      expect(app.requests.last.data['all_organizations'], true);
      await tester.tap(find.byTooltip('Закрыть'));
      await tester.pumpAndSettle();
      await _tap(tester, 'Текущая организация');
      expect(find.text('Составь отчёт'), findsNothing);
      expect(find.text('Сотрудники'), findsNothing);
      expect(
        app.requests.any(
          (r) =>
              r.path.contains('/generate') ||
              r.path.contains('/query/') ||
              r.path.contains('/search/'),
        ),
        false,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Список на 100 тысяч записей копирует только загруженные без новых запросов',
    (tester) async {
      final app = _Fixture()..total = 100000;
      await app.open(tester);
      await _manual(tester);
      await _tap(tester, 'Скопировать загруженные · 1');
      expect(find.text('Выгрузить список'), findsNothing);
      expect(app.clipboard, isNull);
      await _tap(tester, 'Скопировать · 1');
      expect(app.clipboard, contains('1 из 100000'));
      expect(app.clipboard, contains('Север'));
      expect(app.clipboard, isNot(contains('Восток')));
      expect(app.requests.where((r) => r.method == 'POST'), hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('При смене охвата поиск V2 и его история закрываются', (
    tester,
  ) async {
    final app = _Fixture()..searchV2 = true;
    await app.open(tester);
    await _tap(tester, 'Pulse AI');
    expect(find.text('История'), findsOneWidget);
    final field = find.byKey(const ValueKey('pulse_question'));
    await tester.enterText(field, 'Локальный вопрос V2');
    await tester.pumpAndSettle();
    await _tap(tester, 'Все организации');
    expect(find.text('История'), findsNothing);
    expect(find.text('Избранное'), findsNothing);
    expect(find.text('Локальный вопрос V2'), findsNothing);
    await tester.enterText(field, 'Список организаций');
    await tester.pumpAndSettle();
    await _tap(tester, 'Показать результат');
    expect(app.requests.last.path, '/ai-reports/direct/preview');
    expect(app.requests.last.data['topics'], isEmpty);
    await tester.tap(find.byTooltip('Закрыть'));
    await tester.pumpAndSettle();
    await _tap(tester, 'Текущая организация');
    expect(find.text('История'), findsOneWidget);
    expect(find.text('Список организаций'), findsNothing);
    final local = app.requests.where((r) => r.path.contains('/search/'));
    expect(local, hasLength(2));
    expect(
      local.every(
        (r) =>
            r.path.endsWith('/search/catalog') &&
            r.queryParameters.isEmpty &&
            r.data == null,
      ),
      true,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Прямой вопрос только по разрешённым темам, курсор не равен числу строк',
    (tester) async {
      final app = _Fixture()
        ..search = false
        ..total = 4
        ..cursor = 3;
      await app.open(tester);
      await _tap(tester, 'Все организации');
      await _tap(tester, 'Pulse AI');
      await _tap(tester, 'Выбрать темы');
      await _tap(tester, 'Общая сводка');
      await tester.enterText(
        find.byKey(const ValueKey('pulse_question')),
        'Составь отчёт',
      );
      await tester.pumpAndSettle();
      await _tap(tester, 'Показать результат');
      expect(app.requests.last.data['topics'], ['executive']);
      expect(app.requests.last.data['assistant']['format'], 'answer');
      expect(find.text('Сводные данные'), findsOneWidget);
      await _tap(tester, 'Показать ещё');
      expect(app.requests.last.data['offset'], 3);
      expect(app.requests.last.data['all_organizations'], true);
      await tester.tap(find.byTooltip('Обновить показатели'));
      await tester.pumpAndSettle();
      expect(
        find.text('Данные изменились. Обновите показатели.'),
        findsNothing,
      );
      expect(find.text('Записи из базы · 1 из 4'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Выгрузка XLSX из общей сводки повторяет исходные фильтры без страниц',
    (tester) async {
      final app = _Fixture()..allowExport = true;
      await app.open(tester);
      await _manual(tester);
      final first = app.requests.last;
      await _tap(tester, 'Показать ещё');
      await _tap(tester, 'Выгрузить список');
      await _tap(tester, 'XLSX');
      await _tap(tester, 'Продолжить');
      final request = app.requests.last;
      expect(request.path, '/ai-reports/organizations/export');
      expect(request.data, {
        'kind': 'executive',
        'selection': first.data,
        'format': 'xlsx',
        'limit': 100,
      });
      expect(request.data['selection']['all_organizations'], true);
      expect(request.receiveTimeout, const Duration(minutes: 5));
      expect(request.extra[offlineBypassExtraKey], true);
      expect(request.extra[offlineNoStoreExtraKey], true);
      expect(request.extra[offlineSkipFallbackExtraKey], true);
      expect(app.files.single, endsWith('.xlsx'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Выгрузка всех результатов поиска по организациям одним запросом CSV',
    (tester) async {
      final app = _Fixture()
        ..allowExport = true
        ..total = 100000;
      await app.open(tester);
      await _tap(tester, 'Все организации');
      await _tap(tester, 'Pulse AI');
      await _tap(tester, 'Все доступные разделы');
      await _tap(tester, 'Сотрудники');
      await tester.enterText(
        find.byKey(const ValueKey('pulse_question')),
        'Список',
      );
      await tester.pumpAndSettle();
      await _tap(tester, 'Показать результат');
      final first = app.requests.last;
      await _tap(tester, 'Выгрузить список');
      await _tap(tester, 'CSV');
      await _tap(tester, 'Все результаты');
      await _tap(tester, 'Продолжить');
      final request = app.requests.last;
      expect(request.path, '/ai-reports/organizations/export');
      expect(request.data, {
        'kind': 'direct',
        'selection': first.data,
        'format': 'csv',
      });
      expect(
        request.data['selection']['assistant']['question'],
        'Раздел: Сотрудники. Список',
      );
      expect(app.requests.where((r) => r.method == 'POST'), hasLength(2));
      expect(app.files.single, endsWith('.csv'));
      expect(tester.takeException(), isNull);
    },
  );

  for (final leave in ['отмена', 'смена сеанса']) {
    testWidgets('Выгрузка не сохраняет запоздалый файл — $leave', (
      tester,
    ) async {
      final app = _Fixture()
        ..allowExport = true
        ..holdExport = true;
      await app.open(tester);
      await _manual(tester);
      await _tap(tester, 'Выгрузить список');
      await _tap(tester, 'CSV');
      await tester.tap(find.text('Продолжить'));
      for (var i = 0; i < 10 && app.completePage == null; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final pending = app.requests.last;
      expect(pending.path, '/ai-reports/organizations/export');
      expect(pending.cancelToken?.isCancelled, false);
      if (leave == 'отмена') {
        await tester.tap(find.text('Отмена'));
      } else {
        await TenantService.setOrganization(1);
      }
      await tester.pumpAndSettle();
      expect(pending.cancelToken?.isCancelled, true);
      expect(find.text('Готовим файл…'), findsNothing);
      app.completePage!();
      await tester.pumpAndSettle();
      expect(app.files, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Выгрузка отличает отказ источника от отзыва системных прав', (
    tester,
  ) async {
    final app = _Fixture()
      ..allowExport = true
      ..denyExport = 'Недостаточно прав для этого поиска.';
    await app.open(tester);
    await _manual(tester);
    await _tap(tester, 'Выгрузить список');
    await _tap(tester, 'XLSX');
    await _tap(tester, 'Продолжить');
    expect(find.textContaining('Недостаточно прав'), findsOneWidget);
    app.denyExport = 'superadmin_required';
    await _tap(tester, 'Продолжить');
    expect(find.text('Выгрузить список'), findsNothing);
    expect(find.text('Сводные данные'), findsNothing);
    expect(find.text('Продолжить'), findsNothing);
    expect(app.files, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Потеря доступа закрывает подтверждение без копирования', (
    tester,
  ) async {
    final app = _Fixture();
    await app.open(tester);
    await _manual(tester);
    await _tap(tester, 'Скопировать загруженные · 1');
    expect(find.text('Скопировать · 1'), findsOneWidget);
    await TenantService.setOrganization(1);
    await tester.pumpAndSettle();
    expect(find.text('Скопировать · 1'), findsNothing);
    expect(find.text('Сводные данные'), findsNothing);
    expect(app.clipboard, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Запоздалая страница не возвращается после смены сеанса', (
    tester,
  ) async {
    final app = _Fixture()..holdPage = true;
    await app.open(tester);
    await _manual(tester);
    final more = find.text('Показать ещё');
    await tester.scrollUntilVisible(
      more,
      180,
      scrollable: find
          .descendant(
            of: find.byType(CustomScrollView).last,
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(more.hitTestable(), findsOneWidget);
    await tester.tap(more);
    for (var i = 0; i < 10 && app.completePage == null; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final pending = app.requests.last;
    expect(pending.data['offset'], 1);
    await TenantService.setOrganization(2);
    await tester.pumpAndSettle();
    expect(pending.cancelToken!.isCancelled, true);
    app.completePage!();
    await tester.pumpAndSettle();
    expect(find.text('Сводные данные'), findsNothing);
    expect(find.text('Скопировать сводку'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final change in ['права', 'сеанс']) {
    testWidgets('Общая сводка исчезает при изменении доступа ($change)', (
      tester,
    ) async {
      final app = _Fixture();
      await app.open(tester);
      await _manual(tester);
      expect(find.text('Сводные данные'), findsOneWidget);
      if (change == 'права') {
        app.permission = false;
        ProviderScope.containerOf(
          tester.element(find.byType(AiAnalyticsScreen, skipOffstage: false)),
          listen: false,
        ).invalidate(permissionStateProvider);
      } else {
        await TenantService.setOrganization(1, isSuperadmin: true);
      }
      await tester.pumpAndSettle();
      expect(find.text('Сводные данные'), findsNothing);
      expect(find.text('Скопировать сводку'), findsNothing);
      expect(
        find.text('Доступ изменился. Откройте отчёт заново.'),
        findsOneWidget,
      );
      expect(app.requests.last.queryParameters, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Сервер отклонил обновление общей сводки', (tester) async {
    final app = _Fixture();
    await app.open(tester);
    await _manual(tester);
    app.deny = true;
    await tester.tap(find.byTooltip('Обновить показатели'));
    await tester.pumpAndSettle();
    expect(find.text('Сводные данные'), findsNothing);
    expect(find.text('Скопировать сводку'), findsNothing);
    expect(
      find.text('Доступ изменился. Откройте отчёт заново.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('При несовпадении охвата ответа показатели не показываются', (
    tester,
  ) async {
    final app = _Fixture();
    await app.open(tester);
    await _tap(tester, 'Все организации');
    app.echo = false;
    await _tap(tester, 'Общая сводка');
    await _tap(tester, 'Проверить показатели');
    expect(find.text('Сводные данные'), findsNothing);
    expect(find.text('Скопировать сводку'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test(
    'Только общие данные допускают ответ без токена и признака недоступности',
    () {
      final data = {
        'title': 'Сводка',
        'period': 'Декабрь',
        'prepared_at': '2026-12-22T09:00:00+03:00',
        'metrics': {'Сумма': '12'},
        'notes': [],
        'has_data': true,
      };
      expect(() => AiReportPreview.fromJson(data), throwsFormatException);
      final all = {...data, 'all_organizations': true};
      expect(AiReportPreview.fromJson(all).allOrganizations, true);
      expect(
        () => AiReportPreview.fromJson({...all, 'snapshot': 'invalid'}),
        throwsFormatException,
      );
    },
  );
}
