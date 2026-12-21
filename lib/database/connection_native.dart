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

    return openNativeCache(file);
  });
}

// Keep the last complete snapshot readable while a large offline refresh
// holds the writer. Reads within a transaction still use that transaction.
QueryExecutor openNativeCache(File file) {
  return NativeDatabase.createInBackground(file, readPool: 1, setup: (db) {
    db.execute('PRAGMA busy_timeout=5000;');
    db.execute('PRAGMA journal_mode=WAL;');
  });
}
