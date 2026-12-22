import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/location_directory.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/location_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';

void main() {
  late AppDatabase db;
  late SyncRepository repo;
  late OfflineCacheStore store;
  late Dio dio;
  late LocationService service;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = SyncRepository(db, isRsoOnly: false);
    store = OfflineCacheStore(db);
    dio = Dio();
    service = LocationService(dio, repo, hasRso: false);
  });

  tearDown(() async {
    dio.close();
    await db.close();
  });

  test(
    'Доступные типы определяются по котельной и учёту снятых с баланса',
    () async {
      final calls = <RequestOptions>[];
      var counts = <String, dynamic>{
        'house_kind_counts': {'MKD': 5, 'ZHD': 1, 'BLOCK': 0, 'UNKNOWN': 2},
      };
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (r, handler) {
            calls.add(r);
            handler.resolve(Response(requestOptions: r, data: counts));
          },
        ),
      );

      expect(await service.houseKindCounts(boilerHouseId: 7), {
        HouseBuildingKind.mkd: 5,
        HouseBuildingKind.privateHouse: 1,
        HouseBuildingKind.unknown: 2,
      });
      expect(calls.single.path, '/locations/count');
      expect(calls.single.queryParameters, {
        'boiler_house_id': 7,
        'off_balance': 'exclude',
        'with_house_kind_counts': true,
      });
      expect(calls.single.extra[deferSnapshotSaveKey], isTrue);
      counts = {
        'house_kind_counts': {'BLOCK': 8},
      };
      expect(await service.houseKindCounts(boilerHouseId: 7), {
        HouseBuildingKind.block: 8,
      });
      expect(await service.houseKindCounts(assignedOnly: true), {
        HouseBuildingKind.block: 8,
      });
      expect(calls.last.queryParameters['assigned_only'], true);
      final rso = LocationService(dio, repo, hasRso: true);
      await rso.houseKindCounts(unassignedOnly: true);
      expect(calls.last.queryParameters['off_balance'], 'all');
      expect(calls.last.queryParameters['unassigned_only'], true);
      counts = {'count': 16};
      expect(await service.houseKindCounts(unassignedOnly: true), isEmpty);
      expect(calls.last.queryParameters['off_balance'], 'exclude');
    },
  );

  test(
    'Тип и адрес передаются для страницы и счётчиков, общий справочник сохраняется',
    () async {
      await repo.saveMapDirectory(const LocationDirectory(92715, {7: 10000}));
      final requests = <RequestOptions>[];
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (r, handler) {
            requests.add(r);
            final query = r.queryParameters;
            final data = r.path == '/locations/count'
                ? {
                    'count': 1,
                    'active_count': 1,
                    'boiler_counts': {'7': 1},
                    'supports_map_only': true,
                  }
                : <Map<String, dynamic>>[];
            expect(query, isNot(contains('with_revision')));
            handler.resolve(Response(requestOptions: r, data: data));
          },
        ),
      );

      for (final (kind, code) in [
        (HouseBuildingKind.mkd, 'MKD'),
        (HouseBuildingKind.privateHouse, 'ZHD'),
        (HouseBuildingKind.block, 'BLOCK'),
        (HouseBuildingKind.unknown, 'UNKNOWN'),
        (null, null),
      ]) {
        requests.clear();
        await service.searchHouses(
          q: ' Мира ',
          unassignedOnly: true,
          houseKind: kind,
        );
        await service.mapHousePage(
          boilerHouseId: 7,
          query: ' Мира ',
          houseKind: kind,
          skip: 100,
          afterId: 123,
          limit: 100,
        );
        final result = await service.directoryCounts(
          query: 'Мира',
          houseKind: kind,
        );
        expect(result?.activeCount, 1);
        expect(result?.boilerCounts, {7: 1});
        expect(requests, hasLength(3));
        expect(requests[0].queryParameters['unassigned_only'], true);
        expect(requests[1].queryParameters['boiler_house_id'], 7);
        expect(requests[1].queryParameters, isNot(contains('after_id')));
        expect(requests[1].queryParameters['skip'], 100);
        expect(requests[2].queryParameters['with_boiler_counts'], true);
        for (final request in requests) {
          expect(request.queryParameters['q'], 'Мира');
        }
        expect(await service.countSavedLocations(houseKind: kind), 1);
        for (final request in requests) {
          expect(
            request.queryParameters.containsKey('gis_house_kind'),
            code != null,
          );
          expect(request.queryParameters['gis_house_kind'], code);
        }
      }
      expect((await repo.watchMapDirectory().first)?.boilerCounts, {7: 10000});
    },
  );

  test(
    'Явная сортировка передаётся только в список, запрос и тип также в счётчик',
    () async {
      final requests = <RequestOptions>[];
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (r, handler) {
            requests.add(r);
            handler.resolve(
              Response(
                requestOptions: r,
                data: r.path == '/locations/count' ? {'count': 5} : [],
              ),
            );
          },
        ),
      );
      final kind = HouseBuildingKind.block;
      for (final (sort, code) in [
        (HouseDirectorySort.nameAsc, 'name_asc'),
        (HouseDirectorySort.nameDesc, 'name_desc'),
        (HouseDirectorySort.areaAsc, 'area_asc'),
        (HouseDirectorySort.areaDesc, 'area_desc'),
        (HouseDirectorySort.floorsAsc, 'floors_asc'),
        (HouseDirectorySort.floorsDesc, 'floors_desc'),
      ]) {
        await service.searchHouses(
          q: ' Мира ',
          houseKind: kind,
          sort: sort,
          skip: 100,
        );
        expect(requests.last.queryParameters, containsPair('house_sort', code));
        expect(requests.last.queryParameters['skip'], 100);
        expect(requests.last.queryParameters['gis_house_kind'], 'BLOCK');
        expect(requests.last.queryParameters['q'], 'Мира');
      }
      await service.searchHouses(q: 'Мира');
      expect(requests.last.queryParameters, isNot(contains('house_sort')));
      expect(
        await service.countSavedLocations(query: ' Мира ', houseKind: kind),
        5,
      );
      expect(requests.last.queryParameters, {
        'use_cache': true,
        'q': 'Мира',
        'gis_house_kind': 'BLOCK',
      });
      await service.countSavedLocations(query: '   ');
      expect(requests.last.queryParameters, {'use_cache': true});
    },
  );

  test(
    'Офлайн сортирует весь результат до пагинации, пустые характеристики идут в конец',
    () async {
      await db.customStatement('''
      INSERT INTO saved_locations(backend_id,name,gis_house_kind,total_area,floors,is_off_balance) VALUES
        (1,'Мира, Я','BLOCK',100,2,0),
        (2,'мира, А','BLOCK',200,1,0),
        (3,' МИРА, ёлка ','BLOCK',0,NULL,0),
        (4,'Мира, ЕЛКА','BLOCK',-10,-2,0),
        (5,'Мира, Бор','BLOCK',100,2,0),
        (6,'Мира, а','BLOCK',NULL,3,0),
        (7,'Мира, Жук','BLOCK',50,0,0),
        (8,'Мира, АА','MKD',1,0,0),
        (9,'Речная','BLOCK',300,6,0),
        (10,'Мира, Дом','BLOCK',500,8,1),
        (11,'alpha','MKD',0,0,0),
        (12,' Alpha ','MKD',0,0,0)
    ''');
      await db.customStatement(
        "UPDATE saved_locations SET gis_unique_number='77777-'||backend_id WHERE backend_id<=8",
      );
      dio.interceptors.add(OfflineCacheInterceptor(() => store, () => true));
      const kind = HouseBuildingKind.block;
      expect(
        await service.countSavedLocations(query: ' Мира ', houseKind: kind),
        7,
      );
      for (final (sort, ids) in [
        (HouseDirectorySort.nameAsc, [2, 6, 5, 3, 4, 7, 1]),
        (HouseDirectorySort.nameDesc, [1, 7, 3, 4, 5, 2, 6]),
        (HouseDirectorySort.areaAsc, [7, 1, 5, 2, 3, 4, 6]),
        (HouseDirectorySort.areaDesc, [2, 1, 5, 7, 3, 4, 6]),
        (HouseDirectorySort.floorsAsc, [2, 1, 5, 6, 3, 4, 7]),
        (HouseDirectorySort.floorsDesc, [6, 1, 5, 2, 3, 4, 7]),
      ]) {
        final result = <int>[];
        for (int skip = 0; skip < ids.length; skip += 3) {
          final page = await service.searchHouses(
            q: 'Мира',
            houseKind: kind,
            sort: sort,
            skip: skip,
            limit: 3,
          );
          result.addAll(page.map((house) => house.id));
        }
        expect(result, ids, reason: sort.code);
        // A numeric search normally binds extra arguments for identifier ranking.
        final byGis = await service.searchHouses(
          q: '77777',
          houseKind: kind,
          sort: sort,
        );
        expect(byGis.map((house) => house.id), ids);
      }
      final latin = await service.searchHouses(
        houseKind: HouseBuildingKind.mkd,
        sort: HouseDirectorySort.nameAsc,
      );
      expect(latin.map((house) => house.id), [11, 12, 8]);
      final directory = await store.locationResponse({
        'directory': 'true',
        'gis_house_kind': 'BLOCK',
        'q': 'Мира',
        'house_sort': 'area_desc',
        'limit': '1',
        'skip': '1',
      });
      expect((directory as List).single['id'], 1);
      await expectLater(
        store.locationResponse({'house_sort': 'name_asc', 'after_id': '1'}),
        throwsFormatException,
      );
      await expectLater(
        store.locationResponse({'house_sort': 'invalid'}),
        throwsFormatException,
      );
    },
  );

  test(
    'Старый сервер без фильтра не подмешивает другие типы в результаты',
    () async {
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (r, handler) {
            handler.resolve(
              Response(
                requestOptions: r,
                data: [
                  {
                    'id': 42,
                    'name': 'Мира, 1',
                    'latitude': 0,
                    'longitude': 0,
                    'gis_house_kind': 'MKD',
                    'created_at': '2026-01-01',
                  },
                ],
              ),
            );
          },
        ),
      );
      await expectLater(
        service.searchHouses(houseKind: HouseBuildingKind.block),
        throwsFormatException,
      );
      await expectLater(
        service.mapHousePage(
          boilerHouseId: null,
          query: '',
          houseKind: HouseBuildingKind.unknown,
          skip: 0,
          afterId: 0,
          limit: 100,
        ),
        throwsFormatException,
      );
      expect((await service.searchHouses()).single.id, 42);
    },
  );

  test(
    'Офлайн тип сочетается с адресом, котельной, балансом и неизвестными значениями',
    () async {
      await db.customStatement('''
      INSERT INTO saved_locations(backend_id,name,gis_house_kind,boiler_house_id,is_off_balance) VALUES
        (1,'Мира, 5','MKD',7,0),
        (2,'Мира, 5',' zHd ',7,0),
        (3,'Мира, 5','ZHD',8,0),
        (4,'Мира, 5','BLOCK',NULL,0),
        (5,'Мира, 5',NULL,NULL,0),
        (6,'Мира, 5','',NULL,0),
        (7,'Мира, 5','OLD',NULL,0),
        (8,'Мира, 5','ZHD',7,1),
        (9,'Строителей, 9','ZHD',7,0)
    ''');
      dio.interceptors.add(OfflineCacheInterceptor(() => store, () => true));
      expect(await service.houseKindCounts(), {
        HouseBuildingKind.mkd: 1,
        HouseBuildingKind.privateHouse: 3,
        HouseBuildingKind.block: 1,
        HouseBuildingKind.unknown: 3,
      });
      expect(await service.houseKindCounts(boilerHouseId: 7), {
        HouseBuildingKind.mkd: 1,
        HouseBuildingKind.privateHouse: 2,
      });
      expect(await service.houseKindCounts(unassignedOnly: true), {
        HouseBuildingKind.block: 1,
        HouseBuildingKind.unknown: 3,
      });
      expect(await service.houseKindCounts(boilerHouseId: 9), isEmpty);
      final grouped = await store.locationResponse({
        'with_house_kind_counts': 'true',
        'with_boiler_counts': 'true',
        'off_balance': 'all',
      }, count: true);
      expect(grouped['house_kind_counts'], {
        'MKD': 1,
        'ZHD': 4,
        'BLOCK': 1,
        'UNKNOWN': 3,
      });
      expect(grouped['boiler_counts'], {'7': 3, '8': 1});
      expect(grouped['active_count'], 8);
      final filtered = await store.locationResponse({
        'with_house_kind_counts': 'true',
        'gis_house_kind': 'UNKNOWN',
        'q': 'Мира 5',
      }, count: true);
      expect(filtered['house_kind_counts'], {'UNKNOWN': 3});
      final result = await service.directoryCounts(
        query: 'Мира 5',
        houseKind: HouseBuildingKind.privateHouse,
      );
      expect(result?.activeCount, 2);
      expect(result?.boilerCounts, {7: 1, 8: 1});
      final page = await service.mapHousePage(
        boilerHouseId: 7,
        query: 'Мира 5',
        houseKind: HouseBuildingKind.privateHouse,
        skip: 0,
        afterId: 0,
        limit: 100,
      );
      expect(page.single.id, 2);
      expect(
        (await service.searchHouses(
          houseKind: HouseBuildingKind.block,
          unassignedOnly: true,
        )).single.id,
        4,
      );
      expect(
        (await service.searchHouses(
          houseKind: HouseBuildingKind.unknown,
        )).map((h) => h.id),
        [5, 6, 7],
      );
      expect(
        await service.countSavedLocations(houseKind: HouseBuildingKind.mkd),
        1,
      );
      expect(await service.countSavedLocations(), 8);
      final empty = await service.directoryCounts(
        query: 'Строителей 9',
        houseKind: HouseBuildingKind.mkd,
      );
      expect(empty?.activeCount, 0);
      expect(empty?.boilerCounts, isEmpty);
      final directory = await store.locationResponse({
        'directory': 'true',
        'gis_house_kind': 'ZHD',
        'limit': '1',
        'skip': '1',
      });
      expect((directory as List).single['id'], 3);
      await db.customStatement(
        "UPDATE saved_locations SET gis_house_kind='ZHD' WHERE backend_id=1",
      );
      expect(await service.houseKindCounts(boilerHouseId: 7), {
        HouseBuildingKind.privateHouse: 3,
      });
    },
  );

  test(
    'Офлайн 92 715 домов, фильтр применяется до разбиения на страницы',
    () async {
      await db.customStatement('''
      WITH RECURSIVE seq(id) AS (
        SELECT 1 UNION ALL SELECT id+1 FROM seq WHERE id < 92715
      )
      INSERT INTO saved_locations(backend_id,name,boiler_house_id,gis_house_kind,total_area)
      SELECT id,'Мира, '||id,7,CASE WHEN id <= 92600 THEN 'ZHD' ELSE 'BLOCK' END,id/10.0 FROM seq
    ''');
      dio.interceptors.add(OfflineCacheInterceptor(() => store, () => true));
      expect(await service.houseKindCounts(), {
        HouseBuildingKind.privateHouse: 92600,
        HouseBuildingKind.block: 115,
      });
      final counts = await service.directoryCounts(
        houseKind: HouseBuildingKind.block,
      );
      expect(counts?.activeCount, 115);
      expect(counts?.boilerCounts, {7: 115});
      Future<List<SavedLocationResponse>> page(int skip, int afterId) =>
          service.mapHousePage(
            boilerHouseId: 7,
            query: '',
            houseKind: HouseBuildingKind.block,
            skip: skip,
            afterId: afterId,
            limit: 100,
          );
      final first = await page(0, 0);
      final last = await page(first.length, first.last.id);
      expect(first, hasLength(100));
      expect(last, hasLength(15));
      expect(
        [...first, ...last].map((h) => h.id),
        List.generate(115, (i) => 92601 + i),
      );
      expect(await service.countSavedLocations(), 92715);
      final largest = await service.searchHouses(
        houseKind: HouseBuildingKind.privateHouse,
        sort: HouseDirectorySort.areaDesc,
        skip: 100,
        limit: 3,
      );
      expect(largest.map((row) => row.id), [92500, 92499, 92498]);
      final byName = await service.searchHouses(
        sort: HouseDirectorySort.nameDesc,
        limit: 3,
      );
      expect(byName.map((row) => row.id), [9999, 9998, 9997]);
    },
  );
}
