import 'package:universal_io/universal_io.dart';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../database/database.dart';
import 'base_api_service.dart';
import 'file_export_helper.dart';
import 'full_dump_platform_stub.dart'
    if (dart.library.io) 'full_dump_platform_native.dart';

export 'full_dump_platform_stub.dart'
    show LocalDumpArtifact, LocalDumpVerificationException;

final fullDumpServiceProvider = Provider<FullDumpService>((ref) {
  return FullDumpService(
    dio: ref.watch(dioProvider),
    db: ref.watch(databaseProvider),
  );
});

/// Предпросмотр 100% полного серверного дампа (`GET /backups/full-dump/manifest`).
class FullDumpManifestPreview {
  final String dialect;
  final int tablesCount;
  final int totalRows;
  final int mediaFilesCount;
  final int mediaTotalBytes;
  final List<String> mediaRoots;
  final List<String> alembicRevisions;
  final Map<String, int> tables;

  const FullDumpManifestPreview({
    required this.dialect,
    required this.tablesCount,
    required this.totalRows,
    required this.mediaFilesCount,
    required this.mediaTotalBytes,
    required this.mediaRoots,
    required this.alembicRevisions,
    required this.tables,
  });

  factory FullDumpManifestPreview.fromJson(Map<String, dynamic> json) {
    final media = (json['media'] as Map?)?.cast<String, dynamic>() ?? const {};
    final rawTables = (json['tables'] as Map?) ?? const {};
    return FullDumpManifestPreview(
      dialect: json['dialect'] as String? ?? 'postgresql',
      tablesCount: (json['tables_count'] as num?)?.toInt() ?? rawTables.length,
      totalRows: (json['total_rows'] as num?)?.toInt() ?? 0,
      mediaFilesCount: (media['files_count'] as num?)?.toInt() ?? 0,
      mediaTotalBytes: (media['total_bytes'] as num?)?.toInt() ?? 0,
      mediaRoots: ((media['roots'] as List?) ?? const [])
          .map((e) => e.toString())
          .toList(),
      alembicRevisions: ((json['alembic_revisions'] as List?) ?? const [])
          .map((e) => e.toString())
          .toList(),
      tables: rawTables.map(
        (k, v) => MapEntry(k.toString(), (v as num?)?.toInt() ?? 0),
      ),
    );
  }

  String get mediaSizeLabel {
    if (mediaTotalBytes >= 1024 * 1024 * 1024) {
      return '${(mediaTotalBytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} ГБ';
    }
    if (mediaTotalBytes >= 1024 * 1024) {
      return '${(mediaTotalBytes / (1024 * 1024)).toStringAsFixed(1)} МБ';
    }
    if (mediaTotalBytes >= 1024) {
      return '${(mediaTotalBytes / 1024).round()} КБ';
    }
    return '$mediaTotalBytes Б';
  }
}

/// Результат скачивания полного серверного дампа.
class ServerFullDumpResult {
  final String fileName;
  final int? tablesCount;
  final int? totalRows;
  final int? mediaFilesCount;
  final String? exportedPath;

  const ServerFullDumpResult({
    required this.fileName,
    this.tablesCount,
    this.totalRows,
    this.mediaFilesCount,
    this.exportedPath,
  });
}

/// Сервис 100% полного дампа:
/// 1) Скачивание и сохранение серверного архива (`pg_dump` + медиа + `manifest.json` + автопроверка).
/// 2) Выгрузка 100% полной локальной SQLite БД (`VACUUM INTO` на native / динамический `sqlite_master` на web).
class FullDumpService {
  final Dio _dio;
  final AppDatabase _db;

  FullDumpService({required Dio dio, required AppDatabase db})
      : _dio = dio,
        _db = db;

  /// Предпросмотр серверного дампа без генерации архива.
  Future<FullDumpManifestPreview> fetchServerManifestPreview({
    bool includeMedia = true,
  }) async {
    final resp = await _dio.get(
      '/backups/full-dump/manifest',
      queryParameters: {'include_media': includeMedia},
      options: Options(receiveTimeout: const Duration(minutes: 2)),
    );
    return FullDumpManifestPreview.fromJson(
      (resp.data as Map).cast<String, dynamic>(),
    );
  }

  /// Скачивает 100% полный ZIP-дамп сервера (`GET /backups/full-dump`) и сохраняет/делится им.
  Future<ServerFullDumpResult> downloadAndExportServerFullDump({
    bool includeMedia = true,
    void Function(double? progress)? onProgress,
  }) async {
    final stamp = _formatStamp(DateTime.now());
    var fileName = 'full_dump_$stamp.zip';

    if (kIsWeb) {
      final resp = await _dio.get<List<int>>(
        '/backups/full-dump',
        queryParameters: {'include_media': includeMedia},
        options: Options(
          responseType: ResponseType.bytes,
          receiveTimeout: const Duration(minutes: 15),
        ),
        onReceiveProgress: (received, total) {
          onProgress?.call(total > 0 ? received / total : null);
        },
      );

      final rawBytes = Uint8List.fromList(resp.data ?? const []);
      _validateZipHeader(rawBytes);

      fileName = _extractFileName(resp.headers, fallback: fileName);
      final saved = await FileExportHelper.exportBytes(
        bytes: rawBytes,
        fileName: fileName,
        mimeType: 'application/zip',
        subject: 'Полный дамп БД сервера ($fileName)',
      );

      return ServerFullDumpResult(
        fileName: fileName,
        tablesCount: int.tryParse(resp.headers.value('x-dump-tables-count') ?? ''),
        totalRows: int.tryParse(resp.headers.value('x-dump-total-rows') ?? ''),
        mediaFilesCount: int.tryParse(resp.headers.value('x-dump-media-files') ?? ''),
        exportedPath: saved,
      );
    }

    // Native / Desktop: потоковая запись на диск без OOM
    final tmpDir = await getTemporaryDirectory();
    final tmpPath = p.join(tmpDir.path, fileName);
    final resp = await _dio.download(
      '/backups/full-dump',
      tmpPath,
      queryParameters: {'include_media': includeMedia},
      options: Options(receiveTimeout: const Duration(minutes: 15)),
      onReceiveProgress: (received, total) {
        onProgress?.call(total > 0 ? received / total : null);
      },
    );

    final file = File(tmpPath);
    if (!await file.exists() || await file.length() < 4) {
      throw const LocalDumpVerificationException('Скачанный архив сервера пуст');
    }
    final headerBytes = await file.openRead(0, 4).fold<List<int>>(
      <int>[],
      (acc, chunk) => acc..addAll(chunk),
    );
    _validateZipHeader(Uint8List.fromList(headerBytes));

    fileName = _extractFileName(resp.headers, fallback: fileName);
    File exportSource = file;
    final renamedPath = p.join(tmpDir.path, fileName);
    if (renamedPath != tmpPath) {
      if (await File(renamedPath).exists()) {
        await File(renamedPath).delete();
      }
      exportSource = await file.rename(renamedPath);
    }

    final saved = await FileExportHelper.exportFile(
      sourceFile: exportSource,
      fileName: fileName,
      mimeType: 'application/zip',
      subject: 'Полный дамп БД сервера ($fileName)',
    );

    return ServerFullDumpResult(
      fileName: fileName,
      tablesCount: int.tryParse(resp.headers.value('x-dump-tables-count') ?? ''),
      totalRows: int.tryParse(resp.headers.value('x-dump-total-rows') ?? ''),
      mediaFilesCount: int.tryParse(resp.headers.value('x-dump-media-files') ?? ''),
      exportedPath: saved,
    );
  }

  /// Выгружает 100% полный локальный дамп SQLite (`VACUUM INTO` на native / динамический `sqlite_master` на web).
  Future<LocalDumpArtifact> exportLocalDatabaseDump() {
    return exportLocalDatabaseDumpPlatform(_db);
  }

  static void _validateZipHeader(Uint8List bytes) {
    if (bytes.length < 4 ||
        bytes[0] != 0x50 ||
        bytes[1] != 0x4B ||
        (bytes[2] != 0x03 && bytes[2] != 0x05)) {
      throw const LocalDumpVerificationException(
        'Сервер вернул некорректный ZIP-архив (отсутствует сигнатура PK)',
      );
    }
  }

  static String _extractFileName(Headers headers, {required String fallback}) {
    final disp = headers.value('content-disposition') ?? '';
    final match = RegExp(r'filename="?([^";]+)"?').firstMatch(disp);
    if (match != null && match.group(1) != null && match.group(1)!.trim().isNotEmpty) {
      return match.group(1)!.trim();
    }
    return fallback;
  }

  static String _formatStamp(DateTime dt) {
    String p2(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}${p2(dt.month)}${p2(dt.day)}_${p2(dt.hour)}${p2(dt.minute)}${p2(dt.second)}';
  }
}
