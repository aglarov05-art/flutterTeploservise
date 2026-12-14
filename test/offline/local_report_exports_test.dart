import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/services/local_report_exports.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:xml/xml.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late OfflineCacheStore store;
  const archive = '/archives/export/2026-12';
  const register = '/payment-documents/reports/payments-register/export';
  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    store = OfflineCacheStore(db);
    await store.putRecords(OfflineCollections.paymentDocument, [
      const OfflineRecord('5', {
        'id': 5,
        'period_date': '2026-12-01',
        'account_id': 3,
        'account_number': '0003',
        'fio': 'Иванов "А" & сын',
        'address': 'Мира, 4',
        'area': 53,
        'charged_heating': 122.12,
        'paid_heating': 30.5,
        'debt_heating_end': 91.62,
      }, parentId: 3),
      const OfflineRecord('6', {
        'id': 6,
        'period_date': '2026-11-01',
        'account_id': 3,
        'account_number': '0003',
        'charged_heating': 456,
      }, parentId: 3),
    ]);
  });
  tearDown(() => db.close());

  test('При частичном снимке выгрузки не подменяют файл с сервера', () async {
    expect(await localReportExport(store, archive, {}), isNull);
    expect(await localReportExport(store, register, {}), isNull);
    expect(await localReportExport(store, '/incident-reports/period', {'format': 'pdf'}), isNull);
    expect(await localReportExport(store, '/archives/export/2026-13', {}), isNull);
  });

  test('Архив содержит только месяц запроса, девять полей и CSV UTF-8 с BOM', () async {
    await store.markWarmed('payment_documents_full');
    final bytes = await localReportExport(store, archive, {'format': 'json', 'limit': '0'});
    final row = (jsonDecode(utf8.decode(bytes!)) as List).single as Map;
    expect(row.length, 9);
    expect(row['account_number'], '0003');
    expect(row['charged_total'], 122.12);
    expect(row['paid_total'], 30.5);
    expect(row['debt_end'], 91.62);
    final csv = (await localReportExport(store, archive, {'format': 'csv'}))!;
    expect(csv.take(3), [0xef, 0xbb, 0xbf]);
    expect(utf8.decode(csv), contains('"Иванов ""А"" & сын","Мира, 4"'));
  });

  test('В XLSX сохраняются номера ЛС, числовые суммы, фильтры и формула итогов', () async {
    await store.putRecords(OfflineCollections.cashierOperation, [
      for (final (id, amount) in [(1, 12.01), (2, 18.49), (3, 1.10)])
        OfflineRecord('$id', {
          'id': id,
          'payment_document_id': 5,
          'amount': amount,
          'payment_date': id == 3 ? '2026-11-01' : '2026-12-12',
          'operation_type': 'payment',
          'service': '=A1',
          'created_by_name': 'Роман <кассир>',
        }, parentId: 5),
    ]);
    await store.markWarmed('cashier_operations');
    await store.markWarmed('xls_payment_details');
    final bytes = await localReportExport(store, register, {'limit': '1', 'date_from': '2026-12-01'});
    final zip = ZipDecoder().decodeBytes(bytes!, verify: true);
    expect(zip.files.length, 6);
    final xml = {for (final part in zip.files) part.name: XmlDocument.parse(utf8.decode(part.content))};
    final sheet = xml['xl/worksheets/sheet1.xml']!;
    XmlElement cell(String ref) => sheet.findAllElements('c').singleWhere((e) => e.getAttribute('r') == ref);
    expect(cell('G5').innerText, '0003');
    expect(cell('H5').innerText, 'Иванов "А" & сын');
    expect(cell('L5').getAttribute('t'), 'inlineStr');
    expect(cell('L5').innerText, '=A1');
    expect(cell('N5').innerText, 'Роман <кассир>');
    expect(sheet.findAllElements('f').single.innerText, 'SUBTOTAL(9,M5:M6)');
    expect(cell('M7').getElement('v')?.innerText, '30.5');
    expect(sheet.findAllElements('autoFilter').single.getAttribute('ref'), 'A4:O6');
  });

  test('Отчёты по инцидентам формируются с кириллицей без сетевых шрифтов', () async {
    await db
        .into(db.incidents)
        .insert(
          IncidentsCompanion.insert(
            backendId: const Value(5),
            type: const Value('Остановка подачи тепла'),
            startedAt: Value(DateTime.utc(2026, 12, 12, 15)),
            status: const Value('open'),
            details: const Value('Ожидаем ответ диспетчера'),
          ),
        );
    for (final (path, query) in [
      ('/incident-reports/shift', {'shift_date': '2026-12-12', 'compact': 'true', 'engineer_id': '3'}),
      ('/incident-reports/period', {'date_from': '2026-12-12', 'date_to': '2026-12-13'}),
    ]) {
      final pdf = (await localReportExport(store, path, {...query, 'format': 'pdf'}))!;
      expect(ascii.decode(pdf.take(5).toList()), '%PDF-');
      expect(pdf.length, greaterThan(5000));
    }
  });
}
