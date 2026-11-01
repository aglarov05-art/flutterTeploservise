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

  Future<List<IncidentComment>> getComments(int incidentId) async {
    final response = await _dio.get('/incidents/$incidentId/comments/');
    return (response.data as List)
        .map((e) => IncidentComment.fromJson(e))
        .toList();
  }

  Future<IncidentComment> postComment(int incidentId, String text, {String? idempotencyKey}) async {
    final response = await _dio.post(
      '/incidents/$incidentId/comments/',
      data: {'text': text},
      options: offlineWriteOptions(idempotencyKey: idempotencyKey),
    );
    return IncidentComment.fromJson(response.data);
  }

  /// Удаление комментария.
  ///
  /// Сервер разрешает автору удалить свой комментарий всегда, чужой — только
  /// при наличии права `incident_comment.delete`.
  Future<void> deleteComment(int incidentId, int commentId) async {
    await _dio.delete('/incidents/$incidentId/comments/$commentId');
  }
}
