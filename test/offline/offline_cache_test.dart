import 'dart:io';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/cashier_detail_models.dart';
import 'package:teploservice_flutter/repositories/offline_accounts.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'fake_adapter.dart';

void main() {
  late AppDatabase db;
  late OfflineCacheStore store;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    store = OfflineCacheStore(db);
  });

  tearDown(() => db.close());

  Map<String, dynamic> account(int id, int location, [String fio = '']) =>
      {'id': id, 'location_id': location, 'account_number': 'A$id', 'fio': fio};

  Map<String, dynamic> doc(int id, int accountId, double debt, {String fio = ''}) => {
        'id': id,
        'account_id': accountId,
        'total_debt_end': debt,
        'fio': fio,
        'account_number': 'A$accountId',
        'period_date': '2026-10-01',
      };

  group('OfflineResolver', () {
    test('первый чек без сети использует приглашение именно своего ЛС', () async {
      await store.putRecords(OfflineCollections.account, OfflineResolver.accountRecords([
        {...account(1, 10), 'qr_invite_token': 'OtherOffline1234'},
        {...account(2, 10), 'qr_invite_token': 'TestOffline12345'},
      ]));
      await store.putRecords(OfflineCollections.paymentDocument, OfflineResolver.paymentDocRecords([
        doc(101, 2, 500),
        doc(102, 3, 0),
        {...doc(103, 1, 0), 'account_qr_invite_token': 'ExistingToken123'},
      ]));

      Future<String> portalUrl(int id) async {
        final raw = await OfflineResolver.resolve(store, '/payment-documents/$id/details', {});
        final details = CashierDocumentDetails.fromJson(raw as Map<String, dynamic>);
        return ReceiptDataModel.fromLocalDetails(details).effectiveInfoQrs.first.url;
      }

      expect(await portalUrl(101), endsWith('?r=TestOffline12345'));
      expect(await portalUrl(102), ReceiptDataModel.defaultJkhPortalUrl);
      expect(await portalUrl(103), endsWith('?r=ExistingToken123'));
    });

    test('коллекция не предзагружена — null, перехватчик пойдёт в HTTP-кэш', () async {
      expect(await OfflineResolver.resolve(store, '/accounts', {'location_id': '1'}), isNull);
    });

    test('счета дома, которого пользователь не открывал', () async {
      await store.putRecords(OfflineCollections.account,
          OfflineResolver.accountRecords([account(3, 1), account(1, 1), account(2, 9)]));
      final rows = await OfflineResolver.resolve(store, '/accounts', {'location_id': '1'}) as List;
      expect(rows.map((r) => r['id']), [1, 3]);
      expect(await OfflineResolver.resolve(store, '/accounts/2', {}), containsPair('location_id', 9));
    });

    test('платёжные документы: фильтр по дому, долгу, поиск и страница', () async {
      await store.putRecords(OfflineCollections.account,
          OfflineResolver.accountRecords([account(1, 10), account(2, 10), account(3, 20)]));
      await store.putRecords(OfflineCollections.paymentDocument, OfflineResolver.paymentDocRecords([
        doc(101, 1, 500, fio: 'Иванов Иван'),
        doc(102, 2, -20, fio: 'Петров'),
        doc(103, 3, 900, fio: 'Сидоров'),
      ]));

      final byHouse = await OfflineResolver.resolve(
          store, '/payment-documents', {'location_id': '10'}) as Map;
      expect(byHouse['total'], 2);
      expect((byHouse['items'] as List).map((d) => d['id']), [101, 102], reason: 'по долгу, desc');

      final debtors = await OfflineResolver.resolve(
          store, '/payment-documents', {'has_debt': 'true'}) as Map;
      expect((debtors['items'] as List).map((d) => d['id']), [103, 101]);

      final search = await OfflineResolver.resolve(
          store, '/payment-documents', {'search': 'иванов'}) as Map;
      expect((search['items'] as List).single['id'], 101);

      final page = await OfflineResolver.resolve(
          store, '/payment-documents', {'skip': '1', 'limit': '1'}) as Map;
      expect(page['total'], 3);
      expect((page['items'] as List).single['id'], 101);

      expect(await OfflineResolver.resolve(store, '/payment-documents', {'period_date': '2026-01-01'}),
          isNull, reason: 'история периодов не предзагружается');

      // Частичный кэш без полного прогрева не выдаёт ложный 200 {items: []} для чужого ЛС/дома
      expect(await OfflineResolver.resolve(store, '/payment-documents', {'account_id': '999'}),
          isNull, reason: 'должен уступить HTTP-кэшу или сетевой ошибке');
    });

    test('пустая коллекция ПД даже с меткой warmedAt не выдаёт ложный 200 {items: []}', () async {
      await store.markWarmed('payment_documents');
      await store.markWarmed('all');
      expect(await OfflineResolver.resolve(store, '/payment-documents', {}), isNull);
      expect(await OfflineResolver.resolve(store, '/payment-documents/statistics', {}), isNull);
    });

    test('полный список дома из онлайн-ответа заменяет записи этого дома', () async {
      await store.putRecords(OfflineCollections.account,
          OfflineResolver.accountRecords([account(1, 10), account(2, 10), account(3, 20)]));
      await OfflineResolver.absorb(
          store, '/accounts', {'location_id': '10', 'limit': '10000'}, [account(2, 10, 'новое')]);
      final house = await store.getRecords(OfflineCollections.account, parentId: 10);
      expect(house.single['fio'], 'новое', reason: 'счёт 1 удалён на сервере');
      expect(await store.getRecords(OfflineCollections.account, parentId: 20), hasLength(1));
    });
  });

  group('OfflineCacheInterceptor', () {
    late FakeAdapter adapter;
    late Dio dio;
    var unreachable = false;

    setUp(() {
      unreachable = false;
      adapter = FakeAdapter();
      dio = fakeDio(adapter);
      dio.interceptors.add(OfflineCacheInterceptor(() => store, () => unreachable));
    });

    test('успешный GET сохраняется и отдаётся при обрыве связи', () async {
      adapter.on('GET', '/api/v1/tariffs/', (_) => const FakeReply(200, [{'id': 1, 'price': 10}]));
      final online = await dio.get('/tariffs/', queryParameters: {'device_id': 'abc'});
      expect(online.extra[offlineCacheExtraKey], isNot(true));
      await Future<void>.delayed(const Duration(milliseconds: 50)); // запись — в фоне

      adapter.on('GET', '/api/v1/tariffs/', (_) => const FakeReply.offline());
      // device_id другой — ключ кэша от него не зависит.
      final offline = await dio.get('/tariffs/', queryParameters: {'device_id': 'xyz'});
      expect(offline.extra[offlineCacheExtraKey], isTrue);
      expect(offline.data, [{'id': 1, 'price': 10}]);
    });

    test('сервер недоступен — запрос не уходит, запись мгновенно падает', () async {
      unreachable = true;
      adapter.on('POST', '/api/v1/accounts/', (_) => const FakeReply(201, {}));
      await expectLater(
        dio.post('/accounts/', data: {}),
        throwsA(isA<DioException>()
            .having((e) => e.type, 'type', DioExceptionType.connectionError)
            .having((e) => e.error, 'error', isA<SocketException>())),
      );
      expect(adapter.calls, isEmpty);
    });

    test('отказ сервера (403) кэшем не подменяется', () async {
      adapter.on('GET', '/api/v1/users/', (_) => const FakeReply(200, [{'id': 1}]));
      await dio.get('/users/');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      adapter.on('GET', '/api/v1/users/', (_) => const FakeReply(403, {'detail': 'permission_denied'}));
      await expectLater(dio.get('/users/'), throwsA(isA<DioException>()));
    });

    test('профиль /users/me в HTTP-кэш не пишется', () async {
      adapter.on('GET', '/api/v1/users/me', (_) => const FakeReply(200, {'id': 1}));
      await dio.get('/users/me');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(await db.select(db.httpCacheEntries).get(), isEmpty);
    });
  });

  group('OfflineAccounts', () {
    test('создание, правка и удаление без сети', () async {
      final repo = SyncRepository(db);
      final accounts = OfflineAccounts(repo, store);
      final id = await accounts.create(AccountCreate(locationId: 10, accountNumber: '777'));
      var rows = await store.getRecords(OfflineCollections.account, parentId: 10);
      expect(rows.single['account_number'], '777');
      expect(rows.single[offlinePendingField], isTrue);

      await accounts.update(id, AccountUpdate(fio: 'Новый'));
      rows = await store.getRecords(OfflineCollections.account, parentId: 10);
      expect(rows.single['fio'], 'Новый');
      final pending = await repo.getPendingChanges();
      expect(pending, hasLength(1), reason: 'правка влита в создание');
      expect(SyncRepository.decodePayload(pending.single)['fio'], 'Новый');

      await accounts.delete(id);
      expect(await store.getRecords(OfflineCollections.account), isEmpty);
      expect(await repo.getPendingChanges(), isEmpty);
    });

    test('очистка после предзагрузки не трогает созданное без сети', () async {
      final accounts = OfflineAccounts(SyncRepository(db), store);
      await accounts.create(AccountCreate(locationId: 10, accountNumber: 'new'));
      await store.replaceRecords(OfflineCollections.account, const [],
          olderThan: DateTime.now().add(const Duration(minutes: 1)));
      expect(await store.getRecords(OfflineCollections.account), hasLength(1));
    });
  });

  test('кэш другого пользователя удаляется при смене владельца', () async {
    await store.ensureOwner(1);
    await store.putRecords(OfflineCollections.user, OfflineResolver.idRecords([{'id': 5}]));
    await store.ensureOwner(1);
    expect(await store.hasCollection(OfflineCollections.user), isTrue);
    await store.ensureOwner(2);
    expect(await store.hasCollection(OfflineCollections.user), isFalse);
  });
}
