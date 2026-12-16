import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/services/installer_downloads.dart';
import 'package:teploservice_flutter/services/ios_updates.dart';
import 'package:teploservice_flutter/widgets/native_update_panel.dart';

const _bridge = MethodChannel('pulse/ios_updates');
final _key = 'a' * 48;
final _revision = 'b' * 48;
final _base = 'https://standart.teploservis05.ru/pulse-ios-test/channel/$_key/';
final _expires = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 86400;
final _installed = <String, dynamic>{
  'channel': _key,
  'bundle': 'com.example.teploserviceFlutter',
  'version': '5.1.5',
  'build': '5001005',
  'expires': _expires,
};
final _release = <String, dynamic>{
  'bundle': _installed['bundle'],
  'version': '5.1.6',
  'build': '5001006',
  'expires': _expires,
  'revision': _revision,
  'size': 21265575,
};
final _update = find.byKey(const Key('install_pulse_update'));

class _Fixture {
  final requests = <RequestOptions>[];
  final launched = <Uri>[];
  Map<String, dynamic>? bundle = _installed;
  Map<String, dynamic> latest = _release;
  int status = 200;
  bool direct = true;

  Future<void> show(WidgetTester tester, {bool compact = false}) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_bridge, (
      call,
    ) async {
      expect(call.method, 'installedBuild');
      return bundle;
    });
    final client = Dio();
    client.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requests.add(options);
          final reply = Response<Map<String, dynamic>>(
            requestOptions: options,
            data: latest,
            statusCode: status,
          );
          if (options.validateStatus(status)) {
            handler.resolve(reply);
          } else {
            handler.reject(
              DioException.badResponse(
                statusCode: status,
                requestOptions: options,
                response: reply,
              ),
            );
          }
        },
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          installerMetadataClientProvider.overrideWithValue(client),
          iosOpenUpdateProvider.overrideWithValue((uri) async {
            launched.add(uri);
            return direct || uri.scheme == 'https';
          }),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (_, ref, _) => NativeUpdatePanel.enabled(ref)
                  ? SizedBox(
                      width: 264,
                      child: NativeUpdatePanel(onlyWhenAvailable: compact),
                    )
                  : const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester) async {
    await tester.tap(_update);
    await tester.pumpAndSettle();
  }
}

void main() {
  test('Checks numeric version, build, expiry and signing renewal', () {
    final installed = IosBuild.fromMap(_installed);
    bool accepts(Map<String, dynamic> fields) =>
        IosBuild.fromMap({..._installed, ...fields}).updates(installed);
    expect(accepts({}), isFalse);
    expect(accepts({'version': '5.10.0'}), isTrue);
    expect(accepts({'build': '5001005.1'}), isTrue);
    expect(accepts({'version': '5.1.4', 'build': '5001006'}), isFalse);
    expect(accepts({'version': '5.1.6', 'build': '5001004'}), isFalse);
    expect(accepts({'expires': _expires + 60}), isTrue);
    expect(accepts({'expires': _expires - 60}), isFalse);
    expect(
      accepts({'build': '5001006', 'expires': _expires - 100000}),
      isFalse,
    );
  });

  test('Rejects unknown apps, bad revision, size, version and deadline', () {
    for (final fields in [
      {'bundle': 'other'},
      {'version': '5.1.6rc'},
      {'build': '5001005+1'},
      {'revision': '../another'},
      {'revision': '$_revision\n'},
      {'size': -1},
      {'size': 2147483649},
      {'expires': null},
    ]) {
      expect(
        () => IosRelease.fromJson({..._release, ...fields}),
        throwsFormatException,
      );
    }
  });

  if (kIsWeb) return;
  void testIos(String name, WidgetTesterCallback test) => testWidgets(
    name,
    test,
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testIos('No test channel means no network and no settings entry', (
    tester,
  ) async {
    final f = _Fixture()..bundle = null;
    await f.show(tester);
    expect(f.requests, isEmpty);
    expect(find.byType(NativeUpdatePanel), findsNothing);
    expect(f.launched, isEmpty);
  });

  testIos('Tapping rechecks once and opens a pinned iOS manifest', (
    tester,
  ) async {
    final f = _Fixture();
    await f.show(tester);
    expect(find.text('Обновить сейчас'), findsOneWidget);
    expect(find.textContaining('Доступна версия 5.1.6'), findsOneWidget);
    expect(f.launched, isEmpty);
    await f.tap(tester);
    expect(f.requests, hasLength(2));
    for (final request in f.requests) {
      expect(request.uri.toString(), '${_base}latest.json');
      expect(request.followRedirects, isFalse);
      expect(request.validateStatus(302), isFalse);
      expect(request.headers.containsKey('Authorization'), isFalse);
    }
    final installer = f.launched.single;
    expect(
      installer.toString(),
      startsWith(
        'itms-services://?action=download-manifest&url=https%3A%2F%2F',
      ),
    );
    expect(installer.queryParameters, {
      'action': 'download-manifest',
      'url': '$_base$_revision/manifest.plist',
    });
    expect(find.textContaining('экран'), findsOneWidget);
    await tester.tap(find.text('Открыть страницу установки'));
    await tester.pumpAndSettle();
    expect(f.launched.last.toString(), '${_base}index.html');
    expect(tester.takeException(), isNull);
  });

  testIos('Unsupported direct launch falls back to the test page', (
    tester,
  ) async {
    final f = _Fixture()..direct = false;
    await f.show(tester, compact: true);
    await f.tap(tester);
    expect(f.launched, hasLength(2));
    expect(f.launched.last.toString(), '${_base}index.html');
  });

  testIos('Changed revision and revoked release stop a stale tap', (
    tester,
  ) async {
    final f = _Fixture();
    await f.show(tester);
    f.latest = {..._release, 'revision': 'c' * 48};
    await f.tap(tester);
    expect(f.launched, isEmpty);
    expect(find.textContaining('Сборка изменилась'), findsOneWidget);
    f.status = 404;
    await f.tap(tester);
    expect(f.launched, isEmpty);
    expect(_update, findsNothing);
    expect(find.textContaining('не опубликовано'), findsOneWidget);
  });

  testIos('Error, retry and signature renewal for the same build', (
    tester,
  ) async {
    final f = _Fixture()..status = 302;
    await f.show(tester);
    expect(_update, findsNothing);
    expect(find.textContaining('Не удалось'), findsOneWidget);
    f.status = 200;
    f.latest = {..._release, ..._installed, 'expires': _expires + 60};
    await tester.tap(find.text('Проверить обновления'));
    await tester.pumpAndSettle();
    expect(find.text('Обновить подпись Pulse'), findsOneWidget);
    await f.tap(tester);
    expect(f.launched.single.scheme, 'itms-services');
  });
}
