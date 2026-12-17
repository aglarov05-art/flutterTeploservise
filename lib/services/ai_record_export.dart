import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../models/ai_report.dart';
import '../utils/web_download.dart';

/// Explicit, local-only export. No report text, browser, sharing sheet or
/// shared temporary directory is involved.
class AiRecordExport {
  AiRecordExport(this.preview, List<Map<String, String>> records)
    : rows = List.unmodifiable(records) {
    if (rows.isEmpty || rows.length != preview.localTotal) {
      throw const FormatException('Загрузите список полностью.');
    }
  }

  final AiReportPreview preview;
  final List<Map<String, String>> rows;

  String _row(int index) =>
      '${index + 1}. ${rows[index].entries.map((field) => '${field.key} · ${field.value}').join('\n')}';

  String clipboard() => [
    preview.displayTitle,
    preview.period,
    for (var i = 0; i < rows.length; i++) _row(i),
  ].join('\n\n');

  // Quoting alone does not stop spreadsheets from evaluating formulas.
  static final _unsafe = RegExp(r'^[\s\x00-\x1f]*[=+@\-]|^[\t\r\n]|^0\d+$');
  static String _cell(String text) {
    final value = _unsafe.hasMatch(text) ? "'$text" : text;
    return '"${value.replaceAll('"', '""')}"';
  }

  Uint8List csv() {
    // Optional columns (e.g. phone or deadline) can first appear on later pages.
    final columns = {for (final row in rows) ...row.keys};
    final buffer = StringBuffer('\uFEFF');
    void line(Iterable<String> values) =>
        buffer.write('${values.map(_cell).join(';')}\r\n');
    line(columns);
    for (final row in rows) {
      line(columns.map((key) => row[key] ?? ''));
    }
    return utf8.encode(buffer.toString());
  }

  Future<Uint8List> pdf() async {
    final regular = pw.Font.ttf(
      await rootBundle.load('assets/fonts/Roboto-Regular.ttf'),
    );
    final bold = pw.Font.ttf(
      await rootBundle.load('assets/fonts/Roboto-Bold.ttf'),
    );
    final doc = pw.Document(
      title: preview.displayTitle,
      theme: pw.ThemeData.withFont(base: regular, bold: bold),
    );
    const blue = PdfColor.fromInt(0xff174776);
    const small = pw.TextStyle(fontSize: 9, color: blue);
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(36),
        maxPages: 20 + rows.length * 2,
        header: (_) => pw.Padding(
          padding: const pw.EdgeInsets.only(bottom: 12),
          child: pw.Text(
            'Pulse  /  ${preview.displayTitle}  /  ${preview.period}',
            style: pw.TextStyle(font: bold, color: blue, fontSize: 12),
          ),
        ),
        footer: (ctx) => pw.Padding(
          padding: const pw.EdgeInsets.only(top: 10),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                'Данные на ${preview.preparedLabel} · Записей ${rows.length}',
                style: small,
              ),
              pw.Text('${ctx.pageNumber} / ${ctx.pagesCount}', style: small),
            ],
          ),
        ),
        build: (_) => [
          for (var i = 0; i < rows.length; i++) ...[
            pw.NewPage(freeSpace: 48),
            pw.Text(
              _row(i),
              style: const pw.TextStyle(fontSize: 10, lineSpacing: 2),
              overflow: pw.TextOverflow.span,
            ),
            pw.Divider(color: PdfColors.grey300, height: 16),
          ],
        ],
      ),
    );
    return doc.save();
  }
}

enum AiRecordFile {
  pdf('PDF', 'application/pdf'),
  csv('CSV', 'text/csv;charset=utf-8');

  const AiRecordFile(this.label, this.mimeType);
  final String label;
  final String mimeType;

  Future<bool> save(Uint8List bytes) async {
    final fileName = 'Pulse_${DateTime.now().millisecondsSinceEpoch}.$name';
    if (kIsWeb) {
      await triggerWebDownload(bytes, fileName, mimeType: mimeType);
      return true;
    }
    final path = await FilePicker.saveFile(
      dialogTitle: 'Сохранить список записей',
      fileName: fileName,
      type: FileType.custom,
      allowedExtensions: [name],
      bytes: bytes,
    );
    return path != null;
  }
}
