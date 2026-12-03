import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/permission_key.dart';
import '../services/base_api_service.dart';
import '../services/permission_service.dart';
import '../utils/app_theme.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/create_user_sheet.dart';
import '../widgets/ios_ui.dart';
import '../widgets/resident_form_sheet.dart';

/// Экран управления жильцами — список, создание, редактирование, блокировка
class ResidentsManagementScreen extends ConsumerStatefulWidget {
  const ResidentsManagementScreen({super.key});

  @override
  ConsumerState<ResidentsManagementScreen> createState() =>
      _ResidentsManagementScreenState();
}

class _ResidentsManagementScreenState
    extends ConsumerState<ResidentsManagementScreen>
    with RealtimeScreenMixin<ResidentsManagementScreen> {
  List<Map<String, dynamic>> _residents = [];
  bool _isLoading = true;
  String? _error;
  final _searchCtrl = TextEditingController();
  Timer? _debounce;
  String _statusFilter = 'all'; // all, ACTIVE, BLOCKED

  @override
  void initState() {
    super.initState();
    _load();
    subscribeRealtime(
      {'resident', 'resident_profile', 'payment_promise', 'account'},
      onEvents: (_) => _load(silent: true),
    );
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }
    try {
      final dio = ref.read(dioProvider);
      final params = <String, dynamic>{'limit': 500};
      if (_searchCtrl.text.trim().isNotEmpty) {
        params['search'] = _searchCtrl.text.trim();
      }
      if (_statusFilter != 'all') params['status'] = _statusFilter;

      final resp = await dio.get('/residents', queryParameters: params);
      if (!mounted) return;
      if (resp.statusCode == 200) {
        setState(() {
          _residents = (resp.data as List).cast<Map<String, dynamic>>();
          _error = null;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      if (!silent || _residents.isEmpty) {
        setState(() {
          _error = formatRegisterError(e);
          _isLoading = false;
        });
      }
    }
  }

  void _onSearchChanged() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () {
      if (mounted) _load();
    });
  }

  @override
  Widget build(BuildContext context) {
    final perms = ref.watch(permissionStateProvider);
    final canCreate =
        !perms.isLoaded || perms.hasPermission(PermissionKey.residentCreate);
    final canUpdate =
        !perms.isLoaded || perms.hasPermission(PermissionKey.residentUpdate);
    final canDelete =
        !perms.isLoaded || perms.hasPermission(PermissionKey.residentDelete);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Управление жильцами'),
        actions: [
          IosCircleIconButton(
            icon: Icons.refresh_rounded,
            tooltip: 'Обновить',
            onPressed: _load,
          ),
          if (canCreate) ...[
            const SizedBox(width: 8),
            IosCircleIconButton(
              icon: Icons.person_add_alt_1_outlined,
              iconColor: AppTheme.accent(context),
              tooltip: 'Добавить жильца',
              onPressed: () => _editResident(null),
            ),
          ],
          const SizedBox(width: 12),
        ],
      ),
      body: Center(
        child: IosAdaptiveBody(
          child: Column(
            children: [
              // Поиск
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: IosSearchBar(
                  controller: _searchCtrl,
                  hintText: 'Поиск по ФИО, логину, адресу, Л/С...',
                  onChanged: (_) {
                    setState(() {});
                    _onSearchChanged();
                  },
                  onClear: _load,
                ),
              ),
              // Фильтры
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: IosSegmentedControl<String>(
                        segments: const {
                          'all': 'Все',
                          'ACTIVE': 'Активные',
                          'BLOCKED': 'Блок.',
                        },
                        selected: _statusFilter,
                        onChanged: (v) {
                          setState(() => _statusFilter = v);
                          _load();
                        },
                      ),
                    ),
                    const SizedBox(width: 10),
                    IosStatusPill(
                      label: '${_residents.length} чел.',
                      color: AppTheme.accent(context),
                    ),
                  ],
                ),
              ),
              // Список
              Expanded(
                child: _isLoading
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null
                        ? IosEmptyState(
                            icon: Icons.error_outline_rounded,
                            iconColor: AppTheme.red(context),
                            title: 'Ошибка загрузки',
                            subtitle: _error!,
                            action: FilledButton.icon(
                              onPressed: _load,
                              icon: const Icon(Icons.refresh_rounded, size: 18),
                              label: const Text('Повторить'),
                            ),
                          )
                        : _residents.isEmpty
                            ? IosEmptyState(
                                icon: Icons.people_outline_rounded,
                                iconColor: AppTheme.accent(context),
                                title: 'Нет жильцов',
                                subtitle: _searchCtrl.text.isNotEmpty
                                    ? 'Попробуйте изменить поисковый запрос'
                                    : 'Создайте первую учётную запись жильца',
                                action: (_searchCtrl.text.isEmpty && canCreate)
                                    ? FilledButton.icon(
                                        onPressed: () => _editResident(null),
                                        icon: const Icon(
                                          Icons.person_add_alt_1_rounded,
                                          size: 18,
                                        ),
                                        label: const Text('Добавить жильца'),
                                      )
                                    : null,
                              )
                            : RefreshIndicator(
                                onRefresh: _load,
                                child: ListView.builder(
                                  padding:
                                      const EdgeInsets.fromLTRB(16, 2, 16, 32),
                                  itemCount: _residents.length,
                                  itemBuilder: (ctx, i) => _buildCard(
                                    _residents[i],
                                    canUpdate: canUpdate,
                                    canDelete: canDelete,
                                  ),
                                ),
                              ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCard(
    Map<String, dynamic> r, {
    required bool canUpdate,
    required bool canDelete,
  }) {
    final cs = Theme.of(context).colorScheme;
    final fullName = (r['full_name'] ?? r['username'] ?? '').toString();
    final username = (r['username'] ?? '').toString();
    final isBlocked = r['is_blocked'] == true;
    final isActive = r['is_active'] == true;
    final address = (r['address'] ?? '').toString();
    final apartment = (r['apartment'] ?? '').toString();
    final phone = (r['phone_number'] ?? '').toString();
    final account = (r['account_number'] ?? '').toString();
    final email = (r['email'] ?? '').toString();

    final addressParts = <String>[
      if (address.isNotEmpty) address,
      if (apartment.isNotEmpty) 'кв. $apartment',
    ];
    final metaParts = <String>[
      if (username.isNotEmpty && username != fullName) '@$username',
      if (addressParts.isNotEmpty) addressParts.join(', '),
      if (account.isNotEmpty) 'Л/С: $account',
    ];
    final contactParts = <String>[
      if (phone.isNotEmpty) phone,
      if (email.isNotEmpty) email,
    ];

    final statusColor = isBlocked
        ? AppTheme.red(context)
        : !isActive
            ? cs.onSurface.withAlpha(110)
            : AppTheme.green(context);

    final hasMenuActions = canUpdate || canDelete;

    return IosGlassCard(
      margin: const EdgeInsets.symmetric(vertical: 4),
      tintColor: isBlocked ? AppTheme.red(context) : null,
      onTap: canUpdate ? () => _editResident(r) : null,
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IosSquircleIcon(
            icon: isBlocked ? Icons.block_rounded : Icons.person_rounded,
            color: statusColor,
            size: 38,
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
                        fullName,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 15,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    IosStatusPill(
                      label: isBlocked
                          ? 'Заблокирован'
                          : isActive
                              ? 'Активен'
                              : 'Неактивен',
                      color: statusColor,
                    ),
                  ],
                ),
                if (metaParts.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    metaParts.join(' • '),
                    style: TextStyle(
                      fontSize: 12,
                      color: cs.onSurface.withAlpha(145),
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
                if (contactParts.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    contactParts.join(' • '),
                    style: TextStyle(
                      fontSize: 12,
                      color: cs.onSurface.withAlpha(120),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
                if (r['promise_to_pay'] == true) ...[
                  const SizedBox(height: 5),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.handshake_outlined,
                        size: 14,
                        color: AppTheme.orange(context),
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          'Обещание оплатить${r['promise_date'] != null ? ' до ${r['promise_date']}' : ''}',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: AppTheme.orange(context),
                            fontWeight: FontWeight.w600,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          if (hasMenuActions)
            PopupMenuButton<String>(
              icon: Icon(
                Icons.more_horiz_rounded,
                color: cs.onSurface.withAlpha(150),
              ),
              onSelected: (v) => _onAction(v, r),
              itemBuilder: (menuCtx) => [
                if (canUpdate) ...[
                  const PopupMenuItem(
                    value: 'edit',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.edit_rounded),
                      title: Text('Редактировать'),
                    ),
                  ),
                  if (!isBlocked)
                    PopupMenuItem(
                      value: 'block',
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          Icons.block_rounded,
                          color: AppTheme.red(menuCtx),
                        ),
                        title: const Text('Заблокировать'),
                      ),
                    )
                  else
                    PopupMenuItem(
                      value: 'unblock',
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          Icons.check_circle_rounded,
                          color: AppTheme.green(menuCtx),
                        ),
                        title: const Text('Разблокировать'),
                      ),
                    ),
                  const PopupMenuItem(
                    value: 'password',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.vpn_key_rounded),
                      title: Text('Сменить пароль'),
                    ),
                  ),
                ],
                if (canDelete)
                  PopupMenuItem(
                    value: 'delete',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        Icons.delete_rounded,
                        color: AppTheme.red(menuCtx),
                      ),
                      title: Text(
                        'Удалить',
                        style: TextStyle(color: AppTheme.red(menuCtx)),
                      ),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  void _onAction(String action, Map<String, dynamic> r) {
    final id = r['id'] as int;
    final name = (r['full_name'] ?? r['username'] ?? '').toString();
    switch (action) {
      case 'edit':
        _editResident(r);
        break;
      case 'block':
        _blockResident(id, true);
        break;
      case 'unblock':
        _blockResident(id, false);
        break;
      case 'password':
        _changePassword(id, name);
        break;
      case 'delete':
        _deleteResident(id, name);
        break;
    }
  }

  Future<void> _editResident(Map<String, dynamic>? existing) async {
    final isNew = existing == null;
    final saved = await showResidentFormSheet(context, existing: existing);
    if (saved == null || !mounted) return;

    final label = (saved['username'] ?? saved['full_name'] ?? '').toString();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          isNew
              ? 'Жилец${label.isNotEmpty ? ' $label' : ''} создан'
              : 'Жилец${label.isNotEmpty ? ' $label' : ''} обновлён',
        ),
        backgroundColor: AppTheme.green(context),
      ),
    );
    _load();
  }

  Future<void> _blockResident(int id, bool block) async {
    try {
      final dio = ref.read(dioProvider);
      await dio.post('/residents/$id/${block ? "block" : "unblock"}');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(block ? 'Жилец заблокирован' : 'Жилец разблокирован'),
            backgroundColor:
                block ? AppTheme.red(context) : AppTheme.green(context),
          ),
        );
      }
      _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(formatRegisterError(e)),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
    }
  }

  Future<void> _changePassword(int id, String displayName) async {
    final changed = await showAdminChangePasswordSheet(
      context,
      subtitle: displayName,
      onSave: (newPassword) async {
        final dio = ref.read(dioProvider);
        await dio.post(
          '/residents/$id/change-password',
          data: {'new_password': newPassword},
        );
      },
    );
    if (changed && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Пароль${displayName.isNotEmpty ? ' $displayName' : ''} изменён'),
          backgroundColor: AppTheme.green(context),
        ),
      );
    }
  }

  Future<void> _deleteResident(int id, String name) async {
    final ok = await showIosConfirmDialog(
      context,
      title: 'Удалить жильца?',
      message: 'Удалить «$name»? Это действие нельзя отменить.',
      confirmLabel: 'Удалить',
      isDestructive: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!ok) return;

    try {
      final dio = ref.read(dioProvider);
      await dio.delete('/residents/$id');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Жилец удалён')),
        );
      }
      _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(formatRegisterError(e)),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
    }
  }
}
