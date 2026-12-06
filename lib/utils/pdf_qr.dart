import 'dart:typed_data';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:qr_flutter/qr_flutter.dart';

/// QR оплаты для PDF-чека — ВЕКТОРОМ, на белом поле с «тихой зоной».
///
/// BUGFIX (QR в PDF не читался банковскими приложениями, в приложении — да).
/// Раньше в PDF вставлялась PNG-картинка `QrPainter.toImageData(300)` размером
/// 80×80 pt. Три причины, каждой хватало:
///   1. PNG с ПРОЗРАЧНЫМ фоном. В просмотрщиках с тёмной темой (Telegram,
///      WhatsApp, PDF-вьюеры iOS/Android) прозрачное становится чёрным, и
///      чёрные модули на чёрном не видно вовсе.
///   2. Нет «тихой зоны» (4 модуля белого вокруг кода по ISO/IEC 18004) —
///      сканер не находит границы кода.
///   3. 81 модуль в 300 px — 3,7 px на модуль: края размыты сглаживанием, а
///      в 80 pt модуль меньше 1 pt (0,35 мм) — на экране и на печати каша.
/// Проверено декодером Apple Vision на отрисованном PDF: старый QR не
/// читается при обычном масштабе и никогда — на тёмном фоне; векторный
/// 120 pt читается при любом масштабе и фоне.
///
/// [bytes] — те же CP1251-байты, что в приложении (см. маркер ST00011):
/// код строится из байтов тем же пакетом `qr`, без перекодирования в UTF-8.
pw.Widget pdfQrCode(Uint8List bytes, {double size = 120}) {
  if (bytes.isEmpty) {
    return pw.SizedBox(width: size, height: size);
  }
  try {
    final modules = QrCode.fromUint8List(
      data: bytes,
      errorCorrectLevel: QrErrorCorrectLevel.M,
    ).moduleCount;
    return pw.Container(
      color: PdfColors.white,
      padding: pw.EdgeInsets.all(size * 4 / modules),
      child: pw.BarcodeWidget.fromBytes(
        barcode: pw.Barcode.qrCode(
          errorCorrectLevel: pw.BarcodeQRCorrectionLevel.medium,
        ),
        data: bytes,
        width: size,
        height: size,
        drawText: false,
        color: PdfColors.black,
      ),
    );
  } catch (_) {
    return pw.SizedBox(width: size, height: size);
  }
}

/// Векторный QR-код для URL (кабинет жильца, канал УК, публичная страница реквизитов).
pw.Widget pdfUrlQrCode(
  String url, {
  double size = 54,
  bool compact = false,
}) {
  final trimmed = url.trim();
  if (trimmed.isEmpty) {
    return pw.SizedBox(width: size, height: size);
  }
  try {
    final modules = QrCode.fromData(
      data: trimmed,
      errorCorrectLevel: compact ? QrErrorCorrectLevel.L : QrErrorCorrectLevel.M,
    ).moduleCount;
    final quietPad = (size * (compact ? 2.5 : 3.2) / modules).clamp(1.5, 6.0);
    return pw.Container(
      color: PdfColors.white,
      padding: pw.EdgeInsets.all(quietPad),
      child: pw.BarcodeWidget(
        barcode: pw.Barcode.qrCode(
          errorCorrectLevel: compact
              ? pw.BarcodeQRCorrectionLevel.low
              : pw.BarcodeQRCorrectionLevel.medium,
        ),
        data: trimmed,
        width: size,
        height: size,
        drawText: false,
        color: PdfColors.black,
      ),
    );
  } catch (_) {
    return pw.SizedBox(width: size, height: size);
  }
}
