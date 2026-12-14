import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/services/local_report_exports.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/offline_billing_history.dart';
import 'fake_adapter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late OfflineCacheStore store;
  late Dio dio;
  late FakeAdapter adapter;
  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    store = OfflineCacheStore(db, organizationId: 1);
    await store.ensureOwner(7);
    adapter = FakeAdapter();
    dio = fakeDio(adapter)..interceptors.add(OfflineCacheInterceptor(() => store, () => true));
    await store.markWarmed('accounts');
    await store.putRecords(OfflineCollections.orgRequisites, [
      const OfflineRecord('7', {
        'id': 7,
        'is_default': true,
        'org_name': 'Тест УК',
        'bank_name': 'Тест банк',
        'account_number': '40700000000000000000',
        'bik': '044000000',
        'corr_account': '30100000000000000000',
      }),
    ]);
    await store.putRecords(OfflineCollections.account, [
      for (var id = 1; id <= 10; id++)
        OfflineRecord('$id', {
          'id': id,
          'location_id': id == 10 ? 2 : 1,
          'account_number': 'ЛС $id',
          'fio': 'Иванов $id',
          'area': 57.6,
          'address': 'Мира $id',
        }, parentId: id == 10 ? 2 : 1),
    ]);
    await store.putRecords(OfflineCollections.paymentDocument, [
      for (var id = 1; id <= 10; id++)
        OfflineRecord('$id', {
          'id': id,
          'account_id': id,
          'period_date': '2026-10-01',
          'debt_heating_start': 350.15,
          'charged_heating': 120.0,
          'paid_heating': id == 1 ? 500 : 200,
          'debt_heating_end': id == 1 ? -29.85 : 270.15,
          'import_source': 'file',
        }, parentId: id),
      const OfflineRecord('12', {
        'id': 12,
        'account_id': 1,
        'period_date': '2026-09-01',
        'charged_heating': 120,
        'import_source': 'debt_backfill_2026-10-01',
      }, parentId: 1),
      const OfflineRecord('13', {
        'id': 13,
        'account_id': 2,
        'period_date': '2026-09-01',
        'charged_hot_water': 200,
        'import_source': 'file',
      }, parentId: 2),
      const OfflineRecord('14', {
        'id': 14,
        'account_id': 1,
        'period_date': '2026-08-01',
        'charged_heating': 120,
        'import_source': 'debt_backfill_2026-10-01',
      }, parentId: 1),
    ]);
  });
  tearDown(() async {
    expect(adapter.calls, isEmpty);
    dio.close(force: true);
    await db.close();
  });
  test('Сводный PDF ПД, диапазоны с/по и просмотр отдельной квитанции без сети', () async {
    expect(await localReportExport(store, '/payment-documents/export/pdf', {}), isNull);
    await store.markWarmed('payment_documents_full');
    final range = {'location_id': '1', 'period_from': '2026-08', 'period_to': '2026-09'};
    final visible = (await dio.get('/payment-documents/', queryParameters: range)).data;
    expect(visible['total'], 1);
    expect(visible['items'].single['id'], 13);
    final history = (await dio.get(
      '/payment-documents/',
      queryParameters: {...range, 'include_backfill': true},
    )).data;
    expect(history['total'], 3);
    for (final path in ['/payment-documents/export/pdf', '/receipts/preview/3']) {
      final res = await dio.get<List<int>>(
        path,
        queryParameters: range,
        options: Options(responseType: ResponseType.bytes),
      );
      expect(latin1.decode(res.data!), startsWith('%PDF'));
      expect(res.headers.value('content-type'), 'application/pdf');
    }
  });
  test('Оценка разбивки сохраняет копейки, границы сезона и реальные прежние ПД', () async {
    await store.markWarmed('payment_documents_full');
    final summary = await OfflineBillingHistory.estimate(
      store,
      anchor: DateTime(2026, 10),
      location: 1,
      services: ['heating'],
      depth: 12,
      heatingSeasonOnly: true,
    );
    expect(summary!['accounts_processed'], 7);
    expect(summary['accounts_skipped_has_history'], 1);
    expect(summary['accounts_skipped_protected'], 1);
    expect(summary['months_created'], 21);
    expect(summary['total_debt_distributed'], 2451.05);
    expect(summary['sample_accounts'].first['oldest_month_amount'], 110.15);
    expect(summary['latest_label'], contains('2026'));
    expect(await store.countServerRecords(OfflineCollections.paymentDocument), 13);
  });

  test('Неполная история не подменяет серверный PDF, пустая адресная база открывается', () async {
    expect(await localReportExport(store, '/receipts/by-location/1', {}), isNull);
    final info = await dio.get('/accounts/bulk-generate/candidates');
    expect(info.data['houses'], isEmpty);
  });
  test(
    'Сводка по дому исключает расчётные документы из смешанных периодов и восстанавливает архив',
    () async {
      await store.markWarmed('payment_documents_full');
      Future<List<dynamic>> periods(bool include) async => (await dio.get(
        '/tariffs/billing-periods',
        queryParameters: {'location_id': 1, 'include_backfill': include},
      )).data;
      final visible = await periods(false);
      expect(visible.length, 2);
      expect(visible.first['docs_count'], 9);
      expect(visible.first['opening_debt_total'], 3151.35);
      expect(visible.first['debt_backfill_periods_count'], 2);
      expect(visible.first['hidden_backfill_periods_count'], 1);
      expect(visible.last['is_closed'], true);
      expect(visible.last['total_charged'], 200);
      final all = await periods(true);
      expect(all.length, 3);
      expect(all[1]['total_charged'], 320);
      expect(all[2]['is_backfill_only'], true);
      expect(all[2]['can_undo_debt_backfill'], false);
    },
  );
  test('Квитанция, сумма QR и предпросмотр меняются при оплате до отправки, без повторного вычета', () async {
    await store.markWarmed('payment_documents_full');
    Future<dynamic> invoice() async => (await dio.get(
      '/receipts/batch-data',
      queryParameters: {'account_id': 'ЛС 3', 'period': '2026-10'},
    )).data['items'].single;
    expect((await invoice())['qr_string'], contains('Sum=27015'));
    final now = DateTime.now();
    await db
        .into(db.offlineOutbox)
        .insert(
          OfflineOutboxCompanion.insert(
            organizationId: const Value(1),
            userId: const Value(7),
            idempotencyKey: 'payment-3',
            operationType: 'cashier_payment',
            title: 'Оплата',
            endpoint: '/payment-documents/3/pay',
            payloadJson: '{"paid_heating":50}',
            docId: const Value(3),
            amount: const Value(50),
            clientCreatedAt: now,
            updatedAt: now,
          ),
        );
    final pending = await invoice();
    expect(pending['total_debt'], 220.15);
    expect(pending['is_offline_pending'], true);
    expect(pending['qr_string'], contains('Sum=22015'));
    expect(pending['qr_bytes'], isNotEmpty);
    await store.putRecords(OfflineCollections.cashierOperation, [
      const OfflineRecord('101', {
        'id': 101,
        'payment_document_id': 3,
        'client_tx_id': 'payment-3',
      }, parentId: 3),
    ]);
    expect((await invoice())['is_offline_pending'], false);
    final credit = (await dio.get(
      '/receipts/batch-data',
      queryParameters: {'account_id': 'ЛС 1'},
    )).data['items'].single;
    expect(credit['qr_string'], isNull);
    expect(credit['overpayment'], 29.85);
  });
  test(
    'Все шаблоны печати по дому, выбор страниц и квитанция по номеру ЛС возвращают PDF без сети',
    () async {
      await store.markWarmed('payment_documents_full');
      for (final (template, n, count) in [
        ('standard', 4, 3),
        ('compact', 1, 5),
        ('bank', 6, 2),
        ('epd43', 8, 2),
      ]) {
        final res = await dio.get(
          '/receipts/by-location/1',
          queryParameters: {
            'period': '2026-10',
            'template': template,
            'per_page': n,
            'orientation': n == 6 ? 'landscape' : 'portrait',
          },
          options: Options(responseType: ResponseType.bytes),
        );
        final text = latin1.decode(res.data as List<int>);
        expect(text, startsWith('%PDF'));
        expect(RegExp(r'/Type\s*/Page\b').allMatches(text).length, count);
      }
      for (final path in ['/receipts/by-account/${Uri.encodeComponent('ЛС 2')}', '/receipts/by-location/1']) {
        final pdf = await localReportExport(store, path, {'page_from': '1', 'page_to': '1'});
        expect(RegExp(r'/Type\s*/Page\b').allMatches(latin1.decode(pdf!)).length, 1);
      }
      expect(await localReportExport(store, '/receipts/by-location/2', {'page_from': '3'}), isNull);
    },
  );
}
