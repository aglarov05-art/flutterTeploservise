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
        return p['period_date']?.toString();
      }
    }
  }
  return first['period_date']?.toString();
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
