import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/database.dart';

final offlineBlobStoreProvider = Provider<OfflineBlobStore>(
  (ref) => OfflineBlobStore(ref.watch(databaseProvider)),
);

class OfflineBlob {
  final Uint8List bytes;
  final String? name;
  final String? mimeType;
  final DateTime savedAt;

  const OfflineBlob(this.bytes, this.name, this.mimeType, this.savedAt);
}

/// SQLite is backed by the same scoped Drift database on Web and native.
/// Pinned files belong to the outbox and must survive eviction and logout.
class OfflineBlobStore {
  final AppDatabase _db;
  final int maxCacheBytes;

  OfflineBlobStore(this._db, {this.maxCacheBytes = 256 * 1024 * 1024});

  // This may be called inside a transaction which rolls back. Do not memoize
  // a successful CREATE until that transaction has actually committed.
  Future<void> _ensureTable() => _db.customStatement('''
    CREATE TABLE IF NOT EXISTS offline_blobs (
      blob_key TEXT PRIMARY KEY,
      bytes BLOB NOT NULL,
      name TEXT,
      mime_type TEXT,
      saved_at INTEGER NOT NULL,
      last_access INTEGER NOT NULL,
      pinned INTEGER NOT NULL DEFAULT 0
    )
  ''');

  Future<void> put(
    String key,
    Uint8List bytes, {
    String? name,
    String? mimeType,
    bool pinned = false,
  }) async {
    if (!pinned && bytes.length > maxCacheBytes) return;
    await _db.transaction(() async {
      await _ensureTable();
      final now = DateTime.now().microsecondsSinceEpoch;
      await _db.customStatement(
        '''
        INSERT INTO offline_blobs (blob_key, bytes, name, mime_type, saved_at, last_access, pinned)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(blob_key) DO UPDATE SET
          bytes = excluded.bytes, name = excluded.name, mime_type = excluded.mime_type,
          saved_at = excluded.saved_at, last_access = excluded.last_access, pinned = excluded.pinned
        WHERE offline_blobs.pinned = 0
      ''',
        [key, bytes, name, mimeType, now, now, pinned ? 1 : 0],
      );
      if (!pinned) {
        await _db.customStatement(
          '''
          DELETE FROM offline_blobs WHERE blob_key IN (
            SELECT blob_key FROM (
              SELECT blob_key,
                SUM(length(bytes)) OVER (ORDER BY last_access DESC, rowid DESC) AS total
              FROM offline_blobs WHERE pinned = 0
            ) WHERE total > ?
          )
        ''',
          [maxCacheBytes],
        );
      }
    });
  }

  Future<OfflineBlob?> get(String key) async {
    await _ensureTable();
    final row = await _db
        .customSelect(
          'SELECT * FROM offline_blobs WHERE blob_key = ?',
          variables: [Variable.withString(key)],
        )
        .getSingleOrNull();
    if (row == null) return null;
    if (row.read<int>('pinned') == 0) {
      await _db.customStatement(
        'UPDATE offline_blobs SET last_access = ? WHERE blob_key = ?',
        [DateTime.now().microsecondsSinceEpoch, key],
      );
    }
    return OfflineBlob(
      row.read<Uint8List>('bytes'),
      row.readNullable<String>('name'),
      row.readNullable<String>('mime_type'),
      DateTime.fromMicrosecondsSinceEpoch(
        row.read<int>('saved_at'),
        isUtc: true,
      ),
    );
  }

  Future<void> delete(String key) async {
    await _ensureTable();
    await _db.customStatement('DELETE FROM offline_blobs WHERE blob_key = ?', [
      key,
    ]);
  }

  Future<void> clearCache() async {
    await _ensureTable();
    await _db.customStatement('DELETE FROM offline_blobs WHERE pinned = 0');
  }
}
