import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../providers/app_update_provider.dart';
import '../utils/app_legal_config.dart';

// Только штатная страница обновления может активировать проверенный
// service worker. Сохраняем текущую вкладку до подтверждения пользователя.
final openWebUpdateProvider = Provider<Future<bool> Function(Uri)>((_) {
  return (url) => launchUrl(url, webOnlyWindowName: '_self');
});

class WebUpdatePanel extends ConsumerWidget {
  const WebUpdatePanel({super.key});

  Future<void> _confirm(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Перейти к обновлению?'),
        content: const Text(
          'Сохраните изменения во всех вкладках Pulse. Эта вкладка откроет '
          'страницу обновления. Несохранённый текст может потеряться.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Продолжить'),
          ),
        ],
      ),
    );
    if (!context.mounted || confirmed != true) return;
    try {
      if (await ref.read(openWebUpdateProvider)(
        Uri.base.resolve('/update.html'),
      )) {
        return;
      }
    } catch (_) {
      // Ошибку открытия показываем в текущей вкладке.
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Не удалось открыть страницу обновления.')),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(webVersionProvider);
    final available = ref.watch(appUpdateVersionProvider);
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Версия сайта ${AppLegalConfig.appVersion}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (available != null) ...[
            Text('Доступна версия $available'),
            const SizedBox(height: 12),
            FilledButton.icon(
              key: const Key('web_update_now'),
              onPressed: () => _confirm(context, ref),
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Обновить сейчас'),
            ),
          ] else if (current.isLoading)
            const Text('Проверяем обновления…')
          else ...[
            Text(
              current.hasError
                  ? 'Не удалось проверить обновления'
                  : 'Открыта актуальная версия сайта',
            ),
            TextButton.icon(
              onPressed: () => ref.invalidate(webVersionProvider),
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Проверить обновления'),
            ),
          ],
        ],
      ),
    );
  }
}
