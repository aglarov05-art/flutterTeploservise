import '../offline_photo_image.dart';
import 'dart:async';
import 'package:universal_io/universal_io.dart';
import 'dart:ui';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show Uint8List, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/incident_models.dart';
import '../../models/location_models.dart';
import '../../models/permission_key.dart';
import '../../providers/map_providers.dart';
import '../../repositories/sync_repository.dart';
import '../../services/base_api_service.dart';
import '../../services/file_export_helper.dart';
import '../../services/location_service.dart';
import '../../services/permission_service.dart';
import '../../services/realtime_event_bus.dart';
import '../../utils/realtime_list_patcher.dart';
import '../../utils/app_theme.dart';
import '../../utils/media_permission_helper.dart';
import '../../utils/platform_info.dart';
import '../../utils/upload_file.dart';
import '../base_card.dart';
import '../fullscreen_image_viewer.dart';
import '../house_document_upload_dialog.dart';
import '../ios_ui.dart';

/// Карточка фотографий дома (iOS 27.2.1 Liquid Glass, Desktop & Mobile).
class HousePhotosCard extends ConsumerStatefulWidget {
  final SavedLocationResponse location;

  const HousePhotosCard({super.key, required this.location});

  @override
  ConsumerState<HousePhotosCard> createState() => _HousePhotosCardState();
}

class _HousePhotosCardState extends ConsumerState<HousePhotosCard> {
  bool _uploading = false;
  final Set<int> _deletingPhotoIds = {};

  bool get _isDesktop => AppPlatform.isDesktop;

  Future<void> _pickAndUpload() async {
    if (_uploading) return;

    UploadFile? upload;

    try {
      if (kIsWeb || _isDesktop) {
        final result = await FilePicker.pickFiles(
          type: FileType.image,
          withData: kIsWeb,
        );
        if (result == null || result.files.isEmpty) return;
        upload = UploadFile.fromPlatformFile(result.files.first);
      } else {
        final source = await showModalBottomSheet<ImageSource>(
          context: context,
          backgroundColor: Theme.of(context).colorScheme.surface,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(
              top: Radius.circular(AppTheme.sheetCornerRadius),
            ),
          ),
          builder: (ctx) => SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const IosSheetHeader(
                  title: 'Добавить фото',
                  subtitle: 'Выберите источник изображения',
                  icon: Icons.add_a_photo_rounded,
                  iconColor: AppTheme.systemPink,
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  child: IosGroupedSection(
                    children: [
                      IosNavTile(
                        icon: Icons.camera_alt_rounded,
                        iconColor: AppTheme.systemMint,
                        title: 'Камера',
                        subtitle: 'Сделать снимок сейчас',
                        onTap: () => Navigator.pop(ctx, ImageSource.camera),
                      ),
                      IosNavTile(
                        icon: Icons.photo_library_rounded,
                        iconColor: AppTheme.accent(ctx),
                        title: 'Галерея',
                        subtitle: 'Выбрать фото с устройства',
                        onTap: () => Navigator.pop(ctx, ImageSource.gallery),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );

        if (source == null || !mounted) return;

        final picker = ImagePicker();
        final image = await picker.pickImage(
          source: source,
          imageQuality: 75,
        );
        if (image != null) {
          upload = await UploadFile.fromXFile(image);
        }
      }

      if (upload == null || !mounted) return;

      setState(() => _uploading = true);

      final locationService = ref.read(locationServiceProvider);
      final PhotoInfo saved;
      if (upload.hasBytes) {
        saved = await locationService.uploadLocationPhotoBytes(
          widget.location.id,
          upload.bytes!,
          filename: upload.name,
        );
      } else {
        saved = await locationService.uploadLocationPhoto(
          widget.location.id,
          upload.path!,
        );
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(saved.id < 0 ? 'Фотография сохранена на устройстве' : 'Фотография загружена'),
            backgroundColor: AppTheme.green(context),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        handleMediaPickerError(context, e, fallbackPrefix: 'Ошибка загрузки фото');
      }
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _deletePhoto(int photoId) async {
    if (_deletingPhotoIds.contains(photoId)) return;

    final confirm = await showIosConfirmDialog(
      context,
      title: 'Удалить фотографию?',
      message: 'Фотография дома будет удалена без возможности восстановления.',
      confirmLabel: 'Удалить',
      isDestructive: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!confirm || !mounted) return;

    setState(() => _deletingPhotoIds.add(photoId));
    try {
      await ref
          .read(locationServiceProvider)
          .deleteLocationPhoto(widget.location.id, photoId);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Фотография удалена'),
            backgroundColor: AppTheme.green(context),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка удаления фото: $e'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _deletingPhotoIds.remove(photoId));
    }
  }

  void _openFullscreen(
    BuildContext context,
    List<PhotoInfo> photos,
    int index,
  ) {
    final changes = ref.read(syncRepositoryProvider).watchHousePhotos(widget.location.id);
    Navigator.push(
      context,
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 220),
        reverseTransitionDuration: const Duration(milliseconds: 180),
        pageBuilder: (_, _, _) => FullscreenImageViewer(
          photos: photos,
          changes: changes,
          initialIndex: index,
          title: widget.location.name,
        ),
        transitionsBuilder: (_, animation, _, child) {
          final curved = CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
          );
          return FadeTransition(
            opacity: curved,
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.96, end: 1.0).animate(curved),
              child: child,
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final onSurface = theme.colorScheme.onSurface;
    // Читаем фото напрямую из реактивного Drift-потока watchHousePhotos (без invalidate карты)
    final driftPhotosAsync = ref.watch(housePhotosProvider(widget.location.id));
    final photos = driftPhotosAsync.asData?.value ??
        widget.location.photos ??
        const <PhotoInfo>[];

    final perms = ref.watch(permissionStateProvider);
    final canUpload =
        !perms.isLoaded || perms.hasPermission(PermissionKey.photoCreate);
    final canDelete =
        !perms.isLoaded || perms.hasPermission(PermissionKey.photoDelete);

    return BaseCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const IosSquircleIcon(
                icon: Icons.photo_library_rounded,
                color: AppTheme.systemPink,
                size: 32,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        'Фотографии дома',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (photos.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      IosStatusPill(
                        label: '${photos.length}',
                        color: AppTheme.systemPink,
                      ),
                    ],
                  ],
                ),
              ),
              if (canUpload) ...[
                const SizedBox(width: 8),
                if (_uploading)
                  const SizedBox(
                    width: 34,
                    height: 34,
                    child: Center(
                      child: SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppTheme.systemPink,
                        ),
                      ),
                    ),
                  )
                else
                  IosCircleIconButton(
                    icon: Icons.add_a_photo_rounded,
                    iconColor: AppTheme.systemPink,
                    tooltip: 'Добавить фото',
                    size: 34,
                    iconSize: 18,
                    onPressed: _pickAndUpload,
                  ),
              ],
            ],
          ),
          const SizedBox(height: 14),
          if (photos.isEmpty)
            _buildEmptyState(context, isDark, onSurface, canUpload)
          else
            _buildPhotoGrid(context, photos, canDelete: canDelete),
        ],
      ),
    );
  }

  Widget _buildEmptyState(
    BuildContext context,
    bool isDark,
    Color onSurface,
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
          const IosSquircleIcon(
            icon: Icons.add_photo_alternate_rounded,
            color: AppTheme.systemPink,
            size: 42,
          ),
          const SizedBox(height: 12),
          Text(
            'Нет фотографий',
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
            !canUpload
                ? 'Фотографии этого дома ещё не добавлены'
                : (kIsWeb || _isDesktop)
                    ? 'Выберите файл изображения с компьютера'
                    : 'Сделайте снимок или выберите из галереи',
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
              onPressed: _uploading ? null : _pickAndUpload,
              style: FilledButton.styleFrom(
                backgroundColor:
                    AppTheme.systemPink.withAlpha(isDark ? 42 : 26),
                foregroundColor: AppTheme.systemPink,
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
              icon: const Icon(Icons.add_a_photo_rounded, size: 17),
              label: const Text('Добавить фото'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPhotoGrid(
    BuildContext context,
    List<PhotoInfo> photos, {
    required bool canDelete,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final crossAxisCount = width >= 520
            ? 4
            : width >= 300
                ? 3
                : 2;

        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: photos.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            crossAxisSpacing: 10,
            mainAxisSpacing: 10,
            childAspectRatio: 1.0,
          ),
          itemBuilder: (context, index) => _buildPhotoTile(
            context,
            photos: photos,
            index: index,
            canDelete: canDelete,
          ),
        );
      },
    );
  }

  Widget _buildPhotoTile(
    BuildContext context, {
    required List<PhotoInfo> photos,
    required int index,
    required bool canDelete,
  }) {
    final photo = photos[index];
    final colorScheme = Theme.of(context).colorScheme;
    final isDeleting = _deletingPhotoIds.contains(photo.id);
    final imageUrl =
        (photo.thumbnailUrl != null && photo.thumbnailUrl!.isNotEmpty)
            ? photo.thumbnailUrl!
            : photo.url;

    return Container(
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: AppTheme.glassBorder(context),
          width: AppTheme.cardBorderWidth,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // InkWell лежит ПОД кнопкой удаления, чтобы не перехватывать нажатия на «×».
          Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: isDeleting
                  ? null
                  : () => _openFullscreen(context, photos, index),
              child: !kIsWeb && photo.url.startsWith('file:')
                  ? Image.file(
                      File.fromUri(Uri.parse(photo.url)),
                      fit: BoxFit.cover,
                      errorBuilder: (ctx, _, _) => _brokenImagePlaceholder(ctx),
                    )
                  : OfflinePhotoImage(
                      imageUrl,
                      fit: BoxFit.cover,
                      loadingBuilder: (ctx, child, loadingProgress) {
                        if (loadingProgress == null) return child;
                        return Center(
                          child: SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: AppTheme.systemPink,
                              value: loadingProgress.expectedTotalBytes != null
                                  ? loadingProgress.cumulativeBytesLoaded /
                                      loadingProgress.expectedTotalBytes!
                                  : null,
                            ),
                          ),
                        );
                      },
                      errorBuilder: (ctx, _, _) => _brokenImagePlaceholder(ctx),
                    ),
            ),
          ),
          if (isDeleting)
            Positioned.fill(
              child: Container(
                color: colorScheme.scrim.withAlpha(135),
                alignment: Alignment.center,
                child: const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                ),
              ),
            )
          else if (canDelete)
            Positioned(
              top: 6,
              right: 6,
              child: Tooltip(
                message: 'Удалить фото',
                child: ClipOval(
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
                    child: Material(
                      color: colorScheme.scrim.withAlpha(135),
                      shape: CircleBorder(
                        side: BorderSide(
                          color: Colors.white.withAlpha(65),
                          width: 0.7,
                        ),
                      ),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () => _deletePhoto(photo.id),
                        child: const SizedBox(
                          width: 26,
                          height: 26,
                          child: Icon(
                            Icons.close_rounded,
                            color: Colors.white,
                            size: 15,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _brokenImagePlaceholder(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      color: colorScheme.surfaceContainerHighest,
      alignment: Alignment.center,
      child: Icon(
        Icons.broken_image_rounded,
        color: colorScheme.onSurface.withAlpha(110),
        size: 28,
      ),
    );
  }
}

/// Открывает bottom sheet документов дома (iOS 27.2.1 Liquid Glass).
Future<void> showHouseDocumentsSheet(
  BuildContext context, {
  required int locationId,
  required String houseName,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _HouseDocumentsSheet(
      locationId: locationId,
      houseName: houseName,
    ),
  );
}

class _HouseDocumentsSheet extends ConsumerStatefulWidget {
  final int locationId;
  final String houseName;

  const _HouseDocumentsSheet({
    required this.locationId,
    required this.houseName,
  });

  @override
  ConsumerState<_HouseDocumentsSheet> createState() =>
      _HouseDocumentsSheetState();
}

class _HouseDocumentsSheetState extends ConsumerState<_HouseDocumentsSheet> {
  List<Map<String, dynamic>> _documents = const [];
  bool _loading = true;
  bool _uploading = false;
  final Set<String> _downloadingKeys = {};
  final Set<int> _deletingIds = {};
  StreamSubscription<RealtimeDomainEvent>? _rtSub;

  @override
  void initState() {
    super.initState();
    _loadDocuments();
    _rtSub = ref
        .read(realtimeEventBusProvider)
        .onEntity('house_document', locationId: widget.locationId)
        .listen((event) {
      if (!mounted) return;
      final patched = RealtimeListPatcher.applyMaps(_documents, event);
      if (patched != null) {
        setState(() => _documents = patched);
      } else {
        _loadDocuments(silent: true);
      }
    });
  }

  @override
  void dispose() {
    _rtSub?.cancel();
    super.dispose();
  }

  Future<void> _loadDocuments({bool silent = false}) async {
    if (mounted && !silent) {
      setState(() => _loading = true);
    }
    try {
      final dio = ref.read(dioProvider);
      final resp =
          await dio.get('/house-documents/by-location/${widget.locationId}');
      final data = resp.data;
      final list = data is List
          ? data
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList()
          : <Map<String, dynamic>>[];
      if (mounted) {
        setState(() {
          _documents = list;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _documents = const [];
          _loading = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Не удалось загрузить список документов: $e'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
    }
  }

  Future<void> _uploadDocument() async {
    if (_uploading) return;

    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      withData: kIsWeb,
      allowedExtensions: [
        'pdf',
        'doc',
        'docx',
        'jpg',
        'jpeg',
        'png',
        'xls',
        'xlsx',
      ],
    );
    if (result == null || result.files.isEmpty) return;

    final file = result.files.first;
    if ((kIsWeb ? file.bytes == null : file.path == null) || !mounted) return;

    final dio = ref.read(dioProvider);
    final meta = await showHouseDocumentUploadDialog(
      context,
      dio,
      initialTitle: file.name,
    );
    if (meta == null || !mounted) return;

    setState(() => _uploading = true);
    try {
      final formMap = <String, dynamic>{
        'location_id': widget.locationId,
        'document_type': meta['document_type'] ?? 'other',
        'title': meta['title'] ?? file.name,
        'file': (kIsWeb || file.path == null)
            ? MultipartFile.fromBytes(file.bytes ?? const <int>[], filename: file.name)
            : await MultipartFile.fromFile(file.path!, filename: file.name),
      };
      if ((meta['description'] ?? '').isNotEmpty) {
        formMap['description'] = meta['description'];
      }
      final formData = FormData.fromMap(formMap);
      final saved = await dio.post('/house-documents/upload', data: formData);
      await _loadDocuments();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(saved.extra['offline_queued'] == true
                ? 'Документ сохранён и будет отправлен при появлении связи'
                : 'Документ загружен'),
            backgroundColor: AppTheme.green(context),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка загрузки документа: $e'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _downloadDocument(Map<String, dynamic> doc) async {
    final downloadUrl = doc['download_url'] as String? ?? '';
    if (downloadUrl.isEmpty) return;

    final key = '${doc['id'] ?? downloadUrl}';
    if (_downloadingKeys.contains(key)) return;

    final title =
        doc['title'] as String? ?? doc['filename'] as String? ?? 'Документ';
    final filename = doc['filename'] as String?;
    final suggestedName =
        (filename != null && filename.trim().isNotEmpty) ? filename.trim() : title;

    setState(() => _downloadingKeys.add(key));
    try {
      final dio = ref.read(dioProvider);
      var endpoint = downloadUrl;
      if (endpoint.startsWith('/api/v1/')) {
        endpoint = endpoint.substring('/api/v1'.length);
      }

      final response = await dio.get<List<int>>(
        endpoint,
        options: Options(responseType: ResponseType.bytes),
      );
      final bytes = response.data ?? const <int>[];

      if (kIsWeb) {
        await FileExportHelper.exportBytes(
          bytes: Uint8List.fromList(bytes),
          fileName: suggestedName,
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Скачано: $suggestedName'),
              backgroundColor: AppTheme.green(context),
            ),
          );
        }
        return;
      }

      final savePath = await FilePicker.saveFile(
        dialogTitle: 'Сохранить документ',
        fileName: suggestedName,
        type: FileType.any,
        bytes: Uint8List.fromList(bytes),
      );
      if (savePath == null) return;

      // На desktop bytes не записываются автоматически.
      if (AppPlatform.isDesktop) {
        final file = File(savePath);
        await file.writeAsBytes(bytes);
      }

      if (mounted) {
        final savedName = savePath.split(AppPlatform.pathSeparator).last;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Сохранено: $savedName'),
            backgroundColor: AppTheme.green(context),
            action: SnackBarAction(
              label: 'Открыть',
              textColor: Colors.white,
              onPressed: () => launchUrl(Uri.file(savePath)),
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка скачивания: $e'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _downloadingKeys.remove(key));
    }
  }

  Future<void> _deleteDocument(Map<String, dynamic> doc) async {
    final docId = (doc['id'] as num?)?.toInt();
    if (docId == null || _deletingIds.contains(docId)) return;

    final title =
        doc['title'] as String? ?? doc['filename'] as String? ?? 'документ';

    final confirm = await showIosConfirmDialog(
      context,
      title: 'Удалить документ?',
      message: 'Документ «$title» будет безвозвратно удалён.',
      confirmLabel: 'Удалить',
      isDestructive: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!confirm || !mounted) return;

    setState(() => _deletingIds.add(docId));
    try {
      final dio = ref.read(dioProvider);
      await dio.delete('/house-documents/$docId');
      await _loadDocuments();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Документ удалён'),
            backgroundColor: AppTheme.green(context),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка удаления: $e'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _deletingIds.remove(docId));
    }
  }

  (IconData, Color) _fileVisual(BuildContext context, String contentType) {
    final ct = contentType.toLowerCase();
    if (ct.contains('pdf')) {
      return (Icons.picture_as_pdf_rounded, AppTheme.red(context));
    }
    if (ct.contains('image')) {
      return (Icons.image_rounded, AppTheme.systemPurple);
    }
    if (ct.contains('word') || ct.contains('doc')) {
      return (Icons.description_rounded, AppTheme.accent(context));
    }
    if (ct.contains('excel') || ct.contains('sheet') || ct.contains('xls')) {
      return (Icons.table_chart_rounded, AppTheme.green(context));
    }
    return (Icons.insert_drive_file_rounded, AppTheme.systemIndigo);
  }

  String _formatSize(int fileSize) {
    if (fileSize < 1024) return '$fileSize Б';
    if (fileSize < 1024 * 1024) {
      return '${(fileSize / 1024).toStringAsFixed(1)} КБ';
    }
    return '${(fileSize / (1024 * 1024)).toStringAsFixed(1)} МБ';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return DraggableScrollableSheet(
      initialChildSize: 0.72,
      minChildSize: 0.45,
      maxChildSize: 0.96,
      expand: false,
      builder: (ctx, scrollController) {
        return Container(
          decoration: BoxDecoration(
            color: theme.scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(AppTheme.sheetCornerRadius),
            ),
            border: Border.all(
              color: AppTheme.glassBorder(ctx),
              width: AppTheme.cardBorderWidth,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: SafeArea(
            top: false,
            child: Column(
              children: [
                IosSheetHeader(
                  title: 'Документы',
                  subtitle: widget.houseName,
                  icon: Icons.folder_rounded,
                  iconColor: AppTheme.systemIndigo,
                  actions: [
                    if (_uploading)
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 6),
                        child: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AppTheme.systemIndigo,
                          ),
                        ),
                      )
                    else
                      IosCircleIconButton(
                        icon: Icons.upload_file_rounded,
                        iconColor: AppTheme.systemIndigo,
                        tooltip: 'Загрузить документ',
                        size: 32,
                        iconSize: 18,
                        onPressed: _uploadDocument,
                      ),
                  ],
                ),
                Expanded(
                  child: _loading
                      ? const Center(
                          child: CircularProgressIndicator(
                            color: AppTheme.systemIndigo,
                          ),
                        )
                      : _documents.isEmpty
                          ? IosEmptyState(
                              icon: Icons.folder_open_rounded,
                              iconColor: AppTheme.systemIndigo,
                              title: 'Нет документов',
                              subtitle:
                                  'Загрузите техпаспорт, акты, договоры или другие файлы по дому',
                              action: FilledButton.tonalIcon(
                                onPressed: _uploading ? null : _uploadDocument,
                                style: FilledButton.styleFrom(
                                  backgroundColor: AppTheme.systemIndigo
                                      .withAlpha(isDark ? 46 : 26),
                                  foregroundColor: AppTheme.systemIndigo,
                                  elevation: 0,
                                ),
                                icon: const Icon(
                                  Icons.upload_file_rounded,
                                  size: 18,
                                ),
                                label: const Text('Загрузить документ'),
                              ),
                            )
                          : ListView(
                              controller: scrollController,
                              padding:
                                  const EdgeInsets.fromLTRB(16, 14, 16, 24),
                              children: [
                                IosGlassCard(
                                  child: Material(
                                    type: MaterialType.transparency,
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        for (int i = 0;
                                            i < _documents.length;
                                            i++) ...[
                                          _buildDocumentRow(
                                            ctx,
                                            _documents[i],
                                          ),
                                          if (i < _documents.length - 1)
                                            Divider(
                                              height: 0.75,
                                              thickness: 0.75,
                                              color: AppTheme.glassBorder(ctx),
                                              indent: 64,
                                              endIndent: 16,
                                            ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildDocumentRow(BuildContext context, Map<String, dynamic> doc) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final accent = AppTheme.accent(context);
    final red = AppTheme.red(context);

    final docId = (doc['id'] as num?)?.toInt();
    final contentType = doc['content_type'] as String? ?? '';
    final title =
        doc['title'] as String? ?? doc['filename'] as String? ?? 'Документ';
    final typeLabel = (doc['document_type_label'] as String? ?? '').trim();
    final description = (doc['description'] as String? ?? '').trim();
    final fileSize = (doc['file_size'] as num?)?.toInt() ?? 0;
    final downloadUrl = doc['download_url'] as String? ?? '';

    final downloadKey = '${doc['id'] ?? downloadUrl}';
    final isDownloading = _downloadingKeys.contains(downloadKey);
    final isDeleting = docId != null && _deletingIds.contains(docId);
    final isBusy = isDownloading || isDeleting;

    final (icon, iconColor) = _fileVisual(context, contentType);
    final sizeStr = _formatSize(fileSize);
    final filename = (doc['filename'] as String? ?? '').trim();
    final extMatch = RegExp(r'\.([a-zA-Z0-9]{1,6})$').firstMatch(filename);
    final extLabel = extMatch != null ? extMatch.group(1)!.toUpperCase() : '';
    final metaParts = [
      if (extLabel.isNotEmpty) extLabel,
      if (typeLabel.isNotEmpty) typeLabel,
      sizeStr,
    ];
    final metaLine = metaParts.join(' • ');

    return InkWell(
      onTap: isBusy ? null : () => _showDocumentPreviewDialog(doc),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            IosSquircleIcon(
              icon: icon,
              color: iconColor,
              size: 38,
              iconSize: 20,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: onSurface,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.1,
                    ),
                  ),
                  if (filename.isNotEmpty && filename != title) ...[
                    const SizedBox(height: 1),
                    Text(
                      filename,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: onSurface.withAlpha(145),
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                  const SizedBox(height: 2),
                  Text(
                    metaLine,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: onSurface.withAlpha(135),
                      fontSize: 12,
                    ),
                  ),
                  if (description.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      description,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: onSurface.withAlpha(115),
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (isDownloading)
              SizedBox(
                width: 32,
                height: 32,
                child: Center(
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: accent,
                    ),
                  ),
                ),
              )
            else if (downloadUrl.isNotEmpty)
              IosCircleIconButton(
                icon: Icons.download_rounded,
                iconColor: accent,
                tooltip: 'Скачать',
                size: 32,
                iconSize: 17,
                onPressed: isBusy ? null : () => _downloadDocument(doc),
              ),
            if (docId != null) ...[
              const SizedBox(width: 6),
              if (isDeleting)
                SizedBox(
                  width: 32,
                  height: 32,
                  child: Center(
                    child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: red,
                      ),
                    ),
                  ),
                )
              else
                IosCircleIconButton(
                  icon: Icons.delete_outline_rounded,
                  iconColor: red,
                  tooltip: 'Удалить',
                  size: 32,
                  iconSize: 17,
                  onPressed: isBusy ? null : () => _deleteDocument(doc),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _showDocumentPreviewDialog(Map<String, dynamic> doc) async {
    final title =
        (doc['title'] as String? ?? doc['filename'] as String? ?? 'Документ')
            .trim();
    final filename = (doc['filename'] as String? ?? '').trim();
    final typeLabel = (doc['document_type_label'] as String? ?? '').trim();
    final description = (doc['description'] as String? ?? '').trim();
    final fileSize = (doc['file_size'] as num?)?.toInt() ?? 0;
    final downloadUrl = (doc['download_url'] as String? ?? '').trim();
    final sizeStr = _formatSize(fileSize);

    await showDialog<void>(
      context: context,
      builder: (dlg) => AlertDialog(
        scrollable: true,
        title: Text(title, style: const TextStyle(fontSize: 16)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (filename.isNotEmpty) ...[
              Text(
                'Файл: $filename',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(dlg).colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: 6),
            ],
            Text(
              typeLabel.isNotEmpty ? '$typeLabel • $sizeStr' : 'Размер: $sizeStr',
              style: TextStyle(
                fontSize: 12.5,
                color: Theme.of(dlg).colorScheme.onSurfaceVariant,
              ),
            ),
            if (description.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(description, style: const TextStyle(fontSize: 13.5)),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dlg),
            child: const Text('Закрыть'),
          ),
          if (downloadUrl.isNotEmpty)
            FilledButton.icon(
              onPressed: () {
                Navigator.pop(dlg);
                _downloadDocument(doc);
              },
              icon: const Icon(Icons.download_rounded, size: 17),
              label: const Text('Скачать'),
            ),
        ],
      ),
    );
  }
}
