import 'dart:typed_data';

import 'web_print_outcome.dart';

/// Заглушка для не-Web платформ (macOS / iOS / Windows / Android / Linux).
Future<WebPrintOutcome> printPdfOnWeb({
  required Uint8List bytes,
  required String fileName,
}) async =>
    WebPrintOutcome.unsupported;
