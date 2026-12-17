import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/ai_report.dart';
import 'package:teploservice_flutter/services/ai_report_export.dart';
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
    });
  }
}
