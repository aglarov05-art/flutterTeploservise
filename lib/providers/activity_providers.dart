import 'package:riverpod_annotation/riverpod_annotation.dart';
import '../models/activity_models.dart';
import '../services/activity_service.dart';
import '../services/realtime_service.dart';
import 'dart:developer' as dev;

part 'activity_providers.g.dart';

@riverpod
class IncidentActivityFeed extends _$IncidentActivityFeed {
  @override
  Future<List<IncidentActivity>> build(int incidentId) async {
    final activityService = ref.watch(activityServiceProvider);
    final initialActivities = await activityService.getActivities(incidentId);

    final realtimeService = ref.watch(realtimeServiceProvider);
    
    // Auto-connect when this provider is active
    realtimeService.connect();

    final subscription = realtimeService.messages.listen((message) {
      _handleRealtimeMessage(message);
    });
    final reconnectSub = realtimeService.onReconnect.listen((_) async {
      try {
        final fresh = await activityService.getActivities(incidentId);
        if (!ref.mounted) return;
        fresh.sort((a, b) {
          final aDate = DateTime.tryParse(a.timestamp) ?? DateTime.now();
          final bDate = DateTime.tryParse(b.timestamp) ?? DateTime.now();
          return bDate.compareTo(aDate);
        });
        state = AsyncData(fresh);
      } catch (_) {}
    });

    ref.onDispose(() {
      subscription.cancel();
      reconnectSub.cancel();
    });

    // Sort by timestamp descending (newest first)
    initialActivities.sort((a, b) {
      final aDate = DateTime.tryParse(a.timestamp) ?? DateTime.now();
      final bDate = DateTime.tryParse(b.timestamp) ?? DateTime.now();
      return bDate.compareTo(aDate);
    });

    return initialActivities;
  }

  void _handleRealtimeMessage(Map<String, dynamic> message) {
    var data = message;
    if (message['type'] == 'action_sync' && message['data'] is Map<String, dynamic>) {
      data = message['data'] as Map<String, dynamic>;
    }

    final entityType = (data['entity_type'] as String? ?? '').toLowerCase();
    final entityIdStr = data['entity_id']?.toString();
    final targetIdStr = incidentId.toString();
    final parentIdStr = data['parent_id']?.toString();
    final entityData = data['entity_data'] is Map ? data['entity_data'] as Map : null;
    final changes = data['changes'] is Map ? data['changes'] as Map : null;
    final nestedIncidentId = (entityData?['incident_id'] ??
            entityData?['entity_id'] ??
            changes?['incident_id'])
        ?.toString();

    final actionType = (data['action_type'] as String? ?? '').toLowerCase();
    if (entityType == 'system' && actionType == 'reload') {
      Future.microtask(() async {
        try {
          final fresh = await ref.read(activityServiceProvider).getActivities(incidentId);
          if (!ref.mounted) return;
          fresh.sort((a, b) {
            final aDate = DateTime.tryParse(a.timestamp) ?? DateTime.now();
            final bDate = DateTime.tryParse(b.timestamp) ?? DateTime.now();
            return bDate.compareTo(aDate);
          });
          state = AsyncData(fresh);
        } catch (_) {}
      });
      return;
    }

    // Строгая проверка принадлежности именно этому инциденту (убираем утечку чужих инцидентов)
    final isRelevantLog = (entityType == 'incident' && entityIdStr == targetIdStr) ||
        ((entityType == 'incident_photo' ||
                entityType == 'incident_comment' ||
                entityType == 'comment' ||
                entityType == 'incident_attachment') &&
            (parentIdStr == targetIdStr || nestedIncidentId == targetIdStr));

    if (isRelevantLog) {
      try {
        final activity = IncidentActivity.fromJson(data);
        _addActivity(activity);
      } catch (e) {
        dev.log('ActivityProvider: Failed to parse activity from WS: $e', name: 'WS');
      }
    }
  }

  void _addActivity(IncidentActivity activity) {
    state.whenData((activities) {
      // Deduplicate
      if (activities.any((a) => a.id == activity.id)) return;
      
      final updatedList = [activity, ...activities];
      updatedList.sort((a, b) {
        final aDate = DateTime.tryParse(a.timestamp) ?? DateTime.now();
        final bDate = DateTime.tryParse(b.timestamp) ?? DateTime.now();
        return bDate.compareTo(aDate);
      });
      state = AsyncData(updatedList);
    });
  }
}
