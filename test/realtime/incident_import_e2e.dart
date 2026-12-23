// Launched by tests/test_flutter_incident_realtime.py on an isolated database.
import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/incident_providers.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/data_sync_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/services/realtime_transport.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/utils/constants.dart';

class _LoopbackBinding extends LiveTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

class _Reader extends DeviceIdService {
  _Reader(super.storage);

  @override
  Future<String> getDeviceId() async => 'reader';

  @override
  Future<DeviceInfoData> getDeviceInfo() async => const DeviceInfoData(
    deviceType: 'Desktop',
    deviceOs: 'Flutter',
    deviceModel: 'Test',
    deviceModelId: 'reader',
  );
}

class _Rights extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.incidentRead: true,
      PermissionKey.savedLocationRead: true,
      PermissionKey.boilerHouseRead: true,
      PermissionKey.accountRead: true,
    },
  );
}

void main() {
  final binding = _LoopbackBinding();
  testWidgets('Импорт ГИС не задерживает следующий инцидент загрузкой архива ПД', (tester) async {
    final env = Platform.environment;
    final port = int.parse(env['TEPLO_TEST_PORT']!);
    final boiler = int.parse(env['TEPLO_TEST_BOILER']!);
    AppConstants.baseUrl = 'http://127.0.0.1:$port/api/v1';
    AppConstants.wsBaseUrl = 'ws://127.0.0.1:$port/api/v1/sync/ws';
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({AppConstants.accessTokenKey: env['TEPLO_TEST_READER']!});
    await TenantService.setOrganization(int.parse(env['TEPLO_TEST_ORG']!));
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
      (_) async => null,
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/geolocator'),
      (_) async => 0,
    );
    Dio client(String device) => Dio(
      BaseOptions(
        baseUrl: AppConstants.baseUrl,
        headers: {'Authorization': 'Bearer ${env['TEPLO_TEST_${device.toUpperCase()}']!}'},
        queryParameters: {'device_id': device},
      ),
    );
    final reader = client('reader');
    final writer = client('writer');
    final storage = SecureStorageService();
    final device = _Reader(storage);
    final transport = RealtimeTransport(() => TenantService.currentOrganizationId);
    final service = RealtimeService(storage, device, transport: transport);
    reader.httpClientAdapter = RealtimeAdapter(reader.httpClientAdapter, transport);
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        dioProvider.overrideWithValue(reader),
        databaseProvider.overrideWithValue(db),
        realtimeTransportProvider.overrideWithValue(transport),
        realtimeServiceProvider.overrideWithValue(service),
        secureStorageServiceProvider.overrideWithValue(storage),
        deviceIdServiceProvider.overrideWithValue(device),
        currentUserIdProvider.overrideWithValue(int.parse(env['TEPLO_TEST_USER']!)),
        permissionStateProvider.overrideWith(_Rights.new),
      ],
    );
    final cache = container.read(offlineCacheStoreProvider);
    final sync = container.read(dataSyncServiceProvider);
    reader.interceptors.add(OfflineCacheInterceptor(() => cache, () => !service.isConnected));
    final initial = Completer<void>();
    var incidentChanges = 0;
    transport.bind((scopes, {required recovery, required entityIds, required actionHead}) async {
      await sync.applyCommittedScopes(
        scopes,
        recovery: recovery,
        entityIds: entityIds,
        actionHead: actionHead,
      );
      if (scopes.contains('account') && !initial.isCompleted) {
        initial.complete();
      }
      if (scopes.contains('incident')) incidentChanges++;
    });

    try {
      await sync.start();
      for (final section in ['accounts', 'account_phones']) {
        await cache.saveRevision(section, {'count': 0, 'watermark': 'old'});
      }
      await service.connect();
      await initial.future.timeout(const Duration(seconds: 10));
      final account = env['TEPLO_TEST_ACCOUNT']!;
      expect(await cache.getRecord('account', account), isNotNull);
      // A device that has opened the payments tab retains a partial cache.
      final doc = env['TEPLO_TEST_DOC']!;
      await reader.get('/payment-documents/', queryParameters: {'account_id': account});
      expect(await cache.getRecord('payment_document', doc), isNotNull);
      final downloads = <String>[];
      reader.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final query = options.uri.queryParameters;
            if ((OfflineCacheInterceptor.normalizePath(options) == '/payment-documents' &&
                    query['account_id'] != account) ||
                query['section'] == 'payment_documents') {
              downloads.add(options.path);
            }
            handler.next(options);
          },
        ),
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: Consumer(
            builder: (_, ref, _) {
              final rows = ref.watch(allIncidentsProvider).asData?.value;
              return Text(rows?.map((row) => row.title).join('\n') ?? '', textDirection: TextDirection.ltr);
            },
          ),
        ),
      );
      Future<void> waitFor(int count, String expectedTitle) async {
        final timer = Stopwatch()..start();
        while (find.textContaining(expectedTitle).evaluate().isEmpty || incidentChanges < count) {
          expect(downloads, isEmpty);
          if (timer.elapsed > const Duration(seconds: 5)) {
            fail('Вторая сессия не показала «$expectedTitle» за 5 секунд');
          }
          await tester.pump(const Duration(milliseconds: 20));
        }
      }

      final imported = await writer.post(
        '/gis/import/appeals',
        queryParameters: {'boiler_house_id': boiler},
        data: FormData.fromMap({'file': await MultipartFile.fromFile(env['TEPLO_TEST_FILE']!)}),
      );
      expect(imported.data['created'], 1);
      expect(imported.data['accounts_enriched'], 1);
      await waitFor(1, 'Проверка отопления');
      expect((await cache.getRecord('account', account))?['email'], 'qa@example.org');
      final created = await writer.post(
        '/incidents/',
        data: {'boiler_house_id': boiler, 'title': 'Следующий инцидент'},
      );
      final id = created.data['id'];
      for (final title in ['Первая правка', 'Вторая правка']) {
        await writer.put('/incidents/$id', data: {'title': title});
      }
      await waitFor(2, 'Вторая правка');
      final rows = container.read(allIncidentsProvider).requireValue;
      expect(rows, hasLength(2));
      expect(rows.singleWhere((row) => row.id == id).title, 'Вторая правка');
      // The reader must recover edits made while its socket is gone, without
      // a user refreshing the journal or opening another screen.
      service.disconnect();
      expect(service.isConnected, isFalse);
      await writer.put('/incidents/$id', data: {'title': 'Во время разрыва'});
      final beforeReconnect = incidentChanges;
      await service.nudgedReconnect(reason: 'short_mobile_resume');
      await waitFor(beforeReconnect + 1, 'Во время разрыва');
      await service.nudgedReconnect(reason: 'short_mobile_resume');
      expect(service.isConnected, isTrue);
      expect(container.read(allIncidentsProvider).requireValue, hasLength(2));
      expect(downloads, isEmpty);
      expect(await cache.getRecord('payment_document', doc), isNotNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      service.dispose();
      container.dispose();
      reader.close();
      writer.close();
      await db.close();
    }
  });
}
