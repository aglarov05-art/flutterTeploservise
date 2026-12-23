import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/utils/incident_alarm_groups.dart';
import 'package:teploservice_flutter/widgets/incident_card.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/incident_providers.dart';
import 'package:teploservice_flutter/screens/incident_list_screen.dart';
import 'package:teploservice_flutter/services/chat_read_service.dart';
import 'package:teploservice_flutter/services/incident_schedule_manager.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';

class _Unread extends UnreadCountsNotifier {
  @override
  Map<int, int> build() => const {};
  @override
  Future<void> fetchAll() async {}
}

class _Schedule implements IncidentScheduleManager {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  const name = 'А. Петров';
  const notice = 'Всем пользователям';
  Future<void> open(
    WidgetTester tester,
    Size size, {
    bool create = true,
    List<IncidentResponse>? signals,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final record = IncidentResponse(
      id: 22,
      title: 'Остановка подачи тепла в жилом доме',
      description: 'Выезд бригады к тепловому узлу. Ждём осмотра.',
      status: IncidentStatus.open,
      assignedTo: 7,
    );
    final vm = IncidentViewModel(
      raw: record,
      totalResidents: 0,
      formattedTimestamp: '15.12.2026 15:20',
      resolvedColorStatus: 'normal',
      assigneeName: name,
      broadcastText: notice,
      affectedHousesText: 'Лесная, д. 25',
      descriptionText: record.description,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          permissionStateProvider.overrideWithBuild(
            (_, _) => PermissionSnapshot(
              isLoaded: true,
              permissions: {
                PermissionKey.incidentRead: true,
                PermissionKey.boilerHouseRead: true,
                PermissionKey.incidentCreate: create,
                PermissionKey.incidentUpdate: true,
                PermissionKey.dataImport: true,
                PermissionKey.dataExport: true,
              },
            ),
          ),
          unreadCountsProvider.overrideWith(_Unread.new),
          incidentScheduleManagerProvider.overrideWithValue(_Schedule()),
          allIncidentsProvider.overrideWith((_) => Stream.value(signals ?? [record])),
          incidentViewModelsProvider.overrideWithValue(AsyncData([
            if (signals == null) vm else for (final item in signals)
              IncidentViewModel(raw:item,totalResidents:0,formattedTimestamp:'15:15',resolvedColorStatus:'partial'),
          ])),
          currentUserProvider.overrideWith((_) => Completer<Never>().future),
        ],
        child: MaterialApp(
          initialRoute: '/list',
          routes: {
            '/': (_) => const SizedBox(),
            '/list': (_) => const IncidentListScreen(),
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  IncidentResponse signal(int id, {int? segment, int boiler = 23, int house = 1,
      bool hotWater = false, bool gis = false, bool closed = false,
      bool? full, String? status, bool both = false,
      String at = '15:20', String severity = '3', String? name}) =>
      IncidentResponse(
        id: id, title: 'Сигнал №$id', boilerHouseId: boiler, pipeSegmentId: segment,
        createdAt: '2026-01-03T$at:00Z', severity: severity, gisAppealGuid: gis ? 'guid' : null,
        supplyFullyStopped: full, colorStatus: status,
        resourceHeatingStopped: hotWater ? 0 : 1, resourceHotWaterStopped: hotWater || both ? 1 : 0,
        affectedHouseIds: [house, house],
        affectedHouseDetails: name == null ? null : [
          AffectedHouseDetail(savedLocationId: house, savedLocation: SavedLocationInfo(
            id:house,name:name,latitude:42,longitude:47)),
        ],
        status: closed ? IncidentStatus.closed : IncidentStatus.open,
      );

  test('связь требует единственный общий источник, дом, время и услугу', () {
    final source = signal(11, segment: 7);
    final child = signal(12, at: '15:04');
    final items = [source, child, signal(13, boiler: 99), signal(14, house: 2),
      signal(15, hotWater: true), signal(16, gis: true), signal(17, closed: true),
      signal(18, at: '13:10')];
    final group = groupIncidentAlarms(items.reversed).values.single;
    expect(group.related, [child]);
    expect(group.first, child);
    expect(group.houses, {1});
    expect(groupIncidentAlarms([...items,signal(19,segment:8)]), isEmpty);
    expect(mayCollapseAlarm(child, {12: 1}), isFalse);
    expect(mayCollapseAlarm(signal(20, severity: '1'), {}), isFalse);
    expect(mayCollapseAlarm(signal(20, severity: '2'), {}), isFalse);
    expect(mayCollapseAlarm(child, {}, socialSites: {1}), isFalse);
    expect(mayCollapseAlarm(signal(21, name: 'Школа № 5'), {}), isFalse);
    expect(socialSiteIds(signal(22, name: 'ул. Школьная, д. 12')), isEmpty);
    expect(alarmImpactLabel([...items, signal(23, name: 'ЦРБ № 1')]), contains('Соцобъекты по названию · 1'));
  });

  test('Полное отключение дома остаётся видимым и не указывает на аварию котельной', () {
    for (final item in [
      signal(31, full: true),
      signal(32, both: true, full: false),
      signal(33, status: 'full'),
    ]) {
      expect(isCriticalSignal(item), isTrue);
      expect(mayCollapseAlarm(item, {}), isFalse);
      expect(groupIncidentAlarms([item, signal(34)]), isEmpty);
      final group = groupIncidentAlarms([item, signal(35, segment: 7, full: true)]);
      expect(group[35]!.related, [item]);
    }
  });

  for (final width in [360.0, 1200.0]) {
    testWidgets('группа в журнале раскрывается и сворачивается на $width', (tester) async {
      await open(tester, Size(width, 1200), signals: [signal(11,segment:7), signal(12)]);
      Finder child() => find.byWidgetPredicate((w) => w is IncidentCard && w.incidentId == 12);
      expect(find.textContaining('Участок №7'), findsOneWidget);
      expect(child(), findsNothing);
      await tester.tap(find.text('Показать ещё (1)'));
      await tester.pumpAndSettle();
      expect(child(), findsOneWidget);
      await tester.tap(find.text('Свернуть (1)'));
      await tester.pumpAndSettle();
      expect(child(), findsNothing);
      final scope = ProviderScope.containerOf(tester.element(find.byType(IncidentListScreen)));
      scope.read(incidentFilterProvider.notifier).setPeriod(IncidentPeriod.today);
      await tester.pumpAndSettle();
      expect(child(), findsOneWidget);
      expect(find.text('Показать ещё (1)'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final size in const [Size(320, 568), Size(568, 300), Size(1200, 800)]) {
    testWidgets(
      'Журнал $size — создание не перекрывает ответственного и доступно при прокрутке',
      (tester) async {
        await open(tester, size);
        expect(tester.takeException(), isNull);
        final add = find.byIcon(Icons.add_rounded);
        final list = find.byType(ListView);
        final staff = find.text(name);
        expect(staff, findsOneWidget);
        expect(find.text(notice), findsOneWidget);
        expect(add.hitTestable(), findsOneWidget);
        final area = tester.getRect(list);
        final rect = tester.getRect(
          size.width < 880 ? find.byTooltip('Создать инцидент') : add,
        );
        expect(area.height, greaterThan(size.height * 0.30));
        expect(
          rect.overlaps(tester.getRect(find.text('Ответственный'))),
          isFalse,
        );
        expect(rect.overlaps(area), isFalse);
        if (size.height > 500) {
          expect(staff.hitTestable(), findsOneWidget);
          expect(find.text('Ответственный').hitTestable(), findsOneWidget);
        }
        await tester.ensureVisible(staff);
        await tester.pumpAndSettle();
        expect(staff.hitTestable(), findsOneWidget);
        expect(add.hitTestable(), findsOneWidget);
        expect(find.byTooltip('Печать журнала и PDF'), findsOneWidget);
        expect(
          find.byKey(const Key('incidents_gis_import_btn')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('incidents_gis_export_btn')),
          findsOneWidget,
        );
      },
    );
  }
  testWidgets('Журнал без права создания не показывает кнопку добавления', (
    tester,
  ) async {
    await open(tester, const Size(320, 568), create: false);
    expect(find.byIcon(Icons.add_rounded), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
  });
}
