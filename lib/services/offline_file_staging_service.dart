import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'offline_blob_store.dart';

/// Materializes multipart uploads without persisting platform-specific paths.
/// Called inside the same Drift transaction as the owning outbox record.
class OfflineFileStagingService {
  final OfflineBlobStore blobs;

  const OfflineFileStagingService(this.blobs);

  Future<Map<String, dynamic>> stage(FormData source, String key) async {
    final files = <Map<String, String>>[];
    for (final entry in source.files) {
      final file = entry.value;
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in file.clone().finalize()) {
        bytes.add(chunk);
      }
      if (bytes.length != file.length) {
        throw const FormatException('Не удалось прочитать вложение целиком');
      }
      final blobKey = 'outbox:$key:${files.length}';
      await blobs.put(
        blobKey,
        bytes.takeBytes(),
        name: file.filename,
        mimeType: file.contentType.toString(),
        pinned: true,
      );
      files.add({'field': entry.key, 'blob_key': blobKey});
    }
    return {
      'fields': [
        for (final f in source.fields) [f.key, f.value],
      ],
      'files': files,
    };
  }

  Future<FormData> restore(Map<String, dynamic> staged) async {
    final form = FormData();
    for (final pair in staged['fields'] as List) {
      form.fields.add(MapEntry(pair[0] as String, pair[1] as String));
    }
    for (final file in staged['files'] as List) {
      final blob = await blobs.get(file['blob_key'] as String);
      if (blob == null) {
        throw const FormatException('Файл не найден на устройстве');
      }
      form.files.add(
        MapEntry(
          file['field'] as String,
          MultipartFile.fromBytes(
            blob.bytes,
            filename: blob.name,
            contentType: blob.mimeType == null
                ? null
                : DioMediaType.parse(blob.mimeType!),
          ),
        ),
      );
    }
    return form;
  }

  Future<void> discard(Map<String, dynamic> payload) async {
    if (payload['attachment_blob'] case final String key) {
      await blobs.delete(key);
    }
    if (payload['multipart'] case final Map form) {
      for (final file in form['files'] as List) {
        await blobs.delete(file['blob_key'] as String);
      }
    }
  }
}
