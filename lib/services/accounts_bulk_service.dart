import 'package:universal_io/universal_io.dart';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/import_policy_models.dart';
import '../repositories/offline_bulk_accounts.dart';
import '../utils/import_registry_name.dart';
import '../utils/safe_filename.dart';
import '../utils/upload_file.dart';
import 'base_api_service.dart';

/// Массовое создание лицевых счетов — по домам и из файла.
///
/// Вынесено в сервис, а не живёт в экране: тех же вызовов требуют два
/// экрана (настройки и карточка дома), а Dio-запросы внутри виджета
/// пришлось бы дублировать.
final accountsBulkServiceProvider = Provider<AccountsBulkService>((ref) {
  return AccountsBulkService(ref.watch(dioProvider), offline: () => ref.read(offlineBulkAccountsProvider));
});

/// Дом-кандидат на создание счетов.
class BulkHouse {
  final int id;
  final String name;
  final int? boilerHouseId;
  final String? boilerHouseName;

  /// Количество КВАРТИР из карточки дома. Нежилые помещения сюда не
  /// входят — счета по ним заводятся отдельно.
  final int? apartments;

  /// Сколько лицевых счетов уже есть. По этому числу экран снимает
  /// галочку: повторно создавать не нужно.
  final int accountsCount;

  final String? cadastralNumber;

  /// Дом без котельной, но с лицевыми счетами (например, из XLS-импорта).
  final bool isOrphan;

  const BulkHouse({
    required this.id,
    required this.name,
    this.boilerHouseId,
    this.boilerHouseName,
    this.apartments,
    this.accountsCount = 0,
    this.cadastralNumber,
    this.isOrphan = false,
  });

  factory BulkHouse.fromJson(Map<String, dynamic> json) => BulkHouse(
        id: json['id'] as int,
        name: json['name']?.toString() ?? '',
        boilerHouseId: json['boiler_house_id'] as int?,
        boilerHouseName: json['boiler_house_name'] as String?,
        apartments: json['apartments'] as int?,
        accountsCount: (json['accounts_count'] as num?)?.toInt() ?? 0,
        cadastralNumber: json['cadastral_number'] as String?,
        isOrphan: json['is_orphan'] as bool? ?? false,
      );

  /// Счета уже созданы — дом по умолчанию не отмечается.
  bool get hasAccounts => accountsCount > 0;

  /// Без количества квартир создавать нечего.
  bool get canGenerate => (apartments ?? 0) > 0;

  /// Сколько счетов появится: уже существующие пропускаются сервером.
  int get plannedCount {
    final total = apartments ?? 0;
    final left = total - accountsCount;
    return left > 0 ? left : 0;
  }
}

/// Итог создания — общий для всех режимов.
class BulkResult {
  final bool dryRun;
  final bool offlineQueued;
  final int created;

  /// Сколько будет создано в пробном прогоне.
  final int wouldCreate;
  final int? accountsBefore;
  final int? accountsAfter;
  final int skipped;
  final List<String> warnings;
  final List<BulkHouseResult> houses;

  /// Адреса из файла, которым не нашлось дома.
  final List<String> unresolvedAddresses;

  /// Была ли это замена ранее загруженных счетов.
  final bool replaced;

  /// Сколько счетов удалено — всего и из них «не было в файле».
  final int deleted;
  final int deletedAbsent;

  /// Обновлено на месте: счёт с платежами удалять нельзя.
  final int updated;

  /// Оставлено, хотя в файле их нет: за ними деньги.
  final int keptWithHistory;

  /// Найдено существующих и не потребовавших изменений.
  final int unchanged;

  /// Сколько причин было на сервере всего (в `warnings` — не больше предела).
  final int warningsTotal;

  const BulkResult({
    required this.dryRun,
    this.offlineQueued = false,
    required this.created,
    required this.wouldCreate,
    this.accountsBefore,
    this.accountsAfter,
    required this.skipped,
    required this.warnings,
    required this.houses,
    required this.unresolvedAddresses,
    this.replaced = false,
    this.deleted = 0,
    this.deletedAbsent = 0,
    this.updated = 0,
    this.keptWithHistory = 0,
    this.unchanged = 0,
    int? warningsTotal,
  }) : warningsTotal = warningsTotal ?? warnings.length;

  factory BulkResult.fromJson(Map<String, dynamic> json) => BulkResult(
        dryRun: json['dry_run'] as bool? ?? false,
        offlineQueued: json['offline_queued'] == true,
        created: (json['created'] as num?)?.toInt() ?? 0,
        wouldCreate: (json['would_create'] as num?)?.toInt() ?? 0,
        accountsBefore: (json['accounts_before'] as num?)?.toInt(),
        accountsAfter: (json['accounts_after'] as num?)?.toInt(),
        skipped: (json['skipped'] as num?)?.toInt() ?? 0,
        warnings: ((json['warnings'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList(),
        warningsTotal: (json['warnings_total'] as num?)?.toInt(),
        unchanged: (json['unchanged'] as num?)?.toInt() ?? 0,
        houses: ((json['houses'] as List?) ?? const [])
            .map((e) => BulkHouseResult.fromJson((e as Map).cast()))
            .toList(),
        unresolvedAddresses:
            ((json['unresolved_addresses'] as List?) ?? const [])
                .map((e) => e.toString())
                .toList(),
        replaced: json['replaced'] as bool? ?? false,
        deleted: (json['deleted'] as num?)?.toInt() ?? 0,
        deletedAbsent: (json['deleted_absent'] as num?)?.toInt() ?? 0,
        updated: (json['updated'] as num?)?.toInt() ?? 0,
        keptWithHistory: (json['kept_with_history'] as num?)?.toInt() ?? 0,
      );
}

/// Что получилось по одному дому.
class BulkHouseResult {
  final int? locationId;
  final String? name;

  /// Адрес, как он написан в файле. Отличается от `name`, когда дом
  /// нашёлся нечётко: «Айвазовского 2» → «ул. Айвазовского, д. 2А».
  final String? addressInFile;
  final int created;
  final int skipped;
  final int rows;

  /// Почему дом пропущен целиком.
  final String? reason;

  const BulkHouseResult({
    this.locationId,
    this.name,
    this.addressInFile,
    this.created = 0,
    this.skipped = 0,
    this.rows = 0,
    this.reason,
  });

  factory BulkHouseResult.fromJson(Map<String, dynamic> json) =>
      BulkHouseResult(
        locationId: json['location_id'] as int?,
        name: json['name'] as String?,
        addressInFile: json['address_in_file'] as String?,
        created: (json['created'] as num?)?.toInt() ?? 0,
        skipped: (json['skipped'] as num?)?.toInt() ?? 0,
        rows: (json['rows'] as num?)?.toInt() ?? 0,
        reason: json['reason'] as String?,
      );
}

/// Колонка шаблона-таблицы — для справки на экране.
class TemplateField {
  final String key;
  final String title;

  /// Куда уедет в портал: лист и колонка шаблона ЛС.
  final String gis;
  final String example;
  final bool required;

  const TemplateField({
    required this.key,
    required this.title,
    required this.gis,
    required this.example,
    required this.required,
  });

  factory TemplateField.fromJson(Map<String, dynamic> json) => TemplateField(
        key: json['key']?.toString() ?? '',
        title: json['title']?.toString() ?? '',
        gis: json['gis']?.toString() ?? '',
        example: json['example']?.toString() ?? '',
        required: json['required'] as bool? ?? false,
      );
}

/// Разобранный файл: строки и сводка по домам.
class ParsedApartments {
  final int count;
  final List<Map<String, dynamic>> rows;

  /// Адреса домов из файла. Пусто — колонки адреса нет, и файл
  /// относится к одному дому.
  final List<String> addresses;
  final Map<String, int> byAddress;
  final bool multiHouse;
  final int withoutAddress;
  final Map<String, String> columns;
  final List<String> warnings;

  const ParsedApartments({
    required this.count,
    required this.rows,
    required this.addresses,
    required this.byAddress,
    required this.multiHouse,
    required this.withoutAddress,
    required this.columns,
    required this.warnings,
  });

  factory ParsedApartments.fromJson(Map<String, dynamic> json) {
    final byAddress = <String, int>{};
    for (final entry in (json['by_address'] as List?) ?? const []) {
      final map = (entry as Map).cast<String, dynamic>();
      byAddress[map['address']?.toString() ?? ''] =
          (map['count'] as num?)?.toInt() ?? 0;
    }
    return ParsedApartments(
      count: (json['count'] as num?)?.toInt() ?? 0,
      rows: ((json['rows'] as List?) ?? const [])
          .map((e) => (e as Map).cast<String, dynamic>())
          .toList(),
      addresses: ((json['addresses'] as List?) ?? const [])
          .map((e) => e.toString())
          .toList(),
      byAddress: byAddress,
      multiHouse: json['multi_house'] as bool? ?? false,
      withoutAddress: (json['without_address'] as num?)?.toInt() ?? 0,
      columns: ((json['columns'] as Map?) ?? const {})
          .map((k, v) => MapEntry(k.toString(), v.toString())),
      warnings: ((json['warnings'] as List?) ?? const [])
          .map((e) => e.toString())
          .toList(),
    );
  }
}

/// Дома котельных и число счетов-сирот.
///
/// Сироты лежат в домах АДРЕСНОЙ БАЗЫ — той, из которой дом выбирают
/// кнопкой «Копировать из…». На экране таких домов нет, поэтому
/// оператор видит «счетов нет», а их номера заняты.
class HousesInfo {
  final List<BulkHouse> houses;
  final int orphanAccounts;

  const HousesInfo({required this.houses, this.orphanAccounts = 0});
}

/// Итог очистки лицевых счетов домов.
class ClearResult {
  final bool dryRun;
  final int deleted;

  /// Сколько будет удалено в пробном прогоне.
  final int wouldDelete;

  /// Всего счетов в выбранных домах.
  final int total;

  /// Сохранено: за счётом платежи, квитанции или обещания оплаты.
  final int keptWithHistory;
  final List<String> warnings;

  const ClearResult({
    required this.dryRun,
    required this.deleted,
    required this.wouldDelete,
    required this.total,
    required this.keptWithHistory,
    required this.warnings,
  });

  factory ClearResult.fromJson(Map<String, dynamic> json) => ClearResult(
        dryRun: json['dry_run'] as bool? ?? false,
        deleted: (json['deleted'] as num?)?.toInt() ?? 0,
        wouldDelete: (json['would_delete'] as num?)?.toInt() ?? 0,
        total: (json['total'] as num?)?.toInt() ?? 0,
        keptWithHistory: (json['kept_with_history'] as num?)?.toInt() ?? 0,
        warnings: ((json['warnings'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList(),
      );
}

/// Итог чистки дублей адресной базы.
class DedupeResult {
  final bool dryRun;
  final int removed;
  final int wouldRemove;
  final int? locationsBefore;
  final int? locationsAfter;

  /// Сколько адресов имело дубли.
  final int groupsTotal;

  const DedupeResult({
    required this.dryRun,
    required this.removed,
    required this.wouldRemove,
    required this.groupsTotal,
    this.locationsBefore,
    this.locationsAfter,
  });

  factory DedupeResult.fromJson(Map<String, dynamic> json) => DedupeResult(
        dryRun: json['dry_run'] as bool? ?? false,
        removed: (json['removed'] as num?)?.toInt() ?? 0,
        wouldRemove: (json['would_remove'] as num?)?.toInt() ?? 0,
        groupsTotal: (json['groups_total'] as num?)?.toInt() ?? 0,
        locationsBefore: (json['locations_before'] as num?)?.toInt(),
        locationsAfter: (json['locations_after'] as num?)?.toInt(),
      );
}

/// Сервер не умеет замену: обновлён клиент, но не бэкенд.
///
/// Отдельным типом, а не текстом в общей ошибке: экран по нему
/// показывает, что именно делать, и — главное — НЕ сообщает об успехе.
class BulkReplaceUnsupported implements Exception {
  const BulkReplaceUnsupported();

  @override
  String toString() =>
      'Сервер не поддерживает замену лицевых счетов: обновлён клиент, '
      'но не серверная часть. Запустите deploy_accounts_mass.sh — '
      'до этого замена молча добавляла бы счета к прежним.';
}

class AccountsBulkService {
  final Dio _dio;

  final OfflineBulkAccounts Function()? offline;

  AccountsBulkService(this._dio, {this.offline});

  /// Для разбора, предпросмотра и записи используем одну версию таблицы.
  /// Лимит совпадает с MAX_APARTMENTS_FILE в API.
  static Future<UploadFile> freezeUpload(UploadFile upload) async {
    const limit = 10 * 1024 * 1024;
    const oversized = FormatException('Размер файла превышает 10 МБ');
    final source = upload.bytes;
    final Uint8List snapshot;
    if (source != null) {
      if (source.length > limit) throw oversized;
      snapshot = Uint8List.fromList(source);
    } else {
      final buffer = BytesBuilder(copy: false);
      await for (final chunk in File(upload.path!).openRead(0, limit + 1)) {
        if (buffer.length + chunk.length > limit) throw oversized;
        buffer.add(chunk);
      }
      snapshot = buffer.takeBytes();
    }
    return UploadFile(name: upload.name, bytes: snapshot.asUnmodifiableView());
  }

  /// Разбор больших таблиц и создание тысяч счетов идут дольше обычного
  /// запроса, поэтому таймаут поднят.
  static const _long = Duration(minutes: 5);

  Future<HousesInfo> houses() async {
    final response = await _dio.get('/accounts/bulk-generate/candidates');
    final data = (response.data as Map).cast<String, dynamic>();
    return HousesInfo(
      houses: ((data['houses'] as List?) ?? const [])
          .map((e) => BulkHouse.fromJson((e as Map).cast<String, dynamic>()))
          .toList(),
      orphanAccounts: (data['orphan_accounts'] as num?)?.toInt() ?? 0,
    );
  }

  Future<List<TemplateField>> templateFields() async {
    final response = await _dio.get('/accounts/apartments-template/fields');
    final data = (response.data as Map).cast<String, dynamic>();
    return ((data['columns'] as List?) ?? const [])
        .map((e) => TemplateField.fromJson((e as Map).cast<String, dynamic>()))
        .toList();
  }

  /// Скачивает шаблон-таблицу в байтах (работает на Web, Desktop и Mobile).
  Future<({Uint8List bytes, String fileName})> downloadTemplateBytes({
    bool prefill = true,
  }) async {
    final response = await _dio.get<List<int>>(
      '/accounts/apartments-template/download',
      queryParameters: {'prefill': prefill},
      options: Options(responseType: ResponseType.bytes),
    );
    final name = safeFileName(
      'Лицевые счета ${fileTimeStamp()}.xlsx',
      fallback: 'accounts_template.xlsx',
    );
    return (bytes: Uint8List.fromList(response.data ?? const []), fileName: name);
  }

  /// Скачивает шаблон-таблицу во временный файл.
  ///
  /// `prefill` — подставить адреса домов и номера квартир: оператору
  /// остаётся вписать площади и ФИО, а не копировать адрес в каждую
  /// строку вручную.
  Future<File> downloadTemplate({bool prefill = true}) async {
    final downloaded = await downloadTemplateBytes(prefill: prefill);
    final dir = await getTemporaryDirectory();
    final file = File(p.join(dir.path, downloaded.fileName));
    await file.writeAsBytes(downloaded.bytes);
    return file;
  }

  /// Что нашлось в файле — без записи в базу.
  Future<ParsedApartments> previewFile(String filePath) =>
      previewUploadFile(UploadFile.fromPath(filePath));

  Future<ParsedApartments> previewUploadFile(UploadFile file) async {
    final form = FormData.fromMap({
      'file': await file.toMultipartFile(),
    });
    final response = await _dio.post(
      '/accounts/import-apartments/preview',
      data: form,
      options: Options(receiveTimeout: _long),
    );
    return ParsedApartments.fromJson((response.data as Map).cast());
  }

  /// Создание счетов по домам: номера квартир 1..N из карточки дома.
  Future<BulkResult> generateByHouses({
    required List<int> locationIds,
    required String numberTemplate,
    String? jkuTemplate,
    required String premisesType,
    required String accountType,
    bool dryRun = false,
  }) async {
    final body = <String, dynamic>{
      'location_ids': locationIds,
      'number_template': numberTemplate,
      if (jkuTemplate != null && jkuTemplate.isNotEmpty) 'jku_template': jkuTemplate,
      'premises_type': premisesType,
      'account_type': accountType,
      'dry_run': dryRun,
    };
    return BulkResult.fromJson(await generate(body, multi: true));
  }

  Future<Map<String, dynamic>> generate(Map<String, dynamic> body, {bool multi = false}) {
    Future<Map<String, dynamic>> online() async {
      final response = await _dio.post(
        multi ? '/accounts/bulk-generate/multi' : '/accounts/bulk-generate',
        data: body,
        options: Options(receiveTimeout: _long),
      );
      return (response.data as Map).cast<String, dynamic>();
    }

    return offline?.call().generate(body, online) ?? online();
  }

  /// Создание счетов по ВСЕМУ файлу: дом у каждой строки свой.
  ///
  /// Отправляется сам файл, а не строки предпросмотра: предпросмотр
  /// отдаёт только первые 100 строк, и по ним из таблицы на пять тысяч
  /// квартир создалось бы сто счетов. Сервер разбирает файл заново.
  Future<BulkResult> importFile({
    required String filePath,
    String? registryName,
    int? defaultLocationId,
    required String numberTemplate,
    String? jkuTemplate,
    required String premisesType,
    required String accountType,
    bool preferFileNumbers = true,
    bool replaceExisting = false,
    bool dryRun = false,
    Set<String> updateFields = const {},
    bool fillEmpty = true,
  }) =>
      importUploadFile(
        file: UploadFile.fromPath(filePath),
        registryName: registryName,
        defaultLocationId: defaultLocationId,
        numberTemplate: numberTemplate,
        jkuTemplate: jkuTemplate,
        premisesType: premisesType,
        accountType: accountType,
        preferFileNumbers: preferFileNumbers,
        replaceExisting: replaceExisting,
        dryRun: dryRun,
        updateFields: updateFields,
        fillEmpty: fillEmpty,
      );

  Future<Map<String, dynamic>> importUploadFileRaw({
    required UploadFile file,
    String? registryName,
    int? defaultLocationId,
    int? forceLocationId,
    required String numberTemplate,
    String? jkuTemplate,
    required String premisesType,
    required String accountType,
    String? entranceNumber,
    String? premisesCharacteristic,
    bool preferFileNumbers = true,
    bool replaceExisting = false,
    bool dryRun = false,
    Set<String> updateFields = const {},
    bool fillEmpty = true,
    ImportUpdatePolicy? updatePolicy,
    bool? createMissingHouses,
    int? boilerHouseId,
    int? previewLimit,
  }) async {
    final formMap = <String, dynamic>{
      // Пересоздаём MultipartFile на каждый вызов (Dry-Run -> Apply).
      'file': await file.toMultipartFile(),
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
    if (createMissingHouses != null) {
      formMap['create_missing_houses'] = '$createMissingHouses';
    }
    if (boilerHouseId != null) {
      formMap['boiler_house_id'] = '$boilerHouseId';
    }
    final form = FormData.fromMap(formMap);
    final response = await _dio.post(
      '/accounts/import-apartments/file',
      data: form,
      queryParameters: {
        'default_location_id': ?defaultLocationId,
        'force_location_id': ?forceLocationId,
        'number_template': numberTemplate,
        if (jkuTemplate != null && jkuTemplate.isNotEmpty)
          'jku_template': jkuTemplate,
        'premises_type': premisesType,
        'account_type': accountType,
        if (entranceNumber != null && entranceNumber.isNotEmpty)
          'entrance_number': entranceNumber,
        if (premisesCharacteristic != null &&
            premisesCharacteristic.isNotEmpty)
          'premises_characteristic': premisesCharacteristic,
        'prefer_file_numbers': preferFileNumbers,
        'replace_existing': replaceExisting,
        'dry_run': dryRun,
        // Поля существующих счетов, обновляемые из файла. Пусто —
        // существующие пропускаются.
        if (updateFields.isNotEmpty) 'update_fields': updateFields.join(','),
        'fill_empty': fillEmpty,
        'create_missing_houses': ?createMissingHouses,
        'boiler_house_id': ?boilerHouseId,
      },
      options: Options(receiveTimeout: _long, sendTimeout: _long),
    );
    final raw = (response.data as Map).cast<String, dynamic>();
    if (replaceExisting && raw['replaced'] != true) {
      throw const BulkReplaceUnsupported();
    }
    return raw;
  }

  Future<BulkResult> importUploadFile({
    required UploadFile file,
    String? registryName,
    int? defaultLocationId,
    int? forceLocationId,
    required String numberTemplate,
    String? jkuTemplate,
    required String premisesType,
    required String accountType,
    String? entranceNumber,
    String? premisesCharacteristic,
    bool preferFileNumbers = true,
    bool replaceExisting = false,
    bool dryRun = false,
    Set<String> updateFields = const {},
    bool fillEmpty = true,
    ImportUpdatePolicy? updatePolicy,
    bool? createMissingHouses,
    int? boilerHouseId,
  }) async {
    final raw = await importUploadFileRaw(
      file: file,
      registryName: registryName,
      defaultLocationId: defaultLocationId,
      forceLocationId: forceLocationId,
      numberTemplate: numberTemplate,
      jkuTemplate: jkuTemplate,
      premisesType: premisesType,
      accountType: accountType,
      entranceNumber: entranceNumber,
      premisesCharacteristic: premisesCharacteristic,
      preferFileNumbers: preferFileNumbers,
      replaceExisting: replaceExisting,
      dryRun: dryRun,
      updateFields: updateFields,
      fillEmpty: fillEmpty,
      updatePolicy: updatePolicy,
      createMissingHouses: createMissingHouses,
      boilerHouseId: boilerHouseId,
    );
    return BulkResult.fromJson(raw);
  }

  /// Полная очистка лицевых счетов выбранных домов.
  ///
  /// `force` — удалять и счета с платежами, вместе с квитанциями и
  /// кассовыми операциями. Без него такие счета сохраняются.
  Future<ClearResult> clearByHouses({
    required List<int> locationIds,
    bool force = false,
    bool includeOrphans = false,
    bool dryRun = false,
  }) async {
    final response = await _dio.post(
      '/accounts/clear-by-houses',
      data: {
        'location_ids': locationIds,
        'force': force,
        'include_orphans': includeOrphans,
        'dry_run': dryRun,
      },
      options: Options(receiveTimeout: _long),
    );
    return ClearResult.fromJson((response.data as Map).cast());
  }

  /// Удаление дублей адресной базы — той, из которой дом выбирают
  /// кнопкой «Копировать из…». Дома котельных и дома со счетами не
  /// трогает.
  Future<DedupeResult> dedupeLocations({bool dryRun = true}) async {
    final response = await _dio.post(
      '/locations/dedupe',
      queryParameters: {'dry_run': dryRun},
      options: Options(receiveTimeout: _long),
    );
    return DedupeResult.fromJson((response.data as Map).cast());
  }

  /// Создание счетов по уже разобранным строкам.
  Future<BulkResult> importRows({
    required List<Map<String, dynamic>> rows,
    String? registryName,
    int? defaultLocationId,
    required String numberTemplate,
    String? jkuTemplate,
    required String premisesType,
    required String accountType,
    bool preferFileNumbers = true,
    bool dryRun = false,
  }) async {
    final response = await _dio.post(
      '/accounts/import-apartments/multi',
      data: {
        'apartments': rows,
        'registry_name': ?importRegistryName(registryName),
        'default_location_id': ?defaultLocationId,
        'number_template': numberTemplate,
        if (jkuTemplate != null && jkuTemplate.isNotEmpty)
          'jku_template': jkuTemplate,
        'premises_type': premisesType,
        'account_type': accountType,
        'prefer_file_numbers': preferFileNumbers,
        'dry_run': dryRun,
      },
      options: Options(receiveTimeout: _long),
    );
    return BulkResult.fromJson((response.data as Map).cast());
  }
}
