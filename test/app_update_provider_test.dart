import 'dart:ui' show AppLifecycleState;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/providers/app_update_provider.dart';
import 'package:teploservice_flutter/services/installer_downloads.dart';
import 'package:teploservice_flutter/services/ios_updates.dart';
import 'package:teploservice_flutter/utils/app_legal_config.dart';

void main() {
  const futureVersion = '1999.0.0';
  const installed = AppLegalConfig.appVersion;
  final artifact = {'size': 99, 'sha256': '32' * 32};

  testWidgets(
    'Запуск, фоновый режим и возврат не создают дублирующих запросов',
    (tester) async {
      final requests = <RequestOptions>[];
      final client = Dio(BaseOptions(headers: {'Cache-Control': 'no-store'}));
      addTearDown(() => client.close(force: true));
      client.interceptors.add(
        InterceptorsWrapper(
          onRequest: (req, handler) {
            requests.add(req);
            final version = requests.length == 1 ? installed : futureVersion;
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: req,
                statusCode: 200,
                data: kIsWeb
                    ? {
                        'package_name': 'teploservice_flutter',
                        'version': version,
                      }
                    : {
                        'windows': null,
                        'android': version,
                        'artifacts': {'android': artifact},
                      },
              ),
            );
          },
        ),
      );
      final scope = ProviderContainer(
        overrides: [
          installerSupportedProvider.overrideWith((_) async => true),
          installerMetadataClientProvider.overrideWithValue(client),
        ],
      );
      addTearDown(scope.dispose);
      Future<void> transition(AppLifecycleState state) async {
        tester.binding.handleAppLifecycleStateChanged(state);
        await tester.pump(Duration.zero);
      }

      await transition(AppLifecycleState.resumed);
      final root = scope.listen(appUpdateVersionProvider, (_, _) {});
      await tester.pump(Duration.zero);
      final menu = scope.listen(appUpdateVersionProvider, (_, _) {});
      expect(menu.read(), isNull);
      final request = requests.single;
      expect(
        request.uri.path,
        kIsWeb ? '/version.json' : '/api/v1/downloads/latest',
      );
      if (kIsWeb) {
        expect(request.uri.origin, Uri.base.origin);
        expect(request.uri.queryParameters, contains('check'));
      }
      expect(request.headers, isNot(contains('Authorization')));
      await transition(AppLifecycleState.inactive);
      await transition(AppLifecycleState.resumed);
      expect(requests, hasLength(1));
      await transition(AppLifecycleState.inactive);
      await transition(AppLifecycleState.hidden);
      await tester.pump(const Duration(minutes: 2));
      expect(requests, hasLength(1));
      await transition(AppLifecycleState.inactive);
      await transition(AppLifecycleState.resumed);
      expect(requests, hasLength(2));
      expect(root.read(), futureVersion);
      expect(menu.read(), futureVersion);
      menu.close();
      await tester.pump(const Duration(minutes: 1));
      await tester.pump(Duration.zero);
      expect(requests, hasLength(3));
      root.close();
      await tester.pump(Duration.zero);
      await tester.pump(const Duration(minutes: 2));
      expect(requests, hasLength(3));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  if (kIsWeb) {
    testWidgets('Некорректный ответ и другой сайт не включают индикатор', (
      tester,
    ) async {
      for (final data in [
        {'package_name': 'other_app', 'version': futureVersion},
        {'package_name': 'teploservice_flutter', 'version': '1999.01'},
      ]) {
        final client = Dio();
        client.interceptors.add(
          InterceptorsWrapper(
            onRequest: (req, handler) => handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: req,
                statusCode: 200,
                data: data,
              ),
            ),
          ),
        );
        final scope = ProviderContainer(
          overrides: [
            installerMetadataClientProvider.overrideWithValue(client),
          ],
        );
        final badge = scope.listen(appUpdateVersionProvider, (_, _) {});
        await tester.pump(Duration.zero);
        expect(scope.read(webVersionProvider).hasError, isTrue);
        expect(badge.read(), isNull);
        scope.dispose();
        client.close(force: true);
      }
    });
    return;
  }

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets(
      'Берём только готовый файл своей платформы и не предлагаем откат',
      (tester) async {
        final target = platform.name;
        final other = platform == TargetPlatform.windows
            ? 'android'
            : 'windows';
        for (final (version, valid, supported, expected) in [
          (futureVersion, true, true, futureVersion),
          (futureVersion, false, true, null),
          (futureVersion, true, false, null),
          (installed, true, true, null),
          ('1.0.0', true, true, null),
        ]) {
          var requests = 0;
          final scope = ProviderContainer(
            overrides: [
              installerSupportedProvider.overrideWith((_) async => supported),
              installerDownloadsProvider.overrideWith((_) async {
                requests++;
                return InstallerDownloads.fromJson({
                  target: version,
                  other: '2000.0.0',
                  'artifacts': {if (valid) target: artifact, other: artifact},
                });
              }),
            ],
          );
          final badge = scope.listen(appUpdateVersionProvider, (_, _) {});
          await tester.pump(Duration.zero);
          expect(badge.read(), expected);
          expect(requests, supported ? 1 : 0);
          scope.dispose();
        }
      },
      variant: TargetPlatformVariant.only(platform),
    );
  }

  testWidgets(
    'iOS использует подписанный канал, включая продление той же сборки',
    (tester) async {
      const bridge = MethodChannel('pulse/ios_updates');
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final data = {
        'bundle': 'com.example.teploserviceFlutter',
        'version': installed,
        'build': '123',
        'expires': now + 86400,
      };
      for (final (channel, expiry, expected) in [
        (false, now + 172800, null),
        (true, now - 1, null),
        (true, now + 172800, installed),
      ]) {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          bridge,
          (_) async => {...data, if (channel) 'channel': 'b' * 48},
        );
        var requests = 0;
        final scope = ProviderContainer(
          overrides: [
            iosReleaseProvider.overrideWith((_) async {
              requests++;
              return IosRelease.fromJson({
                ...data,
                'expires': expiry,
                'revision': 'a' * 48,
                'size': 230000,
              });
            }),
          ],
        );
        final badge = scope.listen(appUpdateVersionProvider, (_, _) {});
        await tester.pump(Duration.zero);
        expect(badge.read(), expected);
        expect(requests, channel ? 1 : 0);
        scope.dispose();
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );
}
