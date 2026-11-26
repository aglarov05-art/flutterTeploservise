import 'dart:typed_data';
import 'package:flutter/widgets.dart';

/// Заглушка для не-Web платформ (на Desktop/Mobile PDF показывается через printing / FileExportHelper).
class WebPdfBlobPreview extends StatelessWidget {
  final Uint8List bytes;
  final String fileName;

  const WebPdfBlobPreview({
    super.key,
    required this.bytes,
    required this.fileName,
  });

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
