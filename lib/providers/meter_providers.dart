/// Riverpod-провайдеры модуля приборов учёта (ИПУ / ОДПУ) и показаний.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/offline_identity.dart';
import '../models/meter_models.dart';
import '../services/base_api_service.dart';
import '../services/meter_service.dart';
import '../services/realtime_event_bus.dart';

/// affected_ids у meter_value содержит идентификаторы показаний, а не ПУ.
bool affectsMeter(RealtimeDomainEvent e, int meterId) {
  if (e.isSystemReload) return true;
  final meters = e.changes?['affected_meter_ids'];
  if (meters is List && meters.isNotEmpty) {
    return meters.any((id) => '$id' == '$meterId');
  }
  if (e.entityType == 'meter') return e.affectsId(meterId);
  if (e.parentType == 'meter' && e.parentId != null) return e.parentId == meterId;
  final id = e.entityData?['meter_id'] ?? e.changes?['meter_id'];
  if (id != null) return '$id' == '$meterId';
  // Старые пакеты иногда не содержат обратной ссылки на ПУ.
  return e.isBulkReload || e.entityType == 'meter_value';
}

bool affectsMeterAccount(RealtimeDomainEvent e, int accountId) {
  if (e.isSystemReload) return true;
  final ids = e.changes?['affected_account_ids'];
  if (ids is List && ids.isNotEmpty) return ids.any((x) => '$x' == '$accountId');
  if (e.isBulkReload) return true;
  if (e.parentType == 'account' && e.parentId == accountId) return true;
  if ('${e.entityData?['account_id']}' == '$accountId') return true;
  final accounts = e.entityData?['accounts'];
  return accounts is List && accounts.any((r) => r is Map && '${r['account_id']}' == '$accountId');
}

void _watchMeterChanges(Ref ref, Set<String> types, {int? accountId}) {
  ref.watch(offlineIdentityProvider);
  final sub = ref.read(realtimeEventBusProvider)
      .onEntitiesCoalesced(types, readsFromServer: true, where: (e) => accountId == null ||
          affectsMeterAccount(e, accountId) || e.entityType == 'meter')
      .listen((_) { if (ref.mounted) ref.invalidateSelf(); });
  ref.onDispose(sub.cancel);
}

final meterServiceProvider = Provider<MeterService>((ref) {
  return MeterService(ref.watch(dioProvider));
});

final accountMetersProvider =
    FutureProvider.autoDispose.family<AccountMetersSummary, int>((ref, accountId) {
  _watchMeterChanges(ref, const {'meter', 'meter_value'}, accountId: accountId);
  return ref.watch(meterServiceProvider).getByAccount(accountId);
});

final meterStatsProvider = FutureProvider.autoDispose<MeterStatsModel>((ref) {
  _watchMeterChanges(ref, const {'meter', 'meter_value'});
  return ref.watch(meterServiceProvider).getStats();
});

final meterSettingsProvider =
    FutureProvider.autoDispose<MeterSettingsModel>((ref) {
  _watchMeterChanges(ref, const {'meter_settings'});
  return ref.watch(meterServiceProvider).getSettings();
});

final meterCatalogProvider =
    FutureProvider.autoDispose<Map<String, dynamic>>((ref) {
  _watchMeterChanges(ref, const {'meter_settings', 'meter_gis_batch'});
  return ref.watch(meterServiceProvider).getCatalog();
});
