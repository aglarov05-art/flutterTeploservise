import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/platform_info.dart';

/// 7 компактных и рулонных шаблонов печати чеков.
enum ReceiptPrintLayout {
  a4Quarter(
    code: 'a4_quarter',
    label: '1/4 А4',
    subtitle: '97×138 мм · выбор сектора 1–4',
    maxSectors: 4,
    supportsCutLines: true,
    isThermal: false,
  ),
  a4Half(
    code: 'a4_half',
    label: '1/2 А4',
    subtitle: '194×138 мм · верх / низ',
    maxSectors: 2,
    supportsCutLines: true,
    isThermal: false,
  ),
  a4TwoCopiesHalf(
    code: 'a4_two_copies_half',
    label: '2 копии (1/2 А4)',
    subtitle: 'Абоненту + Кассиру на пол-листа',
    maxSectors: 2,
    supportsCutLines: true,
    isThermal: false,
  ),
  a4TwoCopiesFull(
    code: 'a4_two_copies_full',
    label: '2 копии (А4)',
    subtitle: 'Две подробные копии на лист А4',
    maxSectors: 1,
    supportsCutLines: true,
    isThermal: false,
  ),
  a4Full(
    code: 'a4_full',
    label: 'Полный А4',
    subtitle: '190×277 мм · подробный документ',
    maxSectors: 1,
    supportsCutLines: false,
    isThermal: false,
  ),
  thermal80(
    code: 'thermal_80',
    label: 'Термо 80 мм',
    subtitle: 'Чековая лента 80 мм',
    maxSectors: 1,
    supportsCutLines: false,
    isThermal: true,
  ),
  thermal58(
    code: 'thermal_58',
    label: 'Термо 58 мм',
    subtitle: 'Компактная лента 58 мм',
    maxSectors: 1,
    supportsCutLines: false,
    isThermal: true,
  );

  final String code;
  final String label;
  final String subtitle;
  final int maxSectors;
  final bool supportsCutLines;
  final bool isThermal;

  const ReceiptPrintLayout({
    required this.code,
    required this.label,
    required this.subtitle,
    required this.maxSectors,
    required this.supportsCutLines,
    required this.isThermal,
  });

  static ReceiptPrintLayout fromCode(String? code) {
    for (final v in values) {
      if (v.code == code) return v;
    }
    return ReceiptPrintLayout.a4Quarter;
  }
}

/// Сохранённые настройки печати (SharedPreferences).
class PrintPreferences {
  final String? defaultPrinterUrl;
  final String? defaultPrinterName;
  final ReceiptPrintLayout receiptLayout;
  final int receiptSector;
  final bool autoAdvanceSector;
  final bool cutLines;
  final int batchPerPage; // 1 | 2 | 4 | 6 | 8
  final String batchOrientation; // auto | portrait | landscape

  const PrintPreferences({
    this.defaultPrinterUrl,
    this.defaultPrinterName,
    this.receiptLayout = ReceiptPrintLayout.a4Quarter,
    this.receiptSector = 1,
    this.autoAdvanceSector = true,
    this.cutLines = true,
    this.batchPerPage = 4,
    this.batchOrientation = 'auto',
  });

  PrintPreferences copyWith({
    String? defaultPrinterUrl,
    String? defaultPrinterName,
    bool clearPrinter = false,
    ReceiptPrintLayout? receiptLayout,
    int? receiptSector,
    bool? autoAdvanceSector,
    bool? cutLines,
    int? batchPerPage,
    String? batchOrientation,
  }) {
    return PrintPreferences(
      defaultPrinterUrl:
          clearPrinter ? null : (defaultPrinterUrl ?? this.defaultPrinterUrl),
      defaultPrinterName:
          clearPrinter ? null : (defaultPrinterName ?? this.defaultPrinterName),
      receiptLayout: receiptLayout ?? this.receiptLayout,
      receiptSector: receiptSector ?? this.receiptSector,
      autoAdvanceSector: autoAdvanceSector ?? this.autoAdvanceSector,
      cutLines: cutLines ?? this.cutLines,
      batchPerPage: batchPerPage ?? this.batchPerPage,
      batchOrientation: batchOrientation ?? this.batchOrientation,
    );
  }
}

final printServiceProvider = Provider<PrintService>((ref) => PrintService());

/// Кроссплатформенный сервис печати (`printing`).
///
/// Страховка безопасности платформ:
/// - `Printing.listPrinters()` и `Printing.directPrintPdf()` вызываются СТРОГО
///   при `!kIsWeb && AppPlatform.isDesktop`, чтобы на Web и iOS никогда не было
///   `MissingPluginException` / `UnsupportedError`.
/// - На iOS (AirPrint) и Web (диалог браузера) всегда используется `Printing.layoutPdf`.
/// - На Web (`--no-web-resources-cdn`) `Printing.raster` НЕ вызывается (ноль CDN-запросов).
class PrintService {
  static const _kPrinterUrl = 'print_default_printer_url_v1';
  static const _kPrinterName = 'print_default_printer_name_v1';
  static const _kReceiptLayout = 'print_receipt_layout_v1';
  static const _kReceiptSector = 'print_receipt_sector_v1';
  static const _kAutoAdvance = 'print_receipt_auto_advance_v1';
  static const _kCutLines = 'print_cut_lines_v1';
  static const _kBatchPerPage = 'print_batch_per_page_v1';
  static const _kBatchOrientation = 'print_batch_orientation_v1';

  /// Доступен ли прямой список системных принтеров (macOS / Windows / Linux).
  bool get supportsDirectPrinterList => !kIsWeb && AppPlatform.isDesktop;

  /// Доступна ли нативная PDF-растеризация без внешних CDN (Desktop и Mobile, НЕ Web).
  bool get supportsNativeRasterPreview => !kIsWeb;

  /// Честная подсказка для платформы, где ОС сама управляет выбором принтера.
  String get platformPrintHint {
    if (kIsWeb) {
      return 'В браузере выбор принтера открывается в системном диалоге печати (Ctrl+P / ⌘P).';
    }
    if (AppPlatform.isIOS) {
      return 'На iOS выбор принтера выполняется через встроенный диалог AirPrint.';
    }
    if (AppPlatform.isAndroid) {
      return 'На Android выбор принтера выполняется в системном диалоге печати.';
    }
    return 'Выберите принтер для прямой печати или используйте системный диалог.';
  }

  Future<PrintPreferences> loadPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final layout = ReceiptPrintLayout.fromCode(prefs.getString(_kReceiptLayout));
      final rawSector = prefs.getInt(_kReceiptSector) ?? 1;
      final clampedSector = rawSector.clamp(1, layout.maxSectors);
      final rawPerPage = prefs.getInt(_kBatchPerPage) ?? 4;
      final perPage = const [1, 2, 4, 6, 8].contains(rawPerPage) ? rawPerPage : 4;
      final orient = prefs.getString(_kBatchOrientation) ?? 'auto';
      return PrintPreferences(
        defaultPrinterUrl: prefs.getString(_kPrinterUrl),
        defaultPrinterName: prefs.getString(_kPrinterName),
        receiptLayout: layout,
        receiptSector: clampedSector,
        autoAdvanceSector: prefs.getBool(_kAutoAdvance) ?? true,
        cutLines: prefs.getBool(_kCutLines) ?? true,
        batchPerPage: perPage,
        batchOrientation: const ['auto', 'portrait', 'landscape'].contains(orient)
            ? orient
            : 'auto',
      );
    } catch (_) {
      return const PrintPreferences();
    }
  }

  Future<void> savePreferences(PrintPreferences value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (value.defaultPrinterUrl != null && value.defaultPrinterUrl!.isNotEmpty) {
        await prefs.setString(_kPrinterUrl, value.defaultPrinterUrl!);
      } else {
        await prefs.remove(_kPrinterUrl);
      }
      if (value.defaultPrinterName != null && value.defaultPrinterName!.isNotEmpty) {
        await prefs.setString(_kPrinterName, value.defaultPrinterName!);
      } else {
        await prefs.remove(_kPrinterName);
      }
      await prefs.setString(_kReceiptLayout, value.receiptLayout.code);
      await prefs.setInt(
        _kReceiptSector,
        value.receiptSector.clamp(1, value.receiptLayout.maxSectors),
      );
      await prefs.setBool(_kAutoAdvance, value.autoAdvanceSector);
      await prefs.setBool(_kCutLines, value.cutLines);
      await prefs.setInt(_kBatchPerPage, value.batchPerPage);
      await prefs.setString(_kBatchOrientation, value.batchOrientation);
    } catch (_) {}
  }

  /// Возвращает список системных принтеров ТОЛЬКО на Desktop (`!kIsWeb && AppPlatform.isDesktop`).
  Future<List<Printer>> listPrinters() async {
    if (!supportsDirectPrinterList) {
      return const [];
    }
    try {
      final printers = await Printing.listPrinters();
      return printers;
    } on MissingPluginException {
      return const [];
    } on UnsupportedError {
      return const [];
    } catch (_) {
      return const [];
    }
  }

  /// Печать PDF:
  /// - Desktop + выбранный принтер → прямая печать `Printing.directPrintPdf`;
  /// - Web / iOS / Android / системный диалог → `Printing.layoutPdf`.
  Future<bool> printPdf({
    required Uint8List bytes,
    required String jobName,
    Printer? printer,
    PdfPageFormat format = PdfPageFormat.a4,
  }) async {
    if (!kIsWeb && AppPlatform.isDesktop && printer != null) {
      try {
        return await Printing.directPrintPdf(
          printer: printer,
          onLayout: (_) async => bytes,
          name: jobName,
          format: format,
        );
      } on MissingPluginException {
        // Fallback к системному диалогу
      } on UnsupportedError {
        // Fallback к системному диалогу
      }
    }
    return Printing.layoutPdf(
      onLayout: (_) async => bytes,
      name: jobName,
      format: format,
    );
  }

  /// Растеризация страниц PDF в PNG для предпросмотра на Desktop/iOS (на Web не вызывается!).
  Future<List<Uint8List>> rasterPages(
    Uint8List bytes, {
    List<int>? pages,
    double dpi = 130,
  }) async {
    if (!supportsNativeRasterPreview) return const [];
    final out = <Uint8List>[];
    try {
      await for (final page in Printing.raster(bytes, pages: pages, dpi: dpi)) {
        out.add(await page.toPng());
      }
    } on MissingPluginException {
      return const [];
    } on UnsupportedError {
      return const [];
    } catch (_) {
      return const [];
    }
    return out;
  }
}
