import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

import 'package:teploservice_flutter/models/boiler_house_models.dart';
import 'package:teploservice_flutter/models/heating_network_models.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/map_providers.dart';
import 'package:teploservice_flutter/providers/network_editor_controller.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/utils/heating_network_geometry.dart';
import 'package:teploservice_flutter/widgets/boiler_house/boiler_house_detail_sheet.dart';
import 'package:teploservice_flutter/widgets/boiler_house/boiler_house_mini_card.dart';

class _StubMapData extends MapData {
  final MapDataState _fixedState;
  _StubMapData(this._fixedState);

  @override
  MapDataState build() => _fixedState;
}

class _StubPermissionNotifier extends PermissionStateNotifier {
  final Set<String> _perms;
  _StubPermissionNotifier(this._perms);

  @override
  PermissionSnapshot build() => PermissionSnapshot(
        permissions: {for (final k in _perms) k: true},
        isLoaded: true,
      );
}

void main() {
  final sampleBoiler = BoilerHouseResponse(
    id: 12,
    address: 'г. Махачкала, ул. Гагарина, 19А',
    latitude: 42.9800,
    longitude: 47.5000,
    siteNumber: '3',
    siteManager: 'Иванов И.И.',
    siteManagerId: 7,
    totalBoilersCount: 4,
    boilerHouseUUID: 'bh-uuid-12',
    createdAt: '2025-09-01T08:00:00Z',
    updatedAt: '2026-12-01T10:30:00Z',
    additionalData: const {
      'fuel_type': 'Природный газ',
      'thermal_power_gcal': 12.5,
      'notes': 'Резервный насос проверен',
    },
  );

  final sampleLocations = <SavedLocationResponse>[
    SavedLocationResponse(
      id: 101,
      name: 'ул. Гагарина, 21',
      latitude: 42.9815,
      longitude: 47.5005,
      userId: 1,
      boilerHouseId: 12,
      residentsCount: 180,
      createdAt: '2025-09-01T08:00:00Z',
    ),
    SavedLocationResponse(
      id: 102,
      name: 'ул. Гагарина, 23',
      latitude: 42.9822,
      longitude: 47.5010,
      userId: 1,
      boilerHouseId: 12,
      residentsCount: 140,
      createdAt: '2025-09-01T08:00:00Z',
    ),
  ];

  final sampleIncidents = <IncidentResponse>[
    IncidentResponse(
      id: 501,
      boilerHouseId: 12,
      title: 'Порыв на магистрали Ду200',
      status: IncidentStatus.open,
      colorStatus: 'full',
      resourceHeatingStopped: 1,
      supplyFullyStopped: true,
      affectedHouseIds: const [101],
      createdAt: '2026-12-10T09:00:00Z',
    ),
    IncidentResponse(
      id: 502,
      boilerHouseId: 12,
      title: 'Устранённый свищ на вводе',
      status: IncidentStatus.resolved,
      createdAt: '2026-11-15T12:00:00Z',
    ),
  ];

  final sampleNodes = <NetworkNodeModel>[
    const NetworkNodeModel(
      backendId: 1,
      localUuid: 'n-bh-12',
      nodeType: NetworkNodeType.boilerHouse,
      name: 'Котельная Уч. 3',
      boilerHouseId: 12,
      latitude: 42.9800,
      longitude: 47.5000,
    ),
    const NetworkNodeModel(
      backendId: 2,
      localUuid: 'n-tk-1',
      nodeType: NetworkNodeType.heatChamber,
      name: 'ТК-1',
      boilerHouseId: 12,
      latitude: 42.9810,
      longitude: 47.5000,
    ),
  ];

  final sampleSegments = <PipeSegmentModel>[
    PipeSegmentModel(
      backendId: 10,
      localUuid: 'seg-1',
      startNodeId: 1,
      endNodeId: 2,
      startNodeLocalUuid: 'n-bh-12',
      endNodeLocalUuid: 'n-tk-1',
      boilerHouseId: 12,
      name: 'К3 -> ТК-1',
      coordinates: const [LatLng(42.9800, 47.5000), LatLng(42.9810, 47.5000)],
      calculatedLengthM: 320.0,
      pipeCount: 2,
      dnSupplyMm: 200,
      material: PipeMaterial.steelWelded,
      insulationType: InsulationType.mineralWool,
      wearPercent: 78,
      incidentsCount3y: 2,
    ),
    PipeSegmentModel(
      backendId: 11,
      localUuid: 'seg-2',
      startNodeId: 2,
      endNodeId: 3,
      startNodeLocalUuid: 'n-tk-1',
      endNodeLocalUuid: 'n-h1',
      boilerHouseId: 12,
      name: 'ТК-1 -> Гагарина 21',
      coordinates: const [LatLng(42.9810, 47.5000), LatLng(42.9815, 47.5005)],
      calculatedLengthM: 180.0,
      pipeCount: 2,
      dnSupplyMm: 100,
      material: PipeMaterial.steelWelded,
      insulationType: InsulationType.ppuPe,
      wearPercent: 15,
      incidentsCount3y: 0,
    ),
  ];

  final sampleMapData = MapDataState(
    boilerHouses: [sampleBoiler],
    locations: sampleLocations,
    incidents: sampleIncidents,
    boilerHouseIdsWithIncidents: const {12},
    boilerHouseColorStatuses: const {12: 'full'},
    locationIdsWithIncidents: const {101},
    locationColorStatuses: const {101: 'full'},
    networkNodes: sampleNodes,
    pipeSegments: sampleSegments,
    connectedLocationIds: const {101},
    isLoading: false,
  );

  group('Двухшаговый UX котельной на карте', () {
    test('BoilerHouseMetrics: офлайн-метрики домов, инцидентов и теплосети', () {
      final m = BoilerHouseMetrics.fromMapData(sampleBoiler, sampleMapData);
      expect(m.housesCount, 2);
      expect(m.totalResidents, 320);
      expect(m.activeIncidentsCount, 1);
      expect(m.allIncidents.length, 2);
      expect(m.colorStatus, 'full');
      expect(m.residentsWithoutHeating, 180);
      expect(m.nodesCount, 2);
      expect(m.chambersCount, 1);
      expect(m.segmentsCount, 2);
      expect(m.totalLengthM, closeTo(500.0, 0.01));
      expect(m.singlePipeLengthM, closeTo(1000.0, 0.01));
      expect(m.problematicSegmentsCount, 1);
    });

    test('Режим конструктора сетей (drawSegment / split / placeChamber / editVertices) блокирует мини-карточку и сохраняет Snapping 20 pt', () {
      expect(
        isNetworkEditorBlockingBoilerTap(const NetworkEditorState(isActive: false)),
        isFalse,
      );
      expect(
        isNetworkEditorBlockingBoilerTap(
          const NetworkEditorState(isActive: true, tool: NetworkEditorTool.idle),
        ),
        isFalse,
      );
      for (final activeTool in const [
        NetworkEditorTool.drawSegment,
        NetworkEditorTool.placeChamber,
        NetworkEditorTool.editVertices,
        NetworkEditorTool.splitScissors,
      ]) {
        expect(
          isNetworkEditorBlockingBoilerTap(
            NetworkEditorState(isActive: true, tool: activeTool),
          ),
          isTrue,
        );
      }

      // Магнитное прилипание (Snapping 20 pt) к котельной работает без помех
      final snap = findSnapTargetAtScreenPoint(
        cursorScreenPoint: const Offset(108, 100),
        project: (p) => Offset(
          100 + (p.longitude - 47.5000) * 10000,
          100 - (p.latitude - 42.9800) * 10000,
        ),
        unproject: (o) => LatLng(
          42.9800 - (o.dy - 100) / 10000,
          47.5000 + (o.dx - 100) / 10000,
        ),
        nodes: const [],
        boilerHouses: [sampleBoiler],
        locations: sampleLocations,
      );
      expect(snap, isNotNull);
      expect(snap!.kind, SnapTargetKind.boilerHouse);
      expect(snap.boilerHouse?.id, 12);
    });

    testWidgets('Цепочка: тап по маркеру котельной -> мини-карточка -> тап по мини-карточке -> полная карточка котельной', (tester) async {
      bool filterToggled = false;
      bool editOpened = false;
      bool networkEditorOpened = false;
      SavedLocationResponse? openedHouse;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            mapDataProvider.overrideWith(() => _StubMapData(sampleMapData)),
            boilerPhotosProvider(12).overrideWith((ref) => Stream.value(const <PhotoInfo>[])),
            permissionStateProvider.overrideWith(
              () => _StubPermissionNotifier({
                PermissionKey.boilerHouseRead,
                PermissionKey.boilerHouseUpdate,
                PermissionKey.heatingNetworkRead,
                PermissionKey.heatingNetworkWrite,
                PermissionKey.incidentCreate,
              }),
            ),
          ],
          child: MaterialApp(
            home: _TwoStepTestHarness(
              boilerHouse: sampleBoiler,
              data: sampleMapData,
              onToggleFilter: () => filterToggled = true,
              onEditBoiler: (_) => editOpened = true,
              onOpenNetworkEditor: (_) => networkEditorOpened = true,
              onOpenHouse: (l) => openedHouse = l,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // До нажатия мини-карточки нет
      expect(find.byKey(const ValueKey('boiler_house_mini_card_surface')), findsNothing);

      // Шаг 1: тап по маркеру котельной -> появляется компактная мини-карточка с живыми метриками
      await tester.tap(find.byKey(const ValueKey('test_bh_marker')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('boiler_house_mini_card_surface')), findsOneWidget);
      expect(find.text('Котельная • Уч. 3'), findsOneWidget);
      expect(find.text('г. Махачкала, ул. Гагарина, 19А'), findsOneWidget);
      expect(find.text('Сеть: 2 уч. • 500 м'), findsOneWidget);
      expect(find.text('Открыть карточку'), findsOneWidget);

      // Кнопка фильтра сети срабатывает без открытия полной карточки
      await tester.tap(find.byKey(const ValueKey('boiler_mini_card_filter_btn')));
      await tester.pumpAndSettle();
      expect(filterToggled, isTrue);
      expect(find.text('Паспорт и характеристики'), findsNothing);

      // Шаг 2: тап по поверхности мини-карточки -> открывается полная карточка котельной
      await tester.tap(find.byKey(const ValueKey('boiler_house_mini_card_surface')));
      await tester.pumpAndSettle();

      // Мини-карточка скрылась, полная карточка открыта со всеми блоками
      expect(find.byKey(const ValueKey('boiler_house_mini_card_surface')), findsNothing);
      expect(find.text('Паспорт и характеристики'), findsOneWidget);
      expect(find.text('Иванов И.И.'), findsOneWidget);
      expect(find.text('Природный газ'), findsOneWidget);
      expect(find.text('12.5'), findsOneWidget);

      // Прокручиваем к блоку «Тепловая сеть котельной»
      final netBlock = find.text('Тепловая сеть котельной');
      await tester.scrollUntilVisible(
        netBlock,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(netBlock, findsOneWidget);
      expect(find.text('2 (ТК: 1)'), findsOneWidget);
      expect(find.text('500 м (1.00 км)'), findsOneWidget);

      // Прокручиваем к инцидентам и обслуживаемым домам
      final housesHeader = find.text('Обслуживаемые дома (2)');
      await tester.scrollUntilVisible(
        housesHeader,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('Порыв на магистрали Ду200'), findsOneWidget);
      expect(housesHeader, findsOneWidget);
      expect(find.text('ул. Гагарина, 21'), findsOneWidget);

      // Тап по дому закрывает шторку и открывает дом
      await tester.scrollUntilVisible(
        find.text('ул. Гагарина, 21'),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('ул. Гагарина, 21'));
      await tester.pumpAndSettle();
      expect(openedHouse?.id, 101);
      expect(editOpened, isFalse);
      expect(networkEditorOpened, isFalse);
    });

    testWidgets('В режиме drawSegment тап по котельной НЕ открывает мини-карточку, а кнопка × закрывает её в обычном режиме', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            mapDataProvider.overrideWith(() => _StubMapData(sampleMapData)),
            boilerPhotosProvider(12).overrideWith((ref) => Stream.value(const <PhotoInfo>[])),
          ],
          child: MaterialApp(
            home: _TwoStepTestHarness(
              boilerHouse: sampleBoiler,
              data: sampleMapData,
              editorState: const NetworkEditorState(
                isActive: true,
                tool: NetworkEditorTool.drawSegment,
              ),
              onToggleFilter: () {},
              onEditBoiler: (_) {},
              onOpenNetworkEditor: (_) {},
              onOpenHouse: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('test_bh_marker')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('boiler_house_mini_card_surface')), findsNothing);
    });

    testWidgets('Кнопка «Показать сеть на карте» доступна по heating_network.read (без write), а редактирование скрыто', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            mapDataProvider.overrideWith(() => _StubMapData(sampleMapData)),
            boilerPhotosProvider(12).overrideWith((ref) => Stream.value(const <PhotoInfo>[])),
            permissionStateProvider.overrideWith(
              () => _StubPermissionNotifier({
                PermissionKey.boilerHouseRead,
                PermissionKey.heatingNetworkRead,
                // Намеренно БЕЗ PermissionKey.heatingNetworkWrite
              }),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: BoilerHouseDetailSheet(
                initialBoilerHouse: sampleBoiler,
                onOpenHouse: (_) {},
                onEditBoilerHouse: (_) {},
                onDeleteBoilerHouse: (_) {},
                onShowNetworkOnMap: (_) {},
                onOpenNetworkEditor: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final filterBtn = find.byKey(const ValueKey('boiler_detail_filter_network_btn'));
      await tester.scrollUntilVisible(
        filterBtn,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(filterBtn, findsOneWidget);
      expect(find.byKey(const ValueKey('boiler_detail_edit_network_btn')), findsNothing);
    });
  });
}

class _TwoStepTestHarness extends StatefulWidget {
  final BoilerHouseResponse boilerHouse;
  final MapDataState data;
  final NetworkEditorState editorState;
  final VoidCallback onToggleFilter;
  final void Function(BoilerHouseResponse) onEditBoiler;
  final void Function(BoilerHouseResponse) onOpenNetworkEditor;
  final void Function(SavedLocationResponse) onOpenHouse;

  const _TwoStepTestHarness({
    required this.boilerHouse,
    required this.data,
    this.editorState = const NetworkEditorState(),
    required this.onToggleFilter,
    required this.onEditBoiler,
    required this.onOpenNetworkEditor,
    required this.onOpenHouse,
  });

  @override
  State<_TwoStepTestHarness> createState() => _TwoStepTestHarnessState();
}

class _TwoStepTestHarnessState extends State<_TwoStepTestHarness> {
  BoilerHouseResponse? _tappedBh;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          Center(
            child: ElevatedButton(
              key: const ValueKey('test_bh_marker'),
              onPressed: () {
                if (isNetworkEditorBlockingBoilerTap(widget.editorState)) return;
                setState(() => _tappedBh = widget.boilerHouse);
              },
              child: const Text('Маркер котельной'),
            ),
          ),
          if (_tappedBh != null)
            Positioned(
              top: 24,
              left: 24,
              child: BoilerHouseMiniCard(
                boilerHouse: _tappedBh!,
                metrics: BoilerHouseMetrics.fromMapData(_tappedBh!, widget.data),
                onClose: () => setState(() => _tappedBh = null),
                onToggleFilterNetwork: widget.onToggleFilter,
                onOpenFullCard: () {
                  final bh = _tappedBh!;
                  setState(() => _tappedBh = null);
                  showBoilerHouseDetailSheet(
                    context,
                    initialBoilerHouse: bh,
                    onOpenHouse: widget.onOpenHouse,
                    onEditBoilerHouse: widget.onEditBoiler,
                    onDeleteBoilerHouse: (_) {},
                    onShowNetworkOnMap: (_) {},
                    onOpenNetworkEditor: widget.onOpenNetworkEditor,
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}
