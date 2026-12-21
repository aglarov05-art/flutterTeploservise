import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/api_models.dart';
import 'package:teploservice_flutter/models/boiler_house_models.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/models/user_role.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/offline_edit_permission.dart';
import 'package:teploservice_flutter/providers/pending_count_provider.dart';
import 'package:teploservice_flutter/repositories/offline_accounts.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/screens/account_gis_screen.dart';
import 'package:teploservice_flutter/screens/accounts_list_screen.dart';
import 'package:teploservice_flutter/screens/cashier_detail/cashier_detail_screen.dart';
import 'package:teploservice_flutter/screens/payment_documents_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/offline_cache_service.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/retry_interceptor.dart';
import 'package:teploservice_flutter/services/server_reachability_service.dart';
import 'package:teploservice_flutter/services/sync_worker.dart';
import 'package:teploservice_flutter/services/user_cache_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'fake_adapter.dart';

class _FixedPermissionsNotifier extends PermissionStateNotifier {
  final PermissionSnapshot _snapshot;
  _FixedPermissionsNotifier(this._snapshot);

  @override
  PermissionSnapshot build() => _snapshot;
}

class _FixedReachabilityNotifier extends ServerReachabilityNotifier {
  final ServerReachability _initial;
  _FixedReachabilityNotifier(this._initial) : super(() async => false);

  @override
  ServerReachability build() => _initial;
}

APIUserResponse _offlineUser() => APIUserResponse(
      id: 42,
      organizationId: 5,
      username: 'operator_offline',
      email: 'op@test.ru',
      role: UserRole.dispatcher,
      createdAt: '2026-01-01T00:00:00',
      canEditOffline: true,
      isActive: true,
    );

PermissionSnapshot _fullPerms() => const PermissionSnapshot(
      permissions: {
        PermissionKey.accountRead: true,
        PermissionKey.accountCreate: true,
        PermissionKey.accountUpdate: true,
        PermissionKey.accountDelete: true,
        PermissionKey.savedLocationRead: true,
        PermissionKey.managementCompanyRead: true,
        PermissionKey.userRead: true,
        PermissionKey.reportRead: true,
      },
      version: 1,
      isLoaded: true,
    );

Dio _buildFullOfflineDio({
  required FakeAdapter adapter,
  required OfflineCacheStore store,
  required bool Function() isOffline,
}) {
  final dio = fakeDio(adapter);
  dio.interceptors.add(
    RetryInterceptor(
      dio: dio,
      maxRetries: 1,
      baseDelays: const [Duration.zero],
      maxJitterMs: 0,
      delayFn: (_) async {},
    ),
  );
  dio.interceptors.add(OfflineCacheInterceptor(() => store, isOffline));
  return dio;
}

Future<void> _seedOnlineAndWarm({
  required AppDatabase db,
  required OfflineCacheStore store,
  required FakeAdapter adapter,
  required Dio dio,
}) async {
  // Сохраняем дом и котельную в Drift (как это делает getAllSavedLocations / getAllBoilerHouses)
  await db.into(db.boilerHouses).insert(
        BoilerHousesCompanion.insert(
          backendId: const Value(5),
          name: const Value('Котельная №1'),
          latitude: const Value(42.98),
          longitude: const Value(47.50),
          updatedAt: Value(DateTime.utc(2026, 11, 1)),
        ),
      );
  await db.into(db.savedLocations).insert(
        SavedLocationsCompanion.insert(
          backendId: const Value(10),
          name: const Value('ул. Ленина, д. 27'),
          latitude: const Value(42.98),
          longitude: const Value(47.50),
          boilerHouseId: const Value(5),
          accounts: const Value(2),
          updatedAt: Value(DateTime.utc(2026, 11, 1)),
        ),
      );

  adapter.on(
    'GET',
    '/api/v1/accounts/',
    (_) => const FakeReply(200, [
      {
        'id': 101,
        'location_id': 10,
        'location_name': 'ул. Ленина, д. 27',
        'account_number': '00102700001',
        'fio': 'Иванов Пётр Сергеевич',
        'address': 'ул. Ленина, д. 27, кв. 1',
        'area': 54.5,
        'status': 'Активный',
        'jku_identifier': '80РС100001-01',
        'gis_els': '10АА111111',
        'gis_entrance_number': '1',
        'gis_premises_number': '1',
        'gis_premise_guid': '11111111-2222-4333-8444-555555555555',
        'gis_registry_source': 'public',
        'gis_registry_date': '2026-12-13',
        'created_at': '2026-01-10T10:00:00Z',
        'updated_at': '2026-11-01T10:00:00Z',
      },
      {
        'id': 102,
        'location_id': 10,
        'location_name': 'ул. Ленина, д. 27',
        'account_number': '00102700002',
        'fio': 'Петрова Анна Ивановна',
        'address': 'ул. Ленина, д. 27, кв. 2',
        'area': 42.0,
        'status': 'Активный',
        'created_at': '2026-01-10T10:00:00Z',
        'updated_at': '2026-11-01T10:00:00Z',
      },
    ]),
  );
  adapter.on(
    'GET',
    '/api/v1/payment-documents/',
    (_) => const FakeReply(200, {
      'items': [
        {
          'id': 501,
          'account_id': 101,
          'location_id': 10,
          'location_name': 'ул. Ленина, д. 27',
          'account_number': '00102700001',
          'fio': 'Иванов Пётр Сергеевич',
          'address': 'ул. Ленина, д. 27, кв. 1',
          'period_date': '2026-11-01',
          'debt_heating_start': 500.0,
          'charged_heating': 1500.0,
          'paid_heating': 200.0,
          'recalc_heating': 0.0,
          'debt_heating_end': 1800.0,
          'total_debt_start': 500.0,
          'total_charged': 1500.0,
          'total_paid': 200.0,
          'total_recalc': 0.0,
          'total_debt_end': 1800.0,
        },
        {
          'id': 502,
          'account_id': 102,
          'location_id': 10,
          'location_name': 'ул. Ленина, д. 27',
          'account_number': '00102700002',
          'fio': 'Петрова Анна Ивановна',
          'address': 'ул. Ленина, д. 27, кв. 2',
          'period_date': '2026-11-01',
          'total_debt_start': 0.0,
          'total_charged': 0.0,
          'total_paid': 0.0,
          'total_recalc': 0.0,
          'total_debt_end': 0.0,
        },
      ],
      'total': 2,
      'skip': 0,
      'limit': 500,
    }),
  );
  adapter.on('GET', '/api/v1/payment-documents/periods',
      (_) => const FakeReply(200, ['2026-11-01']));
  adapter.on(
    'GET',
    '/api/v1/payment-documents/locations',
    (_) => const FakeReply(200, [
      {'id': 10, 'name': 'ул. Ленина, д. 27', 'docs_count': 2},
    ]),
  );
  adapter.on('GET', '/api/v1/org-requisites/default',
      (_) => const FakeReply(200, {'org_name': 'ООО Теплосервис'}));
  adapter.on('GET', '/api/v1/org-requisites/', (_) => const FakeReply(200, []));
  adapter.on('GET', '/api/v1/tariffs/', (_) => const FakeReply(200, []));
  adapter.on('GET', '/api/v1/extra-services/', (_) => const FakeReply(200, []));
  adapter.on('GET', '/api/v1/payment-documents/reports/cashier-shift',
      (_) => const FakeReply(200, {'total_paid': 0}));
  adapter.on('GET', '/api/v1/payment-documents/reports/payments-register',
      (_) => const FakeReply(200, []));
  adapter.on('GET', '/api/v1/management-companies/', (_) => const FakeReply(200, []));
  adapter.on('GET', '/api/v1/users/', (_) => const FakeReply(200, []));

  final warmer = OfflineCacheService(
    dio: dio,
    store: store,
    repository: SyncRepository(db),
    hasPermission: (_) => true,
    permissionsLoaded: () => true,
    refreshProfile: () async {},
  );
  await warmer.warmCache(force: true);
  warmer.dispose();
}

void main() {
  late AppDatabase db;
  late OfflineCacheStore store;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase.forTesting(NativeDatabase.memory());
    store = OfflineCacheStore(db);
    await UserCacheService.saveUser(_offlineUser());
  });

  tearDown(() async {
    await db.close();
  });

  group('OfflineResolver strict Dart runtime types (no _Map<String, Object> TypeError)', () {
    test('все эндпоинты ПД, ЛС, домов и котельных возвращают точные Map<String, dynamic> / List<Map<String, dynamic>>', () async {
      final adapter = FakeAdapter();
      var offline = false;
      final dio = _buildFullOfflineDio(
        adapter: adapter,
        store: store,
        isOffline: () => offline,
      );
      await _seedOnlineAndWarm(db: db, store: store, adapter: adapter, dio: dio);

      // Уходим в полный офлайн
      offline = true;
      adapter.on('GET', '/api/v1/payment-documents/', (_) => const FakeReply.offline());
      adapter.on('GET', '/api/v1/payment-documents/statistics', (_) => const FakeReply.offline());
      adapter.on('GET', '/api/v1/payment-documents/locations', (_) => const FakeReply.offline());
      adapter.on('GET', '/api/v1/payment-documents/periods', (_) => const FakeReply.offline());
      adapter.on('GET', '/api/v1/payment-documents/501/details', (_) => const FakeReply.offline());
      adapter.on('GET', '/api/v1/payment-documents/502/details', (_) => const FakeReply.offline());
      adapter.on('GET', '/api/v1/payment-documents/501/operations', (_) => const FakeReply.offline());
      adapter.on('GET', '/api/v1/accounts/', (_) => const FakeReply.offline());
      adapter.on('GET', '/api/v1/locations/', (_) => const FakeReply.offline());
      adapter.on('GET', '/api/v1/boiler-houses/', (_) => const FakeReply.offline());

      // 1. /payment-documents/ — строгий cast `as Map<String, dynamic>`
      final pdResp = await dio.get('/payment-documents/', queryParameters: {'limit': 200});
      final pdData = pdResp.data as Map<String, dynamic>;
      final pdItems = (pdData['items'] as List).cast<Map<String, dynamic>>().toList();
      expect(pdData['total'], 2);
      expect(pdItems.length, 2);

      // 2. /payment-documents/statistics — строгий cast `as Map<String, dynamic>`
      final statsResp = await dio.get('/payment-documents/statistics');
      final statsData = statsResp.data as Map<String, dynamic>;
      expect(statsData['debtors_count'], 1);
      expect(statsData['total_debt'], 1800.0);

      // 3. /payment-documents/locations (даже без HTTP-кэша!)
      final locResolved = await OfflineResolver.resolve(
        store,
        '/payment-documents/locations',
        const {},
      );
      expect(locResolved, isA<List<Map<String, dynamic>>>());
      final locList = (locResolved as List).cast<Map<String, dynamic>>().toList();
      expect(locList.single['name'], 'ул. Ленина, д. 27');

      // 4. /payment-documents/501/details и нулевой 502/details (fallback без предварительного онлайн-открытия)
      final details501 = (await dio.get('/payment-documents/501/details')).data as Map<String, dynamic>;
      expect((details501['services'] as List).length, 1);
      expect((details501['totals'] as Map<String, dynamic>)['debt_end'], 1800.0);

      final details502 = (await dio.get('/payment-documents/502/details')).data as Map<String, dynamic>;
      expect((details502['services'] as List), isNotEmpty);

      // 5. /payment-documents/501/operations
      final ops501 = (await dio.get('/payment-documents/501/operations')).data as Map<String, dynamic>;
      expect(ops501['operations'], isEmpty);

      // 6. /accounts/ и AccountResponse.fromJson
      final accResp = await dio.get('/accounts/', queryParameters: {'location_id': 10, 'limit': 10000});
      final accList = (accResp.data as List).cast<Map<String, dynamic>>().toList();
      expect(accList.length, 2);
      expect(AccountResponse.fromJson(accList.first).fio, 'Иванов Пётр Сергеевич');

      // 7. /locations/ и /boiler-houses/ — SavedLocationResponse.fromJson и BoilerHouseResponse.fromJson (created_at!)
      final housesResp = await dio.get('/locations/');
      final parsedHouses = (housesResp.data as List)
          .map((e) => SavedLocationResponse.fromJson(e as Map<String, dynamic>))
          .toList();
      expect(parsedHouses.single.name, 'ул. Ленина, д. 27');

      final bhResp = await dio.get('/boiler-houses/');
      final parsedBhs = (bhResp.data as List)
          .map((e) => BoilerHouseResponse.fromJson(e as Map<String, dynamic>))
          .toList();
      expect(parsedBhs.single.address, 'Котельная №1');
    });
  });

  group('Real UI Widgets offline: PaymentDocumentsScreen + CashierDetailScreen + AccountsListScreen', () {
    testWidgets(
      'PaymentDocumentsScreen открывается офлайн, показывает ПД/статистику, открывает карточку и принимает офлайн-оплату в outbox',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final adapter = FakeAdapter();
        var offline = false;
        final dio = _buildFullOfflineDio(
          adapter: adapter,
          store: store,
          isOffline: () => offline,
        );
        await tester.runAsync(
          () => _seedOnlineAndWarm(db: db, store: store, adapter: adapter, dio: dio),
        );

        // Полный офлайн!
        offline = true;
        adapter.on('GET', '/api/v1/payment-documents/', (_) => const FakeReply.offline());
        adapter.on('GET', '/api/v1/payment-documents/statistics', (_) => const FakeReply.offline());
        adapter.on('GET', '/api/v1/payment-documents/periods', (_) => const FakeReply.offline());
        adapter.on('GET', '/api/v1/payment-documents/locations', (_) => const FakeReply.offline());
        adapter.on('GET', '/api/v1/payment-documents/501/details', (_) => const FakeReply.offline());
        adapter.on('GET', '/api/v1/import/xls-details/101', (_) => const FakeReply.offline());
        adapter.on('POST', '/api/v1/payment-documents/501/pay-auto', (_) => const FakeReply.offline());
        adapter.on('POST', '/api/v1/payment-documents/501/preview-operation', (_) => const FakeReply.offline());

        final outboxRepo = OfflineOutboxRepository(db);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              databaseProvider.overrideWithValue(db),
              dioProvider.overrideWithValue(dio),
              offlineCacheStoreProvider.overrideWithValue(store),
              offlineOutboxRepositoryProvider.overrideWithValue(outboxRepo),
              outboxActorScopeProvider.overrideWithValue(
                const OutboxActorScope(organizationId: 5, userId: 42),
              ),
              isOfflineProvider.overrideWithValue(true),
              canEditOfflineProvider.overrideWithValue(true),
              currentUserProvider.overrideWith((_) async => _offlineUser()),
              permissionStateProvider.overrideWith(() => _FixedPermissionsNotifier(_fullPerms())),
              serverReachabilityProvider.overrideWith(
                () => _FixedReachabilityNotifier(ServerReachability.unreachable),
              ),
              outboxSyncActivityProvider.overrideWith(
                (_) => const Stream<OutboxSyncActivity>.empty(),
              ),
            ],
            child: const MaterialApp(home: PaymentDocumentsScreen()),
          ),
        );
        await tester.pumpAndSettle();

        // Оба платёжных документа отображены без ошибок!
        expect(find.text('Не удалось загрузить документы'), findsNothing);
        expect(find.text('Иванов Пётр Сергеевич'), findsOneWidget);
        expect(find.text('Петрова Анна Ивановна'), findsOneWidget);
        // Статистика тоже отрисована (1 должник)
        expect(find.text('Должников'), findsOneWidget);

        // Тапаем по документу Иванова → открывается CashierDetailScreen из fallback-кэша!
        await tester.tap(find.text('Иванов Пётр Сергеевич'));
        await tester.pumpAndSettle();

        expect(find.byType(CashierDetailScreen), findsOneWidget);
        expect(find.text('Отопление'), findsWidgets);

        // Вводим оплату 500 ₽ и отправляем офлайн (прокручиваем панель кассы до кнопки отправки)
        final submitFinder = find.byKey(const Key('cashier_sheet_submit_btn'));
        await tester.enterText(find.byKey(const Key('cashier_smart_amount_field')), '500');
        await tester.pump(const Duration(milliseconds: 350));
        await tester.ensureVisible(submitFinder);
        await tester.pumpAndSettle();
        await tester.tap(submitFinder);
        await tester.pumpAndSettle();

        // Операция попала в offline_outbox с userId = 42
        final queued = await tester.runAsync(
          () => outboxRepo.getUnsyncedForOrganization(5, userId: 42),
        );
        expect(queued!.length, 1);
        expect(queued.first.endpoint, '/payment-documents/501/pay-auto');
        expect(queued.first.amount, 500.0);
        expect(queued.first.organizationId, 5);
        final unscoped = await tester.runAsync(
          () => outboxRepo.getUnsyncedForOrganization(0, userId: 42),
        );
        expect(unscoped, isEmpty);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(Duration.zero);
      },
    );

    testWidgets(
      'AccountsListScreen (и по дому, и все ЛС) открывается офлайн, редактирует ЛС и ГИС-поля в pending_changes, и переоткрывает созданный офлайн ЛС без TypeError',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final adapter = FakeAdapter();
        var offline = false;
        final dio = _buildFullOfflineDio(
          adapter: adapter,
          store: store,
          isOffline: () => offline,
        );
        await tester.runAsync(
          () => _seedOnlineAndWarm(db: db, store: store, adapter: adapter, dio: dio),
        );

        // Полный офлайн!
        offline = true;
        adapter.on('GET', '/api/v1/accounts/', (_) => const FakeReply.offline());
        adapter.on('PUT', '/api/v1/accounts/101', (_) => const FakeReply.offline());
        adapter.on('POST', '/api/v1/accounts/', (_) => const FakeReply.offline());

        final syncRepo = SyncRepository(db);
        final offlineAccounts = OfflineAccounts(syncRepo, store);

        // 1. Создаём ЛС офлайн через OfflineAccounts.create и убеждаемся, что у него есть created_at
        final tempId = (await tester.runAsync(
          () => offlineAccounts.create(
            AccountCreate(
              locationId: 10,
              accountNumber: '00102700099',
              fio: 'Новый Офлайн Абонент',
            ),
            locationName: 'ул. Ленина, д. 27',
          ),
        ))!;
        final createdRec = await tester.runAsync(
          () => store.getRecord(OfflineCollections.account, '$tempId'),
        );
        expect(createdRec?['created_at'], isA<String>());
        expect(AccountResponse.fromJson(createdRec!).fio, 'Новый Офлайн Абонент');

        // 2. Открываем AccountsListScreen() БЕЗ locationId (все ЛС из настроек) офлайн!
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              databaseProvider.overrideWithValue(db),
              dioProvider.overrideWithValue(dio),
              offlineCacheStoreProvider.overrideWithValue(store),
              syncRepositoryProvider.overrideWithValue(syncRepo),
              offlineAccountsProvider.overrideWithValue(offlineAccounts),
              isOfflineProvider.overrideWithValue(true),
              canEditOfflineProvider.overrideWithValue(true),
              currentUserProvider.overrideWith((_) async => _offlineUser()),
              permissionStateProvider.overrideWith(() => _FixedPermissionsNotifier(_fullPerms())),
              serverReachabilityProvider.overrideWith(
                () => _FixedReachabilityNotifier(ServerReachability.unreachable),
              ),
              syncActivityProvider.overrideWith((_) => const Stream<SyncActivity>.empty()),
            ],
            child: const MaterialApp(home: AccountsListScreen()),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Ошибка загрузки'), findsNothing);
        expect(find.text('Иванов Пётр Сергеевич'), findsOneWidget);
        expect(find.text('Петрова Анна Ивановна'), findsOneWidget);
        expect(find.text('Новый Офлайн Абонент'), findsOneWidget);
        const source = 'Открытый реестр ГИС ЖКХ · 13.12.2026';
        expect(find.text(source), findsOneWidget);

        // 3. Нажимаем явную кнопку редактирования ЛС #101 → открывается AccountFormScreen
        await tester.tap(find.byKey(const Key('edit_account_101')));
        await tester.pumpAndSettle();

        expect(find.text('Лицевой счёт'), findsOneWidget);
        expect(find.text(source), findsOneWidget);
        // Меняем ФИО и сохраняем офлайн
        final fioField = find.widgetWithText(TextFormField, 'Иванов Пётр Сергеевич');
        await tester.enterText(fioField, 'Иванов Пётр Офлайнович');
        await tester.tap(find.text('Сохранить').first);
        await tester.pumpAndSettle();

        // Возвращаемся в список — новое ФИО сразу видно!
        expect(find.text('Иванов Пётр Офлайнович'), findsOneWidget);

        // В pending_changes есть create (tempId) и update (101)
        final pending = await tester.runAsync(() => syncRepo.getPendingChanges());
        expect(pending!.any((c) => c.entityType == 'account' && c.entityId == 101 && c.actionType == 'update'), isTrue);

        // 4. Редактирование ГИС-полей ЛС офлайн (AccountGisScreen)
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(Duration.zero);

        final acc101Map = await tester.runAsync<Map<String, dynamic>?>(
          () => store.getRecord(OfflineCollections.account, '101'),
        );
        final acc101 = AccountResponse.fromJson(acc101Map!);
        expect(acc101.gisPremiseGuid, '11111111-2222-4333-8444-555555555555');
        expect(acc101.toJson()['gis_registry_source'], 'public');
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              databaseProvider.overrideWithValue(db),
              dioProvider.overrideWithValue(dio),
              offlineCacheStoreProvider.overrideWithValue(store),
              syncRepositoryProvider.overrideWithValue(syncRepo),
              offlineAccountsProvider.overrideWithValue(offlineAccounts),
              isOfflineProvider.overrideWithValue(true),
              canEditOfflineProvider.overrideWithValue(true),
              currentUserProvider.overrideWith((_) async => _offlineUser()),
              permissionStateProvider.overrideWith(() => _FixedPermissionsNotifier(_fullPerms())),
            ],
            child: MaterialApp(home: AccountGisScreen(account: acc101)),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text(source), findsOneWidget);
        await tester.tap(find.text('Сохранить'));
        await tester.pumpAndSettle();

        final updated101 = await tester.runAsync(
          () => store.getRecord(OfflineCollections.account, '101'),
        );
        expect(updated101?[offlinePendingField], isTrue);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(Duration.zero);
      },
    );
  });
}
