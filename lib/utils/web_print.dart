import 'dart:typed_data';

import 'web_print_io.dart'
    if (dart.library.js_interop) 'web_print_web.dart' as impl;
import 'web_print_outcome.dart';

export 'web_print_outcome.dart';

/// Прямой локальный вывод PDF на печать в браузере (Blob + скрытый iframe
/// `contentWindow.print()`, фолбэк на новую вкладку и скачивание).
///
/// Полностью независим от `MethodChannel('net.nfet.printing')`, не использует
/// inline `<script>` (CSP-safe) и не обращается к внешним CDN.
Future<WebPrintOutcome> printPdfOnWeb({
  required Uint8List bytes,
  required String fileName,
}) =>
    impl.printPdfOnWeb(bytes: bytes, fileName: fileName);
