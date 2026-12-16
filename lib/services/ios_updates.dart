import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../utils/platform_info.dart';
import 'installer_downloads.dart';

const _bridge = MethodChannel('pulse/ios_updates');
final _token = RegExp(r'^[0-9a-f]{48}$');
final _number = RegExp(r'^\d{1,10}(?:\.\d{1,10}){0,2}$');

class IosBuild {
  final String version;
  final String build;
  final int expires;

  const IosBuild._(this.version, this.build, this.expires);

  factory IosBuild.fromMap(Map data) {
    final version = data['version'];
    final build = data['build'];
    final expires = data['expires'];
    if (data['bundle'] != 'com.example.teploserviceFlutter' ||
        version is! String ||
        !_number.hasMatch(version) ||
        build is! String ||
        !_number.hasMatch(build) ||
        expires is! int ||
        expires < 1000000000 ||
        expires > 9999999999) {
      throw const FormatException('Некорректные данные сборки Pulse');
    }
    return IosBuild._(version, build, expires);
  }

  static int _compare(String a, String b) {
    final left = a.split('.').map(int.parse).toList();
    final right = b.split('.').map(int.parse).toList();
    for (var i = 0; i < 3; i++) {
      final result = (i < left.length ? left[i] : 0).compareTo(
        i < right.length ? right[i] : 0,
      );
      if (result != 0) return result;
    }
    return 0;
  }

  bool get expired => expires <= DateTime.now().millisecondsSinceEpoch ~/ 1000;

  bool updates(IosBuild installed) {
    final v = _compare(version, installed.version);
    final b = _compare(build, installed.build);
    if (expired || v < 0 || b < 0) return false;
    return v > 0 || b > 0 || expires > installed.expires;
  }
}

class IosRelease {
  final IosBuild info;
  final String revision;
  final int size;

  const IosRelease._(this.info, this.revision, this.size);

  factory IosRelease.fromJson(Map<String, dynamic> data) {
    final revision = data['revision'];
    final size = data['size'];
    if (revision is! String ||
        !_token.hasMatch(revision) ||
        size is! int ||
        size <= 0 ||
        size > 2147483648) {
      throw const FormatException('Некорректные данные обновления Pulse');
    }
    return IosRelease._(IosBuild.fromMap(data), revision, size);
  }
}

// Keep the private path out of exceptions, analytics and the shared API client.
class IosUpdateChannel {
  final IosBuild installed;
  final Uri _base;

  IosUpdateChannel._(this.installed, this._base);

  static Future<IosUpdateChannel?> read() async {
    if (!AppPlatform.isIOS) return null;
    try {
      final data = await _bridge.invokeMapMethod<String, dynamic>(
        'installedBuild',
      );
      final key = data?['channel'];
      if (data == null || key is! String || !_token.hasMatch(key)) return null;
      return IosUpdateChannel._(
        IosBuild.fromMap(data),
        Uri.https('standart.teploservis05.ru', '/pulse-ios-test/channel/$key/'),
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } on FormatException {
      return null;
    }
  }

  Future<IosRelease?> latest(Dio client) async {
    try {
      final response = await client.getUri<Map<String, dynamic>>(
        _base.resolve('latest.json'),
        options: Options(
          followRedirects: false,
          validateStatus: (s) => s == 200,
        ),
      );
      return IosRelease.fromJson(response.data ?? const {});
    } on DioException catch (error) {
      if (error.response?.statusCode == 404) return null;
      throw const FormatException('Не удалось проверить обновления Pulse');
    }
  }

  Uri get page => _base.resolve('index.html');

  Uri installer(IosRelease release) {
    final manifest = _base.resolve('${release.revision}/manifest.plist');
    return Uri.parse(
      'itms-services://?action=download-manifest&url='
      '${Uri.encodeComponent(manifest.toString())}',
    );
  }
}

final iosUpdateChannelProvider = FutureProvider<IosUpdateChannel?>(
  (_) => IosUpdateChannel.read(),
  retry: (_, _) => null,
);

final iosReleaseProvider = FutureProvider.autoDispose<IosRelease?>((ref) {
  final channel = ref.watch(iosUpdateChannelProvider).value;
  if (channel == null) return null;
  final timer = Timer(const Duration(minutes: 1), ref.invalidateSelf);
  ref.onDispose(timer.cancel);
  return channel.latest(ref.watch(installerMetadataClientProvider));
}, retry: (_, _) => null);

final iosOpenUpdateProvider = Provider<Future<bool> Function(Uri)>((_) {
  return (uri) => launchUrl(uri, mode: LaunchMode.externalApplication);
});
