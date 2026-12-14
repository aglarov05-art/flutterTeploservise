// Run via tests/test_flutter_offline_reconnect.py in the sibling backend.
// All sockets are loopback-only and the fixture owns a private device file.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/boiler_house_service.dart';
import 'package:teploservice_flutter/services/comment_service.dart';
import 'package:teploservice_flutter/services/data_sync_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/incident_service.dart';
import 'package:teploservice_flutter/services/location_service.dart';
import 'package:teploservice_flutter/services/management_company_service.dart';
import 'package:teploservice_flutter/services/meter_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/offline_cache_service.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/offline_mutation_router.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/services/realtime_transport.dart';
import 'package:teploservice_flutter/services/reconnect_sync.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/services/server_reachability_service.dart';
import 'package:teploservice_flutter/services/sync_worker.dart';

class _Loopback extends LiveTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

class _DeviceId extends DeviceIdService {
  _DeviceId(this.role) : super(SecureStorageService());
  final String role;
  @override
  Future<String> getDeviceId() async => 'reconnect-$role';
}

String env(String name) => Platform.environment['TEPLO_$name']!;
int number(String name) => int.parse(env(name));

Dio _api(String role, int port) => Dio(
  BaseOptions(
    baseUrl: 'http://127.0.0.1:$port/api/v1',
    connectTimeout: const Duration(seconds: 8),
    receiveTimeout: const Duration(seconds: 30),
    headers: {'Authorization': 'Bearer ${env(role)}'},
    queryParameters: {'device_id': 'reconnect-${role.toLowerCase()}'},
  ),
);

class _Rights extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.accountRead: true,
      PermissionKey.reportRead: true,
      PermissionKey.incidentRead: true,
      PermissionKey.incidentCommentRead: true,
      PermissionKey.meterRead: true,
    },
  );
}

final _ref = Provider<Ref>((ref) => ref);

class _Reader {
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  final device = _DeviceId('reader');
  late final container = ProviderContainer(
    overrides: [
      dioProvider.overrideWithValue(dio),
      databaseProvider.overrideWithValue(db),
      realtimeTransportProvider.overrideWithValue(transport),
      permissionStateProvider.overrideWith(_Rights.new),
    ],
  );
  late final service = RealtimeService(SecureStorageService(), device);
  late final sync = DataSyncService(
    container.read(_ref),
    container.read(syncRepositoryProvider),
    service,
    device,
  );
  late final cache = container.read(offlineCacheStoreProvider);

  static const baseline = {
    OfflineCollections.account,
    OfflineCollections.xlsPaymentDetail,
    OfflineCollections.paymentDocument,
    OfflineCollections.cashierOperation,
    OfflineCollections.benefit,
    OfflineCollections.meterValue,
    OfflineCollections.meter,
  };
  Future<void> prime() async {
    await container
        .read(offlineCacheServiceProvider)
        .refreshKnownCollections(baseline, installed: baseline);
    expect(
      await cache.installedProjections(baseline, full: false),
      containsAll(baseline),
    );
  }

  Future<Map> local(String name) async => (await cache.getRecords(name)).single;

  Future<void> dispose() async {
    await close();
    sync.dispose();
    service.dispose();
    container.dispose();
    dio.close(force: true);
    await db.close();
  }

  final transport = RealtimeTransport(() => number('TEST_ORG'));
  final dio = _api('READER', number('LOOPBACK_PORT'));
  final received = <String>{};
  int acknowledged = 0;
  int lastApplied = 0;
  int resumedFrom = 0;
  int queries = 0;
  WebSocket? active;

  _Reader() {
    dio.httpClientAdapter = RealtimeAdapter(dio.httpClientAdapter, transport);
    dio.interceptors.add(
      OfflineCacheInterceptor(() => cache, () => active == null),
    );
    transport.bind((
      scopes, {
      required recovery,
      required entityIds,
      required actionHead,
    }) async {
      try {
        await sync.applyCommittedScopes(
          scopes,
          recovery: recovery,
          entityIds: entityIds,
          actionHead: actionHead,
        );
        received.addAll(scopes);
      } catch (e, stack) {
        stdout.writeln('Apply failed: $scopes $e $stack');
        rethrow;
      }
    });
  }

  Future<void> open() async {
    final socket = await WebSocket.connect(
      'ws://127.0.0.1:${number("LOOPBACK_PORT")}/api/v1/sync/ws/reconnect-reader?token=${env("READER")}',
    );
    active = socket;
    final ready = Completer<void>();
    socket.listen((frame) {
      if (active != socket) return;
      final json = jsonDecode(frame as String) as Map<String, dynamic>;
      if (json['type'] == 'ping') {
        socket.add(jsonEncode({'type': 'pong'}));
      } else {
        transport.handle(json);
      }
    });
    transport.open(dio.options.baseUrl, (message) {
      if (message['type'] == 'query') queries++;
      if (message['type'] == 'applied') {
        acknowledged++;
        lastApplied = message['applied_through'] as int;
      }
      if (message['type'] == 'resume') resumedFrom = message['after'] as int;
      socket.add(jsonEncode(message));
      if (message['type'] == 'resume' && !ready.isCompleted) ready.complete();
    });
    await ready.future.timeout(const Duration(seconds: 10));
  }

  Future<void> until(Set<String> scopes) async {
    final deadline = DateTime.now().add(const Duration(seconds: 15));
    while (!received.containsAll(scopes) || acknowledged == 0) {
      if (DateTime.now().isAfter(deadline)) {
        fail(
          'No acknowledged WS update for ${scopes.difference(received)}, received $received',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
  }

  Future<void> close() async {
    final socket = active;
    active = null;
    transport.detach();
    await socket?.close();
    received.clear();
    acknowledged = 0;
  }

  Future<Map> row(String section) async {
    final response = await dio.get(
      '/sync/bootstrap',
      queryParameters: {'section': section},
    );
    return (response.data['items'] as List).single as Map;
  }
}

void main() {
  _Loopback();
  test(
    'Persistent offline queues recover from dropped commits and reach a second device',
    () async {
      SharedPreferences.setMockInitialValues({});
      // The two independent devices never share SQLite executors.
      final drift = driftRuntimeOptions;
      final previous = drift.dontWarnAboutMultipleDatabases;
      drift.dontWarnAboutMultipleDatabases = true;
      addTearDown(() => drift.dontWarnAboutMultipleDatabases = previous);
      final file = File(env('DRIFT_FILE'));
      expect(file.existsSync(), isFalse);
      final actor = OutboxActorScope(
        organizationId: number('TEST_ORG'),
        userId: number('WRITER_ID'),
      );
      final doc = number('DOC');
      final meter = number('METER');
      final image = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      );
      final reader = _Reader();
      addTearDown(reader.dispose);
      await reader.open();
      await reader.until({'payment_document'});
      await reader.prime();
      expect(
        (await reader.local(OfflineCollections.paymentDocument))['id'],
        doc,
      );
      expect(
        await reader.cache.getRecords(OfflineCollections.benefit),
        isEmpty,
      );
      await reader.close();
      final firstCursor = reader.lastApplied;
      expect(firstCursor, isPositive);

      final probe = _api('WRITER', number('LOSS_PORT'));
      addTearDown(() => probe.close(force: true));
      final network = ProviderContainer(
        overrides: [
          // Feed the system interface event to the production reachability
          // notifier. The health check itself goes through a real HTTP socket.
          noNetworkInterfaceProvider.overrideWithValue(false),
          serverReachabilityProvider.overrideWith(
            () => ServerReachabilityNotifier(
              () async {
                final result = await probe.get('/health/ping');
                return result.data['ok'] == true;
              },
              DateTime.now,
              Duration.zero,
            ),
          ),
        ],
      );
      addTearDown(network.dispose);
      final link = network.read(serverReachabilityProvider.notifier);
      bool offline() => network.read(isOfflineProvider);
      void loseSignal() {
        link.handleConnectivityChanged([ConnectivityResult.none]);
        expect(offline(), isTrue);
      }

      loseSignal();
      var db = AppDatabase.forTesting(NativeDatabase(file));
      var queue = OfflineOutboxRepository(db);
      var sync = SyncRepository(db);
      var cache = OfflineCacheStore(db);
      final dio = _api('WRITER', number('LOSS_PORT'));
      dio.interceptors.addAll([
        OfflineMutationInterceptor(
          repository: () => queue,
          cache: () => cache,
          actor: () => actor,
          offline: offline,
          canEdit: () => true,
          hasPermission: (_) => true,
        ),
        OfflineCacheInterceptor(() => cache, offline),
        InterceptorsWrapper(
          onRequest: (request, handler) {
            expect(offline(), isFalse, reason: 'network request while offline');
            handler.next(request);
          },
          onError: (error, handler) {
            if (error.response != null) {
              stdout.writeln(
                'HTTP ${error.response?.statusCode} ${error.requestOptions.path}: ${error.response?.data}',
              );
            }
            handler.next(error);
          },
        ),
      ]);
      addTearDown(() async {
        dio.close(force: true);
        await db.close();
      });

      // Write through the same two persistent queues as the app.
      final title = 'Тест связи ${DateTime.now().microsecondsSinceEpoch}';
      final temp = await sync.saveIncidentOffline(
        create: IncidentCreate(
          title: title,
          status: IncidentStatus.open,
          severity: 'medium',
          createdAt: DateTime.now().toUtc().toIso8601String(),
        ),
      );
      await sync.savePhotoBytesOffline(
        incidentId: temp,
        bytes: image,
        name: 'стойка.png',
      );
      // The second queue must wait for the first queue to publish the
      // incident and atomically replace its temporary ID in the chat route.
      const text = 'Проверить стояк';
      final message = await queue.enqueue(
        organizationId: actor.organizationId,
        userId: actor.userId,
        docId: temp,
        operationType: OutboxOperationType.incidentChatMessage,
        title: 'Чат',
        endpoint: '/incidents/$temp/comments/',
        payload: {'incident_id': temp, 'text': text},
      );
      final benefit = await dio.post(
        '/benefits/',
        data: {
          'account_id': number('ACCOUNT'),
          'category': 'other',
          'discount_percent': 35,
          'effective_from': '2026-12-01',
        },
      );
      expect(benefit.data['id'], isNegative);
      expect(benefit.extra[offlineQueuedExtraKey], isTrue);
      final reading = await MeterService(dio).addValue(
        meter,
        meterResourceId: number('RESOURCE'),
        valueT1: '42',
        period: DateTime(2026, 12),
        readingDate: DateTime(2026, 12, 3),
      );
      expect(reading.id, isNegative);
      final payment = await queue.enqueue(
        organizationId: actor.organizationId,
        userId: actor.userId,
        docId: doc,
        operationType: OutboxOperationType.cashierPayment,
        title: 'Оплата',
        amount: 200,
        endpoint: '/payment-documents/$doc/pay',
        payload: {'paid_heating': 200, '_cashier_version': env('VERSION')},
      );
      Future<List<OfflineOutboxDb>> pending() =>
          queue.getUnsyncedForOrganization(
            actor.organizationId,
            userId: actor.userId,
          );
      expect(await pending(), hasLength(4));
      expect(await queue.isBlocked(message), isTrue);
      expect(await sync.getPendingChanges(), hasLength(2));
      await db.close();

      // Reopen a real SQLite file. No repository or pending bytes from the
      // original connection can satisfy a read after this point.
      db = AppDatabase.forTesting(NativeDatabase(file));
      queue = OfflineOutboxRepository(db);
      sync = SyncRepository(db);
      cache = OfflineCacheStore(db);
      expect(
        (await pending()).map((r) => r.idempotencyKey),
        contains(payment.idempotencyKey),
      );
      expect(await sync.getPendingChanges(), hasLength(2));
      expect(
        (await cache.getRecords(
          OfflineCollections.benefit,
        )).single['_local_pending'],
        true,
      );
      final worker = SyncWorker(
        repository: sync,
        incidentService: IncidentService(dio, sync, _DeviceId('writer')),
        boilerHouseService: BoilerHouseService(dio, sync),
        locationService: LocationService(dio, sync),
        mcService: ManagementCompanyService(dio),
        commentService: CommentService(dio),
        cacheStore: cache,
        dio: dio,
        isServerUnreachable: offline,
      );
      final sender = OutboxSyncService(
        repository: queue,
        dio: dio,
        actorScope: () => actor,
        syncRepository: sync,
        isServerUnreachable: offline,
      );
      addTearDown(worker.dispose);
      addTearDown(sender.dispose);
      expect(await worker.syncPending(), 0);
      expect(await sender.syncPending(), 0);

      // A single recovery signal drives the production coordinator. No
      // manual retry is allowed between the six lost HTTP responses.
      var recoveries = 0;
      late Completer<int> drained;
      network.listen(serverReachabilityProvider, (_, state) {
        if (state != ServerReachability.reachable) return;
        recoveries++;
        drained.complete(
          syncAfterReconnect(
            worker: worker,
            sender: sender,
            isCurrent: () => !offline(),
            initialDelay: const Duration(milliseconds: 100),
          ),
        );
      });
      Future<int> restoreSignal() {
        drained = Completer<int>();
        link.handleConnectivityChanged([ConnectivityResult.wifi]);
        return drained.future.timeout(const Duration(seconds: 35));
      }

      expect(await restoreSignal(), 6);
      expect(recoveries, 1);
      expect(await pending(), isEmpty);
      expect(await db.select(db.pendingChanges).get(), isEmpty);
      stdout.writeln('One recovery signal drained both queues');
      final incident = (await db.select(db.incidents).get()).single;
      final photo = (await db.select(db.incidentPhotos).get()).single;
      expect(incident.backendId, isPositive);
      expect(photo.backendId, isPositive);
      expect(photo.incidentId, incident.backendId);
      final comment = (await db.select(db.incidentComments).get()).single;
      expect(comment.incidentId, incident.backendId);
      expect(comment.commentText, text);
      expect(comment.clientMessageId, message.idempotencyKey);
      expect(
        (await cache.getRecords(OfflineCollections.benefit)).single['id'],
        isPositive,
      );
      expect(
        (await cache.getRecords(OfflineCollections.meterValue)).single['id'],
        isPositive,
      );

      await reader.open();
      expect(reader.resumedFrom, firstCursor);
      await reader.until({
        'incident',
        'incident_photo',
        'incident_comment',
        'benefit',
        'payment_document',
        'cashier_operation',
        'meter_value',
      });
      expect((await reader.row('benefits'))['discount_percent'], 35);
      expect(reader.lastApplied, greaterThan(firstCursor));
      expect(
        num.parse('${(await reader.row("meter_values"))["value_t1"]}'),
        42,
      );
      expect((await reader.row('cashier_operations'))['amount'], 200);
      expect((await reader.row('payment_documents'))['paid_heating'], 200);
      final card = (await reader.dio.get(
        '/incidents/${incident.backendId}',
      )).data;
      expect(card['title'], title);
      final source = (card['photos'] as List).single['url'] as String;
      expect(source, startsWith('/uploads/photos/incident/'));
      final bytes = await reader.dio.get<List<int>>(
        'http://127.0.0.1:${number("LOOPBACK_PORT")}$source',
        options: Options(responseType: ResponseType.bytes),
      );
      expect(bytes.data, image);
      expect(reader.queries, greaterThanOrEqualTo(4));
      // Use a separate HTTP client so an exact cached response cannot pass
      // the comparison in place of a freshly calculated local report.
      final reference = _api('READER', number('LOOPBACK_PORT'));
      addTearDown(() => reference.close(force: true));
      const turnover = '/payment-documents/reports/turnover';
      const payments = '/payment-documents/reports/payments-register';
      const period = {'period_date': '2026-12-01', 'off_balance': 'all'};
      const register = {'off_balance': 'all'};
      final serverTotals =
          (await reference.get(turnover, queryParameters: period)).data['total']
              as Map;
      final serverRegister =
          (await reference.get(payments, queryParameters: register)).data
              as Map;
      expect(serverTotals['debt_end'], 1000);
      expect(serverRegister['total'], 200);
      final scopes = reader.received.toSet();
      await reader.close();
      final offlineTotals =
          (await reader.dio.get(
                turnover,
                queryParameters: period,
              )).data['total']
              as Map;
      final offlineRegister =
          (await reader.dio.get(payments, queryParameters: register)).data
              as Map;
      for (final field in [
        'debt_start',
        'charged',
        'paid',
        'recalc',
        'debt_end',
      ]) {
        expect(serverTotals[field], isNotNull, reason: field);
        expect(offlineTotals[field], serverTotals[field], reason: field);
      }
      expect(offlineRegister['total'], serverRegister['total']);
      expect(offlineRegister['count'], serverRegister['count']);
      stdout.writeln(
        'Offline turnover and payments register match PostgreSQL after replay',
      );
      // A second network outage must not lose the server changes after ACK.
      expect(
        (await reader.local(OfflineCollections.benefit))['discount_percent'],
        35,
      );
      expect(
        num.parse(
          '${(await reader.local(OfflineCollections.meterValue))["value_t1"]}',
        ),
        42,
      );
      expect(
        (await reader.local(OfflineCollections.cashierOperation))['amount'],
        200,
      );
      expect(
        (await reader.local(
          OfflineCollections.paymentDocument,
        ))['paid_heating'],
        200,
      );
      expect(
        (await reader.db.select(reader.db.incidents).get()).single.backendId,
        incident.backendId,
      );
      expect(
        (await reader.db.select(reader.db.incidentPhotos).get())
            .single
            .backendId,
        photo.backendId,
      );
      expect(
        (await reader.db.select(reader.db.incidentComments).get())
            .single
            .commentText,
        text,
      );
      stdout.writeln(
        'Second device acknowledged $scopes and verified all records plus the original photo',
      );

      // A concurrent edit after offline creation must not be overwritten.
      final saved = (await cache.getRecords(OfflineCollections.benefit)).single;
      final benefitPath = '/benefits/${saved["id"]}';
      expect(DateTime.tryParse('${saved["updated_at"]}'), isNotNull);
      loseSignal();
      await dio.put(benefitPath, data: {'note': 'Устройство без сети'});
      final other = _api('READER', number('LOOPBACK_PORT'));
      addTearDown(() => other.close(force: true));
      await other.put(benefitPath, data: {'note': 'Вторая сессия'});
      expect(await restoreSignal(), 0);
      expect(recoveries, 2);
      final blocked = (await pending()).single;
      expect(blocked.status, OutboxStatus.failedNeedsReview);
      final payload = OfflineOutboxRepository.decodePayload(blocked);
      expect(payload['version'], saved['updated_at']);
      expect(payload['body']['note'], 'Устройство без сети');
      expect(
        payload['_server_conflict']['current_entity']['note'],
        'Вторая сессия',
      );
      await queue.retryAllFailed(
        organizationId: actor.organizationId,
        userId: actor.userId,
      );
      expect((await pending()).single.status, OutboxStatus.failedNeedsReview);
      expect(await queue.deleteItem(blocked.id), 1);
      expect(
        (await cache.getRecords(OfflineCollections.benefit)).single['note'],
        'Вторая сессия',
      );
      expect(await pending(), isEmpty);
      stdout.writeln(
        'Conflict retained both versions, local discard restored the server copy',
      );
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
