import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/data_sync_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/widgets/incident_detail/incident_attachments_card.dart';

import 'offline/fake_adapter.dart';

final _ref = Provider<Ref>((ref) => ref);

class _Realtime extends Fake implements RealtimeService {}

class _Device extends Fake implements DeviceIdService {}

class _Permissions extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.accountRead: true,
      PermissionKey.incidentRead: true,
    },
  );

  void revokeAccountRead() => state = const PermissionSnapshot(
    isLoaded: true,
    permissions: {PermissionKey.incidentRead: true},
  );
}

void main() {
  test(
    'Обезличенный WS запрашивает только своё обращение, повторы и сбои безопасны',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final adapter = FakeAdapter();
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          dioProvider.overrideWithValue(fakeDio(adapter)),
        ],
      );
      addTearDown(container.dispose);
      final repo = container.read(syncRepositoryProvider);
      final sync = DataSyncService(
        container.read(_ref),
        repo,
        _Realtime(),
        _Device(),
      );
      addTearDown(sync.dispose);
      const path = '/api/v1/incidents/9';
      const version = '2026-12-14T10:20:30.123456Z';
      const action = {
        'id': 100,
        'entity_id': '9',
        'entity_type': 'incident',
        'action_type': 'update',
        'entity_data': {'id': 9, 'gis_pretrial_refresh': true},
      };
      adapter.on(
        'GET',
        path,
        (_) => const FakeReply(200, {
          'id': 9,
          'gis_appeal_guid': 'guid',
          'updated_at': version,
          'account_id': 32,
          'gis_answer_pretrial_enabled': true,
          'gis_answer_pretrial_text': 'Уведомление',
        }),
      );
      final event = container
          .read(realtimeEventBusProvider)
          .onEntity('incident', entityId: 9)
          .first;
      expect(await sync.processAction(action), isTrue);
      expect((await event).updatedAt, version);
      expect((await repo.watchIncidentById(9).first)?.accountId, 32);
      expect(await sync.processAction(action), isTrue);
      expect(adapter.calls, ['GET $path']);
      expect(adapter.requests.single.extra[offlineNoStoreExtraKey], isTrue);
      adapter.on('GET', path, (_) => const FakeReply.offline());
      final next = {...action, 'id': 101};
      expect(await sync.processAction(next), isFalse);
      expect(
        (await repo.watchIncidentById(9).first)?.gisAnswerPretrialText,
        'Уведомление',
      );
      expect(await repo.getSyncCursor('realtime:row:incident:9'), 100);
      adapter.on(
        'GET',
        path,
        (_) => const FakeReply(200, {
          'id': 9,
          'gis_appeal_guid': 'guid',
          'gis_answer_pretrial_enabled': true,
        }),
      );
      expect(await sync.processAction(next), isTrue);
      expect(
        (await repo.watchIncidentById(9).first)?.gisAnswerPretrialText,
        isNull,
      );
      adapter.on('GET', path, (_) => const FakeReply(404));
      expect(await sync.processAction({...action, 'id': 102}), isTrue);
      expect(await repo.watchIncidentById(9).first, isNull);
    },
  );

  testWidgets(
    'Документы подгружают имя PDF только по своему событию и скрывают при отзыве права',
    (tester) async {
      final adapter = FakeAdapter();
      final permissions = _Permissions();
      final container = ProviderContainer(
        overrides: [
          dioProvider.overrideWithValue(fakeDio(adapter)),
          permissionStateProvider.overrideWith(() => permissions),
        ],
      );
      addTearDown(container.dispose);
      const manual = {'id': 1, 'filename': 'Ручное.pdf', 'file_size': 2048};
      const notice = {
        'id': 2,
        'filename': 'Досудебное.pdf',
        'file_size': 1234,
        'gis_pretrial': true,
      };
      const path = '/api/v1/incidents/9/attachments';
      adapter.on('GET', path, (_) => const FakeReply(200, [manual]));
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: Scaffold(body: IncidentAttachmentsCard(incidentId: 9)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Ручное.pdf'), findsOneWidget);
      adapter.on('GET', path, (_) => const FakeReply(200, [manual, notice]));
      void publish(int parent) {
        container
            .read(realtimeEventBusProvider)
            .publish(
              RealtimeDomainEvent.fromActionMap({
                'action_type': 'create',
                'entity_type': 'incident_attachment',
                'entity_id': '2',
                'entity_data': {'id': 2, 'incident_id': parent},
              }),
            );
      }

      publish(8);
      await tester.pumpAndSettle();
      expect(adapter.calls, hasLength(1));
      publish(9);
      await tester.pumpAndSettle();
      expect(adapter.calls, hasLength(2));
      expect(find.text('Досудебное.pdf'), findsOneWidget);
      permissions.revokeAccountRead();
      await tester.pumpAndSettle();
      expect(find.text('Досудебное.pdf'), findsNothing);
      expect(find.text('Ручное.pdf'), findsOneWidget);
    },
  );
}
