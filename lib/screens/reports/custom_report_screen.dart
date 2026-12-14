import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../services/base_api_service.dart';
import '../../services/file_export_helper.dart';
import '../../widgets/ios_ui.dart';
import '../../utils/app_theme.dart';
import '../../utils/realtime_screen_mixin.dart';
import '../cashier_detail/cashier_detail_screen.dart';
import 'reports.dart';
import 'report_scope.dart';
import 'report_presets.dart';
import 'report_sections/report_sections.dart';

/// ═══════════════════════════════════════════════════════════════════════
/// Конструктор аналитических отчётов
/// ═══════════════════════════════════════════════════════════════════════

class CustomReportScreen extends ConsumerStatefulWidget {
  const CustomReportScreen({super.key});

  @override
  ConsumerState<CustomReportScreen> createState() => _CustomReportScreenState();
}

class _CustomReportScreenState extends ConsumerState<CustomReportScreen>
    with TickerProviderStateMixin, ReportFetchers, RealtimeScreenMixin<CustomReportScreen> {
  // ── Конфигурация ──
  final Map<String, bool> _sections = defaultSections();

  List<String> _sectionOrder = [
    'summary',
    'collection_summary',
    'monthly_dynamics',
    'payment_trend',
    'debt_aging',
    'debt_distribution',
    'top_houses',
    'location_comparison',
    'by_services',
    'recalc_analysis',
    'top_debtors',
    'best_payers',
    'last_payments',
    'overpayments',
    'cashier_shift',
    'payment_structure',
    'cashier_performance',
    'payments_register',
  ];

  // Периоды
  List<String> _allPeriods = [];
  Map<String, Map<String, dynamic>> _periodMeta = {};
  String? _defaultClosedPeriod;
  String? _periodFrom;
  String? _periodTo;
  bool _loadingPeriods = true;

  // Дом
  ReportScope _scope = const ReportScope();
  bool _byPaymentDate = false;
  int _inlineSeq = 0;
  String? _pendingSource;

  // Параметры
  int _topN = 10;
  double _debtThreshold = 0;
  String _paymentSource = 'all'; // all | cashier | xls
  double _courtMinDebt = 5000;
  int _courtMinMonths = 3;
  bool _onlyOverdue = true;

  // Результат
  bool _showResult = false;
  bool _isGenerating = false;
  bool _liveRefreshing = false;
  bool _livePending = false;
  int _periodsRequest = 0;
  double _progress = 0;
  String _progressLabel = '';
  Map<String, dynamic> _reportResult = {};
  String? _error;
  bool _isExporting = false;

  // Поиск в результатах
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';

  // Анимация
  late AnimationController _fadeController;
  late Animation<double> _fadeAnimation;
  late AnimationController _pulseController;

  // ── Mixin getters ──
  @override String? get periodFrom => _periodFrom;
  @override String? get periodTo => _periodTo;
  @override int? get selectedLocationId => _scope.locationId;
  @override int? get boilerHouseId => _scope.boilerHouseId;
  @override String get offBalance => _scope.offBalance;
  @override bool get byPaymentDate => _byPaymentDate;
  @override int get topN => _topN;
  @override double get debtThreshold => _debtThreshold;
  @override String get paymentSource => _paymentSource;
  @override double get courtMinDebt => _courtMinDebt;
  @override int get courtMinMonths => _courtMinMonths;
  @override bool get onlyOverdue => _onlyOverdue;
  @override Map<String, dynamic> get reportResult => _reportResult;

  Set<String> get _selectedSectionSet =>
      _sectionOrder.where((key) => _sections[key] == true).toSet();

  bool get _hasLegalSectionsSelected =>
      _sections['top_debtors'] == true || _sections['debt_aging'] == true ||
      _sections['summary'] == true || _sections['collection_summary'] == true;

  bool _isPeriodOpen(String? p) => p != null && _periodMeta[p]?['is_closed'] == false;

  String get _paymentSourceLabel => switch (_paymentSource) {
    'cashier' => 'Только касса',
    'xls' => 'Только реестр XLS',
    _ => 'Все (Касса + XLS)',
  };

  @override
  void initState() {
    super.initState();
    _fadeController = AnimationController(vsync: this, duration: const Duration(milliseconds: 600));
    _fadeAnimation = CurvedAnimation(parent: _fadeController, curve: Curves.easeOut);
    _pulseController = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200));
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
        'gis_pd_penalty',
        'gis_pd_debt',
        'billing_period',
        'receipt_reconcile',
        'legal_case',
        'boiler_house',
        'payment_promise',
        'debt_notice',
        'account',
        'saved_location',
      },
      readsFromServer: true,
      onEvents: (events) {
        if (events.any((e) => e.matchesEntity('payment_document') ||
            e.matchesEntity('tariff') || e.matchesEntity('billing_period'))) {
          _loadPeriods();
        }
        if (_showResult || _isGenerating) {
          _livePending = true;
          _refreshResult();
        }
      },
    );
  }

  @override
  void dispose() {
    _fadeController.dispose();
    _pulseController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _refreshResult() async {
    if (!_livePending || !_showResult || _isExporting || _liveRefreshing ||
        _pendingSource != null || _isGenerating) {
      return;
    }
    _livePending = false;
    _liveRefreshing = true;
    final generation = _inlineSeq;
    final latest = _ReportRefresh(this);
    try {
      final dio = ref.read(dioProvider);
      bool isCurrent() => mounted && generation == _inlineSeq && _showResult;
      await latest.fetchSectionBatch(dio, _selectedSectionSet, isCurrent: isCurrent);
      if (!isCurrent()) return;
      // Сводка, детализация и экспорт всегда читают один снимок отчёта.
      setState(() {
        _reportResult = latest.reportResult;
        _error = null;
      });
    } catch (error) {
      if (mounted && generation == _inlineSeq && _showResult) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось обновить отчёт. $error')),
        );
      }
    } finally {
      _liveRefreshing = false;
      if (mounted && _livePending) _refreshResult();
    }
  }

  Future<void> _loadPeriods() async {
    final request = ++_periodsRequest;
    try {
      final dio = ref.read(dioProvider);
      List<String> periods = [];
      final metaMap = <String, Map<String, dynamic>>{};
      String? smartDefaultTo;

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
        final bpMaps = <Map<String, dynamic>>[];
        for (final raw in rawList.whereType<Map>()) {
          final m = Map<String, dynamic>.from(raw);
          // Контракт #10: читаем `period` ?? `period_date`.
          final pd = (m['period'] ?? m['period_date'])?.toString();
          if (pd != null && pd.isNotEmpty) {
            m['period'] = pd;
            m['period_date'] = pd;
            periods.add(pd);
            metaMap[pd] = m;
            bpMaps.add(m);
          }
        }
        smartDefaultTo = pickDefaultReportPeriod(bpMaps);
      } catch (_) {}

      if (!mounted || request != _periodsRequest) return;
      if (periods.isEmpty) {
        final resp = await dio.get(
          '/payment-documents/periods',
          queryParameters: {'include_backfill': false, 'off_balance': 'all'},
        );
        final data = resp.data;
        if (data is List) {
          periods = data.map((e) => e.toString()).toList();
        }
      }

      if (!mounted || request != _periodsRequest) return;
      setState(() {
        _allPeriods = periods;
        _periodMeta = metaMap;
        if (periods.isNotEmpty) {
          final endPeriod = smartDefaultTo ?? periods.first;
          _defaultClosedPeriod = endPeriod;
          final endIdx = periods.indexOf(endPeriod);
          final safeEndIdx = endIdx >= 0 ? endIdx : 0;
          // Дефолтный диапазон — до 12 последних закрытых месяцев (не вся история!).
          final startIdx = (safeEndIdx + 11) < periods.length
              ? safeEndIdx + 11
              : periods.length - 1;
          _periodTo ??= periods[safeEndIdx];
          _periodFrom ??= periods[startIdx];
        }
      });
    } catch (e) {
      debugPrint('❌ Ошибка загрузки периодов: $e');
    }
    if (mounted && request == _periodsRequest) {
      setState(() => _loadingPeriods = false);
    }
  }

  int get _selectedCount => _sections.values.where((v) => v).length;

  // ═══════════════════════════════════════════════════════════════════════
  // BUILD
  // ═══════════════════════════════════════════════════════════════════════

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Scaffold(
      appBar: AppBar(
        title: Text(_showResult ? 'Аналитический отчёт' : 'Конструктор отчётов'),
        leading: _showResult
            ? IconButton(
                icon: const Icon(Icons.arrow_back),
                onPressed: () => setState(() {
                  ++_inlineSeq;
                  _pendingSource = null;
                  _showResult = false;
                  _livePending = false;
                  _fadeController.reset();
                  _searchQuery = '';
                  _searchController.clear();
                }),
              )
            : null,
        actions: [
          IosCircleIconButton(
            icon: Icons.help_outline_rounded,
            tooltip: 'Как читать отчёты',
            onPressed: () => showFinanceGlossarySheet(context),
          ),
          if (_showResult && !_isExporting && !_isGenerating && _pendingSource == null && _error == null) ...[
            const SizedBox(width: 6),
            IosCircleIconButton(
              icon: Icons.picture_as_pdf,
              tooltip: 'Экспорт PDF',
              onPressed: () => _export('pdf'),
            ),
            const SizedBox(width: 6),
            IosCircleIconButton(
              icon: Icons.grid_on_rounded,
              tooltip: 'Экспорт Excel (.xlsx)',
              onPressed: () => _export('xlsx'),
            ),
            const SizedBox(width: 6),
            IosCircleIconButton(
              icon: Icons.table_chart_outlined,
              tooltip: 'Экспорт CSV',
              onPressed: () => _export('csv'),
            ),
            const SizedBox(width: 6),
            IosCircleIconButton(
              icon: Icons.refresh,
              tooltip: 'Пересоздать',
              onPressed: _generateReport,
            ),
          ],
          if (_isExporting || _pendingSource != null) ...[
            const SizedBox(width: 6),
            const Padding(
              padding: EdgeInsets.all(8),
              child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
            ),
          ],
          const SizedBox(width: 12),
        ],
      ),
      body: _isGenerating
          ? _buildGeneratingView(theme, isDark)
          : _showResult
              ? _buildReportView(theme, isDark)
              : _buildConfigurator(theme, isDark),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════
  // КОНФИГУРАТОР
  // ═══════════════════════════════════════════════════════════════════════

  Widget _buildConfigurator(ThemeData theme, bool isDark) {
    return Column(
      children: [
        // Хедер с градиентом
        Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft, end: Alignment.bottomRight,
              colors: isDark
                  ? [const Color(0xFF1A1A2E), const Color(0xFF16213E)]
                  : [const Color(0xFF667EEA), const Color(0xFF764BA2)],
            ),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.white.withAlpha(25),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Icon(Icons.auto_graph, color: Colors.white, size: 24),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Собери свой отчёт',
                        style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 2),
                    Text('Выбери данные, период и параметры',
                        style: TextStyle(color: Colors.white.withAlpha(180), fontSize: 13)),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.white.withAlpha(30),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: Colors.white.withAlpha(40)),
                ),
                child: Text('$_selectedCount секц.',
                    style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600)),
              ),
            ],
          ),
        ),

        // Контент
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              // ─── Пресеты ───
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      // Пресеты берутся из reportPresets: раньше список был
                      // продублирован здесь, и добавление секции в модель
                      // не попадало в кнопки.
                      for (final entry in reportPresets.entries) ...[
                        _presetChip(
                          theme,
                          isDark,
                          entry.key.characters.first,
                          entry.key.substring(entry.key.indexOf(' ') + 1),
                          entry.value['keys'] ?? const [],
                        ),
                        const SizedBox(width: 8),
                      ],
                      _presetChip(theme, isDark, '✅', 'Все', _sections.keys.toList()),
                      const SizedBox(width: 8),
                      _presetChip(theme, isDark, '❌', 'Сброс', []),
                    ],
                  ),
                ),
              ),

              ReportPresetBar(
                config: _presetConfig,
                onApply: _applyPreset,
                canSave: _selectedCount > 0 && !_loadingPeriods,
              ),

              // ─── Секции (сгруппированные) ───
              _buildConfigCard(theme, isDark,
                icon: Icons.checklist_rtl,
                title: 'Секции отчёта',
                subtitle: '$_selectedCount из ${_sections.length} выбрано  •  ~${_estimateTime()}с',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_selectedCount > 1)
                      TextButton.icon(
                        onPressed: _orderSections,
                        icon: const Icon(Icons.swap_vert),
                        label: const Text('Порядок секций'),
                      ),
                    // Группы — из sectionGroups, чтобы новая секция
                    // появлялась в списке сама, без правки экрана.
                    for (final group in sectionGroups.entries) ...[
                      _groupTitle(theme, group.key),
                      ...sectionDefinitions
                          .where((s) => group.value.contains(s.key))
                          .map((s) => _sectionCheckbox(theme, isDark, s)),
                      const SizedBox(height: 8),
                    ],
                  ],
                ),
              ),

              const SizedBox(height: 16),

              // ─── Период ───
              _buildConfigCard(theme, isDark,
                icon: Icons.date_range,
                title: 'Период',
                subtitle: _loadingPeriods
                    ? 'Загрузка...'
                    : '${formatPeriod(_periodFrom)} — ${formatPeriod(_periodTo)}'
                        '${_isPeriodOpen(_periodTo) ? ' • включает открытый месяц' : ''}',
                child: _loadingPeriods
                    ? const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(child: _periodSelector(theme, isDark, 'От', _periodFrom, (v) {
                                setState(() {
                                  _periodFrom = v;
                                  if (_periodTo != null && v.compareTo(_periodTo!) > 0) {
                                    _periodTo = v;
                                  }
                                });
                              })),
                              const SizedBox(width: 12),
                              Expanded(child: _periodSelector(theme, isDark, 'До', _periodTo, (v) {
                                setState(() {
                                  _periodTo = v;
                                  if (_periodFrom != null && _periodFrom!.compareTo(v) > 0) {
                                    _periodFrom = v;
                                  }
                                });
                              })),
                            ],
                          ),
                          if (_isPeriodOpen(_periodTo)) ...[
                            const SizedBox(height: 6),
                            IosStatusPill(
                              label: 'Конечный период ${formatPeriod(_periodTo)} — Открыт',
                              color: AppTheme.orange(context),
                              icon: Icons.schedule_rounded,
                            ),
                          ],
                          const SizedBox(height: 8),
                          SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                _periodPreset(theme, isDark, 'Последний', () => _applyPeriodPreset(1)),
                                _periodPreset(theme, isDark, 'Последние 3', () => _applyPeriodPreset(3)),
                                _periodPreset(theme, isDark, 'Полгода', () => _applyPeriodPreset(6)),
                                _periodPreset(theme, isDark, 'Год', () => _applyPeriodPreset(12)),
                                _periodPreset(theme, isDark, 'Все', () {
                                  if (_allPeriods.isNotEmpty) {
                                    setState(() {
                                      _periodFrom = _allPeriods.last;
                                      _periodTo = _allPeriods.first;
                                    });
                                  }
                                }),
                              ],
                            ),
                          ),
                        ],
                      ),
              ),

              const SizedBox(height: 16),

              _buildConfigCard(theme, isDark,
                icon: Icons.home_outlined,
                title: 'Объект и баланс',
                subtitle: _scope.label,
                child: ReportScopePicker(value: _scope, onChanged: (value) => setState(() => _scope = value)),
              ),

              // ─── Параметры ───
              _buildConfigCard(theme, isDark,
                icon: Icons.tune,
                title: 'Параметры',
                subtitle: 'Топ-$_topN • Порог ${_debtThreshold.toStringAsFixed(0)}₽ • $_paymentSourceLabel'
                    '${_hasLegalSectionsSelected ? ' • Суд ≥${_courtMinDebt.round()}₽/$_courtMinMonthsм' : ''}',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        SizedBox(width: 100, child: Text('Топ-N:', style: TextStyle(fontSize: 13, color: theme.colorScheme.onSurfaceVariant))),
                        Expanded(
                          child: Slider(
                            value: _topN.clamp(3, 50).toDouble(),
                            min: 3, max: 50, divisions: 47,
                            label: '$_topN',
                            onChanged: (v) => setState(() => _topN = v.round()),
                          ),
                        ),
                        GestureDetector(
                          onTap: _showTopNInput,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(8),
                              color: theme.colorScheme.primary.withAlpha(20),
                              border: Border.all(color: theme.colorScheme.primary.withAlpha(60)),
                            ),
                            child: Text('$_topN', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: theme.colorScheme.primary)),
                          ),
                        ),
                      ],
                    ),
                    Row(
                      children: [
                        SizedBox(width: 100, child: Text('Порог долга:', style: TextStyle(fontSize: 13, color: theme.colorScheme.onSurfaceVariant))),
                        Expanded(
                          child: Slider(
                            value: _debtThreshold,
                            min: 0, max: 10000, divisions: 100,
                            label: '${_debtThreshold.toStringAsFixed(0)}₽',
                            onChanged: (v) => setState(() => _debtThreshold = v),
                          ),
                        ),
                        SizedBox(
                          width: 60,
                          child: Text('${_debtThreshold.toStringAsFixed(0)}₽', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700), textAlign: TextAlign.center),
                        ),
                      ],
                    ),
                    if (_hasLegalSectionsSelected) ...[
                      const SizedBox(height: 8),
                      Divider(height: 1, color: AppTheme.glassBorder(context)),
                      const SizedBox(height: 8),
                      Text(
                        'Пороги судебного приказа (Юристу / Долги):',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: theme.colorScheme.onSurfaceVariant),
                      ),
                      Row(
                        children: [
                          SizedBox(width: 100, child: Text('Мин. долг:', style: TextStyle(fontSize: 12.5, color: theme.colorScheme.onSurfaceVariant))),
                          Expanded(
                            child: Slider(
                              value: _courtMinDebt.clamp(1000, 50000),
                              min: 1000,
                              max: 50000,
                              divisions: 49,
                              label: '${_courtMinDebt.round()} ₽',
                              onChanged: (v) => setState(() => _courtMinDebt = v.roundToDouble()),
                            ),
                          ),
                          SizedBox(
                            width: 72,
                            child: Text(
                              '${_courtMinDebt.round()} ₽',
                              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ],
                      ),
                      Row(
                        children: [
                          SizedBox(width: 100, child: Text('Мин. срок:', style: TextStyle(fontSize: 12.5, color: theme.colorScheme.onSurfaceVariant))),
                          Expanded(
                            child: Slider(
                              value: _courtMinMonths.clamp(1, 12).toDouble(),
                              min: 1,
                              max: 12,
                              divisions: 11,
                              label: '$_courtMinMonths мес.',
                              onChanged: (v) => setState(() => _courtMinMonths = v.round()),
                            ),
                          ),
                          SizedBox(
                            width: 72,
                            child: Text(
                              '$_courtMinMonths мес.',
                              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ],
                      ),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        value: _onlyOverdue,
                        onChanged: (v) => setState(() => _onlyOverdue = v),
                        title: const Text('Только просроченный долг', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                        subtitle: Text(
                          'В открытом месяце исключать текущее начисление без просрочки',
                          style: TextStyle(fontSize: 10.5, color: theme.colorScheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    const Text('Платежи', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 6),
                    SizedBox(
                      width: double.infinity,
                      child: SegmentedButton<bool>(
                        showSelectedIcon: false,
                        segments: const [
                          ButtonSegment(value: false, label: Text('По расчётному периоду ПД', textAlign: TextAlign.center, style: TextStyle(fontSize: 12))),
                          ButtonSegment(value: true, label: Text('По дате оплаты', textAlign: TextAlign.center, style: TextStyle(fontSize: 12))),
                        ],
                        selected: {_byPaymentDate},
                        onSelectionChanged: (value) => setState(() => _byPaymentDate = value.single),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Источник поступлений',
                      style: TextStyle(fontSize: 12, color: theme.colorScheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 6),
                    SizedBox(
                      width: double.infinity,
                      child: SegmentedButton<String>(
                        segments: const [
                          ButtonSegment(value: 'all', label: Text('Касса + XLS', style: TextStyle(fontSize: 11))),
                          ButtonSegment(value: 'cashier', label: Text('Касса', style: TextStyle(fontSize: 11))),
                          ButtonSegment(value: 'xls', label: Text('XLS / банк', style: TextStyle(fontSize: 11))),
                        ],
                        selected: {_paymentSource},
                        onSelectionChanged: (v) => setState(() => _paymentSource = v.first),
                        style: ButtonStyle(
                          visualDensity: VisualDensity.compact,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 24),

              // ─── Кнопка генерации ───
              SizedBox(
                width: double.infinity,
                height: 56,
                child: FilledButton.icon(
                  onPressed: _selectedCount > 0 && !_loadingPeriods ? _generateReport : null,
                  icon: const Icon(Icons.rocket_launch, size: 20),
                  label: Text('Сгенерировать отчёт ($_selectedCount секц.)',
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                  style: FilledButton.styleFrom(
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    backgroundColor: isDark ? const Color(0xFF667EEA) : const Color(0xFF764BA2),
                  ),
                ),
              ),

              const SizedBox(height: 40),
            ],
          ),
        ),
      ],
    );
  }

  // ═══════════════════════════════════════════════════════════════════════
  // КОНФИГУРАТОР — виджеты-хелперы
  // ═══════════════════════════════════════════════════════════════════════

  Widget _sectionCheckbox(ThemeData theme, bool isDark, SectionDef s) {
    final isChecked = _sections[s.key] ?? false;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      margin: const EdgeInsets.only(bottom: 4),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: isChecked ? s.color.withAlpha(isDark ? 25 : 15) : Colors.transparent,
        border: Border.all(color: isChecked ? s.color.withAlpha(80) : Colors.transparent, width: 1),
      ),
      child: SwitchListTile.adaptive(
        value: isChecked,
        onChanged: (v) => setState(() => _sections[s.key] = v),
        secondary: IosSquircleIcon(
          icon: s.icon,
          color: s.color,
          size: 36,
          iconSize: 20,
        ),
        title: Text(s.title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
        subtitle: Text(s.subtitle, style: TextStyle(fontSize: 11, color: theme.colorScheme.onSurfaceVariant)),
        dense: true,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }

  Widget _presetChip(ThemeData theme, bool isDark, String emoji, String label, List<String> keys) {
    return ActionChip(
      avatar: Text(emoji, style: const TextStyle(fontSize: 14)),
      label: Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
      backgroundColor: isDark ? theme.colorScheme.surface : Colors.white,
      side: BorderSide(color: theme.dividerColor.withAlpha(60)),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      onPressed: () {
        setState(() {
          for (final k in _sections.keys) {
            _sections[k] = keys.contains(k);
          }
          if (label == 'Кассиру' || label == 'Контроль кассы') {
            _paymentSource = 'cashier';
          } else if (label == 'Бухгалтеру' || label == 'Директору' || label == 'Все') {
            _paymentSource = 'all';
          }
        });
      },
    );
  }

  Widget _groupTitle(ThemeData theme, String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, top: 4, bottom: 4),
      child: Text(title, style: TextStyle(
        fontSize: 12, fontWeight: FontWeight.w700,
        color: theme.colorScheme.onSurfaceVariant,
        letterSpacing: 0.5,
      )),
    );
  }

  String _estimateTime() {
    final networkSections = _sections.entries
        .where((e) => e.value && !derivedSections.contains(e.key))
        .length;
    return '${(networkSections * 0.5).ceil()}';
  }

  Widget _buildConfigCard(ThemeData theme, bool isDark, {
    required IconData icon, required String title, required String subtitle,
    required Widget child,
  }) {
    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 16),
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
            child: Row(
              children: [
                Icon(icon, size: 18, color: theme.colorScheme.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                      Text(subtitle, style: TextStyle(fontSize: 11, color: theme.colorScheme.onSurfaceVariant)),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: AppTheme.glassBorder(context)),
          Padding(padding: const EdgeInsets.all(12), child: child),
        ],
      ),
    );
  }

  void _applyPeriodPreset(int monthsCount) {
    if (_allPeriods.isEmpty) return;
    final anchor = _defaultClosedPeriod ?? _allPeriods.first;
    final endIdx = _allPeriods.indexOf(anchor);
    final safeEndIdx = endIdx >= 0 ? endIdx : 0;
    final startIdx = (safeEndIdx + monthsCount - 1) < _allPeriods.length
        ? safeEndIdx + monthsCount - 1
        : _allPeriods.length - 1;
    setState(() {
      _periodTo = _allPeriods[safeEndIdx];
      _periodFrom = _allPeriods[startIdx];
    });
  }

  void _showTopNInput() {
    final controller = TextEditingController(text: '$_topN');
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Количество записей (1–200)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        content: TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'От 1 до 200 (напр. 50)',
            prefixIcon: Icon(Icons.format_list_numbered),
          ),
          onSubmitted: (v) {
            final n = int.tryParse(v);
            if (n != null && n >= 1) {
              setState(() => _topN = n.clamp(1, 200));
              Navigator.pop(ctx);
            }
          },
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
          FilledButton(
            onPressed: () {
              final n = int.tryParse(controller.text);
              if (n != null && n >= 1) {
                setState(() => _topN = n.clamp(1, 200));
                Navigator.pop(ctx);
              }
            },
            child: const Text('Применить'),
          ),
        ],
      ),
    );
  }

  Widget _periodSelector(ThemeData theme, bool isDark, String label, String? value, void Function(String) onChanged) {
    return InkWell(
      borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius),
      onTap: () => _showPeriodPicker(value, onChanged),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          isDense: true,
          prefixIcon: const Icon(Icons.calendar_month, size: 18),
        ),
        child: Text(formatPeriod(value), style: const TextStyle(fontSize: 13)),
      ),
    );
  }

  Widget _periodPreset(ThemeData theme, bool isDark, String label, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ActionChip(
        label: Text(label, style: const TextStyle(fontSize: 11)),
        onPressed: onTap,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        backgroundColor: isDark ? theme.colorScheme.surfaceContainerHigh : Colors.grey.shade100,
      ),
    );
  }

  void _showPeriodPicker(String? current, void Function(String) onChanged) {
    if (_allPeriods.isEmpty) return;
    showModalBottomSheet(
      context: context,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius)),
      ),
      builder: (ctx) => SizedBox(
        height: 400,
        child: Column(
          children: [
            IosSheetHeader(
              title: 'Выбор периода',
              icon: Icons.calendar_month,
              onClose: () => Navigator.pop(ctx),
            ),
            Expanded(
              child: ListView.builder(
                itemCount: _allPeriods.length,
                itemBuilder: (_, i) {
                  final p = _allPeriods[i];
                  final isSelected = p == current;
                  final meta = _periodMeta[p];
                  final isOpen = meta != null && meta['is_closed'] == false;
                  return ListTile(
                    leading: Icon(
                      isSelected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                      color: isSelected ? Theme.of(context).colorScheme.primary : null, size: 20,
                    ),
                    title: Text(formatPeriod(p), style: TextStyle(fontWeight: isSelected ? FontWeight.w700 : FontWeight.normal)),
                    trailing: meta != null
                        ? IosStatusPill(
                            label: isOpen ? 'Открыт' : 'Закрыт',
                            color: isOpen ? AppTheme.orange(ctx) : AppTheme.green(ctx),
                          )
                        : null,
                    dense: true,
                    onTap: () { onChanged(p); Navigator.pop(ctx); },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════
  String get _dateBasisLabel => _byPaymentDate ? 'По дате оплаты' : 'По расчётному периоду ПД';

  Map<String, dynamic> get _presetConfig => {
    'sections': _selectedSectionSet.toList(),
    'period_from': _periodFrom,
    'period_to': _periodTo,
    ..._scope.toJson(),
    'top_n': _topN,
    'min_debt': _debtThreshold,
    'court_min_debt': _courtMinDebt,
    'court_min_months': _courtMinMonths,
    'only_overdue': _onlyOverdue,
    'source': _paymentSource,
    'date_basis': _byPaymentDate ? 'payment_date' : 'billing_period',
  };

  void _applyPreset(Map<String, dynamic> config) {
    try {
      final keys = (config['sections'] as List).whereType<String>().where(_sections.containsKey).toSet();
      final scope = ReportScope.fromJson(config);
      final from = config['period_from'] as String?;
      final to = config['period_to'] as String?;
      if (keys.isEmpty || (from != null && to != null && from.compareTo(to) > 0) ||
          (from != null && DateTime.tryParse(from) == null) ||
          (to != null && DateTime.tryParse(to) == null)) {
        throw const FormatException();
      }
      num number(String key, num fallback) => (config[key] as num?) ?? fallback;
      final top = number('top_n', 10).toInt().clamp(1, 200);
      final threshold = number('min_debt', 0).clamp(0, 10000).toDouble();
      final debt = number('court_min_debt', 5000).clamp(1000, 50000).toDouble();
      final months = number('court_min_months', 3).toInt().clamp(1, 12);
      final src = config['source'];
      setState(() {
        _sectionOrder = [...keys, ..._sectionOrder.where((k) => !keys.contains(k))];
        _sections.updateAll((key, _) => keys.contains(key));
        _scope = scope;
        _periodFrom = from ?? _periodFrom;
        _periodTo = to ?? _periodTo;
        _topN = top;
        _debtThreshold = threshold;
        _courtMinDebt = debt;
        _courtMinMonths = months;
        _onlyOverdue = config['only_overdue'] != false;
        _paymentSource = const {'cashier', 'xls'}.contains(src) ? src as String : 'all';
        _byPaymentDate = config['date_basis'] == 'payment_date';
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Настройки шаблона применены.')));
    } catch (_) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Не удалось прочитать настройки шаблона.')));
    }
  }

  Future<void> _orderSections() async {
    final keys = _selectedSectionSet.toList();
    final titles = {for (final item in sectionDefinitions) item.key: item.title};
    final ordered = await showModalBottomSheet<List<String>>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (context) => StatefulBuilder(builder: (context, update) {
        void shift(int index, int step) {
          update(() => keys.insert(index + step, keys.removeAt(index)));
        }
        return SizedBox(
          height: MediaQuery.sizeOf(context).height * .75,
          child: Column(children: [
            IosSheetHeader(
              title: 'Порядок секций',
              icon: Icons.sort,
              onClose: () => Navigator.pop(context),
            ),
            Expanded(child: ListView.builder(
              itemCount: keys.length,
              itemBuilder: (_, index) => ListTile(
                leading: Text('${index + 1}'),
                title: Text(titles[keys[index]]!),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Выше',
                      icon: const Icon(Icons.arrow_upward),
                      onPressed: index == 0 ? null : () => shift(index, -1),
                    ),
                    IconButton(
                      tooltip: 'Ниже',
                      icon: const Icon(Icons.arrow_downward),
                      onPressed: index == keys.length - 1 ? null : () => shift(index, 1),
                    ),
                  ],
                ),
              ),
            )),
            SafeArea(
              child: FilledButton(
                onPressed: () => Navigator.pop(context, keys),
                child: const Text('Применить порядок'),
              ),
            ),
          ]),
        );
      }),
    );
    if (ordered != null && mounted) {
      setState(() => _sectionOrder = [...ordered, ..._sectionOrder.where((k) => !ordered.contains(k))]);
    }
  }

  // ГЕНЕРАЦИЯ ОТЧЁТА
  // ═══════════════════════════════════════════════════════════════════════

  Future<void> _generateReport() async {
    if (_isGenerating) return;
    if (_periodFrom == null || _periodTo == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: const Text('Не удалось определить расчётный период.'),
        action: SnackBarAction(label: 'Обновить', onPressed: _loadPeriods),
      ));
      return;
    }
    final selected = _selectedSectionSet;
    if (selected.isEmpty) return;

    ++_inlineSeq;
    _livePending = false;
    _pendingSource = null;
    clearReportCaches();
    _pulseController.repeat(reverse: true);
    setState(() {
      _isGenerating = true;
      _progress = 0;
      _progressLabel = 'Подготовка...';
      _error = null;
      _reportResult = {};
    });

    final dio = ref.read(dioProvider);
    final total = selected.length;
    var done = 0;

    try {
      await fetchSectionBatch(
        dio,
        selected,
        isCurrent: () => mounted,
        onCompleted: (section) {
          if (!mounted) return;
          setState(() {
            _progressLabel = sectionDefinitions.firstWhere(
              (s) => s.key == section, orElse: () => sectionDefinitions.first,
            ).title;
            _progress = ++done / total;
          });
        },
      );
      if (!mounted) return;
      setState(() { _isGenerating = false; _showResult = true; });
      _fadeController.forward();
    } catch (e) {
      if (mounted) {
        setState(() { _isGenerating = false; _showResult = true; _error = '$e'; });
      }
    } finally {
      if (mounted) {
        _pulseController.stop();
        _refreshResult();
      }
    }
  }

  // ═══════════════════════════════════════════════════════════════════════
  // PROGRESS VIEW
  // ═══════════════════════════════════════════════════════════════════════

  Widget _buildGeneratingView(ThemeData theme, bool isDark) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedBuilder(
              animation: _pulseController,
              builder: (_, child) => Transform.scale(scale: 0.9 + _pulseController.value * 0.2, child: child),
              child: Container(
                padding: const EdgeInsets.all(24),
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(colors: [Color(0xFF667EEA), Color(0xFF764BA2)]),
                ),
                child: const Icon(Icons.auto_graph, color: Colors.white, size: 40),
              ),
            ),
            const SizedBox(height: 32),
            Text('Формирование отчёта', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: theme.colorScheme.onSurface)),
            const SizedBox(height: 8),
            Text(_progressLabel, style: TextStyle(fontSize: 14, color: theme.colorScheme.onSurfaceVariant)),
            const SizedBox(height: 24),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                value: _progress, minHeight: 8,
                backgroundColor: isDark ? Colors.white.withAlpha(15) : Colors.grey.shade200,
              ),
            ),
            const SizedBox(height: 12),
            Text('${(_progress * 100).toStringAsFixed(0)}%',
                style: TextStyle(fontSize: 13, color: theme.colorScheme.onSurfaceVariant)),
          ],
        ),
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════
  // РЕЗУЛЬТАТ ОТЧЁТА
  // ═══════════════════════════════════════════════════════════════════════

  Widget _buildReportView(ThemeData theme, bool isDark) {
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: IosEmptyState(
            icon: Icons.error_outline,
            title: 'Ошибка',
            subtitle: _error!,
            action: FilledButton(onPressed: _generateReport, child: const Text('Повторить')),
          ),
        ),
      );
    }

    return FadeTransition(
      opacity: _fadeAnimation,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _buildSearchBar(theme, isDark),
          const SizedBox(height: 12),
          _buildAppliedFilters(theme, isDark),
          const SizedBox(height: 16),

          if (_pendingSource != null) const LinearProgressIndicator(),
          if (_searchQuery.isNotEmpty)
            const Text('Поиск отбирает строки по абонентам и домам. Сводные показатели относятся ко всему отчёту.'),
          ExecutiveInsightsCard(reportResult: _reportResult),
          for (final key in _selectedSectionSet)
            if (_reportResult.containsKey(key)) switch (key) {
            'summary' => SummarySection(
              data: _reportResult['summary'] as Map<String, dynamic>? ?? {},
              onPersonTap: _openAccountDoc,
            ),
            'collection_summary' => CollectionSummarySection(
              data: _reportResult['collection_summary'] as Map<String, dynamic>? ?? {},
              onPersonTap: _openAccountDoc,
            ),

            'monthly_dynamics' => DynamicsSection(periods: (_reportResult['monthly_dynamics'] as List?)?.cast<Map<String, dynamic>>() ?? []),
            'payment_trend' => TrendSection(trends: (_reportResult['payment_trend'] as List?)?.cast<Map<String, dynamic>>() ?? []),

            'debt_aging' => DebtAgingSection(
              data: _reportResult['debt_aging'],
              onBucketTap: (key, label) => _openAgingAccountsModal(
                title: label,
                agingBucket: key,
              ),
              onSegmentTap: (key, label) => _openAgingAccountsModal(
                title: label,
                disciplineSegment: key,
              ),
            ),
            'debt_distribution' => DebtDistributionSection(
                data: _reportResult['debt_distribution'] as Map<String, dynamic>? ?? {}),

            'top_houses' => TopHousesSection(houses: _filteredList('top_houses')),
            'location_comparison' => ComparisonSection(items: _filteredList('location_comparison')),
            'by_services' => ServicesSection(services: (_reportResult['by_services'] as List?)?.cast<Map<String, dynamic>>() ?? []),
            'recalc_analysis' => RecalcSection(items: (_reportResult['recalc_analysis'] as List?)?.cast<Map<String, dynamic>>() ?? []),

            'top_debtors' => TopDebtorsSection(
              items: _filteredList('top_debtors'),
              onPersonTap: _showPersonDetail,
            ),
            'best_payers' => BestPayersSection(
              items: _filteredList('best_payers'),
              onPersonTap: _showPersonDetail,
            ),
            'last_payments' => PaymentsSection(
              items: _filteredList('last_payments'),
              onPersonTap: _showPersonDetail,
            ),
            'overpayments' => OverpaymentsSection(
              items: _filteredList('overpayments'),
              onPersonTap: _showPersonDetail,
            ),

            'cashier_shift' => CashierShiftSection(
                data: _reportResult['cashier_shift'] as Map<String, dynamic>? ?? {}),
            'payment_structure' => PaymentStructureSection(
              data: _reportResult['payment_structure'] as Map<String, dynamic>? ?? {},
              activeSource: _pendingSource ?? _paymentSource,
              onSourceChanged: _onInlinePaymentSourceChanged,
            ),
            'cashier_performance' => CashierPerformanceSection(
                rows: (_reportResult['cashier_performance'] as List?)
                        ?.cast<Map<String, dynamic>>() ??
                    []),
            'payments_register' => PaymentsRegisterSection(
              data: _reportResult['payments_register'] as Map<String, dynamic>? ?? {},
              onPersonTap: _openAccountDoc,
              searchQuery: _searchQuery,
              activeSource: _pendingSource ?? _paymentSource,
              onSourceChanged: _onInlinePaymentSourceChanged,
            ),

              _ => const SizedBox.shrink(),
            },

          const SizedBox(height: 40),
        ],
      ),
    );
  }

  /// Фильтрация списка по поисковому запросу.
  List<Map<String, dynamic>> _filteredList(String key) {
    return filterReportRows(_reportResult[key] as List? ?? const [], _searchQuery);
  }

  Widget _buildAppliedFilters(ThemeData theme, bool isDark) {
    return Wrap(
      spacing: 6, runSpacing: 6,
      children: [
        _filterChipWidget(Icons.calendar_month, '${formatPeriod(_periodFrom)} — ${formatPeriod(_periodTo)}', AppTheme.accent(context)),
        if (_isPeriodOpen(_periodTo))
          _filterChipWidget(Icons.schedule_rounded, 'Открытый период', AppTheme.orange(context)),
        _filterChipWidget(Icons.home, _scope.label, AppTheme.orange(context)),
        _filterChipWidget(Icons.balance, 'Снятые с баланса — ${_scope.balanceLabel.toLowerCase()}', Colors.blueGrey),
        if (_selectedSectionSet.any(ReportFetchers.cashierEndpoints.containsKey))
          _filterChipWidget(Icons.event, _dateBasisLabel, Colors.teal),
        _filterChipWidget(Icons.format_list_numbered, 'Топ-$_topN', AppTheme.systemPurple),
        _filterChipWidget(Icons.payments_outlined, _paymentSourceLabel, Colors.teal),
        if (_debtThreshold > 0)
          _filterChipWidget(Icons.filter_alt, 'Порог: ${_debtThreshold.toStringAsFixed(0)}₽', AppTheme.red(context)),
        if (_hasLegalSectionsSelected)
          _filterChipWidget(
            Icons.gavel_rounded,
            'Суд: ≥${_courtMinDebt.round()}₽ / $_courtMinMonths мес.',
            AppTheme.systemIndigo,
          ),
      ],
    );
  }

  Widget _filterChipWidget(IconData icon, String label, Color color) {
    return IosStatusPill(label: label, color: color, icon: icon);
  }

  Widget _buildSearchBar(ThemeData theme, bool isDark) {
    return IosSearchBar(
      controller: _searchController,
      hintText: 'Поиск: ФИО или дом,кв (напр. 33,4)',
      onChanged: (v) => setState(() => _searchQuery = v.trim()),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════
  // ЭКСПОРТ
  // ═══════════════════════════════════════════════════════════════════════

  Future<void> _export(String extension) async {
    if (_isExporting || _isGenerating || _pendingSource != null) return;
    final query = _searchQuery.trim();
    final onlyFound = query.isEmpty
        ? false
        : await showDialog<bool>(
            context: context,
            builder: (context) => SimpleDialog(
              title: const Text('Экспорт при активном поиске'),
              children: [
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Экспортировать весь отчёт'),
                ),
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Только найденное по фильтру'),
                ),
              ],
            ),
          );
    if (onlyFound == null || !mounted || _isGenerating || _pendingSource != null) return;
    final selected = {
      for (final key in _selectedSectionSet)
        if (_reportResult.containsKey(key)) key: _reportResult[key],
    };
    final payload = onlyFound ? filterReportResults(selected, query) : selected;
    if (payload.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('По запросу ничего не найдено.')));
      return;
    }
    setState(() => _isExporting = true);
    try {
      final period = '${formatPeriod(_periodFrom)} — ${formatPeriod(_periodTo)}';
      final location = [
        _scope.label,
        'Снятые с баланса — ${_scope.balanceLabel.toLowerCase()}',
        if (payload.keys.any(ReportFetchers.cashierEndpoints.containsKey)) ...[
          _dateBasisLabel, _paymentSourceLabel,
        ],
        if (onlyFound) 'Поиск «$query»',
      ].join(' · ');
      final fileName = analyticFileName(
        extension: extension, from: _periodFrom, to: _periodTo,
        locationId: selectedLocationId, boilerHouseId: boilerHouseId, filtered: onlyFound,
      );
      final sections = payload.keys.toSet();
      final Uint8List bytes;
      final String mime;
      switch (extension) {
        case 'pdf':
          mime = 'application/pdf';
          bytes = await ReportExporter.exportPdfBytes(
            reportResult: payload, periodLabel: period, locationName: location, selectedSections: sections,
          );
        case 'csv':
          mime = 'text/csv';
          bytes = await ReportExporter.exportCsvBytes(
            reportResult: payload, periodLabel: period, locationName: location, selectedSections: sections,
          );
        default:
          mime = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
          final resp = await ref.read(dioProvider).post<List<int>>(
            '/payment-documents/reports/export-custom-xlsx',
            data: {
              'period_label': period,
              'location_name': location,
              'selected_sections': sections.toList(),
              'report_result': payload,
              'executive_summary': reportHighlights(payload),
            },
            options: Options(responseType: ResponseType.bytes),
          );
          bytes = Uint8List.fromList(resp.data!);
      }
      if (!mounted) return;
      final path = await FileExportHelper.exportBytes(
        bytes: bytes, fileName: fileName, mimeType: mime,
        subject: 'Аналитический отчёт TeploService',
      );
      if (mounted && path != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Файл сохранён в $path'), backgroundColor: AppTheme.green(context),
        ));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Не удалось выгрузить ${extension.toUpperCase()}. $e'),
          backgroundColor: AppTheme.red(context),
        ));
      }
    } finally {
      if (mounted) {
        setState(() => _isExporting = false);
        _refreshResult();
      }
    }
  }

  /// Открывает карточку ЛС напрямую (приоритет `doc_id` над `id`, чтобы
  /// в `payments_register` не подставить id кассовой операции или -xls.id).
  void _openAccountDoc(Map<String, dynamic> doc) {
    final rawId = doc['doc_id'] ?? doc['id'];
    final docId = rawId is int ? rawId : int.tryParse('$rawId');
    if (docId != null && docId > 0) {
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => CashierDetailScreen(docId: docId)),
      );
    }
  }

  /// Inline-переключение источника (Касса + XLS / Касса / XLS) прямо на экране отчёта.
  Future<void> _onInlinePaymentSourceChanged(String newSource) async {
    if (newSource == (_pendingSource ?? _paymentSource) || _isGenerating || _isExporting) return;
    if (_liveRefreshing) _livePending = true;
    final seq = ++_inlineSeq;
    if (newSource == _paymentSource) {
      setState(() => _pendingSource = null);
      _refreshResult();
      return;
    }
    setState(() => _pendingSource = newSource);
    final dio = ref.read(dioProvider);
    final updated = <String, dynamic>{};
    try {
      for (final key in _selectedSectionSet.where(ReportFetchers.cashierEndpoints.containsKey)) {
        updated[key] = await loadCashierSection(dio, key, newSource);
        if (!mounted || seq != _inlineSeq) return;
      }
      setState(() {
        _reportResult.addAll(updated);
        _paymentSource = newSource;
        _pendingSource = null;
      });
    } catch (e) {
      if (!mounted || seq != _inlineSeq) return;
      setState(() => _pendingSource = null);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось сменить источник. $e'), backgroundColor: AppTheme.red(context)),
      );
    } finally {
      if (mounted && seq == _inlineSeq) _refreshResult();
    }
  }

  /// Модальное окно жильцов и их реальных платежей по выбранной корзине старения / сегменту дисциплины.
  Future<void> _openAgingAccountsModal({
    required String title,
    String? agingBucket,
    String? disciplineSegment,
  }) async {
    if (!mounted) return;
    final dio = ref.read(dioProvider);
    await showAgingBucketPaymentsSheet(
      context: context,
      dio: dio,
      title: title,
      agingBucket: agingBucket,
      disciplineSegment: disciplineSegment,
      periodDate: _periodTo,
      periodFrom: _periodFrom,
      periodTo: _periodTo,
      locationId: selectedLocationId,
      boilerHouseId: boilerHouseId,
      offBalance: offBalance,
      byPaymentDate: byPaymentDate,
      paymentSource: paymentSource,
      courtMinDebt: _courtMinDebt,
      courtMinMonths: _courtMinMonths,
      onlyOverdue: _onlyOverdue,
      onOpenAccountDoc: (docId) {
        if (docId != null && docId > 0) {
          _openAccountDoc({'doc_id': docId});
        }
      },
    );
  }

  // ═══════════════════════════════════════════════════════════════════════
  // ДЕТАЛИ СОБСТВЕННИКА
  // ═══════════════════════════════════════════════════════════════════════

  /// Динамически извлекает все ненулевые услуги документа (включая `extra_services`
  /// и любые нестандартные коды услуг без хардкода 6 полей).
  List<Map<String, dynamic>> _extractDocumentServices(Map<String, dynamic> doc) {
    const knownLabels = <String, String>{
      'heating': 'Отопление',
      'hot_water': 'Горячая вода',
      'maintenance': 'Техобслуживание',
      'waste': 'ТБО',
      'odn_electricity': 'ОДН (эл)',
      'odn_water': 'ОДН (вода)',
      'extra': 'Доп. услуги',
    };

    final result = <Map<String, dynamic>>[];
    final extraRaw = doc['extra_charges'] ?? doc['extra_services'] ?? doc['extra_services_detail'];
    final hasDetailedExtra = extraRaw is List && extraRaw.isNotEmpty ||
        extraRaw is Map && extraRaw.isNotEmpty;

    void add(String label, Map row) {
      final fields = {
        for (final key in ['debt_start', 'charged', 'recalc', 'paid', 'debt_end'])
          key: (row[key] as num?)?.toDouble() ?? 0.0,
      };
      if (fields.values.any((value) => value.abs() >= 0.005)) {
        result.add({'label': label, ...fields});
      }
    }

    final discoveredKeys = {
      ...knownLabels.keys,
      for (final k in doc.keys)
        if (k.startsWith('charged_') && k != 'charged_total') k.substring('charged_'.length),
    };
    for (final svc in discoveredKeys) {
      if (svc == 'extra' && hasDetailedExtra) continue;
      add(knownLabels[svc] ?? svc, {
        'debt_start': doc['debt_${svc}_start'],
        'charged': doc['charged_$svc'],
        'recalc': doc['recalc_$svc'],
        'paid': doc['paid_$svc'],
        'debt_end': doc['debt_${svc}_end'],
      });
    }
    if (extraRaw is List) {
      for (final row in extraRaw.whereType<Map>()) {
        add((row['name'] ?? row['label'] ?? row['code'] ?? 'Доп. услуга').toString(), row);
      }
    } else if (extraRaw is Map) {
      for (final entry in extraRaw.entries) {
        final row = entry.value;
        if (row is Map) {
          add((row['name'] ?? row['label'] ?? entry.key).toString(), row);
        }
      }
    }

    return result;
  }

  void _showPersonDetail(Map<String, dynamic> doc) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final totalDebtStart = (doc['total_debt_start'] as num?)?.toDouble();
    final totalCharged = (doc['total_charged'] as num?)?.toDouble() ?? 0;
    final totalRecalc = (doc['total_recalc'] as num?)?.toDouble() ?? 0;
    final totalPaid = (doc['total_paid'] as num?)?.toDouble() ?? 0;
    final totalDebt = (doc['total_debt_end'] as num?)?.toDouble() ?? 0;
    final streak = (doc['unpaid_streak'] as num?)?.toInt();
    final neverPaid = doc['never_paid'] == true;
    final lastPaidLabel = doc['last_paid_label']?.toString();
    final debtMonths = (doc['debt_in_months'] as num?)?.toDouble() ?? 0;
    final regularity = (doc['regularity_pct'] as num?)?.toDouble();
    final paidMonths = (doc['paid_months'] as num?)?.toInt();
    final totalMonths = (doc['total_months'] as num?)?.toInt();
    final disciplineLabel = doc['discipline_label']?.toString();

    final visibleServices = _extractDocumentServices(doc);

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius))),
      builder: (ctx) => DraggableScrollableSheet(
        initialChildSize: 0.65, minChildSize: 0.4, maxChildSize: 0.9, expand: false,
        builder: (_, scrollCtrl) => ListView(
          controller: scrollCtrl,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          children: [
            IosSheetHeader(
              title: doc['fio'] ?? 'Без имени',
              icon: Icons.person_outline,
              onClose: () => Navigator.pop(ctx),
            ),
            const SizedBox(height: 8),
            if ((doc['location_name'] ?? '').toString().isNotEmpty)
              _detailRow(Icons.apartment, 'Дом', doc['location_name'].toString()),
            if ((doc['address'] ?? '').toString().isNotEmpty)
              _detailRow(Icons.place, 'Адрес', doc['address'].toString()),
            _detailRow(Icons.badge, 'Лицевой счёт', doc['account_number']?.toString() ?? '—'),
            if (disciplineLabel != null && disciplineLabel.isNotEmpty)
              _detailRow(Icons.insights, 'Дисциплина', disciplineLabel),
            if (neverPaid)
              _detailRow(Icons.warning_amber_rounded, 'Статус оплат', 'Никогда не платил за всю историю')
            else if (streak != null && streak > 0)
              _detailRow(Icons.hourglass_bottom, 'Без оплаты подряд', '$streak мес.'),
            if (lastPaidLabel != null && lastPaidLabel.isNotEmpty)
              _detailRow(Icons.event_available, 'Последняя оплата', lastPaidLabel),
            if (regularity != null && totalMonths != null && totalMonths > 0)
              _detailRow(
                Icons.calendar_month,
                'Регулярность',
                '${regularity.toStringAsFixed(0)}% ($paidMonths из $totalMonths мес.)',
              ),
            if (debtMonths > 0.1)
              _detailRow(Icons.schedule, 'Глубина долга', '≈ ${debtMonths.toStringAsFixed(1)} мес. начислений'),
            if ((doc['oldest_unpaid_label'] ?? '').toString().isNotEmpty && doc['oldest_unpaid_label'] != '—')
              _detailRow(Icons.history, 'Неоплаченный долг с', '${doc['oldest_unpaid_label']} (${doc['oldest_debt_age_months'] ?? 0} мес.)'),
            if (((doc['sid_over_36m_debt'] as num?)?.toDouble() ?? 0) > 0.01)
              _detailRow(Icons.gavel, 'Риск СИД (>36 мес.)', fmtRub((doc['sid_over_36m_debt'] as num).toDouble())),
            if (doc['court_order_ready'] == true)
              _detailRow(Icons.balance, 'Судебный приказ', 'Готов к подаче'),
            const SizedBox(height: 14), const Divider(), const SizedBox(height: 8),
            Text('Баланс периода', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: theme.colorScheme.primary)),
            const SizedBox(height: 12),
            if (totalDebtStart != null) ...[
              Row(children: [
                _detailMetric('Сальдо на начало', totalDebtStart, Colors.blueGrey, isDark),
                const SizedBox(width: 8),
                _detailMetric(
                  totalRecalc >= 0 ? 'Перерасчёт (+)' : 'Перерасчёт (−)',
                  totalRecalc,
                  AppTheme.orange(ctx),
                  isDark,
                ),
              ]),
              const SizedBox(height: 8),
            ],
            Row(children: [
              _detailMetric('Начислено', totalCharged, AppTheme.accent(ctx), isDark),
              const SizedBox(width: 8),
              _detailMetric('Оплачено', totalPaid, AppTheme.green(ctx), isDark),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              _detailMetric(
                totalDebt < -0.005 ? 'Аванс (переплата)' : 'Долг на конец',
                totalDebt < -0.005 ? totalDebt.abs() : totalDebt,
                totalDebt > 0.005 ? AppTheme.red(ctx) : (totalDebt < -0.005 ? Colors.teal : AppTheme.green(ctx)),
                isDark,
              ),
            ]),
            if (visibleServices.isNotEmpty) ...[
              const SizedBox(height: 16), const Divider(), const SizedBox(height: 8),
              Text('По услугам', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: theme.colorScheme.primary)),
              const SizedBox(height: 8),
              ...visibleServices.map((svc) {
                final label = svc['label']?.toString() ?? '—';
                String amount(String key) => fmtRub((svc[key] as num).toDouble());
                return Container(
                  margin: const EdgeInsets.only(bottom: 6),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    color: isDark ? theme.colorScheme.surfaceContainerHigh : Colors.grey.shade50,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      Wrap(spacing: 12, runSpacing: 4, children: [
                        Text('На начало ${amount('debt_start')}'),
                        Text('Начислено ${amount('charged')}', style: TextStyle(color: AppTheme.accent(ctx))),
                        Text('Перерасчёт ${amount('recalc')}'),
                        Text('Оплачено ${amount('paid')}', style: TextStyle(color: AppTheme.green(ctx))),
                        Text('На конец ${amount('debt_end')}'),
                      ]),
                    ],
                  ),
                );
              }),
            ],
            if ((doc['doc_id'] ?? doc['id']) != null) ...[
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: () {
                  final rawId = doc['doc_id'] ?? doc['id'];
                  final docId = rawId is int ? rawId : int.tryParse('$rawId');
                  Navigator.pop(ctx);
                  if (docId != null && docId > 0) {
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => CashierDetailScreen(docId: docId)),
                    );
                  }
                },
                icon: const Icon(Icons.open_in_new, size: 18),
                label: const Text('Открыть карточку ЛС (Касса)'),
              ),
            ],
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  Widget _detailRow(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Icon(icon, size: 16, color: Theme.of(context).colorScheme.onSurfaceVariant),
          const SizedBox(width: 8),
          Text('$label: ', style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
          Expanded(child: Text(value, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600))),
        ],
      ),
    );
  }

  Widget _detailMetric(String label, double value, Color color, bool isDark) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: color.withAlpha(isDark ? 20 : 12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(fmtRub(value), style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, color: color)),
            Text(label, style: TextStyle(fontSize: 10, color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ],
        ),
      ),
    );
  }
}


/// Отдельный набор данных для фонового чтения. Видимые секции заменяются
/// вместе, после проверки, что оператор не сменил параметры.
class _ReportRefresh with ReportFetchers {
  _ReportRefresh(this.filters);

  final ReportFetchers filters;
  @override final Map<String, dynamic> reportResult = {};
  @override String? get periodFrom => filters.periodFrom;
  @override String? get periodTo => filters.periodTo;
  @override int? get selectedLocationId => filters.selectedLocationId;
  @override int? get boilerHouseId => filters.boilerHouseId;
  @override String get offBalance => filters.offBalance;
  @override bool get byPaymentDate => filters.byPaymentDate;
  @override int get topN => filters.topN;
  @override double get debtThreshold => filters.debtThreshold;
  @override String get paymentSource => filters.paymentSource;
  @override double get courtMinDebt => filters.courtMinDebt;
  @override int get courtMinMonths => filters.courtMinMonths;
  @override bool get onlyOverdue => filters.onlyOverdue;
}
