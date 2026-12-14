import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/data_sync_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/services/realtime_transport.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import '../offline/fake_adapter.dart';
import 'peer_device_database.dart';

const _base = 'https://in-memory.test/api/v1';
const _org = 5;
final _ref = Provider<Ref>((ref) => ref);

class _Permissions extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    isLoaded: true,
    permissions: {PermissionKey.accountRead: true},
  );
}

/// Only the server is simulated. The adapter, the client transport, cache
/// interceptor, bus and projection writer are the production implementations.
class _Journal {
  int location = 10;
  bool hasDocument = true;
  int historySize = 0;
  final changes = <Frame>[];

  Frame handle(Frame request) {
    final path = request['path'];
    var status = 200;
    Object? body;
    switch ((request['method'], path)) {
      case ('PUT', '/api/v1/accounts/7'):
        location = jsonDecode(request['body'])['location_id'] as int;
        changes.add({
          'account': ['7'],
        });
        body = {'id': 7, 'location_id': location};
      case ('DELETE', '/api/v1/payment-documents/9'):
        hasDocument = false;
        changes.add({
          'payment_document': ['9'],
        });
        status = 204;
      case ('GET', '/api/v1/sync/status'):
        body = {'last_action_id': 301 + changes.length};
      case ('GET', '/api/v1/accounts/7'):
        body = {'id': 7, 'location_id': location};
      case ('GET', '/api/v1/payment-documents/9'):
        if (hasDocument) {
          body = {'id': 9, 'account_id': 7};
        } else {
          status = 404;
          body = {'detail': 'gone'};
        }
      case ('GET', '/api/v1/payment-documents/'):
        final params = Uri.splitQueryString(request['query']);
        if (historySize > 0) {
          expect(params['account_id'], '7');
          expect(params['latest_only'], 'false');
          expect(params['include_backfill'], 'true');
          expect(params['off_balance'], 'all');
          final offset = int.parse(params['skip']!);
          final limit = int.parse(params['limit']!);
          body = {
            'total': historySize,
            'items': [
              for (int i = offset; i < offset + limit && i < historySize; i++)
                {'id': i + 1, 'account_id': 7, 'location_id': location},
            ],
          };
          break;
        }
        if (params['account_id'] != '7' || params['latest_only'] != 'true') {
          throw StateError('Expected targeted query for last payment period');
        }
        body = {
          'items': [
            if (hasDocument)
              {'id': 9, 'account_id': 7, 'location_id': location},
          ],
        };
      default:
        throw StateError('Unexpected RPC $path');
    }
    return {
      'type': 'result',
      'v': 3,
      'request_id': request['request_id'],
      'status': status,
      'headers': {'content-type': 'application/json'},
      'body': body == null ? '' : jsonEncode(body),
    };
  }

  Frame page(int after, {bool recovery = false}) => {
    'type': 'changes',
    'v': 3,
    'organization_id': _org,
    'epoch': 'test',
    'after': after,
    'head': changes.length,
    'through': after + 1,
    'reset': false,
    'effects': changes[after],
    'recovery': recovery,
  };
}

class _Client {
  final AppDatabase db;
  final transport = RealtimeTransport(() => _org);
  final fallback = FakeAdapter();
  final outgoing = <Frame>[];
  final bus = <String>[];
  final dio = Dio(
    BaseOptions(baseUrl: _base, headers: {'Authorization': 'Bearer local'}),
  );
  final _Journal journal;
  final int user;
  late final ProviderContainer container;
  late final DataSyncService data;
  late final RealtimeService realtime;
  late final StreamSubscription<RealtimeDomainEvent> subscription;
  late Completer<Frame> _next;
  OfflineCacheStore get cache => container.read(offlineCacheStoreProvider);

  _Client(this.journal, this.user, {bool peer = false})
      : db = peer ? PeerDeviceDatabase() : AppDatabase.forTesting(NativeDatabase.memory()) {
    dio.httpClientAdapter = RealtimeAdapter(fallback, transport);
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        dioProvider.overrideWithValue(dio),
        realtimeTransportProvider.overrideWithValue(transport),
        permissionStateProvider.overrideWith(_Permissions.new),
      ],
    );
    dio.interceptors.add(OfflineCacheInterceptor(() => cache, () => false));
    final device = DeviceIdService(SecureStorageService());
    realtime = RealtimeService(SecureStorageService(), device);
    data = DataSyncService(
      container.read(_ref),
      container.read(syncRepositoryProvider),
      realtime,
      device,
    );
    transport.bind(data.applyCommittedScopes);
    subscription = container
        .read(realtimeEventBusProvider)
        .all
        .listen((e) => bus.add(e.entityType));
  }

  Future<void> seed() async {
    await cache.markWarmed('accounts');
    await cache.markWarmed('payment_documents');
    await cache.putRecords('account', [
      const OfflineRecord('7', {'id': 7, 'location_id': 10}, parentId: 10),
    ]);
    await cache.putRecords('payment_document', [
      const OfflineRecord('9', {
        'id': 9,
        'account_id': 7,
        'location_id': 10,
      }, parentId: 7),
    ]);
  }

  void _send(Frame f) {
    outgoing.add(f);
    switch (f['type']) {
      case 'query' || 'command':
        final response = journal.handle(f);
        scheduleMicrotask(() => transport.handle(response));
      case 'resume' || 'applied':
        _next.complete(f);
    }
  }

  Future<Frame> connect() {
    _next = Completer();
    transport.open(_base, _send);
    transport.handle({
      'type': 'ready',
      'v': 3,
      'rpc': true,
      'replay': true,
      'user_id': user,
      'organization_id': _org,
    });
    return _next.future.timeout(const Duration(seconds: 3));
  }

  Future<Frame> deliver(Frame frame) {
    _next = Completer();
    transport.handle(frame);
    return _next.future.timeout(const Duration(seconds: 3));
  }

  Future<void> close() async {
    transport.detach();
    await subscription.cancel();
    data.dispose();
    realtime.dispose();
    dio.close();
    container.dispose();
    await db.close();
  }
}

void main() {
  test('Выгрузка контактов сбрасывает только журнал, не меняя офлайн-телефоны', () async {
    final client = _Client(_Journal(), 44);
    addTearDown(client.close);
    final store = client.cache;
    for (final path in ['/action-logs/', '/accounts/7/phones', '/gis/executors']) {
      await store.putHttp(path, path, '[]', 200);
    }
    await store.putRecords('account_phone', [
      const OfflineRecord('1', {'id': 1, 'account_id': 7}, parentId: 7),
    ]);
    expect(await client.data.processAction({
      'id': 240,
      'entity_type': 'gis_contacts',
      'action_type': 'export',
      'entity_id': '0',
      'changes': {'exported': 1},
    }), isTrue);
    expect(await store.getHttp('/action-logs/'), isNull);
    expect(await store.getHttp('/accounts/7/phones'), isNotNull);
    expect(await store.getHttp('/gis/executors'), isNotNull);
    expect(await store.getRecord('account_phone', '1'), isNotNull);
    expect(client.fallback.calls, isEmpty);
  });

  for (final legacy in [true, false]) {
    test('Перенос телефонов обновляет даже пустой офлайн-справочник, legacy=$legacy', () async {
      SharedPreferences.setMockInitialValues({});
      final client = _Client(_Journal(), 44);
      addTearDown(client.close);
      final store = client.cache;
      await store.saveRevision('account_phones', {'watermark': 'old', 'count': 0});
      await store.putHttp('phones', '/accounts/7/phones', '[]', 200);
      client.fallback.on('GET', '/api/v1/sync/status', (_) => const FakeReply(200, {
        'last_action_id': 241,
        'bootstrap_ids': true,
        'sections': {'account_phones': {'watermark': 'new', 'count': 1}},
      }));
      client.fallback.on('GET', '/api/v1/sync/bootstrap', (request) {
        expect(request.queryParameters['section'], 'account_phones');
        return const FakeReply(200, {
          'section': 'account_phones',
          'items': [{'id': 11, 'account_id': 7, 'relation_type': 'gis_candidate'}],
          'has_more': false,
        });
      });
      final event = {
        'id': 241,
        'entity_type': 'account',
        'action_type': 'reload',
        'entity_id': '0',
        'changes': {
          'source': 'gis_contacts',
          'affected_scopes': ['account', if (!legacy) 'account_phone'],
        },
      };
      expect(await client.data.processAction(event), isTrue);
      expect(await store.getHttp('phones'), isNull);
      final phones = await store.getRecords('account_phone', parentId: 7);
      expect(phones.single['relation_type'], 'gis_candidate');
      expect(await client.data.processAction(event), isTrue);
      expect(client.fallback.calls, ['GET /api/v1/sync/status', 'GET /api/v1/sync/bootstrap']);
    });
  }

  test(
    'Даже пустой скачанный раздел получает первое изменение и связанные записи',
    () async {
      final client = _Client(_Journal(), 44);
      addTearDown(client.close);
      final store = client.cache;
      for (final section in [
        'account_phones',
        'benefits',
        'gis_bases',
        'whatsapp_conversations',
      ]) {
        await store.saveRevision(section, {'watermark': 'test', 'count': 0});
      }
      expect(
        await store.installedProjections({
          'account',
          'benefit',
          'gis_account_basis',
          'whatsapp_dialog',
          'meter',
        }, full: false),
        {'account_phone', 'benefit', 'gis_basis', 'whatsapp_conversation'},
      );
      expect(
        await store.installedProjections({'payment_document'}, full: false),
        isEmpty,
      );
      await store.invalidateRecords('benefit');
      expect(await store.installedProjections({'system'}, full: true), {
        'account_phone',
        'gis_basis',
        'whatsapp_conversation',
      });
    },
  );

  test(
    'При переносе ЛС обновляется весь скачанный архив из двух страниц',
    () async {
      SharedPreferences.setMockInitialValues({});
      final journal = _Journal()..historySize = 101;
      final client = _Client(journal, 43);
      addTearDown(client.close);
      await client.seed();
      await client.cache.markWarmed('payment_documents_full');
      await client.connect();
      journal.location = 20;
      journal.changes.add({
        'account': ['7'],
      });
      expect((await client.deliver(journal.page(0)))['applied_through'], 1);
      final history = await client.cache.getRecords(
        'payment_document',
        parentId: 7,
      );
      expect(history, hasLength(101));
      expect(history.every((d) => d['location_id'] == 20), isTrue);
      expect(client.fallback.calls, isEmpty);
    },
  );

  test(
    'Два клиента v3 — перенос ЛС онлайн и удаление последнего ПД во время разрыва связи',
    () async {
      SharedPreferences.setMockInitialValues({});
      final journal = _Journal();
      final a = _Client(journal, 41);
      addTearDown(a.close);
      final b = _Client(journal, 42, peer: true);
      addTearDown(b.close);
      expect(b.db.executor, isNot(same(a.db.executor)));
      await a.seed();
      await b.seed();
      expect((await a.connect())['after'], 0);
      expect((await b.connect())['after'], 0);

      await a.dio.put(
        '/accounts/7',
        data: {'location_id': 20},
        options: Options(headers: {'Idempotency-Key': 'move-7'}),
      );
      expect((await b.cache.getRecords('account', parentId: 10)).length, 1);
      final move = journal.page(0);
      expect((await b.deliver(move))['applied_through'], 1);
      expect(await b.cache.getRecords('account', parentId: 10), isEmpty);
      expect(
        (await b.cache.getRecords('account', parentId: 20)).single['id'],
        7,
      );
      expect(
        (await b.cache.getRecord('payment_document', '9'))?['location_id'],
        20,
      );
      expect((await a.cache.getRecord('account', '7'))?['location_id'], 10);
      final queries = b.outgoing.where((f) => f['type'] == 'query');
      expect(queries.length, 3);
      expect((await b.deliver(move))['applied_through'], 1);
      expect(queries.length, 3, reason: 'Lost ACK must not cause another read');

      b.transport.detach();
      await a.dio.delete(
        '/payment-documents/9',
        options: Options(headers: {'Idempotency-Key': 'delete-9'}),
      );
      expect(await b.cache.getRecord('payment_document', '9'), isNotNull);
      final resume = await b.connect();
      expect(resume['epoch'], 'test');
      expect(resume['after'], 1);
      final missed = journal.page(resume['after'], recovery: true);
      expect((await b.deliver(missed))['applied_through'], 2);
      expect(await b.cache.getRecords('payment_document'), isEmpty);
      expect(await b.cache.hasCollection('payment_document'), isTrue);
      expect(queries.length, 6);
      expect(b.bus, ['account', 'payment_document']);
      expect(a.outgoing.where((f) => f['type'] == 'command').length, 2);
      expect(b.outgoing.where((f) => f['type'] == 'command'), isEmpty);
      expect(journal.changes.length, 2);
      expect(a.fallback.calls, isEmpty);
      expect(b.fallback.calls, isEmpty);
      expect((await b.connect())['after'], 2);
    },
  );
}
