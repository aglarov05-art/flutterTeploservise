import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/offline_edit_permission.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/gis_screen.dart';
import 'package:teploservice_flutter/screens/gis_params_screen.dart';
import 'package:teploservice_flutter/screens/meters/meter_detail_screen.dart';
import 'package:teploservice_flutter/screens/pd_extra_screen.dart';
import 'package:teploservice_flutter/screens/residents_management_screen.dart';
import 'package:teploservice_flutter/screens/receipt_generation_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/offline_mutation_router.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';
import 'package:teploservice_flutter/widgets/debt_backfill_dialog.dart';

import 'fake_adapter.dart';

class _Permissions extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() =>
      PermissionSnapshot(isLoaded: true, permissions: {for (final key in PermissionKey.allKeys) key: true});
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late OfflineCacheStore store;
  late Dio dio;
  late FakeAdapter adapter;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase.forTesting(NativeDatabase.memory());
    store = OfflineCacheStore(db, organizationId: 1);
    adapter = FakeAdapter();
    final queue = OfflineOutboxRepository(db);
    dio = fakeDio(adapter)
      ..interceptors.addAll([
        OfflineMutationInterceptor(
          repository: () => queue,
          cache: () => store,
          actor: () => const OutboxActorScope(organizationId: 1, userId: 7),
          offline: () => true,
          canEdit: () => true,
          hasPermission: (_) => true,
        ),
        OfflineCacheInterceptor(() => store, () => true),
      ]);
  });
  tearDown(() async {
    dio.close(force: true);
    await db.close();
    expect(adapter.calls, isEmpty);
  });
  Future<void> pump(WidgetTester tester) async {
    for (final ms in [0, 50, 350, 700, 200]) {
      await tester.pump(Duration(milliseconds: ms));
    }
    expect(tester.takeException(), isNull);
    expect(find.textContaining('DioException'), findsNothing);
    expect(find.textContaining('Ошибка загрузки'), findsNothing);
    expect(adapter.calls, isEmpty);
  }

  Future<void> start(WidgetTester tester, Widget screen, {bool write = true}) async {
    tester.view.physicalSize = const Size(1600, 1250);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await store.ensureOwner(7);
      for (final section in {
        'all',
        'locations',
        'accounts',
        'payment_documents_full',
        ...OfflineCollections.bootstrap.values
            .map((v) => OfflineCacheStore.warmSection(v.$1))
            .whereType<String>(),
      }) {
        await store.markWarmed(section);
      }
      await db
          .into(db.savedLocations)
          .insert(
            const SavedLocationsCompanion(
              id: Value(1),
              backendId: Value(1),
              name: Value('Мира 22'),
              isStub: Value(false),
              boilerHouseId: Value(1),
            ),
          );
      await store.putRecords(OfflineCollections.account, [
        const OfflineRecord('1', {
          'id': 1,
          'account_number': 'ЛС-7',
          'location_id': 1,
          'fio': 'Петров',
        }, parentId: 1),
      ]);
      await store.putRecords(OfflineCollections.paymentDocument, [
        const OfflineRecord('8', {
          'id': 8,
          'period_date': '2026-10-01',
          'account_id': 1,
          'account_number': 'ЛС-7',
          'debt_heating_start': 350,
          'charged_heating': 120,
          'total_charged': 120,
          'total_debt_end': 470,
        }, parentId: 1),
      ]);
      await store.putRecords('gis_pd_penalty', [
        const OfflineRecord('1', {
          'id': 1,
          'payment_document_id': 8,
          'amount': 25,
          'reason': 'Нарушение срока оплаты',
        }, parentId: 8),
      ]);
      await store.putRecords(OfflineCollections.houseWork, [
        const OfflineRecord('1', {'id': 1, 'location_id': 1, 'work_code': '101'}, parentId: 1),
      ]);
      await store.putRecords(OfflineCollections.meter, [
        for (final id in [1, 2])
          OfflineRecord('$id', {
            'id': id,
            'location_id': 1,
            'location_name': 'Мира 22',
            'serial_number': 'AB-00$id',
            'meter_kind': id == 1 ? 'individual' : 'collective',
            'status': 'active',
            'gis_sync_status': id == 1 ? 'dirty' : 'ok',
            'verification_status': id == 1 ? 'ok' : 'expired',
            'resources': [
              {'id': 12, 'resource': 'heat', 'unit_code': '233'},
            ],
          }, parentId: 1),
      ]);
      await store.putRecords(OfflineCollections.meterValue, [
        const OfflineRecord('10', {
          'id': 10,
          'meter_id': 1,
          'meter_resource_id': 12,
          'period': '2026-09-01',
          'reading_type': 'current',
          'value_t1': 125,
          'delta_t1': 7,
          'status': 'active',
        }, parentId: 1),
      ]);
      await store.putRecords(OfflineCollections.resident, [
        for (final (id, status) in [(1, 'APPROVED'), (2, 'PENDING'), (3, 'APPROVED'), (4, 'REJECTED')])
          OfflineRecord('$id', {
            'id': id,
            'full_name': 'Жилец $id',
            'is_active': true,
            'is_blocked': id == 3,
            'approval_status': status,
            'username': 'tenant$id',
            'account_id': 1,
          }, parentId: 1),
      ]);
      Future<void> exact(String path, String body) => store.putHttp(
        OfflineCacheInterceptor.cacheKey(RequestOptions(baseUrl: dio.options.baseUrl, path: path)),
        path,
        body,
        200,
      );
      await exact(
        '/gis/details/catalog',
        '{"groups":[{"key":"house","owner_type":"house","title":"Сведения о доме","params":[{"name":"Материал перекрытий"}]}]}',
      );
      await exact('/gis/templates', '[{"kind":"pd","title":"Счета ГИС","available":true}]');
      for (final prefix in ['house-works', 'work-plans', 'work-reports']) {
        await exact('/$prefix/templates-status', '{"templates":[]}');
      }
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          dioProvider.overrideWithValue(dio),
          offlineCacheStoreProvider.overrideWithValue(store),
          isOfflineProvider.overrideWithValue(true),
          canEditOfflineProvider.overrideWithValue(write),
          permissionStateProvider.overrideWith(_Permissions.new),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          supportedLocales: const [Locale('ru')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: screen,
        ),
      ),
    );
    await pump(tester);
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pump();
    await tester.tap(target);
    await pump(tester);
  }

  testWidgets('ГИС открывает все 6 разделов, сводку работ, очередь и паспорт ПУ с показаниями', (t) async {
    await start(t, const GisScreen());
    for (final (tab, body) in [
      ('housesAndAccounts', 'Лицевых счетов: 1'),
      ('billingPd', 'расчётной истории: 1'),
      ('paymentsAndKvit', 'Учтённых оплат в кассе: 0'),
      ('appeals', 'Обращений из ГИС: 0'),
      ('houseWorks', 'Домов с перечнем работ: 1'),
      ('meters', 'Приборов учёта: 2'),
    ]) {
      await tap(t, find.byKey(Key('gis_tab_$tab')));
      expect(find.byKey(Key('gis_offline_$tab')), findsOneWidget);
      expect(find.textContaining(body), findsOneWidget);
      if (tab == 'houseWorks') {
        await tap(t, find.byTooltip('Сводка по домам'));
        expect(find.text('Мира 22'), findsOneWidget);
        Navigator.of(t.element(find.text('Мира 22'))).pop();
        await pump(t);
      }
    }
    await tap(t, find.text('Открыть очередь ГИС'));
    for (final (tab, serial) in [('ipu', 1), ('odpu', 2), ('verification', 2), ('gis', 1)]) {
      await tap(t, find.byKey(Key('meters_tab_$tab')));
      expect(find.textContaining('AB-00$serial'), findsOneWidget);
      expect(find.textContaining('AB-00${3 - serial}'), findsNothing);
    }
    await tap(t, find.textContaining('AB-001'));
    expect(find.byType(MeterDetailScreen), findsOneWidget);
    expect(find.text('ПУ № AB-001'), findsOneWidget);
  });
  testWidgets('Квитанция по ЛС с переплатой видна после переключения из режима должников дома', (t) async {
    await start(t, const ReceiptGenerationScreen());
    await t.runAsync(() async {
      await store.putRecords(OfflineCollections.paymentDocument, [
        const OfflineRecord('8', {
          'id': 8,
          'account_id': 1,
          'period_date': '2026-10-01',
          'total_debt_end': -80,
          'debt_heating_end': -80,
        }, parentId: 1),
      ]);
    });
    await tap(t, find.byKey(const Key('receipts_only_debtors_switch')));
    await tap(t, find.text('По Л/С'));
    await t.enterText(find.byKey(const Key('receipts_account_field')), 'ЛС-7');
    await tap(t, find.text('Показать'));
    expect(find.textContaining('1 квитанция'), findsWidgets);
    expect(find.textContaining('Петров'), findsWidgets);
  });
  testWidgets('Жильцы переключаются между очередью, активными, заблокированными и отклонёнными', (t) async {
    await start(t, const ResidentsManagementScreen());
    for (final (status, id) in [('PENDING', 2), ('ACTIVE', 1), ('BLOCKED', 3), ('REJECTED', 4)]) {
      await tap(t, find.byKey(Key('residents_filter_$status')));
      expect(find.textContaining('Жилец $id'), findsWidgets);
      for (var i = 1; i <= 4; i++) {
        if (id != i) expect(find.textContaining('Жилец $i'), findsNothing);
      }
    }
  });
  testWidgets('Долговой ПД без сети показывает старую пеню, но добавлять можно только долг и реквизиты', (t) async {
    await start(t, const PdExtraScreen(documentId: 8, documentTitle: 'ЛС-7', pdType: 'Долговой'));
    for (final name in [
      'Неустойки и судебные расходы',
      'Задолженность по периодам (ДПД)',
      'Платёжные реквизиты',
    ]) {
      expect(find.text(name), findsOneWidget);
    }
    expect(find.text('Составляющие стоимости электроэнергии'), findsNothing);
    expect(find.textContaining('Эти записи несовместимы с ПД'), findsOneWidget);
    await tap(t, find.textContaining('Нарушение срока оплаты'));
    expect(find.text('Сохранить'), findsNothing);
    expect(find.text('Добавить'), findsNWidgets(2));
    await tap(t, find.text('Добавить').first);
    expect(find.text('Период задолженности *'), findsOneWidget);
    expect(find.text('Сохранить'), findsOneWidget);
  });
  testWidgets('Текущий ПД с разрешённым электроснабжением без сети открывает лист электроэнергии', (t) async {
    await start(t, const PdExtraScreen(
      documentId: 8,
      documentTitle: 'ЛС-7',
      pdType: 'Текущий',
      initialDocument: {'gis_energy_allowed': true},
    ));
    expect(find.text('Задолженность по периодам (ДПД)'), findsNothing);
    expect(find.text('Составляющие стоимости электроэнергии'), findsOneWidget);
    expect(find.textContaining('Эти записи несовместимы с ПД'), findsNothing);
    expect(find.text('Добавить'), findsNWidgets(3));
    await tap(t, find.text('Добавить').at(1));
    expect(find.text('Наименование составляющей *'), findsOneWidget);
    expect(find.text('Сохранить'), findsOneWidget);
  });
  testWidgets('Оценка долга не оставляет кнопку применения доступной без проверки сервера', (t) async {
    await start(t, DebtBackfillDialog(anchorPeriod: DateTime(2026, 10), locationId: 1));
    expect(find.textContaining('Оценка по начислению'), findsOneWidget);
    expect(find.text('Оценка без сети (3 ПД)'), findsOneWidget);
    expect(t.widget<FilledButton>(find.byKey(const Key('backfill_apply_btn'))).onPressed, isNull);
  });
  testWidgets('Чтение параметров ГИС не предлагает сохранение при запрете офлайн-изменений', (t) async {
    await start(
      t,
      const GisParamsScreen(groupKey: 'house', ownerType: 'house', ownerId: 1, ownerTitle: 'Мира 22'),
      write: false,
    );
    await t.enterText(find.byType(TextField).first, 'Материал');
    await pump(t);
    expect(find.text('Не заполнено'), findsOneWidget);
    expect(find.byType(FloatingActionButton), findsNothing);
  });
  testWidgets('Параметр дома после сохранения виден в новой форме и в очереди', (t) async {
    await start(
      t,
      const GisParamsScreen(groupKey: 'house', ownerType: 'house', ownerId: 1, ownerTitle: 'Мира 22'),
    );
    await t.enterText(find.byType(TextField).first, 'Материал');
    await pump(t);
    await t.enterText(find.byType(TextField).last, 'Бетон');
    await pump(t);
    await tap(t, find.text('Сохранить'));
    expect(find.textContaining('ожидают отправки'), findsOneWidget);
    final response = await t.runAsync(
      () => dio.get(
        '/gis/details/params',
        queryParameters: {'owner_type': 'house', 'owner_id': 1, 'group_key': 'house'},
      ),
    );
    expect(response!.data.single['value'], 'Бетон');
    final pending = await t.runAsync(() => db.select(db.offlineOutbox).get());
    expect(pending!.single.status, 'pending');
    final catalog = await t.runAsync(() => dio.get('/gis/details/catalog'));
    expect(catalog!.data['groups'].single['key'], 'house');
    final templates = await t.runAsync(() => dio.get('/gis/templates'));
    expect(templates!.data.single['kind'], 'pd');
  });
}
