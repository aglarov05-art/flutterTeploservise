import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/database/offline_identity.dart';
import 'package:teploservice_flutter/models/boiler_house_models.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/map_providers.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/boiler_house_service.dart';
import 'package:teploservice_flutter/services/data_sync_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/incident_service.dart';
import 'package:teploservice_flutter/services/location_service.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';

import '../offline/fake_adapter.dart';

class _StubDeviceIdService extends DeviceIdService {
  _StubDeviceIdService() : super(SecureStorageService());

  @override
  Future<String> getDeviceId() async => 'map-test-device';
}

class _CountingBoilerHouseService extends Fake implements BoilerHouseService {
  int getAllCalls = 0;

  @override
  Future<List<BoilerHouseResponse>> getAllBoilerHouses({
    bool forceRefresh = false,
  }) async {
    getAllCalls++;
    return const [];
  }
}

class _CountingLocationService extends Fake implements LocationService {
  int getAllCalls = 0;

  @override
  Future<List<SavedLocationResponse>> getAllSavedLocations({
    bool forceRefresh = false,
  }) async {
    getAllCalls++;
    return const [];
  }
}

class _CountingIncidentService extends Fake implements IncidentService {
  int getAllCalls = 0;

  @override
  Future<List<IncidentResponse>> getAllIncidents({
    int skip = 0,
    int limit = 1000,
    String? status,
  }) async {
    getAllCalls++;
    return const [];
  }
}

void main() {
  group('MapDataProvider zero HTTP-storm on WebSocket events', () {
    late AppDatabase db;
    late ProviderContainer container;
    late _CountingBoilerHouseService bhService;
    late _CountingLocationService locService;
    late _CountingIncidentService incService;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      db = AppDatabase.forTesting(NativeDatabase.memory());
      bhService = _CountingBoilerHouseService();
      locService = _CountingLocationService();
      incService = _CountingIncidentService();
      final adapter = FakeAdapter();
      adapter.on('GET', '/api/v1/heating-network/full', (_) =>
          const FakeReply(200, {'nodes': [], 'segments': []}));
      container = ProviderContainer(
        overrides: [
          offlineIdentityProvider.overrideWithBuild(
            (_, _) => (org: 1, user: 5, suffix: '_test', folder: 'test'),
          ),
          dioProvider.overrideWithValue(fakeDio(adapter)),
          databaseProvider.overrideWithValue(db),
          deviceIdServiceProvider.overrideWithValue(_StubDeviceIdService()),
          boilerHouseServiceProvider.overrideWithValue(bhService),
          locationServiceProvider.overrideWithValue(locService),
          incidentServiceProvider.overrideWithValue(incService),
          isOfflineProvider.overrideWithValue(false),
        ],
      );
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    test('При выходе карта гостя не запрашивает защищённые данные', () async {
      container.read(offlineIdentityProvider.notifier).clear();
      final sub = container.listen(mapDataProvider, (_, _) {});
      addTearDown(sub.close);
      await container.read(mapDataProvider.notifier).reconcileAfterSync();
      await db.select(db.savedLocations).get();
      await container.pump();
      expect(bhService.getAllCalls, 0);
      expect(locService.getAllCalls, 0);
      expect(incService.getAllCalls, 0);
    });

    test(
      '0 повторных GET /locations, /boiler-houses, /incidents при потоке WS-событий и живом обновлении карты из Drift',
      () async {
        // Держим провайдер карты активным (как MapScreen)
        final sub = container.listen(mapDataProvider, (_, _) {});
        addTearDown(sub.close);

        // Даём завершиться ровно 1 начальной загрузке (_fetchInitialData)
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(bhService.getAllCalls, 1, reason: 'ровно 1 начальный GET /boiler-houses');
        expect(locService.getAllCalls, 1, reason: 'ровно 1 начальный GET /locations');
        expect(incService.getAllCalls, 1, reason: 'ровно 1 начальный GET /incidents');

        final syncSvc = container.read(dataSyncServiceProvider);

        // Эмулируем лавину разнородных WS-событий:
        // 1. Новая котельная
        await syncSvc.processAction({
          'id': 1001,
          'entity_type': 'boiler_house',
          'action_type': 'create',
          'entity_id': '10',
          'device_id': 'other-device',
          'entity_data': {
            'id': 10,
            'address': 'Котельная №10',
            'latitude': 42.98,
            'longitude': 47.50,
            'created_at': '2026-06-01T10:00:00Z',
          },
        });

        // 2. Новый дом + обновление того же дома
        await syncSvc.processAction({
          'id': 1002,
          'entity_type': 'saved_location',
          'action_type': 'create',
          'entity_id': '200',
          'device_id': 'other-device',
          'entity_data': {
            'id': 200,
            'name': 'ул. Ленина, 20',
            'latitude': 42.981,
            'longitude': 47.501,
            'boiler_house_id': 10,
            'created_at': '2026-06-01T10:01:00Z',
          },
        });
        await syncSvc.processAction({
          'id': 1003,
          'entity_type': 'saved_location',
          'action_type': 'update',
          'entity_id': '200',
          'device_id': 'other-device',
          'entity_data': {
            'id': 200,
            'name': 'ул. Ленина, 20 (обновлён)',
            'latitude': 42.981,
            'longitude': 47.501,
            'boiler_house_id': 10,
            'floors': 9,
            'created_at': '2026-06-01T10:01:00Z',
          },
        });

        // 3. Активный инцидент (должен покрасить маркер котельной и дома на карте)
        await syncSvc.processAction({
          'id': 1004,
          'entity_type': 'incident',
          'action_type': 'create',
          'entity_id': '500',
          'device_id': 'other-device',
          'entity_data': {
            'id': 500,
            'title': 'Авария на трассе',
            'status': 'in_progress',
            'severity': 'critical',
            'boiler_house_id': 10,
            'affected_house_ids': [200],
            'supply_fully_stopped': true,
            'created_at': '2026-06-01T10:02:00Z',
          },
        });

        // 4. Сопутствующие WS-события фото, ЛС, ПД, тарифов, пользователей
        for (final extra in [
          {
            'id': 1005,
            'entity_type': 'saved_location_photo',
            'action_type': 'create',
            'entity_id': '701',
            'parent_id': 200,
            'location_id': 200,
            'entity_data': {
              'id': 701,
              'location_id': 200,
              'file_url': '/uploads/houses/701.jpg',
              'created_at': '2026-06-01T10:03:00Z',
            },
          },
          {
            'id': 1006,
            'entity_type': 'boiler_house_photo',
            'action_type': 'create',
            'entity_id': '801',
            'parent_id': 10,
            'entity_data': {
              'id': 801,
              'boiler_house_id': 10,
              'file_url': '/uploads/boilers/801.jpg',
              'created_at': '2026-06-01T10:03:00Z',
            },
          },
          {
            'id': 1007,
            'entity_type': 'payment_document',
            'action_type': 'update',
            'entity_id': '901',
            'entity_data': {'id': 901, 'total_charged': 3500.0},
          },
          {
            'id': 1008,
            'entity_type': 'user',
            'action_type': 'update',
            'entity_id': '7',
            'entity_data': {'id': 7, 'username': 'disp1'},
          },
        ]) {
          await syncSvc.processAction(extra);
        }

        // Ждём 500ms Drift-дебаунса + 200ms UIUpdateCoalescer в MapData
        await Future<void>.delayed(const Duration(milliseconds: 800));

        // 1. Карта реактивно получила все изменения из Drift
        final mapState = container.read(mapDataProvider);
        expect(mapState.boilerHouses.map((b) => b.id), contains(10));
        expect(
          mapState.locations.singleWhere((l) => l.id == 200).name,
          'ул. Ленина, 20 (обновлён)',
        );
        expect(mapState.boilerHouseIdsWithIncidents, contains(10));
        expect(mapState.locationIdsWithIncidents, contains(200));
        expect(mapState.colorStatusForBoilerHouse(10), 'full');
        expect(mapState.colorStatusForLocation(200), 'full');

        // 2. ГЛАВНОЕ ДОКАЗАТЕЛЬСТВО: 0 повторных HTTP-запросов (счётчики остались == 1)!
        expect(
          bhService.getAllCalls,
          1,
          reason: '0 повторных GET /boiler-houses после серии WS-событий',
        );
        expect(
          locService.getAllCalls,
          1,
          reason: '0 повторных GET /locations после серии WS-событий',
        );
        expect(
          incService.getAllCalls,
          1,
          reason: '0 повторных GET /incidents после серии WS-событий',
        );

        // 3. Даже удаление инцидента и дома по WS — всё равно 0 повторных HTTP!
        await syncSvc.processAction({
          'id': 1009,
          'entity_type': 'incident',
          'action_type': 'delete',
          'entity_id': '500',
          'device_id': 'other-device',
        });
        await syncSvc.processAction({
          'id': 1010,
          'entity_type': 'saved_location',
          'action_type': 'delete',
          'entity_id': '200',
          'device_id': 'other-device',
        });
        await Future<void>.delayed(const Duration(milliseconds: 800));

        final afterDelete = container.read(mapDataProvider);
        expect(afterDelete.locations.where((l) => l.id == 200), isEmpty);
        expect(afterDelete.boilerHouseIdsWithIncidents, isEmpty);
        expect(bhService.getAllCalls, 1);
        expect(locService.getAllCalls, 1);
        expect(incService.getAllCalls, 1);
      },
    );
  });
}
