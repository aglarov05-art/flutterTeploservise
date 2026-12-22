import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../models/cashier_detail_models.dart';
import '../utils/meter_number.dart';
import '../utils/money_format.dart';
import '../utils/pdf_qr.dart';
import 'print_service.dart';

/// Единый генератор PDF для чеков об оплате (все 7 шаблонов + выбор сектора +
/// пунктирные линии отреза + настоящий жирный шрифт Roboto-Bold + блок
/// «Период оплаты» по месяцам с пометкой «авансом» и остатком переплаты +
/// векторный CP1251 QR по ГОСТ Р 56042-2014).
class ReceiptPdfGenerator {
  ReceiptPdfGenerator._();

  static const PdfColor _ink = PdfColor.fromInt(0xFF14171F);
  static const PdfColor _muted = PdfColor.fromInt(0xFF4B5563);
  static const PdfColor _border = PdfColor.fromInt(0xFFCBD2DC);
  static const PdfColor _tableBorder = PdfColor.fromInt(0xFF64748B);
  static const PdfColor _hairline = PdfColor.fromInt(0xFFE5E7EB);
  static const PdfColor _tintSoft = PdfColor.fromInt(0xFFF5F7FA);
  static const PdfColor _tintHeader = PdfColor.fromInt(0xFFEDF1F7);
  static const PdfColor _tintPeriod = PdfColor.fromInt(0xFFEEF4FB);
  static const PdfColor _accentBlue = PdfColor.fromInt(0xFF1D4ED8);
  static const PdfColor _tintMint = PdfColor.fromInt(0xFFEDF8F3);
  static const PdfColor _accentGreen = PdfColor.fromInt(0xFF1E6F4E);
  static const PdfColor _tintDebt = PdfColor.fromInt(0xFFFEF2F2);
  static const PdfColor _accentRed = PdfColor.fromInt(0xFFB91C1C);

  static Future<pw.Font>? _cachedRegularFuture;
  static Future<pw.Font>? _cachedBoldFuture;

  static Future<pw.Font> _loadRegularFont() async {
    _cachedRegularFuture ??= _loadFontAsset('assets/fonts/Roboto-Regular.ttf');
    return _cachedRegularFuture!;
  }

  static Future<pw.Font> _loadBoldFont(pw.Font fallback) async {
    _cachedBoldFuture ??= _loadFontAsset(
      'assets/fonts/Roboto-Bold.ttf',
      fallback: fallback,
    );
    return _cachedBoldFuture!;
  }

  static Future<pw.Font> _loadFontAsset(String path, {pw.Font? fallback}) async {
    try {
      final data = await rootBundle.load(path);
      return pw.Font.ttf(data);
    } catch (_) {
      return fallback ?? pw.Font.helvetica();
    }
  }

  /// Возвращает [PdfPageFormat] для выбранного шаблона чека.
  static PdfPageFormat pageFormatFor(ReceiptPrintLayout layout) {
    return switch (layout) {
      ReceiptPrintLayout.thermal80 => const PdfPageFormat(
          80 * PdfPageFormat.mm,
          double.infinity,
          marginAll: 3.5 * PdfPageFormat.mm,
        ),
      ReceiptPrintLayout.thermal58 => const PdfPageFormat(
          58 * PdfPageFormat.mm,
          double.infinity,
          marginAll: 2.5 * PdfPageFormat.mm,
        ),
      _ => PdfPageFormat.a4,
    };
  }

  /// Квитанция за весь месяц с данными карточки и локальными расчётами.
  /// Пометку «Принято офлайн» ставим только при наличии ожидающей оплаты.
  static Future<Uint8List> generateLocalInvoice(
    CashierDocumentDetails details, {
    Map<String, dynamic>? orgRequisites,
    required bool hasPendingPayment,
  }) {
    final data = ReceiptDataModel.fromLocalDetails(
      details,
      orgRequisites: orgRequisites,
      isOfflinePending: hasPendingPayment,
      receiptNumber: 'ПД-${details.id} (локальная копия)',
    );
    return generate(
      data: data,
      layout: ReceiptPrintLayout.a4Full,
      style: ReceiptDisplayStyle.epd43,
    );
  }

  /// Страницы нумеруются с единицы, как в форме массовой печати.
  /// Карточки вписываются в ячейку и не перекрывают соседние даже при
  /// большом количестве услуг или длинном адресе.
  static Future<Uint8List?> generateBatch(
    List<ReceiptDataModel> receipts, {
    required String template,
    required int perPage,
    bool landscape = false,
    bool cutLines = true,
    int pageFrom = 1,
    int? pageTo,
  }) async {
    final style = switch (template) {
      'standard' => ReceiptDisplayStyle.detailed,
      'compact' => ReceiptDisplayStyle.compact,
      'bank' => ReceiptDisplayStyle.pd4,
      'epd43' => ReceiptDisplayStyle.epd43,
      _ => null,
    };
    if (style == null || !const {1, 2, 4, 6, 8}.contains(perPage)) return null;
    final size = template == 'compact' && perPage == 1 ? 2 : perPage;
    final total = (receipts.length / size).ceil();
    if (pageFrom < 1 || pageFrom > total || (pageTo != null && pageTo < pageFrom)) return null;
    final last = (pageTo ?? total).clamp(pageFrom, total);
    final short = size < 4 ? 1 : 2;
    final cols = landscape ? size ~/ short : short;
    final rows = size ~/ cols;
    final format = landscape ? PdfPageFormat.a4.landscape : PdfPageFormat.a4;
    const margin = 6 * PdfPageFormat.mm;
    final w = (format.width - 2 * margin) / cols;
    final h = (format.height - 2 * margin) / rows;
    final regular = await _loadRegularFont();
    final bold = await _loadBoldFont(regular);
    final doc = pw.Document(
      theme: pw.ThemeData.withFont(base: regular, bold: bold),
      title: 'Квитанции по сохранённым данным',
    );
    for (var page = pageFrom; page <= last; page++) {
      final offset = (page - 1) * size;
      doc.addPage(pw.Page(
        pageFormat: format,
        margin: const pw.EdgeInsets.all(margin),
        build: (_) => pw.Stack(children: [
          if (cutLines) ...[
            for (var col = 1; col < cols; col++)
              pw.Positioned(left: col * w, top: 0, child: _dashedVertical(rows * h)),
            for (var row = 1; row < rows; row++)
              pw.Positioned(left: 0, top: row * h, child: _dashedHorizontal(cols * w)),
          ],
          for (var i = 0; i < size && offset + i < receipts.length; i++)
            pw.Positioned(
              left: (i % cols) * w + 4,
              top: (i ~/ cols) * h + 4,
              child: pw.SizedBox(
                width: w - 8,
                height: h - 8,
                child: style == ReceiptDisplayStyle.epd43 && size >= 4
                    ? _epd43Sector(receipts[offset + i], w - 8, h - 8)
                    : pw.FittedBox(
                  fit: pw.BoxFit.scaleDown,
                  child: pw.SizedBox(
                    width: (w - 8).clamp(270.0, 550.0),
                    height: (h - 8).clamp(size >= 4 ? 315.0 : 390.0, 800.0),
                    child: _styledReceiptBlock(
                      receipts[offset + i],
                      style: style,
                      compact: size >= 4,
                      qrSize: size >= 4 ? 68 : 104,
                      fullPage: size == 1,
                      copyBadge: 'Локальная копия',
                    ),
                  ),
                ),
              ),
            ),
        ]),
      ));
    }
    return doc.save();
  }

  /// Генерирует PDF-байты чека в выбранном макете, стандарте и секторе.
  static Future<Uint8List> generate({
    required ReceiptDataModel data,
    required ReceiptPrintLayout layout,
    ReceiptDisplayStyle style = ReceiptDisplayStyle.detailed,
    int sector = 1,
    bool cutLines = true,
    pw.Font? overrideFont,
    pw.Font? overrideBoldFont,
  }) async {
    final regularFont = overrideFont ?? await _loadRegularFont();
    final boldFont =
        overrideBoldFont ?? overrideFont ?? await _loadBoldFont(regularFont);
    final baseTheme = pw.ThemeData.withFont(base: regularFont, bold: boldFont);
    final doc = pw.Document(
      theme: baseTheme,
      title: style == ReceiptDisplayStyle.epd43
          ? 'Платёжный документ ${data.receiptNumber}'
          : 'Чек ${data.receiptNumber}',
      author: data.org['name'] ?? 'ТеплоСервис',
    );

    final clampedSector = sector.clamp(1, layout.maxSectors);

    switch (layout) {
      case ReceiptPrintLayout.a4Quarter:
        _addA4QuarterPage(doc, data, style, clampedSector, cutLines);
      case ReceiptPrintLayout.a4Half:
        _addA4HalfPage(doc, data, style, clampedSector, cutLines);
      case ReceiptPrintLayout.a4TwoCopiesHalf:
        _addA4TwoCopiesHalfPage(doc, data, style, clampedSector, cutLines);
      case ReceiptPrintLayout.a4TwoCopiesFull:
        _addA4TwoCopiesFullPage(doc, data, style, cutLines);
      case ReceiptPrintLayout.a4Full:
        _addA4FullPage(doc, data, style);
      case ReceiptPrintLayout.thermal80:
        _addThermalPage(doc, data, style: style, widthMm: 80, qrMm: 38);
      case ReceiptPrintLayout.thermal58:
        _addThermalPage(doc, data, style: style, widthMm: 58, qrMm: 34);
    }

    return doc.save();
  }

  static void _addA4QuarterPage(
    pw.Document doc,
    ReceiptDataModel data,
    ReceiptDisplayStyle style,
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
        build: (ctx) => pw.Stack(
          children: [
            if (cutLines) ...[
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
                child: _styledReceiptBlock(data, style: style, compact: true, qrSize: 62),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static void _addA4HalfPage(
    pw.Document doc,
    ReceiptDataModel data,
    ReceiptDisplayStyle style,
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
                child: _styledReceiptBlock(data, style: style, compact: false, qrSize: 66),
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
    ReceiptDisplayStyle style,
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
                child: _styledReceiptBlock(
                  data,
                  style: style,
                  compact: true,
                  qrSize: 58,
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
                child: _styledReceiptBlock(
                  data,
                  style: style,
                  compact: true,
                  qrSize: 58,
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
    ReceiptDisplayStyle style,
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
                child: _styledReceiptBlock(
                  data,
                  style: style,
                  compact: false,
                  qrSize: 64,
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
                child: _styledReceiptBlock(
                  data,
                  style: style,
                  compact: false,
                  qrSize: 64,
                  copyBadge: 'ЭКЗЕМПЛЯР КАССИРА',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static void _addA4FullPage(
    pw.Document doc,
    ReceiptDataModel data,
    ReceiptDisplayStyle style,
  ) {
    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(14 * PdfPageFormat.mm),
        build: (ctx) => _styledReceiptBlock(
          data,
          style: style,
          compact: false,
          qrSize: 108,
          fullPage: true,
        ),
      ),
    );
  }

  /// Диспетчер 5 стандартов оформления для листовых макетов А4.
  static pw.Widget _styledReceiptBlock(
    ReceiptDataModel data, {
    required ReceiptDisplayStyle style,
    required bool compact,
    required double qrSize,
    bool fullPage = false,
    String? copyBadge,
  }) {
    return switch (style) {
      ReceiptDisplayStyle.detailed => _receiptBlock(
          data,
          compact: compact,
          qrSize: qrSize,
          fullPage: fullPage,
          copyBadge: copyBadge,
        ),
      ReceiptDisplayStyle.compact => _compactReceiptBlock(
          data,
          compact: compact,
          qrSize: qrSize,
          fullPage: fullPage,
          copyBadge: copyBadge,
        ),
      ReceiptDisplayStyle.epd43 => _epd43ReceiptBlock(
          data,
          compact: compact,
          qrSize: qrSize,
          fullPage: fullPage,
          copyBadge: copyBadge,
        ),
      ReceiptDisplayStyle.pd4 => _pd4ReceiptBlock(
          data,
          compact: compact,
          qrSize: qrSize,
          fullPage: fullPage,
          copyBadge: copyBadge,
        ),
      ReceiptDisplayStyle.kkt54 => _kkt54ReceiptBlock(
          data,
          compact: compact,
          qrSize: qrSize,
          fullPage: fullPage,
          copyBadge: copyBadge,
        ),
    };
  }

  // ─────────────────────────── Термолента 80 мм / 58 мм ───────────────────────────

  static void _addThermalPage(
    pw.Document doc,
    ReceiptDataModel data, {
    ReceiptDisplayStyle style = ReceiptDisplayStyle.detailed,
    required double widthMm,
    required double qrMm,
  }) {
    final narrow = widthMm <= 60;
    final fs = narrow ? 6.8 : 7.8;
    final qrPt = qrMm * PdfPageFormat.mm;
    final hasPayment = data.totalPaid >= 0.005;
    final isCompactStyle = style == ReceiptDisplayStyle.compact;
    final isEpdStyle = style == ReceiptDisplayStyle.epd43;
    final isPd4Style = style == ReceiptDisplayStyle.pd4;
    final isKktStyle = style == ReceiptDisplayStyle.kkt54;
    final docTitlePrefix = switch (style) {
      ReceiptDisplayStyle.epd43 => 'ЕПД (МИНСТРОЙ № 43/ПР)',
      ReceiptDisplayStyle.pd4 => 'КВИТАНЦИЯ (ФОРМА ПД-4)',
      ReceiptDisplayStyle.kkt54 =>
        hasPayment ? 'КАССОВЫЙ ЧЕК / ПРИХОД' : 'СЧЁТ-КВИТАНЦИЯ / К ОПЛАТЕ',
      ReceiptDisplayStyle.compact => hasPayment ? 'ЧЕК (КОМПАКТНЫЙ)' : 'КВИТАНЦИЯ',
      ReceiptDisplayStyle.detailed => hasPayment ? 'ЧЕК ОБ ОПЛАТЕ' : 'КВИТАНЦИЯ',
    };
    final cashier = (data.cashierName ?? '').trim();
    final bankLine = _bankFooterLine(data.org);
    final ppd = data.effectivePaymentPeriodDisplay;
    final hasDebt = data.totalDebt >= 0.005;
    final svcs = _visibleServices(data);

    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat(
          widthMm * PdfPageFormat.mm,
          double.infinity,
          marginAll: (narrow ? 2.5 : 3.5) * PdfPageFormat.mm,
        ),
        build: (ctx) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            pw.Text(
              data.org['name']?.isNotEmpty == true
                  ? data.org['name']!
                  : 'Управляющая организация',
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(
                fontSize: fs + 1.2,
                fontWeight: pw.FontWeight.bold,
                color: _ink,
              ),
            ),
            if ((data.org['inn'] ?? '').isNotEmpty)
              pw.Text(
                'ИНН ${data.org['inn']}'
                '${(data.org['kpp'] ?? '').isNotEmpty ? ' / КПП ${data.org['kpp']}' : ''}'
                '${(data.org['phone'] ?? '').isNotEmpty ? ' · ${data.org['phone']}' : ''}',
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(fontSize: fs - 0.9, color: _muted),
              ),
            pw.SizedBox(height: 3),
            isKktStyle ? _dashedHorizontal(widthMm * 2.2) : _thermalRule(thick: true),
            pw.SizedBox(height: 2.5),
            pw.Text(
              '$docTitlePrefix ${data.receiptNumber}',
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(
                fontSize: fs + 0.6,
                fontWeight: pw.FontWeight.bold,
                color: _ink,
              ),
            ),
            pw.Text(
              'Дата: ${formatDateRu(data.paymentDate ?? data.periodDate)}',
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(fontSize: fs - 0.5, color: _muted),
            ),
            if (data.isOfflinePending) ...[
              pw.SizedBox(height: 3),
              _offlineStampPdf(fs - 0.5),
            ],
            pw.SizedBox(height: 3.5),
            if (isEpdStyle) ...[
              pw.Text(
                'РАЗДЕЛ 1. ПЛАТЕЛЬЩИК И ИСПОЛНИТЕЛЬ',
                style: pw.TextStyle(
                  fontSize: fs - 0.6,
                  fontWeight: pw.FontWeight.bold,
                  color: _accentBlue,
                ),
              ),
              pw.SizedBox(height: 1.5),
            ],
            pw.Text(
              'Л/С: ${data.accountNumber ?? '—'} · ${data.periodLabel}'
              '${data.area != null && data.area! > 0 ? ' · ${data.area!.toStringAsFixed(1)} м²' : ''}',
              style: pw.TextStyle(
                fontSize: fs - 0.1,
                fontWeight: pw.FontWeight.bold,
                color: _ink,
              ),
            ),
            pw.Text(
              'Плательщик: ${data.fio ?? '—'}',
              style: pw.TextStyle(fontSize: fs - 0.2, color: _ink),
            ),
            if ((data.address ?? '').isNotEmpty)
              pw.Text(
                'Адрес: ${data.address!}',
                style: pw.TextStyle(fontSize: fs - 0.5, color: _muted),
              ),
            if (cashier.isNotEmpty)
              pw.Text(
                'Кассир: $cashier',
                style: pw.TextStyle(fontSize: fs - 0.5, color: _muted),
              ),
            if (isPd4Style && bankLine.isNotEmpty) ...[
              pw.SizedBox(height: 2.5),
              pw.Container(
                padding: const pw.EdgeInsets.all(3),
                decoration: pw.BoxDecoration(
                  color: _tintSoft,
                  border: pw.Border.all(color: _border, width: 0.4),
                ),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      'ПОЛУЧАТЕЛЬ ПЛАТЕЖА (ПД-4):',
                      style: pw.TextStyle(
                        fontSize: fs - 0.7,
                        fontWeight: pw.FontWeight.bold,
                        color: _ink,
                      ),
                    ),
                    pw.Text(
                      bankLine,
                      style: pw.TextStyle(fontSize: fs - 0.9, color: _ink),
                    ),
                    pw.Text(
                      'Назначение: Оплата ЖКУ л/с ${data.accountNumber ?? '—'}',
                      style: pw.TextStyle(fontSize: fs - 0.9, color: _muted),
                    ),
                  ],
                ),
              ),
            ],
            pw.SizedBox(height: 3),
            isKktStyle ? _dashedHorizontal(widthMm * 2.2) : _thermalRule(),
            pw.SizedBox(height: 2.5),
            for (final service in svcs)
              if (service.summary.isNotEmpty)
                pw.Text(
                  '${service.label} · ${service.summary}'
                  '${service.readings.isEmpty ? '' : '\n${service.readings.replaceAll('→', '->')}'}',
                  style: pw.TextStyle(fontSize: fs - 0.6),
                ),
            if (isEpdStyle) ...[
              pw.Text(
                'РАЗДЕЛ 3. РАСЧЁТ ПЛАТЫ ПО УСЛУГАМ',
                style: pw.TextStyle(
                  fontSize: fs - 0.6,
                  fontWeight: pw.FontWeight.bold,
                  color: _accentBlue,
                ),
              ),
              pw.SizedBox(height: 2),
            ],
            if (isCompactStyle) ...[
              pw.Text(
                'Долг на начало: ${formatMoneyNumber(data.totalDebtStart)} · Начислено: ${formatMoneyNumber(data.totalCharged)}'
                '${data.totalRecalc.abs() >= 0.005 ? ' · Перерасчёт: ${formatMoneyNumber(data.totalRecalc, showSign: true)}' : ''}',
                style: pw.TextStyle(fontSize: fs - 0.6, color: _muted),
              ),
              if (svcs.isNotEmpty)
                pw.Text(
                  'Услуги: ${svcs.map((s) => s.label).join(', ')}',
                  style: pw.TextStyle(fontSize: fs - 0.5, color: _ink),
                ),
              pw.SizedBox(height: 2),
            ] else if (isKktStyle) ...[
              for (var idx = 0; idx < svcs.length; idx++) ...[
                pw.Text(
                  '${idx + 1}. ${svcs[idx].label}',
                  style: pw.TextStyle(
                    fontSize: fs - 0.1,
                    fontWeight: pw.FontWeight.bold,
                    color: _ink,
                  ),
                ),
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text(
                      '  1 x ${formatMoneyNumber(svcs[idx].paid >= 0.005 ? svcs[idx].paid : svcs[idx].debtEnd)} · БЕЗ НДС',
                      style: pw.TextStyle(fontSize: fs - 0.9, color: _muted),
                    ),
                    pw.Text(
                      '= ${formatMoneyNumber(svcs[idx].paid >= 0.005 ? svcs[idx].paid : svcs[idx].debtEnd)}',
                      style: pw.TextStyle(
                        fontSize: fs - 0.2,
                        fontWeight: pw.FontWeight.bold,
                        color: _ink,
                      ),
                    ),
                  ],
                ),
                pw.SizedBox(height: 1.5),
              ],
            ] else ...[
              for (final s in svcs) ...[
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Expanded(
                      child: pw.Text(
                        s.label,
                        style: pw.TextStyle(
                          fontSize: fs - 0.1,
                          fontWeight: pw.FontWeight.bold,
                          color: _ink,
                        ),
                      ),
                    ),
                    pw.SizedBox(width: 4),
                    pw.Text(
                      formatRub(s.paid >= 0.005 ? s.paid : s.debtEnd),
                      style: pw.TextStyle(
                        fontSize: fs - 0.1,
                        fontWeight: pw.FontWeight.bold,
                        color: _ink,
                      ),
                    ),
                  ],
                ),
                pw.Text(
                  'Долг на начало: ${formatMoneyNumber(s.debtStart)} · Начислено: ${formatMoneyNumber(s.charged)}'
                  '${s.recalc.abs() >= 0.005 ? ' · Перерасчёт: ${formatMoneyNumber(s.recalc, showSign: true)}' : ''}'
                  ' · Остаток: ${formatMoneyNumber(s.debtEnd)}',
                  style: pw.TextStyle(fontSize: fs - 1.1, color: _muted),
                ),
                pw.SizedBox(height: 2),
              ],
            ],
            isKktStyle ? _dashedHorizontal(widthMm * 2.2) : _thermalRule(thick: true),
            pw.SizedBox(height: 3),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(
                  isKktStyle
                      ? (hasPayment ? 'ИТОГ (ПРИХОД):' : 'ИТОГ К ОПЛАТЕ:')
                      : (hasPayment
                          ? 'ИТОГО ОПЛАЧЕНО:'
                          : (hasDebt ? 'ИТОГО К ОПЛАТЕ:' : 'ЗАДОЛЖЕННОСТИ НЕТ:')),
                  style: pw.TextStyle(
                    fontSize: fs + 0.6,
                    fontWeight: pw.FontWeight.bold,
                    color: _ink,
                  ),
                ),
                pw.Text(
                  formatRub(
                    hasPayment ? data.totalPaid : (hasDebt ? data.totalDebt : 0.0),
                  ),
                  style: pw.TextStyle(
                    fontSize: fs + 0.8,
                    fontWeight: pw.FontWeight.bold,
                    color: _ink,
                  ),
                ),
              ],
            ),
            if (isKktStyle)
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text(
                    'СУММА БЕЗ НДС:',
                    style: pw.TextStyle(fontSize: fs - 0.6, color: _muted),
                  ),
                  pw.Text(
                    formatRub(
                      hasPayment ? data.totalPaid : (hasDebt ? data.totalDebt : 0.0),
                    ),
                    style: pw.TextStyle(fontSize: fs - 0.6, color: _muted),
                  ),
                ],
              ),

            // ── Блок «Период оплаты» + помесячная расшифровка + остаток переплаты ──
            if (ppd != null) ...[
              pw.SizedBox(height: 4),
              if (isEpdStyle) ...[
                pw.Text(
                  'РАЗДЕЛ 4. ПЕРИОД ОПЛАТЫ И СПРАВКА',
                  style: pw.TextStyle(
                    fontSize: fs - 0.6,
                    fontWeight: pw.FontWeight.bold,
                    color: _accentBlue,
                  ),
                ),
                pw.SizedBox(height: 1.5),
              ],
              _buildPeriodBreakdownPdf(
                ppd,
                fs: fs,
                compact: isCompactStyle,
                twoColumns: false,
                thermal: true,
                showMonthlyRows: !isCompactStyle,
              ),
            ] else if (data.paymentPeriodLines.isNotEmpty) ...[
              pw.SizedBox(height: 3),
              for (final l in data.paymentPeriodLines)
                pw.Text(
                  '${l['label']} ${l['value']}'.trim(),
                  style: pw.TextStyle(fontSize: fs - 0.4, color: _ink),
                ),
            ],

            if (data.recalcLines.isNotEmpty && !isCompactStyle) ...[
              pw.SizedBox(height: 3),
              for (final rl in data.recalcLines.take(3))
                pw.Text(
                  '${rl['label']} ${rl['value']}'.trim(),
                  style: pw.TextStyle(fontSize: fs - 0.5, color: _muted),
                ),
            ],

            if (hasDebt &&
                (data.debtBreakdown.isNotEmpty || data.debtPeriodLabel.isNotEmpty)) ...[
              pw.SizedBox(height: 4),
              _buildDebtBreakdownPdf(data, fs: fs, maxItems: isCompactStyle ? 4 : 12),
            ],

            // Статус после оплаты (без дублирования остатка переплаты)
            if (hasPayment && !hasDebt && (ppd == null || !ppd.hasOverpayment)) ...[
              pw.SizedBox(height: 3.5),
              pw.Container(
                padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 2.5),
                decoration: pw.BoxDecoration(
                  color: _tintMint,
                  border: pw.Border.all(color: _accentGreen, width: 0.5),
                ),
                child: pw.Text(
                  ppd?.toShort != null &&
                          ppd!.items.any((it) => it.isAdvance)
                      ? 'Задолженности нет · оплачено по ${ppd.toShort} включительно'
                      : 'Задолженность погашена полностью (0,00 ₽)',
                  textAlign: pw.TextAlign.center,
                  style: pw.TextStyle(
                    fontSize: fs - 0.3,
                    fontWeight: pw.FontWeight.bold,
                    color: _accentGreen,
                  ),
                ),
              ),
            ] else if (hasPayment && hasDebt && data.balanceAfterPayment != null) ...[
              pw.SizedBox(height: 3),
              pw.Text(
                data.balanceAfterPayment!.label,
                style: pw.TextStyle(
                  fontSize: fs - 0.2,
                  fontWeight: pw.FontWeight.bold,
                  color: _accentRed,
                ),
              ),
            ],

            if (data.penaltiesTotal >= 0.005) ...[
              pw.SizedBox(height: 2.5),
              pw.Text(
                'Неустойки/пени (справочно): ${formatRub(data.penaltiesTotal)}',
                style: pw.TextStyle(fontSize: fs - 0.6, color: _muted),
              ),
            ],

            if (hasDebt) ...[
              pw.SizedBox(height: 5),
              _qrSection(data, qrPt, fs - 0.8),
            ],

            if (data.effectiveInfoQrs.isNotEmpty) ...[
              pw.SizedBox(height: 5),
              _infoQrStripPdf(
                data,
                qrSize: narrow ? 34.0 : 46.0,
                fs: fs - 1.1,
                thermal: true,
                showHeading: !narrow,
              ),
            ],

            if (isPd4Style) ...[
              pw.SizedBox(height: 5),
              pw.Text(
                'Подпись плательщика: _______________',
                style: pw.TextStyle(fontSize: fs - 0.6, color: _ink),
              ),
            ],

            if (bankLine.isNotEmpty && !isPd4Style) ...[
              pw.SizedBox(height: 4),
              _thermalRule(),
              pw.SizedBox(height: 2),
              pw.Text(
                bankLine,
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(fontSize: fs - 1.2, color: _muted),
              ),
            ],
            pw.SizedBox(height: 4),
            pw.Text(
              'Спасибо за своевременную оплату!',
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(fontSize: fs - 0.7, color: _muted),
            ),
          ],
        ),
      ),
    );
  }

  static pw.Widget _thermalRule({bool thick = false}) {
    return pw.Container(
      height: thick ? 0.9 : 0.4,
      color: thick ? _ink : _border,
    );
  }

  // ─────────────────────────── Листовые шаблоны A4 ───────────────────────────

  // Даже длинный список приборов ограничен размерами сектора A4.
  static pw.Widget _chargeInfo(
    List<ReceiptServiceLine> services,
    double fs, {
    bool readings = true,
    bool rates = true,
    bool formulas = false,
  }) {
    final lines = [
      for (final service in services) ...[
        if (formulas && service.formula.isNotEmpty)
          _printFormula(service)
        else if (rates && service.summary.isNotEmpty)
          '${service.label} · ${service.summary}',
        if (readings && service.readings.isNotEmpty)
          '${rates ? '' : '${service.label} · '}${service.readings}',
      ],
    ];
    if (lines.isEmpty) return pw.SizedBox();
    return pw.ConstrainedBox(
      constraints: pw.BoxConstraints(maxHeight: fs * (formulas ? 18 : 6)),
      child: pw.FittedBox(
        alignment: pw.Alignment.centerLeft,
        fit: pw.BoxFit.scaleDown,
        child: pw.Text(
          lines.join('\n').replaceAll('→', '->'),
          style: pw.TextStyle(fontSize: fs - 0.4, color: _ink),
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
            s.breakdown != null ||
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
    final bank = (org['bank_name'] ?? org['bank'] ?? '').trim();
    final bik = (org['bik'] ?? '').trim();
    final acc = (org['account_number'] ?? org['account'] ?? '').trim();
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
    final titleFs = fullPage ? 12.0 : (compact ? 7.6 : 9.4);
    final svcs = _visibleServices(data);
    final hasRecalc = svcs.any((s) => s.recalc.abs() >= 0.005) ||
        data.totalRecalc.abs() >= 0.005;
    final tableFs = fullPage
        ? 8.4
        : (compact ? (hasRecalc ? 5.2 : 5.5) : (hasRecalc ? 6.8 : 7.2));
    final cellPadH = compact ? 2.0 : 3.5;
    final cellPadV = compact ? 1.5 : 2.3;
    final hasPayment = data.totalPaid >= 0.005;
    final hasDebt = data.totalDebt >= 0.005;
    final docTitlePrefix = hasPayment ? 'ЧЕК ОБ ОПЛАТЕ' : 'КВИТАНЦИЯ';
    final ppd = data.effectivePaymentPeriodDisplay;
    final cashier = (data.cashierName ?? '').trim();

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

    final bankLine = _bankFooterLine(data.org);
    final colWidths = hasRecalc
        ? const <int, pw.TableColumnWidth>{
            0: pw.FlexColumnWidth(2.15),
            1: pw.FlexColumnWidth(1.65),
            2: pw.FlexColumnWidth(1.65),
            3: pw.FlexColumnWidth(1.6),
            4: pw.FlexColumnWidth(1.6),
            5: pw.FlexColumnWidth(1.55),
          }
        : const <int, pw.TableColumnWidth>{
            0: pw.FlexColumnWidth(2.35),
            1: pw.FlexColumnWidth(1.75),
            2: pw.FlexColumnWidth(1.75),
            3: pw.FlexColumnWidth(1.7),
            4: pw.FlexColumnWidth(1.65),
          };

    // Автоматически переводим длинные списки месяцев в 2 аккуратные колонки,
    // чтобы на 1/4 А4 и 1/2 А4 гарантированно помещались все 8–16 месяцев без обрезки.
    final itemCount = ppd?.items.length ?? 0;
    final useTwoColMonths = fullPage
        ? itemCount > 12
        : (compact ? itemCount > 5 : itemCount > 7);

    // Если долга нет — не тратим правую треть чека на пустой квадрат QR,
    // отдаём всю ширину красивой расшифровке «Период оплаты»!
    final showQrColumn = hasDebt;

    return pw.Container(
      padding: pw.EdgeInsets.all(compact ? 5.0 : (fullPage ? 12.0 : 8.5)),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: _border, width: 0.7),
        borderRadius: pw.BorderRadius.circular(3.5),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          // ── 1. Шапка организации + номер чека ──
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
                      style: pw.TextStyle(
                        fontSize: titleFs,
                        fontWeight: pw.FontWeight.bold,
                        color: _ink,
                      ),
                    ),
                    if ((data.org['inn'] ?? '').isNotEmpty)
                      pw.Padding(
                        padding: const pw.EdgeInsets.only(top: 1),
                        child: pw.Text(
                          'ИНН ${data.org['inn']}'
                          '${(data.org['kpp'] ?? '').isNotEmpty ? ' / КПП ${data.org['kpp']}' : ''}'
                          '${(data.org['phone'] ?? '').isNotEmpty ? ' · Тел: ${data.org['phone']}' : ''}',
                          style: pw.TextStyle(fontSize: fs - 0.8, color: _muted),
                        ),
                      ),
                  ],
                ),
              ),
              pw.SizedBox(width: 6),
              pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.end,
                children: [
                  pw.Text(
                    '$docTitlePrefix ${data.receiptNumber}',
                    style: pw.TextStyle(
                      fontSize: titleFs - 0.6,
                      fontWeight: pw.FontWeight.bold,
                      color: _ink,
                    ),
                  ),
                  pw.Text(
                    'от ${formatDateRu(data.paymentDate ?? data.periodDate)}',
                    style: pw.TextStyle(fontSize: fs - 0.5, color: _muted),
                  ),
                  if (copyBadge != null)
                    pw.Container(
                      margin: const pw.EdgeInsets.only(top: 1.5),
                      padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                      decoration: pw.BoxDecoration(
                        color: _tintHeader,
                        borderRadius: pw.BorderRadius.circular(2),
                        border: pw.Border.all(color: _border, width: 0.4),
                      ),
                      child: pw.Text(
                        copyBadge,
                        style: pw.TextStyle(
                          fontSize: fs - 1.3,
                          fontWeight: pw.FontWeight.bold,
                          color: _muted,
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
          if (data.isOfflinePending) ...[
            pw.SizedBox(height: 3),
            _offlineStampPdf(fs - 0.4),
          ],
          pw.SizedBox(height: compact ? 3 : 5),

          // ── 2. Карточка абонента ──
          pw.Container(
            padding: pw.EdgeInsets.symmetric(
              horizontal: compact ? 4.5 : 7,
              vertical: compact ? 3 : 4.5,
            ),
            decoration: pw.BoxDecoration(
              color: _tintSoft,
              borderRadius: pw.BorderRadius.circular(2.5),
              border: pw.Border.all(color: _hairline, width: 0.5),
            ),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Expanded(
                      child: pw.Text(
                        'Л/С: ${data.accountNumber ?? '—'} · ${data.fio ?? '—'}',
                        style: pw.TextStyle(
                          fontSize: fs + 0.1,
                          fontWeight: pw.FontWeight.bold,
                          color: _ink,
                        ),
                      ),
                    ),
                    pw.SizedBox(width: 4),
                    pw.Text(
                      '${data.periodLabel}'
                      '${data.area != null && data.area! > 0 ? ' · ${data.area!.toStringAsFixed(1)} м²' : ''}',
                      style: pw.TextStyle(
                        fontSize: fs - 0.4,
                        fontWeight: pw.FontWeight.bold,
                        color: _muted,
                      ),
                    ),
                  ],
                ),
                if ((data.address ?? '').isNotEmpty || cashier.isNotEmpty)
                  pw.Padding(
                    padding: const pw.EdgeInsets.only(top: 1.5),
                    child: pw.Row(
                      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                      children: [
                        if ((data.address ?? '').isNotEmpty)
                          pw.Expanded(
                            child: pw.Text(
                              'Адрес: ${data.address!}',
                              style: pw.TextStyle(fontSize: fs - 0.4, color: _muted),
                            ),
                          ),
                        if (cashier.isNotEmpty)
                          pw.Text(
                            'Кассир: $cashier',
                            style: pw.TextStyle(fontSize: fs - 0.5, color: _muted),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          pw.SizedBox(height: compact ? 3.5 : 5.5),

          // ── 3. Таблица услуг ──
          _chargeInfo(svcs, fs),
          if (svcs.isNotEmpty) ...[
            pw.Table(
              border: pw.TableBorder.all(color: _tableBorder, width: 0.7),
              columnWidths: colWidths,
              children: [
                pw.TableRow(
                  decoration: const pw.BoxDecoration(color: _tintHeader),
                  children: [
                    _cell('Услуга', tableFs, bold: true, padH: cellPadH, padV: cellPadV, fitSingleLine: true),
                    _cell('Долг на начало', tableFs,
                        bold: true, align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV, fitSingleLine: true),
                    _cell('Начислено', tableFs,
                        bold: true, align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV, fitSingleLine: true),
                    if (hasRecalc)
                      _cell('Перерасчёт', tableFs,
                          bold: true, align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV, fitSingleLine: true),
                    _cell('Оплачено', tableFs,
                        bold: true, align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV, fitSingleLine: true),
                    _cell('Итого', tableFs,
                        bold: true, align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV, fitSingleLine: true),
                  ],
                ),
                for (var idx = 0; idx < svcs.length; idx++)
                  () {
                    final s = svcs[idx];
                    return pw.TableRow(
                      decoration: idx.isOdd
                          ? const pw.BoxDecoration(color: _tintSoft)
                          : null,
                      children: [
                        _cell(s.label, tableFs, padH: cellPadH, padV: cellPadV),
                        _cell(formatMoneyNumber(s.debtStart), tableFs,
                            align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV),
                        _cell(formatMoneyNumber(s.charged), tableFs,
                            align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV),
                        if (hasRecalc)
                          _cell(
                            s.recalc.abs() >= 0.005
                                ? formatMoneyNumber(s.recalc, showSign: true)
                                : '0,00',
                            tableFs,
                            align: pw.TextAlign.right,
                            padH: cellPadH,
                            padV: cellPadV,
                          ),
                        _cell(formatMoneyNumber(s.paid), tableFs,
                            align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV),
                        _cell(formatMoneyNumber(s.debtEnd), tableFs,
                            align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV),
                      ],
                    );
                  }(),
                pw.TableRow(
                  decoration: const pw.BoxDecoration(color: _tintHeader),
                  children: [
                    _cell('ИТОГО', tableFs, bold: true, padH: cellPadH, padV: cellPadV),
                    _cell(formatMoneyNumber(sumStart), tableFs,
                        bold: true, align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV),
                    _cell(formatMoneyNumber(sumCharged), tableFs,
                        bold: true, align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV),
                    if (hasRecalc)
                      _cell(
                        sumRecalc.abs() >= 0.005
                            ? formatMoneyNumber(sumRecalc, showSign: true)
                            : '0,00',
                        tableFs,
                        bold: true,
                        align: pw.TextAlign.right,
                        padH: cellPadH,
                        padV: cellPadV,
                      ),
                    _cell(formatMoneyNumber(sumPaid), tableFs,
                        bold: true, align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV),
                    _cell(formatMoneyNumber(sumEnd), tableFs,
                        bold: true, align: pw.TextAlign.right, padH: cellPadH, padV: cellPadV),
                  ],
                ),
              ],
            ),
            pw.SizedBox(height: compact ? 3.5 : 5.5),
          ],

          // ── 4. Главная строка итога + штамп «ОПЛАЧЕНО» когда долга нет ──
          pw.Container(
            padding: pw.EdgeInsets.symmetric(
              horizontal: compact ? 5 : 8,
              vertical: compact ? 3 : 4.5,
            ),
            decoration: pw.BoxDecoration(
              color: hasDebt && !hasPayment ? _tintDebt : _tintSoft,
              borderRadius: pw.BorderRadius.circular(2.5),
              border: pw.Border.all(
                color: hasDebt && !hasPayment ? _accentRed : _border,
                width: 0.6,
              ),
            ),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              crossAxisAlignment: pw.CrossAxisAlignment.center,
              children: [
                pw.Text(
                  hasPayment
                      ? 'ИТОГО ОПЛАЧЕНО: ${formatRub(data.totalPaid)}'
                      : (hasDebt
                          ? 'ИТОГО К ОПЛАТЕ: ${formatRub(data.totalDebt)}'
                          : 'ЗАДОЛЖЕННОСТИ НЕТ (0,00 ₽)'),
                  style: pw.TextStyle(
                    fontSize: titleFs - 0.5,
                    fontWeight: pw.FontWeight.bold,
                    color: hasDebt && !hasPayment ? _accentRed : _ink,
                  ),
                ),
                if (!hasDebt)
                  pw.Container(
                    padding: pw.EdgeInsets.symmetric(
                      horizontal: compact ? 4 : 6,
                      vertical: compact ? 1 : 2,
                    ),
                    decoration: pw.BoxDecoration(
                      color: _tintMint,
                      borderRadius: pw.BorderRadius.circular(2),
                      border: pw.Border.all(color: _accentGreen, width: 0.5),
                    ),
                    child: pw.Text(
                      hasPayment ? 'ОПЛАЧЕНО · ДОЛГА НЕТ' : 'ДОЛГА НЕТ',
                      style: pw.TextStyle(
                        fontSize: compact ? 5.0 : 6.4,
                        fontWeight: pw.FontWeight.bold,
                        color: _accentGreen,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          pw.SizedBox(height: compact ? 3.5 : 5.5),

          // ── 5. Нижний блок: «Период оплаты» по месяцам + остаток переплаты (+ QR справа если есть долг) ──
          pw.Expanded(
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Expanded(
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                    children: [
                      if (ppd != null)
                        _buildPeriodBreakdownPdf(
                          ppd,
                          fs: fs,
                          compact: compact,
                          twoColumns: useTwoColMonths,
                          thermal: false,
                        )
                      else if (data.paymentPeriodLines.isNotEmpty) ...[
                        for (final l in data.paymentPeriodLines.take(4))
                          pw.Text(
                            '${l['label']} ${l['value']}'.trim(),
                            style: pw.TextStyle(fontSize: fs - 0.3, color: _ink),
                          ),
                      ],
                      if (data.recalcLines.isNotEmpty) ...[
                        pw.SizedBox(height: 2),
                        for (final rl in data.recalcLines.take(compact ? 2 : 4))
                          pw.Text(
                            '${rl['label']} ${rl['value']}'.trim(),
                            style: pw.TextStyle(fontSize: fs - 0.5, color: _muted),
                          ),
                      ],
                      if (hasDebt &&
                          (data.debtBreakdown.isNotEmpty ||
                              data.debtPeriodLabel.isNotEmpty)) ...[
                        pw.SizedBox(height: compact ? 2.5 : 4),
                        _buildDebtBreakdownPdf(
                          data,
                          fs: fs,
                          maxItems: compact ? 5 : 10,
                        ),
                      ],
                      if (hasPayment &&
                          hasDebt &&
                          data.balanceAfterPayment != null) ...[
                        pw.SizedBox(height: 2.5),
                        pw.Text(
                          data.balanceAfterPayment!.label,
                          style: pw.TextStyle(
                            fontSize: fs - 0.2,
                            fontWeight: pw.FontWeight.bold,
                            color: _accentRed,
                          ),
                        ),
                      ],
                      if (data.penaltiesTotal >= 0.005)
                        pw.Padding(
                          padding: const pw.EdgeInsets.only(top: 2),
                          child: pw.Text(
                            'Неустойки/пени (справочно): ${formatRub(data.penaltiesTotal)}',
                            style: pw.TextStyle(fontSize: fs - 0.6, color: _muted),
                          ),
                        ),
                    ],
                  ),
                ),
                if (showQrColumn) ...[
                  pw.SizedBox(width: compact ? 5 : 8),
                  _qrSection(data, qrSize, fs - 0.8),
                ],
              ],
            ),
          ),

          // ── 5b. 3 информационных QR-кода (всегда, даже без долга) ──
          if (data.effectiveInfoQrs.isNotEmpty) ...[
            pw.SizedBox(height: compact ? 2.5 : (fullPage ? 6 : 3.5)),
            _infoQrStripPdf(
              data,
              qrSize: fullPage ? 52.0 : (compact ? 25.0 : 28.0),
              fs: fullPage ? 7.2 : (compact ? 4.8 : 5.4),
              showHeading: fullPage,
            ),
          ],

          // ── 6. Линия подписи на подробных листах (Полный А4 / 1/2 А4 / 2 копии А4) ──
          if (!compact) ...[
            pw.SizedBox(height: fullPage ? 8 : 3),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(
                  cashier.isNotEmpty
                      ? 'Кассир: ___________________ / $cashier /'
                      : 'Кассир: ___________________ / __________________ /',
                  style: pw.TextStyle(fontSize: fs - 0.8, color: _muted),
                ),
                pw.Text(
                  'М.П.',
                  style: pw.TextStyle(
                    fontSize: fs - 0.8,
                    fontWeight: pw.FontWeight.bold,
                    color: _muted,
                  ),
                ),
              ],
            ),
          ],

          // ── 7. Подвал с полными банковскими реквизитами ──
          if (bankLine.isNotEmpty) ...[
            pw.SizedBox(height: compact ? 2 : 3.5),
            pw.Container(
              padding: const pw.EdgeInsets.only(top: 2.5),
              decoration: const pw.BoxDecoration(
                border: pw.Border(
                  top: pw.BorderSide(color: _border, width: 0.4),
                ),
              ),
              child: pw.Text(
                bankLine,
                style: pw.TextStyle(fontSize: fs - 1.0, color: _muted),
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ─────────────────────────── Стандарт 2: Компактный (Эконом) ───────────────────────────

  static pw.Widget _compactReceiptBlock(
    ReceiptDataModel data, {
    required bool compact,
    required double qrSize,
    bool fullPage = false,
    String? copyBadge,
  }) {
    final fs = fullPage ? 9.4 : (compact ? 6.4 : 8.0);
    final titleFs = fullPage ? 12.2 : (compact ? 7.8 : 9.6);
    final hasPayment = data.totalPaid >= 0.005;
    final hasDebt = data.totalDebt >= 0.005;
    final ppd = data.effectivePaymentPeriodDisplay;
    final svcs = _visibleServices(data);
    final cashier = (data.cashierName ?? '').trim();
    final bankShort = <String>[
      if ((data.org['inn'] ?? '').isNotEmpty) 'ИНН ${data.org['inn']}',
      if ((data.org['bik'] ?? '').isNotEmpty) 'БИК ${data.org['bik']}',
      if ((data.org['account_number'] ?? '').isNotEmpty) 'Р/с ${data.org['account_number']}',
    ].join(' · ');

    return pw.Container(
      padding: pw.EdgeInsets.all(compact ? 5.5 : (fullPage ? 14.0 : 9.0)),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: _border, width: 0.7),
        borderRadius: pw.BorderRadius.circular(3.5),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          // Шапка в одну строку
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(
                child: pw.Text(
                  data.org['name']?.isNotEmpty == true
                      ? data.org['name']!
                      : 'Управляющая организация',
                  style: pw.TextStyle(
                    fontSize: titleFs,
                    fontWeight: pw.FontWeight.bold,
                    color: _ink,
                  ),
                ),
              ),
              pw.SizedBox(width: 6),
              pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.end,
                children: [
                  pw.Text(
                    '${hasPayment ? 'ЧЕК' : 'КВИТАНЦИЯ'} ${data.receiptNumber}',
                    style: pw.TextStyle(
                      fontSize: titleFs - 0.6,
                      fontWeight: pw.FontWeight.bold,
                      color: _ink,
                    ),
                  ),
                  pw.Text(
                    'от ${formatDateRu(data.paymentDate ?? data.periodDate)}'
                    '${copyBadge != null ? ' · $copyBadge' : ''}',
                    style: pw.TextStyle(fontSize: fs - 0.7, color: _muted),
                  ),
                ],
              ),
            ],
          ),
          if (data.isOfflinePending) ...[
            pw.SizedBox(height: 2.5),
            _offlineStampPdf(fs - 0.5),
          ],
          pw.SizedBox(height: compact ? 3 : 5),

          // Карточка абонента (сжатая)
          pw.Container(
            padding: pw.EdgeInsets.symmetric(
              horizontal: compact ? 4.5 : 7,
              vertical: compact ? 3 : 4.5,
            ),
            decoration: pw.BoxDecoration(
              color: _tintSoft,
              borderRadius: pw.BorderRadius.circular(2.5),
              border: pw.Border.all(color: _hairline, width: 0.5),
            ),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(
                  'Л/С ${data.accountNumber ?? '—'} · ${data.fio ?? '—'} (${data.periodLabel})',
                  style: pw.TextStyle(
                    fontSize: fs,
                    fontWeight: pw.FontWeight.bold,
                    color: _ink,
                  ),
                ),
                if ((data.address ?? '').isNotEmpty || cashier.isNotEmpty)
                  pw.Text(
                    [
                      if ((data.address ?? '').isNotEmpty) data.address!,
                      if (cashier.isNotEmpty) 'Кассир: $cashier',
                    ].join(' · '),
                    style: pw.TextStyle(fontSize: fs - 0.6, color: _muted),
                  ),
              ],
            ),
          ),
          pw.SizedBox(height: compact ? 4 : 6),

          // Главный итог крупно
          pw.Container(
            padding: pw.EdgeInsets.symmetric(
              horizontal: compact ? 6 : 9,
              vertical: compact ? 4 : 6,
            ),
            decoration: pw.BoxDecoration(
              color: hasDebt && !hasPayment ? _tintDebt : _tintMint,
              borderRadius: pw.BorderRadius.circular(3),
              border: pw.Border.all(
                color: hasDebt && !hasPayment ? _accentRed : _accentGreen,
                width: 0.7,
              ),
            ),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(
                  hasPayment
                      ? 'ОПЛАЧЕНО: ${formatRub(data.totalPaid)}'
                      : (hasDebt
                          ? 'К ОПЛАТЕ: ${formatRub(data.totalDebt)}'
                          : 'ЗАДОЛЖЕННОСТИ НЕТ (0,00 ₽)'),
                  style: pw.TextStyle(
                    fontSize: titleFs,
                    fontWeight: pw.FontWeight.bold,
                    color: hasDebt && !hasPayment ? _accentRed : _accentGreen,
                  ),
                ),
                if (!hasDebt)
                  pw.Text(
                    hasPayment ? 'ОПЛАЧЕНО · ДОЛГА НЕТ' : 'ДОЛГА НЕТ',
                    style: pw.TextStyle(
                      fontSize: fs - 0.4,
                      fontWeight: pw.FontWeight.bold,
                      color: _accentGreen,
                    ),
                  ),
              ],
            ),
          ),
          pw.SizedBox(height: compact ? 3.5 : 5.5),

          // Сводка сальдо в одну полосу (без громоздкой таблицы)
          _chargeInfo(svcs, fs),
          pw.Container(
            padding: pw.EdgeInsets.symmetric(
              horizontal: compact ? 4 : 6,
              vertical: compact ? 2.5 : 3.5,
            ),
            decoration: pw.BoxDecoration(
              border: pw.Border.all(color: _hairline, width: 0.5),
              borderRadius: pw.BorderRadius.circular(2),
            ),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(
                  'Долг на начало: ${formatRub(data.totalDebtStart)} · Начислено: ${formatRub(data.totalCharged)}'
                  '${data.totalRecalc.abs() >= 0.005 ? ' · Перерасчёт: ${formatRub(data.totalRecalc, showSign: true)}' : ''}'
                  ' · Оплачено: ${formatRub(data.totalPaid)}',
                  style: pw.TextStyle(fontSize: fs - 0.4, color: _ink),
                ),
                if (svcs.isNotEmpty)
                  pw.Padding(
                    padding: const pw.EdgeInsets.only(top: 1.5),
                    child: pw.Text(
                      '${data.targetedPayment ? 'По услуге' : 'Услуги'}: '
                      '${svcs.map((s) => '${s.label} (${formatMoneyNumber(s.paid >= 0.005 ? s.paid : s.debtEnd)} ₽)').join(', ')}',
                      style: pw.TextStyle(fontSize: fs - 0.6, color: _muted),
                    ),
                  ),
              ],
            ),
          ),
          pw.SizedBox(height: compact ? 4 : 6),

          // Период оплаты — ТОЛЬКО диапазон и переплата (без простыни на 20 строк!)
          pw.Expanded(
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Expanded(
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                    children: [
                      if (ppd != null)
                        _buildPeriodBreakdownPdf(
                          ppd,
                          fs: fs + 0.2,
                          compact: compact,
                          twoColumns: false,
                          thermal: false,
                          showMonthlyRows: false,
                        )
                      else if (data.paymentPeriodLines.isNotEmpty)
                        for (final l in data.paymentPeriodLines.take(2))
                          pw.Text(
                            '${l['label']} ${l['value']}'.trim(),
                            style: pw.TextStyle(fontSize: fs - 0.2, color: _ink),
                          ),
                      if (hasDebt &&
                          (data.debtBreakdown.isNotEmpty || data.debtPeriodLabel.isNotEmpty)) ...[
                        pw.SizedBox(height: compact ? 3 : 5),
                        _buildDebtBreakdownPdf(data, fs: fs, maxItems: compact ? 3 : 6),
                      ],
                      if (hasPayment && hasDebt && data.balanceAfterPayment != null) ...[
                        pw.SizedBox(height: 3),
                        pw.Text(
                          data.balanceAfterPayment!.label,
                          style: pw.TextStyle(
                            fontSize: fs,
                            fontWeight: pw.FontWeight.bold,
                            color: _accentRed,
                          ),
                        ),
                      ],
                      if (data.penaltiesTotal >= 0.005) ...[
                        pw.SizedBox(height: 2),
                        pw.Text(
                          'Пени (справочно): ${formatRub(data.penaltiesTotal)}',
                          style: pw.TextStyle(fontSize: fs - 0.6, color: _muted),
                        ),
                      ],
                    ],
                  ),
                ),
                if (hasDebt) ...[
                  pw.SizedBox(width: compact ? 5 : 8),
                  _qrSection(data, qrSize, fs - 0.8),
                ],
              ],
            ),
          ),

          if (data.effectiveInfoQrs.isNotEmpty) ...[
            pw.SizedBox(height: compact ? 2.5 : (fullPage ? 6 : 3.5)),
            _infoQrStripPdf(
              data,
              qrSize: fullPage ? 52.0 : (compact ? 25.0 : 28.0),
              fs: fullPage ? 7.2 : (compact ? 4.8 : 5.4),
              showHeading: fullPage,
            ),
          ],

          if (bankShort.isNotEmpty) ...[
            pw.SizedBox(height: 3),
            pw.Container(
              padding: const pw.EdgeInsets.only(top: 2),
              decoration: const pw.BoxDecoration(
                border: pw.Border(top: pw.BorderSide(color: _border, width: 0.4)),
              ),
              child: pw.Text(
                bankShort,
                style: pw.TextStyle(fontSize: fs - 1.0, color: _muted),
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ─────────────────── Стандарт 3: ЕПД (Приказ Минстроя РФ № 43/пр) ───────────────────

  static String _printFormula(ReceiptServiceLine s) {
    final method = s.summary.split(' · ').first;
    // В формуле разделённого помещения исходные кубометры общие, а в
    // многозонной формуле нет общего кВт·ч. Выводим также объём самого ЛС.
    final snapshot = s.breakdown;
    final zones = snapshot?['zones'];
    final volume = MeterNumber.tryParse(snapshot?['volume']?.toString());
    final showVolume = snapshot?['total_weight'] != null ||
        (zones is List && zones.length > 1);
    return [
      s.label,
      if (method.isNotEmpty) method,
      if (showVolume && volume != null)
        'На ЛС ${volume.toDisplayString()} ${snapshot?['unit'] ?? ''}',
      s.formula,
    ]
        .join(' · ')
        .replaceAll('→', '->');
  }

  /// На 4/6/8 секторах резервируем место под QR до раскладки таблицы.
  /// Длинная формула или новый вид услуги уменьшают свой блок, но не
  /// вытесняют платёжный код и не заходят на соседнюю квитанцию.
  static pw.Widget _epd43Sector(ReceiptDataModel data, double w, double h) {
    final small = h < 240;
    final fs = small ? 5.2 : 6.1;
    final services = _visibleServices(data);
    final width = w - 8;
    final topHeight = small ? 116.0 : (h * 0.47).clamp(128.0, 170.0);
    final qrWidth = small || w < 220 ? 77.0 : 90.0;
    final tableWidth = width - qrWidth - 4;
    final hasRecalc = services.any((s) => s.recalc.abs() >= 0.005);
    final closing = data.overpayment > 0 ? -data.overpayment : data.totalDebt;
    final balance = closing < 0
        ? 'Аванс ${formatRub(data.overpayment)}'
        : 'К оплате ${formatRub(data.totalDebt)}';

    pw.Widget fitted(double width, double height, List<pw.Widget> contents) =>
        pw.SizedBox(
          width: width,
          height: height,
          // У старых офлайн-документов нет расшифровки. Пустая колонка
          // имеет нулевую высоту и при масштабировании даёт 0/0 в PDF.
          child: contents.isEmpty ? null : pw.FittedBox(
            alignment: pw.Alignment.topLeft,
            fit: pw.BoxFit.scaleDown,
            child: pw.SizedBox(
              width: width,
              child: pw.Column(
                mainAxisSize: pw.MainAxisSize.min,
                crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                children: contents,
              ),
            ),
          ),
        );
    pw.Widget text(String value, {bool bold = false}) => pw.Text(
          value,
          style: pw.TextStyle(
            fontSize: bold ? fs + 0.5 : fs - 0.4,
            color: bold ? _accentBlue : _ink,
            fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
          ),
        );
    pw.TableRow row(List<String> cells, {bool bold = false}) => pw.TableRow(
          decoration: bold ? const pw.BoxDecoration(color: _tintHeader) : null,
          children: [
            for (final (i, cell) in cells.indexed)
              pw.SizedBox(
                height: fs + (small ? 2 : 3.5),
                child: _cell(cell, fs, fitSingleLine: true, bold: bold, padH: 1,
                    padV: small ? 0.55 : 1,
                    align: i == 0 ? pw.TextAlign.left : pw.TextAlign.right),
              ),
          ],
        );

    final details = <String>[
      for (final s in services)
        if (s.formula.isNotEmpty)
          _printFormula(s)
        else if (s.summary.isNotEmpty)
          '${s.label} · ${s.summary}',
    ];
    final bank = _bankFooterLine(data.org);
    return pw.Container(
      padding: const pw.EdgeInsets.all(3),
      decoration: pw.BoxDecoration(border: pw.Border.all(width: 0.5, color: _ink)),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            fitted(tableWidth, topHeight, [
              text('ЕПД · ${data.periodLabel} · ЛС ${data.accountNumber ?? '—'} · Локальная копия', bold: true),
              text('${data.fio ?? ''} · ${data.address ?? ''}'
                  '${data.area == null ? '' : ' · ${data.area} м²'}'),
              text('${data.org['name'] ?? ''} · ИНН ${data.org['inn'] ?? '—'}'),
              if (bank.isNotEmpty) text(bank),
              if (data.isOfflinePending) _offlineStampPdf(fs),
              pw.SizedBox(height: 1),
              pw.Table(
                border: pw.TableBorder.all(color: _tableBorder, width: 0.35),
                defaultColumnWidth: const pw.FlexColumnWidth(1),
                columnWidths: const {0: pw.FlexColumnWidth(1.7)},
                children: [
                  row(['Услуга', 'На начало', 'Начисл.', if (hasRecalc) 'Перерасч.', 'Оплата', 'Итого'], bold: true),
                  for (final s in services)
                    row([
                      s.label, formatMoneyNumber(s.debtStart), formatMoneyNumber(s.charged),
                      if (hasRecalc) formatMoneyNumber(s.recalc, showSign: true),
                      formatMoneyNumber(s.paid), formatMoneyNumber(s.debtEnd),
                    ]),
                  row([
                    'ИТОГО', formatMoneyNumber(data.totalDebtStart), formatMoneyNumber(data.totalCharged),
                    if (hasRecalc) formatMoneyNumber(data.totalRecalc, showSign: true),
                    formatMoneyNumber(data.totalPaid), formatMoneyNumber(closing),
                  ], bold: true),
                ],
              ),
              text(balance, bold: true),
            ]),
            pw.SizedBox(width: 4),
            fitted(qrWidth, topHeight, [
              if (data.totalDebt >= 0.005)
                _qrSection(data, small ? 62 : qrWidth - 15, fs - 0.3)
              else
                text('Задолженности нет', bold: true),
              if (data.effectiveInfoQrs.isNotEmpty)
                _infoQrStripPdf(data, qrSize: small ? 20 : 23, fs: 4.4),
            ]),
          ]),
          fitted(width, h - topHeight - 8, [
            if (details.isNotEmpty) text(details.join('\n')),
            if (!small)
              for (final s in services)
                if (s.readings.isNotEmpty)
                  text('${s.label} · ${s.readings.replaceAll('→', '->')}'),
          ]),
        ],
      ),
    );
  }

  static pw.Widget _epd43ReceiptBlock(
    ReceiptDataModel data, {
    required bool compact,
    required double qrSize,
    bool fullPage = false,
    String? copyBadge,
  }) {
    final fs = fullPage ? 8.8 : (compact ? 5.8 : 7.4);
    final titleFs = fullPage ? 10.8 : (compact ? 6.9 : 8.6);
    final svcs = _visibleServices(data);
    final hasRecalc = svcs.any((s) => s.recalc.abs() >= 0.005) ||
        data.totalRecalc.abs() >= 0.005;
    final tableFs = fullPage ? 7.8 : (compact ? 4.9 : 6.4);
    final padH = compact ? 1.8 : 3.0;
    final padV = compact ? 1.2 : 2.0;
    final hasPayment = data.totalPaid >= 0.005;
    final hasDebt = data.totalDebt >= 0.005;
    final ppd = data.effectivePaymentPeriodDisplay;
    final cashier = (data.cashierName ?? '').trim();
    final bankLine = _bankFooterLine(data.org);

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

    pw.Widget sectionHeader(String text) => pw.Container(
          padding: pw.EdgeInsets.symmetric(
            horizontal: compact ? 3.5 : 5.5,
            vertical: compact ? 1.2 : 2.0,
          ),
          decoration: pw.BoxDecoration(
            color: _tintPeriod,
            border: pw.Border.all(color: _accentBlue, width: 0.4),
          ),
          child: pw.Text(
            text,
            style: pw.TextStyle(
              fontSize: fs - 0.3,
              fontWeight: pw.FontWeight.bold,
              color: _accentBlue,
            ),
          ),
        );

    final colWidths = hasRecalc
        ? const <int, pw.TableColumnWidth>{
            0: pw.FlexColumnWidth(0.5),
            1: pw.FlexColumnWidth(2.1),
            2: pw.FlexColumnWidth(1.6),
            3: pw.FlexColumnWidth(1.6),
            4: pw.FlexColumnWidth(1.55),
            5: pw.FlexColumnWidth(1.55),
            6: pw.FlexColumnWidth(1.5),
          }
        : const <int, pw.TableColumnWidth>{
            0: pw.FlexColumnWidth(0.5),
            1: pw.FlexColumnWidth(2.3),
            2: pw.FlexColumnWidth(1.7),
            3: pw.FlexColumnWidth(1.7),
            4: pw.FlexColumnWidth(1.65),
            5: pw.FlexColumnWidth(1.6),
          };

    final itemCount = ppd?.items.length ?? 0;
    final useTwoColMonths = fullPage
        ? itemCount > 10
        : (compact ? itemCount > 4 : itemCount > 6);

    return pw.Container(
      padding: pw.EdgeInsets.all(compact ? 4.5 : (fullPage ? 11.0 : 7.5)),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: _ink, width: 0.7),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          // Официальная шапка ЕПД
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      'ПЛАТЁЖНЫЙ ДОКУМЕНТ ЗА ${data.periodLabel.toUpperCase()}',
                      style: pw.TextStyle(
                        fontSize: titleFs,
                        fontWeight: pw.FontWeight.bold,
                        color: _ink,
                      ),
                    ),
                    pw.Text(
                      'Примерная форма по Приказу Минстроя РФ от 26.01.2018 № 43/пр'
                      '${copyBadge != null ? ' · $copyBadge' : ''}',
                      style: pw.TextStyle(fontSize: fs - 1.0, color: _muted),
                    ),
                  ],
                ),
              ),
              pw.SizedBox(width: 6),
              pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.end,
                children: [
                  pw.Text(
                    '№ ${data.receiptNumber}',
                    style: pw.TextStyle(
                      fontSize: fs + 0.3,
                      fontWeight: pw.FontWeight.bold,
                      color: _ink,
                    ),
                  ),
                  pw.Text(
                    'от ${formatDateRu(data.paymentDate ?? data.periodDate)}',
                    style: pw.TextStyle(fontSize: fs - 0.6, color: _muted),
                  ),
                ],
              ),
            ],
          ),
          if (data.isOfflinePending) ...[
            pw.SizedBox(height: 2),
            _offlineStampPdf(fs - 0.5),
          ],
          pw.SizedBox(height: compact ? 2.5 : 4),

          // Раздел 1. Плательщик и Исполнитель (2 колонки)
          sectionHeader('Раздел 1. Сведения о плательщике и исполнителе услуг'),
          pw.Container(
            padding: pw.EdgeInsets.all(compact ? 3 : 5),
            decoration: pw.BoxDecoration(
              border: pw.Border(
                left: const pw.BorderSide(color: _border, width: 0.5),
                right: const pw.BorderSide(color: _border, width: 0.5),
                bottom: const pw.BorderSide(color: _border, width: 0.5),
              ),
            ),
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Expanded(
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(
                        'Исполнитель: ${data.org['name']?.isNotEmpty == true ? data.org['name']! : 'Управляющая организация'}',
                        style: pw.TextStyle(
                          fontSize: fs - 0.3,
                          fontWeight: pw.FontWeight.bold,
                          color: _ink,
                        ),
                      ),
                      if ((data.org['inn'] ?? '').isNotEmpty)
                        pw.Text(
                          'ИНН ${data.org['inn']}'
                          '${(data.org['kpp'] ?? '').isNotEmpty ? ' / КПП ${data.org['kpp']}' : ''}'
                          '${(data.org['phone'] ?? '').isNotEmpty ? ' · Тел: ${data.org['phone']}' : ''}',
                          style: pw.TextStyle(fontSize: fs - 0.8, color: _muted),
                        ),
                      if (bankLine.isNotEmpty)
                        pw.Text(
                          bankLine,
                          style: pw.TextStyle(fontSize: fs - 0.9, color: _muted),
                        ),
                    ],
                  ),
                ),
                pw.SizedBox(width: compact ? 4 : 8),
                pw.Expanded(
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(
                        'Плательщик: ${data.fio ?? '—'}',
                        style: pw.TextStyle(
                          fontSize: fs - 0.3,
                          fontWeight: pw.FontWeight.bold,
                          color: _ink,
                        ),
                      ),
                      pw.Text(
                        'Л/С: ${data.accountNumber ?? '—'}'
                        '${data.area != null && data.area! > 0 ? ' · Площадь: ${data.area!.toStringAsFixed(1)} м²' : ''}',
                        style: pw.TextStyle(fontSize: fs - 0.5, color: _ink),
                      ),
                      if ((data.address ?? '').isNotEmpty)
                        pw.Text(
                          'Адрес: ${data.address!}',
                          style: pw.TextStyle(fontSize: fs - 0.8, color: _muted),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          pw.SizedBox(height: compact ? 2.5 : 4.5),

          if (svcs.any((s) => s.readings.isNotEmpty)) ...[
            sectionHeader('Раздел 2. Показания приборов учёта'),
            _chargeInfo(svcs, fs, rates: false),
          ],
          sectionHeader('Раздел 3. Расчёт размера платы за содержание и коммунальные услуги'),
          _chargeInfo(svcs, fs, readings: false, formulas: fullPage),
          if (svcs.isNotEmpty)
            pw.Table(
              border: pw.TableBorder.all(color: _tableBorder, width: 0.7),
              columnWidths: colWidths,
              children: [
                pw.TableRow(
                  decoration: const pw.BoxDecoration(color: _tintHeader),
                  children: [
                    _cell('№', tableFs, bold: true, align: pw.TextAlign.center, padH: padH, padV: padV, fitSingleLine: true),
                    _cell('Вид услуги', tableFs, bold: true, padH: padH, padV: padV, fitSingleLine: true),
                    _cell('Долг на начало', tableFs, bold: true, align: pw.TextAlign.right, padH: padH, padV: padV, fitSingleLine: true),
                    _cell('Начислено', tableFs, bold: true, align: pw.TextAlign.right, padH: padH, padV: padV, fitSingleLine: true),
                    if (hasRecalc)
                      _cell('Перерасчёт', tableFs, bold: true, align: pw.TextAlign.right, padH: padH, padV: padV, fitSingleLine: true),
                    _cell('Оплачено', tableFs, bold: true, align: pw.TextAlign.right, padH: padH, padV: padV, fitSingleLine: true),
                    _cell('Итого', tableFs, bold: true, align: pw.TextAlign.right, padH: padH, padV: padV, fitSingleLine: true),
                  ],
                ),
                for (var idx = 0; idx < svcs.length; idx++)
                  pw.TableRow(
                    decoration: idx.isOdd ? const pw.BoxDecoration(color: _tintSoft) : null,
                    children: [
                      _cell('${idx + 1}', tableFs, align: pw.TextAlign.center, padH: padH, padV: padV),
                      _cell(svcs[idx].label, tableFs, padH: padH, padV: padV),
                      _cell(formatMoneyNumber(svcs[idx].debtStart), tableFs, align: pw.TextAlign.right, padH: padH, padV: padV),
                      _cell(formatMoneyNumber(svcs[idx].charged), tableFs, align: pw.TextAlign.right, padH: padH, padV: padV),
                      if (hasRecalc)
                        _cell(
                          svcs[idx].recalc.abs() >= 0.005
                              ? formatMoneyNumber(svcs[idx].recalc, showSign: true)
                              : '0,00',
                          tableFs,
                          align: pw.TextAlign.right,
                          padH: padH,
                          padV: padV,
                        ),
                      _cell(formatMoneyNumber(svcs[idx].paid), tableFs, align: pw.TextAlign.right, padH: padH, padV: padV),
                      _cell(formatMoneyNumber(svcs[idx].debtEnd), tableFs, align: pw.TextAlign.right, padH: padH, padV: padV),
                    ],
                  ),
                pw.TableRow(
                  decoration: const pw.BoxDecoration(color: _tintHeader),
                  children: [
                    _cell('', tableFs, padH: padH, padV: padV),
                    _cell('ИТОГО ПО РАЗДЕЛУ 3', tableFs, bold: true, padH: padH, padV: padV),
                    _cell(formatMoneyNumber(sumStart), tableFs, bold: true, align: pw.TextAlign.right, padH: padH, padV: padV),
                    _cell(formatMoneyNumber(sumCharged), tableFs, bold: true, align: pw.TextAlign.right, padH: padH, padV: padV),
                    if (hasRecalc)
                      _cell(
                        sumRecalc.abs() >= 0.005
                            ? formatMoneyNumber(sumRecalc, showSign: true)
                            : '0,00',
                        tableFs,
                        bold: true,
                        align: pw.TextAlign.right,
                        padH: padH,
                        padV: padV,
                      ),
                    _cell(formatMoneyNumber(sumPaid), tableFs, bold: true, align: pw.TextAlign.right, padH: padH, padV: padV),
                    _cell(formatMoneyNumber(sumEnd), tableFs, bold: true, align: pw.TextAlign.right, padH: padH, padV: padV),
                  ],
                ),
              ],
            ),
          pw.SizedBox(height: compact ? 2.5 : 4.5),

          sectionHeader('Раздел 4. Период оплаты, аванс и справочные сведения'),
          pw.SizedBox(height: compact ? 2 : 3.5),
          pw.Expanded(
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Expanded(
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                    children: [
                      pw.Row(
                        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                        children: [
                          pw.Text(
                            hasPayment
                                ? 'ИТОГО ОПЛАЧЕНО: ${formatRub(data.totalPaid)}'
                                : (hasDebt
                                    ? 'ИТОГО К ОПЛАТЕ: ${formatRub(data.totalDebt)}'
                                    : 'ЗАДОЛЖЕННОСТИ НЕТ (0,00 ₽)'),
                            style: pw.TextStyle(
                              fontSize: fs + 0.8,
                              fontWeight: pw.FontWeight.bold,
                              color: hasDebt && !hasPayment ? _accentRed : _ink,
                            ),
                          ),
                          if (!hasDebt)
                            pw.Text(
                              hasPayment ? 'ОПЛАЧЕНО · ДОЛГА НЕТ' : 'ДОЛГА НЕТ',
                              style: pw.TextStyle(
                                fontSize: fs - 0.4,
                                fontWeight: pw.FontWeight.bold,
                                color: _accentGreen,
                              ),
                            ),
                        ],
                      ),
                      pw.SizedBox(height: compact ? 2 : 3),
                      if (ppd != null)
                        _buildPeriodBreakdownPdf(
                          ppd,
                          fs: fs,
                          compact: compact,
                          twoColumns: useTwoColMonths,
                          thermal: false,
                        ),
                      if (hasDebt &&
                          (data.debtBreakdown.isNotEmpty || data.debtPeriodLabel.isNotEmpty)) ...[
                        pw.SizedBox(height: compact ? 2 : 3.5),
                        _buildDebtBreakdownPdf(data, fs: fs, maxItems: compact ? 4 : 8),
                      ],
                      if (hasPayment && hasDebt && data.balanceAfterPayment != null) ...[
                        pw.SizedBox(height: 2),
                        pw.Text(
                          data.balanceAfterPayment!.label,
                          style: pw.TextStyle(
                            fontSize: fs - 0.1,
                            fontWeight: pw.FontWeight.bold,
                            color: _accentRed,
                          ),
                        ),
                      ],
                      if (data.penaltiesTotal >= 0.005) ...[
                        pw.SizedBox(height: 1.5),
                        pw.Text(
                          'Неустойки/пени (справочно по ГИС ЖКХ): ${formatRub(data.penaltiesTotal)}',
                          style: pw.TextStyle(fontSize: fs - 0.6, color: _muted),
                        ),
                      ],
                    ],
                  ),
                ),
                if (hasDebt) ...[
                  pw.SizedBox(width: compact ? 5 : 8),
                  _qrSection(data, qrSize, fs - 0.8),
                ],
              ],
            ),
          ),

          if (data.effectiveInfoQrs.isNotEmpty) ...[
            pw.SizedBox(height: compact ? 2.0 : (fullPage ? 5 : 3.0)),
            _infoQrStripPdf(
              data,
              qrSize: fullPage ? 50.0 : (compact ? 24.0 : 28.0),
              fs: fullPage ? 7.0 : (compact ? 4.6 : 5.4),
              showHeading: fullPage,
            ),
          ],

          if (!compact) ...[
            pw.SizedBox(height: fullPage ? 6 : 2.5),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(
                  cashier.isNotEmpty
                      ? 'Исполнитель / Кассир: ________________ / $cashier /'
                      : 'Исполнитель / Кассир: ________________ / ________________ /',
                  style: pw.TextStyle(fontSize: fs - 0.7, color: _muted),
                ),
                pw.Text(
                  'М.П.',
                  style: pw.TextStyle(
                    fontSize: fs - 0.7,
                    fontWeight: pw.FontWeight.bold,
                    color: _muted,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  // ─────────────── Стандарт 4: ПД-4 (Банковская квитанция-извещение / ГОСТ) ───────────────

  static pw.Widget _pd4ReceiptBlock(
    ReceiptDataModel data, {
    required bool compact,
    required double qrSize,
    bool fullPage = false,
    String? copyBadge,
  }) {
    final fs = fullPage ? 8.8 : (compact ? 5.8 : 7.4);
    final hasPayment = data.totalPaid >= 0.005;
    final hasDebt = data.totalDebt >= 0.005;
    final ppd = data.effectivePaymentPeriodDisplay;
    final svcs = _visibleServices(data);
    final cashier = (data.cashierName ?? '').trim();
    final sumVal = hasPayment ? data.totalPaid : (hasDebt ? data.totalDebt : 0.0);

    pw.Widget fieldLine(String label, String value, {bool bold = false}) {
      return pw.Container(
        padding: pw.EdgeInsets.only(bottom: compact ? 1.5 : 2.5),
        margin: pw.EdgeInsets.only(bottom: compact ? 1.5 : 2.5),
        decoration: const pw.BoxDecoration(
          border: pw.Border(bottom: pw.BorderSide(color: _ink, width: 0.4)),
        ),
        child: pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.end,
          children: [
            pw.Text(
              '$label ',
              style: pw.TextStyle(fontSize: fs - 0.6, color: _muted),
            ),
            pw.Expanded(
              child: pw.Text(
                value.isEmpty ? '—' : value,
                style: pw.TextStyle(
                  fontSize: fs - 0.1,
                  fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
                  color: _ink,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final purposeParts = <String>[
      'Оплата ЖКУ (л/с ${data.accountNumber ?? '—'})',
      if (ppd != null && ppd.header.isNotEmpty) ppd.header else 'за ${data.periodLabel}',
    ];

    return pw.Container(
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: _ink, width: 0.8),
      ),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          // Классическая левая колонка ПД-4: «ИЗВЕЩЕНИЕ / КВИТАНЦИЯ» + «Кассир»
          pw.Container(
            width: compact ? 38 : (fullPage ? 74 : 58),
            padding: pw.EdgeInsets.symmetric(
              horizontal: compact ? 2.5 : 5,
              vertical: compact ? 4 : 8,
            ),
            decoration: const pw.BoxDecoration(
              color: _tintSoft,
              border: pw.Border(right: pw.BorderSide(color: _ink, width: 0.7)),
            ),
            child: pw.Column(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              crossAxisAlignment: pw.CrossAxisAlignment.center,
              children: [
                pw.Column(
                  children: [
                    pw.Text(
                      hasPayment ? 'КВИТАНЦИЯ' : 'ИЗВЕЩЕНИЕ',
                      textAlign: pw.TextAlign.center,
                      style: pw.TextStyle(
                        fontSize: compact ? 5.6 : (fullPage ? 8.8 : 7.4),
                        fontWeight: pw.FontWeight.bold,
                        color: _ink,
                      ),
                    ),
                    pw.SizedBox(height: 2),
                    pw.Text(
                      'Форма ПД-4',
                      textAlign: pw.TextAlign.center,
                      style: pw.TextStyle(fontSize: fs - 1.1, color: _muted),
                    ),
                    if (copyBadge != null) ...[
                      pw.SizedBox(height: 3),
                      pw.Text(
                        copyBadge,
                        textAlign: pw.TextAlign.center,
                        style: pw.TextStyle(
                          fontSize: fs - 1.4,
                          fontWeight: pw.FontWeight.bold,
                          color: _accentBlue,
                        ),
                      ),
                    ],
                  ],
                ),
                pw.Column(
                  children: [
                    pw.Text(
                      'Кассир',
                      style: pw.TextStyle(
                        fontSize: compact ? 5.8 : (fullPage ? 8.6 : 7.4),
                        fontWeight: pw.FontWeight.bold,
                        color: _ink,
                      ),
                    ),
                    if (cashier.isNotEmpty)
                      pw.Padding(
                        padding: const pw.EdgeInsets.only(top: 2),
                        child: pw.Text(
                          cashier,
                          textAlign: pw.TextAlign.center,
                          style: pw.TextStyle(fontSize: fs - 1.3, color: _muted),
                        ),
                      ),
                    pw.SizedBox(height: compact ? 4 : 10),
                    pw.Text(
                      'М.П.',
                      style: pw.TextStyle(fontSize: fs - 1.0, color: _muted),
                    ),
                  ],
                ),
              ],
            ),
          ),

          // Правая основная сетка ПД-4
          pw.Expanded(
            child: pw.Padding(
              padding: pw.EdgeInsets.all(compact ? 4.5 : (fullPage ? 10 : 7)),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                children: [
                  pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text(
                        '№ ${data.receiptNumber} от ${formatDateRu(data.paymentDate ?? data.periodDate)}',
                        style: pw.TextStyle(
                          fontSize: fs - 0.3,
                          fontWeight: pw.FontWeight.bold,
                          color: _ink,
                        ),
                      ),
                      pw.Text(
                        'ГОСТ Р 56042-2014',
                        style: pw.TextStyle(fontSize: fs - 0.9, color: _muted),
                      ),
                    ],
                  ),
                  if (data.isOfflinePending) ...[
                    pw.SizedBox(height: 2),
                    _offlineStampPdf(fs - 0.6),
                  ],
                  pw.SizedBox(height: compact ? 2 : 3.5),

                  // Реквизиты получателя
                  fieldLine(
                    'Получатель платежа:',
                    data.org['name']?.isNotEmpty == true
                        ? data.org['name']!
                        : 'Управляющая организация',
                    bold: true,
                  ),
                  pw.Row(
                    children: [
                      pw.Expanded(
                        flex: 3,
                        child: fieldLine('ИНН:', data.org['inn'] ?? ''),
                      ),
                      pw.SizedBox(width: 4),
                      pw.Expanded(
                        flex: 2,
                        child: fieldLine('КПП:', data.org['kpp'] ?? ''),
                      ),
                      pw.SizedBox(width: 4),
                      pw.Expanded(
                        flex: 5,
                        child: fieldLine('Р/с:', data.org['account_number'] ?? ''),
                      ),
                    ],
                  ),
                  pw.Row(
                    children: [
                      pw.Expanded(
                        flex: 4,
                        child: fieldLine('Банк:', data.org['bank_name'] ?? ''),
                      ),
                      pw.SizedBox(width: 4),
                      pw.Expanded(
                        flex: 2,
                        child: fieldLine('БИК:', data.org['bik'] ?? ''),
                      ),
                      pw.SizedBox(width: 4),
                      pw.Expanded(
                        flex: 4,
                        child: fieldLine('К/с:', data.org['corr_account'] ?? ''),
                      ),
                    ],
                  ),

                  // Данные плательщика и назначение
                  pw.Row(
                    children: [
                      pw.Expanded(
                        flex: 6,
                        child: fieldLine('Ф.И.О. плательщика:', data.fio ?? '—', bold: true),
                      ),
                      pw.SizedBox(width: 4),
                      pw.Expanded(
                        flex: 4,
                        child: fieldLine('Л/С:', data.accountNumber ?? '—', bold: true),
                      ),
                    ],
                  ),
                  fieldLine('Адрес:', data.address ?? '—'),
                  fieldLine('Назначение платежа:', purposeParts.join(' · '), bold: true),

                  pw.SizedBox(height: compact ? 2 : 4),
                  pw.Expanded(
                    child: pw.Row(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Expanded(
                          child: pw.Column(
                            crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                            children: [
                              // Блок суммы платежа
                              pw.Container(
                                padding: pw.EdgeInsets.symmetric(
                                  horizontal: compact ? 4 : 6,
                                  vertical: compact ? 2.5 : 4,
                                ),
                                decoration: pw.BoxDecoration(
                                  color: _tintSoft,
                                  border: pw.Border.all(color: _ink, width: 0.5),
                                ),
                                child: pw.Row(
                                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                                  children: [
                                    pw.Text(
                                      hasPayment
                                          ? 'СУММА ОПЛАТЫ:'
                                          : (hasDebt ? 'СУММА К ОПЛАТЕ:' : 'ЗАДОЛЖЕННОСТЬ:'),
                                      style: pw.TextStyle(
                                        fontSize: fs,
                                        fontWeight: pw.FontWeight.bold,
                                        color: _ink,
                                      ),
                                    ),
                                    pw.Text(
                                      formatRub(sumVal),
                                      style: pw.TextStyle(
                                        fontSize: fs + 1.0,
                                        fontWeight: pw.FontWeight.bold,
                                        color: hasDebt && !hasPayment ? _accentRed : _accentGreen,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (!hasDebt) ...[
                                pw.SizedBox(height: 1.5),
                                pw.Align(
                                  alignment: pw.Alignment.centerRight,
                                  child: pw.Container(
                                    padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                                    decoration: pw.BoxDecoration(
                                      color: _tintMint,
                                      borderRadius: pw.BorderRadius.circular(2),
                                      border: pw.Border.all(color: _accentGreen, width: 0.5),
                                    ),
                                    child: pw.Text(
                                      hasPayment ? 'ОПЛАЧЕНО · ДОЛГА НЕТ' : 'ДОЛГА НЕТ',
                                      style: pw.TextStyle(
                                        fontSize: fs - 0.8,
                                        fontWeight: pw.FontWeight.bold,
                                        color: _accentGreen,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                              if (svcs.isNotEmpty) ...[
                                pw.SizedBox(height: compact ? 2 : 3),
                                _chargeInfo(svcs, fs),
                                pw.Text(
                                  'Услуги: ${svcs.map((s) => '${s.label} — ${formatMoneyNumber(s.paid >= 0.005 ? s.paid : s.debtEnd)} ₽').join('; ')}',
                                  style: pw.TextStyle(fontSize: fs - 0.7, color: _muted),
                                ),
                              ],
                              if (ppd != null && ppd.hasOverpayment) ...[
                                pw.SizedBox(height: compact ? 2 : 3),
                                pw.Text(
                                  ppd.overpaymentText!,
                                  style: pw.TextStyle(
                                    fontSize: fs - 0.3,
                                    fontWeight: pw.FontWeight.bold,
                                    color: _accentGreen,
                                  ),
                                ),
                              ],
                              if (hasDebt &&
                                  (data.debtBreakdown.isNotEmpty ||
                                      data.debtPeriodLabel.isNotEmpty)) ...[
                                pw.SizedBox(height: compact ? 2 : 3),
                                _buildDebtBreakdownPdf(data, fs: fs - 0.2, maxItems: compact ? 3 : 6),
                              ],
                              if (hasPayment && hasDebt && data.balanceAfterPayment != null) ...[
                                pw.SizedBox(height: 2),
                                pw.Text(
                                  data.balanceAfterPayment!.label,
                                  style: pw.TextStyle(
                                    fontSize: fs - 0.3,
                                    fontWeight: pw.FontWeight.bold,
                                    color: _accentRed,
                                  ),
                                ),
                              ],
                              if (data.penaltiesTotal >= 0.005)
                                pw.Text(
                                  'Пени (справочно): ${formatRub(data.penaltiesTotal)}',
                                  style: pw.TextStyle(fontSize: fs - 0.7, color: _muted),
                                ),
                            ],
                          ),
                        ),
                        if (hasDebt) ...[
                          pw.SizedBox(width: compact ? 4 : 7),
                          _qrSection(data, compact ? qrSize - 6 : qrSize, fs - 0.9),
                        ],
                      ],
                    ),
                  ),

                  if (data.effectiveInfoQrs.isNotEmpty) ...[
                    pw.SizedBox(height: compact ? 2.0 : (fullPage ? 5 : 3.0)),
                    _infoQrStripPdf(
                      data,
                      qrSize: fullPage ? 48.0 : (compact ? 25.0 : 34.0),
                      fs: fullPage ? 6.8 : (compact ? 4.5 : 5.6),
                      showHeading: fullPage,
                    ),
                    pw.SizedBox(height: compact ? 1.5 : 3.0),
                  ],

                  // Подпись плательщика по стандарту ПД-4
                  if (!compact)
                    pw.Padding(
                      padding: const pw.EdgeInsets.only(bottom: 2),
                      child: pw.Text(
                        'С условиями приёма указанной в платёжном документе суммы ознакомлен и согласен.',
                        style: pw.TextStyle(fontSize: fs - 1.2, color: _muted),
                      ),
                    ),
                  pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text(
                        'Подпись плательщика ______________',
                        style: pw.TextStyle(fontSize: fs - 0.6, color: _ink),
                      ),
                      pw.Text(
                        'Дата: ${formatDateRu(data.paymentDate ?? data.periodDate)}',
                        style: pw.TextStyle(fontSize: fs - 0.6, color: _ink),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ─────────────── Стандарт 5: Кассовый чек (54-ФЗ / БСО) ───────────────

  static pw.Widget _kkt54ReceiptBlock(
    ReceiptDataModel data, {
    required bool compact,
    required double qrSize,
    bool fullPage = false,
    String? copyBadge,
  }) {
    final fs = fullPage ? 9.0 : (compact ? 6.0 : 7.6);
    final titleFs = fullPage ? 11.4 : (compact ? 7.3 : 9.0);
    final hasPayment = data.totalPaid >= 0.005;
    final hasDebt = data.totalDebt >= 0.005;
    final ppd = data.effectivePaymentPeriodDisplay;
    final svcs = _visibleServices(data);
    final cashier = (data.cashierName ?? '').trim();
    final mainSum = hasPayment ? data.totalPaid : (hasDebt ? data.totalDebt : 0.0);
    final itemCount = ppd?.items.length ?? 0;
    final useTwoColMonths = fullPage
        ? itemCount > 12
        : (compact ? itemCount > 4 : itemCount > 6);
    final dashWidth = fullPage ? 440.0 : (compact ? 220.0 : 420.0);

    return pw.Container(
      padding: pw.EdgeInsets.all(compact ? 5.0 : (fullPage ? 12.0 : 8.5)),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: _ink, width: 0.7),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          // Заголовок чека ККТ / БСО
          pw.Text(
            (data.org['name']?.isNotEmpty == true
                    ? data.org['name']!
                    : 'Управляющая организация')
                .toUpperCase(),
            textAlign: pw.TextAlign.center,
            style: pw.TextStyle(
              fontSize: titleFs,
              fontWeight: pw.FontWeight.bold,
              color: _ink,
            ),
          ),
          if ((data.org['inn'] ?? '').isNotEmpty)
            pw.Text(
              'ИНН ${data.org['inn']}'
              '${(data.org['kpp'] ?? '').isNotEmpty ? ' · КПП ${data.org['kpp']}' : ''}'
              '${(data.org['phone'] ?? '').isNotEmpty ? ' · Тел. ${data.org['phone']}' : ''}',
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(fontSize: fs - 0.8, color: _muted),
            ),
          pw.SizedBox(height: 2.5),
          _dashedHorizontal(dashWidth),
          pw.SizedBox(height: 2.5),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                hasPayment ? 'КАССОВЫЙ ЧЕК / ПРИХОД' : 'СЧЁТ-КВИТАНЦИЯ / К ОПЛАТЕ',
                style: pw.TextStyle(
                  fontSize: fs + 0.3,
                  fontWeight: pw.FontWeight.bold,
                  color: _ink,
                ),
              ),
              pw.Text(
                '№ ${data.receiptNumber} · ${formatDateRu(data.paymentDate ?? data.periodDate)}',
                style: pw.TextStyle(fontSize: fs - 0.3, color: _ink),
              ),
            ],
          ),
          if (copyBadge != null)
            pw.Text(
              copyBadge,
              style: pw.TextStyle(
                fontSize: fs - 0.8,
                fontWeight: pw.FontWeight.bold,
                color: _muted,
              ),
            ),
          if (data.isOfflinePending) ...[
            pw.SizedBox(height: 2),
            _offlineStampPdf(fs - 0.5),
          ],
          pw.SizedBox(height: 2),
          pw.Text(
            'АБОНЕНТ: Л/С ${data.accountNumber ?? '—'} · ${data.fio ?? '—'}',
            style: pw.TextStyle(
              fontSize: fs - 0.1,
              fontWeight: pw.FontWeight.bold,
              color: _ink,
            ),
          ),
          if ((data.address ?? '').isNotEmpty || cashier.isNotEmpty)
            pw.Text(
              [
                if ((data.address ?? '').isNotEmpty) 'АДРЕС: ${data.address!}',
                if (cashier.isNotEmpty) 'КАССИР: $cashier',
              ].join(' · '),
              style: pw.TextStyle(fontSize: fs - 0.6, color: _muted),
            ),
          pw.SizedBox(height: 2.5),
          _dashedHorizontal(dashWidth),
          pw.SizedBox(height: 2.5),

          // Позиции чека в формате ст. 4.7 54-ФЗ (все услуги без обрезки)
          for (var idx = 0; idx < svcs.length; idx++) ...[
            () {
              final s = svcs[idx];
              final lineAmt = hasPayment ? s.paid : s.debtEnd;
              return pw.Padding(
                padding: pw.EdgeInsets.only(bottom: compact ? 1.5 : 2.5),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                  children: [
                    pw.Row(
                      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                      children: [
                        pw.Expanded(
                          child: pw.Text(
                            '${idx + 1}. ${s.label}',
                            style: pw.TextStyle(
                              fontSize: fs - 0.1,
                              fontWeight: pw.FontWeight.bold,
                              color: _ink,
                            ),
                          ),
                        ),
                        pw.Text(
                          '= ${formatRub(lineAmt)}',
                          style: pw.TextStyle(
                            fontSize: fs - 0.1,
                            fontWeight: pw.FontWeight.bold,
                            color: _ink,
                          ),
                        ),
                      ],
                    ),
                    pw.Text(
                      '   1.000 x ${formatMoneyNumber(lineAmt)} · Начислено: ${formatMoneyNumber(s.charged)} · БЕЗ НДС',
                      style: pw.TextStyle(fontSize: fs - 0.9, color: _muted),
                    ),
                  ],
                ),
              );
            }(),
          ],

          _dashedHorizontal(dashWidth),
          pw.SizedBox(height: 2.5),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                hasPayment ? 'ИТОГ (ПРИХОД)' : 'ИТОГ К ОПЛАТЕ',
                style: pw.TextStyle(
                  fontSize: titleFs,
                  fontWeight: pw.FontWeight.bold,
                  color: _ink,
                ),
              ),
              pw.Text(
                '= ${formatRub(mainSum)}',
                style: pw.TextStyle(
                  fontSize: titleFs,
                  fontWeight: pw.FontWeight.bold,
                  color: hasDebt && !hasPayment ? _accentRed : _accentGreen,
                ),
              ),
            ],
          ),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                'СУММА БЕЗ НДС',
                style: pw.TextStyle(fontSize: fs - 0.6, color: _muted),
              ),
              pw.Text(
                formatRub(mainSum),
                style: pw.TextStyle(fontSize: fs - 0.6, color: _muted),
              ),
            ],
          ),
          if (!hasDebt) ...[
            pw.SizedBox(height: 2),
            pw.Container(
              padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 1.5),
              decoration: pw.BoxDecoration(
                color: _tintMint,
                borderRadius: pw.BorderRadius.circular(2),
                border: pw.Border.all(color: _accentGreen, width: 0.5),
              ),
              child: pw.Text(
                hasPayment ? 'ОПЛАЧЕНО · ДОЛГА НЕТ' : 'ДОЛГА НЕТ',
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(
                  fontSize: fs - 0.4,
                  fontWeight: pw.FontWeight.bold,
                  color: _accentGreen,
                ),
              ),
            ),
          ],
          pw.SizedBox(height: 2.5),
          _dashedHorizontal(dashWidth),
          pw.SizedBox(height: 3),

          // Период оплаты + остаток долга + QR
          pw.Expanded(
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Expanded(
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                    children: [
                      if (ppd != null)
                        _buildPeriodBreakdownPdf(
                          ppd,
                          fs: fs,
                          compact: compact,
                          twoColumns: useTwoColMonths,
                          thermal: false,
                        ),
                      if (hasDebt &&
                          (data.debtBreakdown.isNotEmpty || data.debtPeriodLabel.isNotEmpty)) ...[
                        pw.SizedBox(height: compact ? 2 : 3.5),
                        _buildDebtBreakdownPdf(data, fs: fs, maxItems: compact ? 3 : 6),
                      ],
                      if (hasPayment && hasDebt && data.balanceAfterPayment != null) ...[
                        pw.SizedBox(height: 2),
                        pw.Text(
                          data.balanceAfterPayment!.label,
                          style: pw.TextStyle(
                            fontSize: fs - 0.1,
                            fontWeight: pw.FontWeight.bold,
                            color: _accentRed,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (hasDebt) ...[
                  pw.SizedBox(width: compact ? 5 : 8),
                  _qrSection(data, qrSize, fs - 0.8),
                ],
              ],
            ),
          ),

          if (data.effectiveInfoQrs.isNotEmpty) ...[
            pw.SizedBox(height: compact ? 2.0 : (fullPage ? 5 : 3.0)),
            _infoQrStripPdf(
              data,
              qrSize: fullPage ? 50.0 : (compact ? 24.0 : 28.0),
              fs: fullPage ? 7.0 : (compact ? 4.6 : 5.4),
              showHeading: fullPage,
            ),
            pw.SizedBox(height: 2),
          ],

          _dashedHorizontal(dashWidth),
          pw.SizedBox(height: 2),
          pw.Text(
            'СПАСИБО ЗА СВОЕВРЕМЕННУЮ ОПЛАТУ!',
            textAlign: pw.TextAlign.center,
            style: pw.TextStyle(
              fontSize: fs - 0.7,
              fontWeight: pw.FontWeight.bold,
              color: _muted,
            ),
          ),
        ],
      ),
    );
  }

  /// Единый визуальный блок «Период оплаты» + помесячный список + остаток переплаты.
  static pw.Widget _buildPeriodBreakdownPdf(
    PaymentPeriodDisplay ppd, {
    required double fs,
    required bool compact,
    required bool twoColumns,
    required bool thermal,
    bool showMonthlyRows = true,
    int? maxItems,
  }) {
    final allItems = ppd.items;
    final veryDense = !thermal && compact && allItems.length > 14;
    final effectiveTwoCols = twoColumns || (!thermal && allItems.length > (compact ? 6 : 9));
    final rowFs = thermal
        ? (fs - 0.4)
        : (compact
            ? (veryDense ? (fs - 1.1) : (effectiveTwoCols ? (fs - 0.8) : (fs - 0.4)))
            : (effectiveTwoCols ? (fs - 0.6) : (fs - 0.3)));
    final rowPadV = veryDense ? 0.5 : (compact ? 0.9 : 1.4);

    pw.Widget monthRow(PaymentPeriodDisplayItem item) {
      final tag = item.isAdvance
          ? ' (авансом)'
          : (item.status == 'partial' && item.remaining >= 0.005
              ? ' (остаток ${formatRub(item.remaining)})'
              : (item.status == 'registry'
                  ? ''
                  : (item.note.isNotEmpty ? ' (${item.note})' : '')));
      return pw.Container(
        padding: pw.EdgeInsets.symmetric(vertical: rowPadV),
        decoration: const pw.BoxDecoration(
          border: pw.Border(
            bottom: pw.BorderSide(color: _hairline, width: 0.3),
          ),
        ),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          crossAxisAlignment: pw.CrossAxisAlignment.center,
          children: [
            pw.Expanded(
              child: pw.RichText(
                text: pw.TextSpan(
                  children: [
                    pw.TextSpan(
                      text: item.displayLabel,
                      style: pw.TextStyle(
                        fontSize: rowFs,
                        fontWeight: item.isAdvance
                            ? pw.FontWeight.bold
                            : pw.FontWeight.normal,
                        color: _ink,
                      ),
                    ),
                    if (tag.isNotEmpty)
                      pw.TextSpan(
                        text: tag,
                        style: pw.TextStyle(
                          fontSize: rowFs - 0.3,
                          fontWeight: item.isAdvance
                              ? pw.FontWeight.bold
                              : pw.FontWeight.normal,
                          color: item.isAdvance ? _accentGreen : _muted,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            pw.SizedBox(width: 4),
            pw.Text(
              formatRub(item.amount),
              style: pw.TextStyle(
                fontSize: rowFs,
                fontWeight: pw.FontWeight.bold,
                color: _ink,
              ),
            ),
          ],
        ),
      );
    }

    final items = (maxItems != null && allItems.length > maxItems)
        ? allItems.take(maxItems).toList()
        : allItems;
    final hiddenCount = allItems.length - items.length;
    pw.Widget? listWidget;
    if (showMonthlyRows && items.isNotEmpty) {
      if (effectiveTwoCols) {
        final half = (items.length + 1) ~/ 2;
        final left = items.sublist(0, half);
        final right = items.sublist(half);
        listWidget = pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Expanded(
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                    children: [for (final it in left) monthRow(it)],
                  ),
                ),
                pw.SizedBox(width: compact ? 6 : 10),
                pw.Expanded(
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                    children: [for (final it in right) monthRow(it)],
                  ),
                ),
              ],
            ),
            if (hiddenCount > 0)
              pw.Padding(
                padding: const pw.EdgeInsets.only(top: 1.5),
                child: pw.Text(
                  '…и ещё $hiddenCount мес. (всего ${allItems.length} мес.)',
                  style: pw.TextStyle(fontSize: rowFs - 0.3, color: _muted),
                ),
              ),
          ],
        );
      } else {
        listWidget = pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            for (final it in items) monthRow(it),
            if (hiddenCount > 0)
              pw.Padding(
                padding: const pw.EdgeInsets.only(top: 1.5),
                child: pw.Text(
                  '…и ещё $hiddenCount мес. (всего ${allItems.length} мес.)',
                  style: pw.TextStyle(fontSize: rowFs - 0.3, color: _muted),
                ),
              ),
          ],
        );
      }
    } else if (!showMonthlyRows && allItems.isNotEmpty) {
      final advCount = allItems.where((e) => e.isAdvance).length;
      listWidget = pw.Text(
        'Закрыто периодов: ${allItems.length} мес.'
        '${advCount > 0 ? ' (в т.ч. авансом: $advCount мес.)' : ''}',
        style: pw.TextStyle(fontSize: fs - 0.4, color: _muted),
      );
    }

    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
      children: [
        if (ppd.header.isNotEmpty)
          pw.Container(
            padding: pw.EdgeInsets.symmetric(
              horizontal: compact ? 4 : 6,
              vertical: compact ? 2 : 3,
            ),
            decoration: const pw.BoxDecoration(
              color: _tintPeriod,
              border: pw.Border(
                left: pw.BorderSide(color: _accentBlue, width: 1.8),
              ),
            ),
            child: pw.RichText(
              text: pw.TextSpan(
                children: [
                  pw.TextSpan(
                    text: 'Период оплаты: ',
                    style: pw.TextStyle(
                      fontSize: fs - 0.1,
                      fontWeight: pw.FontWeight.bold,
                      color: _accentBlue,
                    ),
                  ),
                  pw.TextSpan(
                    text: ppd.header,
                    style: pw.TextStyle(
                      fontSize: fs - 0.1,
                      fontWeight: pw.FontWeight.bold,
                      color: _ink,
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (listWidget != null) ...[
          pw.SizedBox(height: compact ? 2 : 3),
          listWidget,
        ],
        if (ppd.hasOverpayment) ...[
          pw.SizedBox(height: compact ? 2.5 : 4),
          pw.Container(
            padding: pw.EdgeInsets.symmetric(
              horizontal: compact ? 4 : 6,
              vertical: compact ? 2 : 3,
            ),
            decoration: pw.BoxDecoration(
              color: _tintMint,
              borderRadius: pw.BorderRadius.circular(2),
              border: pw.Border.all(color: _accentGreen, width: 0.5),
            ),
            child: pw.Text(
              ppd.overpaymentText!,
              style: pw.TextStyle(
                fontSize: fs - 0.2,
                fontWeight: pw.FontWeight.bold,
                color: _accentGreen,
              ),
            ),
          ),
        ],
      ],
    );
  }

  static pw.Widget _buildDebtBreakdownPdf(
    ReceiptDataModel data, {
    required double fs,
    required int maxItems,
  }) {
    final isServiceDebt = data.debtBreakdown.isNotEmpty &&
        data.debtBreakdown.every((b) => b.kind == 'service');
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
      children: [
        pw.Text(
          isServiceDebt ? 'Задолженность по услугам:' : 'Задолженность за периоды:',
          style: pw.TextStyle(
            fontSize: fs - 0.2,
            fontWeight: pw.FontWeight.bold,
            color: _accentRed,
          ),
        ),
        if (data.debtBreakdown.isNotEmpty) ...[
          for (final b in data.debtBreakdown.take(maxItems))
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Expanded(
                  child: pw.Text(
                    '• ${b.displayLabel}${b.kind == 'period' && !b.isFullPeriod ? ' (остаток)' : ''}',
                    style: pw.TextStyle(fontSize: fs - 0.4, color: _ink),
                  ),
                ),
                pw.SizedBox(width: 4),
                pw.Text(
                  formatRub(b.amount),
                  style: pw.TextStyle(
                    fontSize: fs - 0.4,
                    fontWeight: pw.FontWeight.bold,
                    color: _accentRed,
                  ),
                ),
              ],
            ),
          if (data.debtBreakdown.length > maxItems)
            pw.Text(
              '…и ещё ${data.debtBreakdown.length - maxItems} пер.',
              style: pw.TextStyle(fontSize: fs - 0.5, color: _muted),
            ),
        ] else
          pw.Text(
            data.debtPeriodLabel,
            style: pw.TextStyle(fontSize: fs - 0.4, color: _ink),
          ),
      ],
    );
  }

  static pw.Widget _qrSection(ReceiptDataModel data, double size, double fs) {
    if (data.totalDebt >= 0.005) {
      Uint8List? qrBytes;
      if (data.qrBytesBase64 != null && data.qrBytesBase64!.trim().isNotEmpty) {
        try {
          final decoded = base64Decode(data.qrBytesBase64!.trim());
          if (decoded.isNotEmpty) qrBytes = decoded;
        } catch (_) {}
      }
      if (qrBytes == null &&
          data.qrString != null &&
          data.qrString!.trim().isNotEmpty &&
          !data.qrString!.startsWith('ST00011')) {
        qrBytes = Uint8List.fromList(utf8.encode(data.qrString!.trim()));
      }
      if (qrBytes != null && qrBytes.isNotEmpty) {
        try {
          return pw.Column(
            mainAxisSize: pw.MainAxisSize.min,
            children: [
              pw.Container(
                padding: const pw.EdgeInsets.all(2.5),
                decoration: pw.BoxDecoration(
                  border: pw.Border.all(color: _border, width: 0.4),
                  borderRadius: pw.BorderRadius.circular(2),
                ),
                child: pdfQrCode(qrBytes, size: size),
              ),
              pw.SizedBox(height: 2.5),
              pw.Text(
                '${data.totalPaid >= 0.005 ? 'Остаток' : 'К оплате'}: ${formatRub(data.totalDebt)}',
                style: pw.TextStyle(
                  fontSize: fs,
                  fontWeight: pw.FontWeight.bold,
                  color: _ink,
                ),
              ),
            ],
          );
        } catch (_) {}
      } else if (data.qrString != null && data.qrString!.trim().isNotEmpty) {
        try {
          return pw.Column(
            mainAxisSize: pw.MainAxisSize.min,
            children: [
              pw.Container(
                padding: const pw.EdgeInsets.all(2.5),
                decoration: pw.BoxDecoration(
                  border: pw.Border.all(color: _border, width: 0.4),
                  borderRadius: pw.BorderRadius.circular(2),
                ),
                child: pdfUrlQrCode(data.qrString!.trim(), size: size),
              ),
              pw.SizedBox(height: 2.5),
              pw.Text(
                '${data.totalPaid >= 0.005 ? 'Остаток' : 'К оплате'}: ${formatRub(data.totalDebt)}',
                style: pw.TextStyle(
                  fontSize: fs,
                  fontWeight: pw.FontWeight.bold,
                  color: _ink,
                ),
              ),
            ],
          );
        } catch (_) {}
      }
    }
    final note = data.totalDebt < 0.005
        ? (data.totalPaid >= 0.005 ? 'ОПЛАЧЕНО\nДолга нет' : 'ЗАДОЛЖЕННОСТИ\nНЕТ')
        : (data.qrError ?? 'QR недоступен');
    return pw.Container(
      width: size,
      padding: const pw.EdgeInsets.all(4),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: _border, width: 0.4),
      ),
      child: pw.Text(
        note,
        textAlign: pw.TextAlign.center,
        style: pw.TextStyle(fontSize: fs, color: _muted),
      ),
    );
  }

  /// Полоса из до 3 информационных QR-кодов (Кабинет жильца, Канал УК, Реквизиты УК).
  /// Отображается ВСЕГДА — независимо от наличия задолженности.
  static pw.Widget _infoQrStripPdf(
    ReceiptDataModel data, {
    required double qrSize,
    required double fs,
    bool thermal = false,
    bool showHeading = false,
  }) {
    final items = data.effectiveInfoQrs
        .where((e) => e.url.trim().isNotEmpty)
        .take(3)
        .toList();
    if (items.isEmpty) return pw.SizedBox.shrink();

    final compactQr = qrSize <= 42.0;
    final labelFs = fs.clamp(4.4, 8.0);

    return pw.Container(
      padding: pw.EdgeInsets.symmetric(
        horizontal: thermal ? 1.5 : 3.0,
        vertical: thermal ? 2.5 : 2.0,
      ),
      decoration: const pw.BoxDecoration(
        border: pw.Border(
          top: pw.BorderSide(color: _hairline, width: 0.5),
        ),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        mainAxisSize: pw.MainAxisSize.min,
        children: [
          if (showHeading) ...[
            pw.Text(
              'Полезные сервисы (отсканируйте камерой телефона):',
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(
                fontSize: labelFs + 0.3,
                fontWeight: pw.FontWeight.bold,
                color: _muted,
              ),
            ),
            pw.SizedBox(height: 3),
          ],
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              for (final item in items)
                pw.Expanded(
                  child: pw.Column(
                    mainAxisSize: pw.MainAxisSize.min,
                    crossAxisAlignment: pw.CrossAxisAlignment.center,
                    children: [
                      pw.Container(
                        padding: const pw.EdgeInsets.all(1.0),
                        decoration: pw.BoxDecoration(
                          border: pw.Border.all(color: _hairline, width: 0.4),
                          borderRadius: pw.BorderRadius.circular(1.5),
                        ),
                        child: pdfUrlQrCode(
                          item.url,
                          size: qrSize,
                          compact: compactQr,
                        ),
                      ),
                      pw.SizedBox(height: 1.5),
                      pw.Text(
                        item.title,
                        textAlign: pw.TextAlign.center,
                        maxLines: 2,
                        style: pw.TextStyle(
                          fontSize: labelFs,
                          fontWeight: pw.FontWeight.bold,
                          color: _ink,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ],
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
    bool fitSingleLine = false,
  }) {
    final txt = pw.Text(
      text,
      textAlign: align,
      softWrap: !fitSingleLine,
      style: pw.TextStyle(
        fontSize: fs,
        fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
        color: _ink,
      ),
    );
    return pw.Padding(
      padding: pw.EdgeInsets.symmetric(horizontal: padH, vertical: padV),
      child: fitSingleLine
          ? pw.FittedBox(
              fit: pw.BoxFit.scaleDown,
              alignment: align == pw.TextAlign.right
                  ? pw.Alignment.centerRight
                  : (align == pw.TextAlign.center
                      ? pw.Alignment.center
                      : pw.Alignment.centerLeft),
              child: txt,
            )
          : txt,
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
