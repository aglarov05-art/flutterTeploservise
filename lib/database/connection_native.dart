import 'dart:io';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../services/tenant_service.dart';

QueryExecutor openAppDatabaseConnection() {
  return LazyDatabase(() async {
    final dbFolder = await getApplicationDocumentsDirectory();

    // MULTI-TENANCY: имя файла включает организацию.
    // `db.sqlite` без суффикса остаётся для сессий без организации.
    final orgId = TenantService.currentOrganizationId;
    final name = orgId == null ? 'db.sqlite' : 'db_org_$orgId.sqlite';
    final file = File(p.join(dbFolder.path, name));

    return NativeDatabase.createInBackground(file, setup: (db) {
      // Enable Write-Ahead Logging to prevent SQLite lockups during concurrent read/writes
      db.execute('PRAGMA journal_mode=WAL;');
    });
  });
}
