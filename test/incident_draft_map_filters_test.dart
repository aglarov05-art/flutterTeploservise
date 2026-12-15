import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/boiler_house_models.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/incident_providers.dart';
import 'package:teploservice_flutter/providers/map_providers.dart';
import 'package:teploservice_flutter/providers/map_tile_provider.dart';
import 'package:teploservice_flutter/providers/pending_count_provider.dart';
import 'package:teploservice_flutter/providers/user_presence_provider.dart';
import 'package:teploservice_flutter/screens/map_screen.dart';
import 'package:teploservice_flutter/services/chat_read_service.dart';
import 'package:teploservice_flutter/services/incident_schedule_manager.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/sync_worker.dart';
import 'package:teploservice_flutter/models/organization_models.dart';
import 'package:teploservice_flutter/providers/incident_form_controller.dart';
import 'package:teploservice_flutter/screens/incident_form_screen.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';

class _FakeMapData extends MapData {
  final MapDataState _initial;
  _FakeMapData(this._initial);

  @override
  MapDataState build() => _initial;
}

class _NoopUnreadCounts extends UnreadCountsNotifier {
  @override
  Map<int, int> build() => const {};

  @override
  Future<void> fetchAll() async {}
}

class _NoopPermissionNotifier extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot();
}

class _NoopUsersPresence extends UsersNotifier {
  @override
  UsersState build() => UsersState();
}

class _NoopScheduleManager extends Fake implements IncidentScheduleManager {}

Future<ProviderContainer> _openMap(
  WidgetTester t,
  OrganizationFunction mode,
) async {
  t.view.physicalSize = const Size(1280, 900);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final state = MapDataState(
    locations: [
      for (final id in [1, 2])
        SavedLocationResponse(
          id: id,
          name: 'Мира, $id',
          latitude: 42.98,
          longitude: 47.45,
          boilerHouseId: 3,
          createdAt: '2026-01-01',
        ),
    ],
    boilerHouses: [
      BoilerHouseResponse(
        id: 3,
        address: 'Школьная',
        latitude: 42.98,
        longitude: 47.45,
        siteNumber: '1',
        createdAt: '2026-01-01',
      ),
    ],
    incidents: [
      IncidentResponse(
        id: 4,
        status: IncidentStatus.open,
        title: 'Порыв',
        affectedHouseIds: [1],
        boilerHouseId: 3,
      ),
    ],
    boilerHouseIdsWithIncidents: {3},
    locationIdsWithIncidents: {1},
  );
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        currentOrganizationFunctionProvider.overrideWithBuild((_, _) => mode),
        isOfflineProvider.overrideWithValue(true),
        mapDataProvider.overrideWith(() => _FakeMapData(state)),
        allIncidentsProvider.overrideWith(
          (ref) => Stream.value(state.incidents),
        ),
        unreadCountsProvider.overrideWith(_NoopUnreadCounts.new),
        permissionStateProvider.overrideWith(_NoopPermissionNotifier.new),
        usersWithPresenceProvider.overrideWith(_NoopUsersPresence.new),
        pendingCountsProvider.overrideWith(
          (ref) => Stream.value(const PendingCounts()),
        ),
        syncActivityProvider.overrideWith(
          (ref) => Stream.value(const SyncActivity(isSyncing: false)),
        ),
        incidentScheduleManagerProvider.overrideWithValue(
          _NoopScheduleManager(),
        ),
        resolvedMapTileSourceProvider.overrideWithValue(
          const MapTileConfig(
            urlTemplate: 'https://example.invalid/{z}/{x}/{y}.png',
          ),
        ),
      ],
      child: const MaterialApp(home: MapScreen()),
    ),
  );
  await t.pumpAndSettle();
  return ProviderScope.containerOf(
    t.element(find.byType(MapScreen)),
    listen: false,
  );
}

Future<(ProviderContainer, IncidentResponse)> _openForm(WidgetTester t) async {
  final incident = IncidentResponse(
    id: 1,
    title: 'Порыв',
    description: 'Исходное',
    status: IncidentStatus.open,
    severity: '1',
    notificationConfig: NotificationConfig(type: AudienceType.broadcast),
  );
  final nav = GlobalKey<NavigatorState>();
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        mapDataProvider.overrideWith(() => _FakeMapData(MapDataState())),
        usersProvider.overrideWithValue(const AsyncData([])),
      ],
      child: MaterialApp(navigatorKey: nav, home: const Scaffold()),
    ),
  );
  nav.currentState!.push(
    MaterialPageRoute<void>(
      builder: (_) => IncidentFormScreen(initialIncident: incident),
    ),
  );
  await t.pumpAndSettle();
  return (
    ProviderScope.containerOf(
      t.element(find.byType(IncidentFormScreen)),
      listen: false,
    ),
    incident,
  );
}

Future<void> _exit(WidgetTester t, {required bool dirty}) async {
  await t.pumpAndSettle();
  await t.binding.handlePopRoute();
  await t.pumpAndSettle();
  expect(
    find.text('Выйти без сохранения?'),
    dirty ? findsOneWidget : findsNothing,
  );
  if (dirty) {
    await t.tap(find.text('Продолжить правку'));
    await t.pumpAndSettle();
  } else {
    expect(find.byType(IncidentFormScreen), findsNothing);
  }
}

Future<void> _tap(WidgetTester t, Finder target) async {
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target);
  await t.pumpAndSettle();
}

void main() {
  testWidgets('Форма — возврат к исходной аудитории снимает предупреждение', (
    t,
  ) async {
    final (container, inc) = await _openForm(t);
    final ctrl = container.read(incidentFormControllerProvider(inc).notifier);
    ctrl.updateNotificationConfig(
      NotificationConfig(type: AudienceType.roleBased),
    );
    await _exit(t, dirty: true);
    ctrl.updateNotificationConfig(
      NotificationConfig(type: AudienceType.broadcast),
    );
    await _exit(t, dirty: false);
  });

  testWidgets(
    'Форма — смена ответственного с сервера сохраняет независимую правку',
    (t) async {
      final (container, inc) = await _openForm(t);
      final provider = incidentFormControllerProvider(inc);
      final ctrl = container.read(provider.notifier);
      ctrl.updateDescription('Правка');
      await t.pump();
      container
          .read(realtimeEventBusProvider)
          .publish(
            RealtimeDomainEvent(
              entityType: 'incident',
              entityId: '1',
              entityIdInt: 1,
              rawAction: 'update',
              action: RealtimeAction.update,
              receivedAt: DateTime.now(),
              entityData: const {'assigned_to': 7},
            ),
          );
      await t.pumpAndSettle();
      expect(container.read(provider).assignedTo, 7);
      await _exit(t, dirty: true);
      ctrl.updateDescription('Исходное');
      await _exit(t, dirty: false);
    },
  );

  testWidgets(
    'РСО — фильтр внутри котельной не сбрасывает общий выбор котельных',
    (t) async {
      final c = await _openMap(t, OrganizationFunction.rso);
      c.read(mapFilterProvider.notifier).toggleOnlyIncidents();
      await t.pumpAndSettle();
      await _tap(t, find.text('Школьная').first);
      await _tap(t, find.text('Все (2)'));
      expect(find.text('Мира, 2'), findsOneWidget);
      expect(c.read(mapFilterProvider).showOnlyIncidents, isTrue);
      await _tap(t, find.text('С инцидентами (1)'));
      expect(find.text('Мира, 2'), findsNothing);
      await t.enterText(find.byType(TextField).first, 'Несуществующая');
      await t.pumpAndSettle();
      await _tap(t, find.text('Показать все дома'));
      expect(find.text('Мира, 2'), findsOneWidget);
      await _tap(t, find.byTooltip('К списку котельных'));
      expect(c.read(mapFilterProvider).showOnlyIncidents, isTrue);
    },
  );

  testWidgets('УК — Все и сброс пустого поиска снимают общий фильтр', (
    t,
  ) async {
    final c = await _openMap(t, OrganizationFunction.uk);
    await _tap(t, find.text('С инцидентами (1)'));
    expect(c.read(mapFilterProvider).showOnlyIncidents, isTrue);
    await _tap(t, find.text('Все (2)'));
    expect(c.read(mapFilterProvider).showOnlyIncidents, isFalse);
    await _tap(t, find.text('С инцидентами (1)'));
    await t.enterText(find.byType(TextField).first, 'Несуществующая');
    await t.pumpAndSettle();
    await _tap(t, find.text('Показать все дома'));
    expect(c.read(mapSearchQueryProvider), isEmpty);
    expect(c.read(mapFilterProvider).showOnlyIncidents, isFalse);
    expect(find.text('Мира, 2'), findsOneWidget);
  });
}
