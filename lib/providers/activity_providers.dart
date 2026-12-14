import 'package:riverpod_annotation/riverpod_annotation.dart';
import '../database/offline_identity.dart';
import '../models/activity_models.dart';
import '../services/activity_service.dart';
import '../services/realtime_service.dart';
import '../services/realtime_event_bus.dart';
import 'dart:developer' as dev;

part 'activity_providers.g.dart';

@riverpod
class IncidentActivityFeed extends _$IncidentActivityFeed {
  int _generation = 0;
  int _request = 0;
  final _inFlight = <int, IncidentActivity>{};

  @override
  Future<List<IncidentActivity>> build(int incidentId) async {
    ref.watch(offlineIdentityProvider);
    final generation = ++_generation;
    final service = ref.watch(activityServiceProvider);
    final realtime = ref.watch(realtimeServiceProvider);
    final subscription = realtime.messages.listen(_handleRealtimeMessage);
    final reconnectSub = realtime.onReconnect.listen((_) => _refresh());
    final restored = ref.watch(realtimeEventBusProvider).onEntitiesCoalesced(
      const {'incident', 'incident_photo', 'incident_comment', 'comment', 'incident_attachment'},
      readsFromServer: true,
      where: (event) {
        if (event.isBulkReload) return true;
        if (event.entityType == 'incident') return event.affectsId(incidentId);
        final owner = event.entityData?['incident_id'] ?? event.changes?['incident_id'] ??
            (event.parentType == 'incident' || event.parentType == null ? event.parentId : null);
        return owner.toString() == incidentId.toString();
      },
    ).listen((events) {
      final ids = state.value?.map((item) => item.id).toSet() ?? const <int>{};
      if (events.any((e) => e.isBulkReload || !ids.contains(e.actionLogId))) _refresh();
    });
    ref.onDispose(() {
      ++_generation;
      subscription.cancel();
      reconnectSub.cancel();
      restored.cancel();
    });
    _inFlight.clear();
    final request = ++_request;
    final fetched = await service.getActivities(incidentId);
    if (!ref.mounted || generation != _generation) return const [];
    if (request != _request && state.value != null) return state.value!;
    return _merge(fetched);
  }

  List<IncidentActivity> _merge(List<IncidentActivity> fetched) {
    final result = <int, IncidentActivity>{..._inFlight, for (final item in fetched) item.id: item};
    final rows = result.values.toList()..sort((a, b) {
      final left = DateTime.tryParse(a.timestamp);
      final right = DateTime.tryParse(b.timestamp);
      if (left == null || right == null || left == right) return b.id.compareTo(a.id);
      return right.compareTo(left);
    });
    return rows.take(100).toList();
  }

  Future<void> _refresh() async {
    if (!ref.mounted) return;
    final generation = _generation;
    final request = ++_request;
    _inFlight.clear();
    final latest = await ref.read(activityServiceProvider).getActivities(incidentId);
    if (!ref.mounted || generation != _generation || request != _request) return;
    state = AsyncData(_merge(latest));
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
      _refresh();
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
    _inFlight[activity.id] = activity;
    if (_inFlight.length > 100) _inFlight.remove(_inFlight.keys.first);
    final activities = state.value;
    if (activities == null || activities.any((a) => a.id == activity.id)) return;
    state = AsyncData(_merge(activities));
  }
}
