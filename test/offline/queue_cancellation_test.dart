import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/offline_edit_permission.dart';
import 'package:teploservice_flutter/providers/pending_count_provider.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/screens/sync_queue_screen.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/widgets/sync_center_sheet.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late SyncRepository repo;
  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = SyncRepository(db);
  });
  tearDown(() => db.close());

  Future<PendingChangeDb> create() async {
    await repo.saveIncidentOffline(create: IncidentCreate(title: 'Прорыв'));
    return (await repo.getPendingChanges()).single;
  }

  test(
    'отмена до начала отправки исключает последующий захват записи',
    () async {
      final row = await create();
      expect(await repo.cancelPendingChange(row), isTrue);
      expect(await repo.claimPending(row.id, DateTime.now()), isNull);
      expect(await db.select(db.incidents).get(), isEmpty);
      expect(await repo.cancelPendingChange(row), isFalse);
    },
  );

  test(
    'открытый диалог отмены не стирает позднюю правку того же черновика',
    () async {
      final row = await create();
      await repo.updateIncidentOffline(
        IncidentUpdate(id: row.entityId, title: 'Уточнение'),
      );
      expect(await repo.cancelPendingChange(row), isFalse);
      final current = (await repo.getPendingChanges()).single;
      expect(SyncRepository.decodePayload(current)['title'], 'Уточнение');
    },
  );

  test(
    'рассинхронизация во время отправки сохраняет и запись, и локальный комментарий',
    () async {
      await repo.addCommentOffline(incidentId: 75, text: 'В бригаду');
      final row = (await repo.getPendingChanges()).single;
      final sending = await repo.claimPending(row.id, DateTime.now());
      expect(await repo.cancelPendingChange(row), isFalse);
      expect(await repo.cancelPendingChange(sending!), isFalse);
      expect(await db.select(db.incidentComments).get(), hasLength(1));
      expect((await repo.getPendingChangeById(row.id))?.syncStatus, 'syncing');
    },
  );

  Future<void> open(WidgetTester t, bool sheet) async {
    t.view.physicalSize = const Size(920, 1260);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          outboxActorScopeProvider.overrideWithValue(
            const OutboxActorScope(organizationId: 7, userId: 42),
          ),
          isOfflineProvider.overrideWithValue(true),
          canReadOfflineProvider.overrideWithValue(false),
          canEditOfflineProvider.overrideWithValue(true),
          syncActivityProvider.overrideWith((_) => const Stream.empty()),
          outboxSyncActivityProvider.overrideWith((_) => const Stream.empty()),
        ],
        child: MaterialApp(
          home: sheet
              ? const Scaffold(body: SyncCenterSheet())
              : const SyncQueueScreen(),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  for (final sheet in [false, true]) {
    final label = sheet ? 'Центр синхронизации' : 'Очередь';
    testWidgets(
      '$label сохраняет инцидент, отправка началась при открытом диалоге',
      (t) async {
        final row = await create();
        await open(t, sheet);
        if (sheet) {
          await t.tap(find.text('Удалить'));
        } else {
          await t.tap(find.byIcon(Icons.more_horiz_rounded));
          await t.pumpAndSettle();
          await t.tap(find.text('Удалить из очереди'));
        }
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        await repo.claimPending(row.id, DateTime.now());
        await t.pumpAndSettle();
        await t.tap(find.widgetWithText(FilledButton, 'Удалить'));
        await t.pumpAndSettle();
        expect(
          (await repo.getPendingChangeById(row.id))?.syncStatus,
          'syncing',
        );
        expect(await db.select(db.incidents).get(), hasLength(1));
        expect(find.textContaining('Запись не удалена'), findsOneWidget);
        await t.pumpWidget(const SizedBox.shrink());
        await t.pump(Duration.zero);
      },
    );
    testWidgets('$label предупреждает, что сервер мог принять операцию', (
      t,
    ) async {
      final outbox = OfflineOutboxRepository(db);
      final item = await outbox.enqueue(
        organizationId: 7,
        userId: 42,
        operationType: OutboxOperationType.foreground,
        title: 'Проверка сохранения',
        endpoint: '/incidents/7',
        payload: const {},
      );
      await open(t, sheet);
      await t.tap(
        sheet
            ? find.byKey(Key('outbox_delete_${item.id}'))
            : find.byTooltip('Удалить из очереди'),
      );
      await t.pumpAndSettle();
      expect(find.textContaining(stopCheckingConfirmation), findsOneWidget);
      await outbox.markSyncing(item.id);
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('confirm_delete_outbox_item_btn')));
      await t.pumpAndSettle();
      expect((await outbox.getById(item.id))?.status, OutboxStatus.syncing);
      expect(find.textContaining('Запись не удалена'), findsOneWidget);
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump(Duration.zero);
    });
  }
}
