import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/providers/auth_providers.dart';
import 'package:teploservice_flutter/providers/map_providers.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/screens/permission_editor_screen.dart';
import 'package:teploservice_flutter/services/background_process_gate.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/services/retry_interceptor.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/services/server_manager.dart';
import 'package:teploservice_flutter/services/sync_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';

import 'offline/fake_adapter.dart';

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
  TestWidgetsFlutterBinding.ensureInitialized();

  group('FLUT-03: сброс сессии', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await TenantService.setOrganization(7);
    });
    tearDown(TenantService.clear);

    test('отказ в обновлении при старте сбрасывает организацию и фильтры карты', () async {
      final storage = _InMemorySecureStorage(
        accessToken: _makeJwt(sub: 'test', expUnix: 1),
        refreshToken: 'expired',
      );
      final adapter = FakeAdapter()
        ..on('POST', '/api/v1/auth/refresh', (_) => const FakeReply(401, {}));
      final dio = fakeDio(adapter);
      final container = ProviderContainer(overrides: [
        secureStorageServiceProvider.overrideWithValue(storage),
        dioProvider.overrideWithValue(dio),
        tokenRefreshCoordinatorProvider.overrideWithValue(
          TokenRefreshCoordinator(storage, refreshDio: dio),
        ),
      ]);
      addTearDown(container.dispose);
      container.read(mapSearchQueryProvider.notifier).update('дом');
      expect(container.read(currentOrganizationProvider), 7);
      final loggedOut = Completer<void>();
      container.listen(authProvider, (_, next) {
        if (next.status == AuthStatus.unauthenticated && !loggedOut.isCompleted) {
          loggedOut.complete();
        }
      });
      await loggedOut.future.timeout(const Duration(seconds: 5));
      expect(storage.cleared, isTrue);
      expect(container.read(currentOrganizationProvider), isNull);
      expect(container.read(mapSearchQueryProvider), isEmpty);
      expect(container.read(backgroundProcessGateProvider).mode, BackgroundProcessMode.login);
    });

    test('запоздалый снимок не восстанавливается после изменения адреса сервера', () async {
      final storage = _InMemorySecureStorage();
      final requestStarted = Completer<void>();
      final release = Completer<void>();
      final adapter = _SequenceAdapter([
        (_, _) async {
          requestStarted.complete();
          await release.future;
          return _jsonReply(200, {'permissions': {'account.read': true}});
        },
      ]);
      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = adapter;
      final container = ProviderContainer(overrides: [
        secureStorageServiceProvider.overrideWithValue(storage),
        dioProvider.overrideWithValue(dio),
      ]);
      addTearDown(container.dispose);
      container.listen(authProvider, (_, _) {});
      await container.pump();
      final auth = container.read(authProvider.notifier);
      final manager = ServerManagerNotifier(
        read: (_) async => null,
        write: (_, _) async {},
        onServerSwitch: auth.resetForServerSwitch,
      );
      addTearDown(manager.dispose);
      await manager.init();
      final id = manager.state.activeServer!.id;
      final loading = container.read(permissionStateProvider.notifier).loadFromServer();
      await requestStarted.future.timeout(const Duration(seconds: 2));
      await manager.updateServer(id, name: 'Новое имя');
      expect(storage.cleared, isFalse);
      await manager.updateServer(id, url: 'https://other.local');
      expect(storage.cleared, isTrue);
      expect(container.read(currentOrganizationProvider), isNull);
      release.complete();
      await loading;
      expect(container.read(permissionStateProvider).isLoaded, isFalse);
      expect(await container.read(permissionServiceProvider).loadCachedPermissions(), isNull);
    });
  });

  testWidgets('FLUT-07: после сброса пресета можно повторно редактировать права', (tester) async {
    var canRead = false;
    final adapter = FakeAdapter()
      ..on('GET', '/api/v1/permissions/registry', (_) => const FakeReply(200, {
        'items': [
          {'key': 'account.read', 'category': 'account', 'description': 'Просмотр счетов'},
        ],
      }))
      ..on('GET', '/api/v1/permissions/7', (_) => FakeReply(200, {
        'role': 'OPERATOR',
        'permissions': {'account.read': canRead},
      }))
      ..on('GET', '/api/v1/permissions/presets', (_) => const FakeReply(200, [
        {'role_key': 'OPERATOR', 'permissions': {'account.read': true}},
      ]))
      ..on('POST', '/api/v1/permissions/7/reset', (_) {
        canRead = true;
        return const FakeReply(200, {});
      });
    await tester.pumpWidget(ProviderScope(
      overrides: [
        dioProvider.overrideWithValue(fakeDio(adapter)),
        currentUserIdProvider.overrideWithValue(1),
      ],
      child: const MaterialApp(home: PermissionEditorScreen(userId: 7, userName: 'Тест')),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сбросить'));
    await tester.pumpAndSettle();
    expect(find.text('Сбросить права доступа?'), findsOneWidget);
    expect(find.text('• Лицевые счета — Просмотр'), findsOneWidget);
    expect(adapter.calls, isNot(contains('POST /api/v1/permissions/7/reset')));
    await tester.tap(find.text('Сбросить права'));
    await tester.pumpAndSettle();
    expect(adapter.calls, contains('POST /api/v1/permissions/7/reset'));
    final reset = find.widgetWithText(OutlinedButton, 'Сбросить');
    expect(tester.widget<OutlinedButton>(reset).onPressed, isNotNull);
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isTrue);
    await tester.tap(find.text('Просмотр'));
    await tester.pumpAndSettle();
    expect(find.text('Сохранить'), findsOneWidget);
  });

  group('FLUT-01: TokenRefreshCoordinator single-flight & JTI rotation safety', () {
    test('одновременные вызовы ждут единый refresh и запись в офлайн-хранилище', () async {
      final storage = _InMemorySecureStorage(
        accessToken: 'old-access',
        refreshToken: 'old-refresh',
      );
      final adapter = _SequenceAdapter([
        (_, _) async => _jsonReply(200, {
              'access_token': 'new-access',
              'refresh_token': 'new-refresh',
            }),
      ]);
      final vaultStarted = Completer<void>();
      final vaultGate = Completer<void>();
      var writes = 0;
      const url = 'http://test.local/api/v1';
      final coordinator = TokenRefreshCoordinator(
        storage,
        refreshDio: Dio(BaseOptions(baseUrl: url))..httpClientAdapter = adapter,
        onTokensRefreshed: (_, _) async {
          writes++;
          if (!vaultStarted.isCompleted) vaultStarted.complete();
          await vaultGate.future;
        },
      );

      var finished = 0;
      void markFinished() => finished++;

      final refreshes = Future.wait([
        for (var i = 0; i < 3; i++)
          coordinator
              .refreshToken(baseUrl: url, failedAccessToken: 'old-access')
              .whenComplete(markFinished),
      ]);
      await vaultStarted.future.timeout(const Duration(seconds: 2));
      // Дать всем уже готовым продолжениям выполниться, пока запись заблокирована.
      await Future<void>.delayed(Duration.zero);
      final finishedBeforeVault = finished;
      vaultGate.complete();
      expect(await refreshes, everyElement(TokenRefreshResult.success));
      expect(adapter.requests, hasLength(1));
      expect(writes, 1);
      expect(finishedBeforeVault, 0);
      expect(finished, 3);
    });

    test('некорректный ответ refresh не меняет сохранённую пару и не блокирует повтор', () async {
      final storage = _InMemorySecureStorage(
        accessToken: 'old-access',
        refreshToken: 'old-refresh',
      );
      final adapter = _SequenceAdapter([
        (_, _) async => _jsonReply(200, {'refresh_token': 'partial'}),
        (_, _) async => _jsonReply(200, {
              'access_token': 'new-access',
              'refresh_token': 'new-refresh',
            }),
      ]);
      const url = 'http://test.local/api/v1';
      final coordinator = TokenRefreshCoordinator(
        storage,
        refreshDio: Dio(BaseOptions(baseUrl: url))..httpClientAdapter = adapter,
      );
      expect(await coordinator.refreshToken(baseUrl: url), TokenRefreshResult.networkError);
      expect(adapter.requests, hasLength(1));
      expect(storage.accessToken, 'old-access');
      expect(storage.refreshToken, 'old-refresh');
      expect(await coordinator.refreshToken(baseUrl: url), TokenRefreshResult.success);
      expect(adapter.requests, hasLength(2));
      expect(storage.accessToken, 'new-access');
      expect(storage.refreshToken, 'new-refresh');
    });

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
      for (final id in [1, 2]) {
        await repo.enqueue(
          organizationId: 1,
          userId: 7,
          operationType: OutboxOperationType.cashierPayAuto,
          title: 'Оплата 500 ₽',
          endpoint: '/payment-documents/$id/pay-auto',
          payload: {'total_amount': 500.0},
        );
      }

      final requestStarted = Completer<void>();
      final gate = Completer<void>();
      final adapter = _SequenceAdapter([
        (_, _) async {
          if (!requestStarted.isCompleted) requestStarted.complete();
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
      await requestStarted.future.timeout(const Duration(seconds: 2));
      await svc.syncNow(); // Запрошенный повтор тоже должен отмениться.

      // Уничтожаем сервис во время активного сетевого запроса (смена тенанта/выход)
      svc.dispose();
      await doneCompleter.future.timeout(const Duration(seconds: 2));

      gate.complete();
      final count = await syncFuture;
      expect(count, 1);
      expect(await svc.syncNow(), 0);
      expect(adapter.requests.single.path, '/payment-documents/1/pay-auto');
      final pending = await repo.getDuePending(organizationId: 1, userId: 7);
      expect(pending.single.endpoint, '/payment-documents/2/pay-auto');
      expect(pending.single.retryCount, 0);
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
