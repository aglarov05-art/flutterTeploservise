import 'dart:async';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/api_models.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/providers/activity_providers.dart';
import 'package:teploservice_flutter/providers/map_providers.dart';
import 'package:teploservice_flutter/providers/offline_edit_permission.dart';
import 'package:teploservice_flutter/providers/user_presence_provider.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/chat_read_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import '../offline/fake_adapter.dart';

class _FakeRealtime extends RealtimeService {
  final _msgCtrl = StreamController<Map<String, dynamic>>.broadcast();
  final _reconnectCtrl = StreamController<void>.broadcast();
  final _chatReadCtrl = StreamController<Map<String, dynamic>>.broadcast();

  _FakeRealtime() : super(SecureStorageService(), DeviceIdService(SecureStorageService()));

  @override
  Stream<Map<String, dynamic>> get messages => _msgCtrl.stream;

  @override
  Stream<void> get onReconnect => _reconnectCtrl.stream;

  @override
  Stream<Map<String, dynamic>> get onChatRead => _chatReadCtrl.stream;

  @override
  Future<void> connect() async {}

  void emitMessage(Map<String, dynamic> msg) => _msgCtrl.add(msg);
  void emitReconnect() => _reconnectCtrl.add(null);
  void emitChatRead(Map<String, dynamic> payload) => _chatReadCtrl.add(payload);

  Future<void> close() async {
    await _msgCtrl.close();
    await _reconnectCtrl.close();
    await _chatReadCtrl.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Phase 4: UsersNotifier, usersProvider, canEditOfflineProvider, GPS', () {
    test('handles delete without entityData, user_location GPS, and live canEditOfflineProvider', () async {
      await TenantService.setOrganization(1);
      addTearDown(() => TenantService.setOrganization(null));

      final adapter = FakeAdapter();
      var getUsersHits = 0;
      adapter.on('GET', '/api/v1/users/', (_) {
        getUsersHits++;
        return const FakeReply(200, [
          {
            'id': 10,
            'username': 'operator',
            'email': 'op@test.ru',
            'role': 'OFFICE_WORKER',
            'is_active': true,
            'can_edit_offline': false,
            'created_at': '2026-01-01T00:00:00Z',
          },
          {
            'id': 11,
            'username': 'colleague',
            'email': 'col@test.ru',
            'role': 'OPERATOR',
            'is_active': true,
            'can_edit_offline': false,
            'created_at': '2026-01-01T00:00:00Z',
          },
        ]);
      });
      adapter.on('GET', '/api/v1/users/active', (_) => const FakeReply(200, []));

      final fakeWs = _FakeRealtime();
      addTearDown(fakeWs.close);

      final me = APIUserResponse.fromJson({
        'id': 10,
        'username': 'operator',
        'email': 'op@test.ru',
        'role': 'OFFICE_WORKER',
        'is_active': true,
        'can_edit_offline': false,
        'created_at': '2026-01-01T00:00:00Z',
      });

      final container = ProviderContainer(
        overrides: [
          dioProvider.overrideWithValue(fakeDio(adapter)),
          realtimeServiceProvider.overrideWithValue(fakeWs),
          currentUserProvider.overrideWith((_) async => me),
        ],
      );
      addTearDown(container.dispose);

      // Keep providers alive
      final s1 = container.listen(usersWithPresenceProvider, (_, _) {});
      final s2 = container.listen(usersProvider, (_, _) {});
      final s3 = container.listen(usersMapProvider, (_, _) {});
      final s4 = container.listen(canEditOfflineProvider, (_, _) {});
      addTearDown(() {
        s1.close();
        s2.close();
        s3.close();
        s4.close();
      });

      await container.read(currentUserProvider.future);
      // Wait for UsersNotifier._init()
      for (var i = 0; i < 20 && container.read(usersWithPresenceProvider).isLoading; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }

      // Unified source: only 1 GET /users/ (not 2!)
      expect(getUsersHits, 1);
      expect(container.read(usersProvider).value?.length, 2);
      expect(container.read(usersMapProvider).value?.containsKey(11), isTrue);
      expect(container.read(canEditOfflineProvider), isFalse);

      // 1. Live GPS user_location updates presence without HTTP
      fakeWs.emitMessage({
        'type': 'user_location',
        'organization_id': 1,
        'data': {
          'user_id': 10,
          'latitude': 55.751244,
          'longitude': 37.618423,
          'timestamp': '2026-06-01T12:00:00Z',
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(container.read(usersWithPresenceProvider).lastLatFor(10), 55.751244);
      expect(container.read(usersWithPresenceProvider).lastLngFor(10), 37.618423);

      // 2. User update for current user enables canEditOffline & preserves GPS
      fakeWs.emitMessage({
        'type': 'action_sync',
        'organization_id': 1,
        'data': {
          'entity_type': 'user',
          'action_type': 'update',
          'entity_id': 10,
          'organization_id': 1,
          'changes': {'is_online': true},
          'entity_data': {
            'id': 10,
            'username': 'operator',
            'email': 'op@test.ru',
            'role': 'OFFICE_WORKER',
            'is_active': true,
            'can_edit_offline': true,
            'created_at': '2026-01-01T00:00:00Z',
          },
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(container.read(canEditOfflineProvider), isTrue);
      expect(container.read(usersWithPresenceProvider).lastLatFor(10), 55.751244);

      // 3. Delete user with entityData == null still removes colleague
      fakeWs.emitMessage({
        'type': 'action_sync',
        'organization_id': 1,
        'data': {
          'entity_type': 'user',
          'action_type': 'delete',
          'entity_id': '11',
          'organization_id': 1,
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(container.read(usersProvider).value?.map((u) => u.id).toList(), [10]);
      expect(container.read(usersMapProvider).value?.containsKey(11), isFalse);
      // Still zero extra GET /users/ calls!
      expect(getUsersHits, 1);
    });
  });

  group('Phase 4: IncidentActivityFeed strict filtering & reconnect catch-up', () {
    test('rejects foreign incident WS events and catches up on reconnect', () async {
      final adapter = FakeAdapter();
      var fetches = 0;
      adapter.on('GET', '/api/v1/action-logs/', (_) {
        fetches++;
        if (fetches == 1) {
          return const FakeReply(200, [
            {
              'id': 1,
              'user_id': 1,
              'action_type': 'create',
              'entity_type': 'incident',
              'entity_id': '42',
              'timestamp': '2026-06-01T10:00:00Z',
            },
          ]);
        }
        return const FakeReply(200, [
          {
            'id': 1,
            'user_id': 1,
            'action_type': 'create',
            'entity_type': 'incident',
            'entity_id': '42',
            'timestamp': '2026-06-01T10:00:00Z',
          },
          {
            'id': 2,
            'user_id': 1,
            'action_type': 'update',
            'entity_type': 'incident',
            'entity_id': '42',
            'timestamp': '2026-06-01T10:05:00Z',
          },
        ]);
      });

      final fakeWs = _FakeRealtime();
      addTearDown(fakeWs.close);

      final container = ProviderContainer(
        overrides: [
          dioProvider.overrideWithValue(fakeDio(adapter)),
          realtimeServiceProvider.overrideWithValue(fakeWs),
        ],
      );
      addTearDown(container.dispose);

      final commentReceived = Completer<void>();
      final catchUpFinished = Completer<void>();
      final sub = container.listen(incidentActivityFeedProvider(42), (_, next) {
        final ids = next.value?.map((row) => row.id).toList();
        if (ids == null) return;
        expect(ids, isNot(contains(999)));
        if (ids.contains(50) && !commentReceived.isCompleted) {
          commentReceived.complete();
        }
        if (ids.contains(2) && !catchUpFinished.isCompleted) {
          catchUpFinished.complete();
        }
      });
      addTearDown(sub.close);

      final initial = await container.read(incidentActivityFeedProvider(42).future);
      expect(initial.map((a) => a.id).toList(), [1]);

      // Foreign incident 999 MUST NOT leak into feed 42
      fakeWs.emitMessage({
        'type': 'action_sync',
        'data': {
          'id': 999,
          'user_id': 1,
          'action_type': 'update',
          'entity_type': 'incident',
          'entity_id': '999',
          'timestamp': '2026-06-01T10:01:00Z',
        },
      });
      await Future<void>.delayed(Duration.zero);
      expect(container.read(incidentActivityFeedProvider(42)).value?.map((a) => a.id).toList(), [1]);

      // Matching child comment for incident 42 MUST be accepted
      fakeWs.emitMessage({
        'type': 'action_sync',
        'data': {
          'id': 50,
          'user_id': 1,
          'action_type': 'create',
          'entity_type': 'incident_comment',
          'entity_id': '700',
          'parent_id': 42,
          'timestamp': '2026-06-01T10:02:00Z',
        },
      });
      await commentReceived.future.timeout(const Duration(seconds: 5));
      expect(container.read(incidentActivityFeedProvider(42)).value?.map((a) => a.id).toList(), [50, 1]);

      // Reconnect catch-up reloads feed
      fakeWs.emitReconnect();
      await catchUpFinished.future.timeout(const Duration(seconds: 5));
      expect(fetches, 2);
      expect(container.read(incidentActivityFeedProvider(42)).value?.map((a) => a.id).toList(), [2, 1]);
    });
  });

  group('Phase 4: UnreadCountsNotifier chat_read & Drift photo providers', () {
    test('clears unread badge on chat_read and incident delete', () async {
      final fakeWs = _FakeRealtime();
      addTearDown(fakeWs.close);

      final container = ProviderContainer(
        overrides: [
          realtimeServiceProvider.overrideWithValue(fakeWs),
        ],
      );
      addTearDown(container.dispose);

      final sub = container.listen(unreadCountsProvider, (_, _) {});
      addTearDown(sub.close);

      final notifier = container.read(unreadCountsProvider.notifier);
      notifier.incrementUnread(10);
      notifier.incrementUnread(20);
      expect(container.read(unreadCountsProvider), {10: 1, 20: 1});

      // Cross-device chat_read clears incident 10
      fakeWs.emitChatRead({'incident_id': 10});
      await Future<void>.delayed(Duration.zero);
      expect(container.read(unreadCountsProvider), {20: 1});

      // Incident delete clears incident 20
      container.read(realtimeEventBusProvider).publish(RealtimeDomainEvent.fromActionMap({
        'entity_type': 'incident',
        'action_type': 'delete',
        'entity_id': '20',
      }));
      await Future<void>.delayed(Duration.zero);
      expect(container.read(unreadCountsProvider), isEmpty);
    });

    test('housePhotosProvider and boilerPhotosProvider stream Drift photo changes reactively', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [databaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });

      final repo = container.read(syncRepositoryProvider);
      await repo.upsertLocationPhotos(7, [
        PhotoInfo(id: 101, url: '/uploads/h/101.jpg', createdAt: '2026-06-01T00:00:00Z'),
      ]);
      await repo.upsertBoilerPhotos(8, [
        PhotoInfo(id: 201, url: '/uploads/b/201.jpg', createdAt: '2026-06-01T00:00:00Z'),
      ]);

      final houseSub = container.listen(housePhotosProvider(7), (_, _) {});
      final boilerSub = container.listen(boilerPhotosProvider(8), (_, _) {});
      addTearDown(() {
        houseSub.close();
        boilerSub.close();
      });

      final housePhotos = await container.read(housePhotosProvider(7).future);
      final boilerPhotos = await container.read(boilerPhotosProvider(8).future);
      expect(housePhotos.map((p) => p.id).toList(), [101]);
      expect(boilerPhotos.map((p) => p.id).toList(), [201]);

      await repo.deleteLocationPhoto(101);
      await repo.deleteBoilerPhoto(201);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(container.read(housePhotosProvider(7)).asData?.value, isEmpty);
      expect(container.read(boilerPhotosProvider(8)).asData?.value, isEmpty);
    });
  });
}
