import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/location_models.dart';
import '../services/location_service.dart';
import '../services/realtime_event_bus.dart';
import 'connectivity_provider.dart';

/// The total per boiler can stay unchanged when a house is reclassified.
/// Recheck both the type choices and the active search counts in that case.
void watchHouseDirectoryChanges(Ref ref) {
  ref.watch(isOfflineProvider);
  final subscription = ref
      .watch(realtimeEventBusProvider)
      .onEntitiesCoalesced(
        const {'saved_location', 'boiler_house'},
        window: const Duration(milliseconds: 350),
        readsFromServer: true,
      )
      .listen((_) {
        if (ref.mounted) ref.invalidateSelf();
      });
  ref.onDispose(subscription.cancel);
}

typedef _Scope = ({int? boilerHouseId, bool assignedOnly, bool unassignedOnly});

/// The available options depend on the directory, never on a page of
/// results or the text the user is currently typing.
final houseKindCountsProvider = FutureProvider.autoDispose
    .family<Map<HouseBuildingKind, int>, _Scope>((ref, scope) async {
      watchHouseDirectoryChanges(ref);
      try {
        return await ref
            .watch(locationServiceProvider)
            .houseKindCounts(
              boilerHouseId: scope.boilerHouseId,
              assignedOnly: scope.assignedOnly,
              unassignedOnly: scope.unassignedOnly,
            );
      } catch (_) {
        // An unavailable summary must not block opening the directory.
        return const {};
      }
    });
