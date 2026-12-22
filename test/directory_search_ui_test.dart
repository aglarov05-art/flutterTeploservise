import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/screens/reports/report_utils.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/offline_whatsapp.dart';
import 'package:teploservice_flutter/services/snapshot_pagination.dart';
import 'package:teploservice_flutter/utils/directory_search.dart';
import 'package:teploservice_flutter/widgets/document_house_options.dart';

const _account = <String, dynamic>{
  'id': 42,
  'account_number': 'LS-000482',
  'fio': 'Анна Александровна Миронова',
  'address': 'кв. 10',
  'location_name': 'г. Махачкала, ул. Айвазовского, д. 25А',
  'gis_els': 'ЕЛС-987654',
  'gis_premises_number': '1024',
  'jku_identifier': 'ЖКУ-4589',
};

List<DirectoryRow> _page(int size) => [
  for (var i = 1; i <= size; i++) {'id': i, 'name': 'ул. Пушкина, д. $i'},
];

void main() {
  test('WhatsApp расширяет поиск адресов только в диалогах', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final store = OfflineCacheStore(db, organizationId: 7);
    const row = {
      'id': 42,
      'account_id': 42,
      'address': 'ул. Айвазовского д. 25',
      'has_phone': true,
    };
    for (final section in [
      OfflineCollections.whatsappConversation,
      OfflineCollections.whatsappDirectory,
      OfflineCollections.whatsappDelivery,
      OfflineCollections.whatsappCampaign,
    ]) {
      if (section == OfflineCollections.whatsappConversation ||
          section == OfflineCollections.whatsappDirectory) {
        await store.putRecords(section, [OfflineRecord('42', row)]);
      }
      await store.markWarmed(OfflineCacheStore.warmSection(section)!);
    }
    Future<int> count(String path, String query) async {
      final result =
          await OfflineWhatsapp.resolve(store, '/whatsapp/$path', {
                'search': query,
              })
              as Map;
      return (result['items'] as List).length;
    }

    const typo = 'Айвазовскго 25';
    expect(await count('dialogs', typo), 1);
    for (final path in ['recipients', 'monthly-report']) {
      expect(await count(path, typo), 0);
      expect(await count(path, 'Айвазовского'), 1);
    }
  });

  test(
    'Документы и отчёты: адрес дома и квартиры в разных полях, номер и ФИО',
    () {
      final rows = [
        {
          ..._account,
          'id': 12,
          'address': 'кв. 101',
          'location_name': 'пр. Мира, д. 125',
        },
        _account,
      ];
      for (final q in [
        '25а.10',
        '25А, 10',
        'Айвазовского 25а кв 10',
        'Айвазовскго 25А',
      ]) {
        expect(filterReportRows(rows, q).map((r) => r['id']), [42], reason: q);
        expect(AddressSearchQuery(q).accounts(rows).map((r) => r['id']), [
          42,
        ], reason: q);
      }
      for (final q in ['миронов', 'LS-000', '9876', 'ЖКУ-45', '1024', '82']) {
        expect(
          AddressSearchQuery(
            q,
            identifierMinLength: 1,
          ).matchesAccount(_account),
          isTrue,
          reason: q,
        );
      }
      expect(filterReportRows(rows, '25а.1'), isEmpty);
      expect(
        filterReportRows([
          {..._account, 'location_name': 'ул. Ленина д. 25'},
        ], '25,10'),
        hasLength(1),
      );
    },
  );

  test('Точный адрес идёт раньше исправленного, ФИАС и кадастр работают', () {
    final rows = <DirectoryRow>[
      {
        'id': 1,
        'name': 'ул. Айвазовского, д. 2А',
        'fias_house_guid': 'guid-5678',
      },
      {'id': 2, 'name': 'ул. Айвазовского, д. 20'},
      {
        'id': 3,
        'name': 'ул. Айвазовского, д. 2',
        'cadastral_number': '05:01:345',
      },
    ];
    expect(
      AddressSearchQuery('Айвазовского 2').houseRows(rows).map((r) => r['id']),
      [3, 1],
    );
    expect(AddressSearchQuery('GUID-56').houseRows(rows).single['id'], 1);
    expect(AddressSearchQuery('05:01:345').houseRows(rows).single['id'], 3);
  });

  test(
    'Выбрать все результаты: сортировка по совпадению допускает убывающие ID',
    () async {
      final dio = Dio();
      addTearDown(dio.close);
      final calls = <int>[];
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            final q = request.queryParameters;
            expect(q['q'], 'Даганова 19');
            expect(q.containsKey('after_id'), isFalse);
            final skip = q['skip'] as int;
            calls.add(skip);
            final data = skip == 0
                ? [
                    {'id': 92715},
                    {'id': 5},
                  ]
                : [
                    {'id': 2},
                  ];
            handler.resolve(Response(requestOptions: request, data: data));
          },
        ),
      );
      final rows = await readDirectoryRows(
        dio,
        '/locations/',
        query: 'Даганова 19',
        pageSize: 2,
      );
      expect(calls, [0, 2]);
      expect(rows.map((r) => r['id']), [92715, 5, 2]);
    },
  );

  test('Массовый выбор проверяет тип дома на каждой странице', () async {
    final dio = Dio();
    addTearDown(dio.close);
    var wrongKind = false;
    final calls = <int>[];
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          final q = request.queryParameters;
          expect(q['gis_house_kind'], 'BLOCK');
          expect(q['q'], 'Мира');
          expect(q['boiler_house_id'], 7);
          final offset = q['skip'] as int;
          calls.add(offset);
          handler.resolve(
            Response(
              requestOptions: request,
              data: [
                if (offset == 0) {'id': 42, 'gis_house_kind': 'BLOCK'},
                {'id': 5 + offset, 'gis_house_kind': wrongKind && offset > 0 ? 'ZHD' : 'BLOCK'},
              ],
            ),
          );
        },
      ),
    );
    Future<List<DirectoryRow>> read() => readDirectoryRows(
      dio,
      '/locations/',
      query: 'Мира',
      boilerHouseId: 7,
      houseKind: HouseBuildingKind.block,
      pageSize: 2,
    );
    expect((await read()).map((row) => row['id']), [42, 5, 7]);
    expect(calls, [0, 2]);
    wrongKind = true;
    await expectLater(read(), throwsFormatException);
  });

  testWidgets(
    'ПД: печать не создаёт лишние запросы и поздний ответ не заменяет новый',
    (t) async {
      final dio = Dio();
      addTearDown(dio.close);
      final replies = <String, Completer<List<DirectoryRow>>>{};
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) async {
            expectSync(request.path, documentHousePath);
            final q = request.queryParameters;
            expectSync(q['skip'], 0);
            expectSync(q['limit'], DocumentHouseOptions.pageSize);
            final pending = replies[q['q'] as String] =
                Completer<List<DirectoryRow>>();
            handler.resolve(
              Response(requestOptions: request, data: await pending.future),
            );
          },
        ),
      );
      final options = DocumentHouseOptions(
        dio,
        _page(DocumentHouseOptions.pageSize),
      );
      addTearDown(options.dispose);
      options.search('Ай');
      await t.pump(const Duration(milliseconds: 90));
      options.search('Айваз');
      await t.pump(const Duration(milliseconds: 310));
      expect(replies.keys, ['Айваз']);
      options.search('Айвазовского 25');
      await t.pump(const Duration(milliseconds: 310));
      replies['Айвазовского 25']!.complete([
        {'id': 92715, 'name': 'ул. Айвазовского, д. 25'},
      ]);
      await t.pump();
      replies['Айваз']!.complete([
        {'id': 87, 'name': 'ул. Айвазовского, д. 1'},
      ]);
      await t.pump();
      expect(options.rows.single['id'], 92715);
      expect(options.more, isFalse);
      options.search('');
      expect(options.rows, hasLength(DocumentHouseOptions.pageSize));
    },
  );

  testWidgets(
    'Старый сервер прислал больше одной страницы. Поиск по котельной остаётся локальным',
    (t) async {
      final dio = Dio();
      addTearDown(dio.close);
      final rows = _page(DocumentHouseOptions.pageSize + 1);
      rows.last['boiler_house_id'] = 7;
      final options = DocumentHouseOptions(
        dio,
        rows,
        report: true,
        boilers: {7: 'ул. Даганова, д. 19Б'},
      );
      addTearDown(options.dispose);
      options.search('Даганова 19б');
      expect(options.rows.single['id'], 151);
      expect(options.more, isFalse);
      expect(options.loading, isFalse);
    },
  );

  test(
    'Офлайн: фильтры отчёта, ПД и ЛС ищут по всей базе до пагинации',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final store = OfflineCacheStore(db);
      await db.customStatement(
        "INSERT INTO boiler_houses(backend_id,name) VALUES(7,'ул. Даганова, д. 19Б')",
      );
      await db.customStatement('''
      WITH RECURSIVE seq(id) AS (
        SELECT 1 UNION ALL SELECT id+1 FROM seq WHERE id < 92715
      )
      INSERT INTO saved_locations(backend_id,name,boiler_house_id,gis_house_kind)
      SELECT id,'ул. Айвазовского, д. ' || id, CASE WHEN id=92715 THEN 7 ELSE 5 END,
        CASE WHEN id=92715 THEN ' block ' WHEN id=20 THEN 'ZHD' WHEN id=5 THEN NULL ELSE 'MKD' END
      FROM seq
    ''');
      await store.putRecords(OfflineCollections.account, [
        for (final id in [20, 92715])
          OfflineRecord('$id', {
            'id': id,
            'location_id': id,
            'address': 'кв. 10',
            'account_number': 'ЛС-$id',
          }, parentId: id),
      ]);
      await store.putRecords(OfflineCollections.paymentDocument, [
        for (final id in [20, 92715])
          OfflineRecord('$id', {
            'id': id,
            'period_date': '2026-01-01',
            'account_id': id,
            'location_id': id,
            'address': 'кв. 10',
            'location_name': 'ул. Айвазовского д. $id',
            'account_number': 'ЛС-$id',
          }, parentId: id),
      ]);
      await store.markWarmed('payment_documents_full');
      Future<dynamic> local(String path, Map<String, String> query) =>
          OfflineResolver.resolve(store, path, query);
      for (final path in [reportHousePath, documentHousePath]) {
        final summary = await local(path, {'house_kinds_only': 'true', 'limit': '1'});
        expect(
          summary['house_kinds'],
          unorderedEquals(path == documentHousePath
              ? ['BLOCK', 'ZHD']
              : ['MKD', 'BLOCK', 'ZHD', 'UNKNOWN']),
        );
        final byAddress = await local(path, {'house_kinds_only': 'true', 'q': 'Айвазовского 92715'});
        expect(byAddress['house_kinds'], ['BLOCK']);
        final other = await local(path, {'house_kinds_only': 'true', 'q': 'Айвазовского 92715', 'gis_house_kind': 'MKD'});
        expect(other['house_kinds'], isEmpty);
        Future<List> filtered(String code) async {
          final result = await local(path, {'gis_house_kind': code, 'limit': '1'});
          return (path == reportHousePath ? result['locations'] : result) as List;
        }
        expect((await filtered('BLOCK')).single['id'], 92715);
        expect((await filtered('ZHD')).single['id'], 20);
        final unknown = await filtered('UNKNOWN');
        expect(unknown.map((row) => row['id']), path == reportHousePath ? [5] : isEmpty);
      }
      final byBoiler = await local(reportHousePath, {
        'limit': '10',
        'q': 'Даганова 19б',
      });
      expect((byBoiler['locations'] as List).single['id'], 92715);
      final page = await local(reportHousePath, {'limit': '5', 'skip': '250'});
      expect(page['locations'], hasLength(5));
      final docs = await local(documentHousePath, {
        'limit': '1',
        'q': 'Айвазовскго 92715',
      });
      expect((docs as List).single['id'], 92715);
      expect(
        (await local('/accounts', {'search': '92715.10'}) as List).single['id'],
        92715,
      );
      final invoices = await local('/payment-documents', {
        'search': '92715,10',
      });
      expect((invoices['items'] as List).single['id'], 92715);
    },
  );
}
