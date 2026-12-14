import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/boiler_house_models.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/boiler_house_service.dart';
import 'package:teploservice_flutter/services/location_service.dart';
import 'package:teploservice_flutter/services/management_company_service.dart';

void main() {
  late Dio dio;
  late SyncRepository repo;
  late LocationService locations;
  setUp(() {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    dio = Dio();
    addTearDown(dio.close);
    repo = SyncRepository(db);
    locations = LocationService(dio, repo);
  });

  test(
    'Directory counters accept the API count envelope and omit absent filters',
    () async {
      final calls = <RequestOptions>[];
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            calls.add(request);
            handler.resolve(
              Response(requestOptions: request, data: {'count': calls.length}),
            );
          },
        ),
      );
      expect(await locations.countSavedLocations(), 1);
      expect(await locations.countAccounts(), 2);
      expect(calls.last.queryParameters, isNot(contains('location_id')));
      expect(await locations.countAccounts(locationId: 25), 3);
      expect(calls.last.queryParameters['location_id'], 25);
      expect(await BoilerHouseService(dio, repo).countBoilerHouses(), 4);
      expect(await ManagementCompanyService(dio).countManagementCompanies(), 5);
      expect(calls.map((c) => c.path), [
        '/locations/count',
        '/accounts/count',
        '/accounts/count',
        '/boiler-houses/count',
        '/management-companies/count',
      ]);
    },
  );

  test(
    'House UUID lookup uses the registered route and decodes the UUID',
    () async {
      const uuid = '97aafe69-4d9b-45ce-a938-19c48af79a53';
      late String path;
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            path = request.path;
            handler.resolve(
              Response(
                requestOptions: request,
                data: {
                  'id': 10,
                  'name': 'Дом',
                  'latitude': 42,
                  'longitude': 47,
                  'location_uuid': uuid,
                  'created_at': '2026-12-01T12:00:00Z',
                },
              ),
            );
          },
        ),
      );
      final house = await locations.getSavedLocationByUUID(uuid);
      expect(path, '/locations/by-uuid/$uuid');
      expect(house.locationUUID, uuid);
    },
  );

  test('Legacy cached keys round-trip to canonical API field names', () {
    final update = SavedLocationUpdate.fromJson({
      'location_u_u_i_d': 'old',
      'fias_a_o_guid': 'address',
    });
    expect(update.toJson(), {
      'location_uuid': 'old',
      'fias_ao_guid': 'address',
    });
    final boiler = BoilerHouseCreate.fromJson({
      'address': 'Котельная',
      'latitude': 42,
      'longitude': 47,
      'boiler_house_u_u_i_d': 'obsolete',
      'boiler_house_uuid': 'current',
    });
    expect(boiler.boilerHouseUUID, 'current');
    expect(boiler.toJson()['boiler_house_uuid'], 'current');
    expect(boiler.toJson(), isNot(contains('boiler_house_u_u_i_d')));
  });
}
