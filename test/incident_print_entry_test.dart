import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/organization_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/activity_providers.dart';
import 'package:teploservice_flutter/providers/chat_providers.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/incident_providers.dart';
import 'package:teploservice_flutter/screens/incident_list_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/chat_read_service.dart';
import 'package:teploservice_flutter/services/incident_schedule_manager.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/widgets/ios_ui.dart';

class _Schedule extends Fake implements IncidentScheduleManager {}

class _Unread extends UnreadCountsNotifier {
  @override
  Map<int, int> build() => const {};

  @override
  Future<void> fetchAll() async {}

  @override
  Future<void> enterIncident(int incidentId) async {}
}

final _journal = find.byKey(const Key('incident_list_print'));
final _detail = find.byKey(const Key('incident_detail_print'));
final _card = find.byKey(const Key('incident_card_21'));

Future<void> _openJournal(
  WidgetTester tester, {
  bool empty = false,
  bool withChat = false,
  String? denied,
}) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = const Size(320, 667);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final active = IncidentResponse(
    id: 21,
    title: 'Нет воды',
    status: IncidentStatus.open,
  );
  final incidents = <IncidentResponse>[
    if (!empty) ...[
      active,
      IncidentResponse(
        id: 22,
        title: 'Ремонт',
        status: IncidentStatus.resolved,
      ),
    ],
  ];
  final comments = <IncidentComment>[
    if (withChat)
      IncidentComment(
        id: 33,
        incidentId: active.id,
        text: 'Принято',
        createdAt: '2026-12-14T09:30:00',
      ),
  ];
  final dio = Dio();
  addTearDown(dio.close);
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) => handler.resolve(
        Response(requestOptions: options, statusCode: 200, data: const []),
      ),
    ),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        permissionStateProvider.overrideWithBuild(
          (_, _) => PermissionSnapshot(
            isLoaded: true,
            permissions: {
              PermissionKey.incidentRead: denied != PermissionKey.incidentRead,
              PermissionKey.dataExport: denied != PermissionKey.dataExport,
              PermissionKey.incidentUpdate: true,
              PermissionKey.dataImport: true,
              PermissionKey.incidentCommentRead: withChat,
            },
          ),
        ),
        currentOrganizationFunctionProvider.overrideWithBuild(
          (_, _) => OrganizationFunction.uk,
        ),
        dioProvider.overrideWithValue(dio),
        isOfflineProvider.overrideWithValue(false),
        currentUserProvider.overrideWithValue(const AsyncLoading()),
        usersMapProvider.overrideWithValue(const AsyncData({})),
        unreadCountsProvider.overrideWith(_Unread.new),
        incidentScheduleManagerProvider.overrideWithValue(_Schedule()),
        allIncidentsProvider.overrideWith((_) => Stream.value(incidents)),
        singleIncidentProvider(
          active.id,
        ).overrideWith((_) => Stream.value(active)),
        incidentChatProvider(
          active.id,
        ).overrideWithBuild((_, _) => Stream.value(comments)),
        incidentActivityFeedProvider(
          active.id,
        ).overrideWithBuild((_, _) async => const []),
      ],
      child: const MaterialApp(home: IncidentListScreen()),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Печать из журнала и открытой карточки на ширине 320', (
    tester,
  ) async {
    await _openJournal(tester, withChat: true);
    await _tap(tester, _journal);
    expect(find.text('Печать журнала'), findsOneWidget);
    expect(find.text('Все · 2'), findsOneWidget);
    await _tap(tester, find.text('По фильтру · 1'));
    expect(find.text('Инцидентов в документе · 1'), findsOneWidget);
    await _tap(tester, find.byTooltip('Закрыть'));

    await _tap(tester, _card);
    await _tap(tester, _detail);
    expect(find.text('Печать инцидента'), findsOneWidget);
    expect(find.text('№21'), findsOneWidget);
    expect(find.text('Таблица'), findsNothing);
    expect(find.byKey(const Key('incident_print_chat')), findsOneWidget);
    expect(find.byKey(const Key('incident_pdf_print')), findsOneWidget);
    expect(find.byKey(const Key('incident_pdf_save')), findsOneWidget);
  });

  testWidgets('В пустом журнале кнопка печати выключена', (tester) async {
    await _openJournal(tester, empty: true);
    expect(tester.widget<IosCircleIconButton>(_journal).onPressed, isNull);
  });

  for (final denied in [PermissionKey.incidentRead, PermissionKey.dataExport]) {
    testWidgets('Без $denied печать скрыта в журнале и карточке', (
      tester,
    ) async {
      await _openJournal(tester, denied: denied);
      expect(_journal, findsNothing);
      await _tap(tester, _card);
      expect(find.text('Инцидент #21'), findsOneWidget);
      expect(_detail, findsNothing);
    });
  }
}
