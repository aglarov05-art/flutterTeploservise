import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';

void main() {
  group('RealtimeEventBus', () {
    late RealtimeEventBus bus;

    setUp(() {
      bus = RealtimeEventBus();
    });

    tearDown(() {
      bus.dispose();
    });

    test(
      'Серия серверных изменений объединяется до следующего таймера',
      () async {
        final event = RealtimeDomainEvent.fromActionMap({
          'entity_type': 'management_company',
          'action_type': 'update',
          'entity_id': 'company',
        });
        final batches = <List<RealtimeDomainEvent>>[];
        final subscription = bus
            .onEntitiesCoalesced({'management_company'}, readsFromServer: true)
            .listen(batches.add);
        bus.publishForRemoteReaders(event);
        bus.publishForRemoteReaders(event);
        expect(batches, isEmpty);
        await Future<void>.delayed(Duration.zero);
        expect(batches, [
          [event, event],
        ]);
        bus.publishForRemoteReaders(event);
        await subscription.cancel();
        await Future<void>.delayed(Duration.zero);
        expect(batches, hasLength(1));
      },
    );

    test(
      'Серверное чтение начинается раньше Drift и не дублируется после записи',
      () async {
        final event = RealtimeDomainEvent.fromActionMap({
          'entity_type': 'management_company',
          'action_type': 'update',
          'entity_id': 'company',
        });
        const topics = {'management_company'};
        final early = <RealtimeDomainEvent>[];
        final lateEvents = <RealtimeDomainEvent>[];
        final a = bus
            .onEntitiesCoalesced(
              topics,
              readsFromServer: true,
              window: Duration.zero,
            )
            .listen(early.addAll);
        final b = bus
            .onEntitiesCoalesced(topics, window: Duration.zero)
            .listen(lateEvents.addAll);
        addTearDown(a.cancel);
        addTearDown(b.cancel);
        bus.publishForRemoteReaders(event);
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);
        expect(early, [event]);
        expect(lateEvents, isEmpty);
        bus.publish(event, includeRemoteReaders: false);
        bus.publish(event); // Совместимость с обычной доставкой v2.
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);
        expect(early, [event, event]);
        expect(lateEvents, [event, event]);
      },
    );

    test(
      'parses envelope v2 action map with parent, location and affected_scopes',
      () {
        final ev = RealtimeDomainEvent.fromActionMap({
          'id': 912,
          'entity_type': 'payment_document',
          'action_type': 'payment',
          'entity_id': '404',
          'organization_id': 7,
          'parent_type': 'account',
          'parent_id': 88,
          'location_id': 15,
          'affected_scopes': ['payment_document', 'cashier_operation'],
          'actor_name': 'Иванова М.',
          'updated_at': '2026-06-01T12:00:00Z',
          'entity_data': {'id': 404, 'total_to_pay': 1500.0},
        });

        expect(ev.actionLogId, 912);
        expect(ev.entityType, 'payment_document');
        expect(ev.action, RealtimeAction.update);
        expect(ev.entityId, '404');
        expect(ev.entityIdInt, 404);
        expect(ev.organizationId, 7);
        expect(ev.parentType, 'account');
        expect(ev.parentId, 88);
        expect(ev.locationId, 15);
        expect(ev.actorName, 'Иванова М.');
        expect(ev.updatedAt, '2026-06-01T12:00:00Z');
        expect(ev.matchesEntity('payment_document'), isTrue);
        expect(ev.matchesEntity('cashier_operation'), isTrue);
        expect(ev.matchesEntity('tariff'), isFalse);
      },
    );

    test(
      'onEntity filters by entityType, entityId, parentId and passes system.reload',
      () async {
        final received = <RealtimeDomainEvent>[];
        final sub = bus
            .onEntity('house_document', locationId: 10)
            .listen(received.add);

        // Unrelated entity -> ignored
        bus.publish(
          RealtimeDomainEvent.fromActionMap({
            'entity_type': 'tariff',
            'action_type': 'update',
            'entity_id': '1',
          }),
        );

        // Same entity, wrong location -> ignored
        bus.publish(
          RealtimeDomainEvent.fromActionMap({
            'entity_type': 'house_document',
            'action_type': 'create',
            'entity_id': '2',
            'location_id': 99,
          }),
        );

        // Matching entity & location -> delivered
        bus.publish(
          RealtimeDomainEvent.fromActionMap({
            'entity_type': 'house_document',
            'action_type': 'create',
            'entity_id': '3',
            'location_id': 10,
          }),
        );

        // Global system.reload -> delivered to all entity streams
        bus.publish(
          RealtimeDomainEvent.fromActionMap({
            'entity_type': 'system',
            'action_type': 'reload',
            'entity_id': '0',
          }),
        );

        await Future<void>.delayed(const Duration(milliseconds: 20));
        await sub.cancel();

        expect(received.length, 2);
        expect(received[0].entityId, '3');
        expect(received[1].isSystemReload, isTrue);
      },
    );

    test(
      'onEntitiesCoalesced batches burst of events within window into one callback',
      () async {
        final batches = <List<RealtimeDomainEvent>>[];
        final sub = bus
            .onEntitiesCoalesced({
              'tariff',
              'extra_service',
            }, window: const Duration(milliseconds: 40))
            .listen(batches.add);

        for (var i = 1; i <= 5; i++) {
          bus.publish(
            RealtimeDomainEvent.fromActionMap({
              'entity_type': i.isOdd ? 'tariff' : 'extra_service',
              'action_type': 'update',
              'entity_id': '$i',
            }),
          );
        }

        await Future<void>.delayed(const Duration(milliseconds: 90));
        await sub.cancel();

        expect(batches.length, 1);
        expect(batches.first.length, 5);
      },
    );

    test(
      'delivers AppEvent.logout and AppEvent.permissionsStale via appEvents',
      () async {
        final received = <AppEvent>[];
        final sub = bus.appEvents.listen(received.add);

        bus.fireAppEvent(AppEvent.permissionsStale);
        bus.fireAppEvent(AppEvent.logout);
        await Future<void>.delayed(Duration.zero);
        await sub.cancel();

        expect(received, [AppEvent.permissionsStale, AppEvent.logout]);
      },
    );

    test(
      'RealtimeAction.parse maps period ops, announcement ops and batch_upsert',
      () {
        expect(RealtimeAction.parse('period_close'), RealtimeAction.reload);
        expect(
          RealtimeAction.parse('period_close_undo'),
          RealtimeAction.reload,
        );
        expect(RealtimeAction.parse('period_delete'), RealtimeAction.reload);
        expect(
          RealtimeAction.parse('fix_declared_periods'),
          RealtimeAction.reload,
        );
        expect(RealtimeAction.parse('stop'), RealtimeAction.update);
        expect(RealtimeAction.parse('extend'), RealtimeAction.update);
        expect(RealtimeAction.parse('ack'), RealtimeAction.update);
        expect(
          RealtimeAction.parse('batch_upsert'),
          RealtimeAction.batchUpsert,
        );
      },
    );
  });
}
