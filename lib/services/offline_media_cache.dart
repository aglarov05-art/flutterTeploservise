import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../utils/app_logger.dart';
import 'offline_blob_store.dart';
import 'offline_cache_interceptor.dart';

/// A device token must never be forwarded to an arbitrary image host.
/// Other hosts retain the ordinary, unauthenticated Image.network behaviour.
Uri? applicationPhotoUrl(String base, String source) {
  final server = Uri.tryParse(base);
  final raw = Uri.tryParse(source);
  if (server == null ||
      raw == null ||
      !server.hasAuthority ||
      !const {'http', 'https'}.contains(server.scheme)) {
    return null;
  }
  final uri = server.resolveUri(raw);
  if (uri.userInfo.isNotEmpty ||
      uri.scheme != server.scheme ||
      uri.host != server.host ||
      uri.port != server.port) {
    return null;
  }
  if (!RegExp(
        r'^/uploads/photos/(?:incident|saved_location|boiler_house)/\d+/[^/]+$',
      ).hasMatch(uri.path) &&
      !RegExp(
        r'^/api/v1/incidents/\d+/comments/\d+/attachment$',
      ).hasMatch(uri.path)) {
    return null;
  }
  return uri;
}

/// Preserve a sent photo or chat file alongside downloaded media. A cache
/// miss must never turn an acknowledged upload into another submission.
Future<void> cacheUploadedMedia(
  OfflineBlobStore store,
  Response response,
) async {
  try {
    final body = response.data;
    final form = response.requestOptions.data;
    if (body is! Map || form is! FormData || form.files.isEmpty) return;
    final original = body['attachment_url'] ?? body['url'];
    if (original is! String) return;
    final base = response.requestOptions.baseUrl;
    final url = applicationPhotoUrl(base, original);
    if (url == null) return;
    final file = form.files.first.value;
    if (file.length > store.maxCacheBytes) return;
    final bytes = BytesBuilder(copy: false);
    await for (final data in file.clone().finalize()) {
      bytes.add(data);
    }
    if (bytes.length != file.length) return;
    final options = RequestOptions(baseUrl: base, path: url.toString());
    await store.put(
      'http:${OfflineCacheInterceptor.cacheKey(options)}',
      bytes.takeBytes(),
      mimeType: body['attachment_content_type'] ?? file.contentType.toString(),
    );
  } catch (error) {
    logDebug('Не удалось сохранить локальную копию вложения: $error');
  }
}
