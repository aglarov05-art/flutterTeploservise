import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../models/ai_report.dart';

enum QueryFile {
  xlsx(
    'XLSX',
    'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  ),
  csv('CSV', 'text/csv;charset=utf-8'),
  pdf('PDF', 'application/pdf');

  const QueryFile(this.label, this.mimeType);
  final String label;
  final String mimeType;
}

String queryClipboard(AiReportPreview preview) {
  final query = preview.queryResult!;
  if (query.rows.length == 1 && query.columns.length == 1) {
    return preview.localAnswer;
  }
  return [
    preview.displayTitle,
    preview.period,
    query.columns.map((col) => col.label).join(' · '),
    for (final (i, row) in query.displayRows.indexed)
      '${i + 1}. ${row.join(' · ').replaceAll(RegExp(r'[\r\n\t]'), ' ')}',
  ].join('\n');
}

/// Only the visible snapshot is exported locally. XLSX and CSV are
/// recalculated on the server under the active user's permissions.
Future<Uint8List> buildQueryPdf(
  AiReportPreview preview,
  Uint8List? chart,
) async {
  final query = preview.queryResult!;
  final regular = pw.Font.ttf(
    await rootBundle.load('assets/fonts/Roboto-Regular.ttf'),
  );
  final bold = pw.Font.ttf(
    await rootBundle.load('assets/fonts/Roboto-Bold.ttf'),
  );
  final doc = pw.Document(
    title: preview.documentTitle,
    theme: pw.ThemeData.withFont(base: regular, bold: bold),
  );
  const blue = PdfColor.fromInt(0xff174776);
  const small = pw.TextStyle(fontSize: 9, color: blue);
  doc.addPage(
    pw.MultiPage(
      pageFormat: query.columns.length > 4
          ? PdfPageFormat.a4.landscape
          : PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(36),
      maxPages: 20 + query.displayRows.length,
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
            pw.Text('Данные на ${preview.preparedLabel}', style: small),
            pw.Text('${ctx.pageNumber} / ${ctx.pagesCount}', style: small),
          ],
        ),
      ),
      build: (_) => [
        pw.Text(
          preview.localAnswer.split('\n').first,
          style: pw.TextStyle(font: bold, fontSize: 12),
        ),
        pw.SizedBox(height: 10),
        if (chart != null) ...[
          pw.Center(
            child: pw.Image(
              pw.MemoryImage(chart),
              height: 245,
              fit: pw.BoxFit.contain,
            ),
          ),
          pw.SizedBox(height: 12),
        ],
        if (query.totalRows > query.rows.length)
          pw.Text(
            'Показано ${query.rows.length} из ${query.totalRows}',
            style: small,
          ),
        pw.TableHelper.fromTextArray(
          headers: [for (final col in query.columns) col.label],
          data: query.displayRows,
          border: null,
          headerStyle: pw.TextStyle(
            font: bold,
            color: PdfColors.white,
            fontSize: 9,
          ),
          headerDecoration: const pw.BoxDecoration(color: blue),
          oddRowDecoration: const pw.BoxDecoration(
            color: PdfColor.fromInt(0xfff0f5fa),
          ),
          columnWidths: {
            for (final (i, col) in query.columns.indexed)
              i: pw.FlexColumnWidth(col.measure ? 1 : 1.4),
          },
          cellAlignments: {
            for (final (i, col) in query.columns.indexed)
              i: col.measure
                  ? pw.Alignment.centerRight
                  : pw.Alignment.centerLeft,
          },
          cellStyle: const pw.TextStyle(fontSize: 9),
          cellPadding: const pw.EdgeInsets.symmetric(
            horizontal: 6,
            vertical: 4,
          ),
        ),
        pw.SizedBox(height: 12),
        pw.Text(query.coverageLabel, style: small),
        for (final line in query.explanation) pw.Text(line, style: small),
      ],
    ),
  );
  return doc.save();
}
