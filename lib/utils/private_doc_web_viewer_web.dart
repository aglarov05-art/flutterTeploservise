import 'dart:js_interop';
import 'dart:typed_data';
import 'dart:ui_web' as ui_web;

import 'package:flutter/material.dart';
import 'package:web/web.dart' as web;

/// Встроенный PDF-просмотрщик на Web через локальный Blob URL.
///
/// SECURITY: обязательно вызывает `URL.revokeObjectURL` в `dispose()`, чтобы
/// сканы паспортов/ЕГРН не оставались в памяти браузера после закрытия окна.
class WebPdfBlobPreview extends StatefulWidget {
  final Uint8List bytes;
  final String fileName;

  const WebPdfBlobPreview({
    super.key,
    required this.bytes,
    required this.fileName,
  });

  @override
  State<WebPdfBlobPreview> createState() => _WebPdfBlobPreviewState();
}

class _WebPdfBlobPreviewState extends State<WebPdfBlobPreview> {
  static int _seq = 0;
  late final String _viewType;
  String? _blobUrl;

  @override
  void initState() {
    super.initState();
    _seq++;
    _viewType = 'private-pdf-preview-$_seq-${DateTime.now().microsecondsSinceEpoch}';
    final blob = web.Blob(
      <JSAny>[widget.bytes.toJS].toJS,
      web.BlobPropertyBag(type: 'application/pdf'),
    );
    _blobUrl = web.URL.createObjectURL(blob);
    final url = _blobUrl!;
    ui_web.platformViewRegistry.registerViewFactory(_viewType, (int _) {
      final iframe = web.HTMLIFrameElement()
        ..src = url
        ..style.border = 'none'
        ..style.width = '100%'
        ..style.height = '100%';
      return iframe;
    });
  }

  @override
  void dispose() {
    final url = _blobUrl;
    _blobUrl = null;
    if (url != null) {
      try {
        web.URL.revokeObjectURL(url);
      } catch (_) {}
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return HtmlElementView(viewType: _viewType);
  }
}
