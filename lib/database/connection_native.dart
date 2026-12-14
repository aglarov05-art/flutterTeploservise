import 'package:universal_io/universal_io.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';


QueryExecutor openAppDatabaseConnection(int? orgId, String suffix) {
  return LazyDatabase(() async {
    final dbFolder = await getApplicationDocumentsDirectory();

    // MULTI-TENANCY: имя файла включает организацию.
    // `db.sqlite` без суффикса остаётся для сессий без организации.

    final name = orgId == null ? 'db$suffix.sqlite' : 'db_org_$orgId$suffix.sqlite';
    final file = File(p.join(dbFolder.path, name));

    return NativeDatabase.createInBackground(file, setup: (db) {
      // Enable Write-Ahead Logging to prevent SQLite lockups during concurrent read/writes
      db.execute('PRAGMA journal_mode=WAL;');
    });
  });
}
