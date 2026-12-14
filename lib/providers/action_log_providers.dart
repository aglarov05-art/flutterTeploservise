import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../database/offline_identity.dart';
import '../models/action_log_models.dart';
import '../services/action_log_service.dart';
import '../services/realtime_event_bus.dart';
import '../services/tenant_service.dart';

/// Provider that fetches action logs from the server.
/// Supports optional filters — pass them via the family key.
final actionLogListProvider = FutureProvider.autoDispose
    .family<List<ActionLogEntry>, ActionLogFilter>((ref, filter) async {
  // Перезапрашивать журнал при смене организации (multi-tenancy)
  ref.watch(offlineIdentityProvider);
  ref.watch(currentOrganizationProvider);
  final sub = ref.watch(realtimeEventBusProvider)
      .onEntitiesCoalesced(const {'action_log', 'user', 'gis_contacts'}, readsFromServer: true)
      .listen((_) { if (ref.mounted) ref.invalidateSelf(); });
  ref.onDispose(sub.cancel);
  final service = ref.watch(actionLogServiceProvider);
  return service.getActionLogs(
    limit: filter.limit,
    offset: filter.offset,
    userId: filter.userId,
    entityType: filter.entityType,
    actionType: filter.actionType,
    search: filter.search,
    dateFrom: filter.dateFrom,
    dateTo: filter.dateTo,
  );
});

/// Provider that fetches the list of users who have action log entries.
final actionLogUsersProvider =
    FutureProvider.autoDispose<List<ActionLogUser>>((ref) async {
  ref.watch(offlineIdentityProvider);
  ref.watch(currentOrganizationProvider);
  final service = ref.watch(actionLogServiceProvider);
  return service.getActionLogUsers();
});

/// Immutable filter key for [actionLogListProvider].
class ActionLogFilter {
  final int limit;
  final int offset;
  final int? userId;
  final String? entityType;
  final String? actionType;
  final String? search;
  final DateTime? dateFrom;
  final DateTime? dateTo;

  const ActionLogFilter({
    this.limit = 50,
    this.offset = 0,
    this.userId,
    this.entityType,
    this.actionType,
    this.search,
    this.dateFrom,
    this.dateTo,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ActionLogFilter &&
          runtimeType == other.runtimeType &&
          limit == other.limit &&
          offset == other.offset &&
          userId == other.userId &&
          entityType == other.entityType &&
          actionType == other.actionType &&
          search == other.search &&
          dateFrom == other.dateFrom &&
          dateTo == other.dateTo;

  @override
  int get hashCode =>
      limit.hashCode ^
      offset.hashCode ^
      userId.hashCode ^
      entityType.hashCode ^
      actionType.hashCode ^
      search.hashCode ^
      dateFrom.hashCode ^
      dateTo.hashCode;
}
