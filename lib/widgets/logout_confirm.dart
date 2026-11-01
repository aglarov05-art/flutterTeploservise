import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/pending_count_provider.dart';
import '../utils/app_theme.dart';

/// Подтверждение выхода.
///
/// OFFLINE: при выходе неотправленные изменения удаляются (иначе они ушли
/// бы на сервер от имени следующего пользователя). Если такие есть —
/// предупреждаем, сколько именно пропадёт.
Future<bool> confirmLogout(BuildContext context, WidgetRef ref) async {
  final unsynced = ref.read(pendingCountsProvider).value?.unsynced ?? 0;
  final scheme = Theme.of(context).colorScheme;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: scheme.surface,
      title: Text('Выход', style: TextStyle(color: scheme.onSurface)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Вы уверены, что хотите выйти из аккаунта?',
            style: TextStyle(color: scheme.onSurface.withAlpha(180)),
          ),
          if (unsynced > 0) ...[
            const SizedBox(height: 12),
            Text(
              'Не отправлено на сервер: ${pluralChanges(unsynced)}. '
              'При выходе они будут удалены. Чтобы сохранить их, дождитесь '
              'подключения к интернету и синхронизации.',
              style: const TextStyle(color: AppTheme.errorRed),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Отмена'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(unsynced > 0 ? 'Выйти и удалить' : 'Выйти',
              style: const TextStyle(color: AppTheme.errorRed)),
        ),
      ],
    ),
  );
  return confirmed == true;
}
