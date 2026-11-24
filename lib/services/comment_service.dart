import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/incident_models.dart';
import 'base_api_service.dart';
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
    final effectiveKey = idempotencyKey ?? clientMessageId;
    final resolvedName = fileName ??
        filePath.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).last;
    final formData = FormData.fromMap({
      'file': await MultipartFile.fromFile(filePath, filename: resolvedName),
      'text': text,
      if (clientMessageId != null && clientMessageId.isNotEmpty)
        'client_message_id': clientMessageId,
    });
    final response = await _dio.post(
      '/incidents/$incidentId/comments/with-attachment',
      data: formData,
      options: offlineWriteOptions(idempotencyKey: effectiveKey),
    );
    return IncidentComment.fromJson(
      Map<String, dynamic>.from(response.data as Map),
    );
  }

  /// Скачивает вложение сообщения чата с авторизацией и сохраняет в [savePath].
  Future<File> downloadAttachment(String attachmentUrl, String savePath) async {
    final cleanPath = attachmentUrl.startsWith('/api/v1')
        ? attachmentUrl.substring('/api/v1'.length)
        : attachmentUrl;
    await _dio.download(cleanPath, savePath);
    return File(savePath);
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
