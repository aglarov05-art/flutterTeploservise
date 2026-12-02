import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:dio/dio.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import '../services/base_api_service.dart';
import '../services/file_export_helper.dart';
import '../widgets/ios_ui.dart';
import '../utils/app_theme.dart';
import 'cashier_detail/cashier_detail_screen.dart';
import 'reports/report_sections/debt_aging_section.dart';
import 'reports/report_sections/executive_summary_section.dart';
import 'reports/report_utils.dart';

/// Экран отчётов и реестров — 7 аналитических отчётов + экспорт.
/// Каждый отчёт показывает принципиально разную аналитику,
/// используя различные данные из API.
class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key});

  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen> {
  String? _selectedPeriod;
  bool _rangeMode = false;
  String? _selectedPeriodFrom;
  String? _selectedPeriodTo;
  int? _selectedLocationId;
  String _selectedLocationName = 'Все дома';
  List<String> _periods = [];
  Map<String, Map<String, dynamic>> _periodMeta = {};
  String? _openPeriodHint; // Если последний месяц открыт с 0 ₽ оплат
  String? _defaultClosedPeriod;

  // Текущий отчёт
  Map<String, dynamic>? _reportData;
  bool _isLoading = false;
  bool _isExporting = false;
  bool _loadingPeriods = true;
  String? _error;
  String? _periodsError;

  // Фильтры реестра квитанций и должников (храним в State, чтобы не сбрасывались при rebuild)
  final TextEditingController _receiptsSearchController = TextEditingController();
  final TextEditingController _houseSummarySearchController = TextEditingController();
  String _receiptsStatusFilter = 'all'; // all | paid | paid_with_debt | partial | open_current | unpaid | overpaid
  bool _debtorsOnlyOverdue = true;

  bool _isPeriodOpen(String? period) {
    if (period == null) return false;
    final meta = _periodMeta[period];
    if (meta == null) return false;
    return meta['is_closed'] == false;
  }

  String _activePeriodLabel() {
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

  @override
  void initState() {
    super.initState();
    _loadPeriods();
  }

  @override
  void dispose() {
    _receiptsSearchController.dispose();
    _houseSummarySearchController.dispose();
    super.dispose();
  }

  Future<void> _loadPeriods() async {
    setState(() { _loadingPeriods = true; _periodsError = null; });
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
          final pd = m['period_date']?.toString();
          if (pd != null && pd.isNotEmpty) {
            periods.add(pd);
            metaMap[pd] = m;
          }
        }
        if (bpMaps.isNotEmpty) {
          final smartDefault = pickDefaultReportPeriod(bpMaps);
          final newest = bpMaps.first['period_date']?.toString();
          if (smartDefault != null && newest != null && smartDefault != newest) {
            openHint = newest;
            defaultClosed = smartDefault;
          }
        }
      } catch (_) {
        // Fallback ниже на /payment-documents/periods
      }

      if (periods.isEmpty) {
        final resp = await dio.get('/payment-documents/periods');
        final data = resp.data;
        if (data is List) {
          periods = data.map((e) => e.toString()).toList();
        }
      }

      setState(() {
        _periods = periods;
        _periodMeta = metaMap;
        _openPeriodHint = openHint;
        _defaultClosedPeriod = defaultClosed;
        if (periods.isNotEmpty && _selectedPeriod == null) {
          _selectedPeriod = defaultClosed ?? periods.first;
        }
        if (periods.isNotEmpty) {
          _selectedPeriodTo ??= _selectedPeriod ?? periods.first;
          _selectedPeriodFrom ??= periods.last;
        }
      });
    } catch (e) {
      debugPrint('❌ Ошибка загрузки периодов: $e');
      setState(() => _periodsError = 'Не удалось загрузить периоды');
    }
    setState(() => _loadingPeriods = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Реестры и отчёты'),
        actions: [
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
          _buildFilters(theme, isDark),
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
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: IosEmptyState(
                            icon: Icons.error_outline,
                            title: 'Ошибка',
                            subtitle: _error!,
                            action: FilledButton(
                              onPressed: () => setState(() { _reportData = null; _error = null; }),
                              child: const Text('Назад'),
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
    );
  }

  Widget _buildFilters(ThemeData theme, bool isDark) {
    final activePeriod = _rangeMode ? _selectedPeriodTo : _selectedPeriod;
    final viewingOpen = !_rangeMode && _isPeriodOpen(activePeriod);
    final showOpenSwitchBanner = !_rangeMode &&
        _openPeriodHint != null &&
        _selectedPeriod != null &&
        _selectedPeriod != _openPeriodHint;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              // Режим: Месяц / Диапазон
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('Месяц', style: TextStyle(fontSize: 11))),
                  ButtonSegment(value: true, label: Text('Период', style: TextStyle(fontSize: 11))),
                ],
                selected: {_rangeMode},
                onSelectionChanged: (v) {
                  final nextRange = v.first;
                  setState(() {
                    _rangeMode = nextRange;
                    if (_rangeMode && _periods.isNotEmpty) {
                      _selectedPeriodTo ??= _selectedPeriod ?? _periods.first;
                      _selectedPeriodFrom ??= _periods.last;
                    }
                  });
                  if (_reportData != null) {
                    final type = _reportData!['type'] as String?;
                    if (type != null) _loadReport(type);
                  }
                },
                style: ButtonStyle(
                  visualDensity: VisualDensity.compact,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
              const SizedBox(width: 8),
              // Дом
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius),
                  onTap: _selectLocation,
                  child: InputDecorator(
                    decoration: const InputDecoration(
                      labelText: 'Дом',
                      isDense: true,
                      prefixIcon: Icon(Icons.home_outlined, size: 18),
                    ),
                    child: Text(
                      _selectedLocationName,
                      style: const TextStyle(fontSize: 13),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (!_rangeMode)
            InkWell(
              borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius),
              onTap: () => _showPeriodPicker(),
              child: InputDecorator(
                decoration: InputDecoration(
                  labelText: 'Период',
                  isDense: true,
                  prefixIcon: const Icon(Icons.calendar_month, size: 18),
                  suffixIcon: _selectedPeriod != null && _periodMeta.containsKey(_selectedPeriod)
                      ? Padding(
                          padding: const EdgeInsets.only(right: 10),
                          child: Align(
                            alignment: Alignment.centerRight,
                            widthFactor: 1,
                            child: IosStatusPill(
                              label: _isPeriodOpen(_selectedPeriod) ? 'Открыт' : 'Закрыт',
                              color: _isPeriodOpen(_selectedPeriod)
                                  ? AppTheme.orange(context)
                                  : AppTheme.green(context),
                            ),
                          ),
                        )
                      : null,
                ),
                child: Text(
                  _selectedPeriod != null ? _formatPeriodString(_selectedPeriod!) : 'Выберите',
                  style: const TextStyle(fontSize: 13.5),
                ),
              ),
            )
          else
            Row(
              children: [
                Expanded(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius),
                    onTap: () => _showPeriodPicker(target: 'from'),
                    child: InputDecorator(
                      decoration: const InputDecoration(
                        labelText: 'От',
                        isDense: true,
                        prefixIcon: Icon(Icons.calendar_today, size: 16),
                      ),
                      child: Text(
                        _selectedPeriodFrom != null ? _formatPeriodString(_selectedPeriodFrom!) : 'Начало',
                        style: const TextStyle(fontSize: 13),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius),
                    onTap: () => _showPeriodPicker(target: 'to'),
                    child: InputDecorator(
                      decoration: const InputDecoration(
                        labelText: 'До',
                        isDense: true,
                        prefixIcon: Icon(Icons.event, size: 16),
                      ),
                      child: Text(
                        _selectedPeriodTo != null ? _formatPeriodString(_selectedPeriodTo!) : 'Конец',
                        style: const TextStyle(fontSize: 13),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ),
              ],
            ),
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
                      '${_formatPeriodString(_openPeriodHint!)} открыт (оплат 0 ₽) — выбран закрытый ${_formatPeriodString(_selectedPeriod!)}.',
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
                      if (_reportData != null) {
                        final type = _reportData!['type'] as String?;
                        if (type != null) _loadReport(type);
                      }
                    },
                    child: const Text('Открыть', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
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
                        if (_reportData != null) {
                          final type = _reportData!['type'] as String?;
                          if (type != null) _loadReport(type);
                        }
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

  // ═══════════════════════════════════════════════════════════════════
  // КАТАЛОГ ОТЧЁТОВ
  // ═══════════════════════════════════════════════════════════════════

  Widget _buildReportCatalog(ThemeData theme, bool isDark) {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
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
          AppTheme.systemIndigo,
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
          Colors.deepPurple,
          [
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
          Colors.brown,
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

  Future<void> _loadReport(String type) async {
    // Проверяем необходимость периода
    final needsPeriod = type != 'benefit_stats' && type != 'monthly' && type != 'debt_aging';
    if (needsPeriod && _selectedPeriod == null) {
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

    // Экспорт в Excel — отдельная логика
    if (type == 'export_xlsx') {
      await _exportXlsx();
      return;
    }

    // Статистика льгот
    if (type == 'benefit_stats') {
      await _loadBenefitStats();
      return;
    }

    // Помесячная динамика
    if (type == 'monthly') {
      await _loadMonthlyDynamics();
      return;
    }

    // Старение долгов и дисциплина
    if (type == 'debt_aging') {
      await _loadDebtAging();
      return;
    }

    // Список неплательщиков (обогащённый, со сроками неоплаты и Парето)
    if (type == 'debtors') {
      await _loadDebtorsEnriched();
      return;
    }

    // Сводка по домам
    if (type == 'house_summary') {
      await _loadHouseSummary();
      return;
    }

    // Оборотная ведомость и реестр квитанций
    setState(() { _isLoading = true; _error = null; _reportData = null; });

    try {
      final dio = ref.read(dioProvider);
      final targetPeriod = _rangeMode ? (_selectedPeriodTo ?? _selectedPeriod) : _selectedPeriod;
      final params = <String, dynamic>{
        'period_date': ?targetPeriod,
        'sort_by': 'debt_end',
        'sort_order': 'desc',
      };
      if (_selectedLocationId != null) params['location_id'] = _selectedLocationId;

      // Статистика
      final resp = await dio.get('/payment-documents/statistics', queryParameters: {
        'period_date': ?targetPeriod,
        if (_selectedLocationId != null) 'location_id': _selectedLocationId,
        if (type == 'debtors') 'has_debt': true,
      });

      // Документы (для реестра квитанций или детализации за месяц)
      final docsResp = await dio.get('/payment-documents/', queryParameters: {
        ...params,
        'limit': 2000,
        if (type == 'debtors') 'has_debt': true,
      });

      // Серверная оборотная ведомость (поддерживает и месяц, и диапазон, включает доп. услуги и сверку сальдо)
      Map<String, dynamic>? serverTurnover;
      if (type == 'turnover') {
        try {
          final tParams = <String, dynamic>{
            if (_selectedLocationId != null) 'location_id': _selectedLocationId,
          };
          if (_rangeMode && _selectedPeriodFrom != null && _selectedPeriodTo != null) {
            tParams['period_from'] = _selectedPeriodFrom;
            tParams['period_to'] = _selectedPeriodTo;
          } else if (targetPeriod != null) {
            tParams['period_date'] = targetPeriod;
          }
          final tResp = await dio.get(
            '/payment-documents/reports/turnover',
            queryParameters: tParams,
          );
          if (tResp.data is Map) {
            serverTurnover = Map<String, dynamic>.from(tResp.data as Map);
          }
        } catch (_) {}
      }

      final docsData = docsResp.data;
      final List docsList = docsData is List
          ? docsData
          : (docsData is Map ? (docsData['items'] ?? []) : []);

      setState(() {
        _reportData = {
          'stats': resp.data,
          'docs': docsList,
          'turnover': serverTurnover,
          'is_open_period': _isPeriodOpen(targetPeriod),
          'type': type,
        };
      });
    } catch (e) {
      setState(() => _error = e.toString());
    }
    setState(() => _isLoading = false);
  }

  Future<void> _loadBenefitStats() async {
    setState(() { _isLoading = true; _error = null; _reportData = null; });
    try {
      final dio = ref.read(dioProvider);
      final targetPeriod = _rangeMode ? (_selectedPeriodTo ?? _selectedPeriod) : _selectedPeriod;
      final params = <String, dynamic>{
        if (_selectedLocationId != null) 'location_id': _selectedLocationId,
        'period_date': ?targetPeriod,
      };
      final resp = await dio.get('/benefits/summary', queryParameters: params);
      final data = resp.data is Map ? Map<String, dynamic>.from(resp.data as Map) : <String, dynamic>{};
      setState(() {
        _reportData = {
          'summary': data,
          'benefits': (data['items'] as List?) ?? [],
          'by_category': (data['by_category'] as List?) ?? [],
          'type': 'benefit_stats',
        };
      });
    } catch (e) {
      setState(() => _error = '$e');
    } finally {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _loadMonthlyDynamics() async {
    setState(() { _isLoading = true; _error = null; _reportData = null; });
    try {
      final dio = ref.read(dioProvider);
      final params = <String, dynamic>{'months': 36};
      if (_selectedLocationId != null) params['location_id'] = _selectedLocationId;
      final resp = await dio.get('/payment-documents/reports/monthly-dynamics', queryParameters: params);
      setState(() {
        _reportData = {'periods': resp.data, 'type': 'monthly'};
      });
    } catch (e) {
      setState(() => _error = '$e');
    } finally {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _loadDebtAging() async {
    setState(() { _isLoading = true; _error = null; _reportData = null; });
    try {
      final dio = ref.read(dioProvider);
      final targetPeriod = _rangeMode ? (_selectedPeriodTo ?? _selectedPeriod) : _selectedPeriod;
      final params = <String, dynamic>{
        'period_date': ?targetPeriod,
        if (_selectedLocationId != null) 'location_id': _selectedLocationId,
      };
      final resp = await dio.get('/payment-documents/reports/debt-aging', queryParameters: params);
      setState(() {
        _reportData = {'aging': resp.data, 'type': 'debt_aging'};
      });
    } catch (e) {
      setState(() => _error = '$e');
    } finally {
      setState(() => _isLoading = false);
    }
  }

  String _debtorAgingFilter = 'all';

  Future<void> _loadDebtorsEnriched() async {
    setState(() { _isLoading = true; _error = null; _reportData = null; _debtorAgingFilter = 'all'; });
    try {
      final dio = ref.read(dioProvider);
      final targetPeriod = _rangeMode ? (_selectedPeriodTo ?? _selectedPeriod) : _selectedPeriod;
      final params = <String, dynamic>{
        'period_date': ?targetPeriod,
        if (_selectedLocationId != null) 'location_id': _selectedLocationId,
        'only_overdue': _debtorsOnlyOverdue,
        'limit': 2000,
      };
      final resp = await dio.get('/payment-documents/reports/debtors', queryParameters: params);
      final data = resp.data as Map<String, dynamic>? ?? {};
      setState(() {
        _reportData = {
          'docs': (data['items'] as List?) ?? [],
          'summary': (data['summary'] as Map?)?.cast<String, dynamic>() ?? {},
          'is_open_period': data['is_open_period'] == true,
          'only_overdue': data['only_overdue'] != false,
          'type': 'debtors',
        };
      });
    } catch (e) {
      setState(() => _error = '$e');
    } finally {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _loadHouseSummary() async {
    final targetPeriod = _rangeMode ? (_selectedPeriodTo ?? _selectedPeriod) : _selectedPeriod;
    if (targetPeriod == null) return;
    setState(() { _isLoading = true; _error = null; _reportData = null; });
    try {
      final dio = ref.read(dioProvider);

      final params = <String, dynamic>{};
      if (_rangeMode && _selectedPeriodFrom != null && _selectedPeriodTo != null) {
        params['period_from'] = _selectedPeriodFrom;
        params['period_to'] = _selectedPeriodTo;
      } else {
        params['period_date'] = targetPeriod;
      }
      if (_selectedLocationId != null) params['location_id'] = _selectedLocationId;

      final resp = await dio.get('/payment-documents/collection-analytics', queryParameters: params);
      final data = resp.data as Map<String, dynamic>? ?? {};
      final houses = (data['houses'] as List?)?.cast<Map<String, dynamic>>() ?? [];
      final totals = data['totals'] as Map<String, dynamic>? ?? {};

      setState(() {
        _reportData = {'houses': houses, 'totals': totals, 'type': 'house_summary'};
      });
    } catch (e) {
      setState(() => _error = '$e');
    } finally {
      setState(() => _isLoading = false);
    }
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

  // ─── Кнопка «Назад» + PDF (общая) ───
  Widget _reportHeader(String title, {String? subtitle}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => setState(() { _reportData = null; }),
          ),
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
            icon: Icon(Icons.picture_as_pdf, color: AppTheme.red(context)),
            tooltip: 'Экспорт в PDF',
            onPressed: _isExporting ? null : () => _exportReportPdf(title),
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
    const services = ['heating', 'hot_water', 'maintenance', 'waste', 'odn_electricity', 'odn_water'];
    final serviceLabels = <String, String>{
      'heating': 'Отопление',
      'hot_water': 'ГВС',
      'maintenance': 'Содержание',
      'waste': 'ТБО',
      'odn_electricity': 'ОДН (эл)',
      'odn_water': 'ОДН (вода)',
    };

    // Итоги по услугам: предпочитаем серверную агрегацию (/reports/turnover),
    // т.к. она включает доп. услуги и не ограничена лимитом выборки.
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
    } else {
      for (final svc in services) {
        double totalCharged = 0, totalPaid = 0, totalDebt = 0;
        for (final doc in docs) {
          totalCharged += (doc['charged_$svc'] as num?)?.toDouble() ?? 0;
          totalPaid += (doc['paid_$svc'] as num?)?.toDouble() ?? 0;
          totalDebt += (doc['debt_${svc}_end'] as num?)?.toDouble() ?? 0;
        }
        serviceTotals[svc] = {'charged': totalCharged, 'paid': totalPaid, 'debt': totalDebt};
        displayServices.add(svc);
      }
    }

    final headerCount = serverTotal?['unique_accounts'] ?? serverTotal?['docs_count'] ?? docs.length;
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

    return Column(
      children: [
        _reportHeader('Оборотная ведомость', subtitle: subtitleText),
        const Divider(height: 1),
        // Балансовая шапка (только если пришли расширенные данные сервера)
        if (serverTotal != null) ...[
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
                    if (tRecalc.abs() > 0.01)
                      _miniBalance('Перер.', '${tRecalc >= 0 ? "+" : "−"}${fmtRub(tRecalc.abs())}', AppTheme.orange(context)),
                    if (tBalAdj.abs() > 0.01)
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
                    if (tGrossDebt > 0 && tOverpay > 0.01)
                      _badge('Долг: ${fmtRub(tGrossDebt)} · Аванс: ${fmtRub(tOverpay)}', Colors.blueGrey),
                  ],
                ),
                if (tPaid > 0.01 && (tPaidCur > 0.01 || tPaidOld > 0.01 || tPaidAdv > 0.01)) ...[
                  const SizedBox(height: 5),
                  Text(
                    'Деньги: текущие ${fmtRub(tPaidCur)}'
                    '${tPaidOld > 0.01 ? ' · прошлые долги ${fmtRub(tPaidOld)}' : ''}'
                    '${tPaidAdv > 0.01 ? ' · аванс ${fmtRub(tPaidAdv)}' : ''}',
                    style: TextStyle(fontSize: 10.5, color: theme.colorScheme.onSurfaceVariant),
                  ),
                ],
                if (tBalAdj.abs() > 0.01 && adjAccounts.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    childrenPadding: const EdgeInsets.only(top: 4),
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    title: Text(
                      'Расхождения стыка сальдо ($tAdjCnt Л/С · ${tBalAdj >= 0 ? "+" : "−"}${fmtRub(tBalAdj.abs())})',
                      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Colors.deepPurple),
                    ),
                    children: adjAccounts.take(15).map((a) {
                      final adj = (a['adjustment'] as num?)?.toDouble() ?? 0;
                      return InkWell(
                        onTap: () => _openAccountCard(a['doc_id']),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '${a['fio'] ?? '—'} (ЛС ${a['account_number'] ?? ''})',
                                  style: const TextStyle(fontSize: 11),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              Text(
                                '${adj >= 0 ? "+" : "−"}${fmtRub(adj.abs())}',
                                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Colors.deepPurple),
                              ),
                              const SizedBox(width: 4),
                              const Icon(Icons.open_in_new, size: 13, color: Colors.grey),
                            ],
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ],
              ],
            ),
          ),
          const Divider(height: 1),
        ],
        // Сводка по услугам (горизонтально прокручиваемая)
        SizedBox(
          height: 122,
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
                width: 162,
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
                    Text('Нач: ${fmtRub(t['charged']!)}', style: TextStyle(fontSize: 10.5, color: AppTheme.accent(context))),
                    Text('Опл: ${fmtRub(t['paid']!)}', style: TextStyle(fontSize: 10.5, color: AppTheme.green(context))),
                    Text('Долг: ${fmtRub(t['debt']!)}',
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700,
                        color: t['debt']! > 0 ? AppTheme.red(context) : AppTheme.green(context))),
                  ],
                ),
              );
            }).toList(),
          ),
        ),
        const Divider(height: 1),
        // Таблица абонентов с раскрытием по услугам и переходом в карточку ЛС
        Expanded(
          child: docs.isEmpty
              ? const Center(child: Text('Нет данных'))
              : ListView.builder(
                  padding: const EdgeInsets.all(8),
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
                    final extraCharges = (doc['extra_charges'] as List?) ?? const [];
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
                        title: Text(fio, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                          'ЛС: $accountNumber • Нач: ${fmtRub(docStart)} • +${fmtRub(docCharged)} / −${fmtRub(docPaid)}'
                          '${docRecalc.abs() > 0.01 ? ' • перер. ${docRecalc >= 0 ? "+" : "−"}${fmtRub(docRecalc.abs())}' : ''}',
                          style: TextStyle(fontSize: 10.5, color: theme.colorScheme.onSurfaceVariant),
                        ),
                        trailing: Text(
                          docEnd < -0.01
                              ? 'Аванс ${fmtRub(-docEnd)}'
                              : fmtRub(docEnd),
                          style: TextStyle(
                            fontSize: 12.5, fontWeight: FontWeight.w700,
                            color: docEnd > 0.01 ? AppTheme.red(context) : AppTheme.green(context),
                          ),
                        ),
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
                                final ds = (doc['debt_${svc}_start'] as num?)?.toDouble() ?? 0;
                                final ch = (doc['charged_$svc'] as num?)?.toDouble() ?? 0;
                                final pd = (doc['paid_$svc'] as num?)?.toDouble() ?? 0;
                                final de = (doc['debt_${svc}_end'] as num?)?.toDouble() ?? 0;
                                return ds != 0 || ch != 0 || pd != 0 || de != 0;
                              }).map((svc) {
                                final ds = (doc['debt_${svc}_start'] as num?)?.toDouble() ?? 0;
                                final ch = (doc['charged_$svc'] as num?)?.toDouble() ?? 0;
                                final pd = (doc['paid_$svc'] as num?)?.toDouble() ?? 0;
                                final de = (doc['debt_${svc}_end'] as num?)?.toDouble() ?? 0;
                                return TableRow(children: [
                                  Padding(padding: const EdgeInsets.all(4), child: Text(serviceLabels[svc] ?? svc, style: const TextStyle(fontSize: 10.5))),
                                  Padding(padding: const EdgeInsets.all(4), child: Text(fmtMoneyExact(ds), style: TextStyle(fontSize: 10, color: theme.colorScheme.onSurfaceVariant), textAlign: TextAlign.right)),
                                  Padding(padding: const EdgeInsets.all(4), child: Text(fmtMoneyExact(ch), style: const TextStyle(fontSize: 10), textAlign: TextAlign.right)),
                                  Padding(padding: const EdgeInsets.all(4), child: Text(fmtMoneyExact(pd), style: TextStyle(fontSize: 10, color: AppTheme.green(context)), textAlign: TextAlign.right)),
                                  Padding(padding: const EdgeInsets.all(4), child: Text(fmtMoneyExact(de),
                                    style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: de > 0.01 ? AppTheme.red(context) : AppTheme.green(context)), textAlign: TextAlign.right)),
                                ]);
                              }),
                              ...extraCharges.whereType<Map>().map((ec) {
                                final name = ec['name']?.toString() ?? ec['service_name']?.toString() ?? 'Доп. услуга';
                                final ds = (ec['debt_start'] as num?)?.toDouble() ?? 0;
                                final ch = (ec['charged'] as num?)?.toDouble() ?? 0;
                                final pd = (ec['paid'] as num?)?.toDouble() ?? 0;
                                final de = (ec['debt_end'] as num?)?.toDouble() ?? 0;
                                return TableRow(children: [
                                  Padding(padding: const EdgeInsets.all(4), child: Text(name, style: const TextStyle(fontSize: 10.5))),
                                  Padding(padding: const EdgeInsets.all(4), child: Text(fmtMoneyExact(ds), style: TextStyle(fontSize: 10, color: theme.colorScheme.onSurfaceVariant), textAlign: TextAlign.right)),
                                  Padding(padding: const EdgeInsets.all(4), child: Text(fmtMoneyExact(ch), style: const TextStyle(fontSize: 10), textAlign: TextAlign.right)),
                                  Padding(padding: const EdgeInsets.all(4), child: Text(fmtMoneyExact(pd), style: TextStyle(fontSize: 10, color: AppTheme.green(context)), textAlign: TextAlign.right)),
                                  Padding(padding: const EdgeInsets.all(4), child: Text(fmtMoneyExact(de),
                                    style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: de > 0.01 ? AppTheme.red(context) : AppTheme.green(context)), textAlign: TextAlign.right)),
                                ]);
                              }),
                              if (docRecalc.abs() > 0.01)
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
      ],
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
    if (neverPaid || bucket == 'never_paid') return const Color(0xFF4B5563);
    if (bucket == '12_plus' || streak >= 12) return const Color(0xFF7C3AED);
    if (bucket == '6_11' || streak >= 6) return AppTheme.red(context);
    if (bucket == '3_5' || streak >= 3) return AppTheme.orange(context);
    if (bucket == 'paying_partial') return AppTheme.accent(context);
    return AppTheme.orange(context);
  }

  Widget _buildDebtorsResult(ThemeData theme, bool isDark) {
    final summary = (_reportData?['summary'] as Map?)?.cast<String, dynamic>() ?? {};
    final allDocs = (_reportData?['docs'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final isOpenPeriod = _reportData?['is_open_period'] == true;

    final courtReadyCount = allDocs.where((d) => d['court_order_ready'] == true).length;
    final sidRiskCount = allDocs.where((d) => ((d['sid_over_36m_debt'] as num?)?.toDouble() ?? 0) > 0.01).length;
    final tokenCount = allDocs.where((d) => d['token_payment'] == true).length;

    final debtors = switch (_debtorAgingFilter) {
      'all' => allDocs,
      'court_ready' => allDocs.where((d) => d['court_order_ready'] == true).toList(),
      'sid_risk' => allDocs.where((d) => ((d['sid_over_36m_debt'] as num?)?.toDouble() ?? 0) > 0.01).toList(),
      'token_payment' => allDocs.where((d) => d['token_payment'] == true).toList(),
      _ => allDocs.where((d) => d['aging_bucket']?.toString() == _debtorAgingFilter).toList(),
    };

    final grossDebt = (summary['gross_debt'] as num?)?.toDouble() ??
        allDocs.fold<double>(0, (s, d) => s + ((d['total_debt_end'] as num?)?.toDouble() ?? 0));
    final overdueTotal = (summary['overdue_debt_total'] as num?)?.toDouble() ?? grossDebt;
    final totalDebtors = allDocs.length;
    final chronicCount = (summary['chronic_debtors_count'] as num?)?.toInt() ?? 0;
    final chronicSum = (summary['chronic_debt_sum'] as num?)?.toDouble() ?? 0;
    final chronicShare = (summary['chronic_debt_share'] as num?)?.toDouble() ?? 0;
    final sidSum = (summary['sid_over_36m_sum'] as num?)?.toDouble() ?? 0;
    final courtSum = (summary['court_ready_sum'] as num?)?.toDouble() ?? 0;
    final pareto = (summary['pareto'] as Map?)?.cast<String, dynamic>() ?? {};
    final top10Share = (pareto['top10_share_pct'] as num?)?.toDouble() ?? 0;

    final agingGroups = ((summary['aging_groups'] as List?) ?? const [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();

    final targetPeriod = _rangeMode ? (_selectedPeriodTo ?? _selectedPeriod ?? '') : (_selectedPeriod ?? '');

    return Column(
      children: [
        _reportHeader(
          'Список неплательщиков',
          subtitle: '${_formatPeriodString(targetPeriod)} • $totalDebtors должников'
              '${isOpenPeriod ? (_debtorsOnlyOverdue ? ' (только просрочка)' : ' (вкл. текущий)') : ''}',
        ),
        const Divider(height: 1),
        // Сводка: просрочка/долг, судебные, риск СИД, хроники
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          color: theme.colorScheme.surfaceContainerHighest.withAlpha(isDark ? 45 : 75),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  _statChip(isOpenPeriod ? 'Просрочено' : 'Валовой долг', fmtRub(isOpenPeriod ? overdueTotal : grossDebt), AppTheme.red(context)),
                  _statChip('На суд. приказ', '$courtReadyCount (${fmtMoney(courtSum)}₽)', AppTheme.systemIndigo),
                  _statChip('Риск СИД >36м', '$sidRiskCount (${fmtMoney(sidSum)}₽)', sidRiskCount > 0 ? AppTheme.red(context) : Colors.grey),
                ],
              ),
              if (chronicCount > 0 || top10Share > 0) ...[
                const SizedBox(height: 6),
                Text(
                  'Хроники (6+ мес. / никогда): $chronicCount ЛС · ${fmtRub(chronicSum)} (${chronicShare.toStringAsFixed(0)}%)'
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
                        _loadDebtorsEnriched();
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
                  label: Text('Все ($totalDebtors)', style: const TextStyle(fontSize: 11)),
                  selected: _debtorAgingFilter == 'all',
                  onSelected: (_) => setState(() => _debtorAgingFilter = 'all'),
                  visualDensity: VisualDensity.compact,
                ),
              ),
              if (courtReadyCount > 0)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text('На суд. приказ ($courtReadyCount)', style: const TextStyle(fontSize: 11)),
                    selected: _debtorAgingFilter == 'court_ready',
                    selectedColor: AppTheme.systemIndigo.withAlpha(55),
                    onSelected: (_) => setState(() => _debtorAgingFilter = 'court_ready'),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
              if (sidRiskCount > 0)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text('Риск СИД >36м ($sidRiskCount)', style: const TextStyle(fontSize: 11)),
                    selected: _debtorAgingFilter == 'sid_risk',
                    selectedColor: AppTheme.red(context).withAlpha(55),
                    onSelected: (_) => setState(() => _debtorAgingFilter = 'sid_risk'),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
              if (tokenCount > 0)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text('Символ. оплата ($tokenCount)', style: const TextStyle(fontSize: 11)),
                    selected: _debtorAgingFilter == 'token_payment',
                    selectedColor: AppTheme.orange(context).withAlpha(55),
                    onSelected: (_) => setState(() => _debtorAgingFilter = 'token_payment'),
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
                    onSelected: (_) => setState(() => _debtorAgingFilter = key),
                    visualDensity: VisualDensity.compact,
                  ),
                );
              }),
            ],
          ),
        ),
        const Divider(height: 1),
        // Список должников (клик → карточка ЛС)
        Expanded(
          child: debtors.isEmpty
              ? const Center(child: Text('Нет должников по выбранному фильтру 🎉'))
              : ListView.builder(
                  padding: const EdgeInsets.all(8),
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
                    final partial = doc['is_paying_partially'] == true;
                    final debtMonths = (doc['debt_in_months'] as num?)?.toDouble() ?? 0;
                    final lastPaid = doc['last_paid_label']?.toString() ?? '—';
                    final oldestLabel = doc['oldest_unpaid_label']?.toString();
                    final oldestAge = (doc['oldest_debt_age_months'] as num?)?.toInt() ?? 0;
                    final sidDebt = (doc['sid_over_36m_debt'] as num?)?.toDouble() ?? 0;
                    final courtReady = doc['court_order_ready'] == true;
                    final tokenPay = doc['token_payment'] == true;

                    final severityColor = _debtorAgingColor(bucket, neverPaid, streak);
                    final ageBadge = neverPaid
                        ? 'Никогда не платил'
                        : (partial
                            ? 'Гасит частями'
                            : (streak > 0 ? 'Не платит $streak мес.' : 'Текущий долг'));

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
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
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
                                        if (sidDebt > 0.01)
                                          _badge('СИД >36м: ${fmtRub(sidDebt)}', AppTheme.red(context)),
                                        if (tokenPay)
                                          _badge('Символ. оплата', AppTheme.orange(context)),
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
                                    fmtRub(isOpenPeriod ? overdue : debt),
                                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: severityColor),
                                  ),
                                  if (isOpenPeriod && (debt - overdue).abs() > 0.01)
                                    Text(
                                      'всего ${fmtRub(debt)}',
                                      style: TextStyle(fontSize: 9.5, color: theme.colorScheme.onSurfaceVariant),
                                    ),
                                  Text(
                                    'нач. ${fmtRub(charged)}',
                                    style: TextStyle(fontSize: 10, color: theme.colorScheme.onSurfaceVariant),
                                  ),
                                  if (paid > 0.01)
                                    Text(
                                      'опл. +${fmtRub(paid)}',
                                      style: TextStyle(fontSize: 10, color: AppTheme.green(context), fontWeight: FontWeight.w600),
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
      ],
    );
  }

  // ═══════════════════════════════════════════════════════════════════
  // 3. СВОДКА ПО ДОМАМ (с аналитикой собираемости)
  // ═══════════════════════════════════════════════════════════════════

  String _houseSummarySearch = '';

  Widget _buildHouseSummaryResult(ThemeData theme, bool isDark) {
    final allHouses = (_reportData?['houses'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final totals = _reportData?['totals'] as Map<String, dynamic>? ?? {};

    // Фильтрация по поиску
    List<Map<String, dynamic>> houses;
    if (_houseSummarySearch.isEmpty) {
      houses = allHouses;
    } else {
      final q = _houseSummarySearch.toLowerCase();
      houses = allHouses.where((h) {
        final name = (h['name'] ?? '').toString().toLowerCase();
        return name.contains(q);
      }).toList();
    }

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

    return Column(
      children: [
        _reportHeader('Сводка по домам',
          subtitle: '${_activePeriodLabel()} • ${allHouses.length} домов, $totalAccounts Л/С'),
        const Divider(height: 1),
        // Итоги
        Container(
          padding: const EdgeInsets.all(12),
          color: theme.colorScheme.surfaceContainerHighest.withAlpha(80),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  _statChip('Охват ЛС', '$totalPaidAccounts/$totalAccounts (${payersShare.toStringAsFixed(0)}%)',
                      payersShare >= 70 ? AppTheme.green(context) : AppTheme.orange(context)),
                  _statChip('Тек. сбор', '${collPct.toStringAsFixed(1)}%',
                      collPct >= 80 ? AppTheme.green(context) : collPct >= 50 ? AppTheme.orange(context) : AppTheme.red(context)),
                  _statChip('Поступ./Нач.', '${cashflowPct.toStringAsFixed(0)}%', AppTheme.systemIndigo),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  _statChip('Начислено', '${totalCharged.toStringAsFixed(0)} ₽', AppTheme.accent(context)),
                  _statChip('Поступило', '${totalPaidSum.toStringAsFixed(0)} ₽', AppTheme.green(context)),
                  _statChip('Валовой долг', '${totalDebt.toStringAsFixed(0)} ₽', totalDebt > 0 ? AppTheme.red(context) : AppTheme.green(context)),
                ],
              ),
              if (chronicCount > 0 || totalUnpaid > 0) ...[
                const SizedBox(height: 6),
                Text(
                  'Не платили: $totalUnpaid ЛС'
                  '${chronicCount > 0 ? ' • Хроники 6+ мес.: $chronicCount ЛС (${chronicSum.toStringAsFixed(0)} ₽ · ${chronicShare.toStringAsFixed(0)}% долга)' : ''}',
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
            hintText: 'Поиск по дому (например: 35 или Ленина)',
            onChanged: (q) => setState(() => _houseSummarySearch = q),
          ),
        ),
        // Дома
        Expanded(
          child: houses.isEmpty
              ? Center(child: Text(_houseSummarySearch.isNotEmpty ? 'Ничего не найдено' : 'Нет данных'))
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
                              periodDate: _rangeMode ? _selectedPeriodTo : _selectedPeriod,
                              dioProvider: dioProvider,
                              ref: ref,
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
                                  _badge('Платили: $paidAcc/$totalAcc', AppTheme.green(context)),
                                  if (unpaidAcc > 0) _badge('Без оплаты: $unpaidAcc', AppTheme.red(context)),
                                  if (hChronic > 0)
                                    _badge('Хроники 6+: $hChronic (${hChronicShare.toStringAsFixed(0)}% долга)', Colors.deepPurple),
                                  if (hCourtCnt > 0)
                                    _badge('Под суд: $hCourtCnt ЛС', AppTheme.systemIndigo),
                                  if (hSidSum > 0.01)
                                    _badge('Риск СИД: ${fmtRub(hSidSum)}', AppTheme.red(context)),
                                  if (cashflow > 100.5)
                                    _badge('Приток: ${cashflow.toStringAsFixed(0)}%', AppTheme.systemIndigo),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Row(
                                children: [
                                  Expanded(child: Column(children: [
                                    Text(fmtRub(charged), style: TextStyle(color: AppTheme.accent(context), fontWeight: FontWeight.bold, fontSize: 12.5)),
                                    const Text('Начислено', style: TextStyle(fontSize: 10, color: Colors.grey)),
                                  ])),
                                  Expanded(child: Column(children: [
                                    Text(fmtRub(paid), style: TextStyle(color: AppTheme.green(context), fontWeight: FontWeight.bold, fontSize: 12.5)),
                                    const Text('Поступило', style: TextStyle(fontSize: 10, color: Colors.grey)),
                                  ])),
                                  Expanded(child: Column(children: [
                                    Text(fmtRub(debt), style: TextStyle(color: debt > 0 ? AppTheme.red(context) : AppTheme.green(context), fontWeight: FontWeight.bold, fontSize: 12.5)),
                                    const Text('Валовой долг', style: TextStyle(fontSize: 10, color: Colors.grey)),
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
                                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: collectionColor)),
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
      ],
    );
  }

  Widget _badge(String text, Color color) {
    return IosStatusPill(label: text, color: color);
  }

  // ═══════════════════════════════════════════════════════════════════
  // 4. ПОМЕСЯЧНАЯ ДИНАМИКА (честная собираемость, охват, структура оплат, хроники)
  // ═══════════════════════════════════════════════════════════════════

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
    double avgColl = 0, avgPayers = 0;
    double latestChronicShare = 0;
    double totalDebtChange = 0;
    if (avgSource.isNotEmpty) {
      double sumPaidCur = 0, sumNetCh = 0, sumPaidAcc = 0, sumAcc = 0;
      for (final p in avgSource) {
        final ch = (p['total_charged'] as num?)?.toDouble() ?? 0;
        final rc = (p['total_recalc'] as num?)?.toDouble() ?? 0;
        final net = (ch + rc) > 0 ? (ch + rc) : ch;
        final pc = (p['paid_current'] as num?)?.toDouble() ?? 0;
        sumPaidCur += pc;
        sumNetCh += net;
        sumPaidAcc += (p['paid_accounts'] as num?)?.toDouble() ?? 0;
        sumAcc += (p['count'] as num?)?.toDouble() ?? 0;
      }
      avgColl = sumNetCh > 0.01 ? (sumPaidCur / sumNetCh * 100.0) : 0.0;
      avgPayers = sumAcc > 0.01 ? (sumPaidAcc / sumAcc * 100.0) : 0.0;
      latestChronicShare = (avgSource.first['chronic_debt_share'] as num?)?.toDouble() ?? 0;
      final firstStart = (periods.last['total_debt_start'] as num?)?.toDouble() ??
          (periods.last['total_debt'] as num?)?.toDouble() ?? 0;
      final lastEnd = (periods.first['total_debt'] as num?)?.toDouble() ?? 0;
      totalDebtChange = lastEnd - firstStart;
    }

    return Column(
      children: [
        _reportHeader(
          'Помесячная динамика',
          subtitle: '${periods.length} периодов'
              '${closedPeriods.length < periods.length ? ' (${closedPeriods.length} закрытых)' : ''}'
              ' · взвешенная собираемость',
        ),
        const Divider(height: 1),
        if (periods.isNotEmpty) ...[
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            color: theme.colorScheme.surfaceContainerHighest.withAlpha(isDark ? 45 : 75),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                _statChip('Ср. тек. сбор', '${avgColl.toStringAsFixed(1)}%',
                    avgColl >= 80 ? AppTheme.green(context) : avgColl >= 50 ? AppTheme.orange(context) : AppTheme.red(context)),
                _statChip('Ср. охват ЛС', '${avgPayers.toStringAsFixed(0)}%',
                    avgPayers >= 70 ? AppTheme.green(context) : AppTheme.orange(context)),
                _statChip(
                  'Δ долга всего',
                  '${totalDebtChange >= 0 ? "+" : "−"}${totalDebtChange.abs().toStringAsFixed(0)}₽',
                  totalDebtChange <= 0 ? AppTheme.green(context) : AppTheme.red(context),
                ),
                _statChip('Хроники', '${latestChronicShare.toStringAsFixed(0)}%', Colors.deepPurple),
              ],
            ),
          ),
          const Divider(height: 1),
        ],
        Expanded(
          child: periods.isEmpty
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
                            Row(
                              children: [
                                Icon(
                                  isOpenMonth ? Icons.lock_open_rounded : Icons.calendar_month,
                                  size: 16,
                                  color: isOpenMonth ? AppTheme.orange(context) : Colors.cyan,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  p['period_label'] ?? _formatPeriodString(p['period']?.toString() ?? ''),
                                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                                ),
                                if (isOpenMonth) ...[
                                  const SizedBox(width: 6),
                                  _badge('Открыт', AppTheme.orange(context)),
                                ],
                                const SizedBox(width: 6),
                                Text('$count Л/С', style: const TextStyle(fontSize: 11, color: Colors.grey)),
                                const Spacer(),
                                _badge(
                                  'Долг ${debtDelta >= 0 ? "+" : "−"}${fmtRub(debtDelta.abs())}',
                                  deltaGood ? AppTheme.green(context) : AppTheme.red(context),
                                ),
                              ],
                            ),
                            if (balAdj.abs() > 0.01) ...[
                              const SizedBox(height: 3),
                              Text(
                                'Корр. сальдо: ${balAdj >= 0 ? "+" : "−"}${fmtRub(balAdj.abs())}',
                                style: const TextStyle(fontSize: 10, color: Colors.deepPurple),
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
                                SizedBox(width: 74, child: Text('${charged.toStringAsFixed(0)}₽', textAlign: TextAlign.right,
                                    style: TextStyle(fontSize: 11, color: AppTheme.accent(context), fontWeight: FontWeight.w600))),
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
                                SizedBox(width: 74, child: Text('${paid.toStringAsFixed(0)}₽', textAlign: TextAlign.right,
                                    style: TextStyle(fontSize: 11, color: AppTheme.green(context), fontWeight: FontWeight.w600))),
                              ],
                            ),
                            if (recalc.abs() > 0.01) ...[
                              const SizedBox(height: 3),
                              Text(
                                'Перерасчёт: ${recalc >= 0 ? "+" : "−"}${recalc.abs().toStringAsFixed(0)}₽',
                                style: TextStyle(fontSize: 10.5, color: AppTheme.orange(context)),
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
                            if (paidSum > 0.01) ...[
                              const SizedBox(height: 8),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: Row(
                                  children: [
                                    if (paidCur > 0.01)
                                      Expanded(
                                        flex: (paidCur / paidSum * 1000).round().clamp(1, 1000),
                                        child: Container(height: 6, color: AppTheme.green(context)),
                                      ),
                                    if (paidOld > 0.01)
                                      Expanded(
                                        flex: (paidOld / paidSum * 1000).round().clamp(1, 1000),
                                        child: Container(height: 6, color: AppTheme.accent(context)),
                                      ),
                                    if (paidAdv > 0.01)
                                      Expanded(
                                        flex: (paidAdv / paidSum * 1000).round().clamp(1, 1000),
                                        child: Container(height: 6, color: Colors.teal),
                                      ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Деньги: текущие ${paidCur.toStringAsFixed(0)}₽'
                                '${paidOld > 0.01 ? ' • старые долги ${paidOld.toStringAsFixed(0)}₽' : ''}'
                                '${paidAdv > 0.01 ? ' • аванс ${paidAdv.toStringAsFixed(0)}₽' : ''}',
                                style: TextStyle(fontSize: 10.5, color: theme.colorScheme.onSurfaceVariant),
                              ),
                            ],
                            const SizedBox(height: 6),
                            // Кто именно платил + хроники
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    'Валовой долг: ${grossDebt.toStringAsFixed(0)}₽'
                                    '${unpaidAcc > 0 ? ' • $unpaidAcc без оплаты' : ''}',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: grossDebt > 0 ? AppTheme.red(context) : AppTheme.green(context),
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
                                'Хроники 6+ мес.: $chronicCount ЛС держат ${chronicSum.toStringAsFixed(0)}₽ (${chronicShare.toStringAsFixed(0)}% долга)',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                  color: AppTheme.red(context).withAlpha(210),
                                ),
                              ),
                            ],
                          ],
                        ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  // ═══════════════════════════════════════════════════════════════════
  // 4b. СТАРЕНИЕ ДОЛГОВ И ДИСЦИПЛИНА ОПЛАТЫ
  // ═══════════════════════════════════════════════════════════════════

  Widget _buildDebtAgingResult(ThemeData theme, bool isDark) {
    final aging = (_reportData?['aging'] as Map?)?.cast<String, dynamic>() ?? {};
    final periodLabel = aging['period'] != null
        ? _formatPeriodString(aging['period'].toString())
        : _formatPeriodString(_selectedPeriod ?? '');

    return Column(
      children: [
        _reportHeader(
          'Старение долгов и дисциплина',
          subtitle: '$periodLabel • $_selectedLocationName',
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(12),
            children: [
              DebtAgingSection(data: aging),
            ],
          ),
        ),
      ],
    );
  }

  // ═══════════════════════════════════════════════════════════════════
  // 5. РЕЕСТР КВИТАНЦИЙ (с поиском, статус-фильтром и итогами по выборке)
  // ═══════════════════════════════════════════════════════════════════

  String _receiptStatus(Map<String, dynamic> d) {
    final isOpen = _reportData?['is_open_period'] == true;
    return classifyReceiptStatus(d, isOpenPeriod: isOpen);
  }

  Widget _buildReceiptsResult(ThemeData theme, bool isDark) {
    final docs = (_reportData?['docs'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final count = docs.length;

    // Счётчики по статусам оплаты
    int paidCnt = 0, paidWithDebtCnt = 0, partialCnt = 0, unpaidCnt = 0, overpaidCnt = 0, openCurrentCnt = 0;
    for (final d in docs) {
      switch (_receiptStatus(d)) {
        case 'paid':
          paidCnt++;
          break;
        case 'paid_with_debt':
          paidWithDebtCnt++;
          break;
        case 'partial':
          partialCnt++;
          break;
        case 'open_current':
          openCurrentCnt++;
          break;
        case 'unpaid':
          unpaidCnt++;
          break;
        case 'overpaid':
          overpaidCnt++;
          break;
      }
    }

    final searchQuery = _receiptsSearchController.text.trim().toLowerCase();
    final filtered = docs.where((d) {
      if (_receiptsStatusFilter != 'all' && _receiptStatus(d) != _receiptsStatusFilter) {
        return false;
      }
      if (searchQuery.isEmpty) return true;
      final fio = (d['fio'] ?? '').toString().toLowerCase();
      final address = (d['address'] ?? '').toString().toLowerCase();
      final account = (d['account_number'] ?? '').toString().toLowerCase();
      return fio.contains(searchQuery) || address.contains(searchQuery) || account.contains(searchQuery);
    }).toList();

    // Итоговые суммы по отфильтрованной выборке
    double totalStart = 0, totalCharged = 0, totalPaid = 0, totalDebt = 0;
    for (final doc in filtered) {
      totalStart += (doc['total_debt_start'] as num?)?.toDouble() ?? 0;
      totalCharged += (doc['total_charged'] as num?)?.toDouble() ?? 0;
      totalPaid += (doc['total_paid'] as num?)?.toDouble() ?? 0;
      totalDebt += (doc['total_debt_end'] as num?)?.toDouble() ?? 0;
    }

    final chips = <(String, String, Color)>[
      ('all', 'Все ($count)', theme.colorScheme.primary),
      ('paid', 'Оплачено ($paidCnt)', AppTheme.green(context)),
      if (paidWithDebtCnt > 0) ('paid_with_debt', 'Тек. опл.+долг ($paidWithDebtCnt)', AppTheme.accent(context)),
      if (partialCnt > 0) ('partial', 'Частично ($partialCnt)', AppTheme.orange(context)),
      if (openCurrentCnt > 0) ('open_current', 'Тек. счёт ($openCurrentCnt)', Colors.blueGrey),
      ('unpaid', 'Без оплаты ($unpaidCnt)', AppTheme.red(context)),
      if (overpaidCnt > 0) ('overpaid', 'Аванс ($overpaidCnt)', Colors.teal),
    ];

    final targetPeriod = _rangeMode ? (_selectedPeriodTo ?? _selectedPeriod ?? '') : (_selectedPeriod ?? '');

    return Column(
      children: [
        _reportHeader(
          'Реестр квитанций',
          subtitle: '${_formatPeriodString(targetPeriod)} • $count документов'
              '${filtered.length != count ? ' (показано ${filtered.length})' : ''}',
        ),
        const Divider(height: 1),
        // Поиск
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
          child: IosSearchBar(
            controller: _receiptsSearchController,
            hintText: 'Поиск по ФИО, адресу, Л/С...',
            onChanged: (_) => setState(() {}),
          ),
        ),
        // Фильтры по статусу оплаты
        SizedBox(
          height: 36,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            children: chips.map((c) {
              final selected = _receiptsStatusFilter == c.$1;
              return Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text(c.$2, style: const TextStyle(fontSize: 11)),
                  selected: selected,
                  selectedColor: c.$3.withAlpha(45),
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => setState(() => _receiptsStatusFilter = c.$1),
                ),
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: 4),
        // Итоговая строка (пересчитывается по отфильтрованному списку, с копейками)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          color: theme.colorScheme.surfaceContainerHighest.withAlpha(80),
          child: Row(
            children: [
              Text(
                filtered.length == count ? 'ИТОГО:' : 'ПО ФИЛЬТРУ (${filtered.length}):',
                style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700),
              ),
              const Spacer(),
              _miniStat('Начало', totalStart, theme.colorScheme.onSurfaceVariant),
              const SizedBox(width: 8),
              _miniStat('Начисл.', totalCharged, AppTheme.accent(context)),
              const SizedBox(width: 8),
              _miniStat('Оплач.', totalPaid, AppTheme.green(context)),
              const SizedBox(width: 8),
              _miniStat('Конец', totalDebt, totalDebt > 0.01 ? AppTheme.red(context) : AppTheme.green(context)),
            ],
          ),
        ),
        const Divider(height: 1),
        // Заголовок таблицы
        Container(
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
        Expanded(
          child: filtered.isEmpty
              ? Center(child: Text(searchQuery.isEmpty && _receiptsStatusFilter == 'all' ? 'Нет данных' : 'Ничего не найдено'))
              : ListView.builder(
                  itemCount: filtered.length,
                  itemBuilder: (_, i) {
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
                    final statusColor = switch (status) {
                      'paid' => AppTheme.green(context),
                      'paid_with_debt' => AppTheme.accent(context),
                      'overpaid' => Colors.teal,
                      'partial' => AppTheme.orange(context),
                      'open_current' => Colors.blueGrey,
                      _ => AppTheme.red(context),
                    };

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
                                  Text(fio, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                                      maxLines: 1, overflow: TextOverflow.ellipsis),
                                  Text(
                                    '$address • $accountNumber'
                                    '${docStart.abs() > 0.01 ? ' • нач. ${fmtRub(docStart)}' : ''}'
                                    '${docRecalc.abs() > 0.01 ? ' • перер. ${docRecalc >= 0 ? "+" : "−"}${fmtRub(docRecalc.abs())}' : ''}',
                                    style: TextStyle(fontSize: 10, color: theme.colorScheme.onSurfaceVariant),
                                    maxLines: 1, overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                            SizedBox(width: 72, child: Text(fmtMoneyExact(docCharged),
                                style: const TextStyle(fontSize: 10.5), textAlign: TextAlign.right)),
                            SizedBox(width: 72, child: Text(fmtMoneyExact(docPaid),
                                style: TextStyle(fontSize: 10.5, color: AppTheme.green(context)), textAlign: TextAlign.right)),
                            SizedBox(width: 78, child: Text(
                                docDebt < -0.01 ? '−${fmtMoneyExact(-docDebt)}' : fmtMoneyExact(docDebt),
                                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700,
                                  color: docDebt > 0.01 ? AppTheme.red(context) : AppTheme.green(context)),
                                textAlign: TextAlign.right)),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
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

    final totalPeople = (summary['total_people'] as num?)?.toInt() ?? items.length;
    final avgDiscount = (summary['avg_discount_percent'] as num?)?.toDouble() ??
        (totalPeople > 0
            ? items.fold<double>(0, (sum, b) => sum + ((b['discount_percent'] as num?)?.toDouble() ?? 0)) / totalPeople
            : 0.0);
    final totalDiscountRub = (summary['total_estimated_discount_rub'] as num?)?.toDouble() ?? 0.0;

    return Column(
      children: [
        _reportHeader(
          'Статистика льгот',
          subtitle: 'Всего: $totalPeople льготников • Ср. скидка: ${avgDiscount.toStringAsFixed(1)}%'
              '${totalDiscountRub > 0.01 ? ' • Оценка: ${fmtRub(totalDiscountRub)}/мес' : ''}',
        ),
        const Divider(height: 1),
        if (totalPeople > 0) ...[
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            color: theme.colorScheme.surfaceContainerHighest.withAlpha(isDark ? 45 : 75),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                _statChip('Льготников', '$totalPeople', AppTheme.systemPurple),
                _statChip('Ср. скидка', '${avgDiscount.toStringAsFixed(1)}%', AppTheme.accent(context)),
                _statChip('Скидка / мес.', fmtRub(totalDiscountRub), AppTheme.green(context)),
              ],
            ),
          ),
          const Divider(height: 1),
        ],
        Expanded(
          child: cats.isEmpty && items.isEmpty
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: IosEmptyState(
                      icon: Icons.card_giftcard_outlined,
                      title: 'Льготники не заведены',
                      subtitle: 'Для выбранного дома нет активных льгот. Добавить льготу можно в карточке лицевого счёта.',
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
                                  color: AppTheme.systemPurple,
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
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text('Средняя скидка: ${avgCat.toStringAsFixed(1)}%',
                                    style: const TextStyle(fontSize: 12, color: Colors.grey)),
                                Text('≈ ${fmtRub(rub)} / мес.',
                                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppTheme.green(context))),
                              ],
                            ),
                          ],
                        ),
                      );
                    }),
                    if (items.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text('Льготники (${items.length})',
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
                            subtitle: Text('${b['address'] ?? ''} • ЛС ${b['account_number'] ?? ''} • ${_resolveBenefitLabel(b, catKey)}',
                                style: const TextStyle(fontSize: 11)),
                            trailing: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Text('${(b['discount_percent'] as num?)?.toStringAsFixed(0) ?? 0}%',
                                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: AppTheme.systemPurple)),
                                Text('≈ ${fmtRub(estRub)}',
                                    style: TextStyle(fontSize: 10.5, color: AppTheme.green(context), fontWeight: FontWeight.w600)),
                              ],
                            ),
                          ),
                        );
                      }),
                    ],
                  ],
                ),
        ),
      ],
    );
  }

  // ═══════════════════════════════════════════════════════════════════
  // ОБЩИЕ УТИЛИТЫ
  // ═══════════════════════════════════════════════════════════════════

  Widget _statChip(String label, String value, Color color) {
    return Column(
      children: [
        Text(value, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: color)),
        const SizedBox(height: 2),
        Text(label, style: TextStyle(fontSize: 11, color: color.withAlpha(180))),
      ],
    );
  }

  // ═══════════════════════════════════════════════════════════════════
  // PDF ЭКСПОРТ ТЕКУЩЕГО ОТЧЁТА
  // ═══════════════════════════════════════════════════════════════════

  Future<void> _exportReportPdf(String title) async {
    final type = _reportData?['type'] as String?;
    if (type == null) return;

    setState(() => _isExporting = true);
    try {
      // Загружаем кириллический шрифт
      final fontData = await rootBundle.load('assets/fonts/Roboto-Regular.ttf');
      final ttf = pw.Font.ttf(fontData);

      final pdf = pw.Document(
        theme: pw.ThemeData.withFont(base: ttf, bold: ttf),
      );

      // Проверка: если данных нет — сообщаем вместо пустого PDF
      final hasData = _reportDataHasRows(type);
      if (!hasData) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: const Text('⚠️ Нет данных для экспорта в PDF'), backgroundColor: AppTheme.orange(context)),
          );
        }
        setState(() => _isExporting = false);
        return;
      }

      final pages = _buildPdfPages(type, title, ttf);

      for (final page in pages) {
        pdf.addPage(page);
      }

      final fileName = 'report_${type}_${_selectedPeriod ?? 'all'}.pdf';
      final pdfBytes = await pdf.save();

      if (mounted) {
        final savedPath = await FileExportHelper.exportBytes(
          bytes: pdfBytes,
          fileName: fileName,
          mimeType: 'application/pdf',
          subject: '$title — $_selectedLocationName',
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
    }
    setState(() => _isExporting = false);
  }

  List<pw.Page> _buildPdfPages(String type, String title, pw.Font ttf) {
    switch (type) {
      case 'turnover':
        return _buildTurnoverPdf(title, ttf);
      case 'debtors':
        return _buildDebtorsPdf(title, ttf);
      case 'house_summary':
        return _buildHouseSummaryPdf(title, ttf);
      case 'monthly':
        return _buildMonthlyPdf(title, ttf);
      case 'debt_aging':
        return _buildDebtAgingPdf(title, ttf);
      case 'receipts':
        return _buildReceiptsPdf(title, ttf);
      case 'benefit_stats':
        return _buildBenefitsPdf(title, ttf);
      default:
        return [];
    }
  }

  // ─── PDF: Оборотная ведомость ───
  List<pw.Page> _buildTurnoverPdf(String title, pw.Font ttf) {
    final docs = (_reportData?['docs'] as List?)?.cast<Map<String, dynamic>>() ?? [];

    return _paginatedTable(
      ttf: ttf,
      title: title,
      subtitle: '${_formatPeriodString(_selectedPeriod ?? '')} • $_selectedLocationName • ${docs.length} Л/С',
      headers: ['#', 'ФИО', 'Л/С', 'На начало', 'Начисл.', 'Перер.', 'Оплач.', 'На конец'],
      columnWidths: {
        0: const pw.FixedColumnWidth(24),
        1: const pw.FlexColumnWidth(2.8),
        2: const pw.FlexColumnWidth(1.3),
        3: const pw.FlexColumnWidth(1.1),
        4: const pw.FlexColumnWidth(1.1),
        5: const pw.FlexColumnWidth(1.0),
        6: const pw.FlexColumnWidth(1.1),
        7: const pw.FlexColumnWidth(1.1),
      },
      rows: docs.asMap().entries.map((e) {
        final i = e.key;
        final doc = e.value;
        return <String>[
          '${i + 1}',
          doc['fio'] ?? '',
          doc['account_number'] ?? '',
          _f(doc['total_debt_start']),
          _f(doc['total_charged']),
          _f(doc['total_recalc']),
          _f(doc['total_paid']),
          _f(doc['total_debt_end']),
        ];
      }).toList(),
      totals: () {
        double ts = 0, tc = 0, tr = 0, tp = 0, td = 0;
        for (final d in docs) {
          ts += _n(d['total_debt_start']);
          tc += _n(d['total_charged']);
          tr += _n(d['total_recalc']);
          tp += _n(d['total_paid']);
          td += _n(d['total_debt_end']);
        }
        return <String>['', 'ИТОГО', '${docs.length}', _f(ts), _f(tc), _f(tr), _f(tp), _f(td)];
      }(),
    );
  }

  // ─── PDF: Неплательщики ───
  List<pw.Page> _buildDebtorsPdf(String title, pw.Font ttf) {
    final allDocs = (_reportData?['docs'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final debtors = allDocs.where((d) => (_n(d['total_debt_end'])) > 0).toList();
    debtors.sort((a, b) => _n(b['total_debt_end']).compareTo(_n(a['total_debt_end'])));

    return _paginatedTable(
      ttf: ttf,
      title: title,
      subtitle: '${_activePeriodLabel()} • $_selectedLocationName • ${debtors.length} должников',
      headers: ['#', 'ФИО', 'Адрес', 'Л/С', 'Долг с', 'Давность', 'Посл. опл.', 'СИД >36м', 'Суд', 'Долг'],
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
          sid > 0.01 ? _f(sid) : '—',
          doc['court_order_ready'] == true ? 'ДА' : '—',
          _f(doc['total_debt_end']),
        ];
      }).toList(),
      totals: () {
        double td = 0, tsid = 0;
        int courtCnt = 0;
        for (final d in debtors) {
          td += _n(d['total_debt_end']);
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
      subtitle: '${_formatPeriodString(_selectedPeriod ?? '')} • ${houses.length} домов',
      headers: ['#', 'Дом', 'Л/С', 'Опл.', 'Охват%', 'Тек.сб%', 'Прит.%', 'Хрон.%', 'Долг'],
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
        ];
      }(),
    );
  }

  // ─── PDF: Помесячная динамика ───
  List<pw.Page> _buildMonthlyPdf(String title, pw.Font ttf) {
    final periods = (_reportData?['periods'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    return _paginatedTable(
      ttf: ttf,
      title: title,
      subtitle: '$_selectedLocationName • ${periods.length} периодов',
      headers: ['Период', 'Л/С', 'Начисл.', 'Оплач.', 'Тек.сб%', 'Охват%', 'Прит.%', 'Δ долга', 'Хрон.%'],
      columnWidths: {
        0: const pw.FlexColumnWidth(1.8),
        1: const pw.FixedColumnWidth(28),
        2: const pw.FlexColumnWidth(1.1),
        3: const pw.FlexColumnWidth(1.1),
        4: const pw.FixedColumnWidth(38),
        5: const pw.FixedColumnWidth(36),
        6: const pw.FixedColumnWidth(36),
        7: const pw.FlexColumnWidth(1.1),
        8: const pw.FixedColumnWidth(36),
      },
      rows: periods.map((p) {
        final coll = _n(p['collection_current']);
        final payers = _n(p['payers_share']);
        final cash = _n(p['cashflow_ratio']);
        final delta = _n(p['debt_delta']);
        final chron = _n(p['chronic_debt_share']);
        return <String>[
          p['period_label'] ?? p['period'] ?? '',
          '${p['count'] ?? 0}',
          _f(p['total_charged']),
          _f(p['total_paid']),
          '${coll.toStringAsFixed(1)}%',
          '${payers.toStringAsFixed(0)}%',
          '${cash.toStringAsFixed(0)}%',
          '${delta >= 0 ? "+" : ""}${delta.toStringAsFixed(0)}',
          '${chron.toStringAsFixed(0)}%',
        ];
      }).toList(),
    );
  }

  // ─── PDF: Старение долгов ───
  List<pw.Page> _buildDebtAgingPdf(String title, pw.Font ttf) {
    final aging = (_reportData?['aging'] as Map?)?.cast<String, dynamic>() ?? {};
    final groups = ((aging['aging_groups'] as List?) ?? const [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    return _paginatedTable(
      ttf: ttf,
      title: title,
      subtitle: '$_selectedLocationName • Должников: ${aging['total_debtors'] ?? 0} • '
          'Валовой долг: ${_f(aging['gross_debt'])}₽ • Хроники 6+: ${aging['chronic_debt_share'] ?? 0}%',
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
  List<pw.Page> _buildReceiptsPdf(String title, pw.Font ttf) {
    final docs = (_reportData?['docs'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    return _paginatedTable(
      ttf: ttf,
      title: title,
      subtitle: '${_formatPeriodString(_selectedPeriod ?? '')} • $_selectedLocationName • ${docs.length} документов',
      headers: ['#', 'ФИО', 'Адрес', 'Л/С', 'Начало', 'Начисл.', 'Перер.', 'Оплач.', 'Конец'],
      columnWidths: {
        0: const pw.FixedColumnWidth(22),
        1: const pw.FlexColumnWidth(2.2),
        2: const pw.FlexColumnWidth(2.1),
        3: const pw.FlexColumnWidth(1.1),
        4: const pw.FlexColumnWidth(0.95),
        5: const pw.FlexColumnWidth(0.95),
        6: const pw.FlexColumnWidth(0.85),
        7: const pw.FlexColumnWidth(0.95),
        8: const pw.FlexColumnWidth(0.95),
      },
      rows: docs.asMap().entries.map((e) {
        final i = e.key;
        final d = e.value;
        return <String>[
          '${i + 1}',
          d['fio'] ?? '',
          d['address'] ?? '',
          d['account_number'] ?? '',
          _f(d['total_debt_start']),
          _f(d['total_charged']),
          _f(d['total_recalc']),
          _f(d['total_paid']),
          _f(d['total_debt_end']),
        ];
      }).toList(),
      totals: () {
        double ts = 0, tc = 0, tr = 0, tp = 0, td = 0;
        for (final d in docs) {
          ts += _n(d['total_debt_start']);
          tc += _n(d['total_charged']);
          tr += _n(d['total_recalc']);
          tp += _n(d['total_paid']);
          td += _n(d['total_debt_end']);
        }
        return <String>['', 'ИТОГО', '', '${docs.length}', _f(ts), _f(tc), _f(tr), _f(tp), _f(td)];
      }(),
    );
  }

  // ─── PDF: Льготы ───
  List<pw.Page> _buildBenefitsPdf(String title, pw.Font ttf) {
    final items = (_reportData?['benefits'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    double totalRub = 0;
    for (final b in items) {
      totalRub += _n(b['estimated_discount_rub']);
    }
    return _paginatedTable(
      ttf: ttf,
      title: title,
      subtitle: '$_selectedLocationName • ${items.length} льготников • Скидка ≈ ${_f(totalRub)} ₽/мес',
      headers: ['#', 'ФИО', 'Л/С', 'Категория', 'Скидка %', 'Оценка ₽/мес'],
      columnWidths: {
        0: const pw.FixedColumnWidth(24),
        1: const pw.FlexColumnWidth(2.6),
        2: const pw.FlexColumnWidth(1.2),
        3: const pw.FlexColumnWidth(2.0),
        4: const pw.FixedColumnWidth(50),
        5: const pw.FlexColumnWidth(1.1),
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
          '${(b['discount_percent'] as num?)?.toStringAsFixed(1) ?? '—'}%',
          _f(b['estimated_discount_rub']),
        ];
      }).toList(),
      totals: <String>['', 'ИТОГО', '${items.length}', '', '', _f(totalRub)],
    );
  }

  // ─── Универсальный генератор постраничных таблиц ───
  List<pw.Page> _paginatedTable({
    required pw.Font ttf,
    required String title,
    String? subtitle,
    required List<String> headers,
    required Map<int, pw.TableColumnWidth> columnWidths,
    required List<List<String>> rows,
    List<String>? totals,
  }) {
    // Первая страница содержит title/subtitle → меньше строк
    const firstPageRows = 25;
    const otherPageRows = 35;
    final pages = <pw.Page>[];

    // Вычисляем разбивку по страницам
    int remaining = rows.length;
    int offset = 0;
    int pageIdx = 0;
    final pageSlices = <List<List<String>>>[];
    while (remaining > 0 || pageSlices.isEmpty) {
      final capacity = pageIdx == 0 ? firstPageRows : otherPageRows;
      final take = min(capacity, remaining);
      pageSlices.add(rows.sublist(offset, offset + take));
      offset += take;
      remaining -= take;
      pageIdx++;
      if (remaining <= 0) break;
    }
    final totalPages = pageSlices.length;

    for (var pageIdx = 0; pageIdx < totalPages; pageIdx++) {
      final pageRows = pageSlices[pageIdx];
      final isLastPage = pageIdx == totalPages - 1;

      pages.add(pw.Page(
        pageFormat: PdfPageFormat.a4.landscape,
        margin: const pw.EdgeInsets.all(24),
        theme: pw.ThemeData.withFont(base: ttf, bold: ttf),
        build: (pw.Context ctx) {
          return pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              // Заголовок только на первой странице
              if (pageIdx == 0) ...[
                pw.Text(title, style: pw.TextStyle(font: ttf, fontSize: 16, fontWeight: pw.FontWeight.bold)),
                if (subtitle != null)
                  pw.Text(subtitle, style: pw.TextStyle(font: ttf, fontSize: 10, color: PdfColors.grey700)),
                pw.SizedBox(height: 12),
              ],
              if (totalPages > 1)
                pw.Text('Стр. ${pageIdx + 1} из $totalPages', style: pw.TextStyle(font: ttf, fontSize: 8, color: PdfColors.grey)),
              pw.SizedBox(height: 4),
              // Таблица
              pw.Table(
                border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
                columnWidths: columnWidths,
                children: [
                  // Заголовок
                  pw.TableRow(
                    decoration: const pw.BoxDecoration(color: PdfColors.grey200),
                    children: headers.map((h) => pw.Padding(
                      padding: const pw.EdgeInsets.all(4),
                      child: pw.Text(h, style: pw.TextStyle(font: ttf, fontSize: 8, fontWeight: pw.FontWeight.bold)),
                    )).toList(),
                  ),
                  // Строки
                  ...pageRows.map((row) => pw.TableRow(
                    children: row.map((cell) => pw.Padding(
                      padding: const pw.EdgeInsets.all(3),
                      child: pw.Text(cell, style: pw.TextStyle(font: ttf, fontSize: 7), maxLines: 2),
                    )).toList(),
                  )),
                  // Итого на последней странице
                  if (isLastPage && totals != null)
                    pw.TableRow(
                      decoration: const pw.BoxDecoration(color: PdfColors.grey100),
                      children: totals.map((cell) => pw.Padding(
                        padding: const pw.EdgeInsets.all(4),
                        child: pw.Text(cell, style: pw.TextStyle(font: ttf, fontSize: 8, fontWeight: pw.FontWeight.bold)),
                      )).toList(),
                    ),
                ],
              ),
            ],
          );
        },
      ));
    }
    return pages;
  }

  double _n(dynamic v) => (v as num?)?.toDouble() ?? 0;
  String _f(dynamic v) => fmtMoneyExact(_n(v));

  bool _reportDataHasRows(String type) {
    if (_reportData == null) return false;
    switch (type) {
      case 'turnover':
      case 'debtors':
      case 'receipts':
        final docs = (_reportData?['docs'] as List?) ?? [];
        return docs.isNotEmpty;
      case 'house_summary':
        final houses = (_reportData?['houses'] as List?) ?? [];
        return houses.isNotEmpty;
      case 'monthly':
        final periods = (_reportData?['periods'] as List?) ?? [];
        return periods.isNotEmpty;
      case 'debt_aging':
        final aging = (_reportData?['aging'] as Map?) ?? {};
        final groups = (aging['aging_groups'] as List?) ?? [];
        return groups.isNotEmpty;
      case 'benefit_stats':
        final benefits = (_reportData?['benefits'] as List?) ?? [];
        return benefits.isNotEmpty;
      default:
        return false;
    }
  }

  Future<void> _exportXlsx() async {
    final targetPeriod = _rangeMode ? (_selectedPeriodTo ?? _selectedPeriod) : _selectedPeriod;
    if (targetPeriod == null) return;

    setState(() => _isExporting = true);

    try {
      final dio = ref.read(dioProvider);
      final params = <String, dynamic>{};
      if (_rangeMode && _selectedPeriodFrom != null && _selectedPeriodTo != null) {
        params['period_from'] = _selectedPeriodFrom;
        params['period_to'] = _selectedPeriodTo;
      } else {
        params['period_date'] = targetPeriod;
      }
      if (_selectedLocationId != null) params['location_id'] = _selectedLocationId;

      final resp = await dio.get(
        '/payment-documents/export/excel',
        queryParameters: params,
        options: Options(responseType: ResponseType.bytes),
      );

      if (resp.statusCode == 200) {
        final suffix = _rangeMode && _selectedPeriodFrom != null && _selectedPeriodTo != null
            ? '${_selectedPeriodFrom}_to_$_selectedPeriodTo'
            : targetPeriod;
        final filename = 'report_$suffix.xlsx';
        final bytes = Uint8List.fromList(resp.data as List<int>);

        if (mounted) {
          final savedPath = await FileExportHelper.exportBytes(
            bytes: bytes,
            fileName: filename,
            mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
            subject: 'Отчёт ЖКУ ${_activePeriodLabel()}',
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
    }
    setState(() => _isExporting = false);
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
      if (changed && _reportData != null) {
        final type = _reportData!['type'] as String?;
        if (type != null) {
          _loadReport(type);
        }
      }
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
      final oldLocationId = _selectedLocationId;
      await showDialog(
        context: context,
        builder: (ctx) {
          final searchCtrl = TextEditingController();
          var filtered = locations;
          return StatefulBuilder(
            builder: (ctx, setDialogState) => AlertDialog(
              title: const Text('Выбор дома'),
              content: SizedBox(
                width: 400,
                height: 400,
                child: Column(
                  children: [
                    IosSearchBar(
                      controller: searchCtrl,
                      hintText: 'Поиск...',
                      onChanged: (q) {
                        setDialogState(() {
                          filtered = locations.where((l) =>
                            (l['name'] ?? '').toString().toLowerCase().contains(q.toLowerCase())
                          ).toList();
                        });
                      },
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: ListView(
                        children: [
                          ListTile(
                            leading: Icon(Icons.public, color: AppTheme.accent(ctx)),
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
            ),
          );
        },
      );

      // Перезагрузить отчёт если дом изменился и отчёт уже открыт
      if (_selectedLocationId != oldLocationId && _reportData != null) {
        final type = _reportData!['type'] as String?;
        if (type != null) {
          _loadReport(type);
        }
      }
    } catch (e) {
      debugPrint('❌ Ошибка загрузки домов: $e');
    }
  }
}

// ═══════════════════════════════════════════════════════════════════
// ДЕТАЛЬНЫЙ ЭКРАН ДОМА — drill-down по собираемости
// ═══════════════════════════════════════════════════════════════════

class _HouseDetailView extends ConsumerStatefulWidget {
  final int locationId;
  final String locationName;
  final String? periodDate;
  final Provider<Dio> dioProvider;
  final WidgetRef ref;

  const _HouseDetailView({
    required this.locationId,
    required this.locationName,
    required this.periodDate,
    required this.dioProvider,
    required this.ref,
  });

  @override
  ConsumerState<_HouseDetailView> createState() => _HouseDetailViewState();
}

class _HouseDetailViewState extends ConsumerState<_HouseDetailView> {
  bool _isLoading = true;
  String? _error;
  Map<String, dynamic>? _data;
  String _filter = 'all'; // all, paid, unpaid
  String _search = '';
  final TextEditingController _houseSearchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() { _isLoading = true; _error = null; });
    try {
      final dio = widget.ref.read(widget.dioProvider);
      final params = <String, dynamic>{};
      if (widget.periodDate != null) params['period_date'] = widget.periodDate;
      if (_search.isNotEmpty) params['search'] = _search;

      final resp = await dio.get(
        '/payment-documents/collection-analytics/${widget.locationId}',
        queryParameters: params,
      );
      setState(() => _data = resp.data as Map<String, dynamic>?);
    } catch (e) {
      setState(() => _error = '$e');
    } finally {
      setState(() => _isLoading = false);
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
          : _error != null
              ? Center(child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: IosEmptyState(
                    icon: Icons.error_outline,
                    title: 'Ошибка',
                    subtitle: _error!,
                    action: ElevatedButton(onPressed: _load, child: const Text('Повторить')),
                  ),
                ))
              : _buildContent(theme),
    );
  }

  Widget _buildContent(ThemeData theme) {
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

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(12),
        children: [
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
                      'Хронические должники (6+ мес.): $chronicAcc ЛС (${chronicShare.toStringAsFixed(0)}% долга дома)',
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.red(context)),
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

          // Поиск + фильтр
          IosSearchBar(
            controller: _houseSearchController,
            hintText: 'Поиск ЛС, ФИО или квартиры...',
            onChanged: (q) {
              _search = q;
              _load();
            },
          ),
          const SizedBox(height: 8),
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
                            if (neverPaid)
                              Text('Никогда не платил', style: TextStyle(fontSize: 10, color: AppTheme.red(context), fontWeight: FontWeight.w700))
                            else if (unpaidMonths > 0)
                              Text('Не платит $unpaidMonths мес.', style: TextStyle(fontSize: 10, color: AppTheme.red(context), fontWeight: FontWeight.w600)),
                            if (oldestLabel != null && oldestLabel != '—')
                              Text('с $oldestLabel', style: const TextStyle(fontSize: 10, color: Colors.blueGrey)),
                            if (courtReady)
                              const Text('Суд. приказ', style: TextStyle(fontSize: 10, color: AppTheme.systemIndigo, fontWeight: FontWeight.w700)),
                            if (sidDebt > 0.01)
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
        ],
      ),
    );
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
