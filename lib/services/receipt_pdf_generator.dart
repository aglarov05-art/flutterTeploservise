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
    final hasPayment = data.totalPaid >= 0.005;
    final docTitlePrefix = hasPayment ? 'ЧЕК' : 'КВИТАНЦИЯ';
    final cashier = (data.cashierName ?? '').trim();
    final bankLine = _bankFooterLine(data.org);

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
                'ИНН ${data.org['inn']}'
                '${(data.org['kpp'] ?? '').isNotEmpty ? ' / КПП ${data.org['kpp']}' : ''}'
                '${(data.org['bik'] ?? '').isNotEmpty ? ' · БИК ${data.org['bik']}' : ''}',
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(fontSize: fs - 0.8, color: PdfColors.grey700),
              ),
            pw.SizedBox(height: 3),
            pw.Divider(thickness: 0.5),
            pw.Text(
              '$docTitlePrefix ${data.receiptNumber}',
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(fontSize: fs + 1, fontWeight: pw.FontWeight.bold),
            ),
            pw.Text(
              'Дата: ${formatDateRu(data.paymentDate ?? data.periodDate)}',
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(fontSize: fs - 0.5),
            ),
            if (data.isOfflinePending) ...[
              pw.SizedBox(height: 3),
              _offlineStampPdf(fs - 0.5),
            ],
            pw.SizedBox(height: 3),
            pw.Text(
              'Л/С: ${data.accountNumber ?? '—'} · ${data.periodLabel}'
              '${data.area != null && data.area! > 0 ? ' · ${data.area!.toStringAsFixed(1)} м²' : ''}',
              style: pw.TextStyle(fontSize: fs - 0.2, fontWeight: pw.FontWeight.bold),
            ),
            pw.Text('Плательщик: ${data.fio ?? '—'}', style: pw.TextStyle(fontSize: fs - 0.2)),
            if ((data.address ?? '').isNotEmpty)
              pw.Text('Адрес: ${data.address!}', style: pw.TextStyle(fontSize: fs - 0.5)),
            if (cashier.isNotEmpty)
              pw.Text(
                'Кассир: $cashier',
                style: pw.TextStyle(fontSize: fs - 0.5, color: PdfColors.grey700),
              ),
            pw.Divider(thickness: 0.5),
            for (final s in _visibleServices(data)) ...[
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Expanded(
                    child: pw.Text(s.label, style: pw.TextStyle(fontSize: fs - 0.2, fontWeight: pw.FontWeight.bold)),
                  ),
                  pw.Text(
                    formatRub(s.paid >= 0.005 ? s.paid : s.debtEnd),
                    style: pw.TextStyle(fontSize: fs - 0.2, fontWeight: pw.FontWeight.bold),
                  ),
                ],
              ),
              pw.Text(
                'Нач: ${formatMoneyNumber(s.debtStart)} · Начисл: ${formatMoneyNumber(s.charged)}'
                '${s.recalc.abs() >= 0.005 ? ' · Перер: ${formatMoneyNumber(s.recalc, showSign: true)}' : ''}'
                ' · Итого: ${formatMoneyNumber(s.debtEnd)}',
                style: pw.TextStyle(fontSize: fs - 1.0, color: PdfColors.grey700),
              ),
            ],
            pw.Divider(thickness: 0.6),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(
                  hasPayment
                      ? 'ИТОГО ОПЛАЧЕНО:'
                      : (data.totalDebt >= 0.005 ? 'ИТОГО К ОПЛАТЕ:' : 'ЗАДОЛЖЕННОСТИ НЕТ:'),
                  style: pw.TextStyle(fontSize: fs + 0.6, fontWeight: pw.FontWeight.bold),
                ),
                pw.Text(
                  formatRub(
                    hasPayment
                        ? data.totalPaid
                        : (data.totalDebt >= 0.005 ? data.totalDebt : 0.0),
                  ),
                  style: pw.TextStyle(fontSize: fs + 0.6, fontWeight: pw.FontWeight.bold),
                ),
              ],
            ),
            if (data.paidMonthsBreakdown.isNotEmpty) ...[
              pw.SizedBox(height: 3),
              pw.Text('Оплачено за периоды:', style: pw.TextStyle(fontSize: fs - 0.3, fontWeight: pw.FontWeight.bold)),
              for (final m in data.paidMonthsBreakdown)
                pw.Text(
                  '• ${m.periodLabel} — ${formatRub(m.amount)}'
                  '${m.status == 'partial' ? ' (ост. ${formatRub(m.remaining)})' : ''}',
                  style: pw.TextStyle(fontSize: fs - 0.5),
                ),
            ],
            if (data.recalcLines.isNotEmpty) ...[
              pw.SizedBox(height: 2),
              for (final rl in data.recalcLines.take(3))
                pw.Text(
                  '${rl['label']} ${rl['value']}'.trim(),
                  style: pw.TextStyle(fontSize: fs - 0.5),
                ),
            ],
            if (data.advanceBreakdown != null) ...[
              pw.SizedBox(height: 3),
              pw.Container(
                padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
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
            if (data.totalDebt >= 0.005 &&
                (data.debtBreakdown.isNotEmpty || data.debtPeriodLabel.isNotEmpty)) ...[
              pw.SizedBox(height: 3),
              pw.Text('Задолженность за периоды:', style: pw.TextStyle(fontSize: fs - 0.3, fontWeight: pw.FontWeight.bold)),
              if (data.debtBreakdown.isNotEmpty)
                for (final b in data.debtBreakdown.take(6))
                  pw.Text(
                    '• ${b.displayLabel} — ${formatRub(b.amount)}',
                    style: pw.TextStyle(fontSize: fs - 0.5),
                  )
              else
                pw.Text(data.debtPeriodLabel, style: pw.TextStyle(fontSize: fs - 0.5)),
            ],
            if (data.balanceAfterPayment != null &&
                hasPayment &&
                data.advanceBreakdown == null) ...[
              pw.SizedBox(height: 3),
              pw.Text(
                data.balanceAfterPayment!.label,
                style: pw.TextStyle(fontSize: fs - 0.2, fontWeight: pw.FontWeight.bold),
              ),
            ],
            if (data.penaltiesTotal >= 0.005)
              pw.Text(
                'Неустойки/пени (справочно): ${formatRub(data.penaltiesTotal)}',
                style: pw.TextStyle(fontSize: fs - 0.6, color: PdfColors.grey700),
              ),
            if (data.totalDebt >= 0.005) ...[
              pw.SizedBox(height: 5),
              _qrSection(data, qrPt, fs - 0.8),
            ],
            if (bankLine.isNotEmpty) ...[
              pw.SizedBox(height: 4),
              pw.Divider(thickness: 0.3, color: PdfColors.grey400),
              pw.Text(
                bankLine,
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(fontSize: fs - 1.2, color: PdfColors.grey700),
              ),
            ],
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
    if (data.receiptScope == 'operation') {
      final paidOnes = data.services.where((s) => s.paid >= 0.005).toList();
      if (paidOnes.isNotEmpty) return paidOnes;
    }
    final nonZero = data.services
        .where((s) =>
            s.debtStart.abs() >= 0.005 ||
            s.charged.abs() >= 0.005 ||
            s.recalc.abs() >= 0.005 ||
            s.paid.abs() >= 0.005 ||
            s.debtEnd.abs() >= 0.005)
        .toList();
    return nonZero.isNotEmpty ? nonZero : data.services;
  }

  static String _bankFooterLine(Map<String, String> org) {
    final parts = <String>[];
    final bank = (org['bank_name'] ?? '').trim();
    final bik = (org['bik'] ?? '').trim();
    final acc = (org['account_number'] ?? '').trim();
    final corr = (org['corr_account'] ?? '').trim();
    if (bank.isNotEmpty) parts.add('Банк: $bank');
    if (bik.isNotEmpty) parts.add('БИК $bik');
    if (acc.isNotEmpty) parts.add('Р/с $acc');
    if (corr.isNotEmpty) parts.add('К/с $corr');
    return parts.join(' · ');
  }

  static pw.Widget _receiptBlock(
    ReceiptDataModel data, {
    required bool compact,
    required double qrSize,
    bool fullPage = false,
    String? copyBadge,
  }) {
    final fs = fullPage ? 9.2 : (compact ? 6.2 : 7.8);
    final titleFs = fullPage ? 11.8 : (compact ? 7.6 : 9.4);
    final svcs = _visibleServices(data);
    final hasRecalc = svcs.any((s) => s.recalc.abs() >= 0.005) ||
        data.totalRecalc.abs() >= 0.005;
    final tableFs = fullPage
        ? 8.4
        : (compact ? (hasRecalc ? 5.2 : 5.5) : (hasRecalc ? 6.8 : 7.2));
    final cellPadH = compact ? 1.8 : 3.0;
    final cellPadV = compact ? 1.6 : 2.2;
    final hasPayment = data.totalPaid >= 0.005;
    final docTitlePrefix = hasPayment ? 'ЧЕК' : 'КВИТАНЦИЯ';

    final sumStart = svcs.isNotEmpty
        ? svcs.fold<double>(0.0, (a, s) => a + s.debtStart)
        : data.totalDebtStart;
    final sumCharged = svcs.isNotEmpty
        ? svcs.fold<double>(0.0, (a, s) => a + s.charged)
        : data.totalCharged;
    final sumRecalc = svcs.isNotEmpty
        ? svcs.fold<double>(0.0, (a, s) => a + s.recalc)
        : data.totalRecalc;
    final sumPaid = svcs.isNotEmpty
        ? svcs.fold<double>(0.0, (a, s) => a + s.paid)
        : data.totalPaid;
    final sumEnd = data.overpayment >= 0.005 ? -data.overpayment : data.totalDebt;

    String fmtEndCell(double val) {
      return formatMoneyNumber(val);
    }

    final bankLine = _bankFooterLine(data.org);
    final colWidths = hasRecalc
        ? const <int, pw.TableColumnWidth>{
            0: pw.FlexColumnWidth(2.7),
            1: pw.FlexColumnWidth(1.4),
            2: pw.FlexColumnWidth(1.4),
            3: pw.FlexColumnWidth(1.3),
            4: pw.FlexColumnWidth(1.4),
            5: pw.FlexColumnWidth(1.6),
          }
        : const <int, pw.TableColumnWidth>{
            0: pw.FlexColumnWidth(3.0),
            1: pw.FlexColumnWidth(1.5),
            2: pw.FlexColumnWidth(1.5),
            3: pw.FlexColumnWidth(1.5),
            4: pw.FlexColumnWidth(1.75),
          };

    return pw.Container(
      padding: pw.EdgeInsets.all(compact ? 4.5 : 8.5),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: PdfColors.grey500, width: 0.6),
        borderRadius: pw.BorderRadius.circular(3),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          // Шапка организации + номер документа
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
                    '$docTitlePrefix ${data.receiptNumber}',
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
          pw.Divider(height: compact ? 5 : 8, thickness: 0.5),

          // Данные абонента
          pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(
                'Л/С: ${data.accountNumber ?? '—'} · ${data.periodLabel}'
                '${data.area != null && data.area! > 0 ? ' · ${data.area!.toStringAsFixed(1)} м²' : ''}',
                style: pw.TextStyle(fontSize: fs + 0.3, fontWeight: pw.FontWeight.bold),
              ),
              pw.Text('Плательщик: ${data.fio ?? '—'}', style: pw.TextStyle(fontSize: fs)),
              if ((data.address ?? '').isNotEmpty)
                pw.Text('Адрес: ${data.address}', style: pw.TextStyle(fontSize: fs - 0.3)),
              if ((data.cashierName ?? '').isNotEmpty)
                pw.Text('Кассир: ${data.cashierName}', style: pw.TextStyle(fontSize: fs - 0.5, color: PdfColors.grey700)),
            ],
          ),
          pw.SizedBox(height: compact ? 3.5 : 6),

          // Полная таблица услуг с долгом на начало, начислением, перерасчётом, оплатой и остатком
          if (svcs.isNotEmpty) ...[
            pw.Table(
              border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.4),
              columnWidths: colWidths,
              children: [
                pw.TableRow(
                  decoration: const pw.BoxDecoration(color: PdfColors.grey200),
                  children: [
                    _cell('Услуга', tableFs, bold: true, padH: cellPadH, padV: cellPadV),
                    _cell(compact ? 'Нач.' : 'Долг нач.', tableFs, bold: true, align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV),
                    _cell('Начисл.', tableFs, bold: true, align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV),
                    if (hasRecalc)
                      _cell('Перер.', tableFs, bold: true, align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV),
                    _cell('Оплач.', tableFs, bold: true, align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV),
                    _cell('Итого', tableFs, bold: true, align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV),
                  ],
                ),
                for (final s in svcs.take(compact ? 6 : 12))
                  pw.TableRow(
                    children: [
                      _cell(s.label, tableFs, padH: cellPadH, padV: cellPadV),
                      _cell(formatMoneyNumber(s.debtStart), tableFs, align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV),
                      _cell(formatMoneyNumber(s.charged), tableFs, align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV),
                      if (hasRecalc)
                        _cell(
                          s.recalc.abs() >= 0.005 ? formatMoneyNumber(s.recalc, showSign: true) : '0,00',
                          tableFs,
                          align: pw.TextAlign.right,
                          padH: cellPadH,
                          padV: cellPadV,
                        ),
                      _cell(formatMoneyNumber(s.paid), tableFs, align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV),
                      _cell(fmtEndCell(s.debtEnd), tableFs, align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV),
                    ],
                  ),
                pw.TableRow(
                  decoration: const pw.BoxDecoration(color: PdfColors.grey100),
                  children: [
                    _cell('ИТОГО', tableFs, bold: true, padH: cellPadH, padV: cellPadV),
                    _cell(formatMoneyNumber(sumStart), tableFs, bold: true, align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV),
                    _cell(formatMoneyNumber(sumCharged), tableFs, bold: true, align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV),
                    if (hasRecalc)
                      _cell(
                        sumRecalc.abs() >= 0.005 ? formatMoneyNumber(sumRecalc, showSign: true) : '0,00',
                        tableFs,
                        bold: true,
                        align: pw.TextAlign.right,
                        padH: cellPadH,
                        padV: cellPadV,
                      ),
                    _cell(formatMoneyNumber(sumPaid), tableFs, bold: true, align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV),
                    _cell(fmtEndCell(sumEnd), tableFs, bold: true, align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV),
                  ],
                ),
              ],
            ),
            pw.SizedBox(height: compact ? 3.5 : 6),
          ],

          // Нижний блок: слева оплаченные/неоплаченные периоды + перерасчёт + аванс + сальдо, справа QR
          pw.Expanded(
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Expanded(
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(
                        hasPayment
                            ? 'ИТОГО ОПЛАЧЕНО: ${formatRub(data.totalPaid)}'
                            : (data.totalDebt >= 0.005
                                ? 'ИТОГО К ОПЛАТЕ: ${formatRub(data.totalDebt)}'
                                : (data.overpayment >= 0.005
                                    ? 'ПЕРЕПЛАТА (АВАНС): ${formatRub(data.overpayment)}'
                                    : 'ЗАДОЛЖЕННОСТИ НЕТ (0,00 ₽)')),
                        style: pw.TextStyle(fontSize: titleFs - 0.5, fontWeight: pw.FontWeight.bold),
                      ),
                      if (data.paidMonthsBreakdown.isNotEmpty) ...[
                        pw.SizedBox(height: 2.5),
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
                        pw.SizedBox(height: 2.5),
                        for (final l in data.paymentPeriodLines.take(3))
                          pw.Text(
                            '${l['label']} ${l['value']}',
                            style: pw.TextStyle(fontSize: fs - 0.4),
                          ),
                      ],
                      if (data.recalcLines.isNotEmpty) ...[
                        pw.SizedBox(height: 2),
                        for (final rl in data.recalcLines.take(compact ? 2 : 4))
                          pw.Text(
                            '${rl['label']} ${rl['value']}'.trim(),
                            style: pw.TextStyle(fontSize: fs - 0.4),
                          ),
                      ],
                      if (data.advanceBreakdown != null) ...[
                        pw.SizedBox(height: 2.5),
                        pw.Container(
                          padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 2.2),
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
                      if (data.totalDebt >= 0.005 &&
                          (data.debtBreakdown.isNotEmpty || data.debtPeriodLabel.isNotEmpty)) ...[
                        pw.SizedBox(height: 2.5),
                        pw.Text(
                          'Задолженность за периоды:',
                          style: pw.TextStyle(fontSize: fs - 0.2, fontWeight: pw.FontWeight.bold),
                        ),
                        if (data.debtBreakdown.isNotEmpty) ...[
                          for (final b in data.debtBreakdown.take(compact ? 4 : 10))
                            pw.Text(
                              '• ${b.displayLabel} — ${formatRub(b.amount)}'
                              '${b.kind == 'period' && !b.isFullPeriod ? ' (остаток)' : ''}',
                              style: pw.TextStyle(fontSize: fs - 0.4),
                            ),
                          if (data.debtBreakdown.length > (compact ? 4 : 10))
                            pw.Text(
                              '…и ещё ${data.debtBreakdown.length - (compact ? 4 : 10)} пер.',
                              style: pw.TextStyle(fontSize: fs - 0.5, color: PdfColors.grey700),
                            ),
                        ] else
                          pw.Text(
                            data.debtPeriodLabel,
                            style: pw.TextStyle(fontSize: fs - 0.4),
                          ),
                      ],
                      if (data.balanceAfterPayment != null &&
                          hasPayment &&
                          data.advanceBreakdown == null) ...[
                        pw.SizedBox(height: 2.5),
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
                    ],
                  ),
                ),
                pw.SizedBox(width: 5),
                _qrSection(data, qrSize, fs - 0.8),
              ],
            ),
          ),

          // Подвал с полными банковскими реквизитами
          if (bankLine.isNotEmpty) ...[
            pw.SizedBox(height: 2),
            pw.Container(
              padding: const pw.EdgeInsets.only(top: 2.5),
              decoration: const pw.BoxDecoration(
                border: pw.Border(top: pw.BorderSide(color: PdfColors.grey300, width: 0.4)),
              ),
              child: pw.Text(
                bankLine,
                style: pw.TextStyle(fontSize: fs - 1.0, color: PdfColors.grey700),
              ),
            ),
          ],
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
              '${data.totalPaid >= 0.005 ? 'Остаток' : 'К оплате'}: ${formatRub(data.totalDebt)}',
              style: pw.TextStyle(fontSize: fs, fontWeight: pw.FontWeight.bold),
            ),
          ],
        );
      } catch (_) {}
    }
    final note = data.totalDebt < 0.005
        ? (data.totalPaid >= 0.005 ? 'ОПЛАЧЕНО\nДолга нет' : 'ЗАДОЛЖЕННОСТИ\nНЕТ')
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
    double padH = 3,
    double padV = 2,
  }) {
    return pw.Padding(
      padding: pw.EdgeInsets.symmetric(horizontal: padH, vertical: padV),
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
