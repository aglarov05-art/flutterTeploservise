import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/import_policy_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/screens/import_center/import_center_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';
import 'package:teploservice_flutter/utils/upload_file.dart';
import 'package:teploservice_flutter/widgets/import_preview_manager.dart';
import 'package:teploservice_flutter/widgets/missing_house_policy_card.dart';

class _PreviewTestAdapter implements HttpClientAdapter {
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
    final body = fn != null ? fn(options) : const <String, dynamic>{};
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

class _AdminPerms extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
        isLoaded: true,
        isAdmin: true,
        permissions: {
          PermissionKey.dataImport: true,
          PermissionKey.accountImport: true,
          PermissionKey.accountCreate: true,
          PermissionKey.accountDelete: true,
        },
      );
}

ImportExecutionResult _samplePreviewResult({bool truncated = false}) {
  return ImportExecutionResult.fromJson({
    'status': 'success',
    'dry_run': true,
    'created': 1,
    'updated': 1,
    'skipped': 2,
    'preview_items': [
      {
        'item_key': 'xls:acc:1001',
        'entity': 'account',
        'status': 'update',
        'title': 'ЛС 1001 · кв. 1',
        'subtitle': 'Иванов Иван · ул. Ленина, д. 1',
        'house_key': 'ленина1',
        'house_label': 'ул. Ленина, д. 1',
        'existing_id': 11,
        'row_no': 2,
        'changes': [
          {
            'field': 'fio',
            'policy_key': 'fio',
            'field_label': 'ФИО потребителя',
            'mode': 'overwrite',
            'old_value': 'Старов Сергей',
            'new_value': 'Иванов Иван',
            'applied': true,
          },
          {
            'field': 'area',
            'policy_key': 'area',
            'field_label': 'Общая площадь, м²',
            'mode': 'fill_empty',
            'old_value': 0,
            'new_value': 54.5,
            'applied': true,
          },
        ],
      },
      {
        'item_key': 'xls:acc:1002',
        'entity': 'account',
        'status': 'create',
        'title': 'ЛС 1002 · кв. 2',
        'subtitle': 'Петров Пётр · ул. Ленина, д. 1',
        'house_key': 'ленина1',
        'house_label': 'ул. Ленина, д. 1',
        'existing_id': null,
        'row_no': 3,
        'changes': [],
      },
      {
        'item_key': 'xls:acc:1003',
        'entity': 'account',
        'status': 'conflict',
        'title': 'ЛС 1003 · кв. 3',
        'subtitle': 'Сидоров Сидор · ул. Ленина, д. 1',
        'house_key': 'ленина1',
        'house_label': 'ул. Ленина, д. 1',
        'existing_id': 13,
        'row_no': 4,
        'changes': [],
        'conflict_details': {
          'kind': 'key_collision',
          'field': 'jku_identifier',
          'field_label': 'Идентификатор ЖКУ',
          'value': 'ЖКУ-999',
          'source': 'db',
          'existing_owner': {
            'source': 'db',
            'id': 77,
            'account_number': '9999',
            'fio': 'Кузнецов К.К.',
            'address': 'ул. Мира, д. 9, кв. 4',
          },
          'file_record': {
            'account_number': '1003',
            'fio': 'Сидоров Сидор',
            'address': 'ул. Ленина, д. 1, кв. 3',
          },
          'warning': 'Идентификатор ЖКУ уже занят счётом #77',
        },
      },
      {
        'item_key': 'xls:house:спорная5',
        'entity': 'house',
        'status': 'ambiguous',
        'title': 'ул. Спорная, д. 5',
        'subtitle': 'Кандидатов в БД: 2 · строк: 1',
        'house_key': 'спорная5',
        'house_label': 'ул. Спорная, д. 5',
        'conflict_details': {
          'kind': 'ambiguous_house',
          'address': 'ул. Спорная, д. 5',
          'address_key': 'спорная5',
          'rows_count': 1,
          'candidates': [
            {
              'id': 201,
              'name': 'ул. Спорная, д. 5А',
              'boiler_house_id': 1,
              'boiler_house_name': 'Котельная №1 Север',
              'fias_house_guid': 'fias-201',
            },
            {
              'id': 202,
              'name': 'ул. Спорная, д. 5Б',
              'boiler_house_id': 2,
              'boiler_house_name': 'Котельная №2 Юг',
              'fias_house_guid': 'fias-202',
            },
          ],
        },
      },
      {
        'item_key': 'xls:house:новая9',
        'entity': 'house',
        'status': 'missing_house',
        'title': 'ул. Новая, д. 9',
        'subtitle': 'Строк в файле: 2',
        'house_key': 'новая9',
        'house_label': 'ул. Новая, д. 9',
        'conflict_details': {
          'kind': 'missing_house',
          'address': 'ул. Новая, д. 9',
          'address_key': 'новая9',
          'rows_count': 2,
        },
      },
    ],
    'preview_meta': {
      'total_items': truncated ? 1500 : 5,
      'returned_items': 5,
      'truncated': truncated,
      'preview_limit': 1000,
      'counts_by_status': {
        'create': truncated ? 600 : 1,
        'update': truncated ? 897 : 1,
        'skip': 0,
        'duplicate': 0,
        'conflict': 1,
        'ambiguous': 1,
        'missing_house': 1,
      },
      'counts_by_entity': {
        'house': 2,
        'account': truncated ? 1498 : 3,
        'payment_document': 0,
      },
    },
  });
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('ItemOverrides and ImportUpdatePolicy JSON roundtrip', () {
    const ovr = ItemOverrides(
      excludedItems: {'xls:acc:1002'},
      itemModes: {'xls:acc:1001': FieldUpdateMode.overwrite},
      fieldOverrides: {
        'xls:acc:1001': {'fio': FieldUpdateMode.skip},
      },
      ambiguousResolutions: {'спорная5': 202},
      missingHouseActions: {
        'новая9': MissingHouseAction(action: 'create', boilerHouseId: 2),
      },
    );
    final policy = ImportUpdatePolicy(
      presetId: 'billing_safe',
      itemOverrides: ovr,
    );
    final json = policy.toJson();
    expect(json.containsKey('item_overrides'), isTrue);

    final restored = ImportUpdatePolicy.fromJson(json);
    expect(restored.itemOverrides, isNotNull);
    expect(restored.itemOverrides!.isExcluded('xls:acc:1002'), isTrue);
    expect(
      restored.itemOverrides!.fieldModeFor('xls:acc:1001', 'fio'),
      FieldUpdateMode.skip,
    );
    expect(restored.itemOverrides!.ambiguousResolutionFor('спорная5'), 202);
    expect(
      restored.itemOverrides!.missingHouseActionFor('новая9')?.boilerHouseId,
      2,
    );

    // Пустые item_overrides не сериализуются (обратная совместимость).
    const clean = ImportUpdatePolicy(itemOverrides: ItemOverrides());
    expect(clean.toJson().containsKey('item_overrides'), isFalse);
  });

  testWidgets(
      'Split View (>=960px): 6 tabs, search, field diff uncheck, ambiguous/missing/conflict controls and live summary',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 960);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    var currentOverrides = const ItemOverrides();
    final result = _samplePreviewResult();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
          body: StatefulBuilder(
            builder: (ctx, setState) => ImportPreviewManager(
              result: result,
              overrides: currentOverrides,
              boilerHouses: const [
                BoilerHouseOption(id: 1, name: 'Котельная №1 Север'),
                BoilerHouseOption(id: 2, name: 'Котельная №2 Юг'),
              ],
              fullScreen: true,
              onOverridesChanged: (next) =>
                  setState(() => currentOverrides = next),
              onRecalculatePreview: () {},
              onApply: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Split View правая панель видна на ширине >= 960px.
    expect(
      find.byKey(const ValueKey('preview_split_detail_panel')),
      findsOneWidget,
    );
    // Все 6 вкладок-фильтров присутствуют.
    expect(find.byKey(const ValueKey('preview_tab_all')), findsOneWidget);
    expect(find.byKey(const ValueKey('preview_tab_update')), findsOneWidget);
    expect(find.byKey(const ValueKey('preview_tab_create')), findsOneWidget);
    expect(find.byKey(const ValueKey('preview_tab_conflicts')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('preview_tab_missing_house')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('preview_tab_skip')), findsOneWidget);

    // По умолчанию выбрана проблемная вкладка «Дубли и конфликты» (conflict + ambiguous).
    // Внутри конфликта есть кнопка «Пропустить только поле» и «Пропустить всю строку».
    await tester.tap(find.byKey(const ValueKey('preview_row_xls:acc:1003')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('preview_conflict_skip_field_btn')),
      findsOneWidget,
    );
    await tester
        .tap(find.byKey(const ValueKey('preview_conflict_skip_field_btn')));
    await tester.pumpAndSettle();
    expect(
      currentOverrides.fieldModeFor('xls:acc:1003', 'jku_identifier'),
      FieldUpdateMode.skip,
    );

    // Переходим на вкладку «Отсутствующие дома» -> переключаем в «Создать дом».
    await tester.tap(find.byKey(const ValueKey('preview_tab_missing_house')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Создать дом').first);
    await tester.pumpAndSettle();
    expect(
      currentOverrides.missingHouseActionFor('ул. Новая, д. 9', 'новая9')?.isCreate,
      isTrue,
    );

    // Переходим на вкладку «Замены» и снимаем галочку с поля fio у ЛС 1001.
    await tester.tap(find.byKey(const ValueKey('preview_tab_update')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('preview_row_xls:acc:1001')));
    await tester.pumpAndSettle();
    final fioCheck =
        find.byKey(const ValueKey('preview_field_check_xls:acc:1001_fio'));
    await tester.ensureVisible(fioCheck);
    await tester.pumpAndSettle();
    await tester.tap(fioCheck);
    await tester.pumpAndSettle();
    expect(
      currentOverrides.fieldModeFor('xls:acc:1001', 'fio'),
      FieldUpdateMode.skip,
    );

    // Каскадное исключение дома в режиме «По домам» (вкладка «Все»).
    await tester.tap(find.byKey(const ValueKey('preview_tab_all')));
    await tester.pumpAndSettle();
    final houseCheck =
        find.byKey(const ValueKey('preview_house_check_ленина1'));
    await tester.ensureVisible(houseCheck);
    await tester.pumpAndSettle();
    await tester.tap(houseCheck);
    await tester.pumpAndSettle();
    expect(currentOverrides.isExcluded('xls:acc:1001'), isTrue);
    expect(currentOverrides.isExcluded('xls:acc:1002'), isTrue);
    expect(currentOverrides.isExcluded('xls:acc:1003'), isTrue);
  });

  testWidgets(
      'Truncated preview shows warning banner and honest bulk labels (N из M)',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
          body: ImportPreviewManager(
            result: _samplePreviewResult(truncated: true),
            overrides: const ItemOverrides(),
            fullScreen: true,
            onOverridesChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('preview_truncated_banner')),
      findsOneWidget,
    );
    expect(find.textContaining('Показаны 5 из 1500 записей'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('preview_tab_all')));
    await tester.pumpAndSettle();
    expect(find.text('Выбрать показанные (5 из 1500)'), findsOneWidget);
    expect(find.text('Снять показанные (5 из 1500)'), findsOneWidget);
  });

  testWidgets('Поиск и исключение дома в выборке из большого импорта МКД',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 960);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var overrides = const ItemOverrides();
    ImportExecutionResult sample(String street) => ImportExecutionResult(
      dryRun: true,
      previewItems: List.generate(1000, (i) => PreviewItem(
        itemKey: 'row$i',
        entity: 'house',
        status: 'create',
        title: '$street дом $i',
        houseKey: 'house$i',
      )),
      previewMeta: const PreviewMeta(
        totalItems: 92715,
        returnedItems: 1000,
        truncated: true,
        countsByStatus: {'create': 92715},
      ),
    );
    Widget preview(ImportExecutionResult result) => MaterialApp(
      theme: AppTheme.darkTheme,
      home: Scaffold(
        body: StatefulBuilder(
          builder: (_, setState) => ImportPreviewManager(
            result: result,
            overrides: overrides,
            fullScreen: true,
            onOverridesChanged: (next) => setState(() => overrides = next),
          ),
        ),
      ),
    );
    await tester.pumpWidget(preview(sample('Первая')));
    await tester.pumpAndSettle();
    expect(find.text('Создать: 92715'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('preview_search_field')), 'первая дом 999',
    );
    await tester.pump(const Duration(milliseconds: 220));
    await tester.pumpAndSettle();
    expect(find.text('Снять показанные (1 из 92715)'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('preview_bulk_deselect_btn')));
    await tester.pumpAndSettle();
    expect(overrides.excludedItems, {'row999'});
    expect(find.text('Создать: 92714'), findsOneWidget);
    expect(find.text('Пропустить: 1'), findsOneWidget);
    await tester.pumpWidget(preview(sample('Вторая')));
    await tester.pumpAndSettle();
    expect(find.textContaining('записей не найдено'), findsOneWidget);
  });

  testWidgets(
      'Mobile layout (<960px): hides split drawer and opens DraggableScrollableSheet on row tap',
      (tester) async {
    tester.view.physicalSize = const Size(420, 840);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
          body: ImportPreviewManager(
            result: _samplePreviewResult(),
            overrides: const ItemOverrides(),
            fullScreen: true,
            onOverridesChanged: (_) {},
            onRecalculatePreview: () {},
            onApply: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // На узком экране правой Split-панели нет.
    expect(
      find.byKey(const ValueKey('preview_split_detail_panel')),
      findsNothing,
    );

    // Переключаемся на «Замены» -> тапаем на строку -> открывается BottomSheet с diff!
    await tester.tap(find.byKey(const ValueKey('preview_tab_update')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('preview_row_xls:acc:1001')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('preview_mobile_detail_sheet')),
      findsOneWidget,
    );
    expect(find.text('ФИО потребителя'), findsOneWidget);
  });

  testWidgets(
      'ImportCenterScreen E2E: Dry-Run -> edit overrides -> Recalculate preview -> Apply sends item_overrides & fresh MultipartFile',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final adapter = _PreviewTestAdapter();
    adapter.on('GET', '/boiler-houses/', (_) => [
          {'id': 1, 'address': 'Котельная №1 Север'},
          {'id': 2, 'address': 'Котельная №2 Юг'},
        ]);
    adapter.on('GET', '/import/status-overview', (_) => {
          'houses_total': 5,
          'houses_with_boiler': 5,
          'accounts_total': 10,
        });
    adapter.on('GET', '/import/policy-schema', (_) => {
          'catalog': const <String, dynamic>{},
          'presets': const <dynamic>[],
        });

    adapter.on('POST', '/import/xls', (opts) {
      final fd = opts.data as FormData;
      final isDry = fd.fields.any((e) => e.key == 'dry_run' && e.value == 'true');
      if (!isDry) {
        return {
          'status': 'success',
          'dry_run': false,
          'statistics': {'accounts_created': 1, 'accounts_updated': 1},
          'warnings': [],
        };
      }
      return _samplePreviewResult().raw;
    });

    final dio = Dio(BaseOptions(baseUrl: 'https://test.local/api/v1'));
    dio.httpClientAdapter = adapter;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          permissionStateProvider.overrideWith(_AdminPerms.new),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: ImportCenterScreen(
            initialScenario: ImportScenario.billingXls,
            initialFiles: [
              UploadFile(
                name: 'baosna.xlsx',
                bytes: Uint8List.fromList([1, 2, 3, 4]),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. Первый Dry-Run
    final dryBtn = find.byKey(const ValueKey('import_center_dry_run_btn'));
    await tester.ensureVisible(dryBtn);
    await tester.pumpAndSettle();
    await tester.tap(dryBtn);
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('import_preview_manager')),
      findsOneWidget,
    );

    // 2. Выбираем кандидата #202 для неоднозначного дома ул. Спорная, д. 5
    final cand202 =
        find.byKey(const ValueKey('preview_ambiguous_candidate_202'));
    await tester.ensureVisible(cand202);
    await tester.pumpAndSettle();
    await tester.tap(cand202);
    await tester.pumpAndSettle();

    // 3. Нажимаем «Пересчитать предпросмотр» -> повторный dry_run=true с item_overrides!
    final recalcBtn = find.byKey(const ValueKey('preview_recalculate_btn'));
    await tester.ensureVisible(recalcBtn);
    await tester.pumpAndSettle();
    await tester.tap(recalcBtn);
    await tester.pumpAndSettle();

    // 4. Нажимаем «Применить загрузку» в липкой панели итогов -> подтверждаем диалог
    final applyBtn = find.byKey(const ValueKey('preview_summary_apply_btn'));
    await tester.ensureVisible(applyBtn);
    await tester.pumpAndSettle();
    await tester.tap(applyBtn);
    await tester.pumpAndSettle();

    if (find.byKey(const ValueKey('import_apply_confirm_btn')).evaluate().isNotEmpty) {
      await tester.tap(find.byKey(const ValueKey('import_apply_confirm_btn')));
      await tester.pumpAndSettle();
    }

    final xlsCalls =
        adapter.requests.where((r) => r.path == '/import/xls').toList();
    expect(xlsCalls.length, 3); // 1: Dry-Run, 2: Recalculate Dry-Run, 3: Apply

    final recalcFd = xlsCalls[1].data as FormData;
    expect(
      recalcFd.fields.any((e) => e.key == 'dry_run' && e.value == 'true'),
      isTrue,
    );
    final recalcPolicy = jsonDecode(
      recalcFd.fields.firstWhere((e) => e.key == 'update_policy').value,
    ) as Map<String, dynamic>;
    expect(
      (recalcPolicy['item_overrides'] as Map)['ambiguous_resolutions']
          ['спорная5'],
      202,
    );

    final applyFd = xlsCalls[2].data as FormData;
    expect(
      applyFd.fields.any((e) => e.key == 'dry_run' && e.value == 'false'),
      isTrue,
    );
    expect(
      identical(recalcFd.files.first.value, applyFd.files.first.value),
      isFalse,
    );
    final applyPolicy = jsonDecode(
      applyFd.fields.firstWhere((e) => e.key == 'update_policy').value,
    ) as Map<String, dynamic>;
    expect(
      (applyPolicy['item_overrides'] as Map)['ambiguous_resolutions']
          ['спорная5'],
      202,
    );
  });
}
