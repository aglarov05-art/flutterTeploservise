import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/ai_report.dart';
import '../../services/file_export_helper.dart';
import '../../services/incident_ai_reply_service.dart';
import '../../services/pulse_query_export.dart';
import '../../utils/web_download.dart';

/// The report sheet unmounts these controls on a session, scope, or
/// permission change. Never offer the resulting bytes after that point.
class QueryActions extends ConsumerStatefulWidget {
  const QueryActions({
    super.key,
    required this.preview,
    required this.chart,
    required this.onDocument,
    required this.onAccessLost,
  });

  final AiReportPreview preview;
  final GlobalKey chart;
  final ValueChanged<AssistantFormat> onDocument;
  final VoidCallback onAccessLost;

  @override
  ConsumerState<QueryActions> createState() => _QueryActionsState();
}

class _QueryActionsState extends ConsumerState<QueryActions> {
  CancelToken? _request;
  bool get _busy => _request != null;
  bool get _active => mounted && ModalRoute.isCurrentOf(context) == true;
  int? _feedback;

  @override
  void dispose() {
    _request?.cancel();
    super.dispose();
  }

  void _notify(String text) {
    if (_active) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> _execute(
    Future<void> Function(CancelToken) action,
    String failure,
  ) async {
    if (_busy || !_active) return;
    final token = CancelToken();
    setState(() => _request = token);
    try {
      await action(token);
    } catch (error) {
      if (!mounted || token.isCancelled) return;
      if (error is DioException &&
          const {401, 403}.contains(error.response?.statusCode)) {
        return widget.onAccessLost();
      }
      _notify(
        error is DioException && error.response?.statusCode == 409
            ? 'Обновите показатели и повторите действие.'
            : failure,
      );
    } finally {
      if (mounted) setState(() => _request = null);
    }
  }

  Future<Uint8List?> _capture() async {
    final boundary =
        widget.chart.currentContext?.findRenderObject()
            as RenderRepaintBoundary?;
    if (boundary == null) return null;
    final image = await boundary.toImage(pixelRatio: 2);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  }

  Future<void> _save([QueryFile? file]) async {
    final preview = widget.preview;
    final result = preview.queryResult!;
    if (result.containsPii) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(
            file == null
                ? 'Скопировать результат?'
                : 'Сохранить ${file.label}?',
          ),
          content: Text(
            file == null
                ? 'В таблице могут быть личные данные. Буфер обмена доступен другим приложениям.'
                : 'В таблице могут быть личные данные. Выберите защищённую папку.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Продолжить'),
            ),
          ],
        ),
      );
      if (ok != true || !_active) return;
    }
    await _execute(
      (token) async {
        if (file == null) {
          await Clipboard.setData(ClipboardData(text: queryClipboard(preview)));
          return _notify('Результат скопирован');
        }
        final bytes = file == QueryFile.pdf
            ? await buildQueryPdf(preview, await _capture())
            : await ref
                  .read(incidentAiReplyServiceProvider)
                  .exportQuery(result.planToken!, file.name, token);
        if (!_active) return;
        final name =
            'Pulse_${DateTime.now().millisecondsSinceEpoch}.${file.name}';
        if (!result.containsPii) {
          await FileExportHelper.exportBytes(
            bytes: bytes,
            fileName: name,
            mimeType: file.mimeType,
            subject: preview.documentTitle,
          );
        } else if (kIsWeb) {
          await triggerWebDownload(bytes, name, mimeType: file.mimeType);
        } else {
          // For personal data avoid shared temporary files and the share sheet.
          await FilePicker.saveFile(
            dialogTitle: 'Сохранить результат',
            fileName: name,
            type: FileType.custom,
            allowedExtensions: [file.name],
            bytes: bytes,
          );
        }
      },
      file == null
          ? 'Не удалось скопировать результат.'
          : 'Не удалось сохранить ${file.label}.',
    );
  }

  Future<void> _rate(int value) => _execute((token) async {
    await ref
        .read(incidentAiReplyServiceProvider)
        .rateQuery(widget.preview.queryResult!.logId!, value, token);
    if (mounted) setState(() => _feedback = value);
  }, 'Не удалось сохранить оценку.');

  @override
  Widget build(BuildContext context) {
    final result = widget.preview.queryResult!;
    final hasData = widget.preview.hasData;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 4,
          children: [
            if (hasData) ...[
              IconButton(
                tooltip: 'Скопировать результат',
                onPressed: _busy ? null : () => _save(),
                icon: const Icon(Icons.copy_rounded, size: 19),
              ),
              PopupMenuButton<QueryFile>(
                tooltip: 'Экспорт результата',
                enabled: !_busy,
                icon: const Icon(Icons.file_download_outlined),
                onSelected: _save,
                itemBuilder: (_) => [
                  for (final file in QueryFile.values)
                    if (file == QueryFile.pdf || result.planToken != null)
                      PopupMenuItem(
                        value: file,
                        child: Text(
                          file == QueryFile.pdf
                              ? 'PDF с экрана'
                              : '${file.label} · пересчитать',
                        ),
                      ),
                ],
              ),
              if (result.planToken != null)
                PopupMenuButton<AssistantFormat>(
                  enabled: !_busy,
                  tooltip: 'Сформировать документ',
                  onSelected: widget.onDocument,
                  itemBuilder: (_) => [
                    for (final format in AssistantFormat.values.skip(1))
                      PopupMenuItem(value: format, child: Text(format.label)),
                  ],
                  child: const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12, horizontal: 4),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [Text('Документ'), Icon(Icons.arrow_drop_down)],
                    ),
                  ),
                ),
            ],
            if (result.logId != null)
              for (final score in [1, -1])
                IconButton(
                  tooltip: score == 1 ? 'Полезно' : 'Не помогло',
                  isSelected: _feedback == score,
                  onPressed: _busy || _feedback == score
                      ? null
                      : () => _rate(score),
                  icon: Icon(
                    score == 1
                        ? Icons.thumb_up_outlined
                        : Icons.thumb_down_outlined,
                    size: 18,
                  ),
                  selectedIcon: Icon(
                    score == 1 ? Icons.thumb_up : Icons.thumb_down,
                    size: 18,
                  ),
                ),
          ],
        ),
        if (_busy) const LinearProgressIndicator(),
      ],
    );
  }
}
