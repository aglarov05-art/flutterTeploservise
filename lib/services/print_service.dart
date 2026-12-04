import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/platform_info.dart';
import '../utils/safe_filename.dart';
import '../utils/web_print.dart';
import 'file_export_helper.dart';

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

/// 5 стандартов содержания и оформления чека / квитанции (выбор кассира / пользователя).
enum ReceiptDisplayStyle {
  detailed(
    code: 'detailed',
    label: 'Подробный',
    shortLabel: 'Подробный',
    subtitle: 'Таблица услуг, помесячная расшифровка периода, аванс, переплата и реквизиты',
    standardRef: 'Стандарт УК',
  ),
  compact(
    code: 'compact',
    label: 'Компактный',
    shortLabel: 'Компактный',
    subtitle: 'Экономный вид: сводка сальдо и диапазон периода (от 01.2026 по 01.2027) без лишних строк',
    standardRef: 'Эконом',
  ),
  epd43(
    code: 'epd43',
    label: 'ЕПД 43/пр',
    shortLabel: 'ЕПД 43/пр',
    subtitle: 'Официальная структура платёжного документа по Приказу Минстроя РФ № 43/пр (разделы 1–3)',
    standardRef: 'Минстрой № 43/пр',
  ),
  pd4(
    code: 'pd4',
    label: 'ПД-4 (Банк)',
    shortLabel: 'ПД-4',
    subtitle: 'Банковская форма ПД-4: Извещение / Квитанция, реквизиты получателя, ГОСТ QR и подпись',
    standardRef: 'Форма ПД-4 · ГОСТ',
  ),
  kkt54(
    code: 'kkt54',
    label: 'Кассовый (54-ФЗ)',
    shortLabel: '54-ФЗ',
    subtitle: 'Чек-ордер ПРИХОД с позициями услуг, «Без НДС», периодом оплаты и чековыми разделителями',
    standardRef: '54-ФЗ / БСО',
  );

  final String code;
  final String label;
  final String shortLabel;
  final String subtitle;
  final String standardRef;

  const ReceiptDisplayStyle({
    required this.code,
    required this.label,
    required this.shortLabel,
    required this.subtitle,
    required this.standardRef,
  });

  static ReceiptDisplayStyle fromCode(String? code) {
    for (final v in values) {
      if (v.code == code) return v;
    }
    return ReceiptDisplayStyle.detailed;
  }
}

/// Сохранённые настройки печати (SharedPreferences).
class PrintPreferences {
  final String? defaultPrinterUrl;
  final String? defaultPrinterName;
  final ReceiptPrintLayout receiptLayout;
  final ReceiptDisplayStyle receiptStyle;
  final int receiptSector;
  final bool autoAdvanceSector;
  final bool cutLines;
  final int batchPerPage; // 1 | 2 | 4 | 6 | 8
  final String batchOrientation; // auto | portrait | landscape
  final String? receiptCashierName;

  const PrintPreferences({
    this.defaultPrinterUrl,
    this.defaultPrinterName,
    this.receiptLayout = ReceiptPrintLayout.a4Quarter,
    this.receiptStyle = ReceiptDisplayStyle.detailed,
    this.receiptSector = 1,
    this.autoAdvanceSector = true,
    this.cutLines = true,
    this.batchPerPage = 4,
    this.batchOrientation = 'auto',
    this.receiptCashierName,
  });

  PrintPreferences copyWith({
    String? defaultPrinterUrl,
    String? defaultPrinterName,
    bool clearPrinter = false,
    ReceiptPrintLayout? receiptLayout,
    ReceiptDisplayStyle? receiptStyle,
    int? receiptSector,
    bool? autoAdvanceSector,
    bool? cutLines,
    int? batchPerPage,
    String? batchOrientation,
    String? receiptCashierName,
    bool clearCashierName = false,
  }) {
    return PrintPreferences(
      defaultPrinterUrl:
          clearPrinter ? null : (defaultPrinterUrl ?? this.defaultPrinterUrl),
      defaultPrinterName:
          clearPrinter ? null : (defaultPrinterName ?? this.defaultPrinterName),
      receiptLayout: receiptLayout ?? this.receiptLayout,
      receiptStyle: receiptStyle ?? this.receiptStyle,
      receiptSector: receiptSector ?? this.receiptSector,
      autoAdvanceSector: autoAdvanceSector ?? this.autoAdvanceSector,
      cutLines: cutLines ?? this.cutLines,
      batchPerPage: batchPerPage ?? this.batchPerPage,
      batchOrientation: batchOrientation ?? this.batchOrientation,
      receiptCashierName: clearCashierName
          ? null
          : (receiptCashierName ?? this.receiptCashierName),
    );
  }
}

/// Исход попытки печати PDF.
enum PrintOutcome {
  /// Документ отправлен на принтер или открыт диалог печати.
  printed,

  /// Пользователь отменил печать в системном диалоге.
  cancelled,

  /// На Web PDF открыт в новой вкладке для печати через браузер.
  openedInTab,

  /// Системный модуль печати недоступен/отказал — сработал fallback на сохранение/открытие PDF.
  savedFallback,

  /// Не удалось выполнить ни печать, ни сохранение файла.
  failed,
}

/// Структурированный результат печати с понятным сообщением на русском языке.
class PrintExecutionResult {
  final PrintOutcome outcome;
  final String message;
  final String? savedPath;
  final bool usedFallback;

  const PrintExecutionResult({
    required this.outcome,
    required this.message,
    this.savedPath,
    this.usedFallback = false,
  });

  bool get isPrinted => outcome == PrintOutcome.printed;
  bool get isCancelled => outcome == PrintOutcome.cancelled;
  bool get isFailed => outcome == PrintOutcome.failed;
  bool get succeeded =>
      outcome == PrintOutcome.printed ||
      outcome == PrintOutcome.openedInTab ||
      outcome == PrintOutcome.savedFallback;
}

typedef PrintingInfoLoader = Future<PrintingInfo> Function();
typedef PrintersLoader = Future<List<Printer>> Function();
typedef DirectPdfPrinter = Future<bool> Function({
  required Printer printer,
  required LayoutCallback onLayout,
  required String name,
  required PdfPageFormat format,
});
typedef LayoutPdfPrinter = Future<bool> Function({
  required LayoutCallback onLayout,
  required String name,
  required PdfPageFormat format,
});
typedef WebPdfPrinter = Future<WebPrintOutcome> Function({
  required Uint8List bytes,
  required String fileName,
});
typedef PdfFallbackExporter = Future<String?> Function({
  required Uint8List bytes,
  required String fileName,
  String? mimeType,
  String? subject,
});

final printServiceProvider = Provider<PrintService>((ref) => PrintService());

/// Кроссплатформенный сервис печати (`printing` + локальный Web Blob/iframe).
///
/// Гарантии безопасности платформ:
/// - На **Web** (`kIsWeb`) используется прямой локальный вывод PDF через Blob +
///   скрытый `iframe.contentWindow.print()` (с фолбэком на новую вкладку / скачивание),
///   без зависимости от `MethodChannel('net.nfet.printing')` и без внешних CDN
///   (`Printing.info()` на Web НЕ вызывается, чтобы `printing_web` не подгружал
///   `unpkg.com/pdfjs-dist`).
/// - На **Desktop / iOS / Android** перед печатью и запросом списка принтеров
///   проверяется `Printing.info()`; все вызовы `Printing.listPrinters`,
///   `Printing.directPrintPdf`, `Printing.layoutPdf` и `Printing.raster` защищены
///   перехватом `MissingPluginException` / `PlatformException` / `UnsupportedError` /
///   `UnimplementedError` с автоматическим fallback на сохранение/открытие PDF.
/// - Пользователю никогда не пробрасывается сырая строка `MissingPluginException`.
class PrintService {
  static const _kPrinterUrl = 'print_default_printer_url_v1';
  static const _kPrinterName = 'print_default_printer_name_v1';
  static const _kReceiptLayout = 'print_receipt_layout_v1';
  static const _kReceiptStyle = 'print_receipt_style_v1';
  static const _kReceiptSector = 'print_receipt_sector_v1';
  static const _kAutoAdvance = 'print_receipt_auto_advance_v1';
  static const _kCutLines = 'print_cut_lines_v1';
  static const _kBatchPerPage = 'print_batch_per_page_v1';
  static const _kBatchOrientation = 'print_batch_orientation_v1';
  static const _kReceiptCashierName = 'print_receipt_cashier_name_v1';

  final bool _isWeb;
  final bool _isDesktop;
  final PrintingInfoLoader _infoLoader;
  final PrintersLoader _printersLoader;
  final DirectPdfPrinter _directPrinter;
  final LayoutPdfPrinter _layoutPrinter;
  final WebPdfPrinter _webPrinter;
  final PdfFallbackExporter _fallbackExporter;

  PrintService({
    bool? isWebOverride,
    bool? isDesktopOverride,
    PrintingInfoLoader? infoLoader,
    PrintersLoader? printersLoader,
    DirectPdfPrinter? directPrinter,
    LayoutPdfPrinter? layoutPrinter,
    WebPdfPrinter? webPrinter,
    PdfFallbackExporter? fallbackExporter,
  })  : _isWeb = isWebOverride ?? kIsWeb,
        _isDesktop = isDesktopOverride ?? AppPlatform.isDesktop,
        _infoLoader = infoLoader ?? Printing.info,
        _printersLoader = printersLoader ?? Printing.listPrinters,
        _directPrinter = directPrinter ?? _defaultDirectPrint,
        _layoutPrinter = layoutPrinter ?? _defaultLayoutPrint,
        _webPrinter = webPrinter ?? printPdfOnWeb,
        _fallbackExporter = fallbackExporter ?? FileExportHelper.exportBytes;

  /// Гарантирует конечные размеры страницы для нативного `NSPrintInfo` /
  /// `UIPrintPaper`: рулонные чеки (`80 мм` / `58 мм`) используют
  /// `height = double.infinity` для генерации PDF, но передача `Infinity` в
  /// нативный диалог печати macOS/iOS может приводить к ошибке/зависанию.
  /// Готовый PDF-байтовый буфер уже содержит точный MediaBox каждой страницы.
  static PdfPageFormat sanitizeNativeFormat(PdfPageFormat format) {
    final safeWidth = (format.width.isFinite && format.width > 0)
        ? format.width
        : PdfPageFormat.a4.width;
    final safeHeight = (format.height.isFinite && format.height > 0)
        ? format.height
        : 200 * PdfPageFormat.mm;
    final safeLeft =
        (format.marginLeft.isFinite && format.marginLeft >= 0) ? format.marginLeft : 0.0;
    final safeTop =
        (format.marginTop.isFinite && format.marginTop >= 0) ? format.marginTop : 0.0;
    final safeRight =
        (format.marginRight.isFinite && format.marginRight >= 0) ? format.marginRight : 0.0;
    final safeBottom =
        (format.marginBottom.isFinite && format.marginBottom >= 0) ? format.marginBottom : 0.0;
    if (safeWidth == format.width &&
        safeHeight == format.height &&
        safeLeft == format.marginLeft &&
        safeTop == format.marginTop &&
        safeRight == format.marginRight &&
        safeBottom == format.marginBottom) {
      return format;
    }
    return PdfPageFormat(
      safeWidth,
      safeHeight,
      marginLeft: safeLeft,
      marginTop: safeTop,
      marginRight: safeRight,
      marginBottom: safeBottom,
    );
  }

  static Future<bool> _defaultDirectPrint({
    required Printer printer,
    required LayoutCallback onLayout,
    required String name,
    required PdfPageFormat format,
  }) async {
    // КРИТИЧНО (Flutter 3.29+ / 3.41 с Merged Platform+UI Thread на macOS/iOS):
    // `dynamicLayout: true` (по умолчанию в printing 5.14.x) вызывает
    // `semaphore.wait()` на главном потоке в PrintJob.swift в ожидании Dart
    // `onLayout`, который работает на том же главном потоке -> 100% deadlock.
    // Поскольку PDF уже сформирован заранее (`bytes`), всегда передаём
    // `dynamicLayout: false`.
    return await Printing.directPrintPdf(
      printer: printer,
      onLayout: onLayout,
      name: name,
      format: sanitizeNativeFormat(format),
      dynamicLayout: false,
    );
  }

  static Future<bool> _defaultLayoutPrint({
    required LayoutCallback onLayout,
    required String name,
    required PdfPageFormat format,
  }) {
    // См. комментарий в `_defaultDirectPrint`: `dynamicLayout: false`
    // устраняет deadlock на главном потоке macOS и iOS/iPadOS.
    return Printing.layoutPdf(
      onLayout: onLayout,
      name: name,
      format: sanitizeNativeFormat(format),
      dynamicLayout: false,
    );
  }

  /// Доступен ли прямой список системных принтеров (macOS / Windows / Linux).
  bool get supportsDirectPrinterList => !_isWeb && _isDesktop;

  /// Доступна ли нативная PDF-растеризация без внешних CDN (Desktop и Mobile, НЕ Web).
  bool get supportsNativeRasterPreview => !_isWeb;

  /// Честная подсказка для платформы, где ОС сама управляет выбором принтера.
  String get platformPrintHint {
    if (_isWeb) {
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

  /// Запрашивает поддерживаемые возможности печати текущей платформы.
  ///
  /// На Web НЕ вызывает `Printing.info()`, т.к. `printing_web.dart` при вызове
  /// `info()` подгружает `pdf.min.js` с внешнего CDN `unpkg.com`.
  Future<PrintingInfo> getCapabilities() async {
    if (_isWeb) {
      return const PrintingInfo(
        canPrint: true,
        canShare: true,
        canRaster: false,
      );
    }
    try {
      return await _infoLoader();
    } on MissingPluginException {
      return PrintingInfo.unavailable;
    } on PlatformException {
      return PrintingInfo.unavailable;
    } on UnimplementedError {
      return PrintingInfo.unavailable;
    } on UnsupportedError {
      return PrintingInfo.unavailable;
    } catch (_) {
      return PrintingInfo.unavailable;
    }
  }

  Future<PrintPreferences> loadPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final layout = ReceiptPrintLayout.fromCode(prefs.getString(_kReceiptLayout));
      final style = ReceiptDisplayStyle.fromCode(prefs.getString(_kReceiptStyle));
      final rawSector = prefs.getInt(_kReceiptSector) ?? 1;
      final clampedSector = rawSector.clamp(1, layout.maxSectors);
      final rawPerPage = prefs.getInt(_kBatchPerPage) ?? 4;
      final perPage = const [1, 2, 4, 6, 8].contains(rawPerPage) ? rawPerPage : 4;
      final orient = prefs.getString(_kBatchOrientation) ?? 'auto';
      final rawCashier = prefs.getString(_kReceiptCashierName)?.trim();
      return PrintPreferences(
        defaultPrinterUrl: prefs.getString(_kPrinterUrl),
        defaultPrinterName: prefs.getString(_kPrinterName),
        receiptLayout: layout,
        receiptStyle: style,
        receiptSector: clampedSector,
        autoAdvanceSector: prefs.getBool(_kAutoAdvance) ?? true,
        cutLines: prefs.getBool(_kCutLines) ?? true,
        batchPerPage: perPage,
        batchOrientation: const ['auto', 'portrait', 'landscape'].contains(orient)
            ? orient
            : 'auto',
        receiptCashierName: (rawCashier != null && rawCashier.isNotEmpty)
            ? rawCashier
            : null,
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
      final trimmedCashier = value.receiptCashierName?.trim();
      if (trimmedCashier != null && trimmedCashier.isNotEmpty) {
        await prefs.setString(_kReceiptCashierName, trimmedCashier);
      } else {
        await prefs.remove(_kReceiptCashierName);
      }
      await prefs.setString(_kReceiptLayout, value.receiptLayout.code);
      await prefs.setString(_kReceiptStyle, value.receiptStyle.code);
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

  /// Возвращает список системных принтеров ТОЛЬКО на Desktop (`!kIsWeb && isDesktop`)
  /// и только если `Printing.info().canListPrinters == true`.
  Future<List<Printer>> listPrinters() async {
    if (!supportsDirectPrinterList) {
      return const [];
    }
    final info = await getCapabilities();
    if (!info.canListPrinters) {
      return const [];
    }
    try {
      return await _printersLoader();
    } on MissingPluginException {
      return const [];
    } on PlatformException {
      return const [];
    } on UnimplementedError {
      return const [];
    } on UnsupportedError {
      return const [];
    } catch (_) {
      return const [];
    }
  }

  String _normalizePdfFileName(String jobName, String? fallbackFileName) {
    final raw = (fallbackFileName != null && fallbackFileName.trim().isNotEmpty)
        ? fallbackFileName.trim()
        : jobName.trim();
    final clean = safeFileName(raw.isEmpty ? 'document.pdf' : raw);
    return clean.toLowerCase().endsWith('.pdf') ? clean : '$clean.pdf';
  }

  /// Кроссплатформенная печать PDF с проверкой возможностей и автоматическим
  /// fallback на сохранение/открытие файла при недоступности плагина.
  Future<PrintExecutionResult> printPdf({
    required Uint8List bytes,
    required String jobName,
    String? fallbackFileName,
    Printer? printer,
    PdfPageFormat format = PdfPageFormat.a4,
  }) async {
    final pdfFileName = _normalizePdfFileName(jobName, fallbackFileName);

    // ── 1. Web: прямой локальный Blob + скрытый iframe без MethodChannel/CDN ──
    if (_isWeb) {
      try {
        final outcome = await _webPrinter(
          bytes: bytes,
          fileName: pdfFileName,
        );
        switch (outcome) {
          case WebPrintOutcome.printed:
            return const PrintExecutionResult(
              outcome: PrintOutcome.printed,
              message: 'Открыт диалог печати браузера',
            );
          case WebPrintOutcome.openedInTab:
            return const PrintExecutionResult(
              outcome: PrintOutcome.openedInTab,
              message:
                  'PDF открыт в новой вкладке — нажмите Ctrl+P / ⌘P для печати',
              usedFallback: true,
            );
          case WebPrintOutcome.downloaded:
            return PrintExecutionResult(
              outcome: PrintOutcome.savedFallback,
              savedPath: pdfFileName,
              message:
                  'Диалог печати недоступен в браузере — PDF-файл скачан ($pdfFileName)',
              usedFallback: true,
            );
          case WebPrintOutcome.unsupported:
          case WebPrintOutcome.failed:
            return await _fallbackSavePdf(
              bytes: bytes,
              fileName: pdfFileName,
              jobName: jobName,
              reason: 'Не удалось открыть диалог печати браузера',
            );
        }
      } catch (_) {
        return await _fallbackSavePdf(
          bytes: bytes,
          fileName: pdfFileName,
          jobName: jobName,
          reason: 'Не удалось открыть диалог печати браузера',
        );
      }
    }

    // ── 2. Desktop / iOS / Android: проверка Printing.info() ──
    final info = await getCapabilities();
    if (!info.canPrint) {
      return await _fallbackSavePdf(
        bytes: bytes,
        fileName: pdfFileName,
        jobName: jobName,
        reason: 'Системный модуль печати недоступен на этом устройстве',
      );
    }

    final nativeFormat = sanitizeNativeFormat(format);

    // ── 3. Desktop + выбран конкретный принтер → прямая печать ──
    if (_isDesktop && printer != null && info.directPrint) {
      try {
        final ok = await _directPrinter(
          printer: printer,
          onLayout: (_) async => bytes,
          name: jobName,
          format: nativeFormat,
        );
        return ok
            ? PrintExecutionResult(
                outcome: PrintOutcome.printed,
                message: 'Отправлено на принтер «${printer.name}»',
              )
            : const PrintExecutionResult(
                outcome: PrintOutcome.cancelled,
                message: 'Печать отменена',
              );
      } on MissingPluginException {
        // Фолбэк ниже к системному диалогу / сохранению PDF.
      } on PlatformException {
        // Принтер недоступен или сбой драйвера — пробуем системный диалог.
      } on UnimplementedError {
        // Фолбэк к системному диалогу.
      } on UnsupportedError {
        // Фолбэк к системному диалогу.
      } catch (_) {
        // Фолбэк к системному диалогу.
      }
    }

    // ── 4. Системный диалог печати (macOS / Windows / Linux / iOS AirPrint / Android) ──
    try {
      final ok = await _layoutPrinter(
        onLayout: (_) async => bytes,
        name: jobName,
        format: nativeFormat,
      );
      return ok
          ? const PrintExecutionResult(
              outcome: PrintOutcome.printed,
              message: 'Документ отправлен на печать',
            )
          : const PrintExecutionResult(
              outcome: PrintOutcome.cancelled,
              message: 'Печать отменена',
            );
    } on MissingPluginException {
      return await _fallbackSavePdf(
        bytes: bytes,
        fileName: pdfFileName,
        jobName: jobName,
        reason: 'Модуль системной печати не подключён в этой сборке',
      );
    } on PlatformException {
      return await _fallbackSavePdf(
        bytes: bytes,
        fileName: pdfFileName,
        jobName: jobName,
        reason: 'Не удалось открыть системный диалог печати',
      );
    } on UnimplementedError {
      return await _fallbackSavePdf(
        bytes: bytes,
        fileName: pdfFileName,
        jobName: jobName,
        reason: 'Печать не поддерживается текущей платформой',
      );
    } on UnsupportedError {
      return await _fallbackSavePdf(
        bytes: bytes,
        fileName: pdfFileName,
        jobName: jobName,
        reason: 'Печать не поддерживается текущей платформой',
      );
    } catch (_) {
      return await _fallbackSavePdf(
        bytes: bytes,
        fileName: pdfFileName,
        jobName: jobName,
        reason: 'Не удалось запустить системную печать',
      );
    }
  }

  Future<PrintExecutionResult> _fallbackSavePdf({
    required Uint8List bytes,
    required String fileName,
    required String jobName,
    required String reason,
  }) async {
    try {
      final saved = await _fallbackExporter(
        bytes: bytes,
        fileName: fileName,
        mimeType: 'application/pdf',
        subject: jobName,
      );
      if (saved != null && saved.isNotEmpty) {
        return PrintExecutionResult(
          outcome: PrintOutcome.savedFallback,
          savedPath: saved,
          usedFallback: true,
          message: '$reason — PDF сохранён ($saved). Откройте файл для печати.',
        );
      }
      if (!_isWeb && !_isDesktop) {
        return PrintExecutionResult(
          outcome: PrintOutcome.savedFallback,
          usedFallback: true,
          message:
              '$reason — открыто системное меню для сохранения или печати PDF.',
        );
      }
      return PrintExecutionResult(
        outcome: PrintOutcome.cancelled,
        usedFallback: true,
        message:
            '$reason. Используйте кнопку «Сохранить PDF» для печати из файла.',
      );
    } catch (_) {
      return PrintExecutionResult(
        outcome: PrintOutcome.failed,
        usedFallback: true,
        message:
            '$reason. Сохраните документ кнопкой «Сохранить PDF» и распечатайте его вручную.',
      );
    }
  }

  /// Растеризация страниц PDF в PNG для предпросмотра на Desktop/iOS (на Web не вызывается!).
  Future<List<Uint8List>> rasterPages(
    Uint8List bytes, {
    List<int>? pages,
    double dpi = 130,
  }) async {
    if (!supportsNativeRasterPreview) return const [];
    final info = await getCapabilities();
    if (!info.canRaster) return const [];
    final out = <Uint8List>[];
    try {
      await for (final page in Printing.raster(bytes, pages: pages, dpi: dpi)) {
        out.add(await page.toPng());
      }
    } on MissingPluginException {
      return const [];
    } on PlatformException {
      return const [];
    } on UnimplementedError {
      return const [];
    } on UnsupportedError {
      return const [];
    } catch (_) {
      return const [];
    }
    return out;
  }
}
