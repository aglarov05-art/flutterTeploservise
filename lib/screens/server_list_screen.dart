import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import '../services/server_manager.dart';
import '../utils/app_theme.dart';
import '../widgets/cashier_financial_guard.dart';
import '../widgets/ios_ui.dart';
import 'add_server_screen.dart';

class ServerPickerSheet extends StatelessWidget {
  const ServerPickerSheet({super.key});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      // Заголовку и действию внизу нужно место даже в альбомном окне.
      final h = constraints.maxHeight;
      Widget panel(ScrollController? controller) => ClipRRect(
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetCornerRadius),
        ),
        child: ServerListScreen(scrollController: controller),
      );
      if (h < 450) {
        return FractionallySizedBox(heightFactor: 0.98, child: panel(null));
      }
      return DraggableScrollableSheet(
        initialChildSize: (410 / h).clamp(0.55, 0.9),
        minChildSize: (310 / h).clamp(0.35, 0.9),
        maxChildSize: 0.9,
        expand: false,
        builder: (_, controller) => panel(controller),
      );
    });
  }
}

class ServerListScreen extends ConsumerWidget {
  final ScrollController? scrollController;

  const ServerListScreen({super.key, this.scrollController});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final serverState =
        ref.watch(serverStateProvider).value ?? ref.read(serverManagerProvider).state;
    final servers = serverState.servers;
    final activeId = serverState.activeServer?.id;
    final theme = Theme.of(context);

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: SafeArea(
        child: Column(
          children: [
            IosSheetHeader(
              title: 'Выбор сервера',
              subtitle: MediaQuery.sizeOf(context).height < 450
                  ? null
                  : servers.isEmpty
                  ? 'Добавьте сервер организации'
                  : 'Выберите сервер или откройте меню действий справа',
              subtitleMaxLines: 2,
              icon: Icons.dns_rounded,
              iconColor: AppTheme.accent(context),
            ),

            // Server list or empty state
            Expanded(
              child: servers.isEmpty
                  ? SingleChildScrollView(
                      controller: scrollController,
                      child: IosEmptyState(
                        icon: Icons.dns_rounded,
                        iconColor: AppTheme.accent(context),
                        title: 'Нет сохранённых серверов',
                        subtitle:
                            'Добавьте сервер теплоснабжающей организации для начала работы',
                      ),
                    )
                  : ListView.builder(
                      controller: scrollController,
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                      itemCount: servers.length,
                      itemBuilder: (context, index) {
                        final server = servers[index];
                        final isActive = server.id == activeId;
                        return _ServerTile(
                          server: server,
                          isActive: isActive,
                          onTap: () async {
                            if (!isActive) {
                              final allowed = await CashierFinancialGuard
                                  .confirmOrganizationSwitch(context, ref);
                              if (!allowed || !context.mounted) return;
                            }
                            await ref.read(serverManagerProvider).selectServer(server.id);
                            if (context.mounted) Navigator.pop(context);
                          },
                          onDelete: () => _confirmDelete(context, ref, server),
                          onEdit: () => _openEditServer(context, server),
                        );
                      },
                    ),
            ),

            // Add button
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
              child: SizedBox(
                width: double.infinity,
                height: 52,
                child: FilledButton.icon(
                  onPressed: () => _openAddServer(context),
                  icon: const Icon(Icons.add_circle_rounded, size: 20),
                  label: const Text('Добавить сервер'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _openAddServer(BuildContext context) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const AddServerScreen()),
    );
  }

  void _openEditServer(BuildContext context, ServerEntry server) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => AddServerScreen(editingServer: server),
      ),
    );
  }

  void _confirmDelete(BuildContext context, WidgetRef ref, ServerEntry server) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удалить сервер?'),
        content: Text('«${server.name}» будет удалён из списка.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.red(context)),
            onPressed: () async {
              await ref.read(serverManagerProvider).deleteServer(server.id);
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
  }
}

class _ServerTile extends StatelessWidget {
  final ServerEntry server;
  final bool isActive;
  final VoidCallback onTap;
  final VoidCallback onDelete;
  final VoidCallback onEdit;

  const _ServerTile({
    required this.server,
    required this.isActive,
    required this.onTap,
    required this.onDelete,
    required this.onEdit,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final narrow = MediaQuery.sizeOf(context).width < 480;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppTheme.cardCornerRadius),
        child: Slidable(
          key: ValueKey(server.id),
          endActionPane: ActionPane(
            motion: const BehindMotion(),
            extentRatio: 0.48,
            children: [
              CustomSlidableAction(
                onPressed: (_) => onEdit(),
                backgroundColor: AppTheme.orange(context),
                foregroundColor: Colors.white,
                child: const Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.edit_rounded, size: 21),
                    SizedBox(height: 3),
                    Text('Изменить', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
              CustomSlidableAction(
                onPressed: (_) => onDelete(),
                backgroundColor: AppTheme.red(context),
                foregroundColor: Colors.white,
                child: const Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.delete_rounded, size: 21),
                    SizedBox(height: 3),
                    Text('Удалить', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
            ],
          ),
          child: IosGlassCard(
            tintColor: isActive ? green : null,
            onTap: onTap,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            child: Row(
              children: [
                if (!narrow) ...[
                  IosSquircleIcon(
                    icon: Icons.dns_rounded,
                    color: isActive ? green : accent,
                    size: 38,
                  ),
                  const SizedBox(width: 13),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        server.name,
                        style: TextStyle(
                          color: colorScheme.onSurface,
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -0.2,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        server.displayURL,
                        style: TextStyle(
                          color: colorScheme.onSurface.withAlpha(140),
                          fontSize: 12.5,
                        ),
                      ),
                      if (isActive && narrow) ...[
                        const SizedBox(height: 4),
                        IosStatusPill(label: 'Активен', color: green, showDot: true),
                      ],
                    ],
                  ),
                ),
                if (isActive && !narrow) ...[
                  const SizedBox(width: 8),
                  IosStatusPill(label: 'Активен', color: green, showDot: true),
                ],
                const SizedBox(width: 6),
                IosCirclePopupMenuButton<String>(
                  key: ValueKey('server_actions_${server.id}'),
                  icon: Icons.more_horiz_rounded,
                  tooltip: 'Действия с сервером',
                  size: 30,
                  iconSize: 17,
                  onSelected: (action) {
                    if (action == 'edit') onEdit();
                    if (action == 'delete') onDelete();
                  },
                  itemBuilder: (ctx) => [
                    PopupMenuItem(
                      value: 'edit',
                      child: Row(
                        children: [
                          Icon(Icons.edit_rounded,
                              size: 18, color: AppTheme.orange(ctx)),
                          const SizedBox(width: 10),
                          const Text('Изменить'),
                        ],
                      ),
                    ),
                    PopupMenuItem(
                      value: 'delete',
                      child: Row(
                        children: [
                          Icon(Icons.delete_outline_rounded,
                              size: 18, color: AppTheme.red(ctx)),
                          const SizedBox(width: 10),
                          Text(
                            'Удалить',
                            style: TextStyle(color: AppTheme.red(ctx)),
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
      ),
    );
  }
}
