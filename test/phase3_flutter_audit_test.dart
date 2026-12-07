import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/services/retry_interceptor.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/services/sync_service.dart';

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
  Future<String> getDeviceId() async => 'test-device-phase3';
}

class _SequenceAdapter implements HttpClientAdapter {
  final List<Future<ResponseBody> Function(RequestOptions, Stream<List<int>>?)>
      handlers;
  final List<RequestOptions> requests = [];
  int _idx = 0;

  _SequenceAdapter(this.handlers);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    // Drain requestStream just like real HTTP adapter so finalized FormData is consumed
    if (requestStream != null) {
      await requestStream.drain<void>();
    }
    requests.add(options);
    final fn = handlers[_idx < handlers.length ? _idx : handlers.length - 1];
    _idx++;
    return fn(options, requestStream);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonReply(int status, Object body) {
  return ResponseBody.fromString(
    jsonEncode(body),
    status,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
    },
  );
}

String _makeJwt({required String sub, required int expUnix}) {
  final header = base64Url.encode(utf8.encode('{"alg":"HS256","typ":"JWT"}')).replaceAll('=', '');
  final payload = base64Url
      .encode(utf8.encode(jsonEncode({'sub': sub, 'exp': expUnix})))
      .replaceAll('=', '');
  return '$header.$payload.sig';
}

void main() {
  group('FLUT-01: TokenRefreshCoordinator single-flight & JTI rotation safety', () {
    test('параллельные HTTP 401 и WS refresh делают строго 1 POST /auth/refresh без ложного logout', () async {
      final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      final expiredJwt = _makeJwt(sub: 'оператор_1', expUnix: nowSec - 120);
      final freshJwt = _makeJwt(sub: 'оператор_1', expUnix: nowSec + 1800);

      final storage = _InMemorySecureStorage(
        accessToken: expiredJwt,
        refreshToken: 'refresh-jti-1',
      );
      final events = RealtimeEventBus();
      final firedEvents = <AppEvent>[];
      final sub = events.appEvents.listen(firedEvents.add);
      addTearDown(() async {
        await sub.cancel();
        events.dispose();
      });

      String? vaultAccess;
      String? vaultRefresh;

      // Сервер строго ротирует refresh_token: повторная отправка refresh-jti-1 вернёт 401!
      var activeServerRefresh = 'refresh-jti-1';
      final refreshAdapter = _SequenceAdapter([
        (opts, _) async {
          await Future<void>.delayed(const Duration(milliseconds: 25));
          final body = opts.data as Map<String, dynamic>;
          if (body['refresh_token'] != activeServerRefresh) {
            return _jsonReply(401, {'detail': 'Refresh token already rotated'});
          }
          activeServerRefresh = 'refresh-jti-2';
          return _jsonReply(200, {
            'access_token': freshJwt,
            'refresh_token': 'refresh-jti-2',
          });
        },
      ]);

      final refreshDio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = refreshAdapter;

      final coordinator = TokenRefreshCoordinator(
        storage,
        refreshDio: refreshDio,
        onTokensRefreshed: (access, refresh) async {
          vaultAccess = access;
          vaultRefresh = refresh;
        },
      );

      final mainAdapter = _SequenceAdapter([
        (_, _) async => _jsonReply(401, {'detail': 'token expired'}),
      ]);
      final retryAdapter = _SequenceAdapter([
        (_, _) async => _jsonReply(200, {'ok': true}),
      ]);

      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = mainAdapter;
      dio.interceptors.add(
        AuthInterceptor(
          storage,
          events,
          _FixedDeviceIdService(storage),
          refreshCoordinator: coordinator,
          retryDio: Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
            ..httpClientAdapter = retryAdapter,
        ),
      );

      // Одновременно бьют HTTP 401 и WS/startup refresh
      final results = await Future.wait<Object?>([
        dio.get('/accounts/'),
        coordinator.refreshToken(
          baseUrl: 'http://test.local/api/v1',
          failedAccessToken: expiredJwt,
        ),
      ]);

      final httpResp = results[0] as Response<dynamic>;
      final wsRefreshRes = results[1] as TokenRefreshResult;

      expect(httpResp.statusCode, 200);
      expect(wsRefreshRes, TokenRefreshResult.success);
      expect(refreshAdapter.requests, hasLength(1));
      expect(storage.cleared, isFalse);
      expect(storage.accessToken, freshJwt);
      expect(storage.refreshToken, 'refresh-jti-2');
      expect(vaultAccess, freshJwt);
      expect(vaultRefresh, 'refresh-jti-2');
      expect(firedEvents, isNot(contains(AppEvent.logout)));

      // Повторный вызов с уже устаревшим failedAccessToken мгновенно видит новый токен в storage (0 сетевых вызовов)
      final secondRes = await coordinator.refreshToken(
        baseUrl: 'http://test.local/api/v1',
        failedAccessToken: expiredJwt,
      );
      expect(secondRes, TokenRefreshResult.success);
      expect(refreshAdapter.requests, hasLength(1));
    });

    test('isAccessTokenExpiringSoon корректно декодирует кириллический sub и проверяет exp', () {
      final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      final validJwt = _makeJwt(sub: 'диспетчер_теплосервис', expUnix: nowSec + 600);
      final soonJwt = _makeJwt(sub: 'диспетчер_теплосервис', expUnix: nowSec + 20);

      expect(TokenRefreshCoordinator.isAccessTokenExpiringSoon(validJwt), isFalse);
      expect(TokenRefreshCoordinator.isAccessTokenExpiringSoon(soonJwt), isTrue);
    });
  });

  group('FLUT-02: FormData cloning on 401 refresh retry & RetryInterceptor', () {
    test('AuthInterceptor клонирует FormData при повторе после 401 без StateError', () async {
      final storage = _InMemorySecureStorage(
        accessToken: 'old-access',
        refreshToken: 'good-refresh',
      );
      final events = RealtimeEventBus();
      addTearDown(events.dispose);

      final mainAdapter = _SequenceAdapter([
        (_, _) async => _jsonReply(401, {'detail': 'expired'}),
      ]);
      final refreshAdapter = _SequenceAdapter([
        (_, _) async => _jsonReply(200, {
              'access_token': 'new-access',
              'refresh_token': 'new-refresh',
            }),
      ]);
      final retryAdapter = _SequenceAdapter([
        (_, _) async => _jsonReply(200, {'uploaded': true}),
      ]);

      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = mainAdapter;
      dio.interceptors.add(
        AuthInterceptor(
          storage,
          events,
          _FixedDeviceIdService(storage),
          refreshDio: Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
            ..httpClientAdapter = refreshAdapter,
          retryDio: Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
            ..httpClientAdapter = retryAdapter,
        ),
      );

      final formData = FormData.fromMap({
        'text': 'Фото счётчика',
        'file': MultipartFile.fromBytes([1, 2, 3, 4], filename: 'meter.jpg'),
      });

      final resp = await dio.post(
        '/incidents/10/comments/with-attachment',
        data: formData,
        options: Options(headers: {'Idempotency-Key': 'idem-multipart-401'}),
      );

      expect(resp.statusCode, 200);
      expect((resp.data as Map)['uploaded'], isTrue);
      expect(retryAdapter.requests, hasLength(1));
    });

    test('RetryInterceptor клонирует FormData при сетевом 503 ретрае с Idempotency-Key', () async {
      final adapter = _SequenceAdapter([
        (_, _) async => _jsonReply(503, {'detail': 'temporary unavailable'}),
        (_, _) async => _jsonReply(200, {'uploaded_after_retry': true}),
      ]);

      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = adapter;
      dio.interceptors.add(
        RetryInterceptor(
          dio: dio,
          maxRetries: 2,
          delayFn: (_) async {},
        ),
      );

      final formData = FormData.fromMap({
        'text': 'Акт осмотра',
        'file': MultipartFile.fromBytes([10, 20, 30], filename: 'act.pdf'),
      });

      final resp = await dio.post(
        '/incidents/10/comments/with-attachment',
        data: formData,
        options: Options(headers: {'Idempotency-Key': 'idem-multipart-503'}),
      );

      expect(resp.statusCode, 200);
      expect((resp.data as Map)['uploaded_after_retry'], isTrue);
      expect(adapter.requests, hasLength(2));
    });
  });

  group('FLUT-04 & FLUT-06: OutboxSyncService dispose & SyncService pagination guard', () {
    test('OutboxSyncService.dispose() закрывает стрим и не падает с StateError', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);

      final repo = OfflineOutboxRepository(db);
      await repo.enqueue(
        organizationId: 1,
        userId: 7,
        operationType: OutboxOperationType.cashierPayAuto,
        title: 'Оплата 500 ₽',
        endpoint: '/payment-documents/1/pay-auto',
        payload: {'total_amount': 500.0},
      );

      final gate = Completer<void>();
      final adapter = _SequenceAdapter([
        (_, _) async {
          await gate.future;
          return _jsonReply(200, {'ok': true});
        },
      ]);
      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = adapter;

      final svc = OutboxSyncService(
        repository: repo,
        dio: dio,
        actorScope: () => const OutboxActorScope(organizationId: 1, userId: 7),
        isServerUnreachable: () => false,
      );

      final doneCompleter = Completer<void>();
      svc.activity.listen((_) {}, onDone: () {
        if (!doneCompleter.isCompleted) doneCompleter.complete();
      });

      final syncFuture = svc.syncNow();
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // Уничтожаем сервис во время активного сетевого запроса (смена тенанта/выход)
      svc.dispose();
      await doneCompleter.future.timeout(const Duration(seconds: 2));

      gate.complete();
      final count = await syncFuture;
      expect(count, 1);
    });

    test('SyncService.incrementalSync выставляет offlineBypass и прерывает цикл при залипшем next_sync_id', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);

      final storage = _InMemorySecureStorage();
      final deviceSvc = _FixedDeviceIdService(storage);
      final syncRepo = SyncRepository(db);
      final rt = RealtimeService(storage, deviceSvc);
      final eventBus = RealtimeEventBus();
      addTearDown(() {
        rt.dispose();
        eventBus.dispose();
      });

      final adapter = _SequenceAdapter([
        (_, _) async => _jsonReply(200, {
              'actions': <Map<String, dynamic>>[],
              'has_more': true,
              'next_sync_id': 42,
            }),
        (_, _) async => _jsonReply(200, {
              'actions': <Map<String, dynamic>>[],
              'has_more': true,
              'next_sync_id': 42, // Не продвинулся! Раньше крутился вечно.
            }),
      ]);
      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = adapter;

      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          dioProvider.overrideWithValue(dio),
          secureStorageServiceProvider.overrideWithValue(storage),
          deviceIdServiceProvider.overrideWithValue(deviceSvc),
          realtimeServiceProvider.overrideWithValue(rt),
          realtimeEventBusProvider.overrideWithValue(eventBus),
        ],
      );
      addTearDown(container.dispose);

      final syncService = container.read(syncServiceProvider);
      await syncService.incrementalSync().timeout(const Duration(seconds: 2));

      expect(adapter.requests, hasLength(2));
      expect(
        adapter.requests.first.extra[offlineBypassExtraKey],
        isTrue,
      );
      expect(await syncRepo.getSyncCursor(SyncService.cursorKey), 42);
    });
  });
}
