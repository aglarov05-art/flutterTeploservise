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
import '../utils/action_log_format.dart';
import '../utils/app_theme.dart';
import '../widgets/ios_ui.dart';
import 'operation_jobs_screen.dart';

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
    _EntityOption('Комментарии к инцидентам', 'incident_comment'),
    _EntityOption('Пользователи', 'user'),
    _EntityOption('Узлы теплосети', 'network_node'),
    _EntityOption('Участки теплотрассы', 'pipe_segment'),
    _EntityOption('Оборудование', 'boiler_equipment_unit'),
    _EntityOption('Детали оборудования', 'equipment_component'),
    _EntityOption('Лицевые счета', 'account'),
    _EntityOption('УК', 'management_company'),
    _EntityOption('Платёжные документы', 'payment_document'),
    _EntityOption('Касса', 'cashier_operation'),
    _EntityOption('Тарифы', 'tariff'),
    _EntityOption('Дополнительные услуги', 'extra_service'),
    _EntityOption('Льготы', 'benefit'),
    _EntityOption('Субсидии', 'subsidy'),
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
    if (_selectedUserId != null && (ev.userId != _selectedUserId ||
        ActionLogEntry.automaticAuthor(ev.entityType, ev.changes) != null)) {
      return false;
    }
    final from = _periodDateFrom();
    if (from != null) {
      final ts = ActionLogEntry.parseTimestamp(ev.loggedAt);
      if (ts == null || ts.isBefore(from)) return false;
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

  // Сервер сортирует по времени события, затем по ID. Доставка старых
  // изменений при восстановлении связи не должна переносить их наверх.
  static int _newestFirst(ActionLogEntry a, ActionLogEntry b) {
    if (a.timestamp != null && b.timestamp != null) {
      final byTime = b.timestamp!.compareTo(a.timestamp!);
      if (byTime != 0) return byTime;
    }
    return b.id.compareTo(a.id);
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
        timestamp: ActionLogEntry.parseTimestamp(ev.loggedAt),
        message: ev.message,
        messageDetails: ev.messageDetails,
        deviceId: ev.deviceId,
        userName: ev.actorName,
      );
      if (_allLogs.isEmpty || _newestFirst(entry, _allLogs.first) < 0) {
        setState(() {
          _liveLogs.putIfAbsent(entry.id, () => entry);
          if (_liveLogs.length > _pageSize) {
            final oldest = _liveLogs.values.reduce((a, b) => _newestFirst(a, b) > 0 ? a : b);
            _liveLogs.remove(oldest.id);
          }
          _isLoading = false;
          _error = null;
        });
      }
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
            seen.contains(id) ||
            (deduped.isNotEmpty && _newestFirst(row, deduped.first) >= 0) ||
            (from != null && row.timestamp?.isBefore(from) != false));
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
                    : _buildLogList(usersAsync.value ?? const []),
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
                if (_selectedUserId != null && !users.any((u) => u.id == _selectedUserId))
                  DropdownMenuItem<int?>(
                    value: _selectedUserId,
                    child: Text('Сотрудник #$_selectedUserId'),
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

  Widget _buildLogList(List<ActionLogUser> users) {
    final directory = {for (final u in users) u.id: u.displayName};
    final logs = _liveLogs.isEmpty
        ? _allLogs
        : [...(_liveLogs.values.toList()..sort(_newestFirst)), ..._allLogs];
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
              return _buildLogTile(JournalEvent(logs[index], directory));
            },
          ),
        ),
      ),
    );
  }

  Widget _buildLogTile(JournalEvent event) {
    final log = event.log;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final preview = event.preview;
    final remaining = event.differences.length - 1;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: IosGlassCard(
        onTap: () => _showLogDetails(event),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            IosSquircleIcon(icon: log.actionIcon, color: log.actionColor(context), size: 36),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 10,
                    runSpacing: 2,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        event.author,
                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: onSurface),
                      ),
                      Text(
                        log.formattedTime(),
                        style: TextStyle(fontSize: 12, color: onSurface.withAlpha(175)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    event.title,
                    style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w500, color: onSurface),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (preview != null) ...[
                    const SizedBox(height: 5),
                    Text(
                      preview,
                      style: TextStyle(fontSize: 13, height: 1.35, color: onSurface.withAlpha(194)),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                  if (remaining > 0) ...[
                    const SizedBox(height: 4),
                    Text('Ещё изменений · $remaining',
                        style: TextStyle(fontSize: 12, color: AppTheme.accent(context))),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 6),
            Icon(Icons.chevron_right_rounded, size: 18, color: onSurface.withAlpha(100)),
          ],
        ),
      ),
    );
  }

  void _showLogDetails(JournalEvent event) {
    final log = event.log;
    final author = event.automation == null && log.userId > 0 &&
            !event.author.endsWith('#${log.userId}')
        ? '${event.author} · ID ${log.userId}'
        : event.author;
    final extra = event.extraDetails;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius)),
      ),
      builder: (ctx) {
        _details = ModalRoute.of(ctx);
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                IosSheetHeader(
                  title: log.id > 0 ? 'Запись №${log.id}' : 'Журнал действий',
                  subtitle: log.formattedTime(),
                  icon: log.actionIcon,
                  iconColor: log.actionColor(ctx),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(event.title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 12),
                      IosGroupedSection(
                        dividerIndent: 16,
                        children: [
                          IosDetailRow(label: 'Автор', value: author),
                          if (event.objectId != null && !event.title.contains('#${event.objectId}'))
                            IosDetailRow(label: 'ID объекта', value: event.objectId!),
                          if (log.deviceId?.trim().isNotEmpty == true)
                            IosDetailRow(label: 'Устройство', value: log.deviceId!),
                        ],
                      ),
                      if (event.differences.isNotEmpty) ...[
                        const SizedBox(height: 18),
                        if (event.mergedCreation)
                          const Padding(
                            padding: EdgeInsets.only(bottom: 12),
                            child: Text('Автор и время относятся к созданию. Для последующих правок эти данные не сохранились.'),
                          ),
                        IosGroupedSection(
                          header: 'Изменения',
                          dividerIndent: 16,
                          children: [for (final field in event.differences) _JournalFieldRow(field)],
                        ),
                      ] else if (extra != null || log.actionType == 'update') ...[
                        const SizedBox(height: 14),
                        Text(extra ?? 'В этой записи нет сравнения значений до и после изменения.'),
                      ],
                      if (event.context.isNotEmpty) ...[
                        const SizedBox(height: 18),
                        IosGroupedSection(
                          header: switch (log.actionType) {
                            'create' => 'Данные при создании',
                            'delete' => 'Данные при удалении',
                            _ => 'Данные записи',
                          },
                          dividerIndent: 16,
                          children: [for (final field in event.context) _JournalFieldRow(field)],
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
}

class _JournalFieldRow extends StatelessWidget {
  const _JournalFieldRow(this.field);

  final JournalField field;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurface;
    Widget value(String prefix, String text, Color labelColor) => Padding(
      padding: const EdgeInsets.only(top: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (prefix.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Text(prefix, style: TextStyle(fontSize: 14, color: labelColor)),
            ),
          Expanded(child: Text(text, style: TextStyle(fontSize: 14, color: color))),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(field.label, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
          if (field.before != null) value('Было', field.before!, color.withAlpha(165)),
          value(field.before == null ? '' : 'Стало', field.value, AppTheme.accent(context)),
        ],
      ),
    );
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
