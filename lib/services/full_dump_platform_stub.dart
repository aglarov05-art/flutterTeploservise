import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';

import '../database/database.dart';
import 'file_export_helper.dart';

/// Исключение автопроверки полноты локального дампа (не совпали таблицы или COUNT(*)).
class LocalDumpVerificationException implements Exception {
  final String message;
  const LocalDumpVerificationException(this.message);

  @override
  String toString() => 'LocalDumpVerificationException: $message';
}

/// Результат успешного создания и верификации локального дампа.
class LocalDumpArtifact {
  final String fileName;
  final Map<String, dynamic> manifest;
  final String? exportedPath;

  const LocalDumpArtifact({
    required this.fileName,
    required this.manifest,
    this.exportedPath,
  });
}

String quoteSqliteIdentifier(String ident) => '"${ident.replaceAll('"', '""')}"';

/// Динамический сбор 100% пользовательских таблиц из `sqlite_master` и их `COUNT(*)`.
/// Никакого ручного списка таблиц или моделей!
Future<Map<String, int>> inspectDriftTablesAndCounts(AppDatabase db) async {
  final tableRows = await db.customSelect(
    "SELECT name FROM sqlite_master "
    "WHERE type = 'table' AND name NOT LIKE 'sqlite_%' "
    "ORDER BY name",
  ).get();

  final counts = <String, int>{};
  for (final row in tableRows) {
    final name = row.read<String>('name');
    final quoted = quoteSqliteIdentifier(name);
    final countRow = await db.customSelect('SELECT COUNT(*) AS cnt FROM $quoted').getSingle();
    counts[name] = countRow.read<int>('cnt');
  }
  return counts;
}

Object? _jsonSafeValue(Object? value) {
  if (value == null || value is num || value is String || value is bool) {
    return value;
  }
  if (value is Uint8List) {
    return {'__base64__': base64Encode(value)};
  }
  if (value is DateTime) {
    return value.toIso8601String();
  }
  return value.toString();
}

/// Web-реализация локального дампа (Вариант Б: динамический обход `sqlite_master`,
/// т.к. на Web нет файловой системы для `VACUUM INTO`).
Future<LocalDumpArtifact> exportLocalDatabaseDumpPlatform(
  AppDatabase db, {
  String? extraMediaDirPath,
}) async {
  final expectedCounts = await inspectDriftTablesAndCounts(db);
  final exportedTables = <String, List<Map<String, Object?>>>{};

  for (final tableName in expectedCounts.keys) {
    final quoted = quoteSqliteIdentifier(tableName);
    final rows = await db.customSelect('SELECT * FROM $quoted').get();
    exportedTables[tableName] = rows
        .map((r) => r.data.map((k, v) => MapEntry(k, _jsonSafeValue(v))))
        .toList(growable: false);
  }

  // Автопроверка полноты: 100% таблиц и COUNT(*) каждой таблицы
  final missingTables = expectedCounts.keys
      .where((t) => !exportedTables.containsKey(t))
      .toList();
  final mismatches = <String, Map<String, int>>{};
  for (final entry in expectedCounts.entries) {
    final actual = exportedTables[entry.key]?.length ?? -1;
    if (actual != entry.value) {
      mismatches[entry.key] = {'expected': entry.value, 'actual': actual};
    }
  }
  if (missingTables.isNotEmpty || mismatches.isNotEmpty) {
    throw LocalDumpVerificationException(
      'Неполный локальный web-дамп: missing=$missingTables, mismatches=$mismatches',
    );
  }

  final dumpJsonBytes = Uint8List.fromList(
    utf8.encode(jsonEncode(exportedTables)),
  );
  final dumpSha256 = sha256.convert(dumpJsonBytes).toString();
  final now = DateTime.now().toUtc();
  final stamp = _formatStamp(now);
  final fileName = 'local_dump_web_$stamp.zip';

  final manifest = <String, dynamic>{
    'format_version': 1,
    'created_at': now.toIso8601String(),
    'dialect': 'sqlite_web_json',
    'schema_version': db.schemaVersion,
    'dump_file': 'database_tables.json',
    'dump_sha256': dumpSha256,
    'dump_size_bytes': dumpJsonBytes.length,
    'tables_count': expectedCounts.length,
    'total_rows': expectedCounts.values.fold<int>(0, (a, b) => a + b),
    'tables': expectedCounts,
    'media': {
      'included': false,
      'files_count': 0,
      'total_bytes': 0,
      'roots': const <String>[],
    },
    'verification': {
      'verified': true,
      'method': 'sqlite_master_dynamic_json_count_verify',
      'schema_tables_count': expectedCounts.length,
      'dump_tables_count': exportedTables.length,
      'missing_tables': const <String>[],
      'row_count_mismatches': const <String, dynamic>{},
    },
  };

  final manifestBytes = Uint8List.fromList(
    utf8.encode(const JsonEncoder.withIndent('  ').convert(manifest)),
  );

  final archive = Archive()
    ..addFile(ArchiveFile('database_tables.json', dumpJsonBytes.length, dumpJsonBytes))
    ..addFile(ArchiveFile('manifest.json', manifestBytes.length, manifestBytes));

  final zipEncoded = ZipEncoder().encode(archive);
  final zipBytes = Uint8List.fromList(zipEncoded);

  // Самопроверка ZIP перед отдачей
  final decoded = ZipDecoder().decodeBytes(zipBytes);
  final names = decoded.files.map((f) => f.name).toSet();
  if (!names.contains('manifest.json') || !names.contains('database_tables.json')) {
    throw const LocalDumpVerificationException(
      'ZIP-архив не содержит обязательных файлов manifest.json / database_tables.json',
    );
  }

  final savedPath = await FileExportHelper.exportBytes(
    bytes: zipBytes,
    fileName: fileName,
    mimeType: 'application/zip',
    subject: 'Полный локальный дамп БД ($fileName)',
  );

  return LocalDumpArtifact(
    fileName: fileName,
    manifest: manifest,
    exportedPath: savedPath,
  );
}

String _formatStamp(DateTime dt) {
  String p2(int n) => n.toString().padLeft(2, '0');
  return '${dt.year}${p2(dt.month)}${p2(dt.day)}_${p2(dt.hour)}${p2(dt.minute)}${p2(dt.second)}';
}
