import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/base_api_service.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';

class ManagementCompanySelectionDialog extends ConsumerStatefulWidget {
  const ManagementCompanySelectionDialog({super.key});

  @override
  ConsumerState<ManagementCompanySelectionDialog> createState() => _ManagementCompanySelectionDialogState();
}

class _ManagementCompanySelectionDialogState extends ConsumerState<ManagementCompanySelectionDialog> {
  final TextEditingController _searchController = TextEditingController();
  List<dynamic> _companies = [];
  bool _isLoading = false;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _loadCompanies();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadCompanies() async {
    setState(() => _isLoading = true);
    try {
      final dio = ref.read(dioProvider);
      final response = await dio.get('/management-companies/');
      setState(() {
        _companies = response.data as List;
        _isLoading = false;
      });
    } catch (e) {
      setState(() => _isLoading = false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка загрузки УК: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _companies.where((c) {
      final name = (c['name'] as String).toLowerCase();
      return name.contains(_query.toLowerCase());
    }).toList();

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 40),
      child: Container(
        width: 500,
        decoration: BoxDecoration(
          color: Theme.of(context).scaffoldBackgroundColor,
          borderRadius: BorderRadius.circular(AppTheme.sheetCornerRadius),
          border: Border.all(
            color: AppTheme.glassBorder(context),
            width: AppTheme.cardBorderWidth,
          ),
          boxShadow: AppTheme.cardShadow(context),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            IosSheetHeader(
              title: 'Выбрать УК / УО',
              icon: Icons.business_rounded,
              iconColor: AppTheme.accent(context),
              showHandle: false,
              onClose: () => Navigator.pop(context),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: IosSearchBar(
                controller: _searchController,
                hintText: 'Поиск УК...',
                onChanged: (value) => setState(() => _query = value),
              ),
            ),
            Expanded(
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : filtered.isEmpty
                      ? IosEmptyState(
                          icon: Icons.business_rounded,
                          iconColor: AppTheme.accent(context),
                          title: 'УК не найдены',
                          subtitle: _query.isNotEmpty
                              ? 'Попробуйте изменить поисковый запрос'
                              : null,
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                          itemCount: filtered.length,
                          itemBuilder: (context, index) {
                            final company = filtered[index];
                            return _buildCompanyCard(company);
                          },
                        ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCompanyCard(Map<String, dynamic> company) {
    final cs = Theme.of(context).colorScheme;
    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      onTap: () => Navigator.pop(context, company),
      child: Row(
        children: [
          IosSquircleIcon(
            icon: Icons.business_rounded,
            color: AppTheme.accent(context),
            size: 38,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  company['name'] ?? 'Без названия',
                  style: TextStyle(
                    color: cs.onSurface,
                    fontSize: 15.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (company['address'] != null) ...[
                  const SizedBox(height: 3),
                  Text(
                    company['address'],
                    style: TextStyle(
                      color: cs.onSurface.withAlpha(140),
                      fontSize: 12.5,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ],
            ),
          ),
          Icon(Icons.chevron_right_rounded, color: cs.onSurface.withAlpha(90), size: 20),
        ],
      ),
    );
  }
}
