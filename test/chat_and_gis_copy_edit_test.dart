import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/chat_providers.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/incident_chat_screen.dart';
import 'package:teploservice_flutter/services/chat_read_service.dart';
import 'package:teploservice_flutter/services/gis_executor_service.dart';
import 'package:teploservice_flutter/services/incident_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/widgets/incident_detail/gis_appeal_card.dart';
import 'package:teploservice_flutter/widgets/incident_detail/incident_chat_card.dart';

class _FakeUnread extends UnreadCountsNotifier {
  @override
  Map<int, int> build() => const {};

  @override
  Future<void> enterIncident(int incidentId) async {}

  @override
  void leaveIncident(int incidentId) {}
}

class _FakeChat extends IncidentChat {
  _FakeChat(this._initial);

  final List<IncidentComment> _initial;
  late StreamController<List<IncidentComment>> _ctrl;
  late List<IncidentComment> _items;
  final List<(int, String)> edits = [];

  @override
  Stream<List<IncidentComment>> build(int incidentId) {
    _items = List<IncidentComment>.from(_initial);
    _ctrl = StreamController<List<IncidentComment>>();
    ref.onDispose(_ctrl.close);
    scheduleMicrotask(() {
      if (!_ctrl.isClosed) _ctrl.add(List.unmodifiable(_items));
    });
    return _ctrl.stream;
  }

  @override
  Future<IncidentComment> editComment(int commentId, String text) async {
    edits.add((commentId, text));
    final idx = _items.indexWhere((c) => c.id == commentId);
    final old = _items[idx];
    final updated = IncidentComment(
      id: old.id,
      incidentId: old.incidentId,
      text: text,
      createdAt: old.createdAt,
      updatedAt: '2026-12-14T15:30:00Z',
      userId: old.userId,
      author: old.author,
    );
    _items[idx] = updated;
    _ctrl.add(List.unmodifiable(_items));
    return updated;
  }
}

class _FakeIncidentService extends Fake implements IncidentService {
  final List<IncidentUpdate> updates = [];

  @override
  Future<IncidentResponse> updateIncident(
    int id,
    IncidentUpdate update, {
    String? idempotencyKey,
    String? ifUnmodifiedSince,
  }) async {
    updates.add(update);
    return IncidentResponse(
      id: id,
      updatedAt: '2026-12-14T16:00:00Z',
      gisAppealGuid: 'guid-1',
      gisAppealStatus: 'В работе',
      gisAnswerText: update.gisAnswerText,
      gisAnswerMarkDone: update.gisAnswerMarkDone,
      gisAnswerAutoSend: update.gisAnswerAutoSend,
    );
  }
}

List<String> _installClipboardMock(WidgetTester tester) {
  final copied = <String>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      copied.add(call.arguments['text'] as String);
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return copied;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  final sampleComments = [
    IncidentComment(
      id: 101,
      incidentId: 42,
      text: 'Моё отправленное сообщение',
      createdAt: '2026-12-14T12:00:00Z',
      userId: 7,
      author: IncidentCommentAuthor(id: 7, fullName: 'Я Сотрудник'),
    ),
    IncidentComment(
      id: 102,
      incidentId: 42,
      text: 'Сообщение коллеги',
      createdAt: '2026-12-14T12:05:00Z',
      userId: 9,
      author: IncidentCommentAuthor(id: 9, fullName: 'Коллега'),
    ),
  ];

  const staffPerms = PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.incidentRead: true,
      PermissionKey.incidentUpdate: true,
      PermissionKey.incidentCommentRead: true,
      PermissionKey.incidentCommentCreate: true,
    },
  );

  testWidgets('IncidentChatScreen: 1-click копирование и редактирование своего сообщения', (
    tester,
  ) async {
    final copied = _installClipboardMock(tester);
    final fakeChat = _FakeChat(sampleComments);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentOrganizationProvider.overrideWithBuild((_, _) => 1),
          currentUserIdProvider.overrideWithValue(7),
          permissionStateProvider.overrideWithBuild((_, _) => staffPerms),
          isOfflineProvider.overrideWithValue(false),
          unreadCountsProvider.overrideWith(_FakeUnread.new),
          incidentChatProvider(42).overrideWith(() => fakeChat),
        ],
        child: const MaterialApp(
          home: IncidentChatScreen(incidentId: 42),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Копирование работает 1 кнопкой и для своего, и для чужого сообщения
    await tester.tap(find.byKey(const Key('chat_copy_btn_101')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('chat_copy_btn_102')));
    await tester.pumpAndSettle();
    expect(copied, ['Моё отправленное сообщение', 'Сообщение коллеги']);

    // Кнопка редактирования есть только у своего сообщения
    expect(find.byKey(const Key('chat_edit_btn_101')), findsOneWidget);
    expect(find.byKey(const Key('chat_edit_btn_102')), findsNothing);

    // Вводим черновик, нажимаем редактировать, затем отменяем — черновик восстанавливается
    await tester.enterText(find.byKey(const Key('chat_message_input')), 'Мой черновик');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat_edit_btn_101')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat_editing_banner')), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byKey(const Key('chat_message_input'))).controller!.text,
      'Моё отправленное сообщение',
    );
    await tester.tap(find.byKey(const Key('chat_edit_cancel_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat_editing_banner')), findsNothing);
    expect(
      tester.widget<TextField>(find.byKey(const Key('chat_message_input'))).controller!.text,
      'Мой черновик',
    );

    // Редактируем и сохраняем
    await tester.tap(find.byKey(const Key('chat_edit_btn_101')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('chat_message_input')),
      'Исправленный текст',
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat_send_btn')));
    await tester.pumpAndSettle();

    expect(fakeChat.edits, [(101, 'Исправленный текст')]);
    expect(find.text('Исправленный текст'), findsOneWidget);
    expect(find.text('изм.'), findsOneWidget);
    expect(find.byKey(const Key('chat_editing_banner')), findsNothing);
  });

  testWidgets('IncidentChatCard: 1-click копирование и редактирование сообщения', (
    tester,
  ) async {
    final copied = _installClipboardMock(tester);
    final fakeChat = _FakeChat(sampleComments);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentOrganizationProvider.overrideWithBuild((_, _) => 1),
          currentUserIdProvider.overrideWithValue(7),
          permissionStateProvider.overrideWithBuild((_, _) => staffPerms),
          isOfflineProvider.overrideWithValue(false),
          incidentChatProvider(42).overrideWith(() => fakeChat),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: IncidentChatCard(incidentId: 42),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('chat_card_copy_btn_102')));
    await tester.pumpAndSettle();
    expect(copied, ['Сообщение коллеги']);

    expect(find.byKey(const Key('chat_card_edit_btn_101')), findsOneWidget);
    expect(find.byKey(const Key('chat_card_edit_btn_102')), findsNothing);

    await tester.tap(find.byKey(const Key('chat_card_edit_btn_101')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat_card_editing_banner')), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Отредактировано в карточке');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat_card_send_btn')));
    await tester.pumpAndSettle();

    expect(fakeChat.edits, [(101, 'Отредактировано в карточке')]);
    expect(find.text('Отредактировано в карточке'), findsOneWidget);
    expect(find.text('изм.'), findsOneWidget);
  });

  testWidgets('GisAppealCard: исполнено по дефолту включено, 1-click копирование и правка сохранённого ответа', (
    tester,
  ) async {
    final copied = _installClipboardMock(tester);
    final service = _FakeIncidentService();
    final bus = RealtimeEventBus();
    addTearDown(bus.dispose);

    // 1) Новое обращение без gisAnswerMarkDone -> тумблер включён по умолчанию
    final freshAppeal = IncidentResponse(
      id: 55,
      updatedAt: '2026-12-14T10:00:00Z',
      gisAppealGuid: 'guid-55',
      gisAppealStatus: 'В работе',
      gisAnswerText: 'Отправленный ранее ответ',
      gisAnswerAt: '2026-12-14T11:00:00Z',
      gisAnswerMarkDone: null,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          permissionStateProvider.overrideWithBuild((_, _) => staffPerms),
          isOfflineProvider.overrideWithValue(false),
          incidentServiceProvider.overrideWithValue(service),
          gisExecutorsProvider.overrideWith((_) async => const []),
          realtimeEventBusProvider.overrideWithValue(bus),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: GisAppealCard(incident: freshAppeal),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final markDoneSwitch = tester.widget<SwitchListTile>(
      find.widgetWithText(SwitchListTile, 'Отметить обращение исполненным'),
    );
    expect(markDoneSwitch.value, isTrue);

    // 2) Копирование ответа 1 кнопкой
    await tester.tap(find.byKey(const Key('gis_answer_copy_btn')));
    await tester.pumpAndSettle();
    expect(copied, ['Отправленный ранее ответ']);

    // 3) Изменение уже отправленного ответа и сохранение
    await tester.tap(find.byKey(const Key('gis_answer_edit_btn')));
    await tester.pump();
    await tester.enterText(
      find.byType(TextField),
      'Исправленный ответ заявителю',
    );
    await tester.pumpAndSettle();

    final saveBtn = find.widgetWithText(FilledButton, 'Сохранить ответ');
    await tester.ensureVisible(saveBtn);
    await tester.tap(saveBtn);
    await tester.pumpAndSettle();

    expect(service.updates, hasLength(1));
    expect(service.updates.single.gisAnswerText, 'Исправленный ответ заявителю');
    expect(service.updates.single.gisAnswerMarkDone, isTrue);
  });

  testWidgets('GisAppealCard: 1-click копирование доступно даже только для чтения и уважает markDone=false', (
    tester,
  ) async {
    final copied = _installClipboardMock(tester);
    final bus = RealtimeEventBus();
    addTearDown(bus.dispose);

    final readOnlyPerms = const PermissionSnapshot(
      isLoaded: true,
      permissions: {PermissionKey.incidentRead: true},
    );
    final inc = IncidentResponse(
      id: 56,
      updatedAt: '2026-12-14T10:00:00Z',
      gisAppealGuid: 'guid-56',
      gisAnswerText: 'Текст ответа только чтение',
      gisAnswerMarkDone: false,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          permissionStateProvider.overrideWithBuild((_, _) => readOnlyPerms),
          isOfflineProvider.overrideWithValue(false),
          gisExecutorsProvider.overrideWith((_) async => const []),
          realtimeEventBusProvider.overrideWithValue(bus),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: GisAppealCard(incident: inc),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final markDoneSwitch = tester.widget<SwitchListTile>(
      find.widgetWithText(SwitchListTile, 'Отметить обращение исполненным'),
    );
    expect(markDoneSwitch.value, isFalse);

    expect(find.byKey(const Key('gis_answer_edit_btn')), findsNothing);
    await tester.tap(find.byKey(const Key('gis_answer_copy_btn')));
    await tester.pumpAndSettle();
    expect(copied, ['Текст ответа только чтение']);
  });
}
