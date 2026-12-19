import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/ai_report.dart';
import 'package:teploservice_flutter/services/ai_report_export.dart';
import 'package:teploservice_flutter/services/ai_report_pdf.dart';
import 'package:xml/xml.dart';

AiReportPreview _preview(AssistantFormat format) => AiReportPreview.fromJson({
  'title': 'Приборы учёта',
  'organization_function': 'uk',
  'period': 'Март 2026',
  'metrics': {'Дом А': '50 < 100 кВт·ч'},
  'notes': ['Есть пробелы в показаниях.'],
  'local_labels': {'Дом А': 'ул. Летняя, д. 4', 'Дом Б': 'Не использовать'},
  'local_answer': 'Ответ из БД',
  'local_total': 1,
  'local_records': [
    {'ФИО': 'Иванов Иван'},
  ],
  'has_data': true,
  'snapshot': 'opaque-snapshot',
  'prepared_at': '2026-03-30T22:52:00Z',
  'assistant': {'format': format.name, 'question': 'Внутреннее поручение'},
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final result = AiReportResult.fromJson({
    'text':
        'Дом А & фактические данные.\n<xml/> \u0001 ![image](file:untrusted)',
    'style': 'analysis',
    'provider': 'google_chromium',
    'warnings': ['Сверьте данные.'],
  });

  for (final format in [
    AssistantFormat.letter,
    AssistantFormat.act,
    AssistantFormat.certificate,
  ]) {
    test('Документ «${format.label}» во всех трёх форматах', () async {
      final data = _preview(format);
      const scope = 'Все дома';
      expect(result.forClipboard(data, scope), isNot(contains('Иванов Иван')));
      final pdf = await AiReportExport.pdf.build(data, result, scope: scope);
      expect(ascii.decode(pdf.take(4).toList()), '%PDF');
      final md = utf8.decode(
        await AiReportExport.markdown.build(data, result, scope: scope),
      );
      expect(md, startsWith('# ${format.label}\n'));
      expect(md, contains('50 &lt; 100'));
      expect(md, isNot(contains('![image]')));
      expect(md, isNot(contains('<xml/>')));
      final docx = await AiReportExport.docx.build(data, result, scope: scope);
      final archive = ZipDecoder().decodeBytes(docx, verify: true);
      XmlDocument part(String name) =>
          XmlDocument.parse(utf8.decode(archive.findFile(name)!.content));
      expect(
        part(
          '[Content_Types].xml',
        ).findAllElements('Override').single.getAttribute('PartName'),
        '/word/document.xml',
      );
      expect(
        part(
          '_rels/.rels',
        ).findAllElements('Relationship').single.getAttribute('Target'),
        'word/document.xml',
      );
      final document = part('word/document.xml');
      expect(document.rootElement.name.local, 'document');
      expect(document.findAllElements('xml'), isEmpty);
      final body = document.rootElement.innerText;
      expect(body, contains('50 < 100'));
      expect(body, contains('& фактические данные.'));
      for (final content in [md, body]) {
        for (final text in [
          format.label,
          scope,
          'ул. Летняя, д. 4',
          'Есть пробелы',
          'Сверьте данные.',
          'Март 2026',
        ]) {
          expect(content, contains(text));
        }
        for (final hidden in [
          'Не использовать',
          'Иванов Иван',
          'Ответ из БД',
          'opaque-snapshot',
          'Внутреннее поручение',
          '\u0001',
        ]) {
          expect(content, isNot(contains(hidden)));
        }
      }
      for (final file in AiReportExport.values) {
        expect(
          result.fileName(data, file.extension),
          endsWith('.${file.extension}'),
        );
      }
      expect(
        md,
        contains('Проект подготовлен ИИ. Сверьте текст с исходными показателями.'),
      );
      expect(
        body,
        contains('Проект подготовлен ИИ. Сверьте текст с исходными показателями.'),
      );
      expect(
        aiReportPdfHeader(data, result),
        'Pulse  /  ${format.label}  /  ${result.style.label}',
      );
      expect(
        aiReportPdfFooter(result),
        'Текст составлен ИИ. Сверьте выводы с показателями.',
      );
    });
  }

  test('AiReportResult.fromJson контракт для AI, local fallback и невалидных провайдеров', () {
    final ai = AiReportResult.fromJson({
      'text': 'ИИ-вывод',
      'style': 'analysis',
      'provider': 'google_chromium',
      'warnings': <String>[],
    });
    expect(ai.provider, 'google_chromium');
    expect(ai.resultSource, 'ai');
    expect(ai.analysisAvailable, isTrue);
    expect(ai.isLocalFallback, isFalse);

    final fallback = AiReportResult.fromJson({
      'text': 'Дом А — 50 < 100 кВт·ч',
      'style': 'brief',
      'provider': 'local',
      'result_source': 'local_fallback',
      'analysis_available': false,
      'warnings': <String>[],
    });
    expect(fallback.provider, 'local');
    expect(fallback.resultSource, 'local_fallback');
    expect(fallback.analysisAvailable, isFalse);
    expect(fallback.isLocalFallback, isTrue);

    final legacyLocal = AiReportResult.fromJson({
      'text': 'Локальная сводка',
      'style': 'analysis',
      'provider': 'local',
      'warnings': <String>[],
    });
    expect(legacyLocal.provider, 'local');
    expect(legacyLocal.resultSource, 'local_fallback');
    expect(legacyLocal.analysisAvailable, isFalse);
    expect(legacyLocal.isLocalFallback, isTrue);

    final rewrapped = fallback.forPreview(_preview(AssistantFormat.act));
    expect(rewrapped.format, AssistantFormat.act);
    expect(rewrapped.provider, 'local');
    expect(rewrapped.resultSource, 'local_fallback');
    expect(rewrapped.analysisAvailable, isFalse);
    expect(rewrapped.isLocalFallback, isTrue);

    for (final invalid in [
      {
        'text': 'Текст',
        'style': 'analysis',
        'provider': 'groq',
        'warnings': <String>[],
      },
      {
        'text': 'Текст',
        'style': 'analysis',
        'provider': '',
        'warnings': <String>[],
      },
      {
        'text': 'Текст',
        'style': 'analysis',
        'provider': null,
        'warnings': <String>[],
      },
      {
        'text': '   ',
        'style': 'analysis',
        'provider': 'local',
        'warnings': <String>[],
      },
    ]) {
      expect(
        () => AiReportResult.fromJson(invalid),
        throwsFormatException,
      );
    }
  });

  test('Локальный fallback честно маркируется в буфере, PDF, DOCX и Markdown', () async {
    final data = _preview(AssistantFormat.report);
    final standardPreview = AiReportPreview.fromJson({
      'title': 'Приборы учёта',
      'organization_function': 'uk',
      'period': 'Март 2026',
      'metrics': {'Дом А': '50 < 100 кВт·ч'},
      'notes': ['Есть пробелы в показаниях.'],
      'local_labels': {'Дом А': 'ул. Летняя, д. 4'},
      'has_data': true,
      'snapshot': 'opaque-snapshot',
      'prepared_at': '2026-03-30T22:52:00Z',
    });
    final fallbackWithoutNote = AiReportResult.fromJson({
      'text': 'Дом А: 50 < 100 кВт·ч.',
      'style': 'analysis',
      'provider': 'local',
      'result_source': 'local_fallback',
      'analysis_available': false,
      'warnings': <String>[],
    });
    final fallbackWithNote = AiReportResult.fromJson({
      'text': 'Текстовый анализ недоступен. Показаны локальные показатели отчёта.\n\nДом А: 50 < 100 кВт·ч.',
      'style': 'analysis',
      'provider': 'local',
      'result_source': 'local_fallback',
      'analysis_available': false,
      'warnings': ['Текстовый анализ недоступен. Показаны локальные показатели отчёта.'],
    });

    final clipboardWithout = fallbackWithoutNote.forClipboard(data, 'Все дома');
    expect(
      clipboardWithout,
      contains('Текстовый анализ ИИ недоступен. Показаны локальные показатели отчёта.'),
    );
    expect(clipboardWithout, isNot(contains('Иванов Иван')));

    final clipboardWith = fallbackWithNote.forClipboard(data, 'Все дома');
    expect(
      'Текстовый анализ ИИ недоступен. Показаны локальные показатели отчёта.'
          .allMatches(clipboardWith)
          .length,
      0,
    );
    expect(
      clipboardWith,
      contains('Текстовый анализ недоступен. Показаны локальные показатели отчёта.'),
    );

    expect(
      aiReportPdfHeader(standardPreview, fallbackWithoutNote),
      'Pulse  /  Отчёт  /  Локальные показатели',
    );
    expect(
      aiReportPdfHeader(data, fallbackWithoutNote),
      'Pulse  /  Отчёт  /  Локальные показатели',
    );
    expect(
      aiReportPdfFooter(fallbackWithoutNote),
      'Показаны локальные показатели без анализа ИИ. Сверьте данные.',
    );

    final pdf = await AiReportExport.pdf.build(
      standardPreview,
      fallbackWithoutNote,
      scope: 'Все дома',
    );
    expect(ascii.decode(pdf.take(4).toList()), '%PDF');

    final md = utf8.decode(
      await AiReportExport.markdown.build(
        data,
        fallbackWithoutNote,
        scope: 'Все дома',
      ),
    );
    final docx = await AiReportExport.docx.build(
      data,
      fallbackWithoutNote,
      scope: 'Все дома',
    );
    final archive = ZipDecoder().decodeBytes(docx, verify: true);
    final body = XmlDocument.parse(
      utf8.decode(archive.findFile('word/document.xml')!.content),
    ).rootElement.innerText;

    for (final content in [md, body]) {
      expect(
        content,
        contains(
          'Показаны локальные показатели без текстового анализа ИИ. Сверьте данные.',
        ),
      );
      expect(content, isNot(contains('Проект подготовлен ИИ')));
      expect(content, contains('ул. Летняя, д. 4'));
    }
  });
}
