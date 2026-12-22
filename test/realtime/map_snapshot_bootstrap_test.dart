import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/database/offline_identity.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/map_providers.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/boiler_house_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/heating_network_service.dart';
import 'package:teploservice_flutter/services/incident_service.dart';
import 'package:teploservice_flutter/services/location_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';

class _Device extends Fake implements DeviceIdService {}

class _OnceRejected extends SyncRepository {
  _OnceRejected(super.db);
  int commits = 0;

  @override
  Future<bool> applySnapshotIfCurrent(
    String scope,
    int version,
    Future<void> Function() apply,
  ) async {
    if (++commits == 1) return false;
    return super.applySnapshotIfCurrent(scope, version, apply);
  }
}

Map<String, dynamic> _record(int id) => {
  'id': id,
  'name': 'Дом $id',
  'address': 'Котельная $id',
  'boiler_house_id': 9,
  'title': 'Инцидент $id',
  'local_uuid': 'node-$id',
  'latitude': 42.9,
  'longitude': 47.5,
  'created_at': '2026-01-01T00:00:00Z',
};

void main() {
  late AppDatabase db;
  late SyncRepository repo;
  late Dio dio;
  late int calls;
  late FutureOr<Object> Function(RequestOptions request, int call) reply;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = SyncRepository(db);
    calls = 0;
    dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) async {
            final data = await reply(request, ++calls);
            handler.resolve(
              Response<dynamic>(requestOptions: request, data: data),
            );
          },
        ),
      );
  });

  tearDown(() async {
    dio.close();
    await db.close();
  });

  test('Начальная синхронизация не использует короткий таймаут кеша', () async {
    const timeout = Duration(seconds: 30);
    dio.options.receiveTimeout = timeout;
    dio.interceptors.insert(
      0,
      OfflineCacheInterceptor(
        () => throw StateError('Unexpected cache access'),
        () => false,
        isUncertain: () => false,
      ),
    );
    final requests = <RequestOptions>[];
    reply = (request, _) {
      requests.add(request);
      return [_record(1)];
    };
    await LocationService(dio, repo).getAllSavedLocations();
    await IncidentService(dio, repo, _Device()).getAllIncidents();
    expect(requests.map((r) => r.path), ['/locations/', '/incidents/']);
    expect(requests.map((r) => r.receiveTimeout), everyElement(timeout));
    expect(
      requests.map((r) => r.extra[offlineNoStoreExtraKey]),
      everyElement(true),
    );
  });

  test(
    'Сорок инвалидаций во время GET не порождают повторов после актуального ответа',
    () async {
      final service = IncidentService(dio, repo, _Device());
      final first = Completer<void>();
      final release = Completer<void>();
      reply = (_, call) async {
        if (call == 1) {
          first.complete();
          await release.future;
        }
        return [_record(call)];
      };
      final oldReaders = Future.wait(
        List.generate(24, (_) => service.getAllIncidents()),
      );
      await first.future;
      for (var i = 0; i < 40; i++) {
        repo.invalidateSnapshot('incident');
      }
      expect((await service.getAllIncidents()).single.id, 2);
      release.complete();
      expect((await oldReaders).map((rows) => rows.single.id), everyElement(2));
      expect(calls, 2);
      expect((await service.getAllIncidents()).single.id, 3);
    },
  );

  test(
    'Пустой снимок установлен только до явного сброса данной коллекции',
    () async {
      final service = LocationService(dio, repo);
      reply = (_, call) => [if (call > 1) _record(call)];
      expect(await service.getAllSavedLocations(), isEmpty);
      expect(repo.hasInstalledSnapshot('saved_location'), isTrue);
      await repo.clearSavedLocations();
      expect(repo.hasInstalledSnapshot('saved_location'), isFalse);
      expect((await service.getAllSavedLocations()).single.id, 2);
      expect(calls, 2);
    },
  );

  test(
    'Параллельные читатели истории делят GET, новый запрос после удаления читает свежие данные',
    () async {
      final service = IncidentService(dio, repo, _Device());
      final first = Completer<void>();
      final release = Completer<void>();
      reply = (request, call) async {
        if (call == 1) {
          first.complete();
          await release.future;
          return [_record(1)];
        }
        return request.method == 'DELETE' ? {} : [];
      };
      final initial = Future.wait([
        service.getAllIncidents(),
        service.getAllIncidents(),
      ]);
      await first.future;
      await service.deleteIncident(1);
      release.complete();
      expect(await initial, everyElement(isEmpty));
      expect(calls, 3);
      expect(await db.select(db.incidents).get(), isEmpty);
      await service.getAllIncidents();
      expect(calls, 4);
    },
  );

  test(
    'Отброшенная в транзакции первая страница не становится результатом или кэшем',
    () async {
      final rejected = _OnceRejected(db);
      final service = LocationService(dio, rejected);
      reply = (_, call) => [_record(call)];
      final lists = await Future.wait([
        service.getAllSavedLocations(),
        service.getAllSavedLocations(),
        service.getAllSavedLocations(),
      ]);
      expect(lists.map((list) => list.single.id), everyElement(2));
      expect((await service.getAllSavedLocations()).single.id, 2);
      expect(calls, 2);
      expect(rejected.commits, 2);
      expect(rejected.hasInstalledSnapshot('saved_location'), isTrue);
      expect((await db.select(db.savedLocations).getSingle()).backendId, 2);
    },
  );

  test('Изменение между страницами домов повторяет загрузку с нуля', () async {
    final service = LocationService(dio, repo);
    final offsets = <int>[];
    reply = (request, call) {
      offsets.add(request.queryParameters['skip'] as int);
      if (call == 1) return List.generate(500, (i) => _record(i + 1));
      if (call == 2) repo.invalidateSnapshot('saved_location');
      return [_record(500 + call)];
    };
    final rows = await service.getAllSavedLocations();
    expect(rows.single.id, 503);
    expect(offsets, [0, 500, 0]);
    expect((await repo.watchAllLocations().first).single.id, 503);
  });

  test(
    'Старый GET домов присоединяется к принудительному обновлению',
    () async {
      final service = LocationService(dio, repo);
      final first = Completer<void>();
      final release = Completer<void>();
      reply = (_, call) async {
        if (call == 1) {
          first.complete();
          await release.future;
        }
        return [_record(call)];
      };
      final old = service.getAllSavedLocations();
      await first.future;
      final fresh = await service.getAllSavedLocations(forceRefresh: true);
      release.complete();
      expect(fresh.single.id, 2);
      expect((await old).single.id, 2);
      expect(calls, 2);
      expect((await db.select(db.savedLocations).getSingle()).backendId, 2);
    },
  );

  test(
    'При непрерывных изменениях ошибка явная, следующий вызов загружает заново',
    () async {
      final service = BoilerHouseService(dio, repo);
      reply = (_, call) {
        if (call <= 3) repo.invalidateSnapshot('boiler_house');
        return [_record(call)];
      };
      await expectLater(
        service.getAllBoilerHouses(),
        throwsA(isA<SnapshotSuperseded>()),
      );
      expect(calls, 3);
      expect(repo.hasInstalledSnapshot('boiler_house'), isFalse);
      expect(await db.select(db.boilerHouses).get(), isEmpty);
      expect((await service.getAllBoilerHouses()).single.id, 4);
      expect(calls, 4);
      expect(repo.hasInstalledSnapshot('boiler_house'), isTrue);
      expect((await db.select(db.boilerHouses).getSingle()).backendId, 4);
    },
  );

  test(
    'Изменение инцидента во время старта не теряет остальные строки',
    () async {
      final service = IncidentService(dio, repo, _Device());
      reply = (_, call) {
        if (call == 1) repo.invalidateSnapshot('incident');
        return [_record(call), _record(42)];
      };
      final data = await service.getAllIncidents();
      expect(data.map((e) => e.id), [2, 42]);
      expect(calls, 2);
      expect(repo.hasInstalledSnapshot('incident'), isTrue);
      final stored = await db.select(db.incidents).get();
      expect(stored.map((row) => row.backendId), unorderedEquals([2, 42]));
    },
  );

  test(
    'Граф отдельной котельной не подменяет полную сеть, версия сбрасывает TTL',
    () async {
      final service = HeatingNetworkService(dio, repo);
      reply = (_, call) {
        if (call == 2) repo.invalidateSnapshot('heating_network');
        return {
          'nodes': [_record(call)],
          'segments': [],
        };
      };
      await service.fetchFullNetwork(boilerHouseId: 9);
      expect(repo.hasInstalledSnapshot('heating_network'), isFalse);
      final full = await service.fetchFullNetwork();
      expect(full.nodes.single.backendId, 3);
      expect(repo.hasInstalledSnapshot('heating_network'), isTrue);
      await service.fetchFullNetwork();
      expect(calls, 3);
      repo.invalidateSnapshot('heating_network');
      expect((await service.fetchFullNetwork()).nodes.single.backendId, 4);
      expect((await repo.getActiveNetworkNodes()).single.backendId, 4);
    },
  );

  test(
    'Карта ждёт первый список и после синхронизации догружает только пропуски',
    () async {
      final started = Completer<void>();
      final release = Completer<void>();
      final ready = Completer<void>();
      final scope = ProviderContainer(
        overrides: [
          offlineIdentityProvider.overrideWithBuild(
            (_, _) => (org: 2, user: 7, suffix: '_b', folder: 'b'),
          ),
          permissionStateProvider.overrideWithBuild(
            (_, _) => const PermissionSnapshot(
              isLoaded: true,
              permissions: {
                'saved_location.read': true,
                'boiler_house.read': true,
              },
            ),
          ),
          isOfflineProvider.overrideWithValue(false),
          dioProvider.overrideWithValue(dio),
          syncRepositoryProvider.overrideWithValue(repo),
        ],
      );
      addTearDown(scope.dispose);
      var boilers = 0;
      var houses = 0;
      reply = (request, _) async {
        if (request.path == '/boiler-houses/') {
          boilers++;
          return [];
        }
        if (request.path == '/locations/count') return {'count': 1};
        expect(request.path, '/locations/');
        if (++houses == 1) {
          started.complete();
          await release.future;
        }
        if (houses <= 3) repo.invalidateSnapshot('saved_location');
        return [_record(houses)];
      };
      scope.listen(mapDataProvider, (_, value) {
        if (value.locations.isNotEmpty && !ready.isCompleted) ready.complete();
      });
      await started.future.timeout(const Duration(seconds: 3));
      await db.select(db.savedLocations).get();
      await scope.pump();
      expect(scope.read(mapDataProvider).isLoading, isTrue);
      final catchUp = scope.read(mapDataProvider.notifier).reconcileAfterSync();
      release.complete();
      await catchUp;
      await ready.future.timeout(const Duration(seconds: 3));
      await scope.read(mapDataProvider.notifier).reconcileAfterSync();
      final result = scope.read(mapDataProvider);
      expect(result.isLoading, isFalse);
      expect(result.error, isNull);
      expect(result.locations.single.id, 4);
      expect(houses, 4);
      expect(boilers, 1);
    },
  );

  test(
    'После смены базы завершение старого GET не вызывает повтор от имени новой организации',
    () async {
      final previous = db;
      final container = ProviderContainer(
        overrides: [
          dioProvider.overrideWithValue(dio),
          databaseProvider.overrideWith((ref) {
            ref.watch(currentOrganizationProvider);
            return db;
          }),
        ],
      );
      addTearDown(container.dispose);
      final first = Completer<void>();
      final release = Completer<void>();
      reply = (_, call) async {
        if (call == 1) {
          first.complete();
          await release.future;
        }
        return [_record(call)];
      };
      container.read(currentOrganizationProvider.notifier).set(1);
      final old = container.read(locationServiceProvider);
      final inflight = old.getAllSavedLocations();
      await first.future;
      expect(await previous.select(previous.savedLocations).get(), isEmpty);
      await previous.close();
      db = AppDatabase.forTesting(NativeDatabase.memory());
      container.read(currentOrganizationProvider.notifier).set(2);
      final current = container.read(locationServiceProvider);
      expect(container.read(databaseProvider), isNot(same(previous)));
      expect((await current.getAllSavedLocations()).single.id, 2);
      release.complete();
      // Ошибка закрытого SQLite не считается корректной отменой старого запроса.
      final retired = throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'reason',
          'Сессия загрузки данных завершена',
        ),
      );
      await expectLater(inflight, retired);
      await expectLater(old.getAllSavedLocations(), retired);
      expect(calls, 2);
      expect((await db.select(db.savedLocations).getSingle()).backendId, 2);
    },
  );
}
