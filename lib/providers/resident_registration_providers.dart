import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/base_api_service.dart';
import '../services/realtime_event_bus.dart';
import '../services/tenant_service.dart';

/// Количество заявок жильцов на самостоятельную регистрацию (`approval_status = PENDING`).
/// Обновляется в реальном времени при WebSocket-событиях по сущности `resident`
/// и при переключении текущей организации.
final pendingResidentRegistrationsCountProvider =
    FutureProvider.autoDispose<int>((ref) async {
  ref.watch(currentOrganizationProvider);
  final bus = ref.read(realtimeEventBusProvider);
  final sub = bus
      .onEntitiesCoalesced(
        const {'resident'},
        window: const Duration(milliseconds: 200),
      )
      .listen((_) => ref.invalidateSelf());
  ref.onDispose(sub.cancel);
  try {
    final dio = ref.watch(dioProvider);
    final resp = await dio.get('/residents/pending-count');
    if (resp.statusCode == 200 && resp.data is Map) {
      final map = resp.data as Map;
      final raw = map['pending_count'] ?? map['count'];
      return (raw as num?)?.toInt() ?? 0;
    }
    return 0;
  } catch (_) {
    return 0;
  }
});
