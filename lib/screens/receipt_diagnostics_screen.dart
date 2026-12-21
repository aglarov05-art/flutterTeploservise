import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/permission_key.dart';
import '../models/receipt_reconcile_models.dart';
import '../services/permission_service.dart';
import '../services/receipt_reconcile_service.dart';
import '../utils/app_theme.dart';
import '../utils/money_format.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/ios_ui.dart';
import '../widgets/receipt_reconcile_sheet.dart';
import 'cashier_detail_screen.dart';
import 'receipt_reconcile_screen.dart';
import '../utils/directory_search.dart';

/// Категории диагностики (`app/services/receipt_diagnostics_service.py`).
class _AnomalyClassMeta {
  final String code;
  final String title;
  final String shortTitle;
  final IconData icon;
  final Color Function(BuildContext) colorOf;

  const _AnomalyClassMeta({
    required this.code,
    required this.title,
    required this.shortTitle,
    required this.icon,
    required this.colorOf,
  });
}

final List<_AnomalyClassMeta> _kAnomalyClasses = [
  _AnomalyClassMeta(
    code: 'period_shift_import',
    title: 'Сдвиг периода импорта',
    shortTitle: 'Сдвиг периода',
    icon: Icons.date_range_rounded,
    colorOf: (c) => AppTheme.red(c),
  ),
  _AnomalyClassMeta(
    code: 'bundled_tariff_odn_doubling',
    title: 'Удвоение ОДН (тариф-матрёшка)',
    shortTitle: 'Тариф-матрёшка',
    icon: Icons.layers_rounded,
    colorOf: (c) => AppTheme.orange(c),
  ),
  _AnomalyClassMeta(
    code: 'service_months_mismatch',
    title: 'Входящее сальдо ТО и ОДН',
    shortTitle: 'Оценка ТО и ОДН',
    icon: Icons.compare_arrows_rounded,
    colorOf: (_) => AppTheme.systemPurple,
  ),
  _AnomalyClassMeta(
    code: 'false_overpayment_or_advance',
    title: 'Сальдо лицевого счёта и услуг',
    shortTitle: 'Сальдо ЛС и услуг',
    icon: Icons.account_balance_wallet_outlined,
    colorOf: (_) => AppTheme.systemIndigo,
  ),
  _AnomalyClassMeta(
    code: 'balance_formula_mismatch',
    title: 'Сальдо в документе расходится с расчётом',
    shortTitle: 'Формула сальдо',
    icon: Icons.calculate_outlined,
    colorOf: (c) => AppTheme.red(c),
  ),
  _AnomalyClassMeta(
    code: 'declared_period_mismatch',
    title: 'Назначение и зачёт платежа',
    shortTitle: 'Период платежа',
    icon: Icons.event_note_rounded,
    colorOf: (c) => AppTheme.orange(c),
  ),
  _AnomalyClassMeta(
    code: 'single_service_advance_dump',
    title: 'Слив аванса в 1 услугу',
    shortTitle: 'Слив аванса',
    icon: Icons.waterfall_chart_rounded,
    colorOf: (c) => AppTheme.accent(c),
  ),
];

_AnomalyClassMeta _metaForAnomaly(String code) {
  for (final m in _kAnomalyClasses) {
    if (m.code == code) return m;
  }
  return _AnomalyClassMeta(
    code: code,
    title: code,
    shortTitle: code,
    icon: Icons.warning_amber_rounded,
    colorOf: (c) => AppTheme.orange(c),
  );
}

String _paymentPeriodDetails(OrgAnomalyItem item) {
  final data = item.details;
  String range(String prefix) {
    final from = data['${prefix}_from']?.toString();
    final to = data['${prefix}_to']?.toString();
    if (from == null || from.isEmpty || to == null || to.isEmpty) {
      return 'нет данных';
    }
    if (from == to) return formatPeriodRu(from);
    return '${formatPeriodRu(from)} — ${formatPeriodRu(to)}';
  }

  final amount = parseMoneyInput(data['amount']?.toString() ?? '');
  final ids = data['operation_ids'];
  return [
    if (amount != null) 'Платёж ${formatRub(amount)}',
    'В назначении · ${range('declared')}',
    'Зачёт по расчёту · ${range('calculated')}',
    if (ids is List && ids.isNotEmpty) 'Операции № ${ids.join(', ')}',
    if (item.explanation.trim().isNotEmpty) item.explanation.trim(),
  ].join('\n');
}

String? _diagnosticDetails(OrgAnomalyItem item) {
  if (item.anomalyType == 'declared_period_mismatch') {
    return _paymentPeriodDetails(item);
  }
  // В старых ответах по сальдо label и explanation содержат оценочные
  // выводы. Для этих трёх кодов показываем исходные суммы из details.
  final data = item.details;
  final stage = switch (item.anomalyType) {
    'service_months_mismatch' => 'start',
    'false_overpayment_or_advance' || 'balance_formula_mismatch' => 'end',
    _ => null,
  };
  if (stage == null) return null;
  final start = (data['balance_stage'] ?? stage) == 'start';
  final month = DateTime.tryParse(item.periodDate ?? '');
  final period = month == null
      ? '(месяц не указан)'
      : '${month.month.toString().padLeft(2, '0')}.${month.year}';
  final lines = ['На ${start ? 'начало' : 'конец'} периода $period'];
  double? number(Object? value) {
    final n = double.tryParse(value?.toString().replaceAll(',', '.') ?? '');
    return n != null && n.isFinite ? n : null;
  }

  String signed(Object? value) {
    final n = number(value);
    return n == null ? '—' : formatRub(n, showSign: true);
  }

  switch (item.anomalyType) {
    case 'service_months_mismatch':
      for (final (name, service, key) in const [
        ('ТО', 'maintenance', 'maintenance_months'),
        ('ОДН', 'odn_electricity', 'odn_months'),
      ]) {
        final balance = data['debt_${service}_start'];
        final charge = number(data['charged_$service']);
        final months = number(data[key]);
        if (balance == null && months == null) continue;
        lines.add([
          '$name ${signed(balance)}',
          if (charge != null) 'начислено ${formatRub(charge)}',
          if (months != null) 'оценка ${formatMoneyNumber(months, showSign: true)} мес.',
        ].join(' · '));
      }
      lines.add('Оценка в месяцах равна сальдо, делённому на начисление за период. '
          'Фактические периоды уточняйте по истории платежей и начислений.');
    case 'false_overpayment_or_advance':
      final total = number(data['total_debt_end']);
      final label = switch (total ?? 0.0) {
        < 0 => 'Переплата по ЛС',
        > 0 => 'Долг по ЛС',
        _ => 'Сальдо ЛС',
      };
      lines.add('$label ${signed(total)}');
      for (final key in ['negative_services', 'positive_services']) {
        final balances = data[key];
        if (balances is! Map) continue;
        for (final row in balances.entries) {
          lines.add('${receiptServiceLabelRu(row.key.toString())} ${signed(row.value)}');
        }
      }
    case 'balance_formula_mismatch':
      lines.add('Расчёт = входящее сальдо + начисления + перерасчёт − оплата.');
      final services = data['services'];
      if (services is List) {
        for (final row in services.whereType<Map>()) {
          final name = receiptServiceLabelRu(row['service']?.toString() ?? 'Услуга');
          lines.add('$name · по расчёту ${signed(row['expected_end'])} · '
              'в документе ${signed(row['actual_end'])} · '
              'разница ${signed(row['delta'])}');
          final correctionId = int.tryParse(row['manual_correction_id']?.toString() ?? '');
          if (correctionId != null && correctionId > 0) {
            lines.add('Ручная корректировка № $correctionId');
          }
        }
      }
  }
  return lines.join('\n');
}

/// Экран / вкладка «Диагностика аномалий базы» + безопасный 2-шаговый инструмент
/// `org-period-shift` (только ADMIN + `receipt_reconcile.apply`).
/// 100% Web-safe (`Uint8List` только через `ReceiptReconcileService`).
class ReceiptDiagnosticsScreen extends ConsumerStatefulWidget {
  final int? initialLocationId;
  final String? initialPeriodDate;

  const ReceiptDiagnosticsScreen({
    super.key,
    this.initialLocationId,
    this.initialPeriodDate,
  });

  @override
  ConsumerState<ReceiptDiagnosticsScreen> createState() =>
      _ReceiptDiagnosticsScreenState();
}

class _ReceiptDiagnosticsScreenState
    extends ConsumerState<ReceiptDiagnosticsScreen>
    with RealtimeScreenMixin<ReceiptDiagnosticsScreen> {
  OrgDiagnosticsReport? _report;
  bool _loading = true;
  int _request = 0;
  String? _error;

  String? _selectedAnomalyType;
  int? _selectedLocationId;
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _selectedLocationId = widget.initialLocationId;
    _loadDiagnostics();
    subscribeRealtime(
      const {'receipt_reconcile', 'payment_document', 'tariff', 'account', 'cashier_operation', 'saved_location'},
      readsFromServer: true,
      onEvents: (_) => _loadDiagnostics(silent: true),
    );
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadDiagnostics({bool silent = false}) async {
    final request = ++_request;
    final perms = ref.read(permissionStateProvider);
    if (!perms.hasPermission(PermissionKey.receiptReconcileRead)) {
      if (mounted) setState(() => _loading = false);
      return;
    }

    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final service = ref.read(receiptReconcileServiceProvider);
      final report = await service.getDiagnostics(
        locationId: _selectedLocationId,
        periodDate: widget.initialPeriodDate,
      );
      if (!mounted || request != _request) return;
      setState(() {
        _report = report;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted || request != _request) return;
      setState(() {
        _loading = false;
        if (!silent) {
          _error = ReceiptReconcileService.extractErrorMessage(e);
        }
      });
    }
  }

  Map<int, String> _collectLocations(OrgDiagnosticsReport report) {
    final out = <int, String>{};
    for (final it in report.items) {
      if (it.locationId != null) {
        out[it.locationId!] = it.locationName?.trim().isNotEmpty == true
            ? it.locationName!.trim()
            : 'Дом #${it.locationId}';
      }
    }
    return out;
  }

  List<OrgAnomalyItem> _filteredItems(OrgDiagnosticsReport report) {
    final q = _searchCtrl.text.trim().toLowerCase();
    final search = AddressSearchQuery(q);
    return report.items.where((it) {
      if (_selectedAnomalyType != null &&
          it.anomalyType != _selectedAnomalyType) {
        return false;
      }
      if (_selectedLocationId != null && it.locationId != _selectedLocationId) {
        return false;
      }
      if (q.isEmpty) return true;
      final details = _diagnosticDetails(it);
      final hay = [
        it.accountNumber ?? '',
        it.fio ?? '',
        it.address ?? '',
        it.locationName ?? '',
        details == null ? it.label : _metaForAnomaly(it.anomalyType).title,
        _subReasonHumanLabel(it) ?? '',
        details ?? it.explanation,
      ].join(' ').toLowerCase();
      return hay.contains(q) || search.matches(
        it.address ?? '',
        extra: [it.locationName],
      );
    }).toList();
  }

  String _defaultShiftFromPeriod() {
    final items = _report?.items ?? const <OrgAnomalyItem>[];
    for (final it in items) {
      if (it.anomalyType == 'period_shift_import' &&
          it.periodDate != null &&
          it.periodDate!.length >= 10) {
        return it.periodDate!.substring(0, 10);
      }
    }
    final now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-01';
  }

  String _previousMonthIso(String isoDate) {
    final dt = DateTime.tryParse(isoDate);
    if (dt == null) return isoDate;
    final prev = dt.month == 1
        ? DateTime(dt.year - 1, 12, 1)
        : DateTime(dt.year, dt.month - 1, 1);
    return '${prev.year}-${prev.month.toString().padLeft(2, '0')}-01';
  }

  Future<void> _openOrgPeriodShiftDialog() async {
    final fromDefault = _defaultShiftFromPeriod();
    final toDefault = _previousMonthIso(fromDefault);
    final applied = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => OrgPeriodShiftDialog(
        initialFromPeriodDate: fromDefault,
        initialToPeriodDate: toDefault,
        locationId: _selectedLocationId,
      ),
    );
    if (applied == true && mounted) {
      await _loadDiagnostics();
    }
  }

  String? _subReasonHumanLabel(OrgAnomalyItem item) {
    if (item.anomalyType == 'declared_period_mismatch') {
      return 'Требуется сверка с исходным чеком';
    }
    final sr = (item.subReason ?? '').trim().toLowerCase();
    if (sr.isEmpty) return null;
    if (item.anomalyType == 'service_months_mismatch') {
      return switch (sr) {
        'historical_odn_tariff_change' when item.details['balance_stage'] == 'start' =>
          'Оценка согласуется с историей тарифов ОДН',
        'historical_odn_tariff_change' || 'unconfirmed_tariff_change' =>
          'Сверьте историю тарифов ОДН',
        'opposite_service_balances' => 'Сальдо услуг разного знака',
        'different_advances' => 'Разные авансы по услугам',
        'one_service_balance' => 'Остаток по одной услуге',
        'partial_maintenance' => 'Остаток ТО не кратен начислению',
        'missing_or_extra_month' => 'Сверьте периоды по услугам',
        _ => null,
      };
    }
    if (item.anomalyType == 'false_overpayment_or_advance' ||
        item.anomalyType == 'balance_formula_mismatch') {
      return null;
    }
    if (sr.startsWith('dumped_into_')) {
      final svc = sr.substring('dumped_into_'.length);
      return 'Слив в услугу: ${receiptServiceLabelRu(svc)}';
    }
    return item.subReason;
  }

  @override
  Widget build(BuildContext context) {
    final perms = ref.watch(permissionStateProvider);
    final canRead = perms.hasPermission(PermissionKey.receiptReconcileRead);
    final canScan = perms.hasPermission(PermissionKey.receiptReconcileScan);
    final canShiftOrgPeriod = perms.isAdmin &&
        perms.hasPermission(PermissionKey.receiptReconcileApply);

    return Scaffold(
      appBar: AppBar(
        titleSpacing: MediaQuery.sizeOf(context).width < 500 ? 4 : null,
        title: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(MediaQuery.sizeOf(context).width < 500
              ? 'Диагностика' : 'Диагностика аномалий базы'),
        ),
        actions: [
          if (canShiftOrgPeriod)
            IconButton(
              key: const Key('diag_org_period_shift_btn'),
              tooltip: 'Исправить сдвиг периода организации (ADMIN)',
              icon: const Icon(Icons.date_range_rounded),
              onPressed: _openOrgPeriodShiftDialog,
            ),
          if (canScan || canRead)
            IconButton(
              key: const Key('diag_open_reconcile_screen_btn'),
              tooltip: 'Сверка по старым чекам',
              icon: const Icon(Icons.document_scanner_rounded),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const ReceiptReconcileScreen(),
                ),
              ),
            ),
          IconButton(
            tooltip: 'Обновить диагностику',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loadDiagnostics,
          ),
        ],
      ),
      body: !canRead
          ? IosEmptyState(
              icon: Icons.lock_outline_rounded,
              iconColor: AppTheme.orange(context),
              title: 'Нет доступа к диагностике аномалий',
              subtitle:
                  'Для просмотра диагностики требуется право «receipt_reconcile.read».',
            )
          : _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                  ? IosEmptyState(
                      icon: Icons.error_outline_rounded,
                      iconColor: AppTheme.red(context),
                      title: 'Ошибка загрузки диагностики',
                      subtitle: _error!,
                      action: FilledButton.icon(
                        onPressed: _loadDiagnostics,
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        label: const Text('Повторить'),
                      ),
                    )
                  : _buildReportBody(
                      context,
                      _report!,
                      canScan: canScan,
                      canRead: canRead,
                      canShiftOrgPeriod: canShiftOrgPeriod,
                    ),
    );
  }

  Widget _buildReportBody(
    BuildContext context,
    OrgDiagnosticsReport report, {
    required bool canScan,
    required bool canRead,
    required bool canShiftOrgPeriod,
  }) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final locations = _collectLocations(report);
    final items = _filteredItems(report);
    final checks = report.items.where((item) => item.severity != 'low').length;
    final informational = report.items.length - checks;
    final hasPeriodShift = (report.summary['period_shift_import'] ?? 0) > 0;

    final width = MediaQuery.sizeOf(context).width;
    final compact = width < 720;
    final summary = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        _summaryKpiTile(
          context,
          label: 'Проверено ЛС',
          value: '${report.checkedAccountsCount}',
          color: AppTheme.accent(context),
        ),
        _summaryKpiTile(
          context,
          label: 'Проверено ПД',
          value: '${report.checkedDocumentsCount}',
          color: AppTheme.systemIndigo,
        ),
        _summaryKpiTile(
          context,
          label: 'Справочно',
          value: '$informational',
          color: AppTheme.accent(context),
        ),
        _summaryKpiTile(
          context,
          label: 'Для проверки',
          value: '$checks',
          color: checks > 0
              ? AppTheme.red(context)
              : AppTheme.green(context),
        ),
        _summaryKpiTile(
          context,
          label: 'Затронуто ЛС',
          value: '${report.affectedAccountsCount}',
          color: AppTheme.orange(context),
        ),
      ],
    );
    final search = TextField(
      key: const Key('diag_search_field'),
      controller: _searchCtrl,
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(
        prefixIcon: const Icon(Icons.search_rounded),
        hintText: 'ЛС, ФИО или адрес',
        isDense: true,
        border: const OutlineInputBorder(),
        suffixIcon: _searchCtrl.text.isNotEmpty
            ? IconButton(
                icon: const Icon(Icons.clear_rounded),
                onPressed: () {
                  _searchCtrl.clear();
                  setState(() {});
                },
              )
            : null,
      ),
    );
    final locationFilter = DropdownButtonFormField<int?>(
      key: const Key('diag_location_dropdown'),
      initialValue: locations.containsKey(_selectedLocationId)
          ? _selectedLocationId
          : null,
      isExpanded: true,
      decoration: const InputDecoration(
        labelText: 'Дом',
        isDense: true,
        border: OutlineInputBorder(),
      ),
      items: [
        const DropdownMenuItem<int?>(
          value: null,
          child: Text('Все дома'),
        ),
        for (final entry in locations.entries)
          DropdownMenuItem<int?>(
            value: entry.key,
            child: Text(
              entry.value,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      onChanged: (val) =>
          setState(() => _selectedLocationId = val),
    );

    final tariffs = [
      for (final t in report.tariffAnomalies)
        Text(
          '• Тариф #${t['tariff_id'] ?? '?'} (${t['service'] ?? 'maintenance'}): '
          '${t['rate'] ?? '—'} ₽/м² — ${t['explanation'] ?? 'включает ОДН внутри основного тарифа'}',
          style: const TextStyle(fontSize: 12),
        ),
    ];

    return RefreshIndicator(
      onRefresh: _loadDiagnostics,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        children: [
          // Верхняя сводка по организации
          if (compact)
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: Text(
                'Для проверки · $checks',
                style: TextStyle(
                  color: checks > 0 ? AppTheme.red(context) : AppTheme.green(context),
                  fontWeight: FontWeight.w600,
                ),
              ),
              children: [summary],
            )
          else
            summary,

          // Баннер безопасного исправления сдвига периода (только ADMIN + apply)
          if (canShiftOrgPeriod && hasPeriodShift) ...[
            const SizedBox(height: 12),
            if (compact)
              FilledButton.tonalIcon(
                key: const Key('diag_period_shift_cta_btn'),
                onPressed: _openOrgPeriodShiftDialog,
                icon: const Icon(Icons.date_range_rounded),
                label: const Text('Исправить сдвиг периода'),
              )
            else
              Container(
                key: const Key('diag_period_shift_cta_banner'),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppTheme.red(context).withAlpha(22),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppTheme.red(context).withAlpha(110)),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.date_range_rounded,
                      color: AppTheme.red(context),
                      size: 22,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Обнаружен сдвиг периода при импорте',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            'Доступен безопасный 2-шаговый перенос периода организации (preview → confirm_token → apply).',
                            style: TextStyle(
                              fontSize: 12,
                              color: cs.onSurface.withAlpha(185),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      key: const Key('diag_period_shift_cta_btn'),
                      style: FilledButton.styleFrom(
                        backgroundColor: AppTheme.red(context),
                      ),
                      onPressed: _openOrgPeriodShiftDialog,
                      child: const Text('Исправить сдвиг'),
                    ),
                  ],
                ),
              ),
          ],

          // Фильтры категорий диагностики
          const SizedBox(height: 12),
          if (compact)
            DropdownButton<String?>(
              key: const Key('diag_category_menu'),
              value: _selectedAnomalyType,
              isExpanded: true,
              itemHeight: null,
              items: [
                DropdownMenuItem(
                  key: const Key('diag_filter_all'),
                  child: Text('Все категории (${report.totalAllAnomalies})'),
                ),
                for (final meta in _kAnomalyClasses)
                  if ((report.summary[meta.code] ?? 0) > 0 || meta.code == _selectedAnomalyType)
                    DropdownMenuItem(
                      key: Key('diag_filter_${meta.code}'),
                      value: meta.code,
                      child: Text('${meta.shortTitle} (${report.summary[meta.code] ?? 0})'),
                    ),
              ],
              onChanged: (value) => setState(() => _selectedAnomalyType = value),
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilterChip(
                  key: const Key('diag_filter_all'),
                  selected: _selectedAnomalyType == null,
                  label: Text('Все (${report.totalAllAnomalies})'),
                  onSelected: (_) =>
                      setState(() => _selectedAnomalyType = null),
                ),
                for (final meta in _kAnomalyClasses)
                  FilterChip(
                    key: Key('diag_filter_${meta.code}'),
                    selected: _selectedAnomalyType == meta.code,
                    avatar: Icon(
                      meta.icon,
                      size: 16,
                      color: meta.colorOf(context),
                    ),
                    label: Text(
                      '${meta.shortTitle} (${report.summary[meta.code] ?? 0})',
                    ),
                    onSelected: (selected) => setState(
                      () => _selectedAnomalyType = selected ? meta.code : null,
                    ),
                  ),
              ],
            ),

          // Поиск и фильтр по дому
          const SizedBox(height: 12),
          if (width < 500) ...[
            search,
            if (locations.isNotEmpty) ...[
              const SizedBox(height: 12),
              locationFilter,
            ],
          ] else
            Row(
              children: [
                Expanded(flex: 3, child: search),
                if (locations.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Expanded(flex: 2, child: locationFilter),
                ],
              ],
            ),

          // Блок тарифов-матрёшек (если есть)
          if (report.tariffAnomalies.isNotEmpty) ...[
            const SizedBox(height: 12),
            if (compact)
              ExpansionTile(
                key: const Key('diag_tariff_anomalies_card'),
                tilePadding: EdgeInsets.zero,
                title: Text('Тарифы-матрёшки (${report.tariffAnomalies.length})'),
                children: tariffs,
              )
            else
              Container(
                key: const Key('diag_tariff_anomalies_card'),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppTheme.orange(context).withAlpha(22),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: AppTheme.orange(context).withAlpha(110),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.layers_rounded,
                          size: 18,
                          color: AppTheme.orange(context),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Обнаружены тарифы-матрёшки (${report.tariffAnomalies.length})',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.orange(context),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    ...tariffs,
                  ],
                ),
              ),
          ],

          // Список аномалий
          const SizedBox(height: 12),
          if (items.isEmpty)
            IosEmptyState(
              icon: Icons.verified_rounded,
              iconColor: AppTheme.green(context),
              title: report.totalAllAnomalies == 0
                  ? 'Аномалий в базе не обнаружено'
                  : 'Нет записей по текущему фильтру',
              subtitle: report.totalAllAnomalies == 0
                  ? 'Начисления, тарифы, периоды и авансы организации согласованы.'
                  : 'Сбросьте категорию или строку поиска.',
            )
          else
            for (var i = 0; i < items.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: _buildAnomalyCard(
                  context,
                  items[i],
                  isDark: isDark,
                  canScan: canScan,
                  canRead: canRead,
                ),
              ),
        ],
      ),
    );
  }

  Widget _summaryKpiTile(
    BuildContext context, {
    required String label,
    required String value,
    required Color color,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      constraints: const BoxConstraints(minWidth: 140),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: isDark ? AppTheme.secondaryDarkBackground : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withAlpha(80)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              color: Theme.of(context).colorScheme.onSurface.withAlpha(160),
            ),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAnomalyCard(
    BuildContext context,
    OrgAnomalyItem item, {
    required bool isDark,
    required bool canScan,
    required bool canRead,
  }) {
    final cs = Theme.of(context).colorScheme;
    final meta = _metaForAnomaly(item.anomalyType);
    final color = meta.colorOf(context);
    final subLabel = _subReasonHumanLabel(item);
    final details = _diagnosticDetails(item);
    final explanation = details ?? item.explanation;
    final reviewOnly = item.anomalyType == 'declared_period_mismatch' ||
        item.details['review_only'] == true;

    return Container(
      key: Key(
        'diag_anomaly_card_${item.anomalyType}_${item.accountId ?? item.paymentDocumentId ?? 0}',
      ),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? AppTheme.secondaryDarkBackground : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withAlpha(75)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(meta.icon, size: 18, color: color),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  details == null ? item.label : meta.title,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: color,
                  ),
                ),
              ),
              if (details == null && item.periodDate != null)
                Text(
                  item.periodDate!,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: cs.onSurface.withAlpha(155),
                  ),
                ),
            ],
          ),
          if (subLabel != null) ...[
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: color.withAlpha(22),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                subLabel,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: color,
                ),
              ),
            ),
          ],
          const SizedBox(height: 6),
          Text(
            [
              if (item.accountNumber != null) 'ЛС ${item.accountNumber}',
              if (item.fio != null && item.fio!.isNotEmpty) item.fio!,
              if (item.address != null && item.address!.isNotEmpty)
                item.address!,
            ].join(' · '),
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
          if (explanation.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              explanation,
              style: TextStyle(
                fontSize: 12.5,
                color: cs.onSurface.withAlpha(190),
              ),
            ),
          ],
          if (!reviewOnly) const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (!reviewOnly && item.paymentDocumentId != null)
                OutlinedButton.icon(
                  key: Key('diag_open_cashier_${item.paymentDocumentId}'),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          CashierDetailScreen(docId: item.paymentDocumentId!),
                    ),
                  ),
                  icon: const Icon(Icons.point_of_sale_rounded, size: 16),
                  label: const Text('Открыть кассу / ЛС'),
                ),
              if (!reviewOnly && item.accountId != null && (canScan || canRead))
                FilledButton.tonalIcon(
                  key: Key('diag_reconcile_${item.accountId}'),
                  onPressed: () async {
                    final res = await showReceiptReconcileSheet(
                      context,
                      accountId: item.accountId,
                      accountNumber: item.accountNumber,
                      fio: item.fio,
                      address: item.address,
                    );
                    if (res != null && mounted) {
                      _loadDiagnostics(silent: true);
                    }
                  },
                  icon: const Icon(Icons.document_scanner_rounded, size: 16),
                  label: const Text('Сверить по чеку'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Строго 2-шаговый безопасный диалог переноса расчётного периода организации
/// (`POST /org-period-shift/preview` → `showIosConfirmDialog` + `confirm_token` → `POST /org-period-shift/apply`).
class OrgPeriodShiftDialog extends ConsumerStatefulWidget {
  final String initialFromPeriodDate;
  final String initialToPeriodDate;
  final int? locationId;

  const OrgPeriodShiftDialog({
    super.key,
    required this.initialFromPeriodDate,
    required this.initialToPeriodDate,
    this.locationId,
  });

  @override
  ConsumerState<OrgPeriodShiftDialog> createState() =>
      _OrgPeriodShiftDialogState();
}

class _OrgPeriodShiftDialogState extends ConsumerState<OrgPeriodShiftDialog>
    with RealtimeScreenMixin<OrgPeriodShiftDialog> {
  int _previewRequest = 0;
  late final TextEditingController _fromCtrl;
  late final TextEditingController _toCtrl;
  bool _deactivateBundledTariffs = true;
  bool _rebuildBackfill = true;

  bool _loadingPreview = false;
  bool _applying = false;
  String? _error;
  OrgPeriodShiftPreview? _preview;
  OrgPeriodShiftResult? _result;

  @override
  void initState() {
    super.initState();
    _fromCtrl = TextEditingController(text: widget.initialFromPeriodDate);
    _toCtrl = TextEditingController(text: widget.initialToPeriodDate);
    subscribeRealtime(
      const {'receipt_reconcile', 'payment_document', 'tariff', 'cashier_operation', 'account'},
      where: (e) => widget.locationId == null || e.locationId == null || e.locationId == widget.locationId,
      readsFromServer: true,
      onEvents: (_) {
        if (_applying || _result != null || (_preview == null && !_loadingPreview)) return;
        setState(() {
          ++_previewRequest;
          _loadingPreview = false;
          _preview = null;
          _error = 'Исходные данные изменились. Повторите предварительный расчёт.';
        });
      },
    );
  }

  @override
  void dispose() {
    _fromCtrl.dispose();
    _toCtrl.dispose();
    super.dispose();
  }

  Future<void> _runPreview() async {
    if (_loadingPreview || _applying) return;
    final request = ++_previewRequest;
    setState(() {
      _loadingPreview = true;
      _error = null;
      _result = null;
    });
    try {
      final svc = ref.read(receiptReconcileServiceProvider);
      final preview = await svc.previewOrgPeriodShift(
        fromPeriodDate: _fromCtrl.text.trim(),
        toPeriodDate: _toCtrl.text.trim(),
        locationId: widget.locationId,
        deactivateBundledTariffs: _deactivateBundledTariffs,
        rebuildBackfill: _rebuildBackfill,
      );
      if (!mounted || request != _previewRequest) return;
      setState(() {
        _preview = preview;
        _loadingPreview = false;
      });
    } catch (e) {
      if (!mounted || request != _previewRequest) return;
      setState(() {
        _loadingPreview = false;
        _error = ReceiptReconcileService.extractErrorMessage(e);
      });
    }
  }

  Future<void> _confirmAndApply() async {
    final preview = _preview;
    if (preview == null ||
        !preview.canApply ||
        (preview.confirmToken ?? '').isEmpty ||
        _applying) {
      return;
    }

    final ok = await showIosConfirmDialog(
      context,
      title: 'Подтвердить сдвиг периода организации?',
      message:
          'Будет перенесено ${preview.sourceDocsCount} ПД (${preview.affectedAccountsCount} ЛС) '
          'с ${preview.fromPeriodLabel} на ${preview.toPeriodLabel}, '
          'XLS-оплат: ${preview.xlsDetailsToShiftCount}, '
          'расчётных backfill к пересборке: ${preview.backfillDocsToRemoveCount}. '
          'Операция выполняется в одной атомарной транзакции.',
      confirmLabel: 'Выполнить сдвиг',
      isDestructive: true,
      icon: Icons.date_range_rounded,
    );
    if (!ok || !mounted || !identical(preview, _preview)) return;

    setState(() {
      _applying = true;
      _error = null;
    });

    try {
      final svc = ref.read(receiptReconcileServiceProvider);
      final res = await svc.applyOrgPeriodShift(
        fromPeriodDate: preview.fromPeriodDate,
        toPeriodDate: preview.toPeriodDate,
        confirmToken: preview.confirmToken!,
        locationId: widget.locationId,
        deactivateBundledTariffs: _deactivateBundledTariffs,
        rebuildBackfill: _rebuildBackfill,
      );
      if (!mounted) return;
      setState(() {
        _result = res;
        _applying = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _applying = false;
        _error = ReceiptReconcileService.extractErrorMessage(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final red = AppTheme.red(context);
    final green = AppTheme.green(context);
    final preview = _preview;
    final result = _result;

    return AlertDialog(
      key: const Key('org_period_shift_dialog'),
      title: const Text('Исправить сдвиг периода организации'),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Шаг 1: выполните Dry-Run предпросмотр и проверьте объём переноса. '
                'Шаг 2: подтвердите применение с одноразовым серверным confirm_token.',
                style: TextStyle(fontSize: 12.5),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('org_shift_from_field'),
                      controller: _fromCtrl,
                      enabled: !_loadingPreview && !_applying && result == null,
                      onChanged: (_) => setState(() => _preview = null),
                      decoration: const InputDecoration(
                        labelText: 'Из периода (YYYY-MM-01)',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 8),
                    child: Icon(Icons.arrow_forward_rounded, size: 18),
                  ),
                  Expanded(
                    child: TextField(
                      key: const Key('org_shift_to_field'),
                      controller: _toCtrl,
                      enabled: !_loadingPreview && !_applying && result == null,
                      onChanged: (_) => setState(() => _preview = null),
                      decoration: const InputDecoration(
                        labelText: 'В период (YYYY-MM-01)',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SwitchListTile.adaptive(
                key: const Key('org_shift_deactivate_bundled_switch'),
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Деактивировать тарифы-матрёшки',
                  style: TextStyle(fontSize: 13),
                ),
                value: _deactivateBundledTariffs,
                onChanged: (!_loadingPreview && !_applying && result == null)
                    ? (v) => setState(() {
                          _deactivateBundledTariffs = v;
                          _preview = null;
                        })
                    : null,
              ),
              SwitchListTile.adaptive(
                key: const Key('org_shift_rebuild_backfill_switch'),
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Пересобрать расчётные ПД входящего долга (debt_backfill)',
                  style: TextStyle(fontSize: 13),
                ),
                value: _rebuildBackfill,
                onChanged: (!_loadingPreview && !_applying && result == null)
                    ? (v) => setState(() {
                          _rebuildBackfill = v;
                          _preview = null;
                        })
                    : null,
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: red.withAlpha(24),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    _error!,
                    style: TextStyle(fontSize: 12.5, color: red),
                  ),
                ),
              ],
              if (preview != null) ...[
                const SizedBox(height: 10),
                Container(
                  key: const Key('org_shift_preview_card'),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Theme.of(context)
                        .colorScheme
                        .surfaceContainerHighest
                        .withAlpha(110),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Dry-Run: ${preview.fromPeriodLabel} → ${preview.toPeriodLabel}',
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text('• Документов к переносу: ${preview.sourceDocsCount}'),
                      Text('• Затронуто лицевых счетов: ${preview.affectedAccountsCount}'),
                      Text('• XLS-оплат к сдвигу: ${preview.xlsDetailsToShiftCount}'),
                      Text('• Кассовых операций на документах: ${preview.cashierOpsCount}'),
                      Text('• Старых debt_backfill к удалению: ${preview.backfillDocsToRemoveCount}'),
                      Text('• Конфликтов на целевом периоде: ${preview.conflictsCount}'),
                      if (preview.bundledTariffs.isNotEmpty)
                        Text(
                          '• Тарифов-матрёшек найдено: ${preview.bundledTariffs.length}',
                        ),
                      for (final w in preview.warnings)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            '⚠ ${w.message}',
                            style: TextStyle(
                              fontSize: 12,
                              color: w.isError ? red : AppTheme.orange(context),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
              if (result != null) ...[
                const SizedBox(height: 10),
                Container(
                  key: const Key('org_shift_result_card'),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: green.withAlpha(24),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: green.withAlpha(110)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Сдвиг периода выполнен успешно',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: green,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text('• Перенесено ПД: ${result.shiftedDocsCount}'),
                      Text('• Затронуто ЛС: ${result.affectedAccountsCount}'),
                      Text('• Сдвинуто XLS-записей: ${result.xlsShiftedCount}'),
                      Text(
                        '• Деактивировано тарифов-матрёшек: ${result.deactivatedTariffIds.length}',
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _applying ? null : () => Navigator.of(context).pop(result != null),
          child: Text(result != null ? 'Готово' : 'Закрыть'),
        ),
        if (result == null) ...[
          OutlinedButton.icon(
            key: const Key('org_shift_preview_btn'),
            onPressed: (_loadingPreview || _applying) ? null : _runPreview,
            icon: _loadingPreview
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.preview_rounded, size: 16),
            label: const Text('Предпросмотр'),
          ),
          FilledButton.icon(
            key: const Key('org_shift_apply_btn'),
            style: FilledButton.styleFrom(backgroundColor: red),
            onPressed: (preview != null &&
                    preview.canApply &&
                    (preview.confirmToken ?? '').isNotEmpty &&
                    !_applying)
                ? _confirmAndApply
                : null,
            icon: _applying
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.check_rounded, size: 16),
            label: const Text('Применить сдвиг'),
          ),
        ],
      ],
    );
  }
}
