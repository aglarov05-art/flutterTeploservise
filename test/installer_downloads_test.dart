import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/services/installer_downloads.dart';

void main() {
  final origin = kIsWeb ? Uri.base.origin : 'https://standart.teploservis05.ru';
  final digest = 'ab' * 32;

  test('Версия и ссылка совпадают для каждой платформы', () {
    final versions = AsyncData(
      InstallerDownloads.fromJson({
        'windows': '5.1.3',
        'android': '5.1.2',
        'artifacts': {
          'windows': {'size': 1050, 'sha256': digest},
          'android': {'size': 1028, 'sha256': '01' * 32},
        },
      }),
    );
    expect(versions.windows.label, 'Версия 5.1.3');
    expect(versions.android.label, 'Версия 5.1.2');
    expect(
      versions.windows.uri.toString(),
      '$origin/api/v1/downloads/windows/latest?version=5.1.3',
    );
    expect(
      versions.android.uri.toString(),
      '$origin/api/v1/downloads/android/latest?version=5.1.2',
    );
    expect(versions.windows.size, 1050);
    expect(versions.windows.sha256, digest);
    expect(versions.android.size, 1028);
    expect(versions.android.sha256, '01' * 32);
  });

  test('Загрузка, отсутствие файла и ошибка метаданных различаются', () {
    const loading = AsyncLoading<InstallerDownloads>();
    expect(loading.windows.label, 'Проверяем версию…');
    expect(loading.windows.uri, isNull);
    final result = AsyncData(
      InstallerDownloads.fromJson({
        'windows': null,
        'android': '6.0.0',
        'artifacts': {
          'windows': {'size': 1050, 'sha256': digest},
        },
      }),
    );
    expect(result.windows.label, 'Пока недоступно');
    expect(result.windows.uri, isNull);
    expect(result.windows.sha256, isNull);
    expect(result.android.version, '6.0.0');
    expect(result.android.size, isNull);
    final error = AsyncError<InstallerDownloads>(Exception(), StackTrace.empty);
    expect(error.windows.label, 'Версия неизвестна');
    expect(error.windows.version, isNull);
    expect(
      error.windows.uri.toString(),
      '$origin/api/v1/downloads/windows/latest',
    );
    expect(
      error.android.uri.toString(),
      '$origin/api/v1/downloads/android/latest',
    );
  });

  test(
    'Неполная контрольная сумма или неверный размер исключают автообновление',
    () {
      for (final fields in [
        {'size': 100},
        {'size': 0, 'sha256': digest},
        {'size': 100, 'sha256': digest.substring(1)},
        {'size': 100, 'sha256': 'z' * 64},
        {'size': 100, 'sha256': 'sha256:$digest'},
        {'size': '100', 'sha256': digest},
      ]) {
        final result = AsyncData(
          InstallerDownloads.fromJson({
            'windows': '5.2.0',
            'android': null,
            'artifacts': {'windows': fields},
          }),
        );
        expect(result.windows.size, isNull);
        expect(result.windows.sha256, isNull);
        expect(result.windows.uri!.queryParameters, {'version': '5.2.0'});
      }
    },
  );

  test('Некорректный ответ сервера не становится номером версии', () {
    for (final json in <Map<String, dynamic>>[
      {},
      {'windows': '5.1.3'},
      for (final value in ['v5.1.3', '', 5, '5.1.3&extra=1', '1.0.${'1' * 32}'])
        {'windows': value, 'android': null},
    ]) {
      expect(() => InstallerDownloads.fromJson(json), throwsFormatException);
    }
  });

  testWidgets(
    'Публичные метаданные обновляются раз в минуту до ухода с экрана',
    (tester) async {
      final scope = ProviderContainer();
      final requests = <RequestOptions>[];
      final client = scope.read(installerMetadataClientProvider);
      client.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            requests.add(request);
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: request,
                statusCode: 200,
                data: {'windows': '5.1.${requests.length}', 'android': null},
              ),
            );
          },
        ),
      );
      final sub = scope.listen(installerDownloadsProvider, (_, _) {});
      await tester.pump(Duration.zero);
      expect(scope.read(installerDownloadsProvider).windows.version, '5.1.1');
      final request = requests.single;
      expect(request.method, 'GET');
      expect(request.uri.toString(), '$origin/api/v1/downloads/latest');
      expect(request.headers['Cache-Control'], 'no-store');
      expect(request.headers, isNot(contains('Authorization')));
      expect(request.headers, isNot(contains('X-Device-Id')));
      expect(request.followRedirects, isFalse);
      await tester.pump(const Duration(seconds: 59));
      expect(requests, hasLength(1));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(Duration.zero);
      expect(scope.read(installerDownloadsProvider).windows.version, '5.1.2');
      sub.close();
      await tester.pump(Duration.zero);
      await tester.pump(const Duration(minutes: 2));
      expect(requests, hasLength(2));
      expect(scope.exists(installerDownloadsProvider), isFalse);
      scope.dispose();
    },
  );
}
