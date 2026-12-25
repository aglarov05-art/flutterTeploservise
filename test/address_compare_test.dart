import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/address_matcher_models.dart';
import 'package:teploservice_flutter/models/api_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/models/user_role.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/pending_count_provider.dart';
import 'package:teploservice_flutter/providers/theme_provider.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/address_compare_screen.dart';
import 'package:teploservice_flutter/screens/settings_screen.dart';
import 'package:teploservice_flutter/services/address_matcher_service.dart';
import 'package:teploservice_flutter/services/auth_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/services/retry_interceptor.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';
import 'package:teploservice_flutter/widgets/address_matcher_widgets.dart';
import 'package:teploservice_flutter/widgets/offline_guard.dart';

class _FakeAuthService extends AuthService {
  _FakeAuthService()
      : super(
          Dio(),
          SecureStorageService(),
          DeviceIdService(SecureStorageService()),
        );

  @override
  Future<APIUserResponse> getCurrentUser() async => APIUserResponse(
        id: 1,
        username: 'admin',
        email: 'admin@test.ru',
        lastName: 'Тестов',
        firstName: 'Админ',
        role: UserRole.admin,
        isActive: true,
        createdAt: '2026-01-01T00:00:00Z',
      );
}

class _FixedPermNotifier extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
        isLoaded: true,
        isAdmin: true,
        permissions: {
          PermissionKey.savedLocationRead: true,
          PermissionKey.dataExport: true,
          PermissionKey.dataImport: true,
        },
      );
}

class _FixedTheme extends ThemeController {
  @override
  ThemePreference build() => ThemePreference.dark;
  @override
  Future<void> setTheme(ThemePreference pref) async => state = pref;
}

class _InMemorySecureStorage extends SecureStorageService {
  AddressMatcherApiCredentials saved = const AddressMatcherApiCredentials();

  @override
  Future<AddressMatcherApiCredentials> getAddressMatcherCredentials() async =>
      saved;

  @override
  Future<void> saveAddressMatcherCredentials(
    AddressMatcherApiCredentials creds,
  ) async {
    saved = creds;
  }

  @override
  Future<void> saveAddressMatcherDaDataCredentials({
    required String dadataApiKey,
    required String dadataSecretKey,
    required String dadataMode,
    required String maxApiCalls,
  }) async {
    saved = AddressMatcherApiCredentials(
      dadataApiKey: dadataApiKey.trim(),
      dadataSecretKey: dadataSecretKey.trim(),
      dadataMode: dadataMode.trim(),
      llmApiKey: saved.llmApiKey,
      llmBaseUrl: saved.llmBaseUrl,
      llmModel: saved.llmModel,
      maxApiCalls: maxApiCalls.trim(),
    );
  }

  @override
  Future<void> clearAddressMatcherDaDataKeys() async {
    saved = AddressMatcherApiCredentials(
      dadataApiKey: '',
      dadataSecretKey: '',
      dadataMode: saved.dadataMode,
      llmApiKey: saved.llmApiKey,
      llmBaseUrl: saved.llmBaseUrl,
      llmModel: saved.llmModel,
      maxApiCalls: saved.maxApiCalls,
    );
  }

  @override
  Future<void> saveAddressMatcherLlmCredentials({
    required String llmApiKey,
    required String llmBaseUrl,
    required String llmModel,
  }) async {
    saved = AddressMatcherApiCredentials(
      dadataApiKey: saved.dadataApiKey,
      dadataSecretKey: saved.dadataSecretKey,
      dadataMode: saved.dadataMode,
      llmApiKey: llmApiKey.trim(),
      llmBaseUrl: llmBaseUrl.trim(),
      llmModel: llmModel.trim(),
      maxApiCalls: saved.maxApiCalls,
    );
  }

  @override
  Future<void> clearAddressMatcherLlmKey() async {
    saved = AddressMatcherApiCredentials(
      dadataApiKey: saved.dadataApiKey,
      dadataSecretKey: saved.dadataSecretKey,
      dadataMode: saved.dadataMode,
      llmApiKey: '',
      llmBaseUrl: saved.llmBaseUrl,
      llmModel: saved.llmModel,
      maxApiCalls: saved.maxApiCalls,
    );
  }

  final Map<String, bool> aiConsents = {};

  @override
  Future<void> clearAddressMatcherCredentials() async {
    saved = const AddressMatcherApiCredentials();
  }

  @override
  Future<bool> getAiDataConsent(String provider) async =>
      aiConsents[provider] == true;

  @override
  Future<void> setAiDataConsent(String provider, bool granted) async {
    aiConsents[provider] = granted;
  }

  @override
  Future<void> clearAiDataConsents() async {
    aiConsents.clear();
  }
}

class _ConnectedSocket extends Fake implements RealtimeService {
  @override
  bool get isConnected => true;

  @override
  Stream<bool> get connectionState => const Stream.empty();
}

class _FakeAddressMatcherService extends AddressMatcherService {
  final List<MatcherSessionInfo> sessions;
  final List<MatcherRowItem> items;
  final List<MatcherStreetGroup> streetGroups;
  final List<String> decisionCalls = [];
  final List<String> patchCalls = [];
  final List<String> bulkCalls = [];
  final List<String> undoCalls = [];
  final List<String> uploadCalls = [];
  final List<String> estimateCalls = [];
  final List<int> pulseEstimates = [];
  final List<String> pulseStarts = [];
  final List<String> estimatedScopes = [];
  int? unresolvedPending;
  final List<List<int>?> estimatedRowIds = [];
  final List<List<int>?> startedRowIds = [];
  Future<void>? pendingSearch;
  final List<String> itemLoads = [];
  final List<String> pulseConfirmations = [];
  void Function()? onPulseConfirm;
  void Function()? onCancel;
  MatcherSessionInfo? liveStatus;
  int statusReads = 0;
  Future<MatcherSessionInfo> Function()? readStatus;
  final List<Map<String, String?>> llmTestCalls = [];
  final List<String> exportSchemaCalls = [];
  final List<String> attachServerDbCalls = [];
  final List<ExportConfigPayload> exportConfigCalls = [];
  final List<Map<String, dynamic>> startCalls = [];
  final List<Map<String, String>> rerunCalls = [];
  final ExportSchemaData? exportSchemaOverride;
  final ExportSchemaData? attachedSchemaOverride;

  _FakeAddressMatcherService({
    this.sessions = const [],
    List<MatcherRowItem>? items,
    List<MatcherRowItem>? moderationItems,
    this.streetGroups = const [],
    this.exportSchemaOverride,
    this.attachedSchemaOverride,
  })  : items = items ?? moderationItems ?? const [],
        super(Dio());

  @override
  Future<Map<String, dynamic>> getLlmStatus() async => const {
        'server_configured': false,
        'default_base_url': 'http://127.0.0.1:11435/ollama/v1',
        'default_model': 'qwen2.5:7b',
        'default_timeout_seconds': 180,
        'default_batch_size': 5,
      };

  @override
  Future<Map<String, dynamic>> testLlmConnection({
    String? llmBaseUrl,
    String? llmApiKey,
    String? llmModel,
  }) async {
    llmTestCalls.add({
      'url': llmBaseUrl,
      'key': llmApiKey,
      'model': llmModel,
    });
    if (llmApiKey == 'sk-ollama-valid-key') {
      return const {
        'ok': true,
        'available_models': ['qwen2.5:7b', 'qwen2.5:3b'],
        'model_found': true,
        'error': null,
      };
    }
    return const {
      'ok': false,
      'available_models': <String>[],
      'model_found': false,
      'error': 'Неверный API-ключ LLM (401 Unauthorized)',
    };
  }

  @override
  Future<MatcherTemplatesSummary> getTemplatesAndServerSummary() async =>
      const MatcherTemplatesSummary(
        templatesAvailable: true,
        referenceTemplateAvailable: true,
        compareTemplateAvailable: true,
        serverDb: ServerDbSummary(
          totalLocations: 120,
          unlinkedLocations: 15,
          linkedLocations: 105,
          boilerHouses: [ServerDbBoilerHouse(id: 1, name: 'Котельная №1')],
        ),
      );

  @override
  Future<List<MatcherSessionInfo>> listSessions({int limit = 15}) async =>
      sessions;

  @override
  Future<MatcherItemsPage> getItems({
    required String sessionId,
    String status = 'all',
    String query = '',
    int offset = 0,
    int limit = 50,
    bool groupByStreet = false,
  }) async {
    itemLoads.add(status);
    Iterable<MatcherRowItem> filtered = items;
    if (status == 'PULSE_SUGGESTIONS') {
      filtered = filtered.where((e) => e.pulseSuggestion != null);
    } else if (status == 'MODERATION' || status == 'DISPUTED') {
      filtered = filtered.where((e) => e.effectiveStatus == 'DISPUTED');
    } else if (status != 'all') {
      filtered = filtered.where((e) => e.effectiveStatus == status);
    }
    if (query.trim().isNotEmpty) {
      if (pendingSearch != null) await pendingSearch;
      final q = query.trim().toLowerCase();
      filtered = filtered.where(
        (e) =>
            e.rawAddress.toLowerCase().contains(q) ||
            (e.effectiveRefRaw ?? '').toLowerCase().contains(q),
      );
    }
    final list = filtered.toList();
    return MatcherItemsPage(
      total: list.length,
      offset: offset,
      limit: limit,
      items: list.skip(offset).take(limit).toList(),
      streetGroups: groupByStreet ? streetGroups : const [],
    );
  }

  @override
  Future<InspectedFileInfo> inspectTemplate(String templateKey) async =>
      InspectedFileInfo(
        fileId: 'tpl-$templateKey',
        filename: templateKey == 'compare'
            ? 'сравнение.xlsx'
            : 'адреса для сравнения.xlsx',
        fileType: 'xlsx',
        templateKey: templateKey,
        sheets: const [
          MatcherSheetInfo(
            name: 'Лист1',
            columns: ['Адрес'],
            rowCount: 45,
            previewRows: [
              {'Адрес': 'ул. Ленина 1'},
            ],
          ),
        ],
      );

  @override
  Future<Map<String, dynamic>> bulkUpdateRows({
    required String sessionId,
    required List<int> rowIds,
    required String action,
    String? comment,
    bool saveStreetRule = true,
  }) async {
    bulkCalls.add('$action:${rowIds.join(",")}');
    return {
      'updated_count': rowIds.length,
      'updated_items': const [],
      'stats': {
        'total': items.length,
        'disputed': 1,
        'disputed_initial': 2,
        'disputed_remaining': 1,
        'manual': rowIds.length,
        'can_undo': true,
      },
    };
  }

  @override
  Future<List<MatcherReferenceItem>> searchReference({
    required String sessionId,
    required String query,
    int limit = 30,
  }) async =>
      const [
        MatcherReferenceItem(
          refIndex: 99,
          refRaw: 'ул. Дагестанская 46',
          meta: {},
        ),
      ];

  @override
  Future<Map<String, dynamic>> patchRow({
    required String sessionId,
    required int rowIndex,
    required String action,
    String? ifUnmodifiedSince,
    int? refIndex,
    String? customText,
    String? comment,
    bool applyToStreet = false,
    bool pulseConfirmation = false,
  }) async {
    patchCalls.add('$rowIndex:$action:$refIndex:$customText');
    if (pulseConfirmation) {
      pulseConfirmations.add('$rowIndex:$refIndex:$applyToStreet:$ifUnmodifiedSince');
      onPulseConfirm?.call();
    }
    final orig = items.firstWhere(
      (e) => e.rowIndex == rowIndex,
      orElse: () => items.first,
    );
    final nextStatus = switch (action) {
      'CUSTOM_TEXT' => 'CUSTOM_TEXT',
      'MARK_NOT_FOUND' => 'NOT_FOUND',
      'RESET_AUTO' => orig.computedStatus,
      _ => 'MANUAL',
    };
    return {
      'auto_resolved_count': 0,
      'item': {
        'row_index': orig.rowIndex,
        'raw_address': orig.rawAddress,
        'parsed': orig.parsed,
        'top_candidates': const [],
        'margin': orig.margin,
        'auto_blocked': false,
        'computed_status': orig.computedStatus,
        'manual_action': action,
        'manual_status': nextStatus,
        'manual_text': customText,
        'manual_comment': comment ?? '',
        'effective_status': nextStatus,
        'effective_ref_index': refIndex,
        'effective_ref_raw': customText ?? orig.effectiveRefRaw,
        'confidence': orig.confidence,
        'method': 'manual',
        'reason': '',
        'collision_count': 0,
      },
      'stats': {
        'total': items.length,
        'auto': items.where((e) => e.effectiveStatus == 'AUTO').length,
        'manual': 1,
        'custom_text': action == 'CUSTOM_TEXT' ? 1 : 0,
        'disputed': 0,
        'disputed_initial': 1,
        'disputed_remaining': 0,
        'not_found': items.where((e) => e.effectiveStatus == 'NOT_FOUND').length,
        'can_undo': true,
        'can_redo': false,
      },
    };
  }

  @override
  Future<Map<String, dynamic>> undoDecision(String sessionId) async {
    undoCalls.add(sessionId);
    return {
      'undone': true,
      'stats': {
        'total': items.length,
        'auto': items.where((e) => e.effectiveStatus == 'AUTO').length,
        'disputed': 1,
        'disputed_initial': 1,
        'disputed_remaining': 1,
        'not_found': items.where((e) => e.effectiveStatus == 'NOT_FOUND').length,
        'can_undo': false,
        'can_redo': true,
      },
    };
  }

  @override
  Future<Map<String, dynamic>> decideItem({
    required String sessionId,
    required int rowIndex,
    required String action,
    int? refIndex,
    bool applyToStreet = false,
  }) async {
    decisionCalls.add('$rowIndex:$action:$refIndex');
    return {
      'auto_resolved_count': 0,
      'stats': {
        'total': items.length,
        'disputed': 0,
        'disputed_initial': items.length,
        'disputed_remaining': 0,
        'manual': 1,
        'can_undo': true,
      },
    };
  }

  @override
  Future<InspectedFileInfo> uploadFile({
    String? filePath,
    List<int>? bytes,
    required String filename,
    void Function(int sent, int total)? onProgress,
  }) async {
    uploadCalls.add(filename);
    if (filename.contains('reestr')) {
      return InspectedFileInfo(
        fileId: 'uploaded-reestr',
        filename: filename,
        fileType: 'xls',
        sheets: const [
          MatcherSheetInfo(
            name: 'Лист1',
            columns: ['ЛС', 'Адрес', 'Помещение', 'Полный адрес'],
            rowCount: 100,
            previewRows: [
              {
                'ЛС': '1001',
                'Адрес': 'ул.АБДУЛХАМИДАЮСУПОВА,6',
                'Помещение': '3-А',
                'Полный адрес': 'ул.АБДУЛХАМИДАЮСУПОВА,6 кв 3-А',
              },
            ],
          ),
        ],
      );
    }
    return InspectedFileInfo(
      fileId: 'uploaded-1',
      filename: filename,
      fileType: 'xlsx',
      sheets: const [
        MatcherSheetInfo(
          name: 'Лист1',
          columns: ['Адрес'],
          rowCount: 10,
          previewRows: [],
        ),
      ],
    );
  }

  @override
  Future<String> startComparison({
    required MatcherSideState source,
    required MatcherSideState reference,
    required Map<String, dynamic> config,
  }) async {
    startCalls.add({
      'source': source.toApiJson(),
      'reference': reference.toApiJson(),
      'config': Map<String, dynamic>.from(config),
    });
    return 'sess-started-1';
  }

  @override
  Future<String> rerunSession({
    required String sessionId,
    required String matchMode,
  }) async {
    rerunCalls.add({'session_id': sessionId, 'match_mode': matchMode});
    return 'sess-rerun-$matchMode';
  }

  @override
  Future<void> cancelSession(String sessionId) async => onCancel?.call();

  @override
  Future<MatcherSessionInfo> getSessionStatus(String sessionId) async {
    statusReads++;
    if (readStatus != null) return readStatus!();
    if (liveStatus != null) return liveStatus!;
    final mode = sessionId.contains('houses') ? 'houses' : 'apartments';
    return MatcherSessionInfo(
      sessionId: sessionId,
      status: 'completed',
      stage: 'done',
      progressCurrent: 10,
      progressTotal: 10,
      message: 'Готово',
      sourceMeta: {'label': 'reestr.xls', 'match_mode': mode},
      referenceMeta: {'label': 'бд еорд.xlsx', 'match_mode': mode},
      config: {'match_mode': mode},
      stats: const MatcherStats(total: 10, auto: 10),
      createdAt: '2026-12-01T10:00:00Z',
    );
  }

  @override
  Future<EnrichmentEstimate> estimateEnrichment({
    required String sessionId,
    required String provider,
    String scope = 'disputed',
    int pulseThreshold = 100,
    List<int>? rowIds,
    String dadataMode = 'clean',
    String? llmBaseUrl,
    String? llmModel,
    int? llmBatchSize,
    int? maxApiCalls,
  }) async {
    estimateCalls.add('$sessionId:$provider');
    if (provider == 'pulse') pulseEstimates.add(pulseThreshold);
    estimatedScopes.add(scope);
    estimatedRowIds.add(rowIds);
    return EnrichmentEstimate(
      provider: provider,
      scope: rowIds == null ? scope : 'selected',
      selectedCount: rowIds?.length,
      rowIds: rowIds,
      pulseThreshold: provider == 'pulse' ? pulseThreshold : null,
      grayZoneTotal: scope == 'unresolved'
          ? unresolvedPending!
          : rowIds?.length ?? (scope == 'below_100' ? 120 : 80),
      cachedCount: 0,
      uncachedCount: scope == 'below_100' ? 120 : 80,
      batchSize: 5,
      estimatedRequests: scope == 'below_100' ? 24 : 16,
      estimatedCostRub: 0,
      maxApiCalls: 200,
      exceedsLimit: false,
    );
  }

  @override
  Future<void> startEnrichment({
    required String sessionId,
    required String provider,
    String scope = 'disputed',
    int pulseThreshold = 100,
    List<int>? rowIds,
    String? llmApiKey,
    String? llmBaseUrl,
    String? llmModel,
    int? llmBatchSize,
    String? dadataApiKey,
    String? dadataSecretKey,
    String? dadataMode,
    int? maxApiCalls,
  }) async {
    startedRowIds.add(rowIds);
    pulseStarts.add('$sessionId:$provider:$scope:$pulseThreshold');
  }

  @override
  Future<ExportSchemaData> getExportSchema(String sessionId) async {
    exportSchemaCalls.add(sessionId);
    if (exportSchemaOverride != null) return exportSchemaOverride!;
    return ExportSchemaData(
      sessionId: sessionId,
      sourceLabel: 'сравнение.xlsx',
      referenceSourceType: 'server_db',
      referenceSourceLabel: 'Из базы сервера',
      totalRows: items.isEmpty ? 3 : items.length,
      sourceColumns: const [
        ExportColumnMeta(
          key: 'Код',
          label: 'Код',
          samples: ['101', '102'],
        ),
        ExportColumnMeta(
          key: 'Адрес',
          label: 'Адрес',
          samples: ['ул. Ленина 5', 'ул. Гамидова 10'],
        ),
      ],
      resultColumns: const [
        ExportColumnMeta(
          key: 'matched_address',
          label: 'Сопоставленный адрес',
          excelHeader: 'Сопоставленный адрес (эталон)',
        ),
        ExportColumnMeta(
          key: 'status',
          label: 'Статус проверки',
          excelHeader: 'Статус проверки',
        ),
        ExportColumnMeta(
          key: 'confidence',
          label: 'Уверенность (%)',
          excelHeader: 'Уверенность (%)',
        ),
        ExportColumnMeta(
          key: 'reason',
          label: 'Пояснение',
          excelHeader: 'Пояснение',
        ),
        ExportColumnMeta(
          key: 'collisions',
          label: 'Несколько строк на один адрес',
          excelHeader: 'Привязок к этому эталону',
        ),
      ],
      referenceColumns: const [],
      previewRows: const [],
    );
  }

  @override
  Future<ExportSchemaData> attachServerDbToSession(String sessionId) async {
    attachServerDbCalls.add(sessionId);
    if (attachedSchemaOverride != null) return attachedSchemaOverride!;
    return getExportSchema(sessionId);
  }

  @override
  Future<File> exportXlsxWithConfig({
    required String sessionId,
    required ExportConfigPayload config,
    void Function(int received, int total)? onReceiveProgress,
  }) async {
    exportConfigCalls.add(config);
    return File('${Directory.systemTemp.path}/test_export_$sessionId.xlsx');
  }

  @override
  Future<MatcherRulesData> getRules() async => const MatcherRulesData(
        defaultAbbreviations: {'буйн': 'буйнакского', 'гаг': 'гагарина'},
        customAbbreviations: [],
        streetRules: [],
      );

  @override
  Future<ServerDbPreview> previewServerDb({
    String scope = 'all',
    int? boilerHouseId,
    String entity = 'houses',
  }) async =>
      ServerDbPreview(
        label: entity == 'accounts'
            ? 'База сервера: Лицевые счета'
            : 'База адресов сервера (все дома)',
        totalCount: 120,
        columns: const ['Адрес', 'ФИАС GUID', 'ID дома'],
        previewRows: const [
          {'Адрес': 'ул. Абдулхамида Юсупова 4', 'ФИАС GUID': '', 'ID дома': 1},
        ],
      );
}

void main() {
  testWidgets(
      'Настройки содержат кнопку «Сравнение адресов» и находят её в поиске',
      (tester) async {
    tester.view.physicalSize = const Size(430, 932);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authServiceProvider.overrideWithValue(_FakeAuthService()),
          permissionStateProvider.overrideWith(_FixedPermNotifier.new),
          outboxActiveItemsProvider.overrideWith((_) => Stream.value(const [])),
          pendingCountsProvider
              .overrideWith((ref) => Stream.value(const PendingCounts())),
          themeControllerProvider.overrideWith(_FixedTheme.new),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'Сравнение адресов');
    await tester.pumpAndSettle();

    expect(find.text('Сравнение адресов'), findsWidgets);
    expect(find.text('Люди и справочники › Справочники'), findsOneWidget);
  });

  testWidgets(
      'Настройки скрывают «Сравнение адресов» для ролей без права data.export',
      (tester) async {
    tester.view.physicalSize = const Size(430, 932);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authServiceProvider.overrideWithValue(_FakeAuthService()),
          permissionStateProvider.overrideWith(_NoExportPermNotifier.new),
          outboxActiveItemsProvider.overrideWith((_) => Stream.value(const [])),
          pendingCountsProvider
              .overrideWith((ref) => Stream.value(const PendingCounts())),
          themeControllerProvider.overrideWith(_FixedTheme.new),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'Сравнение адресов');
    await tester.pumpAndSettle();

    expect(find.text('Люди и справочники › Справочники'), findsNothing);
  });

  testWidgets('На 320 доступны все шаги и настройки сравнения', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        addressMatcherServiceProvider.overrideWithValue(_FakeAddressMatcherService()),
        secureStorageServiceProvider.overrideWithValue(_InMemorySecureStorage()),
      ],
      child: MaterialApp(theme: AppTheme.darkTheme, home: const AddressCompareScreen()),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Сравнение адресов'), findsOneWidget);
    expect(find.byTooltip('Настройки и словарь'), findsOneWidget);
    for (final title in ['Списки', 'Проверка', 'Отчёт']) {
      expect(find.text(title), findsOneWidget);
    }
  });

  for (final size in [const Size(320, 568), const Size(390, 844)]) {
    testWidgets('Проверка 999 спорных строк на $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final service = _FakeAddressMatcherService(
        sessions: [
          MatcherSessionInfo.fromJson({
            'session_id': 'disputed',
            'status': 'completed',
            'stats': {'total': 999, 'disputed_remaining': 999},
          }),
        ],
        items: [
          for (var i = 0; i < 999; i++)
            MatcherRowItem.fromJson({
              'row_index': i,
              'raw_address': 'Улица Академика Королёва, дом $i, корпус 4',
              'effective_status': 'DISPUTED',
              'confidence': 83,
              'top_candidates': [
                {'ref_index': i, 'ref_raw': 'Королёва, дом $i, корпус 4А'},
              ],
            }),
        ],
      );
      await tester.pumpWidget(ProviderScope(
        overrides: [
          addressMatcherServiceProvider.overrideWithValue(service),
          secureStorageServiceProvider.overrideWithValue(_InMemorySecureStorage()),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const AddressCompareScreen(initialSessionId: 'disputed'),
        ),
      ));
      await tester.pumpAndSettle();
      for (final label in ['Списки', '2 · 999', 'Проверка', 'Отчёт']) {
        expect(find.text(label).hitTestable(), findsOneWidget);
      }
      final view = find.text('Таблица');
      await tester.scrollUntilVisible(view, 100,
          scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      for (final label in ['Таблица', 'Карточки', 'По улицам']) {
        final selector = find.text(label);
        expect(selector.hitTestable(), findsOneWidget);
        expect(tester.getSize(selector).height, lessThan(24));
      }
      for (final labels in [
        ['Списки', 'Проверка', 'Отчёт'],
        ['Таблица', 'Карточки', 'По улицам'],
      ]) {
        for (var i = 1; i < labels.length; i++) {
          final left = tester.getTopRight(find.text(labels[i - 1])).dx;
          final right = tester.getTopLeft(find.text(labels[i])).dx;
          expect(right - left, greaterThanOrEqualTo(12));
        }
      }
      final steps = tester.widget<SegmentedButton<int>>(
        find.byType(SegmentedButton<int>),
      );
      final views = tester.widget<SegmentedButton<String>>(
        find.byType(SegmentedButton<String>),
      );
      for (final style in [steps.style!, views.style!]) {
        const selected = {WidgetState.selected};
        final bg = style.backgroundColor!.resolve(selected)!.computeLuminance();
        final fg = style.foregroundColor!.resolve(selected)!.computeLuminance();
        final ratio = (bg + 0.05) / (fg + 0.05);
        expect(ratio > 1 ? ratio : 1 / ratio, greaterThanOrEqualTo(4.5));
      }
      expect(find.text('Точность: 95%'), findsOneWidget);
      expect(find.byIcon(Icons.expand_more), findsWidgets);
      expect(find.byIcon(Icons.arrow_forward_rounded), findsWidgets);
      final counter = find.textContaining('Показано 150 из 999');
      await tester.scrollUntilVisible(counter, 200,
          scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      expect(counter.hitTestable(), findsOneWidget);
      expect(find.text('Принять').first.hitTestable(), findsOneWidget);
      expect(find.byTooltip('Редактировать').first.hitTestable(), findsOneWidget);
      expect(find.byTooltip('Вперёд'), findsOneWidget);
    });
  }

  testWidgets(
      'Шаг 1: пресеты (Файл ↔ База сервера / Два файла / Шаблоны), карточки сторон и обмен местами',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          addressMatcherServiceProvider
              .overrideWithValue(_FakeAddressMatcherService()),
          secureStorageServiceProvider
              .overrideWithValue(_InMemorySecureStorage()),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const AddressCompareScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Сравнение адресов'), findsOneWidget);
    expect(find.text('1. Выбор списков'), findsOneWidget);
    expect(find.text('2. Проверка и правка'), findsOneWidget);
    expect(find.text('3. Скачать отчёт'), findsOneWidget);
    expect(find.text('Что проверяем'), findsOneWidget);
    expect(find.text('С чем сравниваем (Эталон)'), findsOneWidget);
    expect(find.text('Файл ↔ База сервера'), findsOneWidget);
    expect(find.text('Два файла Excel/CSV'), findsOneWidget);
    expect(find.text('Открыть из Шаблонов'), findsOneWidget);
    expect(find.byKey(const ValueKey('swap_sides_btn')), findsOneWidget);
    expect(find.text('Начать сравнение'), findsOneWidget);
    expect(find.textContaining('Найдено на сервере: 120 домов'), findsOneWidget);

    // Переключаемся на «Два файла Excel/CSV»
    await tester.tap(find.text('Два файла Excel/CSV'));
    await tester.pumpAndSettle();
    expect(find.text('Выбрать .xlsx / .csv'), findsNWidgets(2));
  });

  testWidgets(
      'Человекочитаемые виджеты без технического жаргона: LlmRelationChip, StructuralDiffChips, AddressDiffText, ScoreHistogramBar',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: const [
                LlmRelationChip(relation: 'diff_corpus_or_letter'),
                SizedBox(height: 8),
                StructuralDiffChips(
                  structDiffs: {
                    'street': 'match',
                    'house': 'match',
                    'sub_code': 'mismatch',
                    'street_kind': 'warn',
                  },
                ),
                SizedBox(height: 8),
                AddressDiffText(
                  source: 'Гадждиева 15 корп 2',
                  candidate: 'ул. Гаджиева, д. 15 корп. 1',
                ),
                SizedBox(height: 8),
                ScoreHistogramBar(
                  buckets: [
                    ScoreHistogramBucket(
                        bucket: '95-100', min: 95, max: 100, count: 40),
                    ScoreHistogramBucket(
                        bucket: '85-94', min: 85, max: 94, count: 12),
                    ScoreHistogramBucket(
                        bucket: '70-84', min: 70, max: 84, count: 8),
                    ScoreHistogramBucket(
                        bucket: '55-69', min: 55, max: 69, count: 5),
                    ScoreHistogramBucket(
                        bucket: '<55', min: 0, max: 54, count: 3),
                  ],
                  autoThreshold: 95,
                  reviewThreshold: 60,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Отличается корпус или литера'), findsOneWidget);
    expect(find.text('Улица'), findsOneWidget);
    expect(find.text('Дом'), findsOneWidget);
    expect(find.text('Корп./Литера'), findsOneWidget);
    expect(find.text('Тип улицы'), findsOneWidget);
    expect(find.byType(RichText), findsWidgets);
    expect(find.text('Распределение точности совпадений'), findsOneWidget);
    expect(find.text('95-100'), findsOneWidget);
    expect(find.text('40'), findsOneWidget);
  });

  testWidgets(
      'QuickEditRowPanel: Top-5, живой поиск эталона, «Подставить из исходного», CUSTOM_TEXT, перепоиск, сброс и навигация',
      (tester) async {
    tester.view.physicalSize = const Size(520, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final actionsLog = <String>[];
    String? lastRequery;

    const item = MatcherRowItem(
      rowIndex: 4,
      rawAddress: 'Гадждиева 15 корп 2А',
      parsed: {'street': 'Гадждиева', 'house_num': '15', 'sub_code': '2а'},
      topCandidates: [
        MatcherCandidate(
          refIndex: 10,
          refRaw: 'ул. Гаджиева 15 к.2',
          score: 88,
          streetSim: 92,
          matchedVia: 'local',
          diffReasons: ['корпус/литера: 2а ≠ 2'],
          autoBlocked: true,
          collisionCount: 0,
          structDiffs: {
            'street': 'match',
            'house': 'match',
            'sub_code': 'mismatch',
            'street_kind': 'match',
          },
        ),
      ],
      margin: 6,
      autoBlocked: true,
      llmRelation: 'diff_corpus_or_letter',
      computedStatus: 'DISPUTED',
      manualAction: 'PICK_CANDIDATE',
      manualStatus: 'MANUAL',
      manualComment: 'Проверено по акту',
      effectiveStatus: 'MANUAL',
      effectiveRefIndex: 10,
      effectiveRefRaw: 'ул. Гаджиева 15 к.2',
      confidence: 88,
      method: 'manual',
      reason: 'Отличается корпус',
      collisionCount: 1,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(12),
            child: QuickEditRowPanel(
              item: item,
              onClose: () => actionsLog.add('CLOSE'),
              onPrev: () => actionsLog.add('PREV'),
              onNext: () => actionsLog.add('NEXT'),
              onSaveAction: ({
                required String action,
                int? refIndex,
                String? customText,
                String? comment,
                bool applyToStreet = false,
              }) async {
                actionsLog.add(
                    '$action|ref=$refIndex|txt=$customText|cmt=$comment|street=$applyToStreet');
              },
              onRequery: (q) async => lastRequery = q,
              onSearchReference: (q) async => const [
                MatcherReferenceItem(
                  refIndex: 77,
                  refRaw: 'ул. М. Гаджиева 15 к.2А',
                  meta: {},
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. Вводим примечание — оно сохраняется отдельно (COMMENT_ONLY) и передаётся при «Выбрать»
    final commentField =
        find.widgetWithText(TextField, 'Примечание (попадёт в Excel)');
    await tester.ensureVisible(commentField);
    await tester.pumpAndSettle();
    await tester.enterText(commentField, 'Сверено по БТИ');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('save_comment_btn')));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Выбрать'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Выбрать'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('И для всей улицы'));
    await tester.pumpAndSettle();

    // 2. Живой поиск по эталону в Блоке 2 и выбор в 1 клик
    final searchField =
        find.widgetWithText(TextField, 'Поиск по улице или дому...');
    await tester.ensureVisible(searchField);
    await tester.enterText(searchField, 'Гаджиева 15');
    await tester.pump(const Duration(milliseconds: 280));
    await tester.pumpAndSettle();
    expect(find.text('ул. М. Гаджиева 15 к.2А'), findsOneWidget);
    await tester.tap(find.text('ул. М. Гаджиева 15 к.2А'));
    await tester.pumpAndSettle();

    // 3. Кнопка быстрого заполнения «Подставить из исходного» + сохранение CUSTOM_TEXT
    final fillRawBtn = find.text('Подставить из исходного');
    await tester.ensureVisible(fillRawBtn);
    await tester.tap(fillRawBtn);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сохранить свой вариант'));
    await tester.pumpAndSettle();

    // 4. Раскрытие «Исправить опечатку и поискать заново» (requery)
    final requeryToggle = find.text('Исправить опечатку и поискать заново');
    await tester.ensureVisible(requeryToggle);
    await tester.tap(requeryToggle);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Искать'));
    await tester.pumpAndSettle();

    // 5. «Не найдено», «Пропустить», «Вернуть авто-вариант» и навигация ← Пред. / След. →
    final notFoundBtn = find.text('Не найдено');
    await tester.ensureVisible(notFoundBtn);
    await tester.tap(notFoundBtn);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Пропустить'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('След. →'));
    await tester.pumpAndSettle();

    final resetBtn = find.text('Вернуть авто-вариант');
    await tester.ensureVisible(resetBtn);
    await tester.tap(resetBtn);
    await tester.pumpAndSettle();

    expect(lastRequery, 'Гадждиева 15 корп 2А');
    expect(
      actionsLog,
      containsAllInOrder([
        'COMMENT_ONLY|ref=null|txt=null|cmt=Сверено по БТИ|street=false',
        'PICK_CANDIDATE|ref=10|txt=null|cmt=Сверено по БТИ|street=false',
        'PICK_CANDIDATE|ref=10|txt=null|cmt=Сверено по БТИ|street=true',
        'PICK_REFERENCE|ref=77|txt=null|cmt=Сверено по БТИ|street=false',
        'CUSTOM_TEXT|ref=null|txt=Гадждиева 15 корп 2А|cmt=Сверено по БТИ|street=false',
        'MARK_NOT_FOUND|ref=null|txt=null|cmt=Сверено по БТИ|street=false',
        'SKIPPED|ref=null|txt=null|cmt=Сверено по БТИ|street=false',
        'NEXT',
        'RESET_AUTO|ref=null|txt=null|cmt=null|street=false',
      ]),
    );
  });

  testWidgets(
      'Переходы 3 шагов, ручная правка ЛЮБОЙ строки (Авто / Спорная / Не найдено), SnackBar «Отменить» и Шаг 3 Экспорт',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const autoRow = MatcherRowItem(
      rowIndex: 0,
      rawAddress: 'ул. Ленина 10',
      parsed: {'street': 'Ленина', 'house_num': '10'},
      topCandidates: [
        MatcherCandidate(
          refIndex: 1,
          refRaw: 'ул. Ленина, д. 10',
          score: 99,
          streetSim: 100,
          matchedVia: 'local',
          diffReasons: [],
          autoBlocked: false,
          collisionCount: 0,
        ),
      ],
      margin: 25,
      autoBlocked: false,
      computedStatus: 'AUTO',
      effectiveStatus: 'AUTO',
      effectiveRefIndex: 1,
      effectiveRefRaw: 'ул. Ленина, д. 10',
      confidence: 99,
      method: 'auto',
      reason: '',
      collisionCount: 0,
    );
    const disputedRow = MatcherRowItem(
      rowIndex: 1,
      rawAddress: 'ул. Гаджиева 15 к.2',
      parsed: {'street': 'Гаджиева', 'house_num': '15', 'sub_code': '2'},
      topCandidates: [
        MatcherCandidate(
          refIndex: 2,
          refRaw: 'ул. Гаджиева, д. 15 к.1',
          score: 86,
          streetSim: 100,
          matchedVia: 'local',
          diffReasons: ['корпус/литера: 2 ≠ 1'],
          autoBlocked: true,
          collisionCount: 0,
        ),
      ],
      margin: 4,
      autoBlocked: true,
      computedStatus: 'DISPUTED',
      effectiveStatus: 'DISPUTED',
      effectiveRefIndex: 2,
      effectiveRefRaw: 'ул. Гаджиева, д. 15 к.1',
      confidence: 86,
      method: 'review',
      reason: 'margin < 8',
      collisionCount: 0,
    );
    const notFoundRow = MatcherRowItem(
      rowIndex: 2,
      rawAddress: 'ул. Несуществующая 99',
      parsed: {'street': 'Несуществующая', 'house_num': '99'},
      topCandidates: [],
      margin: 0,
      autoBlocked: false,
      computedStatus: 'NOT_FOUND',
      effectiveStatus: 'NOT_FOUND',
      confidence: 0,
      method: 'not_found',
      reason: '',
      collisionCount: 0,
    );

    const sess = MatcherSessionInfo(
      sessionId: 'sess-3step-test',
      status: 'completed',
      stage: 'done',
      progressCurrent: 3,
      progressTotal: 3,
      message: 'Готово',
      sourceMeta: {'label': 'list_a.xlsx'},
      referenceMeta: {'label': 'etalon.xlsx'},
      config: {'auto_threshold': 95, 'review_threshold': 60, 'min_margin': 8},
      stats: MatcherStats(
        total: 3,
        auto: 1,
        disputed: 1,
        disputedInitial: 1,
        disputedRemaining: 1,
        notFound: 1,
      ),
      createdAt: '2026-11-24T12:00:00Z',
    );

    final fakeSvc = _FakeAddressMatcherService(
      sessions: const [sess],
      items: const [autoRow, disputedRow, notFoundRow],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          addressMatcherServiceProvider.overrideWithValue(fakeSvc),
          secureStorageServiceProvider
              .overrideWithValue(_InMemorySecureStorage()),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const AddressCompareScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Шаг 1 → Шаг 2: открываем недавнюю проверку
    final sessionTile = find.text('list_a.xlsx → etalon.xlsx');
    await tester.ensureVisible(sessionTile);
    await tester.pump();
    await tester.tap(sessionTile);
    await tester.pumpAndSettle();

    // По умолчанию открыт фильтр «Нужно проверить (1)» со спорной строкой
    expect(find.text('ул. Гаджиева 15 к.2'), findsOneWidget);
    // Быстрая кнопка «Принять» в 1 клик видна прямо на спорной строке таблицы
    expect(find.text('Принять'), findsOneWidget);
    // Чип «Несколько строк на один адрес» скрыт, когда коллизий 0
    expect(find.textContaining('Несколько строк на один адрес'), findsNothing);
    // Поиск по таблице присутствует
    expect(find.widgetWithText(TextField, 'Поиск по адресу...'), findsOneWidget);
    // Технический жаргон «margin < 8» заменён человеческим пояснением
    expect(find.textContaining('margin'), findsNothing);
    expect(find.textContaining('Есть два очень похожих варианта'), findsOneWidget);

    // Чекбокс строки активирует панель массовых действий (Bulk Actions)
    final rowCheckboxes = find.byType(Checkbox);
    expect(rowCheckboxes, findsWidgets);
    await tester.tap(rowCheckboxes.last);
    await tester.pumpAndSettle();
    expect(find.text('Выбрано: 1'), findsOneWidget);
    expect(find.text('Принять лучший вариант'), findsOneWidget);
    await tester.tap(find.text('Снять выделение'));
    await tester.pumpAndSettle();
    expect(find.text('Выбрано: 1'), findsNothing);

    // Переключаемся на «Все (3)» — видны все три статуса (Авто, Спорная, Не найдено)
    await tester.tap(find.text('Все (3)'));
    await tester.pumpAndSettle();
    expect(find.text('ул. Ленина 10'), findsOneWidget);
    expect(find.text('ул. Гаджиева 15 к.2'), findsOneWidget);
    expect(find.text('ул. Несуществующая 99'), findsOneWidget);

    // Открываем панель редактирования для АВТО-строки
    await tester.tap(find.text('ул. Ленина 10'));
    await tester.pumpAndSettle();
    expect(find.text('Строка #1'), findsOneWidget);
    expect(find.text('Изменить адрес вручную'), findsOneWidget);

    // Открываем панель редактирования для «Не найдено» → жмём «Подставить из исходного» и сохраняем!
    await tester.tap(find.text('ул. Несуществующая 99'));
    await tester.pumpAndSettle();
    expect(find.text('Строка #3'), findsOneWidget);
    final fillRaw = find.text('Подставить из исходного');
    await tester.ensureVisible(fillRaw);
    await tester.tap(fillRaw);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сохранить свой вариант'));
    await tester.pumpAndSettle();

    expect(
      fakeSvc.patchCalls,
      contains('2:CUSTOM_TEXT:null:ул. Несуществующая 99'),
    );
    // Должен появиться SnackBar с кнопкой «Отменить»
    final snackUndo = find.descendant(
      of: find.byType(SnackBar),
      matching: find.text('Отменить'),
    );
    expect(snackUndo, findsOneWidget);
    await tester.tap(snackUndo);
    await tester.pumpAndSettle();
    expect(fakeSvc.undoCalls, ['sess-3step-test']);

    // Переходим на Шаг 3: Скачать отчёт
    await tester.tap(find.text('3. Скачать отчёт'));
    await tester.pumpAndSettle();
    expect(find.text('Итоги сверки'), findsOneWidget);
    expect(find.text('Что включить в файл'), findsOneWidget);
    expect(find.text('В файле будет строк: 3 из 3'), findsOneWidget);
    expect(find.byKey(const ValueKey('download_excel_btn')), findsOneWidget);

    // Снимаем галочку «Не найдено (1)» — счётчик строк в файле обновляется вживую!
    final notFoundFilter = find.text('Не найдено (1)');
    await tester.ensureVisible(notFoundFilter);
    await tester.pumpAndSettle();
    await tester.tap(notFoundFilter);
    await tester.pumpAndSettle();
    expect(find.text('В файле будет строк: 2 из 3'), findsOneWidget);

    // Возвращаемся на Шаг 1
    await tester.tap(find.text('1. Выбор списков'));
    await tester.pumpAndSettle();
    expect(find.text('Что проверяем'), findsOneWidget);
  });

  testWidgets(
      'Горячие клавиши (1/2/3/0/Space/→) НЕ срабатывают при вводе текста в TextField и работают вне TextField',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const disputedItem = MatcherRowItem(
      rowIndex: 0,
      rawAddress: 'МАХАЧКАЛА ул.ДАГЕСТАНСКАЯ 46 корп.1',
      parsed: {'house_num': '46', 'sub_code': '1'},
      topCandidates: [
        MatcherCandidate(
          refIndex: 11,
          refRaw: 'ул. Дагестанская 46 а',
          score: 88,
          streetSim: 100,
          matchedVia: 'local',
          diffReasons: ['Расхождение корпуса/литеры: 1 vs А'],
          autoBlocked: true,
          collisionCount: 0,
        ),
        MatcherCandidate(
          refIndex: 12,
          refRaw: 'ул. Дагестанская 46 б',
          score: 80,
          streetSim: 100,
          matchedVia: 'local',
          diffReasons: [],
          autoBlocked: true,
          collisionCount: 0,
        ),
      ],
      margin: 8,
      autoBlocked: true,
      computedStatus: 'DISPUTED',
      effectiveStatus: 'DISPUTED',
      effectiveRefIndex: 11,
      effectiveRefRaw: 'ул. Дагестанская 46 а',
      confidence: 88,
      method: 'Требует проверки',
      reason: 'Расхождение корпуса/литеры',
      collisionCount: 0,
    );

    const sess = MatcherSessionInfo(
      sessionId: 'sess-hotkey-test',
      status: 'completed',
      stage: 'done',
      progressCurrent: 1,
      progressTotal: 1,
      message: 'Готово',
      sourceMeta: {'label': 'src.xlsx'},
      referenceMeta: {'label': 'ref.xlsx'},
      config: {'auto_threshold': 95, 'review_threshold': 60, 'min_margin': 8},
      stats: MatcherStats(
        total: 1,
        disputed: 1,
        disputedInitial: 1,
        disputedRemaining: 1,
      ),
      createdAt: '2026-11-24T12:00:00Z',
    );

    final fakeSvc = _FakeAddressMatcherService(
      sessions: const [sess],
      items: const [disputedItem],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          addressMatcherServiceProvider.overrideWithValue(fakeSvc),
          secureStorageServiceProvider
              .overrideWithValue(_InMemorySecureStorage()),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const AddressCompareScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Открываем недавнюю сессию и переключаем вид на «Карточки»
    final sessionTile = find.text('src.xlsx → ref.xlsx');
    await tester.ensureVisible(sessionTile);
    await tester.pump();
    await tester.tap(sessionTile);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Карточки'));
    await tester.pumpAndSettle();

    // Ставим фокус в TextField живого поиска по эталону
    final refSearchField = find.widgetWithText(
      TextField,
      'Введите улицу или номер дома...',
    );
    await tester.ensureVisible(refSearchField);
    await tester.pumpAndSettle();
    expect(refSearchField, findsOneWidget);
    await tester.tap(refSearchField);
    await tester.pumpAndSettle();

    // Имитируем ввод цифр 1, 2, 3, 0, Space, S, ArrowRight в текстовое поле!
    for (final key in const [
      LogicalKeyboardKey.digit1,
      LogicalKeyboardKey.digit2,
      LogicalKeyboardKey.digit3,
      LogicalKeyboardKey.digit0,
      LogicalKeyboardKey.space,
      LogicalKeyboardKey.keyS,
      LogicalKeyboardKey.arrowRight,
    ]) {
      await tester.sendKeyEvent(key);
    }
    await tester.enterText(refSearchField, 'дом 1230');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    // Ни один хоткей НЕ должен был сработать, пока фокус внутри TextField!
    expect(fakeSvc.decisionCalls, isEmpty);

    // Снимаем фокус с TextField (кликаем по заголовку вне TextField)
    final header = find.text('Лучшие кандидаты из эталона');
    await tester.ensureVisible(header);
    await tester.pumpAndSettle();
    await tester.tap(header);
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
    await tester.pumpAndSettle();

    // Вне TextField нажатие «1» корректно выбирает 1-го кандидата!
    expect(fakeSvc.decisionCalls, ['0:select:11']);
  });

  testWidgets(
      'Настройки и словарь: ключи DaData сохраняются в SecureStorage с очисткой префиксов, кнопка потухает после сохранения',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final memStorage = _InMemorySecureStorage();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          addressMatcherServiceProvider
              .overrideWithValue(_FakeAddressMatcherService()),
          secureStorageServiceProvider.overrideWithValue(memStorage),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const AddressCompareScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Открываем шторку «Настройки и словарь»
    await tester.tap(find.byKey(const ValueKey('open_settings_sheet_btn')));
    await tester.pumpAndSettle();

    final saveBtnWidget = find.byKey(const ValueKey('save_dadata_btn'));
    expect(
      tester.widget<ButtonStyleButton>(saveBtnWidget).onPressed,
      isNull,
    );

    // Вводим ключи с префиксами cURL — кнопка «Сохранить DaData» загорается!
    final tokenField = find.widgetWithText(
      TextField,
      'DaData API Token (API-ключ)',
    );
    final secretField = find.widgetWithText(
      TextField,
      'DaData Secret Key (Секретный ключ)',
    );
    await tester.enterText(
      tokenField,
      'Authorization: Token demo-api-key-123',
    );
    await tester.enterText(
      secretField,
      'X-Secret: demo-secret-key-456',
    );
    await tester.pumpAndSettle();

    expect(
      tester.widget<ButtonStyleButton>(saveBtnWidget).onPressed,
      isNotNull,
    );

    await tester.tap(saveBtnWidget);
    await tester.pumpAndSettle();

    expect(memStorage.saved.dadataApiKey, 'demo-api-key-123');
    expect(memStorage.saved.dadataSecretKey, 'demo-secret-key-456');
    expect(find.text('Ключи DaData сохранены'), findsOneWidget);
    // После сохранения кнопка потухла и не кликабельна
    expect(
      tester.widget<ButtonStyleButton>(saveBtnWidget).onPressed,
      isNull,
    );

    // Закрываем шторку и заново открываем экран — ключи должны подгрузиться
    await tester.tap(find.byTooltip('Закрыть'));
    await tester.pumpAndSettle();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          addressMatcherServiceProvider
              .overrideWithValue(_FakeAddressMatcherService()),
          secureStorageServiceProvider.overrideWithValue(memStorage),
        ],
        child: MaterialApp(
          key: const ValueKey('dadata_reloaded_app'),
          theme: AppTheme.darkTheme,
          home: const AddressCompareScreen(key: ValueKey('reloaded')),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('DaData подключена'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('open_settings_sheet_btn')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(tokenField).controller?.text,
      'demo-api-key-123',
    );
    expect(
      tester.widget<TextField>(secretField).controller?.text,
      'demo-secret-key-456',
    );
  });

  testWidgets(
      'Настройки и словарь: LLM ключ сохраняется в SecureStorage, тестируется, меняет модель и удаляется',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final memStorage = _InMemorySecureStorage();
    final fakeSvc = _FakeAddressMatcherService();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          addressMatcherServiceProvider.overrideWithValue(fakeSvc),
          secureStorageServiceProvider.overrideWithValue(memStorage),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const AddressCompareScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('open_settings_sheet_btn')));
    await tester.pumpAndSettle();

    final urlField = find.widgetWithText(TextField, 'URL сервера LLM');
    final keyField = find.widgetWithText(TextField, 'API-ключ LLM');
    final modelField = find.widgetWithText(TextField, 'Модель LLM');
    await tester.ensureVisible(urlField);
    await tester.pumpAndSettle();

    expect(
      tester.widget<TextField>(urlField).controller?.text,
      'http://127.0.0.1:11435/ollama/v1',
    );
    expect(
      tester.widget<TextField>(modelField).controller?.text,
      'qwen2.5:7b',
    );

    // До ввода данных кнопка сохранения неактивна
    final saveKeyBtnWidget = find.byKey(const ValueKey('save_llm_btn'));
    await tester.ensureVisible(saveKeyBtnWidget);
    await tester.pumpAndSettle();
    expect(
      tester.widget<ButtonStyleButton>(saveKeyBtnWidget).onPressed,
      isNull,
    );

    // Вводим ключ с ENV-префиксом — кнопка загорается
    await tester.enterText(
      keyField,
      'ADDRESS_MATCHER_LLM_API_KEY=sk-ollama-valid-key',
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<ButtonStyleButton>(saveKeyBtnWidget).onPressed,
      isNotNull,
    );

    await tester.tap(saveKeyBtnWidget);
    await tester.pumpAndSettle();

    expect(memStorage.saved.llmApiKey, 'sk-ollama-valid-key');
    expect(
      find.text('Ключ сохранён в защищённом хранилище устройства'),
      findsOneWidget,
    );
    // После сохранения кнопка потухла
    expect(
      tester.widget<ButtonStyleButton>(saveKeyBtnWidget).onPressed,
      isNull,
    );

    // Проверяем подключение и выбираем модель из списка доступных
    final testBtn = find.byKey(const ValueKey('test_llm_btn'));
    await tester.ensureVisible(testBtn);
    await tester.pumpAndSettle();
    await tester.tap(testBtn);
    await tester.pumpAndSettle();

    expect(fakeSvc.llmTestCalls.length, 1);
    expect(fakeSvc.llmTestCalls.first['key'], 'sk-ollama-valid-key');
    expect(find.textContaining('Подключение успешно'), findsOneWidget);
    expect(find.text('qwen2.5:3b'), findsOneWidget);

    await tester.ensureVisible(find.text('qwen2.5:3b'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('qwen2.5:3b'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(modelField).controller?.text,
      'qwen2.5:3b',
    );
    // После выбора новой модели кнопка «Сохранить ключ» снова загорелась!
    expect(
      tester.widget<ButtonStyleButton>(saveKeyBtnWidget).onPressed,
      isNotNull,
    );

    // Закрываем шторку и переоткрываем экран — ключ должен подгрузиться из SecureStorage
    await tester.tap(find.byTooltip('Закрыть'));
    await tester.pumpAndSettle();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          addressMatcherServiceProvider.overrideWithValue(fakeSvc),
          secureStorageServiceProvider.overrideWithValue(memStorage),
        ],
        child: MaterialApp(
          key: const ValueKey('llm_reloaded_app'),
          theme: AppTheme.darkTheme,
          home: const AddressCompareScreen(key: ValueKey('llm_reloaded')),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Нейросеть подключена'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('open_settings_sheet_btn')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(keyField);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(keyField).controller?.text,
      'sk-ollama-valid-key',
    );

    // Удаление ключа полностью стирает его с устройства
    final delBtn = find.byKey(const ValueKey('delete_llm_btn'));
    await tester.ensureVisible(delBtn);
    await tester.pumpAndSettle();
    await tester.tap(delBtn);
    await tester.pumpAndSettle();

    expect(memStorage.saved.llmApiKey, isEmpty);
    expect(tester.widget<TextField>(keyField).controller?.text, isEmpty);
  });

  testWidgets(
      'Живой чек-лист: Шаблоны + обмен местами + По улицам (снятие галочки с 1 дома и подтверждение группы) + сворачивание хоткеев в Карточках',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const row1 = MatcherRowItem(
      rowIndex: 10,
      rawAddress: 'ул. Буйнакского 5',
      parsed: {'street': 'Буйнакского', 'house_num': '5'},
      topCandidates: [
        MatcherCandidate(
          refIndex: 101,
          refRaw: 'ул. Уллубия Буйнакского, д. 5',
          score: 89,
          streetSim: 90,
          matchedVia: 'local',
          diffReasons: [],
          autoBlocked: false,
          collisionCount: 0,
        ),
      ],
      margin: 12,
      autoBlocked: false,
      computedStatus: 'DISPUTED',
      effectiveStatus: 'DISPUTED',
      effectiveRefIndex: 101,
      effectiveRefRaw: 'ул. Уллубия Буйнакского, д. 5',
      confidence: 89,
      method: 'review',
      reason: '',
      collisionCount: 0,
    );
    const row2 = MatcherRowItem(
      rowIndex: 11,
      rawAddress: 'ул. Буйнакского 7 к.1',
      parsed: {'street': 'Буйнакского', 'house_num': '7', 'sub_code': '1'},
      topCandidates: [
        MatcherCandidate(
          refIndex: 102,
          refRaw: 'ул. Уллубия Буйнакского, д. 7',
          score: 84,
          streetSim: 90,
          matchedVia: 'local',
          diffReasons: ['корпус/литера: 1 ≠ нет'],
          autoBlocked: true,
          collisionCount: 0,
        ),
      ],
      margin: 8,
      autoBlocked: true,
      computedStatus: 'DISPUTED',
      effectiveStatus: 'DISPUTED',
      effectiveRefIndex: 102,
      effectiveRefRaw: 'ул. Уллубия Буйнакского, д. 7',
      confidence: 84,
      method: 'review',
      reason: '',
      collisionCount: 0,
    );

    const group = MatcherStreetGroup(
      groupKey: 'буйнакского||уллубия буйнакского',
      srcStreet: 'ул. Буйнакского',
      refStreet: 'ул. Уллубия Буйнакского',
      count: 2,
      hasConflicts: true,
      recommendedRowIds: [10, 11],
      items: [row1, row2],
    );

    const sess = MatcherSessionInfo(
      sessionId: 'sess-checklist',
      status: 'completed',
      stage: 'done',
      progressCurrent: 2,
      progressTotal: 2,
      message: 'Готово',
      sourceMeta: {'label': 'сравнение.xlsx'},
      referenceMeta: {'label': 'адреса для сравнения.xlsx'},
      config: {'auto_threshold': 95, 'review_threshold': 60, 'min_margin': 8},
      stats: MatcherStats(
        total: 2,
        disputed: 2,
        disputedInitial: 2,
        disputedRemaining: 2,
      ),
      createdAt: '2026-11-24T12:00:00Z',
    );

    final fakeSvc = _FakeAddressMatcherService(
      sessions: const [sess],
      items: const [row1, row2],
      streetGroups: const [group],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          addressMatcherServiceProvider.overrideWithValue(fakeSvc),
          secureStorageServiceProvider
              .overrideWithValue(_InMemorySecureStorage()),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const AddressCompareScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. Открываем пару шаблонов и меняем списки местами кнопкой обмена
    await tester.tap(find.text('Открыть из Шаблонов'));
    await tester.pumpAndSettle();
    expect(find.text('сравнение.xlsx'), findsOneWidget);
    expect(find.text('адреса для сравнения.xlsx'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('swap_sides_btn')));
    await tester.pumpAndSettle();
    expect(find.text('Списки поменяны местами'), findsOneWidget);

    // 2. Открываем сессию → режим «По улицам» → снимаем галочку со 2-го дома и подтверждаем группу
    final sessTile = find.text('сравнение.xlsx → адреса для сравнения.xlsx');
    await tester.ensureVisible(sessTile);
    await tester.pumpAndSettle();
    await tester.tap(sessTile);
    await tester.pumpAndSettle();

    await tester.tap(find.text('По улицам'));
    await tester.pumpAndSettle();

    expect(find.text('Отмечено: 2 из 2'), findsOneWidget);
    final groupCheckboxes = find.byType(Checkbox);
    expect(groupCheckboxes, findsNWidgets(2));
    // Снимаем галочку со второго дома (rowIndex = 11)
    await tester.tap(groupCheckboxes.at(1));
    await tester.pumpAndSettle();
    expect(find.text('Отмечено: 1 из 2'), findsOneWidget);

    await tester.tap(find.text('Подтвердить выбранные (1)'));
    await tester.pumpAndSettle();
    expect(fakeSvc.bulkCalls, ['CONFIRM_STREET_GROUP:10']);

    // 3. Переключаемся в «Карточки» → сворачиваем/разворачиваем подсказку хоткеев и проверяем 0 / Space
    ScaffoldMessenger.of(tester.element(find.byType(Scaffold)))
        .clearSnackBars();
    await tester.tap(find.text('Карточки'));
    await tester.pumpAndSettle();

    final hintExpanded = find.textContaining('Клавиши: 1–3 выбрать');
    await tester.ensureVisible(hintExpanded);
    await tester.pumpAndSettle();
    await tester.tap(hintExpanded);
    await tester.pumpAndSettle();
    expect(find.text('Показать горячие клавиши'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(
      fakeSvc.decisionCalls,
      containsAllInOrder(['10:not_found:null', '10:skip:null']),
    );
  });

  Future<void> openPulseSession(
    WidgetTester tester,
    _FakeAddressMatcherService service, {
    Size size = const Size(1280, 1260),
    RealtimeEventBus? bus,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        addressMatcherServiceProvider.overrideWithValue(service),
        secureStorageServiceProvider.overrideWithValue(_InMemorySecureStorage()),
        if (bus != null) ...[
          realtimeEventBusProvider.overrideWithValue(bus),
          realtimeServiceProvider.overrideWithValue(_ConnectedSocket()),
        ],
      ],
      child: MaterialApp(
        theme: AppTheme.darkTheme,
        home: AddressCompareScreen(
          initialSessionId: 'pulse-check',
          fileSaveOverride: (file, name) async => '/tmp/$name',
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  }

  group('Статус сравнения адресов', () {
    final queued = MatcherSessionInfo.fromJson({
      'session_id': 'pulse-check',
      'status': 'running',
      'stage': 'queued',
      'message': 'Ожидаем освобождения сервера',
      'progress_total': 100,
    });
    final scoring = MatcherSessionInfo.fromJson({
      'session_id': 'pulse-check',
      'status': 'running',
      'stage': 'scoring',
      'progress_current': 402,
      'progress_total': 854,
    });
    final done = MatcherSessionInfo.fromJson({
      'session_id': 'pulse-check',
      'status': 'completed',
      'stage': 'done',
    });
    late RealtimeEventBus bus;
    late _FakeAddressMatcherService service;

    setUp(() {
      bus = RealtimeEventBus();
      service = _FakeAddressMatcherService(sessions: [queued])
        ..liveStatus = queued;
    });
    tearDown(() => bus.dispose());

    test('история и статус запрашиваются без подмены данными из кэша', () async {
      final dio = Dio();
      final requests = <RequestOptions>[];
      dio.interceptors.add(InterceptorsWrapper(
        onRequest: (options, handler) {
          requests.add(options);
          handler.resolve(Response(
            requestOptions: options,
            data: <String, dynamic>{'sessions': []},
          ));
        },
      ));
      final api = AddressMatcherService(dio);
      await api.listSessions();
      await api.getSessionStatus('session');
      expect(requests, hasLength(2));
      for (final request in requests) {
        expect(request.extra[offlineNoStoreExtraKey], isTrue);
      }
      expect(requests.last.extra[retrySkipExtraKey], isTrue);
    });

    testWidgets('при потере финального WS-события открывает готовую сверку',
        (tester) async {
      await openPulseSession(
        tester,
        service,
        bus: bus,
        size: const Size(390, 844),
      );
      expect(find.text('В очереди'), findsOneWidget);
      expect(find.text(queued.message), findsOneWidget);
      expect(find.textContaining('0 из 100'), findsNothing);
      service.liveStatus = scoring;
      await tester.pump(const Duration(seconds: 6));
      await tester.pump();
      expect(find.text('Обработано 402 из 854'), findsOneWidget);
      service.liveStatus = done;
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(service.itemLoads, isNotEmpty);
      expect(find.byKey(const ValueKey('step2_match_mode_bar')), findsOneWidget);
      expect(find.text('Обработано 402 из 854'), findsNothing);
      await tester.pump(const Duration(seconds: 15));
      expect(service.statusReads, 3);
      expect(service.startCalls, isEmpty);
    });

    testWidgets('события во время запроса вызывают одно повторное чтение',
        (tester) async {
      final wait = Completer<MatcherSessionInfo>();
      service.readStatus = () => wait.future;
      await openPulseSession(tester, service, bus: bus);
      for (int i = 0; i < 3; i++) {
        bus.publish(RealtimeDomainEvent.fromActionMap({
          'entity_type': 'address_matcher_session',
          'action_type': 'update',
          'entity_id': 'pulse-check',
        }));
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(service.statusReads, 1);
      service.readStatus = null;
      service.liveStatus = done;
      wait.complete(scoring);
      await tester.pump();
      await tester.pump(Duration.zero);
      await tester.pumpAndSettle();
      expect(service.statusReads, 2);
      expect(service.itemLoads, isNotEmpty);
    });

    testWidgets('пауза останавливает опрос, возврат обновляет сразу',
        (tester) async {
      await openPulseSession(tester, service, bus: bus);
      final lifecycle = tester.binding.handleAppLifecycleStateChanged;
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.hidden);
      lifecycle(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 20));
      expect(service.statusReads, 1);
      service.liveStatus = done;
      lifecycle(AppLifecycleState.hidden);
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(service.statusReads, 2);
      expect(service.itemLoads, isNotEmpty);
    });

    testWidgets('ошибка 500 повторяет только GET, failed прекращает опрос',
        (tester) async {
      final options = RequestOptions(path: '/status');
      service.readStatus = () async => throw DioException.badResponse(
        statusCode: 500,
        requestOptions: options,
        response: Response(requestOptions: options, statusCode: 500),
      );
      await openPulseSession(tester, service, bus: bus);
      expect(find.text('Обновить статус'), findsOneWidget);
      service.readStatus = null;
      service.liveStatus = MatcherSessionInfo.fromJson({
        'session_id': 'pulse-check',
        'status': 'failed',
        'stage': 'interrupted',
        'message': 'Сервер перезапущен',
      });
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(find.text('Сервер перезапущен'), findsOneWidget);
      await tester.tap(find.text('Вернуться к спискам'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Ошибка сравнения'), findsOneWidget);
      expect(find.textContaining('Все адреса разобраны'), findsNothing);
      await tester.pump(const Duration(seconds: 20));
      expect(service.statusReads, 2);
      expect(service.itemLoads, isEmpty);
      expect(service.startCalls, isEmpty);
    });
  });

  for (final conflict in [false, true]) {
    testWidgets('Pulse AI подтверждает только выбранную строку и обновляет '
        'подсказки на тот же ЛС, конфликт = $conflict', (tester) async {
      const source = 'ул. Калинина, 15, кв. 8';
      const candidate = 'пр-кт Имама Шамиля, 15, кв. 8';
      const pulse = {
        'provider': 'pulse',
        'checked': true,
        'browser_checked': true,
        'house_verdict': 'ДА',
        'status_ru': 'Подтверждён',
        'ai_comment': 'Старое название улицы заменили на новое.',
        'comment_source': 'google',
        'unit_comment': 'Квартира 8 совпала точно.',
        'best_candidate_id': 0,
        'best_candidate_raw': candidate,
      };
      final session = MatcherSessionInfo.fromJson({
        'session_id': 'pulse-check',
        'source_meta': {'entity_type': 'accounts'},
        'config': {'match_mode': 'apartments'},
        'status': 'completed',
        'stats': {'total': 2, 'not_found': 2},
        'enrichment_status': 'completed',
        'enrichment_provider': 'pulse',
        'enriched_done': 2,
      });
      MatcherRowItem row(int index, {bool available = true}) =>
          MatcherRowItem.fromJson({
            'row_index': index,
            'raw_address': source,
            'updated_at': '2026-12-01T10:00:00Z',
            'effective_status': 'NOT_FOUND',
            'auto_blocked': true,
            'top_candidates': [
              {'ref_index': 8, 'ref_raw': 'Другая улица, 15'},
            ],
            'pulse_result': {
              ...pulse,
              if (!available) ...{
                'best_candidate_id': null,
                'unit_comment': 'Лицевой счёт уже занят.',
              },
            },
          });
      final service = _FakeAddressMatcherService(
        sessions: [session],
        items: [row(3), row(4)],
      );
      service.onPulseConfirm = () {
        service.items[0] = conflict
            ? row(3, available: false)
            : MatcherRowItem.fromJson({
                'row_index': 3,
                'raw_address': source,
                'effective_status': 'MANUAL',
                'effective_ref_index': 0,
                'effective_ref_raw': candidate,
                'manual_status': 'MANUAL',
                'manual_comment': 'Сверено по выписке.',
                'pulse_result': {
                  ...pulse,
                  'best_candidate_id': null,
                  'best_candidate_raw': null,
                  'suggested_address': candidate,
                },
              });
        service.items[1] = row(4, available: false);
        if (conflict) {
          final options = RequestOptions(path: '/rows/3');
          throw DioException.badResponse(
            statusCode: 409,
            requestOptions: options,
            response: Response(
              requestOptions: options,
              statusCode: 409,
              data: {'detail': 'Счёт уже занят'},
            ),
          );
        }
      };
      await openPulseSession(tester, service);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('pulse_suggestions')));
      await tester.pumpAndSettle();
      expect(find.text('Подсказки Pulse AI (2)'), findsOneWidget);
      expect(find.byType(Checkbox), findsNothing);
      expect(find.text('Принять лучший вариант'), findsNothing);
      expect(find.text(candidate), findsNWidgets(2));
      expect(find.text('Принять подсказку'), findsNWidgets(2));
      final accept = find.byKey(const ValueKey('pulse_accept_3'));
      await tester.ensureVisible(accept);
      await tester.pumpAndSettle();
      await tester.tap(accept);
      await tester.pumpAndSettle();
      for (final address in [
        source,
        candidate,
        'Дом (Google) · ${pulse['ai_comment']}',
        'Помещение · ${pulse['unit_comment']}',
      ]) {
        expect(find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(address),
        ), findsOneWidget);
      }
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(service.patchCalls, isEmpty);
      service.itemLoads.clear();
      await tester.tap(accept);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('pulse_confirm')));
      await tester.pumpAndSettle();
      expect(service.patchCalls, ['3:PICK_REFERENCE:0:null']);
      expect(service.pulseConfirmations, ['3:0:false:2026-12-01T10:00:00Z']);
      expect(service.bulkCalls, isEmpty);
      expect(service.itemLoads, containsAll(['PULSE_SUGGESTIONS', 'MODERATION']));
      expect(find.text('Подсказки Pulse AI (0)'), findsOneWidget);
      expect(find.text('Принять подсказку'), findsNothing);
      expect(find.text(candidate), findsNothing);
      if (conflict) {
        expect(find.textContaining('Счёт уже занят'), findsOneWidget);
      }
      await tester.tap(find.byKey(const ValueKey('pulse_suggestions')));
      await tester.pumpAndSettle();
      expect(find.text('Принять подсказку'), findsNothing);
      expect(find.text('Pulse AI · Подтверждён'), findsNWidgets(2));
      expect(find.text('Дом (Google) · ${pulse['ai_comment']}'), findsNWidgets(2));
      expect(find.text('Помещение · Лицевой счёт уже занят.'),
          findsNWidgets(conflict ? 2 : 1));
      if (!conflict) {
        expect(find.text('Ранее Pulse AI предлагал адрес · $candidate'), findsOneWidget);
        expect(find.text('Помещение · ${pulse['unit_comment']}'), findsOneWidget);
        expect(find.text('Примечание: Сверено по выписке.'), findsOneWidget);
      } else {
        expect(find.textContaining('Ранее Pulse AI'), findsNothing);
      }
    });
  }

  testWidgets('Карточка показывает причину проверки дома, конфликт помещения '
      'и примечание оператора', (tester) async {
    final service = _FakeAddressMatcherService(
      sessions: [
        MatcherSessionInfo.fromJson({
          'session_id': 'pulse-check',
          'status': 'completed',
          'config': {'match_mode': 'apartments'},
          'stats': {'total': 1, 'disputed_remaining': 1},
        }),
      ],
      items: [
        MatcherRowItem.fromJson({
          'row_index': 1,
          'raw_address': 'ул. Юсупова, 12, кв. 2',
          'effective_status': 'DISPUTED',
          'manual_comment': 'Сверить по выписке.',
          'pulse_result': {
            'provider': 'pulse',
            'checked': true,
            'browser_checked': true,
            'status_ru': 'Подтверждён',
            'house_verdict': 'ДА',
            'ai_comment': 'Дом 12 расположен на улице, а не в проезде.',
            'unit_comment': 'В файле кв. 2, в эталоне нежилое пом. 2.',
          },
        }),
      ],
    );
    await openPulseSession(tester, service);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Карточки'));
    await tester.pumpAndSettle();
    expect(find.text('Pulse AI · Подтверждён'), findsOneWidget);
    expect(find.text('Дом · Дом 12 расположен на улице, а не в проезде.'),
        findsOneWidget);
    expect(find.text('Помещение · В файле кв. 2, в эталоне нежилое пом. 2.'),
        findsOneWidget);
    expect(find.text('Примечание: Сверить по выписке.'), findsOneWidget);
    expect(find.text('Принять подсказку'), findsNothing);
  });

  testWidgets('На телефоне Pulse AI подтверждает второй вариант из панели '
      'редактирования, занятый ЛС исчезает при конфликте', (tester) async {
    final service = _FakeAddressMatcherService(
      sessions: [
        MatcherSessionInfo.fromJson({
          'session_id': 'pulse-check',
          'status': 'completed',
          'stats': {'total': 1, 'disputed_remaining': 1},
        }),
      ],
      items: [
        MatcherRowItem.fromJson({
          'row_index': 1,
          'raw_address': 'ул. Калинина, 15, кв. 8',
          'effective_status': 'DISPUTED',
          'top_candidates': [
            {'ref_index': 4, 'ref_raw': 'ул. Калинина, 15А'},
            {'ref_index': 5, 'ref_raw': 'пр-кт Имама Шамиля, 15, кв. 8'},
          ],
          'pulse_result': {
            'provider': 'pulse',
            'checked': true,
            'best_candidate_id': 5,
          },
        }),
      ],
    );
    service.onPulseConfirm = () {
      service.items.clear();
      final options = RequestOptions(path: '/rows/1');
      throw DioException.badResponse(
        statusCode: 409,
        requestOptions: options,
        response: Response(
          requestOptions: options,
          statusCode: 409,
          data: {'detail': 'Счёт уже занят'},
        ),
      );
    };
    await openPulseSession(tester, service, size: const Size(360, 800));
    await tester.pumpAndSettle();
    expect(find.text('Принять'), findsNothing);
    expect(find.text('Pulse AI предлагает вариант № 2'), findsOneWidget);
    final edit = find.byTooltip('Редактировать');
    await tester.ensureVisible(edit);
    await tester.pumpAndSettle();
    await tester.tap(edit);
    await tester.pumpAndSettle();
    final accept = find.descendant(
      of: find.byType(BottomSheet),
      matching: find.text('Принять подсказку'),
    );
    await tester.ensureVisible(accept);
    await tester.pumpAndSettle();
    await tester.tap(accept);
    // У панели активен индикатор до закрытия диалога.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.byKey(const ValueKey('pulse_confirm')));
    await tester.pumpAndSettle();
    expect(service.patchCalls, ['1:PICK_REFERENCE:5:null']);
    expect(service.pulseConfirmations, ['1:5:false:null']);
    expect(find.text('Принять подсказку'), findsNothing);
    expect(find.textContaining('Счёт уже занят'), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
  });

  for (final includeHidden in [false, true]) {
    testWidgets('Pulse AI по галочкам включает совпадение 100%, '
        'скрытая строка с согласия = $includeHidden', (tester) async {
      final session = MatcherSessionInfo.fromJson({
        'session_id': 'pulse-check',
        'status': 'completed',
        'stats': {'total': 2, 'auto': 2},
      });
      final service = _FakeAddressMatcherService(
        sessions: [session],
        items: [
          for (final id in [0, 7])
            MatcherRowItem.fromJson({
              'row_index': id,
              'effective_status': 'AUTO',
              'raw_address': 'Ленина, дом ${id + 1}',
              'confidence': 100,
            }),
        ],
      );
      await openPulseSession(tester, service);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Checkbox).first);
      await tester.pumpAndSettle();
      expect(find.text('Выбрано: 2'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Поиск по адресу...'),
        'дом 1',
      );
      await tester.pumpAndSettle();
      expect(find.text('Ленина, дом 8'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('open_pulse_check')));
      await tester.pumpAndSettle();
      expect(service.estimatedRowIds, [[0]]);
      expect(service.startedRowIds, isEmpty);
      expect(find.text('Только отмеченные строки (2)'), findsOneWidget);
      expect(find.textContaining('Порог не применяется'), findsOneWidget);
      expect(find.textContaining('скрытые отмеченные строки (1)'), findsOneWidget);
      if (includeHidden) {
        await tester.tap(find.byKey(const ValueKey('pulse_include_hidden')));
        await tester.pumpAndSettle();
      }
      final expected = includeHidden ? [0, 7] : [0];
      expect(service.estimatedRowIds.last, expected);
      await tester.tap(find.byKey(const ValueKey('pulse_start')));
      await tester.pumpAndSettle();
      expect(service.startedRowIds, [expected]);
      expect(service.patchCalls, isEmpty);
      expect(service.bulkCalls, isEmpty);
    });
  }

  for (final view in ['Карточки', 'По улицам']) {
    testWidgets('Pulse AI скрывает отметки таблицы в режиме «$view»',
        (tester) async {
      final items = [
        for (final id in [0, 7])
          MatcherRowItem.fromJson({
            'row_index': id,
            'effective_status': 'DISPUTED',
            'raw_address': 'Ленина, дом ${id + 1}',
          }),
      ];
      final service = _FakeAddressMatcherService(
        sessions: [
          MatcherSessionInfo.fromJson({
            'session_id': 'pulse-check',
            'status': 'completed',
            'stats': {'total': 2, 'disputed_remaining': 2},
          }),
        ],
        items: items,
        streetGroups: [
          MatcherStreetGroup(
            groupKey: 'ленина',
            srcStreet: 'Ленина',
            refStreet: 'ул. Ленина',
            count: 2,
            hasConflicts: false,
            recommendedRowIds: const [0, 7],
            items: items,
          ),
        ],
      );
      await openPulseSession(tester, service);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Checkbox).last);
      await tester.pumpAndSettle();
      expect(find.text('Выбрано: 1'), findsOneWidget);
      await tester.tap(find.text(view));
      await tester.pumpAndSettle();
      if (view == 'По улицам') {
        expect(find.text('Отмечено: 2 из 2'), findsOneWidget);
      }
      await tester.tap(find.byKey(const ValueKey('open_pulse_check')));
      await tester.pumpAndSettle();
      final start = find.byKey(const ValueKey('pulse_start'));
      expect(service.estimatedRowIds, isEmpty);
      expect(tester.widget<FilledButton>(start).onPressed, isNull);
      expect(find.textContaining('скрытые отмеченные строки (1)'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('pulse_include_hidden')));
      await tester.pumpAndSettle();
      expect(service.estimatedRowIds.single, [7]);
      await tester.tap(start);
      await tester.pumpAndSettle();
      expect(service.startedRowIds.single, [7]);
    });
  }

  testWidgets('Pulse AI не считает старые отметки видимыми при загрузке '
      'и после сбоя поиска', (tester) async {
    final search = Completer<void>();
    final service = _FakeAddressMatcherService(
      sessions: [
        MatcherSessionInfo.fromJson({
          'session_id': 'pulse-check',
          'status': 'completed',
          'stats': {'total': 2, 'auto': 2},
        }),
      ],
      items: [
        for (final id in [0, 7])
          MatcherRowItem.fromJson({
            'row_index': id,
            'effective_status': 'AUTO',
            'raw_address': 'Ленина, дом ${id + 1}',
          }),
      ],
    )..pendingSearch = search.future;
    await openPulseSession(tester, service);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Поиск по адресу...'),
      'дом 8',
    );
    await tester.pump();
    final open = find.byKey(const ValueKey('open_pulse_check'));
    final start = find.byKey(const ValueKey('pulse_start'));
    for (final loading in [true, false]) {
      await tester.tap(open);
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.textContaining('скрытые отмеченные строки (2)'), findsOneWidget);
      expect(tester.widget<FilledButton>(start).onPressed, isNull);
      expect(service.estimatedRowIds, isEmpty);
      if (loading) search.completeError(StateError('Ошибка загрузки'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(find.text('Ленина, дом 1'), findsNothing);
    }
    service.pendingSearch = null;
    await tester.tap(find.textContaining('Не удалось получить строки таблицы'));
    await tester.pumpAndSettle();
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(service.estimatedRowIds.single, [7]);
    expect(service.startedRowIds, isEmpty);
  });

  testWidgets('Продолжение прерванной выборки не запускает проверку всего реестра',
      (tester) async {
    final service = _FakeAddressMatcherService(sessions: [
      MatcherSessionInfo.fromJson({
        'session_id': 'pulse-check',
        'status': 'completed',
        'stats': {'total': 10, 'auto': 10},
        'enrichment_provider': 'pulse',
        'enrichment_scope': 'selected',
        'enrichment_status': 'partial',
        'pulse_row_ids': [0, 7],
        'enriched_done': 1,
        'enriched_remaining': 1,
      }),
    ]);
    await openPulseSession(tester, service);
    await tester.pumpAndSettle();
    expect(find.textContaining('Pulse AI · отмеченные строки'), findsOneWidget);
    expect(find.textContaining('сходство ниже'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('resume_enrichment_btn')));
    await tester.pumpAndSettle();
    final start = find.byKey(const ValueKey('pulse_start'));
    expect(tester.widget<FilledButton>(start).onPressed, isNull);
    expect(service.estimatedRowIds, isEmpty);
    expect(find.byKey(const ValueKey('pulse_threshold')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('pulse_include_hidden')));
    await tester.pumpAndSettle();
    expect(service.estimatedRowIds.single, [0, 7]);
    await tester.tap(start);
    await tester.pumpAndSettle();
    expect(service.startedRowIds.single, [0, 7]);
  });

  for (final resume in [false, true]) {
    testWidgets('Pulse AI по всем спорным и ненайденным во всей сессии, '
        'продолжение = $resume', (tester) async {
      final disputed = resume ? 18 : 29;
      final missing = resume ? 10 : 52;
      final done = resume ? 4 : 0;
      final pending = disputed + missing - done;
      final data = {
        'session_id': 'pulse-check',
        'status': 'completed',
        'stats': {
          'total': resume ? 150 : 297,
          'disputed_remaining': disputed,
          'not_found': missing,
        },
        'pulse_threshold': 42,
        'enrichment_provider': 'pulse',
        'enrichment_scope': 'unresolved',
      };
      final service = _FakeAddressMatcherService(
        sessions: [
          MatcherSessionInfo.fromJson({
            ...data,
            if (resume) ...{
              'enrichment_status': 'partial',
              'enriched_done': done,
              'enriched_remaining': pending,
            },
          }),
        ],
        items: [
          MatcherRowItem.fromJson({
            'row_index': 0,
            'raw_address': 'Ленина, дом 1',
            'effective_status': 'DISPUTED',
          }),
        ],
      )..unresolvedPending = pending
       ..liveStatus = MatcherSessionInfo.fromJson({
         ...data,
         'enrichment_status': 'completed',
         'enriched_done': disputed + missing,
       });
      await openPulseSession(tester, service);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Checkbox).first);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Поиск по адресу...'),
        'Ленина',
      );
      await tester.pumpAndSettle();
      final key = resume ? 'resume_enrichment_btn' : 'open_pulse_check';
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pumpAndSettle();
      if (resume) {
        expect(find.textContaining('Продолжить проверку спорных'), findsOneWidget);
        expect(service.estimatedScopes, ['unresolved']);
      } else {
        expect(service.estimatedRowIds.single, [0]);
        await tester.tap(find.text('Спорные и ненайденные'));
        await tester.pumpAndSettle();
        expect(service.estimatedScopes.last, 'unresolved');
      }
      expect(service.estimatedRowIds.last, isNull);
      expect(find.byKey(const ValueKey('pulse_threshold')), findsNothing);
      expect(find.text('Спорные — $disputed · Не найдено — $missing'), findsOneWidget);
      expect(find.text('К проверке по всему реестру — $pending'), findsOneWidget);
      expect(service.pulseStarts, isEmpty);
      await tester.tap(find.byKey(const ValueKey('pulse_start')));
      await tester.pumpAndSettle();
      expect(service.startedRowIds.single, isNull);
      expect(service.pulseStarts.single, 'pulse-check:pulse:unresolved:42');
      expect(find.textContaining('Pulse AI · спорные и ненайденные'), findsOneWidget);
      expect(find.textContaining('сходство ниже 42%'), findsNothing);
    });
  }

  testWidgets('Прерывание Pulse AI и продолжение после повторного открытия '
      'сохраняют порог и требуют нового подтверждения', (tester) async {
    final running = {
      'session_id': 'pulse-check',
      'status': 'running',
      'stage': 'pulse',
      'stats': {'total': 5, 'not_found': 5},
      'enrichment_provider': 'pulse',
      'enrichment_status': 'running',
      'enrichment_scope': 'below_100',
      'enriched_done': 2,
      'enriched_remaining': 3,
      'pulse_threshold': 89,
    };
    final paused = MatcherSessionInfo.fromJson({
      ...running,
      'status': 'completed',
      'stage': 'done',
      'enrichment_status': 'partial',
      'enrichment_warning': 'Проверка остановлена пользователем',
    });
    final session = MatcherSessionInfo.fromJson(running);
    final service = _FakeAddressMatcherService(sessions: [session])
      ..liveStatus = session;
    service.onCancel = () => service.liveStatus = paused;
    await openPulseSession(tester, service);
    final cancel = find.widgetWithText(TextButton, 'Отменить').first;
    await tester.ensureVisible(cancel);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    final resume = find.byKey(const ValueKey('resume_enrichment_btn'));
    expect(resume, findsOneWidget);
    expect(find.textContaining('Проверено 2 из 5'), findsOneWidget);
    expect(service.pulseStarts, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    final reopened = _FakeAddressMatcherService(sessions: [paused]);
    await openPulseSession(tester, reopened);
    await tester.pumpAndSettle();
    await tester.ensureVisible(resume);
    await tester.pumpAndSettle();
    await tester.tap(resume);
    await tester.pumpAndSettle();
    expect(reopened.pulseEstimates, [89]);
    expect(reopened.pulseStarts, isEmpty);
    await tester.tap(find.byKey(const ValueKey('pulse_start')));
    await tester.pumpAndSettle();
    expect(reopened.pulseStarts, ['pulse-check:pulse:below_100:89']);
  });

  for (final resume in [false, true]) {
    testWidgets('Проверка с Pulse AI без ключей, продолжение = $resume',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final session = MatcherSessionInfo.fromJson({
        'session_id': 'pulse-check',
        'source_meta': {'label': 'ЛС'},
        'reference_meta': {'label': 'МКД'},
        'config': {'match_mode': resume ? 'apartments' : 'houses'},
        'status': 'completed',
        'stats': {'total': 4, 'not_found': 4},
        if (resume) ...{
          'enrichment_status': 'partial',
          'enrichment_provider': 'pulse',
          'enrichment_scope': 'below_100',
          'enriched_done': 1,
          'enriched_remaining': 3,
          'pulse_threshold': 72,
        },
      });
      final service = _FakeAddressMatcherService(sessions: [session]);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          addressMatcherServiceProvider.overrideWithValue(service),
          secureStorageServiceProvider.overrideWithValue(_InMemorySecureStorage()),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const AddressCompareScreen(),
        ),
      ));
      await tester.pumpAndSettle();
      final tile = find.text('ЛС → МКД');
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      await tester.tap(tile);
      await tester.pumpAndSettle();
      final open = find.byKey(ValueKey(resume ? 'resume_enrichment_btn' : 'open_pulse_check'));
      await tester.ensureVisible(open);
      await tester.pumpAndSettle();
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(find.text('Проверка адресов с Pulse AI'), findsOneWidget);
      expect(find.textContaining('в режиме ИИ Google'), findsOneWidget);
      expect(service.pulseEstimates, [resume ? 72 : 100]);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(service.pulseStarts, isEmpty);
      await tester.tap(open);
      await tester.pumpAndSettle();
      if (!resume) {
        await tester.enterText(find.byKey(const ValueKey('pulse_threshold')), '85');
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
      }
      expect(service.pulseEstimates.last, resume ? 72 : 85);
      await tester.tap(find.byKey(const ValueKey('pulse_start')));
      await tester.pumpAndSettle();
      expect(service.pulseStarts, ['pulse-check:pulse:below_100:${resume ? 72 : 85}']);
    });
  }

  testWidgets(
      'Отказоустойчивость UI: предупреждение для файла > 60 МБ без отправки и баннер частичного обогащения с кнопкой «Продолжить оставшиеся»',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const partialSession = MatcherSessionInfo(
      sessionId: 'sess-partial-402',
      status: 'completed',
      stage: 'done',
      progressCurrent: 40,
      progressTotal: 120,
      message: 'Проверено 40 из 120 спорных строк',
      sourceMeta: {'label': 'big_list.xlsx'},
      referenceMeta: {'label': 'etalon.xlsx'},
      config: {'auto_threshold': 95, 'review_threshold': 60, 'min_margin': 8},
      stats: MatcherStats(
        total: 120,
        auto: 40,
        disputed: 80,
        disputedInitial: 120,
        disputedRemaining: 80,
      ),
      enrichmentStatus: 'partial',
      enrichmentProvider: 'llm',
      enrichmentWarning: 'Закончились токены или средства на балансе ИИ',
      enrichedDone: 40,
      enrichedRemaining: 80,
      enrichedTotal: 120,
      createdAt: '2026-11-24T12:00:00Z',
    );

    final fakeSvc = _FakeAddressMatcherService(
      sessions: const [partialSession],
      items: const [],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          addressMatcherServiceProvider.overrideWithValue(fakeSvc),
          secureStorageServiceProvider
              .overrideWithValue(_InMemorySecureStorage()),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: AddressCompareScreen(
            filePickerOverride: () async => PlatformFile(
              name: 'huge_70mb.xlsx',
              size: 70 * 1024 * 1024,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. Выбор файла > 60 МБ сразу показывает предупреждение БЕЗ вызова uploadFile
    await tester.tap(find.text('Выбрать .xlsx / .csv'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('oversized_file_dialog')), findsOneWidget);
    expect(find.text('Файл слишком большой'), findsOneWidget);
    expect(find.textContaining('CSV'), findsWidgets);
    expect(fakeSvc.uploadCalls, isEmpty);

    await tester.tap(find.text('Понятно'));
    await tester.pumpAndSettle();

    // 2. Открываем сессию с частичным обогащением -> виден оранжевый баннер и обе кнопки
    final sessTile = find.text('big_list.xlsx → etalon.xlsx');
    await tester.ensureVisible(sessTile);
    await tester.pumpAndSettle();
    await tester.tap(sessTile);
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('partial_enrichment_banner')),
      findsOneWidget,
    );
    expect(
      find.textContaining('Проверено 40 из 120 спорных строк'),
      findsOneWidget,
    );
    expect(
      find.textContaining('Закончились токены или средства на балансе ИИ'),
      findsOneWidget,
    );
    expect(find.text('Продолжить оставшиеся (80)'), findsOneWidget);
    expect(find.text('Разобрать вручную'), findsOneWidget);

    // Кнопка «Продолжить оставшиеся (80)» сначала запрашивает согласие 5.1.2(i),
    // затем запускает смету/подтверждение для оставшихся строк
    await tester.tap(find.byKey(const ValueKey('resume_enrichment_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('ai_data_consent_dialog')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai_consent_allow_btn')));
    await tester.pumpAndSettle();
    expect(fakeSvc.estimateCalls, ['sess-partial-402:llm']);
    expect(find.text('Подтверждение запуска нейросети'), findsOneWidget);

    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();

    // Кнопка «Разобрать вручную» скрывает баннер
    await tester.tap(find.byKey(const ValueKey('dismiss_partial_banner_btn')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('partial_enrichment_banner')),
      findsNothing,
    );
  });

  testWidgets('При неоднозначном названии улицы доступны комментарий '
      'и ручная проверка без быстрого принятия подсказки', (tester) async {
    const comment = 'Нужны имя и тип улицы. Есть два разных дома.';
    final service = _FakeAddressMatcherService(
      sessions: [
        MatcherSessionInfo.fromJson({
          'session_id': 'pulse-check',
          'status': 'completed',
          'stats': {'total': 1, 'disputed_remaining': 1},
        }),
      ],
      items: [
        MatcherRowItem.fromJson({
          'raw_address': 'Гамзатова 1',
          'effective_status': 'DISPUTED',
          'top_candidates': [
            {'ref_index': 0, 'ref_raw': 'пр-кт Расула Гамзатова 1'},
          ],
          'pulse_result': {
            'provider': 'pulse',
            'checked': true,
            'browser_checked': true,
            'house_verdict': 'ДА',
            'status_ru': 'Неясно',
            'ai_comment': comment,
            'best_candidate_id': 0,
          },
        }),
      ],
    );
    await openPulseSession(tester, service);
    await tester.pumpAndSettle();
    expect(find.text('Pulse AI · Неясно'), findsOneWidget);
    expect(find.text('Дом · $comment'), findsOneWidget);
    expect(find.text('Принять подсказку'), findsNothing);
    expect(find.text('Принять'), findsNothing);
    expect(find.byTooltip('Редактировать'), findsOneWidget);
    expect(service.patchCalls, isEmpty);
  });

  testWidgets('Сокращение по ГАР видно в результатах Pulse AI, '
      'кнопка отчёта одна даже при полностью автоматической сверке', (tester) async {
    const reason = 'Сокращение проспекта подтверждено по ГАР.';
    const comment = '«Шамиля» соответствует проспекту Имама Шамиля.';
    final service = _FakeAddressMatcherService(
      sessions: [
        MatcherSessionInfo.fromJson({
          'session_id': 'pulse-check',
          'status': 'completed',
          'stats': {'total': 1, 'auto': 1},
        }),
      ],
      items: [
        MatcherRowItem.fromJson({
          'row_index': 0,
          'raw_address': 'Шамиля 103А',
          'effective_status': 'AUTO',
          'effective_ref_index': 0,
          'effective_ref_raw': 'пр-кт Имама Шамиля, д. 103А',
          'reason': reason,
          'top_candidates': [
            {'ref_index': 0, 'matched_via': 'gar_alias'},
          ],
          'pulse_result': {
            'provider': 'pulse',
            'checked': false,
            'browser_checked': false,
            'status_ru': 'Локально',
            'ai_comment': comment,
            'comment_source': 'local',
            'unit_comment': 'Сверка по домам.',
          },
        }),
      ],
    );
    await openPulseSession(tester, service);
    await tester.pumpAndSettle();
    expect(find.text('Pulse AI · Локально'), findsOneWidget);
    expect(find.text('Дом (локально) · $comment'), findsOneWidget);
    expect(find.text(reason), findsOneWidget);
    expect(find.text('Помещение · Сверка по домам.'), findsOneWidget);
    expect(find.text('Принять подсказку'), findsNothing);
    expect(find.text('Настроить и скачать Excel'), findsOneWidget);
    expect(find.text('Перейти к скачиванию'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('pulse_report')));
    await tester.pumpAndSettle();
    expect(service.exportSchemaCalls, ['pulse-check']);
    expect(find.byKey(const ValueKey('download_excel_btn')), findsOneWidget);
  });

  for (final withIds in [false, true]) {
    testWidgets('Выгрузка Pulse AI сохраняет колонки по умолчанию и позволяет '
        'скрывать их по одной, с ID = $withIds', (tester) async {
      const pulseFields = {
        'pulse_status': 'Статус Pulse AI',
        'pulse_suggestion': 'Предложенный адрес Pulse AI',
        'pulse_comment': 'Комментарий Pulse AI',
        'unit_comment': 'Комментарий по помещению',
      };
      const values = {
        'status': 'Спорный',
        'reason': 'Нужна выписка по этому помещению.',
        'pulse_status': 'Подтверждён',
        'pulse_suggestion': 'г. Махачкала, ул. Гоголя, д. 4, кв. 110Б',
        'pulse_comment': 'Дом найден по полному названию улицы. '
            'В исходном реестре записано сокращённое название.',
        'unit_comment': 'Номера 110-б и 110Б совпадают после нормализации.',
      };
      final schema = ExportSchemaData.fromJson({
        'session_id': 'pulse-check',
        'total_rows': 1,
        'source_columns': [{'key': 'Адрес'}],
        'result_columns': [
          {'key': 'matched_address', 'label': 'Сопоставленный адрес'},
          {'key': 'status', 'label': 'Статус'},
          {'key': 'confidence', 'label': 'Уверенность'},
          {'key': 'reason', 'label': 'Пояснение'},
          for (final entry in pulseFields.entries)
            {'key': entry.key, 'label': entry.value},
        ],
        'reference_columns': [
          if (withIds) {'key': 'ID дома', 'is_identifier': true},
        ],
        'preview_rows': [
          {
            'effective_status': 'DISPUTED',
            'source_values': {'Адрес': 'Гоголя, 4, 110-б'},
            'result_values': values,
          },
        ],
      });
      final service = _FakeAddressMatcherService(
        sessions: [
          MatcherSessionInfo.fromJson({
            'session_id': 'pulse-check',
            'status': 'completed',
            'stats': {'total': 1, 'disputed_remaining': 1},
            'enrichment_provider': 'pulse',
            'enrichment_status': withIds ? 'completed' : 'partial',
            'enriched_done': 1,
            'enriched_remaining': withIds ? 0 : 1,
          }),
        ],
        exportSchemaOverride: schema,
      );
      await openPulseSession(tester, service);
      await tester.pumpAndSettle();
      expect(find.text('Настроить и скачать Excel'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('pulse_report')));
      await tester.pumpAndSettle();
      expect(service.exportSchemaCalls, ['pulse-check']);
      final preview = find.byKey(const ValueKey('export_live_preview_table'));
      Finder previewValue(String text) =>
          find.descendant(of: preview, matching: find.text(text));
      for (final field in pulseFields.values) {
        expect(previewValue(field), findsOneWidget);
      }
      for (final value in values.values) {
        expect(previewValue(value), findsOneWidget);
      }
      expect(tester.widget<Text>(previewValue(values['pulse_comment']!)).maxLines,
          isNull);
      await tester.tap(find.byKey(const ValueKey('export_advanced_columns_toggle')));
      await tester.pumpAndSettle();
      for (final key in pulseFields.keys) {
        final toggle = find.byKey(ValueKey('export_res_chip_$key'));
        await tester.ensureVisible(toggle);
        await tester.pumpAndSettle();
        expect(tester.widget<FilterChip>(toggle).selected, isTrue);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(previewValue(values[key]!), findsNothing);
        if (key != 'pulse_suggestion') {
          await tester.tap(toggle);
          await tester.pumpAndSettle();
          expect(previewValue(values[key]!), findsOneWidget);
        }
      }
      final download = find.byKey(const ValueKey('download_excel_btn'));
      await tester.ensureVisible(download);
      await tester.pumpAndSettle();
      await tester.tap(download);
      await tester.pumpAndSettle();
      expect(find.textContaining('со статусом «Спорный»'), findsOneWidget);
      expect(find.textContaining('«Пропущено»'), findsNothing);
      await tester.tap(find.text('Скачать как есть'));
      await tester.pumpAndSettle();
      expect(service.exportConfigCalls.single.toJson()['result_columns'], [
        'matched_address',
        'status',
        if (!withIds) 'confidence',
        'reason',
        'pulse_status',
        'pulse_comment',
        'unit_comment',
      ]);
    });
  }

  testWidgets(
      'Шаг 3: 3 пресета, поля эталона с примерами, живое мини-превью и POST /export.xlsx',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const session = MatcherSessionInfo(
      sessionId: 'sess-step3-vlookup',
      status: 'completed',
      stage: 'done',
      progressCurrent: 3,
      progressTotal: 3,
      message: 'Сравнение завершено',
      sourceMeta: {'label': 'list_gis.xlsx'},
      referenceMeta: {'label': 'База адресов сервера (все дома)'},
      config: {'auto_threshold': 95, 'review_threshold': 60, 'min_margin': 8},
      stats: MatcherStats(
        total: 3,
        auto: 2,
        manual: 0,
        customText: 0,
        disputed: 0,
        disputedInitial: 0,
        disputedRemaining: 0,
        notFound: 1,
      ),
      createdAt: '2026-11-25T00:00:00Z',
    );

    const schema = ExportSchemaData(
      sessionId: 'sess-step3-vlookup',
      sourceLabel: 'list_gis.xlsx',
      referenceSourceType: 'server_db',
      referenceSourceLabel: 'Из базы сервера',
      totalRows: 3,
      sourceColumns: [
        ExportColumnMeta(key: 'Код', label: 'Код', samples: ['L-1', 'L-2']),
        ExportColumnMeta(
          key: 'Адрес',
          label: 'Адрес',
          samples: ['ул. Тепловая 15', 'ул. Неизвестная 99'],
        ),
      ],
      resultColumns: [
        ExportColumnMeta(
          key: 'matched_address',
          label: 'Сопоставленный адрес',
          excelHeader: 'Сопоставленный адрес (эталон)',
        ),
        ExportColumnMeta(
          key: 'status',
          label: 'Статус проверки',
          excelHeader: 'Статус проверки',
        ),
        ExportColumnMeta(
          key: 'confidence',
          label: 'Уверенность (%)',
          excelHeader: 'Уверенность (%)',
        ),
        ExportColumnMeta(
          key: 'reason',
          label: 'Пояснение',
          excelHeader: 'Пояснение',
        ),
        ExportColumnMeta(
          key: 'collisions',
          label: 'Несколько строк на один адрес',
          excelHeader: 'Привязок к этому эталону',
        ),
      ],
      referenceColumns: [
        ExportColumnMeta(
          key: 'ID дома',
          label: 'ID дома',
          samples: ['482', '483'],
          isIdentifier: true,
        ),
        ExportColumnMeta(
          key: 'ФИАС GUID',
          label: 'ФИАС GUID',
          samples: ['7a3b1-fias-01'],
          isIdentifier: true,
        ),
        ExportColumnMeta(
          key: 'Котельная',
          label: 'Котельная',
          samples: ['Котельная №3'],
          isIdentifier: true,
        ),
        ExportColumnMeta(
          key: 'Общая площадь (м²)',
          label: 'Общая площадь (м²)',
          samples: ['3250.5'],
          isIdentifier: false,
        ),
      ],
      previewRows: [
        ExportPreviewRow(
          rowIndex: 0,
          effectiveStatus: 'AUTO',
          sourceValues: {'Код': 'L-1', 'Адрес': 'ул. Тепловая 15'},
          resultValues: {
            'matched_address': 'ул. Тепловая, д. 15',
            'status': 'Автоматически',
            'confidence': '99.0',
            'reason': 'Точное совпадение',
            'collisions': '',
          },
          referenceValues: {
            'ID дома': '482',
            'ФИАС GUID': '7a3b1-fias-01',
            'Котельная': 'Котельная №3',
            'Общая площадь (м²)': '3250.5',
          },
        ),
        ExportPreviewRow(
          rowIndex: 2,
          effectiveStatus: 'NOT_FOUND',
          sourceValues: {'Код': 'L-3', 'Адрес': 'ул. Неизвестная 99'},
          resultValues: {
            'matched_address': '',
            'status': 'Не найдено',
            'confidence': '',
            'reason': 'Нет совпадений',
            'collisions': '',
          },
          referenceValues: {},
        ),
      ],
    );

    final fakeSvc = _FakeAddressMatcherService(
      sessions: const [session],
      items: const [],
      exportSchemaOverride: schema,
    );

    String? savedExportFileName;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          addressMatcherServiceProvider.overrideWithValue(fakeSvc),
          secureStorageServiceProvider
              .overrideWithValue(_InMemorySecureStorage()),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: AddressCompareScreen(
            fileSaveOverride: (file, name) async {
              savedExportFileName = name;
              return '/tmp/$name';
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Открываем завершённую сессию -> переходим на Шаг 3 («Скачать отчёт»)
    final sessTile =
        find.text('list_gis.xlsx → База адресов сервера (все дома)');
    await tester.ensureVisible(sessTile);
    await tester.pumpAndSettle();
    await tester.tap(sessTile);
    await tester.pumpAndSettle();

    await tester.tap(find.text('3. Скачать отчёт'));
    await tester.pumpAndSettle();

    // 1. Все 3 пресета отображаются, а «Для связки (с ID)» выбран автоматически
    expect(find.text('Для связки (с ID)'), findsOneWidget);
    expect(find.text('Стандартный'), findsOneWidget);
    expect(find.text('Все данные'), findsOneWidget);
    expect(fakeSvc.exportSchemaCalls, ['sess-step3-vlookup']);

    // Поля из базы сервера показаны всегда с понятным счётчиком и примерами реальных значений
    expect(find.text('Поля из базы сервера'), findsOneWidget);
    expect(find.text('Выбрано 3 из 4 доступных'), findsOneWidget);
    expect(find.text('Из вашего файла: выбрано 2 из 2'), findsOneWidget);
    expect(find.byKey(const ValueKey('export_ref_chip_ID дома')), findsOneWidget);
    expect(find.text('482'), findsWidgets);
    expect(find.text('Котельная №3'), findsWidgets);
    expect(find.text('7a3b1-fias-01'), findsWidgets);

    // Живое мини-превью: в пресете «Для связки (с ID)» = 2 source + 2 result + 3 ID ref = 7 столбцов
    expect(find.text('Так будет выглядеть ваш файл'), findsOneWidget);
    expect(
      find.text('Столбцов в файле: 7 · Строк: 3 из 3'),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('export_live_preview_table')),
      findsOneWidget,
    );

    // 2. Переключение на «Стандартный» мгновенно обновляет превью без доп. запросов API:
    // 2 source + 5 result + 0 ref = 7 столбцов, но без «ID дома» в превью-таблице
    await tester.tap(find.byKey(const ValueKey('export_preset_standard')));
    await tester.pumpAndSettle();
    expect(fakeSvc.exportSchemaCalls.length, 1); // никаких повторных API-вызовов!
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('export_live_preview_table')),
        matching: find.text('ID дома'),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('export_live_preview_table')),
        matching: find.text('Уверенность (%)'),
      ),
      findsOneWidget,
    );

    // 3. Переключение на «Все данные» -> 2 source + 5 result + 4 ref = 11 столбцов
    await tester.tap(find.byKey(const ValueKey('export_preset_all_data')));
    await tester.pumpAndSettle();
    expect(
      find.text('Столбцов в файле: 11 · Строк: 3 из 3'),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('export_live_preview_table')),
        matching: find.text('Общая площадь (м²)'),
      ),
      findsOneWidget,
    );

    // 4. Возвращаем «Для связки (с ID)», снимаем «Котельная» и включаем «Поставить поля из базы в начало таблицы»
    await tester.tap(find.byKey(const ValueKey('export_preset_link_ids')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('export_ref_chip_Котельная')));
    await tester.pumpAndSettle();
    expect(
      find.text('Столбцов в файле: 6 · Строк: 3 из 3'),
      findsOneWidget,
    );

    // Раскрываем «Дополнительные настройки столбцов» и включаем тумблер «В начало таблицы»
    await tester
        .tap(find.byKey(const ValueKey('export_advanced_columns_toggle')));
    await tester.pumpAndSettle();
    final putFirstSwitch =
        find.byKey(const ValueKey('export_put_ref_first_switch'));
    await tester.ensureVisible(putFirstSwitch);
    await tester.pumpAndSettle();
    await tester.tap(putFirstSwitch);
    await tester.pumpAndSettle();

    // 5. Нажимаем «Скачать Excel (.xlsx)» и проверяем точную передачу выбранных колонок в POST /export.xlsx
    final downloadBtn = find.byKey(const ValueKey('download_excel_btn'));
    await tester.ensureVisible(downloadBtn);
    await tester.pumpAndSettle();
    await tester.tap(downloadBtn);
    await tester.pumpAndSettle();

    expect(fakeSvc.exportConfigCalls.length, 1);
    final sent = fakeSvc.exportConfigCalls.single;
    expect(sent.sourceColumns, ['Код', 'Адрес']);
    expect(sent.resultColumns, ['matched_address', 'status']);
    expect(sent.referenceColumns, ['ID дома', 'ФИАС GUID']);
    expect(sent.putReferenceFirst, isTrue);
    expect(sent.highlight, isTrue);
    expect(sent.includeSummary, isTrue);
    expect(savedExportFileName, isNotNull);
  });

  testWidgets(
      'OfflineGuard: мелкий обрыв сети не мигает и НЕ сбрасывает работу в «Сравнении адресов»',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final offlineCtrl = ValueNotifier<bool>(false);
    addTearDown(offlineCtrl.dispose);

    const session = MatcherSessionInfo(
      sessionId: 'sess-offline-keep-state',
      status: 'completed',
      stage: 'done',
      progressCurrent: 2,
      progressTotal: 2,
      message: 'Сравнение завершено',
      sourceMeta: {'label': 'src.xlsx'},
      referenceMeta: {'label': 'ref.xlsx'},
      config: {'auto_threshold': 95, 'review_threshold': 60, 'min_margin': 8},
      stats: MatcherStats(
        total: 2,
        auto: 2,
        disputedRemaining: 0,
      ),
      createdAt: '2026-11-25T00:00:00Z',
    );
    final fakeSvc = _FakeAddressMatcherService(
      sessions: const [session],
      items: const [],
    );

    await tester.pumpWidget(
      ValueListenableBuilder<bool>(
        valueListenable: offlineCtrl,
        builder: (context, isOff, _) => ProviderScope(
          overrides: [
            isOfflineProvider.overrideWithValue(isOff),
            addressMatcherServiceProvider.overrideWithValue(fakeSvc),
            secureStorageServiceProvider
                .overrideWithValue(_InMemorySecureStorage()),
          ],
          child: const MaterialApp(
            home: OfflineGuard(
              feature: 'Сравнение адресов',
              offlineBannerDelay: Duration(seconds: 3),
              child: AddressCompareScreen(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Открываем сессию и переходим на Шаг 3 («Скачать отчёт»)
    final sessTile = find.text('src.xlsx → ref.xlsx');
    await tester.ensureVisible(sessTile);
    await tester.pumpAndSettle();
    await tester.tap(sessTile);
    await tester.pumpAndSettle();

    await tester.tap(find.text('3. Скачать отчёт'));
    await tester.pumpAndSettle();
    expect(find.text('Итоги сверки'), findsOneWidget);

    // 1. Мелкий сбой интернета на 1 секунду (< 3с):
    // НЕТ заглушки «Недоступно без интернета», НЕТ мигания баннера, состояние Шага 3 цело!
    offlineCtrl.value = true;
    await tester.pump(); // запускает 3-секундный grace-таймер
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Недоступно без интернета'), findsNothing);
    expect(find.byKey(const ValueKey('offline_guard_banner')), findsNothing);
    expect(find.text('Итоги сверки'), findsOneWidget);

    // Связь вернулась через 1 секунду — работа НЕ сбросилась на Шаг 1!
    offlineCtrl.value = false;
    await tester.pumpAndSettle();
    expect(find.text('Итоги сверки'), findsOneWidget);
    expect(find.text('Что проверяем'), findsNothing);

    // 2. Длительный обрыв (> 3с): появляется неблокирующий баннер,
    // но экран НЕ размонтируется и Шаг 3 по-прежнему открыт!
    offlineCtrl.value = true;
    await tester.pump(); // запускает 3-секундный grace-таймер
    await tester.pump(const Duration(seconds: 4)); // таймер сработал -> setState
    await tester.pump(); // отрисовка баннера
    expect(find.text('Недоступно без интернета'), findsNothing);
    expect(find.byKey(const ValueKey('offline_guard_banner')), findsOneWidget);
    expect(find.text('Итоги сверки'), findsOneWidget);

    // Связь вернулась — баннер исчез, пользователь остался ровно на Шаге 3!
    offlineCtrl.value = false;
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('offline_guard_banner')), findsNothing);
    expect(find.text('Итоги сверки'), findsOneWidget);
  });

  testWidgets(
      'OfflineGuard: открывает экран сразу без сети и сохраняет его при подключении',
      (tester) async {
    final offlineCtrl = ValueNotifier<bool>(true);
    addTearDown(offlineCtrl.dispose);

    final fakeSvc = _FakeAddressMatcherService();

    await tester.pumpWidget(
      ValueListenableBuilder<bool>(
        valueListenable: offlineCtrl,
        builder: (context, isOff, _) => ProviderScope(
          overrides: [
            isOfflineProvider.overrideWithValue(isOff),
            addressMatcherServiceProvider.overrideWithValue(fakeSvc),
            secureStorageServiceProvider
                .overrideWithValue(_InMemorySecureStorage()),
          ],
          child: const MaterialApp(
            home: OfflineGuard(
              feature: 'Сравнение адресов',
              child: AddressCompareScreen(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Недоступно без интернета'), findsNothing);
    expect(find.text('Что проверяем'), findsOneWidget);
    final original = tester.element(find.byType(AddressCompareScreen));

    offlineCtrl.value = false;
    await tester.pumpAndSettle();
    expect(tester.element(find.byType(AddressCompareScreen)), same(original));
    expect(find.text('Недоступно без интернета'), findsNothing);
    expect(find.text('Что проверяем'), findsOneWidget);
  });

  testWidgets(
      'Шаг 3: Файл ↔ Файл с 1 колонкой эталона показывает объяснение и подтягивает базу сервера в 1 клик',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const session = MatcherSessionInfo(
      sessionId: 'sess-1col-ref',
      status: 'completed',
      stage: 'done',
      progressCurrent: 2,
      progressTotal: 2,
      message: 'Сравнение завершено',
      sourceMeta: {'label': 'сравнение.xlsx'},
      referenceMeta: {'label': 'адреса для сравнения.xlsx'},
      config: {'auto_threshold': 95, 'review_threshold': 60, 'min_margin': 8},
      stats: MatcherStats(total: 2, auto: 2, disputedRemaining: 0),
      createdAt: '2026-11-25T00:00:00Z',
    );

    const initialSchema = ExportSchemaData(
      sessionId: 'sess-1col-ref',
      sourceLabel: 'сравнение.xlsx',
      referenceSourceType: 'file',
      referenceSourceLabel: 'Из файла адреса для сравнения.xlsx',
      referenceFilename: 'адреса для сравнения.xlsx',
      referenceAddressColumn: 'новый адрес',
      referenceTotalColumns: 1,
      needsRecreateForExtraColumns: false,
      canAttachServerDb: true,
      serverDbAttached: false,
      totalRows: 2,
      sourceColumns: [
        ExportColumnMeta(key: 'Код', label: 'Код', samples: ['1']),
        ExportColumnMeta(key: 'Абонент', label: 'Абонент', samples: ['Иванов']),
        ExportColumnMeta(
            key: 'Адрес', label: 'Адрес', samples: ['ул. Керимова 33']),
      ],
      resultColumns: [
        ExportColumnMeta(
          key: 'matched_address',
          label: 'Сопоставленный адрес',
          excelHeader: 'Сопоставленный адрес (эталон)',
        ),
        ExportColumnMeta(
          key: 'status',
          label: 'Статус проверки',
          excelHeader: 'Статус проверки',
        ),
      ],
      referenceColumns: [],
      previewRows: [
        ExportPreviewRow(
          rowIndex: 0,
          effectiveStatus: 'AUTO',
          sourceValues: {
            'Код': '1',
            'Абонент': 'Иванов',
            'Адрес': 'ул. Керимова 33',
          },
          resultValues: {
            'matched_address': 'ул. Керимова 33',
            'status': 'Автоматически',
          },
          referenceValues: {},
        ),
      ],
    );

    final enrichedSchema = ExportSchemaData(
      sessionId: 'sess-1col-ref',
      sourceLabel: 'сравнение.xlsx',
      referenceSourceType: 'file',
      referenceSourceLabel: 'Из файла адреса для сравнения.xlsx',
      referenceFilename: 'адреса для сравнения.xlsx',
      referenceAddressColumn: 'новый адрес',
      referenceTotalColumns: 1,
      canAttachServerDb: true,
      serverDbAttached: true,
      serverDbMatchedCount: 2,
      totalRows: 2,
      sourceColumns: initialSchema.sourceColumns,
      resultColumns: initialSchema.resultColumns,
      referenceColumns: [
        ExportColumnMeta(
          key: 'ID дома',
          label: 'ID дома',
          samples: ['512'],
          isIdentifier: true,
        ),
        ExportColumnMeta(
          key: 'Котельная',
          label: 'Котельная',
          samples: ['Котельная №5'],
          isIdentifier: true,
        ),
      ],
      previewRows: [
        ExportPreviewRow(
          rowIndex: 0,
          effectiveStatus: 'AUTO',
          sourceValues: {
            'Код': '1',
            'Абонент': 'Иванов',
            'Адрес': 'ул. Керимова 33',
          },
          resultValues: {
            'matched_address': 'ул. Керимова 33',
            'status': 'Автоматически',
          },
          referenceValues: {
            'ID дома': '512',
            'Котельная': 'Котельная №5',
          },
        ),
      ],
    );

    final fakeSvc = _FakeAddressMatcherService(
      sessions: const [session],
      exportSchemaOverride: initialSchema,
      attachedSchemaOverride: enrichedSchema,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          addressMatcherServiceProvider.overrideWithValue(fakeSvc),
          secureStorageServiceProvider
              .overrideWithValue(_InMemorySecureStorage()),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const AddressCompareScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final sessTile = find.text('сравнение.xlsx → адреса для сравнения.xlsx');
    await tester.ensureVisible(sessTile);
    await tester.pumpAndSettle();
    await tester.tap(sessTile);
    await tester.pumpAndSettle();

    await tester.tap(find.text('3. Скачать отчёт'));
    await tester.pumpAndSettle();

    // 1. Секция эталона ВИДНА, счётчик честный, объясняет про 1 столбец, пресет = Стандартный (0 ID)
    expect(find.byKey(const ValueKey('export_reference_section')), findsOneWidget);
    expect(find.text('Поля из файла «адреса для сравнения.xlsx»'), findsOneWidget);
    expect(find.text('Выбрано 0 из 0 доступных'), findsOneWidget);
    expect(find.text('0 ID'), findsOneWidget);
    expect(
      find.textContaining(
        'В файле «адреса для сравнения.xlsx» только 1 столбец («новый адрес»), других столбцов в нём нет',
      ),
      findsOneWidget,
    );

    // Быстрый выбор столбцов 1-го файла (3 колонки) виден прямо под блоком эталона
    expect(find.text('Из вашего файла: выбрано 3 из 3'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('export_source_quick_toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('export_src_chip_Абонент')), findsOneWidget);

    // 2. Клик в 1 клик по «Подтянуть ID и данные из базы сервера» -> появляются ID дома и Котельная!
    final attachBtn = find.byKey(const ValueKey('export_attach_server_db_btn'));
    await tester.ensureVisible(attachBtn);
    await tester.pumpAndSettle();
    await tester.tap(attachBtn);
    await tester.pumpAndSettle();

    expect(fakeSvc.attachServerDbCalls, ['sess-1col-ref']);
    expect(find.text('Выбрано 2 из 2 доступных'), findsOneWidget);
    expect(find.text('2 ID'), findsOneWidget);
    expect(find.byKey(const ValueKey('export_ref_chip_ID дома')), findsOneWidget);
    expect(find.text('512'), findsWidgets);
    expect(find.text('Котельная №5'), findsWidgets);
    expect(
      find.text('Столбцов в файле: 7 · Строк: 2 из 2'),
      findsOneWidget,
    );
  });

  testWidgets(
    'Режим сравнения «Дома / Квартиры»: переключение показывает колонку квартиры, передаёт match_mode=apartments и рисует чип «Квартира»',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final fakeSvc = _FakeAddressMatcherService(
        sessions: [
          MatcherSessionInfo(
            sessionId: 'sess-apt-hist',
            status: 'completed',
            stage: 'done',
            progressCurrent: 50,
            progressTotal: 50,
            message: 'Готово',
            sourceMeta: const {'label': 'реестр.xls', 'match_mode': 'apartments'},
            referenceMeta: const {'label': 'бд еорд.xlsx'},
            config: const {'match_mode': 'apartments'},
            stats: const MatcherStats(total: 50, auto: 48, disputedRemaining: 2),
            createdAt: '2026-12-01T10:00:00Z',
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            addressMatcherServiceProvider.overrideWithValue(fakeSvc),
            secureStorageServiceProvider
                .overrideWithValue(_InMemorySecureStorage()),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: AddressCompareScreen(
              filePickerOverride: () async => PlatformFile(
                name: 'reestr.xls',
                size: 128,
                bytes: Uint8List.fromList(const [1, 2, 3]),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // По умолчанию выбран режим «Дома», а в недавних проверках виден бейдж «Квартиры»
      expect(find.byKey(const ValueKey('match_mode_selector')), findsOneWidget);
      expect(find.text('Дома (улица + дом)'), findsOneWidget);
      expect(find.text('Квартиры (дом + кв.)'), findsOneWidget);
      expect(find.text('Квартиры'), findsOneWidget);

      // Загружаем файл с колонками Адрес + Помещение + Полный адрес
      await tester.tap(find.text('Выбрать .xlsx / .csv').first);
      await tester.pumpAndSettle();
      // В режиме «Дома» колонка квартиры скрыта
      expect(find.text('Колонка с номером квартиры'), findsNothing);

      // Переключаем на «Квартиры (дом + кв.)» -> появляется выбор колонки квартиры (автовыбрана «Помещение»)
      await tester.tap(find.text('Квартиры (дом + кв.)'));
      await tester.pumpAndSettle();
      expect(find.text('Колонка с номером квартиры'), findsOneWidget);
      expect(find.text('Помещение'), findsWidgets);

      // Запускаем сравнение -> на бэкенд уходит match_mode='apartments' и apartment_column='Помещение'
      final startBtn = find.byKey(const ValueKey('start_comparison_btn'));
      await tester.ensureVisible(startBtn);
      await tester.pumpAndSettle();
      await tester.tap(startBtn);
      await tester.pumpAndSettle();

      expect(fakeSvc.startCalls.length, 1);
      expect(fakeSvc.startCalls.first['config']['match_mode'], 'apartments');
      expect(fakeSvc.startCalls.first['source']['apartment_column'], 'Помещение');

      // StructuralDiffChips рисует чип «Квартира» при наличии ключа 'apartment'
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: const Scaffold(
            body: StructuralDiffChips(
              structDiffs: {
                'street': 'match',
                'house': 'match',
                'sub_code': 'match',
                'apartment': 'warn',
                'street_kind': 'match',
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Квартира'), findsOneWidget);
    },
  );

  testWidgets(
    'Недавняя проверка по домам: кнопка «Изменить на поквартирный» на Шаге 1 и переключение режима на Шаге 2',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final fakeSvc = _FakeAddressMatcherService(
        sessions: [
          MatcherSessionInfo(
            sessionId: 'sess-house-old',
            status: 'completed',
            stage: 'done',
            progressCurrent: 8599,
            progressTotal: 8599,
            message: 'Готово',
            sourceMeta: const {'label': 'реестр на 23.11.2026.XLS'},
            referenceMeta: const {'label': 'бд еорд.xlsx'},
            config: const {'match_mode': 'houses'},
            stats: const MatcherStats(
              total: 8599,
              auto: 7,
              disputedInitial: 6118,
              disputedRemaining: 6118,
              notFound: 2474,
            ),
            createdAt: '2026-12-01T06:16:00Z',
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            addressMatcherServiceProvider.overrideWithValue(fakeSvc),
            secureStorageServiceProvider
                .overrideWithValue(_InMemorySecureStorage()),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const AddressCompareScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // В «Недавних проверках» виден бейдж «Дома» и кнопка «Изменить на поквартирный»
      final rerunBtn = find.byKey(const ValueKey('rerun_mode_sess-house-old'));
      await tester.ensureVisible(rerunBtn);
      await tester.pumpAndSettle();
      expect(find.text('Дома'), findsOneWidget);
      expect(rerunBtn, findsOneWidget);

      // Клик перезапускает проверку в поквартирном режиме и открывает Шаг 2
      await tester.tap(rerunBtn);
      await tester.pumpAndSettle();

      expect(fakeSvc.rerunCalls.length, 1);
      expect(fakeSvc.rerunCalls.first, {
        'session_id': 'sess-house-old',
        'match_mode': 'apartments',
      });
      expect(find.byKey(const ValueKey('step2_match_mode_bar')), findsOneWidget);
      expect(
        find.text('Режим поиска: По квартирам (дом + кв.)'),
        findsOneWidget,
      );

      // На Шаге 2 можно переключить обратно на поиск по домам
      final step2SwitchBtn =
          find.byKey(const ValueKey('step2_switch_match_mode_btn'));
      expect(step2SwitchBtn, findsOneWidget);
      await tester.tap(step2SwitchBtn);
      await tester.pumpAndSettle();

      expect(fakeSvc.rerunCalls.length, 2);
      expect(fakeSvc.rerunCalls[1], {
        'session_id': 'sess-rerun-apartments',
        'match_mode': 'houses',
      });
      expect(
        find.text('Режим поиска: По домам (улица + дом)'),
        findsOneWidget,
      );
    },
  );
}

class _NoExportPermNotifier extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
        isLoaded: true,
        isAdmin: false,
        permissions: {
          PermissionKey.savedLocationRead: true,
          PermissionKey.dataExport: false,
        },
      );
}
