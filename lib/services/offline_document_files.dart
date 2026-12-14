import 'package:dio/dio.dart';

import '../database/database.dart';
import '../models/permission_key.dart';
import '../repositories/offline_outbox_repository.dart';
import '../utils/app_logger.dart';
import 'offline_cache_interceptor.dart';
import 'offline_media_cache.dart';
import 'offline_cache_store.dart';

/// Match only private document endpoints. A draft belongs to a specific
/// account, employee and organization; a URL cannot supply a blob key.
class OfflineDocumentFiles {
  static final _house = RegExp(r'^/house-documents/(-?\d+)/download$');
  static final _resident = RegExp(
    r'^/resident-dossiers/(-?\d+)/documents/(-?\d+)/file$',
  );
  static final _incident = RegExp(
    r'^/incidents/(-?\d+)/attachments/(-?\d+)/file$',
  );
  static final _court = RegExp(r'^/legal-cases/account/(-?\d+)/decision-file$');

  static String mime(MultipartFile file) {
    final type = file.contentType.toString().split(';').first;
    if (type != 'application/octet-stream') return type;
    return switch (file.filename?.split('.').last.toLowerCase()) {
      'pdf' => 'application/pdf',
      'jpeg' || 'jpg' => 'image/jpeg',
      'png' => 'image/png',
      'webp' => 'image/webp',
      _ => type,
    };
  }

  static void describe(
    Map<String, dynamic> data,
    String collection,
    MultipartFile file,
  ) {
    if (collection == OfflineCollections.legalCase) {
      data.addAll({
        'decision_file_mime_type': mime(file),
        'decision_file_size_bytes': file.length,
        'decision_file_uploaded_at': DateTime.now().toUtc().toIso8601String(),
      });
      return;
    }
    data.addAll({
      'filename': file.filename,
      'original_filename': file.filename,
      'file_size': file.length,
      'mime_type': mime(file),
      'content_type': mime(file),
    });
    if (collection == OfflineCollections.houseDocument) {
      data['location_id'] = int.parse('${data['location_id']}');
      data['download_url'] = '/api/v1/house-documents/${data['id']}/download';
    }
  }

  static Future<Response?> pending(
    RequestOptions options,
    OfflineOutboxRepository repo,
    OutboxActorScope scope,
    bool Function(String) canRead,
  ) async {
    final path = OfflineCacheInterceptor.normalizePath(options);
    final incident = _incident.firstMatch(path);
    final resident = _resident.firstMatch(path);
    final house = _house.firstMatch(path);
    final court = _court.firstMatch(path);
    if (scope.userId <= 0 || scope.organizationId <= 0) return null;
    final String collection, right;
    final int id;
    if (resident != null) {
      collection = OfflineCollections.residentDocument;
      id = int.parse(resident[2]!);
      right = PermissionKey.residentDossierRead;
    } else if (house != null) {
      collection = OfflineCollections.houseDocument;
      id = int.parse(house[1]!);
      right = PermissionKey.savedLocationRead;
    } else if (incident != null) {
      collection = OfflineCollections.incidentAttachment;
      id = int.parse(incident[2]!);
      right = PermissionKey.incidentRead;
    } else if (court != null) {
      collection = OfflineCollections.legalCase;
      id = int.parse(court[1]!);
      right = PermissionKey.legalCaseRead;
    } else {
      return null;
    }
    if (!canRead(right)) return null;
    final items = await repo.getUnsyncedForOrganization(
      scope.organizationId,
      userId: scope.userId,
    );
    for (final row in items.reversed) {
      if (row.docId != id || row.operationType != 'mutation:$collection') {
        continue;
      }
      final payload = OfflineOutboxRepository.decodePayload(row);
      if (payload['delete'] == true) return null;
      if (payload['multipart'] == null) continue;
      if (resident != null &&
          row.endpoint != '/resident-dossiers/${resident[1]}/documents') {
        continue;
      }
      if (incident != null &&
          row.endpoint != '/incidents/${incident[1]}/attachments') {
        continue;
      }
      final blob = await repo.blobs.get('outbox:${row.idempotencyKey}:0');
      if (blob == null) {
        throw const FormatException('Документ отсутствует на устройстве');
      }
      final meta = payload['projection'];
      final type =
          meta['decision_file_mime_type'] ?? meta['mime_type'] ?? blob.mimeType;
      return Response<List<int>>(
        requestOptions: options,
        statusCode: 200,
        data: blob.bytes,
        headers: Headers.fromMap({
          'content-type': [type ?? 'application/octet-stream'],
        }),
        extra: {offlineCacheExtraKey: true},
      );
    }
    return null;
  }

  /// Promote the uploaded bytes to the same cache key used by the viewer.
  /// On failure the server has already accepted the operation.
  static Future<void> cacheUpload(
    OfflineOutboxRepository repo,
    OfflineOutboxDb row,
    Map<String, dynamic> payload,
    Response response,
  ) async {
    if (payload['multipart'] == null || response.data is! Map) return;
    if (row.endpoint.endsWith('/photos/')) {
      return cacheUploadedMedia(repo.blobs,response);
    }
    try {
      final id = response.data['id'];
      if (id == null && !row.endpoint.endsWith('/decision-file')) return;
      final path = switch (row.endpoint) {
        '/house-documents/upload' => '/house-documents/$id/download',
        final String s
            when s.endsWith('/documents') || s.endsWith('/attachments') =>
          '$s/$id/file',
        final String s when s.endsWith('/decision-file') => s,
        _ => null,
      };
      if (path == null) return;
      final blob = await repo.blobs.get('outbox:${row.idempotencyKey}:0');
      if (blob == null) return;
      final meta = payload['projection'];
      for (final inline in [false, if (path.endsWith('/decision-file')) true]) {
        final options = RequestOptions(
          baseUrl: response.requestOptions.baseUrl,
          path: path,
          queryParameters: {if (inline) 'inline': true},
        );
        await repo.blobs.put(
          'http:${OfflineCacheInterceptor.cacheKey(options)}',
          blob.bytes,
          mimeType:
              meta['decision_file_mime_type'] ??
              meta['mime_type'] ??
              blob.mimeType,
        );
      }
    } catch (error) {
      logDebug('Не удалось сохранить локальную копию документа: $error');
    }
  }
}
