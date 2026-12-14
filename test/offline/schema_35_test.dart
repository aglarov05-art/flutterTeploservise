import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/services/cashier_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';

import 'fake_adapter.dart';

const _indexes = {
  'my_accounts_backend_id': ['backend_id'],
  'my_accounts_location_id': ['location_id'],
  'my_accounts_loc_uuid_num': ['location_u_u_i_d', 'account_number'],
  'payment_docs_account_period': ['account_id', 'period_date'],
  'incidents_bh_status': ['boiler_house_id', 'status'],
  'incidents_pipe_seg': ['pipe_segment_id'],
  'incidents_eq_unit': ['equipment_unit_id'],
  'incident_comments_incident_created': ['incident_id', 'created_at'],
  'incident_comments_client_msg': ['client_message_id'],
  'http_cache_path': ['path'],
  'http_cache_saved_at': ['saved_at'],
  'pending_changes_status_prio': ['sync_status', 'priority', 'created_at'],
  'pending_changes_entity': ['entity_type', 'entity_id'],
};

Future<void> _checkIndexes(AppDatabase db) async {
  for (final entry in _indexes.entries) {
    final info = await db.customSelect('PRAGMA index_info(${entry.key})').get();
    expect(
      info.map((row) => row.read<String>('name')),
      entry.value,
      reason: entry.key,
    );
  }
}

void main() {
  test(
    'переход с v35 сохраняет индексы, инцидент и платёж в очереди',
    () async {
      final dir = await Directory.systemTemp.createTemp('teplo_after_35_');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/db.sqlite');
      final old = AppDatabase.forTesting(NativeDatabase(file));
      await _checkIndexes(old);
      final columns = await old
          .customSelect('PRAGMA table_info(incidents)')
          .get();
      for (final column in columns) {
        final name = column.read<String>('name');
        if (name.startsWith('gis_answer_pretrial_') ||
            name == 'account_id' ||
            name == 'gis_answer_full_text') {
          await old.customStatement(
            'ALTER TABLE incidents DROP COLUMN "$name"',
          );
        }
      }
      await old.customStatement("""
      INSERT INTO incidents (backend_id, details) VALUES (11, 'Нет отопления')
    """);
      await old.customStatement("""
      INSERT INTO offline_outbox (organization_id, user_id, idempotency_key,
        operation_type, title, endpoint, payload_json, client_created_at, updated_at)
      VALUES (3, 4, 'once-35', 'cashier_payment', 'Платёж', '/pay', '{}', 1, 1)
    """);
      await old.customStatement('PRAGMA user_version = 35');
      await old.close();
      final db = AppDatabase.forTesting(NativeDatabase(file));
      addTearDown(db.close);
      await _checkIndexes(db);
      final incident = await db.select(db.incidents).getSingle();
      expect(incident.details, 'Нет отопления');
      expect(incident.accountId, isNull);
      expect(incident.gisAnswerPretrialEnabled, isFalse);
      expect(incident.gisAnswerPretrialIncludeBreakdown, isTrue);
      expect(incident.gisAnswerPretrialAmount, isNull);
      final payment = await db.select(db.offlineOutbox).getSingle();
      expect(payment.idempotencyKey, 'once-35');
    },
  );

  for (final version in [24, 34]) {
    test(
      'v$version сохраняет обе очереди, кэш и суммы ПД при миграции',
      () async {
        final dir = await Directory.systemTemp.createTemp('teplo_35_');
        addTearDown(() => dir.delete(recursive: true));
        final file = File('${dir.path}/db.sqlite');
        final old = AppDatabase.forTesting(NativeDatabase(file));
        await _checkIndexes(old);
        for (final name in _indexes.keys) {
          await old.customStatement('DROP INDEX $name');
        }
        for (final name in [
          'debt_extra_start',
          'charged_extra',
          'paid_extra',
          'recalc_extra',
          'debt_extra_end',
          'updated_at',
        ]) {
          await old.customStatement(
            'ALTER TABLE payment_documents_local DROP COLUMN $name',
          );
        }
        await old.customStatement(
          'ALTER TABLE my_accounts DROP COLUMN location_id',
        );
        await old.customStatement(
          'ALTER TABLE incident_comments DROP COLUMN client_message_id',
        );
        await old.customStatement('DROP TABLE boiler_telemetry_latest_local');
        await old.customStatement("""
        INSERT INTO payment_documents_local (backend_id, account_id, charged_heating)
        VALUES (77, 88, 19.99)
      """);
        await old.customStatement("""
        INSERT INTO pending_changes (action_type, created_at, entity_type, payload)
        VALUES ('edit', 1700000000, 'incident', X'0102')
      """);
        await old.customStatement("""
        INSERT INTO offline_outbox (organization_id, user_id, idempotency_key,
          operation_type, title, endpoint, payload_json, client_created_at, updated_at)
        VALUES (9, 2, 'once', 'cashier_payment', 'Платёж', '/pay', '{}', 1, 1)
      """);
        await old.customStatement('PRAGMA user_version = $version');
        await old.close();

        final db = AppDatabase.forTesting(NativeDatabase(file));
        addTearDown(db.close);
        await _checkIndexes(db);
        expect(await db.select(db.boilerTelemetryLatestLocal).get(), isEmpty);
        expect((await db.select(db.pendingChanges).getSingle()).payload, [
          1,
          2,
        ]);
        expect(
          (await db.select(db.offlineOutbox).getSingle()).idempotencyKey,
          'once',
        );
        final doc = await db.select(db.paymentDocumentsLocal).getSingle();
        expect(doc.chargedHeating, 19.99);
        expect(doc.updatedAt, isNull);
        expect([
          doc.debtExtraStart,
          doc.chargedExtra,
          doc.paidExtra,
          doc.recalcExtra,
          doc.debtExtraEnd,
        ], everyElement(0));
      },
    );
  }

  test(
    'офлайн-карточка ПД хранит версию и все суммы допуслуг из JSON',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final store = OfflineCacheStore(db);
      const raw = {
        'id': 33,
        'account_id': 4,
        'updated_at': '2026-12-14T00:00:00Z',
        'debt_extra_start': 12.34,
        'charged_extra': 6.25,
        'paid_extra': 1.13,
        'recalc_extra': -0.25,
        'debt_extra_end': 17.21,
      };
      await store.putRecords(
        OfflineCollections.paymentDocument,
        OfflineResolver.paymentDocRecords([raw]),
      );
      expect(
        await store.getRecord(OfflineCollections.paymentDocument, '33'),
        raw,
      );
      final details =
          await OfflineResolver.resolve(
                store,
                '/payment-documents/33/details',
                {},
              )
              as Map;
      expect(details['updated_at'], raw['updated_at']);
      expect(details['totals'], {
        'debt_start': 12.34,
        'charged': 6.25,
        'paid': 1.13,
        'recalc': -0.25,
        'debt_end': 17.21,
      });
    },
  );

  const docKey = {
    'id': 33,
    'account_id': 4,
    'period_date': '2026-12-01',
  };
  const first = {
    ...docKey,
    'updated_at': '2026-12-14T00:00:00.123455Z',
    'debt_extra_start': 1,
    'charged_extra': 2,
    'paid_extra': 3,
    'recalc_extra': 4,
    'debt_extra_end': 4,
  };
  const updated = {
    ...docKey,
    'updated_at': '2026-12-14T03:00:00.123456+03:00',
    'debt_extra_start': 12.34,
    'charged_extra': 6.25,
    'paid_extra': 1.13,
    'recalc_extra': -0.25,
    'debt_extra_end': 17.21,
  };

  test(
    'ПД в cached_records сохраняет пять сумм extra и updated_at после обновления и перезапуска',
    () async {
      final dir = await Directory.systemTemp.createTemp('teplo_pd_cache_');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/db.sqlite');
      final db = AppDatabase.forTesting(NativeDatabase(file));
      final store = OfflineCacheStore(db);
      final adapter = FakeAdapter();
      final online = fakeDio(adapter)
        ..interceptors.add(OfflineCacheInterceptor(() => store, () => false));
      try {
        for (final doc in [first, updated]) {
          adapter.on('GET', '/api/v1/payment-documents/', (_) {
            return FakeReply(200, {
              'items': [doc],
              'total': 1,
            });
          });
          await online.get('/payment-documents/');
          expect(
            await store.getRecord(OfflineCollections.paymentDocument, '33'),
            doc,
          );
        }
      } finally {
        online.close();
        await db.close();
      }

      final reopened = AppDatabase.forTesting(NativeDatabase(file));
      addTearDown(reopened.close);
      final cache = OfflineCacheStore(reopened);
      final offlineAdapter = FakeAdapter();
      final offline = fakeDio(offlineAdapter)
        ..interceptors.add(OfflineCacheInterceptor(() => cache, () => true));
      addTearDown(offline.close);
      final cashier = CashierService(offline);
      for (var i = 0; i < 2; i++) {
        // Этот запрос и карточка никогда не сохранялись в HTTP-кэше.
        final page = await offline.get(
          '/payment-documents/',
          queryParameters: {'account_id': 4, 'latest_only': false},
        );
        expect(page.extra[offlineCacheExtraKey], isTrue);
        expect(page.data['items'], [updated]);
        final byAccount = await offline.get('/payment-documents/by-account/4');
        expect(byAccount.data, [updated]);
        final card = await cashier.getDetails(33);
        expect(card.servedFromCache, isTrue);
        expect(card.details.updatedAt, updated['updated_at']);
        final extra = card.details.services.single;
        expect(extra.isExtra, isTrue);
        expect(extra.debtStart, updated['debt_extra_start']);
        expect(extra.charged, updated['charged_extra']);
        expect(extra.paid, updated['paid_extra']);
        expect(extra.recalc, updated['recalc_extra']);
        expect(extra.debtEnd, updated['debt_extra_end']);
      }
      expect(offlineAdapter.calls, isEmpty);
      expect(
        await reopened.select(reopened.paymentDocumentsLocal).get(),
        isEmpty,
      );
    },
  );

  test('карточка ПД из HTTP-кэша уступает только более новой записи', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final store = OfflineCacheStore(db);
    final adapter = FakeAdapter();
    var offline = false;
    final dio = fakeDio(adapter)
      ..interceptors.add(OfflineCacheInterceptor(() => store, () => offline));
    addTearDown(dio.close);
    final cashier = CashierService(dio);
    adapter.on('GET', '/api/v1/payment-documents/33/details', (_) {
      return FakeReply(200, {
        'id': 33,
        'account_id': 4,
        'updated_at': first['updated_at'],
        'services': [
          {'key': 'extra_12', 'charged': 2, 'is_extra': true},
        ],
      });
    });
    await cashier.getDetails(33);
    for (final doc in [
      {...first}..remove('updated_at'),
      {...first, 'updated_at': '2026-12-14T03:00:00.123454+03:00'},
      {...first, 'updated_at': '2026-12-14T03:00:00.123455+03:00'},
      updated,
    ]) {
      offline = false;
      adapter.on('GET', '/api/v1/payment-documents/', (_) {
        return FakeReply(200, {
          'items': [doc],
          'total': 1,
        });
      });
      await dio.get('/payment-documents/');
      offline = true;
      final card = await cashier.getDetails(33);
      expect(card.servedFromCache, isTrue);
      final newer = doc == updated;
      expect(card.details.updatedAt, newer ? updated['updated_at'] : first['updated_at']);
      final extra = card.details.services.single;
      expect(extra.charged, doc['charged_extra']);
      expect(extra.key, newer ? 'extra_summary' : 'extra_12');
    }
  });
}
