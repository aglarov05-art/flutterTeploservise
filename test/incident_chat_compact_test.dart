import 'dart:async';

import 'package:dio/dio.dart' show InterceptorsWrapper, Response;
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
import 'package:teploservice_flutter/screens/incident_chat_screen.dart';
import 'package:teploservice_flutter/screens/incident_detail_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/chat_read_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/widgets/incident_detail/incident_chat_card.dart';

import 'offline/fake_adapter.dart';

class _Read extends UnreadCountsNotifier {
  final events = <int>[];
  @override
  Map<int, int> build() => {42: 1};
  @override
  Future<void> enterIncident(int id) async {
    events.add(id);
  }

  @override
  void leaveIncident(int id) {
    events.add(-id);
  }
}

class _Chat extends IncidentChat {
  _Chat(this.first);
  final List<IncidentComment> first;
  final stream = StreamController<List<IncidentComment>>();
  final retries = <int>[];
  @override
  Stream<List<IncidentComment>> build(int id) {
    ref.onDispose(stream.close);
    stream.add(first);
    return stream.stream;
  }

  @override
  Future<void> retryPendingMessage(int outboxId) async {
    retries.add(outboxId);
  }
}

const _file =
    'Акт обследования теплового пункта корпуса 15 с подписью управляющей компании.pdf';

IncidentComment _message(
  int i, {
  String? text,
  String? status,
  bool file = false,
}) => IncidentComment(
  id: i,
  incidentId: 42,
  text: text ?? 'Сообщение $i',
  userId: 7,
  createdAt: '2026-12-15T12:15:00Z',
  localOutboxStatus: status,
  localOutboxId: status == null ? null : 76 - i,
  attachmentName: file ? _file : null,
);

void main() {
  late _Read read;
  late _Chat chat;
  Future<void> open(
    WidgetTester tester,
    Size size,
    List<IncidentComment> messages, {
    bool detail = false,
  }) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    read = _Read();
    chat = _Chat(messages);
    // В Chrome поток ответа адаптера не завершается внутри pumpAndSettle.
    // Для чата достаточно готового списка документов соседнего блока.
    final dio = fakeDio(FakeAdapter());
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          if (request.method == 'GET' &&
              request.path == '/incidents/42/attachments') {
            return handler.resolve(
              Response(
                requestOptions: request,
                statusCode: 200,
                data: const [],
              ),
            );
          }
          handler.next(request);
        },
      ),
    );
    addTearDown(dio.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          currentOrganizationProvider.overrideWithBuild((_, _) => 1),
          currentOrganizationFunctionProvider.overrideWithBuild(
            (_, _) => OrganizationFunction.uk,
          ),
          permissionStateProvider.overrideWithBuild(
            (_, _) => const PermissionSnapshot(
              isLoaded: true,
              permissions: {
                PermissionKey.incidentRead: true,
                PermissionKey.incidentCommentRead: true,
                PermissionKey.incidentCommentCreate: true,
              },
            ),
          ),
          currentUserIdProvider.overrideWithValue(7),
          usersMapProvider.overrideWithValue(const AsyncData({})),
          singleIncidentProvider(42).overrideWith(
            (_) => Stream.value(
              IncidentResponse(
                id: 42,
                title: 'Проверка',
                description: 'Длинное описание проблемы. ' * 45,
              ),
            ),
          ),
          incidentActivityFeedProvider(
            42,
          ).overrideWithBuild((_, _) async => []),
          isOfflineProvider.overrideWithValue(false),
          chatFreshnessProvider(42).overrideWith((_) async => null),
          unreadCountsProvider.overrideWith(() => read),
          incidentChatProvider(42).overrideWith(() => chat),
        ],
        child: MaterialApp(
          home: detail
              ? const IncidentDetailScreen(incidentId: 42)
              : const IncidentChatScreen(incidentId: 42),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  ScrollPosition history(WidgetTester tester) =>
      tester.widget<ListView>(find.byType(ListView).first).controller!.position;

  for (final size in [const Size(320, 568), const Size(568, 300)]) {
    testWidgets('Вложение и список действий при $size', (tester) async {
      await open(tester, size, [_message(1, file: true)]);
      final file = tester.widget<Text>(find.text(_file));
      expect(file.maxLines, isNot(1));
      await tester.tap(find.byKey(const Key('chat_attach_btn')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final doc = find.text('Документ или файл');
      await tester.ensureVisible(doc);
      await tester.pumpAndSettle();
      expect(doc.hitTestable(), findsOneWidget);
    });
    testWidgets('Статус и повтор неотправленного сообщения при $size', (
      tester,
    ) async {
      await open(tester, size, [
        _message(-2, status: 'pending'),
        _message(-1, status: 'failed_needs_review'),
      ]);
      expect(tester.takeException(), isNull);
      final retry = find.byKey(const Key('chat_retry_77'));
      await tester.ensureVisible(retry);
      await tester.pumpAndSettle();
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(chat.retries, [77]);
    });
    testWidgets(
      'Переписка осталась на месте и переход к длинному последнему сообщению при $size',
      (tester) async {
        final rows = List.generate(60, (i) => _message(i + 1));
        await open(tester, size, rows);
        final scroll = history(tester);
        scroll.jumpTo(120);
        await tester.pumpAndSettle();
        chat.stream.add(rows.sublist(0, 59));
        await tester.pumpAndSettle();
        expect(scroll.pixels, closeTo(120, 1));
        chat.stream.add([
          ...rows.sublist(0, 59),
          _message(61, text: 'Длинное сообщение ' * 100),
        ]);
        await tester.pumpAndSettle();
        expect(scroll.pixels, closeTo(120, 1));
        expect(find.text('Новые (1)'), findsOneWidget);
        await tester.tap(find.byKey(const Key('chat_jump_to_latest_btn')));
        await tester.pumpAndSettle();
        expect(scroll.extentAfter, lessThan(2));
        expect(
          find.byKey(const Key('chat_edit_btn_61')).hitTestable(),
          findsOneWidget,
        );
      },
    );
    testWidgets('Карточка отмечает прочтение при прокрутке к чату при $size', (
      tester,
    ) async {
      final rows = List.generate(45, (i) => _message(i + 1));
      await open(tester, size, rows, detail: true);
      expect(read.events, isEmpty);
      chat.stream.add([...rows, _message(46)]);
      await tester.pumpAndSettle();
      expect(read.events, isEmpty);
      await tester.ensureVisible(find.byType(IncidentChatCard));
      await tester.pumpAndSettle();
      expect(read.events, [42]);
      final scroll = history(tester);
      scroll.jumpTo(120);
      await tester.pumpAndSettle();
      chat.stream.add(rows);
      await tester.pumpAndSettle();
      expect(scroll.pixels, closeTo(120, 1));
      chat.stream.add([...rows, _message(47, file: true)]);
      await tester.pumpAndSettle();
      expect(scroll.pixels, closeTo(120, 1));
      final jump = find.text('Новые (1)');
      await tester.ensureVisible(jump);
      await tester.pumpAndSettle();
      await tester.tap(jump);
      await tester.pumpAndSettle();
      expect(scroll.extentAfter, lessThan(2));
      expect(tester.widget<Text>(find.text(_file)).maxLines, isNull);
      final outer = find
          .ancestor(
            of: find.byType(IncidentChatCard),
            matching: find.byType(SingleChildScrollView),
          )
          .first;
      tester.widget<SingleChildScrollView>(outer).controller!.jumpTo(0);
      await tester.pumpAndSettle();
      expect(read.events, [42, -42]);
    });
  }
}
