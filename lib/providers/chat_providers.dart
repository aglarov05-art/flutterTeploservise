import 'package:riverpod_annotation/riverpod_annotation.dart';
import '../models/incident_models.dart';
import '../services/comment_service.dart';
import '../services/realtime_service.dart';
import '../repositories/sync_repository.dart';
import '../services/user_service.dart';
import '../utils/offline_write.dart';
import 'connectivity_provider.dart';
import 'offline_edit_permission.dart';
import 'dart:developer' as dev;

part 'chat_providers.g.dart';

@riverpod
class IncidentChat extends _$IncidentChat {
  @override
  Stream<List<IncidentComment>> build(int incidentId) {
    _initialize(incidentId);
    final syncRepo = ref.watch(syncRepositoryProvider);
    return syncRepo.watchComments(incidentId);
  }

  Future<void> _initialize(int incidentId) async {
    // Инцидент создан без сети — на сервере его ещё нет, чат только локальный.
    if (incidentId < 0) return;
    try {
      final commentService = ref.read(commentServiceProvider);
      final syncRepo = ref.read(syncRepositoryProvider);
      
      // 1. Fetch initial comments from API
      final comments = await commentService.getComments(incidentId);
      
      // 2. Persist them to the DB (this will trigger the stream above)
      await syncRepo.upsertComments(incidentId, comments);
      
      // 3. Ensure WebSocket is connected (DataSyncService will handle incoming messages)
      ref.read(realtimeServiceProvider).connect();
    } catch (e) {
      dev.log('ChatProvider: Initialization failed: $e', name: 'Chat');
    }
  }

  /// Возвращает [WriteOutcome.queued], если сообщение сохранено без сети.
  Future<WriteOutcome> sendComment(String text) async {
    final commentService = ref.read(commentServiceProvider);
    final syncRepo = ref.read(syncRepositoryProvider);

    // OFFLINE: без сети сообщение сразу появляется в чате (с пометкой
    // «ожидает отправки») и уходит при появлении связи. К инциденту,
    // созданному без сети, — только так: на сервере его ещё нет.
    final isOffline = ref.read(isOfflineProvider) || incidentId < 0;
    try {
      return await offlineAwareWrite(
        isOffline: isOffline,
        canEditOffline: ref.read(canEditOfflineProvider),
        online: () async {
          final newComment = await commentService.postComment(incidentId, text);
          // Persist locally immediately
          await syncRepo.upsertComments(incidentId, [newComment]);
        },
        offline: () async {
          final me = ref.read(currentUserProvider).value;
          await syncRepo.addCommentOffline(
            incidentId: incidentId,
            text: text,
            userId: me?.id,
            authorName: me?.fullName ?? me?.username,
            authorAvatarUrl: me?.avatarUrl,
          );
        },
      );
    } catch (e) {
      dev.log('ChatProvider: Failed to send comment: $e', name: 'Chat');
      rethrow;
    }
  }

  /// Удаляет комментарий на сервере и локально.
  ///
  /// Локальное удаление — сразу после ответа сервера: WebSocket-рассылка
  /// может не дойти, и сообщение осталось бы на экране до пересинхронизации.
  Future<void> deleteComment(int commentId) async {
    final commentService = ref.read(commentServiceProvider);
    final syncRepo = ref.read(syncRepositoryProvider);

    // Ещё не отправленное сообщение — убираем из очереди, сервер не нужен.
    if (commentId < 0) {
      await syncRepo.discardOfflineComment(commentId);
      return;
    }
    await commentService.deleteComment(incidentId, commentId);
    await syncRepo.deleteComment(commentId);
  }
}
