import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/boiler_house_models.dart';
import 'package:teploservice_flutter/models/equipment_models.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/incident_form_controller.dart';
import 'package:teploservice_flutter/providers/map_providers.dart';
import 'package:teploservice_flutter/providers/offline_edit_permission.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/equipment_service.dart';
import 'package:teploservice_flutter/services/incident_service.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/widgets/boiler_house/boiler_house_mini_card.dart';
import 'package:teploservice_flutter/widgets/equipment/incident_equipment_defect_picker.dart';
import 'package:teploservice_flutter/widgets/equipment/incident_equipment_defects_card.dart';
import 'package:teploservice_flutter/widgets/incident_detail/boiler_house_info_card.dart';

void main() {
  group('Optional boilerHouseId on UK / house-only incidents', () {
    test('IncidentCreate and IncidentUpdate serialize null boiler_house_id properly', () {
      final create = IncidentCreate(
        boilerHouseId: null,
        title: 'Уборка подъезда',
        affectedHouseIds: const [101],
      );
      final createJson = create.toJson();
      expect(createJson['title'], 'Уборка подъезда');
      expect(createJson['boiler_house_id'], isNull);

      final updateClear = IncidentUpdate(
        id: 10,
        boilerHouseId: null,
        clearBoilerHouse: true,
        title: 'Общедомовая жалоба',
      );
      final clearJson = updateClear.toJson();
      expect(clearJson.containsKey('boiler_house_id'), isTrue);
      expect(clearJson['boiler_house_id'], isNull);

      final updatePartial = IncidentUpdate(
        id: 10,
        title: 'Правка заголовка',
      );
      expect(updatePartial.toJson().containsKey('boiler_house_id'), isFalse);
    });

    test('IncidentFormController saves UK incident without boilerHouseId offline', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = SyncRepository(db);

      final container = ProviderContainer(
        overrides: [
          syncRepositoryProvider.overrideWithValue(repo),
          incidentServiceProvider.overrideWithValue(
            IncidentService(Dio(), repo, DeviceIdService(SecureStorageService())),
          ),
          isOfflineProvider.overrideWithValue(true),
          writeAccessProvider.overrideWithValue(true),
          canEditOfflineProvider.overrideWithValue(true),
        ],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(incidentFormControllerProvider(null).notifier);
      // Сначала выбираем котельную и котёл, затем сбрасываем котельную в null
      ctrl.updateBoilerHouse(7);
      ctrl.toggleBoiler(1, totalBoilers: 2);
      ctrl.updateBoilerHouse(null);

      final afterClear = container.read(incidentFormControllerProvider(null));
      expect(afterClear.boilerHouseId, isNull);
      expect(afterClear.inactiveBoilers, isEmpty);
      expect(afterClear.supplyFullyStopped, isFalse);

      // Заполняем жалобу УК по дому без котельной
      ctrl.updateTitle('Уборка двора и подъезда');
      ctrl.toggleHouse(55);

      final ok = await ctrl.save();
      expect(ok, isTrue);

      final savedIncidents = await db.select(db.incidents).get();
      expect(savedIncidents.length, 1);
      expect(savedIncidents.first.boilerHouseId, isNull);
      expect(savedIncidents.first.type, 'Уборка двора и подъезда');

      final pending = await db.select(db.pendingChanges).get();
      expect(pending.length, 1);
      expect(pending.first.entityType, 'incident');
    });

    test('IncidentFormController allows saving UK incident with 0 houses when boilerHouseId is null', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = SyncRepository(db);

      final container = ProviderContainer(
        overrides: [
          syncRepositoryProvider.overrideWithValue(repo),
          incidentServiceProvider.overrideWithValue(
            IncidentService(Dio(), repo, DeviceIdService(SecureStorageService())),
          ),
          isOfflineProvider.overrideWithValue(true),
          writeAccessProvider.overrideWithValue(true),
          canEditOfflineProvider.overrideWithValue(true),
        ],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(incidentFormControllerProvider(null).notifier);
      ctrl.updateTitle('Жалоба на работу УК (освещение двора)');

      final ok = await ctrl.save();
      expect(ok, isTrue);

      final savedIncidents = await db.select(db.incidents).get();
      expect(savedIncidents.length, 1);
      expect(savedIncidents.first.boilerHouseId, isNull);
    });
  });

  group('BoilerHouseMiniCard «Показать дома» & Centered Slot', () {
    BoilerHouseResponse buildBh() => BoilerHouseResponse(
          id: 42,
          address: 'ул. Ленина, 10',
          siteNumber: '3',
          latitude: 42.98,
          longitude: 47.50,
          totalBoilersCount: 3,
          createdAt: '2026-01-01T00:00:00Z',
        );

    MapDataState buildData(BoilerHouseResponse bh) => MapDataState(
          boilerHouses: [bh],
          locations: [
            SavedLocationResponse(
              id: 1,
              name: 'ул. Ленина, 12',
              latitude: 42.981,
              longitude: 47.501,
              boilerHouseId: bh.id,
              residentsCount: 120,
              createdAt: '2026-01-01T00:00:00Z',
            ),
            SavedLocationResponse(
              id: 2,
              name: 'ул. Ленина, 14',
              latitude: 42.982,
              longitude: 47.502,
              boilerHouseId: bh.id,
              residentsCount: 80,
              createdAt: '2026-01-01T00:00:00Z',
            ),
          ],
        );

    testWidgets('BoilerHouseMiniCard renders Показать дома (2) and fires callback independently', (tester) async {
      final bh = buildBh();
      final metrics = BoilerHouseMetrics.fromMapData(bh, buildData(bh));
      var openedFull = false;
      var showedHouses = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: BoilerHouseMiniCard(
                boilerHouse: bh,
                metrics: metrics,
                onOpenFullCard: () => openedFull = true,
                onClose: () {},
                onShowHouses: () => showedHouses = true,
              ),
            ),
          ),
        ),
      );

      final showBtn = find.byKey(const ValueKey('boiler_mini_card_show_houses_btn'));
      expect(showBtn, findsOneWidget);
      expect(find.text('Показать дома (2)'), findsOneWidget);

      await tester.tap(showBtn);
      await tester.pumpAndSettle();
      expect(showedHouses, isTrue);
      expect(openedFull, isFalse);

      await tester.tap(find.text('Открыть карточку'));
      await tester.pumpAndSettle();
      expect(openedFull, isTrue);
    });

    testWidgets('Centered mini-card slot centers card on both mobile (375x812) and desktop (1280x800)', (tester) async {
      final bh = buildBh();
      final metrics = BoilerHouseMetrics.fromMapData(bh, buildData(bh));

      for (final size in const [Size(375, 812), Size(1280, 800)]) {
        await tester.binding.setSurfaceSize(size);
        final isCompact = size.width < 600;
        final maxW = isCompact
            ? math.min(size.width - 32.0, 320.0)
            : math.min(size.width - 48.0, 340.0);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Stack(
                children: [
                  Positioned.fill(
                    child: SafeArea(
                      child: Center(
                        key: const ValueKey('map_centered_mini_card_slot'),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: maxW,
                              maxHeight: size.height * (isCompact ? 0.65 : 0.72),
                            ),
                            child: SingleChildScrollView(
                              child: BoilerHouseMiniCard(
                                boilerHouse: bh,
                                metrics: metrics,
                                onOpenFullCard: () {},
                                onClose: () {},
                                onShowHouses: () {},
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

        final rect = tester.getRect(find.byKey(const ValueKey('boiler_house_mini_card_surface')));
        expect(rect.center.dx, closeTo(size.width / 2, 2.0));
        expect(rect.center.dy, closeTo(size.height / 2, 2.0));
        // Никогда не прижато к левому верхнему углу (кнопкам «Журнал»/«Инциденты»)
        expect(rect.top, greaterThan(96.0));
      }
      await tester.binding.setSurfaceSize(null);
    });
  });

  group('Boiler properties inside Incident screens', () {
    testWidgets('BoilerHouseInfoCard and IncidentEquipmentDefectsCard show boiler specs inline', (tester) async {
      const unit = BoilerEquipmentUnitModel(
        id: 101,
        localUuid: 'u-101',
        boilerHouseId: 42,
        unitType: 'boiler',
        boilerNumber: 1,
        name: 'Котёл №1',
        manufacturer: 'Buderus',
        model: 'Logano SK755',
        status: 'faulty',
        fuelType: 'natural_gas',
        actualThermalPowerMw: 1.8,
        actualThermalPowerGcalH: 1.55,
        efficiencyPercent: 92.5,
        workingPressureMpa: 0.6,
        sectionsCount: 12,
        componentsCount: 4,
      );
      final summary = BoilerHouseEquipmentSummaryModel(
        boilerHouseId: 42,
        boilersTotal: 1,
        boilersByStatus: const {'faulty': 1},
        installedThermalPowerMw: 1.8,
        installedThermalPowerGcalH: 1.55,
        availableThermalPowerMw: 0.0,
        availableThermalPowerGcalH: 0.0,
        units: const [unit],
      );

      final bhSummary = BoilerHouseSummary(
        id: 42,
        address: 'ул. Тепловая, 1',
        siteNumber: '2',
        latitude: 42.98,
        longitude: 47.50,
        hasActiveIncidents: 1,
        activeIncidentsCount: 1,
        totalBoilersCount: 1,
      );
      final incident = IncidentResponse(
        id: 500,
        boilerHouseId: 42,
        title: 'Отказ горелки',
        boilerHouse: bhSummary,
        inactiveBoilerNumbers: const [1],
        equipmentUnitId: 101,
        boilerStopped: true,
        equipmentUnit: const EquipmentUnitBrief(
          id: 101,
          localUuid: 'u-101',
          unitType: 'boiler',
          boilerNumber: 1,
          name: 'Котёл №1',
          model: 'Logano SK755',
          status: 'faulty',
          actualThermalPowerMw: 1.8,
          actualThermalPowerGcalH: 1.55,
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            boilerHouseEquipmentSummaryProvider(42).overrideWith((ref) async => summary),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: Column(
                  children: [
                    BoilerHouseInfoCard(
                      boilerHouse: bhSummary,
                      inactiveBoilerNumbers: const [1],
                      highlightedUnitId: 101,
                    ),
                    IncidentEquipmentDefectsCard(
                      incident: incident,
                      canAct: false,
                      onUpdated: () async {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('incident_boiler_properties_section')), findsOneWidget);
      expect(find.byKey(const ValueKey('incident_boiler_unit_tile_101')), findsOneWidget);
      expect(find.textContaining('Buderus'), findsWidgets);
      expect(find.textContaining('1.80 МВт (1.55 Гкал/ч)'), findsWidgets);
      expect(find.textContaining('КПД 92.5%'), findsWidgets);
      expect(find.byKey(const ValueKey('incident_defect_card_boiler_specs')), findsOneWidget);
      expect(find.byKey(const ValueKey('incident_defect_open_boiler_props_btn')), findsOneWidget);
    });

    test('IncidentFormController calculates power loss (% <-> MW <-> Gcal/h) and saves offline', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = SyncRepository(db);

      final container = ProviderContainer(
        overrides: [
          syncRepositoryProvider.overrideWithValue(repo),
          incidentServiceProvider.overrideWithValue(
            IncidentService(Dio(), repo, DeviceIdService(SecureStorageService())),
          ),
          isOfflineProvider.overrideWithValue(true),
          writeAccessProvider.overrideWithValue(true),
          canEditOfflineProvider.overrideWithValue(true),
        ],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(incidentFormControllerProvider(null).notifier);
      ctrl.updateBoilerHouse(42);
      ctrl.updateTitle('Снижение мощности Котла №1');
      ctrl.toggleHouse(10);
      ctrl.updateEquipmentUnit(101, localUuid: 'u-101');
      ctrl.updateBoilerOperatingMode('reduced_power', boilerNumber: 1, unitPowerMw: 1.8);
      ctrl.updatePowerLoss(percent: 50, unitPowerMw: 1.8);
      ctrl.updateRootCauseSummary('Падение давления газа');
      ctrl.addEquipmentDefect(
        const IncidentEquipmentDefectDraft(
          localUuid: 'def-1',
          equipmentUnitId: 101,
          componentCategory: 'burner',
          customPartName: 'Горелка Riello',
          failureMode: 'ignition_flame_failure',
          requiredAction: 'replace',
          affectedProperty: 'thermal_power',
          propertyBefore: '1.8 МВт',
          propertyAfter: '0.9 МВт',
          urgency: 'emergency',
          replacementNeededSpec: 'Горелка Riello RS 190',
          replacementQuantity: 1,
        ),
      );

      final st = container.read(incidentFormControllerProvider(null));
      expect(st.boilerOperatingMode, 'reduced_power');
      expect(st.powerLossPercent, 50.0);
      expect(st.powerLossMw, closeTo(0.9, 0.01));
      expect(st.powerLossGcalH, closeTo(0.7739, 0.01));
      expect(st.rootCauseSummary, 'Падение давления газа');

      expect(await ctrl.save(), isTrue);
      final saved = await db.select(db.incidents).getSingle();
      expect(saved.powerLossPercent, 50.0);
      expect(saved.powerLossMw, closeTo(0.9, 0.01));
      expect(saved.boilerOperatingMode, 'reduced_power');
      expect(saved.rootCauseSummary, 'Падение давления газа');
    });

    testWidgets('IncidentEquipmentDefectPicker allows choosing mode, power loss, quick part & replacement spec', (tester) async {
      const unit = BoilerEquipmentUnitModel(
        id: 101,
        localUuid: 'u-101',
        boilerHouseId: 42,
        unitType: 'boiler',
        boilerNumber: 1,
        name: 'Котёл №1',
        manufacturer: 'Buderus',
        model: 'SK755',
        status: 'active',
        actualThermalPowerMw: 2.0,
        actualThermalPowerGcalH: 1.72,
      );
      final summary = BoilerHouseEquipmentSummaryModel(
        boilerHouseId: 42,
        boilersTotal: 1,
        installedThermalPowerMw: 2.0,
        installedThermalPowerGcalH: 1.72,
        availableThermalPowerMw: 2.0,
        availableThermalPowerGcalH: 1.72,
        housesTotalHeatLoadGcalH: 1.5,
        units: const [unit],
      );

      String? mode;
      double? lossPct;
      final defects = <IncidentEquipmentDefectDraft>[];

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            boilerHouseEquipmentSummaryProvider(42).overrideWith((ref) async => summary),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: StatefulBuilder(
                builder: (ctx, setState) => SingleChildScrollView(
                  child: IncidentEquipmentDefectPicker(
                    boilerHouseId: 42,
                    selectedUnitId: 101,
                    boilerStopped: false,
                    boilerOperatingMode: mode,
                    powerLossPercent: lossPct,
                    powerLossMw: lossPct != null ? 2.0 * lossPct! / 100.0 : null,
                    defects: defects,
                    onUnitChanged: (id, {localUuid}) {},
                    onBoilerStoppedChanged: (s, {boilerNumber}) {},
                    onOperatingModeChanged: (m, {boilerNumber, unitPowerMw}) {
                      setState(() {
                        mode = m;
                        if (m == 'reduced_power') lossPct = 25;
                      });
                    },
                    onPowerLossChanged: ({percent, mw, gcalH, unitPowerMw, clear = false}) {
                      setState(() => lossPct = clear ? null : percent);
                    },
                    onRootCauseChanged: (_) {},
                    onAddDefect: (d) => setState(() => defects.add(d)),
                    onUpdateDefect: (i, d) => setState(() => defects[i] = d),
                    onRemoveDefect: (i) => setState(() => defects.removeAt(i)),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Переключаем в режим сниженной мощности и жмём −50%
      await tester.tap(find.byKey(const ValueKey('incident_boiler_mode_reduced_power')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('incident_power_loss_card')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('incident_power_loss_pct_50')));
      await tester.pumpAndSettle();
      expect(lossPct, 50.0);

      // Быстрое добавление горелки в 1 клик
      await tester.ensureVisible(find.byKey(const ValueKey('incident_quick_cat_burner')));
      await tester.tap(find.byKey(const ValueKey('incident_quick_cat_burner')));
      await tester.pumpAndSettle();
      expect(defects.length, 1);
      expect(defects.first.componentCategory, 'burner');
      expect(find.byKey(const ValueKey('incident_defect_draft_card_0')), findsOneWidget);
    });

    testWidgets('IncidentEquipmentDefectsCard displays power loss banner, root cause, property before/after and replacement spec', (tester) async {
      final incident = IncidentResponse(
        id: 501,
        boilerHouseId: 42,
        title: 'Снижение мощности',
        boilerOperatingMode: 'reduced_power',
        powerLossPercent: 50.0,
        powerLossMw: 0.9,
        powerLossGcalH: 0.77,
        rootCauseSummary: 'Падение давления газа на рампе',
        equipmentDefects: const [
          IncidentEquipmentDefectModel(
            id: 1,
            localUuid: 'd-1',
            incidentId: 501,
            componentCategory: 'burner',
            customPartName: 'Основная горелка',
            failureMode: 'ignition_flame_failure',
            requiredAction: 'replace',
            affectedProperty: 'thermal_power',
            propertyBefore: '1.8 МВт',
            propertyAfter: '0.9 МВт',
            urgency: 'emergency',
            replacementNeededSpec: 'Горелка Riello RS 190',
            replacementQuantity: 1,
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: IncidentEquipmentDefectsCard(
                  incident: incident,
                  canAct: false,
                  onUpdated: () async {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('incident_detail_power_loss_banner')), findsOneWidget);
      expect(find.byKey(const ValueKey('incident_detail_root_cause_box')), findsOneWidget);
      expect(find.textContaining('−50%'), findsWidgets);
      expect(find.textContaining('1.8 МВт → 0.9 МВт'), findsOneWidget);
      expect(find.textContaining('Горелка Riello RS 190'), findsOneWidget);
    });
  });
}
