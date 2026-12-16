import 'package:universal_io/universal_io.dart';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../utils/platform_info.dart';
import '../utils/safe_filename.dart';
import '../utils/web_download.dart';

/// Кроссплатформенный экспорт файлов.
/// - Web: браузерное скачивание через Blob.
/// - Desktop (Windows/Linux/macOS): диалог «Сохранить как».
/// - Mobile (iOS/Android): share sheet.
class FileExportHelper {
  static bool get _isDesktop => AppPlatform.isDesktop;

  /// Мобильное меню «Поделиться» не возвращает путь даже при успехе.
  static bool exportCancelled(String? result) =>
      !kIsWeb && _isDesktop && result == null;

  /// Кроссплатформенный экспорт из байтов (работает на Web, Desktop и Mobile).
  /// Возвращает путь/имя сохранённого файла (Desktop/Web) или null (Mobile share).
  static Future<String?> exportBytes({
    required Uint8List bytes,
    required String fileName,
    String? mimeType,
    String? subject,
  }) async {
    final cleanName = safeFileName(fileName);
    if (kIsWeb) {
      await triggerWebDownload(bytes, cleanName, mimeType: mimeType);
      return cleanName;
    }
    final dir = await getTemporaryDirectory();
    final tmpFile = File('${dir.path}${AppPlatform.pathSeparator}$cleanName');
    await tmpFile.writeAsBytes(bytes, flush: true);
    return exportFile(
      sourceFile: tmpFile,
      fileName: cleanName,
      mimeType: mimeType,
      subject: subject,
    );
  }

  /// Экспорт уже записанного файла: на десктопе — «Сохранить как», на мобильных — share.
  static Future<String?> exportFile({
    required File sourceFile,
    required String fileName,
    String? mimeType,
    String? subject,
  }) async {
    if (kIsWeb) {
      final bytes = await sourceFile.readAsBytes();
      await triggerWebDownload(bytes, safeFileName(fileName), mimeType: mimeType);
      return safeFileName(fileName);
    }
    if (_isDesktop) {
      return _saveFileDesktop(sourceFile, fileName);
    } else {
      await _shareMobile(sourceFile, mimeType, subject);
      return null;
    }
  }

  /// Десктоп: диалог "Сохранить как" через FilePicker.
  static Future<String?> _saveFileDesktop(File sourceFile, String fileName) async {
    final cleanName = safeFileName(fileName);
    final dotIdx = cleanName.lastIndexOf('.');
    final ext = (dotIdx > 0 && dotIdx < cleanName.length - 1)
        ? cleanName.substring(dotIdx + 1).toLowerCase()
        : null;

    final outputPath = await FilePicker.saveFile(
      dialogTitle: 'Сохранить отчёт',
      fileName: cleanName,
      type: ext != null ? FileType.custom : FileType.any,
      allowedExtensions: ext != null ? [ext] : null,
    );

    if (outputPath == null) return null; // Пользователь отменил

    var finalPath = outputPath;
    if (ext != null && !finalPath.toLowerCase().endsWith('.$ext')) {
      finalPath = '$finalPath.$ext';
    }

    final outputFile = File(finalPath);
    await sourceFile.copy(outputFile.path);

    // На Windows — открываем проводник с выделением файла
    await AppPlatform.revealFileInExplorer(outputFile.path);

    return outputFile.path;
  }

  /// Мобильный: share sheet.
  /// sharePositionOrigin нужен для iPad — без него crash.
  static Future<void> _shareMobile(File sourceFile, String? mimeType, String? subject) async {
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(sourceFile.path, mimeType: mimeType)],
        subject: subject,
        sharePositionOrigin: const Rect.fromLTWH(0, 0, 100, 100),
      ),
    );
  }
}
