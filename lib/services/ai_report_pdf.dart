import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../models/ai_report.dart';

String aiReportPdfHeader(AiReportPreview preview, AiReportResult report) =>
    report.isQueryDocument
    ? 'Pulse  /  ${preview.assistant?.format.label ?? 'Отчёт'}  /  Поиск по базе'
    : report.isLocalFallback
    ? 'Pulse  /  ${preview.assistant?.format.label ?? 'Отчёт'}  /  Локальные показатели'
    : 'Pulse  /  ${preview.assistant?.format.label ?? 'ИИ-отчёт'}  /  ${report.style.label}';

String aiReportPdfFooter(AiReportResult report) => report.isQueryDocument
    ? 'Документ составлен по данным организации.'
    : report.isLocalFallback
    ? 'Показаны локальные показатели без анализа ИИ. Сверьте данные.'
    : 'Текст составлен ИИ. Сверьте выводы с показателями.';

/// Export locally. Neither the scope label nor the document leaves the device
/// until the employee selects a destination in the system dialog.
Future<Uint8List> buildAiReportPdf(
  AiReportPreview preview,
  AiReportResult report, {
  String? scope,
}) async {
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
  const gray = PdfColor.fromInt(0xff516174);
  const ink = PdfColor.fromInt(0xff192738);
  const meta = pw.TextStyle(fontSize: 9, color: gray);
  final hasBreakdowns = preview.displayMetrics.any(
    (row) => row.value.length > 36,
  );
  // Строка PDF-таблицы не делится между страницами. Для очень длинных
  // названий или сводок сохраняем пары показателей с переносом текста.
  final useParagraphs = preview.displayMetrics.any(
    (row) => row.key.length > 512 || row.value.length > 512,
  );
  final heading = pw.TextStyle(font: bold, fontSize: 14, color: blue);
  final narrative = pw.Text(
    report
        .displayText(preview)
        .replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F]'), ''),
    overflow: pw.TextOverflow.span,
    style: const pw.TextStyle(fontSize: 11.5, lineSpacing: 4, color: ink),
  );
  doc.addPage(
    pw.MultiPage(
      maxPages: 20 + preview.displayMetrics.length,
      margin: const pw.EdgeInsets.fromLTRB(40, 32, 40, 32),
      pageFormat: PdfPageFormat.a4,
      header: (ctx) => pw.Container(
        margin: const pw.EdgeInsets.only(bottom: 14),
        padding: const pw.EdgeInsets.only(bottom: 6),
        decoration: const pw.BoxDecoration(
          border: pw.Border(bottom: pw.BorderSide(color: blue)),
        ),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(
                  aiReportPdfHeader(preview, report),
                  style: pw.TextStyle(font: bold, color: blue),
                ),
                pw.Text('Данные на ${preview.preparedLabel}', style: meta),
              ],
            ),
            if (ctx.pageNumber > 1) ...[
              pw.SizedBox(height: 4),
              pw.Text(preview.documentTitle, style: meta),
            ],
          ],
        ),
      ),
      footer: (ctx) => pw.Padding(
        padding: const pw.EdgeInsets.only(top: 10),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text(aiReportPdfFooter(report), style: meta),
            pw.Text('${ctx.pageNumber} / ${ctx.pagesCount}', style: meta),
          ],
        ),
      ),
      build: (_) {
        if (report.isQueryDocument) {
          return [
            for (final warning in report.warnings) pw.Paragraph(text: warning),
            narrative,
          ];
        }
        return [
          pw.Text(
            preview.displayTitle,
            style: pw.TextStyle(font: bold, fontSize: 20, color: ink),
          ),
          pw.SizedBox(height: 4),
          pw.Text(
            [preview.period, ?scope].join('\n'),
            style: const pw.TextStyle(fontSize: 11, color: gray),
          ),
          pw.SizedBox(height: 14),
          if (preview.assistant case AssistantTask(
            format: AssistantFormat.answer,
            :final question,
          ))
            pw.Paragraph(
              text: question,
              style: pw.TextStyle(font: bold, fontSize: 11),
            ),
          for (final warning in report.warnings)
            pw.Paragraph(
              text: warning,
              style: pw.TextStyle(
                font: bold,
                fontSize: 10,
                color: PdfColors.deepOrange900,
              ),
            ),
          narrative,
          pw.SizedBox(height: 16),
          pw.NewPage(freeSpace: 100),
          pw.Text('Исходные показатели', style: heading),
          pw.SizedBox(height: 6),
          if (useParagraphs)
            for (final row in preview.displayMetrics) ...[
              pw.NewPage(freeSpace: 32),
              pw.Text(
                '${row.key} — ${row.value}',
                overflow: pw.TextOverflow.span,
                style: const pw.TextStyle(
                  fontSize: 10,
                  lineSpacing: 2,
                  color: ink,
                ),
              ),
              pw.SizedBox(height: 6),
            ]
          else
            pw.TableHelper.fromTextArray(
              headers: const ['Показатель', 'Значение'],
              data: [
                for (final e in preview.displayMetrics) [e.key, e.value],
              ],
              columnWidths: {
                0: pw.FlexColumnWidth(hasBreakdowns ? 5 : 7),
                1: pw.FlexColumnWidth(hasBreakdowns ? 5 : 3),
              },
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
              cellAlignments: {
                0: pw.Alignment.centerLeft,
                1: hasBreakdowns
                    ? pw.Alignment.centerLeft
                    : pw.Alignment.centerRight,
              },
              cellStyle: const pw.TextStyle(fontSize: 9, color: ink),
              cellPadding: const pw.EdgeInsets.symmetric(
                horizontal: 8,
                vertical: 3,
              ),
            ),
          pw.SizedBox(height: 8),
          for (final note in preview.displayNotes)
            pw.Padding(
              padding: const pw.EdgeInsets.only(top: 4),
              child: pw.Text(note, style: meta),
            ),
        ];
      },
    ),
  );
  return doc.save();
}
