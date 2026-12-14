import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/organization_models.dart';
import '../providers/organization_providers.dart';
import '../services/tenant_service.dart';
import '../utils/app_theme.dart';
import '../utils/error_message_mapper.dart';
import '../utils/network_errors.dart';
import '../widgets/ios_ui.dart';
import '../widgets/offline_guard.dart';
import '../widgets/organization_function_selector.dart';
import 'backups_screen.dart';
import 'organization_form_screen.dart';

enum _OrganizationFilter { all, active, inactive }

/// Список организаций системы — экран владельца сервиса (суперадмина).
class OrganizationsScreen extends ConsumerStatefulWidget {
  const OrganizationsScreen({super.key});

  @override
  ConsumerState<OrganizationsScreen> createState() =>
      _OrganizationsScreenState();
}

class _OrganizationsScreenState extends ConsumerState<OrganizationsScreen> {
  final TextEditingController _searchController = TextEditingController();
  _OrganizationFilter _filter = _OrganizationFilter.all;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final organizations = ref.watch(organizationsProvider);
    final currentOrgId = TenantService.currentOrganizationId;
    final isWide = MediaQuery.sizeOf(context).width >= 840;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Организации'),
        actions: [
          if (isWide) ...[
            FilledButton.icon(
              onPressed: () => _openForm(context, ref),
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 36),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                ),
              ),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('Организация'),
            ),
            const SizedBox(width: 8),
          ],
          IosCircleIconButton(
            icon: Icons.refresh_rounded,
            tooltip: 'Обновить',
            onPressed: () => ref.invalidate(organizationsProvider),
          ),
          const SizedBox(width: 12),
        ],
      ),
      floatingActionButton: isWide
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _openForm(context, ref),
              icon: const Icon(Icons.add_business_rounded),
              label: const Text('Организация'),
            ),
      body: organizations.when(
        skipLoadingOnReload: true,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => IosEmptyState(
          icon: Icons.error_outline_rounded,
          iconColor: AppTheme.red(context),
          title: 'Не удалось загрузить организации',
          subtitle: isNetworkError(e)
              ? 'На устройстве ещё нет списка организаций. Обновите его при подключении.'
              : ErrorMessageMapper.map(e),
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

          final activeCount = list.where((o) => o.isActive).length;
          final inactiveCount = list.length - activeCount;
          final effectiveFilter =
              inactiveCount == 0 ? _OrganizationFilter.all : _filter;
          final query = _searchController.text.trim().toLowerCase();

          final filtered = list.where((org) {
            switch (effectiveFilter) {
              case _OrganizationFilter.all:
                break;
              case _OrganizationFilter.active:
                if (!org.isActive) return false;
              case _OrganizationFilter.inactive:
                if (org.isActive) return false;
            }
            if (query.isEmpty) return true;
            final nameMatch = org.name.toLowerCase().contains(query);
            final innMatch = (org.inn ?? '').toLowerCase().contains(query);
            return nameMatch || innMatch;
          }).toList();

          return RefreshIndicator(
            onRefresh: () async => ref.invalidate(organizationsProvider),
            child: IosAdaptiveBody(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth;
                  final hPad = AppTheme.pageHorizontalPadding(width);
                  final columns = width >= 1360
                      ? 3
                      : width >= 880
                          ? 2
                          : 1;
                  final sectionHeader = filtered.length == list.length
                      ? 'Управляющие компании'
                      : 'Управляющие компании (${filtered.length} из ${list.length})';

                  return ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: EdgeInsets.fromLTRB(
                      hPad,
                      12,
                      hPad,
                      isWide ? 36 : 96,
                    ),
                    children: [
                      _buildSummaryCard(
                        context,
                        total: list.length,
                        activeCount: activeCount,
                        inactiveCount: inactiveCount,
                      ),
                      const SizedBox(height: 14),
                      _buildSearchAndFilterBar(
                        context,
                        isWide: isWide,
                        hasInactive: inactiveCount > 0,
                        effectiveFilter: effectiveFilter,
                      ),
                      const SizedBox(height: 18),
                      if (filtered.isEmpty)
                        IosGlassCard(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: IosEmptyState(
                            icon: Icons.search_off_rounded,
                            iconColor:
                                Theme.of(context).colorScheme.onSurfaceVariant,
                            title: 'Организации не найдены',
                            subtitle:
                                'Попробуйте изменить запрос или сбросить фильтр',
                            action: OutlinedButton(
                              onPressed: () => setState(() {
                                _searchController.clear();
                                _filter = _OrganizationFilter.all;
                              }),
                              child: const Text('Сбросить'),
                            ),
                          ),
                        )
                      else if (columns == 1)
                        IosGroupedSection(
                          header: sectionHeader,
                          dividerIndent: 64,
                          children: [
                            for (final org in filtered)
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
                        )
                      else ...[
                        IosSectionHeader(sectionHeader),
                        for (int row = 0;
                            row < (filtered.length / columns).ceil();
                            row++) ...[
                          if (row > 0) const SizedBox(height: 12),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              for (int col = 0; col < columns; col++) ...[
                                if (col > 0) const SizedBox(width: 12),
                                Expanded(
                                  child: (row * columns + col) < filtered.length
                                      ? IosGlassCard(
                                          tintColor: filtered[row * columns + col]
                                                      .id ==
                                                  currentOrgId
                                              ? AppTheme.green(context)
                                              : null,
                                          child: _OrganizationTile(
                                            org: filtered[row * columns + col],
                                            isCurrent:
                                                filtered[row * columns + col]
                                                        .id ==
                                                    currentOrgId,
                                            onTap: () => _openForm(
                                              context,
                                              ref,
                                              org: filtered[row * columns + col],
                                            ),
                                            onBackups: () => Navigator.push(
                                              context,
                                              MaterialPageRoute(
                                                builder: (_) => OfflineGuard(
                                                  feature: 'Резервные копии',
                                                  child: BackupsScreen(
                                                    organization: filtered[
                                                        row * columns + col],
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        )
                                      : const SizedBox.shrink(),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ],
                    ],
                  );
                },
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildSummaryCard(
    BuildContext context, {
    required int total,
    required int activeCount,
    required int inactiveCount,
  }) {
    final cs = Theme.of(context).colorScheme;
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);

    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IosSquircleIcon(
            icon: Icons.apartment_rounded,
            color: green,
            size: 40,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      'Всего организаций: $total',
                      style: TextStyle(
                        color: cs.onSurface,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    IosStatusPill(
                      label: 'Активных: $activeCount',
                      color: green,
                      showDot: true,
                    ),
                    if (inactiveCount > 0)
                      IosStatusPill(
                        label: 'Отключено: $inactiveCount',
                        color: orange,
                        showDot: true,
                      ),
                  ],
                ),
                const SizedBox(height: 5),
                Text(
                  'Данные каждой организации изолированы — сотрудники видят только свою компанию.',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.35,
                    color: cs.onSurface.withAlpha(155),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchAndFilterBar(
    BuildContext context, {
    required bool isWide,
    required bool hasInactive,
    required _OrganizationFilter effectiveFilter,
  }) {
    final searchBar = IosSearchBar(
      controller: _searchController,
      hintText: 'Поиск по названию или ИНН',
      onChanged: (_) => setState(() {}),
      onClear: () => setState(() {}),
    );

    if (!hasInactive) return searchBar;

    final segmented = IosSegmentedControl<_OrganizationFilter>(
      segments: const {
        _OrganizationFilter.all: 'Все',
        _OrganizationFilter.active: 'Активные',
        _OrganizationFilter.inactive: 'Отключённые',
      },
      selected: effectiveFilter,
      onChanged: (value) => setState(() => _filter = value),
    );

    if (isWide) {
      return Row(
        children: [
          Expanded(flex: 5, child: searchBar),
          const SizedBox(width: 12),
          Expanded(flex: 4, child: segmented),
        ],
      );
    }

    return Column(
      children: [
        searchBar,
        const SizedBox(height: 10),
        segmented,
      ],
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
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final muted = cs.onSurfaceVariant;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              IosSquircleIcon(
                icon: org.isActive
                    ? Icons.apartment_rounded
                    : Icons.block_rounded,
                color: org.isActive ? accent : muted,
                size: 36,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      org.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: org.isActive
                            ? cs.onSurface
                            : cs.onSurface.withAlpha(160),
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.15,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        if (isCurrent)
                          IosStatusPill(
                            label: 'Ваша',
                            color: green,
                            showDot: true,
                          ),
                        IosStatusPill(
                          label: org.organizationFunction.shortLabel,
                          color: organizationFunctionColor(
                            context,
                            org.organizationFunction,
                          ),
                          icon: organizationFunctionIcon(
                            org.organizationFunction,
                          ),
                        ),
                        if (!org.isActive)
                          IosStatusPill(
                            label: 'Отключена',
                            color: orange,
                            showDot: true,
                          ),
                        if (org.inn != null && org.inn!.isNotEmpty)
                          IosStatusPill(
                            label: 'ИНН ${org.inn}',
                            color: muted,
                          ),
                        IosStatusPill(
                          label: '${org.usersCount} сотр.',
                          color: muted,
                          icon: Icons.people_outline_rounded,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              IosCircleIconButton(
                icon: Icons.backup_outlined,
                tooltip: 'Резервные копии',
                size: 34,
                iconSize: 18,
                onPressed: onBackups,
              ),
              const SizedBox(width: 6),
              Icon(
                Icons.chevron_right_rounded,
                color: cs.onSurface.withAlpha(85),
                size: 20,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
