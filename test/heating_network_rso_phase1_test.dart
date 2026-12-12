/// Тесты Фазы 1 расширения ГИС теплосетей (РСО v2) — Flutter Web-совместимые (без нативного IO):
/// 1. Офлайн-BFS: задвижки ТК с привязкой к конкретной ветке в 3-лучевой ТК + legacy fallback.
/// 2. Офлайн-BFS: разделение контуров (Отопление / ГВС / 4-трубная совмещённая).
/// 3. Локальный разрез (`splitSegmentOffline`): перепривязка задвижек в `startNode` и `endNode`.
/// 4. Инкрементальная миграция Drift v25 -> v26 (сохранение существующих данных + новые колонки).
/// 5. Слой временных ремонтов (хомутов ОЗП): янтарный цвет `#F59E0B` (НЕ красный!), фильтр по зуму/контуру.
/// 6. Виджет-тесты: `NetworkLegendPill`, `PipeSegmentSheet`, `NetworkNodeSheet`, `TemporaryRepairMiniCard`.
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/heating_network_models.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/utils/heating_network_geometry.dart';
import 'package:teploservice_flutter/utils/heating_network_styles.dart';
import 'package:teploservice_flutter/widgets/heating_network/network_legend_pill.dart';
import 'package:teploservice_flutter/widgets/heating_network/network_map_layers.dart';
import 'package:teploservice_flutter/widgets/heating_network/network_node_sheet.dart';
import 'package:teploservice_flutter/widgets/heating_network/pipe_segment_sheet.dart';
import 'package:teploservice_flutter/widgets/heating_network/temporary_repair_mini_card.dart';

void main() {
  group('Фаза 1 (РСО v2): Офлайн-BFS — задвижки по веткам и контуры', () {
    test('3-лучевая ТК: закрытая задвижка на Ветке 1 не перекрывает Ветки 2 и 3 + legacy fallback', () {
      const nBh = NetworkNodeModel(
        backendId: 1,
        localUuid: 'n-bh',
        nodeType: NetworkNodeType.boilerHouse,
        boilerHouseId: 1,
        name: 'Котельная №1',
        latitude: 42.980,
        longitude: 47.500,
      );
      const nH1 = NetworkNodeModel(
        backendId: 3,
        localUuid: 'n-h1',
        nodeType: NetworkNodeType.buildingEntry,
        name: 'Дом 1',
        locationId: 101,
        latitude: 42.982,
        longitude: 47.501,
      );
      const nH2 = NetworkNodeModel(
        backendId: 4,
        localUuid: 'n-h2',
        nodeType: NetworkNodeType.buildingEntry,
        name: 'Дом 2',
        locationId: 102,
        latitude: 42.982,
        longitude: 47.502,
      );
      const nH3 = NetworkNodeModel(
        backendId: 5,
        localUuid: 'n-h3',
        nodeType: NetworkNodeType.buildingEntry,
        name: 'Дом 3',
        locationId: 103,
        latitude: 42.982,
        longitude: 47.503,
      );

      const nTkScoped = NetworkNodeModel(
        backendId: 2,
        localUuid: 'n-tk',
        nodeType: NetworkNodeType.heatChamber,
        name: 'ТК-1',
        latitude: 42.981,
        longitude: 47.500,
        valves: [
          ValveItem(
            id: 'v-b1',
            type: ValveType.gateValve,
            dnMm: 100,
            state: ValveState.holds,
            isOpen: false,
            pipeSegmentId: 11,
            pipeSegmentLocalUuid: 'seg-b1',
            lineRole: ValveLineRole.both,
          ),
        ],
      );

      final segs = <PipeSegmentModel>[
        const PipeSegmentModel(
          backendId: 10,
          localUuid: 'seg-trunk',
          startNodeLocalUuid: 'n-bh',
          endNodeLocalUuid: 'n-tk',
          coordinates: [LatLng(42.980, 47.500), LatLng(42.981, 47.500)],
          calculatedLengthM: 110,
        ),
        const PipeSegmentModel(
          backendId: 11,
          localUuid: 'seg-b1',
          startNodeLocalUuid: 'n-tk',
          endNodeLocalUuid: 'n-h1',
          coordinates: [LatLng(42.981, 47.500), LatLng(42.982, 47.501)],
          calculatedLengthM: 120,
        ),
        const PipeSegmentModel(
          backendId: 12,
          localUuid: 'seg-b2',
          startNodeLocalUuid: 'n-tk',
          endNodeLocalUuid: 'n-h2',
          coordinates: [LatLng(42.981, 47.500), LatLng(42.982, 47.502)],
          calculatedLengthM: 140,
        ),
        const PipeSegmentModel(
          backendId: 13,
          localUuid: 'seg-b3',
          startNodeLocalUuid: 'n-tk',
          endNodeLocalUuid: 'n-h3',
          coordinates: [LatLng(42.981, 47.500), LatLng(42.982, 47.503)],
          calculatedLengthM: 160,
        ),
      ];

      final nodes = [nBh, nTkScoped, nH1, nH2, nH3];

      // Порыв на магистрали: Дом 1 уже перекрыт задвижкой на своей ветке, теряют питание Дома 2 и 3
      final resTrunk = findDownstreamImpactLocal(
        nodes: nodes,
        segments: segs,
        pipeSegmentLocalUuid: 'seg-trunk',
        respectClosedValves: true,
      );
      expect(resTrunk.hasSource, isTrue);
      expect(resTrunk.houseIds, equals([102, 103]));
      expect(resTrunk.blockedSegmentUuids, equals(['seg-b1']));

      // Порыв на Ветке 2: страдает только Дом 2
      final resB2 = findDownstreamImpactLocal(
        nodes: nodes,
        segments: segs,
        pipeSegmentLocalUuid: 'seg-b2',
        respectClosedValves: true,
      );
      expect(resB2.houseIds, equals([102]));

      // Legacy fallback: задвижка без привязки к ветке перекрывает всю ТК
      final nTkLegacy = nTkScoped.copyWith(
        valves: const [
          ValveItem(
            id: 'v-legacy',
            type: ValveType.gateValve,
            dnMm: 200,
            state: ValveState.holds,
            isOpen: false,
          ),
        ],
      );
      final resLegacy = findDownstreamImpactLocal(
        nodes: [nBh, nTkLegacy, nH1, nH2, nH3],
        segments: segs,
        pipeSegmentLocalUuid: 'seg-trunk',
        respectClosedValves: true,
      );
      expect(resLegacy.houseIds, isEmpty);
    });

    test('Разделение контуров Отопление / ГВС / 4-трубная в офлайн-BFS', () {
      const nodes = [
        NetworkNodeModel(
          localUuid: 'n-bh',
          nodeType: NetworkNodeType.boilerHouse,
          boilerHouseId: 1,
          latitude: 42.980,
          longitude: 47.500,
        ),
        NetworkNodeModel(
          localUuid: 'n-tk',
          nodeType: NetworkNodeType.heatChamber,
          latitude: 42.981,
          longitude: 47.500,
        ),
        NetworkNodeModel(
          localUuid: 'n-h-heat',
          nodeType: NetworkNodeType.buildingEntry,
          locationId: 201,
          latitude: 42.982,
          longitude: 47.501,
        ),
        NetworkNodeModel(
          localUuid: 'n-h-dhw',
          nodeType: NetworkNodeType.buildingEntry,
          locationId: 202,
          latitude: 42.982,
          longitude: 47.502,
        ),
        NetworkNodeModel(
          localUuid: 'n-h-both',
          nodeType: NetworkNodeType.buildingEntry,
          locationId: 203,
          latitude: 42.982,
          longitude: 47.503,
        ),
      ];

      const segs = [
        PipeSegmentModel(
          localUuid: 's-trunk',
          startNodeLocalUuid: 'n-bh',
          endNodeLocalUuid: 'n-tk',
          coordinates: [LatLng(42.980, 47.500), LatLng(42.981, 47.500)],
          calculatedLengthM: 100,
          contour: PipeContour.combined,
          pipeCount: 4,
          dnSupplyMm: 200,
          dhwDnSupplyMm: 100,
        ),
        PipeSegmentModel(
          localUuid: 's-heat',
          startNodeLocalUuid: 'n-tk',
          endNodeLocalUuid: 'n-h-heat',
          coordinates: [LatLng(42.981, 47.500), LatLng(42.982, 47.501)],
          calculatedLengthM: 80,
          contour: PipeContour.heating,
        ),
        PipeSegmentModel(
          localUuid: 's-dhw',
          startNodeLocalUuid: 'n-tk',
          endNodeLocalUuid: 'n-h-dhw',
          coordinates: [LatLng(42.981, 47.500), LatLng(42.982, 47.502)],
          calculatedLengthM: 80,
          contour: PipeContour.dhw,
        ),
        PipeSegmentModel(
          localUuid: 's-both',
          startNodeLocalUuid: 'n-tk',
          endNodeLocalUuid: 'n-h-both',
          coordinates: [LatLng(42.981, 47.500), LatLng(42.982, 47.503)],
          calculatedLengthM: 80,
          contour: PipeContour.combined,
          pipeCount: 4,
        ),
      ];

      final dhwRes = findDownstreamImpactLocal(
        nodes: nodes,
        segments: segs,
        pipeSegmentLocalUuid: 's-trunk',
        contour: PipeContour.dhw,
      );
      expect(dhwRes.houseIds, equals([202, 203]));

      final heatRes = findDownstreamImpactLocal(
        nodes: nodes,
        segments: segs,
        pipeSegmentLocalUuid: 's-trunk',
        contour: PipeContour.heating,
      );
      expect(heatRes.houseIds, equals([201, 203]));

      // Запрос ГВС на чисто отопительном сегменте → 0 домов
      final mismatch = findDownstreamImpactLocal(
        nodes: nodes,
        segments: segs,
        pipeSegmentLocalUuid: 's-heat',
        contour: PipeContour.dhw,
      );
      expect(mismatch.houseIds, isEmpty);
    });
  });

  group('Фаза 1 (РСО v2): Drift v25 -> v26 и перепривязка задвижек при offline split', () {
    test('splitSegmentOffline перепривязывает задвижки в startNode и endNode на дочерние сегменты', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = SyncRepository(db);

      const segUuid = 'seg-parent-uuid';
      const tk1 = NetworkNodeModel(
        localUuid: 'tk-1',
        nodeType: NetworkNodeType.heatChamber,
        name: 'ТК-1',
        latitude: 42.9800,
        longitude: 47.5000,
        valves: [
          ValveItem(
            id: 'v1',
            type: ValveType.gateValve,
            dnMm: 150,
            pipeSegmentLocalUuid: segUuid,
            lineRole: ValveLineRole.both,
          ),
        ],
      );
      const tk2 = NetworkNodeModel(
        localUuid: 'tk-2',
        nodeType: NetworkNodeType.heatChamber,
        name: 'ТК-2',
        latitude: 42.9820,
        longitude: 47.5000,
        valves: [
          ValveItem(
            id: 'v2',
            type: ValveType.ballValve,
            dnMm: 150,
            isOpen: false,
            pipeSegmentLocalUuid: segUuid,
            lineRole: ValveLineRole.supply,
          ),
        ],
      );
      const seg = PipeSegmentModel(
        localUuid: segUuid,
        startNodeLocalUuid: 'tk-1',
        endNodeLocalUuid: 'tk-2',
        name: 'ТК-1 → ТК-2',
        coordinates: [LatLng(42.9800, 47.5000), LatLng(42.9820, 47.5000)],
        calculatedLengthM: 222.0,
        contour: PipeContour.combined,
        pipeCount: 4,
        dnSupplyMm: 150,
        dhwDnSupplyMm: 80,
      );

      await repo.saveLocalNetworkMutation(
        upsertNodes: const [tk1, tk2],
        upsertSegments: const [seg],
      );

      final splitRes = await repo.splitSegmentOffline(
        segment: seg,
        cutPoints: const [LatLng(42.9810, 47.5000)],
      );
      expect(splitRes.createdSegments.length, 2);
      expect(splitRes.createdSegments.first.contour, PipeContour.combined);
      expect(splitRes.createdSegments.first.dhwDnSupplyMm, 80);

      final nodesAfter = await repo.getActiveNetworkNodes();
      final tk1Fresh = nodesAfter.firstWhere((n) => n.localUuid == 'tk-1');
      final tk2Fresh = nodesAfter.firstWhere((n) => n.localUuid == 'tk-2');
      expect(tk1Fresh.valves.single.pipeSegmentLocalUuid, splitRes.createdSegments.first.localUuid);
      expect(tk2Fresh.valves.single.pipeSegmentLocalUuid, splitRes.createdSegments.last.localUuid);
    });

    test('Инкрементальная миграция Drift v25 -> v26 сохраняет данные и добавляет колонки контура/хомутов', () async {
      final executor = NativeDatabase.memory(
        setup: (rawDb) {
          rawDb.execute('''
            CREATE TABLE boiler_houses (
              backend_id INTEGER PRIMARY KEY NOT NULL,
              name TEXT,
              latitude REAL DEFAULT 0.0,
              longitude REAL DEFAULT 0.0,
              updated_at INTEGER,
              total_boilers_count INTEGER DEFAULT 1
            );
          ''');
          rawDb.execute("INSERT INTO boiler_houses (backend_id, name) VALUES (1, 'Котельная v25');");

          rawDb.execute('''
            CREATE TABLE incidents (
              backend_id INTEGER PRIMARY KEY NOT NULL,
              type TEXT,
              status TEXT,
              boiler_house_id INTEGER,
              pipe_segment_id INTEGER,
              network_node_id INTEGER,
              defect_latitude REAL,
              defect_longitude REAL
            );
          ''');
          rawDb.execute("INSERT INTO incidents (backend_id, type, status, boiler_house_id) VALUES (7, 'Порыв v25', 'open', 1);");

          rawDb.execute('''
            CREATE TABLE network_nodes (
              local_uuid TEXT PRIMARY KEY NOT NULL,
              backend_id INTEGER,
              node_type TEXT NOT NULL,
              name TEXT,
              boiler_house_id INTEGER,
              location_id INTEGER,
              latitude REAL NOT NULL,
              longitude REAL NOT NULL,
              valves_json TEXT NOT NULL DEFAULT '[]',
              equipment_json TEXT NOT NULL DEFAULT '{}',
              condition TEXT,
              notes TEXT,
              photos_count INTEGER NOT NULL DEFAULT 0,
              sync_status TEXT NOT NULL DEFAULT 'synced',
              created_at TEXT,
              updated_at TEXT,
              is_deleted INTEGER NOT NULL DEFAULT 0
            );
          ''');
          rawDb.execute('''
            CREATE TABLE pipe_segments (
              local_uuid TEXT PRIMARY KEY NOT NULL,
              backend_id INTEGER,
              boiler_house_id INTEGER,
              start_node_id INTEGER,
              end_node_id INTEGER,
              parent_segment_id INTEGER,
              parent_segment_local_uuid TEXT,
              start_node_local_uuid TEXT NOT NULL,
              end_node_local_uuid TEXT NOT NULL,
              name TEXT,
              coordinates_json TEXT NOT NULL,
              calculated_length_m REAL NOT NULL DEFAULT 0.0,
              manual_length_m REAL,
              network_role TEXT NOT NULL DEFAULT 'distribution',
              pipe_count INTEGER NOT NULL DEFAULT 2,
              dn_supply_mm INTEGER,
              dn_return_mm INTEGER,
              wall_thickness_mm REAL,
              material TEXT,
              insulation_type TEXT,
              laying_method TEXT NOT NULL DEFAULT 'channelless',
              has_odk TEXT NOT NULL DEFAULT 'none',
              depth_m REAL,
              surface_type TEXT,
              install_year INTEGER,
              overhaul_year INTEGER,
              condition_status TEXT,
              wear_percent INTEGER,
              pressure_class TEXT,
              temp_schedule TEXT,
              owner_balance TEXT,
              is_draft INTEGER NOT NULL DEFAULT 0,
              notes TEXT,
              photos_count INTEGER NOT NULL DEFAULT 0,
              incidents_count3y INTEGER NOT NULL DEFAULT 0,
              sync_status TEXT NOT NULL DEFAULT 'synced',
              created_at TEXT,
              updated_at TEXT,
              is_deleted INTEGER NOT NULL DEFAULT 0
            );
          ''');
          rawDb.execute('''
            INSERT INTO pipe_segments (local_uuid, start_node_local_uuid, end_node_local_uuid, name, coordinates_json)
            VALUES ('seg-v25', 'n1', 'n2', 'Трасса v25', '[[42.98,47.50],[42.981,47.501]]');
          ''');
          rawDb.execute('''
            CREATE TABLE pending_changes (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              action_type TEXT NOT NULL,
              created_at INTEGER NOT NULL,
              entity_id INTEGER DEFAULT 0,
              entity_type TEXT NOT NULL,
              payload BLOB,
              priority INTEGER DEFAULT 1,
              retry_count INTEGER DEFAULT 0,
              sync_status TEXT NOT NULL DEFAULT 'pending',
              last_error TEXT,
              last_attempt_at INTEGER
            );
          ''');
          rawDb.execute('''
            CREATE TABLE offline_outbox (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              organization_id INTEGER NOT NULL DEFAULT 0,
              user_id INTEGER NOT NULL DEFAULT 0,
              idempotency_key TEXT NOT NULL UNIQUE,
              operation_type TEXT NOT NULL,
              title TEXT NOT NULL,
              endpoint TEXT NOT NULL,
              method TEXT NOT NULL DEFAULT 'POST',
              payload_json TEXT NOT NULL,
              status TEXT NOT NULL DEFAULT 'pending',
              retry_count INTEGER NOT NULL DEFAULT 0,
              last_error_ru TEXT,
              client_created_at INTEGER NOT NULL,
              next_retry_at INTEGER,
              updated_at INTEGER NOT NULL,
              doc_id INTEGER,
              amount REAL,
              account_number TEXT
            );
          ''');
          rawDb.execute('PRAGMA user_version = 25;');
        },
      );

      final db = AppDatabase.forTesting(executor);
      addTearDown(db.close);

      final repo = SyncRepository(db);
      final segs = await repo.getActivePipeSegments();
      expect(segs.length, 1);
      expect(segs.single.name, 'Трасса v25');
      expect(segs.single.contour, PipeContour.heating);
      expect(segs.single.dhwDnSupplyMm, isNull);

      final incs = await db.select(db.incidents).get();
      expect(incs.length, 1);
      expect(incs.single.type, 'Порыв v25');
      expect(incs.single.isTemporaryRepair, isFalse);
      expect(incs.single.temporaryRepairType, isNull);

      // Запись новых полей контура и хомута после миграции
      await repo.saveLocalNetworkMutation(
        upsertSegments: [
          segs.single.copyWith(
            contour: PipeContour.combined,
            pipeCount: 4,
            dhwDnSupplyMm: 80,
            dhwMaterial: PipeMaterial.pexFlex,
          ),
        ],
      );
      final updatedSegs = await repo.getActivePipeSegments();
      expect(updatedSegs.single.contour, PipeContour.combined);
      expect(updatedSegs.single.dhwDnSupplyMm, 80);
      expect(updatedSegs.single.dhwMaterial, PipeMaterial.pexFlex);
    });
  });

  group('Фаза 1 (РСО v2): Слой хомутов (янтарный #F59E0B) и UI-виджеты', () {
    test('buildTemporaryRepairMarkers: янтарный цвет (НЕ красный!), фильтр по zoom и контуру', () {
      expect(HeatingNetworkPalette.temporaryRepairClamp, const Color(0xFFF59E0B));
      expect(
        HeatingNetworkPalette.temporaryRepairClamp,
        isNot(equals(HeatingNetworkPalette.emergencyFull)),
      );

      final segHeating = const PipeSegmentModel(
        backendId: 50,
        localUuid: 's-50',
        startNodeLocalUuid: 'n1',
        endNodeLocalUuid: 'n2',
        coordinates: [LatLng(42.980, 47.500), LatLng(42.981, 47.501)],
        calculatedLengthM: 120,
        contour: PipeContour.heating,
      );
      final clampActive = IncidentResponse(
        id: 1,
        title: 'Свищ — хомут',
        pipeSegmentId: 50,
        defectLatitude: 42.9805,
        defectLongitude: 47.5005,
        isTemporaryRepair: true,
        temporaryRepairType: 'clamp',
      );
      final clampResolved = IncidentResponse(
        id: 2,
        title: 'Переложено',
        pipeSegmentId: 50,
        defectLatitude: 42.9806,
        defectLongitude: 47.5006,
        isTemporaryRepair: true,
        temporaryRepairType: 'patch',
        temporaryRepairResolvedAt: '2026-12-10T10:00:00Z',
      );

      // На zoom < 13 скрыты
      expect(
        buildTemporaryRepairMarkers(
          incidents: [clampActive, clampResolved],
          segments: [segHeating],
          nodes: const [],
          currentZoom: 12.5,
          onTapClamp: (_) {},
        ),
        isEmpty,
      );

      // На zoom >= 13 виден только активный хомут
      final visibleMarkers = buildTemporaryRepairMarkers(
        incidents: [clampActive, clampResolved],
        segments: [segHeating],
        nodes: const [],
        currentZoom: 14.0,
        onTapClamp: (_) {},
      );
      expect(visibleMarkers.length, 1);

      // При фильтре ГВС хомут на отопительном участке скрыт
      final dhwFiltered = buildTemporaryRepairMarkers(
        incidents: [clampActive],
        segments: [segHeating],
        nodes: const [],
        currentZoom: 14.0,
        contourFilter: PipeContour.dhw,
        onTapClamp: (_) {},
      );
      expect(dhwFiltered, isEmpty);
    });

    testWidgets('NetworkLegendPill: переключение контура и тумблера хомутов ОЗП', (tester) async {
      PipeContour? pickedContour;
      bool toggledClamps = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: NetworkLegendPill(
                mode: NetworkColorMode.material,
                segmentsCount: 5,
                onModeChanged: (_) {},
                contourFilter: null,
                onContourFilterChanged: (c) => pickedContour = c,
                showTemporaryRepairs: true,
                onToggleTemporaryRepairs: () => toggledClamps = true,
                activeTemporaryRepairsCount: 3,
              ),
            ),
          ),
        ),
      );

      // Раскрываем легенду
      await tester.tap(find.text('Материал'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('legend_contour_dhw')), findsOneWidget);
      expect(find.text('Хомуты ОЗП (3)'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('legend_contour_dhw')));
      await tester.pumpAndSettle();
      expect(pickedContour, PipeContour.dhw);

      await tester.tap(find.byKey(const ValueKey('legend_toggle_temp_repairs')));
      await tester.pumpAndSettle();
      expect(toggledClamps, isTrue);
    });

    testWidgets('PipeSegmentSheet: выбор 4-трубного контура открывает блок ГВС + бейдж хомутов', (tester) async {
      const seg = PipeSegmentModel(
        localUuid: 's-ui',
        startNodeLocalUuid: 'n1',
        endNodeLocalUuid: 'n2',
        name: 'ТК-1 → ТК-2',
        coordinates: [LatLng(42.980, 47.500), LatLng(42.981, 47.501)],
        calculatedLengthM: 120,
        dnSupplyMm: 150,
      );

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: PipeSegmentSheet(
                segment: seg,
                canWrite: true,
                isNewSegment: true,
                activeTemporaryRepairsCount: 2,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('segment_sheet_clamps_badge')), findsOneWidget);
      expect(find.byKey(const ValueKey('segment_dhw_specs_box')), findsNothing);

      final combinedChip = find.byKey(const ValueKey('segment_contour_combined'));
      await tester.scrollUntilVisible(
        combinedChip,
        160,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(combinedChip);
      await tester.pumpAndSettle();

      final dhwBox = find.byKey(const ValueKey('segment_dhw_specs_box'));
      await tester.scrollUntilVisible(
        dhwBox,
        160,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(dhwBox, findsOneWidget);
    });

    testWidgets('NetworkNodeSheet: выбор ветки для задвижки в ТК', (tester) async {
      const tk = NetworkNodeModel(
        localUuid: 'tk-ui',
        nodeType: NetworkNodeType.heatChamber,
        name: 'ТК-5',
        latitude: 42.981,
        longitude: 47.500,
      );
      const houseNode = NetworkNodeModel(
        localUuid: 'h-12',
        nodeType: NetworkNodeType.buildingEntry,
        name: 'ул. Ленина 12',
        latitude: 42.982,
        longitude: 47.501,
      );
      const branch = PipeSegmentModel(
        localUuid: 'seg-lenina-12',
        startNodeLocalUuid: 'tk-ui',
        endNodeLocalUuid: 'h-12',
        coordinates: [LatLng(42.981, 47.500), LatLng(42.982, 47.501)],
        calculatedLengthM: 90,
        dnSupplyMm: 100,
      );

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: NetworkNodeSheet(
                node: tk,
                canWrite: true,
                adjacentSegments: [branch],
                allNodes: [tk, houseNode],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final addValveBtn = find.text('Задвижка');
      await tester.ensureVisible(addValveBtn);
      await tester.tap(addValveBtn);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('valve_branch_dropdown')), findsOneWidget);
    });

    testWidgets('TemporaryRepairMiniCard: отображает данные хомута и вызывает resolve', (tester) async {
      bool opened = false;
      bool resolved = false;
      final inc = IncidentResponse(
        id: 42,
        title: 'Свищ на вводе',
        createdAt: '2026-12-01T08:00:00Z',
        pipeSegmentId: 50,
        isTemporaryRepair: true,
        temporaryRepairType: 'clamp',
      );
      const seg = PipeSegmentModel(
        backendId: 50,
        localUuid: 's-50',
        startNodeLocalUuid: 'n1',
        endNodeLocalUuid: 'n2',
        name: 'ТК-3 → Дом 7',
        coordinates: [LatLng(42.980, 47.500), LatLng(42.981, 47.501)],
        calculatedLengthM: 60,
        dnSupplyMm: 100,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: TemporaryRepairMiniCard(
                incident: inc,
                segment: seg,
                canResolve: true,
                onOpenIncident: () => opened = true,
                onResolveClamp: () => resolved = true,
                onClose: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Хомут'), findsOneWidget);
      expect(find.textContaining('Ду 100 мм'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('temp_repair_open_incident_btn')));
      expect(opened, isTrue);

      await tester.tap(find.byKey(const ValueKey('temp_repair_resolve_btn')));
      expect(resolved, isTrue);
    });
  });
}
