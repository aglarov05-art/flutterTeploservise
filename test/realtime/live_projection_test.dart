import 'dart:async';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/equipment_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/incident_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/widgets/pending_conflict_dialog.dart';
import '../offline/fake_adapter.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/data_sync_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/services/sync_service.dart';

final _ref = Provider<Ref>((ref) => ref);

class _Permissions extends PermissionStateNotifier {
  void accountAccess(bool value) {
    state = state.copyWith(
      permissions: {...state.permissions, PermissionKey.accountRead: value},
    );
  }

  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.accountRead: true,
      PermissionKey.incidentRead: true,
      PermissionKey.incidentCommentRead: true,
      PermissionKey.savedLocationRead: true,
      PermissionKey.boilerHouseRead: true,
    },
  );
}

class _Device extends DeviceIdService {
  _Device() : super(SecureStorageService());
  @override
  Future<String> getDeviceId() async => 'local-only';
}

class _Socket extends RealtimeService {
  _Socket(_Device device) : super(SecureStorageService(), device);
  final input = StreamController<Map<String, dynamic>>.broadcast(sync: true);
  final ackRequests = <String?>[];
  @override
  Stream<Map<String, dynamic>> get messages => input.stream;
  @override
  void ackMessage(String? msgId) => ackRequests.add(msgId);
}

// Фиксируем точный порядок вызовов без ожидания таймера или сетевого соединения.
class _ObservedSync extends DataSyncService {
  _ObservedSync(super.ref, super.repo, super.ws, super.device);

  final applied = Completer<bool>();
  bool started = false;
  @override
  Future<bool> processAction(Map<String, dynamic> actionData) async {
    started = true;
    final result = await super.processAction(actionData);
    if (!applied.isCompleted) applied.complete(result);
    return result;
  }
}

Map<String, dynamic> account(int id, int house, {String action = 'update'}) => {
  'id': id,
  'entity_type': 'account',
  'entity_id': '7',
  'action_type': action,
  'entity_data': {'id': 7, 'location_id': house},
};

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late SyncRepository repo;
  late OfflineCacheStore cache;
  late _ObservedSync sync;
  late _Socket ws;
  late _Device device;
  late FakeAdapter server;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    server = FakeAdapter();
    server.on(
      'GET',
      '/api/v1/sync/status',
      (_) => const FakeReply(200, {'last_action_id': 103}),
    );
    device = _Device();
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        dioProvider.overrideWithValue(fakeDio(server)),
        deviceIdServiceProvider.overrideWithValue(device),
        permissionStateProvider.overrideWith(_Permissions.new),
      ],
    );
    repo = container.read(syncRepositoryProvider);
    cache = container.read(offlineCacheStoreProvider);
    ws = _Socket(device);
    sync = _ObservedSync(container.read(_ref), repo, ws, device);
  });

  tearDown(() async {
    sync.dispose();
    await ws.input.close();
    ws.dispose();
    container.dispose();
    await db.close();
  });

  Future<void> seedAccount() => cache.putRecords(OfflineCollections.account, [
    const OfflineRecord('7', {'id': 7, 'location_id': 10}, parentId: 10),
  ]);

  Future<dynamic> countAt(int house) => OfflineResolver.resolve(
    cache,
    '/accounts/count',
    {'location_id': house.toString()},
  );

  Future<int?> cursor() => repo.getSyncCursor(SyncService.cursorKey);

  // Все ответы приходят из локального перехватчика Dio без выхода в сеть.
  Future<void> replay(
    int nextId,
    List<Map<String, dynamic>> actions, {
    Future<void> Function()? whileLoading,
  }) async {
    final dio = Dio(BaseOptions(baseUrl: 'http://local.invalid'));
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          await whileLoading?.call();
          handler.resolve(
            Response(
              requestOptions: options,
              statusCode: 200,
              data: {
                'actions': actions,
                'has_more': false,
                'next_sync_id': nextId,
              },
            ),
          );
        },
      ),
    );
    final reader = SyncService(dio, repo, sync, device, ws);
    try {
      await reader.incrementalSync().timeout(const Duration(seconds: 5));
    } finally {
      reader.dispose();
      dio.close(force: true);
    }
  }

  test('D1. Перенос ЛС атомарно меняет JSON и индекс дома', () async {
    await seedAccount();
    expect(await sync.processAction(account(101, 20)), isTrue);
    expect(
      (await cache.getRecord(OfflineCollections.account, '7'))?['location_id'],
      20,
    );
    expect(await countAt(10), 0);
    expect(await countAt(20), 1);
  });

  test(
    'D2. Первый ЛС после прогрева пустой коллекции появляется в кэше',
    () async {
      await cache.markWarmed('accounts');
      expect(await countAt(10), 0);
      expect(
        await sync.processAction(account(101, 10, action: 'create')),
        isTrue,
      );
      expect(await countAt(10), 1);
      expect(await cursor(), 101);
    },
  );

  test(
    'D3. При сверке с пустым списком последний дом удаляется из Drift',
    () async {
      await repo.upsertSavedLocations([
        SavedLocationResponse(
          id: 10,
          name: 'Дом',
          latitude: 55.0,
          longitude: 37.0,
          createdAt: '2026-01-01T00:00:00Z',
        ),
      ]);
      await repo.reconcileSavedLocations(const []);
      expect(await db.select(db.savedLocations).get(), isEmpty);
    },
  );

  test('D4. Массовый повтор сохраняет конфликт и исходную версию', () async {
    const base = '2026-01-01T00:00:00Z';
    await repo.enqueueChange(
      entityType: 'account',
      entityId: 7,
      actionType: 'update',
      payload: {'location_id': 20},
      baseVersion: base,
    );
    final item = (await repo.getPendingChanges()).single;
    expect(
      SyncRepository.decodePayload(item)[SyncRepository.baseVersionField],
      base,
    );
    await repo.updatePendingStatus(item.id, 'conflict');
    await repo.retryAllFailed();
    expect(await repo.getPendingChanges(), isEmpty);
    final next = (await repo.getPendingChangeById(item.id))!;
    expect(next.syncStatus, 'conflict');
    expect(
      SyncRepository.decodePayload(next)[SyncRepository.baseVersionField],
      base,
    );
  });

  test('D5. Повтор неполного события снова возвращает false', () async {
    final event = account(101, 10)..remove('action_type');
    expect(await sync.processAction(event), isFalse);
    expect(await sync.processAction(event), isFalse);
    expect(await cursor(), isNull);
  });

  test('D6. HTTP-курсор останавливается на неполном событии', () async {
    await seedAccount();
    await replay(101, [account(101, 20)..remove('action_type')]);
    expect(
      (await cache.getRecord(OfflineCollections.account, '7'))?['location_id'],
      10,
    );
    expect(await cursor(), isNull);
  });

  test('D7. Поздняя HTTP-страница сохраняет курсор и более новый ЛС', () async {
    await seedAccount();
    await replay(
      101,
      [account(101, 20)],
      whileLoading: () async {
        await sync.processAction(account(102, 30));
      },
    );
    expect(sync.lastWSActionLogId, 102);
    expect(await cursor(), 102);
    expect(await repo.getSyncCursor(SyncService.replayKey), 101);
    expect(
      (await cache.getRecord(OfflineCollections.account, '7'))?['location_id'],
      30,
    );
  });

  test('D8. Запрос ACK поступает после применения события', () async {
    await seedAccount();
    await sync.start();
    ws.input.add({
      'type': 'action_sync',
      'msg_id': 'm1',
      'data': account(101, 20),
    });
    expect(ws.ackRequests, isEmpty);
    // Reserve ordering synchronously. ACK still waits for the Drift commit.
    expect(sync.started, isTrue);
    expect(
      await sync.applied.future.timeout(const Duration(seconds: 5)),
      isTrue,
    );
    expect(await cursor(), 101);
    expect(ws.ackRequests, ['m1']);
  });

  test('D9. Ошибка разбора тела инцидента останавливает курсор', () async {
    await replay(101, [
      {
        'id': 101,
        'entity_type': 'incident',
        'entity_id': '5',
        'action_type': 'create',
        'entity_data': {
          'id': {'unexpected': true},
        },
      },
    ]);
    expect(await db.select(db.incidents).get(), isEmpty);
    expect(await cursor(), isNull);
  });

  test('Занятый архив не задерживает создание и правку инцидента по WS', () async {
    await cache.markWarmed('payment_documents');
    final started = Completer<void>();
    final release = Completer<void>();
    final dio = container.read(dioProvider);
    dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) async {
      if (options.path == '/payment-documents/') {
        started.complete();
        await release.future;
      }
      handler.next(options);
    }));
    server.on('GET', '/api/v1/payment-documents/', (_) => const FakeReply(200, {'items': []}));
    await sync.start();
    void deliver(int id, String type, String action) {
      ws.input.add({
        'type': 'action_sync',
        'msg_id': 'm$id',
        'data': {
          'id': id,
          'action_type': action,
          'entity_type': type,
          'entity_id': type == 'incident' ? 5 : 0,
          if (type == 'incident') 'entity_data': {'id': 5, 'title': 'Версия $id'},
        },
      });
    }

    final bus = container.read(realtimeEventBusProvider);
    final documentsDone = bus.onEntity('payment_document').first;
    deliver(101, 'payment_document', 'reload');
    await started.future.timeout(const Duration(seconds: 3));
    try {
      final incidentDone = bus.onEntity('incident').take(2).toList();
      deliver(102, 'incident', 'create');
      deliver(103, 'incident', 'update');
      await incidentDone.timeout(const Duration(seconds: 3));
      expect((await repo.watchAllIncidents().first).single.title, 'Версия 103');
      expect(ws.ackRequests, ['m102', 'm103']);
      expect(await repo.getSyncCursor(SyncService.replayKey), 0);
    } finally {
      release.complete();
      await documentsDone.timeout(const Duration(seconds: 3));
    }
    expect(await cursor(), 103);
    expect(ws.ackRequests, ['m102', 'm103', 'm101']);
  });

  test('Маркер ГИС без v3 обновляет ЛС и сохраняет локальный архив', () async {
    await seedAccount();
    await cache.putRecords('payment_document', [
      const OfflineRecord('9', {
        'id': 9, 'account_id': 7, 'location_id': 10, 'account_number': ' ', 'ownership_share': '1/2',
      }, parentId: 7),
    ]);
    server.on('GET', '/api/v1/accounts/', (_) => const FakeReply(200, [
      {'id': 7, 'location_id': 10, 'phone': '123', 'account_number': 'ACC-7'},
    ]));
    await replay(101, [
      {
        'id': 101,
        'entity_type': 'account',
        'action_type': 'reload',
        'entity_id': 0,
        'changes': {'gis_appeal_import': true},
      },
    ]);
    expect((await cache.getRecord('account', '7'))?['phone'], '123');
    expect(await cache.getRecord('payment_document', '9'), isNotNull);
    expect(server.calls, ['GET /api/v1/sync/status', 'GET /api/v1/accounts/']);
  });

  test('Широкий пакет без ID обновляет журнал и документы только перенесённого ЛС', () async {
    await seedAccount();
    await cache.putRecords('payment_document', [
      for (final id in [7, 8])
        OfflineRecord('$id', {'id': id, 'account_id': id, 'location_id': 10}, parentId: id),
    ]);
    server.on('GET', '/api/v1/accounts/', (_) => const FakeReply(200, [
      {'id': 7, 'location_id': 10, 'phone': '123'},
      {'id': 8, 'location_id': 11},
    ]));
    server.on('GET', '/api/v1/incidents/', (_) => const FakeReply(200, [{'id': 42}]));
    server.on('GET', '/api/v1/payment-documents/', (_) => const FakeReply(200, {
      'items': [{'id': 8, 'account_id': 8, 'location_id': 11}],
    }));
    await sync.applyCommittedScopes({'account', 'incident'}, recovery: false);
    final requests = server.requests.where((r) => r.path == '/payment-documents/');
    expect(requests.single.queryParameters['account_id'], 8);
    expect((await cache.getRecord('payment_document', '7'))?['location_id'], 10);
    expect((await cache.getRecord('payment_document', '8'))?['location_id'], 11);
    expect((await db.select(db.incidents).getSingle()).backendId, 42);
  });

  test('Явное изменение ПД в общем пакете сохраняет сверку платёжного архива', () async {
    await cache.markWarmed('payment_documents');
    server.on('GET', '/api/v1/incidents/', (_) => const FakeReply(200, []));
    server.on('GET', '/api/v1/payment-documents/', (_) => const FakeReply(200, {
      'items': [{'id': 8, 'account_id': 8, 'total_paid': 17}],
    }));
    await sync.applyCommittedScopes({'account', 'incident', 'payment_document'}, recovery: true);
    expect((await cache.getRecord('payment_document', '8'))?['total_paid'], 17);
  });

  test('Событие v3 не обходит ожидающую смену прав из action_sync', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    await cache.markWarmed('payment_documents');
    container.read(dioProvider).interceptors.add(InterceptorsWrapper(onRequest: (options, handler) async {
      if (options.path == '/payment-documents/') {
        started.complete();
        await release.future;
      }
      handler.next(options);
    }));
    server.on('GET', '/api/v1/payment-documents/', (_) => const FakeReply(200, {'items': []}));
    server.on('GET', '/api/v1/incidents/5', (_) => const FakeReply(200, {'id': 5}));
    final events = <String>[];
    final sub = container.read(realtimeEventBusProvider).all.listen((e) => events.add(e.entityType));
    addTearDown(sub.cancel);
    await sync.start();
    ws.input.add({
      'type': 'action_sync',
      'data': {'id': 101, 'entity_type': 'payment_document', 'entity_id': 0, 'action_type': 'reload'},
    });
    await started.future.timeout(const Duration(seconds: 3));
    ws.input.add({
      'type': 'action_sync',
      'data': {'id': 102, 'entity_type': 'user_permission', 'entity_id': 1, 'action_type': 'update'},
    });
    final applied = sync.applyCommittedScopes(
      {'incident'},
      entityIds: {'incident': {'5'}},
      actionHead: 102,
      recovery: false,
    );
    release.complete();
    await applied.timeout(const Duration(seconds: 3));
    await Future<void>.delayed(Duration.zero);
    expect(events, ['payment_document', 'user_permission', 'incident']);
  });

  test(
    'Удаление защищено от запоздалой страницы даже после смены исполнителя',
    () async {
      await seedAccount();
      expect(
        await sync.processAction(account(103, 10, action: 'delete')),
        isTrue,
      );
      final second = DataSyncService(container.read(_ref), repo, ws, device);
      addTearDown(second.dispose);
      expect(
        await second.processAction(account(101, 20, action: 'create')),
        isTrue,
      );
      expect(await cache.getRecord(OfflineCollections.account, '7'), isNull);
    },
  );

  test(
    'Ошибка WS запрашивает восстановление, повтор с тем же msg_id применяется',
    () async {
      await seedAccount();
      await sync.start();
      final missed = sync.recoveryRequests.first;
      ws.input.add({
        'type': 'action_sync',
        'msg_id': 'm2',
        'data': account(100, 10)..remove('action_type'),
      });
      await missed.timeout(const Duration(seconds: 3));
      expect(ws.ackRequests, isEmpty);
      ws.input.add({
        'type': 'action_sync',
        'msg_id': 'm2',
        'data': account(100, 20),
      });
      final done = sync.recoveryRequests.first;
      ws.input.add({'type': 'action_sync', 'msg_id': 'm3', 'data': {}});
      await done.timeout(const Duration(seconds: 3));
      expect(ws.ackRequests, ['m2']);
      expect(await countAt(20), 1);
    },
  );

  test('Проекция и версия откатываются при отказе записи в Drift', () async {
    await seedAccount();
    await db.customStatement(
      "CREATE TRIGGER reject_cursor BEFORE INSERT ON sync_metadata BEGIN SELECT RAISE(ABORT, 'retry'); END",
    );
    expect(await sync.processAction(account(101, 20)), isFalse);
    expect(await countAt(10), 1);
    await db.customStatement("DROP TRIGGER reject_cursor");
    expect(await sync.processAction(account(101, 20)), isTrue);
    expect(await countAt(20), 1);
  });

  test('Ответ GET до события не возвращает устаревшие данные в кэш', () async {
    await seedAccount();
    final token = cache.version('/accounts/7');
    await sync.processAction(account(102, 30));
    final written = await cache.saveIfCurrent(
      '/accounts/7',
      token,
      seedAccount,
    );
    expect(written, isFalse);
    expect(await countAt(30), 1);
  });
  test(
    'v3 обновляет только выбранный ЛС, затем публикует reload, опоздавшая v2 не откатывает',
    () async {
      await seedAccount();
      await cache.putHttp('docs', '/payment-documents/', '[]', 200);
      server.on(
        'GET',
        '/api/v1/accounts/7',
        (_) => const FakeReply(200, {'id': 7, 'location_id': 40}),
      );
      final signal = container.read(realtimeEventBusProvider).all.first;
      await sync.applyCommittedScopes(
        {'account'},
        recovery: false,
        entityIds: {
          'account': {'7'},
        },
      );
      final reload = await signal;
      expect(reload.entityType, 'account');
      expect(reload.affectedScopes, ['account']);
      expect(reload.isBulkReload, isTrue);
      expect(server.calls, [
        'GET /api/v1/sync/status',
        'GET /api/v1/accounts/7',
      ]);
      expect(await cache.getHttp('docs'), isNull);
      expect(await countAt(40), 1);
      await sync.processAction(account(102, 20));
      expect(await countAt(40), 1);
      await sync.processAction(account(104, 20));
      expect(await countAt(20), 1);
    },
  );

  test(
    'v3 не блокируется на недоступной карточке, но не подтверждает тайм-аут',
    () async {
      await seedAccount();
      await cache.markWarmed('accounts');
      server.on('GET', '/api/v1/accounts/7', (_) => const FakeReply(403));
      server.on(
        'GET',
        '/api/v1/accounts/8',
        (_) => const FakeReply(200, {'id': 8, 'location_id': 50}),
      );
      await sync.applyCommittedScopes(
        {'account'},
        recovery: true,
        entityIds: {
          'account': {'7', '8'},
        },
      );
      expect(await countAt(10), 0);
      expect(await countAt(50), 1);
      server.on('GET', '/api/v1/accounts/8', (_) => const FakeReply.offline());
      await expectLater(
        sync.applyCommittedScopes(
          {'account'},
          recovery: true,
          entityIds: {
            'account': {'8'},
          },
        ),
        throwsA(isA<DioException>()),
      );
      expect(await countAt(50), 1);
      server.on('GET', '/api/v1/accounts/8', (_) => const FakeReply(404));
      await sync.applyCommittedScopes(
        {'account'},
        recovery: true,
        entityIds: {
          'account': {'8'},
        },
      );
      expect(await countAt(50), 0);
    },
  );

  test(
    'v3 запрет чтения снимает локальную копию справочника без запроса',
    () async {
      await cache.putRecords('user', [
        const OfflineRecord('1', {'id': 1}),
      ]);
      await sync.applyCommittedScopes({'user'}, recovery: true);
      expect(server.calls, isNot(contains('GET /api/v1/users/')));
      expect(await cache.getRecord('user', '1'), isNull);
    },
  );

  test(
    'v3 удаление ПД восстанавливает предыдущий период для того же ЛС',
    () async {
      await cache.putRecords('payment_document', [
        const OfflineRecord('32', {'id': 32, 'account_id': 7}, parentId: 7),
        const OfflineRecord('33', {'id': 33, 'account_id': 8}, parentId: 8),
      ]);
      server.on(
        'GET',
        '/api/v1/payment-documents/32',
        (_) => const FakeReply(404),
      );
      server.on('GET', '/api/v1/payment-documents/', (request) {
        expect(request.queryParameters['account_id'], 7);
        expect(request.queryParameters['latest_only'], true);
        return const FakeReply(200, {
          'items': [
            {'id': 31, 'account_id': 7},
          ],
        });
      });
      await sync.applyCommittedScopes(
        {'payment_document', 'cashier_operation'},
        recovery: false,
        entityIds: {
          'payment_document': {'32'},
          'cashier_operation': {'99'},
        },
      );
      expect(await cache.getRecord('payment_document', '32'), isNull);
      expect(await cache.getRecord('payment_document', '33'), isNotNull);
      expect(await cache.getRecord('payment_document', '31'), isNotNull);
      expect(server.calls.where((call) => call.contains('/99')), isEmpty);
    },
  );

  test(
    'v3 прерванный прогрев не заменяет старые записи первой страницей',
    () async {
      await seedAccount();
      server.on('GET', '/api/v1/accounts/', (request) {
        if (request.queryParameters['skip'] != 0) return const FakeReply(503);
        return FakeReply(
          200,
          List.generate(1000, (index) => {'id': index + 1, 'location_id': 70}),
        );
      });
      await expectLater(
        sync.applyCommittedScopes({'account'}, recovery: true),
        throwsA(isA<DioException>()),
      );
      expect(await countAt(10), 1);
      expect(await countAt(70), 0);
      expect((await db.select(db.cachedRecords).get()).length, 1);
      server.on('GET', '/api/v1/accounts/', (_) => const FakeReply(200, []));
      await sync.applyCommittedScopes({'account'}, recovery: true);
      expect(await cache.hasCollection('account'), isTrue);
      expect(await countAt(10), 0);
    },
  );

  test(
    'v3 полная сверка оставляет временные объекты и неотправленные правки',
    () async {
      await seedAccount();
      await cache.putRecords('account', [
        const OfflineRecord('-1', {'id': -1, 'location_id': 10}, parentId: 10),
        const OfflineRecord('8', {'id': 8, 'location_id': 11}, parentId: 11),
      ]);
      await repo.enqueueChange(
        entityType: 'account',
        entityId: 7,
        actionType: 'update',
        payload: {'location_id': 10},
      );
      server.on(
        'GET',
        '/api/v1/accounts/',
        (_) => const FakeReply(200, [
          {'id': 7, 'location_id': 15},
        ]),
      );
      await sync.applyCommittedScopes({'system'}, recovery: true);
      expect(await countAt(10), 2);
      expect(await countAt(11), 0);
      expect(await countAt(15), 0);
      expect(await repo.getPendingChanges(), hasLength(1));
    },
  );

  test(
    'v3 снимок чата удаляет только серверные сообщения и защищён от старой страницы',
    () async {
      final comment = {
        'id': 10,
        'incident_id': 7,
        'text': 'старое',
        'created_at': '2026-01-01T12:12:12Z',
      };
      await repo.upsertComments(7, [
        IncidentComment.fromJson(comment),
        IncidentComment.fromJson({...comment, 'id': -1}),
      ]);
      await repo.saveChatSyncedAt(7, DateTime.now());
      server.on(
        'GET',
        '/api/v1/incidents/7/comments/',
        (_) => FakeReply(200, [
          {...comment, 'id': 12},
        ]),
      );
      await sync.applyCommittedScopes({'incident_comment'}, recovery: true);
      await sync.processAction({
        'id': 102,
        'entity_type': 'incident_comment',
        'entity_id': '10',
        'action_type': 'create',
        'entity_data': comment,
      });
      expect(
        (await db.select(db.incidentComments).get())
            .map((c) => c.backendId)
            .toSet(),
        {-1, 12},
      );
    },
  );

  test(
    'Инциденты загружаются до конца и сверяются после последней страницы',
    () async {
      server.on('GET', '/api/v1/incidents/', (request) {
        final skip = request.queryParameters['skip'] as int;
        return FakeReply(
          200,
          List.generate(skip == 0 ? 1000 : 1, (i) => {'id': skip + i + 1}),
        );
      });
      final rows = await container
          .read(incidentServiceProvider)
          .getAllIncidents();
      expect(rows, hasLength(1001));
      expect(server.calls, hasLength(2));
      expect(await db.select(db.incidents).get(), hasLength(1001));
    },
  );

  test(
    'Поздний одиночный GET и 404 не меняют более новый результат WS',
    () async {
      final dio = container.read(dioProvider);
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) async {
            await sync.processAction({
              'id': 100,
              'entity_type': 'incident',
              'entity_id': '5',
              'action_type': 'update',
              'entity_data': {'id': 5, 'title': 'новее'},
            });
            handler.next(options);
          },
        ),
      );
      server.on('GET', '/api/v1/incidents/5', (_) => const FakeReply(404));
      await expectLater(
        container.read(incidentServiceProvider).getIncident(5),
        throwsA(isA<DioException>()),
      );
      expect((await db.select(db.incidents).get()).single.backendId, 5);
    },
  );

  testWidgets(
    'Конфликт сравнивается на экране и повторяется только с проверенной версией',
    (tester) async {
      const version = '2026-01-01T00:00:00.826534Z';
      final row = await tester.runAsync(() async {
        await repo.enqueueChange(
          entityType: 'account',
          entityId: 7,
          actionType: 'update',
          payload: {'fio': 'Моя фамилия', '_idem': 'old'},
          baseVersion: '2025-01-01T00:00:00Z',
        );
        final item = (await repo.getPendingChanges()).single;
        await repo.updatePendingStatus(item.id, 'conflict');
        expect(await repo.retryPendingChange(item.id), isFalse);
        return repo.getPendingChangeById(item.id);
      });
      server.on(
        'GET',
        '/api/v1/accounts/7',
        (_) => const FakeReply(200, {
          'id': 7,
          'fio': 'Текущая фамилия',
          'updated_at': version,
        }),
      );
      late Future<bool> result;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => TextButton(
                  onPressed: () {
                    result = retryWithConflictReview(context, ref, row!);
                  },
                  child: const Text('Сравнить'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Сравнить'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Текущая фамилия'), findsOneWidget);
      expect(find.textContaining('Моя фамилия'), findsOneWidget);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(await result, isFalse);
      await tester.tap(find.text('Сравнить'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Применить мою правку'));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        expect(await result, isTrue);
        final payload = SyncRepository.decodePayload(
          (await repo.getPendingChanges()).single,
        );
        expect(payload['_base'], version);
        expect(payload['_idem'], isNot('old'));
      });
    },
  );

  test(
    'v3 восстановление смены эпохи сбрасывает старые маркеры ActionLog',
    () async {
      await seedAccount();
      await sync.processAction(account(900, 80));
      server.on(
        'GET',
        '/api/v1/accounts/',
        (_) => const FakeReply(200, [
          {'id': 7, 'location_id': 10},
        ]),
      );
      await sync.applyCommittedScopes({'system'}, recovery: true);
      expect(await countAt(10), 1);
      expect(await cursor(), 103);
      expect(await repo.getSyncCursor(SyncService.replayKey), 103);
      await sync.processAction(account(104, 30));
      expect(await countAt(30), 1);
    },
  );

  test(
    'v3 снимок дома и котельной убирает последнюю фотографию после разрыва',
    () async {
      final row = {
        'id': 10,
        'address': 'Объект',
        'name': 'Дом',
        'latitude': 55.0,
        'longitude': 37.0,
        'created_at': '2026-01-01T00:00:00Z',
        'photos': <Map<String, dynamic>>[
          {'id': 26, 'url': 'a.jpg'},
        ],
      };
      for (final path in ['/api/v1/locations/10', '/api/v1/boiler-houses/10']) {
        server.on('GET', path, (_) => FakeReply(200, row));
      }
      Future<void> load() => sync.applyCommittedScopes(
        {
          'saved_location',
          'saved_location_photo',
          'boiler_house',
          'boiler_house_photo',
        },
        recovery: true,
        entityIds: {
          'saved_location': {'10'},
          'boiler_house': {'10'},
        },
      );
      await load();
      expect((await repo.watchHousePhotos(10).first).single.id, 26);
      expect((await repo.watchBoilerPhotos(10).first).single.id, 26);
      row['photos'] = <Map<String, dynamic>>[];
      await load();
      await sync.processAction({
        'id': 102,
        'entity_type': 'saved_location_photo',
        'entity_id': '26',
        'action_type': 'create',
        'entity_data': {'id': 26, 'url': 'a.jpg', 'entity_id': 10},
      });
      expect(await repo.watchHousePhotos(10).first, isEmpty);
      expect(await repo.watchBoilerPhotos(10).first, isEmpty);
    },
  );

  test('Кэш при ответе GET дома сохраняет локальный перенос ЛС', () async {
    await seedAccount();
    await repo.enqueueChange(
      entityType: 'account',
      entityId: 7,
      actionType: 'update',
      payload: {'location_id': 10},
    );
    await OfflineResolver.absorb(cache, '/accounts', {'location_id': '10'}, []);
    await OfflineResolver.absorb(cache, '/accounts/7', {}, {
      'id': 7,
      'location_id': 20,
    });
    expect(await countAt(10), 1);
    expect(await countAt(20), 0);
  });

  test(
    'Сводка оборудования не перезаписывает слоты с локальной правкой',
    () async {
      const local = BoilerEquipmentUnitModel(
        id: 51,
        localUuid: 'unit',
        boilerHouseId: 12,
        unitType: 'boiler',
        name: 'Моё',
      );
      const remote = BoilerEquipmentUnitModel(
        id: 51,
        localUuid: 'unit',
        boilerHouseId: 12,
        unitType: 'boiler',
        name: 'Чужое',
      );
      await repo.saveEquipmentUnitOffline(local);
      await repo.upsertBoilerHouseEquipmentSummary(
        const BoilerHouseEquipmentSummaryModel(
          boilerHouseId: 12,
          units: [remote],
        ),
      );
      await repo.deleteEquipmentUnitByBackendId(51);
      final unit = (await db.select(db.boilerEquipmentUnitsLocal).get()).single;
      expect(unit.name, 'Моё');
      expect(unit.syncStatus, 'pending');
    },
  );

  test(
    'Смена прав очищает недоступные ЛС и повторно загружает их после возврата доступа',
    () async {
      await seedAccount();
      final permissions =
          container.read(permissionStateProvider.notifier) as _Permissions;
      permissions.accountAccess(false);
      await sync.applyCommittedScopes({'user_permission'}, recovery: false);
      expect(await cache.getRecord('account', '7'), isNull);
      expect(server.calls, isNot(contains('GET /api/v1/accounts/')));
      permissions.accountAccess(true);
      server.on(
        'GET',
        '/api/v1/accounts/',
        (_) => const FakeReply(200, [
          {'id': 7, 'location_id': 23},
        ]),
      );
      await sync.applyCommittedScopes({'user_permission'}, recovery: false);
      expect(await countAt(23), 1);
      await sync.applyCommittedScopes({'user_permission'}, recovery: false);
      expect(
        server.calls.where((c) => c == 'GET /api/v1/accounts/'),
        hasLength(1),
      );
    },
  );
}
