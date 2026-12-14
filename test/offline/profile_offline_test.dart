import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/database/offline_identity.dart';
import 'package:teploservice_flutter/models/api_models.dart';
import 'package:teploservice_flutter/models/user_role.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/profile_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/services/server_reachability_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/services/user_cache_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'fake_adapter.dart';

class _UnavailableDevice extends DeviceIdService {
  _UnavailableDevice() : super(SecureStorageService());

  @override
  Future<String> getDeviceId() async => throw StateError('Storage unavailable');

  @override
  Future<DeviceInfoData> getDeviceInfo() async =>
      throw UnsupportedError('Device info');
}

APIUserResponse _dispatcher({
  String name = 'Климова Елена',
  bool active = true,
}) => APIUserResponse(
  id: 13,
  username: 'dispatcher13',
  fullName: name,
  organizationId: 5,
  email: 'test@example.invalid',
  role: UserRole.dispatcher,
  createdAt: '2025-01-01',
  isActive: active,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeAdapter adapter;
  late ProviderContainer container;
  late AppDatabase db;
  late ServerReachabilityNotifier reach;
  late Dio dio;
  const path = '/api/v1/users/me';

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    // Тест использует только новую базу в памяти без миграции старых файлов.
    SharedPreferences.setMockInitialValues({'offline_legacy_server': 'other'});
    await TenantService.setOrganization(5);
    await UserCacheService.saveUser(_dispatcher());
    await UserCacheService.preload();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    adapter = FakeAdapter();
    dio = fakeDio(adapter);
    container = ProviderContainer(
      retry: (count, error) => null,
      overrides: [
        databaseProvider.overrideWithValue(db),
        deviceIdServiceProvider.overrideWithValue(_UnavailableDevice()),
        dioProvider.overrideWithValue(dio),
        connectivityProvider.overrideWithValue(
          const AsyncData([ConnectivityResult.wifi]),
        ),
        serverReachabilityProvider.overrideWith(
          () => ServerReachabilityNotifier(() async => false),
        ),
      ],
    );
    await container.read(offlineIdentityProvider.notifier).activate(13);
    reach = container.read(serverReachabilityProvider.notifier);
    reach.handleConnectivityChanged([ConnectivityResult.none]);
    dio.interceptors.add(
      OfflineCacheInterceptor(
        () => container.read(offlineCacheStoreProvider),
        () => container.read(isOfflineProvider),
      ),
    );
  });

  tearDown(() async {
    container.dispose();
    dio.close(force: true);
    await db.close();
    await UserCacheService.clear();
    await TenantService.clear();
  });

  void reconnect() {
    reach.handleConnectivityChanged([ConnectivityResult.wifi]);
    reach.reportSuccess();
  }

  Widget profile() => UncontrolledProviderScope(
    container: container,
    child: const MaterialApp(home: ProfileScreen()),
  );

  testWidgets(
    'Профиль диспетчера без данных устройства обновляется при восстановлении связи',
    (tester) async {
      await tester.pumpWidget(profile());
      await tester.pump();
      expect(find.text('Климова Елена'), findsWidgets);
      expect(find.text('dispatcher13'), findsWidgets);
      expect(find.byIcon(Icons.camera_alt_rounded), findsNothing);
      expect(adapter.calls, isEmpty);

      adapter.on(
        'GET',
        path,
        (_) => FakeReply(
          200,
          _dispatcher(name: 'Климова Елена Ивановна').toJson(),
        ),
      );
      reconnect();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(adapter.calls, ['GET $path']);
      expect(find.text('Климова Елена Ивановна'), findsWidgets);
      expect(find.text('Климова Елена'), findsNothing);
      expect(find.byIcon(Icons.camera_alt_rounded), findsOneWidget);

      // Повторный обрыв и потеря состояния виджета и провайдера.
      reach.handleConnectivityChanged([ConnectivityResult.none]);
      await tester.pumpWidget(const SizedBox.shrink());
      container.invalidate(currentUserProvider);
      await UserCacheService.preload();
      await tester.pumpWidget(profile());
      await tester.pump();
      expect(find.text('Климова Елена Ивановна'), findsWidgets);
      expect(adapter.calls, hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
      // Закрываем периодическую проверку сервера до окончания виртуальных часов.
      container.dispose();
    },
  );

  testWidgets('Смена сотрудника при открытом профиле скрывает прежние данные', (
    tester,
  ) async {
    await tester.pumpWidget(profile());
    await tester.pump();
    expect(find.text('Климова Елена'), findsWidgets);
    await container.read(offlineIdentityProvider.notifier).activate(14);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Климова Елена'), findsNothing);
    expect(find.text('dispatcher13'), findsNothing);
    expect(find.text('На устройстве нет сохранённого профиля'), findsOneWidget);
    expect(adapter.calls, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final status in [401, 403]) {
    test('Отказ $status не заменяется сохранённой копией', () async {
      reconnect();
      adapter.on('GET', path, (_) => FakeReply(status, {}));
      await expectLater(
        container.read(currentUserProvider.future),
        throwsA(
          isA<DioException>().having(
            (e) => e.response?.statusCode,
            'status',
            status,
          ),
        ),
      );
    });
  }

  test(
    'При обрыве между проверкой связи и GET возвращается свой сохранённый профиль',
    () async {
      reconnect();
      adapter.on('GET', path, (_) => const FakeReply.offline());
      final user = await container.read(currentUserProvider.future);
      expect(user.fullName, 'Климова Елена');
      expect(adapter.calls, ['GET $path']);
    },
  );

  test(
    'Совпадения номера сотрудника в другой организации недостаточно',
    () async {
      await TenantService.setOrganization(6);
      await container.read(offlineIdentityProvider.notifier).activate(13);
      await expectLater(
        container.read(currentUserProvider.future),
        throwsA(isA<DioException>()),
      );
      expect(adapter.calls, isEmpty);
    },
  );

  test('Деактивированный сотрудник не получает профиль из кэша', () async {
    await UserCacheService.saveUser(_dispatcher(active: false));
    await expectLater(
      container.read(currentUserProvider.future),
      throwsA(isA<DioException>()),
    );
    expect(adapter.calls, isEmpty);
  });
}
