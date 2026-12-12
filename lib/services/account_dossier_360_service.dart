import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/account_dossier_360_models.dart';
import 'base_api_service.dart';

class AccountDossier360Service {
  final Dio _dio;

  AccountDossier360Service(this._dio);

  Future<AccountDossier360Response> fetchDossier360(int accountId) async {
    final resp = await _dio.get('/accounts/$accountId/dossier-360');
    return AccountDossier360Response.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<GisAppealsEnrichResult> enrichAccountsFromGisAppeals() async {
    final resp = await _dio.post('/gis/appeals/enrich-accounts');
    return GisAppealsEnrichResult.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  Future<void> handlePossibleOtherResidentAction(
    int accountId, {
    required String action, // 'apply_fio' | 'dismiss'
    required String fio,
  }) async {
    await _dio.post(
      '/accounts/$accountId/possible-residents/action',
      data: {'action': action, 'fio': fio},
    );
  }
}

final accountDossier360ServiceProvider =
    Provider<AccountDossier360Service>((ref) {
  return AccountDossier360Service(ref.watch(dioProvider));
});
