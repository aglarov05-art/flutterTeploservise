import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/incident_providers.dart';
import 'package:teploservice_flutter/screens/incident_list_screen.dart';
import 'package:teploservice_flutter/services/chat_read_service.dart';
import 'package:teploservice_flutter/services/incident_schedule_manager.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';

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

void main() {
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
