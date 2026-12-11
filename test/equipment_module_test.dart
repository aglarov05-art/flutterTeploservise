import 'dart:convert';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/boiler_house_models.dart';
import 'package:teploservice_flutter/models/equipment_models.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/providers/map_providers.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/sync_worker.dart';
import 'package:teploservice_flutter/widgets/boiler_house/boiler_house_mini_card.dart';
import 'package:teploservice_flutter/widgets/equipment/component_replace_dialog.dart';
import 'package:teploservice_flutter/widgets/equipment/equipment_unit_detail_sheet.dart';
import 'package:teploservice_flutter/widgets/equipment/incident_equipment_defects_card.dart';

class _TestPermissionNotifier extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
        permissions: {
          'equipment.read': true,
          'equipment.write': true,
          'equipment.delete': true,
        },
        isLoaded: true,
      );
}

void main() {
  group('SyncWorker приоритет equipment_batch и глубокий UUID-резолвинг', () {
    test('equipment_batch имеет приоритет строго выше incident', () {
      expect(
        SyncWorker.dependencyRank('equipment_batch'),
        lessThan(SyncWorker.dependencyRank('incident')),
      );

      final now = DateTime.now();
      final items = [
        PendingChangeDb(
          id: 1,
          entityType: 'incident',
          actionType: 'create',
          createdAt: now,
          syncStatus: 'pending',
        ),
        PendingChangeDb(
          id: 2,
          entityType: 'equipment_batch',
          actionType: 'batch',
          createdAt: now.add(const Duration(seconds: 5)),
          syncStatus: 'pending',
        ),
      ];
      final sorted = SyncWorker.sortByDependencyOrder(items);
      expect(sorted.first.entityType, 'equipment_batch');
      expect(sorted.last.entityType, 'incident');
    });

    test(
      'resolveIncidentEquipmentRefs резолвит UUID в корне и внутри каждого элемента equipment_defects',
      () async {
        const unitUuid = '11111111-1111-1111-1111-111111111111';
        const compUuid1 = '22222222-2222-2222-2222-222222222222';
        const compUuid2 = '33333333-3333-3333-3333-333333333333';

        final payload = <String, dynamic>{
          'boiler_house_id': 10,
          'title': 'Офлайн-авария котла',
          'equipment_unit_local_uuid': unitUuid,
          'boiler_stopped': true,
          'equipment_defects': [
            {
              'local_uuid': 'aaaa',
              'equipment_unit_local_uuid': unitUuid,
              'component_local_uuid': compUuid1,
              'failure_mode': 'ignition_flame_failure',
              'required_action': 'replace',
            },
            {
              'local_uuid': 'bbbb',
              'equipment_unit_local_uuid': unitUuid,
              'component_local_uuid': compUuid2,
              'failure_mode': 'leak_rupture',
              'required_action': 'repair',
            },
          ],
        };

        await SyncWorker.resolveIncidentEquipmentRefs(
          payload,
          resolveUnitId: (u) async => u == unitUuid ? 42 : null,
          resolveComponentId: (c) async {
            if (c == compUuid1) return 101;
            if (c == compUuid2) return 102;
            return null;
          },
          hasPendingEquipmentBatch: () async => false,
        );

        expect(payload['equipment_unit_id'], 42);
        final defs = payload['equipment_defects'] as List;
        expect((defs[0] as Map)['equipment_unit_id'], 42);
        expect((defs[0] as Map)['component_id'], 101);
        expect((defs[1] as Map)['equipment_unit_id'], 42);
        expect((defs[1] as Map)['component_id'], 102);
      },
    );

    test(
      'resolveIncidentEquipmentRefs поддерживает JSON-строку equipmentDefectsJson и откладывает при pending equipment_batch',
      () async {
        const compUuid = '44444444-4444-4444-4444-444444444444';
        final payload = <String, dynamic>{
          'equipmentDefectsJson': jsonEncode([
            {
              'local_uuid': 'cccc',
              'component_local_uuid': compUuid,
              'failure_mode': 'other',
              'required_action': 'repair',
            },
          ]),
        };

        // Пока equipment_batch не отправлен и ID ещё null → выбрасывает ожидание зависимости
        await expectLater(
          () => SyncWorker.resolveIncidentEquipmentRefs(
            payload,
            resolveUnitId: (_) async => null,
            resolveComponentId: (_) async => null,
            hasPendingEquipmentBatch: () async => true,
          ),
          throwsA(anything),
        );

        // После синхронизации ID резолвится внутри массива и JSON-строки
        await SyncWorker.resolveIncidentEquipmentRefs(
          payload,
          resolveUnitId: (_) async => null,
          resolveComponentId: (c) async => c == compUuid ? 505 : null,
          hasPendingEquipmentBatch: () async => false,
        );
        expect((payload['equipment_defects'] as List).first['component_id'], 505);
        final decoded = jsonDecode(payload['equipmentDefectsJson'] as String) as List;
        expect((decoded.first as Map)['component_id'], 505);
      },
    );

    test(
      'SyncRepository.applyEquipmentBatchSyncResult обновляет PendingChanges инцидента (корень + массив equipment_defects)',
      () async {
        final db = AppDatabase.forTesting(NativeDatabase.memory());
        final repo = SyncRepository(db);
        try {
          const uUuid = 'u-offline-1';
          const cUuid = 'c-offline-1';

          await repo.saveEquipmentUnitOffline(
            const BoilerEquipmentUnitModel(
              localUuid: uUuid,
              boilerHouseId: 7,
              unitType: 'boiler',
              boilerNumber: 1,
              name: 'Котёл №1',
            ),
          );
          await repo.saveEquipmentComponentOffline(
            const EquipmentComponentModel(
              localUuid: cUuid,
              boilerHouseId: 7,
              equipmentUnitLocalUuid: uUuid,
              slotName: 'Горелка',
              category: 'burner',
            ),
          );

          await repo.saveIncidentOffline(
            create: IncidentCreate(
              boilerHouseId: 7,
              title: 'Офлайн срыв пламени',
              equipmentUnitLocalUuid: uUuid,
              boilerStopped: true,
              equipmentDefects: const [
                IncidentEquipmentDefectDraft(
                  localUuid: 'd-1',
                  equipmentUnitLocalUuid: uUuid,
                  componentLocalUuid: cUuid,
                  componentCategory: 'burner',
                  failureMode: 'ignition_flame_failure',
                  requiredAction: 'replace',
                ),
              ],
            ),
          );

          await repo.applyEquipmentBatchSyncResult(
            const EquipmentBatchSyncResult(
              unitIdMap: {uUuid: 88},
              componentIdMap: {cUuid: 99},
              units: [
                BoilerEquipmentUnitModel(
                  id: 88,
                  localUuid: uUuid,
                  boilerHouseId: 7,
                  unitType: 'boiler',
                  boilerNumber: 1,
                  name: 'Котёл №1',
                ),
              ],
              components: [
                EquipmentComponentModel(
                  id: 99,
                  localUuid: cUuid,
                  boilerHouseId: 7,
                  equipmentUnitId: 88,
                  slotName: 'Горелка',
                  category: 'burner',
                ),
              ],
            ),
          );

          final pending = await (db.select(db.pendingChanges)
                ..where((t) => t.entityType.equals('incident')))
              .getSingle();
          final decoded = SyncRepository.decodePayload(pending);
          expect(decoded['equipment_unit_id'], 88);
          final defs = decoded['equipment_defects'] as List;
          expect((defs.first as Map)['equipment_unit_id'], 88);
          expect((defs.first as Map)['component_id'], 99);
        } finally {
          await db.close();
        }
      },
    );
  });

  group('Доменные расчёты мощности и дельты замены', () {
    test('computeOffline считает установленную/располагаемую мощность, дефицит и потребность в резерве', () {
      final summary = BoilerHouseEquipmentSummaryModel.computeOffline(
        boilerHouseId: 1,
        units: const [
          BoilerEquipmentUnitModel(
            id: 1,
            localUuid: 'u1',
            boilerHouseId: 1,
            unitType: 'boiler',
            boilerNumber: 1,
            name: 'Котёл №1',
            status: 'active',
            ratedThermalPowerMw: 1.5,
            actualThermalPowerMw: 1.5,
          ),
          BoilerEquipmentUnitModel(
            id: 2,
            localUuid: 'u2',
            boilerHouseId: 1,
            unitType: 'boiler',
            boilerNumber: 2,
            name: 'Котёл №2',
            status: 'faulty',
            ratedThermalPowerMw: 1.5,
            actualThermalPowerMw: 1.5,
          ),
        ],
        components: const [
          EquipmentComponentModel(
            id: 10,
            localUuid: 'c1',
            boilerHouseId: 1,
            equipmentUnitId: 2,
            slotName: 'Горелка',
            category: 'burner',
            status: 'faulty',
          ),
        ],
        connectedHousesCount: 4,
        housesHeatLoadHeatingGcalH: 1.4,
        housesHeatLoadDhwGcalH: 0.4,
      );

      expect(summary.boilersTotal, 2);
      expect(summary.boilersByStatus['active'], 1);
      expect(summary.boilersByStatus['faulty'], 1);
      expect(summary.installedThermalPowerMw, closeTo(3.0, 0.01));
      expect(summary.availableThermalPowerMw, closeTo(1.5, 0.01));
      expect(summary.housesTotalHeatLoadGcalH, closeTo(1.8, 0.01));
      // 1.5 МВт ≈ 1.29 Гкал/ч < 1.8 Гкал/ч → дефицит
      expect(summary.hasPowerDeficit, isTrue);
      expect(summary.faultyComponentsCount, 1);
    });

    test('computeReplacePreviewDelta классифицирует upgraded (+50%), downgraded (-25%) и analog', () {
      const oldBurner = EquipmentComponentModel(
        id: 1,
        localUuid: 'b1',
        boilerHouseId: 1,
        slotName: 'Горелка',
        category: 'burner',
        thermalPowerKw: 1200,
      );

      final up = computeReplacePreviewDelta(oldComp: oldBurner, newThermalKw: 1800);
      expect(up.eventType, 'upgraded');
      expect(up.deltaPercent, 50.0);

      final down = computeReplacePreviewDelta(oldComp: oldBurner, newThermalKw: 900);
      expect(down.eventType, 'downgraded');
      expect(down.deltaPercent, -25.0);

      final same = computeReplacePreviewDelta(oldComp: oldBurner, newThermalKw: 1200);
      expect(same.eventType, 'replaced');
      expect(same.deltaPercent, isNull);
    });
  });

  group('Widget-тесты UI оборудования и дефектов инцидента', () {
    testWidgets('BoilerHouseMiniCard показывает сводку котлов, мощность и ДЕФИЦИТ', (tester) async {
      final bh = BoilerHouseResponse(
        id: 1,
        address: 'ул. Энергетиков, 12',
        latitude: 55.75,
        longitude: 37.61,
        totalBoilersCount: 2,
        createdAt: '2026-01-01T00:00:00Z',
      );
      final metrics = BoilerHouseMetrics.fromMapData(bh, MapDataState());
      const eqSummary = BoilerHouseEquipmentSummaryModel(
        boilerHouseId: 1,
        boilersTotal: 2,
        boilersByStatus: {'active': 1, 'faulty': 1},
        availableThermalPowerMw: 1.2,
        availableThermalPowerGcalH: 1.03,
        housesTotalHeatLoadGcalH: 1.50,
        hasPowerDeficit: true,
      );

      bool opened = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BoilerHouseMiniCard(
              boilerHouse: bh,
              metrics: metrics,
              equipmentSummary: eqSummary,
              onOpenFullCard: () => opened = true,
              onClose: () {},
            ),
          ),
        ),
      );

      expect(find.byKey(const ValueKey('boiler_mini_card_equipment_strip')), findsOneWidget);
      expect(find.textContaining('Котлы (2): 1 раб. / 1 авар.'), findsOneWidget);
      expect(find.textContaining('ДЕФИЦИТ'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('boiler_house_mini_card_surface')));
      expect(opened, isTrue);
    });

    testWidgets('EquipmentUnitDetailSheet рендерит 4 вкладки (Паспорт, Схема, Запчасти, История)', (tester) async {
      const detail = EquipmentUnitDetailModel(
        unit: BoilerEquipmentUnitModel(
          id: 10,
          localUuid: 'u10',
          boilerHouseId: 1,
          unitType: 'boiler',
          boilerNumber: 1,
          name: 'Котёл №1',
          model: 'КВ-ГМ-1.5',
          status: 'active',
          ratedThermalPowerMw: 1.5,
          actualThermalPowerMw: 1.8,
        ),
        components: [
          EquipmentComponentModel(
            id: 55,
            localUuid: 'c55',
            boilerHouseId: 1,
            equipmentUnitId: 10,
            slotName: 'Основная горелка',
            category: 'burner',
            manufacturer: 'CIB UNIGAS',
            model: 'P91',
            articleSku: 'UNIGAS-P91',
            thermalPowerKw: 1800,
            failuresCount1y: 2,
          ),
        ],
        changeLogs: [
          EquipmentChangeLogModel(
            id: 1,
            localUuid: 'l1',
            boilerHouseId: 1,
            equipmentUnitId: 10,
            componentSlotName: 'Основная горелка',
            eventType: 'upgraded',
            changesDiff: [
              EquipmentChangeDiffItem(
                field: 'thermal_power_kw',
                label: 'Тепловая мощность',
                oldValue: 1200,
                newValue: 1800,
                unit: 'кВт',
                deltaPercent: 50.0,
              ),
            ],
            performedAt: '2026-12-10T10:00:00Z',
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            permissionStateProvider.overrideWith(_TestPermissionNotifier.new),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: EquipmentUnitDetailSheet(
                unitId: 10,
                boilerHouseId: 1,
                initialDetail: detail,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Котёл №1'), findsOneWidget);
      expect(find.text('Паспорт'), findsOneWidget);
      expect(find.text('Схема (0)'), findsOneWidget);
      expect(find.text('Запчасти (1)'), findsOneWidget);
      expect(find.text('История (1)'), findsOneWidget);

      // Переключаемся на вкладку «Запчасти»
      await tester.tap(find.text('Запчасти (1)'));
      await tester.pumpAndSettle();
      expect(find.text('Основная горелка'), findsOneWidget);
      expect(find.textContaining('UNIGAS-P91'), findsOneWidget);
      expect(find.text('Отказов за год: 2'), findsOneWidget);

      // Переключаемся на вкладку «История»
      await tester.tap(find.text('История (1)'));
      await tester.pumpAndSettle();
      expect(find.textContaining('1200 → 1800 кВт (+50.0%)'), findsOneWidget);
    });

    testWidgets('IncidentEquipmentDefectsCard показывает SKU для снабжения и кнопки бригады', (tester) async {
      final inc = IncidentResponse(
        id: 77,
        boilerHouseId: 1,
        title: 'Срыв пламени Котла №1',
        status: IncidentStatus.open,
        boilerStopped: true,
        equipmentUnitId: 10,
        equipmentUnit: const EquipmentUnitBrief(
          id: 10,
          localUuid: 'u10',
          unitType: 'boiler',
          boilerNumber: 1,
          name: 'Котёл №1',
          model: 'КВ-ГМ-1.5',
          status: 'faulty',
        ),
        equipmentDefects: const [
          IncidentEquipmentDefectModel(
            id: 301,
            localUuid: 'd301',
            incidentId: 77,
            equipmentUnitId: 10,
            componentId: 55,
            componentSlotName: 'Основная горелка',
            componentCategory: 'burner',
            manufacturer: 'CIB UNIGAS',
            model: 'P71',
            articleSku: 'UNIGAS-P71',
            failureMode: 'ignition_flame_failure',
            requiredAction: 'replace',
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: IncidentEquipmentDefectsCard(
                  incident: inc,
                  canAct: true,
                  onUpdated: () async {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('incident_equipment_defects_card')), findsOneWidget);
      expect(find.textContaining('Котёл остановлен'), findsOneWidget);
      expect(find.textContaining('UNIGAS-P71'), findsOneWidget);
      expect(find.byKey(const ValueKey('incident_defect_replace_btn_301')), findsOneWidget);
      expect(find.byKey(const ValueKey('incident_defect_repaired_btn_301')), findsOneWidget);
    });
  });
}
