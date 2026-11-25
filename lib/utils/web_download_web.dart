import 'dart:js_interop';
import 'dart:typed_data';
import 'package:web/web.dart' as web;

Future<void> triggerWebDownload(
  Uint8List bytes,
  String fileName, {
  String? mimeType,
}) async {
  final parts = <JSAny>[bytes.toJS].toJS;
  final options = web.BlobPropertyBag(
    type: mimeType ?? 'application/octet-stream',
  );
  final blob = web.Blob(parts, options);
  final url = web.URL.createObjectURL(blob);
  try {
    final anchor = web.document.createElement('a') as web.HTMLAnchorElement;
    anchor.href = url;
    anchor.download = fileName;
    anchor.style.display = 'none';
    web.document.body?.append(anchor);
    anchor.click();
    anchor.remove();
  } finally {
    // Даём браузеру подхватить Blob URL перед отзывом
    Future.delayed(const Duration(seconds: 5), () {
      web.URL.revokeObjectURL(url);
    });
  }
}
