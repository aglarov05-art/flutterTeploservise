import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:teploservice_flutter/models/boiler_house_models.dart';
import 'package:teploservice_flutter/models/heating_network_models.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/providers/map_providers.dart';
import 'package:teploservice_flutter/utils/boiler_hover_scope.dart';
import 'package:teploservice_flutter/utils/heating_network_styles.dart';
import 'package:teploservice_flutter/widgets/boiler_house/boiler_3d_map_layer.dart';
import 'package:teploservice_flutter/widgets/boiler_house/boiler_house_detail_sheet.dart';
import 'package:teploservice_flutter/widgets/boiler_house/boiler_house_mini_card.dart';
import 'package:teploservice_flutter/widgets/heating_network/network_map_layers.dart';
import 'package:teploservice_flutter/widgets/house_detail/house_boiler_card.dart';

SavedLocationResponse _loc({
  required int id,
  required int? boilerHouseId,
  required String address,
  double lat = 42.980,
  double lon = 47.500,
}) {
  return SavedLocationResponse(
    id: id,
    name: address,
    latitude: lat,
    longitude: lon,
    boilerHouseId: boilerHouseId,
    residentsCount: 100,
    createdAt: '2026-01-01T00:00:00Z',
  );
}

NetworkNodeModel _node({
  required String uuid,
  required NetworkNodeType type,
  int? boilerHouseId,
  int? locationId,
  String? name,
  double lat = 42.980,
  double lon = 47.500,
}) {
  return NetworkNodeModel(
    localUuid: uuid,
    nodeType: type,
    latitude: lat,
    longitude: lon,
    boilerHouseId: boilerHouseId,
    locationId: locationId,
    name: name,
  );
}

PipeSegmentModel _seg({
  required String uuid,
  required String startUuid,
  required String endUuid,
  int? boilerHouseId,
  int? backendId,
  List<LatLng>? coords,
}) {
  return PipeSegmentModel(
    localUuid: uuid,
    backendId: backendId,
    boilerHouseId: boilerHouseId,
    startNodeLocalUuid: startUuid,
    endNodeLocalUuid: endUuid,
    coordinates: coords ??
        const [
          LatLng(42.9800, 47.5000),
          LatLng(42.9800, 47.5020),
        ],
    calculatedLengthM: 120.0,
    dnSupplyMm: 150,
    pipeCount: 2,
    material: PipeMaterial.steelWelded,
    insulationType: InsulationType.ppuPe,
    layingMethod: LayingMethod.channelless,
    isDraft: false,
  );
}

void main() {
  group('BoilerHoverScope — изоляция котельной, её домов и теплотрассы', () {
    test('выделяет только дома, участки и узлы наведённой котельной и не утекает в чужую через перемычку', () {
      final locations = [
        _loc(id: 101, boilerHouseId: 1, address: 'ул. Первая, 1'),
        _loc(id: 102, boilerHouseId: 1, address: 'ул. Первая, 2'),
        // Дом без boilerHouseId, но физически подключён к сети котельной 1
        _loc(id: 103, boilerHouseId: null, address: 'ул. Первая, 3 (через сеть)'),
        // Чужие дома котельной 2
        _loc(id: 201, boilerHouseId: 2, address: 'ул. Вторая, 1'),
        _loc(id: 202, boilerHouseId: 2, address: 'ул. Вторая, 2'),
      ];

      final nodes = [
        _node(uuid: 'bh1', type: NetworkNodeType.boilerHouse, boilerHouseId: 1, name: 'К-1'),
        _node(uuid: 'tk1', type: NetworkNodeType.heatChamber, boilerHouseId: null, name: 'ТК-1'),
        _node(uuid: 'h101', type: NetworkNodeType.buildingEntry, boilerHouseId: null, locationId: 101),
        _node(uuid: 'h103', type: NetworkNodeType.buildingEntry, boilerHouseId: null, locationId: 103),
        // Чужая котельная 2 и её ТК + дом
        _node(uuid: 'bh2', type: NetworkNodeType.boilerHouse, boilerHouseId: 2, name: 'К-2'),
        _node(uuid: 'tk2', type: NetworkNodeType.heatChamber, boilerHouseId: 2, name: 'ТК-2'),
        _node(uuid: 'h201', type: NetworkNodeType.buildingEntry, boilerHouseId: null, locationId: 201),
      ];

      final segments = [
        // Магистраль К-1 -> ТК-1 (прямо привязана к К-1)
        _seg(uuid: 's_bh1_tk1', startUuid: 'bh1', endUuid: 'tk1', boilerHouseId: 1, backendId: 11),
        // Ответвление ТК-1 -> дом 101 (boilerHouseId == null, должно подтянуться по графу!)
        _seg(uuid: 's_tk1_h101', startUuid: 'tk1', endUuid: 'h101', boilerHouseId: null, backendId: 12),
        // Ответвление ТК-1 -> дом 103 (boilerHouseId == null)
        _seg(uuid: 's_tk1_h103', startUuid: 'tk1', endUuid: 'h103', boilerHouseId: null, backendId: 13),
        // Перемычка ТК-1 -> ТК-2 (ТК-2 принадлежит К-2 — BFS обязан остановиться!)
        _seg(uuid: 's_bridge', startUuid: 'tk1', endUuid: 'tk2', boilerHouseId: null, backendId: 99),
        // Чужая магистраль К-2 -> ТК-2 -> дом 201
        _seg(uuid: 's_bh2_tk2', startUuid: 'bh2', endUuid: 'tk2', boilerHouseId: 2, backendId: 21),
        _seg(uuid: 's_tk2_h201', startUuid: 'tk2', endUuid: 'h201', boilerHouseId: null, backendId: 22),
      ];

      final scope = computeBoilerHoverScope(
        boilerHouseId: 1,
        locations: locations,
        nodes: nodes,
        segments: segments,
      );

      expect(scope.boilerHouseId, 1);
      // Ввод и труба остаются в сети. Дом без котельной остаётся в архиве.
      expect(scope.houseIds, equals({101, 102}));
      expect(scope.containsHouse(103, null), isFalse);
      expect(scope.houseIds, isNot(contains(201)));
      expect(scope.houseIds, isNot(contains(202)));

      expect(scope.segmentUuids, equals({'s_bh1_tk1', 's_tk1_h101', 's_tk1_h103'}));
      expect(scope.segmentUuids, isNot(contains('s_bridge')));
      expect(scope.segmentUuids, isNot(contains('s_bh2_tk2')));
      expect(scope.segmentUuids, isNot(contains('s_tk2_h201')));

      expect(scope.nodeUuids, containsAll({'bh1', 'tk1', 'h101', 'h103'}));
      expect(scope.nodeUuids, isNot(contains('bh2')));
      expect(scope.nodeUuids, isNot(contains('tk2')));
      expect(scope.nodeUuids, isNot(contains('h201')));
    });

    test('подтягивает ответвление дома своей котельной даже без узла самой котельной', () {
      final locations = [
        _loc(id: 101, boilerHouseId: 1, address: 'ул. Первая, 1'),
        _loc(id: 201, boilerHouseId: 2, address: 'ул. Вторая, 1'),
      ];
      final nodes = [
        _node(uuid: 'tk_orphan', type: NetworkNodeType.heatChamber, boilerHouseId: null, name: 'ТК-А'),
        _node(uuid: 'h101', type: NetworkNodeType.buildingEntry, boilerHouseId: null, locationId: 101),
        _node(uuid: 'h201', type: NetworkNodeType.buildingEntry, boilerHouseId: null, locationId: 201),
      ];
      final segments = [
        _seg(uuid: 's_to_h101', startUuid: 'tk_orphan', endUuid: 'h101', boilerHouseId: null),
        // Чужой хвост к дому 201 от той же ТК не должен попадать в scope котельной 1
        _seg(uuid: 's_to_h201', startUuid: 'tk_orphan', endUuid: 'h201', boilerHouseId: null),
      ];

      final scope = computeBoilerHoverScope(
        boilerHouseId: 1,
        locations: locations,
        nodes: nodes,
        segments: segments,
      );

      expect(scope.segmentUuids, equals({'s_to_h101'}));
      expect(scope.nodeUuids, equals({'tk_orphan', 'h101'}));
      expect(scope.houseIds, equals({101}));
    });
  });

  group('Слои карты при наведении на котельную', () {
    test('buildHeatingNetworkPolylines приглушает чужие участки (включая аварийные) и выделяет свои', () {
      final segOwn = _seg(
        uuid: 'own',
        startUuid: 'bh1',
        endUuid: 'h1',
        boilerHouseId: 1,
        backendId: 10,
      );
      final segForeignNormal = _seg(
        uuid: 'foreign_ok',
        startUuid: 'bh2',
        endUuid: 'h2',
        boilerHouseId: 2,
        backendId: 20,
      );
      final segForeignEmergency = _seg(
        uuid: 'foreign_em',
        startUuid: 'bh2',
        endUuid: 'h3',
        boilerHouseId: 2,
        backendId: 30,
      );

      for (final mode in [NetworkColorMode.supplyReturn, NetworkColorMode.material]) {
        final polylines = buildHeatingNetworkPolylines(
          segments: [segOwn, segForeignNormal, segForeignEmergency],
          colorMode: mode,
          brightness: Brightness.light,
          currentZoom: 15.5,
          hoveredBoilerHouseId: 1,
          hoveredBoilerSegmentUuids: const {'own'},
          emergencySegmentIds: const {30},
        );

        // В supplyReturn: 2 dimmed чужих * 2 линии = 4 + 1 halo + 2 своих = 7
        // В material: 2 dimmed чужих + 1 halo + 1 свой = 4
        expect(polylines.length, mode == NetworkColorMode.supplyReturn ? 7 : 4);

        // Первые линии — dimmed чужие (нормальная alpha <= 0.15, аварийная alpha <= 0.25)
        final dimmedCount = mode == NetworkColorMode.supplyReturn ? 4 : 2;
        for (int i = 0; i < dimmedCount; i++) {
          expect(polylines[i].color.a, lessThanOrEqualTo(0.25));
        }
        // Последние линии — выделенные свои с высокой непрозрачностью
        expect(polylines.last.color.a, greaterThanOrEqualTo(0.85));
      }
    });

    test('buildHeatingNetworkNodeMarkers приглушает чужие ТК и сохраняет яркими свои', () {
      final nodes = [
        _node(uuid: 'tk1', type: NetworkNodeType.heatChamber, boilerHouseId: 1, name: 'ТК-1'),
        _node(uuid: 'tk2', type: NetworkNodeType.heatChamber, boilerHouseId: 2, name: 'ТК-2'),
      ];

      final markers = buildHeatingNetworkNodeMarkers(
        nodes: nodes,
        currentZoom: 15.5,
        brightness: Brightness.light,
        hoveredBoilerHouseId: 1,
        hoveredBoilerNodeUuids: const {'tk1'},
      );

      expect(markers.length, 2);

      // Проверим через дерево виджетов наличие Opacity(0.16) только на чужой ТК-2
      bool hasDimOpacity(Widget w) {
        if (w is Opacity && (w.opacity - 0.16).abs() < 0.01) return true;
        if (w is Tooltip && w.child != null) return hasDimOpacity(w.child!);
        if (w is GestureDetector && w.child != null) return hasDimOpacity(w.child!);
        if (w is Center && w.child != null) return hasDimOpacity(w.child!);
        return false;
      }

      expect(hasDimOpacity(markers[0].child), isFalse);
      expect(hasDimOpacity(markers[1].child), isTrue);
    });

    testWidgets('Boiler3DBuildingLayer рендерится с hover-изоляцией на Light и Dark без ошибок', (tester) async {
      final boilers = [
        BoilerHouseResponse(
          id: 1,
          address: 'Котельная 1',
          latitude: 42.9800,
          longitude: 47.5000,
          createdAt: '2026-01-01T00:00:00Z',
        ),
        BoilerHouseResponse(
          id: 2,
          address: 'Котельная 2 (авария)',
          latitude: 42.9810,
          longitude: 47.5015,
          createdAt: '2026-01-01T00:00:00Z',
        ),
      ];
      final houses = [
        _loc(id: 101, boilerHouseId: 1, address: 'Дом 1', lat: 42.9803, lon: 47.5005),
        _loc(id: 201, boilerHouseId: 2, address: 'Дом 2 (авария)', lat: 42.9813, lon: 47.5020),
      ];

      for (final brightness in [Brightness.light, Brightness.dark]) {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: Scaffold(
              body: FlutterMap(
                options: const MapOptions(
                  initialCenter: LatLng(42.9805, 47.5008),
                  initialZoom: 16.0,
                ),
                children: [
                  Boiler3DBuildingLayer(
                    boilerHouses: boilers,
                    colorStatuses: const {1: 'normal', 2: 'full'},
                    houses: houses,
                    houseColorStatuses: const {101: 'normal', 201: 'partial'},
                    hoveredBoilerHouseId: 1,
                    hoveredConnectedHouseIds: const {101},
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byType(Boiler3DBuildingLayer), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('Цвет котельной на карте при аварии / инциденте без отключения', () {
    final boilers = [
      BoilerHouseResponse(
        id: 1,
        address: 'Котельная 1',
        latitude: 42.9800,
        longitude: 47.5000,
        totalBoilersCount: 3,
        createdAt: '2026-01-01T00:00:00Z',
      ),
      BoilerHouseResponse(
        id: 2,
        address: 'Котельная 2',
        latitude: 42.9810,
        longitude: 47.5015,
        totalBoilersCount: 2,
        createdAt: '2026-01-01T00:00:00Z',
      ),
    ];
    final locations = [
      _loc(id: 101, boilerHouseId: 1, address: 'Дом 101'),
      _loc(id: 201, boilerHouseId: 2, address: 'Дом 201'),
    ];

    test('полная авария (остановка подачи / оба ресурса / все котлы) красит котельную в full (красный)', () {
      final incAllBoilers = IncidentResponse(
        id: 1,
        boilerHouseId: 1,
        title: 'Останов всех котлов',
        status: IncidentStatus.open,
        inactiveBoilerNumbers: const [1, 2, 3],
        affectedHouseIds: const [101],
      );
      final incHouseOnlySupply = IncidentResponse(
        id: 2,
        boilerHouseId: null, // создан без выбора котельной, но отключены ГВС+отопление на доме К-2
        title: 'Авария на вводе',
        status: IncidentStatus.inProgress,
        resourceHotWaterStopped: 1,
        resourceHeatingStopped: 1,
        affectedHouseIds: const [201],
      );

      final h = computeMapIncidentHighlights(
        incidents: [incAllBoilers, incHouseOnlySupply],
        boilerHouses: boilers,
        locations: locations,
        pipeSegments: const [],
        networkNodes: const [],
      );

      expect(h.boilerHouseColorStatuses[1], 'full');
      expect(h.locationColorStatuses[101], 'full');
      expect(h.boilerHouseColorStatuses[2], 'full');
      expect(h.locationColorStatuses[201], 'full');
      expect(h.boilerHouseIdsWithIncidents, containsAll({1, 2}));
    });

    test('инцидент без отключения (даже со старым server colorStatus=full) красит котельную в partial (оранжевый)', () {
      final incNoOutage = IncidentResponse(
        id: 3,
        boilerHouseId: 1,
        title: 'Утечка на фланце (без отключения)',
        status: IncidentStatus.open,
        resourceHotWaterStopped: 0,
        resourceHeatingStopped: 0,
        supplyFullyStopped: false,
        inactiveBoilerNumbers: const [],
        colorStatus: 'full', // устаревшее значение до синка после снятия тумблеров
        affectedHouseIds: const [101],
      );
      final incPartialBoilers = IncidentResponse(
        id: 4,
        boilerHouseId: 2,
        title: 'Останов 1 из 2 котлов',
        status: IncidentStatus.open,
        inactiveBoilerNumbers: const [1],
        affectedHouseIds: const [201],
      );

      final h = computeMapIncidentHighlights(
        incidents: [incNoOutage, incPartialBoilers],
        boilerHouses: boilers,
        locations: locations,
        pipeSegments: const [],
        networkNodes: const [],
      );

      expect(h.boilerHouseColorStatuses[1], 'partial');
      expect(h.locationColorStatuses[101], 'partial');
      expect(h.boilerHouseColorStatuses[2], 'partial');
      expect(h.locationColorStatuses[201], 'partial');
    });

    test('чисто УК-инцидент без boilerHouseId и без отключения ресурсов не красит котельную', () {
      final incUk = IncidentResponse(
        id: 5,
        boilerHouseId: null,
        title: 'Уборка двора',
        status: IncidentStatus.open,
        resourceHotWaterStopped: 0,
        resourceHeatingStopped: 0,
        supplyFullyStopped: false,
        affectedHouseIds: const [101],
      );

      final h = computeMapIncidentHighlights(
        incidents: [incUk],
        boilerHouses: boilers,
        locations: locations,
        pipeSegments: const [],
        networkNodes: const [],
      );

      expect(h.boilerHouseColorStatuses[1], isNull);
      expect(h.boilerHouseIdsWithIncidents, isNot(contains(1)));
      expect(h.locationColorStatuses[101], 'partial');
    });
  });

  group('Фильтрация технических 3D-ключей в паспорте котельной', () {
    test('isTechnicalAdditionalDataKey скрывает building_* и сохраняет паспортные поля', () {
      expect(isTechnicalAdditionalDataKey('building_footprint_checked'), isTrue);
      expect(isTechnicalAdditionalDataKey('building_polygon'), isTrue);
      expect(isTechnicalAdditionalDataKey('building_height_m'), isTrue);
      expect(isTechnicalAdditionalDataKey('building_footprint_source'), isTrue);
      expect(isTechnicalAdditionalDataKey('building_kind'), isTrue);
      expect(isTechnicalAdditionalDataKey('_internal_cache'), isTrue);

      expect(isTechnicalAdditionalDataKey('fuel_type'), isFalse);
      expect(isTechnicalAdditionalDataKey('thermal_power_gcal'), isFalse);
      expect(isTechnicalAdditionalDataKey('commission_year'), isFalse);
      expect(isTechnicalAdditionalDataKey('notes'), isFalse);
    });
  });

  group('Полные компактные названия улиц и котельных (Mobile и Desktop)', () {
    test('formatMapStreetAddress и formatMapBoilerRoofLabel сохраняют полное название без обрезки', () {
      expect(
        formatMapStreetAddress(
          '367018, Респ Дагестан, г Махачкала, мкр Ипподром, пр-д Гаджимагомедова, д. 5, к. 8',
        ),
        'мкр Ипподром, пр-д Гаджимагомедова, д. 5, к. 8',
      );
      expect(
        formatMapStreetAddress(
          '367000, Республика Дагестан, г. Махачкала, ул. Гайдара Гаджиева, д. 1Б',
        ),
        'ул. Гайдара Гаджиева, д. 1Б',
      );
      expect(
        formatMapStreetAddress('Мирзабекова, 169 (Орджоникидзе 169)'),
        'Мирзабекова, 169 (Орджоникидзе 169)',
      );

      final bhWithSite = BoilerHouseResponse(
        id: 10,
        address: '367000, Респ Дагестан, г Махачкала, Мирзабекова, 169 (Орджоникидзе 169)',
        siteNumber: '2',
        latitude: 42.98,
        longitude: 47.50,
        createdAt: '2026-01-01T00:00:00Z',
      );
      expect(
        formatMapBoilerRoofLabel(bhWithSite),
        'К-2 · Мирзабекова, 169 (Орджоникидзе 169)',
      );
      expect(formatMapBoilerRoofLabel(bhWithSite), isNot(contains('…')));

      final bhNoSite = BoilerHouseResponse(
        id: 11,
        address: 'ул. Гамидова, д. 49а (Центральная квартальная котельная)',
        latitude: 42.98,
        longitude: 47.50,
        createdAt: '2026-01-01T00:00:00Z',
      );
      expect(
        formatMapBoilerRoofLabel(bhNoSite),
        'ул. Гамидова, д. 49а (Центральная квартальная котельная)',
      );
    });

    testWidgets('3D-карта и BoilerHouseMiniCard с длинными адресами рендерятся на Mobile (375×812) и Desktop (1440×900) без overflow', (tester) async {
      const longBoilerAddress =
          'Мирзабекова, 169 (Орджоникидзе 169, квартальная котельная Северного района)';
      const longHouseAddress =
          '367018, Респ Дагестан, г Махачкала, мкр Ипподром, пр-д Гаджимагомедова, д. 5, к. 8';

      final bh = BoilerHouseResponse(
        id: 1,
        address: longBoilerAddress,
        siteNumber: '2',
        latitude: 42.9800,
        longitude: 47.5000,
        createdAt: '2026-01-01T00:00:00Z',
      );
      final house = _loc(
        id: 101,
        boilerHouseId: 1,
        address: longHouseAddress,
        lat: 42.9803,
        lon: 47.5005,
      );
      final metrics = BoilerHouseMetrics(
        linkedHouses: [house],
        totalResidents: 161,
        allIncidents: const [],
        activeIncidents: const [],
        colorStatus: 'partial',
        residentsWithoutHeating: 0,
        residentsWithoutHotWater: 0,
        networkNodes: const [],
        pipeSegments: const [],
        chambersCount: 0,
        totalLengthM: 0,
        singlePipeLengthM: 0,
        problematicSegmentsCount: 0,
      );

      for (final viewport in const [Size(375, 812), Size(1440, 900)]) {
        tester.view.physicalSize = viewport;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Stack(
                children: [
                  FlutterMap(
                    options: const MapOptions(
                      initialCenter: LatLng(42.9801, 47.5002),
                      initialZoom: 17.5,
                    ),
                    children: [
                      Boiler3DBuildingLayer(
                        boilerHouses: [bh],
                        colorStatuses: const {1: 'partial'},
                        houses: [house],
                        houseColorStatuses: const {101: 'full'},
                      ),
                    ],
                  ),
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: BoilerHouseMiniCard(
                        boilerHouse: bh,
                        metrics: metrics,
                        onOpenFullCard: () {},
                        onClose: () {},
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.text(longBoilerAddress), findsOneWidget);
        final addrText = tester.widget<Text>(find.text(longBoilerAddress));
        expect(addrText.maxLines, isNull);
        expect(addrText.overflow, isNull);
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('HouseBoilerCard — учёт инцидентов УК по дому', () {
    final bh = BoilerHouseResponse(
      id: 1,
      address: 'Мирзабекова, 169 (Орджоникидзе 169)',
      siteNumber: '1',
      totalBoilersCount: 3,
      latitude: 42.98,
      longitude: 47.50,
      createdAt: '2026-01-01T00:00:00Z',
    );
    final loc = SavedLocationResponse(
      id: 101,
      name: 'ул. Мирзабекова, д. 173',
      latitude: 42.981,
      longitude: 47.501,
      boilerHouseId: 1,
      providesHotWater: true,
      providesHeating: true,
      residentsCount: 161,
      createdAt: '2026-01-01T00:00:00Z',
    );

    testWidgets('при активном инциденте УК по дому не пишет «Нет активных инцидентов» и открывает журнал дома', (tester) async {
      var openedHouseJournal = false;
      final ukIncident = IncidentResponse(
        id: 1955,
        boilerHouseId: null,
        title: 'Нет освещения в подъезде',
        status: IncidentStatus.open,
        severity: '1',
        resourceHotWaterStopped: 0,
        resourceHeatingStopped: 0,
        supplyFullyStopped: false,
        affectedHouseIds: const [101],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: HouseBoilerCard(
                boilerHouse: bh,
                location: loc,
                activeIncidents: const [],
                houseActiveIncidents: [ukIncident],
                onOpenHouseIncidents: () => openedHouseJournal = true,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Нет активных инцидентов'), findsNothing);
      expect(find.text('Активных инцидентов по дому (УК): 1'), findsOneWidget);
      expect(find.textContaining('Котельная работает штатно'), findsOneWidget);
      // Ресурсы ГВС и Отопление при этом подаются
      expect(find.text('Подаётся'), findsNWidgets(2));

      await tester.tap(find.text('Активных инцидентов по дому (УК): 1'));
      await tester.pump();
      expect(openedHouseJournal, isTrue);
    });

    testWidgets('при отключении ГВС в УК-инциденте по дому показывает ГВС «Остановлено»', (tester) async {
      final ukGvsIncident = IncidentResponse(
        id: 1956,
        boilerHouseId: null,
        title: 'Перекрыт стояк ГВС',
        status: IncidentStatus.open,
        resourceHotWaterStopped: 1,
        resourceHeatingStopped: 0,
        affectedHouseIds: const [101],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: HouseBoilerCard(
                boilerHouse: bh,
                location: loc,
                activeIncidents: const [],
                houseActiveIncidents: [ukGvsIncident],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Остановлено'), findsOneWidget);
      expect(find.text('Подаётся'), findsOneWidget);
      expect(find.text('Нет активных инцидентов'), findsNothing);
    });

    testWidgets('при отсутствии любых инцидентов по котельной и дому показывает «Нет активных инцидентов»', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: HouseBoilerCard(
                boilerHouse: bh,
                location: loc,
                activeIncidents: const [],
                houseActiveIncidents: const [],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Нет активных инцидентов'), findsOneWidget);
      expect(find.text('Подаётся'), findsNWidgets(2));
    });
  });

  group('Защита 3D-котельной от перекрытия домом с общим OSM-полигоном', () {
    test('doBuildingFootprintsOverlapSameBuilding отличает общий контур от соседнего дома', () {
      const sharedPoly = [
        Offset(100, 100),
        Offset(140, 100),
        Offset(140, 130),
        Offset(100, 130),
      ];
      const sharedCenter = Offset(120, 115);

      // Идентичный полигон (как у котельной #2570 и дома #38756 в проде)
      expect(
        doBuildingFootprintsOverlapSameBuilding(
          sharedPoly,
          sharedCenter,
          sharedPoly,
          sharedCenter,
        ),
        isTrue,
      );

      // Соседний дом в 50 px
      const neighborPoly = [
        Offset(160, 100),
        Offset(200, 100),
        Offset(200, 130),
        Offset(160, 130),
      ];
      const neighborCenter = Offset(180, 115);
      expect(
        doBuildingFootprintsOverlapSameBuilding(
          sharedPoly,
          sharedCenter,
          neighborPoly,
          neighborCenter,
        ),
        isFalse,
      );
    });

    testWidgets('аварийная котельная с общим 3D-полигоном не перекрывается зелёным домом', (tester) async {
      const sharedGeoPoly = [
        [42.9970533, 47.4727781],
        [42.9971777, 47.4727857],
        [42.9971727, 47.4729389],
        [42.9972684, 47.4729448],
        [42.9972729, 47.4728087],
        [42.9972303, 47.4728061],
        [42.9972378, 47.4725787],
        [42.9970602, 47.4725678],
      ];
      final bh = BoilerHouseResponse(
        id: 2570,
        address: 'Мирзабекова, 169 (Орджоникидзе 169)',
        latitude: 42.997212,
        longitude: 47.473133,
        additionalData: const {
          'building_polygon': sharedGeoPoly,
          'building_height_m': 9.0,
        },
        createdAt: '2026-01-01T00:00:00Z',
      );
      final sameFootprintHouse = SavedLocationResponse(
        id: 38756,
        name: 'Мизабекова, д.171а',
        latitude: 42.997219,
        longitude: 47.472995,
        boilerHouseId: 2570,
        additionalData: const {
          'building_polygon': sharedGeoPoly,
          'building_height_m': 9.0,
        },
        createdAt: '2026-01-01T00:00:00Z',
      );

      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FlutterMap(
              options: const MapOptions(
                initialCenter: LatLng(42.997212, 47.472800),
                initialZoom: 18.0,
              ),
              children: [
                Boiler3DBuildingLayer(
                  boilerHouses: [bh],
                  colorStatuses: const {2570: 'full'},
                  houses: [sameFootprintHouse],
                  houseColorStatuses: const {38756: 'normal'},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byType(Boiler3DBuildingLayer), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
