import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/base_api_service.dart';
import '../services/snapshot_pagination.dart';
import '../utils/app_theme.dart';
import '../utils/realtime_screen_mixin.dart';
import 'ios_ui.dart';

class ManagementCompanySelectionDialog extends ConsumerStatefulWidget {
  const ManagementCompanySelectionDialog({super.key});

  @override
  ConsumerState<ManagementCompanySelectionDialog> createState() =>
      _ManagementCompanySelectionDialogState();
}

class _ManagementCompanySelectionDialogState
    extends ConsumerState<ManagementCompanySelectionDialog>
    with RealtimeScreenMixin<ManagementCompanySelectionDialog> {
  final TextEditingController _searchController = TextEditingController();
  List<Map<String, dynamic>> _companies = [];
  int _request = 0;
  bool _isLoading = false;
  String _query = '';
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _loadCompanies();
    subscribeRealtime(
      {'management_company'},
      onEvents: (_) => _loadCompanies(silent: true),
    );
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadCompanies({bool silent = false}) async {
    final request = ++_request;
    if (!silent) {
      setState(() {
        _isLoading = true;
        _errorMessage = null;
      });
    }
    try {
      final companies = await readDirectoryRows(
        ref.read(dioProvider),
        '/management-companies/',
        isCurrent: () => mounted && request == _request,
      );
      if (!mounted || request != _request) return;
      setState(() {
        _companies = companies;
        _isLoading = false;
        _errorMessage = null;
      });
    } catch (e) {
      if (!mounted || request != _request) return;
      if (!silent || _companies.isEmpty) {
        setState(() {
          _isLoading = false;
          _errorMessage = 'Не удалось загрузить список управляющих компаний.';
        });
      }
    }
  }

  void _clearSearch() {
    _searchController.clear();
    setState(() => _query = '');
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accent(context);
    final red = AppTheme.red(context);
    final q = _query.trim().toLowerCase();
    final filtered = _companies.where((c) {
      if (q.isEmpty) return true;
      final name = (c['name']?.toString() ?? '').toLowerCase();
      final address = (c['address']?.toString() ?? '').toLowerCase();
      final director = (c['director']?.toString() ?? '').toLowerCase();
      final phone = (c['phone']?.toString() ?? '').toLowerCase();
      return name.contains(q) ||
          address.contains(q) ||
          director.contains(q) ||
          phone.contains(q);
    }).toList();

    final String? subtitle;
    if (_isLoading || _errorMessage != null) {
      subtitle = null;
    } else if (_companies.isEmpty) {
      subtitle = 'Список пуст';
    } else if (q.isNotEmpty) {
      subtitle = 'Найдено ${filtered.length} из ${_companies.length}';
    } else {
      subtitle = 'Организаций: ${_companies.length}';
    }

    return IosDialogShell(
      maxWidth: 600,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 28),
      child: Column(
        children: [
          IosSheetHeader(
            title: 'Выбрать УК / УО',
            subtitle: subtitle,
            icon: Icons.business_rounded,
            iconColor: accent,
            showHandle: false,
            actions: [
              if (!_isLoading)
                IosCircleIconButton(
                  icon: Icons.refresh_rounded,
                  tooltip: 'Обновить',
                  size: 32,
                  iconSize: 17,
                  onPressed: _loadCompanies,
                ),
            ],
            onClose: () => Navigator.pop(context),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
            child: IosSearchBar(
              controller: _searchController,
              hintText: 'Поиск по названию, адресу или телефону...',
              onChanged: (value) => setState(() => _query = value),
              onClear: () => setState(() => _query = ''),
            ),
          ),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _errorMessage != null
                    ? IosEmptyState(
                        icon: Icons.cloud_off_rounded,
                        iconColor: red,
                        title: 'Ошибка загрузки',
                        subtitle: _errorMessage,
                        action: FilledButton.icon(
                          onPressed: _loadCompanies,
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Повторить'),
                        ),
                      )
                    : filtered.isEmpty
                        ? IosEmptyState(
                            icon: q.isNotEmpty
                                ? Icons.search_off_rounded
                                : Icons.business_rounded,
                            iconColor: accent,
                            title: 'УК не найдены',
                            subtitle: q.isNotEmpty
                                ? 'По запросу «${_query.trim()}» ничего не найдено'
                                : 'Список управляющих компаний пуст',
                            action: q.isNotEmpty
                                ? OutlinedButton.icon(
                                    onPressed: _clearSearch,
                                    icon: const Icon(Icons.close_rounded, size: 18),
                                    label: const Text('Сбросить поиск'),
                                  )
                                : OutlinedButton.icon(
                                    onPressed: _loadCompanies,
                                    icon: const Icon(Icons.refresh_rounded, size: 18),
                                    label: const Text('Повторить'),
                                  ),
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                            itemCount: filtered.length,
                            itemBuilder: (context, index) {
                              return _buildCompanyCard(filtered[index]);
                            },
                          ),
          ),
        ],
      ),
    );
  }

  Widget _buildCompanyCard(Map<String, dynamic> company) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);

    final rawName = company['name']?.toString().trim() ?? '';
    final name = rawName.isNotEmpty ? rawName : 'Без названия';
    final address = company['address']?.toString().trim() ?? '';
    final phone = company['phone']?.toString().trim() ?? '';
    final director = company['director']?.toString().trim() ?? '';
    final locations = company['location_uuids'];
    final housesCount = locations is List ? locations.length : 0;

    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 10),
      borderRadius: 18,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      onTap: () => Navigator.pop(context, company),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          IosSquircleIcon(
            icon: Icons.business_rounded,
            color: accent,
            size: 38,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: cs.onSurface,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.15,
                  ),
                ),
                if (address.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      Icon(
                        Icons.location_on_outlined,
                        size: 13.5,
                        color: cs.onSurface.withAlpha(125),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          address,
                          style: TextStyle(
                            color: cs.onSurface.withAlpha(140),
                            fontSize: 12.5,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ],
                if (director.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    director,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: cs.onSurface.withAlpha(125),
                      fontSize: 12,
                    ),
                  ),
                ],
                if (housesCount > 0 || phone.isNotEmpty) ...[
                  const SizedBox(height: 7),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      if (housesCount > 0)
                        IosStatusPill(
                          label: '$housesCount д.',
                          color: accent,
                          icon: Icons.apartment_rounded,
                        ),
                      if (phone.isNotEmpty)
                        IosStatusPill(
                          label: phone,
                          color: AppTheme.systemIndigo,
                          icon: Icons.phone_rounded,
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: AppTheme.subtleFill(context),
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: Icon(
              Icons.chevron_right_rounded,
              color: cs.onSurface.withAlpha(120),
              size: 18,
            ),
          ),
        ],
      ),
    );
  }
}
