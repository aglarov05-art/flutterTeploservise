import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/telemetry_models.dart';
import 'package:teploservice_flutter/providers/boiler_digital_twin_provider.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/boiler_digital_twin_screen.dart';
import 'package:teploservice_flutter/screens/boiler_houses_comparison_screen.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/services/telemetry_service.dart';

import 'package:teploservice_flutter/widgets/boiler_house/digital_twin/twin_appeals_tab.dart';

const _rows = [
  BoilerHouseComparisonItemModel(
    boilerHouseId: 1,
    address: 'Алмаз',
    siteNumber: '17',
    isOnline: true,
    source: 'iot_push',
    thermalPowerGcalH: 20,
    efficiencyPct: 80,
    makeupFlowTH: 0.6,
    tempDeviationC: -2,
    tempDeviationWarnC: 1,
    activeIncidentsCount: 1,
  ),
  BoilerHouseComparisonItemModel(
    boilerHouseId: 2,
    address: 'Ясная',
    siteNumber: '28',
    isOnline: true,
    source: 'iot_push',
    overallStatus: 'critical',
    thermalPowerGcalH: 5,
    efficiencyPct: 96,
    makeupFlowTH: 0.2,
    tempDeviationC: 4,
    tempDeviationWarnC: 5,
    activeAlertsCount: 3,
  ),
  BoilerHouseComparisonItemModel(boilerHouseId: 3, address: 'Берег'),
];

class _Backend extends Fake implements TelemetryService {
  bool fail = false;
  int loads = 0;
  @override
  Future<List<BoilerHouseComparisonItemModel>> fetchComparison() async {
    loads++;
    if (fail) throw TimeoutException('test');
    return _rows;
  }

  @override
  Future<BoilerHouseAppealsModel> fetchBoilerHouseAppeals(
    int boilerHouseId, {
    String? verdict,
    String? status,
  }) async {
    if (fail) throw TimeoutException('test');
    return BoilerHouseAppealsModel(
      boilerHouseId: boilerHouseId,
      total: 1,
      items: [
        AppealVerificationItemModel(
          incidentId: 77,
          title: 'Учебная заявка',
          status: 'open',
          createdAt: DateTime.utc(2026, 12, 15),
        ),
      ],
    );
  }
}

class _Socket extends Fake implements RealtimeService {
  final frames = StreamController<Map<String, dynamic>>.broadcast();
  @override
  bool get isConnected => true;
  @override
  Stream<bool> get connectionState => const Stream.empty();
  @override
  Stream<Map<String, dynamic>> get onBoilerTelemetry => frames.stream;
  @override
  Stream<Map<String, dynamic>> get onBoilerTelemetryAlert =>
      const Stream.empty();
}

class _ReadOnly extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(isLoaded: true);
}

class _Twin extends BoilerDigitalTwinNotifier {
  _Twin(super.boilerHouseId);
  @override
  BoilerDigitalTwinState build() => const BoilerDigitalTwinState(
    isLoading: false,
    errorMessage: 'Нет измерений',
  );
}

Future<void> _open(
  WidgetTester t, {
  double width = 1280,
  _Backend? service,
  _Socket? socket,
  bool offline = false,
}) async {
  t.view.physicalSize = Size(
    width,
    width == 320
        ? 568
        : width < 640
        ? 844
        : 1080,
  );
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final ws = socket ?? _Socket();
  addTearDown(ws.frames.close);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        isOfflineProvider.overrideWithValue(offline),
        realtimeServiceProvider.overrideWithValue(ws),
        telemetryServiceProvider.overrideWithValue(service ?? _Backend()),
        boilerDigitalTwinProvider(1).overrideWith(() => _Twin(1)),
        permissionStateProvider.overrideWith(_ReadOnly.new),
      ],
      child: MaterialApp(
        home: BoilerHousesComparisonScreen(
          initialItems: service == null ? _rows : null,
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
}

Finder _row(int id) => find.byKey(Key('cmp_row_$id'));
void _order(WidgetTester t, List<int> ids) {
  final sorted = [1, 2, 3]
    ..sort(
      (a, b) => t.getTopLeft(_row(a)).dy.compareTo(t.getTopLeft(_row(b)).dy),
    );
  expect(sorted, ids);
}

Future<void> _tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
}

void main() {
  testWidgets(
    'Заявки котельной — предыдущий результат помечен при ошибке обновления',
    (t) async {
      t.view.physicalSize = const Size(1280, 1200);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final s = _Backend();
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            telemetryAlertsProvider.overrideWith((_) => const Stream.empty()),
            telemetryServiceProvider.overrideWithValue(s),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: TwinAppealsTab(boilerHouseId: 1),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('Учебная заявка'), findsOneWidget);
      s.fail = true;
      await _tap(t, find.byTooltip('Обновить заявки'));
      expect(find.text('Учебная заявка'), findsOneWidget);
      final stale = find.textContaining('Не удалось обновить заявки');
      expect(stale, findsOneWidget);
      s.fail = false;
      await _tap(t, find.byTooltip('Обновить заявки'));
      expect(stale, findsNothing);
      expect(find.text('Учебная заявка'), findsOneWidget);
    },
  );

  testWidgets(
    'Сводка из кэша не подтверждает текущую связь и время измерения',
    (t) async {
      await _open(t, service: _Backend(), offline: true);
      expect(find.textContaining('Сводка из кэша'), findsOneWidget);
      expect(find.textContaining('Загружено'), findsNothing);
      expect(find.textContaining('Онлайн:'), findsNothing);
      expect(find.textContaining('Онлайн · домов'), findsNothing);
    },
  );
  for (final width in [320.0, 390.0, 1280.0]) {
    testWidgets('M25 Первая ошибка, повтор и сбой обновления на $width', (
      t,
    ) async {
      final s = _Backend()..fail = true;
      await _open(t, width: width, service: s);
      expect(find.text('Ошибка загрузки'), findsOneWidget);
      expect(find.textContaining('Онлайн:'), findsNothing);
      s.fail = false;
      await _tap(t, find.text('Повторить'));
      expect(_row(1), findsOneWidget);
      final loaded = t
          .widget<Text>(find.byKey(const Key('cmp_loaded_at')))
          .data!;
      expect(loaded, matches(RegExp(r'\d{2}\.\d{2}\.\d{4} \d{2}:\d{2}:\d{2}')));
      s.fail = true;
      await _tap(t, find.byTooltip('Обновить сводку'));
      expect(_row(1), findsOneWidget);
      expect(
        find.textContaining('Не удалось обновить сводку').hitTestable(),
        findsOneWidget,
      );
      expect(find.text(loaded), findsOneWidget);
      expect(find.textContaining('Онлайн:'), findsNothing);
      expect(find.textContaining('Онлайн · домов'), findsNothing);
      s.fail = false;
      await t.pump(const Duration(seconds: 5));
      await t.pumpAndSettle();
      expect(s.loads, 4);
      expect(find.textContaining('Не удалось обновить сводку'), findsNothing);
    });
  }
  testWidgets(
    'M25 Фоновая ошибка не сбрасывает поиск и отмечает старые показания',
    (t) async {
      final s = _Backend();
      final ws = _Socket();
      await _open(t, service: s, socket: ws);
      await t.enterText(find.byType(TextField), '17');
      await t.pumpAndSettle();
      s.fail = true;
      ws.frames.add({'id': 1});
      await t.pump();
      await t.pumpAndSettle();
      expect(s.loads, 2);
      expect(_row(1), findsOneWidget);
      expect(_row(2), findsNothing);
      expect(find.textContaining('Не удалось обновить сводку'), findsOneWidget);
      expect(find.textContaining('Онлайн:'), findsNothing);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'M26 Сортировка адресов и чисел, отсутствие данных всегда внизу',
    (t) async {
      await _open(t);
      _order(t, [2, 1, 3]);
      await _tap(t, find.text('Котельная'));
      _order(t, [1, 3, 2]);
      for (final (name, order) in [
        ('КПД', [1, 2, 3]),
        ('Мощность', [2, 1, 3]),
        ('Подпитка', [2, 1, 3]),
        ('Подача / Обратка', [1, 2, 3]),
      ]) {
        await _tap(t, find.text(name).last);
        _order(t, order);
        expect(find.byIcon(Icons.arrow_drop_up_rounded), findsOneWidget);
        await _tap(t, find.text(name).last);
        _order(t, [order[1], order[0], 3]);
        expect(find.byIcon(Icons.arrow_drop_down_rounded), findsOneWidget);
      }
      expect(
        find.byTooltip('По модулю отклонения температуры подачи от цели'),
        findsOneWidget,
      );
    },
  );
  testWidgets('Пороги котельных, поиск участка и сброс пустого результата', (
    t,
  ) async {
    await _open(t, width: 960);
    await _tap(t, find.byKey(const Key('cmp_filter_deviation')));
    expect(find.text('Отклонение > 3°C'), findsNothing);
    expect(_row(1), findsOneWidget);
    expect(_row(2), findsNothing);
    await t.enterText(find.byType(TextField), '28');
    await t.pumpAndSettle();
    await _tap(t, find.text('Сбросить фильтры'));
    expect(_row(1), findsOneWidget);
    expect(_row(2), findsOneWidget);
    expect(
      t.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
  });
  testWidgets('M27 Из двойника Назад возвращает к прежнему поиску', (t) async {
    await _open(t);
    await t.enterText(find.byType(TextField), '17');
    await t.pumpAndSettle();
    await _tap(t, _row(1));
    expect(
      t
          .widget<BoilerDigitalTwinScreen>(find.byType(BoilerDigitalTwinScreen))
          .boilerHouseId,
      1,
    );
    expect(find.text('Назад'), findsOneWidget);
    await _tap(t, find.byKey(const Key('twin_back_to_map_btn')));
    expect(_row(1), findsOneWidget);
    expect(_row(2), findsNothing);
  });
}
