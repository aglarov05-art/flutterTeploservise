import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/realtime_event_bus.dart';

/// Миксин для мгновенной подписки `ConsumerStatefulWidget`-экранов на [RealtimeEventBus].
///
/// Объединяет события за [window] (по умолчанию за один такт), проверяет `mounted`
/// и автоматически отменяет все подписки в `dispose()`.
mixin RealtimeScreenMixin<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  final List<StreamSubscription<dynamic>> _realtimeSubs = [];

  /// Подписаться на один или несколько типов сущностей с коалесингом пачек.
  void subscribeRealtime(
    Set<String> entities, {
    required void Function(List<RealtimeDomainEvent> events) onEvents,
    bool Function(RealtimeDomainEvent event)? where,
    // Для экранов с собственным GET после сброса HTTP-кэша.
    // Читатели Drift дожидаются применения локальной транзакции.
    bool readsFromServer = false,
    Duration window = Duration.zero,
  }) {
    final bus = ref.read(realtimeEventBusProvider);
    final sub = bus
        .onEntitiesCoalesced(
          entities,
          window: window,
          where: where,
          readsFromServer: readsFromServer,
        )
        .listen((events) {
      if (!mounted) return;
      onEvents(events);
    });
    _realtimeSubs.add(sub);
  }

  /// Подписаться на поток одиночных событий конкретной сущности.
  void subscribeRealtimeEntity(
    String entityType, {
    Object? entityId,
    int? parentId,
    int? locationId,
    required void Function(RealtimeDomainEvent event) onEvent,
  }) {
    final bus = ref.read(realtimeEventBusProvider);
    final sub = bus
        .onEntity(
          entityType,
          entityId: entityId,
          parentId: parentId,
          locationId: locationId,
        )
        .listen((event) {
      if (!mounted) return;
      onEvent(event);
    });
    _realtimeSubs.add(sub);
  }

  @override
  void dispose() {
    for (final sub in _realtimeSubs) {
      sub.cancel();
    }
    _realtimeSubs.clear();
    super.dispose();
  }
}
