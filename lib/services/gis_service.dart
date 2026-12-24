import 'package:universal_io/universal_io.dart';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/import_policy_models.dart';
import '../utils/import_registry_name.dart';
import '../utils/safe_filename.dart';
import '../utils/upload_file.dart';

import 'base_api_service.dart';
import 'gis_pd_components.dart';
import 'offline_cache_interceptor.dart' show offlineNoStoreExtraKey;
import 'retry_interceptor.dart' show retrySkipExtraKey;

final gisServiceProvider = Provider<GisService>((ref) {
  final dio = ref.watch(dioProvider);
  return GisService(dio);
});

/// Описание шаблона ГИС на сервере — тип и версия берутся из самого файла.
class GisTemplateInfo {
  final String kind;
  final String title;
  final bool available;
  final String? type;
  final String? version;
  final String? release;

  const GisTemplateInfo({
    required this.kind,
    required this.title,
    required this.available,
    this.type,
    this.version,
    this.release,
  });

  factory GisTemplateInfo.fromJson(Map<String, dynamic> json) => GisTemplateInfo(
        kind: json['kind'] as String? ?? '',
        title: json['title'] as String? ?? '',
        available: json['available'] as bool? ?? false,
        type: json['type'] as String?,
        version: json['version'] as String?,
        release: json['release'] as String?,
      );
}

/// Сводка проверки. Показатели по счетам могут пересекаться.
class GisPreflight {
  final bool valid;
  final List<String> errors;
  final List<String> warnings;
  final ({int total, int missingFias, int missingOktmo}) houses;
  final ({
    int total,
    int missingFias,
    int missingPremise,
    int missingJku,
    int missingGisNumber,
  }) accounts;
  final ({
    int total,
    int ready,
    int problems,
    int componentMappingProblems,
    int withAdvance,
    int withRecalculation,
  }) documents;

  GisPreflight.fromJson(Map<String, dynamic> json)
      : valid = json['requisites']['valid'] as bool,
        errors = List<String>.from(json['requisites']['errors'] as List),
        warnings = List<String>.from(json['requisites']['warnings'] as List),
        houses = (
          total: json['houses']['total'] as int,
          missingFias: json['houses']['missing_fias'] as int,
          missingOktmo: json['houses']['missing_oktmo'] as int,
        ),
        accounts = (
          total: json['accounts']['total'] as int,
          missingFias: json['accounts']['missing_fias'] as int,
          missingPremise: json['accounts']['missing_premise'] as int,
          missingJku: json['accounts']['missing_jku'] as int,
          missingGisNumber: json['accounts']['missing_gis_number'] as int,
        ),
        documents = (
          total: json['documents']['total'] as int,
          ready: json['documents']['ready'] as int,
          problems: json['documents']['problems'] as int,
          componentMappingProblems: json['documents']['component_mapping_problems'] as int? ?? 0,
          withAdvance: json['documents']['with_advance'] as int,
          withRecalculation: json['documents']['with_recalculation'] as int,
        );
}

/// Результат импорта заполненного шаблона.
class GisImportResult {
  final int created;
  final int updated;
  final int skipped;
  final int accountsMatched;
  final int accountsEnriched;
  final Map<String, int> fieldsFilled;
  final List<String> errors;
  final int errorsTotal;
  final List<String> warnings;

  const GisImportResult({
    required this.created,
    required this.updated,
    required this.skipped,
    this.accountsMatched = 0,
    this.accountsEnriched = 0,
    this.fieldsFilled = const {},
    required this.errors,
    required this.errorsTotal,
    required this.warnings,
  });

  factory GisImportResult.fromJson(Map<String, dynamic> json) {
    final rawFields = (json['fields_filled'] as Map?) ?? const {};
    return GisImportResult(
      created: (json['created'] as num?)?.toInt() ?? 0,
      updated: (json['updated'] as num?)?.toInt() ?? 0,
      skipped: (json['skipped'] as num?)?.toInt() ?? 0,
      accountsMatched: (json['accounts_matched'] as num?)?.toInt() ?? 0,
      accountsEnriched: (json['accounts_enriched'] as num?)?.toInt() ?? 0,
      fieldsFilled: {
        for (final entry in rawFields.entries)
          entry.key.toString(): (entry.value as num?)?.toInt() ?? 0,
      },
      errors: (json['errors'] as List?)?.map((e) => e.toString()).toList() ?? const [],
      errorsTotal: (json['errors_total'] as num?)?.toInt() ?? 0,
      warnings: (json['warnings'] as List?)?.map((e) => e.toString()).toList() ?? const [],
    );
  }

  int get total => created + updated;
  bool get hasIssues => skipped > 0 || errorsTotal > 0 || warnings.isNotEmpty;
}

/// Экспорт и импорт официальных шаблонов ГИС ЖКХ.
/// Результат выгрузки: байты, имя файла, опциональный локальный файл (на IO)
/// и сводка, что в него попало.
class GisExportResult {
  final Uint8List bytes;
  final String fileName;
  final File? file;
  final int exported;
  final bool exportCountKnown;
  final int skipped;
  final List<String> warnings;

  /// Сколько предупреждений у выгрузки ВСЕГО: в заголовок ответа
  /// влезает только часть, и без этого числа показанные выглядели бы
  /// как все, хотя при выгрузке сотни домов их бывает больше.
  final int warningsTotal;

  /// Обращения, не попавшие в файл из-за статуса на портале: ответ по
  /// ним портал не примет (INT043021), пока их не взяли в работу.
  final int notInWork;

  /// Платёжные документы (или услуги), не вошедшие в файл ПД: нет ЖКУ,
  /// тарифа или услуг. Их список отдаёт отдельный файл проблем.
  final int problems;

  const GisExportResult({
    required this.bytes,
    required this.fileName,
    this.file,
    required this.exported,
    this.exportCountKnown = true,
    required this.skipped,
    required this.warnings,
    this.warningsTotal = 0,
    this.notInWork = 0,
    this.problems = 0,
  });

  /// Предупреждения, не поместившиеся в заголовок ответа.
  int get warningsHidden =>
      warningsTotal > warnings.length ? warningsTotal - warnings.length : 0;

  bool get hasStats => exportCountKnown || skipped > 0 || warningsTotal > 0;
  String? get exportNotice => !exportCountKnown
      ? 'Сервер не передал количество записей. Проверьте содержимое файла перед загрузкой.'
      : exported == 0
      ? 'Выгружено 0 записей. Не загружайте пустой файл на портал.'
      : null;
  bool get hasIssues =>
      exportNotice != null || skipped > 0 || notInWork > 0 ||
      problems > 0 || warningsTotal > 0 || warnings.isNotEmpty;
  bool get isArchive => fileName.toLowerCase().endsWith('.zip');
}

class GisService {
  final Dio _dio;

  GisService(this._dio);

  Future<List<GisTemplateInfo>> getTemplates() async {
    final response = await _dio.get('/gis/templates');
    return (response.data as List)
        .map((e) => GisTemplateInfo.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<GisPdCatalog> pdComponentCatalog(
    GisPdTemplate template, {
    CancelToken? cancelToken,
  }) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/gis/pd-components/catalog',
      data: template.form(),
      cancelToken: cancelToken,
      options: Options(
        extra: const {offlineNoStoreExtraKey: true},
        receiveTimeout: const Duration(minutes: 2),
      ),
    );
    return GisPdCatalog.fromApi(template, response.data?['entries']);
  }

  Future<GisPreflight> preflight({
    DateTime? period,
    DateTime? periodFrom,
    DateTime? periodTo,
    List<int>? accountIds,
    Map<String, dynamic> pdFilters = const {},
    GisPdComponents? components,
    CancelToken? cancelToken,
  }) async {
    final response = await _dio.request<Map<String, dynamic>>(
      '/gis/preflight',
      data: components?.catalog.template.form(components.mapping),
      queryParameters: {
        ...pdFilters,
        ..._pdPeriod(period, periodFrom, periodTo),
        ..._ids('account_ids', accountIds),
      },
      cancelToken: cancelToken,
      options: Options(
        method: components == null ? 'GET' : 'POST',
        extra: const {offlineNoStoreExtraKey: true},
        receiveTimeout: const Duration(minutes: 2),
      ),
    );
    return GisPreflight.fromJson(response.data!);
  }

  /// Скачивает .xlsx или архив томов .zip во временный файл.
  ///
  /// Файл приходит как байты: шаблон ГИС собран на сервере поверх
  /// оригинала, и его нельзя пересобирать на клиенте — портал
  /// отвергает файлы с изменённым форматом.
  Future<GisExportResult> _download(String path, {
    Map<String, dynamic>? query,
    GisPdComponents? components,
  }) async {
    final response = await _dio.request<List<int>>(
      path,
      data: components?.catalog.template.form(components.mapping),
      queryParameters: query,
      options: Options(
        method: components == null ? 'GET' : 'POST',
        responseType: ResponseType.bytes,
        receiveTimeout: const Duration(minutes: 3),
        // Старый файл из кэша может содержать уже исправленные реквизиты
        // или данные, удалённые из пустого шаблона на сервере.
        extra: const {offlineNoStoreExtraKey: true},
      ),
    );
    return _saveExport(response);
  }

  /// Выгрузка, которой нужен файл от оператора (multipart + ответ-файл).
  ///
  /// Так работает квитирование: сервер сначала переносит идентификаторы
  /// из приложенной выгрузки извещений, а потом отдаёт готовый файл.
  Future<GisExportResult> _uploadFile(
    String path,
    UploadFile file, {
    Map<String, dynamic>? query,
  }) async {
    final form = FormData.fromMap({
      'file': await file.toMultipartFile(),
    });
    final response = await _dio.post<List<int>>(
      path,
      data: form,
      queryParameters: query,
      options: Options(
        responseType: ResponseType.bytes,
        // Разбор выгрузки и сборка файла на сервере занимают время.
        receiveTimeout: const Duration(minutes: 3),
      ),
    );
    return _saveExport(response);
  }

  Future<GisExportResult> _saveExport(Response<List<int>> response) async {
    // Имя чистим всегда: оно приходит из заголовка сервера, а Windows
    // запрещает в пути \ / : * ? " < > |.
    final mime = response.headers.value('content-type')?.split(';').first.trim();
    final extension = mime == 'application/zip' ? 'zip' : 'xlsx';
    final name = safeFileName(
      _fileNameFrom(response.headers) ?? 'ГИС ${fileTimeStamp()}.$extension',
      fallback: 'gis_${fileTimeStamp()}.$extension',
    );
    final bytes = Uint8List.fromList(response.data ?? const []);
    File? file;
    if (!kIsWeb) {
      final dir = await getTemporaryDirectory();
      // p.join, а не '/': на Windows разделитель — обратный слэш.
      file = File(p.join(dir.path, name));
      await file.writeAsBytes(bytes);
    }

    // Сводка приходит заголовками: файл отдаётся потоком, и тела у
    // ответа нет.
    final warningsRaw = response.headers.value('x-export-warnings');
    final warnings = <String>[];
    if (warningsRaw != null && warningsRaw.isNotEmpty) {
      try {
        warnings.addAll(Uri.decodeComponent(warningsRaw).split(' | '));
      } catch (_) {
        // Битое процентное кодирование — сводку просто не показываем.
      }
    }
    final exported = int.tryParse(response.headers.value('x-export-exported') ?? '');
    return GisExportResult(
      bytes: bytes,
      fileName: name,
      file: file,
      exported: exported ?? 0,
      exportCountKnown: exported != null,
      skipped: int.tryParse(response.headers.value('x-export-skipped') ?? '') ?? 0,
      // Обращения, не попавшие в файл из-за статуса на портале: ответ
      // по ним портал не примет (INT043021), пока не взяли в работу.
      notInWork:
          int.tryParse(response.headers.value('x-export-not-in-work') ?? '') ?? 0,
      problems:
          int.tryParse(response.headers.value('x-export-problems') ?? '') ?? 0,
      warnings: warnings,
      warningsTotal:
          int.tryParse(response.headers.value('x-export-warnings-total') ?? '')
              ?? warnings.length,
    );
  }

  /// Имя файла из Content-Disposition — сервер присылает понятное
  /// название вроде «Лицевые счета 20261007_1830.xlsx».
  String? _fileNameFrom(Headers headers) {
    final raw = headers.value('content-disposition');
    if (raw == null) return null;
    // Сначала RFC 5987 (filename*=UTF-8''...), затем обычный filename.
    // caseSensitive: false — Starlette присылает filename*=utf-8''
    // СТРОЧНЫМИ, и шаблон с UTF-8 не совпадал: имя не распознавалось,
    // подставлялось запасное с двоеточием из ISO-даты, и на Windows
    // путь оказывался недопустимым.
    final ext = RegExp(r"filename\*=UTF-8''([^;]+)", caseSensitive: false)
        .firstMatch(raw);
    if (ext != null) {
      try {
        return Uri.decodeComponent(ext.group(1)!.trim());
      } catch (_) {
        // Некорректное процентное кодирование — пробуем обычное поле.
      }
    }
    final plain = RegExp(r'filename="?([^";]+)"?').firstMatch(raw);
    return plain?.group(1)?.trim();
  }

  Future<GisExportResult> exportHouses({List<int>? houseIds}) =>
      _download('/gis/export/houses', query: _ids('house_ids', houseIds));

  Future<GisExportResult> exportAccounts({List<int>? accountIds}) =>
      _download('/gis/export/accounts', query: _ids('account_ids', accountIds));

  Map<String, String> _pdPeriod(DateTime? period, DateTime? from, DateTime? to) {
    String month(DateTime date) => _date(DateTime(date.year, date.month));
    if (period != null) return {'period': month(period)};
    return {
      if (from != null) 'period_from': month(from),
      if (to != null) 'period_to': month(to),
    };
  }

  Future<GisExportResult> exportPaymentDocuments({
    DateTime? period,
    DateTime? periodFrom,
    DateTime? periodTo,
    List<int>? accountIds,
    Map<String, dynamic> pdFilters = const {},
    GisPdComponents? components,
  }) =>
      _download('/gis/export/payment-documents', components: components, query: {
        ...pdFilters,
        ..._pdPeriod(period, periodFrom, periodTo),
        ..._ids('account_ids', accountIds),
      });

  /// Файл «Проблемные платежные документы»: что не вошло в файл ПД и
  /// почему (нет ЖКУ, тарифа, услуг) — с подсказкой, что исправить.
  Future<GisExportResult> exportPaymentDocumentsProblems({
    DateTime? period,
    DateTime? periodFrom,
    DateTime? periodTo,
    List<int>? accountIds,
    Map<String, dynamic> pdFilters = const {},
    GisPdComponents? components,
  }) =>
      _download('/gis/export/payment-documents/problems', components: components, query: {
        ...pdFilters,
        ..._pdPeriod(period, periodFrom, periodTo),
        ..._ids('account_ids', accountIds),
      });

  /// Квитирование. [noticesFile] — выгрузка «Извещения о принятии к
  /// исполнению распоряжений» из личного кабинета.
  ///
  /// Без неё портал не опознает платёж: номер, который присваивает
  /// касса, в ГИС ЖКХ не существует, и весь файл возвращается с
  /// «FMT001308 Неверный формат полей: Уникальный номер платежа…».
  /// Поэтому файл обязателен — приложение просит его перед выгрузкой.
  Future<GisExportResult> exportAcknowledgments({
    DateTime? from,
    DateTime? to,
    String? noticesFile,
    UploadFile? noticesUpload,
  }) {
    final query = {
      if (from != null) 'date_from': _date(from),
      if (to != null) 'date_to': _date(to),
    };
    final upload = noticesUpload ??
        (noticesFile != null ? UploadFile.fromPath(noticesFile) : null);
    if (upload == null) {
      return _download('/gis/export/acknowledgments', query: query);
    }
    return _uploadFile('/gis/export/acknowledgments', upload, query: query);
  }

  /// «Информация о внесении платы исполнителем услуг» — шаг 1 цепочки:
  /// этим файлом организация размещает в портале собственные оплаты.
  Future<GisExportResult> exportPayments({DateTime? from, DateTime? to}) =>
      _download('/gis/export/payments', query: {
        if (from != null) 'date_from': _date(from),
        if (to != null) 'date_to': _date(to),
      });

  /// «Шаблон импорта ответов на обращения» с заполненными ответами.
  ///
  /// Период — по дате обращения: «ответы на обращения с такого по такой
  /// месяц». Выгружаются только обращения из ГИС, получившие ответ.
  /// [onlyUnsent] — исключить те, что уже выгружались.
  Future<GisExportResult> exportAnswers({
    DateTime? from,
    DateTime? to,
    bool onlyUnsent = false,
    bool markSent = true,
  }) =>
      _download('/gis/export/answers', query: {
        if (from != null) 'date_from': _date(from),
        if (to != null) 'date_to': _date(to),
        'only_unsent': onlyUnsent,
        'mark_sent': markSent,
      });

  /// «Экспорт перечня работ» — PFRPERv2: файл на каждый дом, несколько
  /// домов — ZIP.
  Future<GisExportResult> exportWorks({List<int>? locationIds}) =>
      _download('/gis/export/works', query: _ids('location_ids', locationIds));

  /// Загрузка шаблонов «Экспорт перечня работ» с портала.
  /// Сервер извлекает houseGuid и привязывает к домам.
  Future<Map<String, dynamic>> uploadWorksTemplates(
      List<String> filePaths) =>
      uploadWorksTemplateFiles(filePaths.map(UploadFile.fromPath).toList());

  Future<Map<String, dynamic>> uploadWorksTemplateFiles(
      List<UploadFile> files) async {
    final form = FormData();
    for (final file in files) {
      form.files.add(MapEntry('files', await file.toMultipartFile()));
    }
    final response = await _dio.post(
      '/house-works/upload-templates',
      data: form,
      options: Options(receiveTimeout: const Duration(minutes: 3)),
    );
    return (response.data as Map).cast<String, dynamic>();
  }

  /// Статус загруженных шаблонов: какие дома имеют шаблон.
  Future<Map<String, dynamic>> worksTemplatesStatus() async {
    final response = await _dio.get('/house-works/templates-status');
    return (response.data as Map).cast<String, dynamic>();
  }

  /// Привязать загруженный шаблон (по houseGuid) к дому своей организации.
  Future<Map<String, dynamic>> bindWorksTemplate(
      String houseGuid, int? locationId) async {
    final response = await _dio.post('/house-works/templates/bind', data: {
      'house_guid': houseGuid,
      'location_id': locationId,
    });
    return (response.data as Map).cast<String, dynamic>();
  }

  /// Удалить шаблон перечня работ.
  Future<void> deleteWorksTemplate(String houseGuid) async {
    await _dio.delete('/house-works/templates/${Uri.encodeComponent(houseGuid)}');
  }

  /// Поиск домов своей организации для привязки шаблона.
  Future<List<Map<String, dynamic>>> searchTemplateHouses(String q) async {
    final response = await _dio.get('/house-works/templates/house-options',
        queryParameters: {'q': q, 'limit': 50});
    final items = (response.data as Map)['items'] as List? ?? const [];
    return items.map((e) => (e as Map).cast<String, dynamic>()).toList();
  }

  Future<GisExportResult> downloadBlank(String kind) => _download('/gis/templates/$kind/blank');

  /// Загрузка заполненного шаблона.
  ///
  /// `fillEmptyOnly` — только дополнять пустые поля. По умолчанию файл
  /// перезаписывает значения в приложении: так работает массовое
  /// обновление данных из шаблона.
  /// [boilerHouseId] — котельная для домов из файла (шаблоны МКД и ЛС).
  /// Дом, которого ещё нет в приложении, создаётся и привязывается к
  /// ней; без неё дома лишь пополняют базу и не попадают в выгрузку.
  /// Перенос данных из выгрузок личного кабинета ГИС ЖКХ.
  ///
  /// До трёх файлов за раз, в любом сочетании: сервер узнаёт выгрузку по
  /// листам, а не по имени — имя содержит дату и у каждого своё.
  /// Возвращает отчёт как есть: он разнородный (сопоставлено, поля,
  /// листы, замечания) и показывается экраном построчно.
  Future<Map<String, dynamic>> importPortalBundle(
    List<String> filePaths, {
    String? registryName,
    bool fillEmptyOnly = true,
    bool reconcile = true,
    bool reconcileOnly = false,
  }) =>
      importPortalBundleFiles(
        filePaths.map(UploadFile.fromPath).toList(),
        registryName: registryName,
        fillEmptyOnly: fillEmptyOnly,
        reconcile: reconcile,
        reconcileOnly: reconcileOnly,
      );

  Future<Map<String, dynamic>> importPortalBundleFiles(
    List<UploadFile> files, {
    String? registryName,
    bool fillEmptyOnly = true,
    bool reconcile = true,
    bool reconcileOnly = false,
    int? boilerHouseId,
    ImportUpdatePolicy? updatePolicy,
    bool? createMissingHouses,
    bool? createMissingAccounts,
    bool dryRun = false,
    int? previewLimit,
  }) async {
    final form = FormData.fromMap({
      if (!reconcileOnly) 'registry_name': ?importRegistryName(registryName),
    });
    for (final file in files) {
      // Пересоздаём MultipartFile на каждый вызов (Dry-Run -> Apply безопасно на Web/IO).
      form.files.add(MapEntry('files', await file.toMultipartFile()));
    }
    if (updatePolicy != null) {
      form.fields.add(MapEntry('update_policy', updatePolicy.toJsonString()));
    }
    if (dryRun) {
      form.fields.add(const MapEntry('dry_run', 'true'));
      if (previewLimit != null) {
        form.fields.add(MapEntry('preview_limit', '$previewLimit'));
      }
    }
    if (boilerHouseId != null) {
      form.fields.add(MapEntry('boiler_house_id', '$boilerHouseId'));
    }
    if (createMissingHouses != null) {
      form.fields
          .add(MapEntry('create_missing_houses', '$createMissingHouses'));
    }
    if (createMissingAccounts != null) {
      form.fields
          .add(MapEntry('create_missing_accounts', '$createMissingAccounts'));
    }
    final response = await _dio.post(
      '/gis/import/portal-bundle',
      data: form,
      queryParameters: {
        'fill_empty_only': fillEmptyOnly,
        'reconcile': reconcile,
        'reconcile_only': reconcileOnly,
        'boiler_house_id': ?boilerHouseId,
        'create_missing_houses': ?createMissingHouses,
        'create_missing_accounts': ?createMissingAccounts,
        if (dryRun) 'dry_run': true,
      },
      // Три выгрузки по полтораста строк разбираются не мгновенно.
      options: Options(
        receiveTimeout: const Duration(minutes: 10),
        sendTimeout: const Duration(minutes: 10),
      ),
    );
    return (response.data as Map).cast<String, dynamic>();
  }

  /// Массовая загрузка выгрузок платёжных документов с портала ГИС ЖКХ
  /// («Выгрузка платежных документов от … .xlsx» за любые месяцы сразу).
  /// Сервер сам определяет период (ММ.ГГГГ) каждого файла по колонке I
  /// листа «Основная информация», обновляет номера ПД портала (`ТО-0926/4`),
  /// 18-значные идентификаторы ПД (`…-6051..6101`) и сведения о сквитированных
  /// суммах из листа «Квитанции об оплате».
  Future<Map<String, dynamic>> importPaymentDocumentsBatch(
    List<UploadFile> files, {
    bool fillEmptyOnly = false,
    bool dryRun = false,
  }) async {
    final form = FormData();
    for (final file in files) {
      form.files.add(MapEntry('files', await file.toMultipartFile()));
    }
    if (dryRun) {
      form.fields.add(const MapEntry('dry_run', 'true'));
    }
    final response = await _dio.post(
      '/gis/import/payment-documents',
      data: form,
      queryParameters: {
        'fill_empty_only': fillEmptyOnly,
        if (dryRun) 'dry_run': true,
      },
      options: Options(
        receiveTimeout: const Duration(minutes: 10),
        sendTimeout: const Duration(minutes: 10),
      ),
    );
    return (response.data as Map).cast<String, dynamic>();
  }

  Future<GisImportResult> import(
    String kind,
    String filePath, {
    String? registryName,
    bool fillEmptyOnly = false,
    int? boilerHouseId,
    ImportUpdatePolicy? updatePolicy,
    bool? createMissingHouses,
    bool? createMissingAccounts,
    bool dryRun = false,
  }) =>
      importUpload(
        kind,
        UploadFile.fromPath(filePath),
        registryName: registryName,
        fillEmptyOnly: fillEmptyOnly,
        boilerHouseId: boilerHouseId,
        updatePolicy: updatePolicy,
        createMissingHouses: createMissingHouses,
        createMissingAccounts: createMissingAccounts,
        dryRun: dryRun,
      );

  Future<Map<String, dynamic>> importUploadRaw(
    String kind,
    UploadFile file, {
    String? registryName,
    bool fillEmptyOnly = false,
    int? boilerHouseId,
    ImportUpdatePolicy? updatePolicy,
    bool? createMissingHouses,
    bool? createMissingAccounts,
    bool dryRun = false,
    int? previewLimit,
    ProgressCallback? onSendProgress,
  }) async {
    final endpoint = {
      'mkd': '/gis/import/houses',
      'ls': '/gis/import/accounts',
      'pd': '/gis/import/payment-documents',
      'kvit': '/gis/import/acknowledgments',
      // Сведения о внесённой плате: идентификаторы извещений и номера
      // платежей портала. Без них квитирование уходит с «квитирование
      // возможно? = Нет» — портал опознаёт платёж только по ним.
      'notices': '/gis/import/payment-notices',
      // Обращения: котельная обязательна (у инцидента она NOT NULL).
      'appeals': '/gis/import/appeals',
    }[kind];
    if (endpoint == null) {
      throw ArgumentError('Неизвестный тип шаблона: $kind');
    }

    final formMap = <String, dynamic>{
      'file': await file.toMultipartFile(),
      if (kind == 'mkd' || kind == 'ls')
        'registry_name': ?importRegistryName(registryName),
    };
    if (updatePolicy != null) {
      formMap['update_policy'] = updatePolicy.toJsonString();
    }
    if (dryRun) {
      formMap['dry_run'] = 'true';
      if (previewLimit != null) {
        formMap['preview_limit'] = '$previewLimit';
      }
    }
    if (boilerHouseId != null) {
      formMap['boiler_house_id'] = '$boilerHouseId';
    }
    if (createMissingHouses != null) {
      formMap['create_missing_houses'] = '$createMissingHouses';
    }
    if (createMissingAccounts != null) {
      formMap['create_missing_accounts'] = '$createMissingAccounts';
    }

    final form = FormData.fromMap(formMap);
    final response = await _dio.post(
      endpoint,
      data: form,
      onSendProgress: onSendProgress,
      queryParameters: {
        'fill_empty_only': fillEmptyOnly,
        // `?` — элемент опускается, когда значение null: котельную
        // передаём только если оператор её выбрал.
        'boiler_house_id': ?boilerHouseId,
        'create_missing_houses': ?createMissingHouses,
        'create_missing_accounts': ?createMissingAccounts,
        if (dryRun) 'dry_run': true,
      },
      // Разбор большого файла на сервере (10k+ ЛС) может занять несколько минут.
      options: Options(
        // Потеря ответа не означает откат записи. Проверяем журнал заданий.
        extra: {if (kind == 'mkd' && !dryRun) retrySkipExtraKey: true},
        sendTimeout: const Duration(minutes: 5),
        receiveTimeout: const Duration(minutes: 10),
      ),
    );
    return (response.data as Map).cast<String, dynamic>();
  }

  Future<GisImportResult> importUpload(
    String kind,
    UploadFile file, {
    String? registryName,
    bool fillEmptyOnly = false,
    int? boilerHouseId,
    ImportUpdatePolicy? updatePolicy,
    bool? createMissingHouses,
    bool? createMissingAccounts,
    bool dryRun = false,
  }) async {
    final raw = await importUploadRaw(
      kind,
      file,
      registryName: registryName,
      fillEmptyOnly: fillEmptyOnly,
      boilerHouseId: boilerHouseId,
      updatePolicy: updatePolicy,
      createMissingHouses: createMissingHouses,
      createMissingAccounts: createMissingAccounts,
      dryRun: dryRun,
    );
    return GisImportResult.fromJson(raw);
  }

  // ───────── «Экспорт плана работ» (PFRPLAN) ─────────

  /// Выгрузка заполненных шаблонов плана работ.
  Future<GisExportResult> exportWorkPlans({List<int>? locationIds}) =>
      _download('/gis/export/work-plans',
          query: _ids('location_ids', locationIds));

  /// Статус загруженных шаблонов плана.
  Future<Map<String, dynamic>> planTemplatesStatus() async {
    final response = await _dio.get('/work-plans/templates-status');
    return (response.data as Map).cast<String, dynamic>();
  }

  /// Загрузка шаблонов «Экспорт плана работ» с портала.
  Future<Map<String, dynamic>> uploadPlanTemplates(
      List<String> filePaths) =>
      uploadPlanTemplateFiles(filePaths.map(UploadFile.fromPath).toList());

  Future<Map<String, dynamic>> uploadPlanTemplateFiles(
      List<UploadFile> files) async {
    final form = FormData();
    for (final file in files) {
      form.files.add(MapEntry('files', await file.toMultipartFile()));
    }
    final response = await _dio.post(
      '/work-plans/upload-templates',
      data: form,
      options: Options(receiveTimeout: const Duration(minutes: 3)),
    );
    return (response.data as Map).cast<String, dynamic>();
  }

  /// Привязка шаблона плана к дому.
  Future<Map<String, dynamic>> bindPlanTemplate(
      String workListGuid, int? locationId) async {
    final response = await _dio.post('/work-plans/templates/bind', data: {
      'work_list_guid': workListGuid,
      'location_id': locationId,
    });
    return (response.data as Map).cast<String, dynamic>();
  }

  /// Удалить шаблон плана работ.
  Future<void> deletePlanTemplate(String workListGuid) async {
    await _dio.delete('/work-plans/templates/${Uri.encodeComponent(workListGuid)}');
  }

  /// Поиск домов для привязки шаблона плана.
  Future<List<Map<String, dynamic>>> searchPlanHouses(String q) async {
    final response = await _dio.get('/work-plans/templates/house-options',
        queryParameters: {'q': q, 'limit': 50});
    final items = (response.data as Map)['items'] as List? ?? const [];
    return items.map((e) => (e as Map).cast<String, dynamic>()).toList();
  }

  // ───────── «Фиксация работ и услуг» (PFRCOMP_v2) ─────────

  /// Выгрузка заполненных шаблонов фиксации работ.
  Future<GisExportResult> exportWorkReports({List<int>? locationIds}) =>
      _download('/gis/export/work-reports',
          query: _ids('location_ids', locationIds));

  /// Статус загруженных шаблонов фиксации.
  Future<Map<String, dynamic>> reportTemplatesStatus() async {
    final response = await _dio.get('/work-reports/templates-status');
    return (response.data as Map).cast<String, dynamic>();
  }

  /// Загрузка шаблонов «Экспорт отчёта о работах» с портала.
  Future<Map<String, dynamic>> uploadReportTemplates(
      List<String> filePaths) =>
      uploadReportTemplateFiles(filePaths.map(UploadFile.fromPath).toList());

  Future<Map<String, dynamic>> uploadReportTemplateFiles(
      List<UploadFile> files) async {
    final form = FormData();
    for (final file in files) {
      form.files.add(MapEntry('files', await file.toMultipartFile()));
    }
    final response = await _dio.post(
      '/work-reports/upload-templates',
      data: form,
      options: Options(receiveTimeout: const Duration(minutes: 3)),
    );
    return (response.data as Map).cast<String, dynamic>();
  }

  /// Привязка шаблона фиксации к дому.
  Future<Map<String, dynamic>> bindReportTemplate(
      String reportingPeriodGuid, int? locationId, {DateTime? period}) async {
    final response = await _dio.post('/work-reports/templates/bind', data: {
      'reporting_period_guid': reportingPeriodGuid,
      'location_id': locationId,
      if (period != null) 'year': period.year,
      if (period != null) 'month': period.month,
    });
    return (response.data as Map).cast<String, dynamic>();
  }

  /// Удалить шаблон фиксации работ.
  Future<void> deleteReportTemplate(String reportingPeriodGuid) async {
    await _dio.delete('/work-reports/templates/${Uri.encodeComponent(reportingPeriodGuid)}');
  }

  /// Поиск домов для привязки шаблона фиксации.
  Future<List<Map<String, dynamic>>> searchReportHouses(String q) async {
    final response = await _dio.get('/work-reports/templates/house-options',
        queryParameters: {'q': q, 'limit': 50});
    final items = (response.data as Map)['items'] as List? ?? const [];
    return items.map((e) => (e as Map).cast<String, dynamic>()).toList();
  }

  Map<String, dynamic> _ids(String key, List<int>? ids) =>
      (ids == null || ids.isEmpty) ? const {} : {key: ids};

  String _date(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}
