import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/api_models.dart';
import 'package:teploservice_flutter/models/import_policy_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/models/user_role.dart';
import 'package:teploservice_flutter/providers/pending_count_provider.dart';
import 'package:teploservice_flutter/providers/theme_provider.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/import_center/import_center_screen.dart';
import 'package:teploservice_flutter/screens/settings_screen.dart';
import 'package:teploservice_flutter/services/auth_service.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/retry_interceptor.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';
import 'package:teploservice_flutter/utils/upload_file.dart';

class _CenterAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = [];
  final Map<String, Object? Function(RequestOptions)> handlers = {};

  void on(String method, String path, Object? Function(RequestOptions) fn) {
    handlers['$method $path'] = fn;
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (requestStream != null) {
      await requestStream.drain<void>();
    }
    final key = '${options.method} ${options.path}';
    final fn = handlers[key];
    final result = fn != null ? fn(options) : const <String, dynamic>{};
    final body = result is Future ? await result : result;
    return ResponseBody.fromBytes(
      utf8.encode(jsonEncode(body)),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _FixedPermissions extends PermissionStateNotifier {
  final PermissionSnapshot _snap;
  _FixedPermissions(this._snap);
  @override
  PermissionSnapshot build() => _snap;
}

class _FakeAuthService extends AuthService {
  _FakeAuthService()
      : super(
          Dio(),
          SecureStorageService(),
          DeviceIdService(SecureStorageService()),
        );

  @override
  Future<APIUserResponse> getCurrentUser() async => APIUserResponse(
        id: 1,
        username: 'operator',
        email: 'op@teplo.ru',
        lastName: 'Иванов',
        firstName: 'Иван',
        role: UserRole.admin,
        isActive: true,
        createdAt: '2026-01-01T00:00:00Z',
      );
}

class _DarkTheme extends ThemeController {
  @override
  ThemePreference build() => ThemePreference.dark;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Widget wrapApp(
    _CenterAdapter adapter,
    Widget child, {
    PermissionSnapshot? perms,
  }) {
    final dio = Dio(BaseOptions(baseUrl: 'https://test.local/api/v1'));
    dio.httpClientAdapter = adapter;
    return ProviderScope(
      overrides: [
        dioProvider.overrideWithValue(dio),
        permissionStateProvider.overrideWith(
          () => _FixedPermissions(
            perms ??
                const PermissionSnapshot(
                  isLoaded: true,
                  isAdmin: true,
                  permissions: {
                    PermissionKey.dataImport: true,
                    PermissionKey.accountImport: true,
                    PermissionKey.accountCreate: true,
                    PermissionKey.accountDelete: true,
                  },
                ),
          ),
        ),
      ],
      child: MaterialApp(theme: AppTheme.darkTheme, home: child),
    );
  }

  void setupBaseHandlers(
    _CenterAdapter adapter, {
    int housesTotal = 0,
  }) {
    adapter.on('GET', '/boiler-houses/', (_) => [
          {'id': 1, 'address': 'Котельная №1 Север'},
          {'id': 2, 'address': 'Котельная №2 Юг'},
        ]);
    adapter.on('GET', '/import/status-overview', (_) => {
          'houses_total': housesTotal,
          'houses_with_boiler': housesTotal,
          'houses_with_fias': housesTotal,
          'accounts_total': 10,
          'accounts_with_location': 10,
          'accounts_with_els': 8,
          'accounts_with_jku': 9,
          'last_xls_period': '2026-09-01',
        });
    adapter.on('GET', '/import/policy-schema', (_) => {
          'catalog': const <String, dynamic>{},
          'presets': const <dynamic>[],
        });
  }

  // Кнопки идут за предпросмотром, их ListView строит по мере прокрутки.
  Future<void> revealAction(WidgetTester tester, Finder button) =>
      tester.scrollUntilVisible(
        button,
        150,
        scrollable: find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        ).first,
      );

  testWidgets('Из инцидентов подтверждаем обращения ГИС, без реквизитов ПД', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final adapter = _CenterAdapter();
    setupBaseHandlers(adapter, housesTotal: 1);
    await tester.pumpWidget(wrapApp(
      adapter,
      ImportCenterScreen(
        initialScenario: ImportScenario.gisExtraTemplates,
        initialGisExtraKind: 'appeals',
        lockedSingleScenario: true,
        initialBoilerHouseId: 1,
        initialFiles: [UploadFile(name: 'gis-demo.xlsx', bytes: Uint8List(4))],
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('import_registry_name')), findsNothing);
    final apply = find.byKey(const Key('import_center_apply_btn'));
    await tester.scrollUntilVisible(
      apply,
      100,
      scrollable: find.byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
      ).first,
    );
    await tester.pumpAndSettle();
    expect(apply.hitTestable(), findsOneWidget);
    expect(find.text('Применить загрузку'), findsOneWidget);
    await tester.tap(apply);
    await tester.pumpAndSettle();
    expect(find.text('Загрузить обращения ГИС ЖКХ?'), findsOneWidget);
    expect(find.textContaining('Котельная №1 Север'), findsWidgets);
    expect(find.textContaining('Сохранённый ответ останется'), findsOneWidget);
    expect(find.textContaining('ПД, квитирование'), findsNothing);
    expect(find.textContaining('Полей в режиме'), findsNothing);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('gis-demo.xlsx'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final width in [320.0, 360.0]) {
    testWidgets('Импорт XLS показывает шаг и название на ширине $width', (tester) async {
      tester.view.physicalSize = Size(width, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final adapter = _CenterAdapter();
      setupBaseHandlers(adapter, housesTotal: 10);
      await tester.pumpWidget(wrapApp(
        adapter,
        const ImportCenterScreen(
          initialScenario: ImportScenario.billingXls,
          customTitle: 'Импорт XLS',
        ),
        perms: const PermissionSnapshot(isLoaded: true, permissions: {
          PermissionKey.dataImport: true,
          PermissionKey.receiptReconcileRead: true,
          PermissionKey.meterGisExchange: true,
        }),
      ));
      await tester.pumpAndSettle();
      final step = find.byKey(const ValueKey('import_step_3'));
      final rect = tester.getRect(step);
      expect(rect.left, greaterThanOrEqualTo(16));
      expect(rect.right, lessThanOrEqualTo(width - 16));
      expect(tester.widget<ChoiceChip>(step).selected, isTrue);
      expect(find.text('Импорт XLS'), findsOneWidget);
      expect(find.byTooltip('История импортов'), findsOneWidget);
      await tester.tap(find.byTooltip('Другие инструменты импорта'));
      await tester.pumpAndSettle();
      expect(find.text('Сверка по чекам'), findsOneWidget);
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Реестр оплат'), 100,
        scrollable: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first,
      );
      expect(find.text('Реестр оплат'), findsOneWidget);
      expect(find.textContaining('BD9GISTO или 2BD9GISTOODN'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Повторный выбор шага ЛС сохраняет файл и источник ГИС', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final adapter = _CenterAdapter();
    setupBaseHandlers(adapter, housesTotal: 10);
    await tester.pumpWidget(wrapApp(
      adapter,
      ImportCenterScreen(
        initialScenario: ImportScenario.gisAccountsTemplate,
        initialFiles: [UploadFile(name: 'gis.xlsx', bytes: Uint8List(4))],
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('import_step_1')));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.textContaining('Загрузка шаблона «Лицевые счета»'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('gis.xlsx'), 100,
      scrollable: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first,
    );
    expect(find.text('gis.xlsx'), findsOneWidget);
    await tester.ensureVisible(find.text('Таблица квартир (Excel)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Таблица квартир (Excel)'));
    await tester.pumpAndSettle();
    expect(find.text('Сменить источник импорта?'), findsOneWidget);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Загрузка шаблона «Лицевые счета»'), findsOneWidget);
    expect(find.text('gis.xlsx'), findsOneWidget);
    await tester.tap(find.text('Таблица квартир (Excel)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Перейти'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Загрузка лицевых счетов из Excel'), findsOneWidget);
    expect(find.text('gis.xlsx'), findsNothing);
    await tester.tap(find.text('Шаблон ЛС ГИС'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('import_step_1')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Загрузка шаблона «Лицевые счета»'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Dry-Run shows missing houses and a confirmed jump navigates to Step 1 (МКД)',
      (tester) async {
    tester.view.physicalSize = const Size(1000, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final adapter = _CenterAdapter();
    setupBaseHandlers(adapter, housesTotal: 0);
    adapter.on('POST', '/import/xls', (_) => {
          'status': 'success',
          'dry_run': true,
          'statistics': {'accounts_created': 0, 'accounts_updated': 0},
          'skipped': 3,
          'missing_houses': [
            {
              'address': 'ул. Новая, д. 7',
              'address_key': 'новая7',
              'rows_count': 3,
            },
          ],
          'missing_houses_total': 1,
          'created_houses': [],
          'created_houses_total': 0,
          'by_field_updated': {},
          'by_field_skipped': {},
          'warnings': [],
        });

    await tester.pumpWidget(
      wrapApp(
        adapter,
        ImportCenterScreen(
          initialScenario: ImportScenario.billingXls,
          initialFiles: [
            UploadFile(
              name: 'baosna.xlsx',
              bytes: Uint8List.fromList([1, 2, 3]),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Баннер пустой базы подсказывает начать с Шага 1.
    expect(find.byKey(const ValueKey('import_overview_banner')), findsOneWidget);
    expect(find.textContaining('Справочник МКД пуст'), findsOneWidget);

    // Запускаем Dry-Run.
    final dryBtn = find.byKey(const ValueKey('import_center_dry_run_btn'));
    await revealAction(tester, dryBtn);
    await tester.pumpAndSettle();
    await tester.tap(dryBtn);
    await tester.pumpAndSettle();

    // Показан блок отсутствующих домов и кнопка перехода на Шаг 1.
    expect(
      find.byKey(const ValueKey('import_missing_houses_card')),
      findsOneWidget,
    );
    expect(find.textContaining('ул. Новая, д. 7'), findsOneWidget);

    final jumpBtn = find.byKey(const ValueKey('jump_to_step1_mkd_btn'));
    await tester.ensureVisible(jumpBtn);
    await tester.pumpAndSettle();
    await tester.tap(jumpBtn);
    await tester.pumpAndSettle();

    expect(find.text('Сменить источник импорта?'), findsOneWidget);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(find.textContaining('ул. Новая, д. 7'), findsOneWidget);
    await tester.tap(jumpBtn);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Перейти'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Шаг 1. Загрузите шаблон'), findsOneWidget);
  });

  Future<void> startMkd(
    WidgetTester tester,
    _CenterAdapter adapter, {
    bool dryRun = false,
  }) async {
    tester.view.physicalSize = const Size(1000, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    setupBaseHandlers(adapter);
    await tester.pumpWidget(wrapApp(
      adapter,
      ImportCenterScreen(
        initialFiles: [UploadFile(name: 'МКД.xlsx', bytes: Uint8List(20))],
      ),
    ));
    await tester.pumpAndSettle();
    final button = find.byKey(ValueKey(
      dryRun ? 'import_center_dry_run_btn' : 'import_center_apply_btn',
    ));
    await revealAction(tester, button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    if (!dryRun) {
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('import_apply_confirm_btn')));
    }
    await tester.pump();
  }

  const jobs = ValueKey('import_center_jobs_btn');
  const mkdPath = '/gis/import/houses';

  testWidgets('МКД после потери ответа открывает задания без повторной записи',
      (tester) async {
    final adapter = _CenterAdapter();
    final pending = Completer<Object?>();
    adapter.on('POST', mkdPath, (_) => pending.future);
    adapter.on('GET', '/operation-jobs/', (_) => {
          'total': 1,
          'items': [
            {
              'id': 'job',
              'kind': 'gis_import',
              'status': 'completed',
              'result': {'updated': 42},
            },
          ],
        });
    await startMkd(tester, adapter);
    await tester.pump(const Duration(milliseconds: 400));
    final request = adapter.requests.singleWhere((r) => r.path == mkdPath);
    expect(request.queryParameters['dry_run'], isNull);
    expect(request.receiveTimeout, const Duration(minutes: 10));
    expect(RetryInterceptor.canRetryRequest(request), isFalse);
    expect(find.byKey(jobs), findsOneWidget);
    pending.completeError(DioException.receiveTimeout(
      timeout: request.receiveTimeout!,
      requestOptions: request,
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('Ответ сервера не получен'), findsOneWidget);
    expect(find.textContaining('receiveTimeout'), findsNothing);
    expect(find.textContaining('Данные не изменены'), findsNothing);
    await tester.ensureVisible(find.byKey(jobs));
    await tester.tap(find.byKey(jobs));
    await tester.pumpAndSettle();
    expect(find.text('Импорт из ГИС ЖКХ'), findsOneWidget);
    expect(find.text('Обновлено 42'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(adapter.requests.where((r) => r.method == 'POST'), hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('МКД при тайм-ауте проверки не предлагает искать задание записи',
      (tester) async {
    final adapter = _CenterAdapter();
    adapter.on('POST', mkdPath, (request) => throw DioException.receiveTimeout(
          timeout: request.receiveTimeout!,
          requestOptions: request,
        ));
    await startMkd(tester, adapter, dryRun: true);
    await tester.pumpAndSettle();
    expect(find.textContaining('Данные не изменены'), findsOneWidget);
    expect(find.byKey(jobs), findsNothing);
    final request = adapter.requests.singleWhere((r) => r.method == 'POST');
    expect(request.queryParameters['dry_run'], isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('МКД различает отсутствие соединения и отказ проверки данных',
      (tester) async {
    final adapter = _CenterAdapter();
    adapter.on('POST', mkdPath, (request) => throw DioException.connectionTimeout(
          timeout: const Duration(seconds: 12),
          requestOptions: request,
        ));
    await startMkd(tester, adapter);
    await tester.pumpAndSettle();
    expect(find.textContaining('Загрузка не началась'), findsOneWidget);
    expect(find.byKey(jobs), findsNothing);
    adapter.on('POST', mkdPath, (request) => throw DioException.badResponse(
          statusCode: 422,
          requestOptions: request,
          response: Response(
            requestOptions: request,
            statusCode: 422,
            data: {'detail': 'Некорректный шаблон МКД'},
          ),
        ));
    final check = find.byKey(const ValueKey('import_center_dry_run_btn'));
    await tester.ensureVisible(check);
    await tester.tap(check);
    await tester.pumpAndSettle();
    expect(find.text('Некорректный шаблон МКД'), findsOneWidget);
    expect(find.byKey(jobs), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Краткий ответ МКД сохраняет полные итоги проверки и записи',
      (tester) async {
    tester.view.physicalSize = const Size(1000, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final adapter = _CenterAdapter();
    setupBaseHandlers(adapter);
    adapter.on('POST', '/gis/import/houses', (opts) {
      final dryRun = opts.queryParameters['dry_run'] == true;
      return {
        'dry_run': dryRun,
        'created': 92715,
        'created_houses_total': 92715,
        'created_houses': [
          {'address': 'ул. Первая, 1'},
          {'address': 'ул. Вторая, 2'},
        ],
        if (!dryRun) ...{
          'errors': ['Некорректная площадь'],
          'errors_total': 88,
          'reload_action_id': 123,
        },
      };
    });
    await tester.pumpWidget(wrapApp(
      adapter,
      ImportCenterScreen(
        initialFiles: [UploadFile(name: 'МКД.xlsx', bytes: Uint8List(20))],
      ),
    ));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('import_registry_name')), 'Дома фонда',
    );
    final check = find.byKey(const ValueKey('import_center_dry_run_btn'));
    await tester.ensureVisible(check);
    await tester.pumpAndSettle();
    await tester.tap(check);
    await tester.pumpAndSettle();
    expect(find.text('Будут созданы новые дома (92715)'), findsOneWidget);
    expect(find.text('Показано 2 из 92715.'), findsOneWidget);
    expect(find.textContaining('привязаны к одной котельной'), findsNothing);
    final apply = find.byKey(const ValueKey('import_center_apply_btn'));
    await revealAction(tester, apply);
    await tester.pumpAndSettle();
    await tester.tap(apply);
    await tester.pumpAndSettle();
    expect(find.text('…и ещё 92713'), findsOneWidget);
    expect(find.text('Реестр «Дома фонда»'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('import_apply_confirm_btn')));
    await tester.pumpAndSettle();
    expect(find.text('Созданы новые дома (92715)'), findsOneWidget);
    expect(find.text('Загрузка завершена с ошибками'), findsOneWidget);
    expect(find.text('Ошибок: 88'), findsOneWidget);
    expect(find.byKey(const ValueKey('multi_house_boiler_warning')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Multi-house Dry-Run shows warning, supports per-house house_boiler_map, and sends it on Apply',
      (tester) async {
    tester.view.physicalSize = const Size(1000, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final adapter = _CenterAdapter();
    setupBaseHandlers(adapter, housesTotal: 5);

    adapter.on('POST', '/import/xls', (opts) {
      final fd = opts.data as FormData;
      final isDry = fd.fields.any((e) => e.key == 'dry_run' && e.value == 'true');
      return {
        'status': 'success',
        'dry_run': isDry,
        'statistics': {'accounts_created': 4, 'accounts_updated': 0},
        'created_houses': [
          {
            'address': 'ул. Первая, д. 1',
            'address_key': 'первая1',
            'rows_count': 2,
            'boiler_house_id': 1,
            'boiler_house_name': 'Котельная №1 Север',
          },
          {
            'address': 'ул. Вторая, д. 2',
            'address_key': 'вторая2',
            'rows_count': 2,
            'boiler_house_id': 1,
            'boiler_house_name': 'Котельная №1 Север',
          },
        ],
        'created_houses_total': 2,
        'missing_houses': [],
        'by_field_updated': {'payment_documents.financial_amounts': 4},
        'by_field_skipped': {},
        'warnings': [],
      };
    });

    await tester.pumpWidget(
      wrapApp(
        adapter,
        ImportCenterScreen(
          initialScenario: ImportScenario.billingXls,
          initialFiles: [
            UploadFile(
              name: 'baosna.xlsx',
              bytes: Uint8List.fromList([7, 8, 9]),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Включаем автосоздание и выбираем котельную №1 по умолчанию.
    final name = find.byKey(const ValueKey('import_registry_name'));
    expect(tester.widget<TextField>(name).decoration?.hintText, 'baosna');
    await tester.enterText(name, 'Оборотка');
    await tester.tap(find.byKey(const ValueKey('missing_houses_create_switch')));
    await tester.pumpAndSettle();
    await tester
        .tap(find.byKey(const ValueKey('missing_houses_boiler_dropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Котельная №1 Север').last);
    await tester.pumpAndSettle();

    // Dry-Run -> предупреждение о >1 новом доме под одной котельной!
    final dryBtn = find.byKey(const ValueKey('import_center_dry_run_btn'));
    await tester.ensureVisible(dryBtn);
    await tester.tap(dryBtn);
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('multi_house_boiler_warning')),
      findsOneWidget,
    );

    // Переназначаем 2-й дом на Котельную №2 Юг через house_boiler_map!
    final dd2 = find.byKey(const ValueKey('created_house_boiler_вторая2'));
    await tester.ensureVisible(dd2);
    await tester.pumpAndSettle();
    await tester.tap(dd2);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Котельная №2 Юг').last);
    await tester.pumpAndSettle();

    // Apply -> диалог подтверждения с обоими домами -> подтверждаем.
    final applyBtn = find.byKey(const ValueKey('import_center_apply_btn'));
    await tester.ensureVisible(applyBtn);
    await tester.tap(applyBtn);
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('import_apply_confirm_dialog')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('confirm_multi_house_warning')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('import_apply_confirm_btn')));
    await tester.pumpAndSettle();

    // Проверяем, что в Apply ушёл house_boiler_map с `вторая2: 2` и свежий MultipartFile.
    final xlsPosts =
        adapter.requests.where((r) => r.path == '/import/xls').toList();
    expect(xlsPosts.length, 2);
    final dryFd = xlsPosts[0].data as FormData;
    final applyFd = xlsPosts[1].data as FormData;
    for (final form in [dryFd, applyFd]) {
      expect(Map.fromEntries(form.fields)['registry_name'], 'Оборотка');
    }
    expect(identical(dryFd.files.first.value, applyFd.files.first.value), isFalse);

    final policyStr =
        applyFd.fields.firstWhere((e) => e.key == 'update_policy').value;
    final decoded = jsonDecode(policyStr) as Map<String, dynamic>;
    final map = (decoded['missing'] as Map)['house_boiler_map'] as Map;
    expect(map['вторая2'], 2);
  });

  for (final scenario in [
    ImportScenario.gisAccountsTemplate,
    ImportScenario.gisPortalBundle,
  ]) {
    testWidgets('Название реестра ГИС для ${scenario.name}', (tester) async {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final adapter = _CenterAdapter();
      setupBaseHandlers(adapter, housesTotal: 1);
      final bundle = scenario == ImportScenario.gisPortalBundle;
      await tester.pumpWidget(wrapApp(
        adapter,
        ImportCenterScreen(
          initialScenario: scenario,
          initialFiles: [
            UploadFile(name: 'ЛС.xlsx', bytes: Uint8List(4)),
            if (bundle) UploadFile(name: 'Дома.zip', bytes: Uint8List(4)),
          ],
        ),
      ));
      await tester.pumpAndSettle();
      final name = find.byKey(const ValueKey('import_registry_name'));
      await tester.ensureVisible(name);
      final field = tester.widget<TextField>(name);
      expect(field.decoration?.helperText,
          contains('Одинаковое название объединяет загрузки без дублей'));
      if (bundle) {
        expect(field.decoration?.helperText, contains('имя каждого файла'));
        await tester.enterText(name, 'Выгрузка ГИС');
        final remove = find.byTooltip('Убрать').first;
        await tester.ensureVisible(remove);
        await tester.tap(remove);
        await tester.pumpAndSettle();
        expect(field.controller!.text, 'Выгрузка ГИС');
      } else {
        expect(field.decoration?.hintText, 'ЛС');
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Файл с одними оплатами не предлагает создать реестр домов', (tester) async {
    final adapter = _CenterAdapter();
    setupBaseHandlers(adapter);
    adapter.on('POST', '/import/xls/inspect', (_) => {
          'file_kind': 'bd9',
          'swapped_files': true,
        });
    await tester.pumpWidget(wrapApp(
      adapter,
      ImportCenterScreen(
        initialScenario: ImportScenario.billingXls,
        initialFiles: [UploadFile(name: '2BD9.xls', bytes: Uint8List(4))],
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('import_registry_name')), findsNothing);
    expect(find.text('2BD9.xls'), findsOneWidget);
  });

  testWidgets('Имя реестра таблицы ЛС сохраняется при проверке и записи', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final adapter = _CenterAdapter();
    setupBaseHandlers(adapter, housesTotal: 2);
    const endpoint = '/accounts/import-apartments/file';
    adapter.on('POST', endpoint, (opts) => {
          'dry_run': opts.queryParameters['dry_run'],
          'created': 1,
        });
    await tester.pumpWidget(wrapApp(
      adapter,
      ImportCenterScreen(
        initialScenario: ImportScenario.accountsTable,
        initialFiles: [UploadFile(name: 'Сверка 12.26.xlsx', bytes: Uint8List(10))],
      ),
    ));
    await tester.pumpAndSettle();
    final name = find.byKey(const ValueKey('import_registry_name'));
    await tester.ensureVisible(name);
    final field = tester.widget<TextField>(name);
    expect(field.decoration?.labelText, 'Название реестра');
    expect(field.decoration?.hintText, 'Сверка 12.26');
    expect(field.decoration?.helperText, contains('Загруженные реестры'));
    expect(field.maxLength, 140);
    expect(field.controller!.text, isEmpty);
    await tester.enterText(name, '  Отдел продаж  ');
    await tester.pumpAndSettle();
    final scroll = find.byWidgetPredicate(
      (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
    ).first;
    Future<void> tapKey(String key) async {
      final button = find.byKey(ValueKey(key));
      await tester.scrollUntilVisible(button, 150, scrollable: scroll);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    await tapKey('import_center_dry_run_btn');
    await tapKey('import_center_apply_btn');
    final imports = adapter.requests.where((r) => r.path == endpoint);
    expect(imports.map((r) => r.queryParameters['dry_run']), [true, false]);
    for (final post in imports) {
      final fields = Map.fromEntries((post.data as FormData).fields);
      expect(fields['registry_name'], 'Отдел продаж');
    }
    final remove = find.byTooltip('Убрать');
    await tester.scrollUntilVisible(remove, -150, scrollable: scroll);
    await tester.pumpAndSettle();
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(name, findsNothing);
    expect(field.controller!.text, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Permission gate: replace switch requires account.delete on Step 2',
      (tester) async {
    final adapter = _CenterAdapter();
    setupBaseHandlers(adapter, housesTotal: 2);

    await tester.pumpWidget(
      wrapApp(
        adapter,
        const ImportCenterScreen(initialScenario: ImportScenario.accountsTable),
        perms: const PermissionSnapshot(
          isLoaded: true,
          isAdmin: false,
          permissions: {
            PermissionKey.accountCreate: true,
            PermissionKey.accountDelete: false,
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('import_accounts_replace_switch')),
      findsNothing,
    );
  });

  testWidgets(
      'Permission gate: Settings hides Импорт XLS without data.import / account.import',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authServiceProvider.overrideWithValue(_FakeAuthService()),
          permissionStateProvider.overrideWith(
            () => _FixedPermissions(
              const PermissionSnapshot(
                isLoaded: true,
                isAdmin: false,
                permissions: {PermissionKey.accountRead: true},
              ),
            ),
          ),
          outboxActiveItemsProvider.overrideWith((_) => Stream.value(const [])),
          pendingCountsProvider.overrideWith(
            (ref) => Stream.value(const PendingCounts()),
          ),
          themeControllerProvider.overrideWith(_DarkTheme.new),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const SettingsScreen(standaloneCategoryId: 'documents'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Платёжные документы'), findsOneWidget);
    expect(find.text('Импорт XLS'), findsNothing);
  });
}
