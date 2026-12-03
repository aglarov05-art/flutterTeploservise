import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/resident_dossier_models.dart';
import 'base_api_service.dart';
import 'realtime_event_bus.dart';
import 'tenant_service.dart';

class ResidentDossierService {
  final Dio _dio;
  ResidentDossierService(this._dio);

  Future<DossierQueuePage> getQueue({
    String status = 'pending',
    String? search,
    int limit = 100,
    int offset = 0,
  }) async {
    final resp = await _dio.get(
      '/resident-dossiers/queue',
      queryParameters: {
        'status': status,
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
        'limit': limit,
        'offset': offset,
      },
    );
    return DossierQueuePage.fromJson((resp.data as Map).cast<String, dynamic>());
  }

  Future<ResidentDossierBundle> getDossier(int accountId) async {
    final resp = await _dio.get('/resident-dossiers/$accountId');
    return ResidentDossierBundle.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<void> saveDossier(
    int accountId,
    Map<String, dynamic> payload, {
    String? ifUnmodifiedSince,
  }) async {
    await _dio.put(
      '/resident-dossiers/$accountId',
      data: payload,
      options: (ifUnmodifiedSince != null && ifUnmodifiedSince.isNotEmpty)
          ? Options(headers: {'If-Unmodified-Since': ifUnmodifiedSince})
          : null,
    );
  }

  Future<void> reviewDossier(
    int accountId, {
    required String status,
    String? adminComment,
  }) async {
    await _dio.post(
      '/resident-dossiers/$accountId/review',
      data: {
        'status': status,
        'admin_comment': ?adminComment,
      },
    );
  }

  Future<void> clearDossier(int accountId) async {
    await _dio.delete('/resident-dossiers/$accountId');
  }

  Future<ResidentDocumentItem> uploadDocument(
    int accountId, {
    required String docType,
    required Uint8List bytes,
    required String filename,
  }) async {
    final form = FormData.fromMap({
      'doc_type': docType,
      'file': MultipartFile.fromBytes(bytes, filename: filename),
    });
    final resp = await _dio.post(
      '/resident-dossiers/$accountId/documents',
      data: form,
      options: Options(
        sendTimeout: const Duration(minutes: 2),
        receiveTimeout: const Duration(minutes: 2),
      ),
    );
    return ResidentDocumentItem.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<Uint8List> downloadDocumentBytes(int accountId, int docId) async {
    final resp = await _dio.get<List<int>>(
      '/resident-dossiers/$accountId/documents/$docId/file',
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(resp.data ?? const <int>[]);
  }

  Future<ResidentDocumentItem> reviewDocument(
    int accountId,
    int docId, {
    required String status,
    String? adminComment,
  }) async {
    final resp = await _dio.patch(
      '/resident-dossiers/$accountId/documents/$docId/review',
      data: {
        'status': status,
        'admin_comment': ?adminComment,
      },
    );
    return ResidentDocumentItem.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<void> deleteDocument(int accountId, int docId) async {
    await _dio.delete('/resident-dossiers/$accountId/documents/$docId');
  }
}

final residentDossierServiceProvider = Provider<ResidentDossierService>((ref) {
  return ResidentDossierService(ref.watch(dioProvider));
});

/// Количество ЛС с непроверенными анкетами/документами для бейджа в «Люди и справочники».
final pendingDossiersCountProvider = FutureProvider.autoDispose<int>((ref) async {
  ref.watch(currentOrganizationProvider);
  final bus = ref.read(realtimeEventBusProvider);
  final sub = bus
      .onEntitiesCoalesced(
        {'resident_profile', 'resident_document', 'resident'},
        window: const Duration(milliseconds: 200),
      )
      .listen((_) => ref.invalidateSelf());
  ref.onDispose(sub.cancel);
  try {
    final page = await ref
        .watch(residentDossierServiceProvider)
        .getQueue(status: 'pending', limit: 1);
    return page.totalPendingAccounts;
  } catch (_) {
    return 0;
  }
});
