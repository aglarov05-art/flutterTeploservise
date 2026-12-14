import 'package:universal_io/universal_io.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/incident_models.dart';
import 'base_api_service.dart';
import 'offline_cache_interceptor.dart';
import '../utils/offline_write.dart';

final commentServiceProvider = Provider<CommentService>((ref) {
  final dio = ref.watch(dioProvider);
  return CommentService(dio);
});

class CommentService {
  final Dio _dio;

  CommentService(this._dio);

  /// Получает историю чата инцидента.
  ///
  /// При передаче [afterId] / [since] загружает только пропущенные сообщения
  /// (быстрый catch-up после обрыва WebSocket без перекачки всей истории).
  Future<List<IncidentComment>> getComments(
    int incidentId, {
    int? afterId,
    DateTime? since,
    int? limit,
  }) async {
    final query = <String, dynamic>{
      if (afterId != null && afterId > 0) 'after_id': afterId,
      if (since != null) 'since': since.toUtc().toIso8601String(),
      'limit': ?limit,
    };
    final response = await _dio.get(
      '/incidents/$incidentId/comments/',
      queryParameters: query.isEmpty ? null : query,
    );
    if (response.extra[offlineCacheExtraKey] == true) {
      throw StateError('Offline response is not an authoritative chat history');
    }
    return (response.data as List)
        .map((e) => IncidentComment.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<IncidentComment> postComment(
    int incidentId,
    String text, {
    String? idempotencyKey,
    String? clientMessageId,
  }) async {
    final effectiveKey = idempotencyKey ?? clientMessageId;
    final response = await _dio.post(
      '/incidents/$incidentId/comments/',
      data: {
        'text': text,
        if (clientMessageId != null && clientMessageId.isNotEmpty)
          'client_message_id': clientMessageId,
      },
      options: offlineWriteOptions(idempotencyKey: effectiveKey),
    );
    return IncidentComment.fromJson(
      Map<String, dynamic>.from(response.data as Map),
    );
  }

  /// Отправляет сообщение в чат инцидента вместе с фото или документом.
  Future<IncidentComment> postCommentWithAttachment(
    int incidentId, {
    required String filePath,
    String text = '',
    String? fileName,
    String? idempotencyKey,
    String? clientMessageId,
  }) async {
    final resolvedName = fileName ??
        filePath.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).last;
    final formData = FormData.fromMap({
      'file': await MultipartFile.fromFile(filePath, filename: resolvedName),
      'text': text,
      if (clientMessageId != null && clientMessageId.isNotEmpty)
        'client_message_id': clientMessageId,
    });
    return _postCommentAttachmentFormData(
      incidentId,
      formData,
      idempotencyKey: idempotencyKey ?? clientMessageId,
    );
  }

  /// Отправляет сообщение в чат инцидента вместе с вложением из байтов (для Web).
  Future<IncidentComment> postCommentWithAttachmentBytes(
    int incidentId, {
    required List<int> bytes,
    required String fileName,
    String text = '',
    String? idempotencyKey,
    String? clientMessageId,
  }) async {
    final formData = FormData.fromMap({
      'file': MultipartFile.fromBytes(bytes, filename: fileName),
      'text': text,
      if (clientMessageId != null && clientMessageId.isNotEmpty)
        'client_message_id': clientMessageId,
    });
    return _postCommentAttachmentFormData(
      incidentId,
      formData,
      idempotencyKey: idempotencyKey ?? clientMessageId,
    );
  }

  Future<IncidentComment> _postCommentAttachmentFormData(
    int incidentId,
    FormData formData, {
    String? idempotencyKey,
  }) async {
    final response = await _dio.post(
      '/incidents/$incidentId/comments/with-attachment',
      data: formData,
      options: offlineWriteOptions(idempotencyKey: idempotencyKey),
    );
    return IncidentComment.fromJson(
      Map<String, dynamic>.from(response.data as Map),
    );
  }

  /// Скачивает вложение сообщения чата с авторизацией и сохраняет в [savePath].
  Future<File> downloadAttachment(String attachmentUrl, String savePath) async {
    final bytes = await downloadAttachmentBytes(attachmentUrl);
    return File(savePath).writeAsBytes(bytes);
  }

  /// Скачивает вложение сообщения чата в байты (для Web и кроссплатформенного экспорта).
  Future<List<int>> downloadAttachmentBytes(String attachmentUrl) async {
    final base = Uri.parse(_dio.options.baseUrl);
    final url = base.resolve(attachmentUrl);
    final cleanPath = url.path.startsWith('/api/v1/')
        ? url.path.substring('/api/v1'.length)
        : url.path;
    if (url.origin != base.origin ||
        !RegExp(r'^/incidents/\d+/comments/\d+/attachment$').hasMatch(cleanPath)) {
      throw const FormatException('Некорректный адрес вложения');
    }
    final resp = await _dio.get<List<int>>(
      cleanPath,
      options: Options(responseType: ResponseType.bytes),
    );
    return resp.data ?? const <int>[];
  }

  /// Редактирование текста собственного отправленного комментария.
  Future<IncidentComment> updateComment(
    int incidentId,
    int commentId,
    String text,
  ) async {
    final response = await _dio.patch(
      '/incidents/$incidentId/comments/$commentId',
      data: {'text': text},
    );
    return IncidentComment.fromJson(
      Map<String, dynamic>.from(response.data as Map),
    );
  }

  /// Удаление комментария.
  ///
  /// Сервер разрешает автору удалить свой комментарий всегда, чужой — только
  /// при наличии права `incident_comment.delete`.
  Future<void> deleteComment(int incidentId, int commentId) async {
    await _dio.delete('/incidents/$incidentId/comments/$commentId');
  }

  /// Отправка жалобы на сообщение в чате инцидента администратору организации
  /// (App Store Review Guideline 1.2 — модерация пользовательского контента).
  Future<void> reportComment(
    int incidentId,
    int commentId, {
    required String reason,
  }) async {
    await _dio.post(
      '/incidents/$incidentId/comments/$commentId/report',
      data: {'reason': reason.trim()},
    );
  }
}
