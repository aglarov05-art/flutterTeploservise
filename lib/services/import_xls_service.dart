import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/import_policy_models.dart';
import '../utils/upload_file.dart';
import 'base_api_service.dart';

final importXlsServiceProvider = Provider<ImportXlsService>((ref) {
  return ImportXlsService(ref.watch(dioProvider));
});

/// Запись истории импортов XLS (`GET /api/v1/import/history`).
class XlsHistoryEntry {
  final String periodDate;
  final String importSource;
  final int documentsCount;
  final String? lastUpdated;

  const XlsHistoryEntry({
    required this.periodDate,
    required this.importSource,
    required this.documentsCount,
    this.lastUpdated,
  });

  factory XlsHistoryEntry.fromJson(Map<String, dynamic> json) =>
      XlsHistoryEntry(
        periodDate: json['period_date']?.toString() ?? '—',
        importSource: json['import_source']?.toString() ?? 'Без источника',
        documentsCount: (json['documents_count'] as num?)?.toInt() ?? 0,
        lastUpdated: json['last_updated']?.toString(),
      );
}

/// Сервис загрузки биллинга XLS/XLSX (`baosna` + `2BD9GISTOODN`).
///
/// На каждый HTTP-запрос (Dry-Run и Apply) пересоздаёт [MultipartFile] заново
/// через [UploadFile.toMultipartFile], чтобы повторная отправка того же файла
/// корректно работала и на Web (bytes), и на IO (path/stream).
class ImportXlsService {
  final Dio _dio;

  ImportXlsService(this._dio);

  static const _sendTimeout = Duration(minutes: 5);
  static const _receiveTimeout = Duration(minutes: 10);

  Future<XlsInspectResult?> inspectXls({
    UploadFile? file,
    UploadFile? file2,
    String? selectedPeriod,
  }) async {
    if (file == null && file2 == null) return null;
    try {
      final formMap = <String, dynamic>{};
      if (file != null) {
        formMap['file'] = await file.toMultipartFile();
      }
      if (file2 != null) {
        formMap['file2'] = await file2.toMultipartFile();
      }
      if (selectedPeriod != null && selectedPeriod.isNotEmpty) {
        formMap['selected_period'] = selectedPeriod;
      }
      final response = await _dio.post(
        '/import/xls/inspect',
        data: FormData.fromMap(formMap),
        options: Options(
          contentType: 'multipart/form-data',
          sendTimeout: const Duration(minutes: 1),
          receiveTimeout: const Duration(minutes: 1),
        ),
      );
      if (response.data is Map) {
        return XlsInspectResult.tryFromJson(
          (response.data as Map).cast<String, dynamic>(),
        );
      }
    } catch (_) {
      // Инспекция вспомогательная — при сбое не блокируем экран, остаётся локальный парсинг + dry-run.
    }
    return null;
  }

  Future<Map<String, dynamic>> importXls({
    required UploadFile file,
    UploadFile? file2,
    required String periodDate,
    String updateMode = 'merge',
    String tariffService = 'auto',
    String tariffServiceOdn = 'auto',
    int? boilerHouseId,
    ImportUpdatePolicy? updatePolicy,
    bool? createMissingHouses,
    bool dryRun = false,
    bool confirmPeriodMismatch = false,
    bool confirmOverwriteCashierOps = false,
    bool preserveCashierOpsAccounts = false,
    bool autoBackfill = false,
    int? previewLimit,
    ProgressCallback? onSendProgress,
  }) async {
    final formMap = <String, dynamic>{
      // Новый MultipartFile на каждый вызов — безопасно при Dry-Run -> Apply.
      'file': await file.toMultipartFile(),
      'period_date': periodDate,
      'update_mode': updateMode,
      'dry_run': dryRun.toString(),
      if (confirmPeriodMismatch) 'confirm_period_mismatch': 'true',
      if (confirmOverwriteCashierOps) 'confirm_overwrite_cashier_ops': 'true',
      if (preserveCashierOpsAccounts) 'preserve_cashier_ops_accounts': 'true',
      if (autoBackfill) 'auto_backfill': 'true',
    };
    if (previewLimit != null && dryRun) {
      formMap['preview_limit'] = previewLimit.toString();
    }
    if (boilerHouseId != null) {
      formMap['boiler_house_id'] = boilerHouseId.toString();
    }
    if (updatePolicy != null) {
      formMap['update_policy'] = updatePolicy.toJsonString();
    }
    if (createMissingHouses != null) {
      formMap['create_missing_houses'] = createMissingHouses.toString();
    }
    if (file2 != null) {
      formMap['file2'] = await file2.toMultipartFile();
      formMap['tariff_service'] = tariffService;
      formMap['tariff_service_odn'] = tariffServiceOdn;
    }

    final response = await _dio.post(
      '/import/xls',
      data: FormData.fromMap(formMap),
      onSendProgress: onSendProgress,
      options: Options(
        contentType: 'multipart/form-data',
        sendTimeout: _sendTimeout,
        receiveTimeout: _receiveTimeout,
      ),
    );
    return (response.data as Map).cast<String, dynamic>();
  }

  Future<List<XlsHistoryEntry>> getHistory() async {
    final response = await _dio.get('/import/history');
    return ((response.data as List?) ?? const [])
        .whereType<Map>()
        .map((e) => XlsHistoryEntry.fromJson(e.cast<String, dynamic>()))
        .toList();
  }

  Future<Map<String, dynamic>> installDependency(String packageName) async {
    final response = await _dio.post(
      '/import/install-dependency',
      data: FormData.fromMap({'package_name': packageName}),
      options: Options(receiveTimeout: const Duration(seconds: 130)),
    );
    return (response.data as Map).cast<String, dynamic>();
  }
}
