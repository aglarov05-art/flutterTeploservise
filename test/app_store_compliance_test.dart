import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/address_matcher_models.dart';
import 'package:teploservice_flutter/providers/auth_providers.dart';
import 'package:teploservice_flutter/screens/account_deletion_screen.dart';
import 'package:teploservice_flutter/screens/hidden_users_screen.dart';
import 'package:teploservice_flutter/screens/legal_info_screen.dart';
import 'package:teploservice_flutter/screens/login_screen.dart';
import 'package:teploservice_flutter/services/chat_hidden_users_service.dart';
import 'package:teploservice_flutter/services/comment_service.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/services/server_manager.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/utils/app_legal_config.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';
import 'package:teploservice_flutter/utils/media_permission_helper.dart';
import 'package:teploservice_flutter/widgets/address_matcher_setup_widgets.dart';
import 'package:teploservice_flutter/widgets/ai_data_consent_dialog.dart';
import 'package:teploservice_flutter/widgets/chat_report_dialog.dart';
import 'package:teploservice_flutter/widgets/websocket_diagnostics_sheet.dart';

class _FakeDeleteUserService extends UserService {
  String? capturedPassword;
  String? capturedReason;
  Object? errorToThrow;

  _FakeDeleteUserService() : super(Dio());

  @override
  Future<void> deleteMyAccount({
    required String password,
    String? reason,
  }) async {
    capturedPassword = password;
    capturedReason = reason;
    if (errorToThrow != null) {
      throw errorToThrow!;
    }
  }
}

class _FakeSecureStorageService extends SecureStorageService {
  bool clearedConsents = false;

  @override
  Future<void> clearAiDataConsents() async {
    clearedConsents = true;
  }
}

class _FakeAuthNotifier extends Auth {
  bool logoutCalled = false;

  @override
  AuthState build() => AuthState(status: AuthStatus.authenticated);

  @override
  Future<void> logout({bool clearOfflineVault = false}) async {
    logoutCalled = true;
    state = AuthState(status: AuthStatus.unauthenticated);
  }
}

Future<ServerManagerNotifier> _makeFakeServerManager() async {
  final store = <String, String>{};
  final sm = ServerManagerNotifier(
    read: (k) async => store[k],
    write: (k, v) async => store[k] = v,
    onServerSwitch: () async {},
  );
  await sm.addServer('УК Тест', 'https://standart.teploservis05.ru/api/v1');
  return sm;
}

class _CapturingDioAdapter implements HttpClientAdapter {
  RequestOptions? lastRequest;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    lastRequest = options;
    return ResponseBody.fromString(
      '{"status":"reported","incident_id":10,"comment_id":55}',
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('App Store 5.1.2(i) — AI / DaData explicit consent', () {
    testWidgets('shows data scope, destination and allows declining',
        (tester) async {
      bool? consentResult;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () async {
                    consentResult = await showAiDataConsentDialog(
                      context,
                      provider: 'llm',
                      endpointDisplay: 'https://standart.teploservis05.ru/ollama/v1',
                      modelName: 'qwen2.5:7b',
                    );
                  },
                  child: const Text('Ask'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Ask'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('ai_data_consent_dialog')), findsOneWidget);
      expect(find.textContaining('Только текст спорных адресов'), findsOneWidget);
      expect(
        find.textContaining('https://standart.teploservis05.ru/ollama/v1'),
        findsOneWidget,
      );
      expect(find.textContaining('локальная сверка'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('ai_consent_decline_btn')));
      await tester.pumpAndSettle();

      expect(consentResult, isFalse);
    });

    testWidgets('returns true when user explicitly taps Разрешить',
        (tester) async {
      bool? consentResult;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () async {
                    consentResult = await showAiDataConsentDialog(
                      context,
                      provider: 'dadata',
                      endpointDisplay: '',
                    );
                  },
                  child: const Text('AskDaData'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('AskDaData'));
      await tester.pumpAndSettle();

      expect(find.textContaining('DaData API'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('ai_consent_allow_btn')));
      await tester.pumpAndSettle();

      expect(consentResult, isTrue);
    });

    testWidgets(
        'AlgorithmSettingsSheet hides 127.0.0.1 chip on iOS and allows revoking AI consent',
        (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      String? revokedProvider;

      final dadataKeyCtrl = TextEditingController();
      final dadataSecretCtrl = TextEditingController();
      final maxCallsCtrl = TextEditingController(text: '200');
      final llmUrlCtrl = TextEditingController(
        text: 'https://standart.teploservis05.ru/ollama/v1',
      );
      final llmModelCtrl = TextEditingController(text: 'qwen2.5:7b');
      final llmKeyCtrl = TextEditingController();

      addTearDown(() {
        dadataKeyCtrl.dispose();
        dadataSecretCtrl.dispose();
        maxCallsCtrl.dispose();
        llmUrlCtrl.dispose();
        llmModelCtrl.dispose();
        llmKeyCtrl.dispose();
      });

      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            home: Scaffold(
              body: AlgorithmSettingsSheet(
                dadataKeyCtrl: dadataKeyCtrl,
                dadataSecretCtrl: dadataSecretCtrl,
                maxCallsCtrl: maxCallsCtrl,
                dadataMode: 'clean',
                onDaDataModeChanged: (_) {},
                useDadata: false,
                onUseDaDataChanged: (_) {},
                dadataKeysSavedLocally: false,
                hasUnsavedDaDataChanges: false,
                testingDaData: false,
                dadataTestOk: null,
                dadataTestMessage: null,
                onSaveDaData: () async {},
                onTestDaData: () async {},
                onDeleteDaData: () async {},
                llmUrlCtrl: llmUrlCtrl,
                llmModelCtrl: llmModelCtrl,
                llmKeyCtrl: llmKeyCtrl,
                useLlm: true,
                onUseLlmChanged: (_) {},
                llmKeySavedLocally: false,
                llmServerConfigured: true,
                hasUnsavedLlmChanges: false,
                testingLlm: false,
                llmTestOk: null,
                llmTestMessage: null,
                llmAvailableModels: const [],
                onSaveLlm: () async {},
                onTestLlm: () async {},
                onDeleteLlm: () async {},
                llmConsentGranted: true,
                dadataConsentGranted: false,
                onRevokeAiConsent: (provider) async {
                  revokedProvider = provider;
                },
                useLearnedRules: true,
                onUseLearnedRulesChanged: (_) {},
                rulesData: const MatcherRulesData(
                  defaultAbbreviations: {},
                  customAbbreviations: [],
                  streetRules: [],
                ),
                loadingRules: false,
                onReloadRules: () async {},
                onAddAbbreviation: (_, _) async {},
                onDeleteAbbreviation: (_) async {},
                onDeleteStreetRule: (_) async {},
                onParentChanged: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // На iOS пресет с 127.0.0.1 должен быть скрыт (Guideline 2.5.5 / 2.5.19).
        expect(find.text('Локальная Ollama (127.0.0.1)'), findsNothing);

        // Кнопка отзыва согласия ИИ видна и работает.
        final revokeBtn = find.byKey(const ValueKey('revoke_llm_consent_btn'));
        await tester.scrollUntilVisible(
          revokeBtn,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(revokeBtn);
        await tester.pumpAndSettle();
        expect(revokeBtn, findsOneWidget);
        await tester.tap(revokeBtn, warnIfMissed: false);
        await tester.pumpAndSettle();

        expect(revokedProvider, equals('llm'));
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });

  group('App Store 1.5 & 5.1.1(i) — Privacy Policy & Support on LoginScreen', () {
    testWidgets('LoginScreen displays B2B note, Privacy and Support links',
        (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final fakeServerManager = await _makeFakeServerManager();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            serverManagerProvider.overrideWithValue(fakeServerManager),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const LoginScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text(AppLegalConfig.b2bAccessNote), findsOneWidget);
      final privacyLink = find.byKey(const ValueKey('login_privacy_link'));
      final termsLink = find.byKey(const ValueKey('login_terms_link'));
      final supportLink = find.byKey(const ValueKey('login_support_link'));
      expect(privacyLink, findsOneWidget);
      expect(termsLink, findsOneWidget);
      expect(supportLink, findsOneWidget);

      await tester.ensureVisible(privacyLink);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(privacyLink);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.byType(LegalInfoScreen), findsOneWidget);
      expect(
        find.textContaining('Мы не отслеживаем пользователей'),
        findsOneWidget,
      );
    });

    testWidgets('LoginScreen Terms of Use link opens EULA with zero-tolerance policy',
        (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final fakeServerManager = await _makeFakeServerManager();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            serverManagerProvider.overrideWithValue(fakeServerManager),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const LoginScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      final termsLink = find.byKey(const ValueKey('login_terms_link'));
      await tester.ensureVisible(termsLink);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(termsLink);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.byType(LegalInfoScreen), findsOneWidget);
      expect(find.textContaining('нулевой терпимости'), findsOneWidget);
    });
  });

  group('App Store 5.1.1(v) — Account Deletion screen', () {
    testWidgets('validates password and handles last active admin error',
        (tester) async {
      final fakeUsers = _FakeDeleteUserService()
        ..errorToThrow = DioException(
          requestOptions: RequestOptions(path: '/users/me/delete'),
          response: Response(
            requestOptions: RequestOptions(path: '/users/me/delete'),
            statusCode: 400,
            data: {
              'detail':
                  'Cannot delete the last active administrator of the organization',
            },
          ),
        );
      final fakeAuth = _FakeAuthNotifier();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            userServiceProvider.overrideWithValue(fakeUsers),
            authProvider.overrideWith(() => fakeAuth),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const AccountDeletionScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Пустой пароль -> валидационная ошибка
      final submitBtn = find.byKey(const ValueKey('delete_account_submit_btn'));
      await tester.ensureVisible(submitBtn);
      await tester.tap(submitBtn);
      await tester.pumpAndSettle();
      expect(find.textContaining('Введите текущий пароль'), findsOneWidget);

      // Вводим пароль и ставим чекбокс
      await tester.enterText(
        find.byKey(const ValueKey('delete_account_password_field')),
        'Secret123!',
      );
      final ackBox = find.byKey(const ValueKey('delete_account_ack_checkbox'));
      await tester.ensureVisible(ackBox);
      await tester.tap(ackBox);
      await tester.pumpAndSettle();

      await tester.ensureVisible(submitBtn);
      await tester.tap(submitBtn);
      await tester.pumpAndSettle();

      // Подтверждаем во всплывающем диалоге
      await tester.tap(find.text('Удалить аккаунт'));
      await tester.pumpAndSettle();

      expect(fakeUsers.capturedPassword, equals('Secret123!'));
      expect(fakeAuth.logoutCalled, isFalse);
      expect(
        find.textContaining('единственного активного администратора'),
        findsOneWidget,
      );
    });

    testWidgets('deletes account and logs out on success', (tester) async {
      final fakeUsers = _FakeDeleteUserService();
      final fakeAuth = _FakeAuthNotifier();
      final fakeStorage = _FakeSecureStorageService();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            userServiceProvider.overrideWithValue(fakeUsers),
            authProvider.overrideWith(() => fakeAuth),
            secureStorageServiceProvider.overrideWithValue(fakeStorage),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const AccountDeletionScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('delete_account_password_field')),
        'ValidPass123!',
      );
      await tester.enterText(
        find.byKey(const ValueKey('delete_account_reason_field')),
        'Смена места работы',
      );
      final ackBox = find.byKey(const ValueKey('delete_account_ack_checkbox'));
      await tester.ensureVisible(ackBox);
      await tester.tap(ackBox);
      await tester.pumpAndSettle();

      final submitBtn = find.byKey(const ValueKey('delete_account_submit_btn'));
      await tester.ensureVisible(submitBtn);
      await tester.tap(submitBtn);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Удалить аккаунт'));
      await tester.pumpAndSettle();

      expect(fakeUsers.capturedPassword, equals('ValidPass123!'));
      expect(fakeUsers.capturedReason, equals('Смена места работы'));
      expect(fakeStorage.clearedConsents, isTrue);
      expect(fakeAuth.logoutCalled, isTrue);
    });
  });

  group('App Store 1.2 — Chat UGC moderation (report dialog & service)', () {
    testWidgets('showChatReportDialog validates and returns selected reason',
        (tester) async {
      String? reportedReason;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () async {
                    reportedReason = await showChatReportDialog(
                      context,
                      authorName: 'Иван Петров',
                    );
                  },
                  child: const Text('Report'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Report'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('chat_report_dialog')), findsOneWidget);
      // Отправка пустой причины показывает ошибку
      await tester.tap(find.byKey(const ValueKey('chat_report_submit_btn')));
      await tester.pumpAndSettle();
      expect(find.textContaining('минимум 2 символа'), findsOneWidget);

      // Выбор быстрого чипа заполняет причину и позволяет отправить
      await tester.tap(find.text('Спам или нерелевантное сообщение'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('chat_report_submit_btn')));
      await tester.pumpAndSettle();

      expect(reportedReason, equals('Спам или нерелевантное сообщение'));
    });

    test('CommentService.reportComment sends POST /incidents/{id}/comments/{cid}/report',
        () async {
      final dio = Dio(BaseOptions(baseUrl: 'https://example.com/api/v1'));
      final adapter = _CapturingDioAdapter();
      dio.httpClientAdapter = adapter;

      final service = CommentService(dio);
      await service.reportComment(10, 55, reason: 'Оскорбление в чате');

      expect(adapter.lastRequest, isNotNull);
      expect(adapter.lastRequest!.method, equals('POST'));
      expect(
        adapter.lastRequest!.path,
        equals('/incidents/10/comments/55/report'),
      );
      expect(adapter.lastRequest!.data, equals({'reason': 'Оскорбление в чате'}));
    });

    testWidgets('ChatHiddenUsersNotifier & HiddenUsersScreen hide and restore user',
        (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      await container.read(chatHiddenUsersProvider.notifier).hideAuthor(
            authorKey: 'u:42',
            displayName: 'Сергей Смирнов',
          );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const HiddenUsersScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Сергей Смирнов'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('unhide_user_u:42')));
      await tester.pumpAndSettle();

      expect(container.read(chatHiddenUsersProvider), isEmpty);
      expect(find.text('Нет скрытых пользователей'), findsOneWidget);
    });
  });

  group('App Store 2.3.10 & 5.1.1(iv) — iOS platform labels & permission denial',
      () {
    test('formatWsDeviceLabel hides third-party OS names on iOS', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        expect(formatWsDeviceLabel(type: 'android'), isNot(contains('Android')));
        expect(formatWsDeviceLabel(type: 'windows'), isNot(contains('Windows')));
        expect(formatWsDeviceLabel(type: 'macos'), isNot(contains('macOS')));
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('handleMediaPickerError shows calm Settings snackbar on denial',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () {
                    handleMediaPickerError(
                      context,
                      PlatformException(
                        code: 'camera_access_denied',
                        message: 'The user did not allow camera access.',
                      ),
                    );
                  },
                  child: const Text('Trigger'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Trigger'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Нет доступа к камере'), findsOneWidget);
      expect(find.text('Настройки'), findsOneWidget);
    });
  });

  group('App Store 2.4.1 — Zero RenderFlex overflow across iPhone SE & iPad',
      () {
    final viewports = <String, Size>{
      'iPhone SE (375x667)': const Size(375, 667),
      'iPhone 16 Pro Max (430x932)': const Size(430, 932),
      'iPad Portrait (768x1024)': const Size(768, 1024),
      'iPad Landscape (1024x768)': const Size(1024, 768),
    };

    for (final entry in viewports.entries) {
      testWidgets('no overflow on ${entry.key}', (tester) async {
        tester.view.physicalSize = entry.value;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final errors = <FlutterErrorDetails>[];
        final prevOnError = FlutterError.onError;
        FlutterError.onError = (details) => errors.add(details);
        addTearDown(() => FlutterError.onError = prevOnError);

        final fakeServerManager = await _makeFakeServerManager();
        for (final screen in const <Widget>[
          LoginScreen(),
          LegalInfoScreen(mode: LegalInfoMode.privacy),
          LegalInfoScreen(mode: LegalInfoMode.terms),
          LegalInfoScreen(mode: LegalInfoMode.support),
          HiddenUsersScreen(),
          AccountDeletionScreen(),
        ]) {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                serverManagerProvider.overrideWithValue(fakeServerManager),
              ],
              child: MaterialApp(
                theme: AppTheme.lightTheme,
                home: screen,
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 150));
        }

        final overflowErrors = errors
            .where((e) => e.toString().contains('RenderFlex overflowed'))
            .toList();
        expect(overflowErrors, isEmpty);
      });
    }
  });
}
