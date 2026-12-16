import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../models/cashier_detail_models.dart';
import 'base_api_service.dart';
import 'offline_cache_interceptor.dart';

final cashierServiceProvider = Provider<CashierService>((ref) {
  return CashierService(ref.watch(dioProvider));
});

/// Результат загрузки карточки документа с метаданными офлайн-кэша.
class CashierDetailsLoadResult {
  final CashierDocumentDetails details;
  final bool servedFromCache;
  final DateTime? cachedAt;

  const CashierDetailsLoadResult({
    required this.details,
    this.servedFromCache = false,
    this.cachedAt,
  });
}

/// Типизированный API-клиент «Карточки документа» (касса, предпросмотр, чеки).
class CashierService {
  final Dio _dio;
  static const _uuid = Uuid();

  CashierService(this._dio);

  Future<CashierDetailsLoadResult> getDetails(int docId) async {
    final resp = await _dio.get('/payment-documents/$docId/details');
    final fromCache = resp.extra[offlineCacheExtraKey] == true;
    final savedAtRaw = resp.extra[offlineCacheSavedAtExtraKey]?.toString();
    final map = Map<String, dynamic>.from(resp.data as Map);
    return CashierDetailsLoadResult(
      details: CashierDocumentDetails.fromJson(map),
      servedFromCache: fromCache,
      cachedAt: savedAtRaw != null ? DateTime.tryParse(savedAtRaw) : null,
    );
  }

  Future<List<Map<String, dynamic>>> getXlsDetails(int accountId) async {
    final resp = await _dio.get('/import/xls-details/$accountId');
    final list = (resp.data as List?) ?? const [];
    return list
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  Future<CashierOperationsPage> getOperations(
    int docId, {
    int limit = 200,
    int offset = 0,
  }) async {
    final resp = await _dio.get(
      '/payment-documents/$docId/operations',
      queryParameters: {'limit': limit, 'offset': offset},
    );
    return CashierOperationsPage.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  /// Read-only предпросмотр «Было → Стало» для любой кассирской операции.
  Future<OperationPreviewResult> previewOperation(
    int docId,
    Map<String, dynamic> body, {
    CancelToken? cancelToken,
  }) async {
    final resp = await _dio.post(
      '/payment-documents/$docId/preview-operation',
      data: body,
      cancelToken: cancelToken,
    );
    return OperationPreviewResult.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  Map<String, String> _mutationHeaders({
    required String idempotencyKey,
    String? ifUnmodifiedSince,
  }) =>
      {
        'Idempotency-Key': idempotencyKey,
        if (ifUnmodifiedSince != null && ifUnmodifiedSince.isNotEmpty)
          'If-Unmodified-Since': ifUnmodifiedSince,
      };

  Future<Map<String, dynamic>> pay(
    int docId,
    Map<String, dynamic> payload, {
    String? ifUnmodifiedSince,
  }) async {
    final txId = payload['client_tx_id']?.toString() ?? _uuid.v4();
    final resp = await _dio.post(
      '/payment-documents/$docId/pay',
      data: payload,
      options: Options(
        headers: _mutationHeaders(
          idempotencyKey: txId,
          ifUnmodifiedSince: ifUnmodifiedSince,
        ),
      ),
    );
    return Map<String, dynamic>.from(resp.data as Map);
  }

  Future<Map<String, dynamic>> payAuto(
    int docId,
    Map<String, dynamic> payload, {
    String? ifUnmodifiedSince,
  }) async {
    final txId = payload['client_tx_id']?.toString() ?? _uuid.v4();
    final resp = await _dio.post(
      '/payment-documents/$docId/pay-auto',
      data: payload,
      options: Options(
        headers: _mutationHeaders(
          idempotencyKey: txId,
          ifUnmodifiedSince: ifUnmodifiedSince,
        ),
      ),
    );
    return Map<String, dynamic>.from(resp.data as Map);
  }

  Future<Map<String, dynamic>> recalc(
    int docId,
    Map<String, dynamic> payload, {
    String? ifUnmodifiedSince,
  }) async {
    final txId = payload['client_tx_id']?.toString() ?? _uuid.v4();
    final resp = await _dio.post(
      '/payment-documents/$docId/recalc',
      data: payload,
      options: Options(
        headers: _mutationHeaders(
          idempotencyKey: txId,
          ifUnmodifiedSince: ifUnmodifiedSince,
        ),
      ),
    );
    return Map<String, dynamic>.from(resp.data as Map);
  }

  Future<Map<String, dynamic>> charge(
    int docId,
    Map<String, dynamic> payload, {
    String? ifUnmodifiedSince,
  }) async {
    final txId = payload['client_tx_id']?.toString() ?? _uuid.v4();
    final resp = await _dio.post(
      '/payment-documents/$docId/charge',
      data: payload,
      options: Options(
        headers: _mutationHeaders(
          idempotencyKey: txId,
          ifUnmodifiedSince: ifUnmodifiedSince,
        ),
      ),
    );
    return Map<String, dynamic>.from(resp.data as Map);
  }

  Future<Map<String, dynamic>> correct(
    int docId,
    Map<String, dynamic> payload, {
    String? ifUnmodifiedSince,
  }) async {
    final txId = payload['client_tx_id']?.toString() ?? _uuid.v4();
    final resp = await _dio.post(
      '/payment-documents/$docId/correct',
      data: payload,
      options: Options(
        headers: _mutationHeaders(
          idempotencyKey: txId,
          ifUnmodifiedSince: ifUnmodifiedSince,
        ),
      ),
    );
    return Map<String, dynamic>.from(resp.data as Map);
  }

  Future<Map<String, dynamic>> undo(
    int docId, {
    String? ifUnmodifiedSince,
    String? reason,
  }) async {
    final resp = await _dio.post(
      '/payment-documents/$docId/undo',
      data: reason == null || reason.trim().isEmpty ? null : {'reason': reason.trim()},
      options: Options(
        headers: _mutationHeaders(
          idempotencyKey: _uuid.v4(),
          ifUnmodifiedSince: ifUnmodifiedSince,
        ),
      ),
    );
    return Map<String, dynamic>.from(resp.data as Map);
  }

  Future<Map<String, dynamic>> redo(
    int docId, {
    String? ifUnmodifiedSince,
    String? reason,
  }) async {
    final resp = await _dio.post(
      '/payment-documents/$docId/redo',
      data: reason == null || reason.trim().isEmpty ? null : {'reason': reason.trim()},
      options: Options(
        headers: _mutationHeaders(
          idempotencyKey: _uuid.v4(),
          ifUnmodifiedSince: ifUnmodifiedSince,
        ),
      ),
    );
    return Map<String, dynamic>.from(resp.data as Map);
  }

  Future<ReceiptDataModel> getReceiptData(
    int docId, {
    String? txGroupId,
    int? operationId,
  }) async {
    final params = <String, dynamic>{};
    if (txGroupId != null && txGroupId.isNotEmpty) {
      params['tx_group_id'] = txGroupId;
    }
    if (operationId != null) {
      params['operation_id'] = operationId;
    }
    final resp = await _dio.get(
      '/payment-documents/$docId/receipt-data',
      queryParameters: params.isEmpty ? null : params,
    );
    return ReceiptDataModel.fromJson(
      Map<String, dynamic>.from(resp.data as Map),
    );
  }

  Future<Uint8List> downloadServerReceiptPdf(int docId) async {
    final resp = await _dio.get(
      '/receipts/preview/$docId',
      options: Options(
        responseType: ResponseType.bytes,
        receiveTimeout: const Duration(minutes: 2),
      ),
    );
    return Uint8List.fromList((resp.data as List).cast<int>());
  }

  Future<void> deleteDocument(int docId) async {
    await _dio.delete(
      '/payment-documents/$docId',
      options: Options(headers: {'Idempotency-Key': _uuid.v4()}),
    );
  }
}
