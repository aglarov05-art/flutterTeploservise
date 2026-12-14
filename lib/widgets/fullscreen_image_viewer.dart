import 'offline_photo_image.dart';
import 'dart:async';
import 'package:universal_io/universal_io.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import '../models/incident_models.dart';
import 'pending_photo_image.dart';

class FullscreenImageViewer extends StatefulWidget {
  final List<PhotoInfo> photos;
  final int initialIndex;
  final Stream<List<PhotoInfo>>? changes;
  final String? title;

  const FullscreenImageViewer({
    super.key,
    required this.photos,
    this.initialIndex = 0,
    this.changes,
    this.title,
  });

  @override
  State<FullscreenImageViewer> createState() => _FullscreenImageViewerState();
}

class _FullscreenImageViewerState extends State<FullscreenImageViewer> {
  late PageController _pageController;
  late int _currentIndex;
  late List<PhotoInfo> _photos;
  StreamSubscription<List<PhotoInfo>>? _subscription;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    _photos = List.of(widget.photos);
    _currentIndex = _photos.isEmpty ? 0 : widget.initialIndex.clamp(0, _photos.length - 1);
    _pageController = PageController(initialPage: _currentIndex);
    _subscription = widget.changes?.listen(_updatePhotos, onError: (Object _) {});
  }

  void _updatePhotos(List<PhotoInfo> photos) {
    if (!mounted) return;
    final revision = ++_revision;
    final active = _currentIndex < _photos.length ? _photos[_currentIndex].id : null;
    int next = photos.indexWhere((photo) => photo.id == active);
    if (next < 0) next = photos.isEmpty ? 0 : _currentIndex.clamp(0, photos.length - 1);
    final reposition = next != _currentIndex;
    setState(() {
      _photos = List.of(photos);
      _currentIndex = next;
    });
    if (!reposition && photos.isNotEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || revision != _revision) return;
      if (_photos.isEmpty) {
        final route = ModalRoute.of(context);
        if (route != null && route.isActive && !route.isFirst) {
          Navigator.of(context).removeRoute(route);
        }
      } else if (_pageController.hasClients) {
        _pageController.jumpToPage(next);
      }
    });
  }

  @override
  void dispose() {
    _subscription?.cancel();
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        elevation: 0,
        title: Column(
          children: [
            if (widget.title != null)
              Text(widget.title!, style: const TextStyle(color: Colors.white, fontSize: 16)),
            if (_photos.length > 1)
              Text(
                '${_currentIndex + 1} / ${_photos.length}',
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
          ],
        ),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new_rounded, color: Colors.white, size: 20),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: _photos.isEmpty
          ? const Center(child: Text('Фотографии удалены', style: TextStyle(color: Colors.white)))
          : PageView.builder(
        controller: _pageController,
        itemCount: _photos.length,
        onPageChanged: (index) {
          setState(() {
            _currentIndex = index;
          });
        },
        itemBuilder: (context, index) {
          final imageUrl = _photos[index].url;
          return Center(
            key: ValueKey(_photos[index].id),
            child: InteractiveViewer(
              minScale: 0.5,
              maxScale: 4.0,
              // OFFLINE: фото, снятое без сети, ещё лежит только на устройстве.
              child: imageUrl.startsWith('incident-photo:')
                  ? PendingPhotoImage(imageUrl, fit: BoxFit.contain)
                  : !kIsWeb && imageUrl.startsWith('file:')
                  ? Image.file(File.fromUri(Uri.parse(imageUrl)), fit: BoxFit.contain)
                  : OfflinePhotoImage(
                imageUrl,
                fit: BoxFit.contain,
                loadingBuilder: (context, child, loadingProgress) {
                  if (loadingProgress == null) return child;
                  return Center(
                    child: CircularProgressIndicator(
                      value: loadingProgress.expectedTotalBytes != null
                          ? loadingProgress.cumulativeBytesLoaded /
                              loadingProgress.expectedTotalBytes!
                          : null,
                    ),
                  );
                },
                errorBuilder: (context, error, stackTrace) {
                  debugPrint('[Photos] Fullscreen error: $error, URL: $imageUrl');
                  return Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.broken_image, color: Colors.white54, size: 64),
                        const SizedBox(height: 16),
                        const Text(
                          'Ошибка загрузки изображения',
                          style: TextStyle(color: Colors.white54),
                        ),
                        const SizedBox(height: 8),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 32.0),
                          child: Text(
                            imageUrl,
                            style: const TextStyle(color: Colors.white24, fontSize: 12),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          );
        },
      ),
    );
  }
}
