import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:image_picker/image_picker.dart';

/// Кроссплатформенный файл для multipart-загрузки:
/// на IO хранит путь (`path`), на Web — байты (`bytes`).
class UploadFile {
  final String name;
  final String? path;
  final Uint8List? bytes;

  const UploadFile({
    required this.name,
    this.path,
    this.bytes,
  }) : assert(path != null || bytes != null);

  bool get hasBytes => bytes != null;

  /// Ключ для дедупликации в коллекциях (path на IO, name+size на Web).
  String get key => path ?? '$name:${bytes?.length ?? 0}';

  Future<MultipartFile> toMultipartFile() async {
    if (bytes != null) {
      return MultipartFile.fromBytes(bytes!, filename: name);
    }
    return MultipartFile.fromFile(path!, filename: name);
  }

  static UploadFile fromPath(String filePath, {String? name}) {
    final resolvedName = name ??
        filePath.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).last;
    return UploadFile(name: resolvedName, path: filePath);
  }

  static UploadFile? fromPlatformFile(PlatformFile file) {
    if (kIsWeb) {
      if (file.bytes == null) return null;
      return UploadFile(name: file.name, bytes: file.bytes);
    }
    if (file.path == null) return null;
    return UploadFile(name: file.name, path: file.path);
  }

  static Future<UploadFile> fromXFile(
    XFile xfile, {
    String fallbackName = 'photo.jpg',
  }) async {
    final name = xfile.name.isNotEmpty ? xfile.name : fallbackName;
    if (kIsWeb) {
      return UploadFile(name: name, bytes: await xfile.readAsBytes());
    }
    return UploadFile(name: name, path: xfile.path);
  }
}
