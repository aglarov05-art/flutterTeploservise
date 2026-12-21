/// Экран «Сравнение котельных» Цифрового двойника в стиле **iOS 27.2.1 Liquid Glass**.
///
/// Единая витрина всех котельных организации (Mobile / Tablet / Web / macOS / Windows):
/// - итоговая KPI-полоса (всего котельных и онлайн, суммарная мощность, средний КПД, активные тревоги и заявки);
/// - iOS-фильтры (`Все` | `Аварии и тревоги` | `Отклонение` | `Онлайн`), `IosSearchBar` и сортировка с направлением;
/// - адаптивное представление: интерактивная таблица с кликабельными заголовками на Desktop/Web (`>= 960px`),
///   структурированные стеклянные карточки на Mobile/Tablet;
/// - переход в Цифровой двойник любой котельной в 1 клик.
///
/// 0 `dart:io`, 100% Web-совместим.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models/telemetry_models.dart';
import '../providers/connectivity_provider.dart';
import '../utils/error_message_mapper.dart';
import '../providers/boiler_digital_twin_provider.dart';
import '../services/realtime_service.dart';
import '../services/telemetry_service.dart';
import '../utils/realtime_screen_mixin.dart';
import '../utils/app_theme.dart';
import '../widgets/ios_ui.dart';
import 'boiler_digital_twin_screen.dart';
import '../utils/directory_search.dart';

class BoilerHousesComparisonScreen extends ConsumerStatefulWidget {
  final List<BoilerHouseComparisonItemModel>? initialItems;
  final void Function(BoilerHouseComparisonItemModel item)? onSelectBoilerHouse;

  const BoilerHousesComparisonScreen({
    super.key,
    this.initialItems,
    this.onSelectBoilerHouse,
  });

  @override
  ConsumerState<BoilerHousesComparisonScreen> createState() =>
      _BoilerHousesComparisonScreenState();
}

class _BoilerHousesComparisonScreenState extends ConsumerState<BoilerHousesComparisonScreen>
    with WidgetsBindingObserver, RealtimeScreenMixin<BoilerHousesComparisonScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  List<BoilerHouseComparisonItemModel> _items = const [];
  bool _loading = true;
  bool _fetching = false;
  Timer? _retry;
  Timer? _frameBatch;
  bool _pending = false;
  bool _visible = true;
  bool _foreground = true;
  bool _connected = false;
  StreamSubscription<bool>? _connection;
  StreamSubscription<Map<String, dynamic>>? _frames;
  StreamSubscription<Map<String, dynamic>>? _alerts;
  String? _error;
  DateTime? _lastLoaded;
  bool _cached = false;

  bool get _stale => _error != null || _cached;

  bool _isOnline(BoilerHouseComparisonItemModel item) =>
      item.isOnline && item.overallStatus != 'offline' &&
      !const {'passport', 'manual_shift', 'simulator'}.contains(item.source);

  String _connectionLabel(BoilerHouseComparisonItemModel item) {
    if (_cached) return 'Из кэша';
    if (item.source == 'passport') return 'Паспорт без измерений';
    if (item.source == 'manual_shift') return 'Замер смены';
    if (item.source == 'simulator') return 'Учебные данные';
    if (!_isOnline(item)) return 'Офлайн';
    return _stale ? 'Была онлайн' : 'Онлайн';
  }

  // Паспорт может содержать аварию без событий датчиков. Ноль событий
  // сам по себе ничего не говорит о состоянии оборудования.
  String? _attentionStatus(BoilerHouseComparisonItemModel item) {
    if (item.overallStatus == 'critical' || item.faultyBoilersCount > 0) return 'critical';
    if (item.overallStatus == 'alarm' || item.overallStatus == 'warning') return item.overallStatus;
    if (item.activeAlertsCount > 0) return 'alarm';
    if (item.activeIncidentsCount > 0) return 'warning';
    return null;
  }

  Color _rowColor(BoilerHouseComparisonItemModel item, Brightness brightness) {
    final severity = _attentionStatus(item);
    if (severity != null) return TelemetryFormat.statusColor(severity, brightness);
    return !_stale && _isOnline(item)
        ? AppTheme.accent(context)
        : TelemetryFormat.statusColor('offline', brightness);
  }

  String _alertsLabel(BoilerHouseComparisonItemModel item) {
    if (item.activeAlertsCount > 0) return 'Тревог: ${item.activeAlertsCount}';
    return switch (_attentionStatus(item)) {
      'critical' => 'Авария',
      'alarm' => 'Тревога',
      'warning' => 'Внимание',
      _ => 'Тревог: 0',
    };
  }

  String _filter = 'all'; // all | alerts | deviation | online
  String _sortBy = 'status'; // status | address | eff | power | dev | makeup | alerts
  bool _sortAsc = true;
  String _query = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initialize();
  }

  void _initialize() {
    final initial = widget.initialItems;
    if (initial != null) {
      _retry?.cancel();
      _pending = false;
      _lastLoaded = null;
      _cached = false;
      _items = initial;
      _loading = false;
      _error = null;
      return;
    }
    if (_connection == null) {
      subscribeRealtime(
        const {...twinEvents, 'incident', 'saved_location'},
        readsFromServer: true,
        onEvents: (_) => _scheduleRefresh(),
      );
      final realtime = ref.read(realtimeServiceProvider);
      _frames = realtime.onBoilerTelemetry.listen((_) => _scheduleRefresh());
      _alerts = realtime.onBoilerTelemetryAlert.listen((_) => _scheduleRefresh());
      _connected = realtime.isConnected;
      _connection = realtime.connectionState.distinct().listen((connected) {
        _connected = connected;
        if (connected) {
          _retry?.cancel();
          _scheduleRefresh();
        } else {
          _scheduleRetry();
        }
      });
    }
    if (_fetching) {
      _pending = true;
    } else {
      _load();
    }
  }

  @override
  void didUpdateWidget(covariant BoilerHousesComparisonScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialItems != oldWidget.initialItems) _initialize();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = ModalRoute.isCurrentOf(context) ?? true;
    if (_visible && _pending && !_fetching) _scheduleRefresh();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _foreground = true;
      _scheduleRefresh();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _foreground = false;
      _retry?.cancel();
    }
  }

  // Сервер сам сообщает о потере связи с контроллером через тревогу.
  // Повторный GET нужен при обрыве WebSocket или ошибке самого запроса.
  void _scheduleRetry() {
    if (!mounted || !_foreground || widget.initialItems != null || _retry?.isActive == true) return;
    if (ref.read(isOfflineProvider)) return;
    _retry = Timer(const Duration(seconds: 5), _scheduleRefresh);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _connection?.cancel();
    _retry?.cancel();
    _frameBatch?.cancel();
    _frames?.cancel();
    _alerts?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  // Сравнение содержит производные показатели. Для пачки измерений
  // запрашиваем один согласованный снимок с сервера.
  void _scheduleRefresh() {
    if (!mounted || widget.initialItems != null || _frameBatch?.isActive == true) return;
    _frameBatch = Timer(Duration.zero, () {
      if (!mounted || widget.initialItems != null) return;
      if (_fetching || !_visible || !_foreground) {
        _pending = true;
        return;
      }
      _load(background: true);
    });
  }

  Future<void> _load({bool background = false}) async {
    if (_fetching || widget.initialItems != null) return;
    _retry?.cancel();
    _fetching = true;
    _pending = false;
    if (!background && _items.isEmpty) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final offline = ref.read(isOfflineProvider);
      final list = await ref.read(telemetryServiceProvider).fetchComparison();
      if (mounted && widget.initialItems == null) {
        setState(() {
          _error = null;
          _items = list;
          _cached = offline;
          _lastLoaded = offline ? null : DateTime.now();
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted && widget.initialItems == null) {
        _scheduleRetry();
        setState(() {
          _loading = false;
          _error = ErrorMessageMapper.map(e, fallback: 'Не удалось загрузить сравнение котельных');
        });
      }
    } finally {
      _fetching = false;
      if (_pending && _visible) {
        _scheduleRefresh();
      } else if (!_connected) {
        _scheduleRetry();
      }
    }
  }

  int _statusWeight(String st) {
    switch (st) {
      case 'critical':
        return 0;
      case 'alarm':
        return 1;
      case 'warning':
        return 2;
      case 'offline':
        return 3;
      default:
        return 4;
    }
  }

  void _toggleHeaderSort(String field) {
    HapticFeedback.selectionClick();
    setState(() {
      if (_sortBy == field) {
        _sortAsc = !_sortAsc;
      } else {
        _sortBy = field;
        _sortAsc = true;
      }
    });
  }

  List<BoilerHouseComparisonItemModel> get _filteredSorted {
    final q = _query.trim().toLowerCase();
    final search = AddressSearchQuery(q);
    final filtered = _items.where((it) {
      if (!search.isEmpty && !search.matches(it.address, extra: [it.siteNumber])) {
        return false;
      }
      switch (_filter) {
        case 'alerts':
          return _attentionStatus(it) != null;
        case 'deviation':
          return it.tempDeviationC != null &&
              it.tempDeviationC!.abs() > it.tempDeviationWarnC;
        case 'online':
          return _isOnline(it);
        case 'all':
        default:
          return true;
      }
    }).toList();

    num? metric(BoilerHouseComparisonItemModel item) => switch (_sortBy) {
      'eff' => item.efficiencyPct,
      'power' => item.thermalPowerGcalH,
      'dev' => item.tempDeviationC?.abs(),
      'makeup' => item.makeupFlowTH,
      'alerts' => item.activeAlertsCount + item.activeIncidentsCount,
      'status' => _statusWeight(item.overallStatus),
      _ => null,
    };

    filtered.sort((a, b) {
      final left = metric(a);
      final right = metric(b);
      // Отсутствие измерения не равно нулю. Пропуски остаются в конце.
      if (left == null && right != null) return 1;
      if (left != null && right == null) return -1;
      var cmp = left != null && right != null ? left.compareTo(right) : 0;
      if (cmp == 0 && _sortBy == 'status') {
        cmp = b.activeAlertsCount.compareTo(a.activeAlertsCount);
      }
      final address = a.address.toLowerCase().compareTo(b.address.toLowerCase());
      if (_sortBy == 'address') cmp = address;
      if (cmp != 0) return _sortAsc ? cmp : -cmp;
      return address != 0 ? address : a.boilerHouseId.compareTo(b.boilerHouseId);
    });
    return filtered;
  }

  void _openItem(BoilerHouseComparisonItemModel item) {
    HapticFeedback.selectionClick();
    if (widget.onSelectBoilerHouse != null) {
      widget.onSelectBoilerHouse!(item);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BoilerDigitalTwinScreen(
          boilerHouseId: item.boilerHouseId,
          initialTitle: item.address,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(isOfflineProvider, (_, _) {
      _retry?.cancel();
      _scheduleRefresh();
    });
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;
    final brightness = theme.brightness;
    final isDark = brightness == Brightness.dark;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final red = AppTheme.red(context);
    final orange = AppTheme.orange(context);

    final screenW = MediaQuery.sizeOf(context).width;
    final isDesktopTable = screenW >= 960;
    final isWideKpi = screenW >= 780;
    final hPad = AppTheme.pageHorizontalPadding(screenW);

    final list = _filteredSorted;
    final live = _items.where(_isOnline);
    final onlineCount = live.length;
    final powers = live.map((e) => e.thermalPowerGcalH).whereType<double>();
    final totalPower = powers.isEmpty ? null : powers.reduce((a, b) => a + b);
    final withEff = live.where((e) => e.efficiencyPct != null).toList();
    final avgEff = withEff.isEmpty
        ? null
        : withEff.fold<double>(0.0, (s, e) => s + e.efficiencyPct!) / withEff.length;
    final totalAlerts = _items.fold<int>(0, (s, e) => s + e.activeAlertsCount);
    final totalIncidents = _items.fold<int>(0, (s, e) => s + e.activeIncidentsCount);

    return Scaffold(
      key: const ValueKey('boiler_houses_comparison_screen'),
      backgroundColor: theme.scaffoldBackgroundColor,
      body: IosAmbientBackdrop(
        child: SafeArea(
          child: Column(
            children: [
              // ── Верхняя стеклянная шапка iOS 27.2.1 ──
              Padding(
                padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 8),
                child: Row(
                  children: [
                    IosMapLiquidGlass(
                      borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
                      onTap: () => Navigator.of(context).pop(),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7.5),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.arrow_back_ios_new_rounded, size: 14, color: onSurface),
                            const SizedBox(width: 4),
                            Text(
                              'Назад',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: onSurface,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 11),
                    if (screenW >= 480) ...[
                      IosSquircleIcon(
                        icon: Icons.compare_arrows_rounded,
                        color: accent,
                        size: 34,
                        iconSize: 18,
                      ),
                      const SizedBox(width: 10),
                    ],
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Сравнение котельных',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.25,
                            ),
                          ),
                          Text(
                            _lastLoaded == null
                                ? 'Сводка режимов, КПД, расхода газа, тревог и заявок'
                                : 'Загружено ${DateFormat('dd.MM.yyyy HH:mm:ss').format(_lastLoaded!)}',
                            key: const ValueKey('cmp_loaded_at'),
                            maxLines: _lastLoaded != null ? 2 : 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: onSurface.withValues(alpha: 0.6),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (screenW >= 620 && !_loading && !_stale) ...[
                      const SizedBox(width: 8),
                      IosStatusPill(
                        showDot: true,
                        color: onlineCount > 0 ? green : onSurface.withValues(alpha: 0.5),
                        label: 'Онлайн: $onlineCount / ${_items.length}',
                      ),
                    ],
                    if (widget.initialItems == null) ...[
                      const SizedBox(width: 8),
                      IosCircleIconButton(
                        icon: Icons.refresh_rounded,
                        tooltip: 'Обновить сводку',
                        onPressed: _load,
                      ),
                    ],
                  ],
                ),
              ),

              if (_stale && _items.isNotEmpty)
                Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 6),
                  child: Semantics(
                    liveRegion: true,
                    child: Row(
                      children: [
                        Icon(Icons.cloud_off_rounded, color: orange, size: 19),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _error != null
                                ? 'Не удалось обновить сводку. Показаны предыдущие данные.'
                                : 'Сводка из кэша. Текущее состояние котельных неизвестно.',
                            style: TextStyle(color: onSurface, fontSize: 13),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                    : _error != null && _items.isEmpty
                        ? IosEmptyState(
                            icon: Icons.cloud_off_rounded,
                            iconColor: red,
                            title: 'Ошибка загрузки',
                            subtitle: _error,
                            action: FilledButton.icon(
                              onPressed: _load,
                              icon: const Icon(Icons.refresh_rounded, size: 18),
                              label: const Text('Повторить'),
                            ),
                          )
                        : RefreshIndicator(
                            onRefresh: widget.initialItems == null ? _load : () async {},
                            child: IosAdaptiveBody(
                              useAmbientBackdrop: false,
                              maxWidth: 1520,
                              addDesktopPadding: false,
                              child: ListView(
                                padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 28),
                                children: [
                                  // ── Итоговая KPI-сетка (4 в ряд на Desktop, 2×2 на Mobile) ──
                                  _buildKpiGrid(
                                    isWide: isWideKpi,
                                    accent: accent,
                                    orange: orange,
                                    green: green,
                                    red: red,
                                    totalCount: _items.length,
                                    onlineCount: onlineCount,
                                    totalPower: totalPower,
                                    avgEff: avgEff,
                                    totalAlerts: totalAlerts,
                                    totalIncidents: totalIncidents,
                                  ),
                                  const SizedBox(height: 12),

                                  // ── Стеклянная панель фильтров, поиска и сортировки ──
                                  IosGlassCard(
                                    borderRadius: 18,
                                    padding: const EdgeInsets.all(10),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.stretch,
                                      children: [
                                        if (screenW >= 820)
                                          Row(
                                            children: [
                                              Expanded(
                                                child: _buildFilterPills(
                                                  context,
                                                  accent,
                                                  onSurface,
                                                  isDark,
                                                ),
                                              ),
                                              const SizedBox(width: 10),
                                              SizedBox(
                                                width: 240,
                                                child: IosSearchBar(
                                                  controller: _searchCtrl,
                                                  hintText: 'Адрес или участок...',
                                                  height: 38,
                                                  onChanged: (v) => setState(() => _query = v),
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              _buildSortControl(context, onSurface, isDark),
                                            ],
                                          )
                                        else ...[
                                          IosSearchBar(
                                            controller: _searchCtrl,
                                            hintText: 'Поиск по адресу или участку...',
                                            height: 40,
                                            onChanged: (v) => setState(() => _query = v),
                                          ),
                                          const SizedBox(height: 8),
                                          Row(
                                            children: [
                                              Expanded(
                                                child: SingleChildScrollView(
                                                  scrollDirection: Axis.horizontal,
                                                  physics: const BouncingScrollPhysics(),
                                                  child: _buildFilterPills(
                                                    context,
                                                    accent,
                                                    onSurface,
                                                    isDark,
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              _buildSortControl(context, onSurface, isDark),
                                            ],
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 12),

                                  if (list.isEmpty)
                                    IosGlassCard(
                                      borderRadius: AppTheme.cardCornerRadius,
                                      child: IosEmptyState(
                                        icon: Icons.filter_list_off_rounded,
                                        iconColor: accent,
                                        title: 'Котельных не найдено',
                                        subtitle: 'Нет объектов, подходящих под выбранные фильтры.',
                                        action: (_filter != 'all' || _query.isNotEmpty)
                                            ? OutlinedButton(
                                                onPressed: () {
                                                  _searchCtrl.clear();
                                                  setState(() {
                                                    _filter = 'all';
                                                    _query = '';
                                                  });
                                                },
                                                child: const Text('Сбросить фильтры'),
                                              )
                                            : null,
                                      ),
                                    )
                                  else if (isDesktopTable)
                                    _buildDesktopTable(context, list, isDark, onSurface)
                                  else
                                    Column(
                                      children: [
                                        for (final it in list) ...[
                                          _buildMobileCard(context, it, isDark, onSurface),
                                          const SizedBox(height: 10),
                                        ],
                                      ],
                                    ),
                                ],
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

  Widget _buildKpiGrid({
    required bool isWide,
    required Color accent,
    required Color orange,
    required Color green,
    required Color red,
    required int totalCount,
    required int onlineCount,
    required double? totalPower,
    required double? avgEff,
    required int totalAlerts,
    required int totalIncidents,
  }) {
    final needsAttention = _items.any((it) => _attentionStatus(it) != null);
    final cards = [
      _SummaryKpiCard(
        icon: Icons.domain_rounded,
        label: 'Котельных',
        value: '$totalCount',
        sub: _stale ? 'по прошлой сводке' : 'онлайн: $onlineCount',
        color: accent,
      ),
      _SummaryKpiCard(
        icon: Icons.local_fire_department_rounded,
        label: 'Суммарная мощность',
        value: totalPower != null
            ? '${TelemetryFormat.numRu(totalPower, decimals: 1)} Гкал/ч'
            : '—',
        sub: _stale ? 'по прошлой сводке' : 'по работающим датчикам',
        color: orange,
      ),
      _SummaryKpiCard(
        icon: Icons.speed_rounded,
        label: 'Средний КПД',
        value: avgEff != null ? '${TelemetryFormat.numRu(avgEff, decimals: 1)}%' : '—',
        sub: 'по объектам с данными',
        color: green,
      ),
      _SummaryKpiCard(
        icon: Icons.notifications_active_rounded,
        label: 'Тревоги и заявки',
        value: '$totalAlerts',
        sub: totalIncidents > 0
            ? 'открытых заявок: $totalIncidents'
            : _stale ? 'по прошлой сводке'
            : needsAttention ? 'требуют внимания'
            : onlineCount == 0 ? 'нет онлайн-данных' : 'нет открытых заявок',
        color: needsAttention ? red : accent,
      ),
    ];

    if (isWide) {
      return IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (int i = 0; i < cards.length; i++) ...[
              if (i > 0) const SizedBox(width: 10),
              Expanded(child: cards[i]),
            ],
          ],
        ),
      );
    }

    return Column(
      children: [
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: cards[0]),
              const SizedBox(width: 8),
              Expanded(child: cards[1]),
            ],
          ),
        ),
        const SizedBox(height: 8),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: cards[2]),
              const SizedBox(width: 8),
              Expanded(child: cards[3]),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildFilterPills(
    BuildContext context,
    Color accent,
    Color onSurface,
    bool isDark,
  ) {
    final filters = [
      ('all', 'Все'),
      ('alerts', 'Аварии и тревоги'),
      ('deviation', 'Выше порога отклонения'),
      ('online', _stale ? 'Были онлайн' : 'Онлайн'),
    ];
    return Wrap(
      runSpacing: 4,
      children: [
        for (final f in filters) ...[
          GestureDetector(
            key: ValueKey('cmp_filter_${f.$1}'),
            onTap: () {
              HapticFeedback.selectionClick();
              setState(() => _filter = f.$1);
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              curve: Curves.easeOutCubic,
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
              decoration: BoxDecoration(
                color: _filter == f.$1
                    ? accent
                    : onSurface.withValues(alpha: isDark ? 0.08 : 0.05),
                borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
                border: Border.all(
                  color: _filter == f.$1
                      ? accent.withValues(alpha: 0.7)
                      : onSurface.withValues(alpha: isDark ? 0.1 : 0.06),
                  width: 0.75,
                ),
              ),
              child: Text(
                f.$2,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: _filter == f.$1 ? FontWeight.w700 : FontWeight.w600,
                  color: _filter == f.$1 ? Colors.white : onSurface.withValues(alpha: 0.82),
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
        ],
      ],
    );
  }

  Widget _buildSortControl(BuildContext context, Color onSurface, bool isDark) {
    return Container(
      height: 36,
      padding: const EdgeInsets.only(left: 10, right: 4),
      decoration: BoxDecoration(
        color: onSurface.withValues(alpha: isDark ? 0.08 : 0.05),
        borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
        border: Border.all(color: AppTheme.glassBorder(context), width: 0.75),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              key: const ValueKey('cmp_sort_dropdown'),
              value: _sortBy,
              isDense: true,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: onSurface,
              ),
              items: const [
                DropdownMenuItem(value: 'status', child: Text('Статус')),
                DropdownMenuItem(value: 'address', child: Text('Адрес')),
                DropdownMenuItem(value: 'eff', child: Text('КПД')),
                DropdownMenuItem(value: 'power', child: Text('Мощность')),
                DropdownMenuItem(value: 'dev', child: Text('|Откл. T|')),
                DropdownMenuItem(value: 'makeup', child: Text('Подпитка')),
                DropdownMenuItem(value: 'alerts', child: Text('События')),
              ],
              onChanged: (v) {
                if (v != null && v != _sortBy) _toggleHeaderSort(v);
              },
            ),
          ),
          IconButton(
            tooltip: _sortAsc ? 'По возрастанию' : 'По убыванию',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
            icon: Icon(
              _sortAsc ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
              size: 15,
              color: onSurface.withValues(alpha: 0.7),
            ),
            onPressed: () {
              HapticFeedback.selectionClick();
              setState(() => _sortAsc = !_sortAsc);
            },
          ),
        ],
      ),
    );
  }

  Widget _buildDesktopTable(
    BuildContext context,
    List<BoilerHouseComparisonItemModel> list,
    bool isDark,
    Color onSurface,
  ) {
    final brightness = Theme.of(context).brightness;
    final red = AppTheme.red(context);
    final orange = AppTheme.orange(context);
    final green = AppTheme.green(context);
    final accent = AppTheme.accent(context);

    return IosGlassCard(
      padding: const EdgeInsets.symmetric(vertical: 6),
      borderRadius: AppTheme.cardCornerRadius,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
            child: Row(
              children: [
                Expanded(
                  flex: 32,
                  child: _SortableHeader(
                    'Котельная',
                    active: _sortBy == 'address',
                    asc: _sortAsc,
                    onTap: () => _toggleHeaderSort('address'),
                  ),
                ),
                const Expanded(flex: 9, child: _ColHeader('Котлы', alignRight: true)),
                Expanded(
                  flex: 13,
                  child: _SortableHeader(
                    'Мощность',
                    alignRight: true,
                    active: _sortBy == 'power',
                    asc: _sortAsc,
                    onTap: () => _toggleHeaderSort('power'),
                  ),
                ),
                Expanded(
                  flex: 10,
                  child: _SortableHeader(
                    'КПД',
                    alignRight: true,
                    active: _sortBy == 'eff',
                    asc: _sortAsc,
                    onTap: () => _toggleHeaderSort('eff'),
                  ),
                ),
                Expanded(
                  flex: 19,
                  child: Tooltip(
                    message: 'По модулю отклонения температуры подачи от цели',
                    child: _SortableHeader(
                      'Подача / Обратка',
                      alignRight: true,
                      active: _sortBy == 'dev',
                      asc: _sortAsc,
                      onTap: () => _toggleHeaderSort('dev'),
                    ),
                  ),
                ),
                Expanded(
                  flex: 11,
                  child: _SortableHeader(
                    'Подпитка',
                    alignRight: true,
                    active: _sortBy == 'makeup',
                    asc: _sortAsc,
                    onTap: () => _toggleHeaderSort('makeup'),
                  ),
                ),
                const Expanded(flex: 10, child: _ColHeader('Газ / Гкал', alignRight: true)),
                Expanded(
                  flex: 14,
                  child: Tooltip(
                    message: 'По сумме тревог и заявок',
                    child: _SortableHeader(
                      'События / Заявки',
                      alignRight: true,
                      active: _sortBy == 'alerts',
                      asc: _sortAsc,
                      onTap: () => _toggleHeaderSort('alerts'),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 0.75, color: onSurface.withValues(alpha: 0.08)),
          for (int i = 0; i < list.length; i++) ...[
            if (i > 0) Divider(height: 0.75, indent: 16, endIndent: 16, color: onSurface.withValues(alpha: 0.06)),
            Builder(
              builder: (_) {
                final it = list[i];
                final stColor = _rowColor(it, brightness);
                final isLeak = it.makeupFlowTH != null && it.makeupFlowTH! > it.maxMakeupFlowTH;
                final isDev = it.tempDeviationC != null &&
                    it.tempDeviationC!.abs() > it.tempDeviationWarnC;
                final effColor = it.efficiencyPct == null
                    ? onSurface.withValues(alpha: 0.45)
                    : (it.efficiencyPct! < it.targetEfficiencyPct - 10
                        ? red
                        : (it.efficiencyPct! < it.targetEfficiencyPct ? orange : green));

                return Material(
                  color: Colors.transparent,
                  child: InkWell(
                    key: ValueKey('cmp_row_${it.boilerHouseId}'),
                    hoverColor: accent.withValues(alpha: isDark ? 0.08 : 0.04),
                    onTap: () => _openItem(it),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                      child: Row(
                        children: [
                          Expanded(
                            flex: 32,
                            child: Row(
                              children: [
                                Container(
                                  width: 9,
                                  height: 9,
                                  decoration: BoxDecoration(
                                    color: stColor,
                                    shape: BoxShape.circle,
                                    boxShadow: [
                                      BoxShadow(
                                        color: stColor.withValues(alpha: 0.45),
                                        blurRadius: 6,
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        it.source == 'simulator' ? 'Тренажёр · ${it.address}' : it.address,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 13.2,
                                          fontWeight: FontWeight.w700,
                                          letterSpacing: -0.15,
                                        ),
                                      ),
                                      const SizedBox(height: 1),
                                      Text(
                                        '${_connectionLabel(it)} · домов: ${it.connectedHousesCount}'
                                        '${it.siteNumber != null && it.siteNumber!.isNotEmpty ? ' · уч. ${it.siteNumber}' : ''}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: onSurface.withValues(alpha: 0.56),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Expanded(
                            flex: 9,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Text(
                                  '${it.runningBoilersCount}/${it.totalBoilersCount}',
                                  textAlign: TextAlign.right,
                                  style: TextStyle(
                                    fontSize: 12.8,
                                    fontWeight: FontWeight.w800,
                                    color: it.faultyBoilersCount > 0 ? red : onSurface,
                                    fontFeatures: const [FontFeature.tabularFigures()],
                                  ),
                                ),
                                if (it.faultyBoilersCount > 0)
                                  Text(
                                    'авар: ${it.faultyBoilersCount}',
                                    style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w700,
                                      color: red,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          Expanded(
                            flex: 13,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Text(
                                  it.thermalPowerGcalH != null
                                      ? '${TelemetryFormat.numRu(it.thermalPowerGcalH, decimals: 1)} Гкал/ч'
                                      : '—',
                                  textAlign: TextAlign.right,
                                  style: const TextStyle(
                                    fontSize: 12.6,
                                    fontWeight: FontWeight.w700,
                                    fontFeatures: [FontFeature.tabularFigures()],
                                  ),
                                ),
                                if (it.installedPowerPct != null)
                                  Text(
                                    '${TelemetryFormat.numRu(it.installedPowerPct, decimals: 0)}% уст.',
                                    style: TextStyle(
                                      fontSize: 10.2,
                                      color: onSurface.withValues(alpha: 0.54),
                                      fontFeatures: const [FontFeature.tabularFigures()],
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          Expanded(
                            flex: 10,
                            child: Text(
                              it.efficiencyPct != null
                                  ? '${TelemetryFormat.numRu(it.efficiencyPct, decimals: 1)}%'
                                  : '—',
                              textAlign: TextAlign.right,
                              style: TextStyle(
                                fontSize: 12.8,
                                fontWeight: FontWeight.w800,
                                color: effColor,
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                          ),
                          Expanded(
                            flex: 19,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Text(
                                  it.supplyTempC != null
                                      ? '${TelemetryFormat.numRu(it.supplyTempC)}° / ${it.returnTempC != null ? '${TelemetryFormat.numRu(it.returnTempC)}°' : '—'}'
                                      : '—',
                                  textAlign: TextAlign.right,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                    color: isDev ? red : onSurface,
                                    fontFeatures: const [FontFeature.tabularFigures()],
                                  ),
                                ),
                                if (it.tempDeviationC != null)
                                  Text(
                                    'откл. ${TelemetryFormat.signedTemp(it.tempDeviationC)}',
                                    style: TextStyle(
                                      fontSize: 10.3,
                                      fontWeight: FontWeight.w600,
                                      color: isDev ? red : onSurface.withValues(alpha: 0.54),
                                      fontFeatures: const [FontFeature.tabularFigures()],
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          Expanded(
                            flex: 11,
                            child: Text(
                              it.makeupFlowTH != null
                                  ? '${TelemetryFormat.numRu(it.makeupFlowTH)} т/ч'
                                  : '—',
                              textAlign: TextAlign.right,
                              style: TextStyle(
                                fontSize: 12.4,
                                fontWeight: FontWeight.w700,
                                color: isLeak ? red : onSurface,
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                          ),
                          Expanded(
                            flex: 10,
                            child: Text(
                              it.specificGasM3PerGcal != null
                                  ? '${TelemetryFormat.numRu(it.specificGasM3PerGcal, decimals: 0)} м³'
                                  : '—',
                              textAlign: TextAlign.right,
                              style: const TextStyle(
                                fontSize: 12.3,
                                fontWeight: FontWeight.w600,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                          ),
                          Expanded(
                            flex: 14,
                            child: Wrap(
                              alignment: WrapAlignment.end,
                              spacing: 5,
                              runSpacing: 4,
                              children: [
                                IosStatusPill(
                                  label: _alertsLabel(it),
                                  color: stColor,
                                ),
                                if (it.activeIncidentsCount > 0) ...[
                                  IosStatusPill(
                                    label: 'З:${it.activeIncidentsCount}',
                                    color: orange,
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildMobileCard(
    BuildContext context,
    BoilerHouseComparisonItemModel it,
    bool isDark,
    Color onSurface,
  ) {
    final brightness = Theme.of(context).brightness;
    final stColor = _rowColor(it, brightness);
    final red = AppTheme.red(context);
    final orange = AppTheme.orange(context);
    final green = AppTheme.green(context);
    final isLeak = it.makeupFlowTH != null && it.makeupFlowTH! > it.maxMakeupFlowTH;
    final isDev =
        it.tempDeviationC != null && it.tempDeviationC!.abs() > it.tempDeviationWarnC;

    return IosGlassCard(
      padding: EdgeInsets.zero,
      borderRadius: AppTheme.cardCornerRadius,
      tintColor: it.overallStatus == 'critical' ? red : null,
      child: InkWell(
        key: ValueKey('cmp_row_${it.boilerHouseId}'),
        borderRadius: BorderRadius.circular(AppTheme.cardCornerRadius),
        onTap: () => _openItem(it),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(color: stColor, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          it.source == 'simulator' ? 'Тренажёр · ${it.address}' : it.address,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.15,
                          ),
                        ),
                        Text(
                          '${_connectionLabel(it)} · домов: ${it.connectedHousesCount}',
                          style: TextStyle(
                            fontSize: 11,
                            color: onSurface.withValues(alpha: 0.56),
                          ),
                        ),
                      ],
                    ),
                  ),
                  IosStatusPill(
                    label: _alertsLabel(it),
                    color: stColor,
                  ),
                  const SizedBox(width: 4),
                  Icon(Icons.chevron_right_rounded, size: 18, color: onSurface.withValues(alpha: 0.4)),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: _MiniMetric(
                      'Котлы',
                      '${it.runningBoilersCount}/${it.totalBoilersCount}',
                      valueColor: it.faultyBoilersCount > 0 ? red : null,
                    ),
                  ),
                  Expanded(
                    child: _MiniMetric(
                      'Мощность',
                      it.thermalPowerGcalH != null
                          ? '${TelemetryFormat.numRu(it.thermalPowerGcalH)} Гкал/ч'
                          : '—',
                      sub: it.installedPowerPct != null
                          ? '${TelemetryFormat.numRu(it.installedPowerPct, decimals: 0)}% уст.'
                          : null,
                    ),
                  ),
                  Expanded(
                    child: _MiniMetric(
                      'КПД',
                      it.efficiencyPct != null ? '${TelemetryFormat.numRu(it.efficiencyPct)}%' : '—',
                      valueColor: it.efficiencyPct == null
                          ? null
                          : (it.efficiencyPct! < it.targetEfficiencyPct - 10
                              ? red
                              : (it.efficiencyPct! < it.targetEfficiencyPct ? orange : green)),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: _MiniMetric(
                      'Подача / Обр.',
                      it.supplyTempC != null
                          ? '${TelemetryFormat.numRu(it.supplyTempC)}° / ${it.returnTempC != null ? '${TelemetryFormat.numRu(it.returnTempC)}°' : '—'}'
                          : '—',
                      valueColor: isDev ? red : null,
                    ),
                  ),
                  Expanded(
                    child: _MiniMetric(
                      'Подпитка',
                      it.makeupFlowTH != null ? '${TelemetryFormat.numRu(it.makeupFlowTH)} т/ч' : '—',
                      valueColor: isLeak ? red : null,
                    ),
                  ),
                  Expanded(
                    child: _MiniMetric(
                      'Заявки / Газ',
                      it.activeIncidentsCount > 0
                          ? 'Заявок: ${it.activeIncidentsCount}'
                          : (it.specificGasM3PerGcal != null
                              ? '${TelemetryFormat.numRu(it.specificGasM3PerGcal, decimals: 0)} м³/Гк'
                              : '—'),
                      valueColor: it.activeIncidentsCount > 0 ? orange : null,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ColHeader extends StatelessWidget {
  final String text;
  final bool alignRight;
  const _ColHeader(this.text, {this.alignRight = false});

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Text(
      text,
      textAlign: alignRight ? TextAlign.right : TextAlign.left,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w700,
        color: onSurface.withValues(alpha: 0.56),
      ),
    );
  }
}

class _SortableHeader extends StatelessWidget {
  final String text;
  final bool alignRight;
  final bool active;
  final bool asc;
  final VoidCallback onTap;

  const _SortableHeader(
    this.text, {
    this.alignRight = false,
    required this.active,
    required this.asc,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final accent = AppTheme.accent(context);
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 2),
        child: Row(
          mainAxisAlignment: alignRight ? MainAxisAlignment.end : MainAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: active ? accent : onSurface.withValues(alpha: 0.56),
                ),
              ),
            ),
            if (active) ...[
              const SizedBox(width: 2),
              Icon(
                asc ? Icons.arrow_drop_up_rounded : Icons.arrow_drop_down_rounded,
                size: 16,
                color: accent,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SummaryKpiCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final String sub;
  final Color color;

  const _SummaryKpiCard({
    required this.icon,
    required this.label,
    required this.value,
    required this.sub,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return IosGlassCard(
      padding: const EdgeInsets.fromLTRB(13, 12, 13, 12),
      borderRadius: 18,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              IosSquircleIcon(icon: icon, color: color, size: 26, iconSize: 14, soft: true),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.2,
                    fontWeight: FontWeight.w600,
                    color: onSurface.withValues(alpha: 0.62),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.4,
                color: color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            sub,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 10.8, color: onSurface.withValues(alpha: 0.54)),
          ),
        ],
      ),
    );
  }
}

class _MiniMetric extends StatelessWidget {
  final String label;
  final String value;
  final String? sub;
  final Color? valueColor;
  const _MiniMetric(this.label, this.value, {this.sub, this.valueColor});

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 10.2, color: onSurface.withValues(alpha: 0.55)),
        ),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12.6,
            fontWeight: FontWeight.w800,
            color: valueColor ?? onSurface,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        if (sub != null)
          Text(
            sub!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 10, color: onSurface.withValues(alpha: 0.5)),
          ),
      ],
    );
  }
}
