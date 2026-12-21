import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../models/cashier_detail_models.dart';
import 'local_reports_engine.dart';
import 'offline_cache_interceptor.dart' show OfflineResolver;
import 'offline_resolver_domains.dart';
import 'receipt_pdf_generator.dart';
import 'offline_cache_store.dart';

typedef _Row = Map<String, dynamic>;
typedef _Query = Map<String, String>;

/// Для выгрузки используем тот же срез и те же суммы, что и для экрана.
/// При неполном снимке возвращаем null, чтобы оставить доступ к точному
/// серверному файлу. Параметры пагинации таблицы на экспорт не влияют.
Future<Uint8List?> localReportExport(OfflineCacheStore store, String path, Map<String, String> q) async {
  final query = Map.of(q)..removeWhere((k, _) => const {'skip', 'offset', 'limit', 'format'}.contains(k));
  if (path == '/payment-documents/export/pdf') {
    if (await store.warmedAt('payment_documents_full') == null) return null;
    final data = await OfflineResolver.resolve(store, '/payment-documents', {
      ...query,
      'latest_only': 'false',
      'limit': '2147483647',
    });
    if (data is! _Row || data['items'] is! List) return null;
    final rows = (data['items'] as List).cast<_Row>();
    if (rows.length != data['total']) return null;
    return _documentPdf(rows);
  }
  final preview = RegExp(r'^/receipts/preview/(\d+)$').firstMatch(path);
  if (preview != null) {
    final data = await OfflineResolverDomains.resolve(
      store,
      '/payment-documents/${preview[1]}/receipt-data',
      query,
    );
    if (data is! _Row) return null;
    return ReceiptPdfGenerator.generateBatch(
      [ReceiptDataModel.fromJson(data)],
      template: q['template'] ?? 'standard',
      perPage: int.tryParse(q['per_page'] ?? '1') ?? 0,
      landscape: q['orientation'] == 'landscape',
      cutLines: q['cut_lines'] != 'false',
    );
  }
  final receipt = RegExp(r'^/receipts/by-(location|account)/([^/]+)$').firstMatch(path);
  if (receipt != null) {
    final byAccount = receipt[1] == 'account';
    final target = Uri.decodeComponent(receipt[2]!).trim();
    if (target.isEmpty || !byAccount && int.tryParse(target) == null) return null;
    final data = await OfflineResolverDomains.resolve(store, '/receipts/batch-data', {
      ...query,
      if (byAccount) 'account_id': target else 'location_id': target,
    });
    if (data is! _Row || data['items'] is! List) return null;
    return ReceiptPdfGenerator.generateBatch(
      (data['items'] as List).cast<_Row>().map(ReceiptDataModel.fromJson).toList(),
      template: q['template'] ?? 'standard',
      perPage: int.tryParse(q['per_page'] ?? '1') ?? 0,
      landscape: q['orientation'] == 'landscape',
      cutLines: q['cut_lines'] != 'false',
      pageFrom: int.tryParse(q['page_from'] ?? '1') ?? 0,
      pageTo: int.tryParse(q['page_to'] ?? ''),
    );
  }
  final archive = RegExp(r'^/archives/export/(\d{4}-(?:0[1-9]|1[0-2]))(?:-01)?$').firstMatch(path);
  if (archive != null) {
    final format = q['format'] ?? 'json';
    if (format != 'json' && format != 'csv') return null;
    final data = await LocalReportsEngine.resolve(store, '/archives/by-period', {
      ...query,
      'period': archive[1]!,
    });
    if (data is! _Row || data['items'] is! List) return null;
    final rows = (data['items'] as List).cast<_Row>();
    if (data['total'] != rows.length) return null;
    return _archive(rows, format);
  }
  if (path == '/payment-documents/reports/payments-register/export') {
    final data = await LocalReportsEngine.resolve(
      store,
      '/payment-documents/reports/payments-register',
      query,
    );
    if (data is! _Row || data['rows'] is! List || data['truncated'] == true) return null;
    final rows = (data['rows'] as List).cast<_Row>();
    if (data['count'] != rows.length) return null;
    if (rows.length > 1048571) {
      throw StateError('В реестре больше строк, чем помещается в лист Excel. Сократите период.');
    }
    final ids = rows.map((r) => r['location_id']).whereType<int>().toSet();
    final houses = {for (final r in await store.getSavedLocationsAsApiJson(ids: ids)) r['id']: r};
    final boilers = {for (final r in await store.getBoilerHousesAsApiJson()) r['id']: r['address']};
    for (final row in rows) {
      final house = houses[row['location_id']];
      row['location_name'] ??= house?['name'];
      row['boiler_house_name'] ??= boilers[row['boiler_house_id'] ?? house?['boiler_house_id']];
    }
    final input = (query, rows);
    return rows.length > 1000 ? compute(_register, input) : _register(input);
  }
  if ((path == '/incident-reports/shift' || path == '/incident-reports/period') && q['format'] == 'pdf') {
    final data = await LocalReportsEngine.resolve(store, path, query);
    if (data is! _Row) return null;
    final signatures = <String, String>{};
    if (path.endsWith('/shift')) {
      for (final entry in const {'dispatcher_id': 'Диспетчер', 'engineer_id': 'Главный инженер'}.entries) {
        final userId = q[entry.key];
        final user = userId == null ? null : await store.getRecord(OfflineCollections.user, userId);
        signatures[entry.value] =
            '${user?['full_name'] ?? user?['name'] ?? user?['username'] ?? (userId == null ? '' : '№$userId')}';
      }
    }
    return _incidentPdf(data, signatures, compact: q['compact'] == 'true');
  }
  return null;
}

Uint8List _archive(List<_Row> docs, String format) {
  final rows = [
    for (final r in docs)
      <String, dynamic>{
        'account_number': r['account_number'] ?? '',
        'resident': r['resident'] ?? '',
        'address': '${r['address'] ?? ''}'.trim().isEmpty ? r['location_name'] ?? '' : r['address'],
        for (final field in ['area', 'charged_total', 'paid_total', 'recalc_total', 'debt_begin', 'debt_end'])
          field: num.tryParse('${r[field]}') ?? 0,
      },
  ];
  if (format == 'json') return utf8.encode(const JsonEncoder.withIndent('  ').convert(rows));
  final csv = StringBuffer('\ufeff');
  if (rows.isNotEmpty) csv.write('${rows.first.keys.join(',')}\r\n');
  for (final r in rows) {
    csv.write(
      r.values
          .map((value) {
            if (value is num) return value.toString();
            var text = '$value';
            if (RegExp(r'^\s*[=+@-]').hasMatch(text)) text = "'$text";
            return '"${text.replaceAll('"', '""')}"';
          })
          .join(','),
    );
    csv.write('\r\n');
  }
  return utf8.encode(csv.toString());
}

String _day(Object? date) {
  final value = DateTime.tryParse('$date');
  if (value == null) return '${date ?? ''}';
  return "${value.day.toString().padLeft(2, '0')}.${value.month.toString().padLeft(2, '0')}.${value.year}";
}

// Строки книги записываются в inlineStr, в том числе ведущие нули ЛС.
// Единственная формула — вычисляемый итог после фильтрации таблицы.
Uint8List _register((_Query, List<_Row>) input) {
  final (q, rows) = input;
  const columns = [
    ('№', 8),
    ('Дата оплаты', 16),
    ('Время', 10),
    ('Канал', 18),
    ('Котельная', 27),
    ('Дом', 28),
    ('Л/С', 18),
    ('ФИО плательщика', 31),
    ('Адрес', 35),
    ('За какой период', 26),
    ('Расч. месяц', 16),
    ('Услуги', 28),
    ('Сумма, ₽', 17),
    ('Кто принял / Источник', 28),
    ('Способ оплаты', 19),
  ];
  const main = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
  const rel = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
  const packageRel = 'http://schemas.openxmlformats.org/package/2006/relationships';
  const content = 'application/vnd.openxmlformats-officedocument.spreadsheetml';
  final zip = Archive();
  void add(String path, String xml) {
    zip.addFile(ArchiveFile.string(path, '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>$xml'));
  }

  add('[Content_Types].xml', '''
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
      <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
      <Default Extension="xml" ContentType="application/xml"/>
      <Override PartName="/xl/workbook.xml" ContentType="$content.sheet.main+xml"/>
      <Override PartName="/xl/worksheets/sheet1.xml" ContentType="$content.worksheet+xml"/>
      <Override PartName="/xl/styles.xml" ContentType="$content.styles+xml"/>
    </Types>''');
  add('_rels/.rels', '''<Relationships xmlns="$packageRel">
    <Relationship Id="rId1" Type="$rel/officeDocument" Target="xl/workbook.xml"/>
  </Relationships>''');
  add('xl/workbook.xml', '''<workbook xmlns="$main" xmlns:r="$rel">
    <sheets><sheet name="Реестр оплат" sheetId="1" r:id="rId1"/></sheets></workbook>''');
  add('xl/_rels/workbook.xml.rels', '''<Relationships xmlns="$packageRel">
    <Relationship Id="rId1" Type="$rel/worksheet" Target="worksheets/sheet1.xml"/>
    <Relationship Id="rId2" Type="$rel/styles" Target="styles.xml"/>
  </Relationships>''');
  add('xl/styles.xml', '''<styleSheet xmlns="$main">
    <fonts count="2">
      <font><sz val="11"/><name val="Calibri"/></font>
      <font><b/><sz val="11"/><color rgb="FFFFFFFF"/><name val="Calibri"/></font>
    </fonts>
    <fills count="3">
      <fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill>
      <fill><patternFill patternType="solid"><fgColor rgb="FF164566"/></patternFill></fill>
    </fills>
    <borders count="1"><border/></borders>
    <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
    <cellXfs count="4">
      <xf xfId="0" fontId="0" numFmtId="0" fillId="0" borderId="0"/>
      <xf xfId="0" fontId="1" numFmtId="0" fillId="2" borderId="0" applyFill="1" applyFont="1"/>
      <xf xfId="0" fontId="0" numFmtId="4" fillId="0" borderId="0" applyNumberFormat="1"/>
      <xf xfId="0" fontId="1" numFmtId="4" fillId="2" borderId="0" applyNumberFormat="1" applyFill="1" applyFont="1"/>
    </cellXfs>
    <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
  </styleSheet>''');
  final xml = StringBuffer('''<worksheet xmlns="$main">
    <sheetViews><sheetView workbookViewId="0"><pane ySplit="4" topLeftCell="A5" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>
    <cols>''');
  for (final (index, column) in columns.indexed) {
    final i = index + 1;
    xml.write('<col min="$i" max="$i" width="${column.$2}" customWidth="1"/>');
  }
  xml.write('</cols><sheetData>');
  final invalid = RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\uFFFE\uFFFF]');
  const escape = HtmlEscape(HtmlEscapeMode.element);
  void line(int number, List<Object?> values, {bool highlight = false, bool total = false}) {
    xml.write('<row r="$number" ht="${highlight ? 23 : 17}" customHeight="1">');
    for (final (i, value) in values.indexed) {
      final ref = '${String.fromCharCode(65 + i)}$number';
      final style = (highlight ? 1 : 0) + (i == 12 && value is num ? 2 : 0);
      if (value is num && value.isFinite) {
        xml.write('<c r="$ref" s="$style">');
        if (total && i == 12 && rows.isNotEmpty) xml.write('<f>SUBTOTAL(9,M5:M${number - 1})</f>');
        xml.write('<v>$value</v></c>');
      } else {
        final text = escape.convert('${value ?? ''}'.replaceAll(invalid, ''));
        xml.write('<c r="$ref" s="$style" t="inlineStr"><is><t xml:space="preserve">$text</t></is></c>');
      }
    }
    xml.write('</row>');
  }

  final scope = [
    for (final (key, label) in [('date', 'Оплата'), ('period', 'Расчётный период')])
      if (q['${key}_from'] != null || q['${key}_to'] != null)
        '$label  ${_day(q['${key}_from'])} — ${_day(q['${key}_to'])}',
    if (q['search'] != null) 'Поиск «${q['search']}»',
  ];
  final pending = rows.where((r) => r['_local_pending'] == true).length;
  line(1, ['Реестр оплат'], highlight: true);
  line(2, [scope.isEmpty ? 'За всё время' : scope.join('   ·   ')]);
  line(3, ['По данным устройства. Ожидают отправки — $pending.']);
  line(4, [for (final column in columns) column.$1], highlight: true);
  var sum = 0;
  for (final (i, row) in rows.indexed) {
    final cents = ((num.tryParse('${row['amount']}') ?? 0) * 100).round();
    sum += cents;
    line(5 + i, [
      i + 1,
      _day(row['date']),
      row['time'],
      row['channel_label'],
      row['boiler_house_name'],
      row['location_name'],
      '${row['account_number'] ?? ''}',
      row['fio'],
      row['address'],
      row['period_label'],
      row['doc_period'],
      row['service'],
      cents / 100,
      row['_local_pending'] == true ? '${row['cashier']} (ожидает отправки)' : row['cashier'],
      row['payment_method_label'],
    ]);
  }
  line(
    5 + rows.length,
    ['ИТОГО', 'Платежей  ${rows.length}', ...List.filled(10, ''), sum / 100, '', ''],
    highlight: true,
    total: true,
  );
  xml.write('''</sheetData><autoFilter ref="A4:O${4 + rows.length}"/>
    <mergeCells count="3"><mergeCell ref="A1:O1"/><mergeCell ref="A2:O2"/><mergeCell ref="A3:O3"/></mergeCells>
    </worksheet>''');
  add('xl/worksheets/sheet1.xml', xml.toString());
  return ZipEncoder().encodeBytes(zip);
}

Future<Uint8List> _incidentPdf(_Row report, Map<String, String> signatures, {required bool compact}) async {
  final regular = pw.Font.ttf(await rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
  final bold = pw.Font.ttf(await rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
  final title = compact ? 'Краткий отчёт за смену' : '${report['title']}';
  final doc = pw.Document(
    title: title,
    author: 'TeploService',
    theme: pw.ThemeData.withFont(base: regular, bold: bold),
  );
  final summary = report['summary'] as Map;
  final items = report['incidents'] as List;
  const dark = PdfColor.fromInt(0xff164566);
  final heading = pw.TextStyle(font: bold, fontSize: 12, color: dark);
  final text = pw.TextStyle(font: regular, fontSize: 10, lineSpacing: 2);
  pw.Widget paragraph(String s) => pw.Text(s, style: text, overflow: pw.TextOverflow.span);
  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(36),
      maxPages: 1000,
      footer: (ctx) => pw.Padding(
        padding: const pw.EdgeInsets.only(top: 10),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text('TeploService    •    По данным устройства', style: text),
            pw.Text('${ctx.pageNumber} / ${ctx.pagesCount}', style: text),
          ],
        ),
      ),
      build: (context) => [
        pw.Text(
          title,
          style: pw.TextStyle(font: bold, fontSize: 21, color: dark),
        ),
        pw.SizedBox(height: 5),
        paragraph('${report['period_label']}    ·    МСК'),
        pw.Divider(color: dark),
        paragraph(
          'Всего — ${summary['total']}. Новых — ${summary['new_in_period']}. Перешло с прошлой смены — ${summary['inherited']}.',
        ),
        paragraph(
          'Закрыто — ${summary['finished']}. В работе — ${summary['still_active']}. Плановых работ — ${summary['planned_works']}.',
        ),
        paragraph(
          'Затронуто домов — ${summary['houses_affected']}, жителей — ${summary['residents_affected']}. Аварий котлов — ${summary['boiler_failures']}.',
        ),
        for (final r in items.whereType<Map>()) ...[
          pw.SizedBox(height: 10),
          pw.Text('№${r['id']}    ${r['title']}', style: heading, overflow: pw.TextOverflow.span),
          paragraph(
            [
              if (r['boiler_house'] != null) r['boiler_house'],
              '${r['started_at']}'.replaceFirst('T', ' ').split('.').first,
              r['still_active'] == true ? 'В работе' : 'Закрыт',
              r['duration'],
              if (r['inherited'] == true) 'Переходящий',
            ].join('   ·   '),
          ),
          if (!compact && r['description'] != null && r['description'] != r['title'])
            paragraph('${r['description']}'),
          if (!compact && (r['houses'] as List).isNotEmpty)
            paragraph((r['houses'] as List).map((e) => e['name']).join(', ')),
          if (r['heating_stopped'] == true || r['hot_water_stopped'] == true)
            paragraph(
              [
                'Остановлено',
                if (r['heating_stopped'] == true) 'отопление',
                if (r['hot_water_stopped'] == true) 'ГВС',
              ].join('   '),
            ),
        ],
        for (final e in signatures.entries) ...[
          pw.SizedBox(height: 20),
          paragraph('${e.key}     ___________________    ${e.value}'),
        ],
      ],
    ),
  );
  return doc.save();
}

Future<Uint8List> _documentPdf(List<_Row> rows) async {
  final regular = pw.Font.ttf(await rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
  final bold = pw.Font.ttf(await rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
  const title = 'Платёжные документы';
  final doc = pw.Document(
    title: title,
    theme: pw.ThemeData.withFont(base: regular, bold: bold),
  );
  const keys = ['total_charged', 'total_recalc', 'total_paid', 'total_debt_start', 'total_debt_end'];
  int cents(_Row row, String key) => (100 * (num.tryParse('${row[key]}') ?? 0)).round();
  String amount(int sum) => (sum / 100).toStringAsFixed(2);
  final last = rows.map((r) => '${r['period_date'] ?? ''}').fold('', (a, b) => a.compareTo(b) > 0 ? a : b);
  String sum(String key) => amount(
    rows.fold<int>(0, (s, r) => key == 'total_debt_end' && r['period_date'] != last ? s : s + cents(r, key)),
  );
  const color = PdfColor.fromInt(0xff164566);
  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4.landscape,
      maxPages: rows.length + 2,
      margin: const pw.EdgeInsets.all(24),
      header: (ctx) => pw.Padding(
        padding: const pw.EdgeInsets.only(bottom: 8),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text(
              title,
              style: pw.TextStyle(font: bold, fontSize: 13, color: color),
            ),
            pw.Text(
              'Локальная копия · документов: ${rows.length} · стр. ${ctx.pageNumber}',
              style: const pw.TextStyle(fontSize: 9),
            ),
          ],
        ),
      ),
      build: (ctx) => [
        if (rows.isNotEmpty)
          pw.TableHelper.fromTextArray(
            headers: const [
              'Л/С',
              'ФИО',
              'Адрес',
              'Период',
              'Начислено',
              'Перерасчёт',
              'Оплачено',
              'Долг нач.',
              'Долг кон.',
              'Дом',
            ],
            headerStyle: pw.TextStyle(font: bold, fontSize: 8, color: PdfColors.white),
            headerDecoration: const pw.BoxDecoration(color: color),
            cellStyle: const pw.TextStyle(fontSize: 8),
            cellPadding: const pw.EdgeInsets.all(3),
            cellAlignments: {for (var i = 4; i <= 8; i++) i: pw.Alignment.centerRight},
            border: pw.TableBorder.all(width: .35, color: PdfColors.blueGrey200),
            oddRowDecoration: const pw.BoxDecoration(color: PdfColors.blueGrey50),
            defaultColumnWidth: const pw.FlexColumnWidth(),
            columnWidths: const {
              1: pw.FlexColumnWidth(1.7),
              2: pw.FlexColumnWidth(2),
              9: pw.FlexColumnWidth(1.6),
            },
            data: [
              for (final row in rows)
                [
                  row['account_number'] ?? '',
                  row['fio'] ?? '',
                  row['address'] ?? '',
                  _day(row['period_date']),
                  for (final field in keys) amount(cents(row, field)),
                  row['location_name'] ?? '',
                ],
            ],
          ),
        pw.SizedBox(height: 10),
        pw.Text(
          'Начислено ${sum(keys[0])} ₽    Перерасчёт ${sum(keys[1])} ₽    Оплачено ${sum(keys[2])} ₽',
          style: pw.TextStyle(font: bold, fontSize: 10),
        ),
        if (last.isNotEmpty)
          pw.Text(
            'Сальдо за последний месяц (${_day(last)})  ${sum(keys.last)} ₽',
            style: const pw.TextStyle(fontSize: 10),
          ),
      ],
    ),
  );
  return doc.save();
}
