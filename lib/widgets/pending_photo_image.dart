import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/offline_blob_store.dart';

final _pendingPhoto = FutureProvider.autoDispose.family<OfflineBlob?, String>(
  (ref, key) => ref.watch(offlineBlobStoreProvider).get(key),
);

/// Local image bytes are read from the current employee's database only.
class PendingPhotoImage extends ConsumerWidget {
  final String blobKey;
  final BoxFit fit;
  const PendingPhotoImage(this.blobKey, {super.key, required this.fit});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final file = ref.watch(_pendingPhoto(blobKey));
    if (file.isLoading) return const Center(child: CircularProgressIndicator());
    final image = file.value;
    if (image == null) return const Icon(Icons.broken_image_outlined);
    return Image.memory(
      image.bytes,
      fit: fit,
      errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined),
    );
  }
}
