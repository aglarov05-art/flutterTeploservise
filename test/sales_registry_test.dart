import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/reports/sales_registry_screen.dart';
import 'package:teploservice_flutter/screens/reports_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_transport.dart';
import 'package:teploservice_flutter/services/retry_interceptor.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';

const _defaultSource = {
  'id': 'a',
  'name': 'Муниципальный реестр',
  'houses': 126,
  'premises': 510,
  'missing_houses': 51,
  'missing_premises': 70,
};

class _Fixture {
  final requests = <RequestOptions>[];
  final files = <String>[];
  final rights = {
    'report.read': true,
    'saved_location.read': true,
    'account.read': true,
    'data.export': true,
    'account.export': true,
  };
  bool hold = false;
  bool badFile = false;
  bool empty = false;
  int? error;
  VoidCallback? complete;
  final List<Map<String, dynamic>> sources = [_defaultSource];

  Future<void> open(
    WidgetTester tester, {
    bool offline = false,
    bool wide = false,
    bool catalog = false,
  }) async {
    tester.view.physicalSize = wide
        ? const Size(1100, 820)
        : const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    await TenantService.setOrganization(42);
    addTearDown(TenantService.clear);
    final dio = Dio();
    addTearDown(dio.close);
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          if (!request.path.startsWith('/ai-reports/sales-registry')) {
            handler.resolve(
              Response(requestOptions: request, statusCode: 200, data: []),
            );
            return;
          }
          requests.add(request);
          final data = request.data as Map;
          final units = data['entity'] == 'premises';
          final offset = (data['offset'] as int?) ?? 0;
          final missing = data['scope'] == 'missing';
          final save = request.path.endsWith('/export');
          void respond() {
            if (error != null) {
              handler.reject(
                DioException.badResponse(
                  statusCode: error!,
                  requestOptions: request,
                  response: Response(
                    requestOptions: request,
                    statusCode: error,
                  ),
                ),
              );
              return;
            }
            if (request.path.endsWith('/sources')) {
              handler.resolve(
                Response(
                  requestOptions: request,
                  statusCode: 200,
                  data: <String, dynamic>{'sources': sources},
                ),
              );
              return;
            }
            if (save) {
              final bytes = badFile
                  ? <int>[1, 2, 3]
                  : data['format'] == 'pdf'
                  ? '%PDF-1.6'.codeUnits
                  : <int>[80, 75, 3, 4, 0];
              handler.resolve(
                Response(requestOptions: request, statusCode: 200, data: bytes),
              );
              return;
            }
            final rows = [
              if (!empty)
                for (int i = offset; i < (offset + 50).clamp(0, 51); i++)
                  <String, dynamic>{
                    'id': i + 1,
                    'house_id': i + 1,
                    'number': units ? '0-А' : null,
                    'address':
                        'Республика Дагестан, город Махачкала, улица Пушкина, дом ${i + 1}',
                    'notes': 'Пометка при импорте',
                    'missing': missing,
                    'details': {
                      'ФИАС дома': '01234-${i + 1}',
                      'Сверка с ГИС ЖКХ': missing
                          ? 'Нет в ГИС ЖКХ'
                          : 'Без отметки',
                      if (!units) 'Помещений из источника': '18',
                      if (!missing) 'ГИС № дома': 'pBa00001',
                    },
                  },
            ];
            handler.resolve(
              Response(
                requestOptions: request,
                statusCode: 200,
                data: <String, dynamic>{'total': empty ? 0 : 51, 'rows': rows},
              ),
            );
          }

          if (hold) {
            complete = respond;
          } else {
            respond();
          }
        },
      ),
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('miguelruivo.flutter.plugins.filepicker'),
      (call) async {
        expect(call.method, 'save');
        final name = call.arguments['fileName'] as String;
        files.add(name);
        return '/saved/$name';
      },
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          isOfflineProvider.overrideWithValue(offline),
          permissionStateProvider.overrideWithBuild(
            (_, _) => PermissionSnapshot(isLoaded: true, permissions: rights),
          ),
        ],
        child: MaterialApp(
          theme: wide ? ThemeData.light() : ThemeData.dark(),
          home: catalog ? const ReportsScreen() : const SalesRegistryScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'Реестр на 320 px — страницы и оба формата выгружают все найденные помещения',
    (tester) async {
      final app = _Fixture();
      await app.open(tester);
      expect(app.requests.first.path, '/ai-reports/sales-registry/sources');
      expect(app.requests.first.data, isEmpty);
      expect(find.text('Загруженные реестры'), findsOneWidget);
      expect(find.text('Муниципальный реестр'), findsOneWidget);
      expect(find.text('Домов 126 · Помещений 510'), findsOneWidget);
      expect(find.textContaining('по отметке сверки'), findsOneWidget);
      expect(app.requests.last.data, {
        'source_id': 'a',
        'entity': 'houses',
        'scope': 'all',
        'offset': 0,
        'limit': 50,
        'search': '',
      });
      await _tap(tester, find.text('Помещения'));
      await _tap(tester, find.text('Нет в ГИС ЖКХ').first);
      final previous = app.requests.length;
      final field = find.byType(TextField);
      await tester.enterText(field, 'Пушкина');
      await tester.pump(const Duration(milliseconds: 150));
      await tester.enterText(field, ' Пушкина кв. 8 ');
      await tester.pump(const Duration(milliseconds: 340));
      await tester.pumpAndSettle();
      expect(app.requests.length, previous + 1);
      await _tap(tester, find.byTooltip('Следующая страница').first);
      final filters = {
        'source_id': 'a',
        'entity': 'premises',
        'scope': 'missing',
        'search': 'Пушкина кв. 8',
      };
      expect(app.requests.last.data, {...filters, 'limit': 50, 'offset': 50});
      await tester.scrollUntilVisible(
        find.textContaining('№ 0-А'),
        160,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.textContaining('№ 0-А'), findsOneWidget);
      for (final fmt in ['Excel', 'PDF']) {
        await _tap(tester, find.text(fmt));
        final request = app.requests.last;
        expect(request.path, '/ai-reports/sales-registry/export');
        final ext = fmt == 'Excel' ? 'xlsx' : 'pdf';
        expect(request.data, {...filters, 'format': ext});
        expect(request.responseType, ResponseType.bytes);
        expect(app.files.last, endsWith('.$ext'));
        expect(app.files.last, startsWith('Муниципальный реестр_'));
        expect(app.files.last, contains('Помещения_Нет_в_ГИС_ЖКХ'));
      }
      for (final r in app.requests) {
        expect(r.method, 'POST');
        for (final key in [
          offlineBypassExtraKey,
          offlineNoStoreExtraKey,
          offlineSkipFallbackExtraKey,
          retrySkipExtraKey,
          httpOnlyExtraKey,
        ]) {
          expect(r.extra[key], isTrue);
        }
      }
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'Вход из реестров без расчётных периодов и полная карточка дома',
    (tester) async {
      final app = _Fixture();
      await app.open(tester, wide: true, catalog: true);
      final entry = find.text(SalesRegistryScreen.title);
      await tester.scrollUntilVisible(
        entry,
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await _tap(tester, entry);
      expect(app.requests.last.data['entity'], 'houses');
      expect(find.textContaining('Помещений в реестре 18'), findsWidgets);
      await _tap(tester, find.byType(ExpansionTile).first);
      expect(find.text('01234-1'), findsOneWidget);
      expect(find.text('Без отметки'), findsOneWidget);
      expect(find.text('Пометка при импорте'), findsOneWidget);
      expect(
        find.text('Республика Дагестан, город Махачкала, улица Пушкина, дом 1'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
  for (final permission in [
    'saved_location.read',
    'account.read',
    'account.export',
    'data.export',
  ]) {
    testWidgets('Просмотр и выгрузка реестра без $permission', (tester) async {
      final app = _Fixture();
      app.rights.remove(permission);
      await app.open(tester);
      if (permission == 'saved_location.read') {
        expect(app.requests, isEmpty);
      } else if (permission == 'account.read') {
        expect(find.text('Помещения'), findsNothing);
        expect(find.textContaining('Помещений 510'), findsNothing);
        expect(find.text('Excel'), findsOneWidget);
      } else {
        if (permission == 'account.export') {
          expect(find.text('Excel'), findsOneWidget);
          await _tap(tester, find.text('Помещения'));
        }
        expect(find.text('Excel'), findsNothing);
        expect(find.text('PDF'), findsNothing);
      }
    });
  }
  for (final saving in [false, true]) {
    testWidgets(
      'Смена пользователя во время ${saving ? 'экспорта' : 'поиска'} отменяет ответ',
      (tester) async {
        final app = _Fixture();
        await app.open(tester);
        app.hold = true;
        await tester.tap(find.text(saving ? 'Excel' : 'Помещения'));
        await tester.pump(const Duration(milliseconds: 100));
        final req = app.requests.last;
        expect(app.complete, isNotNull);
        await TenantService.setOrganization(42);
        await tester.pumpAndSettle();
        expect(req.cancelToken?.isCancelled, true);
        app.complete!();
        await tester.pumpAndSettle();
        expect(find.textContaining('Доступ изменился'), findsOneWidget);
        expect(find.textContaining('Пушкина'), findsNothing);
        expect(app.files, isEmpty);
      },
    );
  }
  testWidgets('Ошибка сети, невалидный PDF и отзыв прав не оставляют файл', (
    tester,
  ) async {
    final app = _Fixture()..badFile = true;
    await app.open(tester);
    await _tap(tester, find.text('PDF'));
    expect(find.textContaining('ожидаемом формате'), findsOneWidget);
    app.error = 403;
    await _tap(tester, find.text('Excel'));
    expect(app.files, isEmpty);
    expect(find.textContaining('Доступ изменился'), findsOneWidget);
  });
  testWidgets('Без сети нет попыток загрузить отчёт', (tester) async {
    final app = _Fixture();
    await app.open(tester, offline: true);
    expect(app.requests, isEmpty);
    expect(find.textContaining('подключение'), findsOneWidget);
  });
  testWidgets('Сброс фильтров после пустой выборки', (tester) async {
    final app = _Fixture();
    await app.open(tester);
    app.empty = true;
    await _tap(tester, find.text('Нет в ГИС ЖКХ'));
    expect(find.text('Excel'), findsNothing);
    app.empty = false;
    await _tap(tester, find.text('Сбросить фильтры'));
    expect(app.requests.last.data['scope'], 'all');
    expect(find.text('Найдено 51'), findsOneWidget);
  });

  testWidgets('В новой организации нет чужого названия и запроса строк', (
    tester,
  ) async {
    final app = _Fixture()..sources.clear();
    await app.open(tester);
    expect(app.requests.single.path, endsWith('/sources'));
    expect(find.textContaining('Нет доступных реестров'), findsOneWidget);
    expect(find.textContaining('Центре импорта'), findsOneWidget);
    expect(find.textContaining('Сбыт'), findsNothing);
    expect(find.text('Excel'), findsNothing);
    expect(find.text('PDF'), findsNothing);
    app.sources.add(_defaultSource);
    await _tap(tester, find.byTooltip('Обновить'));
    expect(app.requests.last.data['source_id'], 'a');
    expect(find.text('Муниципальный реестр'), findsOneWidget);
  });

  testWidgets(
    'Смена источника сбрасывает поиск и страницу, обновляет имя выгрузки',
    (tester) async {
      final app = _Fixture()
        ..sources.add({
          ..._defaultSource,
          'id': 'b',
          'name': 'Филиал: Запад',
          'houses': 0,
          'missing_houses': 0,
          'missing_premises': 0,
        });
      await app.open(tester);
      await _tap(tester, find.text('Нет в ГИС ЖКХ'));
      await tester.enterText(find.byType(TextField), 'Пушкина');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      await _tap(tester, find.byTooltip('Следующая страница').first);
      expect(app.requests.last.data['offset'], 50);
      await _tap(tester, find.text('Муниципальный реестр'));
      await _tap(tester, find.text('Филиал: Запад'));
      expect(app.requests.last.data, {
        'source_id': 'b',
        'entity': 'premises',
        'scope': 'all',
        'offset': 0,
        'limit': 50,
        'search': '',
      });
      expect(find.text('Дома'), findsNothing);
      expect(find.textContaining('Нет в ГИС ЖКХ'), findsNothing);
      expect(find.textContaining('на текущий момент'), findsOneWidget);
      expect(find.text('Было в базе'), findsNothing);
      expect(find.text('Филиал: Запад'), findsOneWidget);
      await _tap(tester, find.text('Excel'));
      expect(app.requests.last.data['source_id'], 'b');
      expect(app.files.single, startsWith('Филиал_ Запад_Помещения_Все'));
      await _tap(tester, find.byTooltip('Обновить'));
      expect(app.requests.last.data['source_id'], 'b');
      app.sources.removeLast();
      await _tap(tester, find.byTooltip('Обновить'));
      expect(app.requests.last.data['source_id'], 'a');
      expect(find.text('Филиал: Запад'), findsNothing);
    },
  );

  testWidgets('Смена реестра отменяет ещё не сохранённый PDF', (tester) async {
    const second = 'Муниципальный реестр (по отметкам)';
    final app = _Fixture()
      ..sources.add({..._defaultSource, 'id': 'b', 'name': second});
    await app.open(tester, wide: true);
    app.hold = true;
    await tester.tap(find.text('PDF'));
    await tester.pump(const Duration(milliseconds: 100));
    final pending = app.requests.last;
    expect(pending.path, endsWith('/export'));
    expect(pending.data['source_id'], 'a');
    app.hold = false;
    await tester.tap(find.text('Муниципальный реестр'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.text(second));
    await tester.pumpAndSettle();
    expect(pending.cancelToken?.isCancelled, true);
    app.complete!();
    await tester.pumpAndSettle();
    expect(app.requests.last.data['source_id'], 'b');
    expect(app.files, isEmpty);
    await _tap(tester, find.text('PDF'));
    expect(app.files.single, startsWith(second));
  });

  testWidgets('Обновление каталога прерывается при смене организации', (
    tester,
  ) async {
    final app = _Fixture();
    await app.open(tester);
    app.hold = true;
    await tester.tap(find.byTooltip('Обновить'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(app.requests.last.path, endsWith('/sources'));
    await TenantService.setOrganization(43);
    await tester.pumpAndSettle();
    expect(app.requests.last.cancelToken?.isCancelled, true);
    app.complete!();
    await tester.pumpAndSettle();
    expect(find.textContaining('Доступ изменился'), findsOneWidget);
    expect(find.text('Муниципальный реестр'), findsNothing);
    expect(find.textContaining('Пушкина'), findsNothing);
    expect(app.requests.last.path, endsWith('/sources'));
  });

  testWidgets('У дома есть отметки, у помещений их нет', (tester) async {
    final app = _Fixture();
    app.sources[0] = {..._defaultSource, 'missing_premises': 0};
    await app.open(tester, wide: true);
    await _tap(tester, find.text('Нет в ГИС ЖКХ'));
    expect(app.requests.last.data['scope'], 'missing');
    await _tap(tester, find.text('Помещения'));
    expect(app.requests.last.data['scope'], 'all');
    expect(find.textContaining('Нет в ГИС ЖКХ'), findsNothing);
  });

  testWidgets('Ошибка каталога поддерживает повторную загрузку', (
    tester,
  ) async {
    final app = _Fixture()..error = 429;
    await app.open(tester);
    expect(find.textContaining('Слишком много запросов'), findsOneWidget);
    app.error = null;
    await _tap(tester, find.text('Повторить'));
    expect(find.text('Муниципальный реестр'), findsOneWidget);
    expect(app.requests.last.data['source_id'], 'a');
  });
}
