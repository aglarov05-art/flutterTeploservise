import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/management_company_models.dart';
import 'base_api_service.dart';
import 'offline_cache_store.dart';
import 'snapshot_pagination.dart';
import '../utils/api_json.dart';
import '../utils/offline_write.dart';

final managementCompanyServiceProvider = Provider<ManagementCompanyService>((ref) {
  final dio = ref.watch(dioProvider);
  return ManagementCompanyService(dio, ref.watch(offlineCacheStoreProvider));
});

class ManagementCompanyService {
  final Dio _dio;

  final OfflineCacheStore? _store;

  ManagementCompanyService(this._dio, [this._store]);

  Future<int> countManagementCompanies({bool useCache = true}) async {
    final response = await _dio.get('/management-companies/count', queryParameters: {'use_cache': useCache});
    return parseApiCount(response.data);
  }

  Future<List<ManagementCompanyResponse>> getAllManagementCompanies() async {
    const path = '/management-companies/';
    final store = _store;
    final token = store?.version(path);
    bool offline = false;
    final data = await readDirectoryRows(
      _dio,
      path,
      isCurrent: () => store?.version(path) == token,
      onOffline: () => offline = true,
    );
    final rows = data.map(ManagementCompanyResponse.fromJson).toList();
    if (store != null && !offline) {
      final records = data.map((row) => OfflineRecord(row['id'] as String, row)).toList();
      final saved = await store.saveIfCurrent(path, token!, () async {
        await store.replaceRecords(OfflineCollections.managementCompany, records);
        await store.markWarmed('management_companies');
      });
      if (!saved) throw StateError('Stale company snapshot');
    }
    return rows;
  }

  Future<ManagementCompanyResponse> getManagementCompany(String id) async {
    final response = await _dio.get('/management-companies/$id');
    return ManagementCompanyResponse.fromJson(response.data);
  }

  Future<ManagementCompanyResponse> createManagementCompany(ManagementCompanyCreate company, {String? idempotencyKey}) async {
    final response = await _dio.post('/management-companies/', data: company.toJson(),
        options: offlineWriteOptions(idempotencyKey: idempotencyKey));
    return ManagementCompanyResponse.fromJson(response.data);
  }

  Future<ManagementCompanyResponse> updateManagementCompany(
    String id,
    ManagementCompanyUpdate update, {
    String? idempotencyKey,
    String? ifUnmodifiedSince,
  }) async {
    final response = await _dio.put(
      '/management-companies/$id',
      data: update.toJson(),
      options: offlineWriteOptions(
        idempotencyKey: idempotencyKey,
        ifUnmodifiedSince: ifUnmodifiedSince,
      ),
    );
    return ManagementCompanyResponse.fromJson(response.data);
  }

  Future<void> deleteManagementCompany(String id, {String? idempotencyKey}) async {
    await _dio.delete(
      '/management-companies/$id',
      options: offlineWriteOptions(idempotencyKey: idempotencyKey),
    );
  }
}
