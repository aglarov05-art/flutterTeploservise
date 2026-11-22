import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/management_company_models.dart';
import '../providers/management_company_providers.dart';
import '../services/management_company_service.dart';
import '../utils/app_theme.dart';
import '../widgets/ios_ui.dart';
import 'management_company_form_screen.dart';

class ManagementCompanyDetailScreen extends ConsumerStatefulWidget {
  final ManagementCompanyResponse company;

  const ManagementCompanyDetailScreen({super.key, required this.company});

  @override
  ConsumerState<ManagementCompanyDetailScreen> createState() =>
      _ManagementCompanyDetailScreenState();
}

class _ManagementCompanyDetailScreenState
    extends ConsumerState<ManagementCompanyDetailScreen> {
  late ManagementCompanyResponse _company;

  @override
  void initState() {
    super.initState();
    _company = widget.company;
  }

  Future<void> _refresh() async {
    try {
      final service = ref.read(managementCompanyServiceProvider);
      final updated = await service.getManagementCompany(_company.id);
      if (mounted) {
        setState(() => _company = updated);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка обновления: $e'),
            backgroundColor: AppTheme.errorRed,
          ),
        );
      }
    }
  }

  Future<void> _openEditForm() async {
    final updated = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => ManagementCompanyFormScreen(company: _company),
      ),
    );
    if (updated == true) {
      ref.invalidate(managementCompaniesProvider);
      await _refresh();
    }
  }

  Future<void> _deleteCompany() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(context).colorScheme.surface,
        title:
            Text('Удалить УК', style: TextStyle(color: Theme.of(context).colorScheme.onSurface)),
        content: Text(
          'Удалить управляющую компанию «${_company.name}»?',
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
        await service.deleteManagementCompany(_company.id);
        ref.invalidate(managementCompaniesProvider);
        if (mounted) {
          Navigator.pop(context);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('«${_company.name}» удалена'),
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

  void _copyToClipboard(String text, String label) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('$label скопировано'),
        duration: const Duration(seconds: 1),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _company.name,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            icon: Icon(Icons.edit_outlined, color: AppTheme.accent(context)),
            onPressed: _openEditForm,
            tooltip: 'Редактировать',
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 740),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 10),

                  // Header card with icon and name
                  _buildHeaderCard(),

                  const SizedBox(height: 20),

                  // Contact info
                  _buildSectionHeader('Контактная информация'),
                  _buildInfoCard([
                    if (_company.phone != null && _company.phone!.isNotEmpty)
                      _buildInfoRow(
                        icon: Icons.phone_rounded,
                        iconColor: AppTheme.green(context),
                        label: 'Телефон',
                        value: _company.phone!,
                        onTap: () =>
                            _copyToClipboard(_company.phone!, 'Телефон'),
                      ),
                    if (_company.email != null && _company.email!.isNotEmpty)
                      _buildInfoRow(
                        icon: Icons.email_rounded,
                        iconColor: AppTheme.accent(context),
                        label: 'Email',
                        value: _company.email!,
                        onTap: () => _copyToClipboard(_company.email!, 'Email'),
                      ),
                    if (_company.address != null && _company.address!.isNotEmpty)
                      _buildInfoRow(
                        icon: Icons.location_on_rounded,
                        iconColor: AppTheme.red(context),
                        label: 'Адрес',
                        value: _company.address!,
                        onTap: () =>
                            _copyToClipboard(_company.address!, 'Адрес'),
                      ),
                    if (_company.director != null &&
                        _company.director!.isNotEmpty)
                      _buildInfoRow(
                        icon: Icons.person_rounded,
                        iconColor: Colors.indigo,
                        label: 'Директор',
                        value: _company.director!,
                      ),
                  ]),

                  const SizedBox(height: 20),

                  // Statistics
                  _buildSectionHeader('Статистика'),
                  _buildStatsRow(),

                  // Notes
                  if (_company.notes != null && _company.notes!.isNotEmpty) ...[
                    const SizedBox(height: 20),
                    _buildSectionHeader('Заметки'),
                    IosGlassCard(
                      padding: const EdgeInsets.all(16),
                      child: SizedBox(
                        width: double.infinity,
                        child: Text(
                          _company.notes!,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.onSurface.withAlpha(190),
                            fontSize: 15,
                            height: 1.4,
                          ),
                        ),
                      ),
                    ),
                  ],

                  const SizedBox(height: 32),

                  // Delete button
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: OutlinedButton.icon(
                      onPressed: _deleteCompany,
                      icon: const Icon(Icons.delete_outline_rounded, size: 20),
                      label: const Text('Удалить компанию',
                          style: TextStyle(
                              fontSize: 16, fontWeight: FontWeight.w600)),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppTheme.red(context),
                        side: BorderSide(color: AppTheme.red(context).withAlpha(90)),
                      ),
                    ),
                  ),

                  const SizedBox(height: 40),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeaderCard() {
    return IosGlassCard(
      padding: const EdgeInsets.all(18),
      child: Row(
        children: [
          IosSquircleIcon(
            icon: Icons.business_rounded,
            color: AppTheme.accent(context),
            size: 54,
            iconSize: 28,
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _company.name,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurface,
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.2,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 4),
                Text(
                  'ID: ${_company.id}',
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurface.withAlpha(110),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(String title) {
    return IosSectionHeader(title);
  }

  Widget _buildInfoCard(List<Widget> children) {
    if (children.isEmpty) {
      return IosGlassCard(
        padding: const EdgeInsets.all(16),
        child: SizedBox(
          width: double.infinity,
          child: Text(
            'Нет контактной информации',
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurface.withAlpha(115),
              fontSize: 14,
            ),
          ),
        ),
      );
    }

    return IosGroupedSection(
      dividerIndent: 58,
      children: children,
    );
  }

  Widget _buildInfoRow({
    required IconData icon,
    required Color iconColor,
    required String label,
    required String value,
    VoidCallback? onTap,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              IosSquircleIcon(icon: icon, color: iconColor, size: 32),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        color: cs.onSurface.withAlpha(120),
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      value,
                      style: TextStyle(
                        color: cs.onSurface,
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
              if (onTap != null)
                Icon(Icons.copy_rounded,
                    color: cs.onSurface.withAlpha(90), size: 17),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStatsRow() {
    final housesCount = _company.locationUUIDs.length;

    return Row(
      children: [
        Expanded(
          child: _buildStatCard(
            icon: Icons.home_rounded,
            label: 'Домов',
            value: '$housesCount',
            color: AppTheme.green(context),
          ),
        ),
      ],
    );
  }

  Widget _buildStatCard({
    required IconData icon,
    required String label,
    required String value,
    required Color color,
  }) {
    return IosGlassCard(
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          IosSquircleIcon(icon: icon, color: color, size: 42),
          const SizedBox(width: 14),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                value,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurface,
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                label,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurface.withAlpha(125),
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
