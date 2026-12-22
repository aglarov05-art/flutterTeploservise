import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/database/offline_identity.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/map_providers.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/data_sync_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/services/sync_service.dart';

class _Device extends DeviceIdService {
  _Device() : super(SecureStorageService());

  @override
  Future<String> getDeviceId() async => 'test-device';
}

Map<String, dynamic> _record(int id, {int? version}) => {
  'id': id,
  'name': version == null ? 'Дом $id' : 'Дом $id (версия $version)',
  'boiler_house_id': 9,
  'title': version == null ? 'Инцидент $id' : 'Инцидент $id (версия $version)',
  'local_uuid': 'node-$id',
  'latitude': 42.9,
  'longitude': 47.5,
  'created_at': '2026-01-01T00:00:00Z',
};

void main() {
  test(
    'История новой организации не вытесняет первые снимки домов и инцидентов',
    () => _checkInitialLoad(committedScopes: false),
  );
  test(
    'Точечное обновление v3 во время входа применяется поверх первых снимков',
    () => _checkInitialLoad(committedScopes: true),
  );
}

Future<void> _checkInitialLoad({required bool committedScopes}) async {
  SharedPreferences.setMockInitialValues({});
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  final dio = Dio();
  final container = ProviderContainer(
    overrides: [
      offlineIdentityProvider.overrideWithBuild(
        (_, _) => (org: 2, user: 7, suffix: '_b', folder: 'b'),
      ),
      permissionStateProvider.overrideWithBuild(
        (_, _) => const PermissionSnapshot(
          isLoaded: true,
          permissions: {'saved_location.read': true, 'incident.read': true},
        ),
      ),
      isOfflineProvider.overrideWithValue(false),
      databaseProvider.overrideWithValue(db),
      deviceIdServiceProvider.overrideWithValue(_Device()),
      dioProvider.overrideWithValue(dio),
    ],
  );
  addTearDown(() async {
    container.dispose();
    dio.close();
    await db.close();
  });

  final started = Completer<void>();
  final pages = List.generate(3, (_) => Completer<void>());
  final snapshots = List.generate(3, (_) => Completer<void>());
  var houses = 0;
  var incidents = 0;
  var replayPages = 0;
  Future<Object> reply(RequestOptions request) async {
    switch (request.path) {
      case '/locations/count':
        return {'count': 2};
      case '/locations/':
      case '/incidents/':
        final attempt = request.path == '/locations/' ? houses++ : incidents++;
        if (houses > 0 && incidents > 0 && !started.isCompleted) {
          started.complete();
        }
        await snapshots[attempt].future;
        return [_record(42), _record(99)];
      case '/locations/99':
      case '/incidents/99':
        return _record(99, version: 3);
      case '/sync/incremental':
        final page = replayPages++;
        await pages[page].future;
        return {
          'actions': [
            for (final (i, scope) in ['saved_location', 'incident'].indexed)
              {
                'id': page * 2 + i + 1,
                'entity_type': scope,
                'action_type': 'update',
                'entity_id': '99',
                'entity_data': _record(99, version: page + 1),
                'device_id': 'other-device',
              },
          ],
          'next_sync_id': (page + 1) * 2,
          'has_more': page < pages.length - 1,
        };
      default:
        throw StateError('Unexpected request: ${request.path}');
    }
  }

  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (request, handler) async {
        final data = await reply(request);
        handler.resolve(
          Response<dynamic>(
            requestOptions: request,
            data: data,
            statusCode: 200,
          ),
        );
      },
    ),
  );

  final sync = container.read(dataSyncServiceProvider);
  await sync.start();
  final repo = container.read(syncRepositoryProvider);
  container.listen(mapDataProvider, (_, _) {});
  await started.future.timeout(const Duration(seconds: 3));
  final replay = committedScopes
      ? sync.applyCommittedScopes(
          {'saved_location', 'incident'},
          recovery: false,
          entityIds: const {
            'saved_location': {'99'},
            'incident': {'99'},
          },
          actionHead: 6,
        )
      : container.read(syncServiceProvider).incrementalSync();
  // В каждой попытке страница истории приходит между началом и концом GET.
  // Внутрипроцессный Drift и Dio завершаются на очереди событий без сети.
  for (var i = 0; i < pages.length; i++) {
    pages[i].complete();
    await pumpEventQueue();
    snapshots[i].complete();
    await pumpEventQueue();
  }
  await replay.timeout(const Duration(seconds: 3));
  await container.pump();
  final state = container.read(mapDataProvider);
  if (committedScopes) {
    expect(await repo.getSyncCursor('realtime:row:saved_location:99'), 6);
    expect(await repo.getSyncCursor('realtime:row:incident:99'), 6);
  } else {
    expect(await repo.getSyncCursor(SyncService.replayKey), 6);
  }
  expect(
    state.error,
    isNull,
    reason: 'GET домов: $houses, инцидентов: $incidents',
  );
  expect(repo.hasInstalledSnapshot('saved_location'), isTrue);
  expect(repo.hasInstalledSnapshot('incident'), isTrue);
  expect(houses, 1);
  expect(incidents, 1);
  expect(state.isLoading, isFalse);
  expect(
    state.locations.map((row) => row.name),
    unorderedEquals(['Дом 42', 'Дом 99 (версия 3)']),
  );
  expect(
    state.incidents.map((row) => row.title),
    unorderedEquals(['Инцидент 42', 'Инцидент 99 (версия 3)']),
  );
}
