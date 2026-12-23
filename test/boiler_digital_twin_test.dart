import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/boiler_house_models.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/models/telemetry_models.dart';
import 'package:teploservice_flutter/providers/boiler_digital_twin_provider.dart';
import 'package:teploservice_flutter/providers/incident_providers.dart';
import 'package:teploservice_flutter/screens/boiler_digital_twin_screen.dart';
import 'package:teploservice_flutter/screens/boiler_houses_comparison_screen.dart';
import 'package:teploservice_flutter/screens/digital_twin_pilot_kpi_screen.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';
import 'package:teploservice_flutter/utils/boiler_thermal_math.dart';
import 'package:teploservice_flutter/widgets/boiler_house/boiler_house_mini_card.dart';
import 'package:teploservice_flutter/widgets/boiler_house/digital_twin/boiler_digital_twin_canvas.dart';
import 'package:teploservice_flutter/widgets/boiler_house/digital_twin/boiler_3d_scene_layouts.dart';
import 'package:teploservice_flutter/widgets/boiler_house/digital_twin/twin_node_popover.dart';
import 'package:teploservice_flutter/widgets/boiler_house/digital_twin/boiler_live_telemetry_banner.dart';
import 'package:teploservice_flutter/widgets/boiler_house/digital_twin/ios_telemetry_trend_sheet.dart';
import 'package:teploservice_flutter/widgets/boiler_house/digital_twin/twin_appeals_tab.dart';
import 'package:teploservice_flutter/widgets/boiler_house/digital_twin/twin_efficiency_tab.dart';
import 'package:teploservice_flutter/widgets/boiler_house/digital_twin/twin_equipment_tab.dart';
import 'package:teploservice_flutter/widgets/boiler_house/digital_twin/twin_events_journal_tab.dart';
import 'package:teploservice_flutter/widgets/boiler_house/digital_twin/twin_maintenance_tab.dart';
import 'package:teploservice_flutter/widgets/incident_card.dart';
import 'package:teploservice_flutter/widgets/incident_detail/boiler_house_info_card.dart';
import 'package:teploservice_flutter/widgets/incident_filter_sheet.dart';

BoilerTelemetryLatestModel _sampleLatest({int boilersCount = 3, bool faultLast = true}) {
  final units = <UnitTelemetryModel>[
    for (int i = 1; i <= boilersCount; i++)
      UnitTelemetryModel(
        nodeKey: 'boiler_$i',
        kind: 'boiler',
        badge: '$i',
        label: 'Котёл №$i',
        equipmentUnitId: 100 + i,
        boilerNumber: i,
        state: (faultLast && i == boilersCount) ? 'stopped_fault' : 'running',
        flameOn: !(faultLast && i == boilersCount),
        loadPct: (faultLast && i == boilersCount) ? 0.0 : 58.0,
        powerGcalH: (faultLast && i == boilersCount) ? 0.0 : 1.45,
        efficiencyPct: (faultLast && i == boilersCount) ? 0.0 : 91.2,
        inventoryNumber: 'КОТ-00$i',
        modelName: 'КВ-ГМ-4.0',
        operatingHours: 14000 + i * 913,
        nextMaintenanceHoursLeft: 920,
        faultCode: (faultLast && i == boilersCount) ? 'boiler_flame_out' : null,
        faultText: (faultLast && i == boilersCount) ? 'погас факел горелки' : null,
      ),
    const UnitTelemetryModel(
      nodeKey: 'pump_h1',
      kind: 'network_pump',
      badge: 'Н',
      label: 'Сетевой насос Н-1',
      state: 'running',
      vfdHz: 46.8,
      powerKw: 18.4,
      flowM3H: 120.0,
      operatingHours: 11820,
    ),
    const UnitTelemetryModel(
      nodeKey: 'pump_h2',
      kind: 'network_pump',
      badge: 'Н',
      label: 'Сетевой насос Н-2',
      state: 'running',
      vfdHz: 44.5,
      powerKw: 16.8,
      flowM3H: 116.3,
      operatingHours: 9460,
    ),
    const UnitTelemetryModel(
      nodeKey: 'pump_makeup',
      kind: 'makeup_pump',
      badge: 'П',
      label: 'Подпиточный насос П-1',
      state: 'running',
      vfdHz: 28.0,
      powerKw: 2.1,
      flowM3H: 1.8,
    ),
    const UnitTelemetryModel(
      nodeKey: 'gas_unit',
      kind: 'gas_unit',
      badge: 'Г',
      label: 'Газовый узел ГРУ',
      state: 'running',
      valveOpen: true,
      gasPressureKgf: 1.85,
      gasFlowM3H: 339.7,
    ),
    const UnitTelemetryModel(
      nodeKey: 'electrical',
      kind: 'electrical_panel',
      badge: 'Э',
      label: 'Электрощит ГРЩ-0,4 кВ',
      state: 'running',
      inputSource: 'main',
      voltageV: 398.0,
      powerKw: 48.2,
    ),
  ];

  return BoilerTelemetryLatestModel(
    boilerHouseId: 14,
    source: 'simulator',
    scenarioCode: faultLast ? 'boiler_flame_out' : 'normal',
    measuredAt: DateTime(2026, 12, 12, 17, 3),
    isOnline: true,
    overallStatus: faultLast ? 'critical' : 'normal',
    statusHeadline: faultLast ? 'АВАРИЯ: Остановка Котёл №$boilersCount' : 'Работает штатно',
    thermalPowerGcalH: 2.9,
    thermalPowerMw: 3.37,
    installedPowerPct: 28.0,
    efficiencyPct: faultLast ? 60.8 : 91.2,
    outdoorTempC: 7.0,
    supplyTempC: 61.6,
    supplyTempTargetC: 60.0,
    supplyPressureKgf: 6.36,
    supplyFlowTH: 236.3,
    returnTempC: 49.4,
    returnPressureKgf: 4.90,
    returnFlowTH: 234.5,
    gasPressureKgf: 1.85,
    gasFlowM3H: 339.7,
    gasValveOpen: true,
    makeupFlowTH: 1.8,
    deltaTC: 12.2,
    deltaPKgf: 1.46,
    electricPowerKw: 48.2,
    gridVoltageV: 398.0,
    units: units,
  );
}

BoilerDigitalTwinModel _sampleTwin({int boilersCount = 3}) {
  final ev = BoilerTelemetryEventModel(
    id: 77,
    boilerHouseId: 14,
    equipmentUnitId: 103,
    nodeKey: 'boiler_3',
    eventCode: 'boiler_flame_out',
    severity: 'critical',
    status: 'active',
    title: 'Остановка Котёл №3',
    description: 'Погас факел горелки · мощность 2,9 Гкал/ч · КПД 60,8%',
    recommendation:
        'выяснить причину погасания факела котла №3 и выполнить повторный розжиг; котлы №1, №2 в работе',
    source: 'simulator',
    triggeredAt: DateTime(2026, 12, 12, 17, 3),
  );
  return BoilerDigitalTwinModel(
    boilerHouseId: 14,
    boilerHouseAddress: 'просп. Имама Шамиля, 14А/1',
    siteNumber: 'Уч-3',
    config: const BoilerTelemetryConfigModel(
      boilerHouseId: 14,
      tempCurveCode: '95_70',
      activeScenarioCode: 'boiler_flame_out',
    ),
    latest: _sampleLatest(boilersCount: boilersCount, faultLast: true),
    activeEvents: [ev],
    recentEvents: [ev],
    equipmentSummary: const {
      'houses_total_heat_load_gcal_h': 3.4,
      'connected_houses_count': 12,
    },
    devicesCount: 1,
  );
}

class _StubTwinNotifier extends BoilerDigitalTwinNotifier {
  final BoilerDigitalTwinState _fixed;
  _StubTwinNotifier(super.boilerHouseId, this._fixed);

  @override
  BoilerDigitalTwinState build() => _fixed;
}

class _StubPermissionNotifier extends PermissionStateNotifier {
  final PermissionSnapshot _fixed;
  _StubPermissionNotifier(this._fixed);

  @override
  PermissionSnapshot build() => _fixed;
}

void main() {
  test('TelemetryFormat formats Russian decimals, signed temperatures, and hours', () {
    expect(TelemetryFormat.numRu(61.6), '61,6');
    expect(TelemetryFormat.numRu(4.9, decimals: 2), '4,90');
    expect(TelemetryFormat.signedTemp(7.0), '+7,0°C');
    expect(TelemetryFormat.signedTemp(-12.4), '-12,4°C');
    expect(TelemetryFormat.hoursRu(16740), '16 740 ч');
  });

  testWidgets('BoilerDigitalTwinCanvas opens boiler, pump, electrical and pipe popovers (Desktop 1440×900)',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    String? trendRequestedFor;
    int? passportUnitId;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: BoilerDigitalTwinCanvas(
              latest: _sampleLatest(boilersCount: 3, faultLast: true),
              config: const BoilerTelemetryConfigModel(boilerHouseId: 14),
              activeEvents: _sampleTwin().activeEvents,
              onShowTrend: (nk, _) => trendRequestedFor = nk,
              onOpenUnitPassport: (u) => passportUnitId = u.equipmentUnitId,
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));

    // На сцене видны все пины: 1, 2, 3, Н, П, Г, Э
    expect(find.byKey(const ValueKey('twin_pin_boiler_1')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_pin_boiler_3')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_pin_pump_h1')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_pin_pump_makeup')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_pin_gas_unit')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_pin_electrical')), findsOneWidget);

    // Клик по Котлу №3 -> поповер с наработкой, ТО и кнопками тренда/паспорта
    await tester.tap(find.byKey(const ValueKey('twin_pin_boiler_3')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const ValueKey('twin_node_popover_boiler_3')), findsOneWidget);
    expect(find.text('КОТ-003'), findsOneWidget);
    expect(find.text('через 920 ч'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('twin_popover_trend_boiler_3')));
    await tester.pump();
    expect(trendRequestedFor, 'boiler_3');

    await tester.tap(find.byKey(const ValueKey('twin_popover_passport_boiler_3')));
    await tester.pump();
    expect(passportUnitId, 103);

    // Клик по электрощиту Э -> открывается поповер ГРЩ-0,4 кВ
    await tester.tap(find.byKey(const ValueKey('twin_pin_electrical')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const ValueKey('twin_node_popover_electrical')), findsOneWidget);
    expect(find.text('Электрощит ГРЩ-0,4 кВ'), findsOneWidget);

    // Клик по чипу Обратка -> открывается поповер Обратного трубопровода с T, P, G
    await tester.tap(find.textContaining('Обратка'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const ValueKey('twin_pipe_popover_returnPipe')), findsOneWidget);
    expect(find.text('Обратный трубопровод'), findsOneWidget);
    expect(find.text('49,4°C'), findsOneWidget);
    expect(find.text('4,90 кгс/см²'), findsOneWidget);
    expect(find.text('234,5 т/ч'), findsOneWidget);
  });

  test('Подача, газ и обратка не анимируют отключённые котлы', () {
    for (var i = 1; i <= 4; i++) {
      final boilers = _sampleLatest(boilersCount: i).boilers;
      final layout = Boiler3DSceneLayout.forBoilerCount(i);
      final paths = layout.activePaths(boilers, online: true);
      for (final kind in [TwinPipeKind.supply, TwinPipeKind.gas, TwinPipeKind.returnPipe]) {
        final stopped = layout.boilerSlots.last;
        final points = (paths[kind] ?? []).expand((e) => e);
        expect(points, isNot(contains(stopped.supplyDrop.last)));
        expect(points, isNot(contains(stopped.gasDrop.last)));
        expect(points, isNot(contains(stopped.returnBranch.first)));
      }
      expect(layout.activePaths(boilers, online: false), isEmpty);
      for (final (index, slot) in layout.boilerSlots.indexed) {
        expect(layout.boilerAt(slot.drumCenter), index);
        expect(layout.boilerAt(slot.burnerCenter), index);
      }
    }
  });

  testWidgets('Семь котлов на телефоне разбиты на группы 4+3 с правильными номерами', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(theme: AppTheme.lightTheme,
      home: Scaffold(body: SingleChildScrollView(child: BoilerDigitalTwinCanvas(
        latest: _sampleLatest(boilersCount: 7),
        config: const BoilerTelemetryConfigModel(boilerHouseId: 14),
        activeEvents: const [],
      )))));
    expect(find.byKey(const ValueKey('boiler_twin_3d_scene_v4')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_pin_boiler_7')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('twin_boiler_group_1')));
    await tester.pump();
    expect(find.byKey(const ValueKey('boiler_twin_3d_scene_v3')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_pin_boiler_1')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('twin_pin_boiler_7')));
    await tester.pump();
    expect(find.byType(TwinNodePopoverCard), findsOneWidget);
    expect(tester.widget<TwinNodePopoverCard>(find.byType(TwinNodePopoverCard)).unit.boilerNumber, 7);
    expect(tester.takeException(), isNull);
  });

  testWidgets('BoilerDigitalTwinCanvas selects 1/2/3/4 3D cutaway assets, keeps alert unclipped, and toggles 3D/Schematic',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    for (final count in [1, 2, 3, 4]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: BoilerDigitalTwinCanvas(
                latest: _sampleLatest(boilersCount: count, faultLast: true),
                config: const BoilerTelemetryConfigModel(boilerHouseId: 14),
                activeEvents: _sampleTwin(boilersCount: count).activeEvents,
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 150));

      expect(find.byKey(ValueKey('boiler_twin_3d_scene_v$count')), findsOneWidget);
      for (int i = 1; i <= count; i++) {
        expect(find.byKey(ValueKey('twin_pin_boiler_$i')), findsOneWidget);
      }

      // Проверяем, что алерт-баннер строго внутри полотна (никогда не обрезан слева/снизу)
      final canvasRect = tester.getRect(find.byKey(const ValueKey('boiler_digital_twin_canvas_card')));
      final alertRect = tester.getRect(find.byKey(const ValueKey('twin_alert_banner_77')));
      expect(alertRect.left, greaterThanOrEqualTo(canvasRect.left));
      expect(alertRect.right, lessThanOrEqualTo(canvasRect.right));
      expect(alertRect.top, greaterThanOrEqualTo(canvasRect.top));
      expect(alertRect.bottom, lessThanOrEqualTo(canvasRect.bottom));
      expect(tester.takeException(), isNull);
    }

    // Переключение на 2D-схему и обратно на 3D-разрез
    await tester.tap(find.byKey(const ValueKey('twin_mode_toggle_schematic')));
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.byKey(const ValueKey('boiler_twin_3d_scene_v4')), findsNothing);
    expect(find.byKey(const ValueKey('twin_pin_boiler_4')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('twin_mode_toggle_3d')));
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.byKey(const ValueKey('boiler_twin_3d_scene_v4')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('BoilerDigitalTwinScreen renders cleanly on mobile 375×812 without overflow',
      (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final fixedTwin = _sampleTwin(boilersCount: 4);
    final fixedState = BoilerDigitalTwinState(
      twin: fixedTwin,
      isLoading: false,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          boilerDigitalTwinProvider(14).overrideWith(
            () => _StubTwinNotifier(14, fixedState),
          ),
          permissionStateProvider.overrideWith(
            () => _StubPermissionNotifier(
              const PermissionSnapshot(
                permissions: {
                  PermissionKey.boilerHouseRead: true,
                  PermissionKey.equipmentRead: true,
                  PermissionKey.equipmentWrite: true,
                  PermissionKey.incidentCreate: true,
                },
                isLoaded: true,
              ),
            ),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const BoilerDigitalTwinScreen(boilerHouseId: 14),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.byKey(const ValueKey('boiler_digital_twin_screen')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_kpi_power')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_kpi_efficiency')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_kpi_outdoor')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_strip_supply')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_strip_return')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_strip_gas')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_strip_aux')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_recent_events_card')), findsOneWidget);
    expect(find.text('Последние события'), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_pin_boiler_4')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Two-step flow: tapping boiler or pump on 3D scene opens mini-card and then detailed TwinObjectDetailView',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final fixedTwin = _sampleTwin(boilersCount: 3);
    final fixedState = BoilerDigitalTwinState(
      twin: fixedTwin,
      isLoading: false,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          boilerDigitalTwinProvider(14).overrideWith(
            () => _StubTwinNotifier(14, fixedState),
          ),
          permissionStateProvider.overrideWith(
            () => _StubPermissionNotifier(
              const PermissionSnapshot(
                permissions: {
                  PermissionKey.boilerHouseRead: true,
                  PermissionKey.equipmentRead: true,
                  PermissionKey.equipmentWrite: true,
                  PermissionKey.incidentCreate: true,
                },
                isLoaded: true,
              ),
            ),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const BoilerDigitalTwinScreen(boilerHouseId: 14),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));

    // Шаг 1: клик по Котлу №3 -> открывается тёмная мини-карточка
    await tester.tap(find.byKey(const ValueKey('twin_pin_boiler_3')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const ValueKey('twin_node_popover_boiler_3')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_popover_passport_boiler_3')), findsOneWidget);

    // Шаг 2: клик «Карточка объекта» -> открывается подробная карточка «Цифровой паспорт | Текущие параметры | Диагностика»
    await tester.tap(find.byKey(const ValueKey('twin_popover_passport_boiler_3')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('twin_object_detail_dialog_boiler_3')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_object_passport_card')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_object_params_card')), findsOneWidget);
    expect(find.text('Цифровой паспорт'), findsOneWidget);
    expect(find.text('Текущие параметры'), findsOneWidget);
    expect(find.text('Диагностика'), findsOneWidget);
    expect(find.text('Погашена'), findsOneWidget);
    expect(find.text('Доступен'), findsOneWidget);

    // Возврат по кнопке «К оборудованию»
    await tester.tap(find.byKey(const ValueKey('twin_object_back_btn')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('twin_object_detail_dialog_boiler_3')), findsNothing);

    // Узел без equipmentUnitId (насос Н-1) тоже имеет «Карточка объекта» и открывает подробную карточку
    await tester.tap(find.byKey(const ValueKey('twin_pin_pump_h1')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const ValueKey('twin_popover_passport_pump_h1')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('twin_popover_passport_pump_h1')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('twin_object_detail_dialog_pump_h1')), findsOneWidget);
    expect(find.text('Частота ПЧ'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Pin colors react to ALL alarm types: boiler fault (red), makeup leak (П red), gas drop (Г amber), pump trip (Н red), AVR (Э amber)',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    // 1. Сценарий «Повышенная подпитка — возможна утечка» (как на скрине пользователя):
    //    котлы в работе, но критическая утечка подсвечивает пин П красным!
    final leakEvent = BoilerTelemetryEventModel(
      id: 88,
      boilerHouseId: 14,
      nodeKey: 'pipe_return',
      eventCode: 'network_leak_suspected',
      severity: 'critical',
      status: 'active',
      title: 'Повышенная подпитка (6,4 т/ч) — возможна утечка',
      description: 'Расход подпитки 6,4 т/ч превысил норму (3,5 т/ч).',
      source: 'simulator',
      triggeredAt: DateTime(2026, 12, 12, 17, 3),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: BoilerDigitalTwinCanvas(
              latest: _sampleLatest(boilersCount: 3, faultLast: false),
              config: const BoilerTelemetryConfigModel(boilerHouseId: 14),
              activeEvents: [leakEvent],
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 150));

    expect(find.byKey(const ValueKey('twin_pin_circle_pump_makeup_critical')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_pin_circle_boiler_1_running')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_pin_circle_boiler_2_running')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_pin_circle_boiler_3_running')), findsOneWidget);

    // 2. Авария Котла №2 + отказ насоса Н-1 + просадка газа Г + АВР на ГРЩ Э
    final multiLatest = BoilerTelemetryLatestModel(
      boilerHouseId: 14,
      source: 'simulator',
      measuredAt: DateTime(2026, 12, 12, 17, 5),
      isOnline: true,
      overallStatus: 'critical',
      units: const [
        UnitTelemetryModel(nodeKey: 'boiler_1', kind: 'boiler', badge: '1', label: 'Котёл №1', boilerNumber: 1, state: 'running', flameOn: true),
        UnitTelemetryModel(nodeKey: 'boiler_2', kind: 'boiler', badge: '2', label: 'Котёл №2', boilerNumber: 2, state: 'running', flameOn: false, faultText: 'погас факел'),
        UnitTelemetryModel(nodeKey: 'boiler_3', kind: 'boiler', badge: '3', label: 'Котёл №3', boilerNumber: 3, state: 'standby', flameOn: false),
        UnitTelemetryModel(nodeKey: 'pump_h1', kind: 'network_pump', badge: 'Н', label: 'Сетевой насос Н-1', state: 'stopped_fault', faultCode: 'vfd_trip'),
        UnitTelemetryModel(nodeKey: 'pump_h2', kind: 'network_pump', badge: 'Н', label: 'Сетевой насос Н-2', state: 'running'),
        UnitTelemetryModel(nodeKey: 'pump_makeup', kind: 'makeup_pump', badge: 'П', label: 'Подпиточный насос П-1', state: 'running'),
        UnitTelemetryModel(nodeKey: 'gas_unit', kind: 'gas_unit', badge: 'Г', label: 'Газовый узел ГРУ', state: 'running', valveOpen: true, faultCode: 'gas_pressure_low'),
        UnitTelemetryModel(nodeKey: 'electrical', kind: 'electrical_panel', badge: 'Э', label: 'Электрощит ГРЩ-0,4 кВ', state: 'running', inputSource: 'reserve_avr'),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: BoilerDigitalTwinCanvas(
              latest: multiLatest,
              config: const BoilerTelemetryConfigModel(boilerHouseId: 14),
              activeEvents: const [],
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 150));

    expect(find.byKey(const ValueKey('twin_pin_circle_boiler_1_running')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_pin_circle_boiler_2_critical')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_pin_circle_boiler_3_standby')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_pin_circle_pump_h1_critical')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_pin_circle_pump_h2_running')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_pin_circle_gas_unit_warning')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_pin_circle_electrical_warning')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('IosTelemetryTrendSheet renders time series and switches metrics', (tester) async {
    final base = DateTime(2026, 12, 12, 16, 0);
    final samples = List.generate(
      12,
      (i) => BoilerTelemetrySampleModel(
        recordedAt: base.add(Duration(minutes: i * 5)),
        thermalPowerGcalH: 4.5 - i * 0.15,
        efficiencyPct: 91.5 - i * 1.5,
        supplyTempC: 65.0 - i * 0.3,
        supplyTempTargetC: 60.0,
        returnTempC: 50.0 - i * 0.1,
        supplyPressureKgf: 6.3,
        returnPressureKgf: 4.9,
        supplyFlowTH: 236.0,
        returnFlowTH: 234.5,
        makeupFlowTH: 1.5,
        gasPressureKgf: 1.85,
        gasFlowM3H: 340.0,
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: Scaffold(
            body: IosTelemetryTrendSheet(
              boilerHouseId: 14,
              title: 'Подающий трубопровод',
              initialSamples: samples,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('ios_telemetry_trend_sheet')), findsOneWidget);
    expect(find.textContaining('T подачи'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('trend_metric_gas')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Давление газа'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('BoilerHouseMiniCard displays live telemetry strip and opens Digital Twin independently',
      (tester) async {
    bool openedTwin = false;
    bool openedFull = false;

    final bh = BoilerHouseResponse(
      id: 14,
      address: 'просп. Имама Шамиля, 14А/1',
      latitude: 42.976,
      longitude: 47.502,
      createdBy: 1,
      createdAt: '2026-12-12T10:00:00Z',
      totalBoilersCount: 3,
      siteNumber: '3',
    );
    const metrics = BoilerHouseMetrics(
      linkedHouses: [],
      totalResidents: 420,
      allIncidents: [],
      activeIncidents: [],
      colorStatus: 'normal',
      residentsWithoutHeating: 0,
      residentsWithoutHotWater: 0,
      networkNodes: [],
      pipeSegments: [],
      chambersCount: 0,
      totalLengthM: 0,
      singlePipeLengthM: 0,
      problematicSegmentsCount: 0,
    );
    final overview = TelemetryOverviewModel(
      boilerHouseId: 14,
      isOnline: true,
      source: 'iot_push',
      overallStatus: 'critical',
      statusHeadline: 'АВАРИЯ: Остановка Котёл №3',
      thermalPowerGcalH: 2.9,
      efficiencyPct: 60.8,
      supplyTempC: 61.6,
      returnTempC: 49.4,
      activeAlertsCount: 1,
      measuredAt: DateTime(2026, 12, 12, 17, 3),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: Center(
            child: BoilerHouseMiniCard(
              boilerHouse: bh,
              metrics: metrics,
              telemetryOverview: overview,
              onOpenFullCard: () => openedFull = true,
              onClose: () {},
              onOpenDigitalTwin: () => openedTwin = true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('boiler_mini_card_telemetry_strip')), findsOneWidget);
    expect(find.textContaining('61,6° / 49,4°C'), findsOneWidget);
    expect(find.textContaining('2,9 Гкал/ч'), findsOneWidget);
    expect(find.byKey(const ValueKey('boiler_mini_card_digital_twin_btn')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('boiler_mini_card_digital_twin_btn')));
    await tester.pump();
    expect(openedTwin, isTrue);
    expect(openedFull, isFalse);
  });

  test('BoilerThermalMath obeys ГОСТ 5542-2014, ПП РФ №1034, ГОСТ 32144 and temp curves parity', () {
    // 1. Температурные графики (паритет с backend temp_curves.py)
    expect(BoilerThermalMath.computeTargetTemperatures(-25.0, curveCode: '95_70'), (95.0, 70.0));
    expect(BoilerThermalMath.computeTargetTemperatures(0.0, curveCode: '95_70'), (62.0, 48.0));
    expect(BoilerThermalMath.computeTargetTemperatures(7.0, curveCode: '95_70'), (60.0, 46.2));
    expect(BoilerThermalMath.computeTargetTemperatures(-12.5, curveCode: '95_70'), (77.5, 58.8));
    expect(BoilerThermalMath.computeTargetTemperatures(-25.0, curveCode: '115_70'), (115.0, 70.0));

    final dev = BoilerThermalMath.computeCurveDeviation(
      supplyTempC: 61.0,
      outdoorTempC: 7.0,
      curveCode: '95_70',
      warnLimitC: 3.5,
    );
    expect(dev.targetSupplyC, 60.0);
    expect(dev.deviationC, 1.0);
    expect(dev.isExceedingLimit, isFalse);

    // 2. Прямой тепловой баланс по ГОСТ 5542-2014 (Qнр = 0.0080 Гкал/м³) и Q = G·ΔT/1000
    final hb = BoilerThermalMath.computeDirectBalance(
      thermalPowerGcalH: 2.90,
      gasFlowM3H: 397.5,
      supplyFlowTH: 235.8,
      supplyTempC: 61.0,
      returnTempC: 48.7,
      reportedEfficiencyPct: 60.8,
      boilers: const [
        UnitTelemetryModel(
          nodeKey: 'boiler_1',
          kind: 'boiler',
          badge: '1',
          label: 'Котёл №1',
          boilerNumber: 1,
          state: 'running',
          flameOn: true,
          powerGcalH: 1.45,
          efficiencyPct: 91.4,
        ),
        UnitTelemetryModel(
          nodeKey: 'boiler_2',
          kind: 'boiler',
          badge: '2',
          label: 'Котёл №2',
          boilerNumber: 2,
          state: 'running',
          flameOn: true,
          powerGcalH: 1.45,
          efficiencyPct: 91.0,
        ),
        UnitTelemetryModel(
          nodeKey: 'boiler_3',
          kind: 'boiler',
          badge: '3',
          label: 'Котёл №3',
          boilerNumber: 3,
          state: 'stopped_fault',
          flameOn: false,
          powerGcalH: 0.0,
          efficiencyPct: 0.0,
        ),
      ],
    );
    expect(hb.gasHeatInputGcalH, 3.18);
    expect(hb.networkThermalOutputGcalH, 2.90);
    expect(hb.directBalanceEfficiencyPct, 91.2);
    expect(hb.isBalanceAnomaly, isFalse);
    expect(hb.runningBoilersAvgEfficiencyPct, 91.2);
    expect(hb.boilerHouseAvgEfficiencyPct, 60.8);
    expect(hb.runningBoilersCount, 2);
    expect(hb.totalBoilersCount, 3);

    // Аномалия счётчика газа (Q_выр > Q_газ -> η > 100%) честно помечается
    final anomaly = BoilerThermalMath.computeDirectBalance(
      thermalPowerGcalH: 3.0,
      gasFlowM3H: 300.0, // 2.40 Гкал/ч < 3.0
    );
    expect(anomaly.isBalanceAnomaly, isTrue);

    // 3. Гидравлический баланс и невязка
    final hyd = BoilerThermalMath.computeHydraulicBalance(
      supplyFlowTH: 235.4,
      returnFlowTH: 233.6,
      makeupFlowTH: 1.8,
      maxMakeupFlowTH: 3.5,
      makeupPump: const UnitTelemetryModel(
        nodeKey: 'pump_makeup',
        kind: 'makeup_pump',
        badge: 'П',
        label: 'ПН-1',
        vfdHz: 28.0,
        headM: 35.0,
      ),
    );
    expect(hyd.imbalanceTH, 0.0);
    expect(hyd.isLeakExceeded, isFalse);
    expect(hyd.makeupPressureKgf, 3.5);
    expect(hyd.makeupPumpLoadPct, 56.0);
    expect(
      BoilerThermalMath.formatHydraulicBalanceLine(hyd),
      'Баланс: подача 235,4 т/ч = обратка 233,6 т/ч + подпитка 1,8 т/ч (невязка 0,0 т/ч)',
    );

    // 4. 3-фазный баланс ГРЩ-0,4 кВ (основной ввод + АВР + отсутствие датчиков)
    final elMain = BoilerThermalMath.computeElectricalBalance(
      electricPowerKw: 65.0,
      gridVoltageV: 398.0,
      avrOnReserve: false,
    );
    expect(elMain.hasData, isTrue);
    expect(elMain.totalCurrentA, closeTo(102.5, 0.2));
    expect((elMain.input1.powerKw! + elMain.input2.powerKw! - elMain.totalPowerKw!).abs(), lessThan(1e-6));
    expect((elMain.input1.currentA! + elMain.input2.currentA! - elMain.totalCurrentA!).abs(), lessThan(1e-6));
    expect(elMain.input1.isActiveLoad, isTrue);
    expect(elMain.input2.isActiveLoad, isFalse);

    final elAvr = BoilerThermalMath.computeElectricalBalance(
      electricPowerKw: 65.0,
      gridVoltageV: 386.0,
      avrOnReserve: true,
    );
    expect(elAvr.input1.isFault, isTrue);
    expect(elAvr.input1.powerKw, 0.0);
    expect(elAvr.input2.isActiveLoad, isTrue);
    expect(elAvr.input2.powerKw, 65.0);

    final partial = BoilerThermalMath.computeElectricalBalance(input2CurrentA: 19.5);
    expect(partial.hasData, isTrue);
    expect(partial.input2.currentA, 19.5);
    expect(partial.input1.currentA, isNull);
    expect(partial.input1.powerKw, isNull);
    expect(partial.totalPowerKw, isNull);
    expect(partial.frequencyHz, isNull);
    expect(partial.cosPhi, isNull);

    final elEmpty = BoilerThermalMath.computeElectricalBalance();
    expect(elEmpty.hasData, isFalse);
    expect(elEmpty.totalCurrentA, isNull);
  });

  testWidgets(
      'Full Parameters & Trends dashboard renders all 4 sections, dual charts and exact math on Desktop 1440×900 and Mobile 375×812',
      (tester) async {
    final base = DateTime(2026, 12, 13, 1, 10);
    final samples = List.generate(
      14,
      (i) => BoilerTelemetrySampleModel(
        recordedAt: base.add(Duration(minutes: i * 2)),
        thermalPowerGcalH: 2.90,
        efficiencyPct: 60.8,
        outdoorTempC: 7.0,
        supplyTempC: 61.0 + (i % 2) * 0.1,
        supplyTempTargetC: 60.0,
        returnTempC: 48.7,
        supplyPressureKgf: 6.33,
        returnPressureKgf: 4.85,
        supplyFlowTH: 235.4,
        returnFlowTH: 233.6,
        makeupFlowTH: 1.8,
        gasPressureKgf: 1.82,
        gasFlowM3H: 397.5,
        electricPowerKw: 65.0,
      ),
    );
    final latest = BoilerTelemetryLatestModel(
      boilerHouseId: 14,
      source: 'simulator',
      scenarioCode: 'boiler_flame_out',
      measuredAt: DateTime(2026, 12, 13, 1, 36),
      isOnline: true,
      overallStatus: 'critical',
      thermalPowerGcalH: 2.90,
      thermalPowerMw: 3.37,
      efficiencyPct: 60.8,
      outdoorTempC: 7.0,
      supplyTempC: 61.0,
      supplyTempTargetC: 60.0,
      supplyPressureKgf: 6.33,
      supplyFlowTH: 235.4,
      returnTempC: 48.7,
      returnPressureKgf: 4.85,
      returnFlowTH: 233.6,
      gasPressureKgf: 1.82,
      gasFlowM3H: 397.5,
      gasValveOpen: true,
      makeupFlowTH: 1.8,
      deltaTC: 12.3,
      deltaPKgf: 1.48,
      electricPowerKw: 65.0,
      gridVoltageV: 398.0,
      units: _sampleLatest(boilersCount: 3, faultLast: true).units,
    );

    // 1. Desktop 1440×900 (Light)
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: IosTelemetryTrendSheet(
              boilerHouseId: 14,
              title: 'Котёл №3',
              boilerHouseAddress: 'просп. Имама Шамиля, 14А/1',
              initialLatest: latest,
              initialConfig: const BoilerTelemetryConfigModel(
                boilerHouseId: 14,
                tempCurveCode: '95_70',
                maxMakeupFlowTH: 2.0,
              ),
              initialSamples: samples,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('trend_section_io_params')), findsOneWidget);
    expect(find.byKey(const ValueKey('trend_section_water_makeup')), findsOneWidget);
    expect(find.byKey(const ValueKey('trend_section_charts')), findsOneWidget);
    expect(find.byKey(const ValueKey('trend_section_electrical')), findsOneWidget);
    expect(find.byKey(const ValueKey('trend_dual_temp_chart')), findsOneWidget);
    expect(find.byKey(const ValueKey('trend_dual_flow_chart')), findsOneWidget);
    expect(find.byKey(const ValueKey('trend_math_verification_strip')), findsOneWidget);
    expect(find.textContaining('Параметры и тренды · просп. Имама Шамиля, 14А/1'), findsOneWidget);
    expect(find.text('КПД по прямому балансу'), findsOneWidget);
    expect(find.text('3,18 Гкал/ч'), findsOneWidget);
    expect(find.text('Штатный режим: утечки трассы восполняются'), findsOneWidget);
    expect(
      find.textContaining('Баланс: подача 235,4 т/ч = обратка 233,6 т/ч + подпитка 1,8 т/ч (невязка 0,0 т/ч)'),
      findsOneWidget,
    );
    expect(find.textContaining('График 95/70:'), findsOneWidget);
    expect(find.byKey(const ValueKey('trend_grsh_input_1')), findsOneWidget);
    expect(find.byKey(const ValueKey('trend_grsh_input_2')), findsOneWidget);
    expect(find.byKey(const ValueKey('trend_grsh_total')), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 2. Mobile 375×812 (Dark + сценарий превышения подпитки -> красная тревога утечки)
    tester.view.physicalSize = const Size(375, 812);
    final leakSamples = samples
        .map(
          (s) => BoilerTelemetrySampleModel(
            recordedAt: s.recordedAt,
            thermalPowerGcalH: s.thermalPowerGcalH,
            efficiencyPct: s.efficiencyPct,
            outdoorTempC: s.outdoorTempC,
            supplyTempC: s.supplyTempC,
            supplyTempTargetC: s.supplyTempTargetC,
            returnTempC: s.returnTempC,
            supplyPressureKgf: s.supplyPressureKgf,
            returnPressureKgf: 1.45,
            supplyFlowTH: 235.4,
            returnFlowTH: 229.0,
            makeupFlowTH: 6.4,
            gasPressureKgf: s.gasPressureKgf,
            gasFlowM3H: s.gasFlowM3H,
            electricPowerKw: 70.0,
          ),
        )
        .toList();

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: Scaffold(
            body: IosTelemetryTrendSheet(
              boilerHouseId: 14,
              title: 'Подпитка ПН-1',
              boilerHouseAddress: 'просп. Имама Шамиля, 14А/1',
              initialConfig: const BoilerTelemetryConfigModel(
                boilerHouseId: 14,
                tempCurveCode: '95_70',
                maxMakeupFlowTH: 3.5,
              ),
              initialSamples: leakSamples,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('trend_leak_status_banner')), findsOneWidget);
    expect(find.textContaining('Авария подпитки (6,4 > 3,5 т/ч)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('TelemetryFormat pressure conversion (kgf | bar | mpa) and direct 2-input GRSh math', () {
    expect(TelemetryFormat.formatPressure(6.33, unit: 'kgf'), '6,33 кгс/см²');
    expect(TelemetryFormat.formatPressure(6.33, unit: 'bar'), '6,21 бар');
    expect(TelemetryFormat.formatPressure(6.33, unit: 'mpa'), '0,621 МПа');

    final el2 = BoilerThermalMath.computeElectricalBalance(
      input1VoltageV: 386.0,
      input1CurrentA: 174.0,
      input1PowerKw: 109.0,
      input2VoltageV: 384.0,
      input2CurrentA: 161.0,
      input2PowerKw: 101.0,
      cosPhi: 0.94,
      gridFrequencyHz: 50.0,
    );
    expect(el2.hasData, isTrue);
    expect(el2.totalPowerKw, 210.0);
    expect(el2.totalCurrentA, 335.0);
    expect(el2.input1.isActiveLoad, isTrue);
    expect(el2.input2.isActiveLoad, isTrue);
    expect(el2.cosPhi, 0.94);
  });

  testWidgets('Phase 1: 7-section desktop shell (single-window Overview) and Comparison screen',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final fixedTwin = _sampleTwin(boilersCount: 3);
    final fixedState = BoilerDigitalTwinState(twin: fixedTwin, isLoading: false);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          boilerDigitalTwinProvider(14).overrideWith(() => _StubTwinNotifier(14, fixedState)),
          permissionStateProvider.overrideWith(
            () => _StubPermissionNotifier(
              const PermissionSnapshot(
                permissions: {
                  PermissionKey.boilerHouseRead: true,
                  PermissionKey.equipmentRead: true,
                  PermissionKey.equipmentWrite: true,
                  PermissionKey.incidentCreate: true,
                },
                isLoaded: true,
              ),
            ),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const BoilerDigitalTwinScreen(boilerHouseId: 14),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));

    // Desktop сайдбар + однооконная правая панель Сл. 6
    expect(find.byKey(const ValueKey('twin_desktop_sidebar')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_desktop_summary_panel')), findsOneWidget);

    // Переключение по вкладкам: Оборудование -> Эффективность -> Обслуживание -> Заявки -> Журнал
    await tester.tap(find.byKey(const ValueKey('twin_nav_equipment')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('twin_tab_equipment_body')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('twin_nav_efficiency')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('twin_tab_efficiency_body')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('twin_nav_maintenance')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('twin_tab_maintenance_body')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('twin_nav_appeals')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('twin_tab_appeals_body')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('twin_nav_journal')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('twin_tab_journal_body')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Phase 1: BoilerHousesComparisonScreen filters, sorts and renders on Desktop & Mobile',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    BoilerHouseComparisonItemModel? tapped;
    const cmpItems = [
      BoilerHouseComparisonItemModel(
        boilerHouseId: 14,
        address: 'просп. Имама Шамиля, 14А/1',
        isOnline: true,
        source: 'iot_push',
        overallStatus: 'critical',
        totalBoilersCount: 3,
        runningBoilersCount: 2,
        faultyBoilersCount: 1,
        connectedHousesCount: 12,
        thermalPowerGcalH: 2.9,
        efficiencyPct: 60.8,
        supplyTempC: 61.0,
        supplyTempTargetC: 68.0,
        tempDeviationC: -7.0,
        makeupFlowTH: 1.8,
        specificGasM3PerGcal: 137.1,
        activeAlertsCount: 1,
      ),
      BoilerHouseComparisonItemModel(
        boilerHouseId: 15,
        address: 'ул. Гамидова, 45Б',
        isOnline: true,
        source: 'iot_push',
        overallStatus: 'normal',
        totalBoilersCount: 2,
        runningBoilersCount: 2,
        faultyBoilersCount: 0,
        connectedHousesCount: 8,
        thermalPowerGcalH: 3.4,
        efficiencyPct: 91.8,
        supplyTempC: 60.5,
        supplyTempTargetC: 60.0,
        tempDeviationC: 0.5,
        makeupFlowTH: 1.1,
        specificGasM3PerGcal: 136.0,
        activeAlertsCount: 0,
      ),
    ];

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: BoilerHousesComparisonScreen(
            initialItems: cmpItems,
            onSelectBoilerHouse: (it) => tapped = it,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('boiler_houses_comparison_screen')), findsOneWidget);
    expect(find.byKey(const ValueKey('cmp_row_14')), findsOneWidget);
    expect(find.byKey(const ValueKey('cmp_row_15')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('cmp_filter_deviation')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cmp_row_14')), findsOneWidget);
    expect(find.byKey(const ValueKey('cmp_row_15')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('cmp_row_14')));
    await tester.pump();
    expect(tapped?.boilerHouseId, 14);

    // Mobile 375×812 (Dark)
    tester.view.physicalSize = const Size(375, 812);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: BoilerHousesComparisonScreen(
            initialItems: const [
              BoilerHouseComparisonItemModel(
                boilerHouseId: 14,
                address: 'просп. Имама Шамиля, 14А/1',
                isOnline: true,
                source: 'iot_push',
                overallStatus: 'critical',
                totalBoilersCount: 3,
                runningBoilersCount: 2,
                faultyBoilersCount: 1,
                connectedHousesCount: 12,
                thermalPowerGcalH: 2.9,
                installedPowerPct: 58.0,
                efficiencyPct: 60.8,
                supplyTempC: 61.0,
                returnTempC: 49.0,
                supplyTempTargetC: 68.0,
                tempDeviationC: -7.0,
                makeupFlowTH: 1.8,
                specificGasM3PerGcal: 137.1,
                activeAlertsCount: 1,
                activeIncidentsCount: 2,
              ),
            ],
            onSelectBoilerHouse: (it) => tapped = it,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cmp_row_14')), findsOneWidget);
    expect(find.textContaining('58% уст.'), findsOneWidget);
    expect(find.textContaining('Заявок: 2'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Phase 1 iOS 27.2.1: read-only user sees Pilot KPI, pressure unit converts in trends, Dark 1440×900 & 375×812 zero overflow',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final fixedTwin = _sampleTwin(boilersCount: 3);
    final fixedState = BoilerDigitalTwinState(twin: fixedTwin, isLoading: false);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          boilerDigitalTwinProvider(14).overrideWith(() => _StubTwinNotifier(14, fixedState)),
          permissionStateProvider.overrideWith(
            () => _StubPermissionNotifier(
              const PermissionSnapshot(
                permissions: {PermissionKey.boilerHouseRead: true},
                isLoaded: true,
              ),
            ),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const BoilerDigitalTwinScreen(boilerHouseId: 14),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));

    // Read-only user sees KPI button and sidebar KPI action, but not Settings/Scenario
    expect(find.byKey(const ValueKey('twin_pilot_kpi_btn')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_sidebar_pilot_kpi_btn')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_settings_btn')), findsNothing);
    expect(tester.takeException(), isNull);

    // Mobile 375×812 Dark theme renders cleanly with compact nav bar
    tester.view.physicalSize = const Size(375, 812);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const ValueKey('twin_compact_navbar')), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Pressure unit 'bar' converts values in detail trend chart
    tester.view.physicalSize = const Size(1280, 860);
    final base = DateTime(2026, 12, 13, 1, 0);
    final samples = List.generate(
      6,
      (i) => BoilerTelemetrySampleModel(
        recordedAt: base.add(Duration(minutes: i * 5)),
        supplyPressureKgf: 6.33,
        returnPressureKgf: 4.90,
        gasPressureKgf: 1.85,
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('phase1_pressure_bar_scope'),
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: Scaffold(
            body: IosTelemetryTrendSheet(
              boilerHouseId: 14,
              title: 'Давление сети',
              initialConfig: const BoilerTelemetryConfigModel(
                boilerHouseId: 14,
                pressureUnit: 'bar',
              ),
              initialSamples: samples,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final pressureBtn = find.byKey(const ValueKey('trend_metric_pressure'));
    await tester.ensureVisible(pressureBtn);
    await tester.pumpAndSettle();
    await tester.tap(pressureBtn);
    await tester.pumpAndSettle();
    expect(find.textContaining('P подачи'), findsOneWidget);
    expect(find.textContaining('6,2 бар'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Phase 2: TwinEventsJournalTab shows 3 severity levels, SLA MTTA/MTTR, filters and escalates without overflow',
      (tester) async {
    expect(TelemetryFormat.durationRu(45), '45 с');
    expect(TelemetryFormat.durationRu(252), '4 мин 12 с');
    expect(TelemetryFormat.durationRu(4680), '1 ч 18 мин');

    final journal = TelemetryEventsJournalModel(
      total: 3,
      warningCount: 1,
      alarmCount: 1,
      criticalCount: 1,
      activeCount: 2,
      escalatedCount: 1,
      avgMttaSeconds: 185,
      avgMttrSeconds: 640,
      items: [
        BoilerTelemetryEventModel(
          id: 1,
          boilerHouseId: 14,
          boilerHouseAddress: 'просп. Имама Шамиля, 14А/1',
          eventCode: 'gas_leak_alarm',
          severity: 'critical',
          status: 'active',
          title: 'Авария загазованности: метан CH₄',
          description: 'Сработал сигнализатор в котельном зале',
          recommendation: 'Проверить клапан ГРУ и эвакуировать персонал',
          source: 'iot_push',
          triggeredAt: DateTime(2026, 12, 13, 1, 10),
          escalationLevel: 1,
          escalatedAt: DateTime(2026, 12, 13, 1, 15),
        ),
        BoilerTelemetryEventModel(
          id: 2,
          boilerHouseId: 14,
          boilerHouseAddress: 'просп. Имама Шамиля, 14А/1',
          eventCode: 'boiler_flame_out',
          severity: 'alarm',
          status: 'acknowledged',
          title: 'Остановка Котёл №3',
          source: 'iot_push',
          triggeredAt: DateTime(2026, 12, 13, 1, 5),
          mttaSeconds: 185,
          ackComment: 'Бригада выехала',
        ),
        BoilerTelemetryEventModel(
          id: 3,
          boilerHouseId: 14,
          boilerHouseAddress: 'просп. Имама Шамиля, 14А/1',
          eventCode: 'supply_temp_undercool',
          severity: 'warning',
          status: 'resolved',
          title: 'Недотоп подачи: 68,5°C',
          source: 'iot_push',
          triggeredAt: DateTime(2026, 12, 13, 0, 40),
          mttrSeconds: 640,
        ),
      ],
    );

    int? escalatedId;
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: TwinEventsJournalTab(
                boilerHouseId: 14,
                boilerHouseAddress: 'просп. Имама Шамиля, 14А/1',
                initialJournal: journal,
                canAck: true,
                canCreateIncident: true,
                onEscalate: (ev) async => escalatedId = ev.id,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('journal_level_warning')), findsOneWidget);
    expect(find.byKey(const ValueKey('journal_level_alarm')), findsOneWidget);
    expect(find.byKey(const ValueKey('journal_level_critical')), findsOneWidget);
    expect(find.text('3 мин 5 с'), findsWidgets);
    expect(find.text('Эскалация ур. 1'), findsOneWidget);
    expect(find.byKey(const ValueKey('journal_event_1')), findsOneWidget);
    expect(find.byKey(const ValueKey('journal_event_2')), findsOneWidget);
    expect(find.byKey(const ValueKey('journal_event_3')), findsOneWidget);

    // Фильтр по уровню «Критическая» оставляет только событие #1
    await tester.tap(find.byKey(const ValueKey('journal_level_critical')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('journal_event_1')), findsOneWidget);
    expect(find.byKey(const ValueKey('journal_event_2')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('journal_escalate_1')));
    await tester.pump();
    expect(escalatedId, 1);

    // Mobile 375×812 Dark — 0 overflow
    tester.view.physicalSize = const Size(375, 812);
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('phase2_mobile_dark_scope'),
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: TwinEventsJournalTab(
                boilerHouseId: 14,
                boilerHouseAddress: 'просп. Имама Шамиля, 14А/1',
                initialJournal: journal,
                canAck: true,
                canCreateIncident: true,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('journal_event_1')), findsOneWidget);
    expect(find.text('Эскалация ур. 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('Phase 3: BoilerThermalMath efficiency parity (kgce/Gcal, integral efficiency, RUB overrun)', () {
    expect(BoilerThermalMath.gasM3ToKgce(137.5, gasLhvKcalM3: 8000.0), 157.1);
    expect(
      BoilerThermalMath.computeIntegralEfficiencyPct(totalHeatGcal: 4.0, totalGasM3: 550.0),
      90.9,
    );
    expect(
      BoilerThermalMath.computeResourceOverrunRub(
        totalHeatGcal: 4.0,
        specificGasM3PerGcal: 137.5,
        normGasM3PerGcal: 139.0,
        gasTariffRubM3: 7.5,
        specificElectricKwhPerGcal: 20.0,
        normElectricKwhPerGcal: 22.0,
        electricTariffRubKwh: 6.8,
        specificWaterM3PerGcal: 0.5,
        normWaterM3PerGcal: 0.6,
        waterTariffRubM3: 45.0,
      ),
      -117.0,
    );
  });

  testWidgets(
      'Phase 3: TwinEfficiencyTab renders 4 KPI cards, RUB balance, daily chart on Desktop & Mobile without overflow',
      (tester) async {
    final now = DateTime.utc(2026, 12, 13, 10, 0);
    final report = BoilerEfficiencyReportModel(
      boilerHouseId: 14,
      boilerHouseAddress: 'просп. Имама Шамиля, 14А/1',
      period: '7d',
      dateFrom: now.subtract(const Duration(days: 7)),
      dateTo: now,
      hasData: true,
      sourceMode: 'real',
      samplesCount: 48,
      coveredHours: 24.0,
      totalHeatGcal: 60.0,
      totalGasM3: 8250.0,
      totalElectricKwh: 1200.0,
      totalWaterM3: 30.0,
      efficiencyPct: 90.9,
      specificGasM3PerGcal: 137.5,
      specificGasKgcePerGcal: 157.1,
      specificElectricKwhPerGcal: 20.0,
      specificWaterM3PerGcal: 0.5,
      efficiencyDeltaPct: 0.9,
      gasDeltaM3PerGcal: -1.5,
      electricDeltaKwhPerGcal: -2.0,
      waterDeltaM3PerGcal: -0.1,
      gasCostRub: 61875,
      electricCostRub: 8160,
      waterCostRub: 1350,
      totalCostRub: 71385,
      gasOverrunRub: -675,
      electricOverrunRub: -816,
      waterOverrunRub: -270,
      totalOverrunRub: -1761,
      benchmark: const BoilerEfficiencyBenchmarkModel(boilerHouseId: 14),
      dailySeries: const [
        EfficiencyDailyPointModel(
          date: '2026-12-11',
          heatGcal: 28.0,
          gasM3: 3850.0,
          electricKwh: 560.0,
          waterM3: 14.0,
          efficiencyPct: 90.9,
          specificGasM3Gcal: 137.5,
          specificGasKgceGcal: 157.1,
          specificElectricKwhGcal: 20.0,
          specificWaterM3Gcal: 0.5,
          overrunRub: -822,
          samplesCount: 24,
          coveredHours: 12.0,
        ),
        EfficiencyDailyPointModel(
          date: '2026-12-12',
          heatGcal: 32.0,
          gasM3: 4400.0,
          electricKwh: 640.0,
          waterM3: 16.0,
          efficiencyPct: 91.2,
          specificGasM3Gcal: 137.5,
          specificGasKgceGcal: 157.1,
          specificElectricKwhGcal: 20.0,
          specificWaterM3Gcal: 0.5,
          overrunRub: -939,
          samplesCount: 24,
          coveredHours: 12.0,
        ),
      ],
    );

    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: TwinEfficiencyTab(
                boilerHouseId: 14,
                boilerHouseAddress: 'просп. Имама Шамиля, 14А/1',
                canWrite: true,
                initialReport: report,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('eff_kpi_eta')), findsOneWidget);
    expect(find.byKey(const ValueKey('eff_kpi_gas')), findsOneWidget);
    expect(find.byKey(const ValueKey('eff_kpi_electric')), findsOneWidget);
    expect(find.byKey(const ValueKey('eff_kpi_water')), findsOneWidget);
    expect(find.byKey(const ValueKey('eff_financial_badge')), findsOneWidget);
    expect(find.textContaining('157,1 кг у.т./Гкал'), findsOneWidget);

    // Переключение графика на Газ
    await tester.tap(find.byKey(const ValueKey('eff_chart_gas')));
    await tester.pumpAndSettle();

    // Открытие iOS-диалога нормативов и тарифов
    await tester.tap(find.byKey(const ValueKey('eff_benchmarks_btn')));
    await tester.pumpAndSettle();
    expect(find.text('Нормативы и тарифы'), findsOneWidget);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();

    // Проверка на Mobile 375×812 (Light) — 0 overflow
    tester.view.physicalSize = const Size(375, 812);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('eff_kpi_gas')), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Проверка Dark-темы + режима «Рейтинг сети» на Desktop 1440×900 и Mobile 375×812
    const summary = [
      BoilerEfficiencySummaryItemModel(
        boilerHouseId: 14,
        address: 'просп. Имама Шамиля, 14А/1',
        hasData: true,
        coveredHours: 24.0,
        totalHeatGcal: 60.0,
        efficiencyPct: 90.9,
        specificGasM3PerGcal: 137.5,
        specificElectricKwhPerGcal: 20.0,
        specificWaterM3PerGcal: 0.5,
        totalOverrunRub: -1761,
        status: 'efficient',
      ),
      BoilerEfficiencySummaryItemModel(
        boilerHouseId: 15,
        address: 'ул. Гамидова, 18',
        hasData: true,
        coveredHours: 24.0,
        totalHeatGcal: 42.0,
        efficiencyPct: 84.2,
        specificGasM3PerGcal: 151.0,
        specificElectricKwhPerGcal: 26.5,
        specificWaterM3PerGcal: 0.85,
        totalOverrunRub: 4820,
        status: 'overrun',
      ),
    ];

    tester.view.physicalSize = const Size(1440, 900);
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('phase3_dark_rating_scope'),
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: TwinEfficiencyTab(
                boilerHouseId: 14,
                boilerHouseAddress: 'просп. Имама Шамиля, 14А/1',
                canWrite: true,
                initialReport: report,
                initialSummary: summary,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('eff_view_rating')));
    await tester.pumpAndSettle();
    expect(find.textContaining('ул. Гамидова, 18'), findsOneWidget);
    expect(find.text('Перерасход'), findsOneWidget);

    tester.view.physicalSize = const Size(375, 812);
    await tester.pumpAndSettle();
    expect(find.textContaining('ул. Гамидова, 18'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Phase 4: TwinEquipmentTab & TwinMaintenanceTab render grouped catalog, runtime bars, verifications and complete task without overflow',
      (tester) async {
    final latest = _sampleLatest(boilersCount: 3, faultLast: true);
    final twin = BoilerDigitalTwinModel(
      boilerHouseId: 14,
      boilerHouseAddress: 'просп. Имама Шамиля, 14А/1',
      config: const BoilerTelemetryConfigModel(boilerHouseId: 14),
      latest: latest,
      equipmentSummary: const {
        'installed_thermal_power_gcal_h': 9.0,
        'available_thermal_power_gcal_h': 6.0,
        'houses_total_heat_load_gcal_h': 5.2,
      },
    );

    final now = DateTime.utc(2026, 12, 13, 12, 0);
    final overview = BoilerHouseMaintenanceOverviewModel(
      boilerHouseId: 14,
      overdueCount: 1,
      dueSoonCount: 1,
      scheduledCount: 1,
      completedCount: 3,
      verificationsOverdueCount: 1,
      verificationsDue30dCount: 0,
      tasks: [
        MaintenanceTaskModel(
          id: 10,
          boilerHouseId: 14,
          equipmentUnitId: 101,
          equipmentUnitName: 'Котёл №1',
          taskType: 'to_hours',
          title: 'ТО-1 котла (чистка горелки)',
          intervalHours: 500,
          dueAtHours: 1500,
          currentOperatingHours: 1540,
          hoursRemaining: -40,
          progressPct: 100.0,
          status: 'overdue',
          createdAt: now,
        ),
        MaintenanceTaskModel(
          id: 11,
          boilerHouseId: 14,
          equipmentUnitId: 102,
          equipmentUnitName: 'Котёл №2',
          taskType: 'to_hours',
          title: 'ТО-2 котла',
          intervalHours: 1000,
          dueAtHours: 2000,
          currentOperatingHours: 1900,
          hoursRemaining: 100,
          progressPct: 90.0,
          status: 'due_soon',
          createdAt: now,
        ),
      ],
      unitProgress: const [
        MaintenanceUnitProgressModel(
          unitId: 101,
          unitName: 'Котёл №1',
          unitType: 'boiler',
          boilerNumber: 1,
          operatingHours: 1540,
          nextTaskId: 10,
          nextTaskTitle: 'ТО-1 котла',
          nextDueHours: 1500,
          hoursRemaining: -40,
          progressPct: 100.0,
          healthStatus: 'overdue',
        ),
      ],
      verificationsDue: [
        VerificationDueModel(
          componentId: 501,
          boilerHouseId: 14,
          equipmentUnitId: 101,
          equipmentUnitName: 'Котёл №1',
          slotName: 'Датчик газа CH4',
          category: 'instrumentation',
          model: 'СИГМА-03',
          nextVerificationAt: now.subtract(const Duration(days: 5)),
          daysLeft: -5,
          isOverdue: true,
        ),
      ],
      recentHistory: [
        MaintenanceHistoryItemModel(
          id: 90,
          eventType: 'maintenance',
          equipmentUnitName: 'Котёл №1',
          notes: 'Плановая ревизия арматуры',
          performedAt: now.subtract(const Duration(days: 10)),
        ),
      ],
    );

    int? completedTaskId;
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  TwinEquipmentTab(
                    twin: twin,
                    latest: latest,
                    onOpenUnit: (_) {},
                  ),
                  const SizedBox(height: 16),
                  TwinMaintenanceTab(
                    boilerHouseId: 14,
                    canWrite: true,
                    initialOverview: overview,
                    onCompleteTaskOverride: (task, _) async => completedTaskId = task.id,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('twin_tab_equipment_body')), findsOneWidget);
    expect(find.byKey(const ValueKey('equip_unit_card_boiler_1')), findsOneWidget);
    expect(find.byKey(const ValueKey('twin_tab_maintenance_body')), findsOneWidget);
    expect(find.byKey(const ValueKey('maint_cnt_overdue')), findsOneWidget);
    expect(find.text('Датчик газа CH4'), findsOneWidget);

    // Фильтрация аварийных агрегатов
    await tester.tap(find.byKey(const ValueKey('equip_filter_alert')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('equip_unit_card_boiler_3')), findsOneWidget);
    expect(find.byKey(const ValueKey('equip_unit_card_boiler_1')), findsNothing);

    // Выполнение задачи ТО через диалог подтверждения
    await tester.ensureVisible(find.byKey(const ValueKey('maint_complete_btn_10')));
    await tester.tap(find.byKey(const ValueKey('maint_complete_btn_10')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('maint_confirm_complete_btn')));
    await tester.pumpAndSettle();
    expect(completedTaskId, 10);

    // Открытие iOS-диалога создания задачи ТО и проверка валидации
    await tester.ensureVisible(find.byKey(const ValueKey('maint_add_task_btn')));
    await tester.tap(find.byKey(const ValueKey('maint_add_task_btn')));
    await tester.pumpAndSettle();
    expect(find.text('Новая задача ТО / Поверки'), findsOneWidget);
    await tester.tap(find.text('Создать'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Укажите название'), findsOneWidget);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();

    // Mobile 375×812 Light — 0 overflow
    tester.view.physicalSize = const Size(375, 812);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('twin_tab_maintenance_body')), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Mobile 375×812 Dark — 0 overflow
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('phase4_mobile_dark_scope'),
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: Column(
                children: [
                  TwinEquipmentTab(
                    twin: twin,
                    latest: latest,
                    onOpenUnit: (_) {},
                  ),
                  const SizedBox(height: 16),
                  TwinMaintenanceTab(
                    boilerHouseId: 14,
                    canWrite: true,
                    initialOverview: overview,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('equip_unit_card_boiler_1')), findsOneWidget);
    expect(find.byKey(const ValueKey('maint_cnt_overdue')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Учебный ответ из архива нельзя использовать для ГИС или скопировать', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const training = IncidentTelemetryVerificationModel(
      id: 90,
      incidentId: 501,
      verdict: 'confirmed',
      telemetryEvidence: {'include_simulator': true},
      draftResidentReply: 'Устаревший учебный ответ',
    );
    final appeals = BoilerHouseAppealsModel(
      boilerHouseId: 14,
      total: 1,
      insufficientCount: 1,
      items: [
        AppealVerificationItemModel(
          incidentId: 501,
          title: 'Проверка режима',
          status: 'open',
          createdAt: DateTime.utc(2026, 12, 13),
          isGisAppeal: true,
          verification: training,
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(
                children: [
                  TwinAppealsTab(boilerHouseId: 14, canWrite: true, initialAppeals: appeals),
                  const IncidentTelemetryVerificationCard(
                    incidentId: 501,
                    isGisAppeal: true,
                    canEdit: true,
                    initialVerification: training,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Тренажёр'), findsNWidgets(2));
    expect(find.text('Перепроверить'), findsNWidgets(2));
    expect(find.text('Подставить в ГИС'), findsNothing);
    expect(find.text('Копировать ответ'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Двойник показывает отозванные заявки только в завершённых', (
    tester,
  ) async {
    final appeals = BoilerHouseAppealsModel.fromJson({
      'boiler_house_id': 14,
      'total': 3,
      'in_progress_count': 1,
      'resolved_count': 2,
      'items': [
        for (final (id, status) in [(1, 'closed'), (2, 'open'), (3, 'open')])
          {
            'incident_id': id,
            'title': 'Заявка $id',
            'status': status,
            'created_at': '2026-12-01T10:00:00Z',
            'is_gis_appeal': true,
            if (id != 3) 'gis_appeal_status': '  ОТОЗВАНО ',
            if (id == 2) 'verification': {
              'incident_id': id,
              'recovery_status': 'pending',
              'draft_resident_reply': 'Черновик',
              'resolution_sla_minutes': 19,
            },
          },
      ],
    });
    int? opened;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: TwinAppealsTab(
                boilerHouseId: 14,
                initialAppeals: appeals,
                canWrite: true,
                onOpenIncidentById: (id) => opened = id,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Отозвано'), findsNWidgets(2));
    expect(find.text('Подставить в ГИС'), findsNothing);
    expect(find.textContaining('Ожидает пост-контроля'), findsNothing);
    expect(find.textContaining('Устранение:'), findsNothing);
    await tester.tap(find.text('В работе: 1'));
    await tester.pumpAndSettle();
    expect(find.text('Отозвано'), findsNothing);
    expect(find.text('Заявка 3'), findsOneWidget);
    await tester.tap(find.text('Завершено: 2'));
    await tester.pumpAndSettle();
    expect(find.text('Отозвано'), findsNWidgets(2));
    expect(find.text('Заявка 3'), findsNothing);
    final action = find.text('Открыть инцидент').first;
    await tester.ensureVisible(action);
    await tester.pumpAndSettle();
    await tester.tap(action);
    expect(opened, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Phase 5: TwinAppealsTab and IncidentTelemetryVerificationCard render verdicts, disclaimer, recovery and filters without overflow',
      (tester) async {
    final now = DateTime.utc(2026, 12, 13, 12, 0);
    final vConf = IncidentTelemetryVerificationModel(
      id: 1,
      incidentId: 501,
      boilerHouseId: 14,
      analysisWindowMinutes: 120,
      checkedFromAt: now.subtract(const Duration(hours: 2)),
      checkedToAt: now,
      verdict: 'confirmed',
      verdictSummary: 'Подтверждено данными: подача 59,0°C при графике 70,0°C.',
      telemetryEvidence: const {
        'avg_supply_temp_c': 59.0,
        'avg_supply_temp_target_c': 70.0,
        'min_delta_p_kgf': 0.9,
      },
      disclaimerText: 'Предварительная диагностика по данным котельной.',
      draftResidentReply: 'По обращению №ГИС-501 подтверждено отклонение...',
      responseSlaMinutes: 14,
      resolutionSlaMinutes: 95,
      recoveryStatus: 'verified',
    );
    final vRelapse = IncidentTelemetryVerificationModel(
      id: 2,
      incidentId: 502,
      boilerHouseId: 14,
      verdict: 'not_confirmed',
      verdictSummary: 'Не подтверждено на котельной: параметры в норме.',
      disclaimerText: 'Нормальные параметры на источнике не исключают проблем внутри дома.',
      recoveryStatus: 'relapse',
    );

    final appeals = BoilerHouseAppealsModel(
      boilerHouseId: 14,
      total: 2,
      confirmedCount: 1,
      notConfirmedCount: 1,
      inProgressCount: 1,
      resolvedCount: 1,
      verifiedRecoveryCount: 1,
      relapseCount: 1,
      avgResponseSlaMinutes: 14,
      avgResolutionSlaMinutes: 95,
      items: [
        AppealVerificationItemModel(
          incidentId: 501,
          title: 'Холодные батареи в кв. 12',
          description: 'Стояк еле тёплый',
          status: 'resolved',
          createdAt: now.subtract(const Duration(hours: 3)),
          isGisAppeal: true,
          gisAppealNumber: 'ГИС-501',
          gisPremisesNumber: '12',
          houseAddresses: const ['ул. Дахадаева, 29'],
          verification: vConf,
        ),
        AppealVerificationItemModel(
          incidentId: 502,
          title: 'Слабый нагрев полотенцесушителя',
          status: 'open',
          createdAt: now.subtract(const Duration(hours: 1)),
          houseAddresses: const ['ул. Дахадаева, 31'],
          verification: vRelapse,
        ),
      ],
    );

    int? reverifiedId;
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  TwinAppealsTab(
                    boilerHouseId: 14,
                    canWrite: true,
                    initialAppeals: appeals,
                    onReverifyOverride: (id) async => reverifiedId = id,
                  ),
                  const SizedBox(height: 16),
                  IncidentTelemetryVerificationCard(
                    incidentId: 501,
                    isGisAppeal: true,
                    canEdit: true,
                    initialVerification: vConf,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('twin_tab_appeals_body')), findsOneWidget);
    expect(find.byKey(const ValueKey('appeal_card_501')), findsOneWidget);
    expect(find.byKey(const ValueKey('appeal_card_502')), findsOneWidget);
    expect(find.byKey(const ValueKey('incident_telemetry_verification_card')), findsOneWidget);
    expect(find.textContaining('Восстановление подтверждено'), findsWidgets);
    expect(find.text('Подставить в ГИС'), findsNWidgets(2));
    expect(find.text('Копировать ответ'), findsNWidgets(2));

    // Фильтр «Подтверждено данными» оставляет только #501
    await tester.tap(find.byKey(const ValueKey('appeals_cnt_confirmed')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('appeal_card_501')), findsOneWidget);
    expect(find.byKey(const ValueKey('appeal_card_502')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('appeal_reverify_501')));
    await tester.pump();
    expect(reverifiedId, 501);

    // Mobile 375×812 Light — 0 overflow
    tester.view.physicalSize = const Size(375, 812);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('incident_telemetry_verification_card')), findsOneWidget);
    expect(find.textContaining('1 ч 35 мин'), findsWidgets);
    expect(tester.takeException(), isNull);

    // Mobile 375×812 Dark — 0 overflow
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('phase5_mobile_dark_scope'),
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: Column(
                children: [
                  TwinAppealsTab(
                    boilerHouseId: 14,
                    canWrite: true,
                    initialAppeals: appeals,
                  ),
                  const SizedBox(height: 16),
                  IncidentTelemetryVerificationCard(
                    incidentId: 501,
                    isGisAppeal: true,
                    canEdit: true,
                    incidentStatus: 'resolved',
                    initialVerification: vConf,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('appeal_card_501')), findsOneWidget);
    expect(find.byKey(const ValueKey('incident_telemetry_verification_card')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Phase 6: DigitalTwinPilotKpiScreen renders 4 KPI blocks and boiler house rows on Desktop & Mobile without overflow',
      (tester) async {
    final now = DateTime.utc(2026, 12, 13, 12, 0);
    final kpi = PilotKpiReportModel(
      period: '30d',
      dateFrom: now.subtract(const Duration(days: 30)),
      dateTo: now,
      boilerHousesCount: 2,
      connectedBoilerHousesCount: 1,
      monitoring: const PilotKpiMonitoringModel(
        totalEvents: 14,
        earlyWarningsCount: 9,
        alarmsCount: 4,
        criticalsCount: 1,
        escalatedCount: 2,
        avgMttaSeconds: 185,
        avgMttrSeconds: 1420,
        avgDataQualityScore: 92.5,
      ),
      appeals: const PilotKpiAppealsModel(
        totalAppeals: 10,
        confirmedCount: 6,
        confirmedPct: 60.0,
        notConfirmedCount: 3,
        notConfirmedPct: 30.0,
        insufficientCount: 1,
        insufficientPct: 10.0,
        verifiedRecoveryCount: 5,
        verifiedRecoveryPct: 83.3,
        relapseCount: 1,
        avgResponseSlaMinutes: 14,
        avgResolutionSlaMinutes: 88,
      ),
      operations: const PilotKpiOperationsModel(
        confirmedNetworkDispatches: 6,
        inHouseUkDispatches: 3,
        falseCallsCount: 1,
        pendingDispatches: 0,
        avoidedFalseVisitsPct: 40.0,
      ),
      efficiency: const PilotKpiEfficiencyModel(
        totalHeatGcal: 420.5,
        weightedEfficiencyPct: 91.2,
        avgSpecificGasM3Gcal: 137.0,
        avgSpecificGasKgceGcal: 156.6,
        avgSpecificElectricKwhGcal: 19.8,
        avgSpecificWaterM3Gcal: 0.48,
        totalOverrunRub: -12450,
        estimatedSavingsRub: 12450,
      ),
      byBoilerHouse: const [
        PilotKpiBoilerHouseRowModel(
          boilerHouseId: 14,
          address: 'просп. Имама Шамиля, 14А/1',
          commissioningStage: 4,
          dataQualityScore: 93,
          eventsCount: 8,
          avgMttaSeconds: 160,
          appealsCount: 6,
          appealsConfirmedPct: 66.7,
          efficiencyPct: 91.2,
          specificGasM3Gcal: 137.0,
          overrunRub: -12450,
        ),
      ],
    );

    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: DigitalTwinPilotKpiScreen(initialReport: kpi),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('pilot_block_monitoring')), findsOneWidget);
    expect(find.byKey(const ValueKey('pilot_block_appeals')), findsOneWidget);
    expect(find.byKey(const ValueKey('pilot_block_operations')), findsOneWidget);
    expect(find.byKey(const ValueKey('pilot_block_efficiency')), findsOneWidget);
    expect(find.textContaining('просп. Имама Шамиля, 14А/1'), findsOneWidget);

    // Mobile 375×812 Light — 0 overflow
    tester.view.physicalSize = const Size(375, 812);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('pilot_block_efficiency')), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Desktop 1440×900 & Mobile 375×812 Dark — 0 overflow
    tester.view.physicalSize = const Size(1440, 900);
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('phase6_dark_scope'),
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: DigitalTwinPilotKpiScreen(initialReport: kpi),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('pilot_period_7d')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('pilot_block_monitoring')), findsOneWidget);

    tester.view.physicalSize = const Size(375, 812);
    await tester.pumpAndSettle();
    expect(find.textContaining('просп. Имама Шамиля, 14А/1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Incidents integration: BoilerLiveTelemetryBanner & BoilerHouseInfoCard show LIVE metrics & open Twin (Desktop Light + Mobile Dark)',
      (tester) async {
    final liveOverview = TelemetryOverviewModel(
      boilerHouseId: 14,
      isOnline: true,
      source: 'iot_push',
      overallStatus: 'alarm',
      statusHeadline: 'Недотоп подачи −6,5°C',
      supplyTempC: 61.5,
      returnTempC: 49.2,
      thermalPowerGcalH: 3.1,
      efficiencyPct: 86.4,
      activeAlertsCount: 2,
      measuredAt: DateTime(2026, 12, 13, 12, 0),
    );
    var openedTwinCount = 0;

    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: BoilerHouseInfoCard(
                boilerHouse: BoilerHouseSummary(
                  id: 14,
                  address: 'просп. Имама Шамиля, 14А/1',
                  latitude: 42.98,
                  longitude: 47.50,
                  siteNumber: '4',
                  siteManager: 'Иванов А.А.',
                  totalBoilersCount: 3,
                  hasActiveIncidents: 1,
                  activeIncidentsCount: 1,
                ),
                canReadEquipment: false,
                canOpenDigitalTwin: true,
                overrideTelemetry: liveOverview,
                onOpenDigitalTwinOverride: () => openedTwinCount++,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('boiler_live_telemetry_banner_14')), findsOneWidget);
    expect(find.text('LIVE · Авария'), findsOneWidget);
    expect(find.textContaining('61,5 / 49,2 °C'), findsOneWidget);
    expect(find.textContaining('Тревог: 2'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('open_digital_twin_banner_btn_14')));
    await tester.pump();
    expect(openedTwinCount, 1);

    // Mobile 375×812 Dark — full banner with headline, 0 overflow
    tester.view.physicalSize = const Size(375, 812);
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('inc_banner_mobile_dark'),
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(12),
              child: BoilerLiveTelemetryBanner(
                boilerHouseId: 14,
                boilerHouseAddress: 'просп. Имама Шамиля, 14А/1',
                overrideOverview: liveOverview,
                onOpenTwinOverride: () => openedTwinCount++,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Недотоп подачи −6,5°C'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Incidents integration: IncidentCard telemetry badges, IncidentFilterSheet telemetry filter & VerificationCard Twin button',
      (tester) async {
    // 1. Model parsing check
    final sum = IncidentTelemetryVerificationSummaryModel.fromJson(const {
      'incident_id': 77,
      'boiler_house_id': 14,
      'boiler_house_address': 'ул. Гамидова, 45Б',
      'verdict': 'confirmed',
      'recovery_status': 'relapse',
      'response_sla_minutes': 9,
    });
    expect(sum.isConfirmed, isTrue);
    expect(sum.isRelapse, isTrue);
    expect(sum.verdictLabel, 'Подтв. телеметрией');
    expect(sum.recoveryShortLabel, 'Рецидив!');

    // 2. IncidentCard badges on Mobile 375×812
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const Scaffold(
            body: SingleChildScrollView(
              child: IncidentCard(
                incidentId: 77,
                title: 'Низкая температура подачи',
                location: 'Котельная: ул. Гамидова, 45Б',
                timestamp: 'с 13.12.2026 09:00',
                statusText: 'Активен',
                isStatusActive: true,
                affectedPopulationCount: 340,
                telemetryVerdict: 'confirmed',
                telemetryRecoveryStatus: 'relapse',
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('incident_card_verdict_77')), findsOneWidget);
    expect(find.byKey(const ValueKey('incident_card_recovery_77')), findsOneWidget);
    expect(find.text('Подтв. телем.'), findsOneWidget);
    expect(find.text('Рецидив!'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 3. IncidentFilterSheet switches telemetryFilter
    final container = ProviderContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const Scaffold(
            body: SingleChildScrollView(child: IncidentFilterSheet()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('ВЕРИФИКАЦИЯ ТЕЛЕМЕТРИЕЙ'), findsOneWidget);
    await tester.tap(find.text('Рецидив!'));
    await tester.pumpAndSettle();
    expect(
      container.read(incidentFilterProvider).telemetryFilter,
      IncidentTelemetryFilter.relapse,
    );
    await tester.tap(find.text('Сбросить'));
    await tester.pumpAndSettle();
    expect(
      container.read(incidentFilterProvider).telemetryFilter,
      IncidentTelemetryFilter.all,
    );

    // 4. IncidentTelemetryVerificationCard shows resolved boiler house + opens Twin
    int? openedBhId;
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('verif_card_open_twin_scope'),
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: IncidentTelemetryVerificationCard(
                incidentId: 77,
                canEdit: true,
                incidentStatus: 'resolved',
                onOpenDigitalTwin: (bhId, _) => openedBhId = bhId,
                initialVerification: const IncidentTelemetryVerificationModel(
                  id: 1,
                  incidentId: 77,
                  boilerHouseId: 14,
                  boilerHouseAddress: 'ул. Гамидова, 45Б',
                  verdict: 'confirmed',
                  verdictSummary: 'Подтверждено данными котельной.',
                  recoveryStatus: 'pending',
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('ул. Гамидова, 45Б'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('verif_card_open_twin_14')));
    await tester.pump();
    expect(openedBhId, 14);
    expect(tester.takeException(), isNull);
  });
}
