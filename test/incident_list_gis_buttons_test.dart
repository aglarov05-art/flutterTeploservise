import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/offline_identity.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/organization_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/boiler_digital_twin_provider.dart';
import 'package:teploservice_flutter/providers/incident_providers.dart';
import 'package:teploservice_flutter/screens/incident_list_screen.dart';
import 'package:teploservice_flutter/services/chat_read_service.dart';
import 'package:teploservice_flutter/services/incident_schedule_manager.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';

class _Identity extends OfflineIdentityNotifier {
  void setOrg(int id) => state = (org: id, user: 1, suffix: '_test$id', folder: 'test$id');
}

class _FixedPermissionNotifier extends PermissionStateNotifier {
  final PermissionSnapshot _snapshot;
  _FixedPermissionNotifier(this._snapshot);

  @override
  PermissionSnapshot build() => _snapshot;
}

class _FixedUnreadNotifier extends UnreadCountsNotifier {
  @override
  Map<int, int> build() => const {};

  @override
  Future<void> fetchAll() async {}
}

class _NoopScheduleManager implements IncidentScheduleManager {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

List<dynamic> _overridesFor({
  required bool canImport,
  required bool canExport,
  List<IncidentResponse> incidents = const <IncidentResponse>[],
}) {
  return [
    permissionStateProvider.overrideWith(
      () => _FixedPermissionNotifier(
        PermissionSnapshot(
          isLoaded: true,
          permissions: {
            PermissionKey.dataImport: canImport,
            PermissionKey.dataExport: canExport,
            PermissionKey.incidentCreate: true,
          },
        ),
      ),
    ),
    unreadCountsProvider.overrideWith(_FixedUnreadNotifier.new),
    incidentScheduleManagerProvider.overrideWithValue(_NoopScheduleManager()),
    allIncidentsProvider.overrideWith((_) => Stream.value(incidents)),
    incidentViewModelsProvider.overrideWithValue(const AsyncData([])),
    currentUserProvider.overrideWith((_) => CompleterOrNever.never()),
  ];
}

List<IncidentResponse> _sampleIncidents() => [
      for (var i = 1; i <= 8; i++)
        IncidentResponse(id: i, status: IncidentStatus.open),
      for (var i = 9; i <= 38; i++)
        IncidentResponse(id: i, status: IncidentStatus.resolved),
    ];

class CompleterOrNever {
  static Future<Never> never() => Completer<Never>().future;
}

Future<void> _openJournal(
  WidgetTester tester,
  OrganizationFunction function,
  Stream<List<IncidentResponse>> incidents, {
  int? locationId,
}) async {
  await tester.pumpWidget(ProviderScope(
    overrides: [
      permissionStateProvider.overrideWithBuild(
        (_, _) => const PermissionSnapshot(
          isLoaded: true,
          permissions: {PermissionKey.incidentRead: true},
        ),
      ),
      unreadCountsProvider.overrideWith(_FixedUnreadNotifier.new),
      incidentScheduleManagerProvider.overrideWithValue(_NoopScheduleManager()),
      allIncidentsProvider.overrideWith((_) => incidents),
      currentOrganizationFunctionProvider.overrideWithBuild((_, _) => function),
      incidentVerificationsSummaryProvider.overrideWithBuild((_, _) => const {}),
      currentUserProvider.overrideWith((_) => CompleterOrNever.never()),
      currentUserIdProvider.overrideWithValue(1),
      usersMapProvider.overrideWithValue(const AsyncData({})),
    ],
    child: MaterialApp(home: IncidentListScreen(locationId: locationId)),
  ));
  await tester.pumpAndSettle();
}

void main() {
  test('Тема и поисковый запрос не переносятся в другую организацию', () {
    final identity = _Identity();
    final container = ProviderContainer(overrides: [
      offlineIdentityProvider.overrideWith(() => identity),
    ]);
    addTearDown(container.dispose);
    container.read(offlineIdentityProvider);
    identity.setOrg(1);
    container.read(incidentFilterProvider.notifier)
      ..setGisTopic('Отопление')
      ..updateSearchQuery('подвал');
    expect(container.read(incidentFilterProvider).gisTopic, 'Отопление');
    identity.setOrg(2);
    expect(container.read(incidentFilterProvider).gisTopic, isEmpty);
    expect(container.read(incidentFilterProvider).searchQuery, isEmpty);
  });

  testWidgets('В журнале дома доступны только темы этого дома за всё время', (tester) async {
    await _openJournal(tester, OrganizationFunction.uk, Stream.value([
      IncidentResponse(id: 1, affectedHouseIds: [17], gisTopic: 'Вода и канализация'),
      IncidentResponse(id: 2, affectedHouseIds: [6], gisTopic: 'Теплоснабжение'),
      IncidentResponse(id: 3, affectedHouseIds: [17, 7], gisTopic: 'Приборы учёта',
        status: IncidentStatus.closed),
    ]), locationId: 17);
    expect(find.text('Все 2'), findsOneWidget);
    await tester.tap(find.byTooltip('Фильтры'));
    await tester.pumpAndSettle();
    final menu = tester.widget<DropdownButton<String>>(find.byKey(const Key('incident_topic_filter')));
    expect(menu.items!.map((i) => i.value), ['', 'вода и канализация', 'приборы учета']);
    await tester.tap(find.text('Применить'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('Фильтр тем учитывает только данные журнала и сохраняет общие счётчики',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final events = StreamController<List<IncidentResponse>>();
    addTearDown(events.close);
    final records = [
      IncidentResponse(id: 1, gisTopic: '  Учёт  воды ', status: IncidentStatus.closed),
      IncidentResponse(id: 2, gisTopic: 'УЧЕТ ВОДЫ', status: IncidentStatus.open),
      IncidentResponse(id: 3, status: IncidentStatus.closed),
    ];
    events.add(records);
    await _openJournal(tester, OrganizationFunction.uk, events.stream);
    final container = ProviderScope.containerOf(tester.element(find.byType(IncidentListScreen)));
    final notifier = container.read(incidentFilterProvider.notifier);
    final filter = find.byKey(const Key('incident_topic_filter'));
    await tester.tap(find.byTooltip('Фильтры'));
    await tester.pumpAndSettle();
    expect(filter, findsNothing);
    events.add([...records, IncidentResponse(id: 4, gisTopic: 'Теплоснабжение')]);
    await tester.pumpAndSettle();
    final menu = tester.widget<DropdownButton<String>>(filter);
    expect(menu.items!.map((i) => i.value), ['', 'теплоснабжение', 'учет воды']);
    await tester.tap(filter);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Учёт воды').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Применить'));
    await tester.pumpAndSettle();
    expect(find.text('Тема: Учёт воды'), findsOneWidget);
    expect(find.text('Все 4'), findsOneWidget);
    expect(find.text('Заверш. 2'), findsOneWidget);
    expect(container.read(filteredIncidentsProvider).requireValue.single.id, 2);
    await tester.tap(find.text('Заверш. 2'));
    await tester.pumpAndSettle();
    expect(container.read(filteredIncidentsProvider).requireValue.single.id, 1);
    await tester.tap(find.text('Тема: Учёт воды'));
    await tester.pumpAndSettle();
    expect(container.read(filteredIncidentsProvider).requireValue, hasLength(2));
    notifier.setGisTopic('Учёт воды');
    notifier.setStoppedHotWater(true);
    notifier.setStoppedHotWater(null);
    notifier.setStoppedHeating(true);
    notifier.setStoppedHeating(null);
    expect(container.read(incidentFilterProvider).gisTopic, 'Учёт воды');
    events.add([records.last]);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Фильтры'));
    await tester.pumpAndSettle();
    expect(filter, findsOneWidget);
    await tester.tap(find.text('Сбросить').last);
    await tester.pumpAndSettle();
    expect(filter, findsNothing);
    expect(container.read(incidentFilterProvider).gisTopic, isEmpty);
    await tester.tap(find.text('Применить'));
    await tester.pumpAndSettle();
    expect(container.read(filteredIncidentsProvider).requireValue.single.id, 3);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Поиск читает тему, краткий и исходный текст обращения', (tester) async {
    await _openJournal(tester, OrganizationFunction.rso, Stream.value([
      IncidentResponse(
        id: 8,
        gisAppealGuid: 'test-8',
        title: 'Отопление',
        description: 'Краткое описание',
        gisTopic: 'Проблемы с расчётом',
        gisSummary: 'Ошибочная квитанция',
        gisText: 'В квартире выбыл\nвторой проживающий (временно).',
      ),
      IncidentResponse(id: 9, title: 'Мусор'),
    ]));
    final container = ProviderScope.containerOf(tester.element(find.byType(IncidentListScreen)));
    for (final query in ['РАСЧЕТОМ', 'квитанция', 'выбыл второй', '(временно).']) {
      await tester.enterText(find.byType(TextField), query);
      await tester.pumpAndSettle();
      expect(container.read(filteredIncidentsProvider).requireValue.single.id, 8, reason: query);
    }
    await tester.tap(find.byTooltip('Фильтры'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сбросить').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Применить'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
    expect(container.read(filteredIncidentsProvider).requireValue, hasLength(2));
    expect(tester.takeException(), isNull);
  });

  for (final function in OrganizationFunction.values) {
    testWidgets('В ${function.name} видны все 2961 обращение, включая 1153 только с котельной', (tester) async {
      final incidents = [
        for (var id = 1; id <= 2961; id++)
          IncidentResponse(
            id: id,
            title: 'Обращение №$id',
            boilerHouseId: id <= 167 ? null : 7,
            affectedHouseIds: (id > 84 && id <= 1731) || id > 2884 ? [id] : [],
            gisAppealGuid: 'appeal-$id',
            gisAppealNumber: 'ГИС-$id',
            status: id <= 2824 ? IncidentStatus.resolved : IncidentStatus.closed,
          ),
      ];
      await _openJournal(tester, function, Stream.value(incidents));
      expect(find.text('Все 2961'), findsOneWidget);
      await tester.tap(find.text('Заверш. 2961'));
      await tester.pumpAndSettle();
      final ref = ProviderScope.containerOf(tester.element(find.byType(IncidentListScreen)));
      expect(ref.read(filteredIncidentsProvider).requireValue, hasLength(2961));
      await tester.enterText(find.byType(TextField), 'ГИС-2961');
      await tester.pumpAndSettle();
      expect(ref.read(filteredIncidentsProvider).requireValue.single.id, 2961);
      expect(find.byKey(const ValueKey('incident_card_2961')), findsOneWidget);
      expect(find.text('Заверш. 2961'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Показать все инциденты снимает фильтр Мои и поиск', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(
      overrides: _overridesFor(canImport: true, canExport: true).cast(),
      child: const MaterialApp(home: IncidentListScreen()),
    ));
    await tester.pumpAndSettle();
    final ref = ProviderScope.containerOf(tester.element(find.byType(IncidentListScreen)));
    await tester.tap(find.text('Мои'));
    await tester.enterText(find.byType(TextField), 'несуществующая запись');
    await tester.pumpAndSettle();
    expect(ref.read(incidentFilterProvider).quickFilter, IncidentQuickFilter.assignedToMe);
    await Scrollable.ensureVisible(tester.element(find.text('Показать все инциденты')), alignment: 0.5);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Показать все инциденты'));
    await tester.pumpAndSettle();
    expect(ref.read(incidentFilterProvider).quickFilter, IncidentQuickFilter.all);
    expect(ref.read(incidentFilterProvider).searchQuery, isEmpty);
    expect(find.text('Показать все инциденты'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('desktop (1200x800) shows Загрузить/Выгрузить and opens export dialog', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: _overridesFor(canImport: true, canExport: true).cast(),
        child: const MaterialApp(home: IncidentListScreen()),
      ),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('incidents_gis_import_btn')), findsOneWidget);
    expect(find.byKey(const ValueKey('incidents_gis_export_btn')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('incidents_gis_export_btn')));
    await tester.pumpAndSettle();

    expect(find.text('Ответы на обращения'), findsOneWidget);
    expect(find.text('Выгрузка в шаблон ГИС ЖКХ'), findsOneWidget);
    expect(find.text('Только не выгруженные ранее'), findsOneWidget);
    expect(find.text('Выгрузить файл ГИС ЖКХ'), findsOneWidget);

    await tester.tap(find.byTooltip('Закрыть'));
    await tester.pumpAndSettle();
    expect(find.text('Выгрузка в шаблон ГИС ЖКХ'), findsNothing);
  });

  testWidgets('narrow/mobile (320, 360, 390) and intermediate (900) render clean header with one GIS bar', (tester) async {
    final incidents = _sampleIncidents();
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    for (final size in const [Size(320, 667), Size(360, 800), Size(390, 844), Size(900, 800)]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;

      await tester.pumpWidget(
        ProviderScope(
          overrides: _overridesFor(
            canImport: true,
            canExport: true,
            incidents: incidents,
          ).cast(),
          child: const MaterialApp(home: IncidentListScreen()),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('Активные 8'), findsOneWidget);
      expect(find.text('Мои'), findsOneWidget);
      expect(find.text('Заверш. 30'), findsOneWidget);
      expect(find.text('Все 38'), findsOneWidget);

      final importBtn = find.byKey(const ValueKey('incidents_gis_import_btn'));
      final exportBtn = find.byKey(const ValueKey('incidents_gis_export_btn'));
      expect(importBtn, findsOneWidget);
      expect(exportBtn, findsOneWidget);

      if (size.width < 880) {
        final counterCenter = tester.getCenter(find.text('Показано: 0'));
        final importCenter = tester.getCenter(importBtn);
        expect((counterCenter.dy - importCenter.dy).abs(), lessThan(8));
      }
    }
  });

  testWidgets('hides buttons when dataImport and dataExport permissions are false', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: _overridesFor(canImport: false, canExport: false).cast(),
        child: const MaterialApp(home: IncidentListScreen()),
      ),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('incidents_gis_import_btn')), findsNothing);
    expect(find.byKey(const ValueKey('incidents_gis_export_btn')), findsNothing);
  });
}
