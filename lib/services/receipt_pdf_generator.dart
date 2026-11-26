import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../models/cashier_detail_models.dart';
import '../utils/money_format.dart';
import '../utils/pdf_qr.dart';
import 'print_service.dart';

/// Единый генератор PDF для чеков об оплате (все 7 шаблонов + выбор сектора +
/// пунктирные линии отреза + блок оплаченных месяцев и переплаты/аванса + векторный CP1251 QR).
class ReceiptPdfGenerator {
  ReceiptPdfGenerator._();

  static Future<pw.Font>? _cachedFontFuture;

  static Future<pw.Font> _loadFont() async {
    _cachedFontFuture ??= _loadFontInternal();
    return _cachedFontFuture!;
  }

  static Future<pw.Font> _loadFontInternal() async {
    try {
      final data = await rootBundle.load('assets/fonts/Roboto-Regular.ttf');
      return pw.Font.ttf(data);
    } catch (_) {
      return pw.Font.helvetica();
    }
  }

  /// Возвращает [PdfPageFormat] для выбранного шаблона чека.
  static PdfPageFormat pageFormatFor(ReceiptPrintLayout layout) {
    return switch (layout) {
      ReceiptPrintLayout.thermal80 => const PdfPageFormat(
          80 * PdfPageFormat.mm,
          double.infinity,
          marginAll: 4 * PdfPageFormat.mm,
        ),
      ReceiptPrintLayout.thermal58 => const PdfPageFormat(
          58 * PdfPageFormat.mm,
          double.infinity,
          marginAll: 3 * PdfPageFormat.mm,
        ),
      _ => PdfPageFormat.a4,
    };
  }

  /// Генерирует PDF-байты чека в выбранном макете и секторе.
  static Future<Uint8List> generate({
    required ReceiptDataModel data,
    required ReceiptPrintLayout layout,
    int sector = 1,
    bool cutLines = true,
    pw.Font? overrideFont,
  }) async {
    final font = overrideFont ?? await _loadFont();
    final baseTheme = pw.ThemeData.withFont(base: font, bold: font);
    final doc = pw.Document(
      theme: baseTheme,
      title: 'Чек ${data.receiptNumber}',
      author: data.org['name'] ?? 'ТеплоСервис',
    );

    final clampedSector = sector.clamp(1, layout.maxSectors);

    switch (layout) {
      case ReceiptPrintLayout.a4Quarter:
        _addA4QuarterPage(doc, data, clampedSector, cutLines);
      case ReceiptPrintLayout.a4Half:
        _addA4HalfPage(doc, data, clampedSector, cutLines);
      case ReceiptPrintLayout.a4TwoCopiesHalf:
        _addA4TwoCopiesHalfPage(doc, data, clampedSector, cutLines);
      case ReceiptPrintLayout.a4TwoCopiesFull:
        _addA4TwoCopiesFullPage(doc, data, cutLines);
      case ReceiptPrintLayout.a4Full:
        _addA4FullPage(doc, data);
      case ReceiptPrintLayout.thermal80:
        _addThermalPage(doc, data, widthMm: 80, qrMm: 38);
      case ReceiptPrintLayout.thermal58:
        _addThermalPage(doc, data, widthMm: 58, qrMm: 34);
    }

    return doc.save();
  }

  static void _addA4QuarterPage(
    pw.Document doc,
    ReceiptDataModel data,
    int sector,
    bool cutLines,
  ) {
    // A4 Portrait = 210×297 мм. Квадранты: 1=ВЛ, 2=ВП, 3=НЛ, 4=НП.
    const margin = 6 * PdfPageFormat.mm;
    final halfW = (PdfPageFormat.a4.width - margin * 2) / 2;
    final halfH = (PdfPageFormat.a4.height - margin * 2) / 2;
    final col = (sector == 2 || sector == 4) ? 1 : 0;
    final row = (sector == 3 || sector == 4) ? 1 : 0;

    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(margin),
        build: (ctx) {
          return pw.Stack(
            children: [
              if (cutLines) ...[
                // Вертикальный и горизонтальный пунктиры по центру листа
                pw.Positioned(
                  left: halfW,
                  top: 0,
                  bottom: 0,
                  child: _dashedVertical(halfH * 2),
                ),
                pw.Positioned(
                  left: 0,
                  right: 0,
                  top: halfH,
                  child: _dashedHorizontal(halfW * 2),
                ),
              ],
              pw.Positioned(
                left: col * halfW + 4,
                top: row * halfH + 4,
                child: pw.SizedBox(
                  width: halfW - 8,
                  height: halfH - 8,
                  child: _receiptBlock(data, compact: true, qrSize: 64),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  static void _addA4HalfPage(
    pw.Document doc,
    ReceiptDataModel data,
    int sector,
    bool cutLines,
  ) {
    const margin = 8 * PdfPageFormat.mm;
    final contentW = PdfPageFormat.a4.width - margin * 2;
    final halfH = (PdfPageFormat.a4.height - margin * 2) / 2;
    final row = sector == 2 ? 1 : 0;

    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(margin),
        build: (ctx) => pw.Stack(
          children: [
            if (cutLines)
              pw.Positioned(
                left: 0,
                right: 0,
                top: halfH,
                child: _dashedHorizontal(contentW),
              ),
            pw.Positioned(
              left: 0,
              top: row * halfH + 4,
              child: pw.SizedBox(
                width: contentW,
                height: halfH - 8,
                child: _receiptBlock(data, compact: false, qrSize: 84),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static void _addA4TwoCopiesHalfPage(
    pw.Document doc,
    ReceiptDataModel data,
    int sector,
    bool cutLines,
  ) {
    const margin = 6 * PdfPageFormat.mm;
    final halfW = (PdfPageFormat.a4.width - margin * 2) / 2;
    final halfH = (PdfPageFormat.a4.height - margin * 2) / 2;
    final row = sector == 2 ? 1 : 0;

    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(margin),
        build: (ctx) => pw.Stack(
          children: [
            if (cutLines) ...[
              pw.Positioned(
                left: halfW,
                top: row * halfH,
                child: _dashedVertical(halfH),
              ),
              pw.Positioned(
                left: 0,
                right: 0,
                top: halfH,
                child: _dashedHorizontal(halfW * 2),
              ),
            ],
            pw.Positioned(
              left: 4,
              top: row * halfH + 4,
              child: pw.SizedBox(
                width: halfW - 8,
                height: halfH - 8,
                child: _receiptBlock(
                  data,
                  compact: true,
                  qrSize: 60,
                  copyBadge: 'ЭКЗЕМПЛЯР АБОНЕНТА',
                ),
              ),
            ),
            pw.Positioned(
              left: halfW + 4,
              top: row * halfH + 4,
              child: pw.SizedBox(
                width: halfW - 8,
                height: halfH - 8,
                child: _receiptBlock(
                  data,
                  compact: true,
                  qrSize: 60,
                  copyBadge: 'ЭКЗЕМПЛЯР КАССИРА',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static void _addA4TwoCopiesFullPage(
    pw.Document doc,
    ReceiptDataModel data,
    bool cutLines,
  ) {
    const margin = 8 * PdfPageFormat.mm;
    final contentW = PdfPageFormat.a4.width - margin * 2;
    final halfH = (PdfPageFormat.a4.height - margin * 2) / 2;

    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(margin),
        build: (ctx) => pw.Stack(
          children: [
            if (cutLines)
              pw.Positioned(
                left: 0,
                right: 0,
                top: halfH,
                child: _dashedHorizontal(contentW),
              ),
            pw.Positioned(
              left: 0,
              top: 2,
              child: pw.SizedBox(
                width: contentW,
                height: halfH - 8,
                child: _receiptBlock(
                  data,
                  compact: false,
                  qrSize: 80,
                  copyBadge: 'ЭКЗЕМПЛЯР АБОНЕНТА',
                ),
              ),
            ),
            pw.Positioned(
              left: 0,
              top: halfH + 6,
              child: pw.SizedBox(
                width: contentW,
                height: halfH - 8,
                child: _receiptBlock(
                  data,
                  compact: false,
                  qrSize: 80,
                  copyBadge: 'ЭКЗЕМПЛЯР КАССИРА',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static void _addA4FullPage(pw.Document doc, ReceiptDataModel data) {
    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(14 * PdfPageFormat.mm),
        build: (ctx) => _receiptBlock(data, compact: false, qrSize: 112, fullPage: true),
      ),
    );
  }

  static void _addThermalPage(
    pw.Document doc,
    ReceiptDataModel data, {
    required double widthMm,
    required double qrMm,
  }) {
    final narrow = widthMm <= 60;
    final fs = narrow ? 7.0 : 8.0;
    final qrPt = qrMm * PdfPageFormat.mm;

    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat(
          widthMm * PdfPageFormat.mm,
          double.infinity,
          marginAll: (narrow ? 3 : 4) * PdfPageFormat.mm,
        ),
        build: (ctx) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            pw.Text(
              data.org['name']?.isNotEmpty == true ? data.org['name']! : 'Управляющая организация',
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(fontSize: fs + 1.2, fontWeight: pw.FontWeight.bold),
            ),
            if ((data.org['inn'] ?? '').isNotEmpty)
              pw.Text(
                'ИНН ${data.org['inn']}  БИК ${data.org['bik'] ?? ''}',
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(fontSize: fs - 0.8),
              ),
            pw.SizedBox(height: 3),
            pw.Divider(thickness: 0.5),
            pw.Text(
              'ЧЕК ${data.receiptNumber}',
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(fontSize: fs + 1, fontWeight: pw.FontWeight.bold),
            ),
            pw.Text(
              'Дата: ${formatDateRu(data.paymentDate ?? data.periodDate)}'
              '${data.cashierName != null ? ' · ${data.cashierName}' : ''}',
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(fontSize: fs - 0.5),
            ),
            if (data.isOfflinePending) ...[
              pw.SizedBox(height: 3),
              _offlineStampPdf(fs - 0.5),
            ],
            pw.SizedBox(height: 3),
            pw.Text('Л/С: ${data.accountNumber ?? '—'}', style: pw.TextStyle(fontSize: fs, fontWeight: pw.FontWeight.bold)),
            pw.Text(data.fio ?? '—', style: pw.TextStyle(fontSize: fs)),
            if ((data.address ?? '').isNotEmpty)
              pw.Text(data.address!, style: pw.TextStyle(fontSize: fs - 0.5)),
            pw.Text('Период: ${data.periodLabel}', style: pw.TextStyle(fontSize: fs - 0.5)),
            pw.Divider(thickness: 0.5),
            for (final s in _visibleServices(data))
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Expanded(
                    child: pw.Text(s.label, style: pw.TextStyle(fontSize: fs - 0.3)),
                  ),
                  pw.Text(
                    formatRub(s.paid > 0.004 ? s.paid : s.debtEnd),
                    style: pw.TextStyle(fontSize: fs - 0.3, fontWeight: pw.FontWeight.bold),
                  ),
                ],
              ),
            pw.Divider(thickness: 0.6),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text('ОПЛАЧЕНО:', style: pw.TextStyle(fontSize: fs + 1, fontWeight: pw.FontWeight.bold)),
                pw.Text(formatRub(data.totalPaid), style: pw.TextStyle(fontSize: fs + 1, fontWeight: pw.FontWeight.bold)),
              ],
            ),
            if (data.paidMonthsBreakdown.isNotEmpty) ...[
              pw.SizedBox(height: 3),
              pw.Text('Оплачено за:', style: pw.TextStyle(fontSize: fs - 0.3, fontWeight: pw.FontWeight.bold)),
              for (final m in data.paidMonthsBreakdown)
                pw.Text(
                  '• ${m.periodLabel}: ${formatRub(m.amount)}'
                  '${m.status == 'partial' ? ' (ост. ${formatRub(m.remaining)})' : ''}',
                  style: pw.TextStyle(fontSize: fs - 0.5),
                ),
            ],
            if (data.advanceBreakdown != null) ...[
              pw.SizedBox(height: 3),
              pw.Container(
                padding: const pw.EdgeInsets.all(3),
                decoration: pw.BoxDecoration(
                  border: pw.Border.all(color: PdfColors.grey600, width: 0.5),
                ),
                child: pw.Text(
                  data.advanceBreakdown!.text,
                  style: pw.TextStyle(fontSize: fs - 0.4, fontWeight: pw.FontWeight.bold),
                ),
              ),
            ],
            if (data.balanceAfterPayment != null) ...[
              pw.SizedBox(height: 3),
              pw.Text(
                data.balanceAfterPayment!.label,
                style: pw.TextStyle(fontSize: fs - 0.2, fontWeight: pw.FontWeight.bold),
              ),
            ],
            if (data.penaltiesTotal >= 0.005)
              pw.Text(
                'Пени (справочно): ${formatRub(data.penaltiesTotal)}',
                style: pw.TextStyle(fontSize: fs - 0.6),
              ),
            pw.SizedBox(height: 5),
            _qrSection(data, qrPt, fs - 0.8),
            pw.SizedBox(height: 4),
            pw.Text(
              'Спасибо за своевременную оплату!',
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(fontSize: fs - 0.8, color: PdfColors.grey700),
            ),
          ],
        ),
      ),
    );
  }

  static List<ReceiptServiceLine> _visibleServices(ReceiptDataModel data) {
    final paidOnes = data.services.where((s) => s.paid >= 0.005).toList();
    if (paidOnes.isNotEmpty) return paidOnes;
    return data.services;
  }

  static pw.Widget _receiptBlock(
    ReceiptDataModel data, {
    required bool compact,
    required double qrSize,
    bool fullPage = false,
    String? copyBadge,
  }) {
    final fs = fullPage ? 9.5 : (compact ? 6.6 : 8.0);
    final titleFs = fullPage ? 12.0 : (compact ? 8.0 : 9.8);
    final svcs = _visibleServices(data);

    return pw.Container(
      padding: pw.EdgeInsets.all(compact ? 5 : 9),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: PdfColors.grey500, width: 0.6),
        borderRadius: pw.BorderRadius.circular(3),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          // Шапка организации + номер чека
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      data.org['name']?.isNotEmpty == true
                          ? data.org['name']!
                          : 'Управляющая организация',
                      style: pw.TextStyle(fontSize: titleFs, fontWeight: pw.FontWeight.bold),
                    ),
                    if ((data.org['inn'] ?? '').isNotEmpty)
                      pw.Text(
                        'ИНН ${data.org['inn']}'
                        '${(data.org['kpp'] ?? '').isNotEmpty ? ' / КПП ${data.org['kpp']}' : ''}'
                        '${(data.org['phone'] ?? '').isNotEmpty ? ' · Тел: ${data.org['phone']}' : ''}',
                        style: pw.TextStyle(fontSize: fs - 0.8, color: PdfColors.grey700),
                      ),
                  ],
                ),
              ),
              pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.end,
                children: [
                  pw.Text(
                    'ЧЕК ${data.receiptNumber}',
                    style: pw.TextStyle(fontSize: titleFs - 0.4, fontWeight: pw.FontWeight.bold),
                  ),
                  pw.Text(
                    formatDateRu(data.paymentDate ?? data.periodDate),
                    style: pw.TextStyle(fontSize: fs - 0.5),
                  ),
                  if (copyBadge != null)
                    pw.Text(
                      copyBadge,
                      style: pw.TextStyle(fontSize: fs - 1.0, fontWeight: pw.FontWeight.bold, color: PdfColors.grey700),
                    ),
                ],
              ),
            ],
          ),
          if (data.isOfflinePending) ...[
            pw.SizedBox(height: 3),
            _offlineStampPdf(fs - 0.4),
          ],
          pw.Divider(height: compact ? 6 : 9, thickness: 0.5),

          // Данные абонента
          pw.Row(
            children: [
              pw.Expanded(
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      'Л/С: ${data.accountNumber ?? '—'} · ${data.periodLabel}',
                      style: pw.TextStyle(fontSize: fs + 0.4, fontWeight: pw.FontWeight.bold),
                    ),
                    pw.Text('Плательщик: ${data.fio ?? '—'}', style: pw.TextStyle(fontSize: fs)),
                    if ((data.address ?? '').isNotEmpty)
                      pw.Text('Адрес: ${data.address}', style: pw.TextStyle(fontSize: fs - 0.3)),
                    if ((data.cashierName ?? '').isNotEmpty)
                      pw.Text('Кассир: ${data.cashierName}', style: pw.TextStyle(fontSize: fs - 0.5, color: PdfColors.grey700)),
                  ],
                ),
              ),
            ],
          ),
          pw.SizedBox(height: compact ? 4 : 7),

          // Таблица услуг
          if (svcs.isNotEmpty) ...[
            pw.Table(
              border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.4),
              columnWidths: const {
                0: pw.FlexColumnWidth(4),
                1: pw.FlexColumnWidth(2),
                2: pw.FlexColumnWidth(2),
              },
              children: [
                pw.TableRow(
                  decoration: const pw.BoxDecoration(color: PdfColors.grey200),
                  children: [
                    _cell('Услуга', fs - 0.3, bold: true),
                    _cell('Оплачено', fs - 0.3, bold: true, align: pw.TextAlign.right),
                    _cell('Остаток', fs - 0.3, bold: true, align: pw.TextAlign.right),
                  ],
                ),
                for (final s in svcs.take(compact ? 6 : 12))
                  pw.TableRow(
                    children: [
                      _cell(s.label, fs - 0.3),
                      _cell(formatMoneyNumber(s.paid), fs - 0.3, align: pw.TextAlign.right),
                      _cell(
                        s.debtEnd <= -0.005
                            ? 'Аванс ${formatMoneyNumber(s.debtEnd.abs())}'
                            : formatMoneyNumber(s.debtEnd),
                        fs - 0.3,
                        align: pw.TextAlign.right,
                      ),
                    ],
                  ),
              ],
            ),
            pw.SizedBox(height: compact ? 4 : 7),
          ],

          // Нижний блок: слева оплаченные месяцы + аванс + сальдо, справа QR
          pw.Expanded(
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Expanded(
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(
                        'ИТОГО ОПЛАЧЕНО: ${formatRub(data.totalPaid)}',
                        style: pw.TextStyle(fontSize: titleFs - 0.4, fontWeight: pw.FontWeight.bold),
                      ),
                      if (data.paidMonthsBreakdown.isNotEmpty) ...[
                        pw.SizedBox(height: 3),
                        pw.Text(
                          'Оплачено за периоды:',
                          style: pw.TextStyle(fontSize: fs - 0.2, fontWeight: pw.FontWeight.bold),
                        ),
                        for (final m in data.paidMonthsBreakdown.take(compact ? 4 : 10))
                          pw.Text(
                            '• ${m.periodLabel} — ${formatRub(m.amount)}'
                            '${m.status == 'partial' ? ' (ост. ${formatRub(m.remaining)})' : ''}',
                            style: pw.TextStyle(fontSize: fs - 0.4),
                          ),
                      ] else if (data.paymentPeriodLines.isNotEmpty) ...[
                        pw.SizedBox(height: 3),
                        for (final l in data.paymentPeriodLines.take(3))
                          pw.Text(
                            '${l['label']} ${l['value']}',
                            style: pw.TextStyle(fontSize: fs - 0.4),
                          ),
                      ],
                      if (data.advanceBreakdown != null) ...[
                        pw.SizedBox(height: 3),
                        pw.Container(
                          padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 2.5),
                          decoration: pw.BoxDecoration(
                            color: PdfColors.grey100,
                            border: pw.Border.all(color: PdfColors.grey600, width: 0.5),
                          ),
                          child: pw.Text(
                            data.advanceBreakdown!.text,
                            style: pw.TextStyle(fontSize: fs - 0.3, fontWeight: pw.FontWeight.bold),
                          ),
                        ),
                      ],
                      if (data.balanceAfterPayment != null) ...[
                        pw.SizedBox(height: 3),
                        pw.Text(
                          data.balanceAfterPayment!.label,
                          style: pw.TextStyle(fontSize: fs - 0.1, fontWeight: pw.FontWeight.bold),
                        ),
                      ],
                      if (data.penaltiesTotal >= 0.005)
                        pw.Padding(
                          padding: const pw.EdgeInsets.only(top: 2),
                          child: pw.Text(
                            'Неустойки/пени (справочно): ${formatRub(data.penaltiesTotal)}',
                            style: pw.TextStyle(fontSize: fs - 0.6, color: PdfColors.grey700),
                          ),
                        ),
                      pw.Spacer(),
                      if ((data.org['account_number'] ?? '').isNotEmpty)
                        pw.Text(
                          'Р/с ${data.org['account_number']} · БИК ${data.org['bik'] ?? ''}',
                          style: pw.TextStyle(fontSize: fs - 1.0, color: PdfColors.grey700),
                        ),
                    ],
                  ),
                ),
                pw.SizedBox(width: 6),
                _qrSection(data, qrSize, fs - 0.8),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static pw.Widget _qrSection(ReceiptDataModel data, double size, double fs) {
    if (data.totalDebt >= 0.005 &&
        data.qrBytesBase64 != null &&
        data.qrBytesBase64!.isNotEmpty) {
      try {
        final bytes = base64Decode(data.qrBytesBase64!);
        return pw.Column(
          mainAxisSize: pw.MainAxisSize.min,
          children: [
            pdfQrCode(bytes, size: size),
            pw.SizedBox(height: 2),
            pw.Text(
              'Остаток: ${formatRub(data.totalDebt)}',
              style: pw.TextStyle(fontSize: fs, fontWeight: pw.FontWeight.bold),
            ),
          ],
        );
      } catch (_) {}
    }
    final note = data.totalDebt < 0.005
        ? (data.overpayment >= 0.005 ? 'ПЕРЕПЛАТА\n${formatRub(data.overpayment)}' : 'ЗАДОЛЖЕННОСТИ\nНЕТ')
        : (data.qrError ?? 'QR недоступен');
    return pw.Container(
      width: size,
      padding: const pw.EdgeInsets.all(4),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: PdfColors.grey400, width: 0.4),
      ),
      child: pw.Text(
        note,
        textAlign: pw.TextAlign.center,
        style: pw.TextStyle(fontSize: fs, color: PdfColors.grey700),
      ),
    );
  }

  static pw.Widget _offlineStampPdf(double fs) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: PdfColors.orange800, width: 0.8),
      ),
      child: pw.Text(
        'ПРИНЯТО ОФЛАЙН (ОЖИДАЕТ СИНХРОНИЗАЦИИ)',
        textAlign: pw.TextAlign.center,
        style: pw.TextStyle(
          fontSize: fs,
          fontWeight: pw.FontWeight.bold,
          color: PdfColors.orange900,
        ),
      ),
    );
  }

  static pw.Widget _cell(
    String text,
    double fs, {
    bool bold = false,
    pw.TextAlign align = pw.TextAlign.left,
  }) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 2),
      child: pw.Text(
        text,
        textAlign: align,
        style: pw.TextStyle(
          fontSize: fs,
          fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
        ),
      ),
    );
  }

  static pw.Widget _dashedHorizontal(double width) {
    final dashes = (width / 7).floor().clamp(8, 120);
    return pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: List.generate(
        dashes,
        (_) => pw.Container(width: 3.5, height: 0.6, color: PdfColors.grey500),
      ),
    );
  }

  static pw.Widget _dashedVertical(double height) {
    final dashes = (height / 7).floor().clamp(8, 160);
    return pw.Column(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: List.generate(
        dashes,
        (_) => pw.Container(width: 0.6, height: 3.5, color: PdfColors.grey500),
      ),
    );
  }
}
