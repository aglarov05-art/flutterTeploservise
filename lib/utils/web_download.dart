import 'dart:typed_data';
import 'web_download_io.dart'
    if (dart.library.js_interop) 'web_download_web.dart' as impl;

/// Скачивает байты файла прямо в браузере (на IO — no-op).
Future<void> triggerWebDownload(
  Uint8List bytes,
  String fileName, {
  String? mimeType,
}) =>
    impl.triggerWebDownload(bytes, fileName, mimeType: mimeType);
