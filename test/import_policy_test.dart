import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/import_policy_models.dart';
import 'package:teploservice_flutter/services/accounts_bulk_service.dart';
import 'package:teploservice_flutter/services/data_import_service.dart';
import 'package:teploservice_flutter/services/gis_service.dart';
import 'package:teploservice_flutter/services/import_center_service.dart';
import 'package:teploservice_flutter/services/import_xls_service.dart';
import 'package:teploservice_flutter/utils/upload_file.dart';
import 'package:teploservice_flutter/widgets/field_update_policy_card.dart';
import 'package:teploservice_flutter/widgets/missing_house_policy_card.dart';

class _RecordingAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = [];
  Map<String, dynamic> replyBody = const {'status': 'success'};

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    // Вычитываем поток, как настоящий HTTP-транспорт (если MultipartFile переиспользован — упадёт!).
    if (requestStream != null) {
      await requestStream.drain<void>();
    }
    return ResponseBody.fromBytes(
      utf8.encode(jsonEncode(replyBody)),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Dio makeDio(_RecordingAdapter adapter) {
    final dio = Dio(BaseOptions(baseUrl: 'https://standart.teploservis05.ru/api/v1'));
    dio.httpClientAdapter = adapter;
    return dio;
  }

  group('ImportUpdatePolicy & ImportPolicySchema', () {
    test('JSON roundtrip preserves 3-state modes and house_boiler_map', () {
      const policy = ImportUpdatePolicy(
        presetId: 'billing_safe',
        houses: EntityFieldPolicy(
          defaultMode: FieldUpdateMode.skip,
          fields: {'fias_house_guid': FieldUpdateMode.overwrite},
        ),
        accounts: EntityFieldPolicy(
          defaultMode: FieldUpdateMode.fillEmpty,
          fields: {
            'fio': FieldUpdateMode.skip,
            'area': FieldUpdateMode.overwrite,
          },
        ),
        paymentDocuments: EntityFieldPolicy(
          defaultMode: FieldUpdateMode.overwrite,
          fields: {'gis_pd_identifier': FieldUpdateMode.skip},
        ),
        missing: MissingEntityPolicy(
          createMissingHouses: true,
          requireBoilerHouseForNewHouse: true,
          createMissingAccounts: false,
          houseBoilerMap: {'мира12': 7, 'ленина5': 9},
        ),
      );

      final decoded = ImportUpdatePolicy.fromJson(
        jsonDecode(policy.toJsonString()) as Map<String, dynamic>,
      );

      expect(decoded.presetId, 'billing_safe');
      expect(decoded.modeFor('houses', 'fias_house_guid'), FieldUpdateMode.overwrite);
      expect(decoded.modeFor('houses', 'floors'), FieldUpdateMode.skip);
      expect(decoded.modeFor('accounts', 'fio'), FieldUpdateMode.skip);
      expect(decoded.modeFor('accounts', 'area'), FieldUpdateMode.overwrite);
      expect(decoded.modeFor('accounts', 'phone'), FieldUpdateMode.fillEmpty);
      expect(decoded.modeFor('payment_documents', 'gis_pd_identifier'), FieldUpdateMode.skip);
      expect(decoded.missing.createMissingHouses, isTrue);
      expect(decoded.missing.createMissingAccounts, isFalse);
      expect(decoded.missing.houseBoilerMap, {'мира12': 7, 'ленина5': 9});
    });

    test('fallback schema exposes all 5 presets and filters fields per scenario', () {
      final schema = ImportPolicySchema.fallback();
      expect(
        schema.presets.map((p) => p.id).toList(),
        ['safe_fill_empty', 'gis_authoritative', 'billing_safe', 'full_overwrite', 'create_only'],
      );

      final xlsEntities = schema.entitiesForScenario('xls');
      expect(xlsEntities.map((e) => e.key), containsAll(['houses', 'accounts', 'payment_documents']));

      final aptEntities = schema.entitiesForScenario('apartments');
      expect(aptEntities.map((e) => e.key), equals(['accounts']));
      expect(schema.fieldLabel('accounts.gis_els'), 'Единый лицевой счёт (ЕЛС)');
    });

    test('ImportExecutionResult parses address_key, created_houses and collisions', () {
      final res = ImportExecutionResult.fromJson({
        'dry_run': true,
        'created': 3,
        'updated': 5,
        'skipped': 2,
        'by_field_updated': {'accounts.area': 4},
        'by_field_skipped': {'accounts.fio': 2},
        'missing_houses': [
          {'address': 'ул. Новая, д. 7', 'address_key': 'новая7', 'rows_count': 4},
        ],
        'created_houses': [
          {
            'address': 'ул. Мира, д. 2',
            'address_key': 'мира2',
            'rows_count': 3,
            'boiler_house_id': 11,
            'boiler_house_name': 'Котельная №11',
          },
        ],
        'key_collisions': [
          {
            'field': 'account_number',
            'value': '100-1',
            'warning': 'Номер уже занят',
            'existing_id': 42,
          },
        ],
        'warnings': ['Номер уже занят'],
        'warnings_total': 1,
      });

      expect(res.dryRun, isTrue);
      expect(res.created, 3);
      expect(res.updated, 5);
      expect(res.missingHouses.single.addressKey, 'новая7');
      expect(res.createdHouses.single.boilerHouseId, 11);
      expect(res.createdHouses.single.addressKey, 'мира2');
      expect(res.createdHousesTotal, 1);
      expect(res.missingHousesTotal, 1);
      expect(res.keyCollisions.single.existingId, 42);
      expect(res.byFieldUpdated['accounts.area'], 4);
      expect(res.byFieldSkipped['accounts.fio'], 2);
    });
  });

  group('ImportPolicyStorage (SharedPreferences)', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('saves and loads last policy without leaking per-file houseBoilerMap', () async {
      final storage = ImportPolicyStorage();
      const policy = ImportUpdatePolicy(
        presetId: 'billing_safe',
        accounts: EntityFieldPolicy(
          defaultMode: FieldUpdateMode.fillEmpty,
          fields: {'area': FieldUpdateMode.overwrite},
        ),
        missing: MissingEntityPolicy(
          createMissingHouses: true,
          houseBoilerMap: {'мира1': 5},
        ),
      );

      await storage.saveLastPolicy('xls', policy);
      final loaded = await storage.loadLastPolicy('xls');

      expect(loaded, isNotNull);
      expect(loaded!.modeFor('accounts', 'area'), FieldUpdateMode.overwrite);
      expect(loaded.missing.createMissingHouses, isTrue);
      expect(loaded.missing.houseBoilerMap, isEmpty);
    });

    test('saves, lists, and deletes named custom profiles per scenario', () async {
      final storage = ImportPolicyStorage();
      final p1 = await storage.saveProfile(
        name: 'Мой профиль XLS',
        scenarioTag: 'xls',
        policy: const ImportUpdatePolicy(
          accounts: EntityFieldPolicy(defaultMode: FieldUpdateMode.skip),
        ),
      );
      await storage.saveProfile(
        name: 'Профиль ГИС',
        scenarioTag: 'gis_portal',
        policy: const ImportUpdatePolicy(
          accounts: EntityFieldPolicy(defaultMode: FieldUpdateMode.overwrite),
        ),
      );

      final xlsProfiles = await storage.loadProfiles(scenarioTag: 'xls');
      expect(xlsProfiles.length, 1);
      expect(xlsProfiles.single.name, 'Мой профиль XLS');

      await storage.deleteProfile(p1.id);
      expect(await storage.loadProfiles(scenarioTag: 'xls'), isEmpty);
      expect((await storage.loadProfiles(scenarioTag: 'gis_portal')).length, 1);
    });
  });

  group('Dry-Run -> Apply recreates fresh MultipartFile on every request', () {
    test('Имя реестра уходит только в форму импорта домов и помещений', () async {
      final adapter = _RecordingAdapter();
      final dio = makeDio(adapter);
      final center = ImportCenterService(
        dio: dio,
        gisService: GisService(dio),
        accountsBulkService: AccountsBulkService(dio),
        importXlsService: ImportXlsService(dio),
        dataImportService: DataImportService(dio),
      );
      final main = UploadFile(name: 'Реестр.xlsx', bytes: Uint8List(4));
      final second = UploadFile(name: 'Дополнение.xlsx', bytes: Uint8List(4));
      final payment = UploadFile(name: '2BD9.xls', bytes: Uint8List(4));
      for (final scenario in [
        ImportScenario.mkdTemplate,
        ImportScenario.gisAccountsTemplate,
        ImportScenario.gisPortalBundle,
        ImportScenario.billingXls,
      ]) {
        final bundle = scenario == ImportScenario.gisPortalBundle;
        final billing = scenario == ImportScenario.billingXls;
        Future<ImportExecutionResult> submit(String? name, {bool check = false,
            bool reconcileOnly = false}) =>
            center.execute(
              scenario: scenario,
              files: [main, if (bundle) second],
              xlsFile2: billing ? payment : null,
              policy: const ImportUpdatePolicy(),
              dryRun: check,
              reconcileOnly: reconcileOnly,
              registryName: name,
            );
        for (final check in [true, false]) {
          for (final name in [null, '   ', '  Отдел продаж  ']) {
            await submit(name, check: check);
            final req = adapter.requests.last;
            final form = req.data as FormData;
            expect(req.queryParameters, isNot(contains('registry_name')));
            expect(form.files.map((e) => e.value.filename), [
              main.name,
              if (bundle) second.name,
              if (billing) payment.name,
            ]);
            final names = form.fields.where((e) => e.key == 'registry_name');
            expect(names.map((e) => e.value),
                name == null || name.trim().isEmpty ? [] : ['Отдел продаж']);
          }
        }
        final count = adapter.requests.length;
        await expectLater(submit('A' * 141), throwsArgumentError);
        expect(adapter.requests, hasLength(count));
        if (bundle) {
          await submit('Отдел продаж', reconcileOnly: true);
          final req = adapter.requests.last;
          expect(req.queryParameters['reconcile_only'], isTrue);
          expect(Map.fromEntries((req.data as FormData).fields),
              isNot(contains('registry_name')));
        }
      }
      await center.execute(
        scenario: ImportScenario.gisExtraTemplates,
        files: [payment],
        policy: const ImportUpdatePolicy(),
        dryRun: true,
        registryName: 'Отдел продаж',
      );
      final req = adapter.requests.last;
      expect(req.path, '/gis/import/payment-documents');
      expect(Map.fromEntries((req.data as FormData).fields),
          isNot(contains('registry_name')));
    });

    test('МКД передаёт большой файл и сообщает прогресс проверки и записи', () async {
      final adapter = _RecordingAdapter();
      final dio = makeDio(adapter);
      final center = ImportCenterService(
        dio: dio,
        gisService: GisService(dio),
        accountsBulkService: AccountsBulkService(dio),
        importXlsService: ImportXlsService(dio),
        dataImportService: DataImportService(dio),
      );
      final upload = UploadFile(name: 'МКД.xlsx', bytes: Uint8List(8 * 1024 * 1024));
      const policy = ImportUpdatePolicy(
        missing: MissingEntityPolicy(
          createMissingHouses: true,
          requireBoilerHouseForNewHouse: false,
          createMissingAccounts: false,
        ),
      );
      for (final dryRun in [true, false]) {
        adapter.replyBody = {
          'dry_run': dryRun,
          'created': 92715,
          'created_houses': [{'address': 'ул. Первая, 1'}],
          'created_houses_total': 92715,
          'errors': ['неверное значение'],
          'errors_total': 117,
        };
        final progress = <(int, int)>[];
        final result = await center.execute(
          scenario: ImportScenario.mkdTemplate,
          files: [upload],
          policy: policy,
          dryRun: dryRun,
          onSendProgress: (sent, total) => progress.add((sent, total)),
        );
        final request = adapter.requests.last;
        final form = request.data as FormData;
        expect(request.path, '/gis/import/houses');
        expect(request.queryParameters['dry_run'] == true, dryRun);
        expect(form.files.single.value.length, upload.bytes!.length);
        expect(progress.last, (form.length, form.length));
        expect(result.createdHousesTotal, 92715);
        expect(result.createdHouses.length, 1);
        expect(result.errorsTotal, 117);
      }
      expect(adapter.requests.length, 2);
    });

    test('МКД не дублирует перезагрузку домов из журнала и учитывает ЛС', () {
      List<String>? scopes(Map<String, dynamic> raw, {bool createAccounts = false}) {
        return ImportCenterService.reloadScopes(
          ImportScenario.mkdTemplate,
          ImportExecutionResult.fromJson(raw),
          ImportUpdatePolicy(
            missing: MissingEntityPolicy(createMissingAccounts: createAccounts),
          ),
        );
      }
      expect(scopes({'reload_action_id': 123}), isNull);
      expect(scopes({}), ['saved_location']);
      expect(scopes({'reload_action_id': 0}), ['saved_location']);
      expect(scopes({'reload_action_id': 123}, createAccounts: true), ['account']);
      expect(scopes({'by_field_updated': {'accounts.area': 4}}),
          ['saved_location', 'account']);
    });

    test('ImportXlsService rebuilds MultipartFile for Web bytes on repeated calls', () async {
      final adapter = _RecordingAdapter()
        ..replyBody = {'status': 'success', 'dry_run': true, 'statistics': {'accounts_updated': 1}};
      final service = ImportXlsService(makeDio(adapter));
      final upload = UploadFile(name: 'baosna.xlsx', bytes: Uint8List.fromList([1, 2, 3, 4]));
      final upload2 = UploadFile(name: '2bd9.xlsx', bytes: Uint8List.fromList([5, 6, 7]));
      final policy = ImportPolicySchema.fallback().presetById('billing_safe')!.policy;

      await service.importXls(
        file: upload,
        file2: upload2,
        periodDate: '2026-10-01',
        updatePolicy: policy,
        createMissingHouses: false,
        dryRun: true,
      );
      await service.importXls(
        file: upload,
        file2: upload2,
        periodDate: '2026-10-01',
        updatePolicy: policy,
        createMissingHouses: false,
        dryRun: false,
      );

      expect(adapter.requests.length, 2);
      final fd1 = adapter.requests[0].data as FormData;
      final fd2 = adapter.requests[1].data as FormData;
      expect(identical(fd1.files.first.value, fd2.files.first.value), isFalse);
      expect(fd1.fields.any((e) => e.key == 'dry_run' && e.value == 'true'), isTrue);
      expect(fd2.fields.any((e) => e.key == 'dry_run' && e.value == 'false'), isTrue);
      expect(fd1.fields.any((e) => e.key == 'update_policy'), isTrue);
    });

    test('ImportCenterService rebuilds MultipartFile for IO file across Dry-Run -> Apply', () async {
      final tmp = await Directory.systemTemp.createTemp('import_center_test_');
      try {
        final f = File('${tmp.path}/accounts.xlsx');
        await f.writeAsBytes([10, 20, 30, 40]);
        final upload = UploadFile.fromPath(f.path);

        final adapter = _RecordingAdapter()
          ..replyBody = {'dry_run': true, 'created': 0, 'updated': 2, 'skipped': 0};
        final dio = makeDio(adapter);
        final center = ImportCenterService(
          dio: dio,
          gisService: GisService(dio),
          accountsBulkService: AccountsBulkService(dio),
          importXlsService: ImportXlsService(dio),
          dataImportService: DataImportService(dio),
        );
        const policy = ImportUpdatePolicy(
          accounts: EntityFieldPolicy(defaultMode: FieldUpdateMode.fillEmpty),
          missing: MissingEntityPolicy(createMissingHouses: false),
        );

        await center.execute(
          scenario: ImportScenario.gisAccountsTemplate,
          files: [upload],
          policy: policy,
          dryRun: true,
        );
        await center.execute(
          scenario: ImportScenario.gisAccountsTemplate,
          files: [upload],
          policy: policy,
          dryRun: false,
        );

        expect(adapter.requests.length, 2);
        final fd1 = adapter.requests[0].data as FormData;
        final fd2 = adapter.requests[1].data as FormData;
        expect(identical(fd1.files.first.value, fd2.files.first.value), isFalse);
        expect(fd1.fields.any((e) => e.key == 'dry_run' && e.value == 'true'), isTrue);
        expect(fd2.fields.any((e) => e.key == 'dry_run' && e.value == 'true'), isFalse);
      } finally {
        await tmp.delete(recursive: true);
      }
    });
  });

  group('FieldUpdatePolicyCard & MissingHousePolicyCard widgets', () {
    testWidgets('FieldUpdatePolicyCard switches preset, group mode, and single field mode', (tester) async {
      final schema = ImportPolicySchema.fallback();
      var current = schema.presetById('safe_fill_empty')!.policy;
      String? savedName;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: StatefulBuilder(
                builder: (context, setState) => FieldUpdatePolicyCard(
                  schema: schema,
                  scenarioTag: 'xls',
                  policy: current,
                  initiallyExpanded: true,
                  onChanged: (next) => setState(() => current = next),
                  onSaveProfile: (name) async => savedName = name,
                ),
              ),
            ),
          ),
        ),
      );

      // 1) Переключаем пресет на billing_safe
      await tester.tap(find.byKey(const ValueKey('policy_preset_billing_safe')));
      await tester.pumpAndSettle();
      expect(current.presetId, 'billing_safe');
      expect(current.modeFor('payment_documents', 'financial_amounts'), FieldUpdateMode.overwrite);
      expect(current.modeFor('accounts', 'gis_els'), FieldUpdateMode.skip);

      // 2) Переключаем отдельное поле accounts.fio -> overwrite
      final fioOverwrite = find.byKey(const ValueKey('policy_field_accounts_fio_overwrite'));
      await tester.ensureVisible(fioOverwrite);
      await tester.tap(fioOverwrite);
      await tester.pumpAndSettle();
      expect(current.modeFor('accounts', 'fio'), FieldUpdateMode.overwrite);
      expect(current.presetId, isNull); // кастомная правка сбрасывает маркер пресета

      // 3) Переключаем всю группу accounts.identifiers -> skip одним кликом
      final grpSkip = find.byKey(const ValueKey('policy_group_accounts_identifiers_skip'));
      await tester.ensureVisible(grpSkip);
      await tester.tap(grpSkip);
      await tester.pumpAndSettle();
      expect(current.modeFor('accounts', 'account_number'), FieldUpdateMode.skip);
      expect(current.modeFor('accounts', 'jku_identifier'), FieldUpdateMode.skip);

      // 4) Сохранение пользовательского профиля через диалог
      await tester.ensureVisible(find.byKey(const ValueKey('policy_save_profile_btn')));
      await tester.tap(find.byKey(const ValueKey('policy_save_profile_btn')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('policy_profile_name_input')), 'Кастом XLS');
      await tester.tap(find.byKey(const ValueKey('policy_profile_save_confirm_btn')));
      await tester.pumpAndSettle();
      expect(savedName, 'Кастом XLS');
    });

    testWidgets('MissingHousePolicyCard defaults OFF and requires boiler house when enabled', (tester) async {
      var missing = const MissingEntityPolicy(createMissingHouses: false);
      int? boilerId;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => MissingHousePolicyCard(
                missing: missing,
                boilerHouses: const [
                  BoilerHouseOption(id: 1, name: 'Котельная Северная'),
                  BoilerHouseOption(id: 2, name: 'Котельная Южная'),
                ],
                defaultBoilerHouseId: boilerId,
                onMissingChanged: (m) => setState(() => missing = m),
                onDefaultBoilerHouseChanged: (id) => setState(() => boilerId = id),
              ),
            ),
          ),
        ),
      );

      expect(find.byKey(const ValueKey('missing_houses_boiler_dropdown')), findsNothing);

      // Включаем автосоздание -> появляются dropdown и предупреждение о котельной
      await tester.tap(find.byKey(const ValueKey('missing_houses_create_switch')));
      await tester.pumpAndSettle();
      expect(missing.createMissingHouses, isTrue);
      expect(find.byKey(const ValueKey('missing_houses_boiler_dropdown')), findsOneWidget);
      expect(find.byKey(const ValueKey('missing_houses_boiler_warning')), findsOneWidget);

      // Выбираем котельную -> предупреждение исчезает
      await tester.tap(find.byKey(const ValueKey('missing_houses_boiler_dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Котельная Северная').last);
      await tester.pumpAndSettle();
      expect(boilerId, 1);
      expect(find.byKey(const ValueKey('missing_houses_boiler_warning')), findsNothing);
    });
  });
}
