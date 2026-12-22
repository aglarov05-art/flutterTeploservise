import 'dart:async';
import 'package:universal_io/universal_io.dart';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/permission_key.dart';
import '../../services/base_api_service.dart';
import '../../services/file_export_helper.dart';
import '../../services/incident_service.dart';
import '../../services/permission_service.dart';
import '../../services/realtime_event_bus.dart';
import '../../services/retry_interceptor.dart' show offlineSkipFallbackExtraKey;
import '../../services/tenant_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/offline_write.dart';
import '../../utils/platform_info.dart';
import '../../utils/realtime_list_patcher.dart';
import '../../utils/safe_filename.dart';
import '../ios_ui.dart';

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
  final int? gisPretrialAttachmentId;
  final String? gisPretrialPdfSha256;
  final String? gisPretrialStatus;

  const IncidentAttachmentsCard({
    super.key,
    required this.incidentId,
    this.gisPretrialAttachmentId,
    this.gisPretrialPdfSha256,
    this.gisPretrialStatus,
  });

  @override
  ConsumerState<IncidentAttachmentsCard> createState() =>
      _IncidentAttachmentsCardState();
}

class _IncidentAttachmentsCardState
    extends ConsumerState<IncidentAttachmentsCard> {
  static final DateFormat _dateFormat = DateFormat('dd.MM.yyyy HH:mm');

  List<Map<String, dynamic>> _items = const [];
  int _loadVersion = 0;
  bool _refreshing = false;
  bool _loading = true;
  bool _loadFailed = false;
  bool _busy = false;

  /// id вложения, которое сейчас скачивается — показываем спиннер в его
  /// строке и блокируем повторный тап.
  int? _openingId;
  StreamSubscription<RealtimeDomainEvent>? _rtSub;

  void _subscribeRealtime() {
    _rtSub?.cancel();
    _rtSub = ref
        .read(realtimeEventBusProvider)
        .onEntity('incident_attachment', parentId: widget.incidentId)
        .listen((event) {
      if (!mounted) return;
      // Для досудебного PDF в общем WS доступны только идентификаторы.
      // Имя и право на показ определяет сервер при запросе списка.
      if (_refreshing || (event.action != RealtimeAction.delete &&
          event.entityData?['filename'] == null)) {
        _load();
        return;
      }
      final patched = RealtimeListPatcher.applyMaps(_items, event);
      if (patched != null) {
        setState(() => _items = patched);
      } else {
        _load();
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _load();
    _subscribeRealtime();
  }

  @override
  void didUpdateWidget(covariant IncidentAttachmentsCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.incidentId != widget.incidentId) {
      _items = const [];
      _loadFailed = false;
      _loading = true;
      _load();
      _subscribeRealtime();
    } else if (oldWidget.gisPretrialAttachmentId != widget.gisPretrialAttachmentId) {
      _items = _items.where((item) => item['gis_pretrial'] != true).toList();
      _load();
    }
  }

  @override
  void dispose() {
    _rtSub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final version = ++_loadVersion;
    _refreshing = true;
    try {
      final dio = ref.read(dioProvider);
      final resp =
          await dio.get('/incidents/${widget.incidentId}/attachments');
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _items = (resp.data as List).cast<Map<String, dynamic>>();
        _loading = false;
        _loadFailed = false;
      });
    } catch (_) {
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _loading = false;
        _loadFailed = true;
      });
    } finally {
      if (version == _loadVersion) _refreshing = false;
    }
  }

  Future<void> _add() async {
    final incidentId = widget.incidentId;
    final session = TenantService.sessionGeneration;
    bool active() => mounted && session == TenantService.sessionGeneration &&
        incidentId == widget.incidentId;
    // Те же форматы, что принимает сервер. PNG и WEBP тоже можно: при
    // выгрузке они переводятся в JPEG, потому что портал их не берёт.
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const [
        'pdf', 'rtf', 'doc', 'docx', 'xls', 'xlsx',
        'jpg', 'jpeg', 'tif', 'tiff', 'png', 'webp', 'zip',
      ],
      withData: kIsWeb,
    );
    final pickedFile = picked?.files.single;
    if (pickedFile == null || !active()) return;
    if (kIsWeb ? pickedFile.bytes == null : pickedFile.path == null) return;

    setState(() => _busy = true);
    try {
      final dio = ref.read(dioProvider);
      final form = FormData.fromMap({
        'file': kIsWeb
            ? MultipartFile.fromBytes(pickedFile.bytes!, filename: pickedFile.name)
            : await MultipartFile.fromFile(pickedFile.path!, filename: pickedFile.name),
      });
      if (!active()) return;
      final saved = await dio.post('/incidents/$incidentId/attachments',
          data: form);
      if (!active()) return;
      final queued = saved.extra['offline_queued'] == true;
      if (queued && saved.data is Map && saved.data['id'] is int) {
        final item = Map<String, dynamic>.from(saved.data as Map);
        _loadVersion++;
        _refreshing = false;
        setState(() {
          _loading = _loadFailed = false;
          _items = [..._items.where((it) => it['id'] != item['id']), item];
        });
      } else {
        await _load();
      }
      if (mounted && active()) {
        _toast(queued ? offlineSavedMessage : 'Документ приложен',
            queued ? AppTheme.orange(context) : AppTheme.green(context));
      }
    } on DioException catch (e) {
      final detail = e.response?.data;
      if (mounted) {
        _toast(
          detail is Map && detail['detail'] != null
              ? detail['detail'].toString()
              : 'Не удалось загрузить документ',
          AppTheme.red(context),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove(Map<String, dynamic> item) async {
    final session = TenantService.sessionGeneration;
    final pretrial = item['gis_pretrial'] == true;
    final incidentId = widget.incidentId;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        // В альбомном окне длинное имя должно быть видно до подтверждения.
        scrollable: true,
        title: Text(pretrial
            ? 'Снять досудебное уведомление?'
            : 'Удалить документ?'),
        content: Text(pretrial
            ? 'PDF и текст уведомления будут удалены из ответа. Текст оператора и другие документы сохранятся.'
            : 'Файл «${item['filename']}» больше не будет включён в архив ответа.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.red(ctx)),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted || incidentId != widget.incidentId ||
        session != TenantService.sessionGeneration) {
      return;
    }
    try {
      final removed = await ref.read(dioProvider).delete(
        '/incidents/$incidentId/attachments/${item['id']}',
        options: pretrial
            ? Options(extra: const {offlineSkipFallbackExtraKey: true})
            : null,
      );
      if (!mounted || incidentId != widget.incidentId ||
          session != TenantService.sessionGeneration) {
        return;
      }
      if (removed.extra['offline_queued'] == true) {
        _loadVersion++;
        _refreshing = false;
        setState(() => _items = _items.where((it) => it['id'] != item['id']).toList());
        _toast(offlineSavedMessage, AppTheme.orange(context));
      } else {
        await _load();
      }
    } on DioException catch (e) {
      final data = e.response?.data;
      if (mounted) {
        _toast(
          data is Map && data['detail'] is String
              ? data['detail'] as String
              : 'Не удалось удалить документ',
          AppTheme.red(context),
        );
      }
    } catch (_) {
      if (mounted) _toast('Не удалось удалить', AppTheme.red(context));
    }
  }

  Future<Uint8List> _fileBytes(Map<String, dynamic> item) async {
    final id = item['id'] as int;
    if (item['gis_pretrial'] == true) {
      if (id != widget.gisPretrialAttachmentId ||
          !ref.read(permissionStateProvider).hasPermission(PermissionKey.accountRead)) {
        throw StateError('Обновите карточку для проверки документа');
      }
      return ref.read(incidentServiceProvider).downloadGisPretrialAttachment(
        widget.incidentId, id, widget.gisPretrialPdfSha256,
      );
    }
    final resp = await ref.read(dioProvider).get<List<int>>(
      '/incidents/${widget.incidentId}/attachments/$id/file',
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(resp.data ?? const <int>[]);
  }

  /// Скачивает вложение во временную папку.
  ///
  /// Через Dio с токеном: эндпоинт под авторизацией и tenant-guard,
  /// поэтому открыть его ссылкой в браузере нельзя.
  Future<File?> _download(Map<String, dynamic> item) async {
    final id = item['id'];
    final incidentId = widget.incidentId;
    final name = safeFileName(item['filename']?.toString(),
        fallback: 'document_$id');
    setState(() => _openingId = id as int?);
    try {
      final bytes = await _fileBytes(item);
      if (!mounted || incidentId != widget.incidentId) return null;
      final dir = await getTemporaryDirectory();
      final target =
          Directory('${dir.path}/incident_attachments/$incidentId');
      await target.create(recursive: true);
      final file = File('${target.path}/${id}_$name');
      await file.writeAsBytes(bytes, flush: true);
      return file;
    } on DioException catch (e) {
      final detail = e.response?.data;
      String msg = 'Не удалось скачать документ';
      if (e.response?.statusCode == 404) {
        msg = 'Файл не найден на сервере';
      } else if (detail is Map && detail['detail'] != null) {
        msg = detail['detail'].toString();
      }
      if (mounted) _toast(msg, AppTheme.red(context));
      return null;
    } catch (e) {
      if (mounted) {
        _toast('Не удалось скачать документ: $e', AppTheme.red(context));
      }
      return null;
    } finally {
      if (mounted) setState(() => _openingId = null);
    }
  }

  static bool get _isDesktop => AppPlatform.isDesktop;

  Future<void> _downloadOnWeb(Map<String, dynamic> item) async {
    final id = item['id'];
    final incidentId = widget.incidentId;
    final name = safeFileName(item['filename']?.toString(),
        fallback: 'document_$id');
    setState(() => _openingId = id as int?);
    try {
      final bytes = await _fileBytes(item);
      if (!mounted || incidentId != widget.incidentId) return;
      await FileExportHelper.exportBytes(
        bytes: bytes,
        fileName: name,
        mimeType: item['content_type']?.toString(),
      );
      if (mounted) _toast('Скачано: $name', AppTheme.green(context));
    } catch (e) {
      if (mounted && incidentId == widget.incidentId) {
        final missing = e is DioException && e.response?.statusCode == 404;
        _toast(
          missing ? 'Файл не найден на сервере' : 'Не удалось скачать документ: $e',
          AppTheme.red(context),
        );
      }
    } finally {
      if (mounted) setState(() => _openingId = null);
    }
  }

  /// Открыть документ в системном приложении.
  ///
  /// Десктоп — программа по умолчанию для типа файла. На мобильных
  /// `file://` через url_launcher не открывается (Android запрещает
  /// отдавать file-URI другим приложениям), поэтому системное меню
  /// «Открыть в…/Поделиться».
  Future<void> _open(Map<String, dynamic> item) async {
    if (kIsWeb) {
      await _downloadOnWeb(item);
      return;
    }
    final file = await _download(item);
    if (file == null || !mounted) return;
    try {
      if (_isDesktop) {
        final ok = await launchUrl(Uri.file(file.path));
        if (!ok && mounted) {
          _toast('Нет программы для открытия файла', AppTheme.red(context));
        }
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
      if (mounted) {
        _toast('Не удалось открыть документ: $e', AppTheme.red(context));
      }
    }
  }

  /// Сохранить копию: Web — браузерное скачивание, десктоп — «Сохранить как», мобильные — share.
  Future<void> _save(Map<String, dynamic> item) async {
    if (kIsWeb) {
      await _downloadOnWeb(item);
      return;
    }
    final file = await _download(item);
    if (file == null || !mounted) return;
    try {
      final saved = await FileExportHelper.exportFile(
        sourceFile: file,
        fileName: item['filename']?.toString() ?? 'document',
        mimeType: item['content_type']?.toString(),
      );
      if (saved != null && mounted) _toast('Сохранено', AppTheme.green(context));
    } catch (e) {
      if (mounted) _toast('Не удалось сохранить: $e', AppTheme.red(context));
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
    final isDark = theme.brightness == Brightness.dark;
    final onSurface = theme.colorScheme.onSurface;
    final accent = AppTheme.accent(context);
    final perms = ref.watch(permissionStateProvider);
    final canUpload =
        !perms.isLoaded || perms.hasPermission(PermissionKey.photoCreate);
    final canDelete =
        !perms.isLoaded || perms.hasPermission(PermissionKey.photoDelete);
    final items = perms.hasPermission(PermissionKey.accountRead)
        ? _items
        : _items.where((item) => item['gis_pretrial'] != true).toList();

    return IosGlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                icon: Icons.attach_file_rounded,
                color: accent,
                size: 32,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            'Документы инцидента',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (items.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          IosStatusPill(
                            label: '${items.length}',
                            color: accent,
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Уйдут в портал вместе с ответом (ZIP-архив)',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: onSurface.withAlpha(140),
                      ),
                    ),
                  ],
                ),
              ),
              if (canUpload) ...[
                const SizedBox(width: 8),
                if (_busy)
                  SizedBox(
                    width: 34,
                    height: 34,
                    child: Center(
                      child: SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: accent,
                        ),
                      ),
                    ),
                  )
                else
                  IosCircleIconButton(
                    icon: Icons.add_rounded,
                    iconColor: accent,
                    tooltip: 'Прикрепить файл',
                    size: 34,
                    iconSize: 20,
                    onPressed: _add,
                  ),
              ],
            ],
          ),
          const SizedBox(height: 14),
          if (_loading)
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: accent,
                  ),
                ),
              ),
            )
          else ...[
            if (_loadFailed) ...[
              Text(
                items.isEmpty
                    ? 'Не удалось загрузить список документов'
                    : 'Не удалось обновить документы. Показан предыдущий список.',
                style: TextStyle(color: AppTheme.red(context)),
              ),
              TextButton.icon(
                onPressed: () {
                  setState(() => _loading = true);
                  _load();
                },
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Повторить'),
              ),
            ],
            if (items.isNotEmpty)
              _buildFileList(context, items, canDelete,
                  perms.hasPermission(PermissionKey.incidentUpdate))
            else if (!_loadFailed)
              _buildEmptyState(context, isDark, onSurface, accent, canUpload),
          ],
        ],
      ),
    );
  }

  Widget _buildEmptyState(
    BuildContext context,
    bool isDark,
    Color onSurface,
    Color accent,
    bool canUpload,
  ) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
      decoration: BoxDecoration(
        color: AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: AppTheme.glassBorder(context),
          width: AppTheme.cardBorderWidth,
        ),
      ),
      child: Column(
        children: [
          IosSquircleIcon(
            icon: Icons.upload_file_rounded,
            color: accent,
            size: 42,
          ),
          const SizedBox(height: 12),
          Text(
            'Нет прикреплённых документов',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
              color: onSurface,
              letterSpacing: -0.15,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'PDF, DOC, XLS, JPEG, TIFF, ZIP. PNG конвертируется в JPEG при выгрузке.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              height: 1.35,
              color: onSurface.withAlpha(135),
            ),
          ),
          if (canUpload) ...[
            const SizedBox(height: 14),
            FilledButton.tonalIcon(
              onPressed: _busy ? null : _add,
              style: FilledButton.styleFrom(
                backgroundColor: accent.withAlpha(isDark ? 42 : 26),
                foregroundColor: accent,
                elevation: 0,
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                visualDensity: VisualDensity.compact,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                textStyle: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              icon: const Icon(Icons.attach_file_rounded, size: 17),
              label: const Text('Прикрепить файл'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFileList(
    BuildContext context,
    List<Map<String, dynamic>> items,
    bool canDelete,
    bool canEditAnswer,
  ) {
    final borderColor = AppTheme.glassBorder(context);
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: borderColor,
          width: AppTheme.cardBorderWidth,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (int i = 0; i < items.length; i++) ...[
            _tile(items[i], canDelete: canDelete &&
                (items[i]['gis_pretrial'] != true ||
                    (canEditAnswer && widget.gisPretrialStatus == 'draft' &&
                        items[i]['id'] == widget.gisPretrialAttachmentId))),
            if (i < items.length - 1)
              Divider(
                height: 0.75,
                thickness: 0.75,
                indent: 58,
                endIndent: 12,
                color: borderColor,
              ),
          ],
        ],
      ),
    );
  }

  Widget _tile(Map<String, dynamic> item, {required bool canDelete}) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final name = item['filename']?.toString() ?? 'Документ';
    final loading = _openingId != null && _openingId == item['id'];
    final locked = _openingId != null;
    final accent = AppTheme.accent(context);
    final fileVisual = _fileVisual(context, name);
    final sizeText = _size(item['file_size']);
    final dateText = _formatDate(item['created_at'] ?? item['uploaded_at']);
    final metadata =
        dateText != null ? '$sizeText · $dateText' : sizeText;

    final actions = Wrap(
      alignment: WrapAlignment.end,
      spacing: 6,
      runSpacing: 6,
      children: [
        if (loading)
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: accent.withAlpha(24),
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: SizedBox(
              width: 15,
              height: 15,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: accent,
              ),
            ),
          )
        else
          IosCircleIconButton(
            icon: Icons.open_in_new_rounded,
            iconColor: accent,
            tooltip: _isDesktop ? 'Открыть' : 'Открыть / Поделиться',
            size: 32,
            iconSize: 16,
            onPressed: locked ? null : () => _open(item),
          ),
        IosCircleIconButton(
          icon: _isDesktop
              ? Icons.download_rounded
              : Icons.ios_share_rounded,
          iconColor: accent,
          tooltip: _isDesktop ? 'Сохранить' : 'Сохранить / Поделиться',
          size: 32,
          iconSize: 16,
          onPressed: locked ? null : () => _save(item),
        ),
        if (canDelete) ...[
          IosCircleIconButton(
            icon: Icons.delete_outline_rounded,
            iconColor: AppTheme.red(context),
            tooltip: 'Удалить',
            size: 32,
            iconSize: 16,
            onPressed: locked ? null : () => _remove(item),
          ),
        ],
      ],
    );

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: locked ? null : () => _open(item),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxWidth < 420;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Row(
                    children: [
                      IosSquircleIcon(
                        icon: fileVisual.icon,
                        color: fileVisual.color,
                        size: 36,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              name,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                color: onSurface,
                                letterSpacing: -0.1,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              metadata,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: onSurface.withAlpha(135),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (!compact) ...[
                        const SizedBox(width: 8),
                        actions,
                      ],
                    ],
                  ),
                  if (compact) ...[
                    const SizedBox(height: 8),
                    actions,
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  ({IconData icon, Color color}) _fileVisual(
    BuildContext context,
    String name,
  ) {
    final lower = name.toLowerCase();
    if (lower.endsWith('.pdf')) {
      return (icon: Icons.picture_as_pdf_rounded, color: AppTheme.red(context));
    }
    if (RegExp(r'\.(docx?|rtf)$').hasMatch(lower)) {
      return (icon: Icons.description_rounded, color: AppTheme.accent(context));
    }
    if (RegExp(r'\.(xlsx?|csv)$').hasMatch(lower)) {
      return (icon: Icons.table_chart_rounded, color: AppTheme.green(context));
    }
    if (RegExp(r'\.(zip|rar|7z)$').hasMatch(lower)) {
      return (icon: Icons.folder_zip_rounded, color: AppTheme.orange(context));
    }
    if (RegExp(r'\.(jpe?g|png|webp|tiff?)$').hasMatch(lower)) {
      return (icon: Icons.image_rounded, color: AppTheme.systemPurple);
    }
    return (
      icon: Icons.insert_drive_file_rounded,
      color: AppTheme.systemIndigo,
    );
  }

  String? _formatDate(dynamic raw) {
    if (raw == null) return null;
    final parsed = DateTime.tryParse(raw.toString());
    if (parsed == null) return null;
    return _dateFormat.format(parsed.toLocal());
  }

  String _size(dynamic bytes) {
    final n = (bytes is num) ? bytes.toInt() : 0;
    if (n <= 0) return '—';
    if (n < 1024) return '$n Б';
    if (n < 1024 * 1024) return '${(n / 1024).toStringAsFixed(0)} КБ';
    return '${(n / (1024 * 1024)).toStringAsFixed(1)} МБ';
  }
}
