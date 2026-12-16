import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener, AppLifecycleState, WidgetsBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'installer_http_web.dart' if (dart.library.io) 'installer_http_io.dart';

// Ссылки на установщики не зависят от выбранного сервера организации.
Uri get _downloads {
  final origin = kIsWeb
      ? Uri.base
      : Uri.parse('https://standart.teploservis05.ru');
  return origin.resolve('/api/v1/downloads/');
}

typedef InstallerArtifact = ({int size, String sha256});

enum InstallerStep { download, verify, handoff }

typedef InstallerProgress = void Function(InstallerStep step, double? fraction);

class InstallerDownloads {
  const InstallerDownloads({
    required this.windows,
    required this.android,
    this.windowsArtifact,
    this.androidArtifact,
  });

  final String? windows;
  final String? android;
  final InstallerArtifact? windowsArtifact;
  final InstallerArtifact? androidArtifact;

  factory InstallerDownloads.fromJson(Map<String, dynamic> json) {
    String? version(String platform) {
      final value = json[platform];
      if (value == null && json.containsKey(platform)) return null;
      if (value is String &&
          value.length <= 32 &&
          RegExp(r'^\d+\.\d+\.\d+$').hasMatch(value)) {
        return value;
      }
      throw const FormatException('Не удалось определить версию установщика');
    }

    InstallerArtifact? artifact(String platform) {
      final artifacts = json['artifacts'];
      final file = artifacts is Map ? artifacts[platform] : null;
      if (file is! Map) return null;
      final size = file['size'];
      final digest = file['sha256'];
      if (size is! int ||
          size <= 0 ||
          digest is! String ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(digest)) {
        return null;
      }
      return (size: size, sha256: digest);
    }

    final windows = version('windows');
    final android = version('android');
    return InstallerDownloads(
      windows: windows,
      android: android,
      windowsArtifact: windows == null ? null : artifact('windows'),
      androidArtifact: android == null ? null : artifact('android'),
    );
  }
}

class InstallerDownload {
  const InstallerDownload._(
    this.label,
    this.uri, [
    this.version,
    this._artifact,
  ]);
  final String label;
  final Uri? uri;
  final String? version;
  final InstallerArtifact? _artifact;
  int? get size => _artifact?.size;
  String? get sha256 => _artifact?.sha256;
}

extension InstallerDownloadState on AsyncValue<InstallerDownloads> {
  InstallerDownload get windows =>
      _file('windows', value?.windows, value?.windowsArtifact);
  InstallerDownload get android =>
      _file('android', value?.android, value?.androidArtifact);

  InstallerDownload _file(
    String platform,
    String? version,
    InstallerArtifact? artifact,
  ) {
    final latest = _downloads.resolve('$platform/latest');
    if (hasError) return InstallerDownload._('Версия неизвестна', latest);
    if (!hasValue) return const InstallerDownload._('Проверяем версию…', null);
    if (version == null) {
      return const InstallerDownload._('Пока недоступно', null);
    }
    return InstallerDownload._(
      'Версия $version',
      latest.replace(queryParameters: {'version': version}),
      version,
      artifact,
    );
  }
}

/// Отдельный клиент без авторизации, идентификатора устройства и офлайн-кэша.
final installerMetadataClientProvider = Provider.autoDispose<Dio>((ref) {
  final client = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 5),
      receiveTimeout: const Duration(seconds: 16),
      followRedirects: false,
      headers: const {'Cache-Control': 'no-store'},
    ),
  );
  configureInstallerTls(client);
  ref.onDispose(() => client.close(force: true));
  return client;
});

/// Одна проверка на канал независимо от числа подписчиков. При реальном
/// сворачивании останавливаем опрос, а при возврате не ждём очередной минуты.
/// Потеря фокуса окна или диалог разрешений — не сворачивание приложения.
void scheduleVersionCheck(Ref ref) {
  bool hidden(AppLifecycleState? state) =>
      state == AppLifecycleState.paused || state == AppLifecycleState.hidden;
  var suspended = hidden(WidgetsBinding.instance.lifecycleState);
  final refresh = suspended
      ? null
      : Timer(const Duration(minutes: 1), ref.invalidateSelf);
  final lifecycle = AppLifecycleListener(
    onStateChange: (state) {
      if (hidden(state)) {
        suspended = true;
        refresh?.cancel();
      } else if (state == AppLifecycleState.resumed && suspended) {
        suspended = false;
        ref.invalidateSelf();
      }
    },
  );
  ref.onDispose(() {
    refresh?.cancel();
    lifecycle.dispose();
  });
}

final installerDownloadsProvider =
    FutureProvider.autoDispose<InstallerDownloads>((ref) async {
      if (!kIsWeb &&
          defaultTargetPlatform != TargetPlatform.android &&
          defaultTargetPlatform != TargetPlatform.windows) {
        return const InstallerDownloads(windows: null, android: null);
      }
      final client = ref.watch(installerMetadataClientProvider);
      scheduleVersionCheck(ref);
      final response = await client.getUri<Map<String, dynamic>>(
        _downloads.resolve('latest'),
      );
      return InstallerDownloads.fromJson(response.data ?? const {});
    }, retry: (_, _) => null);
