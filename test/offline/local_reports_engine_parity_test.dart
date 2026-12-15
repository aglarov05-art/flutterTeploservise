import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/screens/reports/report_pages.dart';

import 'fake_adapter.dart';

void main() {
  late AppDatabase db;
  late OfflineCacheStore store;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    store = OfflineCacheStore(db);
    await store.putRecords(OfflineCollections.account, [
      for (final id in [1, 2])
        OfflineRecord('$id', {
          'id': id,
          'account_number': '00$id',
          'location_id': id,
          'fio': 'Абонент $id',
        }, parentId: id),
    ]);
    await store.putRecords(OfflineCollections.paymentDocument, [
      for (final (id, account, period, start, charge, recalc, paid, end) in [
        (11, 1, '2024-01-01', 100, 100, 0, 30, 170),
        (12, 1, '2024-02-01', 170, 100, -10, 110, 150),
        (13, 2, '2024-02-01', 0, 70, 0, 100, -30),
      ])
        OfflineRecord('$id', {
          'id': id,
          'account_id': account,
          'period_date': period,
          'total_debt_start': start,
          'total_charged': charge,
          'total_recalc': recalc,
          'total_paid': paid,
          'total_debt_end': end,
          'debt_heating_start': start,
          'charged_heating': charge,
          'recalc_heating': recalc,
          'paid_heating': paid,
          'debt_heating_end': end,
        }, parentId: account),
    ]);
  });
  tearDown(() => db.close());

  test('A partial HTTP page cannot become a full report', () async {
    expect(
      await OfflineResolver.resolve(store, '/archives/summary', {}),
      isNull,
    );
    expect(
      await OfflineResolver.resolve(
        store,
        '/payment-documents/reports/turnover',
        {},
      ),
      isNull,
    );
  });

  test('Archive index covers all months, with SQL scope filtering', () async {
    await store.markWarmed('payment_documents_full');
    final summary =
        await OfflineResolver.resolve(store, '/archives/summary', {}) as Map;
    expect(summary['total_documents'], 3);
    expect(summary['total_periods'], 2);
    final periods =
        await OfflineResolver.resolve(store, '/archives/periods', {
              'location_id': '1',
            })
            as List;
    expect(periods.first['period'], '2024-02-01');
    expect(periods.first['total_paid'], 110);
    expect(periods.last['total_debt'], 170);
  });

  test(
    'Benefit norm, effective dates, service selection and tariff fallback',
    () async {
      await store.markWarmed('payment_documents_full');
      await store.markWarmed('benefits');
      await store.putRecords(OfflineCollections.account, [
        const OfflineRecord('1', {
          'id': 1,
          'area': 66,
          'residents_count': 1,
          'location_id': 1,
        }, parentId: 1),
      ]);
      await store.putRecords(OfflineCollections.benefit, [
        const OfflineRecord('3', {
          'id': 3,
          'account_id': 1,
          'services': '["heating"]',
          'beneficiaries_count': 3,
          'discount_percent': 50,
          'category': 'veteran',
          'effective_from': '2024-01-31',
        }),
        const OfflineRecord('4', {
          'id': 4,
          'account_id': 1,
          'discount_percent': 90,
          'effective_to': '2023-12-31',
        }),
      ]);
      final report =
          await OfflineResolver.resolve(store, '/benefits/summary', {}) as Map;
      expect(report['total_people'], 1);
      expect(report['total_estimated_discount_rub'], 25);
      expect(report['items'].single['doc_id'], 12);
      await store.putRecords(OfflineCollections.tariff, [
        const OfflineRecord('6', {
          'id': 6,
          'service': 'heating',
          'unit': 'per_sqm',
          'rate': 3,
          'effective_from': '2024-02-01',
        }),
      ]);
      final later =
          await OfflineResolver.resolve(store, '/benefits/summary', {
                'period_date': '2024-03-01',
              })
              as Map;
      expect(later['items'].single['charge_source'], 'tariff_fallback');
      expect(later['total_estimated_discount_rub'], 49.5);
    },
  );

  test(
    'Interval balances use endpoints, totals span pages and include negative corrections',
    () async {
      await store.markWarmed('payment_documents_full');
      final adapter = FakeAdapter();
      final dio = fakeDio(adapter)
        ..interceptors.add(OfflineCacheInterceptor(() => store, () => true));
      final pages = ReportPages(dio, 'turnover', {
        'period_from': '2024-01-01',
        'period_to': '2024-02-01',
      });
      final first = await pages.fetch(limit: 1);
      final second = await pages.fetch(offset: 1, limit: 1);
      ReportPages.checkPage(first, second);
      final totals = first['turnover']['total'];
      expect(totals['debt_start'], 100);
      expect(totals['charged'], 270);
      expect(totals['paid'], 240);
      expect(totals['recalc'], -10);
      expect(totals['debt_end'], 120);
      expect(totals['gross_debt'], 150);
      expect(totals['total_overpayment'], 30);
      expect(totals['balance_adjustment'], 0);
      expect(first['turnover']['by_service']['heating']['debt_end'], 120);
      expect(first['docs'].single['months_count'], 2);
      expect(second['docs'].single['account_number'], '002');
      final debtors = await ReportPages(dio, 'debtors', {
        'period_date': '2024-02-01',
      }).fetch();
      expect(debtors['docs'].single['account_id'], 1);
      expect(debtors['docs'].single['aging_bucket'], 'paying_partial');
      final archive = await dio.get(
        '/archives/by-period',
        queryParameters: {'period': '2024-01'},
      );
      expect(archive.data['total'], 1);
      expect(archive.data['items'].single['debt_end'], 170);
      final houses = await dio.get(
        '/payment-documents/collection-analytics',
        queryParameters: {'location_id': 2},
      );
      expect(houses.data['totals']['total_debt'], -30);
      expect(adapter.calls, isEmpty);
    },
  );

  test(
    'Register groups split checks per document, skips undone items and joins XLS bank payments',
    () async {
      await store.putRecords(OfflineCollections.cashierOperation, [
        for (final id in [1, 2, 3])
          OfflineRecord('$id', {
            'id': id,
            'operation_type': 'payment',
            'payment_document_id': 12,
            'tx_group_id': 'a',
            'payment_date': '2024-02-19',
            'amount': id == 1 ? 10.01 : 99.99,
            'is_undone': id == 3,
          }, parentId: 12),
      ]);
      await store.putRecords('xls_payment_detail', [
        const OfflineRecord('1', {
          'id': 1,
          'register_id': -1,
          'payment_document_id': 13,
          'channel': 'xls_registry',
          'payment_date': '2024-02-17',
          'amount': 100,
        }),
      ]);
      await store.markWarmed('cashier_operations');
      await store.markWarmed('xls_payment_details');
      final dio = fakeDio(FakeAdapter())
        ..interceptors.add(OfflineCacheInterceptor(() => store, () => true));
      final payments = await ReportPages(dio, 'payments-register', {
        'date_from': '2024-02-01',
      }).forPdf();
      expect(payments['total'], 210);
      expect(payments['docs'], hasLength(2));
      expect(payments['docs'].first['operations_count'], 2);
      expect(payments['by_payment_method']['bank']['amount'], 100);
      final bank = await ReportPages(dio, 'payments-register', {
        'source': 'xls',
      }).forPdf();
      expect(bank['total'], 100);
      expect(bank['docs'].single['id'], -1);
    },
  );

  test(
    'Дежурство не показывает отрицательное время при досрочной отмене',
    () async {
      final begin = DateTime.utc(2025, 1, 5, 12);
      for (final id in [1, 2, 3]) {
        await db
            .into(db.incidents)
            .insert(
              IncidentsCompanion(
                backendId: Value(id),
                type: const Value('Плановые работы'),
                status: const Value('closed'),
                startedAt: Value(begin),
                resolvedAt: Value(
                  begin.add(Duration(seconds: [-1, 0, 3660][id - 1])),
                ),
              ),
            );
      }
      final result =
          await OfflineResolver.resolve(store, '/incident-reports/shift', {
                'shift_date': '2025-01-05',
              })
              as Map;
      final durations = {
        for (final row in result['incidents']) row['id']: row['duration'],
      };
      expect(durations, {1: '—', 2: '0 ч 0 мин', 3: '1 ч 1 мин'});
    },
  );

  test(
    'Noon Moscow shift includes inherited incidents, excludes exact left close and right open',
    () async {
      final start = DateTime.utc(2025, 1, 5, 9);
      for (final i in [1, 2, 3]) {
        await db
            .into(db.incidents)
            .insert(
              IncidentsCompanion(
                backendId: Value(i),
                type: const Value('Авария'),
                status: Value(i == 2 ? 'resolved' : 'open'),
                startedAt: Value(
                  i == 3
                      ? start.add(const Duration(days: 1))
                      : start.subtract(const Duration(hours: 1)),
                ),
                finishedAt: Value(start),
              ),
            );
      }
      final data =
          await OfflineResolver.resolve(store, '/incident-reports/shift', {
                'shift_date': '2025-01-05',
              })
              as Map;
      expect(data['summary']['total'], 1);
      expect(data['summary']['inherited'], 1);
      expect(data['incidents'].single['id'], 1);
    },
  );
}
