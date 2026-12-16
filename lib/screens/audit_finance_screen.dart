import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/action_log_models.dart';
import '../providers/action_log_providers.dart';
import '../services/action_log_service.dart';
import '../services/tenant_service.dart';
import '../models/finance_action.dart';
import '../utils/finance_audit.dart';
import '../utils/app_theme.dart';
import '../utils/error_message_mapper.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/ios_ui.dart';
import '../widgets/finance_audit_card.dart';

/// Экран аудита операций с лицевыми счетами, платёжными документами, кассой,
/// тарифами, льготами, субсидиями, доп. услугами и сведениями ГИС ПД.
/// Доступен из Настройки → Платёжные документы → Аудит операций.
class AuditFinanceScreen extends ConsumerStatefulWidget {
  final int? initialUserId;

  const AuditFinanceScreen({super.key, this.initialUserId});

  @override
  ConsumerState<AuditFinanceScreen> createState() => _AuditFinanceScreenState();
}

class _AuditFinanceScreenState extends ConsumerState<AuditFinanceScreen>
    with RealtimeScreenMixin<AuditFinanceScreen> {
  static final _allFinanceEntityTypes = financeEntities.join(',');

  int? _selectedUserId;
  String? _selectedCategory; // null = все финансовые сущности
  String? _selectedActionType;
  String _selectedPeriod = 'all'; // all | today | 7d | 30d
  final int _pageSize = 50;
  List<ActionLogEntry> _allLogs = [];
  bool _isInitialLoading = true;
  String? _loadError;
  bool _hasMore = true;
  bool _isLoadingMore = false;
  bool _flushing = false;
  int _loadRequestId = 0;
  ModalRoute<dynamic>? _details;
  ProviderSubscription<int?>? _orgSub;
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounce;
  String _searchQuery = '';

  static const List<_FilterOption> _categoryOptions = [
    _FilterOption('Все', null),
    _FilterOption('Платёжные документы', 'payment_document'),
    _FilterOption('Кассовые операции', 'cashier_operation'),
    _FilterOption('Лицевые счета', 'account'),
    _FilterOption('Тарифы', 'tariff'),
    _FilterOption('Льготы', 'benefit'),
    _FilterOption('Субсидии', 'subsidy'),
    _FilterOption('Доп. услуги', 'extra_service,extra_service_subscriber,account_extra_service'),
    _FilterOption(
      'ГИС (пени и долги)',
      'gis_pd_penalty,gis_pd_debt,gis_pd_energy,gis_pd_requisite',
    ),
    _FilterOption('Приборы учёта и показания', 'meter,meter_value,meter_reading'),
    _FilterOption('Уведомления о долге', 'debt_notice'),
    _FilterOption('Судебная работа', 'legal_case'),
    _FilterOption('Сверка по чекам', 'receipt_reconcile'),
  ];

  static const List<_FilterOption> _periodOptions = [
    _FilterOption('За всё время', 'all'),
    _FilterOption('Сегодня', 'today'),
    _FilterOption('7 дней', '7d'),
    _FilterOption('30 дней', '30d'),
  ];

  static const List<_FilterOption> _actionOptions = [
    _FilterOption('Все', null),
    _FilterOption('Оплата', 'payment'),
    _FilterOption('Автораспределение оплаты', 'pay_auto'),
    _FilterOption('Отмена', 'undo'),
    _FilterOption('Восстановление', 'redo'),
    _FilterOption('Перерасчёт', 'recalc'),
    _FilterOption('Начисление', 'charge'),
    _FilterOption('Корректировка', 'correction'),
    _FilterOption('Создание', 'create'),
    _FilterOption('Обновление', 'update'),
    _FilterOption('Удаление', 'delete'),
    _FilterOption('Закрытие периода', 'period_close'),
    _FilterOption('Отмена закрытия', 'period_close_undo'),
    _FilterOption('Удаление периодов', 'period_delete'),
    _FilterOption('Разбивка долга', 'debt_backfill'),
    _FilterOption('Отмена разбивки долга', 'debt_backfill_undo'),
    _FilterOption('Исправление периодов оплаты', 'fix_declared_periods'),
    _FilterOption('Массовое обновление', 'reload'),
    _FilterOption('Массовое удаление', 'delete_all'),
    _FilterOption('Смена этапа (суд)', 'stage_changed'),
    _FilterOption('Изменение данных дела', 'case_updated'),
    _FilterOption('Сброс дела', 'case_reset'),
    _FilterOption('Загрузка решения суда', 'file_uploaded'),
    _FilterOption('Замена решения суда', 'file_replaced'),
    _FilterOption('Удаление решения суда', 'file_deleted'),
    _FilterOption('Взыскано (вручную)', 'recovered_manual'),
    _FilterOption('Отмена взыскания вручную', 'unrecovered_manual'),
    _FilterOption('Взыскано (авто)', 'recovered_auto_payment'),
    _FilterOption('Возврат из взысканных', 'reopened_auto_undo'),
    _FilterOption('Новый цикл взыскания', 'new_cycle_started'),
    _FilterOption('Сканирование чека', 'reconcile_scan'),
    _FilterOption('Применение сверки по чеку', 'reconcile_apply'),
    _FilterOption('Откат сверки по чеку', 'reconcile_undo'),
    _FilterOption('Сдвиг расчётного периода', 'org_period_shift'),
    _FilterOption('Поверка ПУ', 'verify'),
    _FilterOption('Замена ПУ', 'replace'),
    _FilterOption('Архивация ПУ', 'archive'),
    _FilterOption('Восстановление ПУ', 'restore'),
    _FilterOption('Отмена показания', 'cancel'),
    _FilterOption('Ведомость показаний', 'batch_upsert'),
  ];

  @override
  void initState() {
    super.initState();
    _selectedUserId = widget.initialUserId;
    _scrollController.addListener(_onScroll);
    _loadLogs();
    WidgetsBinding.instance.addPostFrameCallback((_) => _requestFlush());
    _orgSub = ref.listenManual<int?>(
      currentOrganizationProvider,
      (prev, next) {
        if (prev != next && mounted) {
          final details = _details;
          if (details != null && details.isActive) details.navigator?.removeRoute(details);
          _selectedUserId = null;
          ref.invalidate(actionLogUsersProvider);
          _resetAndLoad();
        }
      },
    );
    subscribeRealtime(
      {
        ...financeEntities,
        'system',
      },
      readsFromServer: true,
      onEvents: (_) {
        ref.invalidate(actionLogUsersProvider);
        _loadLogs(silent: true);
      },
    );
  }

  @override
  void dispose() {
    _orgSub?.close();
    _scrollController.dispose();
    _searchController.dispose();
    _searchDebounce?.cancel();
    super.dispose();
  }

  void _onScroll() {
    if (_scrollController.position.pixels >=
            _scrollController.position.maxScrollExtent - 200 &&
        !_isLoadingMore &&
        _hasMore) {
      _loadMore();
    }
  }

  DateTime? _resolveDateFrom() {
    final now = DateTime.now();
    return switch (_selectedPeriod) {
      'today' => DateTime(now.year, now.month, now.day),
      '7d' => now.subtract(const Duration(days: 7)),
      '30d' => now.subtract(const Duration(days: 30)),
      _ => null,
    };
  }

  String get _effectiveEntityType => _selectedCategory ?? _allFinanceEntityTypes;

  Future<void> _requestFlush() async {
    setState(() => _flushing = true);
    try {
      final service = ref.read(actionLogServiceProvider);
      await service.requestFlush();
    } catch (_) {}
    if (mounted) setState(() => _flushing = false);
  }

  void _resetAndLoad() {
    setState(() {
      _allLogs = [];
      _hasMore = true;
      _isLoadingMore = false;
      _loadError = null;
    });
    _loadLogs();
  }

  Future<void> _loadLogs({bool silent = false}) async {
    final reqId = ++_loadRequestId;
    final savedScroll =
        (silent && _scrollController.hasClients) ? _scrollController.offset : null;
    final fetchLimit = silent
        ? (_allLogs.length > _pageSize ? _allLogs.length : _pageSize)
            .clamp(_pageSize, 500)
        : _pageSize;

    if (!silent) {
      setState(() {
        _isInitialLoading = true;
        _isLoadingMore = false;
        _loadError = null;
      });
    } else if (_isLoadingMore) {
      setState(() => _isLoadingMore = false);
    }

    try {
      final service = ref.read(actionLogServiceProvider);
      final logs = await service.getActionLogs(
        limit: fetchLimit,
        offset: 0,
        userId: _selectedUserId,
        entityType: _effectiveEntityType,
        actionType: _selectedActionType,
        search: _searchQuery.isEmpty ? null : _searchQuery,
        dateFrom: _resolveDateFrom(),
      );
      if (!mounted || reqId != _loadRequestId) return;
      setState(() {
        _allLogs = logs;
        _hasMore = logs.length >= fetchLimit;
        _isInitialLoading = false;
        _isLoadingMore = false;
        _loadError = null;
      });
      if (savedScroll != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && reqId == _loadRequestId && _scrollController.hasClients) {
            final maxExt = _scrollController.position.maxScrollExtent;
            _scrollController.jumpTo(savedScroll.clamp(0.0, maxExt));
          }
        });
      }
    } catch (e) {
      if (!mounted || reqId != _loadRequestId) return;
      if (silent && _allLogs.isNotEmpty) return;
      setState(() {
        _loadError = ErrorMessageMapper.map(e);
        _isInitialLoading = false;
        _isLoadingMore = false;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_isLoadingMore || !_hasMore) return;
    final reqId = _loadRequestId;
    setState(() => _isLoadingMore = true);
    try {
      final service = ref.read(actionLogServiceProvider);
      final nextOffset = _allLogs.length;
      final newLogs = await service.getActionLogs(
        limit: _pageSize,
        offset: nextOffset,
        userId: _selectedUserId,
        entityType: _effectiveEntityType,
        actionType: _selectedActionType,
        search: _searchQuery.isEmpty ? null : _searchQuery,
        dateFrom: _resolveDateFrom(),
      );
      // Запоздалый ответ не должен разблокировать уже начатую новую страницу.
      if (!mounted || reqId != _loadRequestId) return;
      final existingIds = _allLogs.map((l) => l.id).toSet();
      final deduped = newLogs.where((l) => !existingIds.contains(l.id)).toList();
      setState(() {
        _allLogs.addAll(deduped);
        _hasMore = newLogs.length >= _pageSize;
        _isLoadingMore = false;
      });
    } catch (_) {
      if (mounted && reqId == _loadRequestId) setState(() => _isLoadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final usersAsync = ref.watch(actionLogUsersProvider);

    return Scaffold(
      appBar: AppBar(
        title: const FittedBox(fit: BoxFit.scaleDown, child: Text('Аудит операций')),
        actions: [
          if (_flushing)
            const Padding(
              padding: EdgeInsets.only(right: 14),
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          IosCircleIconButton(
            icon: Icons.refresh_rounded,
            tooltip: 'Обновить',
            onPressed: () {
              _requestFlush();
              _resetAndLoad();
            },
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: Center(
        child: IosAdaptiveBody(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: IosSearchBar(
                  controller: _searchController,
                  hintText: 'ЛС, сотрудник, причина или адрес',
                  onChanged: (text) {
                    setState(() {});
                    _searchDebounce?.cancel();
                    _searchDebounce =
                        Timer(const Duration(milliseconds: 400), () {
                      final trimmed = text.trim();
                      if (trimmed != _searchQuery) {
                        setState(() => _searchQuery = trimmed);
                        _resetAndLoad();
                      }
                    });
                  },
                  onSubmitted: () {
                    _searchDebounce?.cancel();
                    final trimmed = _searchController.text.trim();
                    if (trimmed != _searchQuery) {
                      setState(() => _searchQuery = trimmed);
                      _resetAndLoad();
                    }
                  },
                  onClear: () {
                    _searchDebounce?.cancel();
                    setState(() => _searchQuery = '');
                    _resetAndLoad();
                  },
                ),
              ),
              _buildFilterBar(usersAsync),
              Expanded(
                child: _isInitialLoading
                    ? const Center(child: CircularProgressIndicator())
                    : _loadError != null && _allLogs.isEmpty
                        ? IosEmptyState(
                            icon: Icons.error_outline_rounded,
                            iconColor: AppTheme.red(context),
                            title: 'Ошибка загрузки',
                            subtitle: _loadError!,
                            action: FilledButton.icon(
                              onPressed: _resetAndLoad,
                              icon: const Icon(Icons.refresh_rounded, size: 18),
                              label: const Text('Повторить'),
                            ),
                          )
                        : _buildLogList(usersAsync.asData?.value ?? const []),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFilterBar(AsyncValue<List<ActionLogUser>> usersAsync) {
    final filters = [
      _buildDropdown<String>(
        value: _selectedPeriod,
        items: _periodOptions.map((o) {
          return DropdownMenuItem<String>(
            value: o.value ?? 'all',
            child: Text(o.label, style: const TextStyle(fontSize: 13)),
          );
        }).toList(),
        onChanged: (v) {
          _selectedPeriod = v ?? 'all';
          _resetAndLoad();
        },
        hint: 'Период',
      ),
      _buildDropdown<String?>(
        value: _selectedCategory,
        items: _categoryOptions.map((o) {
          return DropdownMenuItem<String?>(
            value: o.value,
            child: Text(o.label, style: const TextStyle(fontSize: 13)),
          );
        }).toList(),
        onChanged: (v) {
          _selectedCategory = v;
          _resetAndLoad();
        },
        hint: 'Категория',
      ),
      _buildDropdown<String?>(
        value: _selectedActionType,
        items: _actionOptions.map((o) {
          return DropdownMenuItem<String?>(
            value: o.value,
            child: Text(o.label, style: const TextStyle(fontSize: 13)),
          );
        }).toList(),
        onChanged: (v) {
          _selectedActionType = v;
          _resetAndLoad();
        },
        hint: 'Действие',
      ),
      usersAsync.whenOrNull(
            data: (users) {
              final items = <DropdownMenuItem<int?>>[
                const DropdownMenuItem<int?>(
                  value: null,
                  child: Text('Все пользователи',
                      style: TextStyle(fontSize: 13)),
                ),
                if (_selectedUserId != null && !users.any((u) => u.id == _selectedUserId))
                  DropdownMenuItem<int?>(
                    value: _selectedUserId,
                    child: Text('Сотрудник #$_selectedUserId', style: const TextStyle(fontSize: 13)),
                  ),
                ...users.map((u) => DropdownMenuItem<int?>(
                      value: u.id,
                      child: Text(u.displayName,
                          style: const TextStyle(fontSize: 13)),
                    )),
              ];
              return _buildDropdown<int?>(
                value: _selectedUserId,
                items: items,
                onChanged: (v) {
                  _selectedUserId = v;
                  _resetAndLoad();
                },
                hint: 'Пользователь',
              );
            },
          ) ??
          const SizedBox.shrink(),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: LayoutBuilder(builder: (context, constraints) {
        final columns = constraints.maxWidth < 680 ? 2 : 4;
        final width = (constraints.maxWidth - 8 * (columns - 1)) / columns;
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final filter in filters) SizedBox(width: width, child: filter),
          ],
        );
      }),
    );
  }

  Widget _buildDropdown<T>({
    required T value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
    required String hint,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
            color: AppTheme.glassBorder(context),
            width: AppTheme.cardBorderWidth),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          items: items,
          isExpanded: true,
          itemHeight: null,
          selectedItemBuilder: (context) => [
            for (final item in items)
              Align(
                alignment: Alignment.centerLeft,
                child: DefaultTextStyle.merge(
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  child: item.value == null ? Text(hint) : item.child,
                ),
              ),
          ],
          onChanged: onChanged,
          dropdownColor: cs.surface,
          isDense: true,
          hint: Text(hint,
              style:
                  TextStyle(fontSize: 13, color: cs.onSurface.withAlpha(140))),
          style: TextStyle(
              fontSize: 13, fontWeight: FontWeight.w500, color: cs.onSurface),
        ),
      ),
    );
  }

  Widget _buildLogList(List<ActionLogUser> users) {
    final directory = {for (final user in users) user.id: user.displayName};
    if (_allLogs.isEmpty) {
      return IosEmptyState(
        icon: Icons.history_edu_rounded,
        iconColor: AppTheme.systemIndigo,
        title: 'Нет записей аудита',
        subtitle:
            'Операции с лицевыми счетами и платёжными документами будут отображаться здесь',
      );
    }

    return RefreshIndicator(
      onRefresh: () async {
        _requestFlush();
        _resetAndLoad();
      },
      child: ListView.separated(
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: _allLogs.length + (_hasMore ? 1 : 0),
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (context, index) {
          if (index >= _allLogs.length) {
            return const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            );
          }
          return FinanceAuditCard(
            audit: FinanceAudit(_allLogs[index], directory),
            onRoute: (route) => _details = route,
          );
        },
      ),
    );
  }

}

class _FilterOption {
  final String label;
  final String? value;
  const _FilterOption(this.label, this.value);
}
