import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/chat_hidden_users_service.dart';
import '../utils/app_theme.dart';
import '../widgets/ios_ui.dart';

/// Экран управления скрытыми собеседниками в чатах инцидентов
/// (App Store Review Guideline 1.2).
class HiddenUsersScreen extends ConsumerWidget {
  const HiddenUsersScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hiddenMap = ref.watch(chatHiddenUsersProvider);
    final entries = hiddenMap.entries.toList()
      ..sort((a, b) => a.value.toLowerCase().compareTo(b.value.toLowerCase()));
    final accent = AppTheme.accent(context);
    final onSurface = Theme.of(context).colorScheme.onSurface;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Скрытые пользователи'),
        centerTitle: true,
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: IosAdaptiveBody(
          child: entries.isEmpty
              ? const IosEmptyState(
                  icon: Icons.visibility_outlined,
                  title: 'Нет скрытых пользователей',
                  subtitle:
                      'Если скрыть собеседника в чате инцидента, его сообщения перестанут отображаться, а вернуть их можно здесь в 1 клик.',
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
                  children: [
                    IosGlassCard(
                      padding: const EdgeInsets.all(14),
                      child: Text(
                        'Сообщения скрытых пользователей сворачиваются только на вашем устройстве и не влияют на работу других сотрудников организации.',
                        style: TextStyle(
                          fontSize: 13,
                          color: onSurface.withAlpha(170),
                          height: 1.35,
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    IosGroupedSection(
                      header: 'Скрытые собеседники (${entries.length})',
                      dividerIndent: 52,
                      children: [
                        for (final item in entries)
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 10,
                            ),
                            child: Row(
                              children: [
                                IosSquircleIcon(
                                  icon: Icons.visibility_off_outlined,
                                  color: AppTheme.orange(context),
                                  size: 34,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Text(
                                    item.value,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: onSurface,
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                TextButton(
                                  key: ValueKey('unhide_user_${item.key}'),
                                  onPressed: () async {
                                    await ref
                                        .read(chatHiddenUsersProvider.notifier)
                                        .unhideAuthor(item.key);
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            'Сообщения пользователя «${item.value}» снова отображаются',
                                          ),
                                        ),
                                      );
                                    }
                                  },
                                  style: TextButton.styleFrom(
                                    foregroundColor: accent,
                                  ),
                                  child: const Text('Показать'),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}
