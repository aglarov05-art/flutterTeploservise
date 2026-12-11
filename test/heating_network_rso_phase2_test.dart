/// Тесты Фазы 2 (РСО v2 — Полевая инженерия, юридическая защита и контроль состояния):
/// 1. `metersToScreenPixels`: 3 м охранная зона (6 м ширина) — точное масштабирование по зуму и `cos(lat)`.
/// 2. Новые типы узлов (`ctp`, `pns`, `fixed_support`, `compensator`) + глифы без красного цвета.
/// 3. Паспорт футляров, опасных пересечений, абрисов, границы БП/ЭО и `PipeInspectionModel` (остаток стенки %).
/// 4. Инкрементальная миграция Drift `v26 → v27` с сохранением существующего кэша + таблица `pipe_inspections_local`.
/// 5. Виджет-тесты: `NetworkLegendPill` (охранная зона 3 м), `NetworkNodeSheet` (компенсатор, абрис, БП/ЭО),
///    `PipeSegmentSheet` (футляр, пересечения газ/кабель, журнал опрессовок/шурфовок), `PipeSegmentMiniCard`.
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/heating_network_models.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/utils/heating_network_geometry.dart';
import 'package:teploservice_flutter/utils/heating_network_styles.dart';
import 'package:teploservice_flutter/widgets/heating_network/network_legend_pill.dart';
import 'package:teploservice_flutter/widgets/heating_network/network_map_layers.dart';
import 'package:teploservice_flutter/widgets/heating_network/network_node_sheet.dart';
import 'package:teploservice_flutter/widgets/heating_network/pipe_segment_mini_card.dart';
import 'package:teploservice_flutter/widgets/heating_network/pipe_segment_sheet.dart';

void main() {
  group('Фаза 2 (РСО v2): Охранная зона 3 м (metersToScreenPixels)', () {
    test('Точно удваивает ширину в пикселях на каждый +1 уровень зума и учитывает cos(lat)', () {
      // 3 м влево + 3 м вправо = 6.0 м реальной ширины
      final pxZ15Eq = metersToScreenPixels(meters: 6.0, latitudeDeg: 0.0, zoom: 15.0);
      final pxZ16Eq = metersToScreenPixels(meters: 6.0, latitudeDeg: 0.0, zoom: 16.0);
      final pxZ17Eq = metersToScreenPixels(meters: 6.0, latitudeDeg: 0.0, zoom: 17.0);

      expect(pxZ16Eq / pxZ15Eq, closeTo(2.0, 1e-6));
      expect(pxZ17Eq / pxZ16Eq, closeTo(2.0, 1e-6));

      // На широте 60° cos(60°) = 0.5 -> пикселей на метр ровно в 2 раза больше, чем на экваторе
      final pxZ16Lat60 = metersToScreenPixels(meters: 6.0, latitudeDeg: 60.0, zoom: 16.0);
      expect(pxZ16Lat60 / pxZ16Eq, closeTo(2.0, 1e-6));

      // На широте Махачкалы (~43°) при zoom 17: ~6.9 px
      final pxMakhachkala = metersToScreenPixels(meters: 6.0, latitudeDeg: 42.98, zoom: 17.0);
      expect(pxMakhachkala, greaterThan(5.0));
      expect(pxMakhachkala, lessThan(10.0));

      // Граничный случай: <= 0 метров возвращает 0
      expect(metersToScreenPixels(meters: 0.0, latitudeDeg: 43.0, zoom: 16.0), 0.0);
      expect(metersToScreenPixels(meters: -3.0, latitudeDeg: 43.0, zoom: 16.0), 0.0);
    });
  });

  group('Фаза 2 (РСО v2): Новые типы узлов, футляры, пересечения и проверки (модели и глифы)', () {
    test('Сериализация NetworkNodeModel: ЦТП, ПНС, НО, Компенсатор, Абрис и Граница БП/ЭО', () {
      const node = NetworkNodeModel(
        backendId: 101,
        localUuid: 'node-comp-1',
        nodeType: NetworkNodeType.compensator,
        name: 'К-1',
        latitude: 42.981,
        longitude: 47.501,
        equipment: NodeEquipment(
          compensatorType: CompensatorType.gland,
          lastServiceDate: '2026-09-15',
        ),
        abris: [
          AbrisItem(reference: 'Угол дома Ленина 12', distanceM: 4.5, note: 'от южного угла'),
          AbrisItem(reference: 'Опора ЛЭП №7', distanceM: 6.2),
        ],
        abrisNotes: 'Люк под газоном, искать щупом зимой',
        balanceBoundaryPoint: 'Наружная стена МКД, фланец вводной задвижки',
        balanceActsCount: 2,
      );

      final wire = node.toBatchJson();
      expect(wire['node_type'], 'compensator');
      expect((wire['equipment_data'] as Map)['compensator_type'], 'gland');
      expect((wire['equipment_data'] as Map)['last_service_date'], '2026-09-15');
      expect((wire['abris_data'] as List).length, 2);
      expect(wire['abris_notes'], 'Люк под газоном, искать щупом зимой');
      expect(wire['balance_boundary_point'], 'Наружная стена МКД, фланец вводной задвижки');

      final parsed = NetworkNodeModel.fromJson({
        ...wire,
        'id': 101,
        'balance_acts_count': 2,
      });
      expect(parsed.nodeType, NetworkNodeType.compensator);
      expect(parsed.equipment.compensatorType, CompensatorType.gland);
      expect(parsed.equipment.lastServiceDate, '2026-09-15');
      expect(parsed.abris.length, 2);
      expect(parsed.abris.first.distanceM, 4.5);
      expect(parsed.balanceBoundaryPoint, 'Наружная стена МКД, фланец вводной задвижки');
      expect(parsed.balanceActsCount, 2);
    });

    test('buildHeatingNetworkNodeMarkers: строит глифы ЦТП, ПНС, НО, Компенсатор с zoom-фильтрацией', () {
      const nodes = [
        NetworkNodeModel(
          localUuid: 'n-ctp',
          nodeType: NetworkNodeType.ctp,
          name: 'ЦТП-1',
          latitude: 42.980,
          longitude: 47.500,
        ),
        NetworkNodeModel(
          localUuid: 'n-pns',
          nodeType: NetworkNodeType.pns,
          name: 'ПНС-2',
          latitude: 42.981,
          longitude: 47.501,
        ),
        NetworkNodeModel(
          localUuid: 'n-no',
          nodeType: NetworkNodeType.fixedSupport,
          name: 'НО-3',
          latitude: 42.982,
          longitude: 47.502,
        ),
        NetworkNodeModel(
          localUuid: 'n-comp',
          nodeType: NetworkNodeType.compensator,
          name: 'К-4',
          latitude: 42.983,
          longitude: 47.503,
        ),
      ];

      // На zoom 13.0 видны ЦТП и ПНС, мелкие НО и Компенсатор скрыты до zoom >= 14.5
      final markersZ13 = buildHeatingNetworkNodeMarkers(
        nodes: nodes,
        currentZoom: 13.0,
        brightness: Brightness.light,
      );
      expect(markersZ13.length, 2);

      // На zoom 15.0 видны все 4 узла
      final markersZ15 = buildHeatingNetworkNodeMarkers(
        nodes: nodes,
        currentZoom: 15.0,
        brightness: Brightness.light,
      );
      expect(markersZ15.length, 4);

      // Цвета всех новых глифов строго НЕ красные (#DC2626)
      const glyphColors = [
        HeatingNetworkPalette.steelPpm,
        HeatingNetworkPalette.stainlessOrPp,
        HeatingNetworkPalette.steelBare,
        HeatingNetworkPalette.steelPpuOc,
      ];
      for (final c in glyphColors) {
        expect(c, isNot(equals(HeatingNetworkPalette.emergencyFull)));
      }
    });

    test('PipeSegmentModel (футляр/пересечения) и PipeInspectionModel (остаток стенки %)', () {
      const seg = PipeSegmentModel(
        localUuid: 'seg-casing-1',
        startNodeLocalUuid: 'n1',
        endNodeLocalUuid: 'n2',
        coordinates: [LatLng(42.980, 47.500), LatLng(42.981, 47.501)],
        calculatedLengthM: 80.0,
        wallThicknessMm: 5.0,
        hasCasing: true,
        casingLengthM: 14.0,
        casingDiameterMm: 400,
        casingMaterial: CasingMaterial.steel,
        crossings: [
          CrossingItem(
            utilityType: CrossingUtilityType.powerCable,
            voltageOrDn: '10 кВ',
            note: 'Осторожно, бронекабель',
          ),
          CrossingItem(
            utilityType: CrossingUtilityType.water,
            voltageOrDn: 'Ду150',
          ),
        ],
      );

      expect(seg.hasHighRiskCrossings, isTrue);
      final wire = seg.toBatchJson();
      expect(wire['has_casing'], isTrue);
      expect(wire['casing_length_m'], 14.0);
      expect(wire['casing_diameter_mm'], 400);
      expect(wire['casing_material'], 'steel');
      expect((wire['crossings_data'] as List).length, 2);

      final parsed = PipeSegmentModel.fromJson(wire);
      expect(parsed.hasCasing, isTrue);
      expect(parsed.casingMaterial, CasingMaterial.steel);
      expect(parsed.crossings.length, 2);
      expect(parsed.crossings.first.utilityType, CrossingUtilityType.powerCable);
      expect(parsed.crossings.first.utilityType.isHighRisk, isTrue);
      expect(parsed.crossings.last.utilityType.isHighRisk, isFalse);

      // Расчёт остаточной толщины стенки в % от номинала 5.0 мм -> 3.5 мм = 70.0%
      const insp = PipeInspectionModel(
        localUuid: 'insp-1',
        inspectionType: PipeInspectionType.excavation,
        inspectedAt: '2026-10-12',
        result: PipeInspectionResult.passed,
        residualWallMm: 3.5,
        corrosionState: CorrosionState.surface,
      );
      expect(insp.effectiveResidualWallPercent(5.0), 70.0);
      expect(insp.effectiveResidualWallPercent(null), isNull);
      expect(insp.effectiveResidualWallPercent(0.0), isNull);

      // Если сервер уже прислал residualWallPercent — используется приоритетно
      const inspServerPct = PipeInspectionModel(
        localUuid: 'insp-2',
        inspectionType: PipeInspectionType.excavation,
        inspectedAt: '2026-10-12',
        residualWallMm: 3.5,
        residualWallPercent: 68.5,
      );
      expect(inspServerPct.effectiveResidualWallPercent(5.0), 68.5);
    });
  });

  group('Фаза 2 (РСО v2): Инкрементальная миграция Drift v26 → v27 и журнал проверок', () {
    test('Миграция v26 → v27 сохраняет кэш, добавляет колонки Фазы 2 и создаёт pipe_inspections_local', () async {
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
          rawDb.execute("INSERT INTO boiler_houses (backend_id, name) VALUES (1, 'Котельная v26');");

          rawDb.execute('''
            CREATE TABLE incidents (
              backend_id INTEGER PRIMARY KEY NOT NULL,
              type TEXT,
              status TEXT,
              boiler_house_id INTEGER,
              pipe_segment_id INTEGER,
              network_node_id INTEGER,
              defect_latitude REAL,
              defect_longitude REAL,
              is_temporary_repair INTEGER NOT NULL DEFAULT 0,
              temporary_repair_type TEXT,
              temporary_repair_resolved_at TEXT
            );
          ''');
          rawDb.execute("INSERT INTO incidents (backend_id, type, status, boiler_house_id) VALUES (9, 'Порыв v26', 'open', 1);");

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
            INSERT INTO network_nodes (local_uuid, backend_id, node_type, name, latitude, longitude)
            VALUES ('tk-v26', 10, 'heat_chamber', 'ТК-26', 42.980, 47.500);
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
              contour TEXT NOT NULL DEFAULT 'heating',
              pipe_count INTEGER NOT NULL DEFAULT 2,
              dn_supply_mm INTEGER,
              dn_return_mm INTEGER,
              dhw_dn_supply_mm INTEGER,
              dhw_dn_return_mm INTEGER,
              dhw_material TEXT,
              dhw_insulation_type TEXT,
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
            INSERT INTO pipe_segments (local_uuid, backend_id, start_node_local_uuid, end_node_local_uuid, name, coordinates_json, wall_thickness_mm)
            VALUES ('seg-v26', 20, 'tk-v26', 'tk-v26', 'Трасса v26', '[[42.98,47.50],[42.981,47.501]]', 5.0);
          ''');

          rawDb.execute('''
            CREATE TABLE heating_network_photos_local (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              backend_id INTEGER,
              target_type TEXT NOT NULL,
              target_local_uuid TEXT NOT NULL,
              target_backend_id INTEGER,
              url TEXT,
              thumbnail_url TEXT,
              caption TEXT,
              file_name TEXT,
              local_bytes BLOB,
              sync_status TEXT NOT NULL DEFAULT 'synced',
              created_at TEXT
            );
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
          rawDb.execute('PRAGMA user_version = 26;');
        },
      );

      final db = AppDatabase.forTesting(executor);
      addTearDown(db.close);

      final repo = SyncRepository(db);

      // 1. Существующие записи v26 сохранены целиком
      final nodes = await repo.getActiveNetworkNodes();
      expect(nodes.length, 1);
      expect(nodes.single.name, 'ТК-26');
      expect(nodes.single.abris, isEmpty);
      expect(nodes.single.balanceBoundaryPoint, isNull);

      final segs = await repo.getActivePipeSegments();
      expect(segs.length, 1);
      expect(segs.single.name, 'Трасса v26');
      expect(segs.single.hasCasing, isFalse);
      expect(segs.single.crossings, isEmpty);

      // 2. Запись новых полей Фазы 2 (абрис, БП/ЭО, футляр, пересечения)
      await repo.saveLocalNetworkMutation(
        upsertNodes: [
          nodes.single.copyWith(
            nodeType: NetworkNodeType.compensator,
            equipment: const NodeEquipment(
              compensatorType: CompensatorType.bellows,
              lastServiceDate: '2026-10-01',
            ),
            abris: const [
              AbrisItem(reference: 'Угол дома 5', distanceM: 3.2),
            ],
            abrisNotes: 'Под кустом сирени',
            balanceBoundaryPoint: 'Внешняя стена МКД',
          ),
        ],
        upsertSegments: [
          segs.single.copyWith(
            hasCasing: true,
            casingLengthM: 12.5,
            casingDiameterMm: 350,
            casingMaterial: CasingMaterial.concrete,
            crossings: const [
              CrossingItem(utilityType: CrossingUtilityType.gas, voltageOrDn: 'Ср. давл.'),
            ],
          ),
        ],
      );

      final updatedNode = (await repo.getActiveNetworkNodes()).single;
      expect(updatedNode.nodeType, NetworkNodeType.compensator);
      expect(updatedNode.equipment.compensatorType, CompensatorType.bellows);
      expect(updatedNode.abris.single.reference, 'Угол дома 5');
      expect(updatedNode.balanceBoundaryPoint, 'Внешняя стена МКД');

      final updatedSeg = (await repo.getActivePipeSegments()).single;
      expect(updatedSeg.hasCasing, isTrue);
      expect(updatedSeg.casingMaterial, CasingMaterial.concrete);
      expect(updatedSeg.crossings.single.utilityType, CrossingUtilityType.gas);

      // 3. Новая таблица pipe_inspections_local работает на чтение/запись/удаление
      const inspection = PipeInspectionModel(
        backendId: 77,
        localUuid: 'insp-v27-1',
        pipeSegmentId: 20,
        pipeSegmentLocalUuid: 'seg-v26',
        inspectionType: PipeInspectionType.excavation,
        inspectedAt: '2026-11-10',
        result: PipeInspectionResult.passed,
        residualWallMm: 3.5,
        residualWallPercent: 70.0,
        corrosionState: CorrosionState.pitting,
        insulationState: 'Намокла',
      );
      await repo.upsertSinglePipeInspection(inspection);

      final fetched = await repo.getPipeInspectionsLocal(
        pipeSegmentId: 20,
        pipeSegmentLocalUuid: 'seg-v26',
      );
      expect(fetched.length, 1);
      expect(fetched.single.residualWallMm, 3.5);
      expect(fetched.single.residualWallPercent, 70.0);
      expect(fetched.single.corrosionState, CorrosionState.pitting);

      await repo.deletePipeInspectionByBackendId(77);
      expect(
        await repo.getPipeInspectionsLocal(pipeSegmentId: 20, pipeSegmentLocalUuid: 'seg-v26'),
        isEmpty,
      );
    });
  });

  group('Фаза 2 (РСО v2): UI-виджеты (Легенда, Узел, Участок, Мини-карточка)', () {
    testWidgets('NetworkLegendPill: переключает тумблер «Охранная зона 3 м»', (tester) async {
      bool toggledProtection = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: NetworkLegendPill(
                mode: NetworkColorMode.material,
                segmentsCount: 4,
                onModeChanged: (_) {},
                showProtectionZone: false,
                onToggleProtectionZone: () => toggledProtection = true,
              ),
            ),
          ),
        ),
      );

      // Раскрываем легенду
      await tester.tap(find.text('Материал'));
      await tester.pumpAndSettle();

      final toggle = find.byKey(const ValueKey('legend_toggle_protection_zone'));
      expect(toggle, findsOneWidget);
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(toggledProtection, isTrue);
    });

    testWidgets('NetworkNodeSheet: Компенсатор, добавление ориентира абриса и блок Граница БП/ЭО', (tester) async {
      const node = NetworkNodeModel(
        localUuid: 'node-ui-1',
        nodeType: NetworkNodeType.heatChamber,
        name: 'ТК-10',
        latitude: 42.981,
        longitude: 47.501,
      );

      NetworkNodeSheetResult? result;

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: ElevatedButton(
                    onPressed: () async {
                      result = await showModalBottomSheet<NetworkNodeSheetResult>(
                        context: ctx,
                        isScrollControlled: true,
                        builder: (_) => const NetworkNodeSheet(
                          node: node,
                          canWrite: true,
                        ),
                      );
                    },
                    child: const Text('Открыть узел'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Открыть узел'));
      await tester.pumpAndSettle();

      // 1. Переключаем тип на Компенсатор → появляется блок параметров компенсатора
      expect(find.byKey(const ValueKey('node_compensator_section')), findsNothing);
      final compChip = find.byKey(const ValueKey('node_type_chip_compensator'));
      await tester.ensureVisible(compChip);
      await tester.tap(compChip);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('node_compensator_section')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('compensator_type_gland')));
      await tester.pumpAndSettle();

      // 2. Добавляем ориентир абриса
      final addAbris = find.byKey(const ValueKey('add_abris_btn'));
      await tester.scrollUntilVisible(
        addAbris,
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(addAbris);
      await tester.pumpAndSettle();
      await tester.tap(addAbris);
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const ValueKey('abris_reference_input')), 'Угол дома 7');
      await tester.enterText(find.byKey(const ValueKey('abris_distance_input')), '5.4');
      await tester.tap(find.byKey(const ValueKey('abris_save_btn')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Угол дома 7 — 5.4 м'), findsOneWidget);

      // 3. Проверяем блок Граница БП/ЭО и вводим точку разграничения
      final boundaryField = find.byKey(const ValueKey('node_balance_boundary_field'));
      await tester.scrollUntilVisible(
        boundaryField,
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(boundaryField);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('node_balance_boundary_section')), findsOneWidget);
      expect(find.byKey(const ValueKey('upload_balance_act_btn')), findsOneWidget);
      await tester.enterText(boundaryField, 'Фланец вводной задвижки МКД');

      // Сохраняем
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.savedNode.nodeType, NetworkNodeType.compensator);
      expect(result!.savedNode.equipment.compensatorType, CompensatorType.gland);
      expect(result!.savedNode.abris.length, 1);
      expect(result!.savedNode.abris.single.distanceM, 5.4);
      expect(result!.savedNode.balanceBoundaryPoint, 'Фланец вводной задвижки МКД');
    });

    testWidgets('PipeSegmentSheet: футляр, опасные пересечения (газ) и журнал опрессовок/шурфовок (70%)', (tester) async {
      const seg = PipeSegmentModel(
        localUuid: 'seg-ui-2',
        startNodeLocalUuid: 'n1',
        endNodeLocalUuid: 'n2',
        name: 'ТК-1 → ТК-2',
        coordinates: [LatLng(42.980, 47.500), LatLng(42.981, 47.501)],
        calculatedLengthM: 110,
        dnSupplyMm: 150,
        wallThicknessMm: 5.0,
      );
      const cachedInspections = [
        PipeInspectionModel(
          localUuid: 'insp-ui-1',
          inspectionType: PipeInspectionType.excavation,
          inspectedAt: '2026-10-15',
          result: PipeInspectionResult.passed,
          residualWallMm: 3.5,
          corrosionState: CorrosionState.surface,
        ),
      ];

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: PipeSegmentSheet(
                segment: seg,
                canWrite: true,
                isNewSegment: true,
                initialInspections: cachedInspections,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Изначально бейджа футляра и опасных пересечений нет
      expect(find.byKey(const ValueKey('segment_sheet_casing_badge')), findsNothing);
      expect(find.byKey(const ValueKey('segment_sheet_crossing_warning')), findsNothing);

      // 2. Включаем футляр -> появляется верхний бейдж «В футляре» и чипы материала футляра
      final casingSwitch = find.byKey(const ValueKey('segment_casing_switch'));
      await tester.scrollUntilVisible(
        casingSwitch,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(casingSwitch);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('casing_material_steel')), findsOneWidget);

      // 3. Добавляем пересечение «Газопровод»
      final addCrossingBtn = find.byKey(const ValueKey('add_crossing_btn'));
      await tester.scrollUntilVisible(
        addCrossingBtn,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(addCrossingBtn);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('crossing_type_gas')));
      await tester.enterText(find.byKey(const ValueKey('crossing_voltage_input')), 'Среднее давление');
      await tester.tap(find.byKey(const ValueKey('crossing_save_btn')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Газопровод'), findsWidgets);

      // 4. Прокручиваем к журналу «Опрессовки и шурфовки» -> проверяем расчёт 70.0%
      final inspSection = find.byKey(const ValueKey('segment_inspections_section'));
      await tester.scrollUntilVisible(
        inspSection,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(inspSection, findsOneWidget);
      expect(find.textContaining('Стенка: 3.5 мм (70.0%)'), findsOneWidget);
      expect(find.byKey(const ValueKey('add_inspection_btn')), findsOneWidget);

      // 5. Возвращаемся вверх и проверяем оба бейджа в шапке
      await tester.drag(find.byType(ListView).first, const Offset(0, 1400));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('segment_sheet_casing_badge')), findsOneWidget);
      expect(find.byKey(const ValueKey('segment_sheet_crossing_warning')), findsOneWidget);
    });

    testWidgets('PipeSegmentMiniCard: отображает бейдж футляра и предупреждение об опасных пересечениях', (tester) async {
      const seg = PipeSegmentModel(
        localUuid: 'seg-mini-2',
        startNodeLocalUuid: 'n1',
        endNodeLocalUuid: 'n2',
        name: 'Участок под дорогой',
        coordinates: [LatLng(42.980, 47.500), LatLng(42.981, 47.501)],
        calculatedLengthM: 45,
        dnSupplyMm: 200,
        hasCasing: true,
        casingMaterial: CasingMaterial.steel,
        casingLengthM: 12.0,
        crossings: [
          CrossingItem(utilityType: CrossingUtilityType.gas),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: PipeSegmentMiniCard(
                segment: seg,
                onOpenFullCard: () {},
                onClose: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('В футляре'), findsOneWidget);
      expect(find.textContaining('Газопровод'), findsOneWidget);
    });
  });
}
