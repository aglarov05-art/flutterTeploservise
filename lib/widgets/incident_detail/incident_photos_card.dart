import '../offline_photo_image.dart';
import 'package:universal_io/universal_io.dart';
import 'dart:ui';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../models/incident_models.dart';
import '../../models/permission_key.dart';
import '../../providers/connectivity_provider.dart';
import '../../providers/offline_edit_permission.dart';
import '../../repositories/sync_repository.dart';
import '../../services/incident_service.dart';
import '../../services/permission_service.dart';
import '../../services/tenant_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/media_permission_helper.dart';
import 'package:uuid/uuid.dart';
import '../../utils/offline_write.dart';
import '../fullscreen_image_viewer.dart';
import '../pending_photo_image.dart';
import '../ios_ui.dart';

class IncidentPhotosCard extends ConsumerStatefulWidget {
  final int incidentId;
  final List<PhotoInfo> photos;

  const IncidentPhotosCard({
    super.key,
    required this.incidentId,
    required this.photos,
  });

  @override
  ConsumerState<IncidentPhotosCard> createState() => _IncidentPhotosCardState();
}

class _IncidentPhotosCardState extends ConsumerState<IncidentPhotosCard> {
  bool _isUploading = false;
  final Set<int> _deletingPhotoIds = {};

  Future<void> _pickAndUpload() async {
    final incidentId = widget.incidentId;
    final session = TenantService.sessionGeneration;
    bool active() => mounted && session == TenantService.sessionGeneration &&
        incidentId == widget.incidentId;
    debugPrint('[Photos] Starting _pickAndUpload');
    final picker = ImagePicker();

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
                    icon: Icons.photo_library_rounded,
                    iconColor: AppTheme.accent(ctx),
                    title: 'Галерея',
                    subtitle: 'Выбрать фото с устройства',
                    onTap: () => Navigator.pop(ctx, ImageSource.gallery),
                  ),
                  IosNavTile(
                    icon: Icons.camera_alt_rounded,
                    iconColor: AppTheme.systemMint,
                    title: 'Камера',
                    subtitle: 'Сделать снимок сейчас',
                    onTap: () => Navigator.pop(ctx, ImageSource.camera),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    if (!active() || source == null) {
      debugPrint('[Photos] No source selected');
      return;
    }

    debugPrint('[Photos] Picking image from $source');
    try {
      final image = await picker.pickImage(
        source: source,
        imageQuality: 70,
      );

      if (image == null) {
        debugPrint('[Photos] User cancelled picker');
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Выбор фото отменен'),
              duration: Duration(seconds: 1),
            ),
          );
        }
        return;
      }

      if (!active()) return;
      setState(() => _isUploading = true);

      final service = ref.read(incidentServiceProvider);
      final repository = ref.read(syncRepositoryProvider);
      final isOffline = ref.read(isOfflineProvider) || widget.incidentId < 0;
      final allowed = ref.read(canEditOfflineProvider) &&
          ref.read(permissionStateProvider).hasPermission(PermissionKey.photoCreate);
      final bytes = await image.readAsBytes();
      if (!active()) return;
      final name = image.name.isEmpty ? 'photo.jpg' : image.name;
      final key = const Uuid().v4();
      final outcome = await offlineAwareWrite(
        preferQueue: true,
        isOffline: isOffline,
        canEditOffline: allowed,
        idempotencyKey: key,
        online: () => service.uploadIncidentPhotoBytes(
          incidentId, bytes, filename: name, idempotencyKey: key,
        ),
        offline: () => repository.savePhotoBytesOffline(
          incidentId: incidentId, bytes: bytes, name: name, idempotencyKey: key,
        ),
      );
      debugPrint('[Photos] Upload outcome: $outcome');

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          outcome == WriteOutcome.queued
              ? SnackBar(
                  content: const Text(
                    offlineSavedMessage,
                  ),
                  backgroundColor: AppTheme.orange(context),
                )
              : SnackBar(
                  content: const Text('Фото успешно загружено'),
                  backgroundColor: AppTheme.green(context),
                ),
        );
      }
    } catch (e, stack) {
      debugPrint('[Photos] Error: $e\n$stack');
      if (mounted) {
        handleMediaPickerError(context, e, fallbackPrefix: 'Ошибка загрузки фото');
      }
    } finally {
      if (mounted) setState(() => _isUploading = false);
    }
  }

  Future<void> _deletePhoto(int photoId) async {
    final incidentId = widget.incidentId;
    final session = TenantService.sessionGeneration;
    if (photoId >= 0) {
      final canWrite = ref.read(writeAccessProvider);
      if (!canWrite) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text(
                'Нет интернета и нет прав на редактирование без сети',
              ),
              backgroundColor: AppTheme.red(context),
            ),
          );
        }
        return;
      }
    }

    final ok = await showIosConfirmDialog(
      context,
      title: photoId < 0 ? 'Удалить офлайн-фото?' : 'Удалить фотографию?',
      message: photoId < 0
          ? 'Фотография будет удалена из очереди загрузки на сервер.'
          : 'Фотография будет безвозвратно удалена из инцидента.',
      confirmLabel: 'Удалить',
      isDestructive: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!ok || !mounted || incidentId != widget.incidentId ||
        session != TenantService.sessionGeneration) {
      return;
    }

    // Фото ещё не загружено — просто отменяем его загрузку.
    if (photoId < 0) {
      try {
        await ref.read(syncRepositoryProvider).discardOfflinePhoto(photoId);
      } on StateError catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message)));
        }
      }
      return;
    }

    if (!ref.read(permissionStateProvider).hasPermission(PermissionKey.photoDelete)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Нет прав на удаление фото')),
      );
      return;
    }
    setState(() => _deletingPhotoIds.add(photoId));
    try {
      final service = ref.read(incidentServiceProvider);
      final outcome = await offlineAwareWrite(
        preferQueue: true,
        isOffline: ref.read(isOfflineProvider),
        canEditOffline: ref.read(canEditOfflineProvider),
        online: () => service.deleteIncidentPhoto(widget.incidentId, photoId),
        offline: () => ref.read(syncRepositoryProvider)
            .deleteIncidentPhotoOffline(widget.incidentId, photoId),
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(outcome == WriteOutcome.queued ? offlineSavedMessage : 'Фото удалено'),
            backgroundColor: outcome == WriteOutcome.queued
                ? AppTheme.orange(context) : AppTheme.green(context),
            duration: const Duration(seconds: 1),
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

  void _openFullscreen(BuildContext context, int index) {
    final changes = ref.read(syncRepositoryProvider).watchIncidentById(widget.incidentId)
        .map((incident) => incident?.photos ?? const <PhotoInfo>[]);
    Navigator.push(
      context,
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 220),
        reverseTransitionDuration: const Duration(milliseconds: 180),
        pageBuilder: (_, _, _) => FullscreenImageViewer(
          photos: widget.photos,
          changes: changes,
          initialIndex: index,
          title: 'Фото инцидента',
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
    final perms = ref.watch(permissionStateProvider);
    final canUpload =
        !perms.isLoaded || perms.hasPermission(PermissionKey.photoCreate);
    final canDelete =
        !perms.isLoaded || perms.hasPermission(PermissionKey.photoDelete);

    return IosGlassCard(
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
                        'Фотографии',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (widget.photos.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      IosStatusPill(
                        label: '${widget.photos.length}',
                        color: AppTheme.systemPink,
                      ),
                    ],
                  ],
                ),
              ),
              if (canUpload) ...[
                const SizedBox(width: 8),
                if (_isUploading)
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
          if (widget.photos.isEmpty)
            _buildEmptyState(context, isDark, onSurface, canUpload)
          else
            _buildPhotoGrid(context, canDelete: canDelete),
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
            'Сделайте снимок или выберите изображения из галереи',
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
              onPressed: _isUploading ? null : _pickAndUpload,
              style: FilledButton.styleFrom(
                backgroundColor: AppTheme.systemPink.withAlpha(isDark ? 42 : 26),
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

  Widget _buildPhotoGrid(BuildContext context, {required bool canDelete}) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final crossAxisCount = width >= 620
            ? 5
            : width >= 440
                ? 4
                : width >= 260
                    ? 3
                    : 2;

        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: widget.photos.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            crossAxisSpacing: 10,
            mainAxisSpacing: 10,
            childAspectRatio: 1.0,
          ),
          itemBuilder: (context, index) {
            return _buildPhotoTile(
              context,
              photo: widget.photos[index],
              index: index,
              canDelete: canDelete,
            );
          },
        );
      },
    );
  }

  Widget _buildPhotoTile(
    BuildContext context, {
    required PhotoInfo photo,
    required int index,
    required bool canDelete,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDeleting = _deletingPhotoIds.contains(photo.id);
    final showDelete = !isDeleting && (photo.id < 0 || canDelete);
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
          Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: isDeleting ? null : () => _openFullscreen(context, index),
              child: photo.url.startsWith('incident-photo:')
                  ? PendingPhotoImage(photo.url, fit: BoxFit.cover)
                  : !kIsWeb && photo.url.startsWith('file:')
                  // OFFLINE: снято без сети, лежит на устройстве.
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
                      errorBuilder: (ctx, error, _) {
                        debugPrint(
                          '[Photos] Error loading image: $error, URL: $imageUrl',
                        );
                        return _brokenImagePlaceholder(ctx);
                      },
                    ),
            ),
          ),
          if (photo.id < 0)
            Positioned(
              left: 6,
              bottom: 6,
              child: Tooltip(
                message: 'Ожидает загрузки на сервер',
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: colorScheme.scrim.withAlpha(155),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: AppTheme.orange(context).withAlpha(180),
                          width: 0.75,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.schedule_rounded,
                            size: 12,
                            color: AppTheme.orange(context),
                          ),
                          const SizedBox(width: 4),
                          const Text(
                            'Офлайн',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              height: 1.1,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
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
          else if (showDelete)
            Positioned(
              top: 6,
              right: 6,
              child: Tooltip(
                message: 'Удалить фото',
                child: ClipOval(
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
                    child: Material(
                      color: colorScheme.scrim.withAlpha(125),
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
