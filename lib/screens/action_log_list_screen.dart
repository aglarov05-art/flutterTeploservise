import 'dart:async';
import 'dart:math' as math;
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../database/offline_identity.dart';
import '../models/action_log_models.dart';
import '../models/permission_key.dart';
import '../services/permission_service.dart';
import '../providers/action_log_providers.dart';
import '../services/action_log_service.dart';
import '../services/realtime_event_bus.dart';
import '../services/tenant_service.dart';
import '../utils/app_theme.dart';
import '../widgets/ios_ui.dart';
import 'operation_jobs_screen.dart';
import 'package:intl/intl.dart';

class ActionLogListScreen extends ConsumerStatefulWidget {
  final int? initialUserId;

  const ActionLogListScreen({super.key, this.initialUserId});

  @override
  ConsumerState<ActionLogListScreen> createState() =>
      _ActionLogListScreenState();
}

class _ActionLogListScreenState extends ConsumerState<ActionLogListScreen> {
  int? _selectedUserId;
  String? _selectedEntityType;
  String? _selectedActionType;
  String _selectedPeriod = 'all';
  final int _pageSize = 50;
  // В смещение следующих страниц входят только подтверждённые строки.
  List<ActionLogEntry> _allLogs = [];
  final _liveLogs = <int, ActionLogEntry>{};
  bool get _hasLogs => _allLogs.isNotEmpty || _liveLogs.isNotEmpty;
  bool _sessionEnded = false;
  bool _denied = false;
  bool _confirmedAccess = false;
  bool get _blocked => _sessionEnded || _denied;
  ModalRoute<dynamic>? _details;
  bool _isLoading = true;
  bool _hasMore = true;
  bool _isLoadingMore = false;
  bool _flushing = false;
  String? _error;
  int _loadEpoch = 0;
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounce;
  String _searchQuery = '';

  static const List<_EntityOption> _entityOptions = [
    _EntityOption('Все объекты', null),
    _EntityOption('Котельные', 'boiler_house'),
    _EntityOption('Дома', 'saved_location'),
    _EntityOption('Инциденты', 'incident'),
    _EntityOption('Пользователи', 'user'),
    _EntityOption('Лицевые счета', 'account'),
    _EntityOption('УК', 'management_company'),
    _EntityOption('Платёжные документы', 'payment_document'),
    _EntityOption('Касса', 'cashier_operation'),
    _EntityOption('Тарифы', 'tariff'),
    _EntityOption('Объявления', 'resident_announcement'),
    _EntityOption('Судебная работа', 'legal_case'),
    _EntityOption('Сверка по чекам', 'receipt_reconcile'),
  ];

  static const List<_EntityOption> _actionOptions = [
    _EntityOption('Все действия', null),
    _EntityOption('Вход', 'login'),
    _EntityOption('Выход', 'logout'),
    _EntityOption('Создание', 'create'),
    _EntityOption('Обновление', 'update'),
    _EntityOption('Удаление', 'delete'),
    _EntityOption('Смена этапа (суд)', 'stage_changed'),
    _EntityOption('Загрузка решения суда', 'file_uploaded'),
    _EntityOption('Взыскано (вручную)', 'recovered_manual'),
    _EntityOption('Взыскано (авто)', 'recovered_auto_payment'),
    _EntityOption('Возврат из взысканных', 'reopened_auto_undo'),
    _EntityOption('Новый цикл взыскания', 'new_cycle_started'),
    _EntityOption('Применение сверки по чеку', 'reconcile_apply'),
    _EntityOption('Откат сверки по чеку', 'reconcile_undo'),
    _EntityOption('Сдвиг расчётного периода', 'org_period_shift'),
  ];

  static const List<_PeriodOption> _periodOptions = [
    _PeriodOption('За всё время', 'all'),
    _PeriodOption('Сегодня', 'today'),
    _PeriodOption('7 дней', '7d'),
    _PeriodOption('30 дней', '30d'),
  ];

  StreamSubscription<RealtimeDomainEvent>? _rtSub;
  StreamSubscription<AppEvent>? _appSub;
  Timer? _rtBatch;
  bool _refreshUsers = false;
  bool _loadingLogs = false;
  bool _pendingLogs = false;

  @override
  void initState() {
    super.initState();
    _selectedUserId = widget.initialUserId;
    _scrollController.addListener(_onScroll);
    final permissions = ref.read(permissionStateProvider);
    _denied = permissions.isLoaded && !permissions.hasPermission(PermissionKey.actionLogRead);
    if (!_blocked) _loadLogs();
    // Fire request-flush when entering the journal
    WidgetsBinding.instance.addPostFrameCallback((_) => _requestFlush());
    // Стриминг доменных событий в реальном времени без сброса скролла и фильтров
    final bus = ref.read(realtimeEventBusProvider);
    _rtSub = bus.remoteEvents.listen(_handleRealtimeEvent);
    _appSub = bus.appEvents.listen((event) {
      if (!mounted) return;
      if (event == AppEvent.logout) _endSession();
      if (event == AppEvent.permissionsStale) _setDenied(true);
    });
  }

  @override
  void dispose() {
    _rtSub?.cancel();
    _appSub?.cancel();
    _rtBatch?.cancel();
    _scrollController.dispose();
    _searchController.dispose();
    _searchDebounce?.cancel();
    super.dispose();
  }

  DateTime? _periodDateFrom() {
    final now = DateTime.now();
    switch (_selectedPeriod) {
      case 'today':
        return DateTime(now.year, now.month, now.day);
      case '7d':
        return now.subtract(const Duration(days: 7));
      case '30d':
        return now.subtract(const Duration(days: 30));
      default:
        return null;
    }
  }

  bool _matchesActiveFilters(RealtimeDomainEvent ev) {
    if (_selectedEntityType != null && ev.entityType != _selectedEntityType) {
      return false;
    }
    final actionStr =
        ev.rawAction.isNotEmpty ? ev.rawAction : ev.action.name;
    if (_selectedActionType != null && actionStr != _selectedActionType) {
      return false;
    }
    if (_selectedUserId != null && ev.userId != _selectedUserId) {
      return false;
    }
    final from = _periodDateFrom();
    if (from != null) {
      final ts = DateTime.tryParse(ev.updatedAt ?? '') ?? ev.receivedAt;
      if (ts.isBefore(from)) return false;
    }
    if (_searchQuery.isNotEmpty) {
      final q = _searchQuery.toLowerCase();
      final hay = [
        ev.entityType,
        actionStr,
        ev.actorName ?? '',
        ev.entityId ?? '',
      ].join(' ').toLowerCase();
      if (!hay.contains(q)) return false;
    }
    return true;
  }

  void _handleRealtimeEvent(RealtimeDomainEvent ev) {
    if (!mounted || _blocked) return;
    final org = ref.read(currentOrganizationProvider);
    if (ev.organizationId != null && org != null && ev.organizationId != org) return;
    if (ev.entityType == 'organization' && ev.action == RealtimeAction.delete &&
        org != null && ev.affectsId(org)) {
      _endSession();
      return;
    }
    if (ev.isSystemReload || ev.entityType == 'user_permission' ||
        (ev.entityType == 'action_log' && ev.action == RealtimeAction.delete)) {
      _resetAndLoad();
      ref.invalidate(actionLogUsersProvider);
      return;
    }

    // GET может завершиться до первого кадра и ещё не содержать запись WS.
    // Повторное событие не должно заменить полное описание из журнала.
    if (_confirmedAccess && !ev.isBulkReload && ev.actionLogId != null && ev.actionLogId! > 0 &&
        !_allLogs.any((row) => row.id == ev.actionLogId) &&
        ev.entityType.isNotEmpty &&
        _matchesActiveFilters(ev)) {
      final entry = ActionLogEntry(
        id: ev.actionLogId!,
        userId: ev.userId ?? 0,
        actionType: ev.rawAction.isNotEmpty ? ev.rawAction : ev.action.name,
        entityType: ev.entityType,
        entityId: ev.entityIdInt ?? ev.entityId,
        changes: ev.changes,
        entityData: ev.entityData,
        timestamp: DateTime.tryParse(ev.updatedAt ?? '') ?? ev.receivedAt,
        deviceId: ev.deviceId,
        userName: ev.actorName,
      );
      setState(() {
        _liveLogs[entry.id] = entry;
        if (_liveLogs.length > _pageSize) _liveLogs.remove(_liveLogs.keys.first);
        _isLoading = false;
        _error = null;
      });
    }

    // Пользователи и журнал читаются с сервера. Журнал не зависит от
    // завершения фоновой записи тех же изменений в локальную базу.
    final journal = ev.matchesEntity('action_log') || ev.actionLogId != null;
    if (!journal && !ev.matchesEntity('user') && ev.isBulkReload) return;
    _refreshUsers |= ev.matchesEntity('user') || journal;
    _rtBatch ??= Timer(Duration.zero, () {
      _rtBatch = null;
      if (!mounted) return;
      if (_refreshUsers) {
        _refreshUsers = false;
        ref.invalidate(actionLogUsersProvider);
      }
      if (_loadingLogs || _isLoadingMore) {
        _pendingLogs = true;
      } else {
        _loadLogs(silent: true);
      }
    });
  }

  void _finishLogs(int epoch) {
    if (!mounted || epoch != _loadEpoch) return;
    _loadingLogs = false;
    if (_pendingLogs) _loadLogs(silent: true);
  }

  void _onScroll() {
    if (_scrollController.hasClients &&
        _scrollController.position.pixels >=
            _scrollController.position.maxScrollExtent - 200 &&
        !_isLoadingMore &&
        !_isLoading &&
        _hasMore) {
      _loadMore();
    }
  }

  Future<void> _requestFlush() async {
    if (!mounted || _blocked) return;
    setState(() => _flushing = true);
    try {
      final service = ref.read(actionLogServiceProvider);
      await service.requestFlush();
    } catch (_) {
      // Ignore flush errors; this is best-effort
    }
    if (mounted) setState(() => _flushing = false);
  }

  Future<void> _loadLogs({bool silent = false}) async {
    if (_blocked) return;
    final epoch = ++_loadEpoch;
    _pendingLogs = false;
    _loadingLogs = true;
    _isLoadingMore = false;
    final savedScroll = (silent && _scrollController.hasClients)
        ? _scrollController.offset
        : null;
    if (!silent) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }
    try {
      final service = ref.read(actionLogServiceProvider);
      final targetLimit = silent
          ? math.max(_pageSize, _allLogs.length)
          : _pageSize;
      final from = _periodDateFrom();
      final fetched = <ActionLogEntry>[];
      // /action-logs/ разрешает максимум 500 записей за один запрос.
      while (fetched.length < targetLimit) {
        final limit = math.min(500, targetLimit - fetched.length);
        final page = await service.getActionLogs(
          limit: limit,
          offset: fetched.length,
          userId: _selectedUserId,
          entityType: _selectedEntityType,
          actionType: _selectedActionType,
          search: _searchQuery.isEmpty ? null : _searchQuery,
          dateFrom: from,
        );
        if (!mounted || epoch != _loadEpoch) return;
        fetched.addAll(page);
        if (page.length < limit) break;
      }
      // Дедупликация по id (порядок сервера сохраняется).
      final seen = <int>{};
      final deduped = <ActionLogEntry>[];
      for (final item in fetched) {
        if (item.id == 0 || seen.add(item.id)) {
          deduped.add(item);
        }
      }
      setState(() {
        _confirmedAccess = true;
        _liveLogs.removeWhere((id, row) =>
            seen.contains(id) || (from != null && row.timestamp.isBefore(from)));
        _allLogs = deduped;
        _hasMore = fetched.length >= targetLimit;
        _isLoading = false;
        _error = null;
      });
      if (savedScroll != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_scrollController.hasClients) {
            _scrollController.jumpTo(
              savedScroll.clamp(0.0, _scrollController.position.maxScrollExtent),
            );
          }
        });
      }
    } catch (e) {
      if (!mounted || epoch != _loadEpoch) return;
      if (_accessRejected(e)) return;
      if (!_hasLogs) {
        setState(() {
          _error = '$e';
          _isLoading = false;
        });
      }
    } finally {
      _finishLogs(epoch);
    }
  }

  bool _accessRejected(Object error) {
    if (error is! DioException) return false;
    if (error.response?.statusCode == 401) {
      _endSession();
    } else if (error.response?.statusCode == 403) {
      _setDenied(true);
    } else {
      return false;
    }
    return true;
  }

  void _endSession() {
    _sessionEnded = true;
    _clearLogs();
  }

  void _setDenied(bool denied) {
    if (_sessionEnded || _denied == denied) return;
    _denied = denied;
    _resetAndLoad();
  }

  void _clearLogs() {
    ++_loadEpoch;
    _rtBatch?.cancel();
    _rtBatch = null;
    _pendingLogs = _refreshUsers = _loadingLogs = _isLoadingMore = false;
    _confirmedAccess = false;
    final details = _details;
    _details = null;
    if (details != null && details.isActive) details.navigator?.removeRoute(details);
    setState(() {
      _liveLogs.clear();
      _allLogs = [];
      _hasMore = true;
      _error = null;
    });
  }

  Future<void> _resetAndLoad() {
    _clearLogs();
    return _loadLogs();
  }

  Future<void> _loadMore() async {
    if (_loadingLogs || _isLoadingMore || !_hasMore) return;
    final epoch = _loadEpoch;
    setState(() => _isLoadingMore = true);
    try {
      final service = ref.read(actionLogServiceProvider);
      final newLogs = await service.getActionLogs(
        limit: _pageSize,
        offset: _allLogs.length,
        userId: _selectedUserId,
        entityType: _selectedEntityType,
        actionType: _selectedActionType,
        search: _searchQuery.isEmpty ? null : _searchQuery,
        dateFrom: _periodDateFrom(),
      );
      if (!mounted || epoch != _loadEpoch) return;
      final existingIds = _allLogs.map((e) => e.id).where((id) => id != 0).toSet();
      final merged = List<ActionLogEntry>.from(_allLogs);
      for (final item in newLogs) {
        if (item.id == 0 || existingIds.add(item.id)) {
          merged.add(item);
        }
      }
      setState(() {
        _liveLogs.removeWhere((id, _) => existingIds.contains(id));
        _allLogs = merged;
        _hasMore = newLogs.length >= _pageSize;
        _isLoadingMore = false;
      });
    } catch (error) {
      if (mounted && epoch == _loadEpoch && !_accessRejected(error)) {
        setState(() => _isLoadingMore = false);
      }
    } finally {
      _finishLogs(epoch);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(offlineIdentityProvider, (prev, next) {
      if (prev != next) _endSession();
    });
    ref.listen<int?>(currentOrganizationProvider, (prev, next) {
      if (prev != next) _endSession();
    });
    ref.listen(permissionStateProvider, (prev, next) {
      _setDenied(!next.isLoaded || !next.hasPermission(PermissionKey.actionLogRead));
    });
    if (_blocked) {
      return Scaffold(
        appBar: AppBar(title: const Text('Журнал действий')),
        body: Center(child: Text(_sessionEnded
            ? 'Сессия изменилась. Откройте журнал заново.'
            : 'Нет доступа к журналу действий.')),
      );
    }
    final usersAsync = ref.watch(actionLogUsersProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Журнал действий'),
        actions: [
          IosCircleIconButton(
            icon: Icons.pending_actions_outlined,
            tooltip: 'Мои задания',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const OperationJobsScreen()),
            ),
          ),
          if (_flushing)
            const Padding(
              padding: EdgeInsets.only(right: 8),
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
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
            child: IosSearchBar(
              controller: _searchController,
              hintText: 'Поиск по журналу...',
              onChanged: (text) {
                _searchDebounce?.cancel();
                _searchDebounce = Timer(const Duration(milliseconds: 400), () {
                  final trimmed = text.trim();
                  if (trimmed != _searchQuery) {
                    setState(() => _searchQuery = trimmed);
                    _resetAndLoad();
                  }
                });
              },
              onClear: () {
                _searchDebounce?.cancel();
                setState(() => _searchQuery = '');
                _resetAndLoad();
              },
              onSubmitted: () {
                _searchDebounce?.cancel();
                final trimmed = _searchController.text.trim();
                if (trimmed != _searchQuery) {
                  setState(() => _searchQuery = trimmed);
                  _resetAndLoad();
                }
              },
            ),
          ),
          _buildFilterBar(usersAsync),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.error_outline,
                                  size: 48, color: AppTheme.red(context)),
                              const SizedBox(height: 12),
                              Text(
                                'Ошибка загрузки журнала:\n$_error',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurface
                                      .withAlpha(180),
                                ),
                              ),
                              const SizedBox(height: 16),
                              ElevatedButton(
                                onPressed: _resetAndLoad,
                                child: const Text('Повторить'),
                              ),
                            ],
                          ),
                        ),
                      )
                    : _buildLogList(),
          ),
        ],
      ),
    );
  }

  int get _activeFilterCount =>
      (_selectedEntityType != null ? 1 : 0) +
      (_selectedActionType != null ? 1 : 0) +
      (_selectedUserId != null ? 1 : 0) +
      (_selectedPeriod != 'all' ? 1 : 0) +
      (_searchQuery.isNotEmpty ? 1 : 0);

  void _resetAllFilters() {
    _searchDebounce?.cancel();
    _searchController.clear();
    setState(() {
      _selectedEntityType = null;
      _selectedActionType = null;
      _selectedUserId = null;
      _selectedPeriod = 'all';
      _searchQuery = '';
    });
    _resetAndLoad();
  }

  Widget _buildFilterBar(AsyncValue<List<ActionLogUser>> usersAsync) {
    final activeCount = _activeFilterCount;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final narrow = constraints.maxWidth < 520;
          final itemWidth = narrow ? (constraints.maxWidth - 8) / 2 : 196.0;
          final userDropdown = usersAsync.whenOrNull(
            data: (users) {
              final items = <DropdownMenuItem<int?>>[
                const DropdownMenuItem<int?>(
                  value: null,
                  child: Text('Все сотрудники', style: TextStyle(fontSize: 13)),
                ),
                ...users.map((u) => DropdownMenuItem<int?>(
                      value: u.id,
                      child: Text(
                        u.displayName,
                        style: const TextStyle(fontSize: 13),
                      ),
                    )),
              ];
              return _buildDropdown<int?>(
                width: itemWidth,
                value: _selectedUserId,
                items: items,
                onChanged: (v) {
                  setState(() => _selectedUserId = v);
                  _resetAndLoad();
                },
                hint: 'Сотрудник',
                activePrefix: 'Сотр.: ',
              );
            },
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  _buildDropdown<String?>(
                    width: itemWidth,
                    value: _selectedEntityType,
                    items: _entityOptions.map((o) {
                      return DropdownMenuItem<String?>(
                        value: o.value,
                        child: Text(o.label, style: const TextStyle(fontSize: 13)),
                      );
                    }).toList(),
                    onChanged: (v) {
                      setState(() => _selectedEntityType = v);
                      _resetAndLoad();
                    },
                    hint: 'Объект',
                    activePrefix: 'Объект: ',
                  ),
                  _buildDropdown<String?>(
                    width: itemWidth,
                    value: _selectedActionType,
                    items: _actionOptions.map((o) {
                      return DropdownMenuItem<String?>(
                        value: o.value,
                        child: Text(o.label, style: const TextStyle(fontSize: 13)),
                      );
                    }).toList(),
                    onChanged: (v) {
                      setState(() => _selectedActionType = v);
                      _resetAndLoad();
                    },
                    hint: 'Действие',
                    activePrefix: 'Действие: ',
                  ),
                  ?userDropdown,
                  _buildDropdown<String>(
                    width: itemWidth,
                    value: _selectedPeriod,
                    items: _periodOptions.map((o) {
                      return DropdownMenuItem<String>(
                        value: o.value,
                        child: Text(o.label, style: const TextStyle(fontSize: 13)),
                      );
                    }).toList(),
                    onChanged: (v) {
                      if (v != null && v != _selectedPeriod) {
                        setState(() => _selectedPeriod = v);
                        _resetAndLoad();
                      }
                    },
                    hint: 'Период',
                    activePrefix: 'Период: ',
                    isActiveOverride: _selectedPeriod != 'all',
                  ),
                ],
              ),
              if (activeCount > 0) ...[
                const SizedBox(height: 4),
                Row(
                  children: [
                    IosStatusPill(
                      label: 'Активных фильтров: $activeCount',
                      color: AppTheme.accent(context),
                    ),
                    const Spacer(),
                    TextButton(
                      key: const Key('action_log_reset_filters_btn'),
                      onPressed: _resetAllFilters,
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      child: const Text('Сбросить'),
                    ),
                  ],
                ),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _buildDropdown<T>({
    required double width,
    required T value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
    required String hint,
    String? activePrefix,
    bool? isActiveOverride,
  }) {
    final isActive = isActiveOverride ?? (value != null);
    final accent = AppTheme.accent(context);
    return Container(
      width: width,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: isActive
            ? accent.withAlpha(26)
            : Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isActive ? accent.withAlpha(110) : AppTheme.glassBorder(context),
          width: 0.8,
        ),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          isExpanded: true,
          selectedItemBuilder: (context) => [
            for (final item in items)
              Align(
                alignment: Alignment.centerLeft,
                child: DefaultTextStyle.merge(
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  child: (isActive &&
                          activePrefix != null &&
                          item.value == value &&
                          item.child is Text)
                      ? Text(
                          '$activePrefix${(item.child as Text).data ?? ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        )
                      : item.child,
                ),
              ),
          ],
          itemHeight: null,
          value: value,
          items: items,
          onChanged: onChanged,
          dropdownColor: Theme.of(context).colorScheme.surface,
          isDense: true,
          hint: Text(
            hint,
            style: TextStyle(
              fontSize: 13,
              color: Theme.of(context).colorScheme.onSurface.withAlpha(140),
            ),
          ),
          style: TextStyle(
            fontSize: 13,
            fontWeight: isActive ? FontWeight.w600 : FontWeight.w500,
            color: isActive ? accent : Theme.of(context).colorScheme.onSurface,
          ),
        ),
      ),
    );
  }

  Widget _buildLogList() => _buildLogListFrom(
    _liveLogs.isEmpty
        ? _allLogs
        : [..._liveLogs.values.toList().reversed, ..._allLogs],
  );

  Widget _buildLogListFrom(List<ActionLogEntry> logs) {
    if (logs.isEmpty) {
      return IosEmptyState(
        icon: Icons.history_rounded,
        title: 'Журнал действий пуст',
        subtitle: 'По выбранным фильтрам записей не найдено',
        action: _activeFilterCount > 0
            ? TextButton(
                onPressed: _resetAllFilters,
                child: const Text('Сбросить фильтры'),
              )
            : null,
      );
    }

    return RefreshIndicator(
      onRefresh: () async {
        _requestFlush();
        await _resetAndLoad();
      },
      child: Align(
        alignment: Alignment.topCenter,
        child: IosAdaptiveBody(
          child: ListView.builder(
            controller: _scrollController,
            physics: const AlwaysScrollableScrollPhysics(),
            itemCount: logs.length + (_hasMore ? 1 : 0),
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
            itemBuilder: (context, index) {
              if (index >= logs.length) {
                return const Padding(
                  padding: EdgeInsets.all(16),
                  child: Center(child: CircularProgressIndicator()),
                );
              }
              return _buildLogTile(logs[index]);
            },
          ),
        ),
      ),
    );
  }

  Widget _buildLogTile(ActionLogEntry log) {
    final dateStr = DateFormat('dd.MM.yy HH:mm').format(log.timestamp.toLocal());
    final icon = log.actionIcon;
    final iconColor = log.actionColor(context);
    final onSurface = Theme.of(context).colorScheme.onSurface;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: IosGlassCard(
        onTap: () => _showLogDetails(log),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            IosSquircleIcon(icon: icon, color: iconColor, size: 36),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    log.displayDescription,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: onSurface,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Icon(Icons.person_outline_rounded,
                          size: 13.5, color: onSurface.withAlpha(130)),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          log.userName ?? 'ID ${log.userId}',
                          style: TextStyle(
                              fontSize: 12, color: onSurface.withAlpha(140)),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Icon(Icons.schedule_rounded,
                          size: 13.5, color: onSurface.withAlpha(130)),
                      const SizedBox(width: 4),
                      Text(
                        dateStr,
                        style: TextStyle(
                            fontSize: 12, color: onSurface.withAlpha(140)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Icon(Icons.chevron_right_rounded,
                size: 18, color: onSurface.withAlpha(80)),
          ],
        ),
      ),
    );
  }

  void _showLogDetails(ActionLogEntry log) {
    final dateStr =
        DateFormat('dd.MM.yyyy HH:mm:ss').format(log.timestamp.toLocal());
    final icon = log.actionIcon;
    final iconColor = log.actionColor(context);

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetCornerRadius),
        ),
      ),
      builder: (ctx) {
        _details = ModalRoute.of(ctx);
        final onSurface = Theme.of(ctx).colorScheme.onSurface;
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                IosSheetHeader(
                  title: log.actionLabel,
                  subtitle: dateStr,
                  icon: icon,
                  iconColor: iconColor,
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        log.displayDescription,
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600,
                          color: onSurface,
                        ),
                      ),
                      const SizedBox(height: 14),
                      IosGroupedSection(
                        dividerIndent: 16,
                        children: [
                          IosDetailRow(
                            label: 'Пользователь',
                            value: log.userName ?? 'ID ${log.userId}',
                          ),
                          IosDetailRow(label: 'Дата', value: dateStr),
                          IosDetailRow(label: 'Тип действия', value: log.actionLabel),
                          IosDetailRow(label: 'Тип объекта', value: log.entityLabel),
                          IosDetailRow(label: 'ID объекта', value: '${log.entityId}'),
                          if (log.deviceId != null)
                            IosDetailRow(label: 'Устройство', value: log.deviceId!),
                        ],
                      ),
                      if (log.changes != null && log.changes!.isNotEmpty) ...[
                        const SizedBox(height: 16),
                        const IosSectionHeader('Изменения'),
                        IosGlassCard(
                          padding: const EdgeInsets.all(12),
                          child: SizedBox(
                            width: double.infinity,
                            child: Text(
                              _formatChanges(log.changes!),
                              style: TextStyle(
                                fontSize: 12,
                                color: onSurface.withAlpha(175),
                                fontFamily: 'monospace',
                                height: 1.45,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ).whenComplete(() => _details = null);
  }

  String _formatChanges(Map<String, dynamic> changes) {
    final buf = StringBuffer();
    changes.forEach((key, value) {
      buf.writeln('$key: $value');
    });
    return buf.toString().trimRight();
  }
}

class _EntityOption {
  final String label;
  final String? value;
  const _EntityOption(this.label, this.value);
}

class _PeriodOption {
  final String label;
  final String value;
  const _PeriodOption(this.label, this.value);
}
