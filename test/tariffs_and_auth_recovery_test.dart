import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/screens/tariffs_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/utils/error_message_mapper.dart';

class _MemStorage extends SecureStorageService {
  String? access;
  String? refresh;
  String? device = 'dev-win-test';

  @override
  Future<String?> getAccessToken() async => access;
  @override
  Future<void> saveAccessToken(String token) async => access = token;
  @override
  Future<void> deleteAccessToken() async => access = null;
  @override
  Future<String?> getRefreshToken() async => refresh;
  @override
  Future<void> saveRefreshToken(String token) async => refresh = token;
  @override
  Future<void> deleteRefreshToken() async => refresh = null;
  @override
  Future<void> clearAuthData() async {
    access = null;
    refresh = null;
  }

  @override
  Future<String?> getDeviceId() async => device;
  @override
  Future<void> saveDeviceId(String id) async => device = id;
}

class _FixedDeviceService extends DeviceIdService {
  _FixedDeviceService(super.storage);
  @override
  Future<String> getDeviceId() async => 'dev-win-test';
}

class _FnAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;
  _FnAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      handler(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(int status, Object body) => ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );

String _jwt({required int expOffsetSec}) {
  final exp =
      (DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000) + expOffsetSec;
  final h = base64Url.encode(utf8.encode('{"alg":"HS256","typ":"JWT"}'));
  final p = base64Url.encode(utf8.encode('{"sub":"10","exp":$exp}'));
  return '$h.$p.sig';
}

void main() {
  group('Windows SecureStorage FIFO serialization & Auth recovery', () {
    test('SecureStorageService.synchronized строго сериализует параллельные операции без наложения', () async {
      var active = 0;
      var maxConcurrent = 0;
      final order = <int>[];

      await Future.wait(List.generate(12, (i) {
        return SecureStorageService.synchronized(() async {
          active++;
          if (active > maxConcurrent) maxConcurrent = active;
          await Future<void>.delayed(const Duration(milliseconds: 3));
          order.add(i);
          active--;
        });
      }));

      expect(maxConcurrent, 1);
      expect(order, List.generate(12, (i) => i));
    });

    test('AuthInterceptor тихо восстанавливает пропавший access_token по refresh_token до GET /tariffs/', () async {
      final storage = _MemStorage()
        ..access = null
        ..refresh = 'valid-refresh-token';
      final bus = RealtimeEventBus();
      final events = <AppEvent>[];
      final sub = bus.appEvents.listen(events.add);
      addTearDown(() async {
        await sub.cancel();
        bus.dispose();
      });

      final freshToken = _jwt(expOffsetSec: 900);
      final refreshDio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = _FnAdapter((opts) async {
          expect(opts.path, '/auth/refresh');
          return _json(200, {
            'access_token': freshToken,
            'refresh_token': 'rotated-refresh-token',
          });
        });

      String? seenAuthHeader;
      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = _FnAdapter((opts) async {
          seenAuthHeader = opts.headers['Authorization']?.toString();
          if (seenAuthHeader == 'Bearer $freshToken') {
            return _json(200, [
              {'id': 1, 'service': 'maintenance', 'rate': 25.0, 'is_active': true}
            ]);
          }
          return _json(401, {'detail': 'Not authenticated'});
        });

      dio.interceptors.add(
        AuthInterceptor(
          storage,
          bus,
          _FixedDeviceService(storage),
          refreshCoordinator: TokenRefreshCoordinator(
            storage,
            refreshDio: refreshDio,
          ),
        ),
      );

      final resp = await dio.get('/tariffs/', queryParameters: {'active_only': true});
      expect(resp.statusCode, 200);
      expect(seenAuthHeader, 'Bearer $freshToken');
      expect(storage.access, freshToken);
      expect(events, isNot(contains(AppEvent.logout)));
    });

    test('403 неактивной сессии завершает вход, обычный отказ обновляет права', () async {
      final storage = _MemStorage()..access = 'active-test';
      final bus = RealtimeEventBus();
      final events = <AppEvent>[];
      final sub = bus.appEvents.listen(events.add);
      addTearDown(() async {
        await sub.cancel();
        bus.dispose();
      });
      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = _FnAdapter(
          (opts) async => _json(403, {
            'detail': opts.path == '/tariffs/' ? 'permission_denied' : 'user_inactive',
          }),
        );
      dio.interceptors.add(AuthInterceptor(storage, bus, _FixedDeviceService(storage)));
      for (final path in ['/auth/login', '/tariffs/', '/auth/me']) {
        await expectLater(dio.get(path), throwsA(isA<DioException>()));
      }
      await Future<void>.delayed(Duration.zero);
      expect(events, [AppEvent.permissionsStale, AppEvent.logout]);
    });

    test('AuthInterceptor при 401 без access_token и refresh_token выводит из зомби-сессии (AppEvent.logout), но НЕ на /auth/login', () async {
      final storage = _MemStorage()
        ..access = null
        ..refresh = null;
      final bus = RealtimeEventBus();
      final events = <AppEvent>[];
      final sub = bus.appEvents.listen(events.add);
      addTearDown(() async {
        await sub.cancel();
        bus.dispose();
      });

      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = _FnAdapter(
          (_) async => _json(401, {'detail': 'Not authenticated'}),
        );

      dio.interceptors.add(
        AuthInterceptor(
          storage,
          bus,
          _FixedDeviceService(storage),
        ),
      );

      // 1) Неверный пароль на /auth/login -> НЕ стреляет AppEvent.logout
      await expectLater(
        dio.post('/auth/login', data: {'username': 'u', 'password': 'bad'}),
        throwsA(isA<DioException>()),
      );
      await Future<void>.delayed(Duration.zero);
      expect(events, isEmpty);

      // 2) Запрос к защищённому /tariffs/ без токенов -> стреляет AppEvent.logout
      await expectLater(
        dio.get('/tariffs/'),
        throwsA(isA<DioException>()),
      );
      await Future<void>.delayed(Duration.zero);
      expect(events, [AppEvent.logout]);
    });

    testWidgets('TariffsScreen скрывает сырой DioException и показывает понятное русское сообщение + не падает при сбое extra-services', (tester) async {
      var failTariffs = true;
      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = _FnAdapter((opts) async {
          if (opts.path == '/tariffs/') {
            if (failTariffs) {
              return _json(401, {'detail': 'Not authenticated'});
            }
            return _json(200, [
              {
                'id': 7,
                'location_name': 'ТО МКД',
                'service': 'maintenance',
                'rate': 18.5,
                'unit': 'per_sqm',
                'is_active': true,
                'effective_from': '2026-01-01',
              }
            ]);
          }
          if (opts.path == '/extra-services/') {
            return _json(500, {'detail': 'extra err'});
          }
          return _json(200, {});
        });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [dioProvider.overrideWithValue(dio)],
          child: const MaterialApp(home: TariffsScreen()),
        ),
      );
      await tester.pumpAndSettle();

      // Никакого сырого английского DioException на экране!
      expect(find.textContaining('DioException'), findsNothing);
      expect(find.textContaining('validateStatus'), findsNothing);
      expect(find.text(ErrorMessageMapper.authOrForbidden), findsOneWidget);

      // После восстановления сессии кнопка «Повторить» загружает тарифы, даже если /extra-services/ вернул 500
      failTariffs = false;
      await tester.tap(find.text('Повторить'));
      await tester.pumpAndSettle();

      expect(find.text('ТО МКД'), findsOneWidget);
    });
  });
}
