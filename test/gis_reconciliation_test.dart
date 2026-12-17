import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/address_matcher_models.dart';
import 'package:teploservice_flutter/screens/address_compare_screen.dart';
import 'package:teploservice_flutter/screens/gis_transfer_screen.dart';
import 'package:teploservice_flutter/services/address_matcher_service.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';

class _EmptyJsonAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (requestStream != null) {
      await requestStream.drain<void>();
    }
    final isList = options.path.contains('boiler-houses');
    return ResponseBody.fromBytes(
      utf8.encode(isList ? '[]' : '{}'),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _MemSecureStorage extends SecureStorageService {
  final bool grantAiConsent;
  _MemSecureStorage({this.grantAiConsent = false});

  @override
  Future<AddressMatcherApiCredentials> getAddressMatcherCredentials() async =>
      const AddressMatcherApiCredentials();

  @override
  Future<bool> getAiDataConsent(String provider) async => grantAiConsent;
}

class _GisReconcileFakeService extends AddressMatcherService {
  _GisReconcileFakeService() : super(Dio());

  final MatcherSessionInfo _accSession = MatcherSessionInfo.fromJson({
    'session_id': 'gis-acc-1',
    'status': 'completed',
    'stage': 'done',
    'progress_current': 2,
    'progress_total': 2,
    'message': 'Сверка лицевых счетов завершена',
    'source_meta': {
      'origin': 'gis_portal_bundle',
      'entity_type': 'accounts',
      'label': 'ГИС ЖКХ: Лицевые счета (26.11 00:10)',
    },
    'reference_meta': {
      'source_type': 'server_accounts',
      'entity_type': 'accounts',
      'label': 'База сервера: Лицевые счета',
    },
    'config': {'auto_threshold': 95, 'review_threshold': 60, 'min_margin': 8},
    'stats': {
      'total': 2,
      'auto': 1,
      'auto_imperfect': 1,
      'disputed': 0,
      'disputed_initial': 0,
      'disputed_remaining': 0,
      'manual': 0,
      'custom_text': 0,
      'not_found': 1,
      'no_address_data': 0,
      'skipped': 0,
      'reference_total': 2,
      'unmatched_reference': 1,
      'collision_refs_count': 0,
      'collision_rows_count': 0,
      'can_undo': false,
      'can_redo': false,
      'score_histogram': [],
    },
    'created_at': '2026-11-26T00:10:00Z',
  });

  @override
  Future<MatcherTemplatesSummary> getTemplatesAndServerSummary() async =>
      const MatcherTemplatesSummary(
        templatesAvailable: false,
        referenceTemplateAvailable: false,
        compareTemplateAvailable: false,
        serverDb: ServerDbSummary(
          totalLocations: 10,
          unlinkedLocations: 0,
          linkedLocations: 10,
          totalAccounts: 25,
          boilerHouses: [],
        ),
      );

  @override
  Future<List<MatcherSessionInfo>> listSessions({int limit = 15}) async =>
      [_accSession];

  @override
  Future<MatcherSessionInfo> getSessionStatus(String sessionId) async =>
      _accSession;

  @override
  Future<MatcherRulesData> getRules() async => const MatcherRulesData(
        defaultAbbreviations: {},
        customAbbreviations: [],
        streetRules: [],
      );

  final List<String> startedScopes = [];

  @override
  Future<Map<String, dynamic>> getLlmStatus() async => const {
        'server_configured': true,
        'default_base_url': 'https://standart.teploservis05.ru/ollama/v1',
        'default_model': 'qwen2.5:7b',
      };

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
    final total = scope == 'below_100' ? 4 : 0;
    return EnrichmentEstimate(
      provider: provider,
      scope: scope,
      grayZoneTotal: total,
      cachedCount: 0,
      uncachedCount: total,
      batchSize: 5,
      estimatedRequests: total > 0 ? 1 : 0,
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
    startedScopes.add('$provider:$scope');
  }

  @override
  Future<ServerDbPreview> previewServerDb({
    String scope = 'all',
    int? boilerHouseId,
    String entity = 'houses',
  }) async =>
      ServerDbPreview(
        label: entity == 'accounts'
            ? 'База сервера: Лицевые счета'
            : 'База адресов сервера',
        totalCount: entity == 'accounts' ? 25 : 10,
        columns: const ['Адрес'],
        previewRows: const [],
      );

  @override
  Future<MatcherItemsPage> getItems({
    required String sessionId,
    String status = 'all',
    String query = '',
    int offset = 0,
    int limit = 50,
    bool groupByStreet = false,
  }) async {
    final items = [
      MatcherRowItem.fromJson({
        'row_index': 0,
        'raw_address': 'ЛС 1001 · ул. Ленина, 10, кв. 1',
        'original_row': {
          'Адрес': 'ул. Ленина, 10, кв. 1',
          'Номер ЛС': '1001',
          'ЕЛС': '30ELS001',
          'ИЖКУ': '30JKU001-01',
          'ФИО': 'Алиев М.А.',
        },
        'parsed': {},
        'top_candidates': [],
        'margin': 100,
        'auto_blocked': false,
        'computed_status': 'AUTO',
        'effective_status': 'AUTO',
        'effective_ref_index': 0,
        'effective_ref_raw': 'ЛС 1001 · ул. Ленина, 10, кв. 1 · Алиев М.А.',
        'confidence': 100,
        'method': 'exact',
        'reason': 'Совпадение по номеру ЛС',
        'collision_count': 1,
      }),
      MatcherRowItem.fromJson({
        'row_index': 1,
        'raw_address': 'ЛС 9999 · ул. Новая, 5, кв. 3',
        'original_row': {
          'Адрес': 'ул. Новая, 5, кв. 3',
          'Номер ЛС': '9999',
          'ЕЛС': '30ELS999',
          'ИЖКУ': '30JKU999-01',
        },
        'parsed': {},
        'top_candidates': [],
        'margin': 0,
        'auto_blocked': false,
        'computed_status': 'NOT_FOUND',
        'effective_status': 'NOT_FOUND',
        'confidence': 0,
        'method': 'none',
        'reason': 'Лицевой счёт есть в ГИС ЖКХ, но отсутствует в базе',
        'collision_count': 0,
      }),
    ];
    final filtered = status == 'all'
        ? items
        : items.where((e) => e.effectiveStatus == status).toList();
    return MatcherItemsPage(
      total: filtered.length,
      offset: offset,
      limit: limit,
      items: filtered,
    );
  }

  @override
  Future<MatcherUnmatchedReferencePage> getUnmatchedReference({
    required String sessionId,
    String query = '',
    int offset = 0,
    int limit = 50,
  }) async {
    return MatcherUnmatchedReferencePage.fromJson({
      'total': 1,
      'offset': offset,
      'limit': limit,
      'items': [
        {
          'ref_index': 1,
          'raw_address': 'ЛС DB-777 · ул. Садовая, 8, кв. 12 · Омаров Т.',
          'extra_fields': {
            'Адрес': 'ул. Садовая, 8, кв. 12',
            'Номер ЛС': 'DB-777',
            'ФИО': 'Омаров Т.',
          },
          'meta': {'account_id': 77},
        },
      ],
    });
  }

  @override
  Future<ExportSchemaData> getExportSchema(String sessionId) async =>
      ExportSchemaData.fromJson({
        'session_id': sessionId,
        'source_label': 'ГИС ЖКХ: Лицевые счета',
        'reference_source_type': 'server_db',
        'reference_source_label': 'Из базы лицевых счетов сервера',
        'total_rows': 2,
        'reference_total': 2,
        'unmatched_reference': 1,
        'source_columns': [
          {'key': 'Адрес', 'label': 'Адрес', 'samples': ['ул. Ленина, 10, кв. 1']},
          {'key': 'Номер ЛС', 'label': 'Номер ЛС', 'samples': ['1001']},
        ],
        'result_columns': [
          {'key': 'matched_address', 'label': 'Сопоставленный адрес'},
          {'key': 'status', 'label': 'Статус'},
        ],
        'reference_columns': [
          {'key': 'ID ЛС', 'label': 'ID ЛС', 'is_identifier': true},
        ],
        'preview_rows': [],
      });
}

void main() {
  test('Модели двусторонней сверки ГИС ЖКХ парсят unmatched_reference и флаги', () {
    final stats = MatcherStats.fromJson({
      'total': 10,
      'auto': 7,
      'not_found': 3,
      'reference_total': 12,
      'unmatched_reference': 5,
    });
    expect(stats.referenceTotal, 12);
    expect(stats.unmatchedReference, 5);

    final payload = const ExportConfigPayload(
      sourceColumns: ['Адрес'],
      resultColumns: ['status'],
      referenceColumns: ['ID ЛС'],
      includeUnmatchedReference: true,
    ).toJson();
    expect(payload['include_unmatched_reference'], isTrue);
  });

  testWidgets('GisTransferScreen содержит обе кнопки: перенос+сверка и только сверка без изменения БД',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final mockDio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
      ..httpClientAdapter = _EmptyJsonAdapter();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(mockDio),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const GisTransferScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('gis_transfer_run_btn')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('gis_transfer_reconcile_only_btn')),
      findsOneWidget,
    );
    expect(find.text('Выполнить перенос и сверку'), findsOneWidget);
    expect(
      find.text('Только сверить с базой (без изменения БД)'),
      findsOneWidget,
    );
  });

  testWidgets('AddressCompareScreen(initialSessionId) открывает ГИС-сверку ЛС, вкладку «Нет в ГИС» и переключатель листа Excel',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 960);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          addressMatcherServiceProvider
              .overrideWithValue(_GisReconcileFakeService()),
          secureStorageServiceProvider.overrideWithValue(_MemSecureStorage()),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const AddressCompareScreen(initialSessionId: 'gis-acc-1'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Автоматически открылся Шаг 2 для сессии ГИС-ЛС
    expect(find.text('Нет в Базе (1)'), findsOneWidget);
    expect(find.text('Нет в ГИС (1)'), findsOneWidget);
    expect(find.textContaining('30ELS001'), findsOneWidget);

    // Переключаемся на вкладку «Нет в ГИС (1)»
    await tester.tap(find.text('Нет в ГИС (1)'));
    await tester.pumpAndSettle();

    expect(find.textContaining('DB-777'), findsWidgets);
    expect(find.text('Привязать к ГИС'), findsOneWidget);

    // Переходим на Шаг 3 («Скачать отчёт»)
    await tester.tap(find.text('3. Скачать отчёт'));
    await tester.pumpAndSettle();

    expect(find.text('Нет в ГИС (только в Базе)'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('export_include_unmatched_ref_switch')),
      findsOneWidget,
    );
  });

  testWidgets(
      'Кнопка ИИ видна при 0 спорных, если есть < 100%, и запускает проверку с scope=below_100',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 960);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final fakeSvc = _GisReconcileFakeService();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          addressMatcherServiceProvider.overrideWithValue(fakeSvc),
          secureStorageServiceProvider
              .overrideWithValue(_MemSecureStorage(grantAiConsent: true)),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const AddressCompareScreen(initialSessionId: 'gis-acc-1'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // disputedRemaining == 0, но autoImperfect == 1 -> кнопка проверки < 100% доступна!
    expect(find.byKey(const ValueKey('open_ai_dadata_btn')), findsOneWidget);
    expect(
      find.text('Проверить < 100% через ИИ / DaData (1)'),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('open_ai_dadata_btn')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('enrich_scope_disputed')), findsOneWidget);
    expect(find.byKey(const ValueKey('enrich_scope_below_100')), findsOneWidget);
    expect(find.text('Строк без 100% совпадения к проверке: 4'), findsOneWidget);

    await tester.tap(find.text('Запустить проверку'));
    await tester.pumpAndSettle();

    expect(fakeSvc.startedScopes, ['llm:below_100']);
  });
}
