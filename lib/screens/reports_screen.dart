import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:dio/dio.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:path_provider/path_provider.dart';
import '../services/base_api_service.dart';
import '../services/file_export_helper.dart';
import 'reports/report_sections/debt_aging_section.dart';
import 'reports/report_sections/executive_summary_section.dart';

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
  int? _selectedLocationId;
  String _selectedLocationName = 'Все дома';
  List<String> _periods = [];

  // Текущий отчёт
  Map<String, dynamic>? _reportData;
  bool _isLoading = false;
  bool _isExporting = false;
  bool _loadingPeriods = true;
  String? _error;
  String? _periodsError;

  // Фильтры реестра квитанций (храним в State, чтобы не сбрасывались при rebuild)
  final TextEditingController _receiptsSearchController = TextEditingController();
  String _receiptsStatusFilter = 'all'; // all | paid | partial | unpaid | overpaid

  @override
  void initState() {
    super.initState();
    _loadPeriods();
  }

  @override
  void dispose() {
    _receiptsSearchController.dispose();
    super.dispose();
  }

  Future<void> _loadPeriods() async {
    setState(() { _loadingPeriods = true; _periodsError = null; });
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get('/payment-documents/periods');
      final data = resp.data;
      List<String> periods;
      if (data is List) {
        periods = data.map((e) => e.toString()).toList();
      } else {
        periods = [];
      }
      setState(() {
        _periods = periods;
        if (periods.isNotEmpty && _selectedPeriod == null) _selectedPeriod = periods.first;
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
          IconButton(
            icon: const Icon(Icons.help_outline_rounded),
            tooltip: 'Как читать отчёты',
            onPressed: () => showFinanceGlossarySheet(context),
          ),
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
              color: Colors.orange.shade50,
              child: Row(
                children: [
                  const Icon(Icons.warning_amber, color: Colors.orange, size: 18),
                  const SizedBox(width: 8),
                  Expanded(child: Text(_periodsError!, style: TextStyle(fontSize: 13, color: Colors.orange.shade900))),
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
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.error_outline, size: 48, color: Colors.red),
                              const SizedBox(height: 12),
                              Text(_error!, style: const TextStyle(fontSize: 13), textAlign: TextAlign.center),
                              const SizedBox(height: 12),
                              FilledButton(
                                onPressed: () => setState(() { _reportData = null; _error = null; }),
                                child: const Text('Назад'),
                              ),
                            ],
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
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Row(
        children: [
          // Период
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: _showPeriodPicker,
              child: InputDecorator(
                decoration: const InputDecoration(
                  labelText: 'Период',
                  border: OutlineInputBorder(),
                  isDense: true,
                  prefixIcon: Icon(Icons.calendar_month, size: 20),
                ),
                child: Text(
                  _selectedPeriod != null ? _formatPeriodString(_selectedPeriod!) : 'Выберите',
                  style: const TextStyle(fontSize: 14),
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          // Дом
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: _selectLocation,
              child: InputDecorator(
                decoration: const InputDecoration(
                  labelText: 'Дом',
                  border: OutlineInputBorder(),
                  isDense: true,
                  prefixIcon: Icon(Icons.home_outlined, size: 20),
                ),
                child: Text(
                  _selectedLocationName,
                  style: const TextStyle(fontSize: 14),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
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
          Colors.green,
          [
            _ReportItem(
              icon: Icons.table_chart_outlined,
              color: Colors.blue,
              title: 'Оборотная ведомость',
              subtitle: 'Детализация по каждой услуге: отопление, ГВС, ТБО, ОДН и др.',
              type: 'turnover',
            ),
            _ReportItem(
              icon: Icons.warning_amber_rounded,
              color: Colors.red,
              title: 'Список неплательщиков',
              subtitle: 'Давность неоплаты, последняя оплата, фильтры хроников и Парето',
              type: 'debtors',
            ),
          ],
        ),
        const SizedBox(height: 16),
        _buildReportCategory(
          'Аналитика',
          Icons.analytics_outlined,
          Colors.indigo,
          [
            _ReportItem(
              icon: Icons.home_work,
              color: Colors.orange,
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
              color: Colors.purple,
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
              color: Colors.green,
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
        ...items.map((item) => Card(
          margin: const EdgeInsets.only(bottom: 6),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          child: ListTile(
            leading: CircleAvatar(
              backgroundColor: item.color.withAlpha(30),
              child: Icon(item.icon, size: 22, color: item.color),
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
          backgroundColor: Colors.red,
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

    // Оборотная ведомость и неплательщики — загружают документы
    setState(() { _isLoading = true; _error = null; _reportData = null; });

    try {
      final dio = ref.read(dioProvider);
      final params = <String, dynamic>{
        'period_date': _selectedPeriod,
        'sort_by': 'debt_end',
        'sort_order': 'desc',
      };
      if (_selectedLocationId != null) params['location_id'] = _selectedLocationId;

      // Статистика
      final resp = await dio.get('/payment-documents/statistics', queryParameters: {
        'period_date': _selectedPeriod,
        if (_selectedLocationId != null) 'location_id': _selectedLocationId,
        if (type == 'debtors') 'has_debt': true,
      });

      // Документы
      final docsResp = await dio.get('/payment-documents/', queryParameters: {
        ...params,
        'limit': 2000,
        if (type == 'debtors') 'has_debt': true,
      });

      // Серверная оборотная ведомость (включая дополнительные услуги и точное сальдо)
      Map<String, dynamic>? serverTurnover;
      if (type == 'turnover') {
        try {
          final tResp = await dio.get(
            '/payment-documents/reports/turnover',
            queryParameters: {
              if (_selectedPeriod != null) 'period_date': _selectedPeriod,
              if (_selectedLocationId != null) 'location_id': _selectedLocationId,
            },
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
      final params = <String, dynamic>{};
      if (_selectedLocationId != null) params['location_id'] = _selectedLocationId;
      final resp = await dio.get('/benefits/', queryParameters: {...params, 'limit': 500});
      final data = resp.data;
      final List items = data is List ? data : (data is Map ? (data['items'] ?? []) : []);
      setState(() {
        _reportData = {'benefits': items, 'type': 'benefit_stats'};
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
      final params = <String, dynamic>{};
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
      final params = <String, dynamic>{
        if (_selectedPeriod != null) 'period_date': _selectedPeriod,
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
      final params = <String, dynamic>{
        if (_selectedPeriod != null) 'period_date': _selectedPeriod,
        if (_selectedLocationId != null) 'location_id': _selectedLocationId,
        'limit': 2000,
      };
      final resp = await dio.get('/payment-documents/reports/debtors', queryParameters: params);
      final data = resp.data as Map<String, dynamic>? ?? {};
      setState(() {
        _reportData = {
          'docs': (data['items'] as List?) ?? [],
          'summary': (data['summary'] as Map?)?.cast<String, dynamic>() ?? {},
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
    if (_selectedPeriod == null) return;
    setState(() { _isLoading = true; _error = null; _reportData = null; });
    try {
      final dio = ref.read(dioProvider);

      final params = <String, dynamic>{
        'period_date': _selectedPeriod,
      };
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
            icon: const Icon(Icons.picture_as_pdf, color: Colors.red),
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
    final subtitleText = '${_formatPeriodString(_selectedPeriod ?? '')} • $headerCount Л/С'
        '${collCurrent != null ? ' • Собираемость: $collCurrent%' : ''}';

    final tDebtStart = (serverTotal?['debt_start'] as num?)?.toDouble() ?? 0;
    final tCharged = (serverTotal?['charged'] as num?)?.toDouble() ?? 0;
    final tRecalc = (serverTotal?['recalc'] as num?)?.toDouble() ?? 0;
    final tPaid = (serverTotal?['paid'] as num?)?.toDouble() ?? 0;
    final tDebtEnd = (serverTotal?['debt_end'] as num?)?.toDouble() ?? 0;
    final tGrossDebt = (serverTotal?['gross_debt'] as num?)?.toDouble() ?? (tDebtEnd > 0 ? tDebtEnd : 0);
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
                    _miniBalance('Начало', '${tDebtStart.toStringAsFixed(0)}₽', theme.colorScheme.onSurfaceVariant),
                    _miniBalance('Начисл.', '+${tCharged.toStringAsFixed(0)}₽', Colors.blue),
                    if (tRecalc.abs() > 0.01)
                      _miniBalance('Перер.', '${tRecalc >= 0 ? "+" : "−"}${tRecalc.abs().toStringAsFixed(0)}₽', Colors.deepOrange),
                    _miniBalance('Оплач.', '−${tPaid.toStringAsFixed(0)}₽', Colors.green),
                    _miniBalance('Конец', '${tDebtEnd.toStringAsFixed(0)}₽', tDebtEnd > 0 ? Colors.red : Colors.green),
                    _miniBalance(
                      'Δ долга',
                      '${tDelta >= 0 ? "+" : "−"}${tDelta.abs().toStringAsFixed(0)}₽',
                      tDelta <= 0.01 ? Colors.green : Colors.red,
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    if (collCurrent != null)
                      _badge('Тек. сбор: $collCurrent%', (collCurrent as num) >= 80 ? Colors.green : (collCurrent >= 50 ? Colors.orange : Colors.red)),
                    if (tUniqueAcc > 0)
                      _badge('Платили: $tPaidAcc/$tUniqueAcc (${tPayersShare.toStringAsFixed(0)}%)', tPayersShare >= 70 ? Colors.green : Colors.orange),
                    if (tCashflow > 0)
                      _badge('Поступ./Нач.: ${tCashflow.toStringAsFixed(0)}%', Colors.indigo),
                    if (tGrossDebt > 0 && tOverpay > 0.01)
                      _badge('Долг: ${tGrossDebt.toStringAsFixed(0)}₽ · Аванс: ${tOverpay.toStringAsFixed(0)}₽', Colors.blueGrey),
                  ],
                ),
                if (tPaid > 0.01 && (tPaidCur > 0.01 || tPaidOld > 0.01 || tPaidAdv > 0.01)) ...[
                  const SizedBox(height: 5),
                  Text(
                    'Деньги: текущие ${tPaidCur.toStringAsFixed(0)}₽'
                    '${tPaidOld > 0.01 ? ' · прошлые долги ${tPaidOld.toStringAsFixed(0)}₽' : ''}'
                    '${tPaidAdv > 0.01 ? ' · аванс ${tPaidAdv.toStringAsFixed(0)}₽' : ''}',
                    style: TextStyle(fontSize: 10.5, color: theme.colorScheme.onSurfaceVariant),
                  ),
                ],
              ],
            ),
          ),
          const Divider(height: 1),
        ],
        // Сводка по услугам (горизонтально прокручиваемая)
        SizedBox(
          height: 118,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            children: displayServices.where((svc) {
              final t = serviceTotals[svc]!;
              return (t['charged']! > 0 || t['debt']! != 0);
            }).map((svc) {
              final t = serviceTotals[svc]!;
              final svcMap = serverByService?[svc] as Map?;
              final svcColl = (svcMap?['collection_current'] as num?)?.toDouble();
              return Container(
                width: 142,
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
                              color: svcColl >= 80 ? Colors.green : svcColl >= 50 ? Colors.orange : Colors.red,
                            ),
                          ),
                      ],
                    ),
                    const Spacer(),
                    Text('Нач: ${t['charged']!.toStringAsFixed(0)}₽', style: const TextStyle(fontSize: 11, color: Colors.blue)),
                    Text('Опл: ${t['paid']!.toStringAsFixed(0)}₽', style: const TextStyle(fontSize: 11, color: Colors.green)),
                    Text('Долг: ${t['debt']!.toStringAsFixed(0)}₽',
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700,
                        color: t['debt']! > 0 ? Colors.red : Colors.green)),
                  ],
                ),
              );
            }).toList(),
          ),
        ),
        const Divider(height: 1),
        // Таблица абонентов с горизонтальной прокруткой по услугам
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
                    return Card(
                      margin: const EdgeInsets.only(bottom: 4),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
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
                          'ЛС: $accountNumber • Нач: ${docStart.toStringAsFixed(0)}₽ • +${docCharged.toStringAsFixed(0)}₽ / −${docPaid.toStringAsFixed(0)}₽'
                          '${docRecalc.abs() > 0.01 ? ' • перер. ${docRecalc >= 0 ? "+" : "−"}${docRecalc.abs().toStringAsFixed(0)}₽' : ''}',
                          style: TextStyle(fontSize: 11, color: theme.colorScheme.onSurfaceVariant),
                        ),
                        trailing: Text(
                          docEnd < -0.01
                              ? 'Аванс ${(-docEnd).toStringAsFixed(0)}₽'
                              : '${docEnd.toStringAsFixed(0)}₽',
                          style: TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w700,
                            color: docEnd > 0.01 ? Colors.red : Colors.green,
                          ),
                        ),
                        // Раскрывающаяся детализация по услугам (с сальдо на начало)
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
                                  Padding(padding: const EdgeInsets.all(4), child: Text(ds.toStringAsFixed(0), style: TextStyle(fontSize: 10.5, color: theme.colorScheme.onSurfaceVariant), textAlign: TextAlign.right)),
                                  Padding(padding: const EdgeInsets.all(4), child: Text(ch.toStringAsFixed(0), style: const TextStyle(fontSize: 10.5), textAlign: TextAlign.right)),
                                  Padding(padding: const EdgeInsets.all(4), child: Text(pd.toStringAsFixed(0), style: const TextStyle(fontSize: 10.5, color: Colors.green), textAlign: TextAlign.right)),
                                  Padding(padding: const EdgeInsets.all(4), child: Text(de.toStringAsFixed(0),
                                    style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: de > 0.01 ? Colors.red : Colors.green), textAlign: TextAlign.right)),
                                ]);
                              }),
                              // Дополнительные услуги (если есть)
                              ...extraCharges.whereType<Map>().map((ec) {
                                final name = ec['name']?.toString() ?? ec['service_name']?.toString() ?? 'Доп. услуга';
                                final ds = (ec['debt_start'] as num?)?.toDouble() ?? 0;
                                final ch = (ec['charged'] as num?)?.toDouble() ?? 0;
                                final pd = (ec['paid'] as num?)?.toDouble() ?? 0;
                                final de = (ec['debt_end'] as num?)?.toDouble() ?? 0;
                                return TableRow(children: [
                                  Padding(padding: const EdgeInsets.all(4), child: Text(name, style: const TextStyle(fontSize: 10.5))),
                                  Padding(padding: const EdgeInsets.all(4), child: Text(ds.toStringAsFixed(0), style: TextStyle(fontSize: 10.5, color: theme.colorScheme.onSurfaceVariant), textAlign: TextAlign.right)),
                                  Padding(padding: const EdgeInsets.all(4), child: Text(ch.toStringAsFixed(0), style: const TextStyle(fontSize: 10.5), textAlign: TextAlign.right)),
                                  Padding(padding: const EdgeInsets.all(4), child: Text(pd.toStringAsFixed(0), style: const TextStyle(fontSize: 10.5, color: Colors.green), textAlign: TextAlign.right)),
                                  Padding(padding: const EdgeInsets.all(4), child: Text(de.toStringAsFixed(0),
                                    style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: de > 0.01 ? Colors.red : Colors.green), textAlign: TextAlign.right)),
                                ]);
                              }),
                              if (docRecalc.abs() > 0.01)
                                TableRow(
                                  decoration: BoxDecoration(color: Colors.deepOrange.withAlpha(15)),
                                  children: [
                                    const Padding(padding: EdgeInsets.all(4), child: Text('Перерасчёт', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: Colors.deepOrange))),
                                    const SizedBox.shrink(),
                                    Padding(
                                      padding: const EdgeInsets.all(4),
                                      child: Text('${docRecalc >= 0 ? "+" : "−"}${docRecalc.abs().toStringAsFixed(0)}',
                                          style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: Colors.deepOrange),
                                          textAlign: TextAlign.right),
                                    ),
                                    const SizedBox.shrink(),
                                    const SizedBox.shrink(),
                                  ],
                                ),
                            ],
                          ),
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
    if (bucket == '6_11' || streak >= 6) return Colors.red;
    if (bucket == '3_5' || streak >= 3) return Colors.deepOrange;
    if (bucket == 'paying_partial') return Colors.blue;
    return Colors.amber.shade700;
  }

  Widget _buildDebtorsResult(ThemeData theme, bool isDark) {
    final summary = (_reportData?['summary'] as Map?)?.cast<String, dynamic>() ?? {};
    final allDocs = (_reportData?['docs'] as List?)?.cast<Map<String, dynamic>>() ?? [];

    final debtors = _debtorAgingFilter == 'all'
        ? allDocs
        : allDocs.where((d) => d['aging_bucket']?.toString() == _debtorAgingFilter).toList();

    final grossDebt = (summary['gross_debt'] as num?)?.toDouble() ??
        allDocs.fold<double>(0, (s, d) => s + ((d['total_debt_end'] as num?)?.toDouble() ?? 0));
    final totalDebtors = (summary['total_debtors'] as num?)?.toInt() ?? allDocs.length;
    final chronicCount = (summary['chronic_debtors_count'] as num?)?.toInt() ?? 0;
    final chronicSum = (summary['chronic_debt_sum'] as num?)?.toDouble() ?? 0;
    final chronicShare = (summary['chronic_debt_share'] as num?)?.toDouble() ?? 0;
    final pareto = (summary['pareto'] as Map?)?.cast<String, dynamic>() ?? {};
    final top10Share = (pareto['top10_share_pct'] as num?)?.toDouble() ?? 0;

    final agingGroups = ((summary['aging_groups'] as List?) ?? const [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();

    return Column(
      children: [
        _reportHeader(
          'Список неплательщиков',
          subtitle: '${_formatPeriodString(_selectedPeriod ?? '')} • $totalDebtors должников',
        ),
        const Divider(height: 1),
        // Сводка: валовой долг, хроники, Парето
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
                  _statChip('Валовой долг', '${grossDebt.toStringAsFixed(0)} ₽', Colors.red),
                  _statChip('Должников', '$totalDebtors', Colors.orange),
                  _statChip(
                    'Хроники 6+',
                    '$chronicCount (${chronicShare.toStringAsFixed(0)}%)',
                    Colors.deepPurple,
                  ),
                ],
              ),
              if (chronicCount > 0 || top10Share > 0) ...[
                const SizedBox(height: 6),
                Text(
                  'Хронический долг (6+ мес. / никогда): ${chronicSum.toStringAsFixed(0)} ₽'
                  '${top10Share > 0 ? ' • Топ-10% держат ${top10Share.toStringAsFixed(0)}% долга' : ''}',
                  style: TextStyle(fontSize: 11, color: theme.colorScheme.onSurfaceVariant),
                ),
              ],
            ],
          ),
        ),
        // Интерактивные фильтры по давности неоплаты
        if (agingGroups.isNotEmpty)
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
        // Список должников
        Expanded(
          child: debtors.isEmpty
              ? const Center(child: Text('Нет должников по выбранному фильтру 🎉'))
              : ListView.builder(
                  padding: const EdgeInsets.all(8),
                  itemCount: debtors.length,
                  itemBuilder: (_, i) {
                    final doc = debtors[i];
                    final debt = (doc['total_debt_end'] as num?)?.toDouble() ?? 0;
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

                    final severityColor = _debtorAgingColor(bucket, neverPaid, streak);
                    final ageBadge = neverPaid
                        ? 'Никогда не платил'
                        : (partial
                            ? 'Гасит частями'
                            : (streak > 0 ? 'Не платит $streak мес.' : 'Текущий долг'));

                    return Card(
                      margin: const EdgeInsets.only(bottom: 5),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                        side: BorderSide(color: severityColor.withAlpha(65), width: 1),
                      ),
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
                                    spacing: 6,
                                    runSpacing: 4,
                                    children: [
                                      _badge(ageBadge, severityColor),
                                      if (debtMonths > 0.1)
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
                                  '${debt.toStringAsFixed(0)} ₽',
                                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: severityColor),
                                ),
                                Text(
                                  'нач. ${charged.toStringAsFixed(0)}₽',
                                  style: TextStyle(fontSize: 10, color: theme.colorScheme.onSurfaceVariant),
                                ),
                                if (paid > 0.01)
                                  Text(
                                    'опл. +${paid.toStringAsFixed(0)}₽',
                                    style: const TextStyle(fontSize: 10, color: Colors.green, fontWeight: FontWeight.w600),
                                  ),
                              ],
                            ),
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
          subtitle: '${_formatPeriodString(_selectedPeriod ?? '')} • ${allHouses.length} домов, $totalAccounts Л/С'),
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
                      payersShare >= 70 ? Colors.green : Colors.orange),
                  _statChip('Тек. сбор', '${collPct.toStringAsFixed(1)}%',
                      collPct >= 80 ? Colors.green : collPct >= 50 ? Colors.orange : Colors.red),
                  _statChip('Поступ./Нач.', '${cashflowPct.toStringAsFixed(0)}%', Colors.indigo),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  _statChip('Начислено', '${totalCharged.toStringAsFixed(0)} ₽', Colors.blue),
                  _statChip('Поступило', '${totalPaidSum.toStringAsFixed(0)} ₽', Colors.green),
                  _statChip('Валовой долг', '${totalDebt.toStringAsFixed(0)} ₽', totalDebt > 0 ? Colors.red : Colors.green),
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
          child: TextField(
            decoration: InputDecoration(
              hintText: 'Поиск по дому (например: 35 или Ленина)',
              prefixIcon: const Icon(Icons.search, size: 20),
              isDense: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            ),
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
                    final locationId = h['location_id'] as int?;

                    final Color collectionColor;
                    if (collection >= 80) {
                      collectionColor = Colors.green;
                    } else if (collection >= 50) {
                      collectionColor = Colors.orange;
                    } else {
                      collectionColor = Colors.red;
                    }

                    return Card(
                      margin: const EdgeInsets.only(bottom: 6),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: locationId != null ? () {
                          Navigator.push(context, MaterialPageRoute(
                            builder: (_) => _HouseDetailView(
                              locationId: locationId,
                              locationName: name,
                              periodDate: _selectedPeriod,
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
                                  const Icon(Icons.home, size: 18, color: Colors.indigo),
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
                                  _badge('Платили: $paidAcc/$totalAcc', Colors.green),
                                  if (unpaidAcc > 0) _badge('Без оплаты: $unpaidAcc', Colors.red),
                                  if (hChronic > 0)
                                    _badge('Хроники 6+: $hChronic (${hChronicShare.toStringAsFixed(0)}% долга)', Colors.deepPurple),
                                  if (cashflow > 100.5)
                                    _badge('Приток: ${cashflow.toStringAsFixed(0)}%', Colors.indigo),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Row(
                                children: [
                                  Expanded(child: Column(children: [
                                    Text('${charged.toStringAsFixed(0)}₽', style: const TextStyle(color: Colors.blue, fontWeight: FontWeight.bold, fontSize: 13)),
                                    const Text('Начислено', style: TextStyle(fontSize: 10, color: Colors.grey)),
                                  ])),
                                  Expanded(child: Column(children: [
                                    Text('${paid.toStringAsFixed(0)}₽', style: const TextStyle(color: Colors.green, fontWeight: FontWeight.bold, fontSize: 13)),
                                    const Text('Поступило', style: TextStyle(fontSize: 10, color: Colors.grey)),
                                  ])),
                                  Expanded(child: Column(children: [
                                    Text('${debt.toStringAsFixed(0)}₽', style: TextStyle(color: debt > 0 ? Colors.red : Colors.green, fontWeight: FontWeight.bold, fontSize: 13)),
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
                                        backgroundColor: Colors.grey.shade200,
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
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withAlpha(25),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(text, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color)),
    );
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

    // Сводка по всей истории динамики.
    double avgColl = 0, avgPayers = 0;
    double latestChronicShare = 0;
    double totalDebtChange = 0;
    if (periods.isNotEmpty) {
      for (final p in periods) {
        avgColl += (p['collection_current'] as num?)?.toDouble() ?? 0;
        avgPayers += (p['payers_share'] as num?)?.toDouble() ?? 0;
      }
      avgColl /= periods.length;
      avgPayers /= periods.length;
      latestChronicShare = (periods.first['chronic_debt_share'] as num?)?.toDouble() ?? 0;
      final firstStart = (periods.last['total_debt_start'] as num?)?.toDouble() ??
          (periods.last['total_debt'] as num?)?.toDouble() ?? 0;
      final lastEnd = (periods.first['total_debt'] as num?)?.toDouble() ?? 0;
      totalDebtChange = lastEnd - firstStart;
    }

    return Column(
      children: [
        _reportHeader('Помесячная динамика', subtitle: '${periods.length} периодов · реальная картина оплат'),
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
                    avgColl >= 80 ? Colors.green : avgColl >= 50 ? Colors.orange : Colors.red),
                _statChip('Ср. охват ЛС', '${avgPayers.toStringAsFixed(0)}%',
                    avgPayers >= 70 ? Colors.green : Colors.orange),
                _statChip(
                  'Δ долга всего',
                  '${totalDebtChange >= 0 ? "+" : "−"}${totalDebtChange.abs().toStringAsFixed(0)}₽',
                  totalDebtChange <= 0 ? Colors.green : Colors.red,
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

                    final collColor = collCurrent >= 80
                        ? Colors.green
                        : collCurrent >= 50
                            ? Colors.orange
                            : Colors.red;
                    final deltaGood = debtDelta <= 0.01;
                    final chargedWidth = (charged / maxVal).clamp(0.0, 1.0);
                    final paidWidth = (paid / maxVal).clamp(0.0, 1.0);
                    final paidSum = paidCur + paidOld + paidAdv;

                    return Card(
                      margin: const EdgeInsets.only(bottom: 10),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Заголовок: период + ЛС + дельта долга
                            Row(
                              children: [
                                const Icon(Icons.calendar_month, size: 16, color: Colors.cyan),
                                const SizedBox(width: 6),
                                Text(
                                  p['period_label'] ?? _formatPeriodString(p['period']?.toString() ?? ''),
                                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                                ),
                                const SizedBox(width: 8),
                                Text('$count Л/С', style: const TextStyle(fontSize: 11, color: Colors.grey)),
                                const Spacer(),
                                _badge(
                                  'Долг ${debtDelta >= 0 ? "+" : "−"}${debtDelta.abs().toStringAsFixed(0)}₽',
                                  deltaGood ? Colors.green : Colors.red,
                                ),
                              ],
                            ),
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
                                      color: Colors.blue,
                                      minHeight: 8,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                SizedBox(width: 74, child: Text('${charged.toStringAsFixed(0)}₽', textAlign: TextAlign.right,
                                    style: const TextStyle(fontSize: 11, color: Colors.blue, fontWeight: FontWeight.w600))),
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
                                      color: Colors.green,
                                      minHeight: 8,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                SizedBox(width: 74, child: Text('${paid.toStringAsFixed(0)}₽', textAlign: TextAlign.right,
                                    style: const TextStyle(fontSize: 11, color: Colors.green, fontWeight: FontWeight.w600))),
                              ],
                            ),
                            if (recalc.abs() > 0.01) ...[
                              const SizedBox(height: 3),
                              Text(
                                'Перерасчёт: ${recalc >= 0 ? "+" : "−"}${recalc.abs().toStringAsFixed(0)}₽',
                                style: const TextStyle(fontSize: 10.5, color: Colors.deepOrange),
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
                                  payersShare >= 70 ? Colors.green : payersShare >= 40 ? Colors.orange : Colors.red,
                                ),
                                _badge(
                                  'Поступ./Нач.: ${cashflow.toStringAsFixed(0)}%',
                                  cashflow > 100 ? Colors.indigo : Colors.blueGrey,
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
                                        child: Container(height: 6, color: Colors.green),
                                      ),
                                    if (paidOld > 0.01)
                                      Expanded(
                                        flex: (paidOld / paidSum * 1000).round().clamp(1, 1000),
                                        child: Container(height: 6, color: Colors.blue),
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
                                      color: grossDebt > 0 ? Colors.red : Colors.green,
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
                                  color: Colors.red.withAlpha(210),
                                ),
                              ),
                            ],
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
    final charged = (d['total_charged'] as num?)?.toDouble() ?? 0;
    final paid = (d['total_paid'] as num?)?.toDouble() ?? 0;
    final debtEnd = (d['total_debt_end'] as num?)?.toDouble() ?? 0;
    if (debtEnd < -0.01) return 'overpaid';
    if (paid <= 0.01) return 'unpaid';
    if (debtEnd <= 0.01 || (charged > 0 && paid + 0.01 >= charged)) return 'paid';
    return 'partial';
  }

  Widget _buildReceiptsResult(ThemeData theme, bool isDark) {
    final docs = (_reportData?['docs'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final count = docs.length;

    // Счётчики по статусам оплаты
    int paidCnt = 0, partialCnt = 0, unpaidCnt = 0, overpaidCnt = 0;
    for (final d in docs) {
      switch (_receiptStatus(d)) {
        case 'paid':
          paidCnt++;
          break;
        case 'partial':
          partialCnt++;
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
      ('paid', 'Оплатили ($paidCnt)', Colors.green),
      ('partial', 'Частично ($partialCnt)', Colors.orange),
      ('unpaid', 'Без оплаты ($unpaidCnt)', Colors.red),
      if (overpaidCnt > 0) ('overpaid', 'Аванс ($overpaidCnt)', Colors.teal),
    ];

    return Column(
      children: [
        _reportHeader(
          'Реестр квитанций',
          subtitle: '${_formatPeriodString(_selectedPeriod ?? '')} • $count документов'
              '${filtered.length != count ? ' (показано ${filtered.length})' : ''}',
        ),
        const Divider(height: 1),
        // Поиск
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
          child: TextField(
            controller: _receiptsSearchController,
            decoration: InputDecoration(
              hintText: 'Поиск по ФИО, адресу, Л/С...',
              prefixIcon: const Icon(Icons.search, size: 20),
              suffixIcon: searchQuery.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear, size: 18),
                      onPressed: () => setState(() => _receiptsSearchController.clear()),
                    )
                  : null,
              isDense: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            ),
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
        // Итоговая строка (пересчитывается по отфильтрованному списку)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          color: theme.colorScheme.surfaceContainerHighest.withAlpha(80),
          child: Row(
            children: [
              Text(
                filtered.length == count ? 'ИТОГО:' : 'ПО ФИЛЬТРУ (${filtered.length}):',
                style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700),
              ),
              const Spacer(),
              _miniStat('Начало', totalStart, theme.colorScheme.onSurfaceVariant),
              const SizedBox(width: 10),
              _miniStat('Начисл.', totalCharged, Colors.blue),
              const SizedBox(width: 10),
              _miniStat('Оплач.', totalPaid, Colors.green),
              const SizedBox(width: 10),
              _miniStat('Конец', totalDebt, totalDebt > 0.01 ? Colors.red : Colors.green),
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
              SizedBox(width: 68, child: Text('Начисл.', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700), textAlign: TextAlign.right)),
              SizedBox(width: 68, child: Text('Оплач.', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700), textAlign: TextAlign.right)),
              SizedBox(width: 72, child: Text('Конец', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700), textAlign: TextAlign.right)),
            ],
          ),
        ),
        // Список документов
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
                    final statusColor = status == 'paid'
                        ? Colors.green
                        : status == 'overpaid'
                            ? Colors.teal
                            : status == 'partial'
                                ? Colors.orange
                                : Colors.red;

                    return Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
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
                                  '${docStart.abs() > 0.01 ? ' • нач. ${docStart.toStringAsFixed(0)}₽' : ''}'
                                  '${docRecalc.abs() > 0.01 ? ' • перер. ${docRecalc >= 0 ? "+" : "−"}${docRecalc.abs().toStringAsFixed(0)}₽' : ''}',
                                  style: TextStyle(fontSize: 10, color: theme.colorScheme.onSurfaceVariant),
                                  maxLines: 1, overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ),
                          ),
                          SizedBox(width: 68, child: Text(docCharged.toStringAsFixed(0),
                              style: const TextStyle(fontSize: 11), textAlign: TextAlign.right)),
                          SizedBox(width: 68, child: Text(docPaid.toStringAsFixed(0),
                              style: const TextStyle(fontSize: 11, color: Colors.green), textAlign: TextAlign.right)),
                          SizedBox(width: 72, child: Text(
                              docDebt < -0.01 ? '−${(-docDebt).toStringAsFixed(0)}' : docDebt.toStringAsFixed(0),
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700,
                                color: docDebt > 0.01 ? Colors.red : Colors.green),
                              textAlign: TextAlign.right)),
                        ],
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
        Text('${value.toStringAsFixed(0)}₽', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: color)),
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
    final rawBenefits = _reportData?['benefits'];
    final List benefitsList = rawBenefits is List ? rawBenefits : [];
    final items = benefitsList.cast<Map<String, dynamic>>();
    final byCategory = <String, List<Map<String, dynamic>>>{};
    for (final b in items) {
      final cat = b['category'] as String? ?? 'other';
      byCategory.putIfAbsent(cat, () => []).add(b);
    }

    final totalPeople = items.length;
    final avgDiscount = totalPeople > 0
        ? items.fold<double>(0, (sum, b) => sum + ((b['discount_percent'] as num?)?.toDouble() ?? 0)) / totalPeople
        : 0.0;

    return Column(
      children: [
        _reportHeader('Статистика льгот',
          subtitle: 'Всего: $totalPeople льготников • Средняя скидка: ${avgDiscount.toStringAsFixed(1)}%'),
        const Divider(height: 1),
        Expanded(
          child: byCategory.isEmpty
              ? const Center(child: Text('Нет данных о льготниках'))
              : ListView(
                  padding: const EdgeInsets.all(12),
                  children: byCategory.entries.map((e) {
                    final catLabel = e.value.isNotEmpty
                        ? _resolveBenefitLabel(e.value.first, e.key)
                        : (_benefitCategoryLabels[e.key] ?? e.key);
                    final totalDiscount = e.value.fold<double>(0, (sum, b) => sum + ((b['discount_percent'] as num?)?.toDouble() ?? 0));
                    final avgCatDiscount = e.value.isNotEmpty ? totalDiscount / e.value.length : 0;
                    final percent = totalPeople > 0 ? (e.value.length / totalPeople * 100) : 0;

                    return Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const Icon(Icons.card_giftcard, color: Colors.purple, size: 18),
                                const SizedBox(width: 8),
                                Expanded(child: Text(catLabel, style: const TextStyle(fontWeight: FontWeight.bold))),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(color: Colors.purple.withAlpha(25), borderRadius: BorderRadius.circular(8)),
                                  child: Text('${e.value.length} чел. (${percent.toStringAsFixed(0)}%)',
                                      style: const TextStyle(color: Colors.purple, fontSize: 11, fontWeight: FontWeight.w600)),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(3),
                              child: LinearProgressIndicator(
                                value: totalPeople > 0 ? e.value.length / totalPeople : 0,
                                backgroundColor: Colors.grey.withAlpha(35),
                                color: Colors.purple.shade300,
                                minHeight: 4,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text('Средний % скидки: ${avgCatDiscount.toStringAsFixed(1)}%',
                                style: const TextStyle(fontSize: 12, color: Colors.grey)),
                          ],
                        ),
                      ),
                    );
                  }).toList(),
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
            const SnackBar(content: Text('⚠️ Нет данных для экспорта в PDF'), backgroundColor: Colors.orange),
          );
        }
        setState(() => _isExporting = false);
        return;
      }

      final pages = _buildPdfPages(type, title, ttf);

      for (final page in pages) {
        pdf.addPage(page);
      }

      final dir = await getTemporaryDirectory();
      final fileName = 'report_${type}_${_selectedPeriod ?? 'all'}.pdf';
      final file = File('${dir.path}/$fileName');
      await file.writeAsBytes(await pdf.save());

      if (mounted) {
        final savedPath = await FileExportHelper.exportFile(
          sourceFile: file,
          fileName: fileName,
          mimeType: 'application/pdf',
          subject: '$title — $_selectedLocationName',
        );
        if (savedPath != null && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('✅ PDF сохранён: $savedPath'), backgroundColor: Colors.green),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('❌ Ошибка PDF: $e'), backgroundColor: Colors.red),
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
      subtitle: '${_formatPeriodString(_selectedPeriod ?? '')} • $_selectedLocationName • ${debtors.length} должников',
      headers: ['#', 'ФИО', 'Адрес', 'Л/С', 'Давность', 'Посл. опл.', 'Долг'],
      columnWidths: {
        0: const pw.FixedColumnWidth(22),
        1: const pw.FlexColumnWidth(2.3),
        2: const pw.FlexColumnWidth(2.2),
        3: const pw.FlexColumnWidth(1.1),
        4: const pw.FlexColumnWidth(1.1),
        5: const pw.FlexColumnWidth(1.1),
        6: const pw.FlexColumnWidth(1.1),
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
        return <String>[
          '${i + 1}',
          doc['fio'] ?? '',
          doc['address'] ?? '',
          doc['account_number'] ?? '',
          ageStr,
          doc['last_paid_label']?.toString() ?? '—',
          _f(doc['total_debt_end']),
        ];
      }).toList(),
      totals: () {
        double td = 0;
        for (final d in debtors) { td += _n(d['total_debt_end']); }
        return <String>['', 'ИТОГО', '', '${debtors.length}', '', '', _f(td)];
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
    return _paginatedTable(
      ttf: ttf,
      title: title,
      subtitle: '$_selectedLocationName • ${items.length} льготников',
      headers: ['#', 'ФИО', 'Категория', 'Скидка %'],
      columnWidths: {0: const pw.FixedColumnWidth(25), 1: const pw.FlexColumnWidth(3),
        2: const pw.FlexColumnWidth(2), 3: const pw.FixedColumnWidth(55)},
      rows: items.asMap().entries.map((e) {
        final i = e.key;
        final b = e.value;
        final catKey = b['category']?.toString() ?? 'other';
        return <String>[
          '${i + 1}',
          b['resident_name'] ?? b['fio'] ?? '',
          _resolveBenefitLabel(b, catKey),
          '${(b['discount_percent'] as num?)?.toStringAsFixed(1) ?? '—'}%',
        ];
      }).toList(),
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
  String _f(dynamic v) => _n(v).toStringAsFixed(0);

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
    if (_selectedPeriod == null) return;

    setState(() => _isExporting = true);

    try {
      final dio = ref.read(dioProvider);
      final params = <String, dynamic>{
        'period_date': _selectedPeriod,
      };
      if (_selectedLocationId != null) params['location_id'] = _selectedLocationId;

      final resp = await dio.get(
        '/payment-documents/export/excel',
        queryParameters: params,
        options: Options(responseType: ResponseType.bytes),
      );

      if (resp.statusCode == 200) {
        final dir = await getTemporaryDirectory();
        final filename = 'report_${_selectedPeriod ?? 'all'}.xlsx';
        final file = File('${dir.path}/$filename');
        await file.writeAsBytes(resp.data as List<int>);

        if (mounted) {
          final savedPath = await FileExportHelper.exportFile(
            sourceFile: file,
            fileName: filename,
            mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
            subject: 'Отчёт ЖКУ $_selectedPeriod',
          );
          if (savedPath != null && mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('✅ Сохранено: $savedPath'), backgroundColor: Colors.green),
            );
          }
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('❌ Ошибка экспорта: $e'), backgroundColor: Colors.red),
        );
      }
    }
    setState(() => _isExporting = false);
  }

  void _showPeriodPicker() {
    if (_periods.isEmpty) return;
    final oldPeriod = _selectedPeriod;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Выбор периода'),
        content: SizedBox(
          width: 300,
          height: 400,
          child: ListView(
            children: _periods.map((p) => ListTile(
              leading: const Icon(Icons.calendar_today, size: 20),
              title: Text(_formatPeriodString(p)),
              selected: p == _selectedPeriod,
              onTap: () {
                setState(() => _selectedPeriod = p);
                Navigator.pop(ctx);
              },
            )).toList(),
          ),
        ),
      ),
    ).then((_) {
      // Перезагрузить отчёт если период изменился и отчёт уже открыт
      if (_selectedPeriod != oldPeriod && _reportData != null) {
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
                    TextField(
                      controller: searchCtrl,
                      decoration: const InputDecoration(
                        hintText: 'Поиск...',
                        prefixIcon: Icon(Icons.search),
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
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
                            leading: const Icon(Icons.public, color: Colors.blue),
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
              ? Center(child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('❌ $_error', style: const TextStyle(color: Colors.red)),
                    const SizedBox(height: 12),
                    ElevatedButton(onPressed: _load, child: const Text('Повторить')),
                  ],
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
          Card(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      _stat('Всего ЛС', '$totalAcc', Colors.indigo),
                      _stat('Платили', '$paidAcc', Colors.green),
                      _stat('Без опл.', '$unpaidAcc', unpaidAcc > 0 ? Colors.red : Colors.green),
                      _stat('Охват', totalAcc > 0 ? '${(paidAcc / totalAcc * 100).toStringAsFixed(0)}%' : '—',
                          paidAcc >= totalAcc * 0.7 ? Colors.green : Colors.orange),
                    ],
                  ),
                  if (chronicAcc > 0) ...[
                    const SizedBox(height: 8),
                    Text(
                      'Хронические должники (6+ мес.): $chronicAcc ЛС (${chronicShare.toStringAsFixed(0)}% долга дома)',
                      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Colors.red),
                    ),
                  ],
                ],
              ),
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
                  final collColor = mColl >= 80 ? Colors.green : mColl >= 50 ? Colors.orange : Colors.red;

                  return Card(
                    margin: const EdgeInsets.only(right: 8),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    child: Container(
                      width: 142,
                      padding: const EdgeInsets.all(10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(m['period_label'] ?? _formatPeriod(m['period']),
                              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12)),
                          const Spacer(),
                          Text('Платили: $mPaid/$mTotal ЛС', style: const TextStyle(fontSize: 10.5)),
                          if (mCash > 100.5)
                            Text('Приток: ${mCash.toStringAsFixed(0)}%',
                                style: const TextStyle(fontSize: 10, color: Colors.indigo)),
                          const SizedBox(height: 4),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(3),
                            child: LinearProgressIndicator(
                              value: (mColl / 100).clamp(0.0, 1.0),
                              backgroundColor: Colors.grey.shade200,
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
          TextField(
            decoration: InputDecoration(
              hintText: 'Поиск ЛС, ФИО или квартиры...',
              prefixIcon: const Icon(Icons.search, size: 20),
              isDense: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            ),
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
              statusColor = Colors.green;
            } else if (isPaid || partial) {
              statusColor = Colors.blue;
            } else if (neverPaid || unpaidMonths >= 6) {
              statusColor = Colors.red;
            } else {
              statusColor = Colors.orange;
            }

            return Card(
              margin: const EdgeInsets.only(bottom: 4),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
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
                          Text(a['account_number'], style: TextStyle(fontSize: 11, color: Colors.grey.shade600)),
                      ],
                    ),
                    if (a['address'] != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2, left: 22),
                        child: Text(a['address'], style: TextStyle(fontSize: 11, color: Colors.grey.shade600)),
                      ),
                    const SizedBox(height: 6),
                    Padding(
                      padding: const EdgeInsets.only(left: 22),
                      child: Wrap(
                        spacing: 10,
                        runSpacing: 4,
                        children: [
                          Text('Нач: ${charged.toStringAsFixed(0)}₽', style: const TextStyle(fontSize: 11, color: Colors.blue)),
                          Text('Опл: ${paid.toStringAsFixed(0)}₽', style: const TextStyle(fontSize: 11, color: Colors.green)),
                          Text('Долг: ${debt.toStringAsFixed(0)}₽',
                              style: TextStyle(fontSize: 11, color: debt > 0 ? Colors.red : Colors.green, fontWeight: FontWeight.w600)),
                          if (neverPaid)
                            Text('Никогда не платил', style: TextStyle(fontSize: 10, color: Colors.red.shade700, fontWeight: FontWeight.w700))
                          else if (unpaidMonths > 0)
                            Text('Не платит $unpaidMonths мес.', style: TextStyle(fontSize: 10, color: Colors.red.shade700, fontWeight: FontWeight.w600)),
                          if (debtMonths > 0.1)
                            Text('≈${debtMonths.toStringAsFixed(1)} мес.', style: const TextStyle(fontSize: 10, color: Colors.blueGrey)),
                        ],
                      ),
                    ),
                  ],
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
