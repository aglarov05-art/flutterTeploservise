import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/chat_providers.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/offline_edit_permission.dart';
import 'package:teploservice_flutter/providers/pending_count_provider.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/screens/cashier_detail_screen.dart';
import 'package:teploservice_flutter/screens/incident_chat_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/boiler_house_service.dart';
import 'package:teploservice_flutter/services/comment_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/incident_service.dart';
import 'package:teploservice_flutter/services/location_service.dart';
import 'package:teploservice_flutter/services/management_company_service.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/services/server_reachability_service.dart';
import 'package:teploservice_flutter/services/sync_worker.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/utils/chat_resilience.dart';
import 'package:teploservice_flutter/utils/offline_write.dart';
import 'package:teploservice_flutter/widgets/connectivity_banner.dart';
import 'package:teploservice_flutter/widgets/sync_center_sheet.dart';

import 'fake_adapter.dart';

class _AlwaysPermittedNotifier extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
        isLoaded: true,
        isAdmin: true,
        permissions: {PermissionKey.incidentCommentCreate: true},
      );
}

/// Управляемый тестовый RealtimeService для проверки WS reconnect catch-up.
class _FakeRealtimeService extends RealtimeService {
  final _testReconnectCtrl = StreamController<void>.broadcast();
  int connectCalls = 0;

  _FakeRealtimeService()
      : super(SecureStorageService(), DeviceIdService(SecureStorageService()));

  @override
  Stream<void> get onReconnect => _testReconnectCtrl.stream;

  @override
  Future<void> connect() async {
    connectCalls++;
  }

  void triggerReconnect() {
    _testReconnectCtrl.add(null);
  }

  Future<void> closeTestStreams() async {
    await _testReconnectCtrl.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // =========================================================================
  // 1. Офлайн-чат инцидента: текст + вложение -> outbox -> отправка 1 раз + дедуп
  // =========================================================================
  group('Resilient Incident Chat (offline outbox, attachments, drafts, WS catch-up)', () {
    late AppDatabase db;
    late SyncRepository syncRepo;
    late OfflineOutboxRepository outboxRepo;
    late Directory tempRoot;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      db = AppDatabase.forTesting(NativeDatabase.memory());
      syncRepo = SyncRepository(db);
      outboxRepo = OfflineOutboxRepository(db);
      tempRoot = await Directory.systemTemp.createTemp('teplo_chat_resilience_');
    });

    tearDown(() async {
      await db.close();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test('Web: вложение из памяти хранится до подтверждения и уходит с тем же ключом', () async {
      final adapter = FakeAdapter();
      final dio = fakeDio(adapter);
      final realtime = _FakeRealtimeService();
      addTearDown(realtime.closeTestStreams);
      const actor = OutboxActorScope(organizationId: 10, userId: 7);
      final container = ProviderContainer(overrides: [
        databaseProvider.overrideWithValue(db),
        dioProvider.overrideWithValue(dio),
        realtimeServiceProvider.overrideWithValue(realtime),
        isOfflineProvider.overrideWithValue(true),
        effectiveConnectionStatusProvider.overrideWithValue(ConnectionStatus.offline),
        canEditOfflineProvider.overrideWithValue(true),
        permissionStateProvider.overrideWith(_AlwaysPermittedNotifier.new),
        outboxActorScopeProvider.overrideWithValue(actor),
        currentUserIdProvider.overrideWithValue(7),
      ]);
      addTearDown(container.dispose);
      final sub = container.listen(incidentChatProvider(77), (_, _) {});
      addTearDown(sub.close);
      final bytes = Uint8List.fromList([1, 2, 3, 4]);
      final sent = await container.read(incidentChatProvider(77).notifier)
          .sendComment('Котельная', attachmentBytes: bytes, attachmentName: 'котёл.jpg');
      expect(sent, WriteOutcome.queued);
      final row = (await outboxRepo.getUnsyncedForOrganization(10,userId:7)).single;
      final key = 'chat:${row.idempotencyKey}';
      expect((await outboxRepo.blobs.get(key))?.bytes, bytes);
      adapter.on('POST','/api/v1/incidents/77/comments/with-attachment', (req) {
        final form = req.data as FormData;
        expect(form.files.single.value.filename, 'котёл.jpg');
        expect(form.files.single.value.length, bytes.length);
        expect(req.headers['Idempotency-Key'], row.idempotencyKey);
        return FakeReply(201, {
          'id': 903, 'incident_id':77, 'text':'Котельная', 'user_id':7,
          'created_at':'2026-11-24T12:00:00Z', 'client_message_id':row.idempotencyKey,
          'attachment_url':'/api/v1/incidents/77/comments/903/attachment',
          'attachment_name':'котёл.jpg', 'attachment_content_type':'image/jpeg',
        });
      });
      final service = OutboxSyncService(
        repository: outboxRepo, dio: dio, actorScope: () => actor,
        isServerUnreachable: () => false, syncRepository: syncRepo,
      );
      addTearDown(service.dispose);
      expect(await service.syncNow(), 1);
      expect(await outboxRepo.blobs.get(key), isNull);
      expect(await service.syncNow(), 0);
    });

    test('текст и вложение без сети: постоянная копия, outbox, отправка 1 раз, дедуп и удаление копии',
        () async {
      final sourceFile = File('${tempRoot.path}/camera_tmp_photo.jpg');
      await sourceFile.writeAsBytes([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]);
      final permDir = Directory('${tempRoot.path}/permanent_chat');

      final adapter = FakeAdapter();
      final sentKeys = <String>[];
      var textPosts = 0;
      var attachmentPosts = 0;

      adapter.on('GET', '/api/v1/incidents/77/comments/', (_) => const FakeReply(200, []));
      adapter.on('POST', '/api/v1/incidents/77/comments/', (req) {
        textPosts++;
        final key = req.headers['Idempotency-Key']?.toString() ?? '';
        sentKeys.add(key);
        final body = req.data as Map;
        return FakeReply(200, {
          'id': 901,
          'incident_id': 77,
          'text': body['text'],
          'client_message_id': body['client_message_id'],
          'user_id': 7,
          'sender_name': 'Иванов',
          'created_at': '2026-11-24T12:00:00Z',
        });
      });
      adapter.on('POST', '/api/v1/incidents/77/comments/with-attachment', (req) {
        attachmentPosts++;
        final key = req.headers['Idempotency-Key']?.toString() ?? '';
        sentKeys.add(key);
        final fd = req.data as FormData;
        String textVal = '';
        String? clientId;
        for (final f in fd.fields) {
          if (f.key == 'text') textVal = f.value;
          if (f.key == 'client_message_id') clientId = f.value;
        }
        return FakeReply(200, {
          'id': 902,
          'incident_id': 77,
          'text': textVal.isEmpty ? '📎 leak.jpg' : textVal,
          'client_message_id': clientId,
          'attachment_url': '/api/v1/incidents/77/comments/902/attachment',
          'attachment_name': 'leak.jpg',
          'attachment_size': 7,
          'attachment_content_type': 'image/jpeg',
          'user_id': 7,
          'sender_name': 'Иванов',
          'created_at': '2026-11-24T12:01:00Z',
        });
      });

      final dio = fakeDio(adapter);
      final fakeRealtime = _FakeRealtimeService();
      addTearDown(fakeRealtime.closeTestStreams);

      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          dioProvider.overrideWithValue(dio),
          realtimeServiceProvider.overrideWithValue(fakeRealtime),
          isOfflineProvider.overrideWithValue(true),
          effectiveConnectionStatusProvider.overrideWithValue(ConnectionStatus.offline),
          canEditOfflineProvider.overrideWithValue(true),
          permissionStateProvider.overrideWith(_AlwaysPermittedNotifier.new),
          outboxActorScopeProvider.overrideWithValue(
            const OutboxActorScope(organizationId: 10, userId: 7),
          ),
          currentUserIdProvider.overrideWithValue(7),
        ],
      );
      addTearDown(container.dispose);

      // Подписываемся на стрим чата
      final emissions = <List<IncidentComment>>[];
      final sub = container.listen(incidentChatProvider(77), (_, next) {
        if (next.hasValue) emissions.add(next.value!);
      }, fireImmediately: true);
      addTearDown(sub.close);

      final notifier = container.read(incidentChatProvider(77).notifier);

      // 1. Отправляем текст без сети
      final out1 = await notifier.sendComment('Перекрыли стояк');
      expect(out1, WriteOutcome.queued);

      // 2. Отправляем фото + подпись без сети
      final out2 = await notifier.sendComment(
        'Фото трубы',
        attachmentPath: sourceFile.path,
        attachmentName: 'leak.jpg',
        permanentAttachmentsDir: permDir,
      );
      expect(out2, WriteOutcome.queued);

      // Даже если исходный временный файл камеры удалила ОС — наша постоянная копия жива!
      await sourceFile.delete();

      final queued = await outboxRepo.getUnsyncedForOrganization(10, userId: 7);
      expect(queued, hasLength(2));
      final permCopyPath =
          OfflineOutboxRepository.decodePayload(queued[1])['local_file_path'] as String;
      expect(await File(permCopyPath).exists(), isTrue);

      // Проверяем Optimistic UI: оба сообщения видны со статусом pending (🕒)
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(emissions.last, hasLength(2));
      expect(emissions.last.every((m) => m.isPendingLocal), isTrue);
      expect(emissions.last[1].attachmentName, 'leak.jpg');

      // 3. Связь вернулась → OutboxSyncService отправляет обе записи ровно 1 раз
      final syncService = OutboxSyncService(
        repository: outboxRepo,
        dio: dio,
        actorScope: () => const OutboxActorScope(organizationId: 10, userId: 7),
        isServerUnreachable: () => false,
        syncRepository: syncRepo,
      );
      final synced = await syncService.syncNow();
      expect(synced, 2);
      expect(textPosts, 1);
      expect(attachmentPosts, 1);
      expect(sentKeys[0], queued[0].idempotencyKey);
      expect(sentKeys[1], queued[1].idempotencyKey);

      // Локальная постоянная копия вложения удалена после успешной доставки
      expect(await File(permCopyPath).exists(), isFalse);

      // В Drift ровно 2 серверных комментария, без дублей, без pending-пузырей!
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final finalMsgs = emissions.last;
      expect(finalMsgs, hasLength(2));
      expect(finalMsgs.map((m) => m.id).toList(), [901, 902]);
      expect(finalMsgs.every((m) => !m.isPendingLocal), isTrue);
      expect(finalMsgs[1].attachmentUrl, '/api/v1/incidents/77/comments/902/attachment');
    });

    test('реконнект WebSocket подтягивает пропущенные сообщения через GET ?after_id=maxId',
        () async {
      await syncRepo.upsertComments(88, [
        IncidentComment(
          id: 10,
          incidentId: 88,
          text: 'До обрыва',
          createdAt: '2026-11-24T10:00:00Z',
          userId: 1,
        ),
      ]);

      // Полная история ранее открытого чата уже была получена. Одна
      // запись last_comment из списка инцидентов не образует такой курсор.
      await syncRepo.saveChatSyncedAt(88, DateTime.utc(2026, 11, 24, 10));
      final adapter = FakeAdapter();
      final capturedAfterIds = <dynamic>[];
      adapter.on('GET', '/api/v1/incidents/88/comments/', (req) {
        capturedAfterIds.add(req.queryParameters['after_id']);
        if (req.queryParameters['after_id'] == 10) {
          return const FakeReply(200, [
            {
              'id': 11,
              'incident_id': 88,
              'text': 'Пропущенное сообщение коллеги',
              'created_at': '2026-11-24T10:02:00Z',
              'user_id': 2,
              'sender_name': 'Мастер',
            },
          ]);
        }
        return const FakeReply(200, []);
      });

      final fakeRealtime = _FakeRealtimeService();
      addTearDown(fakeRealtime.closeTestStreams);

      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          dioProvider.overrideWithValue(fakeDio(adapter)),
          realtimeServiceProvider.overrideWithValue(fakeRealtime),
          isOfflineProvider.overrideWithValue(false),
          effectiveConnectionStatusProvider.overrideWithValue(ConnectionStatus.online),
          outboxActorScopeProvider.overrideWithValue(
            const OutboxActorScope(organizationId: 10, userId: 7),
          ),
        ],
      );
      addTearDown(container.dispose);

      final sub = container.listen(incidentChatProvider(88), (_, _) {}, fireImmediately: true);
      addTearDown(sub.close);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // Имитируем возврат WebSocket после обрыва
      fakeRealtime.triggerReconnect();
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(capturedAfterIds, contains(10));
      final stored = await syncRepo.watchComments(88).first;
      expect(stored.map((c) => c.id), [10, 11]);
      expect(stored.last.text, 'Пропущенное сообщение коллеги');
    });

    test('ChatDraftStorage сохраняет и очищает черновик по (orgId, incidentId)', () async {
      await ChatDraftStorage.save(organizationId: 10, incidentId: 55, text: 'Недописанный текст');
      expect(
        await ChatDraftStorage.load(organizationId: 10, incidentId: 55),
        'Недописанный текст',
      );
      // Другая организация не видит чужой черновик
      expect(await ChatDraftStorage.load(organizationId: 20, incidentId: 55), '');

      await ChatDraftStorage.clear(organizationId: 10, incidentId: 55);
      expect(await ChatDraftStorage.load(organizationId: 10, incidentId: 55), '');
    });

    testWidgets('IncidentChatScreen показывает 🕒 для pending и ❗ + Повторить/Удалить для failed',
        (tester) async {
      await outboxRepo.enqueue(
        organizationId: 10,
        userId: 7,
        idempotencyKey: 'chat-ui-pending-1',
        operationType: OutboxOperationType.incidentChatMessage,
        title: 'Чат #55: Ждёт связи',
        endpoint: '/incidents/55/comments/',
        payload: {'incident_id': 55, 'text': 'Ждёт связи', 'user_id': 7},
        docId: 55,
      );
      final failedRow = await outboxRepo.enqueue(
        organizationId: 10,
        userId: 7,
        idempotencyKey: 'chat-ui-failed-2',
        operationType: OutboxOperationType.incidentChatMessage,
        title: 'Чат #55: Битый файл',
        endpoint: '/incidents/55/comments/',
        payload: {'incident_id': 55, 'text': 'Битый файл', 'user_id': 7},
        docId: 55,
      );
      await outboxRepo.markFailedNeedsReview(
        failedRow.id,
        retryCount: 1,
        lastErrorRu: 'Недопустимый формат файла',
      );

      final adapter = FakeAdapter();
      adapter.on('GET', '/api/v1/incidents/55/comments/', (_) => const FakeReply.offline());
      final fakeRealtime = _FakeRealtimeService();
      addTearDown(fakeRealtime.closeTestStreams);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            dioProvider.overrideWithValue(fakeDio(adapter)),
            realtimeServiceProvider.overrideWithValue(fakeRealtime),
            isOfflineProvider.overrideWithValue(true),
            effectiveConnectionStatusProvider.overrideWithValue(ConnectionStatus.offline),
            outboxActorScopeProvider.overrideWithValue(
              const OutboxActorScope(organizationId: 10, userId: 7),
            ),
            currentUserIdProvider.overrideWithValue(7),
            permissionStateProvider.overrideWith(_AlwaysPermittedNotifier.new),
          ],
          child: const MaterialApp(home: IncidentChatScreen(incidentId: 55)),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Ждёт связи'), findsOneWidget);
      expect(find.byKey(const Key('chat_pending_clock_icon')), findsOneWidget);
      expect(find.text('Битый файл'), findsOneWidget);
      expect(find.byKey(const Key('chat_failed_error_icon')), findsOneWidget);
      expect(find.byKey(Key('chat_retry_${failedRow.id}')), findsOneWidget);
      expect(find.byKey(Key('chat_delete_${failedRow.id}')), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
    });
  });

  // =========================================================================
  // 2. Единый счётчик и SyncCenterSheet (касса + чат + старое догоняющее сохранение)
  // =========================================================================
  group('Unified Sync: ConnectivityBanner + SyncCenterSheet + SyncWorker Idempotency-Key', () {
    late AppDatabase db;
    late SyncRepository syncRepo;
    late OfflineOutboxRepository outboxRepo;

    setUp(() {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      syncRepo = SyncRepository(db);
      outboxRepo = OfflineOutboxRepository(db);
    });

    tearDown(() => db.close());

    test('SyncWorker передаёт стабильный Idempotency-Key на PUT и DELETE', () async {
      await syncRepo.enqueueChange(
        entityType: 'incident',
        entityId: 15,
        actionType: 'update',
        payload: {'title': 'Обновлённый инцидент'},
      );
      await syncRepo.enqueueChange(
        entityType: 'incident',
        entityId: 16,
        actionType: 'delete',
        payload: const {},
      );

      final adapter = FakeAdapter();
      final capturedKeys = <String, String?>{};
      adapter.on('PUT', '/api/v1/incidents/15', (req) {
        capturedKeys['PUT'] = req.headers['Idempotency-Key']?.toString();
        return const FakeReply(200, {'id': 15, 'title': 'Обновлённый инцидент'});
      });
      adapter.on('DELETE', '/api/v1/incidents/16', (req) {
        capturedKeys['DELETE'] = req.headers['Idempotency-Key']?.toString();
        return const FakeReply(204, null);
      });

      final dio = fakeDio(adapter);
      final worker = SyncWorker(
        repository: syncRepo,
        incidentService: IncidentService(dio, syncRepo, DeviceIdService(SecureStorageService())),
        boilerHouseService: BoilerHouseService(dio, syncRepo),
        locationService: LocationService(dio, syncRepo),
        mcService: ManagementCompanyService(dio),
        commentService: CommentService(dio),
        cacheStore: OfflineCacheStore(db),
        dio: dio,
        isServerUnreachable: () => false,
      );

      final sent = await worker.syncNow();
      expect(sent, 2);
      expect(adapter.requests.where((r) => ['PUT','DELETE'].contains(r.method))
          .every((r) => r.headers['X-Offline-Write'] == '1'), isTrue);
      expect(capturedKeys['PUT'], isNotNull);
      expect(capturedKeys['PUT']!.isNotEmpty, isTrue);
      expect(capturedKeys['DELETE'], isNotNull);
      expect(capturedKeys['DELETE']!.isNotEmpty, isTrue);
    });

    testWidgets('ConnectivityBanner и SyncCenterSheet суммируют кассу + чат + pending_changes',
        (tester) async {
      tester.view.physicalSize = const Size(900, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      // 1) Касса (offline_outbox)
      await outboxRepo.enqueue(
        organizationId: 10,
        userId: 7,
        idempotencyKey: 'tx-unified-cash-1',
        operationType: OutboxOperationType.cashierPayment,
        title: 'Оплата · 1 200 ₽ · л/с 555',
        endpoint: '/payment-documents/5/pay',
        payload: {'paid_heating': 1200.0},
        docId: 5,
        amount: 1200.0,
      );
      // 2) Чат (offline_outbox)
      await outboxRepo.enqueue(
        organizationId: 10,
        userId: 7,
        idempotencyKey: 'tx-unified-chat-2',
        operationType: OutboxOperationType.incidentChatMessage,
        title: 'Чат #12: Выехали на объект',
        endpoint: '/incidents/12/comments/',
        payload: {'incident_id': 12, 'text': 'Выехали на объект'},
        docId: 12,
      );
      // 3) Старая очередь «догоняющее сохранение» (pending_changes)
      await syncRepo.enqueueChange(
        entityType: 'incident',
        entityId: 12,
        actionType: 'update',
        payload: {'title': 'Правка аварии №12'},
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            outboxActorScopeProvider.overrideWithValue(
              const OutboxActorScope(organizationId: 10, userId: 7),
            ),
            canEditOfflineProvider.overrideWithValue(true),
            effectiveConnectionStatusProvider.overrideWithValue(ConnectionStatus.offline),
            isOfflineProvider.overrideWithValue(true),
            syncActivityProvider.overrideWith(
              (_) => const Stream<SyncActivity>.empty(),
            ),
            outboxSyncActivityProvider.overrideWith(
              (_) => const Stream<OutboxSyncActivity>.empty(),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  ConnectivityBanner(),
                  Expanded(child: SizedBox()),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // В баннере единый счётчик: 1 касса + 1 чат + 1 правка = 3!
      expect(find.text('В очереди: 3'), findsOneWidget);

      // Клик по чипу открывает единый SyncCenterSheet со ВСЕМИ 3 записями
      await tester.tap(find.byKey(const Key('banner_queue_chip')));
      await tester.pumpAndSettle();

      expect(find.byType(SyncCenterSheet), findsOneWidget);
      expect(find.text('В очереди: 3 · касса 1200 ₽'), findsOneWidget);
      expect(find.text('Оплата · 1 200 ₽ · л/с 555'), findsOneWidget);
      expect(find.text('Чат #12: Выехали на объект'), findsOneWidget);
      expect(find.text('Правка аварии №12'), findsOneWidget);
      expect(find.byKey(const Key('sync_center_send_all_btn')), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
    });
  });

  // =========================================================================
  // 3. Касса: оптимистичный остаток долга + локальная отмена pending-платежа
  // =========================================================================
  group('Cashier Optimistic Debt & Local Cancel of Pending Outbox Payment', () {
    late AppDatabase db;
    late OfflineOutboxRepository outboxRepo;

    setUp(() {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      outboxRepo = OfflineOutboxRepository(db);
    });

    tearDown(() => db.close());

    testWidgets('показывает остаток с пометкой очереди и отменяет pending локально без /undo',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final pendingOp = await outboxRepo.enqueue(
        organizationId: 10,
        userId: 7,
        idempotencyKey: 'tx-cancel-local-001',
        operationType: OutboxOperationType.cashierPayment,
        title: 'Оплата · 1 500 ₽ · л/с 12345',
        endpoint: '/payment-documents/42/pay',
        payload: {'paid_heating': 1500.0},
        docId: 42,
        amount: 1500.0,
        accountNumber: '12345',
      );

      final adapter = FakeAdapter();
      adapter.on('GET', '/api/v1/payment-documents/42/details', (_) => const FakeReply(200, {
            'id': 42,
            'account_id': 100,
            'fio': 'Петров Пётр',
            'account_number': '12345',
            'address': 'ул. Ленина, д. 1, кв. 5',
            'period_date': '2026-11-01',
            'services': [
              {
                'key': 'heating',
                'label': 'Отопление',
                'debt_start': 2000.0,
                'charged': 0.0,
                'paid': 0.0,
                'recalc': 0.0,
                'debt_end': 2000.0,
              }
            ],
            'totals': {
              'debt_start': 2000.0,
              'charged': 0.0,
              'paid': 0.0,
              'recalc': 0.0,
              'debt_end': 2000.0,
            },
            'period_history': [],
            'ledger': [],
          }));
      adapter.on('GET', '/api/v1/import/xls-details/100', (_) => const FakeReply(200, []));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            dioProvider.overrideWithValue(fakeDio(adapter)),
            outboxActorScopeProvider.overrideWithValue(
              const OutboxActorScope(organizationId: 10, userId: 7),
            ),
            permissionStateProvider.overrideWith(_AlwaysPermittedNotifier.new),
            outboxSyncActivityProvider.overrideWith(
              (_) => const Stream<OutboxSyncActivity>.empty(),
            ),
          ],
          child: const MaterialApp(home: CashierDetailScreen(docId: 42)),
        ),
      );
      await tester.pumpAndSettle();

      // Остаток долга визуально уменьшен: 2000 - 1500 = 500 ₽ + явная пометка!
      expect(find.byKey(const Key('cashier_debt_badge_amount')), findsOneWidget);
      expect(
        (tester.widget<Text>(find.byKey(const Key('cashier_debt_badge_amount')))).data,
        '500\u00A0₽',
      );
      expect(find.byKey(const Key('cashier_debt_pending_note')), findsOneWidget);
      expect(
        (tester.widget<Text>(find.byKey(const Key('cashier_debt_pending_note')))).data,
        '(с учётом 1\u00A0500\u00A0₽ в очереди отправки)',
      );

      // Нажимаем «Отменить» на карточке pending-платежа → локальное удаление БЕЗ /undo!
      await tester.tap(find.byKey(Key('cancel_pending_outbox_${pendingOp.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm_cancel_local_outbox_btn')));
      await tester.pumpAndSettle();

      // Очередь пуста, долг вернулся к 2000 ₽, и ни одного POST /undo не ушло!
      expect(await outboxRepo.getUnsyncedForOrganization(10, userId: 7), isEmpty);
      expect(adapter.calls.where((c) => c.contains('undo')), isEmpty);
      expect(
        (tester.widget<Text>(find.byKey(const Key('cashier_debt_badge_amount')))).data,
        '2\u00A0000\u00A0₽',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
    });
  });
}
