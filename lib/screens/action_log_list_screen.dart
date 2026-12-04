import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/action_log_models.dart';
import '../providers/action_log_providers.dart';
import '../services/action_log_service.dart';
import '../services/realtime_event_bus.dart';
import '../services/tenant_service.dart';
import '../utils/app_theme.dart';
import '../widgets/ios_ui.dart';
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
  List<ActionLogEntry> _allLogs = [];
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
    _EntityOption('Все', null),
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
    _EntityOption('Все', null),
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
  Timer? _rtDebounce;

  @override
  void initState() {
    super.initState();
    _selectedUserId = widget.initialUserId;
    _scrollController.addListener(_onScroll);
    _loadLogs();
    // Fire request-flush when entering the journal
    WidgetsBinding.instance.addPostFrameCallback((_) => _requestFlush());
    // Стриминг доменных событий в реальном времени без сброса скролла и фильтров
    _rtSub = ref.read(realtimeEventBusProvider).all.listen(_handleRealtimeEvent);
  }

  @override
  void dispose() {
    _rtSub?.cancel();
    _rtDebounce?.cancel();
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
    if (!mounted) return;

    // 1. Мгновенная вставка/обновление вверху ленты при наличии actionLogId
    if (ev.actionLogId != null &&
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
        final idx = _allLogs.indexWhere((e) => e.id == entry.id);
        if (idx >= 0) {
          _allLogs[idx] = entry;
        } else {
          _allLogs = [entry, ..._allLogs];
        }
        _isLoading = false;
        _error = null;
      });
    }

    // 2. Тихая синхронизация с сервером (350мс дебаунс) для подтяжки
    // отформатированных сообщений, фильтров и сохранения текущей глубины скролла.
    _rtDebounce?.cancel();
    _rtDebounce = Timer(const Duration(milliseconds: 350), () {
      if (!mounted) return;
      _loadLogs(silent: true);
      ref.invalidate(actionLogUsersProvider);
    });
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
    if (!mounted) return;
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
    final epoch = ++_loadEpoch;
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
      final fetched = await service.getActionLogs(
        limit: targetLimit,
        offset: 0,
        userId: _selectedUserId,
        entityType: _selectedEntityType,
        actionType: _selectedActionType,
        search: _searchQuery.isEmpty ? null : _searchQuery,
        dateFrom: _periodDateFrom(),
      );
      if (!mounted || epoch != _loadEpoch) return;
      // Дедупликация по id (порядок сервера сохраняется).
      final seen = <int>{};
      final deduped = <ActionLogEntry>[];
      for (final item in fetched) {
        if (item.id == 0 || seen.add(item.id)) {
          deduped.add(item);
        }
      }
      setState(() {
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
      if (!silent || _allLogs.isEmpty) {
        setState(() {
          _error = '$e';
          _isLoading = false;
        });
      }
    }
  }

  void _resetAndLoad() {
    setState(() {
      _allLogs = [];
      _hasMore = true;
      _error = null;
    });
    _loadLogs();
  }

  Future<void> _loadMore() async {
    if (_isLoadingMore || !_hasMore) return;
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
        _allLogs = merged;
        _hasMore = newLogs.length >= _pageSize;
        _isLoadingMore = false;
      });
    } catch (_) {
      if (mounted && epoch == _loadEpoch) {
        setState(() => _isLoadingMore = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int?>(currentOrganizationProvider, (prev, next) {
      if (prev != next) {
        _resetAndLoad();
        ref.invalidate(actionLogUsersProvider);
      }
    });
    final usersAsync = ref.watch(actionLogUsersProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Журнал действий'),
        actions: [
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
              _loadLogs(silent: _allLogs.isNotEmpty);
            },
          ),
          const SizedBox(width: 12),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(106),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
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
            ],
          ),
        ),
      ),
      body: _isLoading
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
    );
  }

  Widget _buildFilterBar(AsyncValue<List<ActionLogUser>> usersAsync) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          // Entity type filter
          _buildDropdown<String?>(
            value: _selectedEntityType,
            items: _entityOptions.map((o) {
              return DropdownMenuItem<String?>(
                value: o.value,
                child: Text(o.label, style: const TextStyle(fontSize: 13)),
              );
            }).toList(),
            onChanged: (v) {
              _selectedEntityType = v;
              _resetAndLoad();
            },
            hint: 'Тип объекта',
          ),
          const SizedBox(width: 8),
          // Action type filter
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
          const SizedBox(width: 8),
          // User filter
          usersAsync.whenOrNull(
                data: (users) {
                  final items = <DropdownMenuItem<int?>>[
                    const DropdownMenuItem<int?>(
                      value: null,
                      child: Text('Все', style: TextStyle(fontSize: 13)),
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
          const SizedBox(width: 8),
          // Period filter (always placed AFTER Entity/Action/User so index order stays stable)
          _buildDropdown<String>(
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
            isActiveOverride: _selectedPeriod != 'all',
          ),
        ],
      ),
    );
  }

  Widget _buildDropdown<T>({
    required T value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
    required String hint,
    bool? isActiveOverride,
  }) {
    final isActive = isActiveOverride ?? (value != null);
    final accent = AppTheme.accent(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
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

  Widget _buildLogList() => _buildLogListFrom(_allLogs);

  Widget _buildLogListFrom(List<ActionLogEntry> logs) {
    if (logs.isEmpty) {
      return const IosEmptyState(
        icon: Icons.history_rounded,
        title: 'Журнал действий пуст',
        subtitle: 'По выбранным фильтрам записей не найдено',
      );
    }

    return RefreshIndicator(
      onRefresh: () async {
        _requestFlush();
        await _loadLogs(silent: _allLogs.isNotEmpty);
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
    );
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
