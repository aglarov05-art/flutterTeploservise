import 'package:dio/dio.dart';
import 'report_utils.dart';
import 'report_pages.dart';

/// Mixin для fetch-логики конструктора отчётов.
/// Требует от хоста предоставить доступ к state-переменным.
mixin ReportFetchers {
  // ── Абстрактные зависимости от хоста ──
  String? get periodFrom;
  String? get periodTo;
  int? get selectedLocationId;
  int? get boilerHouseId => null;
  String get offBalance => 'exclude';
  bool get byPaymentDate => false;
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

  Map<String, dynamic> get reportFilters => {
    'location_id': ?selectedLocationId,
    'boiler_house_id': ?boilerHouseId,
    'off_balance': offBalance,
    'court_min_debt': courtMinDebt,
    'court_min_months': courtMinMonths,
    'only_overdue': onlyOverdue,
  };

  /// Общие query-параметры для диапазона периодов.
  Map<String, dynamic> get periodRangeParams => {
    if (periodFrom != null) 'period_from': periodFrom,
    if (periodTo != null) 'period_to': periodTo,
    ...reportFilters,
  };

  /// Загружает общую сводку ровно ОДИН раз для `summary` и `collection_summary`
  /// независимо от порядка секций (избегает двойного удара по БД).
  Future<Map<String, dynamic>> _fetchSharedOverview(Dio dio) async {
    final key = periodRangeParams.toString();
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

  Future<void> fetchTopHouses(Dio dio) async {
    final resp = await dio.get(
      '/payment-documents/reports/top-locations',
      queryParameters: {
        ...periodRangeParams,
        'include_unassigned': true,
        'limit': topN,
        if (debtThreshold > 0) 'min_debt': debtThreshold,
      },
    );
    reportResult['top_houses'] = resp.data is List ? resp.data : [];
  }

  // Сравнение включает и дома без долга. Выборку рейтинга переиспользовать нельзя.
  Future<void> fetchLocationComparison(Dio dio) async {
    const pageSize = 500;
    final houses = <dynamic>[];
    final seen = <int>{};
    while (true) {
      final resp = await dio.get(
        '/payment-documents/reports/top-locations',
        queryParameters: {
          ...periodRangeParams,
          'sort_by': 'name',
          'include_unassigned': true,
          'limit': pageSize,
          'offset': houses.length,
        },
      );
      final page = resp.data as List;
      for (final row in page.whereType<Map>()) {
        final id = row['location_id'] ?? row['id'];
        if (id is int && !seen.add(id)) {
          throw StateError('Список домов изменился. Обновите отчёт.');
        }
      }
      houses.addAll(page);
      if (page.length < pageSize) break;
    }
    _auxData['top_houses'] = houses;
    computeLocationComparison(houses);
  }

  Future<void> fetchTopDebtors(Dio dio) async {
    final resp = await dio.get(
      '/payment-documents/reports/debtors',
      queryParameters: {
        if (periodTo != null) 'period_date': periodTo,
        ...reportFilters,
        if (debtThreshold > 0) 'min_debt': debtThreshold,
        'limit': topN,
      },
    );
    final data = resp.data;
    final List items = data is Map
        ? ((data['items'] as List?) ?? [])
        : (data is List ? data : []);
    reportResult['top_debtors'] = items;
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
      'overpaid_only': true,
      'include_backfill': false,
      'sort_by': 'debt_end',
      'sort_order': 'asc',
      'limit': topN,
      'period_from': ?periodTo,
      'period_to': ?periodTo,
      ...reportFilters,
    };
    final resp = await dio.get('/payment-documents/reports/receipts', queryParameters: params);
    final data = resp.data;
    final List items = data is List ? data : (data is Map ? (data['items'] ?? []) : []);
    reportResult['overpayments'] = items;
  }

  Future<void> fetchBestPayers(Dio dio) async {
    final resp = await dio.get(
      '/payment-documents/reports/best-payers',
      queryParameters: {
        if (periodTo != null) 'period_to': periodTo,
        ...reportFilters,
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
        ...reportFilters,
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

      final prevColl = monthlyRates(prev).collection;
      final rates = monthlyRates(curr);
      final currColl = rates.collection;

      final prevPayers = (prev['payers_share'] as num?)?.toDouble() ?? 0.0;
      final currPayers = (curr['payers_share'] as num?)?.toDouble() ?? 0.0;

      final prevDebt = (prev['gross_debt'] as num?)?.toDouble() ??
          (prev['total_debt'] as num?)?.toDouble() ?? 0.0;
      final currDebt = (curr['gross_debt'] as num?)?.toDouble() ??
          (curr['total_debt'] as num?)?.toDouble() ?? 0.0;

      trends.add({
        'period': curr['period'] ?? '',
        'period_label': curr['period_label'] ?? formatPeriod(curr['period']?.toString()),
        'collection': currColl,
        'prev_collection': prevColl,
        'delta': currColl - prevColl,
        'payers_share': currPayers,
        'prev_payers_share': prevPayers,
        'payers_delta': currPayers - prevPayers,
        'cashflow_ratio': rates.cashflow,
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

  Map<String, dynamic> get cashierDateParams => reportPaymentDates(
    periodFrom, periodTo, byPaymentDate: byPaymentDate,
  );

  static const cashierEndpoints = {
    'cashier_shift': 'cashier-shift',
    'payments_register': 'payments-register',
    'cashier_performance': 'cashier-performance',
    'payment_structure': 'payment-structure',
    'last_payments': 'top-payments',
  };

  // Смена источника готовит ответы отдельно от текущего отчёта. Это позволяет
  // заменить все кассовые секции одновременно, игнорируя запоздавшие ответы.
  Future<dynamic> loadCashierSection(Dio dio, String section, String source) async {
    final params = {
      ...reportFilters,
      ...cashierDateParams,
      'source': source,
      'exclude_backfill': true,
      if (section == 'last_payments') 'limit': topN,
    };
    if (section == 'payments_register') {
      return loadGroupedPayments(dio, params);
    }
    final resp = await dio.get(
      '/payment-documents/reports/${cashierEndpoints[section]}',
      queryParameters: params,
    );
    return resp.data;
  }

  Future<void> _fetchCashierSection(Dio dio, String section) async {
    reportResult[section] = await loadCashierSection(dio, section, paymentSource);
  }

  Future<void> fetchCashierShift(Dio dio) => _fetchCashierSection(dio, 'cashier_shift');
  Future<void> fetchPaymentsRegister(Dio dio) => _fetchCashierSection(dio, 'payments_register');
  Future<void> fetchCashierPerformance(Dio dio) => _fetchCashierSection(dio, 'cashier_performance');
  Future<void> fetchPaymentStructure(Dio dio) => _fetchCashierSection(dio, 'payment_structure');
  Future<void> fetchLastPayments(Dio dio) => _fetchCashierSection(dio, 'last_payments');

  Future<void> fetchDebtDistribution(Dio dio) async {
    final resp = await dio.get(
      '/payment-documents/reports/debt-distribution',
      queryParameters: {
        'period_date': ?periodTo,
        ...reportFilters,
      },
    );
    reportResult['debt_distribution'] = resp.data;
  }

  /// У сводок, тренда и перерасчётов общие исходные данные. Такие пары
  /// читаем последовательно, остальные группы загружаем параллельно.
  Future<void> fetchSectionBatch(
    Dio dio,
    Iterable<String> sections, {
    required bool Function() isCurrent,
    void Function(String section)? onCompleted,
  }) async {
    final groups = <String, List<String>>{};
    for (final key in sections) {
      final source = switch (key) {
        'collection_summary' => 'summary',
        'payment_trend' => 'monthly_dynamics',
        'recalc_analysis' => 'by_services',
        _ => key,
      };
      (groups[source] ??= []).add(key);
    }
    final queue = groups.values.iterator;
    var failed = false;
    Future<void> worker() async {
      while (!failed && isCurrent() && queue.moveNext()) {
        final group = queue.current;
        for (final key in group) {
          try {
            await fetchSection(dio, key);
          } catch (_) {
            failed = true;
            rethrow;
          }
          if (failed || !isCurrent()) return;
          onCompleted?.call(key);
        }
      }
    }

    // Не занимаем все HTTP-соединения при большом числе разделов.
    await Future.wait([
      for (var i = 0; i < groups.length && i < 4; i++) worker(),
    ]);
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
        await fetchLocationComparison(dio);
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

/// Собирает чек целиком на сервере и проверяет выдачу перед экспортом.
Future<Map<String, dynamic>> loadGroupedPayments(Dio dio, Map<String, dynamic> filters) async {
  final pages = ReportPages(dio, 'payments-register', {...filters, 'group_by_tx': true});
  final first = await pages.fetch(limit: 5000);
  final rows = List<ReportRow>.of(first.remove('docs') as List<ReportRow>);
  final count = first['total_matched'] as int;
  while (rows.length < count) {
    final data = await pages.fetch(offset: rows.length, limit: 5000);
    ReportPages.checkPage(first, data);
    rows.addAll(data['docs'] as List<ReportRow>);
  }
  final ids = rows.map((row) => row['id']).whereType<int>();
  if (ids.toSet().length != ids.length) {
    throw StateError('При загрузке повторился чек. Обновите отчёт.');
  }
  final total = first['total'] as num?;
  if (total != null && (total * 100).round() != rows.fold<int>(0, (a, b) => a + amountCents(b))) {
    throw StateError('Сумма чеков отличается от итога реестра. Обновите отчёт.');
  }
  first.remove('total_matched');
  first.remove('type');
  return {...first, 'rows': rows, 'count': count, 'shown': rows.length, 'truncated': false, 'has_more': false};
}
