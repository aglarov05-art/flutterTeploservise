import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/organization_models.dart';
import '../services/organization_service.dart';
import '../services/realtime_event_bus.dart';

/// Список организаций системы. Загружается только на экране суперадмина,
/// поэтому обычный FutureProvider без кэша на диске.
final organizationsProvider =
    FutureProvider<List<OrganizationResponse>>((ref) async {
  final bus = ref.read(realtimeEventBusProvider);
  final sub = bus
      .onEntitiesCoalesced(
        {'organization', 'user'},
        window: const Duration(milliseconds: 150),
      )
      .listen((_) => ref.invalidateSelf());
  ref.onDispose(sub.cancel);
  final service = ref.watch(organizationServiceProvider);
  return service.getAll();
});
