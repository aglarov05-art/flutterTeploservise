import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/base_api_service.dart';
import '../services/offline_blob_store.dart';
import '../services/offline_media_cache.dart';
import '../utils/network_errors.dart';
import 'pending_photo_image.dart';

final _photoBytes = FutureProvider.autoDispose.family<Uint8List, Uri>((
  ref,
  url,
) async {
  // Discard in-memory data when the active local profile changes.
  ref.watch(offlineBlobStoreProvider);
  final dio = ref.watch(dioProvider);
  if (applicationPhotoUrl(dio.options.baseUrl, url.toString()) == null) {
    throw const FormatException('Сменился сервер фотографий');
  }
  Future<Response<List<int>>> get(Uri source) => dio.get<List<int>>(
    source.toString(),
    options: Options(responseType: ResponseType.bytes, followRedirects: false),
  );
  final Response<List<int>> response;
  try {
    response = await get(url);
  } on DioException catch (e) {
    // The uploader may have the original in Drift before the first GET of
    // its server-generated thumbnail.
    if (!isNetworkError(e) ||
        !url.pathSegments.last.startsWith('thumb_') ||
        !ref.mounted) {
      rethrow;
    }
    final path = url.path.replaceFirst('/thumb_', '/');
    return _imageData((await get(url.replace(path: path))).data);
  }
  return _imageData(response.data);
});

Uint8List _imageData(List<int>? data) {
  if (data == null || data.isEmpty) {
    throw const FormatException('Фотография пуста');
  }
  return data is Uint8List ? data : Uint8List.fromList(data);
}

/// Thumbnail and full resolution use separate URLs and cached byte entries.
class OfflinePhotoImage extends ConsumerWidget {
  final String source;
  final BoxFit fit;
  final double? width;
  final double? height;
  final ImageErrorWidgetBuilder? errorBuilder;
  final ImageLoadingBuilder? loadingBuilder;

  const OfflinePhotoImage(
    this.source, {
    super.key,
    required this.fit,
    this.width,
    this.height,
    this.errorBuilder,
    this.loadingBuilder,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (source.startsWith('outbox:')) {
      return SizedBox(
        width: width,
        height: height,
        child: PendingPhotoImage(source, fit: fit),
      );
    }
    final url = applicationPhotoUrl(
      ref.watch(dioProvider).options.baseUrl,
      source,
    );
    if (url == null) {
      return Image.network(
        source,
        fit: fit,
        width: width,
        height: height,
        loadingBuilder: loadingBuilder,
        errorBuilder: errorBuilder,
      );
    }
    final image = ref.watch(_photoBytes(url));
    return image.when(
      skipLoadingOnReload: false,
      data: (bytes) => Image.memory(
        bytes,
        fit: fit,
        width: width,
        height: height,
        errorBuilder: errorBuilder,
      ),
      loading: () => SizedBox(
        width: width,
        height: height,
        child: const Center(
          child: SizedBox.square(
            dimension: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      ),
      error: (error, trace) =>
          errorBuilder?.call(context, error, trace) ??
          const Icon(Icons.broken_image_outlined),
    );
  }
}
