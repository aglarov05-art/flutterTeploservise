/// Тесты Фазы 3 (РСО v2 — Отчётность 1-ТЕП, экспорт GeoJSON/KML/PDF, тепловые нагрузки и узкие места):
/// 1. Сериализация моделей `Summary1TepModel`, `NetworkLoadsAnalyticsModel`, `SavedLocation*` (`heat_load_*`).
/// 2. Инкрементальная миграция Drift `v27 → v28` с сохранением кэша и добавлением колонок нагрузок в `saved_locations`.
/// 3. Виджет-тесты: вкладки «1-ТЕП» (кнопки Excel/GeoJSON/KML) и «Нагрузки» в `IncidentReportsScreen`;
///    блок тепловой нагрузки, бейдж «Узкое место» и кнопка «Наряд-допуск (PDF)» в `PipeSegmentSheet`.
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/heating_network_models.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/screens/incident_reports_screen.dart';
import 'package:teploservice_flutter/widgets/heating_network/pipe_segment_sheet.dart';

void main() {
  group('Фаза 3 (РСО v2): Модели 1-ТЕП, тепловые нагрузки и SavedLocation', () {
    test('SavedLocationResponse / Create / Update сериализуют heat_load_heating_gcal_h и heat_load_dhw_gcal_h', () {
      final create = SavedLocationCreate(
        name: 'ул. Гагарина, 10',
        latitude: 42.982,
        longitude: 47.502,
        providesHeating: true,
        providesHotWater: true,
        heatLoadHeatingGcalH: 0.45,
        heatLoadDhwGcalH: 0.15,
      );
      final wire = create.toJson();
      expect(wire['heat_load_heating_gcal_h'], 0.45);
      expect(wire['heat_load_dhw_gcal_h'], 0.15);

      final parsed = SavedLocationResponse.fromJson({
        ...wire,
        'id': 12,
        'created_at': '2026-12-11T00:00:00Z',
      });
      expect(parsed.heatLoadHeatingGcalH, 0.45);
      expect(parsed.heatLoadDhwGcalH, 0.15);

      final upd = SavedLocationUpdate(
        heatLoadHeatingGcalH: 0.55,
      );
      expect(upd.toJson(), {'heat_load_heating_gcal_h': 0.55});
    });

    test('Summary1TepModel и NetworkLoadsAnalyticsModel корректно парсятся из JSON бэкенда', () {
      final summary = Summary1TepModel.fromJson({
        'generated_at': '2026-12-11T10:00:00Z',
        'segments_count': 4,
        'nodes_count': 6,
        'total_route_length_m': 350.0,
        'total_single_pipe_length_m': 800.0,
        'dilapidated_route_length_m': 100.0,
        'dilapidated_single_pipe_length_m': 200.0,
        'dilapidated_share_percent': 28.6,
        'casing_segments_count': 1,
        'casing_route_length_m': 15.0,
        'active_temporary_repairs_count': 2,
        'total_heat_load_heating_gcal_h': 1.1,
        'total_heat_load_dhw_gcal_h': 0.3,
        'total_heat_load_gcal_h': 1.4,
        'by_dn_band': [
          {
            'key': 'up_to_200',
            'label': 'До Ду 200 мм включительно',
            'segments_count': 3,
            'route_length_m': 200.0,
            'single_pipe_length_m': 500.0,
            'dilapidated_route_length_m': 100.0,
            'dilapidated_single_pipe_length_m': 200.0,
          },
        ],
        'by_boiler_house': [
          {
            'boiler_house_id': 1,
            'boiler_house_name': 'Котельная Южная',
            'segments_count': 4,
            'route_length_m': 350.0,
            'single_pipe_length_m': 800.0,
            'dilapidated_route_length_m': 100.0,
            'dilapidated_share_percent': 28.6,
            'active_clamps_count': 2,
            'total_heat_load_gcal_h': 1.4,
          },
        ],
      });

      expect(summary.totalRouteLengthM, 350.0);
      expect(summary.totalSinglePipeLengthM, 800.0);
      expect(summary.dilapidatedSharePercent, 28.6);
      expect(summary.byDnBand.single.key, 'up_to_200');
      expect(summary.byBoilerHouse.single.boilerHouseName, 'Котельная Южная');

      final loads = NetworkLoadsAnalyticsModel.fromJson({
        'total_segments': 2,
        'bottlenecks_count': 1,
        'total_heating_load_gcal_h': 1.1,
        'total_dhw_load_gcal_h': 0.3,
        'total_load_gcal_h': 1.4,
        'segments': [
          {
            'segment_id': 10,
            'local_uuid': 'seg-10',
            'name': 'Магистраль Ду100',
            'boiler_house_id': 1,
            'contour': 'heating',
            'dn_supply_mm': 100,
            'temp_schedule': '95/70',
            'downstream_houses_count': 2,
            'heating_load_gcal_h': 1.1,
            'dhw_load_gcal_h': 0.3,
            'total_load_gcal_h': 1.4,
            'max_capacity_gcal_h': 0.95,
            'load_ratio_percent': 147.4,
            'is_bottleneck': true,
            'has_source': true,
          },
        ],
      });
      expect(loads.bottlenecksCount, 1);
      expect(loads.segments.single.isBottleneck, isTrue);
      expect(loads.segments.single.loadRatioPercent, 147.4);
    });
  });

  group('Фаза 3 (РСО v2): Инкрементальная миграция Drift v27 → v28', () {
    test('Сохраняет кэш saved_locations / теплосетей и добавляет колонки тепловых нагрузок', () async {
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
          rawDb.execute("INSERT INTO boiler_houses (backend_id, name) VALUES (1, 'Котельная v27');");

          rawDb.execute('''
            CREATE TABLE saved_locations (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              accounts INTEGER DEFAULT 0,
              backend_id INTEGER,
              fias_a_o_guid TEXT,
              fias_house_guid TEXT,
              floors INTEGER DEFAULT 0,
              is_stub INTEGER NOT NULL DEFAULT 0,
              latitude REAL DEFAULT 0.0,
              location_u_u_i_d TEXT,
              longitude REAL DEFAULT 0.0,
              management_company TEXT,
              name TEXT,
              provides_heating INTEGER,
              provides_hot_water INTEGER,
              residents_count INTEGER DEFAULT 0,
              rooms INTEGER DEFAULT 0,
              total_area REAL DEFAULT 0.0,
              updated_at INTEGER,
              year_built INTEGER DEFAULT 0,
              management_company_name TEXT,
              tariff REAL,
              cadastral_number TEXT,
              commissioning_date INTEGER,
              stove_type TEXT,
              housing_type TEXT,
              entrances_count INTEGER,
              nonliving_count INTEGER,
              nonliving_area REAL,
              gis_oktmo TEXT,
              gis_state TEXT,
              gis_lifecycle_stage TEXT,
              underground_floors INTEGER,
              gis_timezone TEXT,
              gis_cultural_heritage INTEGER,
              gis_federal_property INTEGER,
              gis_municipal_property INTEGER,
              gis_hostel_type TEXT,
              gis_status TEXT,
              is_off_balance INTEGER NOT NULL DEFAULT 0,
              off_balance_reason TEXT,
              off_balance_manual INTEGER NOT NULL DEFAULT 0,
              off_balance_since TEXT,
              boiler_house_id INTEGER,
              management_company_ref_id TEXT
            );
          ''');
          rawDb.execute('''
            INSERT INTO saved_locations (backend_id, name, latitude, longitude, boiler_house_id, provides_heating)
            VALUES (100, 'Дом v27', 42.981, 47.501, 1, 1);
          ''');

          rawDb.execute('''
            CREATE TABLE incidents (
              backend_id INTEGER PRIMARY KEY NOT NULL,
              type TEXT,
              status TEXT,
              boiler_house_id INTEGER
            );
          ''');
          rawDb.execute('''
            CREATE TABLE network_nodes (
              local_uuid TEXT PRIMARY KEY NOT NULL,
              backend_id INTEGER,
              node_type TEXT NOT NULL,
              name TEXT,
              latitude REAL NOT NULL,
              longitude REAL NOT NULL
            );
          ''');
          rawDb.execute('''
            CREATE TABLE pipe_segments (
              local_uuid TEXT PRIMARY KEY NOT NULL,
              backend_id INTEGER,
              start_node_local_uuid TEXT NOT NULL,
              end_node_local_uuid TEXT NOT NULL,
              coordinates_json TEXT NOT NULL
            );
          ''');
          rawDb.execute('''
            CREATE TABLE heating_network_photos_local (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              target_type TEXT NOT NULL,
              target_local_uuid TEXT NOT NULL
            );
          ''');
          rawDb.execute('''
            CREATE TABLE pipe_inspections_local (
              local_uuid TEXT PRIMARY KEY NOT NULL,
              inspection_type TEXT NOT NULL,
              inspected_at TEXT NOT NULL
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
          rawDb.execute('PRAGMA user_version = 27;');
        },
      );

      final db = AppDatabase.forTesting(executor);
      addTearDown(db.close);

      final repo = SyncRepository(db);
      final before = await db.select(db.savedLocations).get();
      expect(before.length, 1);
      expect(before.single.name, 'Дом v27');
      expect(before.single.heatLoadHeatingGcalH, isNull);

      // Обновляем дом через SyncRepository с новыми тепловыми нагрузками
      await repo.upsertSavedLocations([
        SavedLocationResponse(
          id: 100,
          name: 'Дом v27',
          latitude: 42.981,
          longitude: 47.501,
          boilerHouseId: 1,
          providesHeating: true,
          providesHotWater: true,
          heatLoadHeatingGcalH: 0.62,
          heatLoadDhwGcalH: 0.23,
          createdAt: '2026-12-11T00:00:00Z',
        ),
      ]);

      final after = await db.select(db.savedLocations).get();
      expect(after.length, 1);
      expect(after.single.heatLoadHeatingGcalH, 0.62);
      expect(after.single.heatLoadDhwGcalH, 0.23);
    });
  });

  group('Фаза 3 (РСО v2): UI-виджеты (1-ТЕП, Нагрузки и Наряд-допуск PDF)', () {
    testWidgets('IncidentReportsScreen: вкладки «1-ТЕП» (кнопки экспорта) и «Нагрузки» (узкое место)', (tester) async {
      final mockSummary = const Summary1TepModel(
        segmentsCount: 5,
        nodesCount: 8,
        totalRouteLengthM: 1200.0,
        totalSinglePipeLengthM: 2600.0,
        dilapidatedRouteLengthM: 300.0,
        dilapidatedSharePercent: 25.0,
        totalHeatLoadHeatingGcalH: 1.1,
        totalHeatLoadDhwGcalH: 0.3,
        totalHeatLoadGcalH: 1.4,
        byDnBand: [
          Summary1TepBreakdownRow(
            key: 'up_to_200',
            label: 'До Ду 200 мм включительно',
            segmentsCount: 5,
            routeLengthM: 1200.0,
            singlePipeLengthM: 2600.0,
          ),
        ],
      );
      final mockLoads = const NetworkLoadsAnalyticsModel(
        totalSegments: 2,
        bottlenecksCount: 1,
        totalHeatingLoadGcalH: 1.1,
        totalDhwLoadGcalH: 0.3,
        totalLoadGcalH: 1.4,
        segments: [
          SegmentHeatLoadModel(
            segmentId: 77,
            localUuid: 'seg-77',
            name: 'Зауженная магистраль Ду100',
            dnSupplyMm: 100,
            tempSchedule: '95/70',
            downstreamHousesCount: 3,
            heatingLoadGcalH: 1.1,
            dhwLoadGcalH: 0.3,
            totalLoadGcalH: 1.4,
            maxCapacityGcalH: 0.95,
            loadRatioPercent: 147.4,
            isBottleneck: true,
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            shiftsProvider.overrideWith((_) async => const []),
            reportStaffProvider.overrideWithValue(const AsyncData([])),
            emergencySegmentsAnalyticsProvider(3).overrideWith((_) async => const []),
            activeTemporaryRepairsProvider.overrideWith((_) async => const []),
            summary1TepProvider.overrideWith((_) async => mockSummary),
            networkHeatLoadsProvider.overrideWith((_) async => mockLoads),
          ],
          child: const MaterialApp(
            home: IncidentReportsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Переходим на вкладку «1-ТЕП»
      final tepTab = find.text('1-ТЕП');
      await tester.scrollUntilVisible(
        tepTab,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(tepTab);
      await tester.pumpAndSettle();
      await tester.tap(tepTab);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('summary_1tep_content')), findsOneWidget);
      expect(find.byKey(const ValueKey('export_1tep_xlsx_btn')), findsOneWidget);
      expect(find.byKey(const ValueKey('export_geojson_btn')), findsOneWidget);
      expect(find.byKey(const ValueKey('export_kml_btn')), findsOneWidget);
      expect(find.textContaining('1.20 км'), findsOneWidget);

      // Переходим на вкладку «Нагрузки»
      final loadsTab = find.text('Нагрузки');
      await tester.ensureVisible(loadsTab);
      await tester.pumpAndSettle();
      await tester.tap(loadsTab);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('network_loads_content')), findsOneWidget);
      expect(find.textContaining('Зауженная магистраль Ду100'), findsOneWidget);
      expect(find.textContaining('Узкое место 147%'), findsOneWidget);
    });

    testWidgets('PipeSegmentSheet: показывает нагрузку, бейдж «Узкое место» и кнопку «Наряд-допуск (PDF)»', (tester) async {
      const seg = PipeSegmentModel(
        backendId: 42,
        localUuid: 'seg-p3-42',
        startNodeLocalUuid: 'n1',
        endNodeLocalUuid: 'n2',
        name: 'Магистраль Ду100',
        coordinates: [LatLng(42.980, 47.500), LatLng(42.981, 47.501)],
        calculatedLengthM: 120,
        dnSupplyMm: 100,
      );
      const load = SegmentHeatLoadModel(
        segmentId: 42,
        localUuid: 'seg-p3-42',
        name: 'Магистраль Ду100',
        dnSupplyMm: 100,
        tempSchedule: '95/70',
        downstreamHousesCount: 2,
        heatingLoadGcalH: 1.1,
        dhwLoadGcalH: 0.3,
        totalLoadGcalH: 1.4,
        maxCapacityGcalH: 0.95,
        loadRatioPercent: 147.4,
        isBottleneck: true,
      );

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: PipeSegmentSheet(
                segment: seg,
                canWrite: false,
                isNewSegment: false,
                initialInspections: [],
                initialHeatLoad: load,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('segment_work_order_pdf_btn')), findsOneWidget);
      expect(find.byKey(const ValueKey('segment_heat_load_card')), findsOneWidget);
      expect(find.byKey(const ValueKey('segment_bottleneck_badge')), findsOneWidget);
      expect(find.textContaining('1.400 Гкал/ч'), findsOneWidget);
      expect(find.textContaining('147%'), findsOneWidget);
    });
  });
}
