import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/database/offline_identity.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/map_providers.dart';
import 'package:teploservice_flutter/providers/map_tile_provider.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/background_process_gate.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/boiler_house_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/location_service.dart';
import 'package:teploservice_flutter/services/offline_cache_service.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/offline_tile_warmer.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/services/server_reachability_service.dart';
import 'package:teploservice_flutter/services/sync_worker.dart';
import 'package:teploservice_flutter/utils/single_flight_cache.dart';
import 'package:teploservice_flutter/utils/ui_update_coalescer.dart';
import 'fake_adapter.dart';

class _MemStorage extends SecureStorageService {
  String? _access;
  String? _refresh;
  @override
  Future<String?> getAccessToken() async => _access;
  @override
  Future<String?> getRefreshToken() async => _refresh;
  @override
  Future<void> saveAccessToken(String token) async => _access = token;
  @override
  Future<void> saveRefreshToken(String token) async => _refresh = token;
}

class _StubDeviceIdService extends DeviceIdService {
  _StubDeviceIdService() : super(_MemStorage());
  @override
  Future<String> getDeviceId() async => 'test-device-1';
}

class _DelayedFakeAdapter extends FakeAdapter {
  Completer<void>? gate;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final g = gate;
    if (g != null && !g.isCompleted) {
      await g.future;
    }
    return super.fetch(options, null, cancelFuture);
  }
}

void main() {
  group('1. BackgroundProcessGate (BUG-11)', () {
    test('starts in login, increments generation monotonically, fires pause hooks synchronously', () {
      final gate = BackgroundProcessGate();
      expect(gate.mode, BackgroundProcessMode.login);
      expect(gate.isBackgroundWorkAllowed, isFalse);
      expect(gate.generation, 0);

      final fired = <String>[];
      gate.registerPauseHook('realtime', (m) => fired.add('realtime:${m.name}'));
      gate.registerPauseHook('broken', (_) => throw StateError('boom'));
      gate.registerPauseHook('cache', (m) => fired.add('cache:${m.name}'));

      // Переход в active открывает шлюз и НЕ вызывает pause-хуки.
      final gen1 = gate.transitionTo(BackgroundProcessMode.active, reason: 'login_ok');
      expect(gen1, 1);
      expect(gate.isBackgroundWorkAllowed, isTrue);
      expect(gate.isGenerationCurrent(gen1), isTrue);
      expect(fired, isEmpty);

      // Повторный переход в тот же режим идемпотентен.
      expect(gate.transitionTo(BackgroundProcessMode.active), gen1);
      expect(gate.generation, 1);

      // Обрыв сети синхронно гасит все хуки (несмотря на ошибку одного из них)
      // и инвалидирует старое поколение.
      final gen2 = gate.transitionTo(BackgroundProcessMode.offline, reason: 'net_lost');
      expect(gen2, 2);
      expect(gate.isBackgroundWorkAllowed, isFalse);
      expect(gate.isGenerationCurrent(gen1), isFalse);
      expect(gate.isGenerationCurrent(gen2), isFalse); // offline != active
      expect(fired, ['realtime:offline', 'cache:offline']);

      // Возврат в active выдаёт новое поколение — старое gen1 остаётся протухшим.
      final gen3 = gate.transitionTo(BackgroundProcessMode.active, reason: 'net_back');
      expect(gen3, 3);
      expect(gate.isGenerationCurrent(gen1), isFalse);
      expect(gate.isGenerationCurrent(gen3), isTrue);

      gate.dispose();
    });
  });

  group('2. ServerReachabilityNotifier anti-flap & interface transition', () {
    test('recentSuccessWindow (< 15s) suppresses false reconnecting on 1st failure; outside 15s holds reconnecting then drops on 2nd', () async {
      var now = DateTime(2026, 11, 28, 12, 0, 0);
      var pingResult = true;

      final container = ProviderContainer(
        overrides: [
          serverReachabilityProvider.overrideWith(
            () => ServerReachabilityNotifier(() async => pingResult, () => now),
          ),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(serverReachabilityProvider.notifier);

      // Успешный трафик переводит в reachable.
      notifier.recordSuccessFast();
      expect(container.read(serverReachabilityProvider), ServerReachability.reachable);

      // Через 2 сек (< 5s debounce) повторный успех — быстрый no-op.
      now = now.add(const Duration(seconds: 2));
      notifier.recordSuccessFast();
      expect(container.read(serverReachabilityProvider), ServerReachability.reachable);

      // Через 4 сек (< 15s recentSuccessWindow) первый провал ping при живом интерфейсе:
      // НЕ мигаем жёлтым баннером `reconnecting`, остаёмся `reachable` (паритет с iOS Pulse)!
      pingResult = false;
      now = now.add(const Duration(seconds: 4));
      final ok1 = await notifier.probeNow(force: true);
      expect(ok1, isFalse);
      expect(container.read(serverReachabilityProvider), ServerReachability.reachable);

      // Второй провал подряд достигает failureThreshold = 2 → confirmed unreachable.
      now = now.add(const Duration(seconds: 2));
      final ok2 = await notifier.probeNow(force: true);
      expect(ok2, isFalse);
      expect(container.read(serverReachabilityProvider), ServerReachability.unreachable);

      // Восстановились, прошло 20 сек (> 15s recentSuccessWindow):
      // теперь 1-й провал показывает `reconnecting`, 2-й → `unreachable`.
      pingResult = true;
      await notifier.probeNow(force: true);
      expect(container.read(serverReachabilityProvider), ServerReachability.reachable);

      pingResult = false;
      now = now.add(const Duration(seconds: 20));
      await notifier.probeNow(force: true);
      expect(container.read(serverReachabilityProvider), ServerReachability.reconnecting);

      now = now.add(const Duration(seconds: 2));
      await notifier.probeNow(force: true);
      expect(container.read(serverReachabilityProvider), ServerReachability.unreachable);
    });

    test('instant drop to unreachable when hasNetwork == false even right after success', () {
      var now = DateTime(2026, 11, 28, 12, 0, 0);
      final container = ProviderContainer(
        overrides: [
          serverReachabilityProvider.overrideWith(
            () => ServerReachabilityNotifier(() async => false, () => now),
          ),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(serverReachabilityProvider.notifier);
      notifier.handleConnectivityChanged([ConnectivityResult.wifi]);
      notifier.recordSuccessFast();
      expect(container.read(serverReachabilityProvider), ServerReachability.reachable);

      // Сеть пропала полностью — мгновенный drop без задержек и 2-step подтверждения.
      now = now.add(const Duration(seconds: 1));
      notifier.handleConnectivityChanged([ConnectivityResult.none]);
      expect(container.read(serverReachabilityProvider), ServerReachability.unreachable);
      expect(notifier.hasNetworkInterface, isFalse);
    });

    test('emits onHttpProbeSucceeded on live probe and onInterfaceTransition on WiFi <-> Cellular', () async {
      final container = ProviderContainer(
        overrides: [
          serverReachabilityProvider.overrideWith(
            () => ServerReachabilityNotifier(() async => true),
          ),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(serverReachabilityProvider.notifier);
      var probeEvents = 0;
      final transitions = <String>[];
      final sub1 = notifier.onHttpProbeSucceeded.listen((_) => probeEvents++);
      final sub2 = notifier.onInterfaceTransition.listen(transitions.add);
      addTearDown(() async {
        await sub1.cancel();
        await sub2.cancel();
      });

      final ok = await notifier.probeNow(force: true);
      await Future<void>.delayed(Duration.zero);
      expect(ok, isTrue);
      expect(probeEvents, 1);

      notifier.handleConnectivityChanged([ConnectivityResult.wifi]);
      notifier.handleConnectivityChanged([ConnectivityResult.mobile]);
      notifier.handleConnectivityChanged([ConnectivityResult.wifi]);
      await Future<void>.delayed(Duration.zero);
      expect(transitions, ['wifi->mobile', 'mobile->wifi']);
    });
  });

  group('3. RealtimeService nudgedReconnect, interface transition & gate pause', () {
    test('nudgedReconnect and handleNetworkInterfaceTransition respect BackgroundProcessGate', () async {
      final gate = BackgroundProcessGate(initialMode: BackgroundProcessMode.active);
      var reconnects = 0;
      final service = RealtimeService(
        _MemStorage(),
        _StubDeviceIdService(),
        isServerUnreachable: () => false,
        isBackgroundAllowed: () => gate.isBackgroundWorkAllowed,
        onNudgeReconnectOverride: () async {
          reconnects++;
        },
      );
      addTearDown(() {
        service.dispose();
        gate.dispose();
      });

      gate.registerPauseHook('rt', service.pauseForGate);

      // Активный шлюз: nudgedReconnect и смена интерфейса будят WS.
      await service.nudgedReconnect(reason: 'http_probe_ok');
      expect(reconnects, 1);

      await service.handleNetworkInterfaceTransition('wifi->mobile');
      expect(reconnects, 2);

      // Уходим в offline: хук паузит сервис, последующие nudgedReconnect/transition игнорируются.
      gate.transitionTo(BackgroundProcessMode.offline, reason: 'net_lost');
      await service.nudgedReconnect(reason: 'stale_probe');
      await service.handleNetworkInterfaceTransition('mobile->wifi');
      expect(reconnects, 2);
    });
  });

  group('4. SingleFlightCache + LocationService & BoilerHouseService', () {
    test('deduplicates in-flight calls, serves within TTL, invalidates on mutation, does not cache errors', () async {
      var now = DateTime(2026, 11, 28, 12, 0, 0);
      final cache = SingleFlightCache<String>(
        ttl: const Duration(seconds: 3),
        clock: () => now,
      );
      var calls = 0;
      final gate = Completer<String>();

      final f1 = cache.run(() {
        calls++;
        return gate.future;
      });
      final f2 = cache.run(() {
        calls++;
        return Future.value('should-not-run');
      });
      expect(calls, 1);

      gate.complete('v1');
      expect(await Future.wait([f1, f2]), ['v1', 'v1']);

      // В пределах TTL 3s — кэш.
      now = now.add(const Duration(seconds: 2));
      expect(
        await cache.run(() async {
          calls++;
          return 'v2';
        }),
        'v1',
      );
      expect(calls, 1);

      // После истечения TTL — новый запрос.
      now = now.add(const Duration(seconds: 2));
      expect(
        await cache.run(() async {
          calls++;
          return 'v2';
        }),
        'v2',
      );
      expect(calls, 2);

      // Инвалидация сбрасывает кэш сразу.
      cache.invalidate();
      expect(
        await cache.run(() async {
          calls++;
          return 'v3';
        }),
        'v3',
      );
      expect(calls, 3);

      // Ошибка не кэшируется.
      cache.invalidate();
      await expectLater(
        cache.run(() async {
          calls++;
          throw Exception('network fail');
        }),
        throwsException,
      );
      expect(
        await cache.run(() async {
          calls++;
          return 'recovered';
        }),
        'recovered',
      );
      expect(calls, 5);
    });

    test('LocationService & BoilerHouseService coalesce parallel GETs and invalidate on mutations', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = SyncRepository(db);
      final adapter = _DelayedFakeAdapter();
      final dio = fakeDio(adapter);

      var locGetCount = 0;
      var bhGetCount = 0;
      adapter.on('GET', '/api/v1/locations/', (_) {
        locGetCount++;
        return const FakeReply(200, [
          {
            'id': 1,
            'name': 'Дом 1',
            'latitude': 42.98,
            'longitude': 47.50,
            'created_at': '2026-01-01T00:00:00Z',
          },
        ]);
      });
      adapter.on('PUT', '/api/v1/locations/1', (_) {
        return const FakeReply(200, {
          'id': 1,
          'name': 'Дом 1 обновлён',
          'latitude': 42.98,
          'longitude': 47.50,
          'created_at': '2026-01-01T00:00:00Z',
        });
      });
      adapter.on('GET', '/api/v1/boiler-houses/', (_) {
        bhGetCount++;
        return const FakeReply(200, [
          {
            'id': 10,
            'address': 'Котельная 10',
            'latitude': 42.98,
            'longitude': 47.50,
            'created_at': '2026-01-01T00:00:00Z',
          },
        ]);
      });
      adapter.on('DELETE', '/api/v1/boiler-houses/10', (_) => const FakeReply(204, {}));

      final locService = LocationService(dio, repo);
      final bhService = BoilerHouseService(dio, repo);

      // 3 параллельных getAllSavedLocations → 1 HTTP-запрос.
      adapter.gate = Completer<void>();
      final locFutures = [
        locService.getAllSavedLocations(),
        locService.getAllSavedLocations(),
        locService.getAllSavedLocations(),
      ];
      adapter.gate!.complete();
      final locRes = await Future.wait(locFutures);
      expect(locGetCount, 1);
      expect(locRes.every((l) => l.length == 1), isTrue);

      // Повторный вызов в пределах 3s TTL → 0 новых HTTP-запросов.
      await locService.getAllSavedLocations();
      expect(locGetCount, 1);

      // Мутация инвалидирует кэш → следующий getAllSavedLocations идёт на сервер.
      await locService.updateSavedLocation(1, SavedLocationUpdate(name: 'Дом 1 обновлён'));
      await locService.getAllSavedLocations();
      expect(locGetCount, 2);

      // То же для BoilerHouseService.
      adapter.gate = Completer<void>();
      final bhFutures = [
        bhService.getAllBoilerHouses(),
        bhService.getAllBoilerHouses(),
        bhService.getAllBoilerHouses(),
      ];
      adapter.gate!.complete();
      await Future.wait(bhFutures);
      expect(bhGetCount, 1);

      await bhService.deleteBoilerHouse(10);
      await bhService.getAllBoilerHouses();
      expect(bhGetCount, 2);
    });
  });

  group('5. SyncWorker.sortByDependencyOrder', () {
    PendingChangeDb makeChange(int id, String entityType, String actionType, int sec) {
      return PendingChangeDb(
        id: id,
        actionType: actionType,
        createdAt: DateTime(2026, 11, 28, 12, 0, sec),
        entityId: id,
        entityType: entityType,
        syncStatus: 'pending',
      );
    }

    test('orders create/update parent-before-child and delete child-before-parent', () {
      final scrambled = [
        makeChange(1, 'incident_photo', 'create', 1),
        makeChange(2, 'incident_comment', 'create', 2),
        makeChange(3, 'incident', 'create', 3),
        makeChange(4, 'account', 'create', 4),
        makeChange(5, 'saved_location', 'create', 5),
        makeChange(6, 'boiler_house', 'create', 6),
        makeChange(7, 'management_company', 'create', 7),
        // Удаления в обратном порядке (родитель добавлен раньше ребёнка).
        makeChange(8, 'management_company', 'delete', 8),
        makeChange(9, 'saved_location', 'delete', 9),
        makeChange(10, 'incident_photo', 'delete', 10),
      ];

      final sorted = SyncWorker.sortByDependencyOrder(scrambled);
      expect(
        sorted.map((c) => '${c.actionType}:${c.entityType}').toList(),
        [
          'create:management_company',
          'create:boiler_house',
          'create:saved_location',
          'create:account',
          'create:incident',
          'create:incident_comment',
          'create:incident_photo',
          'delete:incident_photo',
          'delete:saved_location',
          'delete:management_company',
        ],
      );
    });
  });

  group('6. UIUpdateCoalescer', () {
    test('coalesces burst updates within window into 1 execution and supports flushNow/cancel', () async {
      final coalescer = UIUpdateCoalescer(window: const Duration(milliseconds: 60));
      addTearDown(coalescer.dispose);

      final ran = <int>[];
      for (var i = 1; i <= 5; i++) {
        final v = i;
        coalescer.schedule(() => ran.add(v));
      }
      expect(ran, isEmpty);
      expect(coalescer.hasPending, isTrue);

      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(ran, [5]);
      expect(coalescer.hasPending, isFalse);

      // flushNow выполняет немедленно (офлайн-режим / первый кадр).
      coalescer.schedule(() => ran.add(42));
      coalescer.flushNow();
      expect(ran, [5, 42]);

      // cancel отменяет отложенный вызов.
      coalescer.schedule(() => ran.add(99));
      coalescer.cancel();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(ran, [5, 42]);
    });

    test('MapData rebuild (ref.invalidate) recreates UIUpdateCoalescer and clears isLoading', () async {
      SharedPreferences.setMockInitialValues({});
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final adapter = FakeAdapter();
      adapter.on('GET', '/api/v1/boiler-houses/', (_) => const FakeReply(200, [
            {
              'id': 1,
              'address': 'Котельная Центральная',
              'latitude': 42.98,
              'longitude': 47.50,
              'created_at': '2026-01-01T00:00:00Z',
            },
          ]));
      adapter.on('GET', '/api/v1/locations/', (_) => const FakeReply(200, [
            {
              'id': 10,
              'name': 'ул. Ленина, 1',
              'boiler_house_id': 1,
              'latitude': 42.981,
              'longitude': 47.501,
              'created_at': '2026-01-01T00:00:00Z',
            },
          ]));
      adapter.on('GET', '/api/v1/heating-network/full', (_) =>
          const FakeReply(200, {'nodes': [], 'segments': []}));
      adapter.on('GET', '/api/v1/incidents/', (_) => const FakeReply(200, []));

      final container = ProviderContainer(
        overrides: [
          offlineIdentityProvider.overrideWithBuild(
            (_, _) => (org: 1, user: 5, suffix: '_test', folder: 'test'),
          ),
          databaseProvider.overrideWithValue(db),
          dioProvider.overrideWithValue(fakeDio(adapter)),
          isOfflineProvider.overrideWithValue(false),
        ],
      );
      addTearDown(container.dispose);

      // 1-я сборка MapData (как при старте приложения):
      // SyncRepository.watchAllBoilerHouses дебаунсит повторную эмиссию на 500ms (+ 200ms coalescer).
      final sub = container.listen(mapDataProvider, (_, _) {});
      addTearDown(sub.close);
      await Future<void>.delayed(const Duration(milliseconds: 850));
      expect(container.read(mapDataProvider).isLoading, isFalse);
      expect(container.read(mapDataProvider).boilerHouses.length, 1);

      // Имитируем ref.invalidate(mapDataProvider) как при логине/смене организации:
      // раньше финальный UIUpdateCoalescer оставался disposed и карта зависала на isLoading=true.
      container.invalidate(mapDataProvider);
      await Future<void>.delayed(const Duration(milliseconds: 850));
      final afterRebuild = container.read(mapDataProvider);
      expect(afterRebuild.isLoading, isFalse);
      expect(afterRebuild.boilerHouses.map((b) => b.address), ['Котельная Центральная']);
      expect(afterRebuild.locations.map((l) => l.name), ['ул. Ленина, 1']);
    });
  });

  group('7. OfflineTileWarmer & OfflineCacheService abort on offline / gate pause', () {
    test('OfflineTileWarmer aborts mid-batch as soon as BackgroundProcessGate enters offline', () async {
      SharedPreferences.setMockInitialValues({});
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);

      // Добавим котельную и 10 привязанных домов на разных координатах, чтобы сформировалось много тайлов.
      await db.into(db.boilerHouses).insert(
            BoilerHousesCompanion.insert(
              backendId: const Value(1),
              latitude: const Value(42.90),
              longitude: const Value(47.45),
            ),
          );
      for (var i = 0; i < 10; i++) {
        await db.into(db.savedLocations).insert(
              SavedLocationsCompanion.insert(
                backendId: Value(i + 1),
                boilerHouseId: const Value(1),
                name: Value('Дом $i'),
                latitude: Value(42.90 + i * 0.02),
                longitude: Value(47.45 + i * 0.02),
              ),
            );
      }

      final gate = BackgroundProcessGate(initialMode: BackgroundProcessMode.active);
      addTearDown(gate.dispose);

      var fetched = 0;
      final warmer = OfflineTileWarmer(
        db: () => db,
        tileConfig: () => const MapTileConfig(
          urlTemplate: 'https://tiles.test/{z}/{x}/{y}.png',
        ),
        isOffline: () => false,
        isBackgroundAllowed: () => gate.isBackgroundWorkAllowed,
        prefetchTileOverride: (_) async {
          fetched++;
          if (fetched == 5) {
            // Имитируем обрыв сети прямо посреди прогрева тайлов.
            gate.transitionTo(BackgroundProcessMode.offline, reason: 'mid_warm_drop');
          }
          await Future<void>.delayed(const Duration(milliseconds: 2));
          return true;
        },
      );
      gate.registerPauseHook('tiles', (_) => warmer.cancel());
      addTearDown(() => warmer.progress.dispose());

      await warmer.warmAroundObjects(force: true);

      // Вместо сотен тайлов остановились сразу после срабатывания шлюза (до 4 параллельных воркеров).
      expect(fetched, greaterThanOrEqualTo(5));
      expect(fetched, lessThan(20));
      expect(warmer.isRunning, isFalse);
    });

    test('OfflineCacheService skips warmCache immediately when BackgroundProcessGate is offline', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final store = OfflineCacheStore(db);
      final repo = SyncRepository(db);
      final adapter = FakeAdapter();
      final dio = fakeDio(adapter);
      final gate = BackgroundProcessGate(initialMode: BackgroundProcessMode.offline);
      addTearDown(gate.dispose);

      final service = OfflineCacheService(
        dio: dio,
        store: store,
        repository: repo,
        hasPermission: (_) => true,
        permissionsLoaded: () => true,
        isBackgroundAllowed: () => gate.isBackgroundWorkAllowed,
        refreshProfile: () async {},
      );
      addTearDown(service.dispose);

      await service.warmCache(force: true);
      expect(adapter.calls, isEmpty);
      expect(service.progress.value.running, isFalse);
    });
  });
}
