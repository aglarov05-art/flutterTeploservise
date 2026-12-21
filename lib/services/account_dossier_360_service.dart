import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/account_dossier_360_models.dart';
import '../utils/network_errors.dart';
import 'base_api_service.dart';
import 'offline_cache_interceptor.dart' show offlineBypassExtraKey;
import 'realtime_transport.dart' show httpOnlyExtraKey;
import 'retry_interceptor.dart' show retrySkipExtraKey;
import 'tenant_service.dart';

class AccountDossier360Service {
  final Dio _dio;
  Future<GisAppealsEnrichResult>? _pendingEnrichment;
  int? _enrichmentSession;

  AccountDossier360Service(this._dio);

  Future<AccountDossier360Response> fetchDossier360(int accountId) async {
    final resp = await _dio.get('/accounts/$accountId/dossier-360');
    return AccountDossier360Response.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  /// Both the import screen and the dossier run the same organization-wide
  /// operation. A second tap should join it, never submit another write.
  Future<GisAppealsEnrichResult> enrichAccountsFromGisAppeals() {
    final session = TenantService.sessionGeneration;
    final pending = _pendingEnrichment;
    if (pending != null && _enrichmentSession == session) return pending;
    _enrichmentSession = session;
    return _pendingEnrichment = _enrich().whenComplete(() {
      if (_enrichmentSession == session) _pendingEnrichment = null;
    });
  }

  Future<GisAppealsEnrichResult> _enrich() async {
    final resp = await _dio.post(
      '/gis/appeals/enrich-accounts',
      options: Options(
        receiveTimeout: const Duration(minutes: 10),
        extra: const {
          httpOnlyExtraKey: true,
          retrySkipExtraKey: true,
          offlineBypassExtraKey: true,
        },
      ),
    );
    final data = resp.data;
    if (resp.statusCode != 200 || data is! Map || data['scanned'] is! int) {
      throw const FormatException('Нет результата разбора обращений');
    }
    return GisAppealsEnrichResult.fromJson(data.cast<String, dynamic>());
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

String gisAppealsEnrichError(Object error) {
  if (error is DioException) {
    final code = error.response?.statusCode;
    if (code != null && code >= 400 && code < 500 && code != 408) {
      return humanizeError(error);
    }
  }
  return 'Не удалось подтвердить результат разбора. Сервер мог уже обработать '
      'обращения. Проверьте журнал и лицевые счета перед повторным запуском.';
}

final accountDossier360ServiceProvider =
    Provider<AccountDossier360Service>((ref) {
  return AccountDossier360Service(ref.watch(dioProvider));
});
