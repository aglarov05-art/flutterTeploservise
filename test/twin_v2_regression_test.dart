import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/telemetry_models.dart';
import 'package:teploservice_flutter/providers/boiler_digital_twin_provider.dart';
import 'package:teploservice_flutter/screens/digital_twin_pilot_kpi_screen.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/services/telemetry_service.dart';
import 'package:teploservice_flutter/widgets/boiler_house/boiler_map_telemetry.dart';
import 'package:teploservice_flutter/widgets/boiler_house/digital_twin/twin_events_journal_tab.dart';
import 'package:teploservice_flutter/widgets/boiler_house/digital_twin/twin_training_network.dart';
import 'package:teploservice_flutter/widgets/boiler_house/digital_twin/twin_node_popover.dart';

class _Database extends Fake implements AppDatabase {}

class _Socket extends Fake implements RealtimeService {
  final frames = StreamController<Map<String, dynamic>>.broadcast();

  @override
  Stream<Map<String, dynamic>> get onBoilerTelemetry => frames.stream;

  @override
  Stream<Map<String, dynamic>> get onBoilerTelemetryAlert =>
      const Stream.empty();
}

BoilerTelemetryLatestModel _reading({String? scenario, double supply = 60}) =>
    BoilerTelemetryLatestModel(
      boilerHouseId: 42,
      source: scenario == null ? 'iot_push' : 'simulator',
      scenarioCode: scenario,
      measuredAt: DateTime.utc(2026, 12, 12, 17, 3),
      isOnline: true,
      overallStatus: 'alarm',
      supplyTempC: supply,
    );

class _Backend extends Fake implements TelemetryService {
  String? scenario;
  final offsets = <int>[];
  final slowPage = Completer<TelemetryEventsJournalModel>();
  (int, int)? escalated;
  bool unreachable = false;

  @override
  Future<BoilerTelemetryLatestModel?> getCachedLatest(
    int boilerHouseId,
  ) async => null;

  @override
  Future<List<TelemetryScenarioInfo>> fetchScenarios() async => [];

  @override
  Future<BoilerDigitalTwinModel> fetchDigitalTwin(int boilerHouseId) async =>
      BoilerDigitalTwinModel(
        boilerHouseId: boilerHouseId,
        boilerHouseAddress: 'Котельная №42',
        config: BoilerTelemetryConfigModel(
          boilerHouseId: boilerHouseId,
          activeScenarioCode: scenario,
        ),
        latest: _reading(scenario: scenario),
      );

  @override
  Future<List<TelemetryOverviewModel>> getCachedOverview() async => [];

  @override
  Future<List<TelemetryOverviewModel>> fetchOverview() async {
    if (unreachable) throw StateError('Нет связи');
    return [
      TelemetryOverviewModel.fromJson(_reading(scenario: scenario).toJson()),
    ];
  }

  @override
  Future<({String? activeScenarioCode, BoilerTelemetryLatestModel? latest})>
  runScenario(
    int boilerHouseId, {
    required String? scenarioCode,
    int tickIndex = 0,
    bool seedHistory = false,
    int seedDays = 1,
    double outdoorTempC = 7.0,
  }) async {
    if (tickIndex == 0) scenario = scenarioCode == 'stop' ? null : scenarioCode;
    return (activeScenarioCode: scenario, latest: _reading(scenario: scenario));
  }

  @override
  Future<TelemetryEventsJournalModel> fetchEventsJournal({
    int? boilerHouseId,
    String? severity,
    String? status,
    bool escalatedOnly = false,
    DateTime? dateFrom,
    DateTime? dateTo,
    String? search,
    int limit = 100,
    int offset = 0,
  }) async {
    offsets.add(offset);
    if (severity == 'warning') return slowPage.future;
    return TelemetryEventsJournalModel(
      total: 101,
      items: [
        BoilerTelemetryEventModel(
          id: offset + 1,
          boilerHouseId: boilerHouseId ?? 87,
          eventCode: 'undercool',
          source: 'iot_push',
          title: 'Отклонение от графика',
          severity: severity ?? 'alarm',
          status: 'active',
          triggeredAt: DateTime.utc(2026, 12, 12),
        ),
      ],
    );
  }

  @override
  Future<BoilerTelemetryEventModel> escalateEvent(
    int boilerHouseId,
    int eventId, {
    int? targetUserId,
  }) async {
    escalated = (boilerHouseId, eventId);
    throw StateError('Отказ сервера');
  }
}

void main() {
  test('Пропуск статуса и паспорта не подменяется штатным состоянием', () {
    final unit = UnitTelemetryModel.fromJson({
      'kind': 'boiler',
      'boiler_number': 3,
    });
    expect(unit.isRunning, isFalse);
    expect(TwinNodePopoverCard.fallbackInventoryNumber(unit), '—');
    expect(TelemetryFormat.inputLabel(null), '—');
    expect(TelemetryFormat.valveLabel(null), '—');
    expect(TelemetryFormat.valveLabel(false), 'Перекрыт');
  });

  test(
    'При продвижении сценария клиент не запрашивает его повторный запуск',
    () async {
      final dio = Dio();
      final bodies = <Map<String, dynamic>>[];
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            bodies.add(options.data as Map<String, dynamic>);
            handler.resolve(
              Response(requestOptions: options, data: <String, dynamic>{}),
            );
          },
        ),
      );
      final service = TelemetryService(dio, _Database());
      await service.runScenario(42, scenarioCode: 'normal');
      await service.runScenario(42, scenarioCode: 'normal', tickIndex: 1);
      expect(bodies.first.containsKey('advance_only'), isFalse);
      expect(bodies.last['advance_only'], isTrue);
    },
  );

  testWidgets(
    'Смена сценария и поздние кадры WS не подменяют текущий источник',
    (tester) async {
      final socket = _Socket();
      final service = _Backend();
      final container = ProviderContainer(
        overrides: [
          realtimeServiceProvider.overrideWithValue(socket),
          telemetryServiceProvider.overrideWithValue(service),
        ],
      );
      final provider = boilerDigitalTwinProvider(42);
      container.listen(provider, (_, _) {});
      await tester.pump();
      final twin = container.read(provider.notifier);
      double? current() => container.read(provider).twin!.latest!.supplyTempC;
      socket.frames.add(_reading(scenario: 'normal', supply: 95).toJson());
      await tester.pump();
      expect(current(), 60);
      await twin.startScenario('normal');
      socket.frames.add(_reading(supply: 10).toJson());
      socket.frames.add(
        _reading(scenario: 'diurnal_cycle', supply: 25).toJson(),
      );
      await tester.pump();
      expect(current(), 60);
      socket.frames.add(_reading(scenario: 'normal', supply: 75).toJson());
      await tester.pump();
      expect(current(), 75);
      // Тренажёр остановлен вторым диспетчером.
      service.scenario = null;
      await tester.pump(const Duration(seconds: 5));
      expect(container.read(provider).simulatorAutoTick, isFalse);
      expect(container.read(provider).twin!.latest!.source, 'iot_push');
      socket.frames.add(_reading(scenario: 'normal', supply: 82).toJson());
      await tester.pump();
      expect(current(), 60);
      container.dispose();
      await socket.frames.close();
    },
  );

  testWidgets('Карта различает датчик, тренажёр и кэш при потере сети', (
    tester,
  ) async {
    final service = _Backend();
    final socket = _Socket();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          realtimeServiceProvider.overrideWithValue(socket),
          telemetryServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) {
                ref.watch(mapTelemetryRefreshProvider);
                final value = ref.watch(telemetryOverviewProvider)[42];
                return value == null
                    ? const SizedBox()
                    : BoilerMapTelemetryChip(reading: value);
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('60,0° · Авария'), findsOneWidget);
    service.unreachable = true;
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(find.text('Нет связи'), findsOneWidget);
    expect(find.textContaining('60,0°'), findsNothing);
    service.unreachable = false;
    service.scenario = 'normal';
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(find.text('Тренажёр'), findsOneWidget);
    expect(find.textContaining('Авария'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await socket.frames.close();
  });

  testWidgets(
    'Журнал сохраняет фильтр при запоздалом ответе, листает и использует котельную события',
    (tester) async {
      final service = _Backend();
      tester.view.physicalSize = const Size(1440, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            telemetryAlertsProvider.overrideWith((ref) => const Stream.empty()),
            telemetryServiceProvider.overrideWithValue(service),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: TwinEventsJournalTab(
                  boilerHouseId: 42,
                  boilerHouseAddress: 'Котельная №42',
                  canAck: true,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Все котельные'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('journal_level_warning')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('journal_level_critical')));
      await tester.pumpAndSettle();
      service.slowPage.complete(const TelemetryEventsJournalModel());
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('journal_event_1')), findsOneWidget);
      await tester.tap(find.byTooltip('Следующая страница'));
      await tester.pumpAndSettle();
      expect(service.offsets.last, 100);
      expect(find.byKey(const ValueKey('journal_event_101')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('journal_escalate_101')));
      await tester.pumpAndSettle();
      expect(service.escalated, (87, 101));
      expect(find.textContaining('Ошибка эскалации'), findsOneWidget);
      expect(find.textContaining('эскалировано руководителю'), findsNothing);
    },
  );

  testWidgets(
    'Тренажёр показывает 4 камеры и 3 потребителя только в учебном режиме',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 340,
              child: TwinTrainingNetwork(latest: _reading(scenario: 'normal')),
            ),
          ),
        ),
      );
      for (final i in [1, 2, 3, 4]) {
        expect(find.text('ТК$i'), findsOneWidget);
      }
      await tester.tap(find.byKey(const ValueKey('training_consumer_3')));
      await tester.pumpAndSettle();
      expect(find.textContaining('→ потребитель 3'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(
        MaterialApp(home: TwinTrainingNetwork(latest: _reading())),
      );
      expect(find.byKey(const ValueKey('training_heat_network')), findsNothing);
    },
  );

  testWidgets(
    'KPI показывают динамику расхода и не называют отсутствие данных экономией',
    (tester) async {
      final report = PilotKpiReportModel.fromJson({
        'date_from': '2026-12-01',
        'date_to': '2026-12-07',
        'monitoring': {'warnings_count': 12, 'early_warnings_count': 4},
        'appeals': {'relapse_pct': 16.7},
        'efficiency': {
          'has_data': false,
          'total_overrun_rub': 0,
          'daily_series': [
            {'date': '2026-12-01', 'specific_electric_kwh_gcal': 20.4},
            {'date': '2026-12-02'},
            {'date': '2026-12-03', 'specific_electric_kwh_gcal': 18.5},
          ],
        },
        'by_boiler_house': [
          {
            'boiler_house_id': 42,
            'has_data': true,
            'specific_water_m3_gcal': 0.38,
            'specific_electric_kwh_gcal': 15.8,
          },
        ],
      });
      expect(report.monitoring.warningsCount, 12);
      expect(report.appeals.relapsePct, 16.7);
      expect(report.efficiency.hasFinancialData, isFalse);
      expect(report.byBoilerHouse.single.hasFinancialData, isTrue);
      expect(report.byBoilerHouse.single.specificWaterM3Gcal, 0.38);
      expect(report.efficiency.dailySeries[1].specificElectricKwhGcal, isNull);
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: DigitalTwinPilotKpiScreen(initialReport: report),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Экономия к норме'), findsNothing);
      final electric = find.byKey(const ValueKey('eff_chart_electric'));
      await tester.ensureVisible(electric);
      await tester.tap(electric);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('pilot_daily_series')), findsOneWidget);
      expect(find.textContaining('Пунктир'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
