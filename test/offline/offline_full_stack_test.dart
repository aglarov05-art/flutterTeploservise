import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/api_models.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/models/user_role.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/repositories/offline_accounts.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/offline_auth_vault_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/offline_cache_service.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/retry_interceptor.dart';
import 'package:teploservice_flutter/services/server_reachability_service.dart';
import 'fake_adapter.dart';

APIUserResponse _makeUser({
  int id = 7,
  String username = 'cashier1',
  UserRole role = UserRole.dispatcher,
  bool canEditOffline = true,
  bool isActive = true,
  bool? isBlocked,
}) {
  return APIUserResponse(
    id: id,
    username: username,
    email: '$username@test.ru',
    role: role,
    createdAt: '2026-01-01T00:00:00',
    canEditOffline: canEditOffline,
    isActive: isActive,
    isBlocked: isBlocked,
  );
}

void main() {
  late AppDatabase db;
  late OfflineCacheStore store;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase.forTesting(NativeDatabase.memory());
    store = OfflineCacheStore(db);
  });

  tearDown(() => db.close());

  group('Full interceptor chain (Retry + Reachability + OfflineCache)', () {
    test(
      'после исчерпания ретраев GET отдаёт кэш и переводит Reachability в unreachable',
      () async {
        var pingResult = false;
        final container = ProviderContainer(
          overrides: [
            serverReachabilityProvider.overrideWith(
              () => ServerReachabilityNotifier(
                () async => pingResult,
                null,
                const Duration(milliseconds: 10),
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        final reachability = container.read(serverReachabilityProvider.notifier);
        final adapter = FakeAdapter();
        final dio = fakeDio(adapter);

        dio.interceptors.add(
          RetryInterceptor(
            dio: dio,
            maxRetries: 2,
            baseDelays: const [Duration.zero, Duration.zero],
            maxJitterMs: 0,
            delayFn: (_) async {},
            onRetrying: (_) => reachability.reportReconnecting(),
            onRecovered: reachability.reportSuccess,
          ),
        );
        dio.interceptors.add(ReachabilityInterceptor(reachability));
        dio.interceptors.add(
          OfflineCacheInterceptor(
            () => store,
            () =>
                container.read(serverReachabilityProvider) ==
                ServerReachability.unreachable,
          ),
        );

        // 1. Онлайн-запрос кэширует данные
        adapter.on(
          'GET',
          '/api/v1/payment-documents/',
          (_) => const FakeReply(200, {
            'items': [
              {
                'id': 10,
                'account_id': 1,
                'fio': 'Иванов Иван',
                'total_debt_end': 1200.5,
                'total_charged': 2000.0,
                'total_paid': 799.5,
                'period_date': '2026-10-01',
              },
            ],
            'total': 1,
          }),
        );
        final onlineResp = await dio.get('/payment-documents/');
        expect(onlineResp.extra[offlineCacheExtraKey], isNot(true));
        await Future<void>.delayed(const Duration(milliseconds: 50));

        // 2. Интернет пропадает — RetryInterceptor отрабатывает ретраи и снимает
        //    offlineSkipFallbackExtraKey с финальной ошибки.
        adapter.on('GET', '/api/v1/payment-documents/', (_) => const FakeReply.offline());
        final offlineResp = await dio.get('/payment-documents/');

        expect(offlineResp.extra[offlineCacheExtraKey], isTrue);
        expect((offlineResp.data as Map)['total'], 1);
        expect(((offlineResp.data as Map)['items'] as List).single['fio'], 'Иванов Иван');

        // ReachabilityInterceptor тоже получил финальную ошибку и после 2-шаговой
        // проверки /health/ping перевёл статус в unreachable.
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(
          container.read(serverReachabilityProvider),
          ServerReachability.unreachable,
        );
      },
    );

    test(
      'анти-флап: [wifi, none] онлайн, 1-й ретрай тихий, reportFailure с живым ping не мигает баннером, 2 сбоя ping переводят в unreachable',
      () async {
        // 1. noNetworkInterfaceProvider: [wifi, none] НЕ должен считаться офлайном
        final multiAdapter = ProviderContainer(
          overrides: [
            connectivityProvider.overrideWithValue(
              const AsyncData([ConnectivityResult.wifi, ConnectivityResult.none]),
            ),
          ],
        );
        addTearDown(multiAdapter.dispose);
        expect(multiAdapter.read(noNetworkInterfaceProvider), isFalse);

        final noAdapter = ProviderContainer(
          overrides: [
            connectivityProvider.overrideWithValue(
              const AsyncData([ConnectivityResult.none]),
            ),
          ],
        );
        addTearDown(noAdapter.dispose);
        expect(noAdapter.read(noNetworkInterfaceProvider), isTrue);

        // 2. reportFailure() при живом /health/ping НЕ мигает reconnecting
        var now = DateTime(2026, 11, 28, 12, 0, 0);
        var pingOK = true;
        final observedStates = <ServerReachability>[];
        final reachContainer = ProviderContainer(
          overrides: [
            serverReachabilityProvider.overrideWith(
              () => ServerReachabilityNotifier(
                () async => pingOK,
                () => now,
                const Duration(milliseconds: 15),
              ),
            ),
          ],
        );
        addTearDown(reachContainer.dispose);
        reachContainer.listen<ServerReachability>(
          serverReachabilityProvider,
          (_, next) => observedStates.add(next),
        );

        final notifier = reachContainer.read(serverReachabilityProvider.notifier);
        notifier.reportSuccess();
        expect(reachContainer.read(serverReachabilityProvider), ServerReachability.reachable);

        // Внутри 4s recentTrafficGraceWindow reportReconnecting игнорируется
        now = now.add(const Duration(seconds: 2));
        notifier.reportReconnecting();
        expect(reachContainer.read(serverReachabilityProvider), ServerReachability.reachable);

        // reportFailure() при живом /health/ping вообще не переводит в reconnecting
        notifier.reportFailure();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(observedStates.contains(ServerReachability.reconnecting), isFalse);
        expect(reachContainer.read(serverReachabilityProvider), ServerReachability.reachable);

        // 3. Вне recentSuccessWindow: 1-й провал ping -> reconnecting, 2-й -> unreachable
        now = now.add(const Duration(seconds: 30));
        pingOK = false;
        await notifier.probeNow(force: false);
        expect(reachContainer.read(serverReachabilityProvider), ServerReachability.reconnecting);
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(reachContainer.read(serverReachabilityProvider), ServerReachability.unreachable);
      },
    );
  });

  group('OfflineAuthVaultService', () {
    late Map<String, String> mem;
    late OfflineAuthVaultService vault;

    setUp(() {
      mem = {};
      vault = OfflineAuthVaultService(
        read: (k) async => mem[k],
        write: (k, v) async => mem[k] = v,
        delete: (k) async => mem.remove(k),
      );
    });

    test('разрешает офлайн-вход с верным паролем и canEditOffline, не хранит пароль в открытом виде', () async {
      const serverUrl = 'https://standart.teploservis05.ru/api/v1/';
      await vault.saveOnlineLogin(
        serverBaseUrl: serverUrl,
        username: 'Cashier1',
        password: 'SuperSecretPassword!42',
        accessToken: 'acc-1',
        refreshToken: 'ref-1',
        organizationId: 5,
        organizationName: 'ООО Теплосервис',
      );

      // Пароль нигде не лежит в открытом виде
      expect(mem.values.join('\n'), isNot(contains('SuperSecretPassword!42')));

      final profile = _makeUser(username: 'Cashier1', canEditOffline: true);
      await vault.updateUserProfile(serverBaseUrl: serverUrl, user: profile);
      await vault.updatePermissions(
        const PermissionSnapshot(
          permissions: {PermissionKey.accountRead: true},
          version: 3,
          isLoaded: true,
        ),
      );

      // Неверный пароль
      final wrong = await vault.verifyOfflineLogin(
        serverBaseUrl: 'https://standart.teploservis05.ru/api/v1',
        username: 'cashier1',
        password: 'wrong-password',
      );
      expect(wrong.status, OfflineLoginStatus.invalidCredentials);

      // Верный пароль
      final ok = await vault.verifyOfflineLogin(
        serverBaseUrl: 'https://standart.teploservis05.ru/api/v1',
        username: 'cashier1',
        password: 'SuperSecretPassword!42',
      );
      expect(ok.status, OfflineLoginStatus.success);
      expect(ok.entry?.organizationId, 5);
      expect(ok.entry?.accessToken, 'acc-1');
      expect(ok.user?.canEditOffline, isTrue);
      expect(ok.permissions?.hasPermission(PermissionKey.accountRead), isTrue);
    });

    test('повторно созданный логин не наследует профиль, токены и права', () async {
      const url = 'https://server.example.com';
      String token(int id) =>
          'header.${base64Url.encode(utf8.encode(jsonEncode({'sub': '$id'})))}.sig';
      Future<void> login(int id) => vault.saveOnlineLogin(
        serverBaseUrl: url, username: 'cashier1', password: 'SamePassword1!',
        accessToken: token(id), refreshToken: 'refresh$id', organizationId: 5,
      );
      Future<OfflineLoginResult> offline() => vault.verifyOfflineLogin(
        serverBaseUrl: url, username: 'cashier1', password: 'SamePassword1!',
      );
      await login(7);
      await vault.updateUserProfile(serverBaseUrl: url, user: _makeUser(role: UserRole.admin));
      await vault.updatePermissions(const PermissionSnapshot(
        permissions: {PermissionKey.accountRead: true}, isLoaded: true, isAdmin: true,
      ));
      expect((await offline()).user?.id, 7);
      await login(8);
      await vault.updateTokens(accessToken: token(7), refreshToken: 'refresh7');
      await vault.updateUserProfile(serverBaseUrl: url, user: _makeUser(role: UserRole.admin));
      expect((await offline()).status, OfflineLoginStatus.noCachedProfile);
      await vault.updateUserProfile(serverBaseUrl: url, user: _makeUser(id: 8));
      final result = await offline();
      expect(result.user?.id, 8);
      expect(result.permissions, isNull);
      expect(result.entry?.refreshToken, 'refresh8');
    });

    test('разрешает автономное чтение без права записи, запрещает вход неактивным', () async {
      const serverUrl = 'https://standart.teploservis05.ru/api/v1';
      await vault.saveOnlineLogin(
        serverBaseUrl: serverUrl,
        username: 'user2',
        password: 'pwd',
        accessToken: 'tok',
      );
      await vault.updateUserProfile(
        serverBaseUrl: serverUrl,
        user: _makeUser(username: 'user2', canEditOffline: false),
      );
      final readOnly = await vault.verifyOfflineLogin(
        serverBaseUrl: serverUrl,
        username: 'user2',
        password: 'pwd',
      );
      expect(readOnly.status, OfflineLoginStatus.success);
      expect(readOnly.user?.canEditOffline, isFalse);
      await vault.updateUserProfile(
        serverBaseUrl: serverUrl,
        user: _makeUser(username: 'user2', isActive: false),
      );
      final denied = await vault.verifyOfflineLogin(
        serverBaseUrl: serverUrl, username: 'user2', password: 'pwd',
      );
      expect(denied.status, OfflineLoginStatus.offlineNotPermitted);

      // Админу можно, пока не заблокирован
      await vault.updateUserProfile(
        serverBaseUrl: serverUrl,
        user: _makeUser(username: 'user2', role: UserRole.admin, canEditOffline: false),
      );
      final adminOk = await vault.verifyOfflineLogin(
        serverBaseUrl: serverUrl,
        username: 'user2',
        password: 'pwd',
      );
      expect(adminOk.status, OfflineLoginStatus.success);

      // После force_logout (removeActiveEntry) вход невозможен
      await vault.removeActiveEntry();
      final removed = await vault.verifyOfflineLogin(
        serverBaseUrl: serverUrl,
        username: 'user2',
        password: 'pwd',
      );
      expect(removed.status, OfflineLoginStatus.noCachedProfile);
    });
  });

  group('OfflineCacheService warming & reconciliation', () {
    test('не помечает кэш прогретым, пока права не загружены', () async {
      final adapter = FakeAdapter();
      final dio = fakeDio(adapter);
      final repo = SyncRepository(db);
      final svc = OfflineCacheService(
        dio: dio,
        store: store,
        repository: repo,
        hasPermission: (_) => false,
        permissionsLoaded: () => false,
        refreshProfile: () async {},
      );
      addTearDown(svc.dispose);

      await svc.warmCache();
      expect(await store.warmedAt(OfflineCacheService.allKey), isNull);
      expect(adapter.calls, isEmpty);
    });

    test('force: true перезаписывает устаревшие данные правками другого пользователя, сохраняя локально грязные', () async {
      final adapter = FakeAdapter();
      final dio = fakeDio(adapter);
      final repo = SyncRepository(db);

      // Локально редактируем счёт 1 (он в PendingChanges — его нельзя затирать!)
      await store.putRecords(OfflineCollections.account, [
        const OfflineRecord('1', {'id': 1, 'location_id': 10, 'fio': 'Старый 1'}, parentId: 10),
        const OfflineRecord('2', {'id': 2, 'location_id': 10, 'fio': 'Старый 2'}, parentId: 10),
      ]);
      final offlineAcc = OfflineAccounts(repo, store);
      await offlineAcc.update(1, AccountUpdate(fio: 'Моя офлайн правка'));

      // На сервере другой пользователь изменил счёт 2 и ПД 100
      adapter.on('GET', '/api/v1/accounts/', (_) => const FakeReply(200, [
            {'id': 1, 'location_id': 10, 'fio': 'Сервер 1'},
            {'id': 2, 'location_id': 10, 'fio': 'Чужая правка 2'},
          ]));
      adapter.on('GET', '/api/v1/payment-documents/', (_) => const FakeReply(200, {
            'items': [
              {
                'id': 100,
                'account_id': 2,
                'location_id': 10,
                'fio': 'Чужая правка 2',
                'total_debt_end': 500.0,
                'total_charged': 1000.0,
                'total_paid': 500.0,
                'period_date': '2026-11-01',
              },
            ],
            'total': 1,
          }));
      adapter.on('GET', '/api/v1/payment-documents/periods', (_) => const FakeReply(200, ['2026-11-01']));
      adapter.on('GET', '/api/v1/payment-documents/locations', (_) => const FakeReply(200, []));
      adapter.on('GET', '/api/v1/org-requisites/default', (_) => const FakeReply(200, {'org_name': 'ТС'}));
      adapter.on('GET', '/api/v1/org-requisites/', (_) => const FakeReply(200, []));
      adapter.on('GET', '/api/v1/tariffs/', (_) => const FakeReply(200, []));
      adapter.on('GET', '/api/v1/extra-services/', (_) => const FakeReply(200, []));
      adapter.on('GET', '/api/v1/payment-documents/reports/cashier-shift', (_) => const FakeReply(200, {}));
      adapter.on('GET', '/api/v1/payment-documents/reports/payments-register', (_) => const FakeReply(200, []));
      adapter.on('GET', '/api/v1/management-companies/', (_) => const FakeReply(200, []));
      adapter.on('GET', '/api/v1/users/', (_) => const FakeReply(200, []));

      final svc = OfflineCacheService(
        dio: dio,
        store: store,
        repository: repo,
        hasPermission: (_) => true,
        permissionsLoaded: () => true,
        refreshProfile: () async {},
      );
      addTearDown(svc.dispose);

      await svc.warmCache(force: true);

      expect(await store.warmedAt(OfflineCacheService.allKey), isNotNull);
      expect((await store.getRecord(OfflineCollections.account, '1'))?['fio'], 'Моя офлайн правка');
      expect((await store.getRecord(OfflineCollections.account, '2'))?['fio'], 'Чужая правка 2');
      expect((await store.getRecord(OfflineCollections.paymentDocument, '100'))?['total_debt_end'], 500.0);
    });
  });

  group('OfflineResolver extended endpoints', () {
    test('собирает /payment-documents/statistics, /periods, /locations и /locations, /boiler-houses из Drift', () async {
      await db.into(db.boilerHouses).insert(
            BoilerHousesCompanion.insert(
              backendId: const Value(5),
              name: const Value('Котельная №1'),
              latitude: const Value(42.9),
              longitude: const Value(47.5),
            ),
          );
      await db.into(db.savedLocations).insert(
            SavedLocationsCompanion.insert(
              backendId: const Value(10),
              name: const Value('ул. Ленина, д. 1'),
              boilerHouseId: const Value(5),
              latitude: const Value(42.91),
              longitude: const Value(47.51),
            ),
          );
      await store.putRecords(OfflineCollections.account, const [
        OfflineRecord('1', {'id': 1, 'location_id': 10, 'location_name': 'ул. Ленина, д. 1'}, parentId: 10),
        OfflineRecord('2', {'id': 2, 'location_id': 10, 'location_name': 'ул. Ленина, д. 1'}, parentId: 10),
      ]);
      await store.putRecords(OfflineCollections.paymentDocument, const [
        OfflineRecord(
          '101',
          {
            'id': 101,
            'account_id': 1,
            'period_date': '2026-11-01',
            'total_debt_end': 1000.0,
            'total_charged': 1500.0,
            'total_paid': 500.0,
          },
          parentId: 1,
        ),
        OfflineRecord(
          '102',
          {
            'id': 102,
            'account_id': 2,
            'period_date': '2026-10-01',
            'total_debt_end': -100.0,
            'total_charged': 800.0,
            'total_paid': 900.0,
          },
          parentId: 2,
        ),
      ]);

      final stats = await OfflineResolver.resolve(store, '/payment-documents/statistics', {}) as Map;
      expect(stats['debtors_count'], 1);
      expect(stats['overpaid_count'], 1);
      expect(stats['total_debt'], 900.0);
      expect(stats['total_charged'], 2300.0);
      expect(stats['total_paid'], 1400.0);

      final periods = await OfflineResolver.resolve(store, '/payment-documents/periods', {}) as List;
      expect(periods, ['2026-11-01', '2026-10-01']);

      final pdLocs = await OfflineResolver.resolve(store, '/payment-documents/locations', {}) as List;
      expect(pdLocs.single['id'], 10);
      expect(pdLocs.single['name'], 'ул. Ленина, д. 1');
      expect(pdLocs.single['docs_count'], 2);

      final locs = await OfflineResolver.resolve(store, '/locations', {'assigned_only': 'true'}) as List;
      expect(locs.single['id'], 10);
      expect(locs.single['name'], 'ул. Ленина, д. 1');

      final bhs = await OfflineResolver.resolve(store, '/boiler-houses', {}) as List;
      expect(bhs.single['id'], 5);
      expect(bhs.single['address'], 'Котельная №1');

      // Count-эндпоинты для карточек домов и сводок без сети
      expect(await OfflineResolver.resolve(store, '/accounts/count', {'location_id': '10'}), 2);
      expect(await OfflineResolver.resolve(store, '/locations/count', {}), 1);
      expect(await OfflineResolver.resolve(store, '/boiler-houses/count', {}), 1);
      await store.putRecords(OfflineCollections.managementCompany, const [
        OfflineRecord('1', {'id': 1, 'name': 'УК Тест'}),
      ]);
      expect(await OfflineResolver.resolve(store, '/management-companies/count', {}), 1);

      // Фильтр по периоду: последний кэшированный месяц работает, исторический -> null (для HTTP-кэша)
      final novDocs = await OfflineResolver.resolve(
        store,
        '/payment-documents',
        {'period_date': '2026-11-01'},
      ) as Map;
      expect(novDocs['total'], 1);
      expect((novDocs['items'] as List).single['id'], 101);
      final novStats = await OfflineResolver.resolve(
        store,
        '/payment-documents/statistics',
        {'period_date': '2026-11-01'},
      ) as Map;
      expect(novStats['total_debt'], 1000.0);
      expect(
        await OfflineResolver.resolve(
          store,
          '/payment-documents',
          {'period_date': '2025-01-01'},
        ),
        isNull,
      );
    });
  });
}
