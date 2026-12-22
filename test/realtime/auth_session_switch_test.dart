import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/database/offline_identity.dart';
import 'package:teploservice_flutter/models/organization_models.dart';
import 'package:teploservice_flutter/providers/auth_providers.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/incident_providers.dart';
import 'package:teploservice_flutter/providers/map_providers.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/services/background_process_gate.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/services/server_reachability_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/services/user_cache_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/services/write_receipt.dart';

import '../offline/fake_adapter.dart';

class _Reachability extends ServerReachabilityNotifier {
  _Reachability() : super(() async => true);

  // The old server was down. A new login can reach the selected server.
  void oldServerUnavailable() => state = ServerReachability.unreachable;
}

class _Storage extends SecureStorageService {
  String? access;
  String? refresh;
  int reads = 0;
  final local = <String, String>{};
  @override
  Future<String?> getAccessToken() async {
    reads++;
    return access;
  }

  @override
  Future<String?> getRefreshToken() async => refresh;
  @override
  Future<void> saveAccessToken(String token) async => access = token;
  @override
  Future<void> saveRefreshToken(String token) async => refresh = token;
  @override
  Future<void> deleteRefreshToken() async => refresh = null;
  @override
  Future<void> clearAuthData() async {
    access = null;
    refresh = null;
  }

  @override
  Future<String?> readSecret(String key) async => local[key];
  @override
  Future<void> writeSecret(String key, String value) async =>
      local[key] = value;
  @override
  Future<void> deleteSecret(String key) async => local.remove(key);
}

class _Device extends DeviceIdService {
  _Device(super.storage);
  @override
  Future<String> getDeviceId() async => 'local';
  @override
  Future<DeviceInfoData> getDeviceInfo() async =>
      throw UnsupportedError('No device plugins in tests');
}

String _token(int id) {
  final data = jsonEncode({'sub': '$id', 'exp': 4102444800});
  return 'local.${base64Url.encode(utf8.encode(data))}.test';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final expired in [true, false]) {
    test(
      '401 → ${expired ? "refresh" : "restored token"} → 200 clears the original write receipt',
      () async {
        final db = AppDatabase.forTesting(NativeDatabase.memory());
        addTearDown(db.close);
        final repo = OfflineOutboxRepository(db);
        const scope = OutboxActorScope(organizationId: 7, userId: 4);
        final storage = _Storage();
        if (expired) {
          storage.access = 'expired';
          storage.refresh = 'valid-refresh';
        }
        final bus = RealtimeEventBus();
        addTearDown(bus.dispose);
        final server = FakeAdapter();
        server.on(
          'POST',
          '/api/v1/auth/refresh',
          (_) => FakeReply(200, {'access_token': _token(4)}),
        );
        server.on('PUT', '/api/v1/incidents/5', (options) {
          if (options.headers['Authorization'] == 'Bearer ${_token(4)}') {
            return const FakeReply(200, {'id': 5});
          }
          if (!expired) storage.access = _token(4);
          return const FakeReply(401);
        });
        final dio = fakeDio(server);
        final retry = fakeDio(server);
        addTearDown(dio.close);
        addTearDown(retry.close);
        dio.interceptors.addAll([
          AuthInterceptor(
            storage,
            bus,
            _Device(storage),
            refreshDio: retry,
            retryDio: retry,
          ),
          WriteReceiptInterceptor(
            repository: () => repo,
            actor: () => scope,
            online: () => true,
            allowReplay: () => false,
          ),
        ]);
        final response = await dio.put('/incidents/5', data: {'title': 'test'});
        expect(response.statusCode, 200);
        expect(server.calls, [
          'PUT /api/v1/incidents/5',
          if (expired) 'POST /api/v1/auth/refresh',
          'PUT /api/v1/incidents/5',
        ]);
        final key = server.requests.first.headers['Idempotency-Key'];
        expect(key, isNotEmpty);
        expect(server.requests.last.headers['Idempotency-Key'], key);
        expect(await repo.getUnsyncedForOrganization(7, userId: 4), isEmpty);
      },
    );
  }

  for (final status in [200, 401, 403]) {
    test('old $status and retry cannot enter a new session', () async {
      final storage = _Storage()..access = _token(1);
      final coordinator = TokenRefreshCoordinator(
        storage,
        refreshDio: fakeDio(FakeAdapter()),
      );
      final bus = RealtimeEventBus();
      addTearDown(bus.dispose);
      final events = <AppEvent>[];
      final subscription = bus.appEvents.listen(events.add);
      addTearDown(subscription.cancel);
      final adapter = FakeAdapter();
      adapter.on(
        'GET',
        '/api/v1/locations/',
        (_) => FakeReply(status, {
          'detail': 'permission_denied:saved_location.read',
        }),
      );
      final dio = fakeDio(adapter);
      final started = Completer<RequestOptions>();
      final release = Completer<void>();
      dio.interceptors.add(
        AuthInterceptor(
          storage,
          bus,
          _Device(storage),
          refreshCoordinator: coordinator,
          retryDio: fakeDio(adapter),
        ),
      );
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) async {
            if (!started.isCompleted) started.complete(request);
            await release.future;
            handler.next(request);
          },
        ),
      );
      final cancelled = throwsA(
        isA<DioException>().having(
          (e) => e.type,
          'type',
          DioExceptionType.cancel,
        ),
      );
      final sent = expectLater(dio.get('/locations/'), cancelled);
      final options = await started.future;
      coordinator.invalidateSession();
      await storage.saveAccessToken(_token(2));
      await storage.saveRefreshToken('new-refresh');
      coordinator.activateSession();
      final reads = storage.reads;
      release.complete();
      await sent;
      await expectLater(dio.fetch(options), cancelled);
      await Future<void>.delayed(Duration.zero);
      expect(events, isEmpty);
      expect(adapter.calls, hasLength(1));
      expect(storage.reads, reads);
      expect(storage.access, _token(2));
      expect(storage.refresh, 'new-refresh');
    });
  }

  for (final status in [200, 401]) {
    test('late refresh $status cannot change the next session', () async {
      final storage = _Storage()
        ..access = _token(1)
        ..refresh = 'local-1';
      final bus = RealtimeEventBus();
      addTearDown(bus.dispose);
      final events = <AppEvent>[];
      final subscription = bus.appEvents.listen(events.add);
      addTearDown(subscription.cancel);
      final adapter = FakeAdapter()
        ..on('GET', '/api/v1/locations/', (_) => const FakeReply(401, {}));
      final started = Completer<void>();
      final release = Completer<void>();
      final refreshAdapter = FakeAdapter()
        ..on(
          'POST',
          '/api/v1/auth/refresh',
          (_) => FakeReply(status, {
            'access_token': _token(1),
            'refresh_token': 'rotated-1',
          }),
        );
      final refresh = fakeDio(refreshAdapter);
      refresh.interceptors.add(
        InterceptorsWrapper(
          onRequest: (opts, handler) async {
            started.complete();
            await release.future;
            handler.next(opts);
          },
        ),
      );
      final coordinator = TokenRefreshCoordinator(storage, refreshDio: refresh);
      final dio = fakeDio(adapter);
      dio.interceptors.add(
        AuthInterceptor(
          storage,
          bus,
          _Device(storage),
          refreshCoordinator: coordinator,
          retryDio: fakeDio(adapter),
        ),
      );
      final request = expectLater(
        dio.get('/locations/'),
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.cancel,
          ),
        ),
      );
      await started.future.timeout(const Duration(seconds: 3));
      await coordinator.prepareLogin();
      storage
        ..access = _token(2)
        ..refresh = 'local-2';
      coordinator.activateSession();
      release.complete();
      await request;
      await Future<void>.delayed(Duration.zero);
      expect(refreshAdapter.calls, hasLength(1));
      expect(adapter.calls, hasLength(1));
      expect(storage.access, _token(2));
      expect(storage.refresh, 'local-2');
      expect(events, isEmpty);
    });
  }

  for (final wasOffline in [false, true]) {
    test(
      'immediate logout/login publishes only the new owner and rights (wasOffline=$wasOffline)',
      () async {
        SharedPreferences.setMockInitialValues({});
        await TenantService.clear();
        addTearDown(TenantService.clear);
        addTearDown(UserCacheService.clear);
        final storage = _Storage();
        final device = _Device(storage);
        final adapter = FakeAdapter();
        final dio = fakeDio(adapter);
        final reachability = _Reachability();
        final closing = <Future<void>>[];
        addTearDown(() => Future.wait(closing));
        final container = ProviderContainer(
          overrides: [
            databaseProvider.overrideWith((ref) {
              ref.watch(offlineIdentityProvider);
              final db = AppDatabase.forTesting(NativeDatabase.memory());
              ref.onDispose(() => closing.add(db.close()));
              return db;
            }),
            secureStorageServiceProvider.overrideWithValue(storage),
            deviceIdServiceProvider.overrideWithValue(device),
            dioProvider.overrideWithValue(dio),
            noNetworkInterfaceProvider.overrideWithValue(false),
            serverReachabilityProvider.overrideWith(() => reachability),
          ],
        );
        addTearDown(container.dispose);
        final coordinator = container.read(tokenRefreshCoordinatorProvider);
        dio.interceptors.add(
          AuthInterceptor(
            storage,
            container.read(realtimeEventBusProvider),
            device,
            refreshCoordinator: coordinator,
          ),
        );
        int id = 0;
        adapter.on('POST', '/api/v1/auth/login', (request) {
          id = (request.data as Map)['username'] == 'first' ? 1 : 2;
          return FakeReply(200, {
            'access_token': _token(id),
            'refresh_token': 'local-$id',
            'token_type': 'bearer',
            'organization_id': id * 10,
            'organization_function': id == 1 ? 'rso' : 'uk',
          });
        });
        adapter.on(
          'POST',
          '/api/v1/auth/logout',
          (_) => const FakeReply(200, {}),
        );
        adapter.on('GET', '/api/v1/users/me', (request) {
          expect(request.headers['Authorization'], 'Bearer ${_token(id)}');
          return FakeReply(200, {
            'id': id,
            'organization_id': id * 10,
            'organization_function': id == 1 ? 'rso' : 'uk',
            'username': id == 1 ? 'first' : 'second',
            'email': 'local@example.invalid',
            'role': 'ADMIN',
            'created_at': '2026-01-01',
          });
        });
        adapter.on('GET', '/api/v1/permissions/me', (request) {
          expect(request.headers['Authorization'], 'Bearer ${_token(id)}');
          return FakeReply(200, {
            'permissions': {
              'saved_location.read': true,
              'incident.read': true,
              'heating_network.read': id == 1,
            },
            'version': id,
          });
        });
        adapter.on(
          'GET',
          '/api/v1/locations/count',
          (_) => const FakeReply(200, {'count': 1}),
        );
        adapter.on(
          'GET',
          '/api/v1/boiler-houses/',
          (_) => const FakeReply(200, []),
        );
        for (final section in ['locations', 'incidents']) {
          adapter.on('GET', '/api/v1/$section/', (request) {
            expect(request.headers['Authorization'], 'Bearer ${_token(id)}');
            return FakeReply(200, [
              {
                'id': id,
                'title': 'Инцидент $id',
                'name': 'Дом $id',
                'latitude': 42.9,
                'longitude': 47.5,
                'boiler_house_id': 9,
                'created_at': '2026-01-01T00:00:00Z',
              },
            ]);
          });
        }
        final ready = Completer<void>();
        container.listen(authProvider, (_, next) {
          if (next.status == AuthStatus.unauthenticated && !ready.isCompleted) {
            ready.complete();
          }
        });
        await ready.future.timeout(const Duration(seconds: 3));
        final gate = container.read(backgroundProcessGateProvider);
        container.listen(authProvider, (_, next) {
          if (next.status == AuthStatus.authenticated) {
            gate.transitionTo(BackgroundProcessMode.active);
          }
        });
        Future<void> checkData(int user) async {
          for (var n = 0; n < 100; n++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
            final map = container.read(mapDataProvider);
            final incidents = container
                .read(allIncidentsProvider)
                .asData
                ?.value;
            if (map.locations.isNotEmpty &&
                map.incidents.isNotEmpty &&
                incidents != null &&
                incidents.isNotEmpty) {
              expect(map.locations.single.id, user);
              expect(map.incidents.single.id, user);
              expect(incidents.single.id, user);
              return;
            }
          }
          final map = container.read(mapDataProvider);
          fail(
            'user $user, houses ${map.locations.length}, incidents ${map.incidents.length}, error ${map.error}, ${adapter.calls}',
          );
        }

        final auth = container.read(authProvider.notifier);
        await auth.login('first', 'local');
        expect(container.read(authProvider).status, AuthStatus.authenticated);
        expect((await container.read(currentUserProvider.future)).id, 1);
        container.listen(mapDataProvider, (_, _) {});
        container.listen(allIncidentsProvider, (_, _) {});
        await checkData(1);
        final first = container.read(databaseProvider);
        if (wasOffline) reachability.oldServerUnavailable();
        expect(container.read(isOfflineProvider), wasOffline);
        final pending = auth.logout();
        final login = auth.login('second', 'local');
        await Future.wait([pending, login]);
        expect(container.read(authProvider).status, AuthStatus.authenticated);
        expect(container.read(isOfflineProvider), isFalse);
        expect((await container.read(currentUserProvider.future)).id, 2);
        await container.read(permissionStateProvider.notifier).ensureLoaded();
        await checkData(2);
        expect(container.read(permissionStateProvider).version, 2);
        expect(container.read(currentOrganizationProvider), 20);
        expect(
          container.read(currentOrganizationFunctionProvider),
          OrganizationFunction.uk,
        );
        expect(TenantService.currentOrganizationId, 20);
        expect(container.read(offlineIdentityProvider).org, 20);
        expect(container.read(offlineIdentityProvider).user, 2);
        expect(container.read(databaseProvider), isNot(same(first)));
        expect(closing, isNotEmpty);
        await Future.wait(closing);
        expect(
          await container
              .read(databaseProvider)
              .customSelect(
                "SELECT last_action_id FROM sync_metadata WHERE sync_key='offline_owner'",
              )
              .map((row) => row.read<int>('last_action_id'))
              .getSingle(),
          2,
        );
        expect(UserCacheService.current?.id, 2);
        expect(storage.access, _token(2));
        expect(storage.refresh, 'local-2');
        expect(coordinator.active, isTrue);
        expect(
          adapter.calls.where((c) => c.endsWith('/users/me')),
          hasLength(2),
        );
        expect(
          adapter.calls.where((c) => c.endsWith('/permissions/me')),
          hasLength(2),
        );

        final signedOut = Completer<void>();
        container.listen(authProvider, (_, next) {
          if (next.status == AuthStatus.unauthenticated &&
              !signedOut.isCompleted) {
            signedOut.complete();
          }
        });
        await storage.deleteRefreshToken();
        adapter.on('GET', '/api/v1/expired', (_) => const FakeReply(401, {}));
        await expectLater(dio.get('/expired'), throwsA(isA<DioException>()));
        await signedOut.future.timeout(const Duration(seconds: 3));
        expect(container.read(offlineIdentityProvider).user, isNull);
        expect(container.read(currentOrganizationProvider), isNull);
        expect(storage.access, isNull);
        expect(coordinator.active, isFalse);
      },
    );
  }
}
