import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:dio/dio.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import '../models/ai_report.dart';
import '../providers/connectivity_provider.dart';
import '../services/base_api_service.dart';
import '../services/file_export_helper.dart';
import '../services/permission_service.dart';
import '../services/realtime_event_bus.dart';
import '../widgets/ai_report_sheet.dart';
import '../widgets/ios_ui.dart';
import '../utils/app_theme.dart';
import '../utils/error_message_mapper.dart';
import '../utils/network_errors.dart';
import '../utils/money_format.dart' show pluralRu;
import '../utils/realtime_screen_mixin.dart';
import 'benefits_screen.dart';
import 'ai_analytics_screen.dart';
import 'cashier_detail/cashier_detail_screen.dart';
import 'reports/payments_register_screen.dart';
import 'reports/sales_registry_screen.dart';
import 'reports/report_sections/aging_bucket_payments_sheet.dart';
import 'reports/report_sections/debt_aging_section.dart';
import 'reports/report_sections/executive_summary_section.dart';
import 'reports/report_pages.dart';
import 'reports/report_pdf_tables.dart';
import 'reports/report_scope.dart';
import 'reports/report_utils.dart';

/// Экран отчётов и реестров — 7 аналитических отчётов + экспорт.
/// Каждый отчёт показывает принципиально разную аналитику,
/// используя различные данные из API.
class ReportsScreen extends ConsumerStatefulWidget {
  /// Если передан тип отчёта (например, из поиска по настройкам),
  /// экран сразу открывает выбранный отчёт после загрузки периодов.
  final String? initialReportType;

  const ReportsScreen({super.key, this.initialReportType});

  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen>
    with RealtimeScreenMixin<ReportsScreen> {
  String? _selectedPeriod;
  bool _rangeMode = false;
  bool _filtersExpanded = false;
  String? _selectedPeriodFrom;
  String? _selectedPeriodTo;
  ReportScope _scope = const ReportScope();
  String get _selectedLocationName => _scope.label;
  String? get _targetPeriod => _rangeMode ? (_selectedPeriodTo ?? _selectedPeriod) : _selectedPeriod;
  static const _snapshots = {'debtors', 'debt_aging', 'benefit_stats'};
  static const _paged = {'turnover', 'receipts', 'debtors'};
  bool _loadingPage = false;
  bool _searching = false;
  Timer? _searchTimer;
  String _debtorAgingFilter = 'all';
  List<String> _periods = [];
  Map<String, Map<String, dynamic>> _periodMeta = {};
  String? _openPeriodHint; // Если последний месяц открыт с 0 ₽ оплат
  String? _defaultClosedPeriod;

  // Текущий отчёт
  Map<String, dynamic>? _reportData;
  bool _isLoading = false;
  bool _isExporting = false;
  bool _loadingPeriods = true;
  int _reportRequest = 0;
  int _periodsRequest = 0;
  bool _pendingPeriods = false;
  bool _pendingReport = false;
  bool _refreshing = false;
  String? _error;
  String? _periodsError;

  // Фильтры реестра квитанций и должников (храним в State, чтобы не сбрасывались при rebuild)
  final TextEditingController _receiptsSearchController = TextEditingController();
  final TextEditingController _houseSummarySearchController = TextEditingController();
  String _receiptsStatusFilter = 'all'; // all | paid | paid_with_debt | partial | open_current | unpaid | overpaid
  bool _debtorsOnlyOverdue = true;
  double _courtMinDebt = 5000.0;
  int _courtMinMonths = 3;
  bool _showAllAdjAccounts = false;

  bool _isPeriodOpen(String? period) {
    if (period == null) return false;
    final meta = _periodMeta[period];
    if (meta == null) return false;
    return meta['is_closed'] == false;
  }

  String _activePeriodLabel() {
    if (_snapshots.contains(_lastReportType)) {
      return _formatPeriodString(_targetPeriod ?? '');
    }
    if (_rangeMode && _selectedPeriodFrom != null && _selectedPeriodTo != null) {
      if (_selectedPeriodFrom == _selectedPeriodTo) {
        return _formatPeriodString(_selectedPeriodTo!);
      }
      return '${_formatPeriodString(_selectedPeriodFrom!)} — ${_formatPeriodString(_selectedPeriodTo!)}';
    }
    return _selectedPeriod != null ? _formatPeriodString(_selectedPeriod!) : 'Выберите';
  }

  void _openAccountCard(dynamic rawDocId) {
    final docId = rawDocId is int ? rawDocId : int.tryParse('${rawDocId ?? ''}');
    if (docId == null || docId <= 0) return;
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => CashierDetailScreen(docId: docId)),
    );
  }

  String? _lastReportType;
  bool _initialReportOpened = false;
  bool _highlightExportXlsx = false;

  @override
  void initState() {
    super.initState();
    _loadPeriods();
    subscribeRealtime(
      const {
        'payment_document',
        'cashier_operation',
        'cashier_shift',
        'tariff',
        'benefit',
        'subsidy',
        'extra_service',
        'extra_service_subscriber',
        'account_extra_service',
        'billing_period',
        'receipt_reconcile',
        'legal_case',
        'debt_notice',
        'account',
        'saved_location',
        'boiler_house',
        'payment_promise',
        'gis_pd_penalty',
        'gis_pd_debt',
      },
      readsFromServer: true,
      onEvents: (events) {
        _pendingReport = true;
        _pendingPeriods |= events.any((event) =>
            event.matchesEntity('billing_period') || event.matchesEntity('tariff') ||
            (event.matchesEntity('payment_document') &&
                (event.isBulkReload || event.action != RealtimeAction.update)));
        _refreshCurrentReport();
      },
    );
  }

  Future<void> _refreshCurrentReport() async {
    if (!mounted || _loadingPeriods || _isLoading || _loadingPage || _searching || _refreshing || _isExporting) return;
    _refreshing = true;
    try {
      while (mounted && _pendingReport && !_isLoading && !_loadingPage && !_searching && !_isExporting) {
        _pendingReport = false;
        final refreshPeriods = _pendingPeriods;
        _pendingPeriods = false;
        final generation = _reportRequest;
        if (refreshPeriods) await _loadPeriods(silent: true);
        if (mounted && generation == _reportRequest && _lastReportType != null) {
          await _loadReport(_lastReportType!, silent: true);
        }
      }
    } finally {
      _refreshing = false;
    }
  }

  void _finishReport(int request) {
    if (!mounted || request != _reportRequest) return;
    setState(() {
      _isLoading = false;
      _searching = false;
      _loadingPage = false;
    });
    if (_pendingReport) _refreshCurrentReport();
  }

  void _finishExport() {
    if (!mounted) return;
    setState(() => _isExporting = false);
    if (_pendingReport) _refreshCurrentReport();
  }

  void _closeReport() {
    ++_reportRequest;
    _searchTimer?.cancel();
    setState(() {
      _loadingPage = false;
      _searching = false;
      _lastReportType = null;
      _filtersExpanded = false;
      _reportData = null;
      _isLoading = false;
      _error = null;
    });
  }

  @override
  void dispose() {
    _searchTimer?.cancel();
    _receiptsSearchController.dispose();
    _houseSummarySearchController.dispose();
    super.dispose();
  }

  Future<void> _loadPeriods({bool silent = false}) async {
    final request = ++_periodsRequest;
    if (!silent) {
      setState(() { _loadingPeriods = true; _periodsError = null; });
    }
    try {
      final dio = ref.read(dioProvider);
      List<String> periods = [];
      final metaMap = <String, Map<String, dynamic>>{};
      String? openHint;
      String? defaultClosed;

      try {
        final bpResp = await dio.get(
          '/tariffs/billing-periods',
          queryParameters: {'limit': 240, 'include_backfill': false},
        );
        final bpData = bpResp.data;
        final List rawList = bpData is List
            ? bpData
            : (bpData is Map && bpData['periods'] is List
                ? bpData['periods'] as List
                : (bpData is Map && bpData['items'] is List ? bpData['items'] as List : const []));
        final bpMaps = rawList.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
        for (final m in bpMaps) {
          final pd = extractBillingPeriod(m);
          if (pd != null && pd.isNotEmpty) {
            periods.add(pd);
            metaMap[pd] = m;
          }
        }
        if (bpMaps.isNotEmpty) {
          final smartDefault = pickDefaultReportPeriod(bpMaps);
          final newest = extractBillingPeriod(bpMaps.first);
          if (smartDefault != null && newest != null && smartDefault != newest) {
            openHint = newest;
            defaultClosed = smartDefault;
          }
        }
      } catch (_) {
        // Fallback ниже на /payment-documents/periods
      }

      if (periods.isEmpty) {
        final resp = await dio.get(
          '/payment-documents/periods',
          queryParameters: {'include_backfill': false},
        );
        final data = resp.data;
        if (data is List) {
          periods = data.map((e) => e.toString()).toList();
        }
      }

      if (!mounted || request != _periodsRequest) return;
      setState(() {
        _periodsError = null;
        _periods = periods;
        _periodMeta = metaMap;
        _openPeriodHint = openHint;
        _defaultClosedPeriod = defaultClosed;
        if (!periods.contains(_selectedPeriod)) _selectedPeriod = defaultClosed ?? periods.firstOrNull;
        if (!periods.contains(_selectedPeriodTo)) _selectedPeriodTo = _selectedPeriod;
        if (!periods.contains(_selectedPeriodFrom)) _selectedPeriodFrom = periods.lastOrNull;
      });
    } catch (e) {
      debugPrint('❌ Ошибка загрузки периодов: $e');
      if (!mounted || request != _periodsRequest) return;
      if (!silent || _periods.isEmpty) {
        setState(() => _periodsError = 'Не удалось загрузить периоды');
      }
    }
    if (mounted) setState(() => _loadingPeriods = false);
    if (_pendingReport) _refreshCurrentReport();
    if (mounted &&
        !silent &&
        !_initialReportOpened &&
        widget.initialReportType != null &&
        widget.initialReportType!.isNotEmpty) {
      final type = widget.initialReportType!;
      if (type == 'export_xlsx') {
        _initialReportOpened = true;
        setState(() => _highlightExportXlsx = true);
      } else {
        final needsPeriod =
            type != 'benefit_stats' && type != 'monthly' && type != 'debt_aging';
        if (!needsPeriod || _selectedPeriod != null) {
          _initialReportOpened = true;
          await _loadReport(type);
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return PopScope(
      canPop: _lastReportType == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _lastReportType != null) _closeReport();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: _lastReportType == null
              ? null
              : IconButton(
                  tooltip: 'К списку отчётов',
                  icon: const Icon(Icons.arrow_back_rounded),
                  onPressed: _closeReport,
                ),
          title: const FittedBox(fit: BoxFit.scaleDown, child: Text('Реестры и отчёты')),
          actions: [
            if (!_compact && _lastReportType == null) ...[
              _aiDebtButton(),
              const SizedBox(width: 8),
            ],
            IosCircleIconButton(
              icon: Icons.auto_awesome_rounded,
              tooltip: 'ИИ-аналитика',
              onPressed: () => Navigator.push(context, MaterialPageRoute<void>(
                builder: (_) => const AiAnalyticsScreen(),
              )),
            ),
            const SizedBox(width: 8),
            IosCircleIconButton(
              icon: Icons.help_outline_rounded,
              tooltip: 'Как читать отчёты',
              onPressed: () => showFinanceGlossarySheet(context),
            ),
            const SizedBox(width: 12),
          ],
        ),
        body: Column(
          children: [
            // Фильтры
            if (!_compact && MediaQuery.viewInsetsOf(context).bottom == 0)
              _buildFilters(theme, isDark),
            if (_searching || _isExporting) const LinearProgressIndicator(minHeight: 2),
            // Предупреждение если периоды не загрузились
            if (_periodsError != null)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                color: AppTheme.orange(context).withAlpha(isDark ? 36 : 24),
                child: Row(
                  children: [
                    Icon(Icons.warning_amber, color: AppTheme.orange(context), size: 18),
                    const SizedBox(width: 8),
                    Expanded(child: Text(_periodsError!, style: TextStyle(fontSize: 13, color: AppTheme.orange(context)))),
                    TextButton(
                      onPressed: _loadPeriods,
                      child: const Text('Повторить', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
              ),
            const Divider(height: 1),
            // Каталог отчётов + результат
            Expanded(
              child: _isLoading
                  ? const Center(child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(),
                        SizedBox(height: 12),
                        Text('Формирование отчёта...'),
                      ],
                    ))
                  : _error != null
                      ? SingleChildScrollView(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: IosEmptyState(
                              icon: Icons.error_outline,
                              title: 'Ошибка',
                              subtitle: _error!,
                              action: Wrap(
                                alignment: WrapAlignment.center,
                                spacing: 8,
                                children: [
                                  TextButton(
                                    onPressed: _closeReport,
                                    child: const Text('К списку отчётов'),
                                  ),
                                  FilledButton(
                                    onPressed: _reloadActive,
                                    child: const Text('Повторить'),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        )
                      : _reportData != null
                          ? _buildReportResult(theme, isDark)
                          : _loadingPeriods
                              ? const Center(child: CircularProgressIndicator())
                              : _buildReportCatalog(theme, isDark),
            ),
          ],
        ),
      ),
    );
  }

  bool get _compact {
    final size = MediaQuery.sizeOf(context);
    return size.width < 700 || size.height < 500;
  }

  Widget _buildFilters(ThemeData theme, bool isDark) {
    final activePeriod = _targetPeriod;
    final isSnapshot = _snapshots.contains(_lastReportType);
    final shortScreen = _reportData != null && MediaQuery.sizeOf(context).height < 720;
    final viewingOpen = !shortScreen && !_rangeMode && _isPeriodOpen(activePeriod);
    final showOpenSwitchBanner = !shortScreen && !_rangeMode &&
        _openPeriodHint != null &&
        _selectedPeriod != null &&
        _selectedPeriod != _openPeriodHint;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ReportScopePicker(
            value: _scope,
            onChanged: (scope) {
              setState(() => _scope = scope);
              _reloadActive();
            },
          ),
          const SizedBox(height: 8),
          if (!isSnapshot) ...[
            SizedBox(
              width: double.infinity,
              child: IosSegmentedControl<bool>(
                segments: const {false: 'Один месяц', true: 'Диапазон'},
                selected: _rangeMode,
                onChanged: (range) {
                  setState(() {
                    _rangeMode = range;
                    if (_rangeMode && _periods.isNotEmpty) {
                      _selectedPeriodTo ??= _selectedPeriod ?? _periods.first;
                      _selectedPeriodFrom ??= _periods.last;
                    }
                  });
                  _reloadActive();
                },
              ),
            ),
            const SizedBox(height: 8),
          ],
          if (!_rangeMode || isSnapshot)
            InkWell(
              borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius),
              onTap: () => _showPeriodPicker(target: _rangeMode ? 'to' : 'single'),
              child: InputDecorator(
                decoration: InputDecoration(
                  labelText: isSnapshot ? 'Срез на конец периода' : 'Период',
                  isDense: true,
                  prefixIcon: const Icon(Icons.calendar_month, size: 18),
                  suffixIcon: activePeriod != null && _periodMeta.containsKey(activePeriod)
                      ? Padding(
                          padding: const EdgeInsets.only(right: 10),
                          child: Align(
                            alignment: Alignment.centerRight,
                            widthFactor: 1,
                            child: IosStatusPill(
                              label: _isPeriodOpen(activePeriod) ? 'Открыт' : 'Закрыт',
                              color: _isPeriodOpen(activePeriod)
                                  ? AppTheme.orange(context)
                                  : AppTheme.green(context),
                            ),
                          ),
                        )
                      : null,
                ),
                child: Text(
                  activePeriod != null ? _formatPeriodString(activePeriod) : 'Выберите',
                  style: const TextStyle(fontSize: 13.5),
                ),
              ),
            )
          else
            LayoutBuilder(builder: (context, box) {
              final from = _periodField('От', 'from', _selectedPeriodFrom, Icons.calendar_today);
              final to = _periodField('До', 'to', _selectedPeriodTo, Icons.event);
              if (box.maxWidth < 430) {
                return Column(children: [from, const SizedBox(height: 10), to]);
              }
              return Row(
                children: [
                  Expanded(child: from),
                  const SizedBox(width: 8),
                  Expanded(child: to),
                ],
              );
            }),
          if (showOpenSwitchBanner) ...[
            const SizedBox(height: 6),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: AppTheme.accent(context).withAlpha(isDark ? 32 : 18),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppTheme.accent(context).withAlpha(65)),
              ),
              child: Row(
                children: [
                  Icon(Icons.info_outline, size: 16, color: AppTheme.accent(context)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Показан закрытый период ${_formatPeriodString(_selectedPeriod!)} · '
                      'Открытый ${_formatPeriodString(_openPeriodHint!)} (только начислено)',
                      style: TextStyle(fontSize: 11.5, color: theme.colorScheme.onSurface),
                    ),
                  ),
                  TextButton(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () {
                      setState(() => _selectedPeriod = _openPeriodHint);
                      _reloadActive();
                    },
                    child: const Text('Переключить', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                  ),
                ],
              ),
            ),
          ] else if (viewingOpen) ...[
            const SizedBox(height: 6),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: AppTheme.orange(context).withAlpha(isDark ? 36 : 20),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppTheme.orange(context).withAlpha(80)),
              ),
              child: Row(
                children: [
                  Icon(Icons.lock_open_rounded, size: 16, color: AppTheme.orange(context)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Открытый период: текущие начисления отделены от просроченной задолженности.',
                      style: TextStyle(fontSize: 11.5, color: theme.colorScheme.onSurface),
                    ),
                  ),
                  if (_defaultClosedPeriod != null)
                    TextButton(
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: () {
                        setState(() => _selectedPeriod = _defaultClosedPeriod);
                        _reloadActive();
                      },
                      child: Text(
                        _formatPeriodString(_defaultClosedPeriod!),
                        style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _periodField(String label, String target, String? period, IconData icon) {
    return InkWell(
      borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius),
      onTap: () => _showPeriodPicker(target: target),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          isDense: true,
          prefixIcon: Icon(icon, size: 16),
        ),
        child: Text(
          period != null ? _formatPeriodString(period) : 'Выберите',
          style: const TextStyle(fontSize: 13),
        ),
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════
  // КАТАЛОГ ОТЧЁТОВ
  // ═══════════════════════════════════════════════════════════════════

  Widget _aiDebtButton() => FilledButton.tonalIcon(
    icon: const Icon(Icons.auto_awesome_rounded, size: 18),
    label: const Text('ИИ-аналитика долгов'),
    onPressed: _loadingPeriods || _isExporting
        ? null
        : () => _loadReport('ai_debt'),
  );

  Widget _buildReportCatalog(ThemeData theme, bool isDark) {
    final rights = ref.watch(permissionStateProvider);
    return ListView(
      key: const PageStorageKey('report_catalog'),
      padding: const EdgeInsets.all(12),
      children: [
        if (_compact) ...[
          _buildFilters(theme, isDark),
          _aiDebtButton(),
          const SizedBox(height: 12),
        ],
        if (_highlightExportXlsx) ...[
          IosGlassCard(
            key: const Key('reports_export_xlsx_highlight'),
            tintColor: AppTheme.green(context),
            margin: const EdgeInsets.only(bottom: 14),
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    IosSquircleIcon(
                      icon: Icons.table_chart_rounded,
                      color: AppTheme.green(context),
                      size: 36,
                      iconSize: 20,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Экспорт в Excel (.xlsx)',
                            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                          ),
                          Text(
                            'Период: ${_activePeriodLabel()} · ${_scope.label}',
                            style: TextStyle(
                              fontSize: 12,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    key: const Key('reports_export_xlsx_primary_btn'),
                    onPressed: _isExporting ? null : () => _loadReport('export_xlsx'),
                    icon: _isExporting
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.download_rounded, size: 18),
                    label: Text(_isExporting ? 'Идёт выгрузка…' : 'Выгрузить Excel'),
                  ),
                ),
              ],
            ),
          ),
        ],
        _buildReportCategory(
          'Финансовые отчёты',
          Icons.account_balance_wallet,
          AppTheme.green(context),
          [
            _ReportItem(
              icon: Icons.table_chart_outlined,
              color: AppTheme.accent(context),
              title: 'Оборотная ведомость',
              subtitle: 'Сальдо, начисления, перерасчёты, оплаты и сверка по активным услугам',
              type: 'turnover',
            ),
            _ReportItem(
              icon: Icons.warning_amber_rounded,
              color: AppTheme.red(context),
              title: 'Список неплательщиков',
              subtitle: 'Давность неоплаты, суд. приказ, риск СИД >36 мес., хроники и Парето',
              type: 'debtors',
            ),
          ],
        ),
        const SizedBox(height: 16),
        _buildReportCategory(
          'Аналитика',
          Icons.analytics_outlined,
          _reportTextColor(AppTheme.systemIndigo),
          [
            _ReportItem(
              icon: Icons.home_work,
              color: AppTheme.orange(context),
              title: 'Сводка по домам',
              subtitle: 'Текущая собираемость, охват плательщиков и хроники по домам',
              type: 'house_summary',
            ),
            _ReportItem(
              icon: Icons.show_chart,
              color: Colors.cyan,
              title: 'Помесячная динамика',
              subtitle: 'Честная собираемость, охват ЛС, структура оплат и движение долга',
              type: 'monthly',
            ),
            _ReportItem(
              icon: Icons.hourglass_bottom,
              color: Colors.brown,
              title: 'Старение долгов и дисциплина',
              subtitle: 'Сроки неоплаты (1–2, 3–5, 6–11, 12+ мес., никогда), сегменты и Парето',
              type: 'debt_aging',
            ),
          ],
        ),
        const SizedBox(height: 16),
        _buildReportCategory(
          'Реестры',
          Icons.list_alt,
          _reportTextColor(Colors.deepPurple),
          [
            if (SalesRegistryScreen.allowed(rights))
              _ReportItem(
                icon: Icons.fact_check_outlined,
                color: AppTheme.green(context),
                title: SalesRegistryScreen.title,
                subtitle: SalesRegistryScreen.subtitle(rights),
                type: 'sales_registry',
              ),
            _ReportItem(
              icon: Icons.payments_rounded,
              color: AppTheme.green(context),
              title: 'Реестр оплат',
              subtitle: 'Кто оплатил, когда и за какой период · месяц / период · все дома, котельная или дом',
              type: 'payments_register',
            ),
            _ReportItem(
              icon: Icons.receipt_long,
              color: Colors.deepPurple,
              title: 'Реестр квитанций',
              subtitle: 'Полный список документов с поиском и итоговой строкой',
              type: 'receipts',
            ),
            _ReportItem(
              icon: Icons.card_giftcard,
              color: AppTheme.systemPurple,
              title: 'Статистика льгот',
              subtitle: 'Количество льготников и суммы скидок по категориям',
              type: 'benefit_stats',
            ),
          ],
        ),
        const SizedBox(height: 16),
        _buildReportCategory(
          'Экспорт',
          Icons.download,
          isDark ? Colors.brown.shade100 : Colors.brown,
          [
            _ReportItem(
              icon: Icons.table_chart,
              color: AppTheme.green(context),
              title: _isExporting ? 'Экспорт...' : 'Экспорт в Excel',
              subtitle: _isExporting ? 'Идёт выгрузка...' : 'Выгрузка всех документов за период в XLSX-файл',
              type: 'export_xlsx',
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildReportCategory(String title, IconData icon, Color color, List<_ReportItem> items) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 20, color: color),
            const SizedBox(width: 8),
            Text(title, style: TextStyle(
              fontSize: 15, fontWeight: FontWeight.w700, color: color,
            )),
          ],
        ),
        const SizedBox(height: 8),
        ...items.map((item) => IosGlassCard(
          margin: const EdgeInsets.only(bottom: 6),
          padding: EdgeInsets.zero,
          child: ListTile(
            leading: IosSquircleIcon(
              icon: item.icon,
              color: item.color,
              size: 36,
              iconSize: 20,
            ),
            title: Text(item.title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
            subtitle: Text(item.subtitle, style: TextStyle(
              fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant,
            )),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _loadReport(item.type),
          ),
        )),
      ],
    );
  }

  // ═══════════════════════════════════════════════════════════════════
  // ЗАГРУЗКА ДАННЫХ
  // ═══════════════════════════════════════════════════════════════════

  void _reloadActive() {
    final type = _lastReportType;
    if (type != null) _loadReport(type);
  }

  /// Одна база фильтров для экрана, догрузки и обеих выгрузок.
  Map<String, dynamic> _filters(String type, {bool excel = false}) {
    final end = _targetPeriod;
    final snapshot = _snapshots.contains(type);
    final start = _rangeMode && !snapshot ? (_selectedPeriodFrom ?? end) : end;
    final search = switch (type) {
      'receipts' => _receiptsSearchController.text.trim(),
      'house_summary' => _houseSummarySearchController.text.trim(),
      _ => '',
    };
    return {
      ..._scope.query,
      if (snapshot && !excel)
        'period_date': ?end
      else ...{
        'period_from': ?start,
        'period_to': ?end,
      },
      if (search.isNotEmpty) 'search': search,
      if (type == 'receipts' && _receiptsStatusFilter != 'all')
        'receipt_status': _receiptsStatusFilter,
      if (const {'debtors', 'debt_aging', 'house_summary', 'monthly'}.contains(type)) ...{
        'court_min_debt': _courtMinDebt,
        'court_min_months': _courtMinMonths,
        'only_overdue': _debtorsOnlyOverdue,
      },
      if (type == 'debtors' && _debtorAgingFilter != 'all') ...{
        if (const {'court_ready', 'sid_risk', 'token_payment'}.contains(_debtorAgingFilter))
          '${_debtorAgingFilter}_only': true
        else
          'aging_bucket': _debtorAgingFilter,
      },
    };
  }

  void _scheduleSearch(String type) {
    _searchTimer?.cancel();
    ++_reportRequest;
    setState(() => _searching = true);
    _searchTimer = Timer(const Duration(milliseconds: 300), () {
      if (mounted && _lastReportType == type) _loadReport(type, search: true);
    });
  }

  Future<void> _loadReport(
    String type, {
    bool silent = false,
    bool append = false,
    bool search = false,
  }) async {
    if (type == 'sales_registry') {
      if (!SalesRegistryScreen.allowed(ref.read(permissionStateProvider))) return;
      await Navigator.push(context, MaterialPageRoute<void>(
        builder: (_) => const SalesRegistryScreen(),
      ));
      return;
    }

    if (type == 'payments_register') {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => PaymentsRegisterScreen(
            initialPeriod: _selectedPeriod,
            initialRangeMode: _rangeMode,
            initialPeriodFrom: _selectedPeriodFrom,
            initialPeriodTo: _selectedPeriodTo,
            initialLocationId: _scope.locationId,
            initialLocationName: _scope.locationName,
            initialBoilerHouseId: _scope.boilerHouseId,
            initialBoilerHouseName: _scope.boilerHouseName,
            initialOffBalance: _scope.offBalance,
            availablePeriods: _periods,
          ),
        ),
      );
      return;
    }

    // Проверяем необходимость периода
    final needsPeriod = type != 'benefit_stats' && type != 'monthly' && type != 'debt_aging';
    if (needsPeriod && _targetPeriod == null) {
      if (silent) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('❌ Выберите период'),
          backgroundColor: AppTheme.red(context),
          duration: const Duration(seconds: 3),
          action: _periodsError != null
              ? SnackBarAction(label: 'Повторить', textColor: Colors.white, onPressed: _loadPeriods)
              : null,
        ),
      );
      return;
    }

    if (type == 'ai_debt') {
      final end = DateTime.tryParse(_targetPeriod ?? '');
      final start = _rangeMode
          ? DateTime.tryParse(_selectedPeriodFrom ?? '')
          : end;
      if (start == null || end == null || start.isAfter(end)) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Проверьте границы расчётного периода'),
          ),
        );
        return;
      }
      String month(DateTime d) =>
          DateTime(d.year, d.month).toIso8601String().substring(0, 10);
      await showAiReport(
        context,
        kind: 'debt',
        // Keep the original report available beyond the Pulse two-year limit.
        assistant: (end.year - start.year) * 12 + end.month - start.month < 24
            ? AssistantTask.standardReport
            : null,
        dateFrom: month(start),
        dateTo: month(end),
        scope: _scope,
      );
      return;
    }

    // Экспорт в Excel — отдельная логика
    if (type == 'export_xlsx') {
      await _exportXlsx();
      return;
    }

    if (append && (_loadingPage || _searching || _isLoading || _reportData == null)) return;
    _searchTimer?.cancel();
    _lastReportType = type;
    final request = ++_reportRequest;
    final previous = _reportData;
    final existing = (previous?['docs'] as List?)?.cast<ReportRow>() ?? const <ReportRow>[];
    final params = _filters(type);
    setState(() {
      _loadingPage = append;
      _searching = search;
      _isLoading = (!silent && !append && !search) || previous == null;
      _error = null;
      if (_isLoading) {
        _reportData = null;
        _showAllAdjAccounts = false;
      }
    });

    try {
      final dio = ref.read(dioProvider);
      final ReportRow data;
      if (_paged.contains(type)) {
        final pages = ReportPages(dio, type, params);
        data = await pages.fetch(
          offset: append ? existing.length : 0,
          limit: silent ? existing.length.clamp(200, 1000) : 200,
        );
        if (!mounted || request != _reportRequest) return;
        if (silent && existing.length > 1000) {
          final refreshed = List<ReportRow>.of(data['docs'] as List<ReportRow>);
          final depth = (data['total_matched'] as int).clamp(0, existing.length);
          while (refreshed.length < depth) {
            final page = await pages.fetch(
              offset: refreshed.length,
              limit: (depth - refreshed.length).clamp(1, 1000),
            );
            if (!mounted || request != _reportRequest) return;
            ReportPages.checkPage(data, page);
            refreshed.addAll(page['docs'] as List<ReportRow>);
          }
          data['docs'] = refreshed;
        }
        if (append) {
          ReportPages.checkPage(previous!, data);
          data['docs'] = [...existing, ...data['docs'] as List<ReportRow>];
        }
      } else {
        final path = switch (type) {
          'benefit_stats' => '/benefits/summary',
          'monthly' => '/payment-documents/reports/monthly-dynamics',
          'debt_aging' => '/payment-documents/reports/debt-aging',
          'house_summary' => '/payment-documents/collection-analytics',
          _ => throw ArgumentError.value(type),
        };
        final response = await dio.get(path, queryParameters: params);
        if (!mounted || request != _reportRequest) return;
        final body = response.data;
        data = switch (type) {
          'monthly' => {'periods': body},
          'debt_aging' => {'aging': body},
          'benefit_stats' => {
            'summary': body,
            'benefits': body['items'] ?? [],
            'by_category': body['by_category'] ?? [],
          },
          _ => Map<String, dynamic>.from(body as Map),
        };
        data['type'] = type;
      }
      setState(() => _reportData = data);
    } catch (e) {
      if (!mounted || request != _reportRequest) return;
      if (append) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось загрузить страницу. $e')),
        );
      } else if (!silent || previous == null) {
        setState(() => _error = ref.read(isOfflineProvider) && isNetworkError(e)
            ? 'Для отчёта нужна полная история. Завершите синхронизацию при подключении.'
            : ErrorMessageMapper.map(e));
      }
    } finally {
      _finishReport(request);
    }
  }

  Widget _pageFooter() {
    final loaded = (_reportData?['docs'] as List?)?.length ?? 0;
    final matched = _reportData?['total_matched'] as int? ?? loaded;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        children: [
          Text('Показано $loaded из $matched', style: const TextStyle(fontSize: 12)),
          if (loaded < matched)
            TextButton(
              onPressed: _loadingPage || _searching ? null
                  : () => _loadReport(_reportData!['type'] as String, append: true),
              child: Text(_loadingPage ? 'Загрузка…' : 'Загрузить ещё'),
            ),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════
  // РЕНДЕРИНГ ОТЧЁТОВ
  // ═══════════════════════════════════════════════════════════════════

  Widget _buildReportResult(ThemeData theme, bool isDark) {
    final type = _reportData?['type'] as String?;

    return switch (type) {
      'benefit_stats' => _buildBenefitStatsResult(theme, isDark),
      'monthly' => _buildMonthlyResult(theme, isDark),
      'debt_aging' => _buildDebtAgingResult(theme, isDark),
      'house_summary' => _buildHouseSummaryResult(theme, isDark),
      'turnover' => _buildTurnoverResult(theme, isDark),
      'debtors' => _buildDebtorsResult(theme, isDark),
      'receipts' => _buildReceiptsResult(theme, isDark),
      _ => const Center(child: Text('Неизвестный тип отчёта')),
    };
  }

  // В коротком окне параметры и итоговые строки прокручиваются вместе с отчётом.
  Widget _reportLayout({
    required Widget heading,
    required Widget body,
    List<Widget> controls = const [],
    List<Widget> summary = const [],
    bool paginated = false,
    String? filterNote,
  }) {
    if (!_compact) {
      return Column(
        children: [
          heading,
          const Divider(height: 1),
          ...controls,
          ...summary,
          Expanded(child: body),
          if (paginated) _pageFooter(),
        ],
      );
    }
    final theme = Theme.of(context);
    return NestedScrollView(
      headerSliverBuilder: (context, _) => [
        SliverToBoxAdapter(
          child: Column(
            children: [
              heading,
              ExpansionTile(
                key: const Key('report_filters'),
                initiallyExpanded: _filtersExpanded,
                onExpansionChanged: (expanded) => _filtersExpanded = expanded,
                leading: const Icon(Icons.tune_rounded),
                tilePadding: const EdgeInsets.symmetric(horizontal: 12),
                dense: true,
                title: Text(controls.isEmpty ? 'Параметры' : 'Параметры и поиск'),
                subtitle: Text(
                  [
                    _scope.label,
                    _scope.balanceDescription,
                    if (filterNote != null && filterNote.isNotEmpty) filterNote,
                  ].join(' · '),
                  style: const TextStyle(fontSize: 12.5),
                ),
                children: [
                  _buildFilters(theme, theme.brightness == Brightness.dark),
                  ...controls,
                ],
              ),
              ...summary,
            ],
          ),
        ),
      ],
      body: body,
    );
  }

  Widget _reportHeader(String title, {String? subtitle}) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 12, vertical: _compact ? 4 : 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                if (subtitle != null)
                  Text(subtitle, style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
              ],
            ),
          ),
          IconButton(
            icon: Icon(Icons.table_view_rounded, color: AppTheme.green(context)),
            tooltip: 'Экспорт в Excel (XLSX)',
            onPressed: _isExporting || _searching ? null : () => _exportXlsx(_reportData!['type'] as String),
          ),
          IconButton(
            icon: Icon(Icons.picture_as_pdf, color: AppTheme.red(context)),
            tooltip: 'Экспорт в PDF',
            onPressed: _isExporting || _searching ? null : () => _exportReportPdf(title),
          ),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════
  // 1. ОБОРОТНАЯ ВЕДОМОСТЬ (по услугам)
  // ═══════════════════════════════════════════════════════════════════

  Widget _buildTurnoverResult(ThemeData theme, bool isDark) {
    final docs = (_reportData?['docs'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final serverTurnover = _reportData?['turnover'] as Map<String, dynamic>?;
    final serverByService = (serverTurnover?['by_service'] as Map?)?.cast<String, dynamic>();
    final serverTotal = (serverTurnover?['total'] as Map?)?.cast<String, dynamic>();

    // Базовые услуги (для таблицы расшифровки по абонентам)
    const services = ['heating', 'hot_water', 'maintenance', 'waste', 'odn_electricity', 'odn_water', 'extra'];
    final serviceLabels = <String, String>{
      'heating': 'Отопление',
      'hot_water': 'ГВС',
      'maintenance': 'Содержание',
      'waste': 'ТБО',
      'odn_electricity': 'ОДН (эл)',
      'odn_water': 'ОДН (вода)',
      'extra': 'Доп. услуги',
    };

    // Итоги всех услуг и всех Л/С, независимо от загруженной страницы.
    final serviceTotals = <String, Map<String, double>>{};
    final displayServices = <String>[];
    if (serverByService != null && serverByService.isNotEmpty) {
      for (final entry in serverByService.entries) {
        final svc = entry.key;
        final m = (entry.value as Map?)?.cast<String, dynamic>() ?? {};
        if (m['label'] != null) {
          serviceLabels[svc] = m['label'].toString();
        }
        serviceTotals[svc] = {
          'charged': (m['charged'] as num?)?.toDouble() ?? 0,
          'paid': (m['paid'] as num?)?.toDouble() ?? 0,
          'debt': (m['debt_end'] as num?)?.toDouble() ?? 0,
        };
        displayServices.add(svc);
      }
    }

    final headerCount = serverTotal?['unique_accounts'] ?? _reportData?['total_matched'] ?? 0;
    final collCurrent = serverTotal?['collection_current'] ?? serverTotal?['collection_rate'];
    final subtitleText = '${_activePeriodLabel()} • $headerCount Л/С'
        '${collCurrent != null ? ' • Собираемость: $collCurrent%' : ''}';

    final tDebtStart = (serverTotal?['debt_start'] as num?)?.toDouble() ?? 0;
    final tCharged = (serverTotal?['charged'] as num?)?.toDouble() ?? 0;
    final tRecalc = (serverTotal?['recalc'] as num?)?.toDouble() ?? 0;
    final tBalAdj = (serverTotal?['balance_adjustment'] as num?)?.toDouble() ?? 0;
    final tAdjCnt = (serverTotal?['accounts_with_adjustment_count'] as num?)?.toInt() ?? 0;
    final adjAccounts = ((serverTurnover?['adjustment_accounts'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final tPaid = (serverTotal?['paid'] as num?)?.toDouble() ?? 0;
    final tDebtEnd = (serverTotal?['debt_end'] as num?)?.toDouble() ?? 0;
    final tGrossDebt = (serverTotal?['gross_debt'] as num?)?.toDouble() ?? (tDebtEnd > 0 ? tDebtEnd : 0);
    final tOverdue = (serverTotal?['overdue_debt'] as num?)?.toDouble() ?? 0;
    final tCurrDue = (serverTotal?['current_accrual_due'] as num?)?.toDouble() ?? 0;
    final tIsOpen = serverTotal?['is_open_period'] == true;
    final tOverpay = (serverTotal?['total_overpayment'] as num?)?.toDouble() ?? 0;
    final tDelta = (serverTotal?['debt_delta'] as num?)?.toDouble() ?? (tDebtEnd - tDebtStart);
    final tPaidAcc = (serverTotal?['paid_accounts'] as num?)?.toInt() ?? 0;
    final tUniqueAcc = (serverTotal?['unique_accounts'] as num?)?.toInt() ?? 0;
    final tPayersShare = (serverTotal?['payers_share'] as num?)?.toDouble() ?? 0;
    final tCashflow = (serverTotal?['cashflow_ratio'] as num?)?.toDouble() ??
        (serverTotal?['collection_rate'] as num?)?.toDouble() ?? 0;
    final tPaidCur = (serverTotal?['paid_current'] as num?)?.toDouble() ?? 0;
    final tPaidOld = (serverTotal?['paid_old_debt'] as num?)?.toDouble() ?? 0;
    final tPaidAdv = (serverTotal?['paid_advance'] as num?)?.toDouble() ?? 0;

    return _reportLayout(
      heading: _reportHeader('Оборотная ведомость', subtitle: subtitleText),
      paginated: true,
      body: CustomScrollView(
            slivers: [
              if (serverTotal != null || displayServices.isNotEmpty)
                SliverToBoxAdapter(child: _turnoverSummary([
                  // Балансовая шапка (только если пришли расширенные данные сервера)
                  if (serverTotal != null)
                    Column(
                        children: [
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                            color: theme.colorScheme.surfaceContainerHighest.withAlpha(isDark ? 45 : 70),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Wrap(
                                  spacing: 12,
                                  runSpacing: 4,
                                  children: [
                                    _miniBalance('Начало', fmtRub(tDebtStart), theme.colorScheme.onSurfaceVariant),
                                    _miniBalance('Начисл.', '+${fmtRub(tCharged)}', AppTheme.accent(context)),
                                    if (tRecalc.abs() > 0.005)
                                      _miniBalance('Перер.', '${tRecalc >= 0 ? "+" : "−"}${fmtRub(tRecalc.abs())}', AppTheme.orange(context)),
                                    if (tBalAdj.abs() > 0.005 || adjAccounts.isNotEmpty)
                                      _miniBalance('Корр. сальдо', '${tBalAdj >= 0 ? "+" : "−"}${fmtRub(tBalAdj.abs())}', Colors.deepPurple),
                                    _miniBalance('Оплач.', '−${fmtRub(tPaid)}', AppTheme.green(context)),
                                    _miniBalance('Конец', fmtRub(tDebtEnd), tDebtEnd > 0 ? AppTheme.red(context) : AppTheme.green(context)),
                                    _miniBalance(
                                      'Δ долга',
                                      '${tDelta >= 0 ? "+" : "−"}${fmtRub(tDelta.abs())}',
                                      tDelta <= 0.01 ? AppTheme.green(context) : AppTheme.red(context),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 4,
                                  children: [
                                    if (tIsOpen)
                                      _badge('Открыт: просрочка ${fmtRub(tOverdue)} · текущий ${fmtRub(tCurrDue)}', AppTheme.orange(context)),
                                    if (collCurrent != null)
                                      _badge('Тек. сбор: $collCurrent%', (collCurrent as num) >= 80 ? AppTheme.green(context) : (collCurrent >= 50 ? AppTheme.orange(context) : AppTheme.red(context))),
                                    if (tUniqueAcc > 0)
                                      _badge('Платили: $tPaidAcc/$tUniqueAcc (${tPayersShare.toStringAsFixed(0)}%)', tPayersShare >= 70 ? AppTheme.green(context) : AppTheme.orange(context)),
                                    if (tCashflow > 0)
                                      _badge('Поступ./Нач.: ${tCashflow.toStringAsFixed(0)}%', AppTheme.systemIndigo),
                                    if (tGrossDebt > 0 && tOverpay > 0.005)
                                      _badge('Долг: ${fmtRub(tGrossDebt)} · Аванс: ${fmtRub(tOverpay)}', Colors.blueGrey),
                                  ],
                                ),
                                if (tPaid > 0.005 && (tPaidCur > 0.005 || tPaidOld > 0.005 || tPaidAdv > 0.005)) ...[
                                  const SizedBox(height: 5),
                                  Text(
                                    'Деньги: текущие ${fmtRub(tPaidCur)}'
                                    '${tPaidOld > 0.005 ? ' · прошлые долги ${fmtRub(tPaidOld)}' : ''}'
                                    '${tPaidAdv > 0.005 ? ' · аванс ${fmtRub(tPaidAdv)}' : ''}',
                                    style: TextStyle(fontSize: 10.5, color: theme.colorScheme.onSurfaceVariant),
                                  ),
                                ],
                                if (adjAccounts.isNotEmpty) ...[
                                  const SizedBox(height: 6),
                                  ExpansionTile(
                                    tilePadding: EdgeInsets.zero,
                                    childrenPadding: const EdgeInsets.only(top: 4),
                                    dense: true,
                                    visualDensity: VisualDensity.compact,
                                    title: Text(
                                      'Показать ${tAdjCnt > 0 ? tAdjCnt : adjAccounts.length} Л/С с расхождением сальдо '
                                      '(${tBalAdj >= 0 ? "+" : "−"}${fmtRub(tBalAdj.abs())})',
                                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: _reportTextColor(Colors.deepPurple)),
                                    ),
                                    children: [
                                      ...(_showAllAdjAccounts ? adjAccounts : adjAccounts.take(15)).map((a) {
                                        final adj = (a['adjustment'] as num?)?.toDouble() ?? 0;
                                        final addr = a['address']?.toString() ?? '';
                                        final months = ((a['months'] as List?) ?? const [])
                                            .whereType<Map>()
                                            .map((m) => Map<String, dynamic>.from(m))
                                            .toList();
                                        final monthsText = months.map((m) {
                                          final lbl = m['period_label']?.toString() ??
                                              formatPeriod(m['period']?.toString());
                                          final d = (m['delta'] as num?)?.toDouble() ?? 0.0;
                                          final sign = d >= 0 ? '+' : '−';
                                          return '$lbl ($sign${fmtRub(d.abs())})';
                                        }).join(', ');
                                        return InkWell(
                                          onTap: () => _openAccountCard(a['doc_id']),
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(vertical: 4),
                                            child: Row(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Expanded(
                                                  child: Column(
                                                    crossAxisAlignment: CrossAxisAlignment.start,
                                                    children: [
                                                      Text(
                                                        '${a['fio'] ?? '—'} (ЛС ${a['account_number'] ?? ''})',
                                                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                                                        maxLines: 1,
                                                        overflow: TextOverflow.ellipsis,
                                                      ),
                                                      if (addr.isNotEmpty)
                                                        Text(
                                                          addr,
                                                          style: TextStyle(fontSize: 10, color: theme.colorScheme.onSurfaceVariant),
                                                          maxLines: 1,
                                                          overflow: TextOverflow.ellipsis,
                                                        ),
                                                      if (monthsText.isNotEmpty)
                                                        Text(
                                                          'Месяцы: $monthsText',
                                                          style: TextStyle(fontSize: 10, color: _reportTextColor(Colors.deepPurple)),
                                                          maxLines: 2,
                                                          overflow: TextOverflow.ellipsis,
                                                        ),
                                                    ],
                                                  ),
                                                ),
                                                const SizedBox(width: 8),
                                                Text(
                                                  '${adj >= 0 ? "+" : "−"}${fmtRub(adj.abs())}',
                                                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: _reportTextColor(Colors.deepPurple)),
                                                ),
                                                const SizedBox(width: 4),
                                                const Icon(Icons.open_in_new, size: 13, color: Colors.grey),
                                              ],
                                            ),
                                          ),
                                        );
                                      }),
                                      if (adjAccounts.length > 15)
                                        Align(
                                          alignment: Alignment.centerLeft,
                                          child: TextButton(
                                            style: TextButton.styleFrom(
                                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                              minimumSize: Size.zero,
                                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                            ),
                                            onPressed: () => setState(() => _showAllAdjAccounts = !_showAllAdjAccounts),
                                            child: Text(
                                              _showAllAdjAccounts
                                                  ? 'Свернуть список'
                                                  : 'Показать все ${adjAccounts.length} Л/С${tAdjCnt > adjAccounts.length ? ' (всего $tAdjCnt)' : ''}',
                                              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const Divider(height: 1),
                        ],
                    ),
                  // Сводка по услугам (горизонтально прокручиваемая)
                  if (displayServices.isNotEmpty)
                    Column(
                      children: [
                        SizedBox(
                          height: 136,
                          child: ListView(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                            children: displayServices.where((svc) {
                              final t = serviceTotals[svc]!;
                              return (t['charged']! > 0 || t['debt']! != 0 || t['paid']! != 0);
                            }).map((svc) {
                              final t = serviceTotals[svc]!;
                              final svcMap = serverByService?[svc] as Map?;
                              final svcColl = (svcMap?['collection_current'] as num?)?.toDouble();
                              return Container(
                                width: 176,
                                margin: const EdgeInsets.only(right: 8),
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: isDark ? theme.colorScheme.surfaceContainerHigh : Colors.grey.shade50,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(color: theme.dividerColor.withAlpha(50)),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            serviceLabels[svc] ?? svc,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
                                          ),
                                        ),
                                        if (svcColl != null)
                                          Text(
                                            '${svcColl.toStringAsFixed(0)}%',
                                            style: TextStyle(
                                              fontSize: 10,
                                              fontWeight: FontWeight.w700,
                                              color: svcColl >= 80 ? AppTheme.green(context) : svcColl >= 50 ? AppTheme.orange(context) : AppTheme.red(context),
                                            ),
                                          ),
                                      ],
                                    ),
                                    const Spacer(),
                                    Text(
                                      'Нач: ${fmtRub(t['charged']!)}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: 10.5, color: AppTheme.accent(context)),
                                    ),
                                    Text(
                                      'Опл: ${fmtRub(t['paid']!)}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: 10.5, color: AppTheme.green(context)),
                                    ),
                                    Text(
                                      'Долг: ${fmtRub(t['debt']!)}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700,
                                        color: t['debt']! > 0 ? AppTheme.red(context) : AppTheme.green(context)),
                                    ),
                                  ],
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                        const Divider(height: 1),
                      ],
                    ),
                ])),
              // Таблица абонентов с раскрытием по услугам и переходом в карточку ЛС
              if (docs.isEmpty)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(child: Text('Нет данных')),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.all(8),
                  sliver: SliverList.builder(
                    itemCount: docs.length,
                    itemBuilder: (_, i) {
                    final doc = docs[i];
                    final fio = doc['fio'] ?? '';
                    final accountNumber = doc['account_number'] ?? '';
                    final docStart = (doc['total_debt_start'] as num?)?.toDouble() ?? 0;
                    final docCharged = (doc['total_charged'] as num?)?.toDouble() ?? 0;
                    final docRecalc = (doc['total_recalc'] as num?)?.toDouble() ?? 0;
                    final docPaid = (doc['total_paid'] as num?)?.toDouble() ?? 0;
                    final docEnd = (doc['total_debt_end'] as num?)?.toDouble() ?? 0;
                    final docBalAdj = (doc['balance_adjustment'] as num?)?.toDouble() ??
                        (docEnd - (docStart + docCharged + docRecalc - docPaid));
                    final extraCharges = (doc['extra_charges'] as List?) ?? const [];
                    final balance = Text(
                      docEnd < -0.005 ? 'Аванс ${fmtRub(-docEnd)}' : fmtRub(docEnd),
                      style: TextStyle(
                        fontSize: 12.5, fontWeight: FontWeight.w700,
                        color: docEnd > 0.005 ? AppTheme.red(context) : AppTheme.green(context),
                      ),
                    );
                    return IosGlassCard(
                      margin: const EdgeInsets.only(bottom: 4),
                      padding: EdgeInsets.zero,
                      child: ExpansionTile(
                        tilePadding: const EdgeInsets.symmetric(horizontal: 12),
                        childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                        leading: SizedBox(
                          width: 28,
                          child: Text('${i + 1}', style: TextStyle(fontSize: 12, color: theme.colorScheme.onSurfaceVariant)),
                        ),
                        title: Text(
                          fio,
                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                          maxLines: _compact ? null : 1,
                          overflow: _compact ? null : TextOverflow.ellipsis,
                        ),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'ЛС: $accountNumber • Нач: ${fmtRub(docStart)} • +${fmtRub(docCharged)} / −${fmtRub(docPaid)}'
                              '${docRecalc.abs() > 0.005 ? ' • перер. ${docRecalc >= 0 ? "+" : "−"}${fmtRub(docRecalc.abs())}' : ''}'
                              '${docBalAdj.abs() > 0.005 ? ' • корр. ${docBalAdj >= 0 ? "+" : "−"}${fmtRub(docBalAdj.abs())}' : ''}',
                              style: TextStyle(fontSize: 11, color: theme.colorScheme.onSurfaceVariant),
                            ),
                            if (_compact) balance,
                          ],
                        ),
                        trailing: _compact ? null : balance,
                        children: [
                          Table(
                            columnWidths: const {
                              0: FlexColumnWidth(2.0),
                              1: FlexColumnWidth(1.3),
                              2: FlexColumnWidth(1.3),
                              3: FlexColumnWidth(1.3),
                              4: FlexColumnWidth(1.3),
                            },
                            children: [
                              TableRow(
                                decoration: BoxDecoration(color: theme.colorScheme.surfaceContainerHighest.withAlpha(80)),
                                children: const [
                                  Padding(padding: EdgeInsets.all(4), child: Text('Услуга', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700))),
                                  Padding(padding: EdgeInsets.all(4), child: Text('Начало', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700), textAlign: TextAlign.right)),
                                  Padding(padding: EdgeInsets.all(4), child: Text('Начисл.', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700), textAlign: TextAlign.right)),
                                  Padding(padding: EdgeInsets.all(4), child: Text('Оплач.', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700), textAlign: TextAlign.right)),
                                  Padding(padding: EdgeInsets.all(4), child: Text('Конец', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700), textAlign: TextAlign.right)),
                                ],
                              ),
                              ...services.where((svc) {
                                if (svc == 'extra' && extraCharges.isNotEmpty) return false;
                                final ds = (doc['debt_${svc}_start'] as num?)?.toDouble() ?? 0;
                                final ch = (doc['charged_$svc'] as num?)?.toDouble() ?? 0;
                                final rc = _n(doc['recalc_$svc']);
                                final pd = (doc['paid_$svc'] as num?)?.toDouble() ?? 0;
                                final de = (doc['debt_${svc}_end'] as num?)?.toDouble() ?? 0;
                                return ds != 0 || ch != 0 || rc != 0 || pd != 0 || de != 0;
                              }).map((svc) {
                                final ds = (doc['debt_${svc}_start'] as num?)?.toDouble() ?? 0;
                                final ch = (doc['charged_$svc'] as num?)?.toDouble() ?? 0;
                                final rc = _n(doc['recalc_$svc']);
                                final pd = (doc['paid_$svc'] as num?)?.toDouble() ?? 0;
                                final de = (doc['debt_${svc}_end'] as num?)?.toDouble() ?? 0;
                                return TableRow(children: [
                                  Padding(padding: const EdgeInsets.all(4), child: Text('${serviceLabels[svc] ?? svc}${rc == 0 ? '' : '\nПерер. ${fmtRub(rc)}'}', style: const TextStyle(fontSize: 10.5))),
                                  Padding(padding: const EdgeInsets.all(4), child: Text(fmtMoneyExact(ds), style: TextStyle(fontSize: 10, color: theme.colorScheme.onSurfaceVariant), textAlign: TextAlign.right)),
                                  Padding(padding: const EdgeInsets.all(4), child: Text(fmtMoneyExact(ch), style: const TextStyle(fontSize: 10), textAlign: TextAlign.right)),
                                  Padding(padding: const EdgeInsets.all(4), child: Text(fmtMoneyExact(pd), style: TextStyle(fontSize: 10, color: AppTheme.green(context)), textAlign: TextAlign.right)),
                                  Padding(padding: const EdgeInsets.all(4), child: Text(fmtMoneyExact(de),
                                    style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: de > 0.005 ? AppTheme.red(context) : AppTheme.green(context)), textAlign: TextAlign.right)),
                                ]);
                              }),
                              ...extraCharges.whereType<Map>().map((ec) {
                                final name = ec['name']?.toString() ?? ec['service_name']?.toString() ?? 'Доп. услуга';
                                final ds = (ec['debt_start'] as num?)?.toDouble() ?? 0;
                                final ch = (ec['charged'] as num?)?.toDouble() ?? 0;
                                final rc = _n(ec['recalc']);
                                final pd = (ec['paid'] as num?)?.toDouble() ?? 0;
                                final de = (ec['debt_end'] as num?)?.toDouble() ?? 0;
                                return TableRow(children: [
                                  Padding(padding: const EdgeInsets.all(4), child: Text('$name${rc == 0 ? '' : '\nПерер. ${fmtRub(rc)}'}', style: const TextStyle(fontSize: 10.5))),
                                  Padding(padding: const EdgeInsets.all(4), child: Text(fmtMoneyExact(ds), style: TextStyle(fontSize: 10, color: theme.colorScheme.onSurfaceVariant), textAlign: TextAlign.right)),
                                  Padding(padding: const EdgeInsets.all(4), child: Text(fmtMoneyExact(ch), style: const TextStyle(fontSize: 10), textAlign: TextAlign.right)),
                                  Padding(padding: const EdgeInsets.all(4), child: Text(fmtMoneyExact(pd), style: TextStyle(fontSize: 10, color: AppTheme.green(context)), textAlign: TextAlign.right)),
                                  Padding(padding: const EdgeInsets.all(4), child: Text(fmtMoneyExact(de),
                                    style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: de > 0.005 ? AppTheme.red(context) : AppTheme.green(context)), textAlign: TextAlign.right)),
                                ]);
                              }),
                              if (docRecalc.abs() > 0.005)
                                TableRow(
                                  decoration: BoxDecoration(color: AppTheme.orange(context).withAlpha(15)),
                                  children: [
                                    Padding(padding: const EdgeInsets.all(4), child: Text('Перерасчёт', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: AppTheme.orange(context)))),
                                    const SizedBox.shrink(),
                                    Padding(
                                      padding: const EdgeInsets.all(4),
                                      child: Text('${docRecalc >= 0 ? "+" : "−"}${fmtMoneyExact(docRecalc.abs())}',
                                          style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: AppTheme.orange(context)),
                                          textAlign: TextAlign.right),
                                    ),
                                    const SizedBox.shrink(),
                                    const SizedBox.shrink(),
                                  ],
                                ),
                              if (docBalAdj.abs() > 0.005)
                                TableRow(
                                  decoration: BoxDecoration(color: Colors.deepPurple.withAlpha(15)),
                                  children: [
                                    Padding(padding: const EdgeInsets.all(4), child: Text('Корр. сальдо', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: _reportTextColor(Colors.deepPurple)))),
                                    const SizedBox.shrink(),
                                    Padding(
                                      padding: const EdgeInsets.all(4),
                                      child: Text('${docBalAdj >= 0 ? "+" : "−"}${fmtMoneyExact(docBalAdj.abs())}',
                                          style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: _reportTextColor(Colors.deepPurple)),
                                          textAlign: TextAlign.right),
                                    ),
                                    const SizedBox.shrink(),
                                    const SizedBox.shrink(),
                                  ],
                                ),
                            ],
                          ),
                          if (doc['id'] != null) ...[
                            const SizedBox(height: 6),
                            Align(
                              alignment: Alignment.centerRight,
                              child: TextButton.icon(
                                style: TextButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                  minimumSize: Size.zero,
                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                ),
                                onPressed: () => _openAccountCard(doc['id']),
                                icon: const Icon(Icons.open_in_new, size: 14),
                                label: const Text('Открыть карточку ЛС', style: TextStyle(fontSize: 11.5)),
                              ),
                            ),
                          ],
                        ],
                      ),
                    );
                  },
                ),
              ),
              if (_compact) SliverToBoxAdapter(child: _pageFooter()),
            ],
          ),
    );
  }

  Widget _turnoverSummary(List<Widget> details) {
    if (!_compact) return Column(children: details);
    return ExpansionTile(
      title: const Text('Итоги по услугам', style: TextStyle(fontSize: 14)),
      children: details,
    );
  }

  Widget _miniBalance(String label, String value, Color color) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: TextStyle(fontSize: 9.5, color: color.withAlpha(185))),
        Text(value, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: color)),
      ],
    );
  }

  // ═══════════════════════════════════════════════════════════════════
  // 2. СПИСОК НЕПЛАТЕЛЬЩИКОВ (давность неоплаты, последняя оплата, Парето)
  // ═══════════════════════════════════════════════════════════════════

  Color _debtorAgingColor(String? bucket, bool neverPaid, int streak) {
    if (neverPaid || bucket == 'never_paid') return Theme.of(context).colorScheme.onSurfaceVariant;
    if (bucket == '12_plus' || streak >= 12) return _reportTextColor(Colors.deepPurple);
    if (bucket == '6_11' || streak >= 6) return AppTheme.red(context);
    if (bucket == '3_5' || streak >= 3) return AppTheme.orange(context);
    if (bucket == 'paying_partial') return AppTheme.accent(context);
    return AppTheme.orange(context);
  }

  Widget _buildCourtThresholdControls(ThemeData theme, {required VoidCallback onApply}) {
    final isDefault = (_courtMinDebt - 5000.0).abs() < 0.5 && _courtMinMonths == 3;
    return IosGlassCard(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.tune_rounded, size: 15, color: AppTheme.systemIndigo),
              const SizedBox(width: 6),
              const Expanded(
                child: Text(
                  'Пороги для судебного приказа',
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                ),
              ),
              if (!isDefault)
                TextButton(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () {
                    setState(() {
                      _courtMinDebt = 5000.0;
                      _courtMinMonths = 3;
                    });
                    onApply();
                  },
                  child: const Text('Сбросить', style: TextStyle(fontSize: 11)),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              SizedBox(
                width: 112,
                child: Text(
                  'Долг ≥ ${fmtRub(_courtMinDebt)}',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: theme.colorScheme.onSurface),
                ),
              ),
              Expanded(
                child: Slider(
                  value: _courtMinDebt.clamp(1000.0, 50000.0),
                  min: 1000.0,
                  max: 50000.0,
                  divisions: 49,
                  label: fmtRub(_courtMinDebt),
                  onChanged: (v) => setState(() => _courtMinDebt = v.roundToDouble()),
                  onChangeEnd: (_) => onApply(),
                ),
              ),
            ],
          ),
          Row(
            children: [
              SizedBox(
                width: 112,
                child: Text(
                  'Давность ≥ $_courtMinMonths мес.',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: theme.colorScheme.onSurface),
                ),
              ),
              Expanded(
                child: Slider(
                  value: _courtMinMonths.toDouble().clamp(1.0, 12.0),
                  min: 1.0,
                  max: 12.0,
                  divisions: 11,
                  label: '$_courtMinMonths мес.',
                  onChanged: (v) => setState(() => _courtMinMonths = v.round()),
                  onChangeEnd: (_) => onApply(),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _selectDebtorFilter(String filter) {
    setState(() => _debtorAgingFilter = filter);
    _reloadActive();
  }

  Widget _buildDebtorsResult(ThemeData theme, bool isDark) {
    final summary = (_reportData?['summary'] as Map?)?.cast<String, dynamic>() ?? {};
    final allDocs = (_reportData?['docs'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final isOpenPeriod = _reportData?['is_open_period'] == true;

    final overdueOnly = isOpenPeriod && _debtorsOnlyOverdue;
    final courtReadyChipCount = (summary['court_ready_count'] as num?)?.toInt() ?? 0;
    final sidRiskChipCount = (summary['sid_over_36m_count'] as num?)?.toInt() ?? 0;
    final tokenCount = (summary['token_payers_count'] as num?)?.toInt() ?? 0;
    final debtors = allDocs;
    final totals = (_reportData?['totals'] as Map?)?.cast<String, dynamic>() ?? {};
    final grossDebt = _n(totals['total_debt_end'] ?? summary['gross_debt']);
    final overdueTotal = _n(totals['overdue_debt'] ?? summary['overdue_debt_total'] ?? grossDebt);
    final totalDebtors = _reportData?['total_matched'] as int? ?? debtors.length;
    final allDebtors = summary['total_debtors'] ?? totalDebtors;
    final chronicCount = (summary['chronic_debtors_count'] as num?)?.toInt() ?? 0;
    final chronicSum = (summary['chronic_debt_sum'] as num?)?.toDouble() ?? 0;
    final chronicShare = (summary['chronic_debt_share'] as num?)?.toDouble() ?? 0;
    // Консистентные счётчики и суммы из summary (вся база без обрезки limit)
    final summaryCourtCount = (summary['court_ready_count'] as num?)?.toInt() ?? courtReadyChipCount;
    final courtSum = (summary['court_ready_sum'] as num?)?.toDouble() ?? 0;
    final summarySidCount = (summary['sid_over_36m_count'] as num?)?.toInt() ?? sidRiskChipCount;
    final sidSum = (summary['sid_over_36m_sum'] as num?)?.toDouble() ?? 0;
    final pareto = (summary['pareto'] as Map?)?.cast<String, dynamic>() ?? {};
    final top10Share = (pareto['top10_share_pct'] as num?)?.toDouble() ?? 0;

    final agingGroups = ((summary['aging_groups'] as List?) ?? const [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();

    final targetPeriod = _rangeMode ? (_selectedPeriodTo ?? _selectedPeriod ?? '') : (_selectedPeriod ?? '');

    return _reportLayout(
      heading: _reportHeader(
        'Список неплательщиков',
        subtitle: '${_formatPeriodString(targetPeriod)} • ${pluralRu(totalDebtors, 'должник', 'должника', 'должников')}'
            '${isOpenPeriod ? (_debtorsOnlyOverdue ? ' (только просрочка)' : ' (вкл. текущий)') : ''}',
      ),
      paginated: true,
      body: CustomScrollView(
            slivers: [
              // Сводка: просрочка/долг + судебный конвейер и риск СИД + пороги суда
              SliverToBoxAdapter(
                child: Column(
                  children: [
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      color: theme.colorScheme.surfaceContainerHighest.withAlpha(isDark ? 45 : 75),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            alignment: WrapAlignment.spaceAround,
                            spacing: 12,
                            runSpacing: 8,
                            children: [
                              _statChip(overdueOnly ? 'Просрочено' : 'Валовой долг', fmtRub(overdueOnly ? overdueTotal : grossDebt), AppTheme.red(context)),
                              _statChip('Должников', '$totalDebtors ЛС', theme.colorScheme.onSurface),
                              _statChip('С хроническим долгом', '$chronicCount ЛС', Colors.deepPurple),
                            ],
                          ),
                          const SizedBox(height: 8),
                          // Блок «Судебный конвейер и риск потери денег (СИД 3 года)»
                          IosGlassCard(
                            margin: EdgeInsets.zero,
                            padding: const EdgeInsets.all(10),
                            tintColor: AppTheme.red(context).withAlpha(14),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Row(
                                  children: [
                                    Icon(Icons.gavel_rounded, size: 15, color: AppTheme.systemIndigo),
                                    SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        'Судебный конвейер и риск потери денег (СИД 3 года)',
                                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  'СИД — срок исковой давности. Пороги долга и давности заданы ниже.',
                                  style: TextStyle(fontSize: 12, color: theme.colorScheme.onSurfaceVariant),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  'Можно подать на судебный приказ сегодня: $summaryCourtCount ЛС на ${fmtRub(courtSum)}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: _reportTextColor(AppTheme.systemIndigo),
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  'Внимание: долг старше 3 лет (риск списания по СИД): $summarySidCount ЛС на ${fmtRub(sidSum)}',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    color: summarySidCount > 0 ? _reportTextColor(AppTheme.red(context)) : theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          _buildCourtThresholdControls(theme, onApply: _reloadActive),
                          if (chronicCount > 0 || top10Share > 0) ...[
                            const SizedBox(height: 6),
                            Text(
                              'Хронический долг · $chronicCount ЛС · ${fmtRub(chronicSum)} (${chronicShare.toStringAsFixed(0)}% долга)'
                              '${top10Share > 0 ? ' • Топ-10% держат ${top10Share.toStringAsFixed(0)}% долга' : ''}',
                              style: TextStyle(fontSize: 11, color: theme.colorScheme.onSurfaceVariant),
                            ),
                          ],
                          if (isOpenPeriod) ...[
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    'Открытый месяц: показывать только просроченный долг',
                                    style: TextStyle(fontSize: 11, color: theme.colorScheme.onSurfaceVariant),
                                  ),
                                ),
                                Switch.adaptive(
                                  value: _debtorsOnlyOverdue,
                                  onChanged: (v) {
                                    setState(() => _debtorsOnlyOverdue = v);
                                    _reloadActive();
                                  },
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                    // Интерактивные фильтры: юридические + давность неоплаты
                    SizedBox(
                      height: 44,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: ChoiceChip(
                              label: Text('Все ($allDebtors)', style: const TextStyle(fontSize: 11)),
                              selected: _debtorAgingFilter == 'all',
                              onSelected: (_) => _selectDebtorFilter('all'),
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                          if (courtReadyChipCount > 0)
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: ChoiceChip(
                                label: Text('Под судебный приказ ($courtReadyChipCount)', style: const TextStyle(fontSize: 11)),
                                selected: _debtorAgingFilter == 'court_ready',
                                selectedColor: AppTheme.systemIndigo.withAlpha(55),
                                onSelected: (_) => _selectDebtorFilter('court_ready'),
                                visualDensity: VisualDensity.compact,
                              ),
                            ),
                          if (sidRiskChipCount > 0)
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: ChoiceChip(
                                label: Text('Риск СИД (> 36 мес.) ($sidRiskChipCount)', style: const TextStyle(fontSize: 11)),
                                selected: _debtorAgingFilter == 'sid_risk',
                                selectedColor: AppTheme.red(context).withAlpha(55),
                                onSelected: (_) => _selectDebtorFilter('sid_risk'),
                                visualDensity: VisualDensity.compact,
                              ),
                            ),
                          if (tokenCount > 0)
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: ChoiceChip(
                                label: Text('Долг растёт при част. оплате ($tokenCount)', style: const TextStyle(fontSize: 11)),
                                selected: _debtorAgingFilter == 'token_payment',
                                selectedColor: AppTheme.orange(context).withAlpha(55),
                                onSelected: (_) => _selectDebtorFilter('token_payment'),
                                visualDensity: VisualDensity.compact,
                              ),
                            ),
                          ...agingGroups.where((g) => ((g['count'] as num?)?.toInt() ?? 0) > 0).map((g) {
                            final key = g['key']?.toString() ?? '';
                            final cnt = (g['count'] as num?)?.toInt() ?? 0;
                            final lbl = g['label']?.toString() ?? key;
                            return Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: ChoiceChip(
                                label: Text('$lbl ($cnt)', style: const TextStyle(fontSize: 11)),
                                selected: _debtorAgingFilter == key,
                                onSelected: (_) => _selectDebtorFilter(key),
                                visualDensity: VisualDensity.compact,
                              ),
                            );
                          }),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                  ],
                ),
              ),
              // Список должников (клик → карточка ЛС)
              if (debtors.isEmpty)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(child: Text('Нет должников по выбранному фильтру 🎉')),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.all(8),
                  sliver: SliverList.builder(
                    itemCount: debtors.length,
                    itemBuilder: (_, i) {
                    final doc = debtors[i];
                    final debt = (doc['total_debt_end'] as num?)?.toDouble() ?? 0;
                    final overdue = (doc['overdue_debt'] as num?)?.toDouble() ?? debt;
                    final charged = (doc['total_charged'] as num?)?.toDouble() ?? 0;
                    final paid = (doc['total_paid'] as num?)?.toDouble() ?? 0;
                    final fio = doc['fio']?.toString() ?? '';
                    final address = doc['address']?.toString() ?? '';
                    final accountNumber = doc['account_number']?.toString() ?? '';
                    final streak = (doc['unpaid_streak'] as num?)?.toInt() ?? 0;
                    final neverPaid = doc['never_paid'] == true;
                    final bucket = doc['aging_bucket']?.toString();
                    final debtMonths = (doc['debt_in_months'] as num?)?.toDouble() ?? 0;
                    final lastPaid = doc['last_paid_label']?.toString() ?? '—';
                    final oldestLabel = doc['oldest_unpaid_label']?.toString();
                    final oldestAge = (doc['oldest_debt_age_months'] as num?)?.toInt() ?? 0;
                    final sidDebt = (doc['sid_over_36m_debt'] as num?)?.toDouble() ?? 0;
                    final courtReady = doc['court_order_ready'] == true;

                    final severityColor = _debtorAgingColor(bucket, neverPaid, streak);
                    final ageBadge = debtorPaymentLabel(doc);

                    return IosGlassCard(
                      margin: const EdgeInsets.only(bottom: 5),
                      padding: EdgeInsets.zero,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () => _openAccountCard(doc['id']),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                width: 26,
                                child: Text(
                                  '${i + 1}',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      fio,
                                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    Text(
                                      '$address • ЛС: $accountNumber',
                                      style: TextStyle(fontSize: 10.5, color: theme.colorScheme.onSurfaceVariant),
                                    ),
                                    const SizedBox(height: 5),
                                    Wrap(
                                      spacing: 5,
                                      runSpacing: 4,
                                      children: [
                                        _badge(ageBadge, severityColor),
                                        if (oldestLabel != null && oldestLabel != '—' && oldestAge > 0)
                                          _badge('Долг с $oldestLabel ($oldestAge м.)', Colors.blueGrey),
                                        if (courtReady)
                                          _badge('Суд. приказ', AppTheme.systemIndigo),
                                        if (sidDebt > 0.005)
                                          _badge('СИД >36м: ${fmtRub(sidDebt)}', AppTheme.red(context)),
                                        if (debtMonths > 0.1 && oldestAge == 0)
                                          _badge('≈ ${debtMonths.toStringAsFixed(1)} мес. начисл.', Colors.blueGrey),
                                      ],
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      'Посл. оплата: $lastPaid',
                                      style: TextStyle(fontSize: 10.5, color: theme.colorScheme.onSurfaceVariant),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Text(
                                    fmtRub(overdueOnly ? overdue : debt),
                                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: _reportTextColor(severityColor)),
                                  ),
                                  if (isOpenPeriod && (debt - overdue).abs() > 0.005)
                                    Text(
                                      overdueOnly ? 'всего ${fmtRub(debt)}' : 'просрочено ${fmtRub(overdue)}',
                                      style: TextStyle(fontSize: 9.5, color: theme.colorScheme.onSurfaceVariant),
                                    ),
                                  Text(
                                    'нач. ${fmtRub(charged)}',
                                    style: TextStyle(fontSize: 10, color: theme.colorScheme.onSurfaceVariant),
                                  ),
                                  if (paid > 0.005)
                                    Text(
                                      'опл. +${fmtRub(paid)}',
                                      style: TextStyle(fontSize: 10, color: _reportTextColor(AppTheme.green(context)), fontWeight: FontWeight.w600),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              if (_compact) SliverToBoxAdapter(child: _pageFooter()),
            ],
          ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════
  // 3. СВОДКА ПО ДОМАМ (с аналитикой собираемости)
  // ═══════════════════════════════════════════════════════════════════

  Widget _buildHouseSummaryResult(ThemeData theme, bool isDark) {
    final allHouses = (_reportData?['houses'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final totals = _reportData?['totals'] as Map<String, dynamic>? ?? {};

    final houses = allHouses;
    final totalAccounts = totals['total_accounts'] as int? ?? 0;
    final totalPaidAccounts = totals['paid_accounts'] as int? ?? 0;
    final totalUnpaid = totals['unpaid_accounts'] as int? ?? 0;
    final payersShare = (totals['payers_share'] as num?)?.toDouble() ??
        (totalAccounts > 0 ? totalPaidAccounts / totalAccounts * 100 : 0.0);
    final collPct = (totals['collection_current'] as num?)?.toDouble() ??
        (totals['collection_percent'] as num?)?.toDouble() ?? 0.0;
    final cashflowPct = (totals['cashflow_ratio'] as num?)?.toDouble() ?? collPct;
    final totalCharged = (totals['total_charged'] as num?)?.toDouble() ?? 0.0;
    final totalPaidSum = (totals['total_paid'] as num?)?.toDouble() ?? 0.0;
    final totalDebt = (totals['gross_debt'] as num?)?.toDouble() ??
        (totals['total_debt'] as num?)?.toDouble() ?? 0.0;
    final chronicCount = (totals['chronic_debtors_count'] as num?)?.toInt() ?? 0;
    final chronicSum = (totals['chronic_debt_sum'] as num?)?.toDouble() ?? 0.0;
    final chronicShare = (totals['chronic_debt_share'] as num?)?.toDouble() ?? 0.0;

    return _reportLayout(
      heading: _reportHeader('Сводка по домам',
          subtitle: '${_activePeriodLabel()} • ${pluralRu(allHouses.length, 'группа', 'группы', 'групп')}, $totalAccounts Л/С'),
      summary: [
        // Итоги
        Container(
          padding: const EdgeInsets.all(12),
          color: theme.colorScheme.surfaceContainerHighest.withAlpha(80),
          child: Column(
            children: [
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 12,
                runSpacing: 6,
                children: [
                  _statChip('Охват ЛС', '$totalPaidAccounts/$totalAccounts (${payersShare.toStringAsFixed(0)}%)',
                      payersShare >= 70 ? AppTheme.green(context) : AppTheme.orange(context)),
                  _statChip('Тек. сбор', '${collPct.toStringAsFixed(1)}%',
                      collPct >= 80 ? AppTheme.green(context) : collPct >= 50 ? AppTheme.orange(context) : AppTheme.red(context)),
                  _statChip('Поступ./Нач.', '${cashflowPct.toStringAsFixed(0)}%', AppTheme.systemIndigo),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 12,
                runSpacing: 4,
                children: [
                  _statChip('Начислено', fmtRub(totalCharged), AppTheme.accent(context)),
                  if (_n(totals['total_recalc']) != 0)
                    _statChip('Перерасчёт', fmtRub(_n(totals['total_recalc'])), AppTheme.orange(context)),
                  _statChip('Поступило', fmtRub(totalPaidSum), AppTheme.green(context)),
                  _statChip('Валовой долг', fmtRub(totalDebt), totalDebt > 0 ? AppTheme.red(context) : AppTheme.green(context)),
                  _statChip('Сальдо на конец', fmtRub(_n(totals['total_debt'])), AppTheme.systemIndigo),
                ],
              ),
              if (chronicCount > 0 || totalUnpaid > 0) ...[
                const SizedBox(height: 6),
                Text(
                  'Не платили: $totalUnpaid ЛС'
                  '${chronicCount > 0 ? ' • Хронический долг · $chronicCount ЛС · ${fmtRub(chronicSum)} (${chronicShare.toStringAsFixed(0)}% долга)' : ''}',
                  style: TextStyle(fontSize: 10.5, color: theme.colorScheme.onSurfaceVariant),
                  textAlign: TextAlign.center,
                ),
              ],
            ],
          ),
        ),
        const Divider(height: 1),
        // Поиск
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: IosSearchBar(
            controller: _houseSummarySearchController,
            hintText: 'Поиск по дому',
            hintColor: theme.colorScheme.onSurfaceVariant,
            onChanged: (_) => _scheduleSearch('house_summary'),
          ),
        ),
        // Дома
      ],
      body: houses.isEmpty
              ? Center(child: Text(_houseSummarySearchController.text.trim().isNotEmpty ? 'Ничего не найдено' : 'Нет данных'))
              : ListView.builder(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  itemCount: houses.length,
                  itemBuilder: (_, i) {
                    final h = houses[i];
                    final name = h['name'] as String? ?? '';
                    final totalAcc = h['total_accounts'] as int? ?? 0;
                    final paidAcc = h['paid_accounts'] as int? ?? 0;
                    final unpaidAcc = h['unpaid_accounts'] as int? ?? 0;
                    final charged = (h['total_charged'] as num?)?.toDouble() ?? 0;
                    final paid = (h['total_paid'] as num?)?.toDouble() ?? 0;
                    final debt = (h['gross_debt'] as num?)?.toDouble() ??
                        (h['total_debt'] as num?)?.toDouble() ?? 0;
                    final collection = (h['collection_current'] as num?)?.toDouble() ??
                        (h['collection_percent'] as num?)?.toDouble() ?? 0;
                    final cashflow = (h['cashflow_ratio'] as num?)?.toDouble() ?? collection;
                    final hChronic = (h['chronic_debtors_count'] as num?)?.toInt() ?? 0;
                    final hChronicShare = (h['chronic_debt_share'] as num?)?.toDouble() ?? 0;
                    final hCourtCnt = (h['court_ready_count'] as num?)?.toInt() ?? 0;
                    final hSidSum = (h['sid_over_36m_sum'] as num?)?.toDouble() ?? 0;
                    final locationId = h['location_id'] as int?;

                    final Color collectionColor;
                    if (collection >= 80) {
                      collectionColor = AppTheme.green(context);
                    } else if (collection >= 50) {
                      collectionColor = AppTheme.orange(context);
                    } else {
                      collectionColor = AppTheme.red(context);
                    }

                    return IosGlassCard(
                      margin: const EdgeInsets.only(bottom: 6),
                      padding: EdgeInsets.zero,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: locationId != null ? () {
                          Navigator.push(context, MaterialPageRoute(
                            builder: (_) => _HouseDetailView(
                              locationId: locationId,
                              locationName: name,
                              scope: _scope,
                              courtMinDebt: _courtMinDebt,
                              courtMinMonths: _courtMinMonths,
                              onlyOverdue: _debtorsOnlyOverdue,
                              periodDate: _rangeMode ? null : _selectedPeriod,
                              periodFrom: _rangeMode ? _selectedPeriodFrom : null,
                              periodTo: _rangeMode ? _selectedPeriodTo : null,
                            ),
                          ));
                        } : null,
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const Icon(Icons.home, size: 18, color: AppTheme.systemIndigo),
                                  const SizedBox(width: 8),
                                  Expanded(child: Text(name, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                                      maxLines: 2, overflow: TextOverflow.ellipsis)),
                                  const Icon(Icons.chevron_right, size: 18, color: Colors.grey),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                children: [
                                  _badge('Сальдо ${fmtRub(_n(h['total_debt']))}', AppTheme.systemIndigo),
                                  _badge('Платили: $paidAcc/$totalAcc', AppTheme.green(context)),
                                  if (unpaidAcc > 0) _badge('Без оплаты: $unpaidAcc', AppTheme.red(context)),
                                  if (hChronic > 0)
                                    Text(
                                      'Хронический долг · $hChronic ЛС · ${hChronicShare.toStringAsFixed(0)}% долга',
                                      style: TextStyle(fontSize: 12, color: _reportTextColor(Colors.deepPurple)),
                                    ),
                                  if (hCourtCnt > 0)
                                    _badge('Под суд: $hCourtCnt ЛС', AppTheme.systemIndigo),
                                  if (hSidSum > 0.005)
                                    _badge('Риск СИД: ${fmtRub(hSidSum)}', AppTheme.red(context)),
                                  if (cashflow > 100.5)
                                    _badge('Приток: ${cashflow.toStringAsFixed(0)}%', AppTheme.systemIndigo),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Row(
                                children: [
                                  Expanded(child: Column(children: [
                                    Text(fmtRub(charged), style: TextStyle(color: _reportTextColor(AppTheme.accent(context)), fontWeight: FontWeight.bold, fontSize: 12.5)),
                                    Text('Начислено', style: TextStyle(fontSize: 10, color: theme.colorScheme.onSurfaceVariant)),
                                  ])),
                                  Expanded(child: Column(children: [
                                    Text(fmtRub(paid), style: TextStyle(color: _reportTextColor(AppTheme.green(context)), fontWeight: FontWeight.bold, fontSize: 12.5)),
                                    Text('Поступило', style: TextStyle(fontSize: 10, color: theme.colorScheme.onSurfaceVariant)),
                                  ])),
                                  Expanded(child: Column(children: [
                                    Text(fmtRub(debt), style: TextStyle(color: _reportTextColor(debt > 0 ? AppTheme.red(context) : AppTheme.green(context)), fontWeight: FontWeight.bold, fontSize: 12.5)),
                                    Text('Валовой долг', style: TextStyle(fontSize: 10, color: theme.colorScheme.onSurfaceVariant)),
                                  ])),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Row(
                                children: [
                                  Text('Тек. собираемость:', style: TextStyle(fontSize: 11, color: theme.colorScheme.onSurfaceVariant)),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(4),
                                      child: LinearProgressIndicator(
                                        value: (collection / 100).clamp(0.0, 1.0),
                                        backgroundColor: theme.colorScheme.onSurface.withAlpha(18),
                                        color: collectionColor,
                                        minHeight: 8,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text('${collection.toStringAsFixed(1)}%',
                                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: _reportTextColor(collectionColor))),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
    );
  }

  // Акцентные цвета темы рассчитаны на значки и диаграммы. Для мелкого
  // текста усиливаем контраст с фоном сводки и тонированных карточек.
  Color _reportTextColor(Color color) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    return Color.lerp(color, theme.colorScheme.onSurface, dark ? .40 : .48)!;
  }

  Widget _badge(String text, Color color) {
    return IosStatusPill(label: text, color: _reportTextColor(color));
  }

  // ═══════════════════════════════════════════════════════════════════
  // 4. ПОМЕСЯЧНАЯ ДИНАМИКА (честная собираемость, охват, структура оплат, хроники)
  // ═══════════════════════════════════════════════════════════════════

  ({double collection, double payers, double cashflow}) _monthlyRates(List<ReportRow> periods) {
    double current = 0, paid = 0, denominator = 0, payers = 0, accounts = 0;
    for (final p in periods) {
      final paidCurrent = _n(p['paid_current']);
      final rate = _n(p['collection_current']);
      final net = _n(p['total_charged']) + _n(p['total_recalc']);
      // Чистые обязательства ограничиваются нулём для каждого Л/С отдельно.
      // На старом сервере, где веса нет, восстанавливаем его из месячного процента.
      denominator += (p['collection_denominator'] as num?)?.toDouble() ??
          (rate > 0 && paidCurrent > 0 ? paidCurrent * 100 / rate : (net > paidCurrent ? net : paidCurrent));
      current += paidCurrent;
      paid += _n(p['total_paid']);
      payers += _n(p['paid_accounts']);
      accounts += _n(p['count']);
    }
    return (
      collection: denominator > 0.005 ? current / denominator * 100 : 0.0,
      payers: accounts > 0 ? payers / accounts * 100 : 0.0,
      cashflow: denominator > 0.005 ? paid / denominator * 100 : 0.0,
    );
  }

  ({double charged, double paid, double adjustment, double delta}) _monthlyInterval(List<ReportRow> periods) {
    final totals = periods.firstOrNull?['interval_totals'] as Map?;
    if (totals != null) {
      return (
        charged: _n(totals['total_charged']),
        paid: _n(totals['total_paid']),
        adjustment: _n(totals['balance_adjustment']),
        delta: _n(totals['total_debt_end']) - _n(totals['total_debt_start']),
      );
    }
    // Старый API отдаёт месяцы от новых к старым. Стык до начала выборки исключаем.
    double charged = 0, paid = 0, recalc = 0, adjustment = 0;
    for (var i = 0; i < periods.length; i++) {
      final p = periods[i];
      charged += _n(p['total_charged']);
      paid += _n(p['total_paid']);
      recalc += _n(p['total_recalc']);
      adjustment += _n(p['balance_adjustment']);
      if (i + 1 < periods.length) adjustment += _n(p['opening_gap']);
    }
    return (charged: charged, paid: paid, adjustment: adjustment, delta: charged + recalc - paid + adjustment);
  }

  Widget _buildMonthlyResult(ThemeData theme, bool isDark) {
    final periods = (_reportData?['periods'] as List?)?.cast<Map<String, dynamic>>() ?? [];

    // Масштабируем полосы от max(charged, paid), чтобы полосы не выходили за край.
    double maxVal = 1;
    for (final p in periods) {
      final ch = (p['total_charged'] as num?)?.toDouble() ?? 0;
      final pd = (p['total_paid'] as num?)?.toDouble() ?? 0;
      if (ch > maxVal) maxVal = ch;
      if (pd > maxVal) maxVal = pd;
    }

    // Сводка по закрытым периодам (взвешенное среднее, открытый месяц не искажает средние!).
    final closedPeriods = periods.where((p) => p['is_open_period'] != true).toList();
    final avgSource = closedPeriods.isNotEmpty ? closedPeriods : periods;
    final avg = _monthlyRates(avgSource);
    final avgColl = avg.collection;
    final avgPayers = avg.payers;
    final latestChronicShare = _n(avgSource.firstOrNull?['chronic_debt_share']);
    final totalDebtChange = _monthlyInterval(periods).delta;

    return _reportLayout(
      heading: _reportHeader(
        'Помесячная динамика',
        subtitle: '${_activePeriodLabel()} • '
            '${pluralRu(periods.length, 'период', 'периода', 'периодов')}'
            '${closedPeriods.length < periods.length ? ' · закрыто ${closedPeriods.length}' : ''}'
            ' · взвешенная собираемость',
      ),
      summary: [
        if (periods.isNotEmpty) ...[
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            color: theme.colorScheme.surfaceContainerHighest.withAlpha(isDark ? 45 : 75),
            child: Wrap(
              alignment: WrapAlignment.spaceAround,
              spacing: 12,
              runSpacing: 8,
              children: [
                _statChip('Ср. тек. сбор', '${avgColl.toStringAsFixed(1)}%',
                    avgColl >= 80 ? AppTheme.green(context) : avgColl >= 50 ? AppTheme.orange(context) : AppTheme.red(context)),
                _statChip('Ср. охват ЛС', '${avgPayers.toStringAsFixed(0)}%',
                    avgPayers >= 70 ? AppTheme.green(context) : AppTheme.orange(context)),
                _statChip(
                  'Δ долга за период',
                  '${totalDebtChange >= 0 ? "+" : "−"}${fmtRub(totalDebtChange.abs())}',
                  totalDebtChange <= 0 ? AppTheme.green(context) : AppTheme.red(context),
                ),
                _statChip('Доля хронического долга', '${latestChronicShare.toStringAsFixed(0)}%', Colors.deepPurple),
              ],
            ),
          ),
          const Divider(height: 1),
        ],
      ],
      body: periods.isEmpty
              ? const Center(child: Text('Нет данных'))
              : ListView.builder(
                  padding: const EdgeInsets.all(12),
                  itemCount: periods.length,
                  itemBuilder: (_, i) {
                    final p = periods[i];
                    final charged = (p['total_charged'] as num?)?.toDouble() ?? 0;
                    final paid = (p['total_paid'] as num?)?.toDouble() ?? 0;
                    final recalc = (p['total_recalc'] as num?)?.toDouble() ?? 0;
                    final grossDebt = (p['gross_debt'] as num?)?.toDouble() ??
                        ((p['total_debt'] as num?)?.toDouble() ?? 0);
                    final debtDelta = (p['debt_delta'] as num?)?.toDouble() ?? 0;
                    final count = (p['count'] as num?)?.toInt() ?? 0;
                    final paidAcc = (p['paid_accounts'] as num?)?.toInt() ?? 0;
                    final unpaidAcc = (p['unpaid_accounts'] as num?)?.toInt() ?? 0;
                    final payersShare = (p['payers_share'] as num?)?.toDouble() ??
                        (count > 0 ? paidAcc / count * 100 : 0.0);
                    final collCurrent = (p['collection_current'] as num?)?.toDouble() ??
                        (charged > 0 ? (paid / charged * 100).clamp(0.0, 100.0) : 0.0);
                    final cashflow = (p['cashflow_ratio'] as num?)?.toDouble() ??
                        (charged > 0 ? paid / charged * 100 : 0.0);
                    final paidCur = (p['paid_current'] as num?)?.toDouble() ?? 0;
                    final paidOld = (p['paid_old_debt'] as num?)?.toDouble() ?? 0;
                    final paidAdv = (p['paid_advance'] as num?)?.toDouble() ?? 0;
                    final repeatPayers = (p['repeat_payers'] as num?)?.toInt() ?? 0;
                    final returnedPayers = (p['returned_payers'] as num?)?.toInt() ?? 0;
                    final chronicCount = (p['chronic_debtors_count'] as num?)?.toInt() ?? 0;
                    final chronicSum = (p['chronic_debt_sum'] as num?)?.toDouble() ?? 0;
                    final chronicShare = (p['chronic_debt_share'] as num?)?.toDouble() ?? 0;
                    final isOpenMonth = p['is_open_period'] == true;
                    final balAdj = (p['balance_adjustment'] as num?)?.toDouble() ?? 0;

                    final collColor = collCurrent >= 80
                        ? AppTheme.green(context)
                        : collCurrent >= 50
                            ? AppTheme.orange(context)
                            : AppTheme.red(context);
                    final deltaGood = debtDelta <= 0.01;
                    final chargedWidth = (charged / maxVal).clamp(0.0, 1.0);
                    final paidWidth = (paid / maxVal).clamp(0.0, 1.0);
                    final paidSum = paidCur + paidOld + paidAdv;

                    return IosGlassCard(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(14),
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Заголовок: период + статус + ЛС + дельта долга
                            Wrap(
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 6,
                              runSpacing: 4,
                              children: [
                                Icon(
                                  isOpenMonth ? Icons.lock_open_rounded : Icons.calendar_month,
                                  size: 16,
                                  color: isOpenMonth ? AppTheme.orange(context) : Colors.cyan,
                                ),
                                Text(
                                  p['period_label'] ?? _formatPeriodString(p['period']?.toString() ?? ''),
                                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                                ),
                                if (isOpenMonth) ...[
                                  _badge('Открыт', AppTheme.orange(context)),
                                ],
                                Text('$count Л/С', style: TextStyle(fontSize: 11, color: theme.colorScheme.onSurfaceVariant)),
                                _badge(
                                  'Долг ${debtDelta >= 0 ? "+" : "−"}${fmtRub(debtDelta.abs())}',
                                  deltaGood ? AppTheme.green(context) : AppTheme.red(context),
                                ),
                              ],
                            ),
                            if (balAdj.abs() > 0.005) ...[
                              const SizedBox(height: 3),
                              Text(
                                'Корр. сальдо: ${balAdj >= 0 ? "+" : "−"}${fmtRub(balAdj.abs())}',
                                style: TextStyle(fontSize: 10, color: _reportTextColor(Colors.deepPurple)),
                              ),
                            ],
                            const SizedBox(height: 10),
                            // Полосы Начислено / Оплачено
                            Row(
                              children: [
                                SizedBox(width: 58, child: Text('Начисл.', style: TextStyle(fontSize: 10.5, color: theme.colorScheme.onSurfaceVariant))),
                                Expanded(
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(3),
                                    child: LinearProgressIndicator(
                                      value: chargedWidth,
                                      backgroundColor: Colors.grey.withAlpha(35),
                                      color: AppTheme.accent(context),
                                      minHeight: 8,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                SizedBox(width: 106, child: Text(fmtRub(charged), textAlign: TextAlign.right,
                                    style: TextStyle(fontSize: 10.5, color: _reportTextColor(AppTheme.accent(context)), fontWeight: FontWeight.w600))),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Row(
                              children: [
                                SizedBox(width: 58, child: Text('Оплач.', style: TextStyle(fontSize: 10.5, color: theme.colorScheme.onSurfaceVariant))),
                                Expanded(
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(3),
                                    child: LinearProgressIndicator(
                                      value: paidWidth,
                                      backgroundColor: Colors.grey.withAlpha(35),
                                      color: AppTheme.green(context),
                                      minHeight: 8,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                SizedBox(width: 106, child: Text(fmtRub(paid), textAlign: TextAlign.right,
                                    style: TextStyle(fontSize: 10.5, color: _reportTextColor(AppTheme.green(context)), fontWeight: FontWeight.w600))),
                              ],
                            ),
                            if (recalc.abs() > 0.005) ...[
                              const SizedBox(height: 3),
                              Text(
                                'Перерасчёт: ${recalc >= 0 ? "+" : "−"}${fmtRub(recalc.abs())}',
                                style: TextStyle(fontSize: 10.5, color: _reportTextColor(AppTheme.orange(context))),
                              ),
                            ],
                            const SizedBox(height: 10),
                            // 3 честных показателя вместо «Собираемость 238%»
                            Wrap(
                              spacing: 6,
                              runSpacing: 5,
                              children: [
                                _badge('Тек. сбор: ${collCurrent.toStringAsFixed(1)}%', collColor),
                                _badge(
                                  'Платили: $paidAcc/$count (${payersShare.toStringAsFixed(0)}%)',
                                  payersShare >= 70 ? AppTheme.green(context) : payersShare >= 40 ? AppTheme.orange(context) : AppTheme.red(context),
                                ),
                                _badge(
                                  'Поступ./Нач.: ${cashflow.toStringAsFixed(0)}%',
                                  cashflow > 100 ? AppTheme.systemIndigo : Colors.blueGrey,
                                ),
                              ],
                            ),
                            // Куда пошли деньги (разложение на текущие / старые долги / аванс)
                            if (paidSum > 0.005) ...[
                              const SizedBox(height: 8),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: Row(
                                  children: [
                                    if (paidCur > 0.005)
                                      Expanded(
                                        flex: (paidCur / paidSum * 1000).round().clamp(1, 1000),
                                        child: Container(height: 6, color: AppTheme.green(context)),
                                      ),
                                    if (paidOld > 0.005)
                                      Expanded(
                                        flex: (paidOld / paidSum * 1000).round().clamp(1, 1000),
                                        child: Container(height: 6, color: AppTheme.accent(context)),
                                      ),
                                    if (paidAdv > 0.005)
                                      Expanded(
                                        flex: (paidAdv / paidSum * 1000).round().clamp(1, 1000),
                                        child: Container(height: 6, color: Colors.teal),
                                      ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Деньги: текущие ${fmtRub(paidCur)}'
                                '${paidOld > 0.005 ? ' • старые долги ${fmtRub(paidOld)}' : ''}'
                                '${paidAdv > 0.005 ? ' • аванс ${fmtRub(paidAdv)}' : ''}',
                                style: TextStyle(fontSize: 10.5, color: theme.colorScheme.onSurfaceVariant),
                              ),
                            ],
                            const SizedBox(height: 6),
                            // Кто именно платил + хроники
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    'Валовой долг: ${fmtRub(grossDebt)}'
                                    '${unpaidAcc > 0 ? ' • $unpaidAcc без оплаты' : ''}',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: _reportTextColor(grossDebt > 0 ? AppTheme.red(context) : AppTheme.green(context)),
                                    ),
                                  ),
                                ),
                                if (repeatPayers > 0 || returnedPayers > 0)
                                  Text(
                                    'пост. $repeatPayers • верн. $returnedPayers',
                                    style: TextStyle(fontSize: 10.5, color: theme.colorScheme.onSurfaceVariant),
                                  ),
                              ],
                            ),
                            if (chronicCount > 0) ...[
                              const SizedBox(height: 4),
                              Text(
                                'Хронический долг · $chronicCount ЛС · ${fmtRub(chronicSum)} (${chronicShare.toStringAsFixed(0)}% долга)',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                  color: _reportTextColor(AppTheme.red(context)),
                                ),
                              ),
                            ],
                          ],
                        ),
                    );
                  },
                ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════
  // 4b. СТАРЕНИЕ ДОЛГОВ И ДИСЦИПЛИНА ОПЛАТЫ
  // ═══════════════════════════════════════════════════════════════════

  Widget _buildDebtAgingResult(ThemeData theme, bool isDark) {
    final aging = (_reportData?['aging'] as Map?)?.cast<String, dynamic>() ?? {};
    final targetPeriod = _rangeMode ? (_selectedPeriodTo ?? _selectedPeriod ?? '') : (_selectedPeriod ?? '');
    final periodLabel = aging['period'] != null
        ? _formatPeriodString(aging['period'].toString())
        : _formatPeriodString(targetPeriod);
    final isOpenPeriod = aging['is_open_period'] == true;

    return _reportLayout(
      heading: _reportHeader(
        'Старение долгов и дисциплина',
        subtitle: '$periodLabel • $_selectedLocationName',
      ),
      body: ListView(
            padding: const EdgeInsets.all(12),
            children: [
              _buildCourtThresholdControls(theme, onApply: _reloadActive),
              if (isOpenPeriod) ...[
                const SizedBox(height: 6),
                IosGlassCard(
                  margin: EdgeInsets.zero,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Открытый месяц: учитывать только просроченный долг',
                          style: TextStyle(fontSize: 11.5, color: theme.colorScheme.onSurfaceVariant),
                        ),
                      ),
                      Switch.adaptive(
                        value: _debtorsOnlyOverdue,
                        onChanged: (v) {
                          setState(() => _debtorsOnlyOverdue = v);
                          _reloadActive();
                        },
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 10),
              DebtAgingSection(
                data: aging,
                onBucketTap: (key, label) => _openAgingAccountsSheet(
                  title: label,
                  agingBucket: key,
                ),
                onSegmentTap: (key, label) => _openAgingAccountsSheet(
                  title: label,
                  disciplineSegment: key,
                ),
              ),
            ],
          ),
    );
  }

  Future<void> _openAgingAccountsSheet({
    required String title,
    String? agingBucket,
    String? disciplineSegment,
  }) async {
    final targetPeriod = _rangeMode ? (_selectedPeriodTo ?? _selectedPeriod) : _selectedPeriod;
    final dio = ref.read(dioProvider);

    await showAgingBucketPaymentsSheet(
      context: context,
      dio: dio,
      title: title,
      agingBucket: agingBucket,
      disciplineSegment: disciplineSegment,
      periodDate: targetPeriod,
      periodFrom: targetPeriod,
      periodTo: targetPeriod,
      locationId: _scope.locationId,
      boilerHouseId: _scope.boilerHouseId,
      offBalance: _scope.offBalance,
      courtMinDebt: _courtMinDebt,
      courtMinMonths: _courtMinMonths,
      onlyOverdue: _debtorsOnlyOverdue,
      onOpenAccountDoc: _openAccountCard,
    );
  }

  // ═══════════════════════════════════════════════════════════════════
  // 5. РЕЕСТР КВИТАНЦИЙ (с поиском, статус-фильтром и итогами по выборке)
  // ═══════════════════════════════════════════════════════════════════

  String _receiptStatus(Map<String, dynamic> d) {
    return d['receipt_status']?.toString() ??
        classifyReceiptStatus(d, isOpenPeriod: _isPeriodOpen(d['period_date'] as String?));
  }

  Widget _buildReceiptsResult(ThemeData theme, bool isDark) {
    final compact = MediaQuery.sizeOf(context).width < 520;
    final filtered = (_reportData?['docs'] as List?)?.cast<ReportRow>() ?? [];
    final totalMatched = _reportData?['total_matched'] as int? ?? filtered.length;
    final statusCounts = (_reportData?['status_counts'] as Map?)?.cast<String, dynamic>() ?? {};
    int forStatus(String status) => (statusCounts[status] as num?)?.toInt() ?? 0;
    final paidCnt = forStatus('paid');
    final paidWithDebtCnt = forStatus('paid_with_debt');
    final partialCnt = forStatus('partial');
    final unpaidCnt = forStatus('unpaid');
    final overpaidCnt = forStatus('overpaid');
    final openCurrentCnt = forStatus('open_current');
    final count = statusCounts.isEmpty ? totalMatched
        : paidCnt + paidWithDebtCnt + partialCnt + unpaidCnt + overpaidCnt + openCurrentCnt;
    final effectiveFilter = _receiptsStatusFilter;
    final searchQuery = _receiptsSearchController.text.trim();
    // Обороты за все месяцы. Сальдо для каждого Л/С берётся только на границах.
    final totals = (_reportData?['totals'] as Map?)?.cast<String, dynamic>() ?? {};
    final totalStart = _n(totals['total_debt_start']);
    final totalCharged = _n(totals['total_charged']);
    final totalRecalc = _n(totals['total_recalc']);
    final totalPaid = _n(totals['total_paid']);
    final totalDebt = _n(totals['total_debt_end']);

    final chips = <(String, String, Color)>[
      ('all', 'Все ($count)', theme.colorScheme.primary),
      if (overpaidCnt > 0 || effectiveFilter == 'overpaid') ('overpaid', 'Аванс ($overpaidCnt)', Colors.teal),
      ('paid', 'Без долга (0 ₽) ($paidCnt)', AppTheme.green(context)),
      if (paidWithDebtCnt > 0 || effectiveFilter == 'paid_with_debt') ('paid_with_debt', 'Тек. опл., есть долг ($paidWithDebtCnt)', AppTheme.accent(context)),
      if (partialCnt > 0 || effectiveFilter == 'partial') ('partial', 'Частично ($partialCnt)', AppTheme.orange(context)),
      ('unpaid', 'Просрочен ($unpaidCnt)', AppTheme.red(context)),
      if (openCurrentCnt > 0 || effectiveFilter == 'open_current') ('open_current', 'Выставлен счёт ($openCurrentCnt)', Colors.blueGrey),
    ];

    final statusFilters = [
      for (final (status, label, color) in chips)
        ChoiceChip(
          label: Text(label, style: const TextStyle(fontSize: 11)),
          selected: effectiveFilter == status,
          selectedColor: color.withAlpha(45),
          visualDensity: VisualDensity.compact,
          onSelected: (_) {
            setState(() => _receiptsStatusFilter = status);
            _reloadActive();
          },
        ),
    ];
    return _reportLayout(
      heading: _reportHeader(
        'Реестр квитанций',
        subtitle: '${_activePeriodLabel()} • ${pluralRu(totalMatched, 'документ', 'документа', 'документов')}',
      ),
      paginated: true,
      filterNote: [
        for (final chip in chips)
          if (effectiveFilter != 'all' && chip.$1 == effectiveFilter) chip.$2,
        if (searchQuery.isNotEmpty) 'Поиск «$searchQuery»',
      ].join(' · '),
      controls: [
        // Поиск
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
          child: IosSearchBar(
            controller: _receiptsSearchController,
            hintText: 'ФИО, адрес или ЛС',
            onChanged: (_) => _scheduleSearch('receipts'),
          ),
        ),
        // Фильтры по статусу оплаты
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: _compact
              ? Wrap(spacing: 6, runSpacing: 4, children: statusFilters)
              : SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(spacing: 6, children: statusFilters),
                ),
        ),
        const SizedBox(height: 4),
      ],
      summary: [
        // Итоговая строка (пересчитывается по отфильтрованному списку, с копейками)
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          color: theme.colorScheme.surfaceContainerHighest.withAlpha(80),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 10,
            runSpacing: 6,
            children: [
              Text(
                effectiveFilter == 'all' && searchQuery.isEmpty
                    ? 'ИТОГО'
                    : 'ПО ФИЛЬТРУ ($totalMatched)',
                style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700),
              ),
              Wrap(
                spacing: 10,
                runSpacing: 4,
                children: [
                  _miniStat('Начало', totalStart, theme.colorScheme.onSurfaceVariant),
                  _miniStat('Начисл.', totalCharged, AppTheme.accent(context)),
                  if (totalRecalc.abs() > 0.005)
                    _miniStat('Перерасчёт', totalRecalc, AppTheme.orange(context)),
                  _miniStat('Оплач.', totalPaid, AppTheme.green(context)),
                  _miniStat('Конец', totalDebt, totalDebt > 0.005 ? AppTheme.red(context) : AppTheme.green(context)),
                ],
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        // На телефоне сумма и статус вынесены в строку под адресом.
        if (!compact) Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          color: theme.colorScheme.surfaceContainerHighest.withAlpha(40),
          child: const Row(
            children: [
              SizedBox(width: 28, child: Text('#', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700))),
              Expanded(flex: 3, child: Text('Абонент', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700))),
              SizedBox(width: 72, child: Text('Начисл.', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700), textAlign: TextAlign.right)),
              SizedBox(width: 72, child: Text('Оплач.', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700), textAlign: TextAlign.right)),
              SizedBox(width: 78, child: Text('Конец', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700), textAlign: TextAlign.right)),
            ],
          ),
        ),
        // Список документов (клик → карточка ЛС)
      ],
      body: filtered.isEmpty
              ? Center(child: Text(searchQuery.isEmpty && effectiveFilter == 'all' ? 'Нет данных' : 'Ничего не найдено'))
              : ListView.builder(
                  itemCount: filtered.length + (_compact ? 1 : 0),
                  itemBuilder: (_, i) {
                    if (i == filtered.length) return _pageFooter();
                    final doc = filtered[i];
                    final fio = doc['fio'] ?? '';
                    final address = doc['address'] ?? '';
                    final accountNumber = doc['account_number'] ?? '';
                    final docStart = (doc['total_debt_start'] as num?)?.toDouble() ?? 0;
                    final docRecalc = (doc['total_recalc'] as num?)?.toDouble() ?? 0;
                    final docDebt = (doc['total_debt_end'] as num?)?.toDouble() ?? 0;
                    final docCharged = (doc['total_charged'] as num?)?.toDouble() ?? 0;
                    final docPaid = (doc['total_paid'] as num?)?.toDouble() ?? 0;
                    final status = _receiptStatus(doc);
                    final statusLabel = receiptStatusLabel(status);
                    final statusColor = switch (status) {
                      'paid' => AppTheme.green(context),
                      'paid_with_debt' => AppTheme.accent(context),
                      'overpaid' => Colors.teal,
                      'partial' => AppTheme.orange(context),
                      'open_current' => Colors.blueGrey,
                      _ => AppTheme.red(context),
                    };

                    if (compact) {
                      return ListTile(
                        dense: true,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                        onTap: () => _openAccountCard(doc['id']),
                        title: Text('${i + 1}. $fio • $accountNumber', style: const TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('${formatPeriod(doc['period_date'] as String?)} · $address'),
                            Text(statusLabel, style: TextStyle(color: statusColor)),
                            Wrap(
                              spacing: 8, runSpacing: 4,
                              children: [
                                _miniStat('Начисл.', docCharged, AppTheme.accent(context)),
                                if (docRecalc != 0) _miniStat('Перер.', docRecalc, AppTheme.orange(context)),
                                _miniStat('Оплач.', docPaid, AppTheme.green(context)),
                                _miniStat('Конец', docDebt, statusColor),
                              ],
                            ),
                          ],
                        ),
                      );
                    }

                    return InkWell(
                      onTap: () => _openAccountCard(doc['id']),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                        decoration: BoxDecoration(
                          border: Border(bottom: BorderSide(color: theme.dividerColor.withAlpha(30))),
                          color: i.isEven ? theme.colorScheme.surfaceContainerHighest.withAlpha(20) : null,
                        ),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 28,
                              child: Row(
                                children: [
                                  Container(
                                    width: 6,
                                    height: 6,
                                    margin: const EdgeInsets.only(right: 4),
                                    decoration: BoxDecoration(color: statusColor, shape: BoxShape.circle),
                                  ),
                                  Expanded(
                                    child: Text('${i + 1}', style: TextStyle(fontSize: 10.5, color: theme.colorScheme.onSurfaceVariant)),
                                  ),
                                ],
                              ),
                            ),
                            Expanded(
                              flex: 3,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(fio, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                                            maxLines: 1, overflow: TextOverflow.ellipsis),
                                      ),
                                      const SizedBox(width: 4),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                        decoration: BoxDecoration(
                                          color: statusColor.withAlpha(28),
                                          borderRadius: BorderRadius.circular(6),
                                        ),
                                        child: Text(
                                          statusLabel,
                                          style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: statusColor),
                                        ),
                                      ),
                                    ],
                                  ),
                                  Text(
                                    '${_rangeMode ? '${formatPeriod(doc['period_date'] as String?)} • ' : ''}'
                                    '$address • $accountNumber'
                                    '${docStart.abs() > 0.005 ? ' • нач. ${fmtRub(docStart)}' : ''}'
                                    '${docRecalc.abs() > 0.005 ? ' • перер. ${docRecalc >= 0 ? "+" : "−"}${fmtRub(docRecalc.abs())}' : ''}',
                                    style: TextStyle(fontSize: 10, color: theme.colorScheme.onSurfaceVariant),
                                    maxLines: 2, overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                            SizedBox(width: 72, child: Text(fmtMoneyExact(docCharged),
                                style: const TextStyle(fontSize: 10.5), textAlign: TextAlign.right)),
                            SizedBox(width: 72, child: Text(fmtMoneyExact(docPaid),
                                style: TextStyle(fontSize: 10.5, color: AppTheme.green(context)), textAlign: TextAlign.right)),
                            SizedBox(width: 78, child: Text(
                                docDebt < -0.005 ? '−${fmtMoneyExact(-docDebt)}' : fmtMoneyExact(docDebt),
                                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700,
                                  color: docDebt > 0.005 ? AppTheme.red(context) : AppTheme.green(context)),
                                textAlign: TextAlign.right)),
                          ],
                        ),
                      ),
                    );
                  },
                ),
    );
  }

  Widget _miniStat(String label, double value, Color color) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(fmtRub(value), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: color)),
        Text(label, style: TextStyle(fontSize: 9, color: color.withAlpha(180))),
      ],
    );
  }

  // ═══════════════════════════════════════════════════════════════════
  // 6. СТАТИСТИКА ЛЬГОТ (сохранена из предыдущей версии)
  // ═══════════════════════════════════════════════════════════════════

  static const _benefitCategoryLabels = <String, String>{
    'veteran': 'Ветеран труда',
    'veteran_war': 'Ветеран ВОВ / боевых действий',
    'disabled': 'Инвалид',
    'disabled_1': 'Инвалид I группы',
    'disabled_2': 'Инвалид II группы',
    'disabled_3': 'Инвалид III группы',
    'disabled_child': 'Семья с ребёнком-инвалидом',
    'large_family': 'Многодетная семья',
    'pensioner': 'Пенсионер',
    'chernobyl': 'Пострадавший от ЧАЭС',
    'repressed': 'Реабилитированный',
    'hero': 'Герой РФ / СССР',
    'single_parent': 'Мать / отец-одиночка',
    'orphan': 'Сирота',
    'low_income': 'Малоимущие',
    'labor_veteran': 'Ветеран труда',
    'military': 'Военнослужащие / СВО',
    'other': 'Прочие льготы',
  };

  String _resolveBenefitLabel(Map<String, dynamic> b, String key) {
    final serverLabel = b['category_label']?.toString();
    if (serverLabel != null && serverLabel.isNotEmpty) return serverLabel;
    return _benefitCategoryLabels[key] ?? key;
  }

  int _benefitPeople(ReportRow summary, List<ReportRow> items) =>
      (summary['total_people'] as num?)?.toInt() ??
      items.fold<int>(0, (sum, b) => sum + _beneficiaries(b));

  int _beneficiaries(ReportRow benefit) => (benefit['beneficiaries_count'] as num?)?.toInt() ?? 1;

  Widget _buildBenefitStatsResult(ThemeData theme, bool isDark) {
    final summary = (_reportData?['summary'] as Map?)?.cast<String, dynamic>() ?? {};
    final rawBenefits = _reportData?['benefits'];
    final items = (rawBenefits is List ? rawBenefits : const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final rawCats = _reportData?['by_category'];
    final cats = (rawCats is List ? rawCats : const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();

    final totalPeople = _benefitPeople(summary, items);
    final avgDiscount = (summary['avg_discount_percent'] as num?)?.toDouble() ??
        (totalPeople > 0
            ? items.fold<double>(0, (sum, b) => sum + _n(b['discount_percent']) * _beneficiaries(b)) / totalPeople
            : 0.0);
    final totalDiscountRub = (summary['total_estimated_discount_rub'] as num?)?.toDouble() ?? 0.0;

    return _reportLayout(
      heading: _reportHeader(
        'Статистика льгот',
        subtitle: '${_activePeriodLabel()} • Всего: ${pluralRu(totalPeople, 'льготник', 'льготника', 'льготников')} • Ср. скидка: ${avgDiscount.toStringAsFixed(1)}%'
            '${totalDiscountRub > 0.005 ? ' • Оценка: ${fmtRub(totalDiscountRub)}/мес' : ''}',
      ),
      summary: [
        if (totalPeople > 0) ...[
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            color: theme.colorScheme.surfaceContainerHighest.withAlpha(isDark ? 45 : 75),
            child: Wrap(
              alignment: WrapAlignment.spaceAround,
              spacing: 12,
              runSpacing: 8,
              children: [
                _statChip('Льготников', '$totalPeople', AppTheme.systemPurple),
                _statChip('Ср. скидка', '${avgDiscount.toStringAsFixed(1)}%', AppTheme.accent(context)),
                _statChip('Скидка / мес.', fmtRub(totalDiscountRub), AppTheme.green(context)),
              ],
            ),
          ),
          const Divider(height: 1),
        ],
      ],
      body: cats.isEmpty && items.isEmpty
              ? Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: IosEmptyState(
                      icon: Icons.card_giftcard_outlined,
                      title: 'Нет активных льгот',
                      subtitle: '${_scope.label} · ${_scope.balanceDescription}',
                      subtitleColor: theme.colorScheme.onSurfaceVariant,
                      action: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.blue.shade800,
                          foregroundColor: Colors.white,
                        ),
                        onPressed: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(builder: (_) => const BenefitsScreen()),
                          ).then((_) {
                            if (mounted) _reloadActive();
                          });
                        },
                        icon: const Icon(Icons.add, size: 18),
                        label: const Text('Добавить льготу'),
                      ),
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    ...cats.map((c) {
                      final catKey = c['category']?.toString() ?? 'other';
                      final catLabel = _resolveBenefitLabel(c, catKey);
                      final cnt = (c['count'] as num?)?.toInt() ?? 0;
                      final share = (c['share_pct'] as num?)?.toDouble() ?? 0.0;
                      final avgCat = (c['avg_discount_percent'] as num?)?.toDouble() ?? 0.0;
                      final rub = (c['estimated_discount_rub'] as num?)?.toDouble() ?? 0.0;
                      return IosGlassCard(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const Icon(Icons.card_giftcard, color: AppTheme.systemPurple, size: 18),
                                const SizedBox(width: 8),
                                Expanded(child: Text(catLabel, style: const TextStyle(fontWeight: FontWeight.bold))),
                                IosStatusPill(
                                  label: '$cnt чел. (${share.toStringAsFixed(0)}%)',
                                  color: _reportTextColor(AppTheme.systemPurple),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(3),
                              child: LinearProgressIndicator(
                                value: totalPeople > 0 ? cnt / totalPeople : 0,
                                backgroundColor: Colors.grey.withAlpha(35),
                                color: AppTheme.systemPurple,
                                minHeight: 4,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Wrap(
                              alignment: WrapAlignment.spaceBetween,
                              spacing: 8,
                              runSpacing: 4,
                              children: [
                                Text('Средняя скидка: ${avgCat.toStringAsFixed(1)}%',
                                    style: TextStyle(fontSize: 12, color: theme.colorScheme.onSurfaceVariant)),
                                Text('≈ ${fmtRub(rub)} / мес.',
                                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: _reportTextColor(AppTheme.green(context)))),
                              ],
                            ),
                          ],
                        ),
                      );
                    }),
                    if (items.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text('Записи о льготах (${items.length})',
                          style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold)),
                      const SizedBox(height: 6),
                      ...items.map((b) {
                        final catKey = b['category']?.toString() ?? 'other';
                        final estRub = (b['estimated_discount_rub'] as num?)?.toDouble() ?? 0;
                        return IosGlassCard(
                          margin: const EdgeInsets.only(bottom: 4),
                          padding: EdgeInsets.zero,
                          child: ListTile(
                            dense: true,
                            onTap: b['doc_id'] != null ? () => _openAccountCard(b['doc_id']) : null,
                            title: Text(b['fio']?.toString() ?? '—', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                            subtitle: Text('${b['address'] ?? ''} • ЛС ${b['account_number'] ?? ''} • ${_resolveBenefitLabel(b, catKey)} • ${_beneficiaries(b)} чел.',
                                style: const TextStyle(fontSize: 11)),
                            trailing: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Text('${(b['discount_percent'] as num?)?.toStringAsFixed(0) ?? 0}%',
                                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: _reportTextColor(AppTheme.systemPurple))),
                                Text('≈ ${fmtRub(estRub)}',
                                    style: TextStyle(fontSize: 10.5, color: _reportTextColor(AppTheme.green(context)), fontWeight: FontWeight.w600)),
                              ],
                            ),
                          ),
                        );
                      }),
                    ],
                  ],
                ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════
  // ОБЩИЕ УТИЛИТЫ
  // ═══════════════════════════════════════════════════════════════════

  Widget _statChip(String label, String value, Color color) {
    final foreground = _reportTextColor(color);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(value, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: foreground)),
        const SizedBox(height: 2),
        Text(label, style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant)),
      ],
    );
  }

  // ═══════════════════════════════════════════════════════════════════
  // PDF ЭКСПОРТ ТЕКУЩЕГО ОТЧЁТА
  // ═══════════════════════════════════════════════════════════════════

  Future<void> _exportReportPdf(String title) async {
    final type = _reportData?['type'] as String?;
    if (type == null || _isExporting || _searching) return;
    final request = _reportRequest;
    final params = _filters(type);
    final scopeLabel = _scope.label;
    setState(() => _isExporting = true);
    try {
      // Дозагружаем все страницы тем же запросом, не меняя состояние списка.
      final data = _paged.contains(type)
          ? await ReportPages(ref.read(dioProvider), type, params).forPdf()
          : _reportData!;
      // Загружаем кириллический шрифт
      final fontData = await rootBundle.load('assets/fonts/Roboto-Regular.ttf');
      if (!mounted) return;
      if (request != _reportRequest) {
        throw StateError('Фильтры изменились. Повторите экспорт.');
      }
      final ttf = pw.Font.ttf(fontData);

      final pdf = pw.Document(
        theme: pw.ThemeData.withFont(base: ttf, bold: ttf),
      );

      // Проверка: если данных нет — сообщаем вместо пустого PDF
      final hasData = _reportDataHasRows(type, data);
      if (!hasData) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: const Text('⚠️ Нет данных для экспорта в PDF'), backgroundColor: AppTheme.orange(context)),
          );
        }
        return;
      }

      final pages = _buildPdfPages(type, title, ttf, data);

      for (final page in pages) {
        pdf.addPage(page);
      }

      final periodSuffix = reportDateSuffix(params);
      final fileName = 'report_${type}_$periodSuffix.pdf';
      final pdfBytes = await pdf.save();

      if (mounted) {
        final savedPath = await FileExportHelper.exportBytes(
          bytes: pdfBytes,
          fileName: fileName,
          mimeType: 'application/pdf',
          subject: '$title — $scopeLabel',
        );
        if (savedPath != null && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('✅ PDF сохранён: $savedPath'), backgroundColor: AppTheme.green(context)),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('❌ Ошибка PDF: $e'), backgroundColor: AppTheme.red(context)),
        );
      }
    } finally {
      _finishExport();
    }
  }

  List<pw.Page> _buildPdfPages(String type, String title, pw.Font ttf, ReportRow data) {
    switch (type) {
      case 'turnover':
        return _buildTurnoverPdf(title, ttf, data);
      case 'debtors':
        return _buildDebtorsPdf(title, ttf, data);
      case 'house_summary':
        return _buildHouseSummaryPdf(title, ttf);
      case 'monthly':
        return _buildMonthlyPdf(title, ttf);
      case 'debt_aging':
        return _buildDebtAgingPdf(title, ttf);
      case 'receipts':
        return _buildReceiptsPdf(title, ttf, data);
      case 'benefit_stats':
        return _buildBenefitsPdf(title, ttf);
      default:
        return [];
    }
  }

  // ─── PDF: Оборотная ведомость ───
  List<pw.Page> _buildTurnoverPdf(String title, pw.Font ttf, ReportRow data) {
    final docs = data['docs'] as List<ReportRow>;
    final serverTotal = data['turnover']['total'] as ReportRow;

    final summaryLines = <String>[];
    final tBalAdj = _n(serverTotal['balance_adjustment']);
    final tAdjCnt = (serverTotal['accounts_with_adjustment_count'] as num?)?.toInt() ?? 0;
    if (tBalAdj.abs() > 0.005) {
      summaryLines.add(
        'Корр. сальдо (стык периодов): ${tBalAdj >= 0 ? "+" : "−"}${_f(tBalAdj.abs())} ₽ ($tAdjCnt Л/С)',
      );
    }
    if (serverTotal['is_open_period'] == true) {
      summaryLines.add(
        'Открытый период: просрочка ${_f(serverTotal['overdue_debt'])} ₽ · '
        'текущее начисление ${_f(serverTotal['current_accrual_due'])} ₽',
      );
    }

    return _paginatedTable(
      ttf: ttf,
      title: title,
      subtitle: '${_activePeriodLabel()} • $_selectedLocationName • ${docs.length} Л/С',
      summaryLines: summaryLines.isEmpty ? null : summaryLines,
      headers: ['#', 'ФИО', 'Л/С', 'На начало', 'Начисл.', 'Перер.', 'Корр. сальдо', 'Оплач.', 'На конец'],
      columnWidths: {
        0: const pw.FixedColumnWidth(22),
        1: const pw.FlexColumnWidth(2.4),
        2: const pw.FlexColumnWidth(1.2),
        3: const pw.FlexColumnWidth(1.0),
        4: const pw.FlexColumnWidth(1.0),
        5: const pw.FlexColumnWidth(0.95),
        6: const pw.FlexColumnWidth(1.0),
        7: const pw.FlexColumnWidth(1.0),
        8: const pw.FlexColumnWidth(1.0),
      },
      rows: docs.asMap().entries.map((e) {
        final i = e.key;
        final doc = e.value;
        final ds = _n(doc['total_debt_start']);
        final ch = _n(doc['total_charged']);
        final rc = _n(doc['total_recalc']);
        final pd = _n(doc['total_paid']);
        final de = _n(doc['total_debt_end']);
        final adj = doc['balance_adjustment'] != null
            ? _n(doc['balance_adjustment'])
            : double.parse((de - (ds + ch + rc - pd)).toStringAsFixed(2));
        return <String>[
          '${i + 1}',
          doc['fio'] ?? '',
          doc['account_number'] ?? '',
          _f(ds),
          _f(ch),
          _f(rc),
          adj.abs() > 0.005 ? _f(adj) : '0.00',
          _f(pd),
          _f(de),
        ];
      }).toList(),
      totals: [
        '', 'ИТОГО', '${docs.length}',
        _f(serverTotal['debt_start']), _f(serverTotal['charged']),
        _f(serverTotal['recalc']), _f(serverTotal['balance_adjustment']),
        _f(serverTotal['paid']), _f(serverTotal['debt_end']),
      ],
    );
  }

  // ─── PDF: Неплательщики ───
  List<pw.Page> _buildDebtorsPdf(String title, pw.Font ttf, ReportRow data) {
    final allDocs = data['docs'] as List<ReportRow>;
    final summary = (data['summary'] as Map?)?.cast<String, dynamic>() ?? {};
    final isOpenPeriod = data['is_open_period'] == true;
    final useOverdue = isOpenPeriod && _debtorsOnlyOverdue;
    final targetPeriod = _rangeMode ? (_selectedPeriodTo ?? _selectedPeriod ?? '') : (_selectedPeriod ?? '');

    final debtors = allDocs;
    double debtVal(Map<String, dynamic> d) =>
        useOverdue ? _n(d['overdue_debt'] ?? d['total_debt_end']) : _n(d['total_debt_end']);

    final filterLabel = switch (_debtorAgingFilter) {
      'all' => null,
      'court_ready' => 'Под судебный приказ',
      'sid_risk' => 'Риск СИД (> 36 мес.)',
      'token_payment' => 'Долг растёт при част. оплате',
      _ => _debtorAgingFilter,
    };

    final summaryCourtCnt = (summary['court_ready_count'] as num?)?.toInt() ??
        allDocs.where((d) => d['court_order_ready'] == true).length;
    final summaryCourtSum = _n(summary['court_ready_sum']);
    final summarySidCnt = (summary['sid_over_36m_count'] as num?)?.toInt() ??
        allDocs.where((d) => _n(d['sid_over_36m_debt']) > 0.005).length;
    final summarySidSum = _n(summary['sid_over_36m_sum']);

    final summaryLines = <String>[
      'Судебный конвейер (порог ≥ ${_f(_courtMinDebt)} ₽, ≥ $_courtMinMonths мес.): '
          'можно подать на судебный приказ — $summaryCourtCnt ЛС на ${_f(summaryCourtSum)} ₽',
      'Риск списания по СИД (> 36 мес.): $summarySidCnt ЛС на ${_f(summarySidSum)} ₽',
    ];

    return _paginatedTable(
      ttf: ttf,
      title: title,
      subtitle: '${_formatPeriodString(targetPeriod)} • $_selectedLocationName • ${pluralRu(debtors.length, 'должник', 'должника', 'должников')}'
          '${useOverdue ? ' (только просрочка)' : ''}'
          '${filterLabel != null ? ' • Фильтр: $filterLabel' : ''}',
      summaryLines: summaryLines,
      headers: [
        '#', 'ФИО', 'Адрес', 'Л/С', 'Долг с', 'Давность', 'Посл. опл.', 'СИД >36м', 'Суд',
        useOverdue ? 'Просрочено' : 'Долг',
      ],
      columnWidths: {
        0: const pw.FixedColumnWidth(20),
        1: const pw.FlexColumnWidth(2.1),
        2: const pw.FlexColumnWidth(2.0),
        3: const pw.FlexColumnWidth(1.0),
        4: const pw.FlexColumnWidth(0.95),
        5: const pw.FlexColumnWidth(0.9),
        6: const pw.FlexColumnWidth(0.95),
        7: const pw.FlexColumnWidth(0.95),
        8: const pw.FixedColumnWidth(28),
        9: const pw.FlexColumnWidth(1.05),
      },
      rows: debtors.asMap().entries.map((e) {
        final i = e.key;
        final doc = e.value;
        final never = doc['never_paid'] == true;
        final streak = (doc['unpaid_streak'] as num?)?.toInt() ?? 0;
        final ageStr = never
            ? 'Никогда'
            : (doc['is_paying_partially'] == true
                ? 'Частично'
                : (streak > 0 ? '$streak мес.' : '—'));
        final sid = _n(doc['sid_over_36m_debt']);
        return <String>[
          '${i + 1}',
          doc['fio'] ?? '',
          doc['address'] ?? '',
          doc['account_number'] ?? '',
          doc['oldest_unpaid_label']?.toString() ?? '—',
          ageStr,
          doc['last_paid_label']?.toString() ?? '—',
          sid > 0.005 ? _f(sid) : '—',
          doc['court_order_ready'] == true ? 'ДА' : '—',
          _f(debtVal(doc)),
        ];
      }).toList(),
      totals: () {
        double td = 0, tsid = 0;
        int courtCnt = 0;
        for (final d in debtors) {
          td += debtVal(d);
          tsid += _n(d['sid_over_36m_debt']);
          if (d['court_order_ready'] == true) courtCnt++;
        }
        return <String>['', 'ИТОГО', '', '${debtors.length}', '', '', '', _f(tsid), '$courtCnt', _f(td)];
      }(),
    );
  }

  // ─── PDF: Аналитика собираемости ───
  List<pw.Page> _buildHouseSummaryPdf(String title, pw.Font ttf) {
    final houses = (_reportData?['houses'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final totals = _reportData?['totals'] as Map<String, dynamic>? ?? {};
    return _paginatedTable(
      ttf: ttf,
      title: title,
      subtitle: '${_activePeriodLabel()} • $_selectedLocationName • ${pluralRu(houses.length, 'группа', 'группы', 'групп')}',
      headers: ['#', 'Дом', 'Л/С', 'Опл.', 'Охват%', 'Тек.сб%', 'Прит.%', 'Хрон. долг, %', 'Валовой долг', 'Сальдо на конец'],
      columnWidths: {
        0: const pw.FixedColumnWidth(20),
        1: const pw.FlexColumnWidth(2.8),
        2: const pw.FixedColumnWidth(28),
        3: const pw.FixedColumnWidth(28),
        4: const pw.FixedColumnWidth(36),
        5: const pw.FixedColumnWidth(38),
        6: const pw.FixedColumnWidth(36),
        7: const pw.FixedColumnWidth(36),
        8: const pw.FlexColumnWidth(1.2),
        9: const pw.FlexColumnWidth(1.2),
      },
      rows: houses.asMap().entries.map((e) {
        final i = e.key;
        final h = e.value;
        final coll = (h['collection_current'] as num?)?.toDouble() ??
            (h['collection_percent'] as num?)?.toDouble() ?? 0;
        final payers = (h['payers_share'] as num?)?.toDouble() ?? 0;
        final cash = (h['cashflow_ratio'] as num?)?.toDouble() ?? coll;
        final chron = (h['chronic_debt_share'] as num?)?.toDouble() ?? 0;
        return <String>[
          '${i + 1}',
          h['name'] ?? '',
          '${h['total_accounts'] ?? 0}',
          '${h['paid_accounts'] ?? 0}',
          '${payers.toStringAsFixed(0)}%',
          '${coll.toStringAsFixed(1)}%',
          '${cash.toStringAsFixed(0)}%',
          '${chron.toStringAsFixed(0)}%',
          _f(h['gross_debt'] ?? h['total_debt']),
          _f(h['total_debt']),
        ];
      }).toList(),
      totals: () {
        final tAcc = totals['total_accounts'] ?? 0;
        final tPaid = totals['paid_accounts'] ?? 0;
        final payers = (totals['payers_share'] as num?)?.toDouble() ?? 0;
        final coll = (totals['collection_current'] as num?)?.toDouble() ??
            (totals['collection_percent'] as num?)?.toDouble() ?? 0;
        final cash = (totals['cashflow_ratio'] as num?)?.toDouble() ?? coll;
        final chron = (totals['chronic_debt_share'] as num?)?.toDouble() ?? 0;
        return <String>[
          '',
          'ИТОГО',
          '$tAcc',
          '$tPaid',
          '${payers.toStringAsFixed(0)}%',
          '${coll.toStringAsFixed(1)}%',
          '${cash.toStringAsFixed(0)}%',
          '${chron.toStringAsFixed(0)}%',
          _f(totals['gross_debt'] ?? totals['total_debt']),
          _f(totals['total_debt']),
        ];
      }(),
    );
  }

  // ─── PDF: Помесячная динамика ───
  List<pw.Page> _buildMonthlyPdf(String title, pw.Font ttf) {
    final periods = (_reportData?['periods'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final closed = periods.where((p) => p['is_open_period'] != true).toList();
    final avgSource = closed.isNotEmpty ? closed : periods;

    final avg = _monthlyRates(avgSource);
    final rates = _monthlyRates(periods);
    final interval = _monthlyInterval(periods);
    final summaryLines = <String>[
      'Взвешенная собираемость ${closed.isEmpty ? 'открытого периода' : 'по закрытым периодам (${closed.length})'} · '
          'Тек. сбор ${avg.collection.toStringAsFixed(1)}% • Охват ${avg.payers.toStringAsFixed(0)}%',
      'Итоги за весь период учитывают корректировки на стыках месяцев и сальдо выбывших Л/С.',
    ];

    return _paginatedTable(
      ttf: ttf,
      title: title,
      subtitle: '${_activePeriodLabel()} • $_selectedLocationName • '
          '${periods.length} периодов${closed.length < periods.length ? ' (${closed.length} закрытых)' : ''}',
      summaryLines: summaryLines,
      headers: ['Период', 'Л/С', 'Начисл.', 'Оплач.', 'Тек.сб%', 'Охват%', 'Прит.%', 'Корр. сальдо', 'Δ долга', 'Хрон. долг, %'],
      columnWidths: {
        0: const pw.FlexColumnWidth(1.9),
        1: const pw.FixedColumnWidth(26),
        2: const pw.FlexColumnWidth(1.05),
        3: const pw.FlexColumnWidth(1.05),
        4: const pw.FixedColumnWidth(36),
        5: const pw.FixedColumnWidth(34),
        6: const pw.FixedColumnWidth(34),
        7: const pw.FlexColumnWidth(0.95),
        8: const pw.FlexColumnWidth(1.05),
        9: const pw.FixedColumnWidth(34),
      },
      rows: periods.map((p) {
        final coll = _n(p['collection_current']);
        final payers = _n(p['payers_share']);
        final cash = _n(p['cashflow_ratio']);
        final adj = _n(p['balance_adjustment']);
        final delta = _n(p['debt_delta']);
        final chron = _n(p['chronic_debt_share']);
        final isOpen = p['is_open_period'] == true;
        final label = (p['period_label'] ?? p['period'] ?? '').toString();
        return <String>[
          isOpen ? '$label (открыт)' : label,
          '${p['count'] ?? 0}',
          _f(p['total_charged']),
          _f(p['total_paid']),
          '${coll.toStringAsFixed(1)}%',
          '${payers.toStringAsFixed(0)}%',
          '${cash.toStringAsFixed(0)}%',
          adj.abs() > 0.005 ? _f(adj) : '0.00',
          '${delta >= 0 ? "+" : "−"}${_f(delta.abs())}',
          '${chron.toStringAsFixed(0)}%',
        ];
      }).toList(),
      totals: <String>[
        'ИТОГО',
        '',
        _f(interval.charged),
        _f(interval.paid),
        '${rates.collection.toStringAsFixed(1)}%',
        '${rates.payers.toStringAsFixed(0)}%',
        '${rates.cashflow.toStringAsFixed(0)}%',
        _f(interval.adjustment),
        '${interval.delta >= 0 ? "+" : "−"}${_f(interval.delta.abs())}',
        '',
      ],
    );
  }

  // ─── PDF: Старение долгов ───
  List<pw.Page> _buildDebtAgingPdf(String title, pw.Font ttf) {
    final aging = (_reportData?['aging'] as Map?)?.cast<String, dynamic>() ?? {};
    final groups = ((aging['aging_groups'] as List?) ?? const [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    final courtCount = (aging['court_ready_count'] as num?)?.toInt() ?? 0;
    final courtSum = _n(aging['court_ready_sum']);
    final sidCount = (aging['sid_over_36m_count'] as num?)?.toInt() ?? 0;
    final sidSum = _n(aging['sid_over_36m_sum']);
    final isOpen = aging['is_open_period'] == true;
    final minDebt = _n(aging['court_min_debt'] ?? _courtMinDebt);
    final minMonths = (aging['court_min_months'] as num?)?.toInt() ?? _courtMinMonths;

    final summaryLines = <String>[
      if (isOpen)
        'Открытый период: просроченный долг ${_f(aging['overdue_debt_total'])} ₽ · '
            'текущее начисление ${_f(aging['current_accrual_due_total'])} ₽',
      'Судебный конвейер (порог ≥ ${_f(minDebt)} ₽, ≥ $minMonths мес.): '
          'можно подать на судебный приказ — $courtCount ЛС на ${_f(courtSum)} ₽',
      'Риск списания по СИД (> 36 мес.): $sidCount ЛС на ${_f(sidSum)} ₽',
    ];

    final targetPeriod = _rangeMode ? (_selectedPeriodTo ?? _selectedPeriod ?? '') : (_selectedPeriod ?? '');
    final periodLabel = aging['period'] != null
        ? _formatPeriodString(aging['period'].toString())
        : _formatPeriodString(targetPeriod);

    return _paginatedTable(
      ttf: ttf,
      title: title,
      subtitle: '$periodLabel • $_selectedLocationName • Должников: ${aging['total_debtors'] ?? 0} • '
          'Валовой долг: ${_f(aging['gross_debt'])} ₽ • Доля хронического долга ${aging['chronic_debt_share'] ?? 0}%',
      summaryLines: summaryLines,
      headers: ['Срок неоплаты', 'Л/С', 'Сумма долга', 'Доля %', 'Комментарий'],
      columnWidths: {
        0: const pw.FlexColumnWidth(1.8),
        1: const pw.FixedColumnWidth(40),
        2: const pw.FlexColumnWidth(1.2),
        3: const pw.FixedColumnWidth(45),
        4: const pw.FlexColumnWidth(2.4),
      },
      rows: groups.map((g) => <String>[
        g['label']?.toString() ?? '—',
        '${g['count'] ?? 0}',
        _f(g['total']),
        '${_n(g['share_of_debt']).toStringAsFixed(1)}%',
        g['hint']?.toString() ?? '',
      ]).toList(),
    );
  }

  // ─── PDF: Реестр квитанций ───
  List<pw.Page> _buildReceiptsPdf(String title, pw.Font ttf, ReportRow data) {
    final docs = data['docs'] as List<ReportRow>;
    final totals = data['totals'] as ReportRow;
    final filterSuffix = _receiptsStatusFilter != 'all'
        ? ' • Статус: ${receiptStatusLabel(_receiptsStatusFilter)}'
        : '';
    return _paginatedTable(
      ttf: ttf,
      title: title,
      subtitle: '${_activePeriodLabel()} • $_selectedLocationName • ${pluralRu(docs.length, 'документ', 'документа', 'документов')}$filterSuffix',
      summaryLines: _rangeMode
          ? ['Итоговое сальдо каждого Л/С взято на начало первой и конец последней квитанции выборки.']
          : null,
      headers: ['#', 'ФИО', 'Адрес', 'Л/С', 'Статус', 'Начало', 'Начисл.', 'Перер.', 'Оплач.', 'Конец', 'Период'],
      columnWidths: {
        0: const pw.FixedColumnWidth(20),
        1: const pw.FlexColumnWidth(2.0),
        2: const pw.FlexColumnWidth(1.9),
        3: const pw.FlexColumnWidth(1.0),
        4: const pw.FlexColumnWidth(1.15),
        5: const pw.FlexColumnWidth(0.9),
        6: const pw.FlexColumnWidth(0.9),
        7: const pw.FlexColumnWidth(0.8),
        8: const pw.FlexColumnWidth(0.9),
        9: const pw.FlexColumnWidth(0.9),
        10: const pw.FlexColumnWidth(0.9),
      },
      rows: docs.asMap().entries.map((e) {
        final i = e.key;
        final d = e.value;
        return <String>[
          '${i + 1}',
          d['fio'] ?? '',
          d['address'] ?? '',
          d['account_number'] ?? '',
          receiptStatusLabel(_receiptStatus(d)),
          _f(d['total_debt_start']),
          _f(d['total_charged']),
          _f(d['total_recalc']),
          _f(d['total_paid']),
          _f(d['total_debt_end']),
          formatPeriod(d['period_date'] as String?),
        ];
      }).toList(),
      totals: [
        '', 'ИТОГО', '', '${docs.length}', '',
        _f(totals['total_debt_start']), _f(totals['total_charged']),
        _f(totals['total_recalc']), _f(totals['total_paid']),
        _f(totals['total_debt_end']), '',
      ],
    );
  }

  // ─── PDF: Льготы ───
  List<pw.Page> _buildBenefitsPdf(String title, pw.Font ttf) {
    final items = (_reportData?['benefits'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final summary = (_reportData?['summary'] as Map?)?.cast<String, dynamic>() ?? {};
    final totalPeople = _benefitPeople(summary, items);
    double totalRub = 0;
    for (final b in items) {
      totalRub += _n(b['estimated_discount_rub']);
    }
    return _paginatedTable(
      ttf: ttf,
      title: title,
      subtitle: '${_activePeriodLabel()} • $_selectedLocationName • Льготников — $totalPeople • Скидка ≈ ${_f(totalRub)} ₽/мес',
      headers: ['#', 'ФИО', 'Л/С', 'Категория', 'Чел.', 'Скидка %', 'Оценка ₽/мес'],
      columnWidths: {
        0: const pw.FixedColumnWidth(24),
        1: const pw.FlexColumnWidth(2.6),
        2: const pw.FlexColumnWidth(1.2),
        3: const pw.FlexColumnWidth(2.0),
        4: const pw.FixedColumnWidth(36),
        5: const pw.FixedColumnWidth(50),
        6: const pw.FlexColumnWidth(1.1),
      },
      rows: items.asMap().entries.map((e) {
        final i = e.key;
        final b = e.value;
        final catKey = b['category']?.toString() ?? 'other';
        return <String>[
          '${i + 1}',
          b['resident_name'] ?? b['fio'] ?? '',
          b['account_number']?.toString() ?? '',
          _resolveBenefitLabel(b, catKey),
          '${_beneficiaries(b)}',
          '${(b['discount_percent'] as num?)?.toStringAsFixed(1) ?? '—'}%',
          _f(b['estimated_discount_rub']),
        ];
      }).toList(),
      totals: <String>['', 'ИТОГО', '', '', '$totalPeople', '', _f(totalRub)],
    );
  }

  // ─── Универсальный генератор постраничных таблиц ───
  List<pw.Page> _paginatedTable({
    required pw.Font ttf,
    required String title,
    String? subtitle,
    List<String>? summaryLines,
    required List<String> headers,
    required Map<int, pw.TableColumnWidth> columnWidths,
    required List<List<String>> rows,
    List<String>? totals,
  }) {
    // Высота строк меняется при переносе длинных ФИО и адресов. Таблица
    // сама разбивает страницы и повторяет заголовки, включая после 20-й.
    pw.TableRow row(List<String> values, {bool header = false, bool total = false}) {
      final emphasis = header || total;
      return pw.TableRow(
        repeat: header,
        decoration: emphasis ? const pw.BoxDecoration(color: PdfColors.grey200) : null,
        children: [
          for (final cell in values)
            pw.Padding(
              padding: pw.EdgeInsets.all(emphasis ? 4 : 3),
              child: pw.Text(cell, style: pw.TextStyle(
                font: ttf,
                fontSize: emphasis ? 8 : 7,
                fontWeight: emphasis ? pw.FontWeight.bold : pw.FontWeight.normal,
              )),
            ),
        ],
      );
    }
    final search = _filters(_lastReportType!)['search'];
    final balance = _scope.balanceLabel.toLowerCase();
    return [
      pw.MultiPage(
        maxPages: rows.length + 3,
        pageFormat: PdfPageFormat.a4.landscape,
        margin: const pw.EdgeInsets.all(24),
        theme: pw.ThemeData.withFont(base: ttf, bold: ttf),
        footer: (ctx) => pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Text('Стр. ${ctx.pageNumber} из ${ctx.pagesCount}',
              style: pw.TextStyle(font: ttf, fontSize: 8, color: PdfColors.grey700)),
        ),
        build: (_) => [
          pw.Text(title, style: pw.TextStyle(font: ttf, fontSize: 16, fontWeight: pw.FontWeight.bold)),
          if (subtitle != null)
            pw.Text(subtitle, style: pw.TextStyle(font: ttf, fontSize: 10, color: PdfColors.grey700)),
          pw.Text(
            'Снятые с баланса дома — $balance${search != null ? ' • Поиск «$search»' : ''}',
            style: pw.TextStyle(font: ttf, fontSize: 9, color: PdfColors.grey700),
          ),
          if (summaryLines != null)
            for (final line in summaryLines)
              pw.Text(line, style: pw.TextStyle(font: ttf, fontSize: 8.5)),
          pw.SizedBox(height: 10),
          ...reportPdfTables(rows, (part, last) => pw.Table(
            border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
            columnWidths: columnWidths,
            children: [
              row(headers, header: true),
              for (final values in part) row(values),
              if (last && totals != null) row(totals, total: true),
            ],
          )),
        ],
      ),
    ];
  }

  double _n(dynamic v) => (v as num?)?.toDouble() ?? 0;
  String _f(dynamic v) => fmtMoneyExact(_n(v));

  bool _reportDataHasRows(String type, ReportRow data) {
    switch (type) {
      case 'turnover':
      case 'debtors':
      case 'receipts':
        final docs = (data['docs'] as List?) ?? [];
        return docs.isNotEmpty;
      case 'house_summary':
        final houses = (data['houses'] as List?) ?? [];
        return houses.isNotEmpty;
      case 'monthly':
        final periods = (data['periods'] as List?) ?? [];
        return periods.isNotEmpty;
      case 'debt_aging':
        final aging = (data['aging'] as Map?) ?? {};
        final groups = (aging['aging_groups'] as List?) ?? [];
        return groups.isNotEmpty;
      case 'benefit_stats':
        final benefits = (data['benefits'] as List?) ?? [];
        return benefits.isNotEmpty;
      default:
        return false;
    }
  }

  Future<void> _exportXlsx([String? type]) async {
    if (_isExporting) return;
    setState(() => _isExporting = true);
    try {
      final dio = ref.read(dioProvider);
      final params = <String, dynamic>{
        ..._filters(type ?? 'export_xlsx', excel: true),
        'report_type': ?type,
      };
      final subject = 'Отчёт ЖКУ ${_activePeriodLabel()} · ${_scope.label}';
      final resp = await dio.get(
        type == null
            ? '/payment-documents/export/excel'
            : '/payment-documents/reports/export-standard-xlsx',
        queryParameters: params,
        options: Options(responseType: ResponseType.bytes),
      );
      if (resp.statusCode == 200) {
        final filename = 'report_${type ?? 'documents'}_${reportDateSuffix(params)}.xlsx';
        final bytes = Uint8List.fromList(resp.data as List<int>);

        if (mounted) {
          final savedPath = await FileExportHelper.exportBytes(
            bytes: bytes,
            fileName: filename,
            mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
            subject: subject,
          );
          if (savedPath != null && mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('✅ Сохранено: $savedPath'), backgroundColor: AppTheme.green(context)),
            );
          }
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('❌ Ошибка экспорта: $e'), backgroundColor: AppTheme.red(context)),
        );
      }
    } finally {
      _finishExport();
    }
  }

  void _showPeriodPicker({String target = 'single'}) {
    if (_periods.isEmpty) return;
    final oldSingle = _selectedPeriod;
    final oldFrom = _selectedPeriodFrom;
    final oldTo = _selectedPeriodTo;
    final currentVal = target == 'from'
        ? _selectedPeriodFrom
        : (target == 'to' ? _selectedPeriodTo : _selectedPeriod);
    final dialogTitle = target == 'from'
        ? 'Начало диапазона'
        : (target == 'to' ? 'Конец диапазона' : 'Выбор периода');

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(dialogTitle),
        content: SizedBox(
          width: 320,
          height: 420,
          child: ListView(
            children: _periods.map((p) {
              final hasMeta = _periodMeta.containsKey(p);
              final isOpen = _isPeriodOpen(p);
              return ListTile(
                leading: const Icon(Icons.calendar_today, size: 18),
                title: Text(_formatPeriodString(p)),
                trailing: hasMeta
                    ? IosStatusPill(
                        label: isOpen ? 'Открыт' : 'Закрыт',
                        color: isOpen ? AppTheme.orange(ctx) : AppTheme.green(ctx),
                      )
                    : null,
                selected: p == currentVal,
                onTap: () {
                  setState(() {
                    if (target == 'from') {
                      _selectedPeriodFrom = p;
                      if (_selectedPeriodTo != null && p.compareTo(_selectedPeriodTo!) > 0) {
                        _selectedPeriodTo = p;
                      }
                    } else if (target == 'to') {
                      _selectedPeriodTo = p;
                      if (_selectedPeriodFrom != null && p.compareTo(_selectedPeriodFrom!) < 0) {
                        _selectedPeriodFrom = p;
                      }
                    } else {
                      _selectedPeriod = p;
                    }
                  });
                  Navigator.pop(ctx);
                },
              );
            }).toList(),
          ),
        ),
      ),
    ).then((_) {
      final changed = _selectedPeriod != oldSingle ||
          _selectedPeriodFrom != oldFrom ||
          _selectedPeriodTo != oldTo;
      if (mounted && changed) _reloadActive();
    });
  }

  String _formatPeriodString(String s) {
    final dt = DateTime.tryParse(s);
    if (dt == null) return s;
    const months = [
      '', 'Январь', 'Февраль', 'Март', 'Апрель', 'Май', 'Июнь',
      'Июль', 'Август', 'Сентябрь', 'Октябрь', 'Ноябрь', 'Декабрь',
    ];
    return '${months[dt.month]} ${dt.year}';
  }

}

// ═══════════════════════════════════════════════════════════════════
// ДЕТАЛЬНЫЙ ЭКРАН ДОМА — drill-down по собираемости
// ═══════════════════════════════════════════════════════════════════

class _HouseDetailView extends ConsumerStatefulWidget {
  final int locationId;
  final String locationName;
  final ReportScope scope;
  final double courtMinDebt;
  final int courtMinMonths;
  final bool onlyOverdue;
  final String? periodDate;
  final String? periodFrom;
  final String? periodTo;

  const _HouseDetailView({
    required this.locationId,
    required this.locationName,
    required this.scope,
    required this.courtMinDebt,
    required this.courtMinMonths,
    required this.onlyOverdue,
    this.periodDate,
    this.periodFrom,
    this.periodTo,
  });

  @override
  ConsumerState<_HouseDetailView> createState() => _HouseDetailViewState();
}

class _HouseDetailViewState extends ConsumerState<_HouseDetailView>
    with RealtimeScreenMixin<_HouseDetailView> {
  int _request = 0;
  bool _isLoading = true;
  String? _error;
  Map<String, dynamic>? _data;
  String _filter = 'all'; // all, paid, unpaid
  String _search = '';
  String _loadedQuery = '';
  Timer? _searchTimer;
  bool _searching = false;
  final TextEditingController _houseSearchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
    subscribeRealtime(
      const {'payment_document', 'cashier_operation', 'account', 'saved_location', 'receipt_reconcile'},
      where: (e) {
        if (e.isBulkReload) return true;
        if (e.entityType == 'saved_location') return e.affectsId(widget.locationId);
        final location = e.locationId ?? e.entityData?['location_id'];
        return location == null || location.toString() == widget.locationId.toString();
      },
      readsFromServer: true,
      onEvents: (_) => _load(silent: true),
    );
  }

  @override
  void dispose() {
    _searchTimer?.cancel();
    _houseSearchController.dispose();
    super.dispose();
  }

  void _scheduleSearch(String value) {
    _searchTimer?.cancel();
    // Отбрасываем старый ответ уже при вводе следующего символа.
    ++_request;
    setState(() {
      _search = value.trim();
      _searching = true;
      _error = null;
    });
    _searchTimer = Timer(const Duration(milliseconds: 300), _load);
  }

  Future<void> _load({bool silent = false}) async {
    _searchTimer?.cancel();
    final request = ++_request;
    setState(() {
      _isLoading = _data == null;
      if (!silent && !_isLoading) _searching = true;
      _error = null;
    });
    try {
      final dio = ref.read(dioProvider);
      final params = <String, dynamic>{
        'off_balance': widget.scope.offBalance,
        'boiler_house_id': ?widget.scope.boilerHouseId,
        'court_min_debt': widget.courtMinDebt,
        'court_min_months': widget.courtMinMonths,
        'only_overdue': widget.onlyOverdue,
      };
      if (widget.periodFrom != null && widget.periodTo != null) {
        params['period_from'] = widget.periodFrom;
        params['period_to'] = widget.periodTo;
      } else if (widget.periodDate != null) {
        params['period_date'] = widget.periodDate;
      }
      if (_search.isNotEmpty) params['search'] = _search;

      final resp = await dio.get(
        '/payment-documents/collection-analytics/${widget.locationId}',
        queryParameters: params,
      );
      if (!mounted || request != _request) return;
      setState(() {
        _data = resp.data as Map<String, dynamic>?;
        _loadedQuery = _search;
      });
    } catch (e) {
      if (!mounted || request != _request) return;
      if (!silent || _data == null || _searching) {
        setState(() => _error = ref.read(isOfflineProvider) && isNetworkError(e)
            ? 'Эти данные ещё не сохранены. Завершите синхронизацию при подключении.'
            : ErrorMessageMapper.map(e));
      }
    } finally {
      if (mounted && request == _request) {
        setState(() {
          _isLoading = false;
          _searching = false;
        });
      }
    }
  }

  String _formatPeriod(String? s) {
    if (s == null) return '';
    final dt = DateTime.tryParse(s);
    if (dt == null) return s;
    const months = ['', 'Янв', 'Фев', 'Мар', 'Апр', 'Май', 'Июн', 'Июл', 'Авг', 'Сен', 'Окт', 'Ноя', 'Дек'];
    return '${months[dt.month]} ${dt.year}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.locationName, style: const TextStyle(fontSize: 16)),
        centerTitle: true,
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _data == null
              ? SingleChildScrollView(child: _retry())
              : _buildContent(theme),
    );
  }

  Widget _retry() => IosEmptyState(
    icon: Icons.error_outline,
    title: 'Не удалось загрузить данные дома',
    subtitle: _error,
    action: ElevatedButton(onPressed: _load, child: const Text('Повторить')),
  );

  Widget _buildContent(ThemeData theme) {
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          IosSearchBar(
            controller: _houseSearchController,
            hintText: 'Поиск ЛС, ФИО или квартиры...',
            onChanged: _scheduleSearch,
            onSubmitted: _load,
          ),
          const SizedBox(height: 8),
          if (_searching) ...[
            const LinearProgressIndicator(minHeight: 2),
            const SizedBox(height: 6),
          ],
          if (_error != null && !_searching)
            _retry()
          else if (_search == _loadedQuery)
            ..._results(theme),
        ],
      ),
    );
  }

  List<Widget> _results(ThemeData theme) {
    final months = (_data?['months'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final allAccounts = (_data?['accounts'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final summary = _data?['summary'] as Map<String, dynamic>? ?? {};

    // Фильтр ЛС
    List<Map<String, dynamic>> accounts;
    switch (_filter) {
      case 'paid':
        accounts = allAccounts.where((a) => a['is_paid'] == true).toList();
        break;
      case 'unpaid':
        accounts = allAccounts.where((a) => a['is_paid'] != true).toList();
        break;
      case 'chronic':
        accounts = allAccounts.where((a) => a['is_chronic'] == true).toList();
        break;
      default:
        accounts = allAccounts;
    }

    final totalAcc = summary['total_accounts'] as int? ?? 0;
    final paidAcc = summary['paid_accounts'] as int? ?? 0;
    final unpaidAcc = summary['unpaid_accounts'] as int? ?? 0;
    final chronicAcc = (summary['chronic_debtors_count'] as num?)?.toInt() ?? 0;
    final chronicShare = (summary['chronic_debt_share'] as num?)?.toDouble() ?? 0;
    final balAdj = (summary['balance_adjustment'] as num?)?.toDouble() ?? 0.0;
    final isOpen = summary['is_open_period'] == true;
    final overdueDebt = (summary['overdue_debt'] as num?)?.toDouble() ?? 0.0;
    final currDue = (summary['current_accrual_due'] as num?)?.toDouble() ?? 0.0;
    final courtCnt = (summary['court_ready_count'] as num?)?.toInt() ?? 0;
    final sidSum = (summary['sid_over_36m_sum'] as num?)?.toDouble() ?? 0.0;

    return [
          // Сводка
          IosGlassCard(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(14),
            child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      _stat('Всего ЛС', '$totalAcc', AppTheme.systemIndigo),
                      _stat('Платили', '$paidAcc', AppTheme.green(context)),
                      _stat('Без опл.', '$unpaidAcc', unpaidAcc > 0 ? AppTheme.red(context) : AppTheme.green(context)),
                      _stat('Охват', totalAcc > 0 ? '${(paidAcc / totalAcc * 100).toStringAsFixed(0)}%' : '—',
                          paidAcc >= totalAcc * 0.7 ? AppTheme.green(context) : AppTheme.orange(context)),
                    ],
                  ),
                  if (chronicAcc > 0) ...[
                    const SizedBox(height: 8),
                    Text(
                      'Хронический долг · $chronicAcc ЛС · ${chronicShare.toStringAsFixed(0)}% долга дома',
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.red(context)),
                    ),
                  ],
                  if (isOpen || balAdj.abs() > 0.005 || courtCnt > 0 || sidSum > 0.005) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      alignment: WrapAlignment.center,
                      children: [
                        if (isOpen)
                          IosStatusPill(
                            label: 'Открыт: просрочка ${fmtRub(overdueDebt)} · тек. ${fmtRub(currDue)}',
                            color: AppTheme.orange(context),
                          ),
                        if (balAdj.abs() > 0.005)
                          IosStatusPill(
                            label: 'Корр. сальдо: ${balAdj >= 0 ? "+" : "−"}${fmtRub(balAdj.abs())}',
                            color: Colors.deepPurple,
                          ),
                        if (courtCnt > 0)
                          IosStatusPill(
                            label: 'Под суд: $courtCnt ЛС',
                            color: AppTheme.systemIndigo,
                          ),
                        if (sidSum > 0.005)
                          IosStatusPill(
                            label: 'Риск СИД: ${fmtRub(sidSum)}',
                            color: AppTheme.red(context),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
          ),
          const SizedBox(height: 12),

          // Помесячная динамика дома
          if (months.isNotEmpty) ...[
            Text('📊 Помесячная динамика дома', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            SizedBox(
              height: 118,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                itemCount: months.length,
                itemBuilder: (_, i) {
                  final m = months[i];
                  final mTotal = m['total_accounts'] as int? ?? (m['count'] as int? ?? 0);
                  final mPaid = m['paid_accounts'] as int? ?? 0;
                  final mColl = (m['collection_current'] as num?)?.toDouble() ??
                      (m['collection_percent'] as num?)?.toDouble() ?? 0;
                  final mCash = (m['cashflow_ratio'] as num?)?.toDouble() ?? mColl;
                  final collColor = mColl >= 80 ? AppTheme.green(context) : mColl >= 50 ? AppTheme.orange(context) : AppTheme.red(context);

                  return IosGlassCard(
                    margin: const EdgeInsets.only(right: 8),
                    padding: const EdgeInsets.all(10),
                    child: SizedBox(
                      width: 142,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(m['period_label'] ?? _formatPeriod(m['period']),
                              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12)),
                          const Spacer(),
                          Text('Платили: $mPaid/$mTotal ЛС', style: const TextStyle(fontSize: 10.5)),
                          if (mCash > 100.5)
                            Text('Приток: ${mCash.toStringAsFixed(0)}%',
                                style: const TextStyle(fontSize: 10, color: AppTheme.systemIndigo)),
                          const SizedBox(height: 4),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(3),
                            child: LinearProgressIndicator(
                              value: (mColl / 100).clamp(0.0, 1.0),
                              backgroundColor: theme.colorScheme.onSurface.withAlpha(18),
                              color: collColor,
                              minHeight: 6,
                            ),
                          ),
                          Text('Тек. сбор ${mColl.toStringAsFixed(0)}%',
                              style: TextStyle(fontSize: 10, color: collColor, fontWeight: FontWeight.bold)),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 16),
          ],

          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'all', label: Text('Все', style: TextStyle(fontSize: 11))),
              ButtonSegment(value: 'paid', label: Text('Опл', style: TextStyle(fontSize: 11))),
              ButtonSegment(value: 'unpaid', label: Text('Долг', style: TextStyle(fontSize: 11))),
              ButtonSegment(value: 'chronic', label: Text('Хрон.', style: TextStyle(fontSize: 11))),
            ],
            selected: {_filter},
            onSelectionChanged: (v) => setState(() => _filter = v.first),
            style: ButtonStyle(
              visualDensity: VisualDensity.compact,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
          const SizedBox(height: 8),

          // Список ЛС
          Text('📋 Лицевые счета (${accounts.length})',
              style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          ...accounts.map((a) {
            final isPaid = a['is_paid'] == true;
            final debt = (a['total_debt'] as num?)?.toDouble() ?? 0;
            final paid = (a['total_paid'] as num?)?.toDouble() ?? 0;
            final charged = (a['total_charged'] as num?)?.toDouble() ?? 0;
            final unpaidMonths = (a['unpaid_streak'] as num?)?.toInt() ??
                (a['unpaid_months'] as num?)?.toInt() ?? 0;
            final neverPaid = a['never_paid'] == true;
            final debtMonths = (a['debt_in_months'] as num?)?.toDouble() ?? 0;
            final partial = !isPaid && paid > 0;

            final Color statusColor;
            if (isPaid && debt <= 0.01) {
              statusColor = AppTheme.green(context);
            } else if (isPaid || partial) {
              statusColor = AppTheme.accent(context);
            } else if (neverPaid || unpaidMonths >= 6) {
              statusColor = AppTheme.red(context);
            } else {
              statusColor = AppTheme.orange(context);
            }

            final oldestLabel = a['oldest_unpaid_label']?.toString();
            final sidDebt = (a['sid_over_36m_debt'] as num?)?.toDouble() ?? 0;
            final courtReady = a['court_order_ready'] == true;
            final rawDocId = a['last_doc_id'] ?? a['doc_id'];
            final docId = rawDocId is int ? rawDocId : int.tryParse('${rawDocId ?? ''}');

            return IosGlassCard(
              margin: const EdgeInsets.only(bottom: 4),
              padding: EdgeInsets.zero,
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: docId != null && docId > 0
                    ? () => Navigator.push(
                          context,
                          MaterialPageRoute(builder: (_) => CashierDetailScreen(docId: docId)),
                        )
                    : null,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            isPaid && debt <= 0.01
                                ? Icons.check_circle
                                : (isPaid || partial ? Icons.timelapse : Icons.cancel),
                            size: 16,
                            color: statusColor,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(a['fio'] ?? '—', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                          ),
                          if (a['account_number'] != null)
                            Text(a['account_number'], style: TextStyle(fontSize: 11, color: theme.colorScheme.onSurfaceVariant)),
                          if (docId != null && docId > 0)
                            const Padding(
                              padding: EdgeInsets.only(left: 4),
                              child: Icon(Icons.chevron_right, size: 16, color: Colors.grey),
                            ),
                        ],
                      ),
                      if (a['address'] != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 2, left: 22),
                          child: Text(a['address'], style: TextStyle(fontSize: 11, color: theme.colorScheme.onSurfaceVariant)),
                        ),
                      const SizedBox(height: 6),
                      Padding(
                        padding: const EdgeInsets.only(left: 22),
                        child: Wrap(
                          spacing: 10,
                          runSpacing: 4,
                          children: [
                            Text('Нач: ${fmtRub(charged)}', style: TextStyle(fontSize: 11, color: AppTheme.accent(context))),
                            Text('Опл: ${fmtRub(paid)}', style: TextStyle(fontSize: 11, color: AppTheme.green(context))),
                            Text('Долг: ${fmtRub(debt)}',
                                style: TextStyle(fontSize: 11, color: debt > 0 ? AppTheme.red(context) : AppTheme.green(context), fontWeight: FontWeight.w600)),
                            if (partial)
                              Text('Частичная оплата', style: TextStyle(fontSize: 10, color: AppTheme.accent(context)))
                            else if (!isPaid && neverPaid)
                              Text('Никогда не платил', style: TextStyle(fontSize: 10, color: AppTheme.red(context), fontWeight: FontWeight.w700))
                            else if (!isPaid && unpaidMonths > 0)
                              Text('Недоплата $unpaidMonths мес.', style: TextStyle(fontSize: 10, color: AppTheme.red(context), fontWeight: FontWeight.w600)),
                            if (oldestLabel != null && oldestLabel != '—')
                              Text('с $oldestLabel', style: const TextStyle(fontSize: 10, color: Colors.blueGrey)),
                            if (courtReady)
                              const Text('Суд. приказ', style: TextStyle(fontSize: 10, color: AppTheme.systemIndigo, fontWeight: FontWeight.w700)),
                            if (sidDebt > 0.005)
                              Text('СИД: ${fmtRub(sidDebt)}', style: TextStyle(fontSize: 10, color: AppTheme.red(context), fontWeight: FontWeight.w700)),
                            if (debtMonths > 0.1 && (oldestLabel == null || oldestLabel == '—'))
                              Text('≈${debtMonths.toStringAsFixed(1)} мес.', style: const TextStyle(fontSize: 10, color: Colors.blueGrey)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }),
    ];
  }

  Widget _stat(String label, String value, Color color) {
    return Column(
      children: [
        Text(value, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: color)),
        const SizedBox(height: 2),
        Text(label, style: TextStyle(fontSize: 10, color: color.withAlpha(180))),
      ],
    );
  }
}

class _ReportItem {
  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final String type;

  const _ReportItem({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.type,
  });
}
