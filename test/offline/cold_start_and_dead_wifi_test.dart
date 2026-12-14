import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show ApplyInterceptor, QueryExecutor, QueryInterceptor;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/database/offline_identity.dart';
import 'package:teploservice_flutter/models/api_models.dart';
import 'package:teploservice_flutter/models/user_role.dart';
import 'package:teploservice_flutter/providers/auth_providers.dart';
import 'package:teploservice_flutter/providers/offline_edit_permission.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/retry_interceptor.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/services/server_reachability_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/services/user_cache_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'fake_adapter.dart';

class _Storage extends SecureStorageService {
  final bool expired;
  bool cleared = false;
  _Storage(this.expired);
  @override
  Future<String?> getAccessToken() async {
    final claims = jsonEncode({'sub': '13', 'exp': expired ? 1 : 4102444800});
    return 'header.${base64Url.encode(utf8.encode(claims))}.signature';
  }

  @override
  Future<String?> getRefreshToken() async => 'unused';

  @override
  Future<void> clearAuthData() async {
    cleared = true;
  }
}

class _TrackClose extends QueryInterceptor {
  _TrackClose(this.onClosed);
  final void Function() onClosed;

  @override
  Future<void> close(QueryExecutor inner) async {
    await inner.close();
    onClosed();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppDatabase memoryDatabase() {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    return db;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await TenantService.setOrganization(5);
  });
  tearDown(() async {
    await UserCacheService.clear();
    await TenantService.clear();
  });

  test(
    'Legacy outbox copies only the employee’s payments and is safe to resume',
    () async {
      final dir = await Directory.systemTemp.createTemp('teplo-offline-db');
      addTearDown(() => dir.delete(recursive: true));
      String? active;
      AppDatabase open(String name) {
        expect(active, isNull, reason: 'Close the previous database before opening $name');
        active = name;
        final file = File('${dir.path}/$name.sqlite');
        return AppDatabase.forTesting(
          NativeDatabase(file).interceptWith(_TrackClose(() => active = null)),
        );
      }
      final source = open('legacy');
      try {
        final repo = OfflineOutboxRepository(source);
        await source.customStatement(
          "INSERT INTO sync_metadata (sync_key, last_action_id) VALUES ('offline_owner', 10)",
        );
        for (final (org, user) in [(5, 13), (5, 10), (2, 13)]) {
          await repo.enqueue(
            organizationId: org,
            userId: user,
            operationType: 'cashier_payment',
            endpoint: '/cashier',
            title: 'Платёж',
            payload: {'amount': 30},
            idempotencyKey: 'test-$org-$user',
          );
        }
      } finally {
        await source.close();
      }
      Future<int> copy(int user) => OfflineIdentityNotifier.copyLegacyOutbox(
        openSource: () => open('legacy'),
        openDestination: () => user == 13 ? open('outbox') : fail('Unexpected destination'),
        organizationId: 5,
        userId: user,
      );
      expect(await copy(10), 10); // Owner continues to use the legacy file.
      expect(await copy(15), 10); // No pending rows, no new database.
      for (var i = 0; i < 2; i++) {
        expect(await copy(13), 10);
        expect(active, isNull);
      }
      final result = open('outbox');
      try {
        final copied = await result.select(result.offlineOutbox).get();
        expect(copied.single.idempotencyKey, 'test-5-13');
        expect(copied.single.status, 'pending');
      } finally {
        await result.close();
      }
      final original = open('legacy');
      addTearDown(original.close);
      expect(await original.select(original.offlineOutbox).get(), hasLength(3));
    },
  );

  for (final expired in [false, true]) {
    test(
      'Dead Wi-Fi restores a read-only employee (expired=$expired) and keeps queues at logout',
      () async {
        final db = memoryDatabase();
        final adapter = FakeAdapter();
        final storage = _Storage(expired);
        await UserCacheService.saveUser(
          APIUserResponse(
            id: 13,
            username: 'dispatcher',
            email: 'test@example.local',
            role: UserRole.dispatcher,
            createdAt: '2025-01-01',
            organizationId: 5,
          ),
        );
        await db
            .into(db.pendingChanges)
            .insert(
              PendingChangesCompanion.insert(
                actionType: 'create',
                entityType: 'incident',
                createdAt: DateTime.now(),
              ),
            );
        final container = ProviderContainer(
          overrides: [
            databaseProvider.overrideWithValue(db),
            secureStorageServiceProvider.overrideWithValue(storage),
            dioProvider.overrideWithValue(fakeDio(adapter)),
            serverReachabilityProvider.overrideWith(
              () => ServerReachabilityNotifier(() async => false),
            ),
          ],
        );
        addTearDown(container.dispose);
        final loaded = Completer<AuthStatus>();
        container.listen(authProvider, (_, state) {
          if (state.status != AuthStatus.initial && !loaded.isCompleted) {
            loaded.complete(state.status);
          }
        });
        expect(
          await loaded.future.timeout(const Duration(milliseconds: 2500)),
          AuthStatus.authenticated,
        );
        final identity = container.read(offlineIdentityProvider);
        expect(identity.user, 13);
        expect(identity.org, 5);
        expect((await container.read(currentUserProvider.future)).id, 13);
        expect(container.read(canReadOfflineProvider), isTrue);
        expect(
          UserCacheService.hasOfflineAccess(UserCacheService.current),
          isFalse,
        );
        expect(adapter.calls.where((c) => c.contains('refresh')), isEmpty);
        await container.read(authProvider.notifier).logout();
        expect(storage.cleared, isTrue);
        expect(container.read(offlineIdentityProvider).user, isNull);
        expect(await db.select(db.pendingChanges).get(), hasLength(1));
        final notifier = container.read(offlineIdentityProvider.notifier);
        await TenantService.setOrganization(5);
        await notifier.activate(14);
        expect(
          container.read(offlineIdentityProvider).suffix,
          isNot(identity.suffix),
        );
        await notifier.activate(13);
        expect(container.read(offlineIdentityProvider), identity);
        notifier.clear();
      },
    );
  }

  test(
    'A hung ping has a hard deadline and cannot leave the state unknown',
    () async {
      final stuck = Completer<bool>();
      final container = ProviderContainer(
        overrides: [
          serverReachabilityProvider.overrideWith(
            () => ServerReachabilityNotifier(() => stuck.future),
          ),
        ],
      );
      addTearDown(container.dispose);
      final reach = container.read(serverReachabilityProvider.notifier);
      expect(
        await reach
            .probeStartupFast(timeout: const Duration(milliseconds: 25))
            .timeout(const Duration(seconds: 1)),
        isFalse,
      );
      stuck.complete(true);
      await container.pump();
      expect(
        container.read(serverReachabilityProvider),
        ServerReachability.unreachable,
      );
    },
  );

  test(
    'Unknown connection reads locally, first failure skips retries, 403 never falls back',
    () async {
      final store = OfflineCacheStore(memoryDatabase());
      final adapter = FakeAdapter();
      final dio = fakeDio(adapter);
      var uncertain = false;
      final cache = OfflineCacheInterceptor(
        () => store,
        () => false,
        isUncertain: () => uncertain,
      );
      dio.interceptors.addAll([
        RetryInterceptor(dio: dio, firstFailureCache: cache.lookup),
        cache,
      ]);
      adapter.on(
        'GET',
        '/api/v1/example',
        (_) => const FakeReply(200, {'id': 42}),
      );
      await dio.get('/example');
      uncertain = true;
      expect((await dio.get('/example')).extra[offlineCacheExtraKey], isTrue);
      expect(adapter.calls, hasLength(1));
      uncertain = false;
      adapter.on('GET', '/api/v1/example', (_) => const FakeReply.offline());
      expect((await dio.get('/example')).data['id'], 42);
      expect(adapter.calls, hasLength(2));
      adapter.on('GET', '/api/v1/example', (_) => const FakeReply(403, {}));
      await expectLater(
        dio.get('/example'),
        throwsA(
          isA<DioException>().having(
            (e) => e.response?.statusCode,
            'status',
            403,
          ),
        ),
      );
    },
  );
  test(
    'A warm list opens before online refresh and explicit reload sees the server',
    () async {
      final store = OfflineCacheStore(memoryDatabase());
      await store.putRecords(OfflineCollections.tariff, [
        const OfflineRecord('1', {'id': 1, 'rate': 42, 'is_active': true}),
      ]);
      await store.markWarmed('tariffs');
      await store.markWarmed('all');
      final adapter = FakeAdapter()
        ..on(
          'GET',
          '/api/v1/tariffs',
          (_) => const FakeReply(200, [
            {'id': 1, 'rate': 49},
          ]),
        );
      final dio = fakeDio(adapter);
      final proceed = Completer<void>();
      final saved = Completer<void>();
      dio.interceptors.add(
        OfflineCacheInterceptor(
          () => store,
          () => false,
          revalidate: (request) async {
            await proceed.future;
            await dio.fetch<dynamic>(request);
            saved.complete();
          },
        ),
      );
      final first = await dio.get('/tariffs');
      expect(first.extra[offlineCacheExtraKey], isTrue);
      expect(first.data.single['rate'], 42);
      expect(adapter.calls, isEmpty);
      proceed.complete();
      await saved.future.timeout(const Duration(seconds: 3));
      expect(
        (await store.getRecord(OfflineCollections.tariff, '1'))?['rate'],
        49,
      );
      expect((await dio.get('/tariffs')).data.single['rate'], 49);
      expect(adapter.calls, hasLength(2));
    },
  );
}
