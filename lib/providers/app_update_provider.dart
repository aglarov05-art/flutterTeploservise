import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/installer_downloads.dart';
import '../services/ios_updates.dart';
import '../services/native_installer_stub.dart'
    if (dart.library.io) '../services/native_installer_io.dart'
    as native;
import '../utils/app_legal_config.dart';
import '../utils/platform_info.dart';

final _version = RegExp(r'^\d+\.\d+\.\d+$');

bool isNewerVersion(String available, String installed) {
  if (!_version.hasMatch(available) || !_version.hasMatch(installed)) {
    return false;
  }
  final candidate = available.split('.');
  final current = installed.split('.');
  for (var i = 0; i < 3; i++) {
    final a = int.tryParse(candidate[i]);
    final b = int.tryParse(current[i]);
    if (a == null || b == null) return false;
    if (a != b) return a > b;
  }
  return false;
}

final installerSupportedProvider = FutureProvider.autoDispose<bool>(
  (_) => native.canInstall(),
  retry: (_, _) => null,
);

/// Версия сайта независима от сроков публикации APK и EXE. Запрос с check
/// идёт в сеть, даже если установленный сервис-воркер хранит version.json.
final webVersionProvider = FutureProvider.autoDispose<String>((ref) async {
  final client = ref.watch(installerMetadataClientProvider);
  scheduleVersionCheck(ref);
  final url = Uri.base
      .resolve('/version.json')
      .replace(
        queryParameters: {'check': '${DateTime.now().millisecondsSinceEpoch}'},
      );
  final response = await client.getUri<Map<String, dynamic>>(url);
  final data = response.data;
  final version = data?['version'];
  if (data?['package_name'] != 'teploservice_flutter' ||
      version is! String ||
      version.length > 32 ||
      !_version.hasMatch(version)) {
    throw const FormatException('Не удалось определить версию сайта');
  }
  return version;
}, retry: (_, _) => null);

/// Общий источник для меню и настроек. Устройство показывает индикатор,
/// только если ему подходит готовое обновление из своего канала.
final appUpdateVersionProvider = Provider.autoDispose<String?>((ref) {
  const installed = AppLegalConfig.appVersion;
  if (AppPlatform.isWeb) {
    final metadata = ref.watch(webVersionProvider);
    final version = metadata.value;
    return !metadata.hasError &&
            version != null &&
            isNewerVersion(version, installed)
        ? version
        : null;
  }
  if (AppPlatform.isIOS) {
    final channel = ref.watch(iosUpdateChannelProvider).value;
    if (channel == null) return null;
    final metadata = ref.watch(iosReleaseProvider);
    final info = metadata.value?.info;
    return !metadata.hasError && info != null && info.updates(channel.installed)
        ? info.version
        : null;
  }
  if (!AppPlatform.isAndroid && !AppPlatform.isWindows) return null;
  final support = ref.watch(installerSupportedProvider);
  if (support.hasError || support.value != true) return null;
  final releases = ref.watch(installerDownloadsProvider);
  final file = AppPlatform.isAndroid ? releases.android : releases.windows;
  final version = file.version;
  return version != null &&
          file.size != null &&
          file.sha256 != null &&
          isNewerVersion(version, installed)
      ? version
      : null;
});
