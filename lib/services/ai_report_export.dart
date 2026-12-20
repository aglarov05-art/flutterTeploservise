import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../models/ai_report.dart';
import 'ai_report_pdf.dart';

/// Все варианты собираются из уже разрешённого снимка на устройстве.
/// Не включаем ключ снимка, исходные указания или словарь локальных названий.
enum AiReportExport {
  pdf('PDF', 'pdf', 'application/pdf'),
  docx(
    'DOCX',
    'docx',
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  ),
  markdown('Markdown', 'md', 'text/markdown');

  const AiReportExport(this.label, this.extension, this.mimeType);
  final String label;
  final String extension;
  final String mimeType;

  Future<Uint8List> build(
    AiReportPreview data,
    AiReportResult report, {
    String? scope,
  }) async {
    if (this == pdf) return buildAiReportPdf(data, report, scope: scope);
    final paragraphs = _content(data, report, scope);
    if (this == docx) return _docx(paragraphs);
    return utf8.encode(_markdown(paragraphs));
  }
}

enum _Style { title, heading, body, note, warning, metric }

typedef _Paragraph = (_Style, String);

Iterable<_Paragraph> _content(
  AiReportPreview data,
  AiReportResult report,
  String? scope,
) sync* {
  final format =
      report.format ?? data.assistant?.format ?? AssistantFormat.report;
  yield (_Style.title, format.label);
  if (report.isQueryDocument) {
    // The local template already includes the title, period and every figure.
    yield (
      _Style.note,
      'Документ составлен по данным организации. Данные на ${data.preparedLabel}',
    );
    for (final warning in report.warnings) {
      yield (_Style.warning, warning);
    }
    final lines = const LineSplitter().convert(report.displayText(data));
    for (final line in lines.skip(lines.firstOrNull == format.label ? 1 : 0)) {
      if (line.trim().isNotEmpty) yield (_Style.body, line);
    }
    return;
  }
  yield (_Style.heading, data.displayTitle);
  yield (_Style.note, [data.period, ?scope].join(' · '));
  yield (_Style.note, 'Данные на ${data.preparedLabel}');
  yield (
    _Style.note,
    report.isLocalFallback
        ? 'Показаны локальные показатели без текстового анализа ИИ. Сверьте данные.'
        : 'Проект подготовлен ИИ. Сверьте текст с исходными показателями.',
  );
  for (final warning in report.warnings) {
    yield (_Style.warning, warning);
  }
  if (format == AssistantFormat.answer) {
    yield (_Style.heading, report.question ?? data.assistant!.question);
  }
  for (final line in const LineSplitter().convert(report.displayText(data))) {
    if (line.trim().isNotEmpty) yield (_Style.body, line);
  }
  yield (_Style.heading, 'Исходные показатели');
  for (final row in data.displayMetrics) {
    yield (_Style.metric, '${row.key} — ${row.value}');
  }
  for (final note in data.displayNotes) {
    yield (_Style.note, note);
  }
}

// Экранируем HTML и разметку изображений в тексте из БД и Google.
final _punctuation = RegExp(r'[\\`*_\[\]{}()#!|~=]|^[-+]');
String _markdown(Iterable<_Paragraph> paragraphs) {
  final out = StringBuffer();
  for (final (style, source) in paragraphs) {
    final text = _xml(
      source,
    ).replaceAllMapped(_punctuation, (m) => '\\${m[0]}');
    final line = switch (style) {
      _Style.title => '# $text',
      _Style.heading => '## $text',
      _Style.note => '_${text}_',
      _Style.warning => '> **$text**',
      _Style.metric => '- $text',
      _Style.body => text,
    };
    out.writeln(line);
    if (style != _Style.metric) out.writeln();
  }
  return out.toString();
}

final _invalid = RegExp(r'[\x00-\x1f\uD800-\uDFFF\uFFFE\uFFFF]', unicode: true);
String _xml(String value) => const HtmlEscape(
  HtmlEscapeMode.element,
).convert(value.replaceAll(_invalid, ' ').trim());

/// Минимальный пакет WordprocessingML. Все данные только в текстовых узлах,
/// без макросов, полей или внешних связей.
Uint8List _docx(Iterable<_Paragraph> paragraphs) {
  final archive = Archive();
  void add(String name, String content) {
    archive.addFile(
      ArchiveFile.string(
        name,
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>$content',
      ),
    );
  }

  add('[Content_Types].xml', '''
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
</Types>''');
  add('_rels/.rels', '''
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
</Relationships>''');

  final xml = StringBuffer(
    '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>',
  );
  for (final (style, value) in paragraphs) {
    final (size, color, bold) = switch (style) {
      _Style.title => (36, '174776', true),
      _Style.heading => (26, '174776', true),
      _Style.note => (19, '516174', false),
      _Style.warning => (21, '963A00', true),
      _Style.metric => (21, '192738', false),
      _Style.body => (24, '192738', false),
    };
    xml.write('<w:p><w:pPr>');
    if (style == _Style.title || style == _Style.heading) {
      xml.write('<w:keepNext/>');
    }
    xml.write('<w:spacing w:after="120"/></w:pPr><w:r><w:rPr>');
    if (bold) xml.write('<w:b/>');
    xml.write(
      '<w:color w:val="$color"/><w:sz w:val="$size"/></w:rPr>'
      '<w:t xml:space="preserve">${_xml(value)}</w:t></w:r></w:p>',
    );
  }
  xml.write(
    '<w:sectPr><w:pgSz w:w="11906" w:h="16838"/>'
    '<w:pgMar w:top="1134" w:right="1134" w:bottom="1134" w:left="1417" '
    'w:header="567" w:footer="567" w:gutter="0"/></w:sectPr></w:body></w:document>',
  );
  add('word/document.xml', xml.toString());
  return ZipEncoder().encodeBytes(archive);
}
