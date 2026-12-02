import 'package:dio/dio.dart';
import 'report_utils.dart';

/// Mixin для fetch-логики конструктора отчётов.
/// Требует от хоста предоставить доступ к state-переменным.
mixin ReportFetchers {
  // ── Абстрактные зависимости от хоста ──
  String? get periodFrom;
  String? get periodTo;
  int? get selectedLocationId;
  int get topN;
  double get debtThreshold;
  String get paymentSource => 'all';
  double get courtMinDebt => 5000.0;
  int get courtMinMonths => 3;
  bool get onlyOverdue => true;
  Map<String, dynamic> get reportResult;

  // ── Кэш общей сводки и вспомогательных данных для производных секций ──
  String? _overviewCacheKey;
  Map<String, dynamic>? _overviewCache;
  final Map<String, dynamic> _auxData = {};

  /// Вспомогательные данные, загруженные для производных секций
  /// (не попадают в `reportResult`, чтобы не протекать в UI/экспорт).
  Map<String, dynamic> get auxData => _auxData;

  /// Сбрасывает кэш перед новой генерацией отчёта.
  void clearReportCaches() {
    _overviewCacheKey = null;
    _overviewCache = null;
    _auxData.clear();
  }

  String get _rangeCacheKey =>
      '${periodFrom ?? ''}|${periodTo ?? ''}|${selectedLocationId ?? ''}';

  /// Общие query-параметры для диапазона периодов.
  Map<String, dynamic> get periodRangeParams => {
    if (periodFrom != null) 'period_from': periodFrom,
    if (periodTo != null) 'period_to': periodTo,
    if (selectedLocationId != null) 'location_id': selectedLocationId,
  };

  /// Загружает общую сводку ровно ОДИН раз для `summary` и `collection_summary`
  /// независимо от порядка секций (избегает двойного удара по БД).
  Future<Map<String, dynamic>> _fetchSharedOverview(Dio dio) async {
    final key = _rangeCacheKey;
    if (_overviewCache != null && _overviewCacheKey == key) {
      return Map<String, dynamic>.from(_overviewCache!);
    }

    Response<dynamic> resp;
    try {
      resp = await dio.get(
        '/payment-documents/reports/collection-summary',
        queryParameters: periodRangeParams,
      );
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      if (code == 403 || code == 404) {
        resp = await dio.get(
          '/payment-documents/reports/statistics-range',
          queryParameters: periodRangeParams,
        );
      } else {
        rethrow;
      }
    }

    final map = resp.data is Map
        ? Map<String, dynamic>.from(resp.data as Map)
        : <String, dynamic>{};
    _overviewCacheKey = key;
    _overviewCache = map;
    return Map<String, dynamic>.from(map);
  }

  Future<void> fetchSummary(Dio dio) async {
    reportResult['summary'] = await _fetchSharedOverview(dio);
  }

  Future<void> fetchCollectionSummary(Dio dio) async {
    reportResult['collection_summary'] = await _fetchSharedOverview(dio);
  }

  Future<List<dynamic>> _loadTopHousesRaw(Dio dio) async {
    if (reportResult['top_houses'] is List) {
      return reportResult['top_houses'] as List;
    }
    if (_auxData['top_houses'] is List) {
      return _auxData['top_houses'] as List;
    }
    final resp = await dio.get(
      '/payment-documents/reports/top-locations',
      queryParameters: {
        ...periodRangeParams,
        'limit': topN,
        if (debtThreshold > 0) 'min_debt': debtThreshold,
      },
    );
    final data = resp.data;
    final List items = data is List ? data : [];
    _auxData['top_houses'] = items;
    return items;
  }

  Future<void> fetchTopHouses(Dio dio) async {
    reportResult['top_houses'] = await _loadTopHousesRaw(dio);
  }

  Future<void> fetchTopDebtors(Dio dio) async {
    final resp = await dio.get(
      '/payment-documents/reports/debtors',
      queryParameters: {
        if (periodTo != null) 'period_date': periodTo,
        if (selectedLocationId != null) 'location_id': selectedLocationId,
        if (debtThreshold > 0) 'min_debt': debtThreshold,
        'court_min_debt': courtMinDebt,
        'court_min_months': courtMinMonths,
        'only_overdue': onlyOverdue,
        'limit': topN,
      },
    );
    final data = resp.data;
    final List items = data is Map
        ? ((data['items'] as List?) ?? [])
        : (data is List ? data : []);
    reportResult['top_debtors'] = items;
  }

  Future<void> fetchLastPayments(Dio dio) async {
    final resp = await dio.get(
      '/payment-documents/reports/top-payments',
      queryParameters: {
        ...periodRangeParams,
        'source': paymentSource,
        'limit': topN,
      },
    );
    final data = resp.data;
    final List items = data is List ? data : [];
    reportResult['last_payments'] = items;
  }

  Future<List<dynamic>> _loadMonthlyDynamicsRaw(Dio dio) async {
    if (reportResult['monthly_dynamics'] is List) {
      return reportResult['monthly_dynamics'] as List;
    }
    if (_auxData['monthly_dynamics'] is List) {
      return _auxData['monthly_dynamics'] as List;
    }
    final resp = await dio.get(
      '/payment-documents/reports/monthly-dynamics',
      queryParameters: periodRangeParams,
    );
    final List<dynamic> periods = resp.data is List ? resp.data : [];
    _auxData['monthly_dynamics'] = periods;
    return periods;
  }

  Future<void> fetchMonthlyDynamics(Dio dio) async {
    reportResult['monthly_dynamics'] = await _loadMonthlyDynamicsRaw(dio);
  }

  Future<List<dynamic>> _loadByServicesRaw(Dio dio) async {
    if (reportResult['by_services'] is List) {
      return reportResult['by_services'] as List;
    }
    if (_auxData['by_services'] is List) {
      return _auxData['by_services'] as List;
    }
    final resp = await dio.get(
      '/payment-documents/reports/by-services',
      queryParameters: periodRangeParams,
    );
    final data = resp.data;
    final List items = data is List ? data : [];
    _auxData['by_services'] = items;
    return items;
  }

  Future<void> fetchByServices(Dio dio) async {
    reportResult['by_services'] = await _loadByServicesRaw(dio);
  }

  Future<void> fetchOverpayments(Dio dio) async {
    final params = <String, dynamic>{
      'has_overpayment': true,
      'sort_by': 'debt_end',
      'sort_order': 'asc',
      'limit': topN,
      if (periodTo != null) 'period_date': periodTo,
      if (selectedLocationId != null) 'location_id': selectedLocationId,
    };
    final resp = await dio.get('/payment-documents/', queryParameters: params);
    final data = resp.data;
    final List items = data is List ? data : (data is Map ? (data['items'] ?? []) : []);
    reportResult['overpayments'] = items;
  }

  Future<void> fetchBestPayers(Dio dio) async {
    final resp = await dio.get(
      '/payment-documents/reports/best-payers',
      queryParameters: {
        if (periodTo != null) 'period_to': periodTo,
        if (selectedLocationId != null) 'location_id': selectedLocationId,
        'limit': topN.clamp(1, 200),
      },
    );
    final data = resp.data;
    final List items = data is List ? data : [];
    reportResult['best_payers'] = items;
  }

  /// Старение долгов по срокам неоплаты + сегменты дисциплины + Парето + суд/СИД (вся база).
  Future<void> fetchDebtAging(Dio dio) async {
    final resp = await dio.get(
      '/payment-documents/reports/debt-aging',
      queryParameters: {
        if (periodTo != null) 'period_date': periodTo,
        if (selectedLocationId != null) 'location_id': selectedLocationId,
        'court_min_debt': courtMinDebt,
        'court_min_months': courtMinMonths,
        'only_overdue': onlyOverdue,
      },
    );
    reportResult['debt_aging'] = resp.data is Map ? resp.data : <String, dynamic>{};
  }

  // ── Compute-методы (derived sections) ──

  /// Честный тренд: по текущей собираемости (0–100%), охвату плательщиков и дельте долга.
  void computePaymentTrend([List<dynamic>? sourcePeriods]) {
    final raw = sourcePeriods ??
        (reportResult['monthly_dynamics'] as List?) ??
        (_auxData['monthly_dynamics'] as List?) ??
        const [];
    final periods = raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    if (periods.length < 2) {
      reportResult['payment_trend'] = <Map<String, dynamic>>[];
      return;
    }
    final trends = <Map<String, dynamic>>[];
    for (var i = 1; i < periods.length; i++) {
      final prev = periods[i];
      final curr = periods[i - 1];
      final prevCharged = (prev['total_charged'] as num?)?.toDouble() ?? 0;
      final currCharged = (curr['total_charged'] as num?)?.toDouble() ?? 0;
      final prevPaid = (prev['total_paid'] as num?)?.toDouble() ?? 0;
      final currPaid = (curr['total_paid'] as num?)?.toDouble() ?? 0;

      final prevColl = (prev['collection_current'] as num?)?.toDouble() ??
          (prevCharged > 0 ? (prevPaid / prevCharged * 100).clamp(0.0, 100.0) : 0.0);
      final currColl = (curr['collection_current'] as num?)?.toDouble() ??
          (currCharged > 0 ? (currPaid / currCharged * 100).clamp(0.0, 100.0) : 0.0);

      final prevPayers = (prev['payers_share'] as num?)?.toDouble() ?? 0.0;
      final currPayers = (curr['payers_share'] as num?)?.toDouble() ?? 0.0;

      final prevDebt = (prev['gross_debt'] as num?)?.toDouble() ??
          (prev['total_debt'] as num?)?.toDouble() ?? 0.0;
      final currDebt = (curr['gross_debt'] as num?)?.toDouble() ??
          (curr['total_debt'] as num?)?.toDouble() ?? 0.0;

      final cashflow = (curr['cashflow_ratio'] as num?)?.toDouble() ??
          (currCharged > 0 ? currPaid / currCharged * 100 : 0.0);

      trends.add({
        'period': curr['period'] ?? '',
        'period_label': curr['period_label'] ?? formatPeriod(curr['period']?.toString()),
        'collection': currColl,
        'prev_collection': prevColl,
        'delta': currColl - prevColl,
        'payers_share': currPayers,
        'prev_payers_share': prevPayers,
        'payers_delta': currPayers - prevPayers,
        'cashflow_ratio': cashflow,
        'debt_change': currDebt - prevDebt,
        'debt_delta': (curr['debt_delta'] as num?)?.toDouble() ?? (currDebt - prevDebt),
        'charged_change': prevCharged > 0 ? (currCharged - prevCharged) / prevCharged * 100 : 0.0,
        'paid_change': prevPaid > 0 ? (currPaid - prevPaid) / prevPaid * 100 : 0.0,
      });
    }
    reportResult['payment_trend'] = trends;
  }

  void computeRecalcAnalysis([List<dynamic>? sourceServices]) {
    final raw = sourceServices ??
        (reportResult['by_services'] as List?) ??
        (_auxData['by_services'] as List?) ??
        const [];
    final services = raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final analysis = services.where((s) {
      final recalc = (s['recalc'] as num?)?.toDouble() ?? 0;
      return recalc != 0;
    }).map((s) {
      final charged = (s['charged'] as num?)?.toDouble() ?? 0;
      final recalc = (s['recalc'] as num?)?.toDouble() ?? 0;
      final ratio = charged > 0 ? (recalc.abs() / charged * 100) : 0.0;
      return {
        ...s,
        'recalc_ratio': ratio,
        'is_anomaly': ratio > 10,
      };
    }).toList();
    analysis.sort((a, b) => ((b['recalc'] as num?)?.toDouble() ?? 0)
        .abs()
        .compareTo(((a['recalc'] as num?)?.toDouble() ?? 0).abs()));
    reportResult['recalc_analysis'] = analysis;
  }

  void computeLocationComparison([List<dynamic>? sourceHouses]) {
    final houses = sourceHouses ??
        (reportResult['top_houses'] as List?) ??
        (_auxData['top_houses'] as List?) ??
        const [];
    final comparison = houses.map((h) {
      final m = Map<String, dynamic>.from(h as Map);
      final count = (m['unique_accounts'] as num?)?.toInt() ??
          (m['count'] as num?)?.toInt() ?? 1;
      final charged = (m['total_charged'] as num?)?.toDouble() ?? 0;
      final paid = (m['total_paid'] as num?)?.toDouble() ?? 0;
      final grossDebt = (m['gross_debt'] as num?)?.toDouble() ??
          (m['total_debt'] as num?)?.toDouble() ?? 0;
      final debtors = (m['debtors_count'] as num?)?.toInt() ?? 0;
      final collCurrent = (m['collection_current'] as num?)?.toDouble() ??
          (charged > 0 ? (paid / charged * 100).clamp(0.0, 100.0) : 0.0);
      final payersShare = (m['payers_share'] as num?)?.toDouble() ?? 0.0;
      final chronicShare = (m['chronic_debt_share'] as num?)?.toDouble() ?? 0.0;
      final avgDebtPerDebtor = (m['avg_debt_per_debtor'] as num?)?.toDouble() ??
          (debtors > 0 ? grossDebt / debtors : 0.0);
      return {
        'name': m['name'] ?? '',
        'count': count,
        'collection': collCurrent,
        'payers_share': payersShare,
        'avg_debt': avgDebtPerDebtor,
        'debtors_pct': count > 0 ? debtors / count * 100 : 0.0,
        'chronic_debt_share': chronicShare,
        'total_debt': grossDebt,
      };
    }).toList();
    reportResult['location_comparison'] = comparison;
  }

  // ═══════════════════════════════════════════════════════════════════
  // Касса и платежи: серверная агрегация
  // ═══════════════════════════════════════════════════════════════════

  Map<String, dynamic> get cashierDateParams {
    final from = periodFrom;
    final to = periodTo;
    return {
      'date_from': ?from,
      'date_to': ?(to == null ? null : _lastDayOf(to)),
    };
  }

  String _lastDayOf(String isoDate) {
    final d = DateTime.tryParse(isoDate);
    if (d == null) return isoDate;
    final last = DateTime(d.year, d.month + 1, 0);
    return '${last.year.toString().padLeft(4, '0')}-'
        '${last.month.toString().padLeft(2, '0')}-'
        '${last.day.toString().padLeft(2, '0')}';
  }

  Future<void> fetchCashierShift(Dio dio) async {
    String? shiftDate;
    final to = periodTo;
    if (to != null) {
      final lastStr = _lastDayOf(to);
      final lastDt = DateTime.tryParse(lastStr);
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      if (lastDt != null && lastDt.isAfter(today)) {
        shiftDate = '${today.year.toString().padLeft(4, '0')}-'
            '${today.month.toString().padLeft(2, '0')}-'
            '${today.day.toString().padLeft(2, '0')}';
      } else {
        shiftDate = lastStr;
      }
    }
    final resp = await dio.get(
      '/payment-documents/reports/cashier-shift',
      queryParameters: {
        'shift_date': ?shiftDate,
        'location_id': ?selectedLocationId,
      },
    );
    reportResult['cashier_shift'] = resp.data;
  }

  Future<void> fetchPaymentsRegister(Dio dio) async {
    final resp = await dio.get(
      '/payment-documents/reports/payments-register',
      queryParameters: {
        ...periodRangeParams,
        'source': paymentSource,
        'limit': 1000,
      },
    );
    reportResult['payments_register'] = resp.data;
  }

  Future<void> fetchCashierPerformance(Dio dio) async {
    final resp = await dio.get(
      '/payment-documents/reports/cashier-performance',
      queryParameters: {
        ...cashierDateParams,
        'location_id': ?selectedLocationId,
      },
    );
    reportResult['cashier_performance'] = resp.data;
  }

  Future<void> fetchPaymentStructure(Dio dio) async {
    final resp = await dio.get(
      '/payment-documents/reports/payment-structure',
      queryParameters: {
        ...periodRangeParams,
        'source': paymentSource,
      },
    );
    reportResult['payment_structure'] = resp.data;
  }

  Future<void> fetchDebtDistribution(Dio dio) async {
    final resp = await dio.get(
      '/payment-documents/reports/debt-distribution',
      queryParameters: {
        'period_date': ?periodTo,
        'location_id': ?selectedLocationId,
      },
    );
    reportResult['debt_distribution'] = resp.data;
  }

  Future<void> fetchSection(Dio dio, String section) async {
    switch (section) {
      case 'summary':
        await fetchSummary(dio);
        break;
      case 'top_houses':
        await fetchTopHouses(dio);
        break;
      case 'top_debtors':
        await fetchTopDebtors(dio);
        break;
      case 'last_payments':
        await fetchLastPayments(dio);
        break;
      case 'monthly_dynamics':
        await fetchMonthlyDynamics(dio);
        break;
      case 'by_services':
        await fetchByServices(dio);
        break;
      case 'overpayments':
        await fetchOverpayments(dio);
        break;
      case 'best_payers':
        await fetchBestPayers(dio);
        break;
      case 'payment_trend':
        final periods = await _loadMonthlyDynamicsRaw(dio);
        computePaymentTrend(periods);
        break;
      case 'recalc_analysis':
        final services = await _loadByServicesRaw(dio);
        computeRecalcAnalysis(services);
        break;
      case 'debt_aging':
        await fetchDebtAging(dio);
        break;
      case 'location_comparison':
        final houses = await _loadTopHousesRaw(dio);
        computeLocationComparison(houses);
        break;
      case 'cashier_shift':
        await fetchCashierShift(dio);
        break;
      case 'payments_register':
        await fetchPaymentsRegister(dio);
        break;
      case 'cashier_performance':
        await fetchCashierPerformance(dio);
        break;
      case 'payment_structure':
        await fetchPaymentStructure(dio);
        break;
      case 'debt_distribution':
        await fetchDebtDistribution(dio);
        break;
      case 'collection_summary':
        await fetchCollectionSummary(dio);
        break;
    }
  }
}
