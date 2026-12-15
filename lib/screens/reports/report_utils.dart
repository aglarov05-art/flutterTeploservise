/// Утилиты форматирования для конструктора отчётов.
library;

/// Форматирует период: "2025-01-01" → "Янв 2025".
String formatPeriod(String? s) {
  if (s == null) return '—';
  final dt = DateTime.tryParse(s);
  if (dt == null) return s;
  const months = [
    '', 'Янв', 'Фев', 'Мар', 'Апр', 'Май', 'Июн',
    'Июл', 'Авг', 'Сен', 'Окт', 'Ноя', 'Дек',
  ];
  return '${months[dt.month]} ${dt.year}';
}

/// Форматирует деньги компактно: 1500000 → "1.5M", 25000 → "25K", 500 → "500".
String fmtMoney(double v) {
  if (v.abs() >= 1000000) return '${(v / 1000000).toStringAsFixed(1)}M';
  if (v.abs() >= 10000) return '${(v / 1000).toStringAsFixed(0)}K';
  return v.toStringAsFixed(0);
}

/// Точное бухгалтерское форматирование с копейками и пробелами:
/// 1530537.94 → "1 530 537.94", -500.5 → "−500.50".
String fmtMoneyExact(double v, {int decimals = 2}) {
  final neg = v < -0.0001;
  final absVal = v.abs();
  final fixed = absVal.toStringAsFixed(decimals);
  final dotIdx = fixed.indexOf('.');
  final intPart = dotIdx >= 0 ? fixed.substring(0, dotIdx) : fixed;
  final fracPart = dotIdx >= 0 ? fixed.substring(dotIdx) : '';
  final buf = StringBuffer();
  for (var i = 0; i < intPart.length; i++) {
    if (i > 0 && (intPart.length - i) % 3 == 0) buf.write('\u00A0');
    buf.write(intPart[i]);
  }
  buf.write(fracPart);
  return neg ? '−${buf.toString()}' : buf.toString();
}

/// Точное форматирование с символом ₽: "1 530 537.94 ₽".
String fmtRub(double v, {int decimals = 2}) => '${fmtMoneyExact(v, decimals: decimals)} ₽';

/// Извлекает строковую дату периода из объекта `/tariffs/billing-periods`.
/// Бэкенд отдаёт ключ `'period'` (и совместимый `'period_date'`).
String? extractBillingPeriod(Map<String, dynamic> p) {
  final primary = p['period']?.toString();
  if (primary != null && primary.isNotEmpty) return primary;
  final fallback = p['period_date']?.toString();
  if (fallback != null && fallback.isNotEmpty) return fallback;
  return null;
}

/// Выбирает оптимальный период по умолчанию: если последний месяц открыт
/// и в нём ещё нет оплат (например, начало месяца сразу после начисления),
/// возвращает последний закрытый период с активностью.
String? pickDefaultReportPeriod(List<Map<String, dynamic>> billingPeriods) {
  if (billingPeriods.isEmpty) return null;
  final first = billingPeriods.first;
  final isClosed = first['is_closed'] == true;
  final totalPaid = (first['total_paid'] as num?)?.toDouble() ?? 0.0;
  if (!isClosed && totalPaid <= 0.01 && billingPeriods.length > 1) {
    for (var i = 1; i < billingPeriods.length; i++) {
      final p = billingPeriods[i];
      if (p['is_closed'] == true || ((p['total_paid'] as num?)?.toDouble() ?? 0.0) > 0.01) {
        return extractBillingPeriod(p);
      }
    }
  }
  return extractBillingPeriod(first);
}

/// Классификация статуса квитанции для «Реестра квитанций».
/// Учитывает авансовое закрытие (paid == 0, debtEnd <= 0), оплату текущего
/// при наличии старого долга (`paid_with_debt`) и открытый период (`open_current`).
String classifyReceiptStatus(Map<String, dynamic> d, {bool isOpenPeriod = false}) {
  final debtStart = (d['total_debt_start'] as num?)?.toDouble() ?? 0.0;
  final charged = (d['total_charged'] as num?)?.toDouble() ?? 0.0;
  final recalc = (d['total_recalc'] as num?)?.toDouble() ?? 0.0;
  final paid = (d['total_paid'] as num?)?.toDouble() ?? 0.0;
  final debtEnd = (d['total_debt_end'] as num?)?.toDouble() ?? 0.0;
  final netCharge = (charged + recalc) > 0 ? (charged + recalc) : 0.0;

  if (debtEnd < -0.01) return 'overpaid';
  if (debtEnd <= 0.01) return 'paid';
  if (paid > 0.01) {
    if (netCharge > 0.01 && paid + 0.01 >= netCharge) return 'paid_with_debt';
    return 'partial';
  }
  if (isOpenPeriod && debtStart <= 0.01) return 'open_current';
  return 'unpaid';
}

/// Человекочитаемая подпись статуса квитанции.
String receiptStatusLabel(String status) {
  return switch (status) {
    'overpaid' => 'Аванс',
    'paid' => 'Без долга (0 ₽)',
    'paid_with_debt' => 'Тек. опл., есть долг',
    'partial' => 'Частично',
    'open_current' => 'Выставлен счёт',
    _ => 'Просрочен',
  };
}

const List<String> _kStandardServiceKeys = [
  'heating',
  'hot_water',
  'maintenance',
  'waste',
  'odn_electricity',
  'odn_water',
  'extra',
];

double _round2(double v) => double.parse(v.toStringAsFixed(2));

/// Сворачивает хронологический список платёжных документов за диапазон месяцев
/// в одну оборотную строку на каждый лицевой счёт:
/// - `debt_start` из первого периода диапазона;
/// - `charged`, `recalc`, `paid` просуммированы за весь диапазон;
/// - `debt_end` и `id` из последнего периода диапазона;
/// - `balance_adjustment = debt_end - (debt_start + charged + recalc - paid)`.
List<Map<String, dynamic>> aggregateTurnoverDocsRange(List<Map<String, dynamic>> docsAsc) {
  if (docsAsc.isEmpty) return const [];

  final byAccount = <String, List<Map<String, dynamic>>>{};
  for (final doc in docsAsc) {
    final accKey = (doc['account_id'] ?? doc['account_number'] ?? doc['id'] ?? '').toString();
    byAccount.putIfAbsent(accKey, () => <Map<String, dynamic>>[]).add(doc);
  }

  final out = <Map<String, dynamic>>[];
  for (final accDocs in byAccount.values) {
    accDocs.sort((a, b) {
      final pa = a['period_date']?.toString() ?? a['period']?.toString() ?? '';
      final pb = b['period_date']?.toString() ?? b['period']?.toString() ?? '';
      final cmp = pa.compareTo(pb);
      if (cmp != 0) return cmp;
      final ia = (a['id'] as num?)?.toInt() ?? 0;
      final ib = (b['id'] as num?)?.toInt() ?? 0;
      return ia.compareTo(ib);
    });

    final first = accDocs.first;
    final last = accDocs.last;
    final agg = <String, dynamic>{
      'id': last['id'],
      'account_id': last['account_id'] ?? first['account_id'],
      'account_number': last['account_number'] ?? first['account_number'] ?? '',
      'fio': last['fio'] ?? first['fio'] ?? '',
      'address': last['address'] ?? first['address'] ?? '',
      'location_name': last['location_name'] ?? first['location_name'] ?? '',
      'period_date': last['period_date'] ?? last['period'],
      'months_count': accDocs.length,
    };

    final ds = (first['total_debt_start'] as num?)?.toDouble() ?? 0.0;
    final de = (last['total_debt_end'] as num?)?.toDouble() ?? 0.0;
    double ch = 0.0, rc = 0.0, pd = 0.0;
    for (final d in accDocs) {
      ch += (d['total_charged'] as num?)?.toDouble() ?? 0.0;
      rc += (d['total_recalc'] as num?)?.toDouble() ?? 0.0;
      pd += (d['total_paid'] as num?)?.toDouble() ?? 0.0;
    }
    agg['total_debt_start'] = _round2(ds);
    agg['total_charged'] = _round2(ch);
    agg['total_recalc'] = _round2(rc);
    agg['total_paid'] = _round2(pd);
    agg['total_debt_end'] = _round2(de);
    agg['balance_adjustment'] = _round2(de - (ds + ch + rc - pd));

    for (final svc in _kStandardServiceKeys) {
      final sDs = (first['debt_${svc}_start'] as num?)?.toDouble() ?? 0.0;
      final sDe = (last['debt_${svc}_end'] as num?)?.toDouble() ?? 0.0;
      double sCh = 0.0, sRc = 0.0, sPd = 0.0;
      for (final d in accDocs) {
        sCh += (d['charged_$svc'] as num?)?.toDouble() ?? 0.0;
        sRc += (d['recalc_$svc'] as num?)?.toDouble() ?? 0.0;
        sPd += (d['paid_$svc'] as num?)?.toDouble() ?? 0.0;
      }
      agg['debt_${svc}_start'] = _round2(sDs);
      agg['charged_$svc'] = _round2(sCh);
      agg['recalc_$svc'] = _round2(sRc);
      agg['paid_$svc'] = _round2(sPd);
      agg['debt_${svc}_end'] = _round2(sDe);
    }

    // Агрегируем extra_charges, если они присутствуют на документах
    final extraByCode = <String, Map<String, dynamic>>{};
    for (final d in accDocs) {
      final list = (d['extra_charges'] as List?)?.whereType<Map>() ?? const [];
      for (final ec in list) {
        final name = ec['name']?.toString() ?? ec['service_name']?.toString() ?? 'Доп. услуга';
        final code = ec['code']?.toString();
        final entry = extraByCode.putIfAbsent(code == null || code.isEmpty ? name : code, () => {
          'code': ?code,
          'name': name,
          'debt_start': 0.0,
          'charged': 0.0,
          'recalc': 0.0,
          'paid': 0.0,
          'debt_end': 0.0,
        });
        entry['charged'] = (entry['charged'] as double) + ((ec['charged'] as num?)?.toDouble() ?? 0.0);
        entry['recalc'] = (entry['recalc'] as double) + ((ec['recalc'] as num?)?.toDouble() ?? 0.0);
        entry['paid'] = (entry['paid'] as double) + ((ec['paid'] as num?)?.toDouble() ?? 0.0);
        if (identical(d, first)) {
          entry['debt_start'] = (entry['debt_start'] as double) + ((ec['debt_start'] as num?)?.toDouble() ?? 0.0);
        }
        if (identical(d, last)) {
          entry['debt_end'] = (entry['debt_end'] as double) + ((ec['debt_end'] as num?)?.toDouble() ?? 0.0);
        }
      }
    }
    if (extraByCode.isNotEmpty) {
      agg['extra_charges'] = extraByCode.values.map((e) => {
        'name': e['name'],
        'code': ?e['code'],
        'debt_start': _round2(e['debt_start'] as double),
        'charged': _round2(e['charged'] as double),
        'recalc': _round2(e['recalc'] as double),
        'paid': _round2(e['paid'] as double),
        'debt_end': _round2(e['debt_end'] as double),
      }).toList();
    }

    out.add(agg);
  }

  out.sort((a, b) {
    final da = (a['total_debt_end'] as num?)?.toDouble() ?? 0.0;
    final db = (b['total_debt_end'] as num?)?.toDouble() ?? 0.0;
    return db.compareTo(da);
  });
  return out;
}

/// Фильтрует список документов по поисковому запросу.
/// Формат "33,4" → дом содержит "33" И адрес содержит "4".
/// Иначе — поиск по ФИО, адресу, ЛС.
List<T> filterItems<T>(List<T> items, String searchQuery, String Function(T) getFio,
    {String Function(T)? getLocationName, String Function(T)? getAddress,
    String Function(T)? getAccountNumber}) {
  if (searchQuery.isEmpty) return items;
  final q = searchQuery.toLowerCase();

  // Формат "дом,кв"
  if (q.contains(',')) {
    final parts = q.split(',');
    final housePart = parts[0].trim();
    final aptPart = parts.length > 1 ? parts[1].trim() : '';
    return items.where((item) {
      final loc = (getLocationName?.call(item) ?? '').toLowerCase();
      final addr = (getAddress?.call(item) ?? '').toLowerCase();
      final matchHouse = housePart.isEmpty || loc.contains(housePart) || addr.contains(housePart);
      final matchApt = aptPart.isEmpty || addr.contains(aptPart);
      return matchHouse && matchApt;
    }).toList();
  }

  // Обычный поиск
  return items.where((item) {
    final fio = getFio(item).toLowerCase();
    final loc = (getLocationName?.call(item) ?? '').toLowerCase();
    final addr = (getAddress?.call(item) ?? '').toLowerCase();
    final acc = (getAccountNumber?.call(item) ?? '').toLowerCase();
    return fio.contains(q) || loc.contains(q) || addr.contains(q) || acc.contains(q);
  }).toList();
}

Map<String, String> reportPaymentDates(
  String? from,
  String? to, {
  required bool byPaymentDate,
}) {
  if (!byPaymentDate) {
    return {'period_from': ?from, 'period_to': ?to};
  }
  final end = DateTime.tryParse(to ?? '');
  return {
    'date_from': ?from,
    if (end != null)
      'date_to': DateTime.utc(end.year, end.month + 1, 0).toIso8601String().substring(0, 10),
  };
}

String registerDate(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}.'
    '${d.month.toString().padLeft(2, '0')}.${d.year}';

String _fmtIsoShortDate(String? iso) {
  if (iso == null || iso.isEmpty) return '—';
  final d = DateTime.tryParse(iso);
  if (d == null) return iso;
  return registerDate(d);
}

String paymentRegisterWhen(Map<String, dynamic> row, {bool includeDate = true}) {
  final paid = _fmtIsoShortDate(row['date']?.toString());
  final date = includeDate ? paid : '';
  // У XLS время импорта не является временем платежа.
  if (row['channel'] != 'cashier') return date;
  final created = DateTime.tryParse(row['created_at']?.toString() ?? '');
  // Dart распознаёт Z и явное смещение как UTC. У старого time нет
  // ни часового пояса, ни даты записи, которая может отличаться от оплаты.
  if (created != null && created.isUtc) {
    final local = created.toLocal();
    final day = registerDate(local);
    final time = '${local.hour.toString().padLeft(2, '0')}:'
        '${local.minute.toString().padLeft(2, '0')}';
    if (day == paid) return includeDate ? '$date в $time' : time;
    return includeDate ? '$date · запись $day $time' : 'Запись $day $time';
  }
  final raw = row['time']?.toString().trim() ?? '';
  if (raw.isEmpty) return date;
  final server = '$raw (сервер, часовой пояс не указан)';
  return includeDate ? '$date · $server' : server;
}

String paymentPeriodLabel(Map row) {
  final label = row['period_label']?.toString().trim();
  if (label != null && label.isNotEmpty) return label;
  final from = row['period_from']?.toString() ?? '';
  final to = row['period_to']?.toString() ?? '';
  return [if (from.isNotEmpty) from, if (to.isNotEmpty && to != from) to].join(' — ');
}

List<Map<String, dynamic>> filterReportRows(List items, String query) => filterItems(
    items.cast<Map<String, dynamic>>(), query.trim(),
    (row) => row['fio']?.toString() ?? '',
    getLocationName: (row) => (row['location_name'] ?? row['name'])?.toString() ?? '',
    getAddress: (row) => row['address']?.toString() ?? '',
    getAccountNumber: (row) => row['account_number']?.toString() ?? '',
  );

/// И экран, и экспорт применяют одну и ту же выборку. Общие итоговые
/// показатели из исходного отчёта не относятся к найденным жильцам.
Map<String, dynamic> filterReportResults(Map<String, dynamic> result, String query) {
  if (query.trim().isEmpty) return result;
  final filtered = <String, dynamic>{};
  for (final entry in result.entries) {
    if (const {'top_debtors', 'best_payers', 'last_payments', 'overpayments', 'top_houses', 'location_comparison'}.contains(entry.key)) {
      final rows = filterReportRows(entry.value as List, query);
      if (rows.isNotEmpty) filtered[entry.key] = rows;
    } else if (entry.key == 'payments_register') {
      final register = entry.value as Map;
      final rows = filterReportRows(register['rows'] as List? ?? [], query);
      if (rows.isNotEmpty) {
        filtered[entry.key] = summarizePayments(rows, source: register['source']?.toString());
      }
    }
  }
  return filtered;
}

int amountCents(Map row) => (((row['amount'] as num?) ?? 0) * 100).round();

Map<String, dynamic> summarizePayments(List<Map<String, dynamic>> rows, {String? source}) {
  final cents = <String, int>{};
  final counts = <String, int>{};
  for (final row in rows) {
    final channel = row['channel'] == 'xls_registry' ? 'xls_registry' : 'cashier';
    cents[channel] = (cents[channel] ?? 0) + amountCents(row);
    counts[channel] = (counts[channel] ?? 0) + 1;
  }
  return {
    'rows': rows,
    'source': source ?? 'all',
    'total': cents.values.fold<int>(0, (a, b) => a + b) / 100,
    'count': rows.length,
    'by_channel': {
      for (final ch in cents.keys)
        ch: {'amount': cents[ch]! / 100, 'count': counts[ch]},
    },
  };
}

/// Файлы сохраняют период и объект даже при пересылке между устройствами.
String analyticFileName({
  required String extension,
  required String? from,
  required String? to,
  int? locationId,
  int? boilerHouseId,
  bool filtered = false,
}) {
  String month(String? iso) {
    final date = DateTime.tryParse(iso ?? '');
    return date == null ? 'all' : date.toIso8601String().substring(0, 7);
  }
  final scope = locationId == 0
      ? 'unassigned'
      : locationId != null
          ? 'house_$locationId'
          : boilerHouseId != null ? 'boiler_$boilerHouseId' : 'all_houses';
  return 'analytic_report_${month(from)}_${month(to)}_$scope${filtered ? '_filtered' : ''}.$extension';
}

({double collection, double cashflow}) monthlyRates(Map row) {
  final base = (row['collection_denominator'] ?? row['total_charged'] ?? 0) as num;
  final paid = (row['total_paid'] ?? 0) as num;
  final current = (row['paid_current'] as num?) ?? paid;
  return (
    collection: (row['collection_current'] as num?)?.toDouble() ??
        (base > 0 ? (current / base * 100).clamp(0.0, 100.0) : 0.0),
    cashflow: (row['cashflow_ratio'] as num?)?.toDouble() ??
        (base > 0 ? paid / base * 100 : 0.0),
  );
}

/// Сальдо интервала включает все ЛС, даже если они выбыли до последнего
/// месяца. Общую собираемость считаем по суммам, без усреднения процентов.
Map<String, dynamic>? monthlyIntervalTotals(List periods) {
  if (periods.isEmpty) return null;
  final totals = (periods.first as Map)['interval_totals'] as Map?;
  if (totals == null ||
      (totals['period_count'] != null && totals['period_count'] != periods.length)) {
    return null;
  }
  final start = totals['total_debt_start'];
  final end = totals['total_debt_end'];
  final paid = totals['total_paid'];
  if (start is! num || end is! num || paid is! num ||
      totals['total_charged'] is! num || totals['total_recalc'] is! num ||
      totals['balance_adjustment'] is! num) {
    return null;
  }

  int sumCents(String key) => periods.cast<Map>().fold<int>(0, (sum, p) =>
      sum + (((p[key] as num?) ?? 0) * 100).round());
  final base = sumCents('collection_denominator');
  final current = sumCents('paid_current');
  return {
    ...totals.cast<String, dynamic>(),
    'debt_delta': ((end * 100).round() - (start * 100).round()) / 100,
    'paid_current': current / 100,
    'paid_old_debt': sumCents('paid_old_debt') / 100,
    'paid_advance': sumCents('paid_advance') / 100,
    if (periods.every((p) => p['collection_denominator'] is num && p['paid_current'] is num)) ...{
      'collection_current': base > 0 ? current / base * 100 : 0.0,
      'cashflow_ratio': base > 0 ? (paid * 100).round() / base * 100 : 0.0,
    },
  };
}

String monthlyIntervalLabel(Map totals) {
  String amount(String key) => fmtRub((totals[key] as num).toDouble());
  final rate = totals['collection_current'] as num?;
  return 'Сальдо за период с ${amount('total_debt_start')} до ${amount('total_debt_end')}.'
      '${rate == null ? '' : ' Текущая собираемость ${rate.toStringAsFixed(1)}%.'}';
}

String balanceCheckLabel(Map data) {
  int? cents(dynamic value) => value is num ? (value * 100).round() : null;
  final start = cents(data['debt_start'] ?? data['total_debt_start']);
  final charged = cents(data['charged'] ?? data['total_charged']);
  final paid = cents(data['paid'] ?? data['total_paid']);
  final end = cents(data['interval_debt_end'] ?? data['debt_end'] ?? data['total_debt_end'] ?? data['total_debt']);
  if (start == null || charged == null || paid == null || end == null) {
    return 'Для сверки сальдо нужна общая сводка, детализация собираемости или помесячная динамика.';
  }
  final recalc = cents(data['recalc'] ?? data['total_recalc']) ?? 0;
  final adjustment = cents(data['balance_adjustment']) ?? 0;
  final difference = end - (start + charged + recalc - paid + adjustment);
  if (difference != 0) return 'Расхождение сальдо составляет ${fmtRub(difference / 100)}.';
  final adjusted = adjustment == 0 ? '' : ' с учётом корректировки ${fmtRub(adjustment / 100)}';
  return 'Сальдо сходится до копейки$adjusted.';
}

List<String> reportHighlights(Map<String, dynamic> result) {
  final overview = (result['summary'] ?? result['collection_summary']) as Map? ??
      monthlyIntervalTotals(result['monthly_dynamics'] as List? ?? const []);
  final aging = result['debt_aging'] as Map?;
  final register = result['payments_register'] as Map?;
  final shift = result['cashier_shift'] as Map?;
  final court = (aging?['court_ready_count'] ?? overview?['court_ready_count']) as num?;
  final archived = (overview?['archived_in_range_debt'] as num?)?.toDouble() ?? 0;
  String money(dynamic value) => fmtRub((value as num).toDouble());
  final charged = overview?['charged'] ?? overview?['total_charged'];
  final paid = overview?['paid'] ?? overview?['total_paid'];
  final gross = overview?['period_end_gross_debt'] ?? overview?['gross_debt'] ?? aging?['gross_debt'];
  final lines = [
    if (charged != null && paid != null)
      'За период начислено ${money(charged)}, оплачено ${money(paid)}.',
    if (gross != null) 'Валовой долг последнего месяца составляет ${money(gross)}.',
    if (archived.abs() >= 0.005) 'Долг выбывших за период ЛС составляет ${money(archived)}.',
    if (court != null && court > 0) 'Под критерии судебного приказа подпадает $court ЛС.',
    if (register != null && register['total'] != null)
      'В реестре ${register['count'] ?? (register['rows'] as List?)?.length ?? 0} платежей на ${money(register['total'])}.'
    else if (shift != null && shift['total'] != null)
      'Кассиры приняли ${money(shift['total'])} за период.',
  ];
  return [
    ...lines,
    if (lines.isEmpty) 'Разделов в отчёте — ${result.length}.',
    balanceCheckLabel(overview ?? const {}),
  ];
}

/// unpaid_streak counts months without enough payment to cover current
/// charges. It can be positive even when the account received money.
String debtorPaymentLabel(Map debtor) {
  final streak = (debtor['unpaid_streak'] as num?)?.toInt() ?? 0;
  final paid = (debtor['total_paid'] as num?)?.toDouble() ?? 0;
  if (debtor['token_payment'] == true) return 'Частичная оплата';
  if (debtor['is_paying_partially'] == true) return 'Гасит частями';
  if (paid > 0) return 'Есть оплата';
  if (debtor['never_paid'] == true) return 'Никогда не платил';
  if (streak > 0) return 'Недоплата $streak мес.';
  return debtor['aging_label']?.toString() ?? 'Текущий долг';
}
