import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:teploservice_flutter/models/api_models.dart';
import 'package:teploservice_flutter/models/boiler_house_models.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/models/organization_models.dart';
import 'package:teploservice_flutter/providers/incident_providers.dart' show allIncidentsProvider;
import 'package:teploservice_flutter/providers/map_providers.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/widgets/house_detail/house_info_card.dart';
import 'package:teploservice_flutter/widgets/incident_card_settings_sheet.dart';
import 'package:teploservice_flutter/widgets/incident_detail/incident_header_card.dart';
import 'package:teploservice_flutter/widgets/incident_filter_sheet.dart';
import 'package:teploservice_flutter/widgets/incident_type_picker.dart';
import 'package:teploservice_flutter/widgets/organization_function_selector.dart';

class _FixedOrgFunction extends CurrentOrganizationFunction {
  final OrganizationFunction initial;
  _FixedOrgFunction(this.initial);
  @override
  OrganizationFunction build() => initial;
}

class _FixedMapData extends MapData {
  final MapDataState initial;
  _FixedMapData(this.initial);
  @override
  MapDataState build() => initial;
}

IncidentResponse _sampleThermalIncident({
  int id = 1,
  int? boilerHouseId = 10,
  List<int>? affectedHouseIds,
}) {
  return IncidentResponse(
    id: id,
    boilerHouseId: boilerHouseId,
    title: 'Авария котла',
    status: IncidentStatus.open,
    severity: '1',
    resourceHotWaterStopped: 1,
    resourceHeatingStopped: 1,
    inactiveBoilerNumbers: const [1, 2],
    supplyFullyStopped: true,
    affectedHouseIds: affectedHouseIds,
    boilerHouse: boilerHouseId == null
        ? null
        : BoilerHouseSummary(
            id: boilerHouseId,
            address: 'ул. Мирзабекова, 169',
            latitude: 42.98,
            longitude: 47.50,
            activeIncidentsCount: 1,
            hasActiveIncidents: 1,
            totalBoilersCount: 3,
          ),
  );
}

void main() {
  group('OrganizationFunction model & JSON serialization', () {
    test('parses api values and exposes hasRso / hasUk / isUkOnly / isRsoOnly', () {
      expect(OrganizationFunction.fromApi('uk'), OrganizationFunction.uk);
      expect(OrganizationFunction.fromApi('RSO'), OrganizationFunction.rso);
      expect(OrganizationFunction.fromApi('both'), OrganizationFunction.both);
      expect(OrganizationFunction.fromApi(null), OrganizationFunction.both);
      expect(OrganizationFunction.fromApi('unknown'), OrganizationFunction.both);

      expect(OrganizationFunction.uk.isUkOnly, isTrue);
      expect(OrganizationFunction.uk.hasUk, isTrue);
      expect(OrganizationFunction.uk.hasRso, isFalse);

      expect(OrganizationFunction.rso.isRsoOnly, isTrue);
      expect(OrganizationFunction.rso.hasRso, isTrue);
      expect(OrganizationFunction.rso.hasUk, isFalse);

      expect(OrganizationFunction.both.hasRso, isTrue);
      expect(OrganizationFunction.both.hasUk, isTrue);
    });

    test('OrganizationResponse / Create / Update / Login / User serialize organization_function', () {
      final org = OrganizationResponse.fromJson({
        'id': 7,
        'name': 'УК Комфорт',
        'organization_function': 'uk',
        'is_active': true,
        'users_count': 5,
      });
      expect(org.organizationFunction, OrganizationFunction.uk);
      expect(org.toJson()['organization_function'], 'uk');

      final createJson = const OrganizationCreate(
        name: 'РСО Тепло',
        organizationFunction: OrganizationFunction.rso,
        adminUsername: 'admin1',
        adminPassword: 'Password1!',
        adminEmail: 'a@b.ru',
      ).toJson();
      expect(createJson['organization_function'], 'rso');

      final updJson = const OrganizationUpdate(
        organizationFunction: OrganizationFunction.uk,
      ).toJson();
      expect(updJson['organization_function'], 'uk');

      final login = APILoginResponse.fromJson({
        'access_token': 'tok',
        'token_type': 'bearer',
        'organization_id': 7,
        'organization_name': 'УК Комфорт',
        'organization_function': 'uk',
      });
      expect(login.organizationFunction, 'uk');

      final user = APIUserResponse.fromJson({
        'id': 1,
        'username': 'u1',
        'email': 'u1@example.com',
        'role': 'ADMIN',
        'is_active': true,
        'created_at': '2026-12-13T00:00:00Z',
        'organization_id': 7,
        'organization_name': 'УК Комфорт',
        'organization_function': 'rso',
      });
      expect(user.organizationFunction, 'rso');
      expect(user.organizationName, 'УК Комфорт');
    });
  });

  group('OrganizationFunctionSelector widget', () {
    testWidgets('explains the effect on charges before a mode change on mobile',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(24),
              child: OrganizationFunctionSelector(
                value: OrganizationFunction.uk,
                onChanged: (_) {},
              ),
            ),
          ),
        ),
      );
      expect(find.textContaining('исключаются из начислений'), findsOneWidget);
      expect(find.textContaining('При переходе в «УК + РСО» или «Только УК»'), findsOneWidget);
      expect(find.textContaining('Ручное решение о снятии или возврате сохраняется'), findsOneWidget);
      expect(find.textContaining('снятые по этой причине'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows all 3 modes and invokes onChanged when tapped', (tester) async {
      OrganizationFunction selected = OrganizationFunction.both;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => OrganizationFunctionSelector(
                value: selected,
                onChanged: (fn) => setState(() => selected = fn),
              ),
            ),
          ),
        ),
      );

      expect(find.text('Управляющая компания'), findsOneWidget);
      expect(find.text('Ресурсоснабжающая организация'), findsOneWidget);
      expect(find.text('УК + РСО'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('org_function_option_uk')));
      await tester.pumpAndSettle();
      expect(selected, OrganizationFunction.uk);

      await tester.tap(find.byKey(const ValueKey('org_function_option_rso')));
      await tester.pumpAndSettle();
      expect(selected, OrganizationFunction.rso);
    });
  });

  group('IncidentTypePicker respects OrganizationFunction', () {
    testWidgets('UK-only hides RSO tab and boiler/heating types', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: IncidentTypePicker(
              organizationFunction: OrganizationFunction.uk,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Ресурсоснабжение'), findsNothing);
      expect(find.text('Авария котла'), findsNothing);
      expect(find.text('Протечка кровли'), findsOneWidget);
      expect(find.text('Нет освещения в подъезде'), findsOneWidget);
    });

    testWidgets('RSO-only hides UK tab and management types', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: IncidentTypePicker(
              organizationFunction: OrganizationFunction.rso,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Управляющая компания'), findsNothing);
      expect(find.text('Протечка кровли'), findsNothing);
      expect(find.text('Авария котла'), findsOneWidget);
      expect(find.text('Авария на теплотрассе'), findsOneWidget);
    });

    testWidgets('Both mode displays both tabs', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: IncidentTypePicker(
              organizationFunction: OrganizationFunction.both,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Ресурсоснабжение'), findsOneWidget);
      expect(find.text('Управляющая компания'), findsOneWidget);
    });
  });

  group('UK-only hides RSO controls in filter sheet, card settings, incident header & house info', () {
    testWidgets('IncidentFilterSheet hides GVS/heating/telemetry for UK-only and shows for both', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('uk_filter_scope'),
          overrides: [
            allIncidentsProvider.overrideWith((_) => Stream.value(const [])),
            currentOrganizationFunctionProvider
                .overrideWith(() => _FixedOrgFunction(OrganizationFunction.uk)),
          ],
          child: const MaterialApp(
            home: Scaffold(body: SingleChildScrollView(child: IncidentFilterSheet())),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Всё время'), findsOneWidget);
      expect(find.text('Горячая вода (ГВС)'), findsNothing);
      expect(find.text('Отопление'), findsNothing);
      expect(find.text('Верификация телеметрией'), findsNothing);

      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('both_filter_scope'),
          overrides: [
            allIncidentsProvider.overrideWith((_) => Stream.value(const [])),
            currentOrganizationFunctionProvider
                .overrideWith(() => _FixedOrgFunction(OrganizationFunction.both)),
          ],
          child: const MaterialApp(
            home: Scaffold(body: SingleChildScrollView(child: IncidentFilterSheet())),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Горячая вода (ГВС)'), findsOneWidget);
      expect(find.text('Отопление'), findsOneWidget);
      expect(find.text('ВЕРИФИКАЦИЯ ТЕЛЕМЕТРИЕЙ'), findsOneWidget);
    });

    testWidgets('IncidentCardSettingsSheet hides RSO fields in UK-only mode', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentOrganizationFunctionProvider
                .overrideWith(() => _FixedOrgFunction(OrganizationFunction.uk)),
          ],
          child: const MaterialApp(
            home: Scaffold(body: IncidentCardSettingsSheet()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Время'), findsOneWidget);
      expect(find.text('Дома'), findsOneWidget);
      expect(find.text('Котлы'), findsNothing);
      expect(find.text('Остановленные услуги'), findsNothing);
      expect(find.text('Адрес котельной'), findsNothing);
      expect(find.text('Верификация телеметрией'), findsNothing);
    });

    testWidgets('IncidentHeaderCard hides boilers, GVS & heating when showRsoDetails=false', (tester) async {
      final inc = _sampleThermalIncident();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            usersMapProvider.overrideWithValue(const AsyncValue.data({})),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: IncidentHeaderCard(
                  incident: inc,
                  showRsoDetails: false,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Авария котла'), findsOneWidget);
      expect(find.text('ул. Мирзабекова, 169'), findsNothing);
      expect(find.text('ГВС остановлено'), findsNothing);
      expect(find.text('Отопление остановлено'), findsNothing);
      expect(find.text('Подача полностью прекращена'), findsNothing);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            usersMapProvider.overrideWithValue(const AsyncValue.data({})),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: IncidentHeaderCard(
                  incident: inc,
                  showRsoDetails: true,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('ул. Мирзабекова, 169'), findsOneWidget);
      expect(find.text('ГВС остановлено'), findsOneWidget);
      expect(find.text('Отопление остановлено'), findsOneWidget);
      expect(find.text('Подача полностью прекращена'), findsOneWidget);
    });

    testWidgets('HouseInfoCard hides GVS/Heating pills when showThermalServices=false', (tester) async {
      final loc = SavedLocationResponse(
        id: 1,
        name: 'ул. Ленина, д. 5',
        latitude: 42.98,
        longitude: 47.50,
        providesHotWater: true,
        providesHeating: true,
        createdAt: '2026-12-13T00:00:00Z',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: HouseInfoCard(
                location: loc,
                showThermalServices: false,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('ГВС'), findsNothing);
      expect(find.text('Отопление'), findsNothing);
    });
  });

  group('Map providers & incident scope filtering in UK-only mode', () {
    test('filteredMapDataProvider hides boilerHouses and keeps houses for UK-only', () {
      final bh = BoilerHouseResponse(
        id: 10,
        address: 'Котельная №1',
        latitude: 42.98,
        longitude: 47.50,
        siteNumber: '1',
        createdAt: '2026-12-13T00:00:00Z',
      );
      final house = SavedLocationResponse(
        id: 20,
        name: 'ул. Ленина, д. 10',
        latitude: 42.99,
        longitude: 47.51,
        boilerHouseId: 10,
        createdAt: '2026-12-13T00:00:00Z',
      );
      final baseState = MapDataState(
        boilerHouses: [bh],
        locations: [house],
      );

      final ukContainer = ProviderContainer(
        overrides: [
          currentOrganizationFunctionProvider
              .overrideWith(() => _FixedOrgFunction(OrganizationFunction.uk)),
          mapDataProvider.overrideWith(() => _FixedMapData(baseState)),
        ],
      );
      addTearDown(ukContainer.dispose);

      final ukMap = ukContainer.read(filteredMapDataProvider);
      expect(ukMap.boilerHouses, isEmpty);
      expect(ukMap.locations, hasLength(1));
      expect(ukMap.locations.first.id, 20);
      expect(ukContainer.read(mapSectionsProvider), isEmpty);

      final bothContainer = ProviderContainer(
        overrides: [
          currentOrganizationFunctionProvider
              .overrideWith(() => _FixedOrgFunction(OrganizationFunction.both)),
          mapDataProvider.overrideWith(() => _FixedMapData(baseState)),
        ],
      );
      addTearDown(bothContainer.dispose);

      final bothMap = bothContainer.read(filteredMapDataProvider);
      expect(bothMap.boilerHouses, hasLength(1));
      expect(bothMap.locations, hasLength(1));
      expect(bothContainer.read(mapSectionsProvider), ['1']);
    });

    test('isBoilerOnlyIncident distinguishes pure boiler incidents from house/UK incidents', () {
      final boilerOnly = _sampleThermalIncident(id: 1, boilerHouseId: 10, affectedHouseIds: const []);
      final boilerWithHouse = _sampleThermalIncident(id: 2, boilerHouseId: 10, affectedHouseIds: const [20]);
      final ukOnly = IncidentResponse(
        id: 3,
        boilerHouseId: null,
        title: 'Нет освещения в подъезде',
        status: IncidentStatus.open,
        affectedHouseIds: const [20],
      );

      expect(isBoilerOnlyIncident(boilerOnly), isTrue);
      expect(isBoilerOnlyIncident(boilerWithHouse), isFalse);
      expect(isBoilerOnlyIncident(ukOnly), isFalse);
    });
  });
}
