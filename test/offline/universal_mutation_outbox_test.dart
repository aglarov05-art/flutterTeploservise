import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/offline_blob_store.dart';
import 'package:teploservice_flutter/services/meter_service.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/offline_mutation_router.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';

import 'package:teploservice_flutter/services/resident_dossier_service.dart';
import 'package:teploservice_flutter/services/legal_case_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/offline_media_cache.dart';

import 'package:teploservice_flutter/services/location_service.dart';
import 'package:teploservice_flutter/services/boiler_house_service.dart';

import 'fake_adapter.dart';

void main() {
  const scope = OutboxActorScope(organizationId: 7, userId: 9);
  late AppDatabase db;
  late OfflineCacheStore store;
  late OfflineOutboxRepository queue;
  late FakeAdapter adapter;
  late Dio dio;
  late OutboxSyncService worker;
  late bool offline;
  late bool canEdit;
  late bool granted;

  Future<List<OfflineOutboxDb>> pending() =>
      queue.getUnsyncedForOrganization(7, userId: 9);

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    store = OfflineCacheStore(db);
    queue = OfflineOutboxRepository(db);
    adapter = FakeAdapter();
    dio = fakeDio(adapter);
    offline = true;
    canEdit = granted = true;
    dio.interceptors.add(
      OfflineMutationInterceptor(
        repository: () => queue,
        cache: () => store,
        actor: () => scope,
        offline: () => offline,
        canEdit: () => canEdit,
        hasPermission: (_) => granted,
      ),
    );
    worker = OutboxSyncService(
      repository: queue,
      dio: dio,
      actorScope: () => scope,
      isServerUnreachable: () => offline,
    );
  });

  tearDown(() async {
    worker.dispose();
    dio.close();
    await db.close();
  });

  for (final field in ['groq_api_key', 'gigachat_auth_key']) {
    test('запрос с $field не получает Idempotency-Key и не попадает в очередь', () async {
      // Вторая проверка использует маршрут, который обычно доступен офлайн.
      for (final path in ['/incidents/ai/settings', '/tariffs/1']) {
        adapter.on('PUT', '/api/v1$path', (_) => const FakeReply.offline());
        await expectLater(
          dio.put(path, data: {field: 'test-only'}),
          throwsA(isA<DioException>()),
        );
        expect(adapter.requests.last.headers.containsKey('Idempotency-Key'), isFalse);
        expect(await pending(), isEmpty);
      }
    });
  }

  test('подтверждённый платёж нельзя повторить, создание без ID ждёт сверки', () async {
    const receipt = FakeReply(409, {
      'code': 'already_committed',
      'detail': 'Сервер уже принял операцию. Обновите данные и проверьте результат.',
    });
    final payment = await queue.enqueue(
      organizationId: 7,
      userId: 9,
      operationType: OutboxOperationType.cashierPayment,
      title: 'Платёж',
      endpoint: '/payment-documents/47/pay',
      payload: {'paid_heating': 150},
    );
    await dio.post('/tariffs/', data: {'name': 'Отопление'});
    adapter.on('POST', '/api/v1/payment-documents/47/pay', (_) => receipt);
    adapter.on('POST', '/api/v1/tariffs/', (_) => receipt);
    offline = false;
    expect(await worker.syncNow(), 1);
    expect((await queue.getById(payment.id))?.status, OutboxStatus.synced);
    final review = (await pending()).single;
    expect(review.status, OutboxStatus.failedNeedsReview);
    expect(review.lastErrorRu, contains('Сервер уже принял'));
    expect(await queue.retryItem(review.id), isFalse);
    expect(await queue.retryItem(payment.id), isFalse);
    final retry = await queue.retryAllFailed(organizationId: 7, userId: 9);
    expect(retry.retried, 0);
    expect(await worker.syncNow(), 0);
    expect(adapter.calls, hasLength(2));
  });

  test('после прерывания отправки сохраняется исходный ключ и нет дубля', () async {
    await dio.post('/tariffs/', data: {'name': 'Отопление'});
    final row = (await pending()).single;
    expect(await queue.claim(row.id), isTrue);
    adapter.on('POST', '/api/v1/tariffs/', (_) => const FakeReply(201, {'id': 48}));
    offline = false;
    worker.start(syncImmediately: false);
    expect(adapter.calls, isEmpty);
    expect(await worker.syncPending(), 1);
    expect(adapter.requests.single.headers['Idempotency-Key'], row.idempotencyKey);
    expect(await pending(), isEmpty);
  });

  test(
    'no network while offline, server IDs replace temporary ids, edits keep their base version',
    () async {
      final created = await dio.post<Map<String, dynamic>>(
        '/tariffs/',
        data: {'name': 'Отопление'},
      );
      final temp = created.data!['id'] as int;
      expect(temp, isNegative);
      expect(created.extra[offlineQueuedExtraKey], isTrue);
      await dio.put('/tariffs/$temp', data: {'price': 12.5});
      expect((await store.getRecord('tariff', '$temp'))?['price'], 12.5);
      expect(adapter.calls, isEmpty);
      expect(await queue.getDuePending(organizationId: 7, userId: 0), isEmpty);
      adapter.on(
        'POST',
        '/api/v1/tariffs/',
        (_) => const FakeReply(201, {
          'id': 74,
          'updated_at': '2026-11-25T12:00:00Z',
        }),
      );
      adapter.on(
        'PUT',
        '/api/v1/tariffs/74',
        (_) => const FakeReply(200, {'id': 74, 'status': 'updated'}),
      );
      offline = false;
      expect(await worker.syncNow(), 2);
      expect(adapter.requests.last.data, {'price': 12.5});
      expect(
        adapter.requests.last.headers['If-Unmodified-Since'],
        '2026-11-25T12:00:00Z',
      );
      expect(await pending(), isEmpty);
      expect(await store.getRecord('tariff', '$temp'), isNull);
      final result = await store.getRecord('tariff', '74');
      expect(result?['price'], 12.5);
      expect(result?['name'], 'Отопление');
      expect(result?['_local_pending'], isNull);
    },
  );

  test(
    'offline access and per-operation permission are both required',
    () async {
      granted = false;
      await expectLater(
        dio.post('/benefits/', data: {'account_id': 5}),
        throwsA(isA<DioException>()),
      );
      granted = true;
      canEdit = false;
      await expectLater(
        dio.post('/benefits/', data: {'account_id': 5}),
        throwsA(isA<DioException>()),
      );
      expect(await pending(), isEmpty);
      expect(adapter.calls, isEmpty);
    },
  );

  test(
    'a network failure preserves the original key, replay never queues another copy',
    () async {
      offline = false;
      adapter.on(
        'POST',
        '/api/v1/subsidies/',
        (_) => const FakeReply.offline(),
      );
      await dio.post('/subsidies/', data: {'account_id': 3, 'amount': 150});
      final key = adapter.requests.single.headers['Idempotency-Key'];
      expect(key, isNotEmpty);
      expect((await pending()).single.idempotencyKey, key);
      expect(await worker.syncNow(), 0);
      expect((await pending()).single.idempotencyKey, key);
      adapter.on(
        'POST',
        '/api/v1/subsidies/',
        (_) => const FakeReply(201, {'id': 61}),
      );
      expect(await worker.syncNow(), 1);
      expect(adapter.requests.last.headers['Idempotency-Key'], key);
      expect(adapter.requests.last.data, {'account_id': 3, 'amount': 150});
      expect((await store.getRecords('subsidy', parentId: 3)).single['id'], 61);
    },
  );

  test('account, meter, value and cashier wait for pending parents', () async {
    final meter = await dio.post(
      '/meters/',
      data: {
        'account_ids': [-17],
        'location_id': 7,
      },
    );
    final temp = meter.data['id'];
    await dio.post('/meters/$temp/values', data: {'value_t1': '20'});
    await queue.enqueue(
      organizationId: 7,
      userId: 9,
      operationType: OutboxOperationType.cashierCreateDocument,
      title: 'Документ',
      endpoint: '/docs',
      payload: {'account_id': -17, 'adjustment': -17},
    );
    offline = false;
    expect(await worker.syncNow(), 0);
    expect(adapter.calls, isEmpty);
    await SyncRepository(db).remapPendingEntityId('account', -17, 25);
    adapter.on(
      'POST',
      '/api/v1/meters/',
      (_) => const FakeReply(201, {'id': 3}),
    );
    adapter.on(
      'POST',
      '/api/v1/meters/3/values',
      (_) => const FakeReply(201, {'id': 4, 'meter_id': 3}),
    );
    adapter.on('POST', '/api/v1/docs', (_) => const FakeReply(201, {'id': 5}));
    expect(await worker.syncNow(), 3);
    expect(adapter.requests.first.data['account_ids'], [25]);
    expect(adapter.requests.last.data['account_id'], 25);
    expect(adapter.requests.last.data['adjustment'], -17);
    expect(
      (await store.getRecords('meter_value', parentId: 3)).single['id'],
      4,
    );
  });

  test(
    'a conflict retains both versions and does not block unrelated records',
    () async {
      await store.putRecords('benefit', [
        const OfflineRecord('12', {
          'id': 12,
          'amount': 100,
          'updated_at': '2026-11-02T00:00:00Z',
        }),
      ]);
      await dio.put('/benefits/12', data: {'amount': 120});
      await dio.post('/debt-notices/', data: {'account_id': 42});
      adapter.on(
        'PUT',
        '/api/v1/benefits/12',
        (_) => const FakeReply(409, {
          'code': 'conflict',
          'updated_at': '2026-11-04T00:00:00Z',
          'current_entity': {'id': 12, 'amount': 150},
        }),
      );
      adapter.on(
        'POST',
        '/api/v1/debt-notices/',
        (_) => const FakeReply(201, {'id': 53, 'status': 'created'}),
      );
      offline = false;
      expect(await worker.syncNow(), 1);
      final conflict = (await pending()).single;
      expect(conflict.status, OutboxStatus.failedNeedsReview);
      final payload = OfflineOutboxRepository.decodePayload(conflict);
      expect(payload['projection']['amount'], 120);
      expect(payload['_server_conflict']['current_entity']['amount'], 150);
      await queue.retryAllFailed(organizationId: 7, userId: 9);
      expect(await queue.retryItem(conflict.id), isFalse);
      expect(
        await queue.retryItem(
          conflict.id,
          reviewedVersion: '2026-11-03T00:00:00Z',
        ),
        isFalse,
      );
      expect(await worker.syncNow(), 0);
      expect(adapter.calls.length, 2);
      expect(await queue.deleteItem(conflict.id), 1);
      expect((await store.getRecord('benefit', '12'))?['amount'], 150);
    },
  );

  test(
    'an offline GIS edit leaves unrelated catalogs and templates available',
    () async {
      const keep = [
        '/gis/details/catalog',
        '/gis/templates',
        '/house-works/catalog',
        '/work-plans/templates-status',
      ];
      const changed = ['/gis/details/params', '/work-plans/42'];
      for (final path in [...keep, ...changed]) {
        await store.putHttp(path, path, '{}', 200);
      }
      await dio.put(
        changed.first,
        data: {
          'owner_type': 'house',
          'owner_id': 42,
          'group_key': 'base',
          'params': [],
        },
      );
      await dio.put(changed.last, data: {'year': 2026, 'items': []});
      for (final path in keep) {
        expect(await store.getHttp(path), isNotNull, reason: path);
      }
      for (final path in changed) {
        expect(await store.getHttp(path), isNull, reason: path);
      }
    },
  );

  test(
    'an explicit conflict retry uses exactly the reviewed server version',
    () async {
      const first = '2026-12-01T03:04:05.123456Z';
      const next = '2026-12-02T03:04:05.654321Z';
      await store.putRecords('benefit', [
        const OfflineRecord('22', {
          'id': 22,
          'updated_at': null,
          'created_at': first,
        }),
      ]);
      await dio.put('/benefits/22', data: {'discount_percent': 30});
      offline = false;
      adapter.on(
        'PUT',
        '/api/v1/benefits/22',
        (_) => const FakeReply(409, {
          'code': 'conflict',
          'updated_at': next,
          'current_entity': {'id': 22, 'discount_percent': 45},
        }),
      );
      expect(await worker.syncNow(), 0);
      expect(adapter.requests.single.headers['If-Unmodified-Since'], first);
      final blocked = (await pending()).single;
      expect(await queue.retryItem(blocked.id, reviewedVersion: next), isTrue);
      adapter.on(
        'PUT',
        '/api/v1/benefits/22',
        (_) => const FakeReply(200, {'id': 22, 'status': 'updated'}),
      );
      expect(await worker.syncNow(), 1);
      expect(adapter.requests.last.headers['If-Unmodified-Since'], next);
      expect(await pending(), isEmpty);
    },
  );

  test(
    'blob LRU excludes staged uploads and transaction rollback is atomic',
    () async {
      final files = OfflineBlobStore(db, maxCacheBytes: 4);
      await files.put('one', Uint8List.fromList([1, 2]));
      await files.put('two', Uint8List.fromList([3, 4]));
      await files.put(
        'pinned',
        Uint8List.fromList([0, 0, 0, 0, 0]),
        pinned: true,
      );
      await files.get('one');
      await files.put('three', Uint8List.fromList([5, 6]));
      expect(await files.get('two'), isNull);
      expect((await files.get('one'))?.bytes, [1, 2]);
      await files.clearCache();
      expect((await files.get('pinned'))?.bytes, [0, 0, 0, 0, 0]);
      await expectLater(
        db.transaction(() async {
          await files.put('rollback', Uint8List.fromList([5]), pinned: true);
          throw StateError('cancel');
        }),
        throwsStateError,
      );
      expect(await files.get('rollback'), isNull);
    },
  );

  test(
    'web uploads use bytes, retain filename and are removed only after acknowledgement',
    () async {
      final file = FormData.fromMap({
        'doc_type': 'receipt',
        'file': MultipartFile.fromBytes([1, 3, 5], filename: 'счёт.pdf'),
      });
      await dio.post('/resident-dossiers/90/documents', data: file);
      final row = (await pending()).single;
      final key = 'outbox:${row.idempotencyKey}:0';
      await queue.blobs.clearCache();
      expect((await queue.blobs.get(key))?.bytes, [1, 3, 5]);
      adapter.on(
        'POST',
        '/api/v1/resident-dossiers/90/documents',
        (_) => const FakeReply(201, {'id': 42}),
      );
      offline = false;
      expect(await worker.syncNow(), 1);
      final sent = adapter.requests.single.data as FormData;
      expect(sent.files.single.value.filename, 'счёт.pdf');
      expect(sent.fields.single.value, 'receipt');
      expect(await queue.blobs.get(key), isNull);
    },
  );

  test(
    'GIS template batches retain all files until the server accepts every template',
    () async {
      for (final group in ['house-works', 'work-plans', 'work-reports']) {
        final path = '/$group/upload-templates';
        final response = await dio.post(
          path,
          data: FormData.fromMap({
            'files': [
              MultipartFile.fromBytes([1], filename: '1.xlsx'),
              MultipartFile.fromBytes([2], filename: '2.xlsx'),
            ],
          }),
        );
        expect(response.data, {offlineQueuedExtraKey: true});
        adapter.on(
          'POST',
          '/api/v1$path',
          (_) => FakeReply(200, {
            'total': 2,
            'saved': group == 'work-plans' ? 1 : 2,
          }),
        );
      }
      final rows = await pending();
      expect(rows, hasLength(3));
      expect(adapter.requests, isEmpty);
      offline = false;
      expect(await worker.syncNow(), 2);
      expect((await pending()).single.status, OutboxStatus.failedNeedsReview);
      for (final row in rows) {
        final failed = row.endpoint.startsWith('/work-plans/');
        final key = 'outbox:${row.idempotencyKey}';
        final sent = adapter.requests.singleWhere(
          (r) => r.path == row.endpoint,
        );
        final body = sent.data as FormData;
        expect(body.files.map((e) => e.value.filename), ['1.xlsx', '2.xlsx']);
        expect((await queue.blobs.get('$key:0'))?.bytes, failed ? [1] : null);
        expect((await queue.blobs.get('$key:1'))?.bytes, failed ? [2] : null);
      }
    },
  );

  test(
    'preflight keeps source until review, never schedules actual import',
    () async {
      final preview = await dio.post(
        '/import/xls',
        data: FormData.fromMap({
          'file': MultipartFile.fromBytes([1, 2], filename: 'data.xls'),
          'dry_run': 'true',
          'period_date': '2026-12-01',
        }),
      );
      expect(preview.data[offlineQueuedExtraKey], isTrue);
      final row = (await pending()).single;
      expect(row.operationType, OutboxOperationType.fileImport);
      final key = 'outbox:${row.idempotencyKey}:0';
      offline = false;
      adapter.on(
        'POST',
        '/api/v1/import/xls',
        (_) => const FakeReply(200, {'created': 1, 'warnings': []}),
      );
      expect(await worker.syncNow(), 1);
      final form = adapter.requests.single.data as FormData;
      expect(Map.fromEntries(form.fields)['dry_run'], 'true');
      expect((await queue.blobs.get(key))?.bytes, [1, 2]);
      expect(await pending(), isEmpty);
      expect((await queue.watchImportChecks(scope).first).single.id, row.id);
      await queue.deleteItem(row.id);
      expect(await queue.blobs.get(key), isNull);
    },
  );

  test(
    'summary meter sheet queues independent rows which can fail separately',
    () async {
      final result = await MeterService(dio).saveBulkValues(
        period: DateTime(2026, 12, 1),
        readingDate: DateTime(2026, 12, 8),
        items: [
          {'meter_id': 4, 'meter_resource_id': 25, 'value_t1': '900'},
          {'meter_id': 5, 'meter_resource_id': 26, 'value_t1': '300'},
        ],
      );
      expect(result.savedCount, 2);
      expect(result.results.every((e) => e.isSaved), isTrue);
      expect((await store.getRecords('meter_value')).length, 2);
      offline = false;
      adapter.on(
        'POST',
        '/api/v1/meters/4/values',
        (_) => const FakeReply(422, {'detail': 'Ошибка'}),
      );
      adapter.on(
        'POST',
        '/api/v1/meters/5/values',
        (_) => const FakeReply(201, {'id': 180}),
      );
      expect(await worker.syncNow(), 1);
      expect((await pending()).single.status, OutboxStatus.failedNeedsReview);
      expect(adapter.requests.last.data.containsKey('meter_id'), isFalse);
    },
  );

  test(
    'web incident photos are transactional and follow parent remap',
    () async {
      final repo = SyncRepository(db);
      await repo.savePhotoBytesOffline(
        incidentId: -9,
        bytes: Uint8List.fromList([1, 2]),
        name: 'дом.jpg',
      );
      final row = (await repo.getPendingChanges()).single;
      final payload = SyncRepository.decodePayload(row);
      final key = payload['blob_key'] as String;
      expect((await repo.getPhotoBytes(key))?.name, 'дом.jpg');
      await repo.resolveTemporaryId('incident', -9, 15);
      expect((await repo.getPendingChanges()).single.entityId, 15);
      await repo.discardOfflinePhoto(payload['temp_photo_id'] as int);
      expect(await queue.blobs.get(key), isNull);
      expect(await repo.getPendingChanges(), isEmpty);
    },
  );

  test('cannot publish a shared report preset without admin role', () async {
    const path = '/payment-documents/reports/presets';
    await expectLater(
      dio.post(path, data: {'name': 'Расчёт', 'is_shared': true}),
      throwsA(isA<DioException>()),
    );
    final response = await dio.post(
      path,
      data: {
        'name': 'Расчёт',
        'config_json': {'period': '2026-12'},
      },
    );
    expect(response.data['user_id'], scope.userId);
    expect(response.data['can_edit'], isTrue);
    final id = response.data['id'];
    await dio.put(
      '$path/$id',
      data: {'name': 'Перерасчёт', 'keep_config': true},
    );
    final saved = await store.getRecord('custom_report_preset', '$id');
    expect(saved?['config_json']['period'], '2026-12');
    expect(saved?['name'], 'Перерасчёт');
    await queue.deleteItem((await pending()).last.id);
    expect(
      (await store.getRecord('custom_report_preset', '$id'))?['name'],
      'Расчёт',
    );
  });

  test(
    'a local delete is undone atomically and work periods stay distinct',
    () async {
      await store.putRecords('benefit', [
        const OfflineRecord('5', {'id': 5, 'account_id': 6, 'amount': 12}),
      ]);
      await dio.delete('/benefits/5');
      expect(await store.getRecord('benefit', '5'), isNull);
      await queue.deleteItem((await pending()).single.id);
      expect((await store.getRecord('benefit', '5'))?['amount'], 12);
      for (final month in [1, 2]) {
        await dio.put(
          '/work-reports/20',
          data: {'year': 2026, 'month': month, 'items': []},
        );
      }
      final work = await store.getRecords('work_report', parentId: 20);
      expect(work.map((e) => e['month']), unorderedEquals([1, 2]));
      await dio.put('/legal-cases/account/6', data: {'stage': 'pretrial'});
      expect((await store.getRecord('legal_case', '6'))?['account_id'], 6);
    },
  );

  test(
    'private document is readable from staging, then via GET cache after acknowledgement',
    () async {
      dio.interceptors.add(
        OfflineCacheInterceptor(
          () => store,
          () => offline,
          canRead: (_) => granted,
        ),
      );
      final files = ResidentDossierService(dio);
      final data = Uint8List.fromList([37, 80, 68, 70]);
      final draft = await files.uploadDocument(
        8,
        docType: 'passport',
        bytes: data,
        filename: 'первая страница.pdf',
      );
      expect(draft.id, isNegative);
      expect(draft.originalFilename, 'первая страница.pdf');
      expect(draft.mimeType, 'application/pdf');
      expect(await files.downloadDocumentBytes(8, draft.id), data);
      await expectLater(
        files.downloadDocumentBytes(9, draft.id),
        throwsA(isA<DioException>()),
      );
      granted = false;
      await expectLater(
        files.downloadDocumentBytes(8, draft.id),
        throwsA(isA<DioException>()),
      );
      granted = true;
      adapter.on(
        'POST',
        '/api/v1/resident-dossiers/8/documents',
        (_) => const FakeReply(201, {'id': 55, 'account_id': 8}),
      );
      offline = false;
      expect(await worker.syncNow(), 1);
      offline = true;
      expect(await files.downloadDocumentBytes(8, 55), data);
      expect(adapter.calls, hasLength(1));
    },
  );

  test(
    'new court file overrides the old cached bytes and cancellation undoes the override',
    () async {
      dio.interceptors.add(OfflineCacheInterceptor(() => store, () => offline));
      final files = LegalCaseService(dio);
      const path = '/legal-cases/account/17/decision-file';
      final options = RequestOptions(
        path: path,
        baseUrl: dio.options.baseUrl,
        queryParameters: {'inline': true},
      );
      final old = Uint8List.fromList([1, 2, 3]);
      final data = Uint8List.fromList([4, 5, 6]);
      await queue.blobs.put(
        'http:${OfflineCacheInterceptor.cacheKey(options)}',
        old,
      );
      await files.uploadDecisionFile(17, bytes: data, filename: 'решение.pdf');
      final current = await files.downloadDecisionFile(17, inline: true);
      expect(current.bytes, data);
      expect(current.mimeType, 'application/pdf');
      await queue.deleteItem((await pending()).single.id);
      expect((await files.downloadDecisionFile(17, inline: true)).bytes, old);
      expect(adapter.calls, isEmpty);
    },
  );

  test(
    'new incident attachment is immediately visible to the same incident only',
    () async {
      dio.interceptors.add(OfflineCacheInterceptor(() => store, () => offline));
      final data = Uint8List.fromList([4, 5, 6]);
      final result = await dio.post(
        '/incidents/72/attachments',
        data: FormData.fromMap({
          'file': MultipartFile.fromBytes(data, filename: 'смета.pdf'),
        }),
      );
      final id = result.data['id'];
      expect(
        (await store.getRecords(
          OfflineCollections.incidentAttachment,
          parentId: 72,
        )).single['id'],
        id,
      );
      final opts = Options(responseType: ResponseType.bytes);
      expect(
        (await dio.get<List<int>>(
          '/incidents/72/attachments/$id/file',
          options: opts,
        )).data,
        data,
      );
      await expectLater(
        dio.get<List<int>>('/incidents/73/attachments/$id/file', options: opts),
        throwsA(isA<DioException>()),
      );
    },
  );

  test(
    'GIS replaces exactly one group, preserves other owners and permits an empty group',
    () async {
      const path = '/gis/details/params';
      const op = {'owner_type': 'house', 'owner_id': 7, 'group_key': 'common'};
      const keep = {
        'owner_type': 'house',
        'owner_id': 8,
        'group_key': 'common',
      };
      await store.putRecords(OfflineCollections.gisParam, [
        const OfflineRecord('31', {
          'id': 31,
          ...op,
          'param_name': 'a',
          'value': 'old',
        }),
        const OfflineRecord('32', {
          'id': 32,
          ...keep,
          'param_name': 'a',
          'value': 'keep',
        }),
      ]);
      for (final params in [
        [
          {'param_name': 'a', 'value': 'new'},
        ],
        [],
      ]) {
        await dio.put(path, data: {...op, 'params': params});
      }
      final drafts = await store.getRecords(OfflineCollections.gisParam);
      expect(
        drafts.where((e) => e['_local_pending'] == true).single['params'],
        isEmpty,
      );
      adapter.on(
        'PUT',
        '/api/v1$path',
        (req) => FakeReply(200, {
          'params': [
            for (final item in req.data['params'])
              {'id': 33, ...op, ...(item as Map)},
          ],
        }),
      );
      offline = false;
      expect(await worker.syncNow(), 2);
      final finalRows = await store.getRecords(OfflineCollections.gisParam);
      expect(finalRows.single['id'], 32);
    },
  );

  test(
    'photo requests only use the authenticated client on allowed server paths',
    () {
      const base = 'https://test.local/api/v1';
      const path = '/uploads/photos/incident/9/a.jpg';
      expect(
        applicationPhotoUrl(base, path).toString(),
        'https://test.local$path',
      );
      expect(applicationPhotoUrl(base, 'https://foreign.test$path'), isNull);
      expect(applicationPhotoUrl(base, '//foreign.test$path'), isNull);
      expect(applicationPhotoUrl(base, '/api/v1/users/me'), isNull);
      expect(applicationPhotoUrl(base, 'http://test.local$path'), isNull);
      expect(
        applicationPhotoUrl(base, '/api/v1/incidents/5/comments/7/attachment'),
        isNotNull,
      );
    },
  );

  test(
    'house and boiler photos are visible immediately, acknowledged or cancelled atomically',
    () async {
      final sync = SyncRepository(db);
      final locations = LocationService(dio, sync);
      final boilers = BoilerHouseService(dio, sync);
      final data = Uint8List.fromList([1, 2, 3]);
      final house = await locations.uploadLocationPhotoBytes(7, data);
      final boiler = await boilers.uploadBoilerHousePhotoBytes(8, data);
      expect(house.id, isNegative);
      expect(boiler.id, isNegative);
      expect((await sync.watchHousePhotos(7).first).single.url, house.url);
      expect((await sync.watchBoilerPhotos(8).first).single.url, boiler.url);
      expect((await queue.blobs.get(house.url))?.bytes, data);
      await queue.deleteItem(
        (await pending()).firstWhere((e) => e.docId == boiler.id).id,
      );
      expect(await queue.blobs.get(boiler.url), isNull);
      expect(await sync.watchBoilerPhotos(8).first, isEmpty);
      adapter.on(
        'POST',
        '/api/v1/locations/7/photos/',
        (_) => const FakeReply(201, {
          'id': 11,
          'url': '/uploads/photos/saved_location/7/11.jpg',
        }),
      );
      offline = false;
      expect(await worker.syncNow(), 1);
      expect((await sync.watchHousePhotos(7).first).single.id, 11);
      expect(await queue.blobs.get(house.url), isNull);
      final url = 'https://test.local/uploads/photos/saved_location/7/11.jpg';
      dio.interceptors.add(OfflineCacheInterceptor(() => store, () => offline));
      offline = true;
      expect(
        (await dio.get<List<int>>(
          url,
          options: Options(responseType: ResponseType.bytes),
        )).data,
        data,
      );
      offline = true;
      await locations.deleteLocationPhoto(7, 11);
      expect(await sync.watchHousePhotos(7).first, isEmpty);
      await queue.deleteItem((await pending()).single.id);
      expect((await sync.watchHousePhotos(7).first).single.id, 11);
    },
  );

  test(
    'cashier keeps its version and rebases its own subsequent payment',
    () async {
      const path = '/payment-documents/42/pay';
      const initial = '2026-11-11T10:00:00Z';
      const updated = '2026-11-11T11:00:00Z';
      for (final amount in [23, 24]) {
        await queue.enqueue(
          organizationId: 7,
          userId: 9,
          docId: 42,
          operationType: OutboxOperationType.cashierPayment,
          title: 'Оплата',
          endpoint: path,
          payload: {
            'amount': amount,
            '_cashier_version': initial,
            '_cashier_base': {'debt_end': 100},
          },
        );
      }
      adapter.on('POST', '/api/v1$path', (request) {
        expect(request.headers['X-Offline-Write'], '1');
        expect(request.data.containsKey('_cashier_version'), isFalse);
        expect(request.data.containsKey('_cashier_base'), isFalse);
        return const FakeReply(200, {'updated_at': updated});
      });
      offline = false;
      expect(await worker.syncNow(), 2);
      expect(adapter.requests.map((r) => r.headers['If-Unmodified-Since']), [
        initial,
        updated,
      ]);
    },
  );
}
