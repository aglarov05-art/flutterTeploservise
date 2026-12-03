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

  // Периоды
  List<String> _allPeriods = [];
  Map<String, Map<String, dynamic>> _periodMeta = {};
  String? _defaultClosedPeriod;
  String? _periodFrom;
  String? _periodTo;
  bool _loadingPeriods = true;

  // Дом
  int? _selectedLocationId;
  String _selectedLocationName = 'Все дома';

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
  @override int? get selectedLocationId => _selectedLocationId;
  @override int get topN => _topN;
  @override double get debtThreshold => _debtThreshold;
  @override String get paymentSource => _paymentSource;
  @override double get courtMinDebt => _courtMinDebt;
  @override int get courtMinMonths => _courtMinMonths;
  @override bool get onlyOverdue => _onlyOverdue;
  @override Map<String, dynamic> get reportResult => _reportResult;

  Set<String> get _selectedSectionSet =>
      _sections.entries.where((e) => e.value).map((e) => e.key).toSet();

  bool get _hasLegalSectionsSelected =>
      _sections['top_debtors'] == true || _sections['debt_aging'] == true;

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
    _pulseController = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200))..repeat(reverse: true);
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
        'debt_notice',
        'account',
        'saved_location',
      },
      window: const Duration(milliseconds: 500),
      onEvents: (_) {
        _loadPeriods();
        if (_showResult && !_isGenerating) {
          _generateReport();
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

  Future<void> _loadPeriods() async {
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

      if (!mounted) return;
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
          _periodTo = periods[safeEndIdx];
          _periodFrom = periods[startIdx];
        }
      });
    } catch (e) {
      debugPrint('❌ Ошибка загрузки периодов: $e');
    }
    if (mounted) {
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
                  _showResult = false;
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
          if (_showResult && !_isExporting) ...[
            const SizedBox(width: 6),
            IosCircleIconButton(
              icon: Icons.picture_as_pdf,
              tooltip: 'Экспорт PDF',
              onPressed: _exportPdf,
            ),
            const SizedBox(width: 6),
            IosCircleIconButton(
              icon: Icons.grid_on_rounded,
              tooltip: 'Экспорт Excel (.xlsx)',
              onPressed: _exportXlsx,
            ),
            const SizedBox(width: 6),
            IosCircleIconButton(
              icon: Icons.table_chart_outlined,
              tooltip: 'Экспорт CSV',
              onPressed: _exportCsv,
            ),
            const SizedBox(width: 6),
            IosCircleIconButton(
              icon: Icons.refresh,
              tooltip: 'Пересоздать',
              onPressed: _generateReport,
            ),
          ],
          if (_isExporting) ...[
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

              // ─── Секции (сгруппированные) ───
              _buildConfigCard(theme, isDark,
                icon: Icons.checklist_rtl,
                title: 'Секции отчёта',
                subtitle: '$_selectedCount из ${_sections.length} выбрано  •  ~${_estimateTime()}с',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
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

              // ─── Фильтр по дому ───
              _buildConfigCard(theme, isDark,
                icon: Icons.home_outlined,
                title: 'Дом',
                subtitle: _selectedLocationName,
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: _selectLocation,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: theme.dividerColor.withAlpha(80)),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.home, size: 20, color: theme.colorScheme.primary),
                        const SizedBox(width: 12),
                        Expanded(child: Text(_selectedLocationName, style: const TextStyle(fontSize: 14))),
                        const Icon(Icons.chevron_right, size: 20),
                      ],
                    ),
                  ),
                ),
              ),

              const SizedBox(height: 16),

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
                    Text(
                      'Источник для реестра и структуры платежей:',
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
                  onPressed: _selectedCount > 0 ? _generateReport : null,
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
  // ВЫБОР ДОМА
  // ═══════════════════════════════════════════════════════════════════════

  Future<void> _selectLocation() async {
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get('/locations/', queryParameters: {'limit': 1000, 'assigned_only': true});
      if (resp.statusCode != 200) return;
      final data = resp.data;
      List<Map<String, dynamic>> locations;
      if (data is List) {
        locations = data.cast<Map<String, dynamic>>();
      } else if (data is Map && data.containsKey('items')) {
        locations = (data['items'] as List).cast<Map<String, dynamic>>();
      } else {
        locations = [];
      }
      if (!mounted) return;
      await showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius)),
        ),
        builder: (ctx) {
          final searchCtrl = TextEditingController();
          var filtered = locations;
          return StatefulBuilder(
            builder: (ctx, setSheetState) => DraggableScrollableSheet(
              initialChildSize: 0.7, minChildSize: 0.4, maxChildSize: 0.9, expand: false,
              builder: (_, scrollCtrl) => Column(
                children: [
                  IosSheetHeader(
                    title: 'Выбор дома',
                    icon: Icons.home_work_outlined,
                    onClose: () => Navigator.pop(ctx),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    child: IosSearchBar(
                      controller: searchCtrl,
                      hintText: 'Поиск дома...',
                      onChanged: (q) {
                        setSheetState(() {
                          filtered = locations.where((l) =>
                            (l['name'] ?? '').toString().toLowerCase().contains(q.toLowerCase())
                          ).toList();
                        });
                      },
                    ),
                  ),
                  Expanded(
                    child: ListView(
                      controller: scrollCtrl,
                      children: [
                        ListTile(
                          leading: Icon(Icons.public, color: AppTheme.accent(context)),
                          title: const Text('Все дома', style: TextStyle(fontWeight: FontWeight.w600)),
                          selected: _selectedLocationId == null,
                          onTap: () {
                            setState(() { _selectedLocationId = null; _selectedLocationName = 'Все дома'; });
                            Navigator.pop(ctx);
                          },
                        ),
                        const Divider(),
                        ...filtered.map((l) => ListTile(
                          leading: const Icon(Icons.home, size: 20),
                          title: Text(l['name'] ?? 'ID: ${l['id']}', style: const TextStyle(fontSize: 14)),
                          selected: l['id'] == _selectedLocationId,
                          dense: true,
                          onTap: () {
                            setState(() {
                              _selectedLocationId = l['id'] as int;
                              _selectedLocationName = l['name'] ?? 'ID: ${l['id']}';
                            });
                            Navigator.pop(ctx);
                          },
                        )),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
    } catch (e) {
      debugPrint('❌ Ошибка загрузки домов: $e');
    }
  }

  // ═══════════════════════════════════════════════════════════════════════
  // ГЕНЕРАЦИЯ ОТЧЁТА
  // ═══════════════════════════════════════════════════════════════════════

  Future<void> _generateReport() async {
    final selected = _sections.entries.where((e) => e.value).map((e) => e.key).toList();
    if (selected.isEmpty) return;

    clearReportCaches();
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
      for (final section in selected) {
        if (!mounted) return;
        setState(() {
          _progressLabel = sectionDefinitions.firstWhere((s) => s.key == section, orElse: () => sectionDefinitions.first).title;
          _progress = done / total;
        });
        await fetchSection(dio, section);
        done++;
        if (mounted) {
          setState(() => _progress = done / total);
        }
      }
      if (!mounted) return;
      setState(() { _isGenerating = false; _showResult = true; });
      _fadeController.forward();
    } catch (e) {
      if (mounted) {
        setState(() { _isGenerating = false; _error = '$e'; });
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

          // Управленческий порядок секций:
          // 1. Авто-резюме «Коротко о главном»
          ExecutiveInsightsCard(reportResult: _reportResult),

          // 2. Обзор и собираемость (только явно выбранные секции)
          if (_sections['summary'] == true && _reportResult.containsKey('summary'))
            SummarySection(
              data: _reportResult['summary'] as Map<String, dynamic>? ?? {},
              onPersonTap: _openAccountDoc,
            ),
          if (_sections['collection_summary'] == true && _reportResult.containsKey('collection_summary'))
            CollectionSummarySection(
              data: _reportResult['collection_summary'] as Map<String, dynamic>? ?? {},
              onPersonTap: _openAccountDoc,
            ),

          // 3. Динамика и тренд
          if (_sections['monthly_dynamics'] == true && _reportResult.containsKey('monthly_dynamics'))
            DynamicsSection(periods: (_reportResult['monthly_dynamics'] as List?)?.cast<Map<String, dynamic>>() ?? []),
          if (_sections['payment_trend'] == true && _reportResult.containsKey('payment_trend'))
            TrendSection(trends: (_reportResult['payment_trend'] as List?)?.cast<Map<String, dynamic>>() ?? []),

          // 4. Структура и старение долга
          if (_sections['debt_aging'] == true && _reportResult.containsKey('debt_aging'))
            DebtAgingSection(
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
          if (_sections['debt_distribution'] == true && _reportResult.containsKey('debt_distribution'))
            DebtDistributionSection(
                data: _reportResult['debt_distribution'] as Map<String, dynamic>? ?? {}),

          // 5. Дома, услуги и перерасчёты
          if (_sections['top_houses'] == true && _reportResult.containsKey('top_houses'))
            TopHousesSection(houses: (_reportResult['top_houses'] as List?)?.cast<Map<String, dynamic>>() ?? []),
          if (_sections['location_comparison'] == true && _reportResult.containsKey('location_comparison'))
            ComparisonSection(items: (_reportResult['location_comparison'] as List?)?.cast<Map<String, dynamic>>() ?? []),
          if (_sections['by_services'] == true && _reportResult.containsKey('by_services'))
            ServicesSection(services: (_reportResult['by_services'] as List?)?.cast<Map<String, dynamic>>() ?? []),
          if (_sections['recalc_analysis'] == true && _reportResult.containsKey('recalc_analysis'))
            RecalcSection(items: (_reportResult['recalc_analysis'] as List?)?.cast<Map<String, dynamic>>() ?? []),

          // 6. Абоненты: должники, лучшие плательщики, оплаты, переплаты
          if (_sections['top_debtors'] == true && _reportResult.containsKey('top_debtors'))
            TopDebtorsSection(
              items: _filteredList('top_debtors'),
              onPersonTap: _showPersonDetail,
            ),
          if (_sections['best_payers'] == true && _reportResult.containsKey('best_payers'))
            BestPayersSection(
              items: _filteredList('best_payers'),
              onPersonTap: _showPersonDetail,
            ),
          if (_sections['last_payments'] == true && _reportResult.containsKey('last_payments'))
            PaymentsSection(
              items: _filteredList('last_payments'),
              onPersonTap: _showPersonDetail,
            ),
          if (_sections['overpayments'] == true && _reportResult.containsKey('overpayments'))
            OverpaymentsSection(
              items: _filteredList('overpayments'),
              onPersonTap: _showPersonDetail,
            ),

          // 7. Касса и платежи
          if (_sections['cashier_shift'] == true && _reportResult.containsKey('cashier_shift'))
            CashierShiftSection(
                data: _reportResult['cashier_shift'] as Map<String, dynamic>? ?? {}),
          if (_sections['payment_structure'] == true && _reportResult.containsKey('payment_structure'))
            PaymentStructureSection(
              data: _reportResult['payment_structure'] as Map<String, dynamic>? ?? {},
              activeSource: _paymentSource,
              onSourceChanged: _onInlinePaymentSourceChanged,
            ),
          if (_sections['cashier_performance'] == true && _reportResult.containsKey('cashier_performance'))
            CashierPerformanceSection(
                rows: (_reportResult['cashier_performance'] as List?)
                        ?.cast<Map<String, dynamic>>() ??
                    []),
          if (_sections['payments_register'] == true && _reportResult.containsKey('payments_register'))
            PaymentsRegisterSection(
              data: _reportResult['payments_register'] as Map<String, dynamic>? ?? {},
              onPersonTap: _openAccountDoc,
              searchQuery: _searchQuery,
              activeSource: _paymentSource,
              onSourceChanged: _onInlinePaymentSourceChanged,
            ),

          const SizedBox(height: 40),
        ],
      ),
    );
  }

  /// Фильтрация списка по поисковому запросу.
  List _filteredList(String key) {
    final allItems = (_reportResult[key] as List?) ?? [];
    return filterItems<dynamic>(allItems, _searchQuery,
      (d) => (d as Map<String, dynamic>)['fio']?.toString() ?? '',
      getLocationName: (d) => (d as Map<String, dynamic>)['location_name']?.toString() ?? '',
      getAddress: (d) => (d as Map<String, dynamic>)['address']?.toString() ?? '',
      getAccountNumber: (d) => (d as Map<String, dynamic>)['account_number']?.toString() ?? '',
    );
  }

  Widget _buildAppliedFilters(ThemeData theme, bool isDark) {
    return Wrap(
      spacing: 6, runSpacing: 6,
      children: [
        _filterChipWidget(Icons.calendar_month, '${formatPeriod(_periodFrom)} — ${formatPeriod(_periodTo)}', AppTheme.accent(context)),
        if (_isPeriodOpen(_periodTo))
          _filterChipWidget(Icons.schedule_rounded, 'Открытый период', AppTheme.orange(context)),
        _filterChipWidget(Icons.home, _selectedLocationName, AppTheme.orange(context)),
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

  Future<void> _exportPdf() async {
    setState(() => _isExporting = true);
    try {
      final periodLabel = '${formatPeriod(_periodFrom)} — ${formatPeriod(_periodTo)}';
      final bytes = await ReportExporter.exportPdfBytes(
        reportResult: _reportResult,
        periodLabel: periodLabel,
        locationName: _selectedLocationName,
        selectedSections: _selectedSectionSet,
      );
      final fileName = 'report_${DateTime.now().millisecondsSinceEpoch}.pdf';
      if (mounted) {
        final savedPath = await FileExportHelper.exportBytes(
          bytes: bytes,
          fileName: fileName,
          mimeType: 'application/pdf',
          subject: 'Аналитический отчёт TeploService',
        );
        if (savedPath != null && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('✅ Сохранено: $savedPath'), backgroundColor: AppTheme.green(context)),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('❌ Ошибка PDF: $e'), backgroundColor: AppTheme.red(context)),
        );
      }
    }
    if (mounted) {
      setState(() => _isExporting = false);
    }
  }

  Future<void> _exportXlsx() async {
    setState(() => _isExporting = true);
    try {
      final dio = ref.read(dioProvider);
      final periodLabel = '${formatPeriod(_periodFrom)} — ${formatPeriod(_periodTo)}';
      final selected = _selectedSectionSet;
      final exportPayload = <String, dynamic>{
        for (final k in selected)
          if (_reportResult.containsKey(k)) k: _reportResult[k],
      };
      // Передаём вспомогательные данные для производных секций (контракт #10),
      // при этом `selected_sections` ограничивает список листов строго выбранными.
      if (selected.contains('payment_trend') &&
          !exportPayload.containsKey('monthly_dynamics') &&
          auxData['monthly_dynamics'] != null) {
        exportPayload['monthly_dynamics'] = auxData['monthly_dynamics'];
      }
      if (selected.contains('recalc_analysis') &&
          !exportPayload.containsKey('by_services') &&
          auxData['by_services'] != null) {
        exportPayload['by_services'] = auxData['by_services'];
      }
      if (selected.contains('location_comparison') &&
          !exportPayload.containsKey('top_houses') &&
          auxData['top_houses'] != null) {
        exportPayload['top_houses'] = auxData['top_houses'];
      }

      final resp = await dio.post(
        '/payment-documents/reports/export-custom-xlsx',
        data: {
          'period_label': periodLabel,
          'location_name': _selectedLocationName,
          'selected_sections': selected.toList(),
          'report_result': exportPayload,
        },
        options: Options(responseType: ResponseType.bytes),
      );
      if (resp.statusCode == 200 && mounted) {
        final bytes = Uint8List.fromList(resp.data as List<int>);
        final fileName = 'custom_report_${DateTime.now().millisecondsSinceEpoch}.xlsx';
        final savedPath = await FileExportHelper.exportBytes(
          bytes: bytes,
          fileName: fileName,
          mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
          subject: 'Аналитический отчёт TeploService (Excel)',
        );
        if (savedPath != null && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('✅ Excel сохранён: $savedPath'), backgroundColor: AppTheme.green(context)),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('❌ Ошибка Excel: $e'), backgroundColor: AppTheme.red(context)),
        );
      }
    }
    if (mounted) {
      setState(() => _isExporting = false);
    }
  }

  Future<void> _exportCsv() async {
    setState(() => _isExporting = true);
    try {
      final periodLabel = '${formatPeriod(_periodFrom)} — ${formatPeriod(_periodTo)}';
      final bytes = await ReportExporter.exportCsvBytes(
        reportResult: _reportResult,
        periodLabel: periodLabel,
        locationName: _selectedLocationName,
        selectedSections: _selectedSectionSet,
      );
      final fileName = 'report_${DateTime.now().millisecondsSinceEpoch}.csv';
      if (mounted) {
        final savedPath = await FileExportHelper.exportBytes(
          bytes: bytes,
          fileName: fileName,
          mimeType: 'text/csv',
          subject: 'Аналитический отчёт TeploService (CSV)',
        );
        if (savedPath != null && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('✅ Сохранено: $savedPath'), backgroundColor: AppTheme.green(context)),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('❌ Ошибка CSV: $e'), backgroundColor: AppTheme.red(context)),
        );
      }
    }
    if (mounted) {
      setState(() => _isExporting = false);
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
    if (newSource == _paymentSource) return;
    setState(() => _paymentSource = newSource);
    final dio = ref.read(dioProvider);
    try {
      if (_sections['payments_register'] == true) {
        await fetchPaymentsRegister(dio);
      }
      if (_sections['payment_structure'] == true) {
        await fetchPaymentStructure(dio);
      }
      if (_sections['last_payments'] == true) {
        await fetchLastPayments(dio);
      }
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('❌ Ошибка смены источника: $e'), backgroundColor: AppTheme.red(context)),
        );
      }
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
      locationId: _selectedLocationId,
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
    final extraRaw = doc['extra_services'] ?? doc['extra_charges'] ?? doc['extra_services_detail'];
    final hasDetailedExtra = extraRaw is List && extraRaw.isNotEmpty ||
        extraRaw is Map && extraRaw.isNotEmpty;

    final discoveredKeys = <String>{};
    for (final k in doc.keys) {
      if (k.startsWith('charged_') && k != 'charged_total') {
        discoveredKeys.add(k.substring('charged_'.length));
      } else if (k.startsWith('paid_') &&
          k != 'paid_total' &&
          k != 'paid_current' &&
          k != 'paid_old_debt' &&
          k != 'paid_debt' &&
          k != 'paid_advance' &&
          k != 'paid_months' &&
          k != 'paid_accounts') {
        discoveredKeys.add(k.substring('paid_'.length));
      } else if (k.startsWith('debt_') && k.endsWith('_end') && k != 'debt_end') {
        discoveredKeys.add(k.substring(5, k.length - 4));
      }
    }

    for (final svc in discoveredKeys) {
      if (svc == 'extra' && hasDetailedExtra) continue;
      final ch = (doc['charged_$svc'] as num?)?.toDouble() ?? 0.0;
      final pd = (doc['paid_$svc'] as num?)?.toDouble() ?? 0.0;
      final de = (doc['debt_${svc}_end'] as num?)?.toDouble() ?? 0.0;
      if (ch.abs() > 0.005 || pd.abs() > 0.005 || de.abs() > 0.005) {
        result.add({
          'label': knownLabels[svc] ?? svc,
          'charged': ch,
          'paid': pd,
          'debt_end': de,
        });
      }
    }

    if (extraRaw is List) {
      for (final item in extraRaw.whereType<Map>()) {
        final m = Map<String, dynamic>.from(item);
        final ch = (m['charged'] as num?)?.toDouble() ?? 0.0;
        final pd = (m['paid'] as num?)?.toDouble() ?? 0.0;
        final de = (m['debt_end'] as num?)?.toDouble() ?? 0.0;
        if (ch.abs() > 0.005 || pd.abs() > 0.005 || de.abs() > 0.005) {
          result.add({
            'label': (m['name'] ?? m['label'] ?? m['code'] ?? 'Доп. услуга').toString(),
            'charged': ch,
            'paid': pd,
            'debt_end': de,
          });
        }
      }
    } else if (extraRaw is Map) {
      for (final entry in extraRaw.entries) {
        final val = entry.value;
        if (val is Map) {
          final m = Map<String, dynamic>.from(val);
          final ch = (m['charged'] as num?)?.toDouble() ?? 0.0;
          final pd = (m['paid'] as num?)?.toDouble() ?? 0.0;
          final de = (m['debt_end'] as num?)?.toDouble() ?? 0.0;
          if (ch.abs() > 0.005 || pd.abs() > 0.005 || de.abs() > 0.005) {
            result.add({
              'label': (m['name'] ?? m['label'] ?? entry.key).toString(),
              'charged': ch,
              'paid': pd,
              'debt_end': de,
            });
          }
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
                totalDebt < -0.01 ? 'Аванс (переплата)' : 'Долг на конец',
                totalDebt < -0.01 ? totalDebt.abs() : totalDebt,
                totalDebt > 0.01 ? AppTheme.red(ctx) : (totalDebt < -0.01 ? Colors.teal : AppTheme.green(ctx)),
                isDark,
              ),
            ]),
            if (visibleServices.isNotEmpty) ...[
              const SizedBox(height: 16), const Divider(), const SizedBox(height: 8),
              Text('По услугам', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: theme.colorScheme.primary)),
              const SizedBox(height: 8),
              ...visibleServices.map((svc) {
                final label = svc['label']?.toString() ?? '—';
                final ch = (svc['charged'] as num?)?.toDouble() ?? 0;
                final pd = (svc['paid'] as num?)?.toDouble() ?? 0;
                final de = (svc['debt_end'] as num?)?.toDouble() ?? 0;
                return Container(
                  margin: const EdgeInsets.only(bottom: 6),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    color: isDark ? theme.colorScheme.surfaceContainerHigh : Colors.grey.shade50,
                  ),
                  child: Row(
                    children: [
                      Expanded(flex: 3, child: Text(label,
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600))),
                      Expanded(flex: 2, child: Text(fmtRub(ch),
                          style: TextStyle(fontSize: 10.5, color: AppTheme.accent(ctx)), textAlign: TextAlign.right)),
                      Expanded(flex: 2, child: Text(fmtRub(pd),
                          style: TextStyle(fontSize: 10.5, color: AppTheme.green(ctx)), textAlign: TextAlign.right)),
                      Expanded(flex: 2, child: Text(fmtRub(de),
                          style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600,
                              color: de > 0 ? AppTheme.red(ctx) : AppTheme.green(ctx)), textAlign: TextAlign.right)),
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
