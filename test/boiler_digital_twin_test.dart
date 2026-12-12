import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/boiler_house_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/models/telemetry_models.dart';
import 'package:teploservice_flutter/providers/boiler_digital_twin_provider.dart';
import 'package:teploservice_flutter/screens/boiler_digital_twin_screen.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';
import 'package:teploservice_flutter/widgets/boiler_house/boiler_house_mini_card.dart';
import 'package:teploservice_flutter/widgets/boiler_house/digital_twin/boiler_digital_twin_canvas.dart';
import 'package:teploservice_flutter/widgets/boiler_house/digital_twin/ios_telemetry_trend_sheet.dart';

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
}
