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
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/utils/incident_service_impact.dart';
import 'package:teploservice_flutter/utils/incident_types.dart';
import 'package:teploservice_flutter/widgets/boiler_house/boiler_house_mini_card.dart';
import 'package:teploservice_flutter/widgets/equipment/incident_equipment_defect_picker.dart';
import 'package:teploservice_flutter/widgets/equipment/incident_equipment_defects_card.dart';
import 'package:teploservice_flutter/widgets/incident_detail/boiler_house_info_card.dart';
import 'package:teploservice_flutter/widgets/incident_detail/incident_header_card.dart';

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

    testWidgets('Unified IncidentEquipmentDefectPicker avoids duplicate boilers and supports independent per-boiler properties', (tester) async {
      const unit1 = BoilerEquipmentUnitModel(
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
      const unit2 = BoilerEquipmentUnitModel(
        id: 102,
        localUuid: 'u-102',
        boilerHouseId: 42,
        unitType: 'boiler',
        boilerNumber: 2,
        name: 'Котёл №2',
        manufacturer: 'Viessmann',
        model: 'Vitoplex',
        status: 'active',
        actualThermalPowerMw: 2.0,
        actualThermalPowerGcalH: 1.72,
      );
      final summary = BoilerHouseEquipmentSummaryModel(
        boilerHouseId: 42,
        boilersTotal: 2,
        installedThermalPowerMw: 4.0,
        installedThermalPowerGcalH: 3.44,
        availableThermalPowerMw: 4.0,
        availableThermalPowerGcalH: 3.44,
        housesTotalHeatLoadGcalH: 2.5,
        units: const [unit1, unit2],
      );

      final container = ProviderContainer(
        overrides: [
          boilerHouseEquipmentSummaryProvider(42).overrideWith((ref) async => summary),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: Consumer(
                builder: (ctx, ref, _) {
                  final state = ref.watch(incidentFormControllerProvider(null));
                  final ctrl =
                      ref.read(incidentFormControllerProvider(null).notifier);
                  return SingleChildScrollView(
                    child: IncidentEquipmentDefectPicker(
                      boilerHouseId: 42,
                      totalBoilers: 2,
                      inactiveBoilers: state.inactiveBoilers,
                      supplyFullyStopped: state.supplyFullyStopped,
                      unitImpacts: state.unitImpacts,
                      rootCauseSummary: state.rootCauseSummary,
                      defects: state.equipmentDefects,
                      onToggleUnitImpact: ({
                        unitId,
                        unitLocalUuid,
                        boilerNumber,
                        unitName,
                        unitType = 'boiler',
                        unitPowerMw,
                      }) =>
                          ctrl.toggleUnitImpact(
                        unitId: unitId,
                        unitLocalUuid: unitLocalUuid,
                        boilerNumber: boilerNumber,
                        unitName: unitName,
                        unitType: unitType,
                        unitPowerMw: unitPowerMw,
                        totalBoilers: 2,
                      ),
                      onRemoveUnitImpact: (k) =>
                          ctrl.removeUnitImpact(k, totalBoilers: 2),
                      onUnitModeChanged: (k, m, {unitPowerMw}) =>
                          ctrl.updateUnitImpactMode(
                        k,
                        m,
                        unitPowerMw: unitPowerMw,
                        totalBoilers: 2,
                      ),
                      onUnitPowerLossChanged: (
                        k, {
                        percent,
                        mw,
                        gcalH,
                        unitPowerMw,
                        clear = false,
                      }) =>
                          ctrl.updateUnitImpactPowerLoss(
                        k,
                        percent: percent,
                        mw: mw,
                        gcalH: gcalH,
                        unitPowerMw: unitPowerMw,
                        clear: clear,
                        totalBoilers: 2,
                      ),
                      onUnitRootCauseChanged: ctrl.updateUnitImpactRootCause,
                      onPassportUnitsLoaded: ctrl.rebindUnitImpactsFromPassport,
                      onRootCauseChanged: ctrl.updateRootCauseSummary,
                      onAddDefect: ctrl.addEquipmentDefect,
                      onUpdateDefect: ctrl.updateEquipmentDefect,
                      onRemoveDefect: ctrl.removeEquipmentDefect,
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Каждый котёл отображается ровно ОДИН раз (без дублирующего ряда и dropdown!)
      expect(find.byKey(const ValueKey('incident_boiler_chip_1')), findsOneWidget);
      expect(find.byKey(const ValueKey('incident_boiler_chip_2')), findsOneWidget);
      expect(find.byKey(const ValueKey('incident_equipment_unit_dropdown')), findsNothing);

      // 1-й клик по Котёл 1 -> сразу открывается карточка свойств именно для Котла №1 (останов −100%)
      await tester.tap(find.byKey(const ValueKey('incident_boiler_chip_1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('incident_unit_impact_card_id:101')), findsOneWidget);
      expect(container.read(incidentFormControllerProvider(null)).inactiveBoilers, {1});

      // Добавляем поломку горелки именно на Котёл №1
      await tester.ensureVisible(find.byKey(const ValueKey('incident_unit_quick_cat_id:101_burner')));
      await tester.tap(find.byKey(const ValueKey('incident_unit_quick_cat_id:101_burner')));
      await tester.pumpAndSettle();

      // Выбираем 2-й котёл -> открывается ОТДЕЛЬНАЯ карточка Котёл №2
      await tester.ensureVisible(find.byKey(const ValueKey('incident_boiler_chip_2')));
      await tester.tap(find.byKey(const ValueKey('incident_boiler_chip_2')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('incident_unit_impact_card_id:102')), findsOneWidget);

      // Для Котла №2 переключаем режим на «Снижена мощность» и −50% (Котёл №1 остаётся остановлен!)
      await tester.ensureVisible(find.byKey(const ValueKey('incident_unit_mode_id:102_reduced_power')));
      await tester.tap(find.byKey(const ValueKey('incident_unit_mode_id:102_reduced_power')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('incident_unit_power_loss_pct_id:102_50')));
      await tester.tap(find.byKey(const ValueKey('incident_unit_power_loss_pct_id:102_50')));
      await tester.pumpAndSettle();

      // Добавляем насос именно на Котёл №2
      await tester.ensureVisible(find.byKey(const ValueKey('incident_unit_quick_cat_id:102_pump')));
      await tester.tap(find.byKey(const ValueKey('incident_unit_quick_cat_id:102_pump')));
      await tester.pumpAndSettle();

      final st = container.read(incidentFormControllerProvider(null));
      expect(st.unitImpacts.length, 2);
      expect(st.inactiveBoilers, {1}); // Котёл 1 остановлен, Котёл 2 работает со сниженной мощностью
      expect(st.unitImpacts[0].operatingMode, 'stopped');
      expect(st.unitImpacts[0].powerLossMw, closeTo(2.0, 0.01));
      expect(st.unitImpacts[1].operatingMode, 'reduced_power');
      expect(st.unitImpacts[1].powerLossPercent, 50.0);
      expect(st.unitImpacts[1].powerLossMw, closeTo(1.0, 0.01));
      expect(st.powerLossMw, closeTo(3.0, 0.01)); // 2.0 + 1.0 суммарно
      expect(st.equipmentDefects.length, 2);
      expect(st.equipmentDefects[0].equipmentUnitId, 101);
      expect(st.equipmentDefects[1].equipmentUnitId, 102);
      expect(find.byKey(const ValueKey('incident_total_power_balance_card')), findsOneWidget);
    });

    test('IncidentTypeCatalog.isManagementType accurately separates UK vs RSO types', () {
      expect(IncidentTypeCatalog.isManagementType('Проблемы с уборкой подъезда'), isTrue);
      expect(IncidentTypeCatalog.isManagementType('Неисправность лифта'), isTrue);
      expect(IncidentTypeCatalog.isManagementType('Протечка кровли'), isTrue);
      expect(IncidentTypeCatalog.isManagementType('Авария котла'), isFalse);
      expect(IncidentTypeCatalog.isManagementType('Авария на теплотрассе'), isFalse);
      expect(IncidentTypeCatalog.isManagementType('Прорыв трубопровода'), isFalse);
      expect(IncidentTypeCatalog.isManagementType(null), isFalse);
      expect(IncidentTypeCatalog.isManagementType(''), isFalse);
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

    testWidgets('IncidentEquipmentDefectsCard renders separate per-boiler blocks for multi-boiler incidents', (tester) async {
      final incident = IncidentResponse(
        id: 502,
        boilerHouseId: 42,
        title: 'Авария котла',
        boilerStopped: true,
        boilerOperatingMode: 'stopped',
        powerLossMw: 2.5,
        equipmentUnitImpacts: const [
          IncidentEquipmentUnitImpact(
            equipmentUnitId: 101,
            boilerNumber: 1,
            unitName: 'Котёл №1',
            operatingMode: 'stopped',
            boilerStopped: true,
            powerLossPercent: 100.0,
            powerLossMw: 2.0,
            rootCause: 'Прогар горелки',
          ),
          IncidentEquipmentUnitImpact(
            equipmentUnitId: 102,
            boilerNumber: 2,
            unitName: 'Котёл №2',
            operatingMode: 'reduced_power',
            boilerStopped: false,
            powerLossPercent: 25.0,
            powerLossMw: 0.5,
            rootCause: 'Слабый напор насоса',
          ),
        ],
        equipmentDefects: const [
          IncidentEquipmentDefectModel(
            id: 11,
            localUuid: 'd-11',
            incidentId: 502,
            equipmentUnitId: 101,
            componentCategory: 'burner',
            customPartName: 'Горелка №1',
            failureMode: 'ignition_flame_failure',
            requiredAction: 'replace',
          ),
          IncidentEquipmentDefectModel(
            id: 12,
            localUuid: 'd-12',
            incidentId: 502,
            equipmentUnitId: 102,
            componentCategory: 'pump',
            customPartName: 'Насос №2',
            failureMode: 'mechanical_jam',
            requiredAction: 'repair',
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

      expect(find.byKey(const ValueKey('incident_detail_unit_impact_id:101')), findsOneWidget);
      expect(find.byKey(const ValueKey('incident_detail_unit_impact_id:102')), findsOneWidget);
      expect(find.textContaining('Прогар горелки'), findsOneWidget);
      expect(find.textContaining('Слабый напор насоса'), findsOneWidget);
      expect(find.text('Горелка №1'), findsOneWidget);
      expect(find.text('Насос №2'), findsOneWidget);
    });

    test('Engineering interlocks: boilers <-> supplyFullyStopped <-> GVS/Heating <-> temporary repair', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final ctrl = container.read(incidentFormControllerProvider(null).notifier);
      IncidentFormState readState() => container.read(incidentFormControllerProvider(null));

      ctrl.updateBoilerHouse(14);

      // 1. Временный ремонт при работающих котлах и включённой подаче — валидный инцидент без отключения
      ctrl.updateTemporaryRepair(true);
      expect(readState().isTemporaryRepair, isTrue);
      expect(readState().stopHotWater, isFalse);
      expect(readState().stopHeating, isFalse);
      expect(readState().supplyFullyStopped, isFalse);
      expect(readState().inactiveBoilers, isEmpty);

      // 2. Остановка только ГВС НЕ включает supplyFullyStopped
      ctrl.updateStopHotWater(true, totalBoilers: 3);
      expect(readState().stopHotWater, isTrue);
      expect(readState().stopHeating, isFalse);
      expect(readState().supplyFullyStopped, isFalse);

      // 3. Остановка ГВС + Отопление автоматически включает supplyFullyStopped, НЕ трогая котлы
      ctrl.updateStopHeating(true, totalBoilers: 3);
      expect(readState().stopHotWater, isTrue);
      expect(readState().stopHeating, isTrue);
      expect(readState().supplyFullyStopped, isTrue);
      expect(readState().inactiveBoilers, isEmpty);

      // 4. Снятие одного ресурса (отопление вернулось) автоматически снимает supplyFullyStopped
      ctrl.updateStopHeating(false, totalBoilers: 3);
      expect(readState().stopHotWater, isTrue);
      expect(readState().stopHeating, isFalse);
      expect(readState().supplyFullyStopped, isFalse);

      // 5. Ручное включение "Подача прекращена" включает ГВС+Отопление, а выключение восстанавливает прежний выбор (только ГВС)
      ctrl.updateSupplyFullyStopped(true, totalBoilers: 3);
      expect(readState().supplyFullyStopped, isTrue);
      expect(readState().stopHotWater, isTrue);
      expect(readState().stopHeating, isTrue);
      expect(readState().inactiveBoilers, isEmpty);

      ctrl.updateSupplyFullyStopped(false, totalBoilers: 3);
      expect(readState().supplyFullyStopped, isFalse);
      expect(readState().stopHotWater, isTrue);
      expect(readState().stopHeating, isFalse);

      // Сбрасываем ГВС в подачу
      ctrl.updateStopHotWater(false, totalBoilers: 3);
      expect(readState().stopHotWater, isFalse);

      // 6. Частичный останов котлов (1 из 3) НЕ отключает подачу и ресурсы принудительно
      ctrl.toggleUnitImpact(boilerNumber: 1, totalBoilers: 3);
      expect(readState().inactiveBoilers, {1});
      expect(readState().supplyFullyStopped, isFalse);
      expect(readState().stopHotWater, isFalse);
      expect(readState().stopHeating, isFalse);

      // 7. Останов ВСЕХ 3 котлов автоматически останавливает подачу, ГВС и отопление и блокирует снятие
      ctrl.toggleUnitImpact(boilerNumber: 2, totalBoilers: 3);
      ctrl.toggleUnitImpact(boilerNumber: 3, totalBoilers: 3);
      expect(readState().inactiveBoilers, {1, 2, 3});
      expect(readState().supplyFullyStopped, isTrue);
      expect(readState().supplyFullyStoppedIsDerived, isTrue);
      expect(readState().stopHotWater, isTrue);
      expect(readState().stopHeating, isTrue);

      // Пока все 3 котла стоят, нельзя вручную вернуть подачу / ГВС / отопление
      ctrl.updateSupplyFullyStopped(false, totalBoilers: 3);
      ctrl.updateStopHotWater(false, totalBoilers: 3);
      ctrl.updateStopHeating(false, totalBoilers: 3);
      expect(readState().supplyFullyStopped, isTrue);
      expect(readState().stopHotWater, isTrue);
      expect(readState().stopHeating, isTrue);

      // Возврат 1 котла в работу снимает derived полную остановку и возвращает ГВС/отопление в подачу
      ctrl.toggleUnitImpact(boilerNumber: 3, totalBoilers: 3);
      expect(readState().inactiveBoilers, {1, 2});
      expect(readState().supplyFullyStopped, isFalse);
      expect(readState().stopHotWater, isFalse);
      expect(readState().stopHeating, isFalse);
    });

    test('HouseOutageSummary & BoilerHouseMetrics never report outage residents when heating/GVS are provided and deduplicate houses', () {
      // 1. Инцидент без отключения (временный хомут) -> 0 человек без услуг, услуги подаются
      final noOutageInc = IncidentResponse(
        id: 701,
        boilerHouseId: 12,
        title: 'Свищ на трубе (поставлен хомут)',
        status: IncidentStatus.open,
        resourceHeatingStopped: 0,
        resourceHotWaterStopped: 0,
        supplyFullyStopped: false,
        isTemporaryRepair: true,
        temporaryRepairType: 'clamp',
        affectedHouseIds: const [101],
      );
      final sNoOutage = HouseOutageSummary.fromActiveIncidents(
        [noOutageInc],
        residentsCount: 161,
      );
      expect(sNoOutage.residentsAffected, 0);
      expect(sNoOutage.residentsWithoutHeating, 0);
      expect(sNoOutage.residentsWithoutHotWater, 0);
      expect(sNoOutage.affectedResidentsLabel, isNull);
      expect(sNoOutage.workingServicesLabel, 'Отопление и ГВС подаются');
      expect(sNoOutage.hasActiveTemporaryRepair, isTrue);
      expect(sNoOutage.temporaryRepairTitle, 'Хомут');

      // 2. Отключено только ГВС -> отопление подаётся, без ГВС 161 чел., без отопления 0
      final gvsOnlyInc = IncidentResponse(
        id: 702,
        boilerHouseId: 12,
        title: 'Ремонт бойлера ГВС',
        status: IncidentStatus.open,
        resourceHeatingStopped: 0,
        resourceHotWaterStopped: 1,
        supplyFullyStopped: false,
        affectedHouseIds: const [101],
      );
      final sGvsOnly = HouseOutageSummary.fromActiveIncidents(
        [gvsOnlyInc],
        residentsCount: 161,
      );
      expect(sGvsOnly.residentsWithoutHotWater, 161);
      expect(sGvsOnly.residentsWithoutHeating, 0);
      expect(sGvsOnly.affectedResidentsLabel, 'Без ГВС: 161 чел.');
      expect(sGvsOnly.workingServicesLabel, 'Отопление подаётся');

      // 3. Отключено только отопление -> ГВС подаётся, без отопления 161 чел.
      final heatOnlyInc = IncidentResponse(
        id: 703,
        boilerHouseId: 12,
        title: 'Перекрыт контур отопления',
        status: IncidentStatus.open,
        resourceHeatingStopped: 1,
        resourceHotWaterStopped: 0,
        supplyFullyStopped: false,
        affectedHouseIds: const [101],
      );
      final sHeatOnly = HouseOutageSummary.fromActiveIncidents(
        [heatOnlyInc],
        residentsCount: 161,
      );
      expect(sHeatOnly.residentsWithoutHeating, 161);
      expect(sHeatOnly.residentsWithoutHotWater, 0);
      expect(sHeatOnly.affectedResidentsLabel, 'Без отопления: 161 чел.');
      expect(sHeatOnly.workingServicesLabel, 'ГВС подаётся');

      // 4. Полная остановка через supplyFullyStopped -> оба ресурса остановлены
      final fullStopInc = IncidentResponse(
        id: 704,
        boilerHouseId: 12,
        title: 'Аварийная остановка подачи',
        status: IncidentStatus.open,
        resourceHeatingStopped: 0,
        resourceHotWaterStopped: 0,
        supplyFullyStopped: true,
        affectedHouseIds: const [101],
      );
      final sFull = HouseOutageSummary.fromActiveIncidents(
        [fullStopInc],
        residentsCount: 161,
      );
      expect(sFull.isFullOutage, isTrue);
      expect(sFull.affectedResidentsLabel, 'Без отопления и ГВС: 161 чел.');
      expect(sFull.workingServicesLabel, isNull);

      // 5. BoilerHouseMetrics: дедупликация домов (2 инцидента на одном доме != 322 чел.)
      final bh = BoilerHouseResponse(
        id: 12,
        address: 'Мирзабекова, 169',
        latitude: 42.98,
        longitude: 47.50,
        totalBoilersCount: 3,
        createdAt: '2026-01-01T00:00:00Z',
      );
      final house = SavedLocationResponse(
        id: 101,
        name: 'ул Мирзабекова, д. 173',
        latitude: 42.98,
        longitude: 47.50,
        userId: 1,
        boilerHouseId: 12,
        residentsCount: 161,
        createdAt: '2026-01-01T00:00:00Z',
      );
      final dupHeatInc = IncidentResponse(
        id: 705,
        boilerHouseId: 12,
        title: 'Вторая заявка по отоплению',
        status: IncidentStatus.open,
        resourceHeatingStopped: 1,
        resourceHotWaterStopped: 0,
        affectedHouseIds: const [101],
      );
      final metricsDedup = BoilerHouseMetrics.fromMapData(
        bh,
        MapDataState(
          boilerHouses: [bh],
          locations: [house],
          incidents: [noOutageInc, heatOnlyInc, dupHeatInc],
        ),
      );
      expect(metricsDedup.residentsWithoutHeating, 161);
      expect(metricsDedup.residentsWithoutHotWater, 0);

      // Только инцидент без отключения -> 0 без отопления и 0 без ГВС
      final metricsNoOutage = BoilerHouseMetrics.fromMapData(
        bh,
        MapDataState(
          boilerHouses: [bh],
          locations: [house],
          incidents: [noOutageInc],
        ),
      );
      expect(metricsNoOutage.residentsWithoutHeating, 0);
      expect(metricsNoOutage.residentsWithoutHotWater, 0);
    });

    testWidgets('IncidentHeaderCard hides outage residents when heating/GVS are provided and labels partial outage accurately', (tester) async {
      final houseDetail = AffectedHouseDetail(
        savedLocationId: 101,
        residentsCount: 161,
      );

      // 1. Инцидент без отключения -> зелёная плашка «Отопление и ГВС подаются», нет «Без услуг»
      final incWorking = IncidentResponse(
        id: 801,
        boilerHouseId: 12,
        title: 'Временный хомут на вводе',
        status: IncidentStatus.open,
        resourceHeatingStopped: 0,
        resourceHotWaterStopped: 0,
        supplyFullyStopped: false,
        affectedHouseDetails: [houseDetail],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            usersMapProvider.overrideWithValue(const AsyncData({})),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: IncidentHeaderCard(incident: incWorking),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Отопление и ГВС подаются'), findsOneWidget);
      expect(find.textContaining('Без услуг'), findsNothing);
      expect(find.textContaining('Без отопления'), findsNothing);
      expect(find.textContaining('Без ГВС'), findsNothing);

      // 2. Отключено только отопление -> «Без отопления: 161 чел.» + «ГВС подаётся»
      final incHeatOff = IncidentResponse(
        id: 802,
        boilerHouseId: 12,
        title: 'Ремонт контура отопления',
        status: IncidentStatus.open,
        resourceHeatingStopped: 1,
        resourceHotWaterStopped: 0,
        supplyFullyStopped: false,
        affectedHouseDetails: [houseDetail],
      );

      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('header_heat_off_scope'),
          overrides: [
            usersMapProvider.overrideWithValue(const AsyncData({})),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: IncidentHeaderCard(incident: incHeatOff),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Без отопления: 161 чел.'), findsOneWidget);
      expect(find.text('ГВС подаётся'), findsOneWidget);
      expect(find.text('Отопление остановлено'), findsOneWidget);
    });
  });
}
