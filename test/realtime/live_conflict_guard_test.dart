import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/widgets/live_conflict_guard.dart';

void main() {
  group('LiveConflictController', () {
    late RealtimeEventBus bus;

    setUp(() {
      bus = RealtimeEventBus();
    });

    tearDown(() {
      bus.dispose();
    });

    test('silently patches clean fields and advances baseVersion without raising conflict', () {
      final form = <String, dynamic>{'name': 'Дом 1', 'floors': 5};
      final ctrl = LiveConflictController(
        entityType: 'saved_location',
        entityId: 42,
        initialVersion: '2026-06-01T10:00:00Z',
        readCurrentValues: () => Map<String, dynamic>.from(form),
        onSilentPatchCleanField: (k, v) => form[k] = v,
        onAcceptServerData: form.addAll,
      )..attach(bus);

      // Remote device updates floors (clean) while user hasn't touched anything
      bus.publish(RealtimeDomainEvent.fromActionMap({
        'entity_type': 'saved_location',
        'action_type': 'update',
        'entity_id': '42',
        'updated_at': '2026-06-01T10:05:00Z',
        'actor_name': 'Диспетчер Оля',
        'entity_data': {'id': 42, 'name': 'Дом 1', 'floors': 9},
      }));

      // Deliver synchronously via handleRemoteEvent or microtask
      return Future<void>.delayed(Duration.zero).then((_) {
        expect(form['floors'], 9);
        expect(ctrl.hasConflict, isFalse);
        expect(ctrl.hasWarning, isFalse);
        expect(ctrl.baseVersion, '2026-06-01T10:05:00Z');
        expect(
          ctrl.buildConcurrencyHeaders(),
          {'If-Unmodified-Since': '2026-06-01T10:05:00Z'},
        );
        ctrl.dispose();
      });
    });

    test('preserves dirty field on conflict, patches untouched clean field, supports accept & keep', () async {
      final form = <String, dynamic>{'name': 'Мой черновик', 'floors': 5};
      final ctrl = LiveConflictController(
        entityType: 'saved_location',
        entityId: 42,
        initialVersion: '2026-06-01T10:00:00Z',
        readCurrentValues: () => Map<String, dynamic>.from(form),
        onSilentPatchCleanField: (k, v) => form[k] = v,
        onAcceptServerData: (data) {
          if (data.containsKey('name')) form['name'] = data['name'];
          if (data.containsKey('floors')) form['floors'] = data['floors'];
        },
      )..attach(bus);

      // User edits `name` locally (dirty), leaves `floors` untouched (clean)
      ctrl.markDirty('name');

      bus.publish(RealtimeDomainEvent.fromActionMap({
        'entity_type': 'saved_location',
        'action_type': 'update',
        'entity_id': '42',
        'updated_at': '2026-06-01T10:10:00Z',
        'actor_name': 'Инженер Сергей',
        'entity_data': {'id': 42, 'name': 'Серверное имя', 'floors': 12},
      }));

      await Future<void>.delayed(Duration.zero);

      // Clean field patched silently, dirty field NOT overwritten!
      expect(form['floors'], 12);
      expect(form['name'], 'Мой черновик');
      expect(ctrl.hasConflict, isTrue);
      expect(ctrl.conflictingFields['name'], 'Серверное имя');
      expect(ctrl.lastActorName, 'Инженер Сергей');
      // Base version stays old until conflict resolved
      expect(ctrl.baseVersion, '2026-06-01T10:00:00Z');

      // Choice 1: keepMyInput dismisses banner and advances baseVersion
      ctrl.keepMyInput();
      expect(ctrl.hasConflict, isFalse);
      expect(form['name'], 'Мой черновик');
      expect(ctrl.baseVersion, '2026-06-01T10:10:00Z');

      // Another conflict arrives -> Choice 2: acceptServerValues overwrites with server
      bus.publish(RealtimeDomainEvent.fromActionMap({
        'entity_type': 'saved_location',
        'action_type': 'update',
        'entity_id': '42',
        'updated_at': '2026-06-01T10:20:00Z',
        'entity_data': {'id': 42, 'name': 'Финальное имя', 'floors': 12},
      }));
      await Future<void>.delayed(Duration.zero);
      expect(ctrl.hasConflict, isTrue);

      ctrl.acceptServerValues();
      expect(ctrl.hasConflict, isFalse);
      expect(form['name'], 'Финальное имя');
      expect(ctrl.baseVersion, '2026-06-01T10:20:00Z');

      ctrl.dispose();
    });

    test('remote delete disables save and raises delete warning', () async {
      final ctrl = LiveConflictController(
        entityType: 'incident',
        entityId: 77,
      )..attach(bus);

      bus.publish(RealtimeDomainEvent.fromActionMap({
        'entity_type': 'incident',
        'action_type': 'delete',
        'entity_id': '77',
        'actor_name': 'Админ',
      }));
      await Future<void>.delayed(Duration.zero);

      expect(ctrl.isDeletedRemotely, isTrue);
      expect(ctrl.canSave, isFalse);
      expect(ctrl.hasWarning, isTrue);
      ctrl.dispose();
    });

    testWidgets('LiveConflictBanner renders conflict buttons and remote-delete state', (tester) async {
      final form = <String, dynamic>{'title': 'Локально'};
      var closedPressed = false;
      final ctrl = LiveConflictController(
        entityType: 'incident',
        entityId: 7,
        readCurrentValues: () => Map<String, dynamic>.from(form),
        onAcceptServerData: (d) => form['title'] = d['title'],
      )..attach(bus);
      ctrl.markDirty('title');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LiveConflictBanner(
              controller: ctrl,
              entityLabel: 'Инцидент',
              onCloseDeleted: () => closedPressed = true,
            ),
          ),
        ),
      );

      // Initially hidden
      expect(find.text('Принять с сервера'), findsNothing);

      // Conflict arrives
      bus.publish(RealtimeDomainEvent.fromActionMap({
        'entity_type': 'incident',
        'action_type': 'update',
        'entity_id': '7',
        'actor_name': 'Оператор',
        'entity_data': {'id': 7, 'title': 'С сервера'},
      }));
      await tester.pumpAndSettle();

      expect(find.text('Принять с сервера'), findsOneWidget);
      expect(find.text('Оставить мой ввод'), findsOneWidget);

      await tester.tap(find.text('Принять с сервера'));
      await tester.pumpAndSettle();
      expect(form['title'], 'С сервера');
      expect(find.text('Принять с сервера'), findsNothing);

      // Remote delete arrives
      bus.publish(RealtimeDomainEvent.fromActionMap({
        'entity_type': 'incident',
        'action_type': 'delete',
        'entity_id': '7',
      }));
      await tester.pumpAndSettle();

      expect(find.textContaining('Сохранение недоступно'), findsOneWidget);
      await tester.tap(find.text('Закрыть'));
      expect(closedPressed, isTrue);

      ctrl.dispose();
    });

    test('handleHttpConflict parses 409 Conflict with current_entity, patches clean fields and advances baseVersion on keepMyInput', () {
      final form = <String, dynamic>{'name': 'Мой ввод', 'phone': '111'};
      final ctrl = LiveConflictController(
        entityType: 'management_company',
        entityId: 'mc-uuid-1',
        initialVersion: '2026-06-01T10:00:00Z',
        readCurrentValues: () => Map<String, dynamic>.from(form),
        onSilentPatchCleanField: (k, v) => form[k] = v,
        onAcceptServerData: form.addAll,
      );
      ctrl.markDirty('name');

      final dioError = DioException(
        requestOptions: RequestOptions(path: '/management-companies/mc-uuid-1'),
        type: DioExceptionType.badResponse,
        response: Response(
          requestOptions: RequestOptions(path: '/management-companies/mc-uuid-1'),
          statusCode: 409,
          data: {
            'detail': {
              'code': 'conflict',
              'updated_at': '2026-06-01T10:15:00Z',
              'current_entity': {
                'id': 'mc-uuid-1',
                'name': 'Имя с сервера',
                'phone': '999',
                'updated_at': '2026-06-01T10:15:00Z',
              },
            },
          },
        ),
      );

      final handled = ctrl.handleHttpConflict(dioError);
      expect(handled, isTrue);
      expect(ctrl.hasConflict, isTrue);
      expect(form['phone'], '999'); // clean field patched silently
      expect(form['name'], 'Мой ввод'); // dirty field preserved
      expect(ctrl.conflictingFields['name'], 'Имя с сервера');
      expect(ctrl.baseVersion, '2026-06-01T10:00:00Z');

      // User chooses "Оставить мой ввод" → baseVersion advances to server version for retry
      ctrl.keepMyInput();
      expect(ctrl.hasConflict, isFalse);
      expect(ctrl.baseVersion, '2026-06-01T10:15:00Z');
      expect(
        ctrl.buildConcurrencyHeaders(),
        {'If-Unmodified-Since': '2026-06-01T10:15:00Z'},
      );
      ctrl.dispose();
    });

    test('handleHttpConflict ignores non-concurrency 409 unique constraint errors', () {
      final ctrl = LiveConflictController(
        entityType: 'user',
        entityId: 5,
        initialVersion: '2026-06-01T10:00:00Z',
      );
      final uniqueErr = DioException(
        requestOptions: RequestOptions(path: '/users/5'),
        type: DioExceptionType.badResponse,
        response: Response(
          requestOptions: RequestOptions(path: '/users/5'),
          statusCode: 409,
          data: {'detail': 'username_already_taken'},
        ),
      );

      expect(ctrl.handleHttpConflict(uniqueErr), isFalse);
      expect(ctrl.hasConflict, isFalse);
      ctrl.dispose();
    });
  });
}
