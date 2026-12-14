import 'package:teploservice_flutter/providers/boiler_digital_twin_provider.dart';
import 'package:teploservice_flutter/services/chat_read_service.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:teploservice_flutter/screens/accounts_list_screen.dart';
import 'package:teploservice_flutter/screens/settings_screen.dart';
import 'package:teploservice_flutter/screens/map_screen.dart';
import 'package:teploservice_flutter/providers/cached_tile_provider.dart';
import 'package:teploservice_flutter/providers/map_providers.dart';
import 'package:teploservice_flutter/screens/incident_chat_screen.dart';
import 'package:teploservice_flutter/screens/incident_detail_screen.dart';
import 'package:teploservice_flutter/screens/incident_list_screen.dart';
import 'package:teploservice_flutter/screens/incident_reports_screen.dart';
import 'package:teploservice_flutter/screens/boiler_digital_twin_screen.dart';
import 'package:teploservice_flutter/screens/digital_twin_pilot_kpi_screen.dart';
import 'package:teploservice_flutter/screens/boiler_houses_comparison_screen.dart';
import 'package:teploservice_flutter/services/boiler_house_service.dart';
import 'package:teploservice_flutter/services/equipment_service.dart';
import 'package:teploservice_flutter/services/heating_network_service.dart';
import 'package:teploservice_flutter/services/incident_service.dart';
import 'package:teploservice_flutter/services/telemetry_service.dart';
import 'package:teploservice_flutter/services/incident_report_service.dart';
import 'package:teploservice_flutter/services/offline_cache_service.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/widgets/boiler_house/digital_twin/twin_shell_sections.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/api_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/models/user_role.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/services/auth_service.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/services/server_reachability_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';
import 'package:teploservice_flutter/widgets/offline_guard.dart';

import 'fake_adapter.dart';

class _EmptyMap extends MapData {
  @override
  MapDataState build() => MapDataState(isLoading: true);

  void finish() => state = MapDataState();
}

class _Permissions extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => PermissionSnapshot(
    isLoaded: true,
    isAdmin: true,
    permissions: {for (final key in PermissionKey.allKeys) key: true},
  );
}

class _Session extends AuthService {
  _Session(Dio dio)
    : super(
        dio,
        SecureStorageService(),
        DeviceIdService(SecureStorageService()),
      );
  final user = APIUserResponse(
    id: 7,
    organizationId: 1,
    username: 'admin',
    email: 'a@example.test',
    role: UserRole.admin,
    createdAt: '2026-01-01T00:00:00Z',
    canEditOffline: true,
  );
  @override
  Future<APIUserResponse> getCurrentUser() async => user;
}

const _plant = 'Котельная Северная';
const _incident = 'Проверка тепловой камеры';
const _message = 'Показания переданы мастеру';
const _created = '2026-01-12T09:17:00Z';
const _latest = {
  'id': 5,
  'boiler_house_id': 8,
  'source': 'sensor',
  'is_online': true,
  'status_headline': 'Стабильное давление',
  'measured_at': _created,
  'supply_temp_c': 73.5,
};
const _node = {
  'id': 17,
  'local_uuid': 'network-17',
  'boiler_house_id': 8,
  'node_type': 'chamber',
  'name': 'Камера Т-17',
  'latitude': 55.14,
  'longitude': 38.01,
};
const _unit = {
  'id': 72,
  'local_uuid': 'equipment-72',
  'boiler_house_id': 8,
  'name': 'Котёл КВ-72',
  'boiler_number': 2,
};

class _Fixture {
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  final server = FakeAdapter();
  late final store = OfflineCacheStore(db, organizationId: 1);
  late final repo = SyncRepository(db);
  late final dio = fakeDio(server)
    ..interceptors.add(OfflineCacheInterceptor(() => store, () => offline));
  late final warm = OfflineCacheService(
    dio: dio,
    store: store,
    repository: repo,
    hasPermission: <String>{
      PermissionKey.incidentRead,
      PermissionKey.incidentCommentRead,
      PermissionKey.heatingNetworkRead,
      PermissionKey.boilerHouseRead,
      PermissionKey.equipmentRead,
    }.contains,
    refreshProfile: () async {},
    warmBoilerHouses: () async {
      await BoilerHouseService(dio, repo).getAllBoilerHouses();
    },
    warmIncidents: () async {
      await IncidentService(
        dio,
        repo,
        DeviceIdService(SecureStorageService()),
      ).getAllIncidents();
    },
    warmNetwork: () async {
      await HeatingNetworkService(dio, repo).fetchFullNetwork();
    },
    warmEquipment: (id) async {
      await EquipmentService(
        dio,
        repo,
      ).getBoilerHouseSummary(id, allowOfflineFallback: false);
    },
  );
  final sections = <String, List<Map<String, dynamic>>>{
    'incident_comments': [
      {
        'id': 12,
        'incident_id': 9,
        'text': 'Получена заявка',
        'created_at': '2026-01-12T08:11:00Z',
        'user_id': 4,
      },
      {
        'id': 15,
        'incident_id': 9,
        'text': _message,
        'created_at': _created,
        'user_id': 4,
      },
    ],
    'incident_attachments': [],
    'telemetry_latest': [_latest],
    'telemetry_events': [],
    'boiler_equipment': [_unit],
    'equipment_components': [
      {
        'id': 28,
        'boiler_house_id': 8,
        'equipment_unit_id': 72,
        'local_uuid': 'component-28',
        'slot_name': 'Насос № 3',
      },
    ],
    'equipment_documents': [
      {
        'id': 54,
        'boiler_house_id': 8,
        'equipment_unit_id': 72,
        'local_uuid': 'scheme-54',
        'title': 'Паспорт',
        'url': '/uploads/p.pdf',
      },
    ],
    'equipment_change_logs': [
      {
        'id': 33,
        'boiler_house_id': 8,
        'equipment_unit_id': 72,
        'local_uuid': 'history-33',
        'performed_at': _created,
        'notes': 'Замена насоса',
      },
    ],
    'maintenance_tasks': [],
    'network_nodes': [_node],
    'pipe_segments': [],
  };
  bool offline = false;
  Future<void> prepare() async {
    await store.ensureOwner(7);
    server.on(
      'GET',
      '/api/v1/sync/status',
      (_) => FakeReply(200, {
        'sections': {
          for (final e in sections.entries)
            e.key: {'count': e.value.length, 'watermark': 'v1'},
        },
      }),
    );
    server.on('GET', '/api/v1/sync/bootstrap', (r) {
      final s = r.queryParameters['section'];
      final cursor = r.queryParameters['cursor'];
      final rows = sections[s]!.where((e) => e['id'] > cursor).toList();
      return FakeReply(200, {
        'section': s,
        'items': rows.take(1).toList(),
        'has_more': rows.length > 1,
        'next_cursor': rows.length > 1 ? rows.first['id'] : null,
      });
    });
    const replies = <String, Object>{
      '/chat/unread-counts': [
        {
          'incident_id': 9,
          'unread_count': 2,
          'total_comments': 2,
          'max_comment_id': 15,
          'last_read_comment_id': 0,
        },
      ],
      '/boiler-houses/': [
        {
          'id': 8,
          'address': _plant,
          'latitude': 55.12,
          'longitude': 38.02,
          'created_at': _created,
        },
      ],
      '/incidents/': [
        {
          'id': 9,
          'boiler_house_id': 8,
          'title': _incident,
          'description': 'Осмотр трубопровода',
          'status': 'in_progress',
          'created_at': _created,
        },
      ],
      '/equipment/boiler-houses/8/summary': {
        'boiler_house_id': 8,
        'units': [_unit],
      },
      '/heating-network/analytics/emergency-segments': {'items': []},
      '/heating-network/temporary-repairs': {'items': []},
      '/heating-network/analytics/summary-1tep': {},
      '/heating-network/analytics/loads': {},
      '/heating-network/full': {
        'nodes': [_node],
        'segments': [],
      },
      '/telemetry/overview': [_latest],
      '/telemetry/comparison': [
        {..._latest, 'address': _plant},
      ],
      '/telemetry/efficiency/summary': [],
      '/telemetry/scenarios': {'scenarios': []},
      '/telemetry/pilot-kpi': {
        'period': '30d',
        'boiler_houses': [
          {'boiler_house_id': 8, 'address': _plant},
        ],
      },
      '/boiler-houses/8/digital-twin': {
        'boiler_house_id': 8,
        'boiler_house_address': _plant,
        'latest': _latest,
        'config': {'boiler_house_id': 8},
      },
      '/boiler-houses/8/maintenance/overview': {'boiler_house_id': 8},
      '/boiler-houses/8/appeals': {'boiler_house_id': 8, 'items': []},
      '/boiler-houses/8/telemetry/efficiency': {
        'period': '7d',
        'boiler_house_id': 8,
      },
      '/boiler-houses/8/telemetry/trends': {
        'points': [_latest],
      },
      '/boiler-houses/8/telemetry/commissioning': {'boiler_house_id': 8},
      '/boiler-houses/8/telemetry/data-quality': {'boiler_house_id': 8},
      '/incidents/telemetry-verifications/summary': [],
    };
    for (final e in replies.entries) {
      server.on('GET', '/api/v1${e.key}', (_) => FakeReply(200, e.value));
    }
    await warm.warmCache();
    expect(warm.progress.value.lastError, isNull);
    offline = true;
    server.calls.clear();
  }

  Future<void> close() async {
    warm.dispose();
    dio.close(force: true);
    await db.close();
  }
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    await TenantService.setOrganization(1, isSuperadmin: true);
  });
  tearDown(TenantService.clear);
  test(
    'Первый запуск карты, смен, оборудования, телеметрии и истории чата после отключения',
    () async {
      final f = _Fixture();
      addTearDown(f.close);
      await f.prepare();
      final api = TelemetryService(f.dio, f.db);
      expect((await api.getCachedLatest(8))?.supplyTempC, 73.5);
      expect((await api.fetchDigitalTwin(8)).latest?.isOnline, false);
      expect((await api.fetchOverview()).single.isOnline, false);
      expect((await api.fetchComparison()).single.isOnline, false);
      expect((await api.fetchTrends(8)).length, 1);
      await api.fetchEfficiencyReport(8);
      await api.fetchEfficiencySummary();
      await api.fetchMaintenanceOverview(8);
      await api.fetchCommissioning(8);
      await api.fetchDataQuality(8);
      await api.fetchPilotKpi();
      await api.fetchBoilerHouseAppeals(8);
      final net = HeatingNetworkService(f.dio, f.repo);
      await net.getEmergencySegmentsAnalytics();
      await net.getEmergencySegmentsAnalytics(years: 5);
      await net.listTemporaryRepairs();
      await net.getSummary1Tep();
      await net.getNetworkHeatLoads();
      final eq = EquipmentService(f.dio, f.repo);
      final unit = await eq.getUnitDetail(72);
      expect(unit.unit.name, 'Котёл КВ-72');
      expect(unit.components.single.slotName, 'Насос № 3');
      expect(unit.documents.single.title, 'Паспорт');
      expect(unit.changeLogs.single.notes, 'Замена насоса');
      expect(
        f.server.requests.any((r) => r.path.startsWith('/equipment/')),
        isFalse,
      );
      expect(
        (await f.repo.watchActiveNetworkNodes().first).single.name,
        'Камера Т-17',
      );
      expect(
        (await f.repo.watchComments(9).first).map((c) => c.text),
        containsAll(['Получена заявка', _message]),
      );
      expect(await f.repo.getChatSyncedAt(9), isNotNull);
      final reports = IncidentReportService(f.dio);
      expect(await reports.getShifts(), isNotEmpty);
      expect(
        (await reports.periodSummary(
          from: DateTime(2026, 1, 10),
          to: DateTime(2026, 1, 14),
        )).total,
        1,
      );
      final reads = ChatReadService(
        f.dio,
        store: f.store,
        offline: () => f.offline,
        latestSeen: f.repo.getMaxCommentId,
      );
      expect((await reads.getUnreadCounts()).single.unreadCount, 2);
      await reads.markAsRead(9);
      expect(await reads.getUnreadCounts(), isEmpty);
      expect(f.server.calls, isEmpty);
      f.offline = false;
      f.server.on(
        'POST',
        '/api/v1/incidents/9/chat/read-through/15',
        (_) => const FakeReply(200, {'last_read_comment_id': 15}),
      );
      await reads.getUnreadCounts();
      expect(
        f.server.calls.first,
        'POST /api/v1/incidents/9/chat/read-through/15',
      );
      expect(
        await f.store.getRecords(OfflineCollections.chatReadPending),
        isEmpty,
      );
      f.sections.remove('incident_comments');
      await f.warm.warmCache(force: true);
      expect(await f.repo.watchComments(9).first, isEmpty);
      expect(await f.repo.getChatSyncedAt(9), isNull);
    },
  );
  testWidgets(
    'Открытый двойник при обрыве связи сохраняет замер и снимает отметку LIVE',
    (tester) async {
      final f = _Fixture();
      addTearDown(f.close);
      await tester.runAsync(f.prepare);
      f.offline = false;
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(f.db),
          dioProvider.overrideWithValue(f.dio),
          offlineCacheStoreProvider.overrideWithValue(f.store),
          isOfflineProvider.overrideWith((ref) => f.offline),
        ],
      );
      final twin = boilerDigitalTwinProvider(8);
      container.listen(twin, (_, _) {});
      for (final ms in [0, 100, 500]) {
        await tester.pump(Duration(milliseconds: ms));
      }
      expect(container.read(twin).twin?.latest?.isOnline, isTrue);
      f.server.calls.clear();
      f.offline = true;
      container.invalidate(isOfflineProvider);
      await tester.pump();
      await tester.pump(const Duration(seconds: 6));
      expect(container.read(twin).twin?.latest?.isOnline, isFalse);
      expect(container.read(twin).twin?.latest?.supplyTempC, 73.5);
      expect(f.server.calls, isEmpty);
      f.offline = false;
      container.invalidate(isOfflineProvider);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(container.read(twin).twin?.latest?.isOnline, isTrue);
      container.dispose();
      await tester.pump(const Duration(seconds: 5));
    },
  );

  for (final (screen, needle) in <(Widget, String?)>[
    (const MapScreen(), null),
    (const MapScreen(), 'Нарисовать 3D-котельную на карте'),
    (const _MapProbe(), 'Камера Т-17'),
    (const IncidentListScreen(), _incident),
    (const IncidentDetailScreen(incidentId: 9), 'Котёл КВ-72'),
    (const IncidentChatScreen(incidentId: 9), _message),
    (const IncidentReportsScreen(), 'Текущее дежурство'),
    (const BoilerHousesComparisonScreen(), _plant),
    (const DigitalTwinPilotKpiScreen(), null),
    for (final section in TwinSection.values)
      (
        BoilerDigitalTwinScreen(boilerHouseId: 8, initialSection: section),
        _plant,
      ),
  ]) {
    final section = screen is BoilerDigitalTwinScreen
        ? screen.initialSection.name
        : screen is MapScreen && needle != null
        ? 'без объектов'
        : '';
    testWidgets('Первое открытие без сети ${screen.runtimeType} $section', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1440, 1080);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final f = _Fixture();
      addTearDown(f.close);
      await tester.runAsync(f.prepare);
      final db = f.db, dio = f.dio, store = f.store;
      final auth = _Session(dio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            if (screen is MapScreen && needle != null)
              mapDataProvider.overrideWith(_EmptyMap.new),
            currentUserProvider.overrideWith((_) async => auth.user),
            authServiceProvider.overrideWithValue(auth),
            databaseProvider.overrideWithValue(db),
            dioProvider.overrideWithValue(dio),
            offlineCacheStoreProvider.overrideWithValue(store),
            connectivityProvider.overrideWithValue(
              const AsyncData([ConnectivityResult.none]),
            ),
            isOfflineProvider.overrideWithValue(true),
            permissionStateProvider.overrideWith(_Permissions.new),
            serverReachabilityProvider.overrideWith(
              () => ServerReachabilityNotifier(() async => false),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            supportedLocales: const [Locale('ru')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: OfflineGuard(child: screen),
          ),
        ),
      );
      // Прокручиваем задержки поиска, загрузки и показа баннера. У ряда
      // экранов постоянно активна анимация, поэтому не используем settle.
      for (final ms in [0, 100, 500, 3000, 100]) {
        await tester.pump(Duration(milliseconds: ms));
      }
      if (screen is MapScreen && needle != null) {
        // В конце загрузки пропадает индикатор и появляется кнопка создания
        // первой котельной. Контроллер панели должен остаться на месте.
        final element = tester.element(find.byType(MapScreen));
        final scope = ProviderScope.containerOf(element, listen: false);
        final before = tester.state(find.byType(DraggableScrollableSheet));
        (scope.read(mapDataProvider.notifier) as _EmptyMap).finish();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(
          tester.state(find.byType(DraggableScrollableSheet)),
          same(before),
        );
      }
      final texts = tester
          .widgetList<Text>(find.byType(Text))
          .map((w) => w.data ?? w.textSpan?.toPlainText() ?? '')
          .join(' ');
      expect(tester.takeException(), isNull);
      if (screen is MapScreen) {
        final layer = tester.widget<TileLayer>(find.byType(TileLayer));
        expect(layer.tileProvider, isA<OfflineTileProvider>());
        final map = tester.widget<FlutterMap>(find.byType(FlutterMap));
        if (needle == null) {
          expect(
            map.mapController!.camera.center.latitude,
            closeTo(55.12, 0.035),
          );
        }
        // Проверяем сам путь из карты. При прямом запуске экрана можно
        // пропустить блокировку пункта меню в автономном режиме.
        Future<void> open(Finder finder) async {
          expect(finder, findsWidgets);
          await tester.ensureVisible(finder.first);
          await tester.pump(const Duration(milliseconds: 400));
          await tester.tap(finder.first);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 650));
          await tester.pump(const Duration(milliseconds: 400));
          expect(f.server.calls, isEmpty);
        }

        await open(find.byKey(const ValueKey('map_floating_menu_button')));
        await open(find.text('Настройки'));
        expect(find.byType(SettingsScreen), findsOneWidget);
        await open(find.text('Абоненты и льготы'));
        await open(find.textContaining('Просмотр, поиск, создание'));
        expect(find.byType(AccountsListScreen), findsOneWidget);
      }
      expect(
        texts,
        isNot(
          matches(
            RegExp(
              r'Не удалось|Ошибка |DioException|[Ee]xception:|недоступн.+сети|не загружены|нет соединения',
              caseSensitive: false,
            ),
          ),
        ),
      );
      if (needle != null) expect(texts, contains(needle));
      expect(f.server.calls, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
    });
  }
}

class _MapProbe extends ConsumerWidget {
  const _MapProbe();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(mapDataProvider);
    if (state.isLoading) return const Text('Загрузка');
    return Text(
      [
        for (final boiler in state.boilerHouses) boiler.address,
        for (final node in state.networkNodes) node.name,
        for (final row in state.incidents) row.title,
      ].join(' / '),
    );
  }
}
