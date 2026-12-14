import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

import 'package:teploservice_flutter/models/heating_network_models.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/incident_form_controller.dart';
import 'package:teploservice_flutter/screens/incident_reports_screen.dart';
import 'package:teploservice_flutter/services/heating_network_service.dart';
import 'package:teploservice_flutter/services/incident_report_service.dart';
import 'package:teploservice_flutter/utils/heating_network_styles.dart';
import 'package:teploservice_flutter/widgets/heating_network/network_map_layers.dart';

class _FakeHeatingNetworkService implements HeatingNetworkService {
  DownstreamImpactModel? nextImpact;
  int downstreamCalls = 0;

  @override
  Future<DownstreamImpactModel> getDownstreamImpact({
    int? pipeSegmentId,
    int? networkNodeId,
    bool respectClosedValves = true,
    PipeContour? contour,
  }) async {
    downstreamCalls++;
    return nextImpact ??
        DownstreamImpactModel(
          sourceBoilerHouseId: 10,
          pipeSegmentId: pipeSegmentId,
          networkNodeId: networkNodeId,
          contour: contour,
          affectedHouseIds: const [101, 102],
          totalResidents: 310,
        );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('Phase 6: Связка теплосети с инцидентами, красный резерв и аналитика', () {
    final nodes = <NetworkNodeModel>[
      const NetworkNodeModel(
        backendId: 1,
        localUuid: 'n-bh',
        nodeType: NetworkNodeType.boilerHouse,
        name: 'Котельная №1',
        boilerHouseId: 10,
        latitude: 42.9800,
        longitude: 47.5000,
      ),
      const NetworkNodeModel(
        backendId: 2,
        localUuid: 'n-tk',
        nodeType: NetworkNodeType.heatChamber,
        name: 'ТК-1',
        boilerHouseId: 10,
        latitude: 42.9810,
        longitude: 47.5000,
      ),
      const NetworkNodeModel(
        backendId: 3,
        localUuid: 'n-h1',
        nodeType: NetworkNodeType.buildingEntry,
        name: 'Дом 1',
        boilerHouseId: 10,
        locationId: 101,
        latitude: 42.9820,
        longitude: 47.5000,
      ),
      const NetworkNodeModel(
        backendId: 4,
        localUuid: 'n-h2',
        nodeType: NetworkNodeType.buildingEntry,
        name: 'Дом 2',
        boilerHouseId: 10,
        locationId: 102,
        latitude: 42.9825,
        longitude: 47.5010,
      ),
      const NetworkNodeModel(
        backendId: 5,
        localUuid: 'n-off',
        nodeType: NetworkNodeType.buildingEntry,
        name: 'Дом вне баланса',
        boilerHouseId: 10,
        locationId: 103,
        latitude: 42.9830,
        longitude: 47.5015,
      ),
    ];

    final segments = <PipeSegmentModel>[
      PipeSegmentModel(
        backendId: 50,
        localUuid: 'seg-main',
        startNodeId: 1,
        endNodeId: 2,
        startNodeLocalUuid: 'n-bh',
        endNodeLocalUuid: 'n-tk',
        boilerHouseId: 10,
        name: 'Магистраль К1 -> ТК-1',
        coordinates: const [LatLng(42.9800, 47.5000), LatLng(42.9810, 47.5000)],
        calculatedLengthM: 111.2,
        dnSupplyMm: 200,
        material: PipeMaterial.steelWelded,
        insulationType: InsulationType.ppuPe,
        layingMethod: LayingMethod.channelless,
        isDraft: false,
      ),
      PipeSegmentModel(
        backendId: 51,
        localUuid: 'seg-h1',
        startNodeId: 2,
        endNodeId: 3,
        startNodeLocalUuid: 'n-tk',
        endNodeLocalUuid: 'n-h1',
        boilerHouseId: 10,
        name: 'Ввод Дом 1',
        coordinates: const [LatLng(42.9810, 47.5000), LatLng(42.9820, 47.5000)],
        calculatedLengthM: 111.2,
        dnSupplyMm: 80,
        material: PipeMaterial.steelWelded,
        insulationType: InsulationType.mineralWool,
        layingMethod: LayingMethod.channel,
        isDraft: false,
      ),
      PipeSegmentModel(
        backendId: 52,
        localUuid: 'seg-h2',
        startNodeId: 2,
        endNodeId: 4,
        startNodeLocalUuid: 'n-tk',
        endNodeLocalUuid: 'n-h2',
        boilerHouseId: 10,
        name: 'Ввод Дом 2',
        coordinates: const [LatLng(42.9810, 47.5000), LatLng(42.9825, 47.5010)],
        calculatedLengthM: 185.0,
        dnSupplyMm: 80,
        material: PipeMaterial.pexFlex,
        insulationType: InsulationType.ppuPe,
        layingMethod: LayingMethod.channelless,
        isDraft: false,
      ),
      PipeSegmentModel(
        backendId: 53,
        localUuid: 'seg-off',
        startNodeId: 2,
        endNodeId: 5,
        startNodeLocalUuid: 'n-tk',
        endNodeLocalUuid: 'n-off',
        boilerHouseId: 10,
        name: 'Ввод снятый',
        coordinates: const [LatLng(42.9810, 47.5000), LatLng(42.9830, 47.5015)],
        calculatedLengthM: 220.0,
        dnSupplyMm: 50,
        isDraft: false,
      ),
    ];

    final locations = <SavedLocationResponse>[
      SavedLocationResponse(
        id: 101,
        name: 'ул. Ленина, 10',
        latitude: 42.9820,
        longitude: 47.5000,
        userId: 1,
        boilerHouseId: 10,
        residentsCount: 180,
        createdAt: '2026-01-01T00:00:00Z',
      ),
      SavedLocationResponse(
        id: 102,
        name: 'ул. Ленина, 12',
        latitude: 42.9825,
        longitude: 47.5010,
        userId: 1,
        boilerHouseId: 10,
        residentsCount: 130,
        createdAt: '2026-01-01T00:00:00Z',
      ),
      SavedLocationResponse(
        id: 103,
        name: 'ул. Снятая, 99',
        latitude: 42.9830,
        longitude: 47.5015,
        userId: 1,
        boilerHouseId: 10,
        residentsCount: 50,
        isOffBalance: true,
        createdAt: '2026-01-01T00:00:00Z',
      ),
    ];

    test('красная подсветка и маркер порыва ставятся ТОЛЬКО на аварийный сегмент', () {
      final polylines = buildHeatingNetworkPolylines(
        segments: segments,
        colorMode: NetworkColorMode.material,
        brightness: Brightness.light,
        emergencySegmentIds: const {50},
        emergencySegmentColorStatuses: const {50: 'full'},
      );

      // Первый сегмент (id=50) — красный #DC2626; остальные — штатные без красного!
      expect(polylines.first.color, HeatingNetworkPalette.emergencyFull);
      for (int i = 1; i < polylines.length; i++) {
        final hsv = HSVColor.fromColor(polylines[i].color);
        final isRed = hsv.saturation >= 0.35 && (hsv.hue <= 22.0 || hsv.hue >= 340.0);
        expect(isRed, isFalse);
      }

      IncidentResponse? tapped;
      final activeInc = IncidentResponse(
        id: 901,
        boilerHouseId: 10,
        title: 'Порыв магистрали',
        status: IncidentStatus.open,
        colorStatus: 'full',
        isScheduled: false,
        pipeSegmentId: 50,
        defectLatitude: 42.9806,
        defectLongitude: 47.5000,
      );
      final scheduledInc = IncidentResponse(
        id: 902,
        boilerHouseId: 10,
        title: 'Плановые работы',
        status: IncidentStatus.open,
        isScheduled: true,
        pipeSegmentId: 51,
      );
      final resolvedInc = IncidentResponse(
        id: 903,
        boilerHouseId: 10,
        title: 'Устранён',
        status: IncidentStatus.resolved,
        pipeSegmentId: 52,
      );

      final markers = buildEmergencyDefectMarkers(
        activeIncidents: [activeInc, scheduledInc, resolvedInc],
        segments: segments,
        nodes: nodes,
        onTapDefect: (inc) => tapped = inc,
      );

      // Только 1 активный незапланированный инцидент даёт маркер порыва
      expect(markers.length, 1);
      expect(markers.first.point.latitude, closeTo(42.9806, 1e-6));
      expect(markers.first.point.longitude, closeTo(47.5000, 1e-6));
      expect(tapped, isNull);

      // Если defectLatitude не задан — fallback на середину сегмента
      final fallbackPt = resolveIncidentDefectPoint(
        IncidentResponse(
          id: 904,
          boilerHouseId: 10,
          status: IncidentStatus.open,
          pipeSegmentId: 50,
        ),
        segments,
        nodes,
      );
      expect(fallbackPt, isNotNull);
      expect(fallbackPt!.latitude, closeTo(42.9805, 1e-4));
    });

    test('IncidentFormController: офлайн-BFS подбирает зависимые дома и отсекает isOffBalance', () async {
      final container = ProviderContainer(
        overrides: [
          isOfflineProvider.overrideWithValue(true),
        ],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(incidentFormControllerProvider(null).notifier);
      ctrl.applyNetworkPreset(
        boilerHouseId: 10,
        pipeSegmentId: 50,
        defectLatitude: 42.9805,
        defectLongitude: 47.5000,
      );

      final impact = await ctrl.pickDownstreamAffectedHouses(
        localNodes: nodes,
        localSegments: segments,
        localLocations: locations,
      );

      expect(impact, isNotNull);
      expect(impact!.affectedHouseIds, [101, 102]);
      expect(impact.totalResidents, 310);

      final st = container.read(incidentFormControllerProvider(null));
      expect(st.affectedHouseIds, {101, 102});
      expect(st.downstreamHousesCount, 2);
      expect(st.downstreamResidentsCount, 310);
      expect(st.downstreamSummary, contains('2 дома'));
      expect(st.downstreamSummary, contains('310 чел.'));
    });

    test('Ввод в сети не возвращает в инцидент отсутствующий или непривязанный дом', () async {
      final container = ProviderContainer(overrides: [isOfflineProvider.overrideWithValue(true)]);
      addTearDown(container.dispose);
      final ctrl = container.read(incidentFormControllerProvider(null).notifier);
      ctrl.applyNetworkPreset(boilerHouseId: 10, pipeSegmentId: 50);
      final impact = await ctrl.pickDownstreamAffectedHouses(
        localNodes: nodes,
        localSegments: segments,
        localLocations: [
          locations.first,
          SavedLocationResponse.fromJson({...locations[1].toJson(), 'boiler_house_id': null}),
          // Дом 103 уже отфильтрован поставщиком данных карты.
        ],
      );
      expect(impact!.affectedHouseIds, [101]);
      expect(impact.totalResidents, 180);
    });

    test('IncidentFormController: онлайн-подбор вызывает /downstream-impact', () async {
      final fakeSvc = _FakeHeatingNetworkService();
      final container = ProviderContainer(
        overrides: [
          isOfflineProvider.overrideWithValue(false),
          heatingNetworkServiceProvider.overrideWithValue(fakeSvc),
        ],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(incidentFormControllerProvider(null).notifier);
      ctrl.updatePipeSegment(50, defectLatitude: 42.9805, defectLongitude: 47.5000);

      final impact = await ctrl.pickDownstreamAffectedHouses(
        localNodes: nodes,
        localSegments: segments,
        localLocations: locations,
      );

      expect(fakeSvc.downstreamCalls, 1);
      expect(impact?.affectedHouseIds, [101, 102]);
      final st = container.read(incidentFormControllerProvider(null));
      expect(st.boilerHouseId, 10);
      expect(st.affectedHouseIds, {101, 102});
    });

    testWidgets('IncidentReportsScreen: отображает рейтинг аварийности за 3 года и переход на карту', (tester) async {
      int? focusedSegmentId;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            shiftsProvider.overrideWith((ref) async => const <ShiftInfo>[]),
            activeTemporaryRepairsProvider.overrideWith(
              (ref) async => const <TemporaryRepairItemModel>[],
            ),
            emergencySegmentsAnalyticsProvider(3).overrideWith(
              (ref) async => const [
                EmergencySegmentAnalyticsModel(
                  segmentId: 50,
                  localUuid: 'seg-main',
                  name: 'Магистраль К1 -> ТК-1',
                  boilerHouseId: 10,
                  boilerHouseAddress: 'Котельная Северная-6',
                  effectiveLengthM: 120.0,
                  singlePipeLengthM: 240.0,
                  dnSupplyMm: 200,
                  material: PipeMaterial.steelWelded,
                  insulationType: InsulationType.mineralWool,
                  layingMethod: LayingMethod.channel,
                  installYear: 1991,
                  wearPercent: 82,
                  incidentsCount: 3,
                  incidentsPer100m: 2.5,
                ),
              ],
            ),
          ],
          child: MaterialApp(
            home: IncidentReportsScreen(
              onFocusSegment: (id) => focusedSegmentId = id,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final cardTitle = find.text('Рейтинг аварийных участков (план перекладок)');
      await tester.scrollUntilVisible(
        cardTitle,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(cardTitle, findsOneWidget);
      expect(find.text('Магистраль К1 -> ТК-1'), findsOneWidget);
      expect(find.text('Кандидат на перекладку'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Магистраль К1 -> ТК-1'),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Магистраль К1 -> ТК-1'));
      await tester.pumpAndSettle();

      expect(focusedSegmentId, 50);
    });
  });
}
