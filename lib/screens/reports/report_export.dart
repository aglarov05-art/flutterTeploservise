import 'package:universal_io/universal_io.dart';
import 'dart:convert';
import 'dart:typed_data';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'report_utils.dart';

/// Экспорт отчёта в PDF и CSV.
class ReportExporter {
  ReportExporter._();

  static String _fileName(String period, String location, String ext) {
    final label = '${period}_$location'.replaceAll(RegExp(r'[^а-яА-ЯёЁa-zA-Z0-9-]+'), '_');
    return 'analytic_report_$label.$ext';
  }

  static String _sourceCaption(String? src) => switch (src) {
        'cashier' => 'Только касса',
        'xls' => 'Только реестр XLS',
        _ => 'Все поступления (Касса + Реестр XLS)',
      };

  static String _m(num? v) => ((v ?? 0).toDouble()).toStringAsFixed(2);
  static String _signedM(num? v) {
    final val = (v ?? 0).toDouble();
    return '${val >= 0 ? "+" : ""}${val.toStringAsFixed(2)}';
  }

  // ═══════════════════════════════════════════════════════════════════════
  // PDF
  // ═══════════════════════════════════════════════════════════════════════

  /// Генерирует PDF в байтах (работает на Web, Desktop и Mobile).
  static Future<Uint8List> exportPdfBytes({
    required Map<String, dynamic> reportResult,
    required String periodLabel,
    required String locationName,
    Set<String>? selectedSections,
  }) async {
    final fontData = await rootBundle.load('assets/fonts/Roboto-Regular.ttf');
    final ttf = pw.Font.ttf(fontData);

    final pdf = pw.Document(
      theme: pw.ThemeData.withFont(base: ttf, bold: ttf),
    );

    final ordered = {
      for (final key in selectedSections ?? reportResult.keys)
        if (reportResult.containsKey(key)) key: reportResult[key],
    };
    pdf.addPage(pw.MultiPage(
      maxPages: 10000,
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(28),
      theme: pw.ThemeData.withFont(base: ttf, bold: ttf),
      header: (ctx) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text('Аналитический отчёт',
              style: pw.TextStyle(font: ttf, fontSize: 18, fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 4),
          pw.Text('Период: $periodLabel • Объект: $locationName',
              style: pw.TextStyle(font: ttf, fontSize: 9.5, color: PdfColors.grey700)),
          pw.Divider(),
        ],
      ),
      footer: (ctx) => pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text('TeploService', style: pw.TextStyle(font: ttf, fontSize: 8, color: PdfColors.grey500)),
          pw.Text('Стр. ${ctx.pageNumber}/${ctx.pagesCount}',
              style: pw.TextStyle(font: ttf, fontSize: 8, color: PdfColors.grey500)),
        ],
      ),
      build: (ctx) => [
        _sectionTitle(ttf, 'Коротко о главном'),
        for (final line in reportHighlights(ordered))
          pw.Text(line, style: const pw.TextStyle(fontSize: 10)),
        pw.SizedBox(height: 12),
        for (final key in ordered.keys) ...[
          ...switch (key) {
            'summary' => [_sectionTitle(ttf, 'Общая сводка'), _summaryTable(ordered)],
            'collection_summary' => [_sectionTitle(ttf, 'Собираемость (детально)'), _collectionSummaryTable(ordered)],
            'monthly_dynamics' => [
              _sectionTitle(ttf, 'Динамика по периодам'),
              if (monthlyIntervalTotals(ordered[key] as List? ?? const []) case final totals?)
                pw.Text(monthlyIntervalLabel(totals), style: const pw.TextStyle(fontSize: 10)),
              _monthlyTable(ordered),
            ],
            'payment_trend' => [_sectionTitle(ttf, 'Тренд собираемости'), _trendTable(ordered)],
            'debt_aging' => [_sectionTitle(ttf, 'Старение долгов и дисциплина'), _debtAgingTable(ordered)],
            'debt_distribution' => [_sectionTitle(ttf, 'Распределение долгов (вся база)'), _debtDistributionTable(ordered)],
            'top_houses' => [_sectionTitle(ttf, 'Топ домов по долгу'), _topHousesTable(ordered)],
            'location_comparison' => [_sectionTitle(ttf, 'Сравнение домов'), _locationComparisonTable(ordered)],
            'by_services' => [_sectionTitle(ttf, 'Разбивка по услугам'), _servicesTable(ordered)],
            'recalc_analysis' => [_sectionTitle(ttf, 'Анализ перерасчётов'), _recalcTable(ordered)],
            'top_debtors' => [_sectionTitle(ttf, 'Топ должников'), _debtorsTable(ordered)],
            'best_payers' => [_sectionTitle(ttf, 'Лучшие плательщики'), _bestPayersTable(ordered)],
            'last_payments' => [_sectionTitle(ttf, 'Крупнейшие оплаты периода'), _paymentsTable(ordered)],
            'overpayments' => [_sectionTitle(ttf, 'Переплаты'), _overpaymentsTable(ordered)],
            'cashier_shift' => [_sectionTitle(ttf, 'Кассовая смена'), ..._cashierShiftTable(ordered)],
            'payment_structure' => [_sectionTitle(ttf, 'Структура поступлений'), _paymentStructureTable(ordered)],
            'cashier_performance' => [_sectionTitle(ttf, 'Работа кассиров'), _cashierPerformanceTable(ordered)],
            'payments_register' => [_sectionTitle(ttf, 'Реестр платежей'), ..._paymentsRegisterTable(ordered)],
            _ => <pw.Widget>[],
          },
          pw.SizedBox(height: 12),
        ],
      ],
    ));

    return pdf.save();
  }

  /// Генерирует PDF-файл и возвращает путь к нему.
  static Future<File> exportPdf({
    required Map<String, dynamic> reportResult,
    required String periodLabel,
    required String locationName,
    Set<String>? selectedSections,
  }) async {
    final bytes = await exportPdfBytes(
      reportResult: reportResult,
      periodLabel: periodLabel,
      locationName: locationName,
      selectedSections: selectedSections,
    );
    final dir = await getTemporaryDirectory();
    final fileName = _fileName(periodLabel, locationName, 'pdf');
    final file = File('${dir.path}/$fileName');
    await file.writeAsBytes(bytes);
    return file;
  }

  // ── PDF table helpers ──

  static pw.Widget _sectionTitle(pw.Font font, String title) {
    return pw.Padding(
      padding: const pw.EdgeInsets.only(bottom: 6),
      child: pw.Text(
        title,
        style: pw.TextStyle(
          font: font,
          fontSize: 13,
          fontWeight: pw.FontWeight.bold,
          color: PdfColors.blueGrey800,
        ),
      ),
    );
  }

  static List<List<String>> _overviewRows(Map<String, dynamic> data) {
    final totalCharged = (data['total_charged'] as num?)?.toDouble() ??
        (data['charged'] as num?)?.toDouble() ?? 0;
    final totalRecalc = (data['total_recalc'] as num?)?.toDouble() ??
        (data['recalc'] as num?)?.toDouble() ?? 0;
    final totalPaid = (data['total_paid'] as num?)?.toDouble() ??
        (data['paid'] as num?)?.toDouble() ?? 0;
    final totalDebt = ((data['interval_debt_end'] ?? data['total_debt']) as num?)?.toDouble() ??
        (data['debt_end'] as num?)?.toDouble() ?? 0;
    final grossDebt = ((data['period_end_gross_debt'] ?? data['gross_debt']) as num?)?.toDouble() ?? (totalDebt > 0 ? totalDebt : 0);
    final overdueDebt = (data['overdue_debt'] as num?)?.toDouble() ?? grossDebt;
    final currentDue = (data['current_accrual_due'] as num?)?.toDouble() ?? 0;
    final isOpen = data['is_open_period'] == true;
    final totalOverpay = (data['total_overpayment'] as num?)?.toDouble() ?? 0;
    final debtStart = (data['debt_start'] as num?)?.toDouble() ?? 0;
    final debtDelta = (data['debt_delta'] as num?)?.toDouble() ?? (totalDebt - debtStart);
    final balAdj = (data['balance_adjustment'] as num?)?.toDouble() ?? 0;
    final adjCount = (data['accounts_with_adjustment_count'] as num?)?.toInt() ?? 0;
    final count = (data['unique_accounts'] as num?)?.toInt() ?? (data['count'] as num?)?.toInt() ?? 0;
    final paidAccounts = (data['paid_accounts'] as num?)?.toInt() ?? 0;
    final payersShare = (data['payers_share'] as num?)?.toDouble() ?? 0;
    final debtorsCount = (data['debtors_count'] as num?)?.toInt() ?? 0;
    final overpaidCount = (data['overpaid_count'] as num?)?.toInt() ?? 0;
    final avgDebtDebtor = (data['avg_debt_per_debtor'] as num?)?.toDouble() ??
        (data['avg_debt'] as num?)?.toDouble() ?? 0;
    final paidCurrent = (data['paid_current'] as num?)?.toDouble() ?? 0;
    final paidOld = (data['paid_old_debt'] as num?)?.toDouble() ??
        (data['paid_debt'] as num?)?.toDouble() ?? 0;
    final paidAdv = (data['paid_advance'] as num?)?.toDouble() ?? 0;
    final collCurrent = (data['collection_current'] as num?)?.toDouble() ??
        (totalCharged > 0 ? (totalPaid / totalCharged * 100).clamp(0.0, 100.0) : 0.0);
    final cashflow = (data['cashflow_ratio'] as num?)?.toDouble() ??
        (data['collection_total'] as num?)?.toDouble() ??
        (totalCharged > 0 ? totalPaid / totalCharged * 100 : 0.0);
    final chronicCount = (data['chronic_debtors_count'] as num?)?.toInt() ?? 0;
    final chronicSum = (data['chronic_debt_sum'] as num?)?.toDouble() ?? 0;
    final chronicShare = (data['chronic_debt_share'] as num?)?.toDouble() ?? 0;
    final courtCount = (data['court_ready_count'] as num?)?.toInt() ?? 0;
    final courtSum = (data['court_ready_sum'] as num?)?.toDouble() ?? 0;
    final sidCount = (data['sid_over_36m_count'] as num?)?.toInt() ?? 0;
    final sidSum = (data['sid_over_36m_sum'] as num?)?.toDouble() ?? 0;

    final rows = <List<String>>[
      ['Уникальных ЛС', '$count'],
      if (isOpen) ['Статус последнего периода', 'Открыт'],
      ['Сальдо на начало', '${_m(debtStart)} ₽'],
      ['Начислено', '${_m(totalCharged)} ₽'],
      ['Перерасчёт', '${_signedM(totalRecalc)} ₽'],
      if (balAdj.abs() > 0.005 || adjCount > 0)
        ['Корр. стыка сальдо ($adjCount ЛС)', '${_signedM(balAdj)} ₽'],
      ['Оплачено всего', '${_m(totalPaid)} ₽'],
      ['  в т.ч. текущие начисления', '${_m(paidCurrent)} ₽'],
      ['  в т.ч. погашение старых долгов', '${_m(paidOld)} ₽'],
      ['  в т.ч. авансы вперёд', '${_m(paidAdv)} ₽'],
      ['Сальдо на конец (Δ)', '${_m(totalDebt)} ₽ (${_signedM(debtDelta)} ₽)'],
      ['Валовой долг должников', '${_m(grossDebt)} ₽'],
      if (isOpen || currentDue > 0.01) ...[
        ['Просроченный долг', '${_m(overdueDebt)} ₽'],
        ['Текущее начисление к оплате', '${_m(currentDue)} ₽'],
      ],
      ['Переплаты (авансы)', '${_m(totalOverpay)} ₽ ($overpaidCount ЛС)'],
      ['Текущая собираемость (0-100%)', '${collCurrent.toStringAsFixed(1)}%'],
      ['Охват плательщиков', '$paidAccounts из $count ЛС (${payersShare.toStringAsFixed(1)}%)'],
      ['Поступления / Начисления', '${cashflow.toStringAsFixed(1)}%'],
      ['Должников / Средний долг', '$debtorsCount ЛС — ${_m(avgDebtDebtor)} ₽'],
      ['Хронический долг', '$chronicCount ЛС — ${_m(chronicSum)} ₽ (${chronicShare.toStringAsFixed(1)}% долга)'],
      if (courtCount > 0)
        ['Готово на судебный приказ', '$courtCount ЛС — ${_m(courtSum)} ₽'],
      if (sidCount > 0)
        ['Риск СИД (>36 мес.)', '$sidCount ЛС — ${_m(sidSum)} ₽'],
    ];

    final chRec = data['channels_reconciliation'];
    if (chRec is Map) {
      final pdPaid = (chRec['pd_total_paid'] as num?)?.toDouble() ?? totalPaid;
      final cashierTotal = (chRec['cashier_total'] as num?)?.toDouble() ?? 0;
      final cashierCnt = ((chRec['cashier_tx_count'] ?? chRec['cashier_count']) as num?)?.toInt() ?? 0;
      final xlsTotal = (chRec['xls_registry_total'] as num?)?.toDouble() ?? 0;
      final xlsCnt = (chRec['xls_registry_count'] as num?)?.toInt() ?? 0;
      final manualTotal = (chRec['manual_corrections_total'] as num?)?.toDouble() ?? 0;
      final diff = (chRec['unattributed_diff'] as num?)?.toDouble() ?? 0;
      rows.addAll([
        ['Сверка: Поступило в ПД всего', '${_m(pdPaid)} ₽'],
        ['Сверка: Касса Pulse${cashierCnt > 0 ? " ($cashierCnt оп.)" : ""}', '${_m(cashierTotal)} ₽'],
        ['Сверка: Реестры XLS/банк ($xlsCnt плат.)', '${_m(xlsTotal)} ₽'],
        if (manualTotal.abs() > 0.005 || chRec.containsKey('manual_corrections_total'))
          ['Сверка: Ручные правки', '${_m(manualTotal)} ₽'],
        if (diff.abs() > 0.005)
          ['Сверка: Нераспределённая разница', '${_signedM(diff)} ₽'],
      ]);
    }

    return rows;
  }

  static pw.Widget _summaryTable(Map<String, dynamic> r) {
    final data = (r['summary'] as Map?)?.cast<String, dynamic>() ?? {};
    return pw.TableHelper.fromTextArray(
      headers: ['Показатель', 'Значение'],
      data: _overviewRows(data),
      cellStyle: const pw.TextStyle(fontSize: 8),
      headerStyle: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
      cellAlignments: {0: pw.Alignment.centerLeft, 1: pw.Alignment.centerRight},
    );
  }

  static pw.Widget _collectionSummaryTable(Map<String, dynamic> r) {
    final data = (r['collection_summary'] as Map?)?.cast<String, dynamic>() ?? {};
    return pw.TableHelper.fromTextArray(
      headers: ['Показатель', 'Значение'],
      data: _overviewRows(data),
      cellStyle: const pw.TextStyle(fontSize: 8),
      headerStyle: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.blue50),
      cellAlignments: {0: pw.Alignment.centerLeft, 1: pw.Alignment.centerRight},
    );
  }

  static pw.Widget _topHousesTable(Map<String, dynamic> r) {
    final houses = (r['top_houses'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    return pw.TableHelper.fromTextArray(
      headers: ['#', 'Дом', 'ЛС', 'Тек.сбор', 'Охват', 'Хрон. долг, %', 'Корр.', 'Суд', 'СИД ₽', 'Валовой долг'],
      data: houses.asMap().entries.map((e) {
        final h = e.value;
        final cnt = (h['unique_accounts'] as num?)?.toInt() ?? (h['count'] as num?)?.toInt() ?? 0;
        final coll = (h['collection_current'] as num?)?.toDouble() ?? 0;
        final payers = (h['payers_share'] as num?)?.toDouble() ?? 0;
        final chron = (h['chronic_debt_share'] as num?)?.toDouble() ?? 0;
        final balAdj = (h['balance_adjustment'] as num?)?.toDouble() ?? 0;
        final courtCnt = (h['court_ready_count'] as num?)?.toInt() ?? 0;
        final sidSum = (h['sid_over_36m_sum'] as num?)?.toDouble() ?? 0;
        final debt = (h['gross_debt'] as num?)?.toDouble() ?? (h['total_debt'] as num?)?.toDouble() ?? 0;
        return [
          '${e.key + 1}',
          h['name'] ?? '',
          '$cnt',
          '${coll.toStringAsFixed(1)}%',
          '${payers.toStringAsFixed(1)}%',
          '${chron.toStringAsFixed(1)}%',
          _m(balAdj),
          '$courtCnt',
          _m(sidSum),
          _m(debt),
        ];
      }).toList(),
      cellStyle: const pw.TextStyle(fontSize: 6.5),
      headerStyle: pw.TextStyle(fontSize: 6.5, fontWeight: pw.FontWeight.bold),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.orange50),
      cellAlignments: {
        0: pw.Alignment.center,
        2: pw.Alignment.centerRight,
        3: pw.Alignment.centerRight,
        4: pw.Alignment.centerRight,
        5: pw.Alignment.centerRight,
        6: pw.Alignment.centerRight,
        7: pw.Alignment.centerRight,
        8: pw.Alignment.centerRight,
        9: pw.Alignment.centerRight,
      },
    );
  }

  static pw.Widget _debtorsTable(Map<String, dynamic> r) {
    final items = (r['top_debtors'] as List?) ?? [];
    return pw.TableHelper.fromTextArray(
      headers: ['#', 'ФИО', 'Адрес', 'ЛС', 'Долг с', 'Мес.', 'Флаги', 'Просроч.', 'СИД >36м', 'Итого долг'],
      data: items.asMap().entries.map((e) {
        final d = e.value as Map<String, dynamic>;
        final age = (d['oldest_debt_age_months'] as num?)?.toInt() ??
            (d['unpaid_streak'] as num?)?.toInt() ?? 0;
        final flags = <String>[
          if (d['court_order_ready'] == true) 'Суд',
          if (d['token_payment'] == true) 'Симв.',
          if (d['never_paid'] == true) 'Никогда',
        ].join(',');
        final overdue = (d['overdue_debt'] as num?)?.toDouble() ??
            (d['total_debt_end'] as num?)?.toDouble() ?? 0;
        final sid = (d['sid_over_36m_debt'] as num?)?.toDouble() ?? 0;
        final debtEnd = (d['total_debt_end'] as num?)?.toDouble() ?? 0;
        return [
          '${e.key + 1}',
          d['fio'] ?? '',
          d['address'] ?? '',
          d['account_number'] ?? '',
          d['oldest_unpaid_label']?.toString() ?? '—',
          '$age',
          flags.isEmpty ? '—' : flags,
          _m(overdue),
          _m(sid),
          _m(debtEnd),
        ];
      }).toList(),
      cellStyle: const pw.TextStyle(fontSize: 6.5),
      headerStyle: pw.TextStyle(fontSize: 6.5, fontWeight: pw.FontWeight.bold),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.red50),
      cellAlignments: {
        0: pw.Alignment.center,
        5: pw.Alignment.centerRight,
        7: pw.Alignment.centerRight,
        8: pw.Alignment.centerRight,
        9: pw.Alignment.centerRight,
      },
    );
  }

  static pw.Widget _paymentsTable(Map<String, dynamic> r) {
    final items = (r['last_payments'] as List?) ?? [];
    return pw.TableHelper.fromTextArray(
      headers: ['#', 'ФИО', 'ЛС', 'Период', 'Дата опл.', 'Оплачено', 'Текущие', 'Долг', 'Аванс', 'Сальдо'],
      data: items.asMap().entries.map((e) {
        final d = e.value as Map<String, dynamic>;
        final paid = (d['total_paid'] as num?)?.toDouble() ?? 0;
        final debt = (d['total_debt_end'] as num?)?.toDouble() ?? 0;
        final isOverpaid = debt < -0.005;
        final debtStr = isOverpaid ? '+${_m(debt.abs())}' : _m(debt);
        return [
          '${e.key + 1}',
          d['fio'] ?? '',
          d['account_number'] ?? '',
          d['period_date']?.toString() ?? '—',
          d['payment_date']?.toString() ?? '—',
          _m(paid),
          _m(d['paid_current'] as num?),
          _m(d['paid_old_debt'] as num?),
          _m(d['paid_advance'] as num?),
          debtStr,
        ];
      }).toList(),
      cellStyle: const pw.TextStyle(fontSize: 6.5),
      headerStyle: pw.TextStyle(fontSize: 6.5, fontWeight: pw.FontWeight.bold),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.green50),
      cellAlignments: {
        0: pw.Alignment.center,
        5: pw.Alignment.centerRight,
        6: pw.Alignment.centerRight,
        7: pw.Alignment.centerRight,
        8: pw.Alignment.centerRight,
        9: pw.Alignment.centerRight,
      },
    );
  }

  static pw.Widget _monthlyTable(Map<String, dynamic> r) {
    final periods = (r['monthly_dynamics'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final totals = monthlyIntervalTotals(periods);
    return pw.TableHelper.fromTextArray(
      headers: ['Период', 'Стат.', 'Начисл.', 'Перер.', 'Корр.', 'Оплач.', 'Тек.сб%', 'Охв%', 'Δ долга', 'Хрон. долг, %'],
      data: [...periods.map((p) {
        final charged = (p['total_charged'] as num?)?.toDouble() ?? 0;
        final recalc = (p['total_recalc'] as num?)?.toDouble() ?? 0;
        final balAdj = (p['balance_adjustment'] as num?)?.toDouble() ?? 0;
        final paid = (p['total_paid'] as num?)?.toDouble() ?? 0;
        final coll = monthlyRates(p).collection;
        final payers = (p['payers_share'] as num?)?.toDouble() ?? 0;
        final delta = (p['debt_delta'] as num?)?.toDouble() ?? 0;
        final chron = (p['chronic_debt_share'] as num?)?.toDouble() ?? 0;
        return [
          p['period_label'] ?? p['period'] ?? '',
          p['is_open_period'] == true ? 'Откр.' : 'Закр.',
          _m(charged),
          _m(recalc),
          _m(balAdj),
          _m(paid),
          '${coll.toStringAsFixed(1)}%',
          '${payers.toStringAsFixed(1)}%',
          _signedM(delta),
          '${chron.toStringAsFixed(1)}%',
        ];
      }),
      if (totals != null)
        [
          'Итого', '', _m(totals['total_charged']), _m(totals['total_recalc']),
          _m(totals['balance_adjustment']), _m(totals['total_paid']),
          totals['collection_current'] == null ? '' : '${totals['collection_current'].toStringAsFixed(1)}%',
          '', _signedM(totals['debt_delta']), '',
        ],
      ],
      cellStyle: const pw.TextStyle(fontSize: 6.5),
      headerStyle: pw.TextStyle(fontSize: 6.5, fontWeight: pw.FontWeight.bold),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.cyan50),
      cellAlignments: {
        2: pw.Alignment.centerRight,
        3: pw.Alignment.centerRight,
        4: pw.Alignment.centerRight,
        5: pw.Alignment.centerRight,
        6: pw.Alignment.centerRight,
        7: pw.Alignment.centerRight,
        8: pw.Alignment.centerRight,
        9: pw.Alignment.centerRight,
      },
    );
  }

  static pw.Widget _servicesTable(Map<String, dynamic> r) {
    final services = (r['by_services'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    return pw.TableHelper.fromTextArray(
      headers: ['Услуга', 'Начислено', 'Перерасчёт', 'Корр.', 'Оплачено', 'Сальдо', 'Δ долга', 'Тек.сб%'],
      data: services.map((s) {
        final coll = (s['collection_current'] as num?)?.toDouble() ?? 0;
        return [
          s['label'] ?? '',
          _m(s['charged'] as num?),
          _m(s['recalc'] as num?),
          _m(s['balance_adjustment'] as num?),
          _m(s['paid'] as num?),
          _m(s['debt'] as num?),
          _signedM(s['debt_delta'] as num?),
          '${coll.toStringAsFixed(1)}%',
        ];
      }).toList(),
      cellStyle: const pw.TextStyle(fontSize: 7),
      headerStyle: pw.TextStyle(fontSize: 7, fontWeight: pw.FontWeight.bold),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.amber50),
      cellAlignments: {
        1: pw.Alignment.centerRight,
        2: pw.Alignment.centerRight,
        3: pw.Alignment.centerRight,
        4: pw.Alignment.centerRight,
        5: pw.Alignment.centerRight,
        6: pw.Alignment.centerRight,
        7: pw.Alignment.centerRight,
      },
    );
  }

  static pw.Widget _overpaymentsTable(Map<String, dynamic> r) {
    final items = (r['overpayments'] as List?) ?? [];
    return pw.TableHelper.fromTextArray(
      headers: ['#', 'ФИО', 'Дом', 'Адрес', 'ЛС', 'Переплата'],
      data: items.asMap().entries.map((e) {
        final d = e.value as Map<String, dynamic>;
        final debt = (d['total_debt_end'] as num?)?.toDouble() ?? 0;
        return ['${e.key + 1}', d['fio'] ?? '', d['location_name'] ?? '', d['address'] ?? '',
          d['account_number'] ?? '', _m(debt.abs())];
      }).toList(),
      cellStyle: const pw.TextStyle(fontSize: 8),
      headerStyle: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.teal50),
      cellAlignments: {0: pw.Alignment.center, 5: pw.Alignment.centerRight},
    );
  }

  static pw.Widget _bestPayersTable(Map<String, dynamic> r) {
    final items = (r['best_payers'] as List?) ?? [];
    return pw.TableHelper.fromTextArray(
      headers: ['#', 'ФИО', 'Дом', 'ЛС', 'Всего опл.', 'Месяцев', 'Регулярн.'],
      data: items.asMap().entries.map((e) {
        final d = e.value as Map<String, dynamic>;
        final paid = (d['total_paid_all_time'] as num?)?.toDouble() ??
            (d['total_paid'] as num?)?.toDouble() ?? 0;
        final pct = (d['regularity_pct'] as num?)?.toDouble() ??
            (d['_pay_percent'] as num?)?.toDouble() ?? 0;
        final pm = (d['paid_months'] as num?)?.toInt() ?? 0;
        final tm = (d['total_months'] as num?)?.toInt() ?? 0;
        return [
          '${e.key + 1}',
          d['fio'] ?? '',
          d['location_name'] ?? '',
          d['account_number'] ?? '',
          _m(paid),
          tm > 0 ? '$pm/$tm' : '—',
          '${pct.toStringAsFixed(1)}%',
        ];
      }).toList(),
      cellStyle: const pw.TextStyle(fontSize: 7),
      headerStyle: pw.TextStyle(fontSize: 7, fontWeight: pw.FontWeight.bold),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.purple50),
      cellAlignments: {0: pw.Alignment.center, 4: pw.Alignment.centerRight, 5: pw.Alignment.center, 6: pw.Alignment.centerRight},
    );
  }

  static pw.Widget _trendTable(Map<String, dynamic> r) {
    final items = (r['payment_trend'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    return pw.TableHelper.fromTextArray(
      headers: ['Период', 'Тек. сбор %', 'Сдвиг п.п.', 'Охват ЛС %', 'Δ долга, ₽'],
      data: items.map((t) {
        final coll = (t['collection'] as num?)?.toDouble() ?? 0;
        final delta = (t['delta'] as num?)?.toDouble() ?? 0;
        final payers = (t['payers_share'] as num?)?.toDouble() ?? 0;
        final debtDelta = (t['debt_delta'] as num?)?.toDouble() ?? 0;
        return [
          t['period_label'] ?? '',
          '${coll.toStringAsFixed(1)}%',
          '${delta >= 0 ? "+" : ""}${delta.toStringAsFixed(1)}',
          '${payers.toStringAsFixed(1)}%',
          _signedM(debtDelta),
        ];
      }).toList(),
      cellStyle: const pw.TextStyle(fontSize: 8),
      headerStyle: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.indigo50),
      cellAlignments: {
        1: pw.Alignment.centerRight,
        2: pw.Alignment.centerRight,
        3: pw.Alignment.centerRight,
        4: pw.Alignment.centerRight,
      },
    );
  }

  static pw.Widget _recalcTable(Map<String, dynamic> r) {
    final items = (r['recalc_analysis'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    return pw.TableHelper.fromTextArray(
      headers: ['Услуга', 'Начислено', 'Перерасчёт', '% от начисл.', 'Аномалия'],
      data: items.map((s) {
        final charged = (s['charged'] as num?)?.toDouble() ?? 0;
        final recalc = (s['recalc'] as num?)?.toDouble() ?? 0;
        final ratio = (s['recalc_ratio'] as num?)?.toDouble() ?? 0;
        return [s['label'] ?? '', _m(charged), _m(recalc),
          '${ratio.toStringAsFixed(1)}%', s['is_anomaly'] == true ? 'ДА' : 'нет'];
      }).toList(),
      cellStyle: const pw.TextStyle(fontSize: 8),
      headerStyle: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.deepOrange50),
    );
  }

  static pw.Widget _debtAgingTable(Map<String, dynamic> r) {
    final raw = r['debt_aging'];
    final List<Map<String, dynamic>> groups;
    final List<Map<String, dynamic>> segments;
    final notes = <String>[];
    if (raw is Map) {
      groups = ((raw['aging_groups'] as List?) ?? const [])
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
      segments = ((raw['discipline_segments'] as List?) ?? const [])
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
      final pareto = (raw['pareto'] as Map?)?.cast<String, dynamic>() ?? {};
      notes.add(
        'Должников: ${raw['total_debtors'] ?? 0}   Валовой долг: ${_m(raw['gross_debt'] as num?)} ₽   '
        'Хронический долг · ${raw['chronic_debtors_count'] ?? 0} ЛС (${raw['chronic_debt_share'] ?? 0}% долга)   '
        'Топ-10%: ${pareto['top10_share_pct'] ?? 0}%',
      );
      if (raw['is_open_period'] == true) {
        notes.add(
          'Открытый период: просрочено ${_m(raw['overdue_debt_total'] as num?)} ₽   '
          'Текущее начисление: ${_m(raw['current_accrual_due_total'] as num?)} ₽',
        );
      }
      final courtCnt = (raw['court_ready_count'] as num?)?.toInt() ?? 0;
      final sidCnt = (raw['sid_over_36m_count'] as num?)?.toInt() ?? 0;
      final tokenCnt = (raw['token_payers_count'] as num?)?.toInt() ?? 0;
      if (courtCnt > 0 || sidCnt > 0 || tokenCnt > 0) {
        notes.add(
          'Судебный приказ: $courtCnt ЛС (${_m(raw['court_ready_sum'] as num?)} ₽)   '
          'Риск СИД (>36 мес.): $sidCnt ЛС (${_m(raw['sid_over_36m_sum'] as num?)} ₽)'
          '${tokenCnt > 0 ? '   Символ. оплаты: $tokenCnt ЛС' : ''}',
        );
      }
    } else if (raw is List) {
      groups = raw.map((e) => Map<String, dynamic>.from(e as Map)).toList();
      segments = const [];
    } else {
      groups = const [];
      segments = const [];
    }
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        for (final line in notes) ...[
          pw.Text(line, style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey700)),
          pw.SizedBox(height: 3),
        ],
        pw.TableHelper.fromTextArray(
          headers: ['Срок неоплаты', 'ЛС', 'Сумма долга, ₽', 'Доля %'],
          data: groups
              .map((g) => [
                    g['label']?.toString() ?? '—',
                    '${g['count'] ?? 0}',
                    _m(g['total'] as num?),
                    '${((g['share_of_debt'] as num?)?.toDouble() ?? 0).toStringAsFixed(1)}%',
                  ])
              .toList(),
          cellStyle: const pw.TextStyle(fontSize: 8),
          headerStyle: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold),
          headerDecoration: const pw.BoxDecoration(color: PdfColors.brown50),
          cellAlignments: {
            1: pw.Alignment.centerRight,
            2: pw.Alignment.centerRight,
            3: pw.Alignment.centerRight,
          },
        ),
        if (segments.isNotEmpty) ...[
          pw.SizedBox(height: 6),
          pw.TableHelper.fromTextArray(
            headers: ['Сегмент дисциплины', 'ЛС', 'Доля ЛС %', 'Долг, ₽'],
            data: segments
                .map((s) => [
                      s['label']?.toString() ?? '—',
                      '${s['count'] ?? 0}',
                      '${((s['share_of_accounts'] as num?)?.toDouble() ?? 0).toStringAsFixed(1)}%',
                      _m(s['debt'] as num?),
                    ])
                .toList(),
            cellStyle: const pw.TextStyle(fontSize: 7.5),
            headerStyle: pw.TextStyle(fontSize: 7.5, fontWeight: pw.FontWeight.bold),
            headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
            cellAlignments: {
              1: pw.Alignment.centerRight,
              2: pw.Alignment.centerRight,
              3: pw.Alignment.centerRight,
            },
          ),
        ],
      ],
    );
  }

  static List<pw.Widget> _cashierShiftTable(Map<String, dynamic> r) {
    final d = (r['cashier_shift'] as Map?)?.cast<String, dynamic>() ?? {};
    final cashiers = (d['by_cashier'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final services = (d['by_service'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final days = (d['by_day'] as List? ?? const []).cast<Map>();
    return [
      pw.TableHelper.fromTextArray(
        headers: ['Дата', 'Касса, ₽', 'Чеков', 'ЛС', 'Средний, ₽', 'Отмен', 'XLS, ₽'],
        data: [
          for (final row in [d, ...days]) [
            row['date']?.toString() ?? (identical(row, d) ? 'За период' : 'Без даты'),
            _m(row['total'] as num?),
            '${row['operations'] ?? 0}',
            '${row['accounts'] ?? 0}',
            _m(row['average'] as num?),
            '${row['undone'] ?? 0}',
            '${_m(row['xls_registry_total'] as num?)} (${row['xls_registry_count'] ?? 0})',
          ],
        ],
        cellStyle: const pw.TextStyle(fontSize: 7.5),
        headerStyle: pw.TextStyle(fontSize: 7.5, fontWeight: pw.FontWeight.bold),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.green50),
      ),
      if (services.isNotEmpty) ...[
        pw.SizedBox(height: 6),
        pw.TableHelper.fromTextArray(
          headers: ['Услуга (смена)', 'Принято, ₽', 'Операций'],
          data: services.map((s) => [
            s['label']?.toString() ?? '—',
            _m(s['amount'] as num?),
            '${s['count'] ?? 0}',
          ]).toList(),
          cellStyle: const pw.TextStyle(fontSize: 7.5),
          headerStyle: pw.TextStyle(fontSize: 7.5, fontWeight: pw.FontWeight.bold),
          headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
        ),
      ],
      if (cashiers.isNotEmpty) ...[
        pw.SizedBox(height: 6),
        pw.TableHelper.fromTextArray(
          headers: ['Кассир', 'Принято, ₽', 'Операций', 'Отмен'],
          data: cashiers.map((c) => [
            c['cashier']?.toString() ?? '—',
            _m(c['amount'] as num?),
            '${c['count'] ?? 0}',
            '${c['undone'] ?? 0}',
          ]).toList(),
          cellStyle: const pw.TextStyle(fontSize: 7.5),
          headerStyle: pw.TextStyle(fontSize: 7.5, fontWeight: pw.FontWeight.bold),
          headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
        ),
      ],
    ];
  }

  static pw.Widget _paymentStructureTable(Map<String, dynamic> r) {
    final d = (r['payment_structure'] as Map?)?.cast<String, dynamic>() ?? {};
    final buckets = (d['buckets'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final srcLabel = _sourceCaption(d['source']?.toString());
    final byCh = d['by_channel'] as Map?;
    final chCash = byCh?['cashier'] as Map?;
    final chXls = byCh?['xls_registry'] as Map?;
    final subtitleParts = <String>[
      'Источник: $srcLabel',
      if (chCash != null) 'Касса: ${_m(chCash['amount'] as num?)} ₽ (${chCash['count'] ?? 0})',
      if (chXls != null) 'XLS/банк: ${_m(chXls['amount'] as num?)} ₽ (${chXls['count'] ?? 0})',
    ];
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(subtitleParts.join('   '), style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey700)),
        pw.SizedBox(height: 4),
        pw.TableHelper.fromTextArray(
          headers: ['Назначение', 'Сумма, ₽', 'Доля, %', 'Платежей'],
          data: buckets.map((b) => [
            b['label']?.toString() ?? '—',
            _m(b['amount'] as num?),
            '${b['share'] ?? 0}',
            '${b['count'] ?? 0}',
          ]).toList(),
          cellStyle: const pw.TextStyle(fontSize: 8),
          headerStyle: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold),
          headerDecoration: const pw.BoxDecoration(color: PdfColors.deepPurple50),
        ),
      ],
    );
  }

  static List<pw.Widget> _paymentsRegisterTable(Map<String, dynamic> r) {
    final d = (r['payments_register'] as Map?)?.cast<String, dynamic>() ?? {};
    final rows = (d['rows'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final srcLabel = _sourceCaption(d['source']?.toString());
    final byCh = d['by_channel'] as Map?;
    final chCash = byCh?['cashier'] as Map?;
    final chXls = byCh?['xls_registry'] as Map?;
    final meta = <String>[
      'Источник: $srcLabel',
      'Платежей: ${d['count'] ?? rows.length}',
      'Итого: ${_m(d['total'] as num?)} ₽',
      if (chCash != null) 'Касса: ${_m(chCash['amount'] as num?)} ₽ (${chCash['count'] ?? 0})',
      if (chXls != null) 'XLS/банк: ${_m(chXls['amount'] as num?)} ₽ (${chXls['count'] ?? 0})',
    ];
    return [
      pw.Text(meta.join('   '), style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey700)),
      pw.SizedBox(height: 4),
      pw.TableHelper.fromTextArray(
        headers: ['Дата оплаты', 'Время записи', 'Канал', 'ЛС', 'Плательщик', 'Услуга', 'Период', 'Сумма, ₽', 'Кассир / Источник'],
        data: rows.map((x) => [
          x['date']?.toString() ?? '—',
          paymentRegisterWhen(x, includeDate: false),
          x['channel_label']?.toString() ?? 'Касса',
          x['account_number']?.toString() ?? '—',
          x['fio']?.toString() ?? '—',
          x['service']?.toString() ?? '—',
          paymentPeriodLabel(x),
          _m(x['amount'] as num?),
          x['cashier']?.toString() ?? '—',
        ]).toList(),
        cellStyle: const pw.TextStyle(fontSize: 6.5),
        headerStyle: pw.TextStyle(fontSize: 6.5, fontWeight: pw.FontWeight.bold),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.teal50),
      ),
    ];
  }

  static pw.Widget _cashierPerformanceTable(Map<String, dynamic> r) {
    final rows = (r['cashier_performance'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    return pw.TableHelper.fromTextArray(
      headers: ['Кассир', 'Принято, ₽', 'Операций', 'ЛС', 'Средний, ₽', 'Отмен'],
      data: rows.map((x) => [
        x['cashier']?.toString() ?? '—',
        _m(x['amount'] as num?),
        '${x['count'] ?? 0}',
        '${x['accounts'] ?? 0}',
        _m(x['average'] as num?),
        '${x['undone'] ?? 0}',
      ]).toList(),
      cellStyle: const pw.TextStyle(fontSize: 8),
      headerStyle: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.indigo50),
    );
  }

  static pw.Widget _debtDistributionTable(Map<String, dynamic> r) {
    final d = (r['debt_distribution'] as Map?)?.cast<String, dynamic>() ?? {};
    final groups = (d['groups'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final total = (d['total_debt'] as num?)?.toDouble() ?? 0;
    final zeroCnt = (d['zero_balance_count'] as num?)?.toInt();
    final overCnt = (d['overpaid_count'] as num?)?.toInt();
    final overTot = (d['overpaid_total'] as num?)?.toDouble() ?? 0;
    final extraSummary = (zeroCnt != null || overCnt != null)
        ? 'Нулевой баланс: ${zeroCnt ?? 0} ЛС   Переплаты: ${overCnt ?? 0} ЛС (${_m(overTot)} ₽)'
        : 'Без долга: ${d['no_debt_count'] ?? 0}';
    return pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      pw.Text(
        'Должников: ${d['total_debtors'] ?? 0}   Долг: ${_m(total)} ₽   '
        '$extraSummary   Охват: ${d['scope'] ?? 'вся база'}',
        style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey700),
      ),
      pw.SizedBox(height: 4),
      pw.TableHelper.fromTextArray(
        headers: ['Группа долга', 'Лицевых счетов', 'Сумма, ₽', 'Доля, %'],
        data: groups.map((g) {
          final sum = (g['total'] as num?)?.toDouble() ?? 0;
          return [
            g['label']?.toString() ?? '—',
            '${g['count'] ?? 0}',
            _m(sum),
            total > 0 ? (sum / total * 100).toStringAsFixed(1) : '0.0',
          ];
        }).toList(),
        cellStyle: const pw.TextStyle(fontSize: 8),
        headerStyle: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.red50),
      ),
    ]);
  }

  static pw.Widget _locationComparisonTable(Map<String, dynamic> r) {
    final items = (r['location_comparison'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    return pw.TableHelper.fromTextArray(
      headers: ['Дом', 'ЛС', 'Тек.сбор%', 'Охват%', 'Ср. долг, ₽', 'Долж.%', 'Хрон. долг, %'],
      data: items.map((h) {
        final coll = (h['collection'] as num?)?.toDouble() ?? 0;
        final payers = (h['payers_share'] as num?)?.toDouble() ?? 0;
        final avgDebt = (h['avg_debt'] as num?)?.toDouble() ?? 0;
        final debtorsPct = (h['debtors_pct'] as num?)?.toDouble() ?? 0;
        final chronPct = (h['chronic_debt_share'] as num?)?.toDouble() ?? 0;
        return [
          h['name'] ?? '',
          '${h['count']}',
          '${coll.toStringAsFixed(1)}%',
          '${payers.toStringAsFixed(1)}%',
          _m(avgDebt),
          '${debtorsPct.toStringAsFixed(1)}%',
          '${chronPct.toStringAsFixed(1)}%',
        ];
      }).toList(),
      cellStyle: const pw.TextStyle(fontSize: 7.5),
      headerStyle: pw.TextStyle(fontSize: 7.5, fontWeight: pw.FontWeight.bold),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.blueGrey50),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════
  // CSV (UTF-8 BOM + _csvRow escaping across ALL 18 sections)
  // ═══════════════════════════════════════════════════════════════════════

  /// Генерирует CSV в байтах (работает на Web, Desktop и Mobile).
  static Future<Uint8List> exportCsvBytes({
    required Map<String, dynamic> reportResult,
    required String periodLabel,
    required String locationName,
    Set<String>? selectedSections,
  }) async {
    final buf = StringBuffer();
    buf.writeln(_csvRow(['Аналитический отчёт TeploService']));
    buf.writeln(_csvRow(['Период', periodLabel]));
    buf.writeln(_csvRow(['Объект', locationName]));
    buf.writeln();

    final r = reportResult;

    for (final key in selectedSections ?? r.keys) {
      if (!r.containsKey(key)) continue;
      switch (key) {
        case 'summary':
          final data = (r['summary'] as Map?)?.cast<String, dynamic>() ?? {};
          final uniqueAcc = data['unique_accounts'] ?? data['count'] ?? 0;
          buf.writeln(_csvCell('=== ОБЩАЯ СВОДКА ==='));
          buf.writeln(_csvRow(['Показатель', 'Значение']));
          buf.writeln(_csvRow(['Уникальных ЛС', uniqueAcc]));
          buf.writeln(_csvRow(['Открытый период', data['is_open_period'] == true ? 'ДА' : 'нет']));
          buf.writeln(_csvRow(['Сальдо на начало', (data['debt_start'] as num?)?.toDouble() ?? 0]));
          buf.writeln(_csvRow(['Начислено', (data['total_charged'] as num?)?.toDouble() ?? (data['charged'] as num?)?.toDouble() ?? 0]));
          buf.writeln(_csvRow(['Перерасчёт', (data['total_recalc'] as num?)?.toDouble() ?? (data['recalc'] as num?)?.toDouble() ?? 0]));
          if (((data['balance_adjustment'] as num?)?.toDouble() ?? 0).abs() > 0.005 ||
              ((data['accounts_with_adjustment_count'] as num?)?.toInt() ?? 0) > 0) {
            buf.writeln(_csvRow(['Корр. сальдо', data['balance_adjustment'] ?? 0]));
            buf.writeln(_csvRow(['ЛС с корр. сальдо', data['accounts_with_adjustment_count'] ?? 0]));
          }
          buf.writeln(_csvRow(['Оплачено', (data['total_paid'] as num?)?.toDouble() ?? (data['paid'] as num?)?.toDouble() ?? 0]));
          buf.writeln(_csvRow(['Сальдо на конец', (data['total_debt'] as num?)?.toDouble() ?? (data['debt_end'] as num?)?.toDouble() ?? 0]));
          buf.writeln(_csvRow(['Валовой долг', (data['gross_debt'] as num?)?.toDouble() ?? 0]));
          buf.writeln(_csvRow(['Просроченный долг', (data['overdue_debt'] as num?)?.toDouble() ?? 0]));
          buf.writeln(_csvRow(['Текущее начисление к оплате', (data['current_accrual_due'] as num?)?.toDouble() ?? 0]));
          buf.writeln(_csvRow(['Авансы (переплаты)', (data['total_overpayment'] as num?)?.toDouble() ?? 0]));
          buf.writeln(_csvRow(['Изменение долга', (data['debt_delta'] as num?)?.toDouble() ?? 0]));
          buf.writeln(_csvRow(['Текущая собираемость %', (data['collection_current'] as num?)?.toDouble() ?? 0]));
          buf.writeln(_csvRow(['Охват плательщиков %', (data['payers_share'] as num?)?.toDouble() ?? 0]));
          buf.writeln(_csvRow(['Поступления / Начисления %', (data['cashflow_ratio'] as num?)?.toDouble() ?? 0]));
          buf.writeln(_csvRow(['Должников', data['debtors_count'] ?? 0]));
          buf.writeln(_csvRow(['ЛС с хроническим долгом', data['chronic_debtors_count'] ?? 0]));
          buf.writeln(_csvRow(['Хронический долг', (data['chronic_debt_sum'] as num?)?.toDouble() ?? 0]));
          if (((data['court_ready_count'] as num?)?.toInt() ?? 0) > 0) {
            buf.writeln(_csvRow(['Готово на суд. приказ (ЛС)', data['court_ready_count']]));
            buf.writeln(_csvRow(['Сумма на суд. приказ', data['court_ready_sum'] ?? 0]));
          }
          if (((data['sid_over_36m_count'] as num?)?.toInt() ?? 0) > 0) {
            buf.writeln(_csvRow(['Риск СИД >36 мес. (ЛС)', data['sid_over_36m_count']]));
            buf.writeln(_csvRow(['Сумма риска СИД >36 мес.', data['sid_over_36m_sum'] ?? 0]));
          }
          final chRec = data['channels_reconciliation'];
          if (chRec is Map) {
            buf.writeln(_csvRow(['Канал: Поступило в ПД всего', chRec['pd_total_paid'] ?? data['paid'] ?? 0]));
            buf.writeln(_csvRow(['Канал: Касса', chRec['cashier_total'] ?? 0]));
            buf.writeln(_csvRow(['Канал: Реестры XLS/банк', chRec['xls_registry_total'] ?? 0]));
            if (chRec.containsKey('manual_corrections_total')) {
              buf.writeln(_csvRow(['Канал: Ручные правки', chRec['manual_corrections_total'] ?? 0]));
            }
            buf.writeln(_csvRow(['Канал: Нераспределено', chRec['unattributed_diff'] ?? 0]));
          }
          buf.writeln();

        case 'collection_summary':
          final d = (r['collection_summary'] as Map?)?.cast<String, dynamic>() ?? {};
          buf.writeln(_csvCell('=== СОБИРАЕМОСТЬ (ДЕТАЛЬНО) ==='));
          buf.writeln(_csvRow(['Показатель', 'Значение']));
          buf.writeln(_csvRow(['Уникальных ЛС', d['unique_accounts'] ?? 0]));
          buf.writeln(_csvRow(['Открытый период', d['is_open_period'] == true ? 'ДА' : 'нет']));
          buf.writeln(_csvRow(['Сальдо на начало', d['debt_start'] ?? 0]));
          buf.writeln(_csvRow(['Начислено', d['charged'] ?? d['total_charged'] ?? 0]));
          buf.writeln(_csvRow(['Перерасчёт', d['recalc'] ?? d['total_recalc'] ?? 0]));
          buf.writeln(_csvRow(['Оплачено', d['paid'] ?? d['total_paid'] ?? 0]));
          buf.writeln(_csvRow(['Текущая собираемость %', d['collection_current'] ?? 0]));
          buf.writeln(_csvRow(['Охват плательщиков %', d['payers_share'] ?? 0]));
          buf.writeln(_csvRow(['Поступления / Начисления %', d['cashflow_ratio'] ?? d['collection_total'] ?? 0]));
          buf.writeln(_csvRow(['Текущие начисления (оплачено)', d['paid_current'] ?? 0]));
          buf.writeln(_csvRow(['Погашение старых долгов', d['paid_old_debt'] ?? d['paid_debt'] ?? 0]));
          buf.writeln(_csvRow(['Авансы вперёд', d['paid_advance'] ?? 0]));
          buf.writeln(_csvRow(['Валовой долг', d['gross_debt'] ?? d['debt_end'] ?? 0]));
          buf.writeln(_csvRow(['Просроченный долг', d['overdue_debt'] ?? 0]));
          buf.writeln(_csvRow(['Текущее начисление к оплате', d['current_accrual_due'] ?? 0]));
          if (((d['balance_adjustment'] as num?)?.toDouble() ?? 0).abs() > 0.005 ||
              ((d['accounts_with_adjustment_count'] as num?)?.toInt() ?? 0) > 0) {
            buf.writeln(_csvRow(['Корр. сальдо', d['balance_adjustment'] ?? 0]));
            if (((d['accounts_with_adjustment_count'] as num?)?.toInt() ?? 0) > 0) {
              buf.writeln(_csvRow(['ЛС с корр. сальдо', d['accounts_with_adjustment_count']]));
            }
          }
          buf.writeln(_csvRow(['Доля хронического долга, %', d['chronic_debt_share'] ?? 0]));
          if (((d['court_ready_count'] as num?)?.toInt() ?? 0) > 0) {
            buf.writeln(_csvRow(['Готово на суд. приказ (ЛС)', d['court_ready_count']]));
            buf.writeln(_csvRow(['Сумма на суд. приказ', d['court_ready_sum'] ?? 0]));
          }
          if (((d['sid_over_36m_count'] as num?)?.toInt() ?? 0) > 0) {
            buf.writeln(_csvRow(['Риск СИД >36 мес. (ЛС)', d['sid_over_36m_count']]));
            buf.writeln(_csvRow(['Сумма риска СИД >36 мес.', d['sid_over_36m_sum'] ?? 0]));
          }
          final chRec = d['channels_reconciliation'];
          if (chRec is Map) {
            buf.writeln(_csvRow(['Канал: Поступило в ПД всего', chRec['pd_total_paid'] ?? d['paid'] ?? 0]));
            buf.writeln(_csvRow(['Канал: Касса', chRec['cashier_total'] ?? 0]));
            buf.writeln(_csvRow(['Канал: Реестры XLS/банк', chRec['xls_registry_total'] ?? 0]));
            if (chRec.containsKey('manual_corrections_total')) {
              buf.writeln(_csvRow(['Канал: Ручные правки', chRec['manual_corrections_total'] ?? 0]));
            }
            buf.writeln(_csvRow(['Канал: Нераспределено', chRec['unattributed_diff'] ?? 0]));
          }
          buf.writeln();

        case 'top_houses':
          final houses = (r['top_houses'] as List?)?.cast<Map<String, dynamic>>() ?? [];
          buf.writeln(_csvCell('=== ТОП ДОМОВ ==='));
          buf.writeln(_csvRow(['#', 'Дом', 'ЛС', 'Начислено', 'Оплачено', 'Корр. сальдо', 'Тек. сбор %', 'Охват %', 'Доля хронического долга, %', 'Суд ЛС', 'Риск СИД', 'Валовой долг']));
          for (var i = 0; i < houses.length; i++) {
            final h = houses[i];
            buf.writeln(_csvRow([
              i + 1,
              h['name'],
              h['unique_accounts'] ?? h['count'],
              h['total_charged'],
              h['total_paid'],
              h['balance_adjustment'] ?? 0,
              h['collection_current'] ?? 0,
              h['payers_share'] ?? 0,
              h['chronic_debt_share'] ?? 0,
              h['court_ready_count'] ?? 0,
              h['sid_over_36m_sum'] ?? 0,
              h['gross_debt'] ?? h['total_debt'],
            ]));
          }
          buf.writeln();

        case 'top_debtors':
          final items = (r['top_debtors'] as List?) ?? [];
          buf.writeln(_csvCell('=== ТОП ДОЛЖНИКОВ ==='));
          buf.writeln(_csvRow(['#', 'ФИО', 'Адрес', 'ЛС', 'Долг с', 'Давность (мес.)', 'Никогда', 'Символ. опл.', 'Посл. оплата', 'Просрочено', 'Риск СИД >36м', 'Суд. приказ', 'Долг']));
          for (var i = 0; i < items.length; i++) {
            final d = items[i] as Map<String, dynamic>;
            buf.writeln(_csvRow([
              i + 1,
              d['fio'],
              d['address'],
              d['account_number'],
              d['oldest_unpaid_label'] ?? '—',
              d['oldest_debt_age_months'] ?? d['unpaid_streak'] ?? 0,
              d['never_paid'] == true ? 'ДА' : 'нет',
              d['token_payment'] == true ? 'ДА' : 'нет',
              d['last_paid_label'] ?? '',
              d['overdue_debt'] ?? d['total_debt_end'] ?? 0,
              d['sid_over_36m_debt'] ?? 0,
              d['court_order_ready'] == true ? 'ДА' : 'нет',
              d['total_debt_end'],
            ]));
          }
          buf.writeln();

        case 'last_payments':
          final items = (r['last_payments'] as List?) ?? [];
          buf.writeln(_csvCell('=== КРУПНЕЙШИЕ ОПЛАТЫ ==='));
          buf.writeln(_csvRow(['#', 'ФИО', 'Дом', 'Адрес', 'ЛС', 'Период', 'Дата оплаты', 'Оплачено', 'Текущие', 'Старый долг', 'Аванс', 'Долг/Переплата']));
          for (var i = 0; i < items.length; i++) {
            final d = items[i] as Map<String, dynamic>;
            final paid = (d['total_paid'] as num?)?.toDouble() ?? 0;
            final debt = (d['total_debt_end'] as num?)?.toDouble() ?? 0;
            final isOverpaid = debt < -0.005;
            final debtStr = isOverpaid ? 'Аванс ${debt.abs().toStringAsFixed(2)}' : _csvNumber(debt);
            buf.writeln(_csvRow([
              i + 1,
              d['fio'],
              d['location_name'] ?? '',
              d['address'] ?? '',
              d['account_number'],
              d['period_date'] ?? '',
              d['payment_date'] ?? '',
              _csvNumber(paid),
              _csvNumber(d['paid_current'] as num?),
              _csvNumber(d['paid_old_debt'] as num?),
              _csvNumber(d['paid_advance'] as num?),
              debtStr,
            ]));
          }
          buf.writeln();

        case 'monthly_dynamics':
          final periods = (r['monthly_dynamics'] as List?)?.cast<Map<String, dynamic>>() ?? [];
          buf.writeln(_csvCell('=== ПОМЕСЯЧНАЯ ДИНАМИКА ==='));
          buf.writeln(_csvRow(['Период', 'Статус', 'ЛС', 'Начало', 'Начислено', 'Перерасчёт', 'Корр. сальдо', 'Оплачено', 'Конец', 'Текущие', 'Старые долги', 'Авансы', 'Тек. сбор %', 'Охват %', 'Приток/Нач %', 'Δ долга', 'Доля хронического долга, %']));
          for (final p in periods) {
            buf.writeln(_csvRow([
              p['period_label'] ?? p['period'],
              p['is_open_period'] == true ? 'Открыт' : 'Закрыт',
              p['count'],
              p['total_debt_start'] ?? 0,
              p['total_charged'] ?? 0,
              p['total_recalc'] ?? 0,
              p['balance_adjustment'] ?? 0,
              p['total_paid'] ?? 0,
              p['total_debt'] ?? 0,
              p['paid_current'] ?? 0,
              p['paid_old_debt'] ?? 0,
              p['paid_advance'] ?? 0,
              _csvNumber(monthlyRates(p).collection, 1),
              p['payers_share'] ?? 0,
              _csvNumber(monthlyRates(p).cashflow, 1),
              p['debt_delta'] ?? 0,
              p['chronic_debt_share'] ?? 0,
            ]));
          }
          final totals = monthlyIntervalTotals(periods);
          if (totals != null) {
            buf.writeln(_csvRow([
              'Итого', '', '',
              for (final key in ['total_debt_start', 'total_charged', 'total_recalc',
                'balance_adjustment', 'total_paid', 'total_debt_end', 'paid_current',
                'paid_old_debt', 'paid_advance'])
                _csvNumber(totals[key]),
              if (totals['collection_current'] != null) _csvNumber(totals['collection_current'], 1) else '',
              '',
              if (totals['cashflow_ratio'] != null) _csvNumber(totals['cashflow_ratio'], 1) else '',
              _csvNumber(totals['debt_delta']), '',
            ]));
          }
          buf.writeln();

        case 'by_services':
          final svcs = (r['by_services'] as List?)?.cast<Map<String, dynamic>>() ?? [];
          buf.writeln(_csvCell('=== ПО УСЛУГАМ ==='));
          buf.writeln(_csvRow(['Услуга', 'Начало', 'Начислено', 'Перерасчёт', 'Корр. сальдо', 'Оплачено', 'Тек. сбор %', 'Сальдо', 'Δ долга']));
          for (final s in svcs) {
            buf.writeln(_csvRow([
              s['label'],
              s['debt_start'] ?? 0,
              s['charged'] ?? 0,
              s['recalc'] ?? 0,
              s['balance_adjustment'] ?? 0,
              s['paid'] ?? 0,
              s['collection_current'] ?? 0,
              s['debt'] ?? 0,
              s['debt_delta'] ?? 0,
            ]));
          }
          buf.writeln();

        case 'overpayments':
          final items = (r['overpayments'] as List?) ?? [];
          buf.writeln(_csvCell('=== ПЕРЕПЛАТЫ (АВАНСЫ) ==='));
          buf.writeln(_csvRow(['#', 'ФИО', 'Дом', 'Адрес', 'ЛС', 'Переплата']));
          for (var i = 0; i < items.length; i++) {
            final d = items[i] as Map<String, dynamic>;
            final debt = (d['total_debt_end'] as num?)?.toDouble() ?? 0;
            buf.writeln(_csvRow([
              i + 1,
              d['fio'],
              d['location_name'] ?? '',
              d['address'] ?? '',
              d['account_number'],
              debt.abs().toStringAsFixed(2),
            ]));
          }
          buf.writeln();

        case 'best_payers':
          final items = (r['best_payers'] as List?) ?? [];
          buf.writeln(_csvCell('=== ЛУЧШИЕ ПЛАТЕЛЬЩИКИ ==='));
          buf.writeln(_csvRow(['#', 'ФИО', 'Дом', 'Адрес', 'ЛС', 'Всего оплачено', 'Оплачено мес.', 'Всего мес.', 'Регулярность %']));
          for (var i = 0; i < items.length; i++) {
            final d = items[i] as Map<String, dynamic>;
            buf.writeln(_csvRow([
              i + 1,
              d['fio'],
              d['location_name'] ?? '',
              d['address'] ?? '',
              d['account_number'],
              _csvNumber((d['total_paid_all_time'] ?? d['total_paid']) as num?),
              d['paid_months'] ?? 0,
              d['total_months'] ?? 0,
              ((d['regularity_pct'] ?? d['_pay_percent']) as num?)?.toDouble().toStringAsFixed(1) ?? '0.0',
            ]));
          }
          buf.writeln();

        case 'payment_trend':
          final items = (r['payment_trend'] as List?)?.cast<Map<String, dynamic>>() ?? [];
          buf.writeln(_csvCell('=== ТРЕНД СОБИРАЕМОСТИ И ДОЛГА ==='));
          buf.writeln(_csvRow(['Период', 'Тек. сбор %', 'Сдвиг п.п.', 'Охват ЛС %', 'Δ долга']));
          for (final t in items) {
            buf.writeln(_csvRow([
              t['period_label'],
              _csvNumber(t['collection'] as num?, 1),
              _csvNumber(t['delta'] as num?, 1),
              _csvNumber(t['payers_share'] as num?, 1),
              _csvNumber(t['debt_delta'] as num?, 2),
            ]));
          }
          buf.writeln();

        case 'recalc_analysis':
          final items = (r['recalc_analysis'] as List?)?.cast<Map<String, dynamic>>() ?? [];
          buf.writeln(_csvCell('=== ПЕРЕРАСЧЁТЫ ==='));
          buf.writeln(_csvRow(['Услуга', 'Начислено', 'Перерасчёт', '% от начисл', 'Аномалия']));
          for (final s in items) {
            buf.writeln(_csvRow([
              s['label'],
              _csvNumber(s['charged'] as num?),
              _csvNumber(s['recalc'] as num?),
              _csvNumber(s['recalc_ratio'] as num?, 1),
              s['is_anomaly'] == true ? 'ДА' : 'нет',
            ]));
          }
          buf.writeln();

        case 'debt_aging':
          final raw = r['debt_aging'];
          final List<Map<String, dynamic>> groups = raw is Map
              ? ((raw['aging_groups'] as List?) ?? const [])
                  .map((e) => Map<String, dynamic>.from(e as Map))
                  .toList()
              : (raw is List
                  ? raw.map((e) => Map<String, dynamic>.from(e as Map)).toList()
                  : const []);
          final List<Map<String, dynamic>> segments = raw is Map
              ? ((raw['discipline_segments'] as List?) ?? const [])
                  .map((e) => Map<String, dynamic>.from(e as Map))
                  .toList()
              : const [];
          buf.writeln(_csvCell('=== СТАРЕНИЕ ДОЛГОВ ==='));
          if (raw is Map) {
            buf.writeln(_csvRow(['Готово на суд. приказ (ЛС)', raw['court_ready_count'] ?? 0, _csvNumber(raw['court_ready_sum'] as num?)]));
            buf.writeln(_csvRow(['Риск СИД >36 мес. (ЛС)', raw['sid_over_36m_count'] ?? 0, _csvNumber(raw['sid_over_36m_sum'] as num?)]));
            if (raw['is_open_period'] == true) {
              buf.writeln(_csvRow(['Просроченный долг', _csvNumber(raw['overdue_debt_total'] as num?)]));
              buf.writeln(_csvRow(['Текущее начисление', _csvNumber(raw['current_accrual_due_total'] as num?)]));
            }
            if (((raw['token_payers_count'] as num?)?.toInt() ?? 0) > 0) {
              buf.writeln(_csvRow(['Символические оплаты (ЛС)', raw['token_payers_count']]));
            }
            final pareto = raw['pareto'];
            if (pareto is Map) {
              buf.writeln(_csvRow(['Парето топ-10% (ЛС)', pareto['top10_count'] ?? 0, _csvNumber(pareto['top10_debt'] as num?), '${pareto['top10_share_pct'] ?? 0}%']));
            }
          }
          buf.writeln(_csvRow(['Срок неоплаты', 'ЛС', 'Сумма долга', 'Доля %']));
          for (final g in groups) {
            buf.writeln(_csvRow([
              g['label'],
              g['count'],
              _csvNumber(g['total'] as num?),
              _csvNumber(g['share_of_debt'] as num?, 1),
            ]));
          }
          if (segments.isNotEmpty) {
            buf.writeln(_csvRow(['Сегмент дисциплины', 'ЛС', 'Доля ЛС %', 'Долг']));
            for (final s in segments) {
              buf.writeln(_csvRow([
                s['label'],
                s['count'],
                _csvNumber(s['share_of_accounts'] as num?, 1),
                _csvNumber(s['debt'] as num?),
              ]));
            }
          }
          buf.writeln();

        case 'debt_distribution':
          final d = (r['debt_distribution'] as Map?)?.cast<String, dynamic>() ?? {};
          final groups = (d['groups'] as List?)?.cast<Map<String, dynamic>>() ?? [];
          buf.writeln(_csvCell('=== РАСПРЕДЕЛЕНИЕ ДОЛГОВ ПО СУММАМ ==='));
          buf.writeln(_csvRow(['Группа', 'ЛС', 'Сумма долга']));
          for (final g in groups) {
            buf.writeln(_csvRow([g['label'], g['count'], _csvNumber(g['total'] as num?)]));
          }
          if (d['zero_balance_count'] != null) {
            buf.writeln(_csvRow(['Нулевой баланс', d['zero_balance_count'], '0.00']));
          }
          if (d['overpaid_count'] != null) {
            buf.writeln(_csvRow(['Переплаты (авансы)', d['overpaid_count'], _csvNumber(d['overpaid_total'] as num?)]));
          }
          buf.writeln();

        case 'location_comparison':
          final items = (r['location_comparison'] as List?)?.cast<Map<String, dynamic>>() ?? [];
          buf.writeln(_csvCell('=== СРАВНЕНИЕ ДОМОВ ==='));
          buf.writeln(_csvRow(['Дом', 'ЛС', 'Тек. собираемость %', 'Охват %', 'Ср. долг', 'Должников %', 'Доля хронического долга, %']));
          for (final h in items) {
            buf.writeln(_csvRow([
              h['name'],
              h['count'],
              _csvNumber(h['collection'] as num?, 1),
              _csvNumber(h['payers_share'] as num?, 1),
              _csvNumber(h['avg_debt'] as num?, 2),
              _csvNumber(h['debtors_pct'] as num?, 1),
              _csvNumber(h['chronic_debt_share'] as num?, 1),
            ]));
          }
          buf.writeln();

        case 'cashier_shift':
          final d = (r['cashier_shift'] as Map?)?.cast<String, dynamic>() ?? {};
          buf.writeln(_csvCell('=== КАССОВАЯ СМЕНА ==='));
          buf.writeln(_csvRow(['Дата', 'Касса', 'Чеков', 'ЛС', 'Средний', 'Отмен', 'XLS', 'XLS плат.']));
          for (final row in [d, ...(d['by_day'] as List? ?? const []).cast<Map>()]) {
            buf.writeln(_csvRow([
              row['date'] ?? (identical(row, d) ? 'За период' : 'Без даты'),
              _csvNumber(row['total'] as num?),
              row['operations'] ?? 0,
              row['accounts'] ?? 0,
              _csvNumber(row['average'] as num?),
              row['undone'] ?? 0,
              _csvNumber(row['xls_registry_total'] as num?),
              row['xls_registry_count'] ?? 0,
            ]));
          }
          final services = (d['by_service'] as List?)?.cast<Map<String, dynamic>>() ?? [];
          if (services.isNotEmpty) {
            buf.writeln(_csvRow(['Услуга (смена)', 'Сумма', 'Операций']));
            for (final s in services) {
              buf.writeln(_csvRow([s['label'], _csvNumber(s['amount'] as num?), s['count'] ?? 0]));
            }
          }
          final cashiers = (d['by_cashier'] as List?)?.cast<Map<String, dynamic>>() ?? [];
          if (cashiers.isNotEmpty) {
            buf.writeln(_csvRow(['Кассир (смена)', 'Сумма', 'Операций', 'Отмен']));
            for (final c in cashiers) {
              buf.writeln(_csvRow([c['cashier'], _csvNumber(c['amount'] as num?), c['count'] ?? 0, c['undone'] ?? 0]));
            }
          }
          buf.writeln();

        case 'cashier_performance':
          final rows = (r['cashier_performance'] as List?)?.cast<Map<String, dynamic>>() ?? [];
          buf.writeln(_csvCell('=== РАБОТА КАССИРОВ ==='));
          buf.writeln(_csvRow(['Кассир', 'Принято', 'Операций', 'ЛС', 'Средний', 'Отмен']));
          for (final x in rows) {
            buf.writeln(_csvRow([
              x['cashier'],
              _csvNumber(x['amount'] as num?),
              x['count'] ?? 0,
              x['accounts'] ?? 0,
              _csvNumber(x['average'] as num?),
              x['undone'] ?? 0,
            ]));
          }
          buf.writeln();

        case 'payment_structure':
          final d = (r['payment_structure'] as Map?)?.cast<String, dynamic>() ?? {};
          final buckets = (d['buckets'] as List?)?.cast<Map<String, dynamic>>() ?? [];
          final srcLabel = _sourceCaption(d['source']?.toString());
          buf.writeln(_csvCell('=== СТРУКТУРА ПОСТУПЛЕНИЙ ($srcLabel) ==='));
          final byCh = d['by_channel'] as Map?;
          if (byCh is Map) {
            final chCash = byCh['cashier'] as Map?;
            final chXls = byCh['xls_registry'] as Map?;
            if (chCash != null) {
              buf.writeln(_csvRow(['Канал: Касса', _csvNumber(chCash['amount'] as num?), chCash['count'] ?? 0]));
            }
            if (chXls != null) {
              buf.writeln(_csvRow(['Канал: Реестр XLS/банк', _csvNumber(chXls['amount'] as num?), chXls['count'] ?? 0]));
            }
          }
          buf.writeln(_csvRow(['Назначение', 'Сумма', 'Доля %', 'Платежей']));
          for (final b in buckets) {
            buf.writeln(_csvRow([b['label'], _csvNumber(b['amount'] as num?), b['share'] ?? 0, b['count'] ?? 0]));
          }
          buf.writeln();

        case 'payments_register':
          final d = (r['payments_register'] as Map?)?.cast<String, dynamic>() ?? {};
          final rows = (d['rows'] as List?)?.cast<Map<String, dynamic>>() ?? [];
          final srcLabel = _sourceCaption(d['source']?.toString());
          buf.writeln(_csvCell('=== РЕЕСТР ПЛАТЕЖЕЙ ($srcLabel) ==='));
          buf.writeln(_csvRow(['Дата оплаты', 'Время записи', 'Канал', 'ЛС', 'Плательщик', 'Услуга', 'За период', 'Сумма', 'Кассир / Источник']));
          for (final x in rows) {
            buf.writeln(_csvRow([
              x['date'] ?? '',
              paymentRegisterWhen(x, includeDate: false),
              x['channel_label'] ?? 'Касса',
              x['account_number'] ?? '',
              x['fio'] ?? '',
              x['service'] ?? '',
              paymentPeriodLabel(x),
              _csvNumber(x['amount'] as num?),
              x['cashier'] ?? '',
            ]));
          }
          buf.writeln();

      }
    }

    // UTF-8 BOM для корректного открытия кириллицы в Excel на Windows/macOS.
    return Uint8List.fromList(<int>[0xEF, 0xBB, 0xBF, ...utf8.encode(buf.toString())]);
  }

  // Сохраняем тип чисел до сериализации. Знак минус допустим у суммы,
  // а номер ЛС, начинающийся с минуса, нужно оставить текстом.
  static (num, int) _csvNumber(num? value, [int decimals = 2]) => (value ?? 0, decimals);
  static final _formulaPrefix = RegExp(r'^[=+@-]');

  /// Экранирует строку для CSV с разделителем `;`.
  static String _csvCell(dynamic v) {
    if (v case (num value, int decimals)) return value.toStringAsFixed(decimals);
    var s = (v ?? '').toString();
    if (v is String && _formulaPrefix.hasMatch(s.trimLeft())) {
      s = "'$s";
    }
    if (s.contains(';') || s.contains('"') || s.contains('\n') || s.contains('\r')) {
      return '"${s.replaceAll('"', '""')}"';
    }
    return s;
  }

  static String _csvRow(List<dynamic> cells) => cells.map(_csvCell).join(';');

  /// Генерирует CSV-файл и возвращает путь к нему.
  static Future<File> exportCsv({
    required Map<String, dynamic> reportResult,
    required String periodLabel,
    required String locationName,
    Set<String>? selectedSections,
  }) async {
    final bytes = await exportCsvBytes(
      reportResult: reportResult,
      periodLabel: periodLabel,
      locationName: locationName,
      selectedSections: selectedSections,
    );
    final dir = await getTemporaryDirectory();
    final fileName = _fileName(periodLabel, locationName, 'csv');
    final file = File('${dir.path}/$fileName');
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }
}
