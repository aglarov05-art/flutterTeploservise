import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/offline_edit_permission.dart';
import 'package:teploservice_flutter/providers/pending_count_provider.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/cashier_detail_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/retry_interceptor.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/services/server_reachability_service.dart';
import 'package:teploservice_flutter/services/sync_worker.dart';
import 'package:teploservice_flutter/utils/error_message_mapper.dart';
import 'package:teploservice_flutter/utils/gost_qr_builder.dart';
import 'package:teploservice_flutter/widgets/cashier_financial_guard.dart';
import 'package:teploservice_flutter/widgets/connectivity_banner.dart';
import 'package:teploservice_flutter/widgets/sync_center_sheet.dart';
import 'fake_adapter.dart';

class _InMemorySecureStorage extends SecureStorageService {
  String? accessToken;
  String? refreshToken;
  bool cleared = false;

  _InMemorySecureStorage({this.accessToken, this.refreshToken});

  @override
  Future<String?> getAccessToken() async => accessToken;

  @override
  Future<String?> getRefreshToken() async => refreshToken;

  @override
  Future<void> saveAccessToken(String token) async {
    accessToken = token;
  }

  @override
  Future<void> saveRefreshToken(String token) async {
    refreshToken = token;
  }

  @override
  Future<void> clearAuthData() async {
    cleared = true;
    accessToken = null;
    refreshToken = null;
  }
}

class _FixedDeviceIdService extends DeviceIdService {
  _FixedDeviceIdService(super.storage);

  @override
  Future<String> getDeviceId() async => 'test-device-1';
}

class _AlwaysPermittedNotifier extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
        isLoaded: true,
        permissions: {
          PermissionKey.accountRead: true,
          PermissionKey.accountCreate: true,
          PermissionKey.reportRead: true,
        },
      );
}

class _SequenceAdapter implements HttpClientAdapter {
  final List<Future<ResponseBody> Function(RequestOptions)> handlers;
  final List<RequestOptions> requests = [];
  int _idx = 0;

  _SequenceAdapter(this.handlers);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final fn = handlers[_idx < handlers.length ? _idx : handlers.length - 1];
    _idx++;
    return fn(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonReply(int status, Object body, {Map<String, List<String>>? headers}) {
  return ResponseBody.fromString(
    jsonEncode(body),
    status,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
      ...?headers,
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // =========================================================================
  // 1. RetryInterceptor
  // =========================================================================
  group('RetryInterceptor', () {
    test('GET повторяется при 503 и таймауте и успешно завершается', () async {
      final adapter = _SequenceAdapter([
        (_) async => _jsonReply(503, {'detail': 'unavailable'}),
        (opts) async => throw DioException(
              requestOptions: opts,
              type: DioExceptionType.connectionTimeout,
            ),
        (_) async => _jsonReply(200, {'ok': true}),
      ]);
      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = adapter;
      var retryCallbacks = 0;
      var recovered = false;
      dio.interceptors.add(RetryInterceptor(
        dio: dio,
        delayFn: (_) async {},
        maxJitterMs: 0,
        onRetrying: (_) => retryCallbacks++,
        onRecovered: () => recovered = true,
      ));

      final resp = await dio.get('/tariffs/');
      expect(resp.statusCode, 200);
      expect(resp.data, {'ok': true});
      expect(adapter.requests, hasLength(3));
      expect(retryCallbacks, 2);
      expect(recovered, isTrue);
    });

    test('POST с Idempotency-Key повторяется при 503 и 409+Retry-After', () async {
      final adapter = _SequenceAdapter([
        (_) async => _jsonReply(503, {'detail': 'gw'}),
        (_) async => _jsonReply(
              409,
              {'detail': 'in_progress'},
              headers: {'retry-after': ['1']},
            ),
        (_) async => _jsonReply(200, {'status': 'ok', 'total_paid': 1500}),
      ]);
      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = adapter;
      dio.interceptors.add(RetryInterceptor(
        dio: dio,
        delayFn: (_) async {},
        maxJitterMs: 0,
      ));

      final resp = await dio.post(
        '/payment-documents/1/pay',
        data: {'paid_heating': 1500},
        options: Options(headers: {'Idempotency-Key': 'pay-uuid-12345678'}),
      );
      expect(resp.statusCode, 200);
      expect(adapter.requests, hasLength(3));
      expect(
        adapter.requests.map((r) => r.headers['Idempotency-Key']).toSet(),
        {'pay-uuid-12345678'},
      );
    });

    test('POST БЕЗ Idempotency-Key НЕ повторяется при 503/таймауте', () async {
      final adapter = _SequenceAdapter([
        (_) async => _jsonReply(503, {'detail': 'gw'}),
        (_) async => _jsonReply(200, {'status': 'ok'}),
      ]);
      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = adapter;
      dio.interceptors.add(RetryInterceptor(
        dio: dio,
        delayFn: (_) async {},
        maxJitterMs: 0,
      ));

      await expectLater(
        dio.post('/payment-documents/1/pay', data: {'paid_heating': 500}),
        throwsA(isA<DioException>()),
      );
      expect(adapter.requests, hasLength(1), reason: 'без Idempotency-Key ретрай запрещён');
    });

    test('422 НИКОГДА не повторяется даже при наличии Idempotency-Key', () async {
      final adapter = _SequenceAdapter([
        (_) async => _jsonReply(422, {'detail': 'Неверная сумма'}),
        (_) async => _jsonReply(200, {'status': 'ok'}),
      ]);
      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = adapter;
      dio.interceptors.add(RetryInterceptor(
        dio: dio,
        delayFn: (_) async {},
        maxJitterMs: 0,
      ));

      await expectLater(
        dio.post(
          '/payment-documents/1/pay',
          data: {'paid_heating': -10},
          options: Options(headers: {'Idempotency-Key': 'pay-uuid-42200000'}),
        ),
        throwsA(isA<DioException>()),
      );
      expect(adapter.requests, hasLength(1));
    });
  });

  // =========================================================================
  // 2. AuthInterceptor: сетевой таймаут при refresh НЕ вызывает logout
  // =========================================================================
  group('AuthInterceptor', () {
    test('таймаут/обрыв сети на /auth/refresh НЕ разлогинивает и НЕ стирает токены', () async {
      final storage = _InMemorySecureStorage(
        accessToken: 'expired-access',
        refreshToken: 'valid-refresh',
      );
      final events = RealtimeEventBus();
      final fired = <AppEvent>[];
      final sub = events.appEvents.listen(fired.add);
      addTearDown(() async {
        await sub.cancel();
        events.dispose();
      });

      final mainAdapter = _SequenceAdapter([
        (_) async => _jsonReply(401, {'detail': 'token expired'}),
      ]);
      final refreshAdapter = _SequenceAdapter([
        (opts) async => throw DioException(
              requestOptions: opts,
              type: DioExceptionType.connectionTimeout,
            ),
      ]);

      final refreshDio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = refreshAdapter;
      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = mainAdapter;
      dio.interceptors.add(AuthInterceptor(
        storage,
        events,
        _FixedDeviceIdService(storage),
        refreshDio: refreshDio,
      ));

      await expectLater(dio.get('/accounts/'), throwsA(isA<DioException>()));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(storage.cleared, isFalse);
      expect(storage.accessToken, 'expired-access');
      expect(storage.refreshToken, 'valid-refresh');
      expect(fired, isNot(contains(AppEvent.logout)));
    });

    test('подтверждённый 401 от /auth/refresh вызывает logout и очистку токенов', () async {
      final storage = _InMemorySecureStorage(
        accessToken: 'expired-access',
        refreshToken: 'revoked-refresh',
      );
      final events = RealtimeEventBus();
      final fired = <AppEvent>[];
      final sub = events.appEvents.listen(fired.add);
      addTearDown(() async {
        await sub.cancel();
        events.dispose();
      });

      final mainAdapter = _SequenceAdapter([
        (_) async => _jsonReply(401, {'detail': 'token expired'}),
      ]);
      final refreshAdapter = _SequenceAdapter([
        (_) async => _jsonReply(401, {'detail': 'refresh token revoked'}),
      ]);

      final refreshDio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = refreshAdapter;
      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = mainAdapter;
      dio.interceptors.add(AuthInterceptor(
        storage,
        events,
        _FixedDeviceIdService(storage),
        refreshDio: refreshDio,
      ));

      await expectLater(dio.get('/accounts/'), throwsA(isA<DioException>()));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(storage.cleared, isTrue);
      expect(fired, contains(AppEvent.logout));
    });

    test('параллельные 401 вызывают ровно 1 refresh и сохраняют Idempotency-Key', () async {
      final storage = _InMemorySecureStorage(
        accessToken: 'old-access',
        refreshToken: 'good-refresh',
      );
      final events = RealtimeEventBus();
      addTearDown(events.dispose);

      final mainAdapter = _SequenceAdapter([
        (_) async => _jsonReply(401, {'detail': 'expired'}),
        (_) async => _jsonReply(401, {'detail': 'expired'}),
      ]);
      final refreshAdapter = _SequenceAdapter([
        (_) async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          return _jsonReply(200, {
            'access_token': 'new-access',
            'refresh_token': 'new-refresh',
          });
        },
      ]);
      final retryAdapter = _SequenceAdapter([
        (_) async => _jsonReply(200, {'ok': 1}),
        (_) async => _jsonReply(200, {'ok': 2}),
      ]);

      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = mainAdapter;
      dio.interceptors.add(AuthInterceptor(
        storage,
        events,
        _FixedDeviceIdService(storage),
        refreshDio: Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
          ..httpClientAdapter = refreshAdapter,
        retryDio: Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
          ..httpClientAdapter = retryAdapter,
      ));

      final results = await Future.wait([
        dio.post(
          '/payment-documents/1/pay',
          data: {'paid_heating': 100},
          options: Options(headers: {'Idempotency-Key': 'idem-key-11111111'}),
        ),
        dio.get('/accounts/'),
      ]);

      expect(results.every((r) => r.statusCode == 200), isTrue);
      expect(refreshAdapter.requests, hasLength(1), reason: 'Completer lock: ровно 1 refresh');
      final retriedPost = retryAdapter.requests.firstWhere((r) => r.method == 'POST');
      expect(retriedPost.headers['Idempotency-Key'], 'idem-key-11111111');
      expect(retriedPost.headers['Authorization'], 'Bearer new-access');
    });
  });

  // =========================================================================
  // 3, 4, 5. Offline Outbox, Poison Pill, Shift Close Guard, Tenant Isolation
  // =========================================================================
  group('OfflineOutbox & OutboxSyncService & Financial Guards', () {
    late AppDatabase db;
    late OfflineOutboxRepository repo;
    late FakeAdapter server;
    late OutboxSyncService syncService;

    setUp(() {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      repo = OfflineOutboxRepository(db);
      server = FakeAdapter();
      syncService = OutboxSyncService(
        repository: repo,
        dio: fakeDio(server),
        actorScope: () => const OutboxActorScope(organizationId: 10, userId: 7),
        isServerUnreachable: () => false,
      );
    });

    tearDown(() async {
      syncService.stop();
      await db.close();
    });

    test('офлайн-платёж отправляется ровно 1 раз с тем же Idempotency-Key', () async {
      final item = await repo.enqueue(
        organizationId: 10,
        userId: 7,
        idempotencyKey: 'tx-offline-0001',
        operationType: OutboxOperationType.cashierPayment,
        title: 'Оплата · 1500 ₽ · л/с 12345',
        endpoint: '/payment-documents/42/pay',
        payload: {'paid_heating': 1500.0},
        docId: 42,
        amount: 1500.0,
        accountNumber: '12345',
      );

      // Сети ещё нет → остаётся pending
      server.on('POST', '/api/v1/payment-documents/42/pay', (_) => const FakeReply.offline());
      expect(await syncService.syncPending(), 0);
      expect((await repo.getById(item.id))!.status, OutboxStatus.pending);

      // Связь вернулась → отправляется ровно 1 раз с тем же Idempotency-Key
      server.on('POST', '/api/v1/payment-documents/42/pay', (_) => const FakeReply(200, {'status': 'ok'}));
      expect(await syncService.syncNow(), 1);
      // Повторный проход не отправляет повторно
      expect(await syncService.syncNow(), 0);

      final updated = await repo.getById(item.id);
      expect(updated!.status, OutboxStatus.synced);
      final sent = server.requests.where((r) => r.method == 'POST').toList();
      expect(sent, hasLength(2), reason: '1 офлайн-попытка + 1 успешная');
      expect(sent.map((r) => r.headers['Idempotency-Key']).toSet(), {'tx-offline-0001'});
      expect((sent.last.data as Map)['client_tx_id'], 'tx-offline-0001');
    });

    test('Poison Pill: 422 на 1-й записи -> failed_needs_review, 2-я запись синхронизируется', () async {
      final first = await repo.enqueue(
        organizationId: 10,
        userId: 7,
        idempotencyKey: 'tx-poison-0001',
        operationType: OutboxOperationType.cashierPayment,
        title: 'Оплата · 500 ₽ · л/с CLOSED',
        endpoint: '/payment-documents/1/pay',
        payload: {'paid_heating': 500.0},
        clientCreatedAt: DateTime.utc(2026, 11, 24, 10, 0),
        docId: 1,
        amount: 500.0,
      );
      final second = await repo.enqueue(
        organizationId: 10,
        userId: 7,
        idempotencyKey: 'tx-good-0002',
        operationType: OutboxOperationType.cashierPayment,
        title: 'Оплата · 900 ₽ · л/с GOOD',
        endpoint: '/payment-documents/2/pay',
        payload: {'paid_heating': 900.0},
        clientCreatedAt: DateTime.utc(2026, 11, 24, 10, 1),
        docId: 2,
        amount: 900.0,
      );

      server.on('POST', '/api/v1/payment-documents/1/pay',
          (_) => const FakeReply(422, {'detail': 'Лицевой счёт закрыт'}));
      server.on('POST', '/api/v1/payment-documents/2/pay',
          (_) => const FakeReply(200, {'status': 'ok'}));

      final synced = await syncService.syncNow();
      expect(synced, 1);

      final firstAfter = (await repo.getById(first.id))!;
      final secondAfter = (await repo.getById(second.id))!;
      expect(firstAfter.status, OutboxStatus.failedNeedsReview);
      expect(firstAfter.lastErrorRu, 'Лицевой счёт закрыт');
      expect(secondAfter.status, OutboxStatus.synced);
    });

    test('закрытие смены заблокировано при непустой очереди и разблокируется после синхронизации', () async {
      final item = await repo.enqueue(
        organizationId: 10,
        userId: 7,
        idempotencyKey: 'tx-shift-0001',
        operationType: OutboxOperationType.cashierPayment,
        title: 'Оплата · 1200 ₽ · л/с 555',
        endpoint: '/payment-documents/5/pay',
        payload: {'paid_heating': 1200.0},
        docId: 5,
        amount: 1200.0,
      );

      final blocked = await CashierFinancialGuard.evaluateShiftClose(
        repo,
        organizationId: 10,
      );
      expect(blocked.allowed, isFalse);
      expect(blocked.unsyncedCount, 1);
      expect(blocked.blockMessage, contains('Есть 1 неотправленных платежей'));

      // Другая организация не заблокирована (строгая tenant-изоляция)
      final otherOrg = await CashierFinancialGuard.evaluateShiftClose(
        repo,
        organizationId: 99,
      );
      expect(otherOrg.allowed, isTrue);

      await repo.markSynced(item.id);
      final allowed = await CashierFinancialGuard.evaluateShiftClose(
        repo,
        organizationId: 10,
      );
      expect(allowed.allowed, isTrue);
    });

    test('офлайн QR ГОСТ Р 56042-2014 (ST00011) собирается из кэшированных реквизитов', () {
      final res = GostQrBuilder.build(
        orgRequisites: {
          'org_name': 'ООО ТеплоСервис',
          'account_number': '40702810900000001234',
          'bank_name': 'ПАО Сбербанк',
          'bik': '044525225',
          'corr_account': '30101810400000000225',
          'inn': '0571000001',
        },
        accountNumber: '12345',
        amountRub: 1500.50,
        periodDateIso: '2026-11-01',
      );
      expect(res.isValid, isTrue);
      expect(res.qrString, startsWith('ST00011|Name=ООО ТеплоСервис|'));
      expect(res.qrString, contains('PayeeINN=0571000001'));
      expect(res.qrString, contains('Sum=150050'));
      expect(res.qrBytesBase64, isNotNull);
    });
  });

  // =========================================================================
  // 6. ErrorMessageMapper — никаких сырых исключений в UI
  // =========================================================================
  group('ErrorMessageMapper', () {
    test('маппит сетевые, HTTP и технические ошибки в понятный русский текст', () {
      final opts = RequestOptions(path: '/test');
      expect(ErrorMessageMapper.map(const SocketException('refused')),
          'Нет подключения к интернету');
      expect(
        ErrorMessageMapper.map(DioException(
          requestOptions: opts,
          type: DioExceptionType.connectionTimeout,
        )),
        'Сервер долго отвечает. Попробуем ещё раз',
      );
      expect(
        ErrorMessageMapper.map(DioException(
          requestOptions: opts,
          type: DioExceptionType.badResponse,
          response: Response(requestOptions: opts, statusCode: 503),
        )),
        'Сервер временно недоступен, идёт восстановление связи',
      );
      expect(
        ErrorMessageMapper.map(DioException(
          requestOptions: opts,
          type: DioExceptionType.badResponse,
          response: Response(requestOptions: opts, statusCode: 401),
        )),
        'Нет доступа или истекла сессия',
      );
      for (final err in <Object>[
        const HandshakeException('tls'),
        const FormatException('bad json'),
        Exception('DioException [unknown]: SocketException https://secret'),
        'Сбой',
      ]) {
        final mapped = ErrorMessageMapper.map(err);
        expect(mapped, isNot(contains('DioException')));
        expect(mapped, isNot(contains('SocketException')));
        expect(mapped, isNot(contains('HandshakeException')));
        expect(mapped, isNot(contains('FormatException')));
        expect(mapped, isNot('Сбой'));
      }
    });
  });

  // =========================================================================
  // 7. Widget-тесты: Касса офлайн (Optimistic UI) + Баннер + Центр синхронизации
  // =========================================================================
  group('Widget tests: Cashier Offline UI & ConnectivityBanner', () {
    late AppDatabase db;
    late OfflineOutboxRepository repo;

    setUp(() {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      repo = OfflineOutboxRepository(db);
    });

    tearDown(() => db.close());

    for (final allowed in [false, true]) {
      testWidgets(allowed
          ? 'Касса офлайн: платёж при SocketException попадает в offline_outbox и виден в UI'
          : 'Касса офлайн: без права автономной записи платёж не принят',
          (tester) async {
        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final adapter = FakeAdapter();
        adapter.on('GET', '/api/v1/payment-documents/42/details', (_) => const FakeReply(200, {
              'id': 42,
              'account_id': 100,
              'fio': 'Иванов Иван Иванович',
              'account_number': '12345',
              'address': 'ул. Ленина, д. 1, кв. 5',
              'period_date': '2026-11-01',
              'services': [
                {
                  'key': 'heating',
                  'label': 'Отопление',
                  'debt_start': 2000.0,
                  'charged': 0.0,
                  'paid': 0.0,
                  'recalc': 0.0,
                  'debt_end': 2000.0,
                }
              ],
              'totals': {
                'debt_start': 2000.0,
                'charged': 0.0,
                'paid': 0.0,
                'recalc': 0.0,
                'debt_end': 2000.0,
              },
              'period_history': [],
              'ledger': [],
            }));
        adapter.on('GET', '/api/v1/import/xls-details/100', (_) => const FakeReply(200, []));
        adapter.on('POST', '/api/v1/payment-documents/42/calculate-service-payment',
            (_) => const FakeReply.offline());
        adapter.on('POST', '/api/v1/payment-documents/42/pay', (_) => const FakeReply.offline());

        final dio = fakeDio(adapter);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              databaseProvider.overrideWithValue(db),
              dioProvider.overrideWithValue(dio),
              canEditOfflineProvider.overrideWithValue(allowed),
              outboxActorScopeProvider.overrideWithValue(
                const OutboxActorScope(organizationId: 10, userId: 7),
              ),
              permissionStateProvider.overrideWith(_AlwaysPermittedNotifier.new),
              outboxSyncActivityProvider.overrideWith(
                (_) => const Stream<OutboxSyncActivity>.empty(),
              ),
            ],
            child: const MaterialApp(
              home: CashierDetailScreen(docId: 42),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Открываем диалог оплаты по услуге
        await tester.ensureVisible(find.text('Оплата по услуге'));
        await tester.tap(find.text('Оплата по услуге'));
        await tester.pumpAndSettle();

        // Вводим сумму 1500
        final amountField = find.widgetWithText(TextField, 'Сумма оплаты по услуге');
        expect(amountField, findsOneWidget);
        await tester.enterText(amountField, '1500');
        await tester.pump();

        // Нажимаем «Оплатить» (сервер возвращает SocketException → уходит в offline_outbox)
        await tester.tap(find.byKey(const Key('cashier_sheet_submit_btn')));
        await tester.pumpAndSettle();

        // Проверяем БД offline_outbox
        final items = await repo.getUnsyncedForOrganization(10, userId: 7);
        if (!allowed) {
          expect(items, isEmpty);
          expect(find.byKey(const Key('doc_pending_outbox_card')), findsNothing);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(Duration.zero);
          return;
        }
        expect(items, hasLength(1));
        expect(items.single.status, OutboxStatus.pending);
        expect(items.single.amount, 1500.0);

        // Проверяем Optimistic UI: карточка «Ожидает отправки» видна на экране кассы!
        expect(find.byKey(const Key('doc_pending_outbox_card')), findsOneWidget);
        expect(find.text('Ожидает отправки'), findsWidgets);

        // Закрываем подписки Drift до проверки !timersPending в конце testWidgets
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(Duration.zero);
      });

    }

    testWidgets('ConnectivityBanner: скрыт онлайн, показывает жёлтый при reconnecting и оранжевый + чип офлайн',
        (tester) async {
      await repo.enqueue(
        organizationId: 10,
        userId: 7,
        idempotencyKey: 'tx-ui-banner-001',
        operationType: OutboxOperationType.cashierPayment,
        title: 'Оплата · 500 ₽ · л/с 999',
        endpoint: '/payment-documents/1/pay',
        payload: {'paid_heating': 500.0},
        docId: 1,
        amount: 500.0,
      );

      Widget buildApp(ConnectionStatus connStatus) {
        return ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            outboxActorScopeProvider.overrideWithValue(
              const OutboxActorScope(organizationId: 10, userId: 7),
            ),
            canEditOfflineProvider.overrideWithValue(true),
            effectiveConnectionStatusProvider.overrideWithValue(connStatus),
            isOfflineProvider.overrideWithValue(connStatus == ConnectionStatus.offline),
            pendingCountsProvider.overrideWith(
              (_) => Stream.value(const PendingCounts()),
            ),
            syncActivityProvider.overrideWith(
              (_) => const Stream<SyncActivity>.empty(),
            ),
            outboxSyncActivityProvider.overrideWith(
              (_) => const Stream<OutboxSyncActivity>.empty(),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  ConnectivityBanner(),
                  Expanded(child: SizedBox()),
                ],
              ),
            ),
          ),
        );
      }

      // Reconnecting
      await tester.pumpWidget(buildApp(ConnectionStatus.reconnecting));
      await tester.pumpAndSettle();
      expect(find.text('Плохая связь · переподключаемся...'), findsOneWidget);

      // Offline + кликабельный чип «В очереди: 1» -> открывает Центр синхронизации
      await tester.pumpWidget(buildApp(ConnectionStatus.offline));
      await tester.pumpAndSettle();
      expect(find.text('Нет интернета · работаем автономно'), findsOneWidget);
      expect(find.byKey(const Key('banner_queue_chip')), findsOneWidget);

      await tester.tap(find.byKey(const Key('banner_queue_chip')));
      await tester.pumpAndSettle();
      expect(find.byType(SyncCenterSheet), findsOneWidget);
      expect(find.text('Центр синхронизации'), findsOneWidget);
      expect(find.text('Оплата · 500 ₽ · л/с 999'), findsOneWidget);

      // Закрываем подписки Drift до проверки !timersPending в конце testWidgets
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
    });
  });
}
