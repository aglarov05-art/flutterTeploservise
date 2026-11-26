import 'dart:typed_data';

import 'web_print_io.dart'
    if (dart.library.js_interop) 'web_print_web.dart' as impl;

/// Результат локальной браузерной печати PDF (без внешних CDN и MethodChannel).
enum WebPrintOutcome {
  /// Открыт системный диалог печати браузера через скрытый iframe + Blob.
  printed,

  /// PDF открыт в новой вкладке браузера (пользователь может нажать Ctrl+P / ⌘P).
  openedInTab,

  /// Диалог печати/вкладка заблокированы — запущено скачивание PDF-файла.
  downloaded,

  /// Не Web-платформа.
  unsupported,

  /// Не удалось выполнить печать/открытие/скачивание.
  failed,
}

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
