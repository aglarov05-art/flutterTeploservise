import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../models/action_log_models.dart';
import '../providers/action_log_providers.dart';
import '../services/action_log_service.dart';
import '../services/tenant_service.dart';
import '../utils/app_theme.dart';
import '../utils/error_message_mapper.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/ios_ui.dart';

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
  static const String _allFinanceEntityTypes =
      'account,payment_document,cashier_operation,tariff,benefit,subsidy,'
      'extra_service,extra_service_subscriber,gis_pd_penalty,gis_pd_debt,'
      'gis_pd_energy,gis_pd_requisite,debt_notice,meter_reading,meter,'
      'meter_value,legal_case,receipt_reconcile';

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
    _FilterOption('Доп. услуги', 'extra_service,extra_service_subscriber'),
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
    _FilterOption('Массовое удаление', 'delete_all'),
    _FilterOption('Смена этапа (суд)', 'stage_changed'),
    _FilterOption('Загрузка решения суда', 'file_uploaded'),
    _FilterOption('Взыскано (вручную)', 'recovered_manual'),
    _FilterOption('Взыскано (авто)', 'recovered_auto_payment'),
    _FilterOption('Возврат из взысканных', 'reopened_auto_undo'),
    _FilterOption('Новый цикл взыскания', 'new_cycle_started'),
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
          ref.invalidate(actionLogUsersProvider);
          _resetAndLoad();
        }
      },
    );
    subscribeRealtime(
      const {
        'cashier_operation',
        'payment_document',
        'tariff',
        'benefit',
        'subsidy',
        'extra_service',
        'extra_service_subscriber',
        'gis_pd_penalty',
        'gis_pd_debt',
        'gis_pd_energy',
        'gis_pd_requisite',
        'debt_notice',
        'meter_reading',
        'meter',
        'meter_value',
        'legal_case',
        'receipt_reconcile',
        'account',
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
                  hintText: 'ЛС, ФИО или адрес',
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
                        : _buildLogList(),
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

  Widget _buildLogList() {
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
          return _buildLogTile(_allLogs[index]);
        },
      ),
    );
  }

  (String, Color) _categoryBadge(String entityType) {
    return switch (entityType) {
      'payment_document' => ('Платёжный документ', AppTheme.systemPurple),
      'cashier_operation' => ('Кассовая операция', AppTheme.green(context)),
      'account' => ('Лицевой счёт', AppTheme.systemMint),
      'tariff' => ('Тариф', AppTheme.systemIndigo),
      'benefit' => ('Льгота', Colors.teal),
      'subsidy' => ('Субсидия', AppTheme.orange(context)),
      'extra_service' || 'extra_service_subscriber' => ('Доп. услуга', AppTheme.accent(context)),
      'gis_pd_penalty' || 'gis_pd_debt' || 'gis_pd_energy' || 'gis_pd_requisite' =>
        ('ГИС ПД', Colors.deepOrange),
      'debt_notice' => ('Уведомление о долге', AppTheme.red(context)),
      'meter' => ('Прибор учёта', Colors.cyan),
      'meter_value' || 'meter_reading' => ('Показания ПУ', Colors.teal),
      'legal_case' => ('Судебная работа', AppTheme.red(context)),
      'receipt_reconcile' => ('Сверка по чекам', AppTheme.accent(context)),
      _ => (entityType, Colors.blueGrey),
    };
  }

  Widget _buildLogTile(ActionLogEntry log) {
    final cs = Theme.of(context).colorScheme;
    final dateStr =
        DateFormat('dd.MM.yy HH:mm').format(log.timestamp.toLocal());
    final icon = log.actionIcon;
    final iconColor = log.actionColor(context);
    final (categoryLabel, categoryColor) = _categoryBadge(log.entityType);

    final accountNumber = log.changes?['account_number']?.toString() ?? '';
    final periodDate = log.changes?['period_date']?.toString() ?? '';

    String subtitle = '';
    if (accountNumber.isNotEmpty) subtitle += 'ЛС: $accountNumber';
    if (periodDate.isNotEmpty) {
      if (subtitle.isNotEmpty) subtitle += ' · ';
      subtitle += 'Период: $periodDate';
    }

    return IosGlassCard(
      onTap: () => _showLogDetails(log),
      padding: const EdgeInsets.all(14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IosSquircleIcon(icon: icon, color: iconColor, size: 38),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: double.infinity,
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    runSpacing: 4,
                    spacing: 12,
                    children: [
                      IosStatusPill(
                        label: categoryLabel,
                        color: categoryColor,
                      ),
                      Text(
                        dateStr,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: cs.onSurface.withAlpha(130),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  log.displayDescription,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (subtitle.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: cs.onSurface.withAlpha(150),
                    ),
                  ),
                ],
                const SizedBox(height: 5),
                Row(
                  children: [
                    Icon(Icons.person_outline_rounded,
                        size: 14, color: cs.onSurface.withAlpha(130)),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        log.userName ?? 'ID ${log.userId}',
                        style: TextStyle(
                          fontSize: 12,
                          color: cs.onSurface.withAlpha(140),
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Icon(Icons.chevron_right_rounded,
                size: 19, color: cs.onSurface.withAlpha(80)),
          ),
        ],
      ),
    );
  }

  void _showLogDetails(ActionLogEntry log) {
    final dateStr =
        DateFormat('dd.MM.yyyy HH:mm:ss').format(log.timestamp.toLocal());
    final actionColor = log.actionColor(context);
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) {
        return DraggableScrollableSheet(
          initialChildSize: 0.56,
          minChildSize: 0.35,
          maxChildSize: 0.88,
          expand: false,
          builder: (_, scrollController) {
            return Container(
              decoration: BoxDecoration(
                color: Theme.of(ctx).scaffoldBackgroundColor,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(AppTheme.sheetCornerRadius),
                ),
              ),
              child: Column(
                children: [
                  IosSheetHeader(
                    title: log.actionLabel,
                    subtitle: dateStr,
                    icon: log.actionIcon,
                    iconColor: actionColor,
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      controller: scrollController,
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          IosGlassCard(
                            padding: const EdgeInsets.all(14),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  log.displayDescription,
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    color: Theme.of(ctx).colorScheme.onSurface,
                                  ),
                                ),
                                Divider(
                                  height: 20,
                                  thickness: 0.75,
                                  color: AppTheme.glassBorder(ctx),
                                ),
                                _detailRow('Пользователь',
                                    log.userName ?? 'ID ${log.userId}'),
                                _detailRow('Дата', dateStr),
                                _detailRow('Действие', log.actionLabel),
                                _detailRow('Категория', log.entityLabel),
                                _detailRow('ID объекта', '${log.entityId}'),
                                if (log.deviceId != null)
                                  _detailRow('Устройство', log.deviceId!),
                              ],
                            ),
                          ),
                          if (log.changes != null &&
                              log.changes!.isNotEmpty) ...[
                            const SizedBox(height: 18),
                            const IosSectionHeader('Изменения'),
                            ..._buildChangesList(log.changes!),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  List<Widget> _buildChangesList(Map<String, dynamic> changes) {
    final widgets = <Widget>[];
    final metaKeys = {
      'account_number',
      'period_date',
      'account_id',
      'scope',
      'type',
      'screen'
    };

    final metaEntries = changes.entries
        .where((e) => metaKeys.contains(e.key) && e.value is! Map)
        .toList();
    if (metaEntries.isNotEmpty) {
      widgets.add(Wrap(
        spacing: 6,
        runSpacing: 6,
        children: metaEntries
            .map((e) => _buildMetaChip(_humanFieldName(e.key), '${e.value}'))
            .toList(),
      ));
      widgets.add(const SizedBox(height: 10));
    }

    final changeEntries =
        changes.entries.where((e) => !metaKeys.contains(e.key)).toList();
    for (final entry in changeEntries) {
      final key = entry.key;
      final value = entry.value;
      if (value is Map) {
        final oldVal = value['old'] ?? value['old_value'] ?? '—';
        final newVal = value['new'] ?? value['new_value'] ?? '—';
        widgets.add(_buildChangeRow(_humanFieldName(key), '$oldVal', '$newVal'));
      } else {
        widgets.add(_buildSimpleChangeRow(_humanFieldName(key), '$value'));
      }
    }
    return widgets;
  }

  Widget _buildMetaChip(String label, String value) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppTheme.glassBorder(context), width: 0.7),
      ),
      child: Text(
        '$label: $value',
        style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(185)),
      ),
    );
  }

  Widget _buildChangeRow(String field, String oldVal, String newVal) {
    final cs = Theme.of(context).colorScheme;
    final red = AppTheme.red(context);
    final green = AppTheme.green(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(field,
              style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurface)),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: red.withAlpha(isDark ? 32 : 18),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Было',
                          style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              color: red)),
                      const SizedBox(height: 2),
                      Text(oldVal,
                          style: TextStyle(
                              fontSize: 12.5,
                              color: cs.onSurface.withAlpha(210))),
                    ],
                  ),
                ),
              ),
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                child: Icon(Icons.arrow_forward_rounded,
                    size: 16, color: cs.onSurface.withAlpha(90)),
              ),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: green.withAlpha(isDark ? 32 : 18),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Стало',
                          style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              color: green)),
                      const SizedBox(height: 2),
                      Text(newVal,
                          style: TextStyle(
                              fontSize: 12.5,
                              color: cs.onSurface.withAlpha(210))),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSimpleChangeRow(String field, String value) {
    final cs = Theme.of(context).colorScheme;
    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          Text('$field: ',
              style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: cs.onSurface.withAlpha(145))),
          Expanded(
            child: Text(value,
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface)),
          ),
        ],
      ),
    );
  }

  Widget _detailRow(String label, String value) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 120,
            child: Text(label,
                style:
                    TextStyle(fontSize: 13, color: cs.onSurface.withAlpha(140))),
          ),
          Expanded(
            child: Text(value,
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: cs.onSurface)),
          ),
        ],
      ),
    );
  }

  String _humanFieldName(String field) {
    const names = {
      'account_number': 'Номер ЛС',
      'period_date': 'Период',
      'account_id': 'ID счёта',
      'fio': 'ФИО',
      'phone': 'Телефон',
      'email': 'Email',
      'area': 'Площадь',
      'service_type': 'Тип услуги',
      'status': 'Статус',
      'location_id': 'ID дома',
      'debt_heating_start': 'Долг отопление (начало)',
      'charged_heating': 'Начислено отопление',
      'paid_heating': 'Оплачено отопление',
      'recalc_heating': 'Перерасчёт отопление',
      'debt_heating_end': 'Долг отопление (конец)',
      'debt_hot_water_start': 'Долг ГВС (начало)',
      'charged_hot_water': 'Начислено ГВС',
      'paid_hot_water': 'Оплачено ГВС',
      'recalc_hot_water': 'Перерасчёт ГВС',
      'debt_hot_water_end': 'Долг ГВС (конец)',
      'debt_maintenance_start': 'Долг ТО (начало)',
      'charged_maintenance': 'Начислено ТО',
      'paid_maintenance': 'Оплачено ТО',
      'recalc_maintenance': 'Перерасчёт ТО',
      'debt_maintenance_end': 'Долг ТО (конец)',
      'debt_waste_start': 'Долг ТБО (начало)',
      'charged_waste': 'Начислено ТБО',
      'paid_waste': 'Оплачено ТБО',
      'recalc_waste': 'Перерасчёт ТБО',
      'debt_waste_end': 'Долг ТБО (конец)',
      'debt_odn_electricity_start': 'Долг ОДН Э (начало)',
      'charged_odn_electricity': 'Начислено ОДН Э',
      'paid_odn_electricity': 'Оплачено ОДН Э',
      'recalc_odn_electricity': 'Перерасчёт ОДН Э',
      'debt_odn_electricity_end': 'Долг ОДН Э (конец)',
      'debt_odn_water_start': 'Долг ОДН Вода (начало)',
      'charged_odn_water': 'Начислено ОДН Вода',
      'paid_odn_water': 'Оплачено ОДН Вода',
      'recalc_odn_water': 'Перерасчёт ОДН Вода',
      'debt_odn_water_end': 'Долг ОДН Вода (конец)',
      'name': 'Название',
      'address': 'Адрес',
      'site_number': 'Номер участка',
      'site_manager': 'Участковый',
      'jku_identifier': 'Идентификатор ЖКУ',
      'open_date': 'Дата открытия',
      'close_date': 'Дата закрытия',
      'service': 'Услуга',
      'amount': 'Сумма',
      'total_paid': 'Итого оплачено',
      'old_value': 'Было',
      'new_value': 'Стало',
      'old_debt_end': 'Долг был',
      'new_debt_end': 'Долг стал',
      'note': 'Примечание',
      'operation_type': 'Тип операции',
      'payment_date': 'Дата платежа',
      'next_period': 'Следующий период',
      'created': 'Создано',
      'skipped': 'Пропущено',
      'deleted_documents': 'Удалено документов',
      'deleted_operations': 'Удалено операций',
      'stage': 'Этап воронки',
      'recovery_status': 'Статус взыскания',
      'has_court_decision': 'Есть решение суда',
      'cycle_number': 'Цикл взыскания',
      'court_name': 'Судебный участок',
      'case_number': 'Номер дела',
      'court_decision_number': 'Номер решения суда',
      'decision_file_original_name': 'Файл решения суда',
      'pretrial_sent_date': 'Дата отправки досудебного',
      'pretrial_delivered_date': 'Дата вручения досудебного',
      'court_filed_date': 'Дата подачи в суд',
      'court_decision_date': 'Дата решения суда',
      'serial_number': 'Заводской номер ПУ',
      'gis_meter_number': 'Номер ПУ в ГИС ЖКХ',
      'value_t1': 'Показание Т1',
      'value_t2': 'Показание Т2',
      'value_t3': 'Показание Т3',
      'delta_t1': 'Расход Т1',
      'delta_t2': 'Расход Т2',
      'delta_t3': 'Расход Т3',
      'replaced_by_meter_id': 'Заменён на ПУ #',
      'replaces_meter_id': 'Заменяет ПУ #',
    };
    return names[field] ?? field;
  }
}

class _FilterOption {
  final String label;
  final String? value;
  const _FilterOption(this.label, this.value);
}
