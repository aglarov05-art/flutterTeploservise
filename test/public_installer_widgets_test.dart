import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/providers/auth_providers.dart';
import 'package:teploservice_flutter/screens/legal_info_screen.dart';
import 'package:teploservice_flutter/screens/login_screen.dart';
import 'package:teploservice_flutter/services/installer_downloads.dart';
import 'package:teploservice_flutter/services/saved_credentials_service.dart';
import 'package:teploservice_flutter/services/server_manager.dart';
import 'package:teploservice_flutter/utils/app_legal_config.dart';
import 'package:teploservice_flutter/widgets/ios_ui.dart';
import 'package:teploservice_flutter/widgets/native_update_panel.dart';

const _versions = InstallerDownloads(windows: '6.10.5', android: '6.9.4');
const _windows = Key('login_download_windows_button');
const _android = Key('login_download_android_button');

class _NoSavedAccounts extends SavedCredentialsService {
  @override
  Future<List<SavedCredential>> getAll() async => [];
}

Future<void> _show(
  WidgetTester tester,
  Future<InstallerDownloads> Function() load,
  List<Uri> opened,
) async {
  await tester.pumpWidget(
    ProviderScope(
      retry: (_, _) => null,
      overrides: [installerDownloadsProvider.overrideWith((_) => load())],
      child: MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SizedBox(
              width: 264, // Экран 320 с отступами страницы входа.
              child: Column(
                children: [
                  LoginInstallerButtons(
                    accent: Colors.teal,
                    onDownload: (url, _) => opened.add(url),
                  ),
                  SupportInstallerDownloads(onDownload: opened.add),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _openLogin(WidgetTester tester, InstallerDownloads data) async {
  tester.view.physicalSize = const Size(320, 760);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final server = ServerManagerNotifier(
    read: (_) async => null,
    write: (_, _) async {},
    onServerSwitch: () async {},
  );
  await server.addServer('Тест', 'https://example.invalid');
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authProvider.overrideWithBuild(
          (_, _) => AuthState(status: AuthStatus.unauthenticated),
        ),
        serverManagerProvider.overrideWithValue(server),
        savedCredentialsServiceProvider.overrideWithValue(_NoSavedAccounts()),
        installerSupportedProvider.overrideWith((_) async => true),
        installerDownloadsProvider.overrideWith((_) async => data),
      ],
      child: const MaterialApp(home: LoginScreen()),
    ),
  );
  await tester.pump(const Duration(milliseconds: 200));
  await tester.pump();
}

Future<void> _openSupport(WidgetTester tester) async {
  final support = find.byKey(const Key('login_support_link'));
  await tester.ensureVisible(support);
  await tester.pump();
  await tester.tap(support);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

void main() {
  testWidgets(
    'Вход и поддержка показывают и открывают версию выбранного файла',
    (tester) async {
      final opened = <Uri>[];
      await _show(tester, () async => _versions, opened);
      expect(
        tester.getTopLeft(find.byKey(_android)).dy,
        greaterThan(tester.getTopLeft(find.byKey(_windows)).dy),
      );
      for (final (label, version, suffix) in [
        ('Windows', '6.10.5', 'exe'),
        ('Android', '6.9.4', 'apk'),
      ]) {
        final path = '/api/v1/downloads/${label.toLowerCase()}/latest';
        final button = find.widgetWithText(OutlinedButton, 'Скачать $label');
        expect(
          find.descendant(of: button, matching: find.text('Версия $version')),
          findsOneWidget,
        );
        await tester.tap(button);
        final row = find.widgetWithText(IosNavTile, 'Скачать для $label');
        expect(
          find.descendant(
            of: row,
            matching: find.text('Версия $version · .$suffix'),
          ),
          findsOneWidget,
        );
        await tester.tap(row);
        expect(opened, hasLength(2));
        for (final uri in opened) {
          expect(uri.path, path);
          expect(uri.queryParameters, {'version': version});
        }
        opened.clear();
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Во время проверки и при отсутствии файла нельзя открыть загрузку',
    (tester) async {
      final data = Completer<InstallerDownloads>();
      final opened = <Uri>[];
      await _show(tester, () => data.future, opened);
      expect(find.textContaining('Проверяем версию…'), findsNWidgets(4));
      await tester.tap(find.byKey(_windows));
      await tester.tap(find.text('Скачать для Android'));
      expect(opened, isEmpty);
      data.complete(const InstallerDownloads(windows: '6.10.5', android: null));
      await tester.pumpAndSettle();
      expect(find.textContaining('Пока недоступно'), findsNWidgets(2));
      await tester.tap(find.byKey(_android));
      await tester.tap(find.text('Скачать для Android'));
      expect(opened, isEmpty);
      await tester.tap(find.byKey(_windows));
      expect(opened.single.queryParameters['version'], '6.10.5');
    },
  );

  testWidgets(
    'Сбой проверки оставляет прежние ссылки, повтор возвращает версии',
    (tester) async {
      final opened = <Uri>[];
      var attempts = 0;
      await _show(tester, () async {
        if (++attempts == 1) throw const FormatException();
        return _versions;
      }, opened);
      expect(find.textContaining('Версия неизвестна'), findsNWidgets(4));
      await tester.tap(find.byKey(_android));
      await tester.tap(find.text('Скачать для Windows'));
      expect(opened.map((uri) => uri.path), [
        '/api/v1/downloads/android/latest',
        '/api/v1/downloads/windows/latest',
      ]);
      expect(opened.every((uri) => !uri.hasQuery), isTrue);
      await tester.tap(find.text('Проверить версии ещё раз').first);
      await tester.pumpAndSettle();
      expect(attempts, 2);
      expect(find.textContaining('Версия 6.10.5'), findsNWidgets(2));
      expect(find.textContaining('Версия 6.9.4'), findsNWidgets(2));
    },
  );

  if (kIsWeb) {
    testWidgets(
      'На страницах входа и поддержки версии файлов отделены от версии сайта',
      (tester) async {
        await _openLogin(tester, _versions);
        expect(find.text('Версия 6.10.5'), findsOneWidget);
        expect(find.text('Версия 6.9.4'), findsOneWidget);
        expect(find.byType(NativeUpdatePanel), findsNothing);
        await _openSupport(tester);
        expect(
          find.textContaining('Версия сайта ${AppLegalConfig.appVersion}'),
          findsOneWidget,
        );
        expect(find.text('Версия 6.10.5 · .exe'), findsOneWidget);
        expect(find.text('Версия 6.9.4 · .apk'), findsOneWidget);
        expect(find.byType(NativeUpdatePanel), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  } else {
    testWidgets(
      'Вход и поддержка предлагают обновление только для текущей платформы',
      (tester) async {
        final artifact = (size: 1048576, sha256: 'a' * 64);
        await _openLogin(
          tester,
          InstallerDownloads(
            windows: '1999.0.0',
            android: '1998.3.4',
            windowsArtifact: artifact,
            androidArtifact: artifact,
          ),
        );
        final version = defaultTargetPlatform == TargetPlatform.windows
            ? '1999.0.0'
            : '1998.3.4';
        void expectUpdate() {
          expect(find.byType(LoginInstallerButtons), findsNothing);
          expect(find.byType(SupportInstallerDownloads), findsNothing);
          expect(
            find.textContaining('Доступна версия $version'),
            findsOneWidget,
          );
          expect(find.text('Обновить сейчас'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }

        expectUpdate();
        await _openSupport(tester);
        expectUpdate();
      },
      variant: TargetPlatformVariant(<TargetPlatform>{
        TargetPlatform.android,
        TargetPlatform.windows,
      }),
    );
  }
}
