import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import '../../models/incident_models.dart';
import '../../services/incident_service.dart';
import '../../providers/offline_edit_permission.dart';
import '../../providers/connectivity_provider.dart';
import '../../repositories/sync_repository.dart';
import '../../utils/offline_files.dart';
import '../../utils/offline_write.dart';
import '../../utils/app_theme.dart';
import '../base_card.dart';
import '../ios_ui.dart';
import '../fullscreen_image_viewer.dart';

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
    debugPrint('[Photos] Starting _pickAndUpload');
    final picker = ImagePicker();
    
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const IosSheetHeader(
              title: 'Добавить фото',
              icon: Icons.add_a_photo_rounded,
              iconColor: Colors.blue,
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: IosGroupedSection(
                children: [
                  IosNavTile(
                    icon: Icons.photo_library_rounded,
                    iconColor: Colors.blue,
                    title: 'Галерея',
                    onTap: () => Navigator.pop(context, ImageSource.gallery),
                  ),
                  IosNavTile(
                    icon: Icons.camera_alt_rounded,
                    iconColor: Colors.teal,
                    title: 'Камера',
                    onTap: () => Navigator.pop(context, ImageSource.camera),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    if (source == null) {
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
            const SnackBar(content: Text('Выбор фото отменен'), duration: Duration(seconds: 1)),
          );
        }
        return;
      }

      debugPrint('[Photos] Image picked: ${image.path}');
      setState(() => _isUploading = true);
      
      final service = ref.read(incidentServiceProvider);
      // OFFLINE: без сети (и для инцидента, созданного без сети) фото
      // сохраняется на устройстве и загружается при появлении связи.
      final outcome = await offlineAwareWrite(
        isOffline: ref.read(isOfflineProvider) || widget.incidentId < 0,
        canEditOffline: ref.read(canEditOfflineProvider),
        online: () => service.uploadIncidentPhoto(widget.incidentId, image.path),
        offline: () async => ref.read(syncRepositoryProvider).savePhotoOffline(
              incidentId: widget.incidentId,
              sourcePath: image.path,
              pendingDir: await pendingPhotosDirectory(),
            ),
      );
      debugPrint('[Photos] Upload outcome: $outcome');
      
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          outcome == WriteOutcome.queued
              ? const SnackBar(
                  content: Text('Фото сохранено. Загрузится при подключении.'),
                  backgroundColor: Colors.orange,
                )
              : const SnackBar(content: Text('Фото успешно загружено')),
        );
      }
    } catch (e, stack) {
      debugPrint('[Photos] Error: $e\n$stack');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка загрузки фото: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isUploading = false);
    }
  }

  Future<void> _deletePhoto(int photoId) async {
    // Фото ещё не загружено — просто отменяем его загрузку.
    if (photoId < 0) {
      await ref.read(syncRepositoryProvider).discardOfflinePhoto(photoId);
      return;
    }
    // Удаление с сервера требует связи: отменить его потом будет нельзя,
    // а очередь удалений фото не ведём.
    if (ref.read(isOfflineProvider)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Удаление фото доступно только при связи с сервером'),
          backgroundColor: Colors.orange,
        ));
      }
      return;
    }
    final canWrite = ref.read(writeAccessProvider);
    if (!canWrite) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Нет интернета и нет прав на редактирование без сети'), backgroundColor: Colors.red));
      return;
    }
    setState(() => _deletingPhotoIds.add(photoId));
    try {
      final service = ref.read(incidentServiceProvider);
      await service.deleteIncidentPhoto(widget.incidentId, photoId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Фото удалено'), duration: Duration(seconds: 1)),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка удаления фото: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _deletingPhotoIds.remove(photoId));
    }
  }

  void _openFullscreen(BuildContext context, int index) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => FullscreenImageViewer(
          photos: widget.photos,
          initialIndex: index,
          title: 'Фото инцидента',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return BaseCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                icon: Icons.photo_library_rounded,
                color: AppTheme.accent(context),
                size: 30,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Фотографии инцидента',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ),
              if (_isUploading)
                const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                IosCircleIconButton(
                  icon: Icons.add_rounded,
                  iconColor: AppTheme.accent(context),
                  tooltip: 'Добавить фото',
                  size: 34,
                  onPressed: _pickAndUpload,
                ),
            ],
          ),
          const SizedBox(height: 16),
          if (widget.photos.isEmpty)
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 24.0),
                child: Column(
                  children: [
                    const Text(
                      'Нет фотографий',
                      style: TextStyle(color: Colors.grey, fontSize: 14),
                    ),
                    const SizedBox(height: 8),
                    InkWell(
                      onTap: _pickAndUpload,
                      child: const Text(
                        'Добавить фото',
                        style: TextStyle(color: Colors.blue, fontSize: 14, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
              ),
            )
          else
            SizedBox(
              height: 120,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                itemCount: widget.photos.length,
                itemBuilder: (context, index) {
                  final photo = widget.photos[index];
                  final isDeleting = _deletingPhotoIds.contains(photo.id);
                  
                  return Padding(
                    padding: const EdgeInsets.only(right: 12.0),
                    child: Stack(
                      children: [
                        InkWell(
                          onTap: () => _openFullscreen(context, index),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: photo.url.startsWith('file:')
                                // OFFLINE: снято без сети, лежит на устройстве.
                                ? Image.file(
                                    File.fromUri(Uri.parse(photo.url)),
                                    width: 120,
                                    height: 120,
                                    fit: BoxFit.cover,
                                    errorBuilder: (context, error, stackTrace) => Container(
                                      width: 120,
                                      height: 120,
                                      color: Colors.grey[900],
                                      child: const Icon(Icons.broken_image, color: Colors.grey),
                                    ),
                                  )
                                : Image.network(
                              (photo.thumbnailUrl != null && photo.thumbnailUrl!.isNotEmpty) ? photo.thumbnailUrl! : photo.url,
                              width: 120,
                              height: 120,
                              fit: BoxFit.cover,
                              loadingBuilder: (context, child, loadingProgress) {
                                if (loadingProgress == null) return child;
                                return Center(
                                  child: CircularProgressIndicator(
                                    value: loadingProgress.expectedTotalBytes != null
                                        ? loadingProgress.cumulativeBytesLoaded / loadingProgress.expectedTotalBytes!
                                        : null,
                                  ),
                                );
                              },
                              errorBuilder: (context, error, stackTrace) {
                                debugPrint('[Photos] Error loading image: $error, URL: ${photo.thumbnailUrl ?? photo.url}');
                                return Container(
                                  width: 120,
                                  height: 120,
                                  color: Colors.grey[900],
                                  child: const Icon(Icons.broken_image, color: Colors.grey),
                                );
                              },
                            ),
                          ),
                        ),
                        if (photo.id < 0)
                          const Positioned(
                            left: 4,
                            bottom: 4,
                            child: Tooltip(
                              message: 'Ожидает загрузки',
                              child: CircleAvatar(
                                radius: 11,
                                backgroundColor: Colors.orange,
                                child: Icon(Icons.cloud_upload, size: 13, color: Colors.white),
                              ),
                            ),
                          ),
                        if (isDeleting)
                          Positioned.fill(
                            child: Container(
                              decoration: BoxDecoration(
                                color: Colors.black45,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Center(
                                child: SizedBox(
                                  width: 24,
                                  height: 24,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                ),
                              ),
                            ),
                          )
                        else
                          Positioned(
                            top: 4,
                            right: 4,
                            child: Material(
                              color: Colors.transparent,
                              child: InkWell(
                                onTap: () => _deletePhoto(photo.id),
                                borderRadius: BorderRadius.circular(12),
                                child: Container(
                                  padding: const EdgeInsets.all(4),
                                  decoration: const BoxDecoration(
                                    color: Colors.black54,
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Icon(Icons.close_rounded, color: Colors.white, size: 15),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}
