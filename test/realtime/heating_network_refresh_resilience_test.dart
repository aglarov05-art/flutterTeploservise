import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/heating_network_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/data_sync_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import '../offline/fake_adapter.dart';

final _refProvider = Provider<Ref>((ref) => ref);

class _Permissions extends PermissionStateNotifier {
  void setNetworkRead(bool allowed) {
    state = state.copyWith(
      permissions: {
        ...state.permissions,
        PermissionKey.heatingNetworkRead: allowed,
      },
    );
  }

  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    isLoaded: true,
    permissions: {PermissionKey.heatingNetworkRead: true},
  );
}

class _Device extends DeviceIdService {
  _Device() : super(SecureStorageService());

  @override
  Future<String> getDeviceId() async => 'test-device';
}

void main() {
  const startNode = NetworkNodeModel(
    localUuid: 'uuid-bh-14a1',
    backendId: 101,
    nodeType: NetworkNodeType.boilerHouse,
    name: 'Котельная Имама Шамиля, 14А/1',
    boilerHouseId: 14,
    latitude: 42.96800,
    longitude: 47.49800,
    updatedAt: '2026-12-18T10:00:00Z',
  );
  const endNode = NetworkNodeModel(
    localUuid: 'uuid-house-14',
    backendId: 102,
    nodeType: NetworkNodeType.buildingEntry,
    name: 'Ввод Имама Шамиля, 14',
    boilerHouseId: 14,
    locationId: 140,
    latitude: 42.96850,
    longitude: 47.49865,
    updatedAt: '2026-12-18T10:00:00Z',
  );
  const segment38 = PipeSegmentModel(
    localUuid: 'uuid-seg-38',
    backendId: 38,
    boilerHouseId: 14,
    startNodeId: 101,
    endNodeId: 102,
    startNodeLocalUuid: 'uuid-bh-14a1',
    endNodeLocalUuid: 'uuid-house-14',
    name: 'Участок №38',
    coordinates: [
      LatLng(42.96800, 47.49800),
      LatLng(42.96812, 47.49816),
      LatLng(42.96825, 47.49830),
      LatLng(42.96839, 47.49848),
      LatLng(42.96850, 47.49865),
    ],
    calculatedLengthM: 79.57,
    pipeCount: 2,
    dnSupplyMm: 150,
    material: PipeMaterial.steelWelded,
    insulationType: InsulationType.ppuPe,
    isDraft: false,
    updatedAt: '2026-12-18T10:00:00Z',
  );

  late AppDatabase db;
  late FakeAdapter server;
  late Dio dio;
  late ProviderContainer container;
  late SyncRepository repo;
  late RealtimeService ws;
  late DataSyncService sync;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    server = FakeAdapter();
    server.on(
      'GET',
      '/api/v1/sync/status',
      (_) => const FakeReply(200, {'last_action_id': 200}),
    );
    dio = fakeDio(server);
    final device = _Device();
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        dioProvider.overrideWithValue(dio),
        deviceIdServiceProvider.overrideWithValue(device),
        permissionStateProvider.overrideWith(_Permissions.new),
      ],
    );
    repo = container.read(syncRepositoryProvider);
    ws = RealtimeService(SecureStorageService(), device);
    sync = DataSyncService(container.read(_refProvider), repo, ws, device);

    await repo.upsertServerNetworkGraph(
      [startNode, endNode],
      [segment38],
      reconcileMissing: true,
    );
  });

  tearDown(() async {
    sync.dispose();
    ws.dispose();
    container.dispose();
    dio.close(force: true);
    await db.close();
  });

  test(
    'Успешный 200 при refreshNetwork сохраняет актуальный граф без ложной очистки',
    () async {
      server.on(
        'GET',
        '/api/v1/heating-network/full',
        (_) => FakeReply(200, {
          'nodes': [
            {
              'id': 101,
              'local_uuid': startNode.localUuid,
              'node_type': 'boiler_house',
              'name': startNode.name,
              'boiler_house_id': 14,
              'latitude': startNode.latitude,
              'longitude': startNode.longitude,
              'valves': const [],
              'updated_at': startNode.updatedAt,
            },
            {
              'id': 102,
              'local_uuid': endNode.localUuid,
              'node_type': 'building_entry',
              'name': endNode.name,
              'boiler_house_id': 14,
              'location_id': 140,
              'latitude': endNode.latitude,
              'longitude': endNode.longitude,
              'valves': const [],
              'updated_at': endNode.updatedAt,
            },
          ],
          'segments': [
            {
              'id': 38,
              'local_uuid': segment38.localUuid,
              'boiler_house_id': 14,
              'start_node_id': 101,
              'end_node_id': 102,
              'start_node_local_uuid': startNode.localUuid,
              'end_node_local_uuid': endNode.localUuid,
              'name': segment38.name,
              'coordinates': [
                for (final pt in segment38.coordinates) [pt.latitude, pt.longitude],
              ],
              'calculated_length_m': 79.57,
              'network_role': 'branch',
              'contour': 'heating',
              'pipe_count': 2,
              'dn_supply_mm': 150,
              'material': 'steel_welded',
              'insulation_type': 'ppu_pe',
              'laying_method': 'channelless',
              'is_draft': false,
              'updated_at': segment38.updatedAt,
            },
          ],
        }),
      );

      await sync.applyCommittedScopes({'pipe_segment'}, recovery: true);

      final segs = await repo.getActivePipeSegments();
      expect(segs, hasLength(1));
      expect(segs.single.backendId, 38);
      expect(segs.single.pipeCount, 2);
      expect(segs.single.coordinates, hasLength(5));
      expect(await repo.getActiveNetworkNodes(), hasLength(2));
    },
  );

  test(
    'Обрыв связи, тайм-аут и 503 при refreshNetwork сохраняют последнюю загруженную карту',
    () async {
      // 1. Обрыв связи
      server.on('GET', '/api/v1/heating-network/full', (_) => const FakeReply.offline());
      await expectLater(
        sync.applyCommittedScopes({'pipe_segment'}, recovery: true),
        throwsA(isA<DioException>()),
      );
      expect((await repo.getActivePipeSegments()).single.backendId, 38);
      expect(await repo.getActiveNetworkNodes(), hasLength(2));

      // 2. Временная недоступность сервера (503)
      server.on('GET', '/api/v1/heating-network/full', (_) => const FakeReply(503));
      await expectLater(
        sync.applyCommittedScopes({'pipe_segment'}, recovery: true),
        throwsA(isA<DioException>()),
      );
      expect((await repo.getActivePipeSegments()).single.backendId, 38);

      // 3. Тайм-аут чтения
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (options.path == '/heating-network/full') {
              handler.reject(
                DioException(
                  requestOptions: options,
                  type: DioExceptionType.receiveTimeout,
                  message: 'Receive timeout',
                ),
              );
              return;
            }
            handler.next(options);
          },
        ),
      );
      await expectLater(
        sync.applyCommittedScopes({'pipe_segment'}, recovery: true),
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.receiveTimeout,
          ),
        ),
      );
      expect((await repo.getActivePipeSegments()).single.backendId, 38);
      expect(await repo.getActiveNetworkNodes(), hasLength(2));
    },
  );

  test(
    '404 и 410 на полном эндпоинте /heating-network/full не очищают локальный граф',
    () async {
      for (final status in [404, 410]) {
        server.on(
          'GET',
          '/api/v1/heating-network/full',
          (_) => FakeReply(status, {'detail': 'route temporarily unavailable'}),
        );
        await expectLater(
          sync.applyCommittedScopes({'pipe_segment'}, recovery: true),
          throwsA(
            isA<DioException>().having(
              (e) => e.response?.statusCode,
              'statusCode',
              status,
            ),
          ),
        );
        expect(
          await repo.getActivePipeSegments(),
          hasLength(1),
          reason: 'HTTP $status on collection endpoint must not clear graph',
        );
        expect(
          await repo.getActiveNetworkNodes(),
          hasLength(2),
          reason: 'HTTP $status on collection endpoint must not clear nodes',
        );
      }
    },
  );

  test(
    'Подтверждённая потеря права heating_network.read и 403 по-прежнему очищают локальный граф',
    () async {
      // 1. 403 от сервера при refreshNetwork очищает локальный граф
      server.on(
        'GET',
        '/api/v1/heating-network/full',
        (_) => const FakeReply(403, {'detail': 'permission_denied:heating_network.read'}),
      );
      await sync.applyCommittedScopes({'pipe_segment'}, recovery: true);
      expect(await repo.getActivePipeSegments(), isEmpty);
      expect(await repo.getActiveNetworkNodes(), isEmpty);

      // 2. Потеря права в PermissionSnapshot очищает граф без HTTP-запроса
      await repo.upsertServerNetworkGraph(
        [startNode, endNode],
        [segment38],
        reconcileMissing: true,
      );
      expect(await repo.getActivePipeSegments(), hasLength(1));

      final callsBefore = server.calls.length;
      (container.read(permissionStateProvider.notifier) as _Permissions)
          .setNetworkRead(false);
      await sync.applyCommittedScopes({'user_permission'}, recovery: false);
      expect(await repo.getActivePipeSegments(), isEmpty);
      expect(await repo.getActiveNetworkNodes(), isEmpty);
      expect(
        server.calls.skip(callsBefore),
        isNot(contains('GET /api/v1/heating-network/full')),
      );
    },
  );
}
