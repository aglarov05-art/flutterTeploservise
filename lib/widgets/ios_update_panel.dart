import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/ios_updates.dart';

class IosUpdatePanel extends ConsumerStatefulWidget {
  const IosUpdatePanel({super.key, required this.onlyWhenAvailable});

  final bool onlyWhenAvailable;

  @override
  ConsumerState<IosUpdatePanel> createState() => _IosUpdatePanelState();
}

class _IosUpdatePanelState extends ConsumerState<IosUpdatePanel> {
  String? _phase;
  bool get _busy => _phase != null;
  String? _attempted;
  String? _message;

  Future<bool> _open(Uri uri) async {
    try {
      return await ref.read(iosOpenUpdateProvider)(uri);
    } catch (_) {
      return false;
    }
  }

  Future<void> _install(
    IosUpdateChannel channel,
    IosRelease shown, {
    bool browser = false,
  }) async {
    if (_busy) return;
    setState(() {
      _phase = 'Проверяем сборку…';
      _message = null;
    });
    try {
      // Verify the exact offer again before handing control to iOS.
      final current = await ref.refresh(iosReleaseProvider.future);
      if (!mounted ||
          current == null ||
          !current.info.updates(channel.installed)) {
        return;
      }
      if (current.revision != shown.revision) {
        _message =
            'Сборка изменилась. Проверьте новую версию и нажмите ещё раз.';
        return;
      }
      setState(() {
        _attempted = current.revision;
        _phase = browser
            ? 'Открываем страницу установки…'
            : 'Передаём обновление в iOS…';
      });
      if (!browser && await _open(channel.installer(current))) {
        _message =
            'Подтвердите установку в iOS. Ход загрузки виден на экране «Домой».';
      } else if (mounted && !await _open(channel.page)) {
        _message = 'Не удалось открыть страницу установки. Попробуйте ещё раз.';
      }
    } catch (_) {
      _message =
          'Не удалось проверить обновление. Проверьте подключение к интернету.';
    } finally {
      if (mounted) setState(() => _phase = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final channel = ref.watch(iosUpdateChannelProvider).value;
    if (channel == null) return const SizedBox.shrink();
    final installed = channel.installed;
    final result = ref.watch(iosReleaseProvider);
    final release = result.value;
    final ready =
        !result.hasError && release != null && release.info.updates(installed);
    if (widget.onlyWhenAvailable && !ready) return const SizedBox.shrink();

    final String status;
    final sameVersion = release?.info.version == installed.version;
    final renewal = sameVersion && release?.info.build == installed.build;
    if (result.hasError) {
      status =
          'Не удалось проверить обновления. Проверьте подключение к интернету.';
    } else if (result.isLoading && !ready) {
      status = 'Проверяем обновления…';
    } else if (release == null) {
      status = 'Обновление пока не опубликовано.';
    } else if (release.info.expired) {
      status = 'Срок подписи опубликованной сборки истёк.';
    } else if (!ready) {
      status = 'Установлена актуальная версия';
    } else {
      final size = (release.size / 1048576)
          .toStringAsFixed(1)
          .replaceFirst('.', ',');
      final description = renewal
          ? 'Обновлена подпись Pulse'
          : 'Доступна версия ${release.info.version} · сборка ${release.info.build}';
      status = '$description · $size МБ';
    }

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!widget.onlyWhenAvailable)
            Text(
              'Pulse ${installed.version} · сборка ${installed.build}',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          Text(status),
          if (ready) ...[
            const SizedBox(height: 4),
            Text(
              _phase ??
                  _message ??
                  'После нажатия подтвердите установку в окне iOS.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            if (_busy) ...[
              LinearProgressIndicator(semanticsLabel: _phase),
              const SizedBox(height: 12),
            ],
            FilledButton.icon(
              key: const Key('install_pulse_update'),
              icon: const Icon(Icons.system_update_alt),
              label: Text(
                _busy
                    ? 'Подождите…'
                    : renewal
                    ? 'Обновить подпись Pulse'
                    : sameVersion
                    ? 'Обновить до сборки ${release.info.build}'
                    : 'Обновить сейчас',
              ),
              onPressed: _busy || result.isLoading
                  ? null
                  : () => _install(channel, release),
            ),
            if (_attempted == release.revision)
              TextButton(
                onPressed: _busy || result.isLoading
                    ? null
                    : () => _install(channel, release, browser: true),
                child: const Text('Открыть страницу установки'),
              ),
          ] else if (!result.isLoading)
            TextButton.icon(
              onPressed: () => ref.invalidate(iosReleaseProvider),
              icon: const Icon(Icons.refresh),
              label: const Text('Проверить обновления'),
            ),
        ],
      ),
    );
  }
}
