import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/offline_mutation_router.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/services/write_receipt.dart';
import 'package:teploservice_flutter/utils/delivery_retry.dart';
import 'fake_adapter.dart';

void main() {
  const scope = OutboxActorScope(organizationId: 7, userId: 4);
  late AppDatabase db;
  late OfflineOutboxRepository repo;
  late FakeAdapter server;
  late Dio dio;
  late OutboxSyncService worker;
  late bool mayQueue;

  Future<List<OfflineOutboxDb>> pending() =>
      repo.getUnsyncedForOrganization(7, userId: 4);

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = OfflineOutboxRepository(db);
    server = FakeAdapter();
    mayQueue = false;
    dio = fakeDio(server);
    dio.interceptors.addAll([
      OfflineMutationInterceptor(
        repository: () => repo,
        cache: () => OfflineCacheStore(db),
        actor: () => scope,
        offline: () => false,
        canEdit: () => mayQueue,
        hasPermission: (_) => true,
        preferQueue: true,
      ),
      WriteReceiptInterceptor(
        repository: () => repo,
        actor: () => scope,
        online: () => true,
        allowReplay: () => mayQueue,
      ),
    ]);
    worker = OutboxSyncService(
      repository: repo,
      dio: dio,
      actorScope: () => scope,
      isServerUnreachable: () => false,
      canReplay: () => mayQueue,
      probeServer: () async => true,
    );
  });

  tearDown(() async {
    worker.dispose();
    await worker.whenIdle;
    dio.close();
    await db.close();
  });

  test('Касса: после аварийного выхода проверяется только квитанция', () async {
    await repo.reserveForeground(
      scope: scope,
      key: 'reserved-12',
      method: 'POST',
      path: '/payment-documents/12/pay',
      payload: {'endpoint': 'POST /api/v1/payment-documents/12/pay'},
    );
    expect((await pending()).single.status, OutboxStatus.syncing);
    expect((await pending()).single.title, contains('Платёжный документ №12'));
    worker.start(syncImmediately: false);
    server.on('GET', '/api/v1/sync/write-receipt', (options) {
      expect(options.headers['X-Command-Key'], 'reserved-12');
      return const FakeReply(200, {'state': 'confirmed'});
    });
    expect(await worker.syncPending(), 1);
    expect(await pending(), isEmpty);
    expect(server.calls, ['GET /api/v1/sync/write-receipt']);
  });

  test(
    'Прямой ответ или отказ снимает резерв, пароли и черновики не сохраняются',
    () async {
      server.on(
        'PUT',
        '/api/v1/accounts/9',
        (_) => const FakeReply(200, {'id': 9}),
      );
      await dio.put('/accounts/9', data: {'name': 'test'});
      expect(server.requests.last.headers['Idempotency-Key'], isNotEmpty);
      expect(await pending(), isEmpty);
      server.on('PUT', '/api/v1/accounts/9', (_) => const FakeReply(403));
      await expectLater(dio.put('/accounts/9'), throwsA(isA<DioException>()));
      expect(await pending(), isEmpty);
      await expectLater(
        dio.post('/auth/login', data: {'password': 'example'}),
        throwsA(isA<DioException>()),
      );
      expect(server.requests.last.headers['Idempotency-Key'], isNull);
    },
  );

  test(
    'Без прав офлайн не сохраняем тело и не отправляем изменение без подтверждения',
    () async {
      server.on('PUT', '/api/v1/incidents/5', (_) => const FakeReply(504));
      await expectLater(
        dio.put('/incidents/5', data: {'title': 'private'}),
        throwsA(isA<DioException>()),
      );
      final row = (await pending()).single;
      expect(row.payloadJson, isNot(contains('private')));
      server.on(
        'GET',
        '/api/v1/sync/write-receipt',
        (_) => const FakeReply(200, {'state': 'unknown'}),
      );
      expect(await worker.syncNow(), 0);
      expect(server.calls.length, 2);
      expect((await pending()).single.status, OutboxStatus.failedNeedsReview);
    },
  );

  test(
    'Повтор записи дома после разрыва сохраняет ключ, тело и исходную версию',
    () async {
      mayQueue = true;
      server.on('PUT', '/api/v1/locations/1', (_) => const FakeReply.offline());
      await expectLater(
        dio.put(
          '/locations/1',
          data: {'name': 'A'},
          options: Options(headers: {'If-Unmodified-Since': 'v1'}),
        ),
        throwsA(isA<DioException>()),
      );
      final row = (await pending()).single;
      expect(jsonDecode(row.payloadJson)['replay'], isTrue);
      server.on(
        'GET',
        '/api/v1/sync/write-receipt',
        (_) => const FakeReply(200, {'state': 'unknown'}),
      );
      server.on('PUT', '/api/v1/locations/1', (r) {
        expect(r.headers['Idempotency-Key'], row.idempotencyKey);
        expect(r.headers['If-Unmodified-Since'], 'v1');
        expect(r.data, {'name': 'A'});
        return const FakeReply(200, {'id': 1});
      });
      expect(await worker.syncNow(), 1);
      expect(await pending(), isEmpty);
    },
  );

  test(
    'Новая транзакция будит очередь. Проекция заменяется реальным ID',
    () async {
      mayQueue = true;
      worker.start(syncImmediately: false);
      final done = worker.activity.firstWhere((e) => e.lastSyncedCount == 1);
      server.on(
        'POST',
        '/api/v1/subsidies/',
        (_) => const FakeReply(201, {'id': 6, 'account_id': 3}),
      );
      final result = await dio.post(
        '/subsidies/',
        data: {'account_id': 3, 'amount': 5},
      );
      expect(result.extra[offlineQueuedExtraKey], true);
      await done.timeout(const Duration(seconds: 5));
      expect(server.calls, ['POST /api/v1/subsidies/']);
      expect(await pending(), isEmpty);
      expect(
        (await OfflineCacheStore(db).getRecords('subsidy')).single['id'],
        6,
      );
    },
  );

  test('Один 504 не задерживает платёж другого документа', () async {
    for (final doc in [1, 1, 2]) {
      await repo.enqueue(
        organizationId: 7,
        userId: 4,
        operationType: OutboxOperationType.cashierPayment,
        title: 'Касса',
        docId: doc,
        endpoint: '/payment-documents/$doc/pay',
        payload: {'_cashier_version': 'v1', 'amount': 100},
      );
    }
    server.on(
      'POST',
      '/api/v1/payment-documents/1/pay',
      (_) => const FakeReply(504),
    );
    server.on(
      'POST',
      '/api/v1/payment-documents/2/pay',
      (_) => const FakeReply(200, {}),
    );
    expect(await worker.syncPending(), 1);
    expect((await pending()).map((r) => r.docId), [1, 1]);
    expect(server.calls.length, 2);
  });

  test('После отзыва прав возможна только сверка результата', () async {
    mayQueue = true;
    server.on('PUT', '/api/v1/locations/1', (_) => const FakeReply.offline());
    await expectLater(dio.put('/locations/1', data: {'name': 'A'}), throwsA(isA<DioException>()));
    mayQueue = false;
    server.on('GET', '/api/v1/sync/write-receipt',
        (_) => const FakeReply(200, {'state': 'unknown'}));
    expect(await worker.syncNow(), 0);
    expect(server.calls.length, 2);
    expect((await pending()).single.status, OutboxStatus.failedNeedsReview);
  });

  test('Просроченный ключ создания не допускает повтор даже из общей очереди', () async {
    await repo.enqueue(
      organizationId: 7, userId: 4, title: 'Субсидия',
      operationType: 'mutation:subsidy', endpoint: '/subsidies/',
      payload: {
        'create': true,
        'body': {'amount': 10},
        '_first_attempt_at': DateTime.now().toUtc().subtract(const Duration(days: 9)).toIso8601String(),
      },
    );
    expect(await worker.syncNow(), 0);
    final row = (await pending()).single;
    expect(row.lastErrorRu, expiredReplayMessage);
    expect(await repo.retryItem(row.id), isFalse);
    expect((await repo.retryAllFailed(organizationId: 7, userId: 4)).skippedConflicts, 1);
    expect(server.calls, isEmpty);
  });

  test('Занятый ключ не является конфликтом правок', () {
    final opts = RequestOptions(path: '/incidents/1');
    DioException conflict(bool busy) => DioException(
      requestOptions: opts,
      response: Response(
        requestOptions: opts,
        statusCode: 409,
        headers: Headers.fromMap({
          if (busy) 'Retry-After': ['7'],
        }),
      ),
    );
    expect(retryAfter(conflict(true)), const Duration(seconds: 7));
    expect(retryAfter(conflict(false)), isNull);
  });
}
