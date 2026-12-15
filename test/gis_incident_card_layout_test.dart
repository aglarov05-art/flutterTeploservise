import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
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
import 'package:teploservice_flutter/screens/incident_detail_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/chat_read_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/services/incident_schedule_manager.dart';
import 'package:teploservice_flutter/widgets/incident_detail/incident_attachments_card.dart';
import 'package:teploservice_flutter/widgets/incident_detail/gis_appeal_card.dart';

import 'offline/fake_adapter.dart';

class _Read extends UnreadCountsNotifier {
  @override
  Map<int, int> build() => const {};
  @override
  Future<void> fetchAll() async {}
  @override
  Future<void> enterIncident(int id) async {}
  @override
  void leaveIncident(int id) {}
}

class _Schedule implements IncidentScheduleManager {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Chat extends IncidentChat {
  @override
  Stream<List<IncidentComment>> build(int id) => Stream.value([]);
}

const _number = 'QA1512-ГИС-000000000000000000000001';
const _title =
    'QA1512. Неравномерный обогрев в дальнем подъезде учебного дома ($_number)';
const _address =
    'Учебная область, вымышленный город Демонстрационный, микрорайон Проверки длинных адресов, бульвар Учебных тепловых сетей, дом ТЕСТ-1512, корпус Северный, строение А';
const _due = '22.12.2026';
const _message =
    'После запуска отопления в дальнем подъезде верхние этажи прогреваются неравномерно.\nПросим проверить причину и сообщить срок следующего осмотра.\nКод проверки поиска КварцСирень1512.\nhttps://example.invalid/attachments/qa1512/inspection/2026/12/14/results?test=123456789';
const _name =
    'Акт обследования отопления учебного дома от 15 декабря 2026 года';
const _pdf = '$_name (подписан).pdf';
const _doc = '$_name (черновик).docx';
const _path = '/api/v1/incidents/42/attachments';
const _files = [
  {
    'id': 17,
    'filename': _pdf,
    'file_size': 2345678,
    'created_at': '2026-12-15T17:10:00',
  },
  {
    'id': 19,
    'filename': _doc,
    'file_size': 1024,
    'created_at': '2026-12-15T18:20:00',
  },
  {'id': 21, 'filename': 'Претензия.pdf', 'gis_pretrial': true},
];

IncidentResponse _incident() => IncidentResponse(
  id: 42,
  title: _title,
  description: _message,
  status: IncidentStatus.open,
  updatedAt: '2026-12-15T17:57:00',
  gisAppealGuid: '15122026-1512-4512-8512-000000000001',
  gisAppealNumber: _number,
  gisAppealStatus: 'В работе',
  gisAppealDate: '2026-12-15T17:57:00',
  gisThemeName: 'Другая тема',
  gisApplicantOrg: 'Учебный заявитель QA1512',
  gisAddress: _address,
  gisPremisesNumber: 'ТЕСТ-017',
  gisApplicantEmail: 'qa1512.dispatcher.resident@example.invalid',
  gisApplicantPhone: '+7 000 000-00-00',
  gisText: _message,
  gisDueDate: _due,
);

void main() {
  late FakeAdapter api;
  final copied = <String>[];
  Future<void> open(
    WidgetTester tester,
    Size size, {
    bool files = false,
    bool readOnly = false,
    bool failFirst = false,
    IncidentResponse? record,
  }) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    copied.clear();
    final channels = tester.binding.defaultBinaryMessenger;
    channels.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add(call.arguments['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => channels.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    api = FakeAdapter();
    api.on('GET', _path, (_) {
      if (failFirst) {
        failFirst = false;
        return const FakeReply(503);
      }
      return const FakeReply(200, _files);
    });
    api.on('GET', '$_path/19/file', (_) => const FakeReply(404));
    final dio = fakeDio(api);
    addTearDown(dio.close);
    final inc = record ?? _incident();
    final vm = IncidentViewModel(
      raw: inc,
      descriptionText: _message,
      totalResidents: 0,
      formattedTimestamp: '15.12.2026 17:57',
      resolvedColorStatus: 'normal',
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          currentOrganizationProvider.overrideWithBuild((_, _) => 1),
          currentOrganizationFunctionProvider.overrideWithBuild(
            (_, _) => OrganizationFunction.uk,
          ),
          permissionStateProvider.overrideWithBuild(
            (_, _) => PermissionSnapshot(
              isLoaded: true,
              permissions: {
                PermissionKey.incidentRead: true,
                PermissionKey.incidentCommentRead: true,
                PermissionKey.photoCreate: !readOnly,
                PermissionKey.photoDelete: !readOnly,
              },
            ),
          ),
          currentUserIdProvider.overrideWithValue(7),
          usersMapProvider.overrideWithValue(const AsyncData({})),
          singleIncidentProvider(42).overrideWith((_) => Stream.value(inc)),
          incidentScheduleManagerProvider.overrideWithValue(_Schedule()),
          allIncidentsProvider.overrideWith((_) => Stream.value([inc])),
          incidentViewModelsProvider.overrideWithValue(AsyncData([vm])),
          currentUserProvider.overrideWith((_) => Completer<Never>().future),
          incidentActivityFeedProvider(
            42,
          ).overrideWithBuild((_, _) async => []),
          isOfflineProvider.overrideWithValue(false),
          unreadCountsProvider.overrideWith(_Read.new),
          incidentChatProvider(42).overrideWith(_Chat.new),
        ],
        child: MaterialApp(
          home: files
              ? const Scaffold(
                  body: SingleChildScrollView(
                    child: IncidentAttachmentsCard(incidentId: 42),
                  ),
                )
              : const IncidentListScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> show(WidgetTester tester, Finder f) async {
    await Scrollable.ensureVisible(tester.element(f), alignment: 0.5);
    await tester.pumpAndSettle();
    expect(f.hitTestable(), findsOneWidget);
  }

  void fullText(WidgetTester tester, String text) {
    final paragraph = tester.renderObject<RenderParagraph>(find.text(text));
    expect(paragraph.didExceedMaxLines, isFalse, reason: text);
  }

  for (final size in const [Size(320, 568), Size(568, 300), Size(1200, 800)]) {
    testWidgets('Из журнала в импортированное обращение и обратно, $size', (
      tester,
    ) async {
      await open(tester, size);
      final marker = find.text('ГИС ЖКХ');
      expect(marker, findsOneWidget);
      fullText(tester, '№ $_number');
      fullText(tester, 'Срок: $_due');
      await show(tester, marker);
      await tester.tap(marker);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(IncidentDetailScreen), findsOneWidget);
      expect(find.byType(GisAppealCard), findsOneWidget);
      expect(find.text(_title), findsOneWidget);

      final jump = find.byKey(const Key('incident_gis_jump'));
      expect(jump.hitTestable(), findsOneWidget);
      await tester.tap(jump);
      await tester.pumpAndSettle();
      expect(find.text('Обращение ГИС ЖКХ').hitTestable(), findsOneWidget);

      const address = '$_address, пом. ТЕСТ-017';
      for (final text in [_number, address]) {
        fullText(tester, text);
        expect(tester.getSize(find.text(text)).width, greaterThan(170));
      }
      for (final date in ['15.12.2026', _due]) {
        final field = find.descendant(
          of: find.byType(GisAppealCard),
          matching: find.text(date),
        );
        await show(tester, field);
        final paragraph = tester.renderObject<RenderParagraph>(field);
        expect(
          paragraph.getBoxesForSelection(
            TextSelection(baseOffset: 0, extentOffset: date.length),
          ),
          hasLength(1),
        );
      }
      final copy = find.byTooltip('Копировать текст обращения');
      await show(tester, copy);
      await tester.tap(copy);
      await tester.pumpAndSettle();
      expect(copied, [_message]);
      expect(find.text(_pdf), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(IncidentListScreen), findsOneWidget);
      expect(api.requests.where((r) => r.method != 'GET'), isEmpty);
    });
    testWidgets(
      'Похожие имена документов, дата и открытие нужного файла, $size',
      (tester) async {
        await open(tester, size, files: true);
        expect(find.text('Претензия.pdf'), findsNothing);
        fullText(tester, 'Документы инцидента');
        fullText(tester, _pdf);
        fullText(tester, _doc);
        fullText(tester, '1 КБ · 15.12.2026 18:20');
        await show(tester, find.text(_doc));
        await tester.tap(find.text(_doc));
        await tester.pumpAndSettle();
        expect(api.calls, ['GET $_path', 'GET $_path/19/file']);
        expect(find.text('Файл не найден на сервере'), findsOneWidget);
        expect(find.byTooltip('Удалить'), findsNWidgets(2));
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        final delete = find.byTooltip('Удалить').last;
        await show(tester, delete);
        await tester.tap(delete);
        await tester.pumpAndSettle();
        expect(find.text('Удалить документ?'), findsOneWidget);
        final confirmText = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining(_doc),
        );
        final message = tester.renderObject<RenderParagraph>(confirmText);
        final lines = message.getBoxesForSelection(
          TextSelection(
            baseOffset: 0,
            extentOffset: message.text.toPlainText().length,
          ),
        );
        expect(lines.last.bottom, lessThanOrEqualTo(message.size.height + 1));
        final cancel = find.text('Отмена');
        await show(tester, cancel);
        await tester.tap(cancel);
        await tester.pumpAndSettle();
        expect(api.calls, ['GET $_path', 'GET $_path/19/file']);
        expect(find.text(_doc), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'Обычный инцидент не показывает признак ГИС и переход к обращению',
    (tester) async {
      await open(
        tester,
        const Size(320, 568),
        record: IncidentResponse(
          id: 42,
          title: 'Локальный инцидент',
          status: IncidentStatus.open,
        ),
      );
      expect(find.text('ГИС ЖКХ'), findsNothing);
      await tester.tap(find.text('Локальный инцидент'));
      await tester.pumpAndSettle();
      expect(find.byType(IncidentDetailScreen), findsOneWidget);
      expect(find.byKey(const Key('incident_gis_jump')), findsNothing);
      expect(find.byType(GisAppealCard), findsNothing);
    },
  );
  testWidgets(
    'Ошибку списка нельзя принять за отсутствие вложений, повтор доступен без права изменения',
    (tester) async {
      await open(
        tester,
        const Size(320, 568),
        files: true,
        failFirst: true,
        readOnly: true,
      );
      expect(find.text('Нет прикреплённых документов'), findsNothing);
      final retry = find.text('Повторить');
      await show(tester, retry);
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(api.calls, ['GET $_path', 'GET $_path']);
      expect(find.text(_doc), findsOneWidget);
      expect(find.byTooltip('Удалить'), findsNothing);
      expect(find.byTooltip('Прикрепить файл'), findsNothing);
      expect(find.text('Претензия.pdf'), findsNothing);
    },
  );
}
