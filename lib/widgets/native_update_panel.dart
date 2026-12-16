import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/installer_downloads.dart';
import '../services/ios_updates.dart';
import '../services/native_installer_stub.dart'
    if (dart.library.io) '../services/native_installer_io.dart'
    as native;
import '../utils/app_legal_config.dart';
import '../utils/platform_info.dart';
import 'ios_update_panel.dart';

bool isNewerVersion(String available, String installed) {
  final candidate = available.split('.');
  final current = installed.split('.');
  if (candidate.length != 3 || current.length != 3) return false;
  var order = 0;
  for (var i = 0; i < 3; i++) {
    final a = int.tryParse(candidate[i]);
    final b = int.tryParse(current[i]);
    if (a == null || b == null || a < 0 || b < 0) return false;
    if (order == 0) order = a.compareTo(b);
  }
  return order > 0;
}

final installerSupportedProvider = FutureProvider.autoDispose<bool>(
  (_) => native.canInstall(),
  retry: (_, _) => null,
);
final installActionProvider = Provider((_) => native.installUpdate);

class NativeUpdatePanel extends ConsumerWidget {
  const NativeUpdatePanel({super.key, this.onlyWhenAvailable = false});
  final bool onlyWhenAvailable;

  static bool get supported =>
      AppPlatform.isAndroid || AppPlatform.isWindows || AppPlatform.isIOS;

  static bool enabled(WidgetRef ref) => AppPlatform.isIOS
      ? ref.watch(iosUpdateChannelProvider).value != null
      : supported;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!supported) return const SizedBox.shrink();
    if (AppPlatform.isIOS) {
      return IosUpdatePanel(onlyWhenAvailable: onlyWhenAvailable);
    }
    final support = ref.watch(installerSupportedProvider);
    final releases = support.value == true
        ? ref.watch(installerDownloadsProvider)
        : const AsyncLoading<InstallerDownloads>();
    final file = AppPlatform.isAndroid ? releases.android : releases.windows;
    final version = file.version;
    const installed = AppLegalConfig.appVersion;
    final newer = version != null && isNewerVersion(version, installed);
    final ready = newer && file.size != null && file.sha256 != null;
    if (onlyWhenAvailable && !ready) return const SizedBox.shrink();

    final String status;
    if (support.hasError || releases.hasError) {
      status = 'Не удалось проверить обновления';
    } else if (support.value == false) {
      status = 'Обновляйте Pulse через магазин приложений';
    } else if (!releases.hasValue) {
      status = 'Проверяем обновления…';
    } else if (version == null) {
      status = 'Установщик пока недоступен';
    } else if (!newer) {
      status = 'Установлена актуальная версия';
    } else if (!ready) {
      status = 'Версия $version пока не готова к установке';
    } else {
      status =
          'Доступна версия $version · ${(file.size! / 1048576).toStringAsFixed(1)} МБ';
    }

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!onlyWhenAvailable)
            Text(
              'Pulse $installed',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          Text(status),
          if (ready) ...[
            const SizedBox(height: 4),
            Text(
              AppPlatform.isWindows
                  ? 'Сохраните изменения. После установки Pulse перезапустится.'
                  : 'Подтвердите установку обновления в окне Android.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              key: const Key('install_pulse_update'),
              icon: const Icon(Icons.system_update_alt),
              label: const Text('Обновить'),
              onPressed: () async {
                final outcome = await showDialog<String>(
                  context: context,
                  barrierDismissible: false,
                  builder: (_) => _InstallDialog(file: file),
                );
                if (!context.mounted || outcome == null) return;
                ScaffoldMessenger.of(
                  context,
                ).showSnackBar(SnackBar(content: Text(outcome)));
                ref.invalidate(installerDownloadsProvider);
              },
            ),
          ] else if (support.hasError ||
              (support.value != false &&
                  !support.isLoading &&
                  !releases.isLoading))
            TextButton.icon(
              onPressed: () {
                ref.invalidate(installerSupportedProvider);
                ref.invalidate(installerDownloadsProvider);
              },
              icon: const Icon(Icons.refresh),
              label: const Text('Проверить обновления'),
            ),
        ],
      ),
    );
  }
}

class _InstallDialog extends ConsumerStatefulWidget {
  const _InstallDialog({required this.file});
  final InstallerDownload file;

  @override
  ConsumerState<_InstallDialog> createState() => _InstallDialogState();
}

class _InstallDialogState extends ConsumerState<_InstallDialog> {
  final _cancel = CancelToken();
  double? _progress;

  @override
  void initState() {
    super.initState();
    _run();
  }

  @override
  void dispose() {
    _cancel.cancel();
    super.dispose();
  }

  Future<void> _run() async {
    String? message;
    try {
      await ref.read(installActionProvider)(widget.file, _cancel, (fraction) {
        if (mounted) setState(() => _progress = fraction);
      });
      if (AppPlatform.isWindows) {
        message = 'Установщик запущен. Дождитесь перезапуска Pulse.';
      }
    } on FormatException {
      message = 'Проверка файла не пройдена. Установка отменена.';
    } on PlatformException catch (error) {
      message = switch (error.code) {
        'permission_denied' =>
          'Разрешите установку приложений из Pulse и повторите обновление.',
        'invalid_apk' => 'Не удалось подтвердить подпись или версию APK.',
        'store_install' => 'Обновите Pulse через магазин приложений.',
        'cancelled' => null,
        _ => 'Не удалось открыть установщик. Повторите попытку.',
      };
    } catch (_) {
      message =
          'Не удалось обновить приложение. Проверьте соединение и свободное место.';
    }
    if (mounted && !_cancel.isCancelled) Navigator.of(context).pop(message);
  }

  @override
  Widget build(BuildContext context) {
    final value = _progress;
    final complete = value == 1;
    return PopScope(
      canPop: !complete,
      child: AlertDialog(
        title: Text('Обновление Pulse ${widget.file.version}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              complete
                  ? 'Проверяем файл и запускаем установку…'
                  : value == null
                  ? 'Подключаемся…'
                  : 'Загружено ${(value * 100).floor()} %',
            ),
            const SizedBox(height: 16),
            LinearProgressIndicator(value: complete ? null : value),
          ],
        ),
        actions: [
          if (!complete)
            TextButton(
              onPressed: () {
                _cancel.cancel();
                Navigator.of(context).pop();
              },
              child: const Text('Отмена'),
            ),
        ],
      ),
    );
  }
}
