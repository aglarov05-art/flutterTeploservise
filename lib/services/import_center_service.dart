import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../database/offline_identity.dart';
import '../models/import_policy_models.dart';
import '../utils/upload_file.dart';
import 'accounts_bulk_service.dart';
import 'base_api_service.dart';
import 'data_import_service.dart';
import 'gis_service.dart';
import 'import_xls_service.dart';

final importPolicyStorageProvider = Provider<ImportPolicyStorage>((ref) {
  return ImportPolicyStorage(scope: ref.watch(offlineIdentityProvider).folder);
});

final importCenterServiceProvider = Provider<ImportCenterService>((ref) {
  return ImportCenterService(
    dio: ref.watch(dioProvider),
    gisService: ref.watch(gisServiceProvider),
    accountsBulkService: ref.watch(accountsBulkServiceProvider),
    importXlsService: ref.watch(importXlsServiceProvider),
    dataImportService: ref.watch(dataImportServiceProvider),
  );
});

final importPolicySchemaProvider =
    FutureProvider.autoDispose<ImportPolicySchema>((ref) async {
  ref.watch(offlineIdentityProvider);
  return ref.watch(importCenterServiceProvider).getPolicySchema();
});

final importOverviewStatsProvider =
    FutureProvider.autoDispose<ImportOverviewStats>((ref) async {
  ref.watch(offlineIdentityProvider);
  return ref.watch(importCenterServiceProvider).getStatusOverview();
});

/// Хранилище последних настроек политики и пользовательских профилей
/// в [SharedPreferences] (работает на Web, iOS, macOS, Windows).
class ImportPolicyStorage {
  final String scope;

  ImportPolicyStorage({this.scope = 'guest'});

  String get _lastPrefix => 'import_policy_last_v2_${scope}_';
  String get _profilesKey => 'import_policy_profiles_v2_$scope';

  Future<ImportUpdatePolicy?> loadLastPolicy(String scenarioTag) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('$_lastPrefix$scenarioTag');
      if (raw == null || raw.isEmpty) return null;
      final map = jsonDecode(raw);
      if (map is Map) {
        return ImportUpdatePolicy.fromJson(map.cast<String, dynamic>());
      }
    } catch (_) {
      // Повреждённый кэш не должен ломать экран импорта.
    }
    return null;
  }

  Future<void> saveLastPolicy(
    String scenarioTag,
    ImportUpdatePolicy policy,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    // house_boiler_map и item_overrides зависят от конкретного файла — не залипают между файлами.
    final cleaned = policy.copyWith(
      missing: policy.missing.copyWith(houseBoilerMap: const {}),
      clearItemOverrides: true,
    );
    await prefs.setString('$_lastPrefix$scenarioTag', cleaned.toJsonString());
  }

  Future<List<SavedPolicyProfile>> loadProfiles({String? scenarioTag}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_profilesKey);
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final all = decoded
          .whereType<Map>()
          .map((e) => SavedPolicyProfile.fromJson(e.cast<String, dynamic>()))
          .toList();
      if (scenarioTag == null) return all;
      return all.where((p) => p.scenarioTag == scenarioTag).toList();
    } catch (_) {
      return const [];
    }
  }

  Future<SavedPolicyProfile> saveProfile({
    required String name,
    required String scenarioTag,
    required ImportUpdatePolicy policy,
  }) async {
    final all = List<SavedPolicyProfile>.from(await loadProfiles());
    final cleaned = policy.copyWith(
      clearPresetId: true,
      missing: policy.missing.copyWith(houseBoilerMap: const {}),
      clearItemOverrides: true,
    );
    final profile = SavedPolicyProfile(
      id: 'custom_${DateTime.now().microsecondsSinceEpoch}',
      name: name.trim(),
      scenarioTag: scenarioTag,
      policy: cleaned,
      savedAt: DateTime.now(),
    );
    all.removeWhere(
      (p) =>
          p.scenarioTag == scenarioTag &&
          p.name.toLowerCase() == profile.name.toLowerCase(),
    );
    all.insert(0, profile);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _profilesKey,
      jsonEncode(all.map((e) => e.toJson()).toList()),
    );
    return profile;
  }

  Future<void> deleteProfile(String id) async {
    final all = List<SavedPolicyProfile>.from(await loadProfiles());
    all.removeWhere((p) => p.id == id);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _profilesKey,
      jsonEncode(all.map((e) => e.toJson()).toList()),
    );
  }
}

/// Единый координатор Центра импорта.
///
/// Все файловые операции принимают [UploadFile] и пересоздают [MultipartFile]
/// заново на каждый запрос (Dry-Run → Apply безопасно на Web и IO).
class ImportCenterService {
  final Dio _dio;
  final GisService _gisService;
  final AccountsBulkService _accountsBulkService;
  final ImportXlsService _importXlsService;
  final DataImportService _dataImportService;

  ImportCenterService({
    required Dio dio,
    required GisService gisService,
    required AccountsBulkService accountsBulkService,
    required ImportXlsService importXlsService,
    required DataImportService dataImportService,
  })  : _dio = dio,
        _gisService = gisService,
        _accountsBulkService = accountsBulkService,
        _importXlsService = importXlsService,
        _dataImportService = dataImportService;

  /// Области, которые нужно перечитать помимо событий журнала. Если сервер
  /// записал reload МКД, его доставит WS или incrementalSync с дедупликацией.
  /// null пропускает отдельный запрос, пустой список означает полную загрузку.
  static List<String>? reloadScopes(
    ImportScenario scenario,
    ImportExecutionResult result,
    ImportUpdatePolicy policy,
  ) {
    if (scenario == ImportScenario.legacyMigration) return const [];
    if (scenario != ImportScenario.mkdTemplate) {
      return const ['saved_location', 'account', 'payment_document', 'tariff'];
    }
    final actionId = result.raw['reload_action_id'];
    final scopes = [
      if (actionId is! int || actionId <= 0) 'saved_location',
      if (policy.missing.createMissingAccounts ||
          result.byFieldUpdated.keys.any((key) => key.startsWith('accounts.')))
        'account',
    ];
    return scopes.isEmpty ? null : scopes;
  }

  Future<ImportPolicySchema> getPolicySchema() async {
    try {
      final response = await _dio.get('/import/policy-schema');
      if (response.data is Map) {
        return ImportPolicySchema.fromJson(
          (response.data as Map).cast<String, dynamic>(),
        );
      }
    } catch (_) {
      // Локальный fallback идентичен каталогу бэкенда.
    }
    return ImportPolicySchema.fallback();
  }

  Future<ImportOverviewStats> getStatusOverview() async {
    final response = await _dio.get('/import/status-overview');
    if (response.data is Map) {
      return ImportOverviewStats.fromJson(
        (response.data as Map).cast<String, dynamic>(),
      );
    }
    return const ImportOverviewStats();
  }

  Future<XlsInspectResult?> inspectXls({
    UploadFile? file,
    UploadFile? file2,
    String? selectedPeriod,
  }) =>
      _importXlsService.inspectXls(
        file: file,
        file2: file2,
        selectedPeriod: selectedPeriod,
      );

  /// Выполнить Dry-Run или реальную загрузку для выбранного сценария.
  Future<ImportExecutionResult> execute({
    required ImportScenario scenario,
    required List<UploadFile> files,
    required ImportUpdatePolicy policy,
    required bool dryRun,
    int? boilerHouseId,
    String? registryName,
    // Для Шага 2 (таблица ЛС):
    int? defaultLocationId,
    int? forceLocationId,
    String numberTemplate = '{house}-{apt}',
    String? jkuTemplate,
    String premisesType = 'Жилое помещение',
    String accountType = 'ЛС УО',
    bool preferFileNumbers = true,
    bool replaceExisting = false,
    // Для Шага 3 (портал / доп. шаблоны ГИС):
    bool reconcile = true,
    bool reconcileOnly = false,
    String gisExtraKind = 'pd',
    // Для Шага 4 (XLS):
    UploadFile? xlsFile2,
    String? periodDate,
    String tariffService = 'auto',
    String tariffServiceOdn = 'auto',
    bool confirmPeriodMismatch = false,
    bool confirmOverwriteCashierOps = false,
    bool preserveCashierOpsAccounts = false,
    bool autoBackfill = false,
    int? previewLimit,
    ProgressCallback? onSendProgress,
  }) async {
    if (files.isEmpty) {
      throw ArgumentError('Не выбран ни один файл для загрузки');
    }

    switch (scenario) {
      case ImportScenario.mkdTemplate:
        final raw = await _gisService.importUploadRaw(
          'mkd',
          files.first,
          registryName: registryName,
          boilerHouseId: boilerHouseId,
          updatePolicy: policy,
          createMissingHouses: policy.missing.createMissingHouses,
          createMissingAccounts: policy.missing.createMissingAccounts,
          dryRun: dryRun,
          previewLimit: previewLimit,
          onSendProgress: onSendProgress,
        );
        return ImportExecutionResult.fromJson(raw, fallbackDryRun: dryRun);

      case ImportScenario.gisAccountsTemplate:
        final raw = await _gisService.importUploadRaw(
          'ls',
          files.first,
          registryName: registryName,
          boilerHouseId: boilerHouseId,
          updatePolicy: policy,
          createMissingHouses: policy.missing.createMissingHouses,
          createMissingAccounts: policy.missing.createMissingAccounts,
          dryRun: dryRun,
          previewLimit: previewLimit,
        );
        return ImportExecutionResult.fromJson(raw, fallbackDryRun: dryRun);

      case ImportScenario.accountsTable:
        final raw = await _accountsBulkService.importUploadFileRaw(
          file: files.first,
          registryName: registryName,
          defaultLocationId: defaultLocationId,
          forceLocationId: forceLocationId,
          numberTemplate: numberTemplate,
          jkuTemplate: jkuTemplate,
          premisesType: premisesType,
          accountType: accountType,
          preferFileNumbers: preferFileNumbers,
          replaceExisting: replaceExisting,
          dryRun: dryRun,
          updatePolicy: policy,
          createMissingHouses: policy.missing.createMissingHouses,
          boilerHouseId: boilerHouseId,
          previewLimit: previewLimit,
        );
        return ImportExecutionResult.fromJson(raw, fallbackDryRun: dryRun);

      case ImportScenario.gisPortalBundle:
        final raw = await _gisService.importPortalBundleFiles(
          files,
          registryName: reconcileOnly ? null : registryName,
          reconcile: reconcile,
          reconcileOnly: reconcileOnly,
          boilerHouseId: boilerHouseId,
          updatePolicy: reconcileOnly ? null : policy,
          createMissingHouses:
              reconcileOnly ? null : policy.missing.createMissingHouses,
          createMissingAccounts:
              reconcileOnly ? null : policy.missing.createMissingAccounts,
          dryRun: reconcileOnly ? false : dryRun,
          previewLimit: previewLimit,
        );
        return ImportExecutionResult.fromJson(
          raw,
          fallbackDryRun: reconcileOnly ? true : dryRun,
        );

      case ImportScenario.gisExtraTemplates:
        final raw = await _gisService.importUploadRaw(
          gisExtraKind,
          files.first,
          boilerHouseId: gisExtraKind == 'appeals' ? boilerHouseId : null,
          updatePolicy: gisExtraKind == 'appeals' ? null : policy,
          dryRun: gisExtraKind == 'appeals' ? false : dryRun,
          previewLimit: previewLimit,
        );
        return ImportExecutionResult.fromJson(raw, fallbackDryRun: dryRun);

      case ImportScenario.billingXls:
        final raw = await _importXlsService.importXls(
          file: files.first,
          registryName: registryName,
          file2: xlsFile2,
          periodDate: periodDate ?? _currentPeriodStr(),
          tariffService: tariffService,
          tariffServiceOdn: tariffServiceOdn,
          boilerHouseId: boilerHouseId,
          updatePolicy: policy,
          createMissingHouses: policy.missing.createMissingHouses,
          dryRun: dryRun,
          confirmPeriodMismatch: confirmPeriodMismatch,
          confirmOverwriteCashierOps: confirmOverwriteCashierOps,
          preserveCashierOpsAccounts: preserveCashierOpsAccounts,
          autoBackfill: autoBackfill,
          previewLimit: previewLimit,
          onSendProgress: onSendProgress,
        );
        return ImportExecutionResult.fromJson(raw, fallbackDryRun: dryRun);

      case ImportScenario.legacyMigration:
        final raw = await _dataImportService.uploadFileRaw(
          files.first,
          updatePolicy: policy,
          createMissingHouses: policy.missing.createMissingHouses,
          boilerHouseId: boilerHouseId,
          dryRun: dryRun,
          previewLimit: previewLimit,
          onProgress: onSendProgress,
        );
        return ImportExecutionResult.fromJson(raw, fallbackDryRun: dryRun);
    }
  }

  static String _currentPeriodStr() {
    final now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-01';
  }
}
