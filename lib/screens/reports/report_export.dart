import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';

/// Экспорт отчёта в PDF и CSV.
class ReportExporter {
  ReportExporter._();

  // ═══════════════════════════════════════════════════════════════════════
  // PDF
  // ═══════════════════════════════════════════════════════════════════════

  /// Генерирует PDF в байтах (работает на Web, Desktop и Mobile).
  static Future<Uint8List> exportPdfBytes({
    required Map<String, dynamic> reportResult,
    required String periodLabel,
    required String locationName,
  }) async {
    final fontData = await rootBundle.load('assets/fonts/Roboto-Regular.ttf');
    final ttf = pw.Font.ttf(fontData);

    final pdf = pw.Document(
      theme: pw.ThemeData.withFont(base: ttf, bold: ttf),
    );

    pdf.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(32),
      theme: pw.ThemeData.withFont(base: ttf, bold: ttf),
      header: (ctx) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text('Аналитический отчёт', style: pw.TextStyle(font: ttf, fontSize: 20, fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 4),
          pw.Text('Период: $periodLabel • Дом: $locationName',
              style: pw.TextStyle(font: ttf, fontSize: 10, color: PdfColors.grey700)),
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
        if (reportResult.containsKey('summary')) ...[
          _sectionTitle(ttf, 'Общая сводка'), _summaryTable(reportResult), pw.SizedBox(height: 12),
        ],
        if (reportResult.containsKey('top_houses')) ...[
          _sectionTitle(ttf, 'Топ домов по долгу'), _topHousesTable(reportResult), pw.SizedBox(height: 12),
        ],
        if (reportResult.containsKey('top_debtors')) ...[
          _sectionTitle(ttf, 'Топ должников'), _debtorsTable(reportResult), pw.SizedBox(height: 12),
        ],
        if (reportResult.containsKey('last_payments')) ...[
          _sectionTitle(ttf, 'Крупнейшие оплаты периода'), _paymentsTable(reportResult), pw.SizedBox(height: 12),
        ],
        if (reportResult.containsKey('monthly_dynamics')) ...[
          _sectionTitle(ttf, 'Динамика по периодам'), _monthlyTable(reportResult), pw.SizedBox(height: 12),
        ],
        if (reportResult.containsKey('by_services')) ...[
          _sectionTitle(ttf, 'Разбивка по услугам'), _servicesTable(reportResult), pw.SizedBox(height: 12),
        ],
        if (reportResult.containsKey('overpayments')) ...[
          _sectionTitle(ttf, 'Переплаты'), _overpaymentsTable(reportResult), pw.SizedBox(height: 12),
        ],
        if (reportResult.containsKey('best_payers')) ...[
          _sectionTitle(ttf, 'Лучшие плательщики'), _bestPayersTable(reportResult), pw.SizedBox(height: 12),
        ],
        if (reportResult.containsKey('payment_trend')) ...[
          _sectionTitle(ttf, 'Тренд собираемости'), _trendTable(reportResult), pw.SizedBox(height: 12),
        ],
        if (reportResult.containsKey('recalc_analysis')) ...[
          _sectionTitle(ttf, 'Анализ перерасчётов'), _recalcTable(reportResult), pw.SizedBox(height: 12),
        ],
        if (reportResult.containsKey('debt_aging')) ...[
          _sectionTitle(ttf, 'Старение долгов и дисциплина'), _debtAgingTable(reportResult), pw.SizedBox(height: 12),
        ],
        if (reportResult.containsKey('location_comparison')) ...[
          _sectionTitle(ttf, 'Сравнение домов'), _locationComparisonTable(reportResult),
          pw.SizedBox(height: 12),
        ],
        // ── Касса, платежи и честные итоги ──
        if (reportResult.containsKey('collection_summary')) ...[
          _sectionTitle(ttf, 'Собираемость'), _collectionSummaryTable(reportResult),
          pw.SizedBox(height: 12),
        ],
        if (reportResult.containsKey('cashier_shift')) ...[
          _sectionTitle(ttf, 'Кассовая смена'), _cashierShiftTable(reportResult),
          pw.SizedBox(height: 12),
        ],
        if (reportResult.containsKey('payment_structure')) ...[
          _sectionTitle(ttf, 'Структура поступлений'), _paymentStructureTable(reportResult),
          pw.SizedBox(height: 12),
        ],
        if (reportResult.containsKey('payments_register')) ...[
          _sectionTitle(ttf, 'Реестр платежей'), _paymentsRegisterTable(reportResult),
          pw.SizedBox(height: 12),
        ],
        if (reportResult.containsKey('cashier_performance')) ...[
          _sectionTitle(ttf, 'Работа кассиров'), _cashierPerformanceTable(reportResult),
          pw.SizedBox(height: 12),
        ],
        if (reportResult.containsKey('debt_distribution')) ...[
          _sectionTitle(ttf, 'Распределение долгов (вся база)'),
          _debtDistributionTable(reportResult),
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
  }) async {
    final bytes = await exportPdfBytes(
      reportResult: reportResult,
      periodLabel: periodLabel,
      locationName: locationName,
    );
    final dir = await getTemporaryDirectory();
    final fileName = 'report_${DateTime.now().millisecondsSinceEpoch}.pdf';
    final file = File('${dir.path}/$fileName');
    await file.writeAsBytes(bytes);
    return file;
  }

  // ── PDF table helpers ──

  static pw.Widget _sectionTitle(pw.Font font, String title) {
    return pw.Padding(
      padding: const pw.EdgeInsets.only(bottom: 6),
      child: pw.Text(title, style: pw.TextStyle(font: font, fontSize: 14, fontWeight: pw.FontWeight.bold, color: PdfColors.blueGrey800)),
    );
  }

  static pw.Widget _summaryTable(Map<String, dynamic> r) {
    final data = r['summary'] as Map<String, dynamic>? ?? {};
    final totalCharged = (data['total_charged'] as num?)?.toDouble() ?? 0;
    final totalPaid = (data['total_paid'] as num?)?.toDouble() ?? 0;
    final totalDebt = (data['total_debt'] as num?)?.toDouble() ?? 0;
    final grossDebt = (data['gross_debt'] as num?)?.toDouble() ?? (totalDebt > 0 ? totalDebt : 0);
    final debtStart = (data['debt_start'] as num?)?.toDouble() ?? 0;
    final debtDelta = (data['debt_delta'] as num?)?.toDouble() ?? (totalDebt - debtStart);
    final count = (data['unique_accounts'] as num?)?.toInt() ?? (data['count'] as num?)?.toInt() ?? 0;
    final paidAccounts = (data['paid_accounts'] as num?)?.toInt() ?? 0;
    final payersShare = (data['payers_share'] as num?)?.toDouble() ?? 0;
    final debtorsCount = (data['debtors_count'] as num?)?.toInt() ?? 0;
    final collCurrent = (data['collection_current'] as num?)?.toDouble() ??
        (totalCharged > 0 ? (totalPaid / totalCharged * 100).clamp(0.0, 100.0) : 0.0);
    final cashflow = (data['cashflow_ratio'] as num?)?.toDouble() ??
        (totalCharged > 0 ? totalPaid / totalCharged * 100 : 0.0);
    final chronicCount = (data['chronic_debtors_count'] as num?)?.toInt() ?? 0;
    final chronicSum = (data['chronic_debt_sum'] as num?)?.toDouble() ?? 0;
    final chronicShare = (data['chronic_debt_share'] as num?)?.toDouble() ?? 0;
    return pw.TableHelper.fromTextArray(
      headers: ['Показатель', 'Значение'],
      data: [
        ['Уникальных ЛС', '$count'],
        ['Сальдо на начало', '${debtStart.toStringAsFixed(2)} ₽'],
        ['Начислено', '${totalCharged.toStringAsFixed(2)} ₽'],
        ['Оплачено всего', '${totalPaid.toStringAsFixed(2)} ₽'],
        ['Сальдо на конец (Δ)', '${totalDebt.toStringAsFixed(2)} ₽ (${debtDelta >= 0 ? "+" : ""}${debtDelta.toStringAsFixed(2)} ₽)'],
        ['Валовой долг должников', '${grossDebt.toStringAsFixed(2)} ₽'],
        ['Текущая собираемость (0-100%)', '${collCurrent.toStringAsFixed(1)}%'],
        ['Охват плательщиков', '$paidAccounts из $count ЛС (${payersShare.toStringAsFixed(1)}%)'],
        ['Поступления / Начисления', '${cashflow.toStringAsFixed(1)}%'],
        ['Должников всего', '$debtorsCount'],
        ['Хронических (6+ мес. / никогда)', '$chronicCount ЛС — ${chronicSum.toStringAsFixed(2)} ₽ (${chronicShare.toStringAsFixed(1)}%)'],
      ],
      cellStyle: const pw.TextStyle(fontSize: 8.5),
      headerStyle: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
      cellAlignments: {0: pw.Alignment.centerLeft, 1: pw.Alignment.centerRight},
    );
  }

  static pw.Widget _topHousesTable(Map<String, dynamic> r) {
    final houses = (r['top_houses'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    return pw.TableHelper.fromTextArray(
      headers: ['#', 'Дом', 'ЛС', 'Тек.сбор', 'Охват', 'Хрон.%', 'Валовой долг'],
      data: houses.asMap().entries.map((e) {
        final h = e.value;
        final cnt = (h['unique_accounts'] as num?)?.toInt() ?? (h['count'] as num?)?.toInt() ?? 0;
        final coll = (h['collection_current'] as num?)?.toDouble() ?? 0;
        final payers = (h['payers_share'] as num?)?.toDouble() ?? 0;
        final chron = (h['chronic_debt_share'] as num?)?.toDouble() ?? 0;
        final debt = (h['gross_debt'] as num?)?.toDouble() ?? (h['total_debt'] as num?)?.toDouble() ?? 0;
        return [
          '${e.key + 1}',
          h['name'] ?? '',
          '$cnt',
          '${coll.toStringAsFixed(1)}%',
          '${payers.toStringAsFixed(0)}%',
          '${chron.toStringAsFixed(0)}%',
          debt.toStringAsFixed(2),
        ];
      }).toList(),
      cellStyle: const pw.TextStyle(fontSize: 7.5),
      headerStyle: pw.TextStyle(fontSize: 7.5, fontWeight: pw.FontWeight.bold),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.orange50),
      cellAlignments: {
        0: pw.Alignment.center,
        2: pw.Alignment.centerRight,
        3: pw.Alignment.centerRight,
        4: pw.Alignment.centerRight,
        5: pw.Alignment.centerRight,
        6: pw.Alignment.centerRight,
      },
    );
  }

  static pw.Widget _debtorsTable(Map<String, dynamic> r) {
    final items = (r['top_debtors'] as List?) ?? [];
    return pw.TableHelper.fromTextArray(
      headers: ['#', 'ФИО', 'Адрес', 'ЛС', 'Давность', 'Посл. опл.', 'Долг'],
      data: items.asMap().entries.map((e) {
        final d = e.value as Map<String, dynamic>;
        final never = d['never_paid'] == true;
        final streak = (d['unpaid_streak'] as num?)?.toInt() ?? 0;
        final ageStr = never
            ? 'Никогда'
            : (d['is_paying_partially'] == true
                ? 'Частично'
                : (streak > 0 ? '$streak мес.' : '—'));
        return [
          '${e.key + 1}',
          d['fio'] ?? '',
          d['address'] ?? '',
          d['account_number'] ?? '',
          ageStr,
          d['last_paid_label']?.toString() ?? '—',
          (((d['total_debt_end'] as num?)?.toDouble() ?? 0).toStringAsFixed(2)),
        ];
      }).toList(),
      cellStyle: const pw.TextStyle(fontSize: 7),
      headerStyle: pw.TextStyle(fontSize: 7, fontWeight: pw.FontWeight.bold),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.red50),
      cellAlignments: {0: pw.Alignment.center, 4: pw.Alignment.center, 6: pw.Alignment.centerRight},
    );
  }

  static pw.Widget _paymentsTable(Map<String, dynamic> r) {
    final items = (r['last_payments'] as List?) ?? [];
    return pw.TableHelper.fromTextArray(
      headers: ['#', 'ФИО', 'Дом', 'Адрес', 'ЛС', 'Оплачено', 'Долг', 'Мес.'],
      data: items.asMap().entries.map((e) {
        final d = e.value as Map<String, dynamic>;
        final paid = (d['total_paid'] as num?)?.toDouble() ?? 0;
        final debt = (d['total_debt_end'] as num?)?.toDouble() ?? 0;
        final charged = (d['total_charged'] as num?)?.toDouble() ?? 0;
        final isOverpaid = debt < -0.01;
        final debtStr = isOverpaid ? '+${debt.abs().toStringAsFixed(2)}' : debt.toStringAsFixed(2);
        final months = charged > 0 ? (paid / charged).floor() : 0;
        return ['${e.key + 1}', d['fio'] ?? '', d['location_name'] ?? '', d['address'] ?? '',
          d['account_number'] ?? '', paid.toStringAsFixed(2), debtStr, months >= 1 ? '$months' : '-'];
      }).toList(),
      cellStyle: const pw.TextStyle(fontSize: 7),
      headerStyle: pw.TextStyle(fontSize: 7, fontWeight: pw.FontWeight.bold),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.green50),
      cellAlignments: {0: pw.Alignment.center, 5: pw.Alignment.centerRight, 6: pw.Alignment.centerRight, 7: pw.Alignment.center},
    );
  }

  static pw.Widget _monthlyTable(Map<String, dynamic> r) {
    final periods = (r['monthly_dynamics'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    return pw.TableHelper.fromTextArray(
      headers: ['Период', 'Начисл.', 'Оплач.', 'Тек.сбор', 'Охват', 'Пост/Нач', 'Δ долга', 'Хрон.%'],
      data: periods.map((p) {
        final charged = (p['total_charged'] as num?)?.toDouble() ?? 0;
        final paid = (p['total_paid'] as num?)?.toDouble() ?? 0;
        final coll = (p['collection_current'] as num?)?.toDouble() ??
            (charged > 0 ? (paid / charged * 100).clamp(0.0, 100.0) : 0.0);
        final payers = (p['payers_share'] as num?)?.toDouble() ?? 0;
        final cashflow = (p['cashflow_ratio'] as num?)?.toDouble() ??
            (charged > 0 ? paid / charged * 100 : 0.0);
        final delta = (p['debt_delta'] as num?)?.toDouble() ?? 0;
        final chron = (p['chronic_debt_share'] as num?)?.toDouble() ?? 0;
        return [
          p['period_label'] ?? p['period'] ?? '',
          charged.toStringAsFixed(0),
          paid.toStringAsFixed(0),
          '${coll.toStringAsFixed(1)}%',
          '${payers.toStringAsFixed(0)}%',
          '${cashflow.toStringAsFixed(0)}%',
          '${delta >= 0 ? "+" : ""}${delta.toStringAsFixed(0)}',
          '${chron.toStringAsFixed(0)}%',
        ];
      }).toList(),
      cellStyle: const pw.TextStyle(fontSize: 7),
      headerStyle: pw.TextStyle(fontSize: 7, fontWeight: pw.FontWeight.bold),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.cyan50),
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

  static pw.Widget _servicesTable(Map<String, dynamic> r) {
    final services = (r['by_services'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    return pw.TableHelper.fromTextArray(
      headers: ['Услуга', 'Начислено', 'Оплачено', 'Долг'],
      data: services.map((s) => [s['label'] ?? '',
        (((s['charged'] as num?)?.toDouble() ?? 0).toStringAsFixed(2)),
        (((s['paid'] as num?)?.toDouble() ?? 0).toStringAsFixed(2)),
        (((s['debt'] as num?)?.toDouble() ?? 0).toStringAsFixed(2))]).toList(),
      cellStyle: const pw.TextStyle(fontSize: 8),
      headerStyle: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.amber50),
      cellAlignments: {1: pw.Alignment.centerRight, 2: pw.Alignment.centerRight, 3: pw.Alignment.centerRight},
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
          d['account_number'] ?? '', debt.abs().toStringAsFixed(2)];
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
          paid.toStringAsFixed(2),
          tm > 0 ? '$pm/$tm' : '—',
          '${pct.toStringAsFixed(0)}%',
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
      headers: ['Период', 'Тек. сбор %', 'Сдвиг п.п.', 'Охват ЛС %', 'Δ долга'],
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
          '${debtDelta >= 0 ? "+" : ""}${debtDelta.toStringAsFixed(0)}',
        ];
      }).toList(),
      cellStyle: const pw.TextStyle(fontSize: 8),
      headerStyle: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.indigo50),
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
        return [s['label'] ?? '', charged.toStringAsFixed(2), recalc.toStringAsFixed(2),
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
    String subtitle = '';
    if (raw is Map) {
      groups = ((raw['aging_groups'] as List?) ?? const [])
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
      final pareto = (raw['pareto'] as Map?)?.cast<String, dynamic>() ?? {};
      subtitle =
          'Должников: ${raw['total_debtors'] ?? 0}   Валовой долг: ${_m(raw['gross_debt'] as num?)}   '
          'Хроники 6+: ${raw['chronic_debtors_count'] ?? 0} ЛС (${raw['chronic_debt_share'] ?? 0}%)   '
          'Топ-10% держат: ${pareto['top10_share_pct'] ?? 0}%';
    } else if (raw is List) {
      groups = raw.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } else {
      groups = [];
    }
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        if (subtitle.isNotEmpty) ...[
          pw.Text(subtitle, style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey700)),
          pw.SizedBox(height: 4),
        ],
        pw.TableHelper.fromTextArray(
          headers: ['Срок неоплаты', 'ЛС', 'Сумма долга', 'Доля %'],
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
      ],
    );
  }


  // ── Касса и платежи ──

  static String _m(num? v) => ((v ?? 0).toDouble()).toStringAsFixed(2);

  static pw.Widget _collectionSummaryTable(Map<String, dynamic> r) {
    final d = (r['collection_summary'] as Map?)?.cast<String, dynamic>() ?? {};
    return pw.TableHelper.fromTextArray(
      headers: ['Показатель', 'Значение'],
      data: [
        ['Начислено', _m(d['charged'] as num?)],
        ['Оплачено', _m(d['paid'] as num?)],
        ['Долг на конец', _m(d['debt_end'] as num?)],
        ['Собираемость текущая, %', '${d['collection_current'] ?? 0}'],
        ['Собираемость общая, %', '${d['collection_total'] ?? 0}'],
        ['Оплачено за текущий период', _m(d['paid_current'] as num?)],
        ['Погашено долга', _m(d['paid_debt'] as num?)],
        ['Внесено авансом', _m(d['paid_advance'] as num?)],
        ['Должников', '${d['debtors_count'] ?? 0}'],
        ['Переплат', '${d['overpaid_count'] ?? 0}'],
        ['Средний долг', _m(d['avg_debt'] as num?)],
      ],
      cellStyle: const pw.TextStyle(fontSize: 8),
      headerStyle: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.blue50),
    );
  }

  static pw.Widget _cashierShiftTable(Map<String, dynamic> r) {
    final d = (r['cashier_shift'] as Map?)?.cast<String, dynamic>() ?? {};
    final cashiers = (d['by_cashier'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    return pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      pw.TableHelper.fromTextArray(
        headers: ['Дата', 'Принято', 'Операций', 'ЛС', 'Средний', 'Отмен'],
        data: [[
          d['date']?.toString() ?? '—',
          _m(d['total'] as num?),
          '${d['operations'] ?? 0}',
          '${d['accounts'] ?? 0}',
          _m(d['average'] as num?),
          '${d['undone'] ?? 0}',
        ]],
        cellStyle: const pw.TextStyle(fontSize: 8),
        headerStyle: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.green50),
      ),
      if (cashiers.isNotEmpty) ...[
        pw.SizedBox(height: 6),
        pw.TableHelper.fromTextArray(
          headers: ['Кассир', 'Принято', 'Операций', 'Отмен'],
          data: cashiers.map((c) => [
            c['cashier']?.toString() ?? '—',
            _m(c['amount'] as num?),
            '${c['count'] ?? 0}',
            '${c['undone'] ?? 0}',
          ]).toList(),
          cellStyle: const pw.TextStyle(fontSize: 8),
          headerStyle: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold),
          headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
        ),
      ],
    ]);
  }

  static pw.Widget _paymentStructureTable(Map<String, dynamic> r) {
    final d = (r['payment_structure'] as Map?)?.cast<String, dynamic>() ?? {};
    final buckets = (d['buckets'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    return pw.TableHelper.fromTextArray(
      headers: ['Назначение', 'Сумма', 'Доля, %', 'Платежей'],
      data: buckets.map((b) => [
        b['label']?.toString() ?? '—',
        _m(b['amount'] as num?),
        '${b['share'] ?? 0}',
        '${b['count'] ?? 0}',
      ]).toList(),
      cellStyle: const pw.TextStyle(fontSize: 8),
      headerStyle: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.deepPurple50),
    );
  }

  static pw.Widget _paymentsRegisterTable(Map<String, dynamic> r) {
    final d = (r['payments_register'] as Map?)?.cast<String, dynamic>() ?? {};
    final rows = (d['rows'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    return pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      pw.Text('Платежей: ${d['count'] ?? rows.length}   Итого: ${_m(d['total'] as num?)}',
          style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
      pw.SizedBox(height: 4),
      pw.TableHelper.fromTextArray(
        headers: ['Дата', 'ЛС', 'Плательщик', 'Услуга', 'За период', 'Сумма', 'Кассир'],
        // В PDF кладём до 400 строк: дальше файл становится неподъёмным
        // для печати, а итог всё равно посчитан по всему периоду.
        data: rows.take(400).map((x) => [
          x['date']?.toString() ?? '—',
          x['account_number']?.toString() ?? '—',
          (x['fio']?.toString() ?? '—'),
          x['service']?.toString() ?? '—',
          x['period_from']?.toString() ?? '—',
          _m(x['amount'] as num?),
          x['cashier']?.toString() ?? '—',
        ]).toList(),
        cellStyle: const pw.TextStyle(fontSize: 7),
        headerStyle: pw.TextStyle(fontSize: 7, fontWeight: pw.FontWeight.bold),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.teal50),
      ),
    ]);
  }

  static pw.Widget _cashierPerformanceTable(Map<String, dynamic> r) {
    final rows = (r['cashier_performance'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    return pw.TableHelper.fromTextArray(
      headers: ['Кассир', 'Принято', 'Операций', 'ЛС', 'Средний', 'Отмен'],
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
    return pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      pw.Text(
        'Должников: ${d['total_debtors'] ?? 0}   Долг: ${_m(total)}   '
        'Без долга: ${d['no_debt_count'] ?? 0}   Охват: ${d['scope'] ?? 'вся база'}',
        style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
      ),
      pw.SizedBox(height: 4),
      pw.TableHelper.fromTextArray(
        headers: ['Группа долга', 'Лицевых счетов', 'Сумма', 'Доля, %'],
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
      headers: ['Дом', 'ЛС', 'Сбор.%', 'Ср. долг', 'Долж.%'],
      data: items.map((h) {
        final coll = (h['collection'] as num?)?.toDouble() ?? 0;
        final avgDebt = (h['avg_debt'] as num?)?.toDouble() ?? 0;
        final debtorsPct = (h['debtors_pct'] as num?)?.toDouble() ?? 0;
        return [h['name'] ?? '', '${h['count']}', '${coll.toStringAsFixed(0)}%',
          avgDebt.toStringAsFixed(2), '${debtorsPct.toStringAsFixed(0)}%'];
      }).toList(),
      cellStyle: const pw.TextStyle(fontSize: 8),
      headerStyle: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.blueGrey50),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════
  // CSV
  // ═══════════════════════════════════════════════════════════════════════

  /// Генерирует CSV в байтах (работает на Web, Desktop и Mobile).
  static Future<Uint8List> exportCsvBytes({
    required Map<String, dynamic> reportResult,
    required String periodLabel,
    required String locationName,
  }) async {
    final buf = StringBuffer();
    buf.writeln('Аналитический отчёт TeploService');
    buf.writeln('Период: $periodLabel');
    buf.writeln('Дом: $locationName');
    buf.writeln();

    final r = reportResult;

    if (r.containsKey('summary')) {
      final data = r['summary'] as Map<String, dynamic>? ?? {};
      final uniqueAcc = data['unique_accounts'] ?? data['count'] ?? 0;
      buf.writeln('=== ОБЩАЯ СВОДКА ===');
      buf.writeln('Показатель;Значение');
      buf.writeln('Уникальных ЛС;$uniqueAcc');
      buf.writeln('Сальдо на начало;${(data['debt_start'] as num?)?.toDouble() ?? 0}');
      buf.writeln('Начислено;${(data['total_charged'] as num?)?.toDouble() ?? 0}');
      buf.writeln('Перерасчёт;${(data['total_recalc'] as num?)?.toDouble() ?? 0}');
      buf.writeln('Оплачено;${(data['total_paid'] as num?)?.toDouble() ?? 0}');
      buf.writeln('Сальдо на конец;${(data['total_debt'] as num?)?.toDouble() ?? 0}');
      buf.writeln('Валовой долг;${(data['gross_debt'] as num?)?.toDouble() ?? 0}');
      buf.writeln('Авансы (переплаты);${(data['total_overpayment'] as num?)?.toDouble() ?? 0}');
      buf.writeln('Изменение долга;${(data['debt_delta'] as num?)?.toDouble() ?? 0}');
      buf.writeln('Текущая собираемость %;${(data['collection_current'] as num?)?.toDouble() ?? 0}');
      buf.writeln('Охват плательщиков %;${(data['payers_share'] as num?)?.toDouble() ?? 0}');
      buf.writeln('Поступления / Начисления %;${(data['cashflow_ratio'] as num?)?.toDouble() ?? 0}');
      buf.writeln('Должников;${data['debtors_count'] ?? 0}');
      buf.writeln('Хронических (6+ мес.);${data['chronic_debtors_count'] ?? 0}');
      buf.writeln('Хронический долг;${(data['chronic_debt_sum'] as num?)?.toDouble() ?? 0}');
      buf.writeln();
    }

    if (r.containsKey('collection_summary')) {
      final d = (r['collection_summary'] as Map?)?.cast<String, dynamic>() ?? {};
      buf.writeln('=== СОБИРАЕМОСТЬ (ДЕТАЛЬНО) ===');
      buf.writeln('Показатель;Значение');
      buf.writeln('Уникальных ЛС;${d['unique_accounts'] ?? 0}');
      buf.writeln('Начислено;${d['charged'] ?? 0}');
      buf.writeln('Оплачено;${d['paid'] ?? 0}');
      buf.writeln('Текущая собираемость %;${d['collection_current'] ?? 0}');
      buf.writeln('Охват плательщиков %;${d['payers_share'] ?? 0}');
      buf.writeln('Поступления / Начисления %;${d['cashflow_ratio'] ?? d['collection_total'] ?? 0}');
      buf.writeln('Текущие начисления (оплачено);${d['paid_current'] ?? 0}');
      buf.writeln('Погашение старых долгов;${d['paid_old_debt'] ?? d['paid_debt'] ?? 0}');
      buf.writeln('Авансы вперёд;${d['paid_advance'] ?? 0}');
      buf.writeln('Валовой долг;${d['gross_debt'] ?? d['debt_end'] ?? 0}');
      if (((d['balance_adjustment'] as num?)?.toDouble() ?? 0).abs() > 0.01) {
        buf.writeln('Корр. сальдо;${d['balance_adjustment']}');
      }
      buf.writeln('Хронический долг %;${d['chronic_debt_share'] ?? 0}');
      if (((d['court_ready_count'] as num?)?.toInt() ?? 0) > 0) {
        buf.writeln('Готово на суд. приказ (ЛС);${d['court_ready_count']}');
        buf.writeln('Сумма на суд. приказ;${d['court_ready_sum'] ?? 0}');
      }
      if (((d['sid_over_36m_count'] as num?)?.toInt() ?? 0) > 0) {
        buf.writeln('Риск СИД >36 мес. (ЛС);${d['sid_over_36m_count']}');
        buf.writeln('Сумма риска СИД >36 мес.;${d['sid_over_36m_sum'] ?? 0}');
      }
      final chRec = d['channels_reconciliation'];
      if (chRec is Map) {
        buf.writeln('Канал: Касса;${chRec['cashier_total'] ?? 0}');
        buf.writeln('Канал: Реестры XLS/банк;${chRec['xls_registry_total'] ?? 0}');
        buf.writeln('Канал: Нераспределено;${chRec['unattributed_diff'] ?? 0}');
      }
      buf.writeln();
    }

    if (r.containsKey('top_houses')) {
      final houses = (r['top_houses'] as List?)?.cast<Map<String, dynamic>>() ?? [];
      buf.writeln('=== ТОП ДОМОВ ===');
      buf.writeln('#;Дом;ЛС;Начислено;Оплачено;Тек. сбор %;Охват %;Хроники %;Валовой долг');
      for (var i = 0; i < houses.length; i++) {
        final h = houses[i];
        buf.writeln(_csvRow([
          i + 1,
          h['name'],
          h['unique_accounts'] ?? h['count'],
          h['total_charged'],
          h['total_paid'],
          h['collection_current'] ?? 0,
          h['payers_share'] ?? 0,
          h['chronic_debt_share'] ?? 0,
          h['gross_debt'] ?? h['total_debt'],
        ]));
      }
      buf.writeln();
    }

    if (r.containsKey('top_debtors')) {
      final items = (r['top_debtors'] as List?) ?? [];
      buf.writeln('=== ТОП ДОЛЖНИКОВ ===');
      buf.writeln('#;ФИО;Адрес;ЛС;Долг с;Давность (мес.);Никогда;Посл. оплата;Риск СИД >36м;Суд. приказ;Долг');
      for (var i = 0; i < items.length; i++) {
        final d = items[i] as Map<String, dynamic>;
        buf.writeln(_csvRow([
          i + 1,
          d['fio'],
          d['address'],
          d['account_number'],
          d['oldest_unpaid_label'] ?? '—',
          d['unpaid_streak'] ?? 0,
          d['never_paid'] == true ? 'ДА' : 'нет',
          d['last_paid_label'] ?? '',
          d['sid_over_36m_debt'] ?? 0,
          d['court_order_ready'] == true ? 'ДА' : 'нет',
          d['total_debt_end'],
        ]));
      }
      buf.writeln();
    }

    if (r.containsKey('last_payments')) {
      final items = (r['last_payments'] as List?) ?? [];
      buf.writeln('=== КРУПНЕЙШИЕ ОПЛАТЫ ===');
      buf.writeln('#;ФИО;Дом;Адрес;ЛС;Оплачено;Долг/Переплата');
      for (var i = 0; i < items.length; i++) {
        final d = items[i] as Map<String, dynamic>;
        final paid = (d['total_paid'] as num?)?.toDouble() ?? 0;
        final debt = (d['total_debt_end'] as num?)?.toDouble() ?? 0;
        final isOverpaid = debt < -0.01;
        final debtStr = isOverpaid ? '+${debt.abs().toStringAsFixed(2)} (аванс)' : debt.toStringAsFixed(2);
        buf.writeln('${i + 1};${d['fio']};${d['location_name'] ?? ''};${d['address'] ?? ''};${d['account_number']};${paid.toStringAsFixed(2)};$debtStr');
      }
      buf.writeln();
    }

    if (r.containsKey('monthly_dynamics')) {
      final periods = (r['monthly_dynamics'] as List?)?.cast<Map<String, dynamic>>() ?? [];
      buf.writeln('=== ПОМЕСЯЧНАЯ ДИНАМИКА ===');
      buf.writeln('Период;ЛС;Начислено;Оплачено;Текущие;Старые долги;Авансы;Тек. сбор %;Охват %;Приток/Нач %;Δ долга;Хроники %');
      for (final p in periods) {
        buf.writeln(
          '${p['period_label'] ?? p['period']};${p['count']};${p['total_charged']};'
          '${p['total_paid']};${p['paid_current'] ?? 0};${p['paid_old_debt'] ?? 0};'
          '${p['paid_advance'] ?? 0};${p['collection_current'] ?? 0};${p['payers_share'] ?? 0};'
          '${p['cashflow_ratio'] ?? 0};${p['debt_delta'] ?? 0};${p['chronic_debt_share'] ?? 0}',
        );
      }
      buf.writeln();
    }

    if (r.containsKey('by_services')) {
      final svcs = (r['by_services'] as List?)?.cast<Map<String, dynamic>>() ?? [];
      buf.writeln('=== ПО УСЛУГАМ ===');
      buf.writeln('Услуга;Начислено;Оплачено;Тек. сбор %;Сальдо;Δ долга');
      for (final s in svcs) {
        buf.writeln('${s['label']};${s['charged']};${s['paid']};${s['collection_current'] ?? 0};${s['debt']};${s['debt_delta'] ?? 0}');
      }
      buf.writeln();
    }

    if (r.containsKey('overpayments')) {
      final items = (r['overpayments'] as List?) ?? [];
      buf.writeln('=== ПЕРЕПЛАТЫ (АВАНСЫ) ===');
      buf.writeln('#;ФИО;Дом;Адрес;ЛС;Переплата');
      for (var i = 0; i < items.length; i++) {
        final d = items[i] as Map<String, dynamic>;
        final debt = (d['total_debt_end'] as num?)?.toDouble() ?? 0;
        buf.writeln('${i + 1};${d['fio']};${d['location_name'] ?? ''};${d['address'] ?? ''};${d['account_number']};${debt.abs()}');
      }
      buf.writeln();
    }

    if (r.containsKey('best_payers')) {
      final items = (r['best_payers'] as List?) ?? [];
      buf.writeln('=== ЛУЧШИЕ ПЛАТЕЛЬЩИКИ ===');
      buf.writeln('#;ФИО;Дом;Адрес;ЛС;Всего оплачено;Оплачено мес.;Всего мес.;Регулярность %');
      for (var i = 0; i < items.length; i++) {
        final d = items[i] as Map<String, dynamic>;
        buf.writeln(
          '${i + 1};${d['fio']};${d['location_name'] ?? ''};${d['address'] ?? ''};'
          '${d['account_number']};${d['total_paid_all_time'] ?? d['total_paid']};'
          '${d['paid_months'] ?? 0};${d['total_months'] ?? 0};'
          '${((d['regularity_pct'] ?? d['_pay_percent']) as num?)?.toDouble().toStringAsFixed(1) ?? '0'}',
        );
      }
      buf.writeln();
    }

    if (r.containsKey('payment_trend')) {
      final items = (r['payment_trend'] as List?)?.cast<Map<String, dynamic>>() ?? [];
      buf.writeln('=== ТРЕНД СОБИРАЕМОСТИ И ДОЛГА ===');
      buf.writeln('Период;Тек. сбор %;Сдвиг п.п.;Охват ЛС %;Δ долга');
      for (final t in items) {
        buf.writeln(
          '${t['period_label']};${(t['collection'] as num?)?.toDouble().toStringAsFixed(1)};'
          '${(t['delta'] as num?)?.toDouble().toStringAsFixed(1)};'
          '${(t['payers_share'] as num?)?.toDouble().toStringAsFixed(1) ?? '0'};'
          '${(t['debt_delta'] as num?)?.toDouble().toStringAsFixed(2) ?? '0'}',
        );
      }
      buf.writeln();
    }

    if (r.containsKey('recalc_analysis')) {
      final items = (r['recalc_analysis'] as List?)?.cast<Map<String, dynamic>>() ?? [];
      buf.writeln('=== ПЕРЕРАСЧЁТЫ ===');
      buf.writeln('Услуга;Начислено;Перерасчёт;% от начисл;Аномалия');
      for (final s in items) {
        buf.writeln('${s['label']};${s['charged']};${s['recalc']};${(s['recalc_ratio'] as num?)?.toDouble().toStringAsFixed(1)};${s['is_anomaly'] == true ? 'ДА' : 'нет'}');
      }
      buf.writeln();
    }

    if (r.containsKey('debt_aging')) {
      final raw = r['debt_aging'];
      final List<Map<String, dynamic>> groups = raw is Map
          ? ((raw['aging_groups'] as List?) ?? const [])
              .map((e) => Map<String, dynamic>.from(e as Map))
              .toList()
          : (raw is List
              ? raw.map((e) => Map<String, dynamic>.from(e as Map)).toList()
              : const []);
      buf.writeln('=== СТАРЕНИЕ ДОЛГОВ ===');
      buf.writeln('Срок неоплаты;ЛС;Сумма долга;Доля %');
      for (final g in groups) {
        buf.writeln(
          '${g['label']};${g['count']};${((g['total'] as num?)?.toDouble() ?? 0).toStringAsFixed(2)};'
          '${((g['share_of_debt'] as num?)?.toDouble() ?? 0).toStringAsFixed(1)}',
        );
      }
      buf.writeln();
    }

    if (r.containsKey('debt_distribution')) {
      final d = (r['debt_distribution'] as Map?)?.cast<String, dynamic>() ?? {};
      final groups = (d['groups'] as List?)?.cast<Map<String, dynamic>>() ?? [];
      buf.writeln('=== РАСПРЕДЕЛЕНИЕ ДОЛГОВ ПО СУММАМ ===');
      buf.writeln('Группа;ЛС;Сумма долга');
      for (final g in groups) {
        buf.writeln('${g['label']};${g['count']};${g['total']}');
      }
      buf.writeln();
    }

    if (r.containsKey('location_comparison')) {
      final items = (r['location_comparison'] as List?)?.cast<Map<String, dynamic>>() ?? [];
      buf.writeln('=== СРАВНЕНИЕ ДОМОВ ===');
      buf.writeln('Дом;ЛС;Тек. собираемость %;Охват %;Ср. долг;Должников %;Хроники %');
      for (final h in items) {
        buf.writeln(
          '${h['name']};${h['count']};'
          '${(h['collection'] as num?)?.toDouble().toStringAsFixed(1) ?? '0'};'
          '${(h['payers_share'] as num?)?.toDouble().toStringAsFixed(1) ?? '0'};'
          '${(h['avg_debt'] as num?)?.toDouble().toStringAsFixed(2) ?? '0'};'
          '${(h['debtors_pct'] as num?)?.toDouble().toStringAsFixed(1) ?? '0'};'
          '${(h['chronic_debt_share'] as num?)?.toDouble().toStringAsFixed(1) ?? '0'}',
        );
      }
      buf.writeln();
    }

    if (r.containsKey('cashier_shift')) {
      final d = (r['cashier_shift'] as Map?)?.cast<String, dynamic>() ?? {};
      buf.writeln('=== КАССОВАЯ СМЕНА ===');
      buf.writeln('Дата;Принято;Операций;ЛС;Средний;Отмен');
      buf.writeln('${d['date'] ?? ''};${d['total'] ?? 0};${d['operations'] ?? 0};${d['accounts'] ?? 0};${d['average'] ?? 0};${d['undone'] ?? 0}');
      buf.writeln();
    }

    if (r.containsKey('cashier_performance')) {
      final rows = (r['cashier_performance'] as List?)?.cast<Map<String, dynamic>>() ?? [];
      buf.writeln('=== РАБОТА КАССИРОВ ===');
      buf.writeln('Кассир;Принято;Операций;ЛС;Средний;Отмен');
      for (final x in rows) {
        buf.writeln('${x['cashier']};${x['amount']};${x['count']};${x['accounts']};${x['average']};${x['undone']}');
      }
      buf.writeln();
    }

    if (r.containsKey('payment_structure')) {
      final d = (r['payment_structure'] as Map?)?.cast<String, dynamic>() ?? {};
      final buckets = (d['buckets'] as List?)?.cast<Map<String, dynamic>>() ?? [];
      buf.writeln('=== СТРУКТУРА ПОСТУПЛЕНИЙ (КАССА) ===');
      buf.writeln('Назначение;Сумма;Доля %;Платежей');
      for (final b in buckets) {
        buf.writeln('${b['label']};${b['amount']};${b['share']};${b['count']}');
      }
      buf.writeln();
    }

    if (r.containsKey('payments_register')) {
      final d = (r['payments_register'] as Map?)?.cast<String, dynamic>() ?? {};
      final rows = (d['rows'] as List?)?.cast<Map<String, dynamic>>() ?? [];
      buf.writeln('=== РЕЕСТР ПЛАТЕЖЕЙ ===');
      buf.writeln('Дата;Время;Канал;ЛС;Плательщик;Услуга;За период;Сумма;Кассир / Источник');
      for (final x in rows) {
        buf.writeln(_csvRow([
          x['date'] ?? '',
          x['time'] ?? '',
          x['channel_label'] ?? 'Касса',
          x['account_number'] ?? '',
          x['fio'] ?? '',
          x['service'] ?? '',
          x['period_from'] ?? '',
          x['amount'] ?? 0,
          x['cashier'] ?? '',
        ]));
      }
      buf.writeln();
    }

    // UTF-8 BOM для корректного открытия кириллицы в Excel на Windows/macOS.
    return Uint8List.fromList(<int>[0xEF, 0xBB, 0xBF, ...utf8.encode(buf.toString())]);
  }

  /// Экранирует строку для CSV с разделителем `;`.
  static String _csvCell(dynamic v) {
    final s = (v ?? '').toString();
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
  }) async {
    final bytes = await exportCsvBytes(
      reportResult: reportResult,
      periodLabel: periodLabel,
      locationName: locationName,
    );
    final dir = await getTemporaryDirectory();
    final fileName = 'report_${DateTime.now().millisecondsSinceEpoch}.csv';
    final file = File('${dir.path}/$fileName');
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }
}
