import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/utils/address_search_helper.dart';

void main() {
  late AppDatabase db;
  late OfflineCacheStore store;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    store = OfflineCacheStore(db);
  });

  tearDown(() => db.close());

  Future<List<int>> ids(
    String query, [
    Map<String, String> page = const {},
  ]) async {
    final rows = await store.locationResponse({'q': query, ...page}) as List;
    return [for (final row in rows) row['id'] as int];
  }

  test('SQLite and in-memory search agree on typed addresses', () async {
    const names = [
      'г. Махачкала, ул. Айвазовского, д. 2А',
      'г. Махачкала, ул. Айвазовского, д. 2',
      'г. Махачкала, ул. Айвазовского, д. 20',
      'г. Махачкала, ул. Айвазовского, д. 12, кв.2',
      'Площадь Мира 2, корпус 3',
      'Али-Гаджи Акушинского, дом 150А',
      'Площадь Мира 2, кв. 3',
      'ул. Ленина д. 25A кв. 10',
      'ул. Ленина д. 25/2',
      'ул. Ленина д. 25, к. Б',
      'пр-д Петра Первого, д. 5',
      'Семёнова, д. 1',
      'Даганова, д. 12, литер А',
    ];
    for (final (i, name) in names.indexed) {
      await db.customStatement(
        'INSERT INTO saved_locations(backend_id,name) VALUES (?,?)',
        [i + 1, name],
      );
    }
    for (final q in [
      'Айвазовского 2',
      'Айвазовскго 2',
      '2А Айваз',
      'Айвазовскгго',
      'Мира 2 к3',
      '2,3',
      '25a.10',
      'Ленина 25б',
      '25/2',
      'Петра 5',
      '150A Акушинскго',
      'семенова',
      'ktybyf 25',
      'Даганова 12а',
      'дом 002',
      'кв.2',
      'Мира 12',
      '*[?]',
      '%',
      '%%%',
      "a' OR 1=1 --",
    ]) {
      final search = AddressSearchQuery(q);
      final expected = [
        for (final (index, name) in names.indexed)
          if (search.matches(name)) index + 1,
      ];
      expect(await ids(q), unorderedEquals(expected), reason: q);
      expect(
        await store.locationResponse({'q': q}, count: true),
        expected.length,
        reason: q,
      );
    }
    expect(await ids('Айвазовского 2'), [2, 1]);
  });

  test(
    'rank after scope and before paging, with consistent totals and fields',
    () async {
      await db.customStatement('''
      INSERT INTO saved_locations(backend_id,name,boiler_house_id,is_off_balance,
        off_balance_manual,is_stub,management_company_name,cadastral_number,fias_house_guid)
      VALUES
        (1,'Мира 2А',7,0,0,0,'УК Теплосервис','05:40:000041:1718','abc-fcd22'),
        (2,'Мира 22',7,0,0,0,NULL,NULL,NULL),
        (3,'Мира 2',8,1,1,0,NULL,NULL,NULL),
        (4,'Мира 2',7,0,0,1,NULL,NULL,NULL),
        (5,'ул. Мира, д. 2',7,0,0,0,NULL,NULL,NULL),
        (6,'Мира 2',NULL,0,0,0,NULL,NULL,NULL)
    ''');
      expect(await ids('МИРА 2', {'boiler_house_id': '7', 'limit': '1'}), [5]);
      expect(
        await ids('МИРА 2', {
          'boiler_house_id': '7',
          'skip': '1',
          'limit': '1',
        }),
        [1],
      );
      expect(
        await ids('МИРА 2', {'directory': 'true', 'assigned_only': 'true'}),
        [5, 1],
      );
      expect(await ids('МИРА 2', {'unassigned_only': 'true'}), [6]);
      expect(await ids('МИРА 2', {'off_balance': 'only'}), [3]);
      expect(await ids('000041:1718'), [1]);
      expect(await ids('FCD22'), [1]);
      expect(await ids('Теплосерв'), [1]);
      await store.putRecords(OfflineCollections.account, const [
        OfflineRecord('9', {'account_number': 'ЛС-928576'}, parentId: 2),
      ]);
      expect(await ids('лс-928576'), [2]);
      expect(await ids('928'), [2]);
      expect(await ids('92'), isEmpty);
      expect(
        await store.locationResponse({
          'q': 'Мира 2',
          'off_balance': 'all',
          'with_boiler_counts': 'true',
        }, count: true),
        {
          'count': 4,
          'active_count': 3,
          'boiler_counts': {'7': 2},
          'supports_map_only': true,
        },
      );
      final options = await store.activeHouseOptions(
        query: 'МИРА 2',
        ids: [1, 2, 3, 4, 5],
        limit: 1,
      );
      expect(options.single['id'], 5);
      expect(
        (await store.getSavedLocationsAsApiJson(
          query: 'Мира 2',
          ids: {1, 2, 4, 5},
        )).map((r) => r['id']),
        [5, 1],
      );
    },
  );

  test('search before paging on 92,715 offline houses', () async {
    await db.customStatement('''
      WITH RECURSIVE seq(id) AS (
        SELECT 1 UNION ALL SELECT id + 1 FROM seq WHERE id < 92715
      )
      INSERT INTO saved_locations(backend_id, name, fias_house_guid, boiler_house_id)
      SELECT id, 'Респ. Дагестан, г. Махачкала, ул. Айвазовского, д. ' || id, 'guid-' || id, 42 FROM seq
    ''');
    for (final (query, expected) in const [
      ('Айвазовского 92715', 92715),
      ('Айвазовскго 92715', 92715),
      ('2', 2),
      ('Айвазовского 2', 2),
      ('GUID-92715', 92715),
    ]) {
      final time = Stopwatch()..start();
      final rows = await ids(query, {'limit': '10'});
      expect(rows, [expected]);
      // ignore: avoid_print
      print('92,715 rows, $query: ${time.elapsedMilliseconds} ms');
    }
    final page = await ids('Махачкала', {'limit': '10', 'skip': '10'});
    expect(page, hasLength(10));
    expect(
      (await ids('Махачкала', {
        'limit': '10',
      })).toSet().intersection(page.toSet()),
      isEmpty,
    );
  });
}
