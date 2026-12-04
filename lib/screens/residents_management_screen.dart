import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/legal_case_models.dart';
import '../models/permission_key.dart';
import '../services/base_api_service.dart';
import '../services/permission_service.dart';
import '../utils/app_theme.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/create_user_sheet.dart';
import '../widgets/ios_ui.dart';
import '../widgets/legal_case_badge.dart';
import '../widgets/legal_case_sheet.dart';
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
  final _scrollCtrl = ScrollController();
  Timer? _debounce;
  String _statusFilter = 'all'; // all, ACTIVE, BLOCKED
  bool _onlyCourtDecision = false;

  @override
  void initState() {
    super.initState();
    _load();
    subscribeRealtime(
      {'resident', 'resident_profile', 'payment_promise', 'account', 'legal_case'},
      onEvents: (_) => _load(silent: true),
    );
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    final savedOffset =
        (silent && _scrollCtrl.hasClients) ? _scrollCtrl.offset : null;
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
      if (_onlyCourtDecision) params['has_court_decision'] = true;

      final resp = await dio.get('/residents', queryParameters: params);
      if (!mounted) return;
      if (resp.statusCode == 200) {
        setState(() {
          _residents = (resp.data as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
          _error = null;
          _isLoading = false;
        });
        if (savedOffset != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (_scrollCtrl.hasClients) {
              _scrollCtrl.jumpTo(
                savedOffset.clamp(0.0, _scrollCtrl.position.maxScrollExtent),
              );
            }
          });
        }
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
    final canReadLegal = perms.hasPermission(PermissionKey.legalCaseRead);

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
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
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
                    const SizedBox(height: 6),
                    FilterChip(
                      key: const ValueKey('residents_filter_court_decision'),
                      visualDensity: VisualDensity.compact,
                      avatar: Icon(
                        Icons.gavel_rounded,
                        size: 15,
                        color: _onlyCourtDecision ? AppTheme.red(context) : null,
                      ),
                      label: const Text('Суд. решение', style: TextStyle(fontSize: 12)),
                      selected: _onlyCourtDecision,
                      selectedColor: AppTheme.red(context).withAlpha(45),
                      onSelected: (v) {
                        setState(() => _onlyCourtDecision = v);
                        _load();
                      },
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
                                  controller: _scrollCtrl,
                                  padding:
                                      const EdgeInsets.fromLTRB(16, 2, 16, 32),
                                  itemCount: _residents.length,
                                  itemBuilder: (ctx, i) => _buildCard(
                                    _residents[i],
                                    canUpdate: canUpdate,
                                    canDelete: canDelete,
                                    canReadLegal: canReadLegal,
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
    required bool canReadLegal,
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
    final legalCase = LegalCaseSummary.tryFromDynamic(r['legal_case']);
    final hasCourtDecision = r['has_court_decision'] == true;
    final casesSummary = ((r['legal_cases_summary'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final isActiveDecision =
        (legalCase?.isActiveCourtDecision ?? false) ||
        (legalCase == null && hasCourtDecision);
    final hasVisibleLegalBadge =
        isActiveDecision || (legalCase != null && legalCase.isInWork);
    final hasAnyAccountRef =
        casesSummary.isNotEmpty ||
        legalCase?.accountId != null ||
        account.isNotEmpty;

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

    final hasMenuActions = canUpdate || canDelete || (canReadLegal && hasAnyAccountRef);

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
                if (hasVisibleLegalBadge) ...[
                  const SizedBox(height: 5),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      LegalCaseStatusBadge(
                        legalCase: legalCase,
                        hasCourtDecisionFallback: hasCourtDecision,
                        compact: true,
                        onTap: canReadLegal
                            ? () => _openLegalCaseForResident(r)
                            : null,
                      ),
                      if (casesSummary.length > 1)
                        for (final c in casesSummary) ...[
                          Builder(
                            builder: (_) {
                              final cSum = LegalCaseSummary.fromJson(c);
                              if (!cSum.isActiveCourtDecision && !cSum.isInWork) {
                                return const SizedBox.shrink();
                              }
                              final accNum =
                                  (c['account_number'] ?? cSum.accountId ?? '')
                                      .toString();
                              final cColor = cSum.isActiveCourtDecision
                                  ? AppTheme.red(context)
                                  : cSum.stage.color(context);
                              return InkWell(
                                onTap: canReadLegal && cSum.accountId != null
                                    ? () => _openLegalCaseByAccountId(
                                          accountId: cSum.accountId!,
                                          accountNumber: accNum,
                                          fio: fullName,
                                          address: addressParts.join(', '),
                                          initialSummary: cSum,
                                        )
                                    : null,
                                borderRadius: BorderRadius.circular(10),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: cColor.withAlpha(22),
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color: cColor.withAlpha(90),
                                      width: 0.7,
                                    ),
                                  ),
                                  child: Text(
                                    'Л/С $accNum: ${cSum.isActiveCourtDecision ? 'Суд. решение' : cSum.stage.shortLabel}',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w600,
                                      color: cColor,
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ],
                    ],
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
                if (canReadLegal && hasAnyAccountRef)
                  PopupMenuItem(
                    value: 'legal_case',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        Icons.gavel_rounded,
                        color: isActiveDecision
                            ? AppTheme.red(menuCtx)
                            : AppTheme.systemPurple,
                      ),
                      title: const Text('Судебно-претензионная работа'),
                    ),
                  ),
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
      case 'legal_case':
        _openLegalCaseForResident(r);
        break;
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

  Future<void> _openLegalCaseByAccountId({
    required int accountId,
    String? accountNumber,
    String? fio,
    String? address,
    LegalCaseSummary? initialSummary,
  }) async {
    final updated = await showLegalCaseSheet(
      context,
      accountId: accountId,
      accountNumber: accountNumber,
      fio: fio,
      address: address,
      initialSummary: initialSummary,
    );
    if (!mounted || updated == null) return;
    await _load(silent: true);
  }

  Future<void> _openLegalCaseForResident(Map<String, dynamic> r) async {
    final fullName = (r['full_name'] ?? r['username'] ?? '').toString();
    final address = (r['address'] ?? '').toString();
    final casesSummary = ((r['legal_cases_summary'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();

    // Несколько ЛС с делами — даём выбрать конкретный ЛС
    if (casesSummary.length > 1) {
      final picked = await showModalBottomSheet<Map<String, dynamic>>(
        context: context,
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              IosSheetHeader(
                title: 'Выберите лицевой счёт',
                subtitle: fullName,
                icon: Icons.gavel_rounded,
                iconColor: AppTheme.systemPurple,
                onClose: () => Navigator.pop(ctx),
              ),
              for (final c in casesSummary)
                Builder(
                  builder: (_) {
                    final sum = LegalCaseSummary.fromJson(c);
                    final accNum =
                        (c['account_number'] ?? sum.accountId ?? '').toString();
                    return ListTile(
                      leading: Icon(
                        Icons.receipt_long_rounded,
                        color: sum.isActiveCourtDecision
                            ? AppTheme.red(ctx)
                            : AppTheme.accent(ctx),
                      ),
                      title: Text('Л/С $accNum'),
                      subtitle: Text(
                        sum.isRecovered
                            ? sum.recoveryStatus.label
                            : sum.stage.label,
                      ),
                      trailing: LegalCaseStatusBadge(
                        legalCase: sum,
                        compact: true,
                        showRecovered: true,
                      ),
                      onTap: () => Navigator.pop(ctx, c),
                    );
                  },
                ),
              const SizedBox(height: 12),
            ],
          ),
        ),
      );
      if (picked == null || !mounted) return;
      final sum = LegalCaseSummary.fromJson(picked);
      if (sum.accountId == null) return;
      await _openLegalCaseByAccountId(
        accountId: sum.accountId!,
        accountNumber: picked['account_number']?.toString(),
        fio: fullName,
        address: address,
        initialSummary: sum,
      );
      return;
    }

    final primary = LegalCaseSummary.tryFromDynamic(r['legal_case']);
    if (primary?.accountId != null) {
      final accNum = casesSummary.isNotEmpty
          ? casesSummary.first['account_number']?.toString()
          : r['account_number']?.toString();
      await _openLegalCaseByAccountId(
        accountId: primary!.accountId!,
        accountNumber: accNum,
        fio: fullName,
        address: address,
        initialSummary: primary,
      );
      return;
    }

    // Если дело ещё не заведено — находим ЛС по номеру счёта жильца
    final accNum = (r['account_number'] ?? '').toString().trim();
    if (accNum.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('У жильца не привязан лицевой счёт')),
        );
      }
      return;
    }
    try {
      final resp = await ref.read(dioProvider).get(
        '/accounts/',
        queryParameters: {'search': accNum, 'limit': 20},
      );
      if (!mounted) return;
      final list = (resp.data is List ? resp.data as List : const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      final match = list.firstWhere(
        (a) => (a['account_number'] ?? '').toString().trim() == accNum,
        orElse: () => list.isNotEmpty ? list.first : const {},
      );
      final accId = (match['id'] as num?)?.toInt();
      if (accId == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Лицевой счёт $accNum не найден')),
        );
        return;
      }
      await _openLegalCaseByAccountId(
        accountId: accId,
        accountNumber: accNum,
        fio: fullName,
        address: match['address']?.toString() ?? address,
      );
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
