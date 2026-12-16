import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../models/permission_key.dart';
import '../utils/upload_file.dart';
import 'offline_cache_interceptor.dart';
import 'permission_service.dart';
import 'retry_interceptor.dart';

extension GisContactPermissions on PermissionSnapshot {
  bool get _canAccess =>
      isLoaded && isAdmin && hasPermission(PermissionKey.accountRead);
  bool get canExportGisContacts =>
      _canAccess &&
      hasPermission(PermissionKey.dataExport) &&
      hasPermission(PermissionKey.incidentRead);
  bool get canImportGisContacts =>
      _canAccess &&
      hasPermission(PermissionKey.dataImport) &&
      hasPermission(PermissionKey.accountUpdate);
  bool get canTransferGisContacts =>
      canExportGisContacts || canImportGisContacts;
}

typedef GisContactExport = ({
  Uint8List bytes,
  String extension,
  int? count,
  int? accountRows,
});
typedef GisContactSample = ({
  String address,
  String apartment,
  String account,
  String maskedPhone,
  bool fromAccount,
  String applicantFio,
  int applicantCount,
  bool nameOnly,
  bool autoConfirmed,
  bool confirmationOnly,
  String date,
});

class GisContactReport {
  final int sourceOrgId;
  final bool legacyFile;
  final bool applied;
  final String? previewToken;
  final int total;
  final int ready;
  final int accounts;
  final int alreadyPresent;
  final int duplicates;
  final int unmatched;
  final int ambiguous;
  final int added;
  final int namesToFill;
  final int namesFilled;
  final bool autoConfirm;
  final int autoConfirmable;
  final int autoConfirmed;
  final int confirmationsOnly;
  final int? manualReview;
  final List<GisContactSample> samples;

  // Автоподтверждение может относиться и к новому номеру, и к уже
  // перенесённому. Только смена статуса считается отдельным изменением.
  bool get hasChanges => applied
      ? added > 0 || namesFilled > 0 || autoConfirmed > 0
      : ready > 0 || namesToFill > 0 || confirmationsOnly > 0;

  GisContactReport.fromJson(Map<String, dynamic> json)
    : sourceOrgId = json['source_organization_id'] as int,
      legacyFile = json['legacy_file'] == true,
      applied = json['applied'] as bool,
      previewToken = json['preview_token'] as String?,
      total = json['total'] as int,
      ready = json['ready'] as int,
      accounts = json['accounts'] as int,
      alreadyPresent = json['already_present'] as int,
      duplicates = json['duplicates'] as int,
      unmatched = json['unmatched'] as int,
      ambiguous = json['ambiguous'] as int,
      added = json['added'] as int,
      namesToFill = json['names_to_fill'] as int? ?? 0,
      namesFilled = json['names_filled'] as int? ?? 0,
      autoConfirm = json['auto_confirm'] == true,
      autoConfirmable = json['auto_confirmable'] as int? ?? 0,
      autoConfirmed = json['auto_confirmed'] as int? ?? 0,
      confirmationsOnly = json['confirmations_only'] as int? ?? 0,
      manualReview = json['manual_review'] as int?,
      samples = [
        for (final row in (json['samples'] as List).whereType<Map>())
          (
            address: row['address'].toString(),
            apartment: row['apartment'].toString(),
            account: row['account_number'].toString(),
            maskedPhone: row['phone'].toString(),
            fromAccount: row['from_account'] == true,
            applicantFio: row['applicant_fio']?.toString().trim() ?? '',
            applicantCount: row['applicant_count'] as int? ?? 0,
            nameOnly: row['name_only'] == true,
            autoConfirmed: row['auto_confirmed'] == true,
            confirmationOnly: row['confirmation_only'] == true,
            date: row['date']?.toString() ?? '',
          ),
      ];
}

class GisContactTransferService {
  GisContactTransferService(this._dio);
  final Dio _dio;

  static const maxFileBytes = 60 * 1024 * 1024;
  static const _path = '/gis/appeals/contacts';

  // Файл и результаты проверки не должны попадать в локальный кэш или
  // отложенную очередь. После обрыва связи пользователь проверяет файл заново.
  Options _options(ResponseType type) => Options(
    responseType: type,
    sendTimeout: const Duration(minutes: 5),
    receiveTimeout: const Duration(minutes: 10),
    extra: const {
      offlineBypassExtraKey: true,
      offlineNoStoreExtraKey: true,
      retrySkipExtraKey: true,
    },
  );

  Future<GisContactExport> export(
    CancelToken cancel, {
    bool includeAccounts = false,
  }) async {
    final Response<List<int>> response;
    try {
      response = await _dio.post<List<int>>(
        '$_path/export',
        queryParameters: {
          'authorized': true,
          if (includeAccounts) 'include_accounts': true,
        },
        options: _options(ResponseType.bytes),
        cancelToken: cancel,
      );
    } on DioException catch (e) {
      // Даже JSON с пояснением ошибки получен как bytes.
      final data = e.response?.data;
      if (data is List<int> && data.length < 65536) {
        try {
          final detail = jsonDecode(utf8.decode(data));
          if (detail is Map) {
            throw e.copyWith(
              response: Response<dynamic>(
                requestOptions: e.requestOptions,
                statusCode: e.response?.statusCode,
                data: detail,
              ),
            );
          }
        } on FormatException {
          // Для ответа прокси достаточно HTTP-кода.
        }
      }
      rethrow;
    }
    final data = response.data;
    if (data == null || data.length < 4) throw const FormatException();
    final isZip = data[0] == 0x50 && data[1] == 0x4b;
    if (!isZip && !(data[0] == 0xef && data[1] == 0xbb && data[2] == 0xbf)) {
      throw const FormatException();
    }
    final count = int.tryParse(
      response.headers.value('X-Export-Exported') ?? '',
    );
    int? accountRows;
    if (includeAccounts) {
      // Старый сервер игнорирует include_accounts и возвращает только обращения.
      final raw = response.headers.value('X-Export-Account-Rows');
      if (raw == null) {
        throw 'Сервер не подтвердил выгрузку телефонов лицевых счетов. Обновите сервер и повторите выгрузку.';
      }
      accountRows = int.tryParse(raw);
      if (accountRows == null ||
          accountRows < 0 ||
          count == null ||
          accountRows > count) {
        throw const FormatException();
      }
    }
    return (
      bytes: data is Uint8List ? data : Uint8List.fromList(data),
      extension: isZip ? 'zip' : 'csv',
      count: count,
      accountRows: accountRows,
    );
  }

  /// Проверка и запись проходят с одним и тем же файлом и полученным
  /// подтверждением из предпросмотра. Источник и получателя проверяет сервер.
  Future<GisContactReport> importFile(
    UploadFile file,
    CancelToken cancel, {
    String? previewToken,
    bool autoConfirm = false,
  }) async {
    final part = await file.toMultipartFile();
    if (part.length > maxFileBytes || part.length == 0) {
      throw 'Выберите непустой файл размером до 60 МБ';
    }
    final response = await _dio.post<Map<String, dynamic>>(
      '$_path/import',
      data: FormData.fromMap({
        'file': part,
        'authorized': 'true',
        if (autoConfirm) 'auto_confirm': 'true',
        'preview_token': ?previewToken,
      }),
      options: _options(ResponseType.json),
      cancelToken: cancel,
    );
    final result = GisContactReport.fromJson(response.data!);
    if (previewToken == null && autoConfirm && !result.autoConfirm) {
      throw 'Сервер не поддерживает автоподтверждение. Выключите его и проверьте файл заново.';
    }
    if (result.applied != (previewToken != null) ||
        (!autoConfirm && result.autoConfirm) ||
        (!result.autoConfirm &&
            (result.confirmationsOnly > 0 ||
                result.autoConfirmable > 0 ||
                result.autoConfirmed > 0)) ||
        (!result.applied &&
            result.hasChanges &&
            (result.previewToken ?? '').isEmpty)) {
      throw const FormatException();
    }
    return result;
  }
}
