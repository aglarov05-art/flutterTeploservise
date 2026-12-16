@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/services/installer_downloads.dart';
import 'package:teploservice_flutter/services/native_installer_io.dart';
import 'package:teploservice_flutter/utils/app_legal_config.dart';
import 'package:teploservice_flutter/widgets/native_update_panel.dart';

const _bytes = [11, 22, 33, 44];
const _cdn = 'https://release-assets.githubusercontent.com/download';

class _Assets implements HttpClientAdapter {
  String location = _cdn;
  List<int> bytes = _bytes;
  final requests = <Uri>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    expect(options.followRedirects, isFalse);
    expect(options.headers.containsKey('Authorization'), isFalse);
    requests.add(options.uri);
    if (requests.length == 1) {
      return ResponseBody.fromString(
        '',
        302,
        headers: {
          'location': [location],
        },
      );
    }
    expect(options.uri.toString(), _cdn);
    return ResponseBody.fromBytes(bytes, 200);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  final metadata = (
    size: _bytes.length,
    sha256: sha256.convert(_bytes).toString(),
  );
  final versions = AsyncData(
    InstallerDownloads(
      windows: '6.0.0',
      android: '5.2.0',
      windowsArtifact: metadata,
      androidArtifact: metadata,
    ),
  );

  test('Версии сравниваются по числам, без отката и повторной установки', () {
    expect(isNewerVersion('5.10.0', '5.9.9'), isTrue);
    expect(isNewerVersion('6.0.0', '5.10.0'), isTrue);
    expect(isNewerVersion('5.10.0', '5.10.0'), isFalse);
    expect(isNewerVersion('5.1.3', '5.1.4'), isFalse);
    expect(isNewerVersion('6.0.0-rc', '5.1.4'), isFalse);
  });

  group('Проверка установщика', () {
    late Directory dir;
    late _Assets assets;
    late CancelToken token;
    late Dio dio;
    late List<String> launches;
    late List<(InstallerStep, double?)> stages;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('pulse-install-test-');
      token = CancelToken();
      assets = _Assets();
      dio = Dio()..httpClientAdapter = assets;
      launches = [];
      stages = [];
    });
    tearDown(() async {
      dio.close(force: true);
      if (launches.isEmpty) {
        expect(
          await dir.list(recursive: true).where((e) => e is File).toList(),
          isEmpty,
        );
      }
      await dir.delete(recursive: true);
    });
    Future<void> run({bool windows = false, InstallerStep? cancelAt}) =>
        downloadVerifiedInstaller(
          windows ? versions.windows : versions.android,
          token,
          (step, fraction) {
            stages.add((step, fraction));
            if (cancelAt == step) token.cancel();
          },
          windows: windows,
          directory: dir,
          client: dio,
          launch: (file, version) async {
            launches.add(version);
            expect(await file.readAsBytes(), _bytes);
            expect(
              file.path,
              endsWith(windows ? 'Pulse_Installer.exe' : 'Pulse.apk'),
            );
          },
        );

    for (final windows in [false, true]) {
      final platform = windows ? 'windows' : 'android';
      test('Скачивается и запускается выбранная версия $platform', () async {
        await run(windows: windows);
        final version = windows ? '6.0.0' : '5.2.0';
        expect(
          assets.requests.first.toString(),
          'https://standart.teploservis05.ru/api/v1/downloads/$platform/latest?version=$version',
        );
        expect(assets.requests, hasLength(2));
        expect(launches, [version]);
        expect(
          stages,
          containsAllInOrder([
            (InstallerStep.download, 1.0),
            (InstallerStep.verify, 0.0),
            (InstallerStep.verify, 1.0),
            (InstallerStep.handoff, null),
          ]),
        );
      });
    }
    for (final bytes in [
      [0, 0, 0, 0],
      [11, 22],
      [..._bytes, 55],
    ]) {
      test('Повреждённый файл из ${bytes.length} байт удаляется', () async {
        assets.bytes = bytes;
        await expectLater(run(), throwsFormatException);
        expect(launches, isEmpty);
        expect(stages.map((e) => e.$1), isNot(contains(InstallerStep.handoff)));
      });
    }
    for (final address in [
      'http://release-assets.githubusercontent.com/file',
      'https://release-assets.githubusercontent.com.example.org/file',
    ]) {
      test('Переход на $address запрещён', () async {
        assets.location = address;
        await expectLater(run(), throwsFormatException);
        expect(assets.requests, hasLength(1));
        expect(launches, isEmpty);
      });
    }
    for (final step in [InstallerStep.download, InstallerStep.verify]) {
      test('Отмена на этапе $step не открывает установщик', () async {
        await expectLater(run(cancelAt: step), throwsA(isA<DioException>()));
        expect(launches, isEmpty);
      });
    }
  });
  testWidgets(
    'Проверка доступной версии и повторная проверка',
    (tester) async {
      var requests = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            installerSupportedProvider.overrideWith((_) async => true),
            installerDownloadsProvider.overrideWith(
              (_) async => InstallerDownloads(
                windows: null,
                android: ++requests == 1
                    ? AppLegalConfig.appVersion
                    : '1999.0.0',
                androidArtifact: metadata,
              ),
            ),
            installActionProvider.overrideWithValue((
              file,
              token,
              progress,
            ) async {
              expect(file.version, '1999.0.0');
              progress(InstallerStep.download, 0.5);
              await token.whenCancel;
            }),
          ],
          child: const MaterialApp(home: Scaffold(body: NativeUpdatePanel())),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Обновить сейчас'), findsNothing);
      await tester.tap(find.text('Проверить обновления'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Обновить сейчас'));
      await tester.pumpAndSettle();
      expect(find.text('Загружено 50 %'), findsOneWidget);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(find.text('Обновить сейчас'), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
  testWidgets(
    'Прогресс проверки и запуск установщика Windows на низком экране',
    (tester) async {
      tester.view.physicalSize = const Size(568, 300);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late InstallerProgress report;
      final launched = Completer<void>();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            installerSupportedProvider.overrideWith((_) async => true),
            installerDownloadsProvider.overrideWith(
              (_) async => InstallerDownloads(
                android: null,
                windows: '1999.0.0',
                windowsArtifact: metadata,
              ),
            ),
            installActionProvider.overrideWithValue((_, _, progress) async {
              report = progress;
              progress(InstallerStep.verify, 0.25);
              await launched.future;
            }),
          ],
          child: const MaterialApp(home: Scaffold(body: NativeUpdatePanel())),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Обновить сейчас'));
      await tester.pumpAndSettle();
      expect(find.text('Проверяем файл 25 %'), findsOneWidget);
      expect(find.text('Отмена'), findsOneWidget);
      report(InstallerStep.handoff, null);
      await tester.pump();
      expect(find.text('Запускаем установщик Windows…'), findsOneWidget);
      expect(find.text('Отмена'), findsNothing);
      launched.complete();
      await tester.pumpAndSettle();
      expect(find.textContaining('Установщик запущен.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}
