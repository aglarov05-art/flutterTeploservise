import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:teploservice_flutter/models/equipment_models.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/services/incident_print_pdf.dart';

import 'incident_print_fonts.dart';

// Фиксируем слова в момент записи на страницу, после разбиения текста.
// Так можно проверить кириллицу и переносы без внешнего PDF-ридера.
class _RecordingFont extends pw.TtfFont {
  _RecordingFont(super.data);
  final words = <String>[];
  String get text => words.join(' ');

  @override
  PdfFont buildFont(PdfDocument pdfDocument) =>
      _RecordingTtf(pdfDocument, data, words);
}

class _RecordingTtf extends PdfTtfFont {
  _RecordingTtf(super.pdfDocument, super.bytes, this.words);
  final List<String> words;

  @override
  void putText(stream, String text) {
    words.add(text);
    super.putText(stream, text);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  registerIncidentPrintFonts();
  final generatedAt = DateTime(2026, 12, 14, 14, 30);
  late _RecordingFont font;
  setUp(() async {
    font = _RecordingFont(
      await rootBundle.load('assets/fonts/Roboto-Regular.ttf'),
    );
  });

  final incident = IncidentResponse(
    id: 42,
    title: 'Проверка отопления во втором подъезде',
    status: IncidentStatus.inProgress,
    severity: 'high',
    createdAt: '2026-12-13T10:30:00',
    startedAt: '2026-12-14T08:30:00',
    finishedAt: '2026-12-15T13:00:00',
    description: 'Осмотреть ввод в дом.\r\nСогласовать время с жильцами.',
    assignedTo: 5,
    reportedBy: 6,
    boilerHouseId: 2,
    supplyFullyStopped: true,
    equipmentUnitImpacts: const [
      IncidentEquipmentUnitImpact(boilerNumber: 7, boilerStopped: true),
    ],
    equipmentDefects: const [
      IncidentEquipmentDefectModel(
        id: 3,
        incidentId: 42,
        localUuid: 'hidden-unit',
        customPartName: 'Насос',
        failureMode: 'mechanical_jam',
      ),
    ],
    affectedHouseIds: [11, 12],
    affectedHouseDetails: [
      AffectedHouseDetail(savedLocationId: 11, residentsCount: 175),
    ],
    gisAppealGuid: 'hidden-appeal',
    gisAppealNumber: 'ГИС-143',
    gisAddress: 'ул. Садовая, 9',
    gisPremisesNumber: '16',
    gisAppealDate: DateTime(2026, 12, 12, 9, 15).toUtc().toIso8601String(),
    gisDueDate: '20.12.2026',
    gisText: 'В квартире холодно. Просим проверить систему отопления.',
    gisAnswerText: 'Запланирован выезд бригады.',
    gisAnswerExecutorName: 'Волков И. А.',
    gisAnswerFullText: 'hidden-pretrial',
    lastComment: IncidentComment(
      id: 1,
      incidentId: 42,
      text: 'hidden-last',
      createdAt: '',
    ),
  );
  final messages = [
    IncidentComment(
      id: 1,
      incidentId: 42,
      text: 'Заявка принята.',
      createdAt: '2026-12-13T10:33:00',
      userId: 5,
    ),
    IncidentComment(
      id: 2,
      incidentId: 42,
      text: '📎 температура.jpg',
      createdAt: '2026-12-13T11:00:00',
      residentAuthor: IncidentCommentAuthor(id: 3, fullName: 'Орлова Н. В.'),
      attachmentUrl: 'hidden-url',
      attachmentName: 'температура.jpg',
    ),
    IncidentComment(
      id: -1,
      incidentId: 42,
      text: 'hidden-draft',
      createdAt: '',
    ),
    IncidentComment(id: 4, incidentId: 51, text: 'hidden-other', createdAt: ''),
  ];

  test(
    'печатает данные карточки и опубликованные сообщения без служебных полей',
    () async {
      final bytes = await IncidentPrintPdf.buildPdfBytes(
        incidents: [incident],
        commentsByIncident: {42: messages},
        userNames: {5: 'Петров П. С.'},
        houseNames: {11: 'ул. Садовая, 9', 12: 'ул. Садовая, 11'},
        boilerHouseAddresses: {2: 'ул. Лесная, 2'},
        generatedAt: generatedAt,
        fontOverride: font,
      );
      expect(ascii.decode(bytes.sublist(0, 5)), '%PDF-');
      expect(font.text, isNot(contains('hidden')));
      expect(font.words.where((w) => w == 'температура.jpg'), hasLength(1));
      for (final expected in [
        'Карточка инцидента №42',
        'В работе',
        'Высокая',
        'Регистрация в ГИС 12.12.2026 09:15',
        'Срок ответа 22.12.2026 09:15',
        'Срок из файла ГИС 20.12.2026',
        'Проверка отопления',
        'Согласовать время',
        'Ответственный Петров П. С.',
        'Затронутые дома (2)',
        'ул. Садовая, 9',
        '175 чел.',
        'ул. Садовая, 11',
        'Котельная ул. Лесная, 2',
        'ГВС, Отопление',
        'Котёл №7',
        'Насос',
        'ГИС-143',
        'пом. 16',
        'В квартире холодно.',
        'Волков И. А.',
        'Запланирован выезд',
        'Комментарии (2)',
        'Заявка принята.',
        'Орлова Н. В.',
        'температура.jpg',
      ]) {
        expect(font.text, contains(expected));
      }
    },
  );

  test(
    'не подставляет чат или сведения РСО, если разделы недоступны',
    () async {
      await IncidentPrintPdf.buildPdfBytes(
        incidents: [incident],
        showRsoDetails: false,
        fontOverride: font,
      );
      expect(font.text, contains('Обращение ГИС ЖКХ'));
      for (final excluded in [
        'hidden',
        'Комментарии',
        'Насос',
        'Котельная',
        'ГВС',
      ]) {
        expect(font.text, isNot(contains(excluded)));
      }
    },
  );

  test('набор карточек сохраняет порядок и нумерацию страниц', () async {
    await IncidentPrintPdf.buildPdfBytes(
      incidents: List.generate(
        25,
        (index) => IncidentResponse(
          id: 100 - index,
          title: 'Тест_$index',
          status: IncidentStatus.closed,
        ),
      ),
      commentsByIncident: const {99: []},
      fontOverride: font,
    );
    expect(
      font.words.where((w) => w.startsWith('Тест_')),
      List.generate(25, (n) => 'Тест_$n'),
    );
    expect(font.text, contains('Стр. 25 из 25'));
    expect(font.text, contains('Нет сообщений'));
  });

  test(
    'переносит длинные поля, все строки описания, ответ ГИС и чат без потерь',
    () async {
      final rows = List.generate(230, (n) => 'Строка_$n');
      final reply = List.generate(1700, (n) => 'Ответ_$n');
      final message = 'Ж' * 4800;
      await IncidentPrintPdf.buildPdfBytes(
        incidents: [
          IncidentResponse(
            id: 24,
            title: 'Длинная карточка',
            description: rows.join('\r\n'),
            gisAppealGuid: 'hidden',
            gisAddress: 'Название ' * 850,
            gisAnswerText: reply.join(' '),
            affectedHouseIds: List.generate(70, (i) => i + 1),
          ),
        ],
        commentsByIncident: {
          24: [
            IncidentComment(
              id: 9,
              incidentId: 24,
              text: message,
              createdAt: '',
            ),
          ],
        },
        fontOverride: font,
      );
      expect(font.words.where((w) => w.startsWith('Строка_')), rows);
      expect(font.words.where((w) => w.startsWith('Ответ_')), reply);
      expect(font.words.where((w) => w == 'Название'), hasLength(850));
      expect(font.text, contains('Дом №70'));
      final letters = RegExp(r'^Ж+$');
      expect(font.words.where(letters.hasMatch).join(), message);
    },
  );

  test('собирает PDF со штатными шрифтами приложения', () async {
    final bytes = await IncidentPrintPdf.buildPdfBytes(
      incidents: [incident],
      commentsByIncident: {42: messages},
      userNames: {5: 'Петров П. С.'},
      houseNames: {11: 'ул. Садовая, 9', 12: 'ул. Садовая, 11'},
      boilerHouseAddresses: {2: 'ул. Лесная, 2'},
      generatedAt: generatedAt,
    );
    expect(ascii.decode(bytes.sublist(0, 5)), '%PDF-');
  });

  test(
    'журнал сохраняет порядок и каждый номер ровно один раз на сотнях строк',
    () async {
      final incidents = List.generate(
        501,
        (n) => IncidentResponse(
          id: 700000 - n,
          title: n == 0 ? 'Ж' * 10000 : 'Восстановление подачи отопления',
          createdAt: '2026-12-13T10:30:00',
          status: IncidentStatus.inProgress,
          assignedTo: n == 0 ? 9 : 5,
          affectedHouseIds: [11, 12, 13],
        ),
      );
      await IncidentPrintPdf.buildPdfBytes(
        incidents: incidents,
        journal: true,
        fontOverride: font,
        userNames: {5: 'Петров П. С.', 9: 'Длинное имя\n' * 1000},
        houseNames: {11: 'ул. Садовая, 9'},
      );
      final headers = font.words.where((w) => w == 'Журнал').length;
      expect(headers, inInclusiveRange(2, 60));
      expect(font.words.where((w) => w == 'Ответственный'), hasLength(headers));
      expect(
        font.words.where((w) => w.startsWith('№') && w.length > 1),
        incidents.map((i) => '№${i.id}'),
      );
      expect(font.text, contains('Стр. $headers из $headers'));
      expect(font.text, contains('…'));
      expect(font.text, contains('ул. Садовая, 9 · ещё 2'));
      expect(font.text, contains('13.12.2026 10:30'));
      expect(font.text, contains('В работе Петров П. С.'));
    },
  );

  test(
    'в журнале есть адрес и тема, нет чата, ответа ГИС и закрытых сведений РСО',
    () async {
      await IncidentPrintPdf.buildPdfBytes(
        incidents: [incident, IncidentResponse(id: 55, boilerHouseId: 2)],
        journal: true,
        commentsByIncident: {42: messages},
        boilerHouseAddresses: {2: 'ул. Лесная, 2'},
        showRsoDetails: false,
        fontOverride: font,
      );
      expect(font.text, contains('Стр. 1 из 1'));
      expect(font.text, contains('Проверка отопления во втором подъезде'));
      expect(font.text, contains('12.12.2026 09:15'));
      expect(font.text, contains('Ответ до 22.12.2026 09:15'));
      expect(font.text, isNot(contains('13.12.2026 10:30')));
      expect(font.text, contains('ул. Садовая, 9'));
      expect(font.text, contains('Без названия'));
      for (final excluded in [
        'hidden',
        'Заявка принята',
        'Запланирован выезд',
        'Лесная',
      ]) {
        expect(font.text, isNot(contains(excluded)));
      }
    },
  );

  test(
    'В PDF выгруженный ответ без подтверждения ГИС остаётся просроченным',
    () async {
      final uploaded = IncidentResponse(
        id: 8,
        gisAppealGuid: 'test',
        gisAppealDate: DateTime(2026, 12, 4, 14, 30).toUtc().toIso8601String(),
        gisAnswerAt: '2026-12-07T08:30:00Z',
        status: IncidentStatus.resolved,
      );
      await IncidentPrintPdf.buildPdfBytes(
        incidents: [uploaded],
        generatedAt: generatedAt,
        fontOverride: font,
      );
      expect(font.text, contains('Закрыт в Teplo4'));
      expect(font.text, isNot(contains('Завершено в ГИС')));
      expect(font.text, contains('Ответ просрочен'));
      expect(font.text, contains('Проверьте отправку'));
      expect(font.text, contains('Срок ответа 14.12.2026 14:30'));
    },
  );

  test(
    'В журнале PDF у отозванного обращения нет срока и подтверждения ответа',
    () async {
      await IncidentPrintPdf.buildPdfBytes(
        incidents: [
          IncidentResponse(
            id: 21,
            gisAppealGuid: 'test',
            gisAppealStatus: 'Отозвано',
            gisAppealDate: '2024-12-01T10:00:00Z',
          ),
        ],
        journal: true,
        generatedAt: generatedAt,
        fontOverride: font,
      );
      expect(font.text, contains('Отозвано в ГИС'));
      expect(font.text, isNot(contains('Завершено в ГИС')));
      expect(font.text, isNot(contains('Ответ до')));
      expect(font.text, isNot(contains('Ответ просрочен')));
    },
  );

  test('не создаёт пустой документ', () async {
    await expectLater(
      IncidentPrintPdf.buildPdfBytes(incidents: []),
      throwsArgumentError,
    );
  });
}
