import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/address_matcher_models.dart';
import 'package:teploservice_flutter/models/api_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/models/user_role.dart';
import 'package:teploservice_flutter/providers/pending_count_provider.dart';
import 'package:teploservice_flutter/providers/theme_provider.dart';
import 'package:teploservice_flutter/screens/address_compare_screen.dart';
import 'package:teploservice_flutter/screens/settings_screen.dart';
import 'package:teploservice_flutter/services/address_matcher_service.dart';
import 'package:teploservice_flutter/services/auth_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';
import 'package:teploservice_flutter/widgets/address_matcher_widgets.dart';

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

  @override
  Future<void> clearAddressMatcherCredentials() async {
    saved = const AddressMatcherApiCredentials();
  }
}

class _FakeAddressMatcherService extends AddressMatcherService {
  final List<MatcherSessionInfo> sessions;
  final List<MatcherRowItem> moderationItems;
  final List<String> decisionCalls = [];
  final List<Map<String, String?>> llmTestCalls = [];

  _FakeAddressMatcherService({
    this.sessions = const [],
    this.moderationItems = const [],
  }) : super(Dio());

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
  }) async =>
      MatcherItemsPage(
        total: moderationItems.length,
        offset: offset,
        limit: limit,
        items: moderationItems,
        streetGroups: const [],
      );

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
        'total': moderationItems.length,
        'disputed': 0,
        'disputed_initial': moderationItems.length,
        'disputed_remaining': 0,
        'manual': 1,
        'can_undo': true,
      },
    };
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
  }) async =>
      const ServerDbPreview(
        label: 'База адресов сервера (все дома)',
        totalCount: 120,
        columns: ['Адрес', 'ФИАС GUID', 'ID дома'],
        previewRows: [
          {'Адрес': 'ул. Абдулхамида Юсупова 4', 'ФИАС GUID': '', 'ID дома': 1},
        ],
      );
}

void main() {
  testWidgets('Настройки содержат кнопку «Сравнение адресов» и находят её в поиске',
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

  testWidgets('AddressCompareScreen поддерживает 2 файла, базу сервера и обмен местами',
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
    expect(find.text('Файл ↔ База сервера'), findsOneWidget);
    expect(find.text('Два внешних файла'), findsOneWidget);
    expect(find.text('Файлы из папки Шаблоны'), findsOneWidget);
    expect(find.text('Поменять местами'), findsOneWidget);
    expect(find.textContaining('Найдено на сервере: 120 домов'), findsOneWidget);

    // Проверяем переключение на «Два внешних файла»
    await tester.tap(find.text('Два внешних файла'));
    await tester.pumpAndSettle();
    expect(find.text('Выбрать .xlsx / .csv'), findsNWidgets(2));
  });

  testWidgets(
      'Phase 2 widgets: LlmRelationChip, StructuralDiffChips, AddressDiffText, ScoreHistogramBar',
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

    expect(find.text('LLM: Другой корпус / литера'), findsOneWidget);
    expect(find.text('Улица'), findsOneWidget);
    expect(find.text('Дом'), findsOneWidget);
    expect(find.text('Корп/Лит'), findsOneWidget);
    expect(find.text('Тип'), findsOneWidget);
    expect(find.byType(RichText), findsWidgets);
    expect(find.text('Распределение уверенности по строкам'), findsOneWidget);
    expect(find.text('95-100'), findsOneWidget);
    expect(find.text('40'), findsOneWidget);
  });

  testWidgets(
      'QuickEditRowPanel поддерживает все 5 действий Full Override (Top-5, поиск, CUSTOM_TEXT, requery, сброс)',
      (tester) async {
    tester.view.physicalSize = const Size(500, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final actionsLog = <String>[];
    String? lastRequery;

    const item = MatcherRowItem(
      rowIndex: 4,
      rawAddress: 'Гадждиева 15 корп 2А',
      parsed: {},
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
              onSaveAction: ({
                required String action,
                int? refIndex,
                String? customText,
                String? comment,
                bool applyToStreet = false,
              }) async {
                actionsLog.add(
                    '$action|ref=$refIndex|txt=$customText|street=$applyToStreet');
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

    // 1. Выбор кандидата (✓) и Всю улицу (✓✓)
    await tester.tap(find.text('Выбрать (✓)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Всю улицу (✓✓)'));
    await tester.pumpAndSettle();

    // 2. Перепоиск (requery)
    await tester.tap(find.text('Переискать'));
    await tester.pumpAndSettle();

    // 3. Свободный текст (CUSTOM_TEXT)
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();

    // 4. Не найдено и Сбросить к авто
    await tester.tap(find.text('Не найдено'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сбросить к авто'));
    await tester.pumpAndSettle();

    expect(lastRequery, 'Гадждиева 15 корп 2А');
    expect(
      actionsLog,
      containsAllInOrder([
        'PICK_CANDIDATE|ref=10|txt=null|street=false',
        'PICK_CANDIDATE|ref=10|txt=null|street=true',
        'CUSTOM_TEXT|ref=null|txt=ул. Гаджиева 15 к.2|street=false',
        'MARK_NOT_FOUND|ref=null|txt=null|street=false',
        'RESET_AUTO|ref=null|txt=null|street=false',
      ]),
    );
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
      moderationItems: const [disputedItem],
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

    // Открываем недавнюю сессию и переходим на вкладку «Проверка»
    final verticalScroll = find.byWidgetPredicate(
      (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
    );
    await tester.scrollUntilVisible(
      find.text('src.xlsx → ref.xlsx'),
      400,
      scrollable: verticalScroll.first,
    );
    await tester.tap(find.text('src.xlsx → ref.xlsx'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Проверка'));
    await tester.pumpAndSettle();

    // Ставим фокус в TextField живого поиска по эталону
    final refSearchField = find.widgetWithText(
      TextField,
      'Введите улицу или номер дома...',
    );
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

    // Кликаем по заголовку карточки (вне TextField) — фокус возвращается экрану модерации
    await tester.tap(find.text('Лучшие кандидаты из эталона'));
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
    await tester.pumpAndSettle();

    // Вне TextField нажатие «1» корректно выбирает 1-го кандидата!
    expect(fakeSvc.decisionCalls, ['0:select:11']);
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

  testWidgets(
      'Ключи DaData сохраняются в SecureStorage устройства с очисткой префиксов и подгружаются повторно',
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

    // Включаем тумблер DaData — секция ключей должна раскрыться автоматически
    final dadataToggle = find.text('Использовать DaData (опционально)');
    await tester.ensureVisible(dadataToggle);
    await tester.pumpAndSettle();
    await tester.tap(dadataToggle);
    await tester.pumpAndSettle();

    final saveBtn = find.text('Сохранить ключи');
    await tester.ensureVisible(saveBtn);
    await tester.pumpAndSettle();

    // Вводим ключи даже с префиксами ENV — они должны аккуратно очиститься
    final tokenField = find.widgetWithText(
      TextField,
      'DaData API Token (API-ключ)',
    );
    final secretField = find.widgetWithText(
      TextField,
      'DaData Secret Key (Секретный ключ)',
    );
    await tester.ensureVisible(tokenField);
    await tester.pumpAndSettle();
    await tester.enterText(
      tokenField,
      'ADDRESS_MATCHER_DADATA_API_KEY=demo-api-key-123',
    );
    await tester.enterText(
      secretField,
      'ADDRESS_MATCHER_DADATA_SECRET_KEY=demo-secret-key-456',
    );
    await tester.ensureVisible(saveBtn);
    await tester.pumpAndSettle();
    await tester.tap(saveBtn);
    await tester.pumpAndSettle();

    expect(memStorage.saved.dadataApiKey, 'demo-api-key-123');
    expect(memStorage.saved.dadataSecretKey, 'demo-secret-key-456');
    expect(find.text('Ключи сохранены'), findsOneWidget);

    // Повторное открытие экрана автоматически подгружает сохранённые ключи
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          addressMatcherServiceProvider
              .overrideWithValue(_FakeAddressMatcherService()),
          secureStorageServiceProvider.overrideWithValue(memStorage),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const AddressCompareScreen(key: ValueKey('reloaded')),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final header =
        find.text('Ключи DaData и LLM (сохраняются на устройстве)');
    await tester.ensureVisible(header);
    await tester.pumpAndSettle();
    expect(find.text('Ключи сохранены'), findsOneWidget);

    await tester.tap(header);
    await tester.pumpAndSettle();
    await tester.ensureVisible(tokenField);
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
      'LLM ключ сохраняется в SecureStorage, подгружается повторно, проверяется и удаляется',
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

    // Включаем LLM — секция настроек раскрывается
    final llmToggle = find.text('Использовать LLM для спорных строк');
    await tester.ensureVisible(llmToggle);
    await tester.pumpAndSettle();
    await tester.tap(llmToggle);
    await tester.pumpAndSettle();

    final urlField = find.widgetWithText(TextField, 'URL сервера LLM');
    final keyField = find.widgetWithText(TextField, 'API-ключ LLM');
    final modelField = find.widgetWithText(TextField, 'Модель LLM');
    await tester.ensureVisible(urlField);
    await tester.pumpAndSettle();

    // Подставлен дефолт с бэкенда
    expect(
      tester.widget<TextField>(urlField).controller?.text,
      'http://127.0.0.1:11435/ollama/v1',
    );
    expect(
      tester.widget<TextField>(modelField).controller?.text,
      'qwen2.5:7b',
    );

    // Вводим ключ (с префиксом ENV) и сохраняем
    await tester.enterText(
      keyField,
      'ADDRESS_MATCHER_LLM_API_KEY=sk-ollama-valid-key',
    );
    final saveKeyBtn = find.text('Сохранить ключ');
    await tester.ensureVisible(saveKeyBtn);
    await tester.pumpAndSettle();
    await tester.tap(saveKeyBtn);
    await tester.pumpAndSettle();

    expect(memStorage.saved.llmApiKey, 'sk-ollama-valid-key');
    expect(
      find.text('Ключ сохранён в защищённом хранилище устройства'),
      findsOneWidget,
    );

    // Проверяем подключение к LLM и выбор модели из списка доступных
    final testBtn = find.text('Проверить подключение');
    await tester.ensureVisible(testBtn);
    await tester.pumpAndSettle();
    await tester.tap(testBtn);
    await tester.pumpAndSettle();

    expect(fakeSvc.llmTestCalls.length, 1);
    expect(fakeSvc.llmTestCalls.first['key'], 'sk-ollama-valid-key');
    expect(find.textContaining('Подключение успешно'), findsOneWidget);
    expect(find.text('qwen2.5:3b'), findsOneWidget);

    await tester.tap(find.text('qwen2.5:3b'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(modelField).controller?.text,
      'qwen2.5:3b',
    );

    // Повторное открытие экрана подгружает ключ из SecureStorage
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          addressMatcherServiceProvider.overrideWithValue(fakeSvc),
          secureStorageServiceProvider.overrideWithValue(memStorage),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const AddressCompareScreen(key: ValueKey('llm_reloaded')),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final header = find.text('Ключи DaData и LLM (сохраняются на устройстве)');
    await tester.ensureVisible(header);
    await tester.pumpAndSettle();
    await tester.tap(header);
    await tester.pumpAndSettle();
    await tester.ensureVisible(keyField);
    await tester.pumpAndSettle();

    expect(
      tester.widget<TextField>(keyField).controller?.text,
      'sk-ollama-valid-key',
    );
    expect(
      find.text('Ключ сохранён в защищённом хранилище устройства'),
      findsOneWidget,
    );

    // Удаление ключа полностью стирает его с устройства
    final delBtn = find.text('Удалить ключ');
    await tester.ensureVisible(delBtn);
    await tester.pumpAndSettle();
    await tester.tap(delBtn);
    await tester.pumpAndSettle();

    expect(memStorage.saved.llmApiKey, isEmpty);
    expect(tester.widget<TextField>(keyField).controller?.text, isEmpty);
  });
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
