import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData, rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../services/base_api_service.dart';
import '../../services/file_export_helper.dart';
import '../../services/tenant_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/realtime_screen_mixin.dart';
import '../../widgets/ios_ui.dart';
import '../cashier_detail/cashier_detail_screen.dart';
import 'report_pages.dart';
import 'report_pdf_tables.dart';
import 'report_scope.dart';
import 'report_utils.dart';

/// Экран «Реестр оплат» в стиле iOS 26 (Liquid Glass):
/// - Выбор одного месяца или произвольного периода «от — до»
/// - Переключение основы фильтра: «По дате оплаты» / «По расчётному месяцу»
/// - Выбор объекта: «Все дома», конкретная «Котельная» (все её дома) или конкретный дом котельной
/// - Подробная информация по каждой оплате: кто оплатил, когда, за какой период,
///   разбивка по услугам, канал (Касса / XLS-банк), кассир и переход в карточку Л/С
/// - Экспорт отфильтрованного реестра в Excel (XLSX) и PDF.
class PaymentsRegisterScreen extends ConsumerStatefulWidget {
  final String? initialPeriod;
  final bool initialRangeMode;
  final String? initialPeriodFrom;
  final String? initialPeriodTo;
  final int? initialLocationId;
  final String? initialLocationName;
  final int? initialBoilerHouseId;
  final String? initialBoilerHouseName;
  final String initialOffBalance;
  final List<String> availablePeriods;

  const PaymentsRegisterScreen({
    super.key,
    this.initialPeriod,
    this.initialRangeMode = false,
    this.initialPeriodFrom,
    this.initialPeriodTo,
    this.initialLocationId,
    this.initialLocationName,
    this.initialBoilerHouseId,
    this.initialBoilerHouseName,
    this.initialOffBalance = 'exclude',
    this.availablePeriods = const [],
  });

  @override
  ConsumerState<PaymentsRegisterScreen> createState() =>
      _PaymentsRegisterScreenState();
}

enum _TimeFilterMode { month, range }

enum _DateBasis { paymentDate, billingPeriod }

class _PaymentsRegisterScreenState extends ConsumerState<PaymentsRegisterScreen>
    with RealtimeScreenMixin<PaymentsRegisterScreen> {
  static const int _pageSize = 200;

  static const _monthsNom = [
    '',
    'Январь',
    'Февраль',
    'Март',
    'Апрель',
    'Май',
    'Июнь',
    'Июль',
    'Август',
    'Сентябрь',
    'Октябрь',
    'Ноябрь',
    'Декабрь',
  ];

  static const _monthsGen = [
    '',
    'января',
    'февраля',
    'марта',
    'апреля',
    'мая',
    'июня',
    'июля',
    'августа',
    'сентября',
    'октября',
    'ноября',
    'декабря',
  ];

  // ── Фильтры ──
  _TimeFilterMode _timeMode = _TimeFilterMode.month;
  _DateBasis _dateBasis = _DateBasis.paymentDate;
  late DateTime _selectedMonth;
  late DateTime _dateFrom;
  late DateTime _dateTo;
  late DateTime _periodFromMonth;
  late DateTime _periodToMonth;

  late ReportScope _scope;

  String _paymentMethod = 'all'; // all | cashier | bank
  String _sortBy = 'date'; // date | amount | fio | account_number
  String _sortOrder = 'desc'; // desc | asc

  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _searchDebounce;

  // ── Данные ──
  List<Map<String, dynamic>> _rows = [];
  double _total = 0.0;
  int _count = 0;
  bool _hasMore = false;
  double _cashierAmount = 0.0;
  int _cashierCount = 0;
  double _bankAmount = 0.0;
  int _bankCount = 0;

  bool _isLoading = true;
  bool _isLoadingMore = false;
  bool _isExporting = false;
  String? _error;
  int _reqSeq = 0;
  bool _refreshing = false;
  bool _pendingRefresh = false;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    final initDt = _parseMonth(widget.initialPeriod) ?? DateTime(now.year, now.month, 1);
    _selectedMonth = initDt;
    _dateFrom = DateTime(initDt.year, initDt.month, 1);
    _dateTo = _lastDayOfMonth(initDt.year, initDt.month);

    final initFrom = _parseMonth(widget.initialPeriodFrom) ?? initDt;
    final initTo = _parseMonth(widget.initialPeriodTo) ?? initDt;
    _periodFromMonth = initFrom.isAfter(initTo) ? initTo : initFrom;
    _periodToMonth = initTo.isBefore(initFrom) ? initFrom : initTo;

    if (widget.initialRangeMode &&
        widget.initialPeriodFrom != null &&
        widget.initialPeriodTo != null) {
      _timeMode = _TimeFilterMode.range;
      _dateFrom = DateTime(_periodFromMonth.year, _periodFromMonth.month, 1);
      _dateTo = _lastDayOfMonth(_periodToMonth.year, _periodToMonth.month);
    }

    _scope = ReportScope(
      locationId: widget.initialLocationId,
      locationName: widget.initialLocationName,
      boilerHouseId: widget.initialBoilerHouseId,
      boilerHouseName: widget.initialBoilerHouseName,
      offBalance: widget.initialOffBalance,
    );

    _loadPayments();

    subscribeRealtime(
      const {
        'cashier_operation',
        'cashier_shift',
        'account',
        'receipt_reconcile',
        'payment_document',
        'saved_location',
        'boiler_house',
      },
      readsFromServer: true,
      onEvents: (_) => _refreshPayments(),
    );
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  DateTime? _parseMonth(String? iso) {
    if (iso == null || iso.isEmpty) return null;
    final dt = DateTime.tryParse(iso);
    if (dt == null) return null;
    return DateTime(dt.year, dt.month, 1);
  }

  DateTime _lastDayOfMonth(int year, int month) => DateTime(year, month + 1, 0);

  String _isoDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  String _fmtMonthTitle(DateTime m) => '${_monthsNom[m.month]} ${m.year}';

  String _fmtDateHeader(String? iso) {
    if (iso == null || iso.isEmpty) return 'Без даты';
    final d = DateTime.tryParse(iso);
    if (d == null) return iso;
    return '${d.day} ${_monthsGen[d.month]} ${d.year}';
  }

  String _activeTimeSummary() {
    if (_timeMode == _TimeFilterMode.month) {
      return _fmtMonthTitle(_selectedMonth);
    }
    if (_dateBasis == _DateBasis.billingPeriod) {
      if (_periodFromMonth.year == _periodToMonth.year &&
          _periodFromMonth.month == _periodToMonth.month) {
        return _fmtMonthTitle(_periodToMonth);
      }
      return '${_fmtMonthTitle(_periodFromMonth)} — ${_fmtMonthTitle(_periodToMonth)}';
    }
    return '${registerDate(_dateFrom)} — ${registerDate(_dateTo)}';
  }

  Map<String, dynamic> _buildQueryParams() {
    final qp = <String, dynamic>{
      'payment_method': _paymentMethod,
      'group_by_tx': true,
      'sort_by': _sortBy,
      'sort_order': _sortOrder,
      ..._scope.query,
    };

    if (_dateBasis == _DateBasis.paymentDate) {
      if (_timeMode == _TimeFilterMode.month) {
        final start = DateTime(_selectedMonth.year, _selectedMonth.month, 1);
        final end = _lastDayOfMonth(_selectedMonth.year, _selectedMonth.month);
        qp['date_from'] = _isoDate(start);
        qp['date_to'] = _isoDate(end);
      } else {
        qp['date_from'] = _isoDate(_dateFrom);
        qp['date_to'] = _isoDate(_dateTo);
      }
    } else {
      if (_timeMode == _TimeFilterMode.month) {
        final mIso = _isoDate(DateTime(_selectedMonth.year, _selectedMonth.month, 1));
        qp['period_from'] = mIso;
        qp['period_to'] = mIso;
      } else {
        qp['period_from'] = _isoDate(DateTime(_periodFromMonth.year, _periodFromMonth.month, 1));
        qp['period_to'] = _isoDate(DateTime(_periodToMonth.year, _periodToMonth.month, 1));
      }
    }

    final q = _searchCtrl.text.trim();
    if (q.isNotEmpty) {
      qp['search'] = q;
    }
    return qp;
  }

  void _refreshPayments() {
    if (_isLoading || _isLoadingMore || _refreshing) {
      _pendingRefresh = true;
      return;
    }
    unawaited(_loadPayments(silent: true));
  }

  Future<void> _loadPayments({bool silent = false, bool append = false}) async {
    if (append && (_isLoading || _isLoadingMore || _refreshing ||
        !_hasMore || _searchDebounce?.isActive == true)) {
      return;
    }
    _pendingRefresh = false;
    _refreshing = silent;
    _searchDebounce?.cancel();
    final seq = ++_reqSeq;
    if (append) {
      setState(() => _isLoadingMore = true);
    } else if (!silent) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }

    try {
      final dio = ref.read(dioProvider);
      final skip = append ? _rows.length : 0;
      final pages = ReportPages(dio, 'payments-register', _buildQueryParams());
      // Сохраняем ранее загруженные страницы при изменении реестра.
      final depth = silent && _rows.length > _pageSize ? _rows.length : _pageSize;
      final data = await pages.fetch(offset: skip, limit: depth.clamp(1, 1000));
      if (!mounted || seq != _reqSeq) return;
      if (append && (_count != data['count'] || _total != data['total'])) {
        await _loadPayments();
        return;
      }
      final incoming = List<ReportRow>.of(data['docs'] as List<ReportRow>);
      var hasMore = data['has_more'] == true;
      while (silent && hasMore && incoming.length < depth) {
        final next = await pages.fetch(
          offset: incoming.length,
          limit: (depth - incoming.length).clamp(1, 1000),
        );
        if (!mounted || seq != _reqSeq) return;
        ReportPages.checkPage(data, next);
        final extra = next['docs'] as List<ReportRow>;
        if (extra.isEmpty) break;
        incoming.addAll(extra);
        hasMore = next['has_more'] == true;
      }
      final byPm = (data['by_payment_method'] as Map?)?.cast<String, dynamic>();
      final byCh = (data['by_channel'] as Map?)?.cast<String, dynamic>() ?? {};
      final pmCash = (byPm?['cashier'] as Map?)?.cast<String, dynamic>() ??
          (byCh['cashier'] as Map?)?.cast<String, dynamic>() ??
          {};
      final pmBank = (byPm?['bank'] as Map?)?.cast<String, dynamic>() ??
          (byCh['xls_registry'] as Map?)?.cast<String, dynamic>() ??
          {};

      setState(() {
        _rows = append ? [..._rows, ...incoming] : incoming;
        _total = (data['total'] as num?)?.toDouble() ?? 0.0;
        _count = (data['count'] as num?)?.toInt() ?? _rows.length;
        _hasMore = hasMore;
        _cashierAmount = (pmCash['amount'] as num?)?.toDouble() ?? 0.0;
        _cashierCount = (pmCash['count'] as num?)?.toInt() ?? 0;
        _bankAmount = (pmBank['amount'] as num?)?.toDouble() ?? 0.0;
        _bankCount = (pmBank['count'] as num?)?.toInt() ?? 0;
        _isLoading = false;
        _isLoadingMore = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted || seq != _reqSeq) return;
      if (append) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось загрузить страницу. $e')),
        );
      }
      setState(() {
        if (!append && !silent) _error = '$e';
        _isLoading = false;
        _isLoadingMore = false;
      });
    } finally {
      if (mounted && seq == _reqSeq) {
        _refreshing = false;
        if (_pendingRefresh) _refreshPayments();
      }
    }
  }

  void _shiftMonth(int delta) {
    setState(() {
      _selectedMonth = DateTime(_selectedMonth.year, _selectedMonth.month + delta, 1);
    });
    _loadPayments();
  }

  void _applyDatePreset(String preset) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    setState(() {
      _timeMode = _TimeFilterMode.range;
      _dateBasis = _DateBasis.paymentDate;
      switch (preset) {
        case 'today':
          _dateFrom = today;
          _dateTo = today;
          break;
        case 'week':
          _dateFrom = today.subtract(const Duration(days: 6));
          _dateTo = today;
          break;
        case 'this_month':
          _dateFrom = DateTime(now.year, now.month, 1);
          _dateTo = _lastDayOfMonth(now.year, now.month);
          break;
        case 'prev_month':
          final prev = DateTime(now.year, now.month - 1, 1);
          _dateFrom = prev;
          _dateTo = _lastDayOfMonth(prev.year, prev.month);
          break;
        case 'quarter':
          final start = DateTime(now.year, now.month - 2, 1);
          _dateFrom = start;
          _dateTo = _lastDayOfMonth(now.year, now.month);
          break;
      }
    });
    _loadPayments();
  }

  Future<void> _pickCalendarDate({required bool isFrom}) async {
    final initial = isFrom ? _dateFrom : _dateTo;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2018, 1, 1),
      lastDate: DateTime(2032, 12, 31),
      helpText: isFrom ? 'Дата оплаты ОТ' : 'Дата оплаты ДО',
      confirmText: 'Выбрать',
      cancelText: 'Отмена',
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (isFrom) {
        _dateFrom = picked;
        if (_dateTo.isBefore(picked)) _dateTo = picked;
      } else {
        _dateTo = picked;
        if (_dateFrom.isAfter(picked)) _dateFrom = picked;
      }
    });
    _loadPayments();
  }

  List<DateTime> _buildSelectableMonths() {
    final set = <String, DateTime>{};
    for (final p in widget.availablePeriods) {
      final dt = _parseMonth(p);
      if (dt != null) set[_isoDate(dt)] = dt;
    }
    final now = DateTime.now();
    for (int i = -2; i <= 24; i++) {
      final dt = DateTime(now.year, now.month - i, 1);
      set[_isoDate(dt)] = dt;
    }
    set[_isoDate(_selectedMonth)] = _selectedMonth;
    final list = set.values.toList()..sort((a, b) => b.compareTo(a));
    return list;
  }

  Future<void> _showMonthPickerSheet({String target = 'single'}) async {
    final months = _buildSelectableMonths();
    final current = switch (target) {
      'from' => _periodFromMonth,
      'to' => _periodToMonth,
      _ => _selectedMonth,
    };
    final title = switch (target) {
      'from' => 'Период ОТ',
      'to' => 'Период ДО',
      _ => 'Выберите месяц',
    };

    final picked = await showModalBottomSheet<DateTime>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final isDark = Theme.of(ctx).brightness == Brightness.dark;
        final bg = isDark ? AppTheme.effectiveDarkSurface : AppTheme.lightBackground;
        return Container(
          height: MediaQuery.sizeOf(ctx).height * 0.62,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(AppTheme.sheetCornerRadius),
            ),
          ),
          child: Column(
            children: [
              IosSheetHeader(
                title: title,
                subtitle: _dateBasis == _DateBasis.paymentDate
                    ? 'Фильтр по дате поступления оплаты'
                    : 'Фильтр по расчётному месяцу документа',
                icon: Icons.calendar_month_rounded,
                iconColor: AppTheme.accent(ctx),
              ),
              Expanded(
                child: ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                  itemCount: months.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (c, idx) {
                    final m = months[idx];
                    final selected =
                        m.year == current.year && m.month == current.month;
                    return IosGlassCard(
                      tintColor: selected ? AppTheme.accent(c) : null,
                      onTap: () => Navigator.pop(c, m),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.calendar_today_rounded,
                            size: 18,
                            color: selected
                                ? AppTheme.accent(c)
                                : Theme.of(c).colorScheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              _fmtMonthTitle(m),
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight:
                                    selected ? FontWeight.w700 : FontWeight.w500,
                              ),
                            ),
                          ),
                          if (selected)
                            Icon(
                              Icons.check_circle_rounded,
                              size: 20,
                              color: AppTheme.accent(c),
                            ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );

    if (picked == null || !mounted) return;
    setState(() {
      if (target == 'from') {
        _periodFromMonth = picked;
        if (_periodToMonth.isBefore(picked)) _periodToMonth = picked;
      } else if (target == 'to') {
        _periodToMonth = picked;
        if (_periodFromMonth.isAfter(picked)) _periodFromMonth = picked;
      } else {
        _selectedMonth = picked;
      }
    });
    _loadPayments();
  }

  String _exportLabel() {
    final basis = _dateBasis == _DateBasis.paymentDate ? 'По дате оплаты' : 'По расчётному периоду ПД';
    final method = switch (_paymentMethod) {
      'bank' => 'Банк',
      'cashier' => 'Касса',
      _ => 'Все способы',
    };
    return '$basis · ${_activeTimeSummary()} · ${_scope.label} · '
        'Снятые с баланса — ${_scope.balanceLabel.toLowerCase()} · $method'
        '${_searchCtrl.text.trim().isEmpty ? '' : ' · Поиск «${_searchCtrl.text.trim()}»'}';
  }

  Future<void> _exportExcel() async {
    if (_isExporting) return;
    setState(() => _isExporting = true);
    try {
      final dio = ref.read(dioProvider);
      final qp = _buildQueryParams();
      final suffix = reportDateSuffix(qp);
      final label = _exportLabel();
      final resp = await dio.get(
        '/payment-documents/reports/payments-register/export',
        queryParameters: qp,
        options: Options(responseType: ResponseType.bytes),
      );
      if (resp.statusCode == 200 && mounted) {
        final bytes = Uint8List.fromList(resp.data as List<int>);
        final saved = await FileExportHelper.exportBytes(
          bytes: bytes,
          fileName: 'payments_register_$suffix.xlsx',
          mimeType:
              'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
          subject: 'Реестр оплат — $label',
        );
        if (saved != null && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Сохранено: $saved'),
              backgroundColor: AppTheme.green(context),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка экспорта Excel: $e'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _exportPdf() async {
    if (_isExporting) return;
    setState(() => _isExporting = true);
    try {
      final qp = _buildQueryParams();
      final label = _exportLabel();
      final suffix = reportDateSuffix(qp);
      final data = await ReportPages(ref.read(dioProvider), 'payments-register', qp).forPdf();
      if (!mounted) return;
      final rows = data['docs'] as List<ReportRow>;
      if (rows.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Нет оплат для экспорта в PDF')),
        );
        return;
      }
      final count = data['total_matched'] as int;
      final total = fmtRub((data['total'] as num).toDouble());
      final printed = fmtRub((data['printed_total'] as num).toDouble());
      final limited = rows.length < count;
      final fontData = await rootBundle.load('assets/fonts/Roboto-Regular.ttf');
      final ttf = pw.Font.ttf(fontData);
      final pdf = pw.Document(
        theme: pw.ThemeData.withFont(base: ttf, bold: ttf),
      );

      final tableData = rows.map((r) {
        final when = paymentRegisterWhen(r);
        final fio = (r['fio'] ?? '—').toString();
        final acc = (r['account_number'] ?? '—').toString();
        final loc = (r['location_name'] ?? r['address'] ?? '—').toString();
        final per = (r['period_label'] ?? '—').toString();
        final ch = (r['channel_label'] ?? '').toString();
        final cashier = (r['cashier'] ?? '').toString();
        final amt = fmtRub((r['amount'] as num?)?.toDouble() ?? 0.0);
        return [when, '$fio\nЛ/С $acc', loc, per, '$ch\n$cashier', amt];
      }).toList();

      pdf.addPage(
        pw.MultiPage(
          maxPages: rows.length + 2,
          footer: (context) => pw.Align(
            alignment: pw.Alignment.centerRight,
            child: pw.Text('Стр. ${context.pageNumber} из ${context.pagesCount}', style: pw.TextStyle(font: ttf, fontSize: 8)),
          ),
          pageFormat: PdfPageFormat.a4.landscape,
          margin: const pw.EdgeInsets.all(24),
          build: (ctx) => [
            pw.Text(
              'Реестр оплат',
              style: pw.TextStyle(font: ttf, fontSize: 16, fontWeight: pw.FontWeight.bold),
            ),
            pw.SizedBox(height: 4),
            pw.Text(
              '$label • В реестре $count платежей на $total',
              style: pw.TextStyle(font: ttf, fontSize: 10, color: PdfColors.grey700),
            ),
            if (limited)
              pw.Text(
                'Достигнут лимит PDF. Напечатано ${rows.length} из $count платежей на $printed.',
                style: pw.TextStyle(font: ttf, fontSize: 10, color: PdfColors.red800),
              ),
            pw.SizedBox(height: 12),
            ...reportPdfTables(tableData, (part, _) => pw.TableHelper.fromTextArray(
              headers: const [
                'Дата',
                'Плательщик / ЛС',
                'Дом / Адрес',
                'За период',
                'Канал / Принял',
                'Сумма',
              ],
              data: part,
              headerStyle: pw.TextStyle(
                font: ttf,
                fontSize: 8.5,
                fontWeight: pw.FontWeight.bold,
                color: PdfColors.white,
              ),
              headerDecoration: const pw.BoxDecoration(color: PdfColors.blueGrey800),
              cellStyle: pw.TextStyle(font: ttf, fontSize: 8),
              cellAlignment: pw.Alignment.centerLeft,
              columnWidths: {
                0: const pw.FlexColumnWidth(1.2),
                1: const pw.FlexColumnWidth(2.4),
                2: const pw.FlexColumnWidth(2.1),
                3: const pw.FlexColumnWidth(1.6),
                4: const pw.FlexColumnWidth(1.9),
                5: const pw.FlexColumnWidth(1.2),
              },
            )),
            pw.SizedBox(height: 10),
            pw.Align(
              alignment: pw.Alignment.centerRight,
              child: pw.Text(
                limited
                    ? 'ИТОГО ПО СТРОКАМ PDF (${rows.length}) $printed · ВЕСЬ РЕЕСТР ($count) $total'
                    : 'ИТОГО ($count опл.) $printed',
                style: pw.TextStyle(font: ttf, fontSize: 11, fontWeight: pw.FontWeight.bold),
              ),
            ),
          ],
        ),
      );

      final bytes = await pdf.save();
      if (!mounted) return;
      final saved = await FileExportHelper.exportBytes(
        bytes: bytes,
        fileName: 'payments_register_$suffix.pdf',
        mimeType: 'application/pdf',
        subject: 'Реестр оплат — $label',
      );
      if (saved != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('PDF сохранён: $saved'),
            backgroundColor: AppTheme.green(context),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка экспорта PDF: $e'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  void _openPaymentDetailSheet(Map<String, dynamic> row) {
    final isXls = row['channel'] == 'xls_registry';
    final isBank = isXls || row['payment_method'] == 'bank';
    final methodLabel = isXls
        ? 'Банк (реестр XLS)'
        : (isBank ? 'Банк' : 'Касса');
    final amount = (row['amount'] as num?)?.toDouble() ?? 0.0;
    final docId = (row['doc_id'] as num?)?.toInt();
    final services = ((row['services'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final pLabel = row['period_label']?.toString();
    final pFallback = row['period_is_doc_fallback'] == true;
    final docPeriod = row['doc_period']?.toString();
    final whenFull = paymentRegisterWhen(row);

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final isDark = Theme.of(ctx).brightness == Brightness.dark;
        final onSurface = Theme.of(ctx).colorScheme.onSurface;
        final bg = isDark
            ? AppTheme.effectiveDarkSurface
            : AppTheme.lightBackground;
        final channelColor =
            isBank ? AppTheme.accent(ctx) : AppTheme.green(ctx);

        return Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.86,
          ),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(AppTheme.sheetCornerRadius),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              IosSheetHeader(
                title: 'Детали оплаты',
                subtitle: whenFull,
                subtitleMaxLines: 3,
                icon: isBank
                    ? Icons.account_balance_rounded
                    : Icons.point_of_sale_rounded,
                iconColor: channelColor,
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
                  children: [
                    // Hero сумма
                    IosGlassCard(
                      tintColor: channelColor,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 16,
                      ),
                      child: Column(
                        children: [
                          IosStatusPill(
                            label: methodLabel,
                            color: channelColor,
                            showDot: true,
                          ),
                          const SizedBox(height: 10),
                          Text(
                            '+${fmtRub(amount)}',
                            style: TextStyle(
                              fontSize: 28,
                              fontWeight: FontWeight.w800,
                              color: AppTheme.green(ctx),
                              letterSpacing: -0.6,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                          if (pLabel != null && pLabel.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            IosStatusPill(
                              icon: Icons.date_range_rounded,
                              label: pFallback
                                  ? 'Расч. месяц: $pLabel'
                                  : 'За период: $pLabel',
                              color: AppTheme.systemIndigo,
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),

                    // Плательщик и объект
                    IosGroupedSection(
                      header: 'Плательщик и объект',
                      dividerIndent: 44,
                      children: [
                        IosDetailRow(
                          icon: Icons.person_outline_rounded,
                          label: 'ФИО',
                          value: (row['fio'] ?? 'Не указано').toString(),
                        ),
                        IosDetailRow(
                          icon: Icons.tag_rounded,
                          label: 'Лицевой счёт',
                          value: (row['account_number'] ?? '—').toString(),
                          valueColor: AppTheme.accent(ctx),
                          onTap: row['account_number'] != null
                              ? () {
                                  Clipboard.setData(ClipboardData(
                                      text: row['account_number'].toString()));
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text('Номер Л/С скопирован'),
                                      duration: Duration(seconds: 1),
                                    ),
                                  );
                                }
                              : null,
                        ),
                        if ((row['location_name'] ?? '').toString().isNotEmpty)
                          IosDetailRow(
                            icon: Icons.home_work_outlined,
                            label: 'Дом',
                            value: row['location_name'].toString(),
                          ),
                        if (ref.read(currentOrganizationFunctionProvider).hasRso &&
                            (row['boiler_house_name'] ?? '')
                                .toString()
                                .isNotEmpty)
                          IosDetailRow(
                            icon: Icons.local_fire_department_outlined,
                            iconColor: AppTheme.orange(ctx),
                            label: 'Котельная',
                            value: row['boiler_house_name'].toString(),
                          ),
                        if ((row['address'] ?? '').toString().isNotEmpty)
                          IosDetailRow(
                            icon: Icons.location_on_outlined,
                            label: 'Адрес',
                            value: row['address'].toString(),
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),

                    // Параметры оплаты
                    IosGroupedSection(
                      header: 'Параметры оплаты',
                      dividerIndent: 44,
                      children: [
                        IosDetailRow(
                          icon: Icons.schedule_rounded,
                          label: 'Дата оплаты',
                          value: whenFull,
                        ),
                        if (pLabel != null && pLabel.isNotEmpty)
                          IosDetailRow(
                            icon: Icons.date_range_rounded,
                            iconColor: AppTheme.systemIndigo,
                            label: pFallback ? 'Расчётный месяц' : 'Оплачено за',
                            value: pLabel,
                          ),
                        if (docPeriod != null &&
                            docPeriod.isNotEmpty &&
                            !pFallback)
                          IosDetailRow(
                            icon: Icons.receipt_long_outlined,
                            label: 'Документ месяца',
                            value: _fmtMonthTitle(
                                DateTime.tryParse(docPeriod) ?? _selectedMonth),
                          ),
                        IosDetailRow(
                          icon: isBank
                              ? Icons.account_balance_outlined
                              : Icons.point_of_sale_outlined,
                          iconColor: channelColor,
                          label: 'Способ оплаты',
                          value: methodLabel,
                        ),
                        IosDetailRow(
                          icon: Icons.badge_outlined,
                          label: isXls ? 'Источник' : 'Кто принял',
                          value: (row['cashier'] ?? '—').toString(),
                        ),
                        if ((row['note'] ?? '').toString().isNotEmpty)
                          IosDetailRow(
                            icon: Icons.notes_rounded,
                            label: 'Примечание',
                            value: row['note'].toString(),
                          ),
                      ],
                    ),

                    // Разбивка по услугам
                    if (services.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      IosGroupedSection(
                        header: 'Услуги в оплате',
                        dividerIndent: 16,
                        children: [
                          for (final s in services)
                            IosDetailRow(
                              label: (s['service'] ?? 'ЖКУ').toString(),
                              value: fmtRub(
                                  (s['amount'] as num?)?.toDouble() ?? 0.0),
                              valueColor: onSurface,
                            ),
                        ],
                      ),
                    ],

                    if (docId != null && docId > 0) ...[
                      const SizedBox(height: 18),
                      SizedBox(
                        width: double.infinity,
                        height: 50,
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: AppTheme.accent(ctx),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16),
                            ),
                          ),
                          icon: const Icon(Icons.open_in_new_rounded, size: 18),
                          label: const Text(
                            'Открыть карточку лицевого счёта',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          onPressed: () {
                            Navigator.pop(ctx);
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) =>
                                    CashierDetailScreen(docId: docId),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final onSurface = theme.colorScheme.onSurface;
    final size = MediaQuery.sizeOf(context);
    final compact = size.width < 700 || size.height < 500;
    final hPad = AppTheme.pageHorizontalPadding(size.width);

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Реестр оплат',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            if (!compact)
              Text(
                '${_activeTimeSummary()} · ${_scope.label}',
                style: TextStyle(
                  fontSize: 12,
                  color: onSurface.withAlpha(140),
                  fontWeight: FontWeight.w500,
                ),
                overflow: TextOverflow.ellipsis,
              ),
          ],
        ),
        actions: [
          IosCircleIconButton(
            icon: Icons.table_view_rounded,
            iconColor: AppTheme.green(context),
            tooltip: 'Экспорт в Excel (XLSX)',
            onPressed: _isExporting ? null : _exportExcel,
          ),
          const SizedBox(width: 6),
          IosCircleIconButton(
            icon: Icons.picture_as_pdf_rounded,
            iconColor: AppTheme.red(context),
            tooltip: 'Экспорт в PDF',
            onPressed: _isExporting ? null : _exportPdf,
          ),
          const SizedBox(width: 10),
        ],
      ),
      body: IosAdaptiveBody(
        maxWidth: 1040,
        child: RefreshIndicator(
          onRefresh: () => _loadPayments(),
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              // 1. Liquid Glass панель фильтров
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 10, hPad, 10),
                  child: compact
                      ? ExpansionTile(
                          key: const Key('payments_register_filters'),
                          tilePadding: EdgeInsets.zero,
                          leading: const Icon(Icons.tune_rounded),
                          title: Text(
                            '${_dateBasis == _DateBasis.paymentDate ? 'Дата оплаты' : 'Расчётный месяц'}'
                            ' · ${_activeTimeSummary()}',
                            style: const TextStyle(fontSize: 14),
                          ),
                          subtitle: Text(
                            [
                              _scope.label,
                              _scope.balanceDescription,
                              if (_paymentMethod != 'all') _paymentMethod == 'bank' ? 'Банк' : 'Касса',
                              if (_searchCtrl.text.trim().isNotEmpty) 'Поиск «${_searchCtrl.text.trim()}»',
                            ].join(' · '),
                            style: const TextStyle(fontSize: 12),
                          ),
                          children: [_buildFilterDock(context, isDark)],
                        )
                      : _buildFilterDock(context, isDark),
                ),
              ),

              // 2. KPI сводка (Итого / Касса / XLS)
              if (!_isLoading && _error == null)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 12),
                    child: _buildKpiSummary(context, isDark),
                  ),
                ),

              // 3. Основной список оплат
              if (_isLoading)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(),
                        SizedBox(height: 12),
                        Text('Загрузка реестра оплат...'),
                      ],
                    ),
                  ),
                )
              else if (_error != null)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: IosEmptyState(
                    icon: Icons.error_outline_rounded,
                    iconColor: AppTheme.red(context),
                    title: 'Не удалось загрузить оплаты',
                    subtitle: _error!,
                    action: FilledButton.icon(
                      onPressed: () => _loadPayments(),
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('Повторить'),
                    ),
                  ),
                )
              else if (_rows.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: IosEmptyState(
                    icon: Icons.payments_outlined,
                    iconColor: AppTheme.accent(context),
                    title: 'Оплат не найдено',
                    subtitle:
                        'За ${_activeTimeSummary()} (${_scope.label}) поступлений по выбранным фильтрам нет.',
                    action: (_scope.locationId != null ||
                            _scope.boilerHouseId != null ||
                            _scope.offBalance != 'exclude' ||
                            _paymentMethod != 'all' ||
                            _searchCtrl.text.trim().isNotEmpty)
                        ? OutlinedButton(
                            onPressed: () {
                              setState(() {
                                _scope = const ReportScope();
                                _paymentMethod = 'all';
                                _searchCtrl.clear();
                              });
                              _loadPayments();
                            },
                            child: const Text('Сбросить фильтры'),
                          )
                        : null,
                  ),
                )
              else ...[
                ..._buildGroupedPaymentSlivers(context, hPad),
                if (_hasMore)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(hPad, 6, hPad, 28),
                      child: SizedBox(
                        height: 46,
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          onPressed: _isLoadingMore
                              ? null
                              : () => _loadPayments(append: true),
                          child: _isLoadingMore
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : Text(
                                  'Загрузить ещё (показано ${_rows.length} из $_count)',
                                  style: const TextStyle(fontWeight: FontWeight.w600),
                                ),
                        ),
                      ),
                    ),
                  )
                else
                  const SliverToBoxAdapter(child: SizedBox(height: 28)),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFilterDock(BuildContext context, bool isDark) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return IosGlassCard(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Строка 1: Месяц / Период (от — до)
          IosSegmentedControl<_TimeFilterMode>(
            segments: const {
              _TimeFilterMode.month: 'Месяц',
              _TimeFilterMode.range: 'Период (от — до)',
            },
            selected: _timeMode,
            onChanged: (mode) {
              setState(() => _timeMode = mode);
              _loadPayments();
            },
          ),
          const SizedBox(height: 10),

          // Строка 2: Контрол выбранного месяца или диапазона
          if (_timeMode == _TimeFilterMode.month)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              decoration: BoxDecoration(
                color: AppTheme.subtleFill(context),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: AppTheme.glassBorder(context),
                  width: 0.7,
                ),
              ),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.chevron_left_rounded, size: 22),
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Предыдущий месяц',
                    onPressed: () => _shiftMonth(-1),
                  ),
                  Expanded(
                    child: InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () => _showMonthPickerSheet(target: 'single'),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.calendar_month_rounded,
                              size: 17,
                              color: AppTheme.accent(context),
                            ),
                            const SizedBox(width: 7),
                            Flexible(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  _fmtMonthTitle(_selectedMonth),
                                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            Icon(
                              Icons.keyboard_arrow_down_rounded,
                              size: 18,
                              color: onSurface.withAlpha(135),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.chevron_right_rounded, size: 22),
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Следующий месяц',
                    onPressed: () => _shiftMonth(1),
                  ),
                ],
              ),
            )
          else ...[
            LayoutBuilder(builder: (context, box) {
              final from = _buildDateCapsule(
                context,
                label: 'От',
                value: _dateBasis == _DateBasis.paymentDate
                    ? registerDate(_dateFrom)
                    : _fmtMonthTitle(_periodFromMonth),
                onTap: () => _dateBasis == _DateBasis.paymentDate
                    ? _pickCalendarDate(isFrom: true)
                    : _showMonthPickerSheet(target: 'from'),
              );
              final to = _buildDateCapsule(
                context,
                label: 'До',
                value: _dateBasis == _DateBasis.paymentDate
                    ? registerDate(_dateTo)
                    : _fmtMonthTitle(_periodToMonth),
                onTap: () => _dateBasis == _DateBasis.paymentDate
                    ? _pickCalendarDate(isFrom: false)
                    : _showMonthPickerSheet(target: 'to'),
              );
              if (box.maxWidth < 440) {
                return Column(children: [from, const SizedBox(height: 8), to]);
              }
              return Row(
                children: [
                  Expanded(child: from),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Icon(Icons.arrow_forward_rounded, size: 16, color: onSurface.withAlpha(110)),
                  ),
                  Expanded(child: to),
                ],
              );
            }),
            if (_dateBasis == _DateBasis.paymentDate) ...[
              const SizedBox(height: 8),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _presetPill(context, 'Сегодня', 'today'),
                    const SizedBox(width: 6),
                    _presetPill(context, '7 дней', 'week'),
                    const SizedBox(width: 6),
                    _presetPill(context, 'Этот месяц', 'this_month'),
                    const SizedBox(width: 6),
                    _presetPill(context, 'Прошлый месяц', 'prev_month'),
                    const SizedBox(width: 6),
                    _presetPill(context, '3 месяца', 'quarter'),
                  ],
                ),
              ),
            ],
          ],
          const SizedBox(height: 10),

          ReportScopePicker(
            value: _scope,
            onChanged: (scope) {
              setState(() => _scope = scope);
              _loadPayments();
            },
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: IosSegmentedControl<_DateBasis>(
                  segments: const {
                    _DateBasis.paymentDate: 'Дата оплаты',
                    _DateBasis.billingPeriod: 'Расч. месяц',
                  },
                  selected: _dateBasis,
                  onChanged: (basis) {
                    setState(() => _dateBasis = basis);
                    _loadPayments();
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          IosSegmentedControl<String>(
            segments: const {
              'all': 'Все способы',
              'cashier': 'Касса',
              'bank': 'Банк',
            },
            selected: _paymentMethod,
            onChanged: (val) {
              setState(() => _paymentMethod = val);
              _loadPayments();
            },
          ),
          const SizedBox(height: 10),

          // Строка 5: Поиск + Сортировка
          Row(
            children: [
              Expanded(
                child: IosSearchBar(
                  controller: _searchCtrl,
                  hintText: 'ФИО, Л/С, адрес, дом, примечание...',
                  height: 38,
                  onChanged: (_) {
                    ++_reqSeq;
                    _searchDebounce?.cancel();
                    _searchDebounce = Timer(
                      const Duration(milliseconds: 350),
                      () => _loadPayments(),
                    );
                  },
                  onClear: () {
                    _searchCtrl.clear();
                    _loadPayments();
                  },
                  onSubmitted: () => _loadPayments(),
                ),
              ),
              const SizedBox(width: 8),
              PopupMenuButton<String>(
                tooltip: 'Сортировка',
                onSelected: (val) {
                  final parts = val.split(':');
                  setState(() {
                    _sortBy = parts[0];
                    _sortOrder = parts[1];
                  });
                  _loadPayments();
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'date:desc', child: Text('Сначала новые')),
                  PopupMenuItem(value: 'date:asc', child: Text('Сначала старые')),
                  PopupMenuItem(value: 'amount:desc', child: Text('Сумма по убыванию')),
                  PopupMenuItem(value: 'amount:asc', child: Text('Сумма по возрастанию')),
                  PopupMenuItem(value: 'fio:asc', child: Text('Плательщик А → Я')),
                  PopupMenuItem(value: 'account_number:asc', child: Text('Лицевой счёт')),
                ],
                child: Container(
                  height: 38,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: AppTheme.subtleFill(context),
                    borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
                    border: Border.all(
                      color: AppTheme.glassBorder(context),
                      width: 0.75,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.swap_vert_rounded,
                        size: 18,
                        color: AppTheme.accent(context),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        switch ('$_sortBy:$_sortOrder') {
                          'date:asc' => 'Дата ↑',
                          'amount:desc' => 'Сумма ↓',
                          'amount:asc' => 'Сумма ↑',
                          'fio:asc' => 'ФИО',
                          'account_number:asc' => 'Л/С',
                          _ => 'Дата ↓',
                        },
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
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

  Widget _buildDateCapsule(
    BuildContext context, {
    required String label,
    required String value,
    required VoidCallback onTap,
  }) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
        decoration: BoxDecoration(
          color: AppTheme.subtleFill(context),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppTheme.glassBorder(context), width: 0.7),
        ),
        child: Row(
          children: [
            Text(
              '$label:',
              style: TextStyle(
                fontSize: 12,
                color: onSurface.withAlpha(135),
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                value,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
            Icon(
              Icons.calendar_today_rounded,
              size: 14,
              color: AppTheme.accent(context),
            ),
          ],
        ),
      ),
    );
  }

  Widget _presetPill(BuildContext context, String label, String presetKey) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () => _applyDatePreset(presetKey),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: AppTheme.accent(context).withAlpha(20),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: AppTheme.accent(context).withAlpha(55),
            width: 0.7,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: onSurface,
          ),
        ),
      ),
    );
  }

  Widget _buildKpiSummary(BuildContext context, bool isDark) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final green = AppTheme.green(context);
    final blue = AppTheme.accent(context);

    return IosGlassCard(
      tintColor: green,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'ИТОГО ПОСТУПЛЕНИЙ',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.6,
                        color: onSurface.withAlpha(140),
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      fmtRub(_total),
                      style: TextStyle(
                        fontSize: 25,
                        fontWeight: FontWeight.w800,
                        color: green,
                        letterSpacing: -0.6,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
              IosStatusPill(
                icon: Icons.receipt_rounded,
                label: '$_count опл.',
                color: green,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () {
                  setState(() => _paymentMethod =
                      _paymentMethod == 'cashier' ? 'all' : 'cashier');
                  _loadPayments();
                },
                child: IosStatusPill(
                  icon: Icons.point_of_sale_rounded,
                  label: 'Касса: ${fmtRub(_cashierAmount)} ($_cashierCount)',
                  color: green,
                ),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () {
                  setState(() =>
                      _paymentMethod = _paymentMethod == 'bank' ? 'all' : 'bank');
                  _loadPayments();
                },
                child: IosStatusPill(
                  icon: Icons.account_balance_rounded,
                  label: 'Банк: ${fmtRub(_bankAmount)} ($_bankCount)',
                  color: blue,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  List<Widget> _buildGroupedPaymentSlivers(BuildContext context, double hPad) {
    final onSurface = Theme.of(context).colorScheme.onSurface;

    // Если сортировка не по дате — показываем единой группой, чтобы сохранить порядок сортировки.
    if (_sortBy != 'date') {
      return [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 12),
            child: IosGroupedSection(
              header: 'Оплаты (${_rows.length} из $_count)',
              dividerIndent: 62,
              children: _rows.map((r) => _buildPaymentTile(context, r)).toList(),
            ),
          ),
        ),
      ];
    }

    // Apple Wallet / iOS 26 группировка по дате оплаты
    final dateOrder = <String>[];
    final grouped = <String, List<Map<String, dynamic>>>{};
    for (final r in _rows) {
      final key = r['date']?.toString() ?? '';
      if (!grouped.containsKey(key)) {
        dateOrder.add(key);
        grouped[key] = [];
      }
      grouped[key]!.add(r);
    }

    return [
      SliverList(
        delegate: SliverChildBuilderDelegate(
          (ctx, idx) {
            final dKey = dateOrder[idx];
            final items = grouped[dKey]!;
            final dayTotal = items.fold<double>(
              0.0,
              (acc, r) => acc + ((r['amount'] as num?)?.toDouble() ?? 0.0),
            );
            return Padding(
              padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 2, 12, 7),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            _fmtDateHeader(dKey).toUpperCase(),
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.5,
                              color: onSurface.withAlpha(145),
                            ),
                          ),
                        ),
                        Text(
                          '${items.length} опл. · ${fmtRub(dayTotal)}',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: onSurface.withAlpha(145),
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                  IosGroupedSection(
                    dividerIndent: 62,
                    children: items
                        .map((r) => _buildPaymentTile(ctx, r))
                        .toList(),
                  ),
                ],
              ),
            );
          },
          childCount: dateOrder.length,
        ),
      ),
    ];
  }

  Widget _buildPaymentTile(BuildContext context, Map<String, dynamic> row) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isXls = row['channel'] == 'xls_registry';
    final isBank = isXls || row['payment_method'] == 'bank';
    final methodBadge = isXls ? 'Банк · XLS' : (isBank ? 'Банк' : 'Касса');
    final channelColor =
        isBank ? AppTheme.accent(context) : AppTheme.green(context);
    final amount = (row['amount'] as num?)?.toDouble() ?? 0.0;
    final fio = (row['fio'] ?? 'Плательщик не указан').toString();
    final accNum = (row['account_number'] ?? '—').toString();
    final locName = (row['location_name'] ?? '').toString();
    final addr = (row['address'] ?? '').toString();
    final placeLabel = locName.isNotEmpty
        ? (addr.isNotEmpty && !addr.toLowerCase().contains(locName.toLowerCase())
            ? '$locName, $addr'
            : (addr.isNotEmpty ? addr : locName))
        : addr;
    final pLabel = row['period_label']?.toString();
    final pFallback = row['period_is_doc_fallback'] == true;
    final when = paymentRegisterWhen(row, includeDate: _sortBy != 'date');
    final cashier = (row['cashier'] ?? '').toString();
    final services = ((row['services'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();

    return InkWell(
      onTap: () => _openPaymentDetailSheet(row),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            IosSquircleIcon(
              icon: isBank
                  ? Icons.account_balance_rounded
                  : Icons.point_of_sale_rounded,
              color: channelColor,
              size: 38,
              iconSize: 20,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Строка 1: Кто оплатил + сумма
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          fio,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.15,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '+${fmtRub(amount)}',
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w800,
                          color: AppTheme.green(context),
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  // Строка 2: Л/С + Дом/адрес
                  Text(
                    placeLabel.isNotEmpty ? 'Л/С $accNum · $placeLabel' : 'Л/С $accNum',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: onSurface.withAlpha(155),
                    ),
                  ),
                  const SizedBox(height: 6),
                  // Строка 3: За какой период + канал/время/кто принял
                  Wrap(
                    spacing: 6,
                    runSpacing: 5,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (pLabel != null && pLabel.isNotEmpty)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: AppTheme.systemIndigo.withAlpha(28),
                            borderRadius: BorderRadius.circular(9),
                            border: Border.all(
                              color: AppTheme.systemIndigo.withAlpha(70),
                              width: 0.6,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.date_range_rounded,
                                size: 12,
                                color: AppTheme.systemIndigo,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                pFallback ? 'Расч. $pLabel' : 'За $pLabel',
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: AppTheme.systemIndigo,
                                ),
                              ),
                            ],
                          ),
                        ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: channelColor.withAlpha(22),
                          borderRadius: BorderRadius.circular(9),
                        ),
                        child: Text(
                          methodBadge,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: channelColor,
                          ),
                        ),
                      ),
                      Text(
                        [
                          if (when.isNotEmpty) when,
                          if (cashier.isNotEmpty) cashier,
                        ].join(' · '),
                        style: TextStyle(
                          fontSize: 11.5,
                          color: onSurface.withAlpha(135),
                        ),
                      ),
                    ],
                  ),
                  // Строка 4: Услуги (компактная расшифровка)
                  if (services.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      services
                          .map((s) =>
                              '${s['service']} ${fmtRub((s['amount'] as num?)?.toDouble() ?? 0.0)}')
                          .join(' · '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: onSurface.withAlpha(120),
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 4),
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: onSurface.withAlpha(80),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
