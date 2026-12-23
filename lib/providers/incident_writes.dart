import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/incident_models.dart';
import '../models/permission_key.dart';
import '../repositories/sync_repository.dart';
import '../services/heating_network_service.dart';
import '../services/incident_service.dart';
import '../services/permission_service.dart';
import '../utils/offline_write.dart';
import 'connectivity_provider.dart';
import 'offline_edit_permission.dart';

/// The journal and the detail sheet must persist the same intent. Only
/// operators with offline access can defer server validation.
Future<WriteOutcome> setIncidentClosed(
  WidgetRef ref,
  IncidentResponse incident, {
  required bool closed,
}) {
  if (incident.isGisWithdrawn) {
    throw StateError('Обращение отозвано в ГИС ЖКХ');
  }
  final id = incident.id;
  final service = ref.read(incidentServiceProvider);
  final repo = ref.read(syncRepositoryProvider);
  final patch = IncidentUpdate(
    id: id,
    status: closed ? IncidentStatus.resolved : IncidentStatus.open,
    resolvedAt: closed ? DateTime.now().toUtc().toIso8601String() : null,
  );
  return offlineAwareWrite(
    preferQueue: true,
    isOffline: ref.read(isOfflineProvider) || id < 0,
    canEditOffline: ref.read(canEditOfflineProvider),
    online: () => closed
        ? service.updateIncident(
            id,
            patch,
            ifUnmodifiedSince: incident.updatedAt,
          )
        : service.resumeIncident(id, ifUnmodifiedSince: incident.updatedAt),
    offline: () => repo.updateIncidentOffline(
      patch,
      resume: !closed,
      baseVersion: incident.updatedAt,
    ),
  );
}

/// Keep the dedicated endpoint and its heating-network permission checks
/// during replay. A generic PUT would require additional incident rights.
Future<WriteOutcome> resolveIncidentRepair(WidgetRef ref, int id) {
  final permissions = ref.read(permissionStateProvider);
  final canResolve =
      permissions.hasPermission(PermissionKey.heatingNetworkWrite) ||
      permissions.hasPermission(PermissionKey.incidentUpdate);
  if (!canResolve) throw StateError('Нет прав на снятие временного ремонта');
  return offlineAwareWrite(
    preferQueue: true,
    isOffline: ref.read(isOfflineProvider) || id < 0,
    canEditOffline: ref.read(canEditOfflineProvider),
    online: () =>
        ref.read(heatingNetworkServiceProvider).resolveTemporaryRepair(id),
    offline: () =>
        ref.read(syncRepositoryProvider).resolveIncidentRepairOffline(id),
  );
}
