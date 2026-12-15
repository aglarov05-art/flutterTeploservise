import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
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
                PermissionKey.incidentCreate: create,
                PermissionKey.incidentUpdate: true,
                PermissionKey.dataImport: true,
                PermissionKey.dataExport: true,
              },
            ),
          ),
          unreadCountsProvider.overrideWith(_Unread.new),
          incidentScheduleManagerProvider.overrideWithValue(_Schedule()),
          allIncidentsProvider.overrideWith((_) => Stream.value([record])),
          incidentViewModelsProvider.overrideWithValue(AsyncData([vm])),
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
