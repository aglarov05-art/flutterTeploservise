import 'dart:typed_data';
import 'package:drift/native.dart';
import 'package:teploservice_flutter/services/offline_blob_store.dart';
import 'package:drift/drift.dart' show Value;
import 'package:teploservice_flutter/repositories/offline_bulk_accounts.dart';
import 'package:teploservice_flutter/repositories/offline_accounts.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/offline_cache_service.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';

import 'fake_adapter.dart';

void main() {
  late AppDatabase db;
  late OfflineCacheStore store;
  late FakeAdapter server;
  late OfflineCacheService service;
  late Map<String, List<Map<String, dynamic>>> sections;
  late String revision;
  late bool corrupt;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    store = OfflineCacheStore(db, organizationId: 7);
    await store.ensureOwner(2);
    server = FakeAdapter();
    revision = 'a';
    corrupt = false;
    sections = {
      'accounts': [
        {'id': 1, 'location_id': 5, 'account_number': '001', 'address': 'дом 5', 'fio': 'Иванов'},
      ],
      'payment_documents': [
        {'id': 4, 'period_date': '2024-10-01', 'account_id': 1, 'total_debt_end': 33, 'total_paid': 0},
        {'id': 6, 'period_date': '2026-10-01', 'account_id': 1, 'total_debt_end': 55, 'total_paid': 0},
        {
          'id': 7,
          'period_date': '2026-11-01',
          'account_id': 1,
          'total_debt_end': 90,
          'import_source': 'debt_backfill_2026',
        },
      ],
      'payment_promises': [],
      'cashier_operations': [
        {'id': 1, 'payment_document_id': 6, 'operation_type': 'charge', 'client_tx_id': 'ok', 'amount': 15},
      ],
      'benefits': [
        {'id': 1, 'category': 'A', 'account_id': 1},
        {'id': 3, 'category': 'B', 'account_id': 2},
      ],
      'meters': [
        {
          'id': 5,
          'location_id': 5,
          'serial_number': 'AB007',
          'meter_kind': 'individual',
          'accounts': [
            {'account_id': 1, 'account_number': '001'},
          ],
          'resources': [
            {'id': 12, 'resource': 'heat', 'unit_code': '233'},
          ],
        },
      ],
      'meter_values': [
        {
          'id': 20,
          'meter_id': 5,
          'meter_resource_id': 12,
          'period': '2026-10-01',
          'delta_t1': 7,
          'reading_type': 'current',
        },
        {
          'id': 21,
          'meter_id': 5,
          'meter_resource_id': 12,
          'period': '2026-10-01',
          'delta_t1': 9,
          'reading_type': 'control',
        },
      ],
      'work_plans': [
        {'id': 1, 'year': 2026, 'location_id': 5, 'work_code': '123'},
      ],
    };
    server.on(
      'GET',
      '/api/v1/sync/status',
      (_) => FakeReply(200, {
        'sections': {
          for (final entry in sections.entries)
            entry.key: {
              'count': entry.value.length,
              'watermark': entry.key == 'payment_documents' ? revision : 'v1',
            },
        },
      }),
    );
    server.on('GET', '/api/v1/sync/bootstrap', (request) {
      final section = request.queryParameters['section'] as String;
      final cursor = request.queryParameters['cursor'] as int;
      final items = sections[section]!.where((row) => row['id'] > cursor).toList();
      if (corrupt && section == 'payment_documents' && cursor > 0) return const FakeReply.offline();
      return FakeReply(200, {
        'section': section,
        'items': items.take(1).toList(),
        'has_more': items.length > 1,
        'next_cursor': items.length > 1 ? items.first['id'] : null,
      });
    });
    server.on(
      'GET',
      '/api/v1/benefits/categories',
      (_) => const FakeReply(200, [
        {'code': 'A'},
      ]),
    );
    final dio = fakeDio(server);
    service = OfflineCacheService(
      dio: dio,
      store: store,
      repository: SyncRepository(db),
      hasPermission: (_) => false,
      refreshProfile: () async {},
    );
  });
  tearDown(() async {
    service.dispose();
    await db.close();
  });

  Future<dynamic> local(String path, [Map<String, String> query = const {}]) =>
      OfflineResolver.resolve(store, path, query);

  test('Постраничная история, последний период, монитор и отбор за прошлые месяцы', () async {
    await service.warmCache();
    expect(service.progress.value.lastError, isNull);
    expect(await store.warmedAt('payment_documents_full'), isNotNull);
    expect((await local('/payment-documents'))['items'].single['id'], 6);
    expect(await local('/payment-documents/periods'), ['2026-10-01', '2024-10-01']);
    expect((await local('/payment-documents/locations')).single['docs_count'], 2);
    expect(
      (await local('/payment-documents/locations', {'include_backfill': 'true'})).single['docs_count'],
      3,
    );
    expect(
      (await local('/payment-documents', {
        'period_date': '2024-10',
        'location_id': '5',
      }))['items'].single['id'],
      4,
    );
    expect((await local('/payment-documents', {'period_date': '2020-04-01'}))['items'], isEmpty);
    expect((await local('/payment-documents', {'latest_only': 'false'}))['total'], 2);
    expect((await local('/payment-documents', {'include_backfill': 'true'}))['items'].single['id'], 7);
    expect((await local('/activity-monitor'))['summary']['chronic_count'], 1);
    expect((await local('/receipts/stats', {'period': '2024-10'}))['total_debt'], 33);
    expect(
      (await local('/receipts/batch-data', {
        'period': '2024-10',
        'account_id': '001',
      }))['items'].single['doc_id'],
      4,
    );
    expect((await local('/accounts/1/dossier-360'))['payment_discipline']['current_debt'], 55);
  });

  test('При разрыве сохраняется целый снимок, повтор скачивает только изменённые разделы', () async {
    await service.warmCache();
    server.requests.clear();
    await service.warmCache();
    expect(server.requests.map((r) => r.path), ['/sync/status']);
    revision = 'b';
    sections['payment_documents']![0]['total_debt_end'] = 88;
    corrupt = true;
    await service.warmCache();
    expect(service.progress.value.lastError, isNotNull);
    expect((await store.getRecord('payment_document', '4'))!['total_debt_end'], 33);
    expect(
      (await db.select(db.cachedRecords).get()).where((r) => r.collection.startsWith('stage:')),
      isEmpty,
    );
    corrupt = false;
    await service.warmCache();
    expect((await store.getRecord('payment_document', '4'))!['total_debt_end'], 88);
    expect(
      server.requests
          .where((r) => r.path == '/sync/bootstrap')
          .map((r) => r.queryParameters['section'])
          .toSet(),
      {'payment_documents'},
    );
    await store.putHttp('restricted', '/other/details', '{}', 200);
    final blobs = OfflineBlobStore(db);
    await blobs.put('denied', Uint8List.fromList([1]));
    await blobs.put('queued', Uint8List.fromList([2]), pinned: true);
    sections.remove('benefits');
    await service.warmCache();
    expect(await store.hasCollection('benefit'), isFalse);
    expect(await store.getHttp('restricted'), isNull);
    expect(await blobs.get('denied'), isNull);
    expect((await blobs.get('queued'))?.bytes, [2]);
  });

  test(
    'Касса учитывает только платежи пользователя в своей организации и не дублирует подтверждённые',
    () async {
      await service.warmCache();
      final outbox = OfflineOutboxRepository(db);
      for (final (org, user, key) in [(7, 2, 'ok'), (7, 2, 'pending'), (7, 3, 'other'), (9, 2, 'tenant')]) {
        await outbox.enqueue(
          organizationId: org,
          userId: user,
          idempotencyKey: key,
          operationType: 'cashier_payment',
          title: 'Оплата',
          endpoint: '/payment-documents/6/pay',
          payload: {'amount': 20},
          docId: 6,
          amount: 20,
        );
      }
      final result = await local('/payment-documents/6/operations', {'limit': '1'});
      expect(result['total'], 2);
      expect(result['truncated'], true);
      expect(result['operations'].single['client_tx_id'], 'pending');
    },
  );

  test('Счётчики, показания, планы и фильтры доступны без открытия вкладок онлайн', () async {
    await service.warmCache();
    expect((await local('/meters', {'q': 'ab007'}))['total'], 1);
    expect((await local('/meters/by-account/1'))['items'].single['id'], 5);
    expect((await local('/meters/5/values', {'offset': '1'})).single['id'], 20);
    final sheet = await local('/meters/bulk-sheet', {'period': '2026-10-01', 'location_id': '5'});
    expect(sheet['rows'].single['current']['id'], 21);
    expect(sheet['balance'].single['ipu_delta'], 9);
    expect((await local('/work-plans/5', {'year': '2026'}))['items'].single['work_code'], '123');
    expect((await local('/work-plans/5', {'year': '2025'}))['items'], isEmpty);
    expect((await local('/benefits', {'category': 'A'})).single['id'], 1);
    expect(await local('/meter-readings'), isNull);
  });

  test('Обновление вложений сохраняет добавленные и не возвращает локально удалённые', () async {
    const endpoint = '/incidents/7/attachments';
    const serverRows = [
      {'id': 2, 'incident_id': 7, 'filename': 'old.pdf'},
    ];
    sections['incident_attachments'] = serverRows;
    await service.warmCache();
    expect((await local(endpoint)).single['id'], 2);
    final outbox = OfflineOutboxRepository(db);
    final command = await outbox.enqueue(
      organizationId: 7,
      userId: 2,
      operationType: 'mutation:incident_attachment',
      title: 'Удаление',
      method: 'DELETE',
      endpoint: '$endpoint/2',
      docId: 2,
      payload: {},
    );
    await outbox.markFailedNeedsReview(command.id, retryCount: 1, lastErrorRu: 'Конфликт');
    await store.deleteRecord(OfflineCollections.incidentAttachment, '2');
    await store.putRecords(OfflineCollections.incidentAttachment, [
      const OfflineRecord('-1', {'id': -1, 'incident_id': 7, 'filename': 'new.pdf'}, parentId: 7),
    ]);
    await OfflineResolver.absorb(store, endpoint, const {}, serverRows);
    await service.warmCache(force: true);
    expect((await local(endpoint)).single['filename'], 'new.pdf');
    expect(await store.pendingMutationIds(OfflineCollections.incidentAttachment), {2});
    expect(await local('/incidents/-1/attachments'), isEmpty);
  });

  test('Сохранение группы ГИС заменяет старые значения, не затрагивая соседние', () async {
    const owner = {'owner_type': 'house', 'owner_id': 5};
    const key = {...owner, 'group_key': 'walls'};
    await store.putRecords(OfflineCollections.gisParam, [
      const OfflineRecord('1', {...key, 'id': 1, 'param_name': 'old', 'value': 'a'}),
      const OfflineRecord('2', {...owner, 'id': 2, 'group_key': 'roof', 'param_name': 'upper', 'value': 'b'}),
      const OfflineRecord('-1', {
        ...key,
        'id': -1,
        '_local_pending': true,
        'params': [
          {'param_name': 'new', 'value': 'c'},
        ],
      }),
    ]);
    const query = {'owner_type': 'house', 'owner_id': '5'};
    const endpoint = '/gis/details/params';
    expect(
      (await local(endpoint, query) as List).map((e) => e['param_name']),
      unorderedEquals(['new', 'upper']),
    );
    await store.putRecords(OfflineCollections.gisParam, [
      const OfflineRecord('-2', {...key, 'id': -2, '_local_pending': true, 'params': []}),
    ]);
    expect((await local(endpoint, query) as List).single['param_name'], 'upper');
  });

  test('Офлайн-генерация ЛС даёт тот же предпросмотр и пропускает повторы', () async {
    await db.into(db.boilerHouses).insert(BoilerHousesCompanion.insert(backendId: const Value(9)));
    await db
        .into(db.savedLocations)
        .insert(
          SavedLocationsCompanion.insert(
            backendId: const Value(5),
            boilerHouseId: const Value(9),
            name: const Value('Мира, д. 20'),
            rooms: const Value(3),
          ),
        );
    sections['accounts']!.first['address'] = 'Мира, д. 20, кв. 01';
    sections['accounts']!.first['account_number'] = '20-002';
    await service.warmCache();
    final repository = SyncRepository(db);
    final planner = OfflineBulkAccounts(
      store,
      OfflineAccounts(repository, store),
      mayCreate: () => true,
      canEditOffline: () => true,
      offline: () => true,
    );
    final request = <String, dynamic>{
      'location_ids': [5],
      'number_template': '{house}-{apt:3}',
      'jku_template': '{id}-{n}',
      'account_type': 'ЛС УО',
      'premises_type': 'Жилое помещение',
      'dry_run': true,
    };
    Future<Map<String, dynamic>> run() => planner.generate(request, () => throw StateError('Нет сети'));
    expect((await local('/accounts/bulk-generate/candidates'))['houses'].single['accounts_count'], 1);
    final preview = await run();
    expect(preview['would_create'], 2);
    expect(preview['accounts'][0]['account_number'], '20-002-5');
    expect(await repository.getPendingChanges(), isEmpty);
    request['dry_run'] = false;
    final result = await run();
    expect(result['accounts'], preview['accounts']);
    expect(result['offline_queued'], true);
    expect((await local('/accounts/bulk-generate/candidates'))['houses'].single['accounts_count'], 3);
    expect((await run())['created'], 0);
    final changes = await repository.getPendingChanges();
    expect(changes, hasLength(2));
    for (final change in changes) {
      expect(change.entityId, isNegative);
      final payload = AccountCreate.fromJson(SyncRepository.decodePayload(change)).toJson();
      expect(payload['gis_account_type'], 'ЛС УО');
      expect(payload['gis_payment_share'], 100);
    }
  });
}
