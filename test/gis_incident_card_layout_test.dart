import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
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
import 'package:teploservice_flutter/providers/incident_card_settings.dart';
import 'package:teploservice_flutter/providers/incident_providers.dart';
import 'package:teploservice_flutter/screens/incident_list_screen.dart';
import 'package:teploservice_flutter/screens/incident_detail_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/chat_read_service.dart';
import 'package:teploservice_flutter/services/gis_executor_service.dart';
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
  gisAppealDate: DateTime(2026, 12, 15, 17, 57).toUtc().toIso8601String(),
  gisThemeName: 'Другая тема',
  gisApplicantOrg: 'Учебный заявитель QA1512',
  gisAddress: _address,
  gisPremisesNumber: 'ТЕСТ-017',
  gisApplicantEmail: 'qa1512.dispatcher.resident@example.invalid',
  gisApplicantPhone: '+7 000 000-00-00',
  gisText: _message,
  gisDueDate: _due,
);

// Тестовый HTTP-адаптер в Chrome завершается через очередь браузера.
// Даём ей выполняться, пока приложение показывает загрузку вложений.
Future<void> _settle(WidgetTester tester) async {
  if (kIsWeb) {
    for (var frame = 0; frame < 8; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      if (!tester.binding.hasScheduledFrame) break;
    }
  }
  await tester.pumpAndSettle();
}

void main() {
  test('ГИС сохраняет неполное ФИО и не дублирует номер в адресе', () {
    final record = IncidentResponse(
      id: 1,
      gisAppealGuid: 'test-1',
      gisApplicantLastName: ' Тестова ',
      gisApplicantFirstName: ' ',
      gisAddress: 'Лесная, д. 4, кв. № 001Б',
      gisPremisesNumber: '001б',
    );
    expect(record.gisApplicantName, 'Тестова');
    expect(record.gisAddressWithPremises(), record.gisAddress);
    expect(
      record.gisAddressWithPremises(house: 'Лесная, д. 4'),
      'Лесная, д. 4, пом. 001б',
    );

    final noHouse = IncidentResponse(
      id: 2,
      gisAppealGuid: 'test-2',
      gisPremisesNumber: 'пом. 14',
    );
    expect(noHouse.gisAddressWithPremises(), 'пом. 14');
    expect(noHouse.gisApplicantName, isNull);
    final noNumber = IncidentResponse(
      id: 3,
      gisAppealGuid: 'test-3',
      gisAddress: 'Дом 4',
      gisPremisesNumber: ' ',
    );
    expect(noNumber.gisAddressWithPremises(), 'Дом 4');
  });

  late FakeAdapter api;
  final copied = <String>[];
  Future<void> open(
    WidgetTester tester,
    Size size, {
    bool files = false,
    bool readOnly = false,
    bool failFirst = false,
    bool useRealFilters = false,
    IncidentResponse? record,
    Stream<IncidentResponse>? updates,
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
          gisExecutorsProvider.overrideWith((_) async => <GisExecutor>[]),
          currentOrganizationProvider.overrideWithBuild((_, _) => 1),
          currentOrganizationFunctionProvider.overrideWithBuild(
            (_, _) => OrganizationFunction.uk,
          ),
          permissionStateProvider.overrideWithBuild(
            (_, _) => PermissionSnapshot(
              isLoaded: true,
              permissions: {
                PermissionKey.incidentRead: true,
                PermissionKey.incidentUpdate: !readOnly,
                PermissionKey.incidentCommentRead: true,
                PermissionKey.photoCreate: !readOnly,
                PermissionKey.photoDelete: !readOnly,
              },
            ),
          ),
          currentUserIdProvider.overrideWithValue(7),
          usersMapProvider.overrideWithValue(const AsyncData({})),
          singleIncidentProvider(42).overrideWith((_) async* {
            yield inc;
            if (updates != null) yield* updates;
          }),
          incidentScheduleManagerProvider.overrideWithValue(_Schedule()),
          allIncidentsProvider.overrideWith((_) => Stream.value([inc])),
          if (!useRealFilters)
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
    await _settle(tester);
  }

  Future<void> show(WidgetTester tester, Finder f) async {
    await Scrollable.ensureVisible(tester.element(f), alignment: 0.5);
    await _settle(tester);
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
      fullText(tester, '25.12.2026 17:57');
      expect(find.text('Срок: $_due'), findsNothing);
      await show(tester, marker);
      await tester.tap(marker);
      await _settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.byType(IncidentDetailScreen), findsOneWidget);
      expect(find.byType(GisAppealCard), findsOneWidget);
      expect(find.text(_title), findsOneWidget);

      final jump = find.byKey(const Key('incident_gis_jump'));
      expect(jump.hitTestable(), findsOneWidget);
      await tester.tap(jump);
      await _settle(tester);
      expect(find.text('Обращение ГИС ЖКХ').hitTestable(), findsOneWidget);

      const address = '$_address, пом. ТЕСТ-017';
      for (final text in [_number, address]) {
        fullText(tester, text);
        expect(tester.getSize(find.text(text)).width, greaterThan(170));
      }
      expect(find.text('Срок в файле ГИС'), findsOneWidget);
      for (final date in ['15.12.2026 17:57', '25.12.2026 17:57', _due]) {
        final field = find.descendant(
          of: find.byType(GisAppealCard),
          matching: find.text(date),
        );
        await show(tester, field);
        final paragraph = tester.renderObject<RenderParagraph>(field);
        expect(paragraph.didExceedMaxLines, isFalse);
        // На узком экране время разрешено перенести целиком под датой.
        for (final part in date.split(' ')) {
          final start = date.indexOf(part);
          expect(
            paragraph.getBoxesForSelection(
              TextSelection(
                baseOffset: start,
                extentOffset: start + part.length,
              ),
            ),
            hasLength(1),
          );
        }
      }
      final copy = find.byTooltip('Копировать текст обращения');
      await show(tester, copy);
      await tester.tap(copy);
      await _settle(tester);
      expect(copied, [_message]);
      expect(find.text(_pdf), findsOneWidget);
      await tester.pageBack();
      await _settle(tester);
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
        await _settle(tester);
        expect(api.calls, ['GET $_path', 'GET $_path/19/file']);
        expect(find.text('Файл не найден на сервере'), findsOneWidget);
        expect(find.byTooltip('Удалить'), findsNWidgets(2));
        await tester.pump(const Duration(seconds: 5));
        await _settle(tester);
        final delete = find.byTooltip('Удалить').last;
        await show(tester, delete);
        await tester.tap(delete);
        await _settle(tester);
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
        await _settle(tester);
        expect(api.calls, ['GET $_path', 'GET $_path/19/file']);
        expect(find.text(_doc), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
  for (final size in const [Size(320, 667), Size(1200, 800)]) {
    testWidgets(
      'Заявитель и помещение видны и доступны для поиска в журнале, $size',
      (tester) async {
        const name = 'Тестова Александра Константиновна';
        const address = 'Учебная, д. 7, пом. 004Б/2';
        await open(
          tester,
          size,
          useRealFilters: true,
          record: IncidentResponse.fromJson({
            'id': 42,
            'title': 'Освещение',
            'status': 'open',
            'gis_appeal_guid': 'test-42',
            'gis_applicant_last_name': ' Тестова ',
            'gis_applicant_first_name': 'Александра',
            'gis_applicant_middle_name': 'Константиновна ',
            'gis_applicant_org': 'Название организации',
            'gis_premises_number': ' 004Б/2 ',
            'gis_address': 'Учебный город, ул. Учебная, д. 7',
            'affected_house_details': [
              {
                'saved_location_id': 7,
                'saved_location': {
                  'id': 7,
                  'name': 'Учебная, д. 7',
                  'latitude': 1.0,
                  'longitude': 1.0,
                },
              },
            ],
          }),
        );
        fullText(tester, name);
        fullText(tester, address);
        expect(find.text('Название организации'), findsNothing);
        final search = find.byType(TextField);
        for (final query in ['нет совпадений', 'тестова', '004б/2']) {
          await tester.enterText(search, query);
          await _settle(tester);
          expect(
            find.text(name),
            query == 'нет совпадений' ? findsNothing : findsOneWidget,
          );
        }
        final ref = ProviderScope.containerOf(
          tester.element(find.byType(IncidentListScreen)),
        );
        ref
            .read(incidentCardSettingsProvider.notifier)
            .toggle('gisApplicant', false);
        await _settle(tester);
        expect(find.text(name), findsNothing);
        expect(find.text(address), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Закрытое обращение ГИС остаётся в завершённых до подтверждения, $size',
      (tester) async {
        await open(
          tester,
          size,
          useRealFilters: true,
          record: IncidentResponse.fromJson({
            'id': 42,
            'title': 'Проверка отопления',
            'status': 'resolved',
            'gis_appeal_guid': 'test-42',
            'gis_appeal_date': '2020-12-24T08:30:45+03:00',
            'gis_appeal_status': 'В работе',
            'gis_applicant_org': 'Тестовая организация',
            'gis_address': _address,
            'gis_premises_number': 'ТЕСТ-017',
            'gis_answer_at': '2021-01-04T11:00:00+03:00',
          }),
        );
        final active = find.text('Активные 0');
        final completed = find.text('Заверш. 1');
        final card = find.byKey(const Key('incident_card_42'));
        final warning = find.textContaining('Проверьте отправку');
        expect(active, findsOneWidget);
        expect(completed, findsOneWidget);
        expect(find.text('Все 1'), findsOneWidget);
        expect(card, findsNothing);
        expect(warning, findsNothing);

        await tester.tap(completed);
        await _settle(tester);
        expect(card, findsOneWidget);
        fullText(tester, 'Тестовая организация');
        fullText(tester, '$_address, пом. ТЕСТ-017');
        expect(find.text('Закрыт в Teplo4'), findsOneWidget);
        expect(find.text('Просрочено: 1'), findsOneWidget);
        expect(find.text('Ответ просрочен'), findsOneWidget);
        await show(tester, warning);

        await tester.tap(active);
        await _settle(tester);
        expect(card, findsNothing);
        expect(warning, findsNothing);
        expect(find.text('Просрочено: 1'), findsNothing);
        expect(completed, findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final status in [IncidentStatus.open, IncidentStatus.closed]) {
    testWidgets('Отозвано — нет смены статуса в журнале и карточке ($status)', (
      tester,
    ) async {
      final record = IncidentResponse(
        id: 42,
        title: 'Проверка отопления',
        status: status,
        gisAppealGuid: 'test',
        gisAppealStatus: '  ОТОЗВАНО ',
        gisAppealDate: '2020-12-24T08:30:45Z',
      );
      await open(tester, const Size(390, 844), record: record);
      expect(find.text('Отозвано'), findsOneWidget);
      final card = find.byKey(const Key('incident_card_42'));
      await tester.tap(card);
      await _settle(tester);
      expect(find.byType(IncidentDetailScreen), findsOneWidget);
      expect(find.text('Отозвано'), findsWidgets);
      expect(find.text('Редактировать'), findsOneWidget);
      expect(find.text('Закрыть в Teplo4'), findsNothing);
      expect(find.text('Возобновить в Teplo4'), findsNothing);
      expect(find.text('Отметить обращение исполненным'), findsNothing);
      expect(find.text('Ответ просрочен'), findsNothing);
      await tester.pageBack();
      await _settle(tester);

      await tester.tap(find.byTooltip('Действия'));
      await _settle(tester);
      expect(find.text('Редактировать'), findsOneWidget);
      expect(find.text('Закрыть в Teplo4'), findsNothing);
      expect(find.text('Возобновить в Teplo4'), findsNothing);
      await tester.tapAt(const Offset(10, 10));
      await _settle(tester);

      await tester.drag(card, const Offset(-300, 0));
      await _settle(tester);
      expect(find.text('Редакт.'), findsOneWidget);
      expect(find.text('Возобновить'), findsNothing);
      expect(find.text('Завершить'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'Локальное закрытие и выгрузка не прячут просрочку до подтверждения ГИС',
    (tester) async {
      final registered = DateTime(2020, 12, 24, 8, 30, 45);
      await open(
        tester,
        const Size(320, 667),
        record: IncidentResponse(
          id: 42,
          title: 'Проверка отопления',
          createdAt: '2021-01-08T10:10:00',
          status: IncidentStatus.resolved,
          gisAppealGuid: 'test',
          gisAppealDate: registered.toUtc().toIso8601String(),
          gisAppealStatus: 'В работе',
          gisAnswerText: 'Черновик',
          gisAnswerAt: '2021-01-04T11:00:00',
        ),
      );
      final pulse = find.byKey(const Key('gis_reply_overdue_pulse'));
      expect(find.text('Просрочено: 1'), findsOneWidget);
      final filter = find.byKey(const Key('incident_overdue_filter'));
      await tester.tap(filter);
      await _settle(tester);
      expect(find.text('Только просроченные · 1'), findsOneWidget);
      await tester.tap(filter);
      await _settle(tester);
      expect(find.text('Просрочено: 1'), findsOneWidget);
      expect(find.text('Ответ просрочен'), findsOneWidget);
      expect(find.text('Завершён'), findsNothing);
      expect(find.text('03.01.2021 08:30:45'), findsOneWidget);
      expect(find.textContaining('Проверьте отправку'), findsOneWidget);
      final bounds = tester.getRect(find.byKey(const Key('incident_card_42')));
      final initial = tester.widget<AnimatedOpacity>(pulse).opacity;
      await tester.pump(const Duration(milliseconds: 1500));
      expect(tester.widget<AnimatedOpacity>(pulse).opacity, isNot(initial));
      await tester.pump(const Duration(milliseconds: 140));
      expect(tester.getRect(find.byKey(const Key('incident_card_42'))), bounds);
      final marker = find.text('ГИС ЖКХ');
      await show(tester, marker);
      await tester.tap(marker);
      await _settle(tester);
      expect(pulse, findsOneWidget);
      expect(find.text('Закрыт'), findsNothing);
      expect(find.text('Решён'), findsNothing);
      expect(find.text('Возобновить в Teplo4'), findsOneWidget);
      expect(find.text('24.12.2020 08:30:45'), findsNWidgets(2));
      expect(find.text('03.01.2021 08:30:45'), findsNWidgets(2));
      expect(find.textContaining('08.01.2021'), findsNothing);
      expect(find.textContaining('Проверьте отправку'), findsNWidgets(2));
      expect(api.requests.where((r) => r.method != 'GET'), isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'Повторный импорт обновляет даты и необходимость ответа без переоткрытия',
    (tester) async {
      final changes = StreamController<IncidentResponse>();
      addTearDown(changes.close);
      await open(tester, const Size(390, 844), updates: changes.stream);
      await tester.tap(find.text('ГИС ЖКХ'));
      await _settle(tester);
      final appeal = find.byType(GisAppealCard);
      Finder inside(String text) =>
          find.descendant(of: appeal, matching: find.text(text));
      expect(inside(_due), findsOneWidget);
      final record = _incident().toJson();
      for (final (field, value) in <(String, Object)>[
        ('gis_due_date', '21.11.2020'),
        (
          'gis_appeal_date',
          DateTime(2020, 11, 6, 12, 49).toUtc().toIso8601String(),
        ),
        ('gis_answer_not_required', true),
      ]) {
        record[field] = value;
        changes.add(IncidentResponse.fromJson(record));
        await _settle(tester);
        expect(inside('21.11.2020'), findsOneWidget);
        expect(inside(_due), findsNothing);
        if (field == 'gis_appeal_date') {
          expect(inside('16.11.2020 12:49'), findsOneWidget);
          expect(inside('Ответ просрочен'), findsOneWidget);
        }
      }
      expect(inside('Ответ не требуется'), findsOneWidget);
      expect(find.text('Ответ просрочен'), findsNothing);
      expect(find.byKey(const Key('gis_reply_overdue_pulse')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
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
      await _settle(tester);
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
      await _settle(tester);
      expect(api.calls, ['GET $_path', 'GET $_path']);
      expect(find.text(_doc), findsOneWidget);
      expect(find.byTooltip('Удалить'), findsNothing);
      expect(find.byTooltip('Прикрепить файл'), findsNothing);
      expect(find.text('Претензия.pdf'), findsNothing);
    },
  );
}
