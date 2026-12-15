@TestOn('vm')
library;

import 'dart:io';

import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/services/installer_downloads.dart';

void main() {
  test('Клиент обновлений не наследует глобальный обход проверки TLS', () {
    final scope = ProviderContainer();
    addTearDown(scope.dispose);
    HttpOverrides.runZoned(() {
      final dio = scope.read(installerMetadataClientProvider);
      final adapter = dio.httpClientAdapter as IOHttpClientAdapter;
      final http = adapter.createHttpClient!();
      http.close(force: true);
    }, createHttpClient: (_) => fail('Вызвана глобальная фабрика HTTP'));
  });

  test(
    'Недоступная платформа не создаёт клиент и не опрашивает сервер',
    () async {
      final scope = ProviderContainer(
        overrides: [
          installerMetadataClientProvider.overrideWith(
            (_) => fail('Создан HTTP-клиент'),
          ),
        ],
      );
      addTearDown(scope.dispose);
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final versions = await scope.read(installerDownloadsProvider.future);
      expect(versions.android, isNull);
      expect(versions.windows, isNull);
    },
  );
}
