import 'dart:convert';
import 'dart:isolate';
import 'package:universal_io/universal_io.dart';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../database/database.dart';
import 'file_export_helper.dart';
import 'full_dump_platform_stub.dart'
    show
        LocalDumpArtifact,
        LocalDumpVerificationException,
        inspectDriftTablesAndCounts;

export 'full_dump_platform_stub.dart'
    show
        LocalDumpArtifact,
        LocalDumpVerificationException,
        inspectDriftTablesAndCounts,
        quoteSqliteIdentifier;

/// Результат локальной сборки ZIP-архива дампа на диске (используется и в тестах).
class NativeLocalDumpPackage {
  final File zipFile;
  final Directory tempDir;
  final String fileName;
  final Map<String, dynamic> manifest;

  const NativeLocalDumpPackage({
    required this.zipFile,
    required this.tempDir,
    required this.fileName,
    required this.manifest,
  });
}

/// Открывает снятый файл SQLite отдельным соединением и сверяет:
/// 1) `PRAGMA integrity_check == ok`;
/// 2) 100% совпадение списка таблиц из `sqlite_master`;
/// 3) точное совпадение `COUNT(*)` для каждой таблицы.
Future<Map<String, dynamic>> verifySqliteDumpFile({
  required File dumpFile,
  required Map<String, int> expectedTableCounts,
}) async {
  if (!await dumpFile.exists() || await dumpFile.length() == 0) {
    throw const LocalDumpVerificationException(
      'Файл дампа SQLite отсутствует или пуст',
    );
  }

  // Проверка может читать весь файл. Изолят владеет собственным соединением,
  // не блокирует интерфейс и не должен мигрировать проверяемую копию.
  final path = dumpFile.path;
  return Isolate.run(() => _verifySnapshot(path, expectedTableCounts));
}

Future<Map<String, dynamic>> _verifySnapshot(
  String path,
  Map<String, int> expectedTableCounts,
) async {
  final verifyDb = AppDatabase.forTesting(NativeDatabase(
    File(path),
    enableMigrations: false,
    setup: (sqlite) => sqlite.execute('PRAGMA query_only = ON'),
  ));
  try {
    final integrityRows = await verifyDb.customSelect('PRAGMA integrity_check').get();
    final integrityValue = integrityRows.map((row) => row.data.values.first).join(', ').toLowerCase();
    if (integrityValue != 'ok') {
      throw LocalDumpVerificationException(
        'SQLite integrity_check провален: $integrityValue',
      );
    }

    final actualCounts = await inspectDriftTablesAndCounts(verifyDb);
    final missingTables = expectedTableCounts.keys
        .where((t) => !actualCounts.containsKey(t))
        .toList()
      ..sort();
    if (missingTables.isNotEmpty) {
      throw LocalDumpVerificationException(
        'В дампе отсутствуют таблицы: ${missingTables.join(', ')}',
      );
    }
    final unexpected = actualCounts.keys.where((name) => !expectedTableCounts.containsKey(name));
    if (unexpected.isNotEmpty) {
      throw LocalDumpVerificationException(
        'В дампе есть таблицы вне манифеста: ${unexpected.join(', ')}',
      );
    }

    final mismatches = <String, Map<String, int>>{};
    for (final entry in expectedTableCounts.entries) {
      final actual = actualCounts[entry.key] ?? -1;
      if (actual != entry.value) {
        mismatches[entry.key] = {'expected': entry.value, 'actual': actual};
      }
    }
    if (mismatches.isNotEmpty) {
      throw LocalDumpVerificationException(
        'Расхождение COUNT(*) по таблицам: $mismatches',
      );
    }

    return {
      'verified': true,
      'method': 'sqlite_vacuum_into_independent_verify',
      'integrity_check': 'ok',
      'schema_tables_count': expectedTableCounts.length,
      'dump_tables_count': actualCounts.length,
      'missing_tables': const <String>[],
      'row_count_mismatches': const <String, dynamic>{},
    };
  } finally {
    await verifyDb.close();
  }
}

/// Создаёт 100% полный, самопроверенный локальный ZIP-архив через `VACUUM INTO`
/// + `manifest.json` + локальные медиафайлы (если переданы или найдены).
///
/// Вызывающий обязан удалить `result.tempDir` после экспорта.
Future<NativeLocalDumpPackage> createVerifiedLocalDumpZip(
  AppDatabase db, {
  Directory? workRootDir,
  List<Directory>? extraMediaDirs,
}) async {
  final root = workRootDir ?? await getTemporaryDirectory();
  final tempDir = await root.createTemp('teplo_local_dump_');

  try {
    // 1. Динамически собираем 100% таблиц из sqlite_master и COUNT(*) каждой
    final expectedCounts = await inspectDriftTablesAndCounts(db);

    // 2. Атомарно сбрасываем WAL и копируем БД целиком через VACUUM INTO
    final dumpPath = p.join(tempDir.path, 'database.sqlite');
    final escapedPath = dumpPath.replaceAll("'", "''");
    await db.customStatement("VACUUM INTO '$escapedPath'");
    final dumpFile = File(dumpPath);

    // 3. Строгая автопроверка полноты дампа в отдельном соединении
    final verification = await verifySqliteDumpFile(
      dumpFile: dumpFile,
      expectedTableCounts: expectedCounts,
    );

    final dumpBytes = await dumpFile.readAsBytes();
    final dumpSha256 = sha256.convert(dumpBytes).toString();

    final archive = Archive()
      ..addFile(ArchiveFile('database.sqlite', dumpBytes.length, dumpBytes));

    // 4. Собираем локальные медиафайлы/вложения (если есть)
    final mediaDirs = extraMediaDirs ?? await _discoverDefaultLocalMediaDirs();
    var mediaFilesCount = 0;
    var mediaTotalBytes = 0;
    final mediaRootNames = <String>[];

    for (final dir in mediaDirs) {
      if (!await dir.exists()) continue;
      final rootName = p.basename(dir.path);
      mediaRootNames.add(rootName);
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final baseName = p.basename(entity.path);
        if (baseName.endsWith('.tmp') || baseName == '.DS_Store') continue;
        final relPath = p.relative(entity.path, from: dir.path).replaceAll('\\', '/');
        if (relPath.startsWith('..')) continue;
        final bytes = await entity.readAsBytes();
        archive.addFile(
          ArchiveFile('media/$rootName/$relPath', bytes.length, bytes),
        );
        mediaFilesCount += 1;
        mediaTotalBytes += bytes.length;
      }
    }

    final now = DateTime.now().toUtc();
    final stamp = _formatStamp(now);
    final fileName = 'local_dump_$stamp.zip';

    final manifest = <String, dynamic>{
      'format_version': 1,
      'created_at': now.toIso8601String(),
      'dialect': 'sqlite',
      'schema_version': db.schemaVersion,
      'dump_file': 'database.sqlite',
      'dump_sha256': dumpSha256,
      'dump_size_bytes': dumpBytes.length,
      'tables_count': expectedCounts.length,
      'total_rows': expectedCounts.values.fold<int>(0, (a, b) => a + b),
      'tables': expectedCounts,
      'media': {
        'included': mediaFilesCount > 0,
        'files_count': mediaFilesCount,
        'total_bytes': mediaTotalBytes,
        'roots': mediaRootNames..sort(),
      },
      'verification': verification,
    };

    final manifestBytes = Uint8List.fromList(
      utf8.encode(const JsonEncoder.withIndent('  ').convert(manifest)),
    );
    archive.addFile(ArchiveFile('manifest.json', manifestBytes.length, manifestBytes));

    final zipBytes = Uint8List.fromList(ZipEncoder().encode(archive));
    final zipFile = File(p.join(tempDir.path, fileName));
    await zipFile.writeAsBytes(zipBytes, flush: true);

    // 5. Самопроверка целостности ZIP-архива
    final decoded = ZipDecoder().decodeBytes(zipBytes);
    final names = decoded.files.map((f) => f.name).toSet();
    if (!names.contains('manifest.json') || !names.contains('database.sqlite')) {
      throw const LocalDumpVerificationException(
        'ZIP-архив не содержит обязательных файлов manifest.json или database.sqlite',
      );
    }

    // Удаляем промежуточный несжатый файл, оставляем ZIP
    if (await dumpFile.exists()) {
      await dumpFile.delete();
    }

    return NativeLocalDumpPackage(
      zipFile: zipFile,
      tempDir: tempDir,
      fileName: fileName,
      manifest: manifest,
    );
  } catch (_) {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
    rethrow;
  }
}

/// Распаковывает ZIP-дамп в пустую директорию, восстанавливает SQLite БД и сверяет
/// 100% таблиц, `COUNT(*)` и количество медиафайлов против `manifest.json`.
Future<Map<String, dynamic>> restoreAndVerifyLocalDumpZip({
  required File zipFile,
  required Directory targetDir,
}) async {
  if (!await targetDir.exists()) {
    await targetDir.create(recursive: true);
  }
  final zipBytes = await zipFile.readAsBytes();
  final archive = ZipDecoder().decodeBytes(zipBytes);

  ArchiveFile? manifestEntry;
  ArchiveFile? dumpEntry;
  var restoredMediaFiles = 0;

  for (final file in archive.files) {
    if (!file.isFile) continue;
    if (file.name == 'manifest.json') {
      manifestEntry = file;
    } else if (file.name == 'database.sqlite') {
      dumpEntry = file;
    } else if (file.name.startsWith('media/')) {
      final rel = file.name.substring('media/'.length);
      if (rel.contains('..')) {
        throw LocalDumpVerificationException('Небезопасный путь в архиве: ${file.name}');
      }
      final out = File(p.join(targetDir.path, 'media', rel));
      await out.parent.create(recursive: true);
      await out.writeAsBytes(file.content as List<int>, flush: true);
      restoredMediaFiles += 1;
    }
  }

  if (manifestEntry == null || dumpEntry == null) {
    throw const LocalDumpVerificationException(
      'В архиве отсутствует manifest.json или database.sqlite',
    );
  }

  final manifest = jsonDecode(
    utf8.decode(manifestEntry.content as List<int>),
  ) as Map<String, dynamic>;

  final dumpContent = Uint8List.fromList(dumpEntry.content as List<int>);
  final actualSha = sha256.convert(dumpContent).toString();
  if (manifest['dump_sha256'] != null && actualSha != manifest['dump_sha256']) {
    throw LocalDumpVerificationException(
      'SHA-256 файла database.sqlite не совпал с manifest.json',
    );
  }

  final restoredDbFile = File(p.join(targetDir.path, 'restored.sqlite'));
  await restoredDbFile.writeAsBytes(dumpContent, flush: true);

  final expectedTables = ((manifest['tables'] as Map?) ?? const {})
      .map((k, v) => MapEntry(k.toString(), (v as num).toInt()));

  final verification = await verifySqliteDumpFile(
    dumpFile: restoredDbFile,
    expectedTableCounts: expectedTables,
  );

  final expectedMedia = ((manifest['media'] as Map?)?['files_count'] as num?)?.toInt() ?? 0;
  if (restoredMediaFiles != expectedMedia) {
    throw LocalDumpVerificationException(
      'Не совпало число медиафайлов: ожидалось $expectedMedia, распаковано $restoredMediaFiles',
    );
  }

  return {
    'manifest': manifest,
    'verification': verification,
    'restored_db_path': restoredDbFile.path,
    'restored_media_count': restoredMediaFiles,
  };
}

Future<List<Directory>> _discoverDefaultLocalMediaDirs() async {
  try {
    final docs = await getApplicationDocumentsDirectory();
    final candidates = [
      Directory(p.join(docs.path, 'photos')),
      Directory(p.join(docs.path, 'attachments')),
      Directory(p.join(docs.path, 'offline_media')),
    ];
    final existing = <Directory>[];
    for (final c in candidates) {
      if (await c.exists()) existing.add(c);
    }
    return existing;
  } catch (_) {
    return const [];
  }
}

/// Native-реализация: создаёт `VACUUM INTO` ZIP-дамп и передаёт его в `FileExportHelper`.
Future<LocalDumpArtifact> exportLocalDatabaseDumpPlatform(
  AppDatabase db, {
  String? extraMediaDirPath,
}) async {
  final extraDirs = extraMediaDirPath != null ? [Directory(extraMediaDirPath)] : null;
  final pkg = await createVerifiedLocalDumpZip(db, extraMediaDirs: extraDirs);
  try {
    final exportedPath = await FileExportHelper.exportFile(
      sourceFile: pkg.zipFile,
      fileName: pkg.fileName,
      mimeType: 'application/zip',
      subject: 'Полный локальный дамп БД (${pkg.fileName})',
    );
    return LocalDumpArtifact(
      fileName: pkg.fileName,
      manifest: pkg.manifest,
      exportedPath: exportedPath,
    );
  } finally {
    // На Desktop копия уже записана в выбранный файл; на Mobile оставляем файл в temp
    // на время жизни ShareSheet (OS читает файл по пути асинхронно).
    if (!Platform.isIOS && !Platform.isAndroid) {
      if (await pkg.tempDir.exists()) {
        await pkg.tempDir.delete(recursive: true);
      }
    }
  }
}

String _formatStamp(DateTime dt) {
  String p2(int n) => n.toString().padLeft(2, '0');
  return '${dt.year}${p2(dt.month)}${p2(dt.day)}_${p2(dt.hour)}${p2(dt.minute)}${p2(dt.second)}';
}
