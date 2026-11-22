import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/organization_models.dart';
import '../providers/organization_providers.dart';
import '../services/tenant_service.dart';
import '../utils/app_theme.dart';
import '../widgets/ios_ui.dart';
import '../widgets/offline_guard.dart';
import 'backups_screen.dart';
import 'organization_form_screen.dart';

/// Список организаций системы — экран владельца сервиса (суперадмина).
class OrganizationsScreen extends ConsumerWidget {
  const OrganizationsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final organizations = ref.watch(organizationsProvider);
    final currentOrgId = TenantService.currentOrganizationId;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Организации'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            tooltip: 'Обновить',
            onPressed: () => ref.invalidate(organizationsProvider),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openForm(context, ref),
        icon: const Icon(Icons.add_business_rounded),
        label: const Text('Организация'),
      ),
      body: organizations.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => IosEmptyState(
          icon: Icons.error_outline_rounded,
          iconColor: AppTheme.red(context),
          title: 'Не удалось загрузить организации',
          subtitle: '$e',
          action: FilledButton(
            onPressed: () => ref.invalidate(organizationsProvider),
            child: const Text('Повторить'),
          ),
        ),
        data: (list) {
          if (list.isEmpty) {
            return IosEmptyState(
              icon: Icons.apartment_rounded,
              title: 'Организаций пока нет',
              subtitle: 'Создайте первую управляющую компанию',
              action: FilledButton.icon(
                onPressed: () => _openForm(context, ref),
                icon: const Icon(Icons.add_rounded),
                label: const Text('Добавить организацию'),
              ),
            );
          }
          return RefreshIndicator(
            onRefresh: () async => ref.invalidate(organizationsProvider),
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
                  children: [
                    IosGlassCard(
                      padding: const EdgeInsets.all(14),
                      child: Row(
                        children: [
                          IosSquircleIcon(
                            icon: Icons.apartment_rounded,
                            color: AppTheme.green(context),
                            size: 38,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              'Всего организаций: ${list.length}. Данные каждой изолированы — сотрудники '
                              'видят только свою компанию.',
                              style: TextStyle(
                                fontSize: 12.5,
                                height: 1.35,
                                color: Theme.of(context).colorScheme.onSurface.withAlpha(160),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    IosGroupedSection(
                      header: 'Управляющие компании',
                      children: [
                        for (final org in list)
                          _OrganizationTile(
                            org: org,
                            isCurrent: org.id == currentOrgId,
                            onTap: () => _openForm(context, ref, org: org),
                            onBackups: () => Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => OfflineGuard(
                                  feature: 'Резервные копии',
                                  child: BackupsScreen(organization: org),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _openForm(
    BuildContext context,
    WidgetRef ref, {
    OrganizationResponse? org,
  }) async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => OrganizationFormScreen(organization: org),
      ),
    );
    if (changed == true) ref.invalidate(organizationsProvider);
  }
}

class _OrganizationTile extends StatelessWidget {
  final OrganizationResponse org;
  final bool isCurrent;
  final VoidCallback onTap;
  final VoidCallback onBackups;

  const _OrganizationTile({
    required this.org,
    required this.isCurrent,
    required this.onTap,
    required this.onBackups,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final details = <String>[
      if (org.inn != null && org.inn!.isNotEmpty) 'ИНН ${org.inn}',
      'сотрудников: ${org.usersCount}',
    ];

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        child: Row(
          children: [
            IosSquircleIcon(
              icon: org.isActive ? Icons.apartment_rounded : Icons.block_rounded,
              color: org.isActive ? AppTheme.accent(context) : Colors.grey,
              size: 34,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          org.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: cs.onSurface,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (isCurrent) ...[
                        const SizedBox(width: 8),
                        IosStatusPill(label: 'ваша', color: AppTheme.green(context)),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    details.join(' · '),
                    style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(140)),
                  ),
                ],
              ),
            ),
            IconButton(
              icon: const Icon(Icons.backup_outlined, size: 20),
              tooltip: 'Резервные копии',
              onPressed: onBackups,
            ),
            if (org.isActive)
              Icon(Icons.chevron_right_rounded, color: cs.onSurface.withAlpha(85), size: 20)
            else
              IosStatusPill(label: 'отключена', color: AppTheme.orange(context)),
          ],
        ),
      ),
    );
  }
}
