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

  int? _selectedBoilerHouseId;
  String? _selectedBoilerHouseName;
  int? _selectedLocationId;
  String? _selectedLocationName;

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

  // Кэш котельных и домов для шторки выбора объекта
  List<Map<String, dynamic>>? _cachedBoilerHouses;
  List<Map<String, dynamic>>? _cachedLocations;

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
        widget.initialPeriodTo != null &&
        widget.initialPeriodFrom != widget.initialPeriodTo) {
      _timeMode = _TimeFilterMode.range;
      _dateFrom = DateTime(_periodFromMonth.year, _periodFromMonth.month, 1);
      _dateTo = _lastDayOfMonth(_periodToMonth.year, _periodToMonth.month);
    }

    _selectedLocationId = widget.initialLocationId;
    _selectedLocationName = widget.initialLocationId != null
        ? (widget.initialLocationName ?? 'Дом #${widget.initialLocationId}')
        : null;
    _selectedBoilerHouseId = widget.initialBoilerHouseId;
    _selectedBoilerHouseName = widget.initialBoilerHouseName;

    _loadPayments();

    subscribeRealtime(
      const {
        'cashier_operation',
        'payment_document',
        'saved_location',
        'boiler_house',
      },
      window: const Duration(milliseconds: 500),
      onEvents: (_) {
        if (!_isLoading && !_isLoadingMore && !_isExporting) {
          _loadPayments(silent: true);
        }
      },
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

  String _fmtShortDate(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}.'
      '${d.month.toString().padLeft(2, '0')}.${d.year}';

  String _fmtIsoShortDate(String? iso) {
    if (iso == null || iso.isEmpty) return '—';
    final d = DateTime.tryParse(iso);
    if (d == null) return iso;
    return _fmtShortDate(d);
  }

  String _fmtMonthTitle(DateTime m) => '${_monthsNom[m.month]} ${m.year}';

  String _fmtDateHeader(String? iso) {
    if (iso == null || iso.isEmpty) return 'Без даты';
    final d = DateTime.tryParse(iso);
    if (d == null) return iso;
    return '${d.day} ${_monthsGen[d.month]} ${d.year}';
  }

  String _activeScopeLabel() {
    if (_selectedLocationId != null) {
      return _selectedLocationName ?? 'Дом #$_selectedLocationId';
    }
    if (_selectedBoilerHouseId != null) {
      return 'Котельная: ${_selectedBoilerHouseName ?? '#$_selectedBoilerHouseId'}';
    }
    return 'Все дома';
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
    return '${_fmtShortDate(_dateFrom)} — ${_fmtShortDate(_dateTo)}';
  }

  Map<String, dynamic> _buildQueryParams({int skip = 0, int limit = _pageSize}) {
    final qp = <String, dynamic>{
      'payment_method': _paymentMethod,
      'group_by_tx': true,
      'sort_by': _sortBy,
      'sort_order': _sortOrder,
      'skip': skip,
      'limit': limit,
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

    if (_selectedBoilerHouseId != null) {
      qp['boiler_house_id'] = _selectedBoilerHouseId;
    }
    if (_selectedLocationId != null) {
      qp['location_id'] = _selectedLocationId;
    }
    final q = _searchCtrl.text.trim();
    if (q.isNotEmpty) {
      qp['search'] = q;
    }
    return qp;
  }

  Future<void> _loadPayments({bool silent = false, bool append = false}) async {
    final seq = ++_reqSeq;
    if (append) {
      if (_isLoadingMore || !_hasMore) return;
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
      final resp = await dio.get(
        '/payment-documents/reports/payments-register',
        queryParameters: _buildQueryParams(skip: skip, limit: _pageSize),
      );
      if (!mounted || seq != _reqSeq) return;
      final data = resp.data is Map
          ? Map<String, dynamic>.from(resp.data as Map)
          : <String, dynamic>{};
      final incoming = ((data['rows'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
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
        _hasMore = data['has_more'] == true;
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
      setState(() {
        if (!append && !silent) _error = '$e';
        _isLoading = false;
        _isLoadingMore = false;
      });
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

  Future<void> _showObjectScopeSheet() async {
    final dio = ref.read(dioProvider);
    List<Map<String, dynamic>> boilerHouses = _cachedBoilerHouses ?? [];
    List<Map<String, dynamic>> locations = _cachedLocations ?? [];

    if (_cachedLocations == null) {
      try {
        final results = await Future.wait([
          dio.get('/locations/', queryParameters: {'limit': 1000}),
          dio
              .get('/boiler-houses/', queryParameters: {'limit': 1000})
              .catchError((_) => Response(
                    requestOptions: RequestOptions(path: '/boiler-houses/'),
                    statusCode: 200,
                    data: const [],
                  )),
        ]);

        final locData = results[0].data;
        final rawLocs = locData is List
            ? locData
            : (locData is Map && locData['items'] is List
                ? locData['items'] as List
                : const []);
        locations = rawLocs
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList()
          ..sort((a, b) => (a['name'] ?? '')
              .toString()
              .toLowerCase()
              .compareTo((b['name'] ?? '').toString().toLowerCase()));

        final bhData = results[1].data;
        final rawBhs = bhData is List
            ? bhData
            : (bhData is Map && bhData['items'] is List
                ? bhData['items'] as List
                : const []);
        boilerHouses = rawBhs
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList()
          ..sort((a, b) => (a['address'] ?? '')
              .toString()
              .toLowerCase()
              .compareTo((b['address'] ?? '').toString().toLowerCase()));

        _cachedLocations = locations;
        _cachedBoilerHouses = boilerHouses;
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Не удалось загрузить дома и котельные: $e'),
            backgroundColor: AppTheme.red(context),
          ),
        );
        return;
      }
    }

    if (!mounted) return;
    final hasRso = ref.read(currentOrganizationFunctionProvider).hasRso;
    if (!hasRso) {
      boilerHouses = const [];
    }

    final bhById = <int, Map<String, dynamic>>{};
    for (final bh in boilerHouses) {
      final id = (bh['id'] as num?)?.toInt();
      if (id != null) bhById[id] = bh;
    }

    String bhDisplayName(Map<String, dynamic> bh) {
      final addr = (bh['address'] ?? '').toString().trim();
      final site = bh['site_number']?.toString().trim() ?? '';
      if (site.isNotEmpty && addr.isNotEmpty) return 'Уч. $site · $addr';
      return addr.isNotEmpty ? addr : 'Котельная #${bh['id']}';
    }

    final housesByBh = <int, List<Map<String, dynamic>>>{};
    final unassignedHouses = <Map<String, dynamic>>[];
    for (final loc in locations) {
      final bhId = (loc['boiler_house_id'] as num?)?.toInt();
      if (bhId != null && bhById.containsKey(bhId)) {
        housesByBh.putIfAbsent(bhId, () => []).add(loc);
      } else {
        unassignedHouses.add(loc);
      }
    }

    final result = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final searchCtrl = TextEditingController();
        int viewTab = boilerHouses.isNotEmpty ? 0 : 1; // 0 = По котельным, 1 = Все дома
        final expandedBhIds = <int>{
          ?_selectedBoilerHouseId,
          if (boilerHouses.length <= 5)
            ...boilerHouses
                .map((b) => (b['id'] as num?)?.toInt())
                .whereType<int>(),
        };

        return StatefulBuilder(
          builder: (c, setSheetState) {
            final isDark = Theme.of(c).brightness == Brightness.dark;
            final onSurface = Theme.of(c).colorScheme.onSurface;
            final bg = isDark
                ? AppTheme.effectiveDarkSurface
                : AppTheme.lightBackground;
            final q = searchCtrl.text.trim().toLowerCase();

            bool matchesLoc(Map<String, dynamic> loc) {
              if (q.isEmpty) return true;
              final name = (loc['name'] ?? '').toString().toLowerCase();
              final bhId = (loc['boiler_house_id'] as num?)?.toInt();
              final bh = bhId != null ? bhById[bhId] : null;
              final bhStr = bh != null ? bhDisplayName(bh).toLowerCase() : '';
              return name.contains(q) || bhStr.contains(q);
            }

            final filteredBhs = boilerHouses.where((bh) {
              if (q.isEmpty) return true;
              final bhId = (bh['id'] as num?)?.toInt();
              if (bhDisplayName(bh).toLowerCase().contains(q)) return true;
              final bhHouses = bhId != null
                  ? (housesByBh[bhId] ?? const <Map<String, dynamic>>[])
                  : const <Map<String, dynamic>>[];
              return bhHouses.any(matchesLoc);
            }).toList();

            final filteredAllHouses = locations.where(matchesLoc).toList();
            final filteredUnassigned = unassignedHouses.where(matchesLoc).toList();

            return Container(
              height: MediaQuery.sizeOf(c).height * 0.82,
              decoration: BoxDecoration(
                color: bg,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(AppTheme.sheetCornerRadius),
                ),
              ),
              child: Column(
                children: [
                  IosSheetHeader(
                    title: 'Объект отчёта',
                    subtitle: 'Все дома, котельная или конкретный дом котельной',
                    icon: Icons.apartment_rounded,
                    iconColor: AppTheme.accent(c),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                    child: Column(
                      children: [
                        IosSearchBar(
                          controller: searchCtrl,
                          hintText: 'Поиск дома или котельной...',
                          height: 40,
                          onChanged: (_) => setSheetState(() {}),
                          onClear: () {
                            searchCtrl.clear();
                            setSheetState(() {});
                          },
                        ),
                        if (boilerHouses.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          IosSegmentedControl<int>(
                            segments: const {
                              0: 'Котельные и дома',
                              1: 'Список домов',
                            },
                            selected: viewTab,
                            onChanged: (v) => setSheetState(() => viewTab = v),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
                      children: [
                        // Все дома (сброс фильтра)
                        IosGlassCard(
                          tintColor: (_selectedLocationId == null &&
                                  _selectedBoilerHouseId == null)
                              ? AppTheme.accent(c)
                              : null,
                          onTap: () => Navigator.pop(c, <String, dynamic>{
                            'boiler_house_id': null,
                            'boiler_house_name': null,
                            'location_id': null,
                            'location_name': null,
                          }),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                          child: Row(
                            children: [
                              IosSquircleIcon(
                                icon: Icons.public_rounded,
                                color: AppTheme.accent(c),
                                size: 36,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text(
                                      'Все дома',
                                      style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    Text(
                                      'Все объекты организации · ${locations.length} д.',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: onSurface.withAlpha(140),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (_selectedLocationId == null &&
                                  _selectedBoilerHouseId == null)
                                Icon(
                                  Icons.check_circle_rounded,
                                  color: AppTheme.accent(c),
                                  size: 22,
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),

                        if (viewTab == 0 && boilerHouses.isNotEmpty) ...[
                          IosSectionHeader(
                            'Котельные (${filteredBhs.length})',
                            padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
                          ),
                          for (final bh in filteredBhs) ...[
                            Builder(
                              builder: (ctxBh) {
                                final bhId = (bh['id'] as num).toInt();
                                final bhName = bhDisplayName(bh);
                                final bhHousesAll = housesByBh[bhId] ?? const [];
                                final bhHouses = q.isEmpty ||
                                        bhName.toLowerCase().contains(q)
                                    ? bhHousesAll
                                    : bhHousesAll.where(matchesLoc).toList();
                                final isBhSelected =
                                    _selectedBoilerHouseId == bhId &&
                                        _selectedLocationId == null;
                                final isExpanded =
                                    q.isNotEmpty || expandedBhIds.contains(bhId);

                                return IosGlassCard(
                                  margin: const EdgeInsets.only(bottom: 10),
                                  tintColor:
                                      isBhSelected ? AppTheme.orange(c) : null,
                                  child: Column(
                                    children: [
                                      InkWell(
                                        onTap: () {
                                          setSheetState(() {
                                            if (expandedBhIds.contains(bhId)) {
                                              expandedBhIds.remove(bhId);
                                            } else {
                                              expandedBhIds.add(bhId);
                                            }
                                          });
                                        },
                                        child: Padding(
                                          padding: const EdgeInsets.fromLTRB(
                                              12, 12, 10, 12),
                                          child: Row(
                                            children: [
                                              IosSquircleIcon(
                                                icon: Icons
                                                    .local_fire_department_rounded,
                                                color: AppTheme.orange(c),
                                                size: 36,
                                              ),
                                              const SizedBox(width: 10),
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Text(
                                                      bhName,
                                                      style: const TextStyle(
                                                        fontSize: 14.5,
                                                        fontWeight:
                                                            FontWeight.w700,
                                                      ),
                                                    ),
                                                    const SizedBox(height: 2),
                                                    Text(
                                                      'Домов: ${bhHousesAll.length}',
                                                      style: TextStyle(
                                                        fontSize: 12,
                                                        color: onSurface
                                                            .withAlpha(140),
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              TextButton(
                                                style: TextButton.styleFrom(
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                      horizontal: 10,
                                                      vertical: 6),
                                                  backgroundColor: isBhSelected
                                                      ? AppTheme.orange(c)
                                                          .withAlpha(40)
                                                      : AppTheme.subtleFill(c),
                                                  shape: RoundedRectangleBorder(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            14),
                                                  ),
                                                ),
                                                onPressed: () => Navigator.pop(
                                                  c,
                                                  <String, dynamic>{
                                                    'boiler_house_id': bhId,
                                                    'boiler_house_name': bhName,
                                                    'location_id': null,
                                                    'location_name': null,
                                                  },
                                                ),
                                                child: Text(
                                                  isBhSelected
                                                      ? 'Выбрана ✓'
                                                      : 'Все дома',
                                                  style: TextStyle(
                                                    fontSize: 12,
                                                    fontWeight: FontWeight.w600,
                                                    color: isBhSelected
                                                        ? AppTheme.orange(c)
                                                        : AppTheme.accent(c),
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 4),
                                              Icon(
                                                isExpanded
                                                    ? Icons.expand_less_rounded
                                                    : Icons.expand_more_rounded,
                                                color: onSurface.withAlpha(130),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                      if (isExpanded && bhHouses.isNotEmpty) ...[
                                        Divider(
                                          height: 1,
                                          color: onSurface.withAlpha(18),
                                        ),
                                        for (var i = 0;
                                            i < bhHouses.length;
                                            i++) ...[
                                          Builder(
                                            builder: (_) {
                                              final loc = bhHouses[i];
                                              final lid =
                                                  (loc['id'] as num).toInt();
                                              final lname = (loc['name'] ??
                                                      'Дом #$lid')
                                                  .toString();
                                              final sel =
                                                  _selectedLocationId == lid;
                                              return InkWell(
                                                onTap: () => Navigator.pop(
                                                  c,
                                                  <String, dynamic>{
                                                    'boiler_house_id': bhId,
                                                    'boiler_house_name': bhName,
                                                    'location_id': lid,
                                                    'location_name': lname,
                                                  },
                                                ),
                                                child: Padding(
                                                  padding:
                                                      const EdgeInsets.fromLTRB(
                                                          22, 10, 14, 10),
                                                  child: Row(
                                                    children: [
                                                      Icon(
                                                        Icons.home_work_outlined,
                                                        size: 18,
                                                        color: sel
                                                            ? AppTheme.accent(c)
                                                            : onSurface
                                                                .withAlpha(135),
                                                      ),
                                                      const SizedBox(width: 10),
                                                      Expanded(
                                                        child: Text(
                                                          lname,
                                                          style: TextStyle(
                                                            fontSize: 13.5,
                                                            fontWeight: sel
                                                                ? FontWeight
                                                                    .w700
                                                                : FontWeight
                                                                    .w500,
                                                            color: sel
                                                                ? AppTheme
                                                                    .accent(c)
                                                                : onSurface,
                                                          ),
                                                        ),
                                                      ),
                                                      if (sel)
                                                        Icon(
                                                          Icons
                                                              .check_circle_rounded,
                                                          size: 18,
                                                          color:
                                                              AppTheme.accent(c),
                                                        ),
                                                    ],
                                                  ),
                                                ),
                                              );
                                            },
                                          ),
                                          if (i < bhHouses.length - 1)
                                            Divider(
                                              height: 0.75,
                                              indent: 50,
                                              endIndent: 14,
                                              color: onSurface.withAlpha(15),
                                            ),
                                        ],
                                      ],
                                    ],
                                  ),
                                );
                              },
                            ),
                          ],
                          if (filteredUnassigned.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            IosGroupedSection(
                              header: 'Дома без котельной (${filteredUnassigned.length})',
                              children: filteredUnassigned.map((loc) {
                                final lid = (loc['id'] as num).toInt();
                                final lname =
                                    (loc['name'] ?? 'Дом #$lid').toString();
                                final sel = _selectedLocationId == lid;
                                return ListTile(
                                  dense: true,
                                  leading: Icon(
                                    Icons.home_outlined,
                                    size: 20,
                                    color: sel
                                        ? AppTheme.accent(c)
                                        : onSurface.withAlpha(140),
                                  ),
                                  title: Text(
                                    lname,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: sel
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                    ),
                                  ),
                                  trailing: sel
                                      ? Icon(Icons.check_circle_rounded,
                                          size: 20, color: AppTheme.accent(c))
                                      : null,
                                  onTap: () => Navigator.pop(c, <String, dynamic>{
                                    'boiler_house_id': null,
                                    'boiler_house_name': null,
                                    'location_id': lid,
                                    'location_name': lname,
                                  }),
                                );
                              }).toList(),
                            ),
                          ],
                        ] else ...[
                          IosGroupedSection(
                            header: 'Дома (${filteredAllHouses.length})',
                            children: filteredAllHouses.map((loc) {
                              final lid = (loc['id'] as num).toInt();
                              final lname =
                                  (loc['name'] ?? 'Дом #$lid').toString();
                              final bhId =
                                  (loc['boiler_house_id'] as num?)?.toInt();
                              final bh = bhId != null ? bhById[bhId] : null;
                              final bhName =
                                  bh != null ? bhDisplayName(bh) : null;
                              final sel = _selectedLocationId == lid;
                              return ListTile(
                                dense: true,
                                leading: Icon(
                                  Icons.home_work_outlined,
                                  size: 20,
                                  color: sel
                                      ? AppTheme.accent(c)
                                      : onSurface.withAlpha(140),
                                ),
                                title: Text(
                                  lname,
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: sel
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                  ),
                                ),
                                subtitle: bhName != null
                                    ? Text(
                                        'Котельная: $bhName',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: onSurface.withAlpha(130),
                                        ),
                                      )
                                    : null,
                                trailing: sel
                                    ? Icon(Icons.check_circle_rounded,
                                        size: 20, color: AppTheme.accent(c))
                                    : null,
                                onTap: () => Navigator.pop(c, <String, dynamic>{
                                  'boiler_house_id': bhId,
                                  'boiler_house_name': bhName,
                                  'location_id': lid,
                                  'location_name': lname,
                                }),
                              );
                            }).toList(),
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
      },
    );

    if (result == null || !mounted) return;
    setState(() {
      _selectedBoilerHouseId = result['boiler_house_id'] as int?;
      _selectedBoilerHouseName = result['boiler_house_name'] as String?;
      _selectedLocationId = result['location_id'] as int?;
      _selectedLocationName = result['location_name'] as String?;
    });
    _loadPayments();
  }

  Future<void> _exportExcel() async {
    if (_isExporting) return;
    setState(() => _isExporting = true);
    try {
      final dio = ref.read(dioProvider);
      final qp = _buildQueryParams(skip: 0, limit: 10000)
        ..remove('skip')
        ..remove('limit');
      final resp = await dio.get(
        '/payment-documents/reports/payments-register/export',
        queryParameters: qp,
        options: Options(responseType: ResponseType.bytes),
      );
      if (resp.statusCode == 200 && mounted) {
        final bytes = Uint8List.fromList(resp.data as List<int>);
        final suffix = _timeMode == _TimeFilterMode.month
            ? _isoDate(_selectedMonth)
            : '${_isoDate(_dateFrom)}_to_${_isoDate(_dateTo)}';
        final saved = await FileExportHelper.exportBytes(
          bytes: bytes,
          fileName: 'payments_register_$suffix.xlsx',
          mimeType:
              'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
          subject: 'Реестр оплат — ${_activeTimeSummary()} (${_activeScopeLabel()})',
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
    if (_rows.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Нет оплат для экспорта в PDF'),
          backgroundColor: AppTheme.orange(context),
        ),
      );
      return;
    }
    setState(() => _isExporting = true);
    try {
      final fontData = await rootBundle.load('assets/fonts/Roboto-Regular.ttf');
      final ttf = pw.Font.ttf(fontData);
      final pdf = pw.Document(
        theme: pw.ThemeData.withFont(base: ttf, bold: ttf),
      );

      final tableData = _rows.take(1500).map((r) {
        final dt = _fmtIsoShortDate(r['date']?.toString());
        final tm = r['time']?.toString();
        final when = tm != null && tm.isNotEmpty ? '$dt $tm' : dt;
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
          pageFormat: PdfPageFormat.a4.landscape,
          margin: const pw.EdgeInsets.all(24),
          build: (ctx) => [
            pw.Text(
              'Реестр оплат',
              style: pw.TextStyle(font: ttf, fontSize: 16, fontWeight: pw.FontWeight.bold),
            ),
            pw.SizedBox(height: 4),
            pw.Text(
              '${_activeTimeSummary()} • ${_activeScopeLabel()} • '
              'Платежей: $_count • Итого: ${fmtRub(_total)}',
              style: pw.TextStyle(font: ttf, fontSize: 10, color: PdfColors.grey700),
            ),
            pw.SizedBox(height: 12),
            pw.TableHelper.fromTextArray(
              headers: const [
                'Дата',
                'Плательщик / ЛС',
                'Дом / Адрес',
                'За период',
                'Канал / Принял',
                'Сумма',
              ],
              data: tableData,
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
            ),
            pw.SizedBox(height: 10),
            pw.Align(
              alignment: pw.Alignment.centerRight,
              child: pw.Text(
                'ИТОГО ($_count опл.): ${fmtRub(_total)}',
                style: pw.TextStyle(font: ttf, fontSize: 11, fontWeight: pw.FontWeight.bold),
              ),
            ),
          ],
        ),
      );

      final bytes = await pdf.save();
      if (!mounted) return;
      final suffix = _timeMode == _TimeFilterMode.month
          ? _isoDate(_selectedMonth)
          : '${_isoDate(_dateFrom)}_to_${_isoDate(_dateTo)}';
      final saved = await FileExportHelper.exportBytes(
        bytes: bytes,
        fileName: 'payments_register_$suffix.pdf',
        mimeType: 'application/pdf',
        subject: 'Реестр оплат — ${_activeTimeSummary()}',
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
    final dtStr = _fmtIsoShortDate(row['date']?.toString());
    final tmStr = row['time']?.toString();
    final whenFull =
        tmStr != null && tmStr.isNotEmpty ? '$dtStr в $tmStr' : dtStr;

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
    final hPad = AppTheme.pageHorizontalPadding(MediaQuery.sizeOf(context).width);

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Реестр оплат',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            Text(
              '${_activeTimeSummary()} · ${_activeScopeLabel()}',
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
                  child: _buildFilterDock(context, isDark),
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
                        'За ${_activeTimeSummary()} (${_activeScopeLabel()}) поступлений по выбранным фильтрам нет.',
                    action: (_selectedLocationId != null ||
                            _selectedBoilerHouseId != null ||
                            _paymentMethod != 'all' ||
                            _searchCtrl.text.trim().isNotEmpty)
                        ? OutlinedButton(
                            onPressed: () {
                              setState(() {
                                _selectedLocationId = null;
                                _selectedLocationName = null;
                                _selectedBoilerHouseId = null;
                                _selectedBoilerHouseName = null;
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
    final hasObjectFilter =
        _selectedLocationId != null || _selectedBoilerHouseId != null;
    final scopeColor = _selectedLocationId != null
        ? AppTheme.accent(context)
        : (_selectedBoilerHouseId != null
            ? AppTheme.orange(context)
            : onSurface.withAlpha(160));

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
                            Text(
                              _fmtMonthTitle(_selectedMonth),
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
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
            Row(
              children: [
                Expanded(
                  child: _buildDateCapsule(
                    context,
                    label: 'От',
                    value: _dateBasis == _DateBasis.paymentDate
                        ? _fmtShortDate(_dateFrom)
                        : _fmtMonthTitle(_periodFromMonth),
                    onTap: () => _dateBasis == _DateBasis.paymentDate
                        ? _pickCalendarDate(isFrom: true)
                        : _showMonthPickerSheet(target: 'from'),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Icon(
                    Icons.arrow_forward_rounded,
                    size: 16,
                    color: onSurface.withAlpha(110),
                  ),
                ),
                Expanded(
                  child: _buildDateCapsule(
                    context,
                    label: 'До',
                    value: _dateBasis == _DateBasis.paymentDate
                        ? _fmtShortDate(_dateTo)
                        : _fmtMonthTitle(_periodToMonth),
                    onTap: () => _dateBasis == _DateBasis.paymentDate
                        ? _pickCalendarDate(isFrom: false)
                        : _showMonthPickerSheet(target: 'to'),
                  ),
                ),
              ],
            ),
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

          // Строка 3: Выбор объекта (Все дома / Котельная / Конкретный дом котельной) + Основа фильтра дат
          Row(
            children: [
              Expanded(
                flex: 3,
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: _showObjectScopeSheet,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: hasObjectFilter
                          ? scopeColor.withAlpha(isDark ? 34 : 20)
                          : AppTheme.subtleFill(context),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: hasObjectFilter
                            ? scopeColor.withAlpha(90)
                            : AppTheme.glassBorder(context),
                        width: 0.75,
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          _selectedLocationId != null
                              ? Icons.home_work_rounded
                              : (_selectedBoilerHouseId != null
                                  ? Icons.local_fire_department_rounded
                                  : Icons.public_rounded),
                          size: 17,
                          color: scopeColor,
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _activeScopeLabel(),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: hasObjectFilter ? scopeColor : onSurface,
                                ),
                              ),
                              if (_selectedLocationId != null &&
                                  _selectedBoilerHouseName != null)
                                Text(
                                  'Котельная: $_selectedBoilerHouseName',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: onSurface.withAlpha(135),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        Icon(
                          Icons.unfold_more_rounded,
                          size: 16,
                          color: onSurface.withAlpha(120),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              // Переключатель: По дате оплаты ↔ По расч. месяцу
              InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () {
                  setState(() {
                    _dateBasis = _dateBasis == _DateBasis.paymentDate
                        ? _DateBasis.billingPeriod
                        : _DateBasis.paymentDate;
                  });
                  _loadPayments();
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.subtleFill(context),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: AppTheme.glassBorder(context),
                      width: 0.75,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _dateBasis == _DateBasis.paymentDate
                            ? Icons.event_available_rounded
                            : Icons.receipt_long_rounded,
                        size: 16,
                        color: AppTheme.systemIndigo,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        _dateBasis == _DateBasis.paymentDate
                            ? 'Дата оплаты'
                            : 'Расч. месяц',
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
          const SizedBox(height: 10),

          // Строка 4: Способ оплаты (Все / Касса / Банк)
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
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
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
    final dtStr = _fmtIsoShortDate(row['date']?.toString());
    final tmStr = row['time']?.toString();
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
                          if (_sortBy != 'date') dtStr,
                          if (tmStr != null && tmStr.isNotEmpty) tmStr,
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
