import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/telemetry_models.dart';
import 'package:teploservice_flutter/providers/boiler_digital_twin_provider.dart';
import 'package:teploservice_flutter/screens/boiler_digital_twin_screen.dart';
import 'package:teploservice_flutter/screens/boiler_houses_comparison_screen.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/widgets/boiler_house/digital_twin/twin_shell_sections.dart';

const _passport = BoilerHouseComparisonItemModel(
  boilerHouseId: 1,
  address: 'Учебная',
);
const _boiler = UnitTelemetryModel(
  nodeKey: 'boiler_1',
  kind: 'boiler',
  badge: '1',
  label: 'Котёл №1',
  boilerNumber: 1,
);
final _alarm = BoilerTelemetryEventModel(
  id: 8,
  boilerHouseId: 1,
  nodeKey: _boiler.nodeKey,
  eventCode: 'test_alarm',
  severity: 'alarm',
  status: 'active',
  title: 'Учебная тревога',
  source: 'iot_push',
  triggeredAt: DateTime.utc(2026, 12, 15),
);

class _Twin extends BoilerDigitalTwinNotifier {
  final BoilerDigitalTwinModel snapshot;
  _Twin(this.snapshot) : super(1);
  @override
  BoilerDigitalTwinState build() =>
      BoilerDigitalTwinState(twin: snapshot, isLoading: false);
}

class _ReadOnly extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(isLoaded: true);
}

void _size(WidgetTester t, double width) {
  t.view.physicalSize = Size(width, width < 800 ? 844 : 1000);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
}

Future<void> _open(
  WidgetTester t, {
  double width = 1280,
  TwinSection section = TwinSection.equipment,
  String source = 'passport',
  bool online = false,
  List<UnitTelemetryModel> units = const [_boiler],
  List<BoilerTelemetryEventModel> events = const [],
  String status = 'normal',
  String? headline,
  double? supplyTempC,
}) async {
  _size(t, width);
  final twin = BoilerDigitalTwinModel(
    boilerHouseId: 1,
    boilerHouseAddress: 'Учебная',
    config: const BoilerTelemetryConfigModel(boilerHouseId: 1),
    activeEvents: events,
    latest: BoilerTelemetryLatestModel(
      boilerHouseId: 1,
      measuredAt: DateTime.utc(2026, 12, 15),
      source: source,
      isOnline: online,
      overallStatus: status,
      statusHeadline: headline,
      supplyTempC: supplyTempC,
      units: units,
    ),
  );
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        boilerDigitalTwinProvider(1).overrideWith(() => _Twin(twin)),
        permissionStateProvider.overrideWith(_ReadOnly.new),
      ],
      child: MaterialApp(
        home: BoilerDigitalTwinScreen(
          boilerHouseId: 1,
          initialSection: section,
        ),
      ),
    ),
  );
  await t.pump(const Duration(milliseconds: 300));
  expect(t.takeException(), isNull);
}

Future<void> _tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pump(const Duration(milliseconds: 300));
  await t.tap(f);
  await t.pump();
  await t.pump(const Duration(milliseconds: 300));
  expect(t.takeException(), isNull);
}

void _noVerdict() {
  for (final text in [
    'штатно',
    'в пределах уставок',
    'отклонений нет',
    'готов к запуску',
    'Резерв / Стоп',
  ]) {
    expect(find.textContaining(text), findsNothing);
  }
  expect(find.text('Норма'), findsNothing);
}

void main() {
  for (final width in [390.0, 960.0, 1366.0]) {
    testWidgets('Паспортная котельная в сравнении, ширина $width', (t) async {
      _size(t, width);
      await t.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: BoilerHousesComparisonScreen(initialItems: [_passport]),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.textContaining('Паспорт без измерений'), findsOneWidget);
      expect(find.text('Тревог: 0'), findsOneWidget);
      expect(find.text('нет онлайн-данных'), findsOneWidget);
      _noVerdict();
      await _tap(t, find.byKey(const Key('cmp_filter_online')));
      expect(find.byKey(const Key('cmp_row_1')), findsNothing);
    });
  }

  testWidgets(
    'В сравнении видны неисправность из паспорта, тревоги и заявки без связи',
    (t) async {
      _size(t, 960);
      await t.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: BoilerHousesComparisonScreen(
              initialItems: [
                _passport,
                BoilerHouseComparisonItemModel(
                  boilerHouseId: 2,
                  address: 'Северная',
                  faultyBoilersCount: 1,
                ),
                BoilerHouseComparisonItemModel(
                  boilerHouseId: 3,
                  address: 'Западная',
                  source: 'iot_push',
                  overallStatus: 'alarm',
                  activeAlertsCount: 2,
                  activeIncidentsCount: 1,
                ),
              ],
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await _tap(t, find.byKey(const Key('cmp_filter_alerts')));
      expect(find.byKey(const Key('cmp_row_1')), findsNothing);
      expect(find.text('Авария'), findsOneWidget);
      expect(find.text('Тревог: 2'), findsOneWidget);
      expect(find.text('З:1'), findsOneWidget);
      expect(find.textContaining('Офлайн · домов'), findsOneWidget);
      _noVerdict();
    },
  );

  testWidgets(
    'Онлайн выделяет контроллер отдельно от тренажёра и ручного замера',
    (t) async {
      _size(t, 1366);
      await t.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: BoilerHousesComparisonScreen(
              initialItems: [
                BoilerHouseComparisonItemModel(
                  boilerHouseId: 1,
                  address: 'Тест',
                  source: 'simulator',
                  isOnline: true,
                ),
                BoilerHouseComparisonItemModel(
                  boilerHouseId: 2,
                  address: 'Смена',
                  source: 'manual_shift',
                  isOnline: true,
                ),
                BoilerHouseComparisonItemModel(
                  boilerHouseId: 3,
                  address: 'Контроллер',
                  source: 'iot_push',
                  isOnline: true,
                ),
              ],
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('Онлайн: 1 / 3'), findsOneWidget);
      await _tap(t, find.byKey(const Key('cmp_filter_online')));
      expect(find.byKey(const Key('cmp_row_1')), findsNothing);
      expect(find.byKey(const Key('cmp_row_2')), findsNothing);
      expect(find.byKey(const Key('cmp_row_3')), findsOneWidget);
      _noVerdict();
    },
  );

  for (final temperature in [null, 62.0]) {
    testWidgets('Заголовок контроллера при подаче $temperature', (t) async {
      await _open(
        t,
        source: 'iot_push',
        online: true,
        section: TwinSection.overview,
        headline: 'Работает штатно',
        supplyTempC: temperature,
      );
      if (temperature == null) {
        expect(find.text('Контроллер на связи'), findsOneWidget);
        _noVerdict();
      } else {
        expect(find.text('Работает штатно'), findsOneWidget);
      }
    });
  }

  testWidgets('Пустой журнал двойника не подтверждает соблюдение уставок', (
    t,
  ) async {
    await _open(t, width: 390, section: TwinSection.overview);
    expect(find.text('Паспорт · нет онлайн-измерений'), findsOneWidget);
    expect(find.text('В журнале пока нет событий.'), findsOneWidget);
    _noVerdict();
  });

  testWidgets(
    'Активная тревога видна даже при пустом списке недавних событий',
    (t) async {
      await _open(
        t,
        section: TwinSection.overview,
        events: [_alarm],
        status: 'critical',
        headline: 'Котёл остановлен',
      );
      expect(find.text('Котёл остановлен'), findsOneWidget);
      expect(find.textContaining('Учебная тревога'), findsWidgets);
      expect(find.text('В журнале пока нет событий.'), findsNothing);
      _noVerdict();
    },
  );

  testWidgets(
    'Пять узлов без данных не входят в резерв. Из фильтра работающих открывается паспорт',
    (t) async {
      await _open(
        t,
        width: 390,
        units: [
          _boiler,
          for (var i = 1; i <= 5; i++)
            UnitTelemetryModel(
              nodeKey: 'aux_$i',
              kind: 'network_pump',
              badge: 'Н',
              label: 'Узел $i',
              state: 'offline',
            ),
        ],
      );
      expect(find.text('В работе (1)'), findsOneWidget);
      expect(find.text('Резерв (0)'), findsOneWidget);
      expect(find.text('Нет данных (5)'), findsOneWidget);
      await _tap(t, find.text('Нет данных (5)'));
      expect(find.text('Нет данных'), findsNWidgets(5));
      expect(find.text('В работе'), findsNothing);
      _noVerdict();
      await _tap(t, find.text('Резерв (0)'));
      expect(find.text('Агрегаты не найдены'), findsOneWidget);
      await _tap(t, find.text('В работе (1)'));
      await _tap(t, find.text('Карточка'));
      expect(
        find.text('Данные паспорта. Онлайн-измерений нет.'),
        findsOneWidget,
      );
      expect(find.text('В работе'), findsWidgets);
      _noVerdict();
    },
  );

  testWidgets(
    'Реальный резерв отделён от работающего агрегата с активной тревогой',
    (t) async {
      await _open(
        t,
        events: [_alarm],
        units: [
          _boiler,
          const UnitTelemetryModel(
            nodeKey: 'pump_h1',
            kind: 'network_pump',
            badge: 'Н',
            label: 'Насос',
            state: 'standby',
          ),
        ],
      );
      await _tap(t, find.text('В работе (0)'));
      expect(find.text('Агрегаты не найдены'), findsOneWidget);
      await _tap(t, find.text('Резерв (1)'));
      expect(find.text('В резерве'), findsOneWidget);
      expect(find.text('Авария'), findsNothing);
      await _tap(t, find.text('Требуют внимания (1)'));
      expect(find.text('Авария'), findsOneWidget);
      await _tap(t, find.text('Карточка'));
      expect(find.text('Авария — Учебная тревога'), findsOneWidget);
      _noVerdict();
    },
  );

  for (final (online, load, expected) in [
    (false, 19.0, 'Нет связи. Текущие параметры неизвестны.'),
    (true, null, 'Показаний агрегата нет. Оценить режим работы нельзя.'),
    (true, 0.0, 'Показания получены. Активных тревог по агрегату нет.'),
  ]) {
    testWidgets('Канал $online и нагрузка $load', (t) async {
      await _open(
        t,
        online: online,
        source: 'iot_push',
        units: [
          UnitTelemetryModel(
            nodeKey: 'boiler_1',
            kind: 'boiler',
            badge: '1',
            label: 'Учебный котёл',
            loadPct: load,
          ),
        ],
      );
      await _tap(t, find.text('Карточка'));
      expect(find.text(expected), findsOneWidget);
      expect(find.text(online ? 'Доступен' : 'Нет связи'), findsOneWidget);
      if (load != null) {
        expect(find.text('${load.toStringAsFixed(0)}%'), findsOneWidget);
      }
      _noVerdict();
    });
  }
}
