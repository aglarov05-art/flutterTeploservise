import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../services/file_export_helper.dart';
import '../utils/app_theme.dart';
import '../utils/private_doc_web_viewer.dart';
import '../utils/web_print.dart';
import '../widgets/ios_ui.dart';

/// Просмотрщик приватных документов жильца (PNG/JPEG с зумом + PDF просмотр/скачивание/печать).
///
/// На Web PDF отображается через `WebPdfBlobPreview`, который гарантированно
/// освобождает Blob URL (`URL.revokeObjectURL`) при закрытии окна.
class PrivateDocumentViewerScreen extends StatefulWidget {
  final String title;
  final String filename;
  final String mimeType;
  final Future<Uint8List> Function() loadBytes;

  const PrivateDocumentViewerScreen({
    super.key,
    required this.title,
    required this.filename,
    required this.mimeType,
    required this.loadBytes,
  });

  @override
  State<PrivateDocumentViewerScreen> createState() =>
      _PrivateDocumentViewerScreenState();
}

class _PrivateDocumentViewerScreenState
    extends State<PrivateDocumentViewerScreen> {
  Uint8List? _bytes;
  bool _loading = true;
  bool _busyAction = false;
  String? _error;

  bool get _isPdf => widget.mimeType == 'application/pdf';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await widget.loadBytes();
      if (!mounted) return;
      setState(() {
        _bytes = data;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  Future<Uint8List> _buildPrintablePdf(Uint8List rawBytes) async {
    if (_isPdf) return rawBytes;
    final doc = pw.Document();
    final image = pw.MemoryImage(rawBytes);
    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(20),
        build: (_) => pw.Center(
          child: pw.Image(image, fit: pw.BoxFit.contain),
        ),
      ),
    );
    return doc.save();
  }

  Future<void> _download() async {
    final data = _bytes;
    if (data == null || _busyAction) return;
    setState(() => _busyAction = true);
    try {
      await FileExportHelper.exportBytes(
        bytes: data,
        fileName: widget.filename,
        mimeType: widget.mimeType,
        subject: widget.title,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Файл «${widget.filename}» сохранён'),
            backgroundColor: AppTheme.green(context),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Не удалось скачать: $e'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
  }

  Future<void> _print() async {
    final data = _bytes;
    if (data == null || _busyAction) return;
    setState(() => _busyAction = true);
    try {
      final pdfBytes = await _buildPrintablePdf(data);
      final pdfName = _isPdf ? widget.filename : '${widget.filename}.pdf';
      if (kIsWeb) {
        final outcome = await printPdfOnWeb(bytes: pdfBytes, fileName: pdfName);
        if (mounted && outcome == WebPrintOutcome.failed) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text('Не удалось открыть печать в браузере'),
              backgroundColor: AppTheme.orange(context),
            ),
          );
        }
      } else {
        await Printing.layoutPdf(
          name: pdfName,
          onLayout: (_) async => pdfBytes,
          dynamicLayout: false,
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка печати: $e'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            Text(
              widget.filename,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w400,
                color: cs.onSurface.withAlpha(150),
              ),
            ),
          ],
        ),
        actions: [
          if (_bytes != null) ...[
            IosCircleIconButton(
              icon: Icons.download_rounded,
              tooltip: 'Скачать',
              onPressed: _busyAction ? null : _download,
            ),
            const SizedBox(width: 6),
            IosCircleIconButton(
              icon: Icons.print_rounded,
              tooltip: 'Печать',
              onPressed: _busyAction ? null : _print,
            ),
            const SizedBox(width: 10),
          ],
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? IosEmptyState(
                  icon: Icons.error_outline_rounded,
                  iconColor: AppTheme.red(context),
                  title: 'Не удалось загрузить файл',
                  subtitle: _error!,
                  action: FilledButton.icon(
                    onPressed: _load,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Повторить'),
                  ),
                )
              : _buildContent(),
    );
  }

  Widget _buildContent() {
    final data = _bytes!;
    if (_isPdf) {
      if (kIsWeb) {
        return WebPdfBlobPreview(bytes: data, fileName: widget.filename);
      }
      return PdfPreview(
        build: (_) async => data,
        allowPrinting: true,
        allowSharing: true,
        canChangePageFormat: false,
        canChangeOrientation: false,
        canDebug: false,
        pdfFileName: widget.filename,
      );
    }

    // PNG / JPEG — полноэкранный зум через InteractiveViewer
    return Container(
      color: Colors.black,
      alignment: Alignment.center,
      child: InteractiveViewer(
        minScale: 0.5,
        maxScale: 6.0,
        child: Image.memory(
          data,
          fit: BoxFit.contain,
          errorBuilder: (_, err, _) => Center(
            child: Text(
              'Не удалось отобразить изображение: $err',
              style: const TextStyle(color: Colors.white70),
            ),
          ),
        ),
      ),
    );
  }
}
