import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';

import '../models/ai_report.dart';
import 'offline_cache_interceptor.dart';
import 'retry_interceptor.dart';
import 'tenant_service.dart';

/// Одноразовая загрузка в Pulse. Серверу не передаём путь и имя записи.
abstract final class PulseVoiceService {
  static const maxBytes = 12 * 1024 * 1024;
  static const _mimeTypes = {
    'wav': 'audio/wav',
    'mp3': 'audio/mpeg',
    'm4a': 'audio/mp4',
    'aac': 'audio/aac',
    'ogg': 'audio/ogg',
    'opus': 'audio/ogg',
    'webm': 'audio/webm',
    'flac': 'audio/flac',
  };

  static Future<PlatformFile?> pick() async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: _mimeTypes.keys.toList(),
      withData: false,
      withReadStream: true,
    );
    return result?.files.single;
  }

  static void check(PlatformFile file) {
    final extension = file.extension?.toLowerCase();
    if (!_mimeTypes.containsKey(extension) ||
        file.size < (extension == 'wav' ? 44 : 1) ||
        file.size > maxBytes) {
      throw const FormatException();
    }
  }

  static Future<String> transcribe(
    Dio dio,
    PlatformFile file,
    CancelToken token,
  ) async {
    check(file);
    final session = TenantService.sessionGeneration;
    final stream = file.readStream;
    final Uint8List bytes;
    if (stream == null) {
      bytes = file.bytes ?? (throw const FormatException());
    } else {
      bytes = Uint8List(file.size);
      var offset = 0;
      await for (final chunk in stream) {
        if (token.isCancelled || offset + chunk.length > file.size) {
          throw const FormatException();
        }
        bytes.setRange(offset, offset + chunk.length, chunk);
        offset += chunk.length;
      }
      if (offset != file.size) throw const FormatException();
    }
    final mime = _mimeTypes[file.extension!.toLowerCase()]!;
    if (token.isCancelled ||
        session != TenantService.sessionGeneration ||
        bytes.length != file.size ||
        (mime == 'audio/wav' &&
            (String.fromCharCodes(bytes, 0, 4) != 'RIFF' ||
                String.fromCharCodes(bytes, 8, 12) != 'WAVE'))) {
      throw const FormatException();
    }
    final result = await dio.post<Map<String, dynamic>>(
      '/ai-reports/voice',
      data: bytes,
      cancelToken: token,
      options: Options(
        contentType: mime,
        receiveTimeout: const Duration(seconds: 55),
        followRedirects: false,
        headers: const {'Cache-Control': 'no-store'},
        extra: const {
          offlineBypassExtraKey: true,
          offlineNoStoreExtraKey: true,
          offlineSkipFallbackExtraKey: true,
          retrySkipExtraKey: true,
        },
      ),
    );
    final text = result.data?['text'];
    if (text is! String ||
        text.trim().isEmpty ||
        text.runes.length > AssistantTask.limit) {
      throw const FormatException(
        'Не удалось расслышать слова. Запишите вопрос ещё раз.',
      );
    }
    return text.trim();
  }
}
