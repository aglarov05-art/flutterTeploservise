import 'dart:io';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';

/// Обновление схемы пересоздаёт кэш, но НЕ очередь неотправленных правок.
void main() {
  test('очередь переживает обновление схемы и получает новые колонки', () async {
    final dir = await Directory.systemTemp.createTemp('teplo_migration');
    final file = File('${dir.path}/db.sqlite');

    // База «предыдущей версии»: очередь без last_error/last_attempt_at.
    final old = AppDatabase.forTesting(NativeDatabase(file));
    await old.customStatement('DROP TABLE pending_changes');
    await old.customStatement('''
      CREATE TABLE pending_changes (
        id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
        action_type TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        entity_id INTEGER NULL DEFAULT 0,
        entity_type TEXT NOT NULL,
        payload BLOB NULL,
        priority INTEGER NULL DEFAULT 1,
        retry_count INTEGER NULL DEFAULT 0,
        sync_status TEXT NOT NULL DEFAULT 'pending'
      )
    ''');
    await old.customStatement("INSERT INTO pending_changes (action_type, created_at, entity_type) "
        "VALUES ('create', 1700000000, 'incident')");
    await old.customStatement('INSERT INTO incidents (backend_id) VALUES (1)');
    await old.customStatement('PRAGMA user_version = 19');
    await old.close();

    final db = AppDatabase.forTesting(NativeDatabase(file));
    final changes = await db.select(db.pendingChanges).get();
    expect(changes, hasLength(1), reason: 'неотправленная правка не должна пропасть');
    expect(changes.single.lastError, isNull);

    // Кэш пересоздан с актуальной схемой, а таблица offline_outbox создана и готова.
    expect(await db.select(db.incidents).get(), isEmpty);
    expect(await db.select(db.httpCacheEntries).get(), isEmpty);
    expect(await db.select(db.offlineOutbox).get(), isEmpty);
    await db.close();
    await dir.delete(recursive: true);
  });

  test('offline_outbox кассы переживает обновление схемы БД без потери платежей', () async {
    final dir = await Directory.systemTemp.createTemp('teplo_outbox_mig');
    final file = File('${dir.path}/db.sqlite');

    final v20 = AppDatabase.forTesting(NativeDatabase(file));
    await v20.customStatement('''
      INSERT INTO offline_outbox (
        organization_id, user_id, idempotency_key, operation_type, title,
        endpoint, method, payload_json, status, retry_count, client_created_at, updated_at
      ) VALUES (
        10, 7, 'tx-survive-001', 'cashier_payment', 'Оплата 1500 ₽',
        '/payment-documents/1/pay', 'POST', '{"paid_heating":1500}', 'pending', 0, 1700000000, 1700000000
      )
    ''');
    await v20.customStatement('PRAGMA user_version = 20');
    await v20.close();

    final upgraded = AppDatabase.forTesting(NativeDatabase(file));
    final items = await upgraded.select(upgraded.offlineOutbox).get();
    expect(items, hasLength(1), reason: 'очередь кассы не должна удаляться при миграции');
    expect(items.single.idempotencyKey, 'tx-survive-001');
    await upgraded.close();
    await dir.delete(recursive: true);
  });
}
