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
    final extraByName = <String, Map<String, dynamic>>{};
    for (final d in accDocs) {
      final list = (d['extra_charges'] as List?)?.whereType<Map>() ?? const [];
      for (final ec in list) {
        final name = ec['name']?.toString() ?? ec['service_name']?.toString() ?? 'Доп. услуга';
        final entry = extraByName.putIfAbsent(name, () => {
          'name': name,
          'debt_start': (ec['debt_start'] as num?)?.toDouble() ?? 0.0,
          'charged': 0.0,
          'recalc': 0.0,
          'paid': 0.0,
          'debt_end': 0.0,
        });
        entry['charged'] = (entry['charged'] as double) + ((ec['charged'] as num?)?.toDouble() ?? 0.0);
        entry['recalc'] = (entry['recalc'] as double) + ((ec['recalc'] as num?)?.toDouble() ?? 0.0);
        entry['paid'] = (entry['paid'] as double) + ((ec['paid'] as num?)?.toDouble() ?? 0.0);
        entry['debt_end'] = (ec['debt_end'] as num?)?.toDouble() ?? 0.0;
      }
    }
    if (extraByName.isNotEmpty) {
      agg['extra_charges'] = extraByName.values.map((e) => {
        'name': e['name'],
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
