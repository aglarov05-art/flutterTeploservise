import 'dart:io';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../services/base_api_service.dart';
import '../../services/file_export_helper.dart';
import '../../utils/safe_filename.dart';

import '../../utils/app_theme.dart';

/// Документы инцидента: PDF и прочие файлы к ответу на обращение.
///
/// Отдельно от фото: фото проходит через Pillow и получает миниатюру,
/// PDF так обработать нельзя. Раздел стоит рядом с фотографиями, чтобы
/// для оператора это были «вложения инцидента» в одном месте.
///
/// Эти файлы уезжают в ZIP-архив ответа: портал принимает вложения
/// только архивом, где основной файл «0.xlsx», а приложенные названы
/// числами («1.pdf», «2.jpg»).
class IncidentAttachmentsCard extends ConsumerStatefulWidget {
  final int incidentId;

  const IncidentAttachmentsCard({super.key, required this.incidentId});

  @override
  ConsumerState<IncidentAttachmentsCard> createState() =>
      _IncidentAttachmentsCardState();
}

class _IncidentAttachmentsCardState
    extends ConsumerState<IncidentAttachmentsCard> {
  List<Map<String, dynamic>> _items = const [];
  bool _loading = true;
  bool _busy = false;

  /// id вложения, которое сейчас скачивается — показываем спиннер в его
  /// строке и блокируем повторный тап.
  int? _openingId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final dio = ref.read(dioProvider);
      final resp =
          await dio.get('/incidents/${widget.incidentId}/attachments');
      if (!mounted) return;
      setState(() {
        _items = (resp.data as List).cast<Map<String, dynamic>>();
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _add() async {
    // Те же форматы, что принимает сервер. PNG и WEBP тоже можно: при
    // выгрузке они переводятся в JPEG, потому что портал их не берёт.
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const [
        'pdf', 'rtf', 'doc', 'docx', 'xls', 'xlsx',
        'jpg', 'jpeg', 'tif', 'tiff', 'png', 'webp', 'zip',
      ],
    );
    final path = picked?.files.single.path;
    if (path == null) return;

    setState(() => _busy = true);
    try {
      final dio = ref.read(dioProvider);
      final form = FormData.fromMap({
        'file': await MultipartFile.fromFile(path),
      });
      await dio.post('/incidents/${widget.incidentId}/attachments',
          data: form);
      await _load();
      _toast('Документ приложен', AppTheme.successGreen);
    } on DioException catch (e) {
      final detail = e.response?.data;
      _toast(
        detail is Map && detail['detail'] != null
            ? detail['detail'].toString()
            : 'Не удалось загрузить документ',
        AppTheme.errorRed,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove(Map<String, dynamic> item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удалить документ?'),
        content: Text('«${item['filename']}» больше не уедет в портал.',
            style: const TextStyle(fontSize: 13)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Удалить')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ref
          .read(dioProvider)
          .delete('/incidents/${widget.incidentId}/attachments/${item['id']}');
      await _load();
    } catch (_) {
      _toast('Не удалось удалить', AppTheme.errorRed);
    }
  }

  /// Скачивает вложение во временную папку.
  ///
  /// Через Dio с токеном: эндпоинт под авторизацией и tenant-guard,
  /// поэтому открыть его ссылкой в браузере нельзя.
  Future<File?> _download(Map<String, dynamic> item) async {
    final id = item['id'];
    final name = safeFileName(item['filename']?.toString(),
        fallback: 'document_$id');
    setState(() => _openingId = id as int?);
    try {
      final dir = await getTemporaryDirectory();
      final target =
          Directory('${dir.path}/incident_attachments/${widget.incidentId}');
      await target.create(recursive: true);
      final file = File('${target.path}/${id}_$name');
      // Вложение после загрузки не меняется (правка = удалить и загрузить
      // заново, с новым id), поэтому скачанный ранее файл переиспользуем.
      if (await file.exists() && await file.length() > 0) return file;

      final resp = await ref.read(dioProvider).get<List<int>>(
            '/incidents/${widget.incidentId}/attachments/$id/file',
            options: Options(responseType: ResponseType.bytes),
          );
      await file.writeAsBytes(resp.data ?? const [], flush: true);
      return file;
    } on DioException catch (e) {
      final detail = e.response?.data;
      String msg = 'Не удалось скачать документ';
      if (e.response?.statusCode == 404) {
        msg = 'Файл не найден на сервере';
      } else if (detail is Map && detail['detail'] != null) {
        msg = detail['detail'].toString();
      }
      _toast(msg, AppTheme.errorRed);
      return null;
    } catch (e) {
      _toast('Не удалось скачать документ: $e', AppTheme.errorRed);
      return null;
    } finally {
      if (mounted) setState(() => _openingId = null);
    }
  }

  static bool get _isDesktop =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  /// Открыть документ в системном приложении.
  ///
  /// Десктоп — программа по умолчанию для типа файла. На мобильных
  /// `file://` через url_launcher не открывается (Android запрещает
  /// отдавать file-URI другим приложениям), поэтому системное меню
  /// «Открыть в…/Поделиться».
  Future<void> _open(Map<String, dynamic> item) async {
    final file = await _download(item);
    if (file == null || !mounted) return;
    try {
      if (_isDesktop) {
        final ok = await launchUrl(Uri.file(file.path));
        if (!ok) _toast('Нет программы для открытия файла', AppTheme.errorRed);
      } else {
        final box = context.findRenderObject() as RenderBox?;
        await SharePlus.instance.share(ShareParams(
          files: [
            XFile(file.path, mimeType: item['content_type']?.toString()),
          ],
          // iPad без точки привязки падает.
          sharePositionOrigin: box != null
              ? box.localToGlobal(Offset.zero) & box.size
              : const Rect.fromLTWH(0, 0, 100, 100),
        ));
      }
    } catch (e) {
      _toast('Не удалось открыть документ: $e', AppTheme.errorRed);
    }
  }

  /// Сохранить копию: десктоп — «Сохранить как», мобильные — share.
  Future<void> _save(Map<String, dynamic> item) async {
    final file = await _download(item);
    if (file == null || !mounted) return;
    try {
      final saved = await FileExportHelper.exportFile(
        sourceFile: file,
        fileName: item['filename']?.toString() ?? 'document',
        mimeType: item['content_type']?.toString(),
      );
      if (saved != null) _toast('Сохранено', AppTheme.successGreen);
    } catch (e) {
      _toast('Не удалось сохранить: $e', AppTheme.errorRed);
    }
  }

  void _toast(String text, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), backgroundColor: color),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(Icons.attach_file,
                  size: 20, color: Colors.blue.withValues(alpha: 0.7)),
              const SizedBox(width: 8),
              Expanded(
                child: Text('Документы инцидента',
                    style: theme.textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.bold)),
              ),
              if (_busy)
                const SizedBox(
                    width: 20, height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2))
              else
                Container(
                  decoration: BoxDecoration(
                    color: Colors.blue.withValues(alpha: 0.2),
                    shape: BoxShape.circle,
                  ),
                  child: IconButton(
                    icon: const Icon(Icons.add, color: Colors.blue, size: 20),
                    onPressed: _add,
                    constraints:
                        const BoxConstraints(minWidth: 32, minHeight: 32),
                    padding: EdgeInsets.zero,
                  ),
                ),
            ]),
            const SizedBox(height: 4),
            Text(
              'Уедут в портал вместе с ответом на обращение (ZIP-архив)',
              style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
            ),
            const SizedBox(height: 12),
            if (_loading)
              const Center(
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: SizedBox(
                      width: 22, height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2)),
                ),
              )
            else if (_items.isEmpty)
              Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Column(children: [
                    const Text('Нет документов',
                        style: TextStyle(color: Colors.grey, fontSize: 14)),
                    const SizedBox(height: 6),
                    InkWell(
                      onTap: _add,
                      child: const Text('Выбрать файл',
                          style: TextStyle(
                              color: Colors.blue,
                              fontSize: 14,
                              fontWeight: FontWeight.bold)),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'PDF, DOC, XLS, JPEG, TIFF, ZIP. PNG тоже можно — '
                      'при выгрузке он станет JPEG, портал PNG не принимает.',
                      textAlign: TextAlign.center,
                      style:
                          TextStyle(fontSize: 11, color: Colors.grey.shade500),
                    ),
                  ]),
                ),
              )
            else
              ..._items.map(_tile),
          ],
        ),
      ),
    );
  }

  Widget _tile(Map<String, dynamic> item) {
    final name = item['filename']?.toString() ?? 'Документ';
    final loading = _openingId != null && _openingId == item['id'];
    final locked = _openingId != null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(children: [
        Expanded(
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: locked ? null : () => _open(item),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(children: [
                if (loading)
                  const SizedBox(
                      width: 20, height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2))
                else
                  Icon(_icon(name), size: 20, color: Colors.blue.shade400),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(name,
                          style: const TextStyle(
                              fontSize: 13, color: AppTheme.primaryBlue),
                          overflow: TextOverflow.ellipsis),
                      Text(_size(item['file_size']),
                          style: TextStyle(
                              fontSize: 11, color: Colors.grey.shade500)),
                    ],
                  ),
                ),
              ]),
            ),
          ),
        ),
        IconButton(
          tooltip: 'Сохранить',
          icon: Icon(Icons.download_rounded,
              size: 20, color: Colors.blue.shade300),
          onPressed: locked ? null : () => _save(item),
          constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
          padding: EdgeInsets.zero,
        ),
        IconButton(
          tooltip: 'Удалить',
          icon: Icon(Icons.delete_outline,
              size: 20, color: Colors.red.shade300),
          onPressed: () => _remove(item),
          constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
          padding: EdgeInsets.zero,
        ),
      ]),
    );
  }

  IconData _icon(String name) {
    final lower = name.toLowerCase();
    if (lower.endsWith('.pdf')) return Icons.picture_as_pdf;
    if (lower.endsWith('.zip')) return Icons.folder_zip;
    if (RegExp(r'\.(jpe?g|png|webp|tiff?)$').hasMatch(lower)) {
      return Icons.image;
    }
    return Icons.description;
  }

  String _size(dynamic bytes) {
    final n = (bytes is num) ? bytes.toInt() : 0;
    if (n <= 0) return '—';
    if (n < 1024) return '$n Б';
    if (n < 1024 * 1024) return '${(n / 1024).toStringAsFixed(0)} КБ';
    return '${(n / (1024 * 1024)).toStringAsFixed(1)} МБ';
  }
}
