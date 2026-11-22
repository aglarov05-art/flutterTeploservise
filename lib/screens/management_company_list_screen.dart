import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/management_company_models.dart';
import '../models/permission_key.dart';
import '../providers/management_company_providers.dart';
import '../services/management_company_service.dart';
import '../services/permission_service.dart';
import '../utils/app_theme.dart';
import '../widgets/ios_ui.dart';
import 'management_company_detail_screen.dart';
import 'management_company_form_screen.dart';

class ManagementCompanyListScreen extends ConsumerStatefulWidget {
  const ManagementCompanyListScreen({super.key});

  @override
  ConsumerState<ManagementCompanyListScreen> createState() =>
      _ManagementCompanyListScreenState();
}

class _ManagementCompanyListScreenState
    extends ConsumerState<ManagementCompanyListScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _deleteCompany(ManagementCompanyResponse company) async {
    if (!ref.read(permissionStateProvider).hasPermission(PermissionKey.managementCompanyDelete)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Нет прав на удаление управляющих компаний'), backgroundColor: Colors.red),
        );
      }
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(context).colorScheme.surface,
        title:
            Text('Удалить УК', style: TextStyle(color: Theme.of(context).colorScheme.onSurface)),
        content: Text(
          'Удалить управляющую компанию «${company.name}»?',
          style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(180)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Удалить',
                style: TextStyle(color: AppTheme.errorRed)),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      try {
        final service = ref.read(managementCompanyServiceProvider);
        await service.deleteManagementCompany(company.id);
        ref.invalidate(managementCompaniesProvider);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('«${company.name}» удалена'),
              backgroundColor: AppTheme.successGreen,
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Ошибка удаления: $e'),
              backgroundColor: AppTheme.errorRed,
            ),
          );
        }
      }
    }
  }

  void _openDetail(ManagementCompanyResponse company) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ManagementCompanyDetailScreen(company: company),
      ),
    );
  }

  void _openCreateForm() async {
    final created = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => const ManagementCompanyFormScreen(),
      ),
    );
    if (created == true) {
      ref.invalidate(managementCompaniesProvider);
    }
  }

  @override
  Widget build(BuildContext context) {
    final companiesAsync = ref.watch(managementCompaniesProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Управляющие компании'),
        actions: [
          if (ref.watch(permissionStateProvider).hasPermission(PermissionKey.managementCompanyCreate))
            IconButton(
              icon: Icon(Icons.add_rounded, color: AppTheme.accent(context)),
              onPressed: _openCreateForm,
              tooltip: 'Добавить УК',
            ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 800),
          child: Column(
            children: [
              // Search bar
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
                child: IosSearchBar(
                  controller: _searchController,
                  hintText: 'Поиск УК…',
                  onChanged: (v) => setState(() => _searchQuery = v),
                ),
              ),

              // List
              Expanded(
                child: companiesAsync.when(
                  loading: () => const Center(child: CircularProgressIndicator()),
                  error: (err, _) => IosEmptyState(
                    icon: Icons.error_outline_rounded,
                    iconColor: AppTheme.red(context),
                    title: 'Ошибка загрузки',
                    subtitle: '$err',
                    action: FilledButton.icon(
                      onPressed: () => ref.invalidate(managementCompaniesProvider),
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('Повторить'),
                    ),
                  ),
                  data: (companies) {
                    // Apply search filter
                    final filtered = _searchQuery.isEmpty
                        ? companies
                        : companies
                            .where((c) => c.name
                                .toLowerCase()
                                .contains(_searchQuery.toLowerCase()))
                            .toList();

                    if (filtered.isEmpty) {
                      return _buildEmptyState();
                    }

                    return RefreshIndicator(
                      onRefresh: () async {
                        ref.invalidate(managementCompaniesProvider);
                      },
                      child: ListView.builder(
                        padding: const EdgeInsets.fromLTRB(16, 2, 16, 24),
                        itemCount: filtered.length,
                        itemBuilder: (context, index) {
                          final company = filtered[index];
                          return _buildCompanyCard(company);
                        },
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCompanyCard(ManagementCompanyResponse company) {
    final housesCount = company.locationUUIDs.length;
    final cs = Theme.of(context).colorScheme;

    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      onTap: () => _openDetail(company),
      child: Row(
        children: [
          IosSquircleIcon(
            icon: Icons.business_rounded,
            color: AppTheme.accent(context),
            size: 42,
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  company.name,
                  style: TextStyle(
                    color: cs.onSurface,
                    fontSize: 15.5,
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Icon(Icons.home_outlined,
                        color: cs.onSurface.withAlpha(115), size: 14),
                    const SizedBox(width: 4),
                    Text(
                      'Домов: $housesCount',
                      style: TextStyle(
                        color: cs.onSurface.withAlpha(135),
                        fontSize: 12.5,
                      ),
                    ),
                    if (company.phone != null &&
                        company.phone!.isNotEmpty) ...[
                      const SizedBox(width: 12),
                      Icon(Icons.phone_outlined,
                          color: cs.onSurface.withAlpha(115), size: 14),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          company.phone!,
                          style: TextStyle(
                            color: cs.onSurface.withAlpha(135),
                            fontSize: 12.5,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          PopupMenuButton<String>(
            icon: Icon(Icons.more_horiz_rounded,
                color: cs.onSurface.withAlpha(120), size: 22),
            onSelected: (value) {
              if (value == 'edit') {
                Navigator.push<bool>(
                  context,
                  MaterialPageRoute(
                    builder: (_) =>
                        ManagementCompanyFormScreen(company: company),
                  ),
                ).then((updated) {
                  if (updated == true) {
                    ref.invalidate(managementCompaniesProvider);
                  }
                });
              } else if (value == 'delete') {
                _deleteCompany(company);
              }
            },
            itemBuilder: (_) => [
              if (ref.read(permissionStateProvider).hasPermission(PermissionKey.managementCompanyUpdate))
                const PopupMenuItem(
                  value: 'edit',
                  child: Row(
                    children: [
                      Icon(Icons.edit_outlined,
                          color: AppTheme.warningOrange, size: 18),
                      SizedBox(width: 10),
                      Text('Редактировать'),
                    ],
                  ),
                ),
              if (ref.read(permissionStateProvider).hasPermission(PermissionKey.managementCompanyDelete))
                const PopupMenuItem(
                  value: 'delete',
                  child: Row(
                    children: [
                      Icon(Icons.delete_outline,
                          color: AppTheme.errorRed, size: 18),
                      SizedBox(width: 10),
                      Text('Удалить',
                          style: TextStyle(color: AppTheme.errorRed)),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    return IosEmptyState(
      icon: Icons.business_rounded,
      iconColor: AppTheme.accent(context),
      title: _searchQuery.isNotEmpty
          ? 'Ничего не найдено'
          : 'Нет управляющих компаний',
      subtitle: _searchQuery.isNotEmpty
          ? 'Попробуйте изменить запрос'
          : 'Добавьте новую УК, нажав +',
    );
  }
}
