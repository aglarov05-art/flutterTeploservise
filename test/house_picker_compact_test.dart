import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/incident_form_controller.dart';
import 'package:teploservice_flutter/screens/announcement_editor_screen.dart';
import 'package:teploservice_flutter/services/location_service.dart';
import 'package:teploservice_flutter/widgets/house_kind_filter.dart';
import 'package:teploservice_flutter/widgets/paged_incident_houses.dart';

class _Houses extends Fake implements LocationService {
  @override
  Future<Map<HouseBuildingKind, int>> houseKindCounts({
    int? boilerHouseId,
    bool assignedOnly = false,
    bool unassignedOnly = false,
  }) async => {for (final k in HouseBuildingKind.values) k: 1};

  @override
  Future<List<SavedLocationResponse>> mapHousePage({
    required int? boilerHouseId,
    bool assignedOnly = false,
    required String query,
    required int skip,
    required int afterId,
    required int limit,
    HouseBuildingKind? houseKind,
  }) async => [
    if (query.isEmpty || query.toLowerCase() == 'мира')
      SavedLocationResponse(
        id: 7,
        name: 'Мира, 7',
        latitude: 0,
        longitude: 0,
        createdAt: '',
        gisHouseKind: houseKind?.gisCode,
      ),
  ];
}

Future<void> _open(WidgetTester t, Widget home) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(320, 568);
  t.platformDispatcher.textScaleFactorTestValue = 1.5;
  addTearDown(t.view.reset);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        isOfflineProvider.overrideWithValue(true),
        locationServiceProvider.overrideWithValue(_Houses()),
      ],
      child: MaterialApp(home: home),
    ),
  );
  await t.pumpAndSettle();
  await t.ensureVisible(find.text('Выбрать дома...'));
  await t.pumpAndSettle();
  await t.tap(find.text('Выбрать дома...'));
  await t.pumpAndSettle();
}

Future<void> _searchWithKeyboard(WidgetTester t) async {
  final field = find.byType(TextField).last;
  await t.enterText(field, 'Мира');
  t.view.viewInsets = const FakeViewPadding(bottom: 270);
  await t.pump();
  await t.pump(const Duration(milliseconds: 350));
  await t.pumpAndSettle();
  final chip = find.descendant(
    of: find.byType(HouseKindFilter),
    matching: find.text('ИЖС'),
  );
  await t.ensureVisible(chip);
  await t.pumpAndSettle();
  await t.tap(chip);
  await t.pump();
  await t.pump(const Duration(milliseconds: 350));
  await t.pumpAndSettle();
  expect(find.text('Мира'), findsOneWidget);
  expect(find.text('Мира, 7').hitTestable(), findsOneWidget);
  expect(t.getCenter(find.text('Мира, 7')).dy, lessThan(298));
  await t.tap(find.text('Мира, 7'));
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
}

Future<void> _openIncident(WidgetTester t) => _open(
  t,
  Scaffold(
    body: Builder(
      builder: (context) => TextButton(
        onPressed: () => showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          builder: (_) => const PagedIncidentHouses(
            incident: null,
            boilerHouseId: null,
            assignedOnly: false,
            boilerAddresses: {},
          ),
        ),
        child: const Text('Выбрать дома...'),
      ),
    ),
  ),
);

void main() {
  testWidgets('Фильтры и результаты помещаются при сворачивании списка домов', (
    t,
  ) async {
    await _openIncident(t);
    final gesture = await t.startGesture(t.getCenter(find.text('Мира, 7')));
    await gesture.moveBy(const Offset(0, 40));
    await t.pump();
    await gesture.moveBy(const Offset(0, 255));
    await t.pump();
    expect(t.getSize(find.byType(IncidentHouseSheet)).height, lessThan(200));
    expect(t.getSize(find.byType(CustomScrollView)).height, greaterThan(0));
    expect(t.takeException(), isNull);
    await gesture.up();
    await t.pumpAndSettle();
  });

  testWidgets('Затронутые дома доступны над клавиатурой на узком экране', (
    t,
  ) async {
    await _openIncident(t);
    await _searchWithKeyboard(t);
    final scope = ProviderScope.containerOf(
      t.element(find.byType(PagedIncidentHouses)),
    );
    expect(scope.read(incidentFormControllerProvider(null)).affectedHouseIds, {
      7,
    });
  });

  testWidgets(
    'При выборе адресата объявления видны результаты и подтверждение',
    (t) async {
      await _open(
        t,
        const AnnouncementEditorScreen(initialTargetType: 'location'),
      );
      await _searchWithKeyboard(t);
      expect(find.text('Выбрать (1)').hitTestable(), findsOneWidget);
      await t.tap(find.text('Выбрать (1)'));
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(t.takeException(), isNull);
    },
  );
}
