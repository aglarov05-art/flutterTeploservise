import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/pending_count_provider.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';

/// Подтверждение выхода в стиле iOS 27.2.1.
///
/// OFFLINE: при выходе неотправленные изменения удаляются (иначе они ушли
/// бы на сервер от имени следующего пользователя). Если такие есть —
/// предупреждаем, сколько именно пропадёт.
Future<bool> confirmLogout(BuildContext context, WidgetRef ref) async {
  final unsynced = ref.read(pendingCountsProvider).value?.unsynced ?? 0;
  final scheme = Theme.of(context).colorScheme;
  final danger = AppTheme.red(context);

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Row(
        children: [
          IosSquircleIcon(
            icon: Icons.logout_rounded,
            color: danger,
            size: 34,
          ),
          const SizedBox(width: 12),
          const Expanded(child: Text('Выход')),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Вы уверены, что хотите выйти из аккаунта?',
            style: TextStyle(color: scheme.onSurface.withAlpha(190), fontSize: 14.5),
          ),
          if (unsynced > 0) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: danger.withAlpha(22),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: danger.withAlpha(65)),
              ),
              child: Text(
                'Не отправлено на сервер: ${pluralChanges(unsynced)}. '
                'При выходе они будут удалены. Чтобы сохранить их, дождитесь '
                'подключения к интернету и синхронизации.',
                style: TextStyle(color: danger, fontSize: 13, height: 1.35),
              ),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Отмена'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: danger),
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(unsynced > 0 ? 'Выйти и удалить' : 'Выйти'),
        ),
      ],
    ),
  );
  return confirmed == true;
}
