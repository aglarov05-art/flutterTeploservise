import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/data_sync_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/services/sync_service.dart';

class _Device extends DeviceIdService {
  _Device() : super(SecureStorageService());

  @override
  Future<String> getDeviceId() async => 'test-device';
}

class _Realtime extends RealtimeService {
  _Realtime(_Device device) : super(SecureStorageService(), device);

  int subscriptions = 0;

  @override
  Stream<Map<String, dynamic>> get messages {
    subscriptions++;
    return super.messages;
  }
}

class _Repository extends SyncRepository {
  _Repository(super.db);

  bool failNextWrite = false;

  @override
  Future<void> updateSyncCursor(String key, int actionId) async {
    if (failNextWrite) {
      failNextWrite = false;
      throw StateError('Temporary write failure');
    }
    await super.updateSyncCursor(key, actionId);
  }
}

void main() {
  const key = SyncService.cursorKey;
  late AppDatabase db;
  late _Repository repo;
  late _Realtime realtime;
  late ProviderContainer container;
  late Dio dio;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = _Repository(db);
    final device = _Device();
    realtime = _Realtime(device);
    dio = Dio();
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        syncRepositoryProvider.overrideWithValue(repo),
        dioProvider.overrideWithValue(dio),
        deviceIdServiceProvider.overrideWithValue(device),
        realtimeServiceProvider.overrideWithValue(realtime),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    realtime.dispose();
    dio.close();
    await db.close();
  });

  test('A late HTTP page cannot rewind a newer WebSocket cursor', () async {
    await repo.updateSyncCursor(key, 5);
    final service = container.read(syncServiceProvider);
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) async {
          await repo.updateSyncCursor(key, 20);
          handler.resolve(
            Response(
              requestOptions: request,
              data: {'actions': [], 'next_sync_id': 10, 'has_more': false},
            ),
          );
        },
      ),
    );
    await service.incrementalSync();
    expect(await repo.getSyncCursor(key), 20);
  });

  test('Failed action stops the page and remains eligible for retry', () async {
    final sync = container.read(syncServiceProvider);
    final data = container.read(dataSyncServiceProvider);
    final cursors = <int?>[];
    await repo.updateSyncCursor(key, 5);
    repo.failNextWrite = true;
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          cursors.add(request.queryParameters['last_sync_action_id'] as int?);
          handler.resolve(
            Response(
              requestOptions: request,
              data: {
                'actions': [
                  for (final id in [6, 7])
                    {
                      'id': id,
                      'entity_type': 'tariff',
                      'action_type': 'update',
                      'entity_id': id,
                      'entity_data': {'rate': 5},
                    },
                ],
                'next_sync_id': 8,
                'has_more': false,
              },
            ),
          );
        },
      ),
    );
    await sync.incrementalSync();
    expect(await repo.getSyncCursor(key), 5);
    expect(data.lastWSActionLogId, lessThan(6));
    final store = container.read(offlineCacheStoreProvider);
    await store.putHttp('tariffs', '/tariffs/', '[]', 200);
    await sync.incrementalSync();
    expect(cursors, [5, 5]);
    expect(await repo.getSyncCursor(key), 8);
    expect(await store.getHttp('tariffs'), isNull);
  });

  test('A malformed action never becomes a successful duplicate', () async {
    final data = container.read(dataSyncServiceProvider);
    for (var i = 0; i < 2; i++) {
      expect(await data.processAction({'id': 10}), isFalse);
    }
    expect(await repo.getSyncCursor(key), isNull);
  });

  test(
    'Settings catch-up expires bot configuration and derived lists but keeps the session',
    () async {
      final store = container.read(offlineCacheStoreProvider);
      final data = container.read(dataSyncServiceProvider);
      const affected = [
        'bot/settings',
        'dialogs/8',
        'recipients',
        'monthly-report',
      ];
      for (final path in affected) {
        await store.putHttp(path, '/whatsapp/$path', '{}', 200);
      }
      await store.putHttp('session', '/whatsapp/session/status', '{}', 200);
      expect(
        await data.processAction({
          'entity_type': 'whatsapp_settings',
          'action_type': 'update',
          'entity_id': 1,
        }),
        isTrue,
      );
      for (final path in affected) {
        expect(await store.getHttp(path), isNull, reason: path);
      }
      expect(await store.getHttp('session'), isNotNull);
    },
  );

  test(
    'Campaign and proxy updates expire the affected offline responses',
    () async {
      final store = container.read(offlineCacheStoreProvider);
      final data = container.read(dataSyncServiceProvider);
      for (final path in [
        'campaigns/12',
        'recipients',
        'monthly-report',
        'session/status',
        'proxy',
      ]) {
        await store.putHttp(path, '/whatsapp/$path', '{}', 200);
      }
      await data.processAction({
        'entity_type': 'whatsapp_campaign',
        'action_type': 'update',
        'entity_id': 12,
      });
      for (final path in ['campaigns/12', 'recipients', 'monthly-report']) {
        expect(await store.getHttp(path), isNull);
      }
      expect(await store.getHttp('proxy'), isNotNull);
      await data.processAction({
        'entity_type': 'whatsapp_proxy',
        'action_type': 'update',
        'entity_id': 1,
      });
      expect(await store.getHttp('proxy'), isNull);
      expect(await store.getHttp('session/status'), isNull);
    },
  );

  test(
    'Offline catch-up restores inspections and expires equipment summaries',
    () async {
      final data = container.read(dataSyncServiceProvider);
      final store = container.read(offlineCacheStoreProvider);
      await store.putHttp('unit', '/equipment/units/5', '{}', 200);
      await store.putHttp('incident', '/incidents/2', '{}', 200);
      expect(
        await data.processAction({
          'id': 15,
          'entity_type': 'incident_equipment_defect',
          'entity_id': 1,
          'action_type': 'update',
          'entity_data': {'incident_id': 2, 'equipment_unit_id': 5},
        }),
        isTrue,
      );
      expect(await store.getHttp('unit'), isNull);
      expect(await store.getHttp('incident'), isNull);

      expect(
        await data.processAction({
          'id': 16,
          'entity_type': 'pipe_inspection',
          'entity_id': 7,
          'action_type': 'create',
          'entity_data': {
            'id': 7,
            'local_uuid': 'inspection',
            'pipe_segment_local_uuid': 'segment',
            'pipe_segment_id': 8,
            'inspection_type': 'excavation',
            'inspected_at': '2026-08-10T09:00:00Z',
            'residual_wall_percent': 70,
          },
        }),
        isTrue,
      );
      final saved = await repo.getPipeInspectionsLocal(
        pipeSegmentLocalUuid: 'segment',
      );
      expect(saved.single.backendId, 7);
      expect(saved.single.residualWallPercent, 70);
      expect(await repo.getSyncCursor(key), 16);
    },
  );

  test('Overlapping starts create only one WebSocket subscription', () async {
    final data = container.read(dataSyncServiceProvider);
    await Future.wait([data.start(), data.start()]);
    expect(realtime.subscriptions, 1);
  });

  test('Dispose during startup prevents a late subscription', () async {
    final data = container.read(dataSyncServiceProvider);
    final pending = data.start();
    data.dispose();
    await pending;
    expect(realtime.subscriptions, 0);
  });

  test('Dispose while awaiting HTTP discards the response', () async {
    final sync = container.read(syncServiceProvider);
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          sync.dispose();
          handler.resolve(
            Response(
              requestOptions: request,
              data: {'actions': [], 'next_sync_id': 42, 'has_more': false},
            ),
          );
        },
      ),
    );
    await sync.incrementalSync();
    expect(await repo.getSyncCursor(key), isNull);
  });
}
