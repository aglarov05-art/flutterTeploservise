import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/payment_documents_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/server_reachability_service.dart';

class _StaticPermNotifier extends PermissionStateNotifier {
  final PermissionSnapshot _snap;
  _StaticPermNotifier(this._snap);
  @override
  PermissionSnapshot build() => _snap;
}

class _StaticReachNotifier extends ServerReachabilityNotifier {
  @override
  ServerReachability build() => ServerReachability.reachable;
}

class _CapturingAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) onFetch;
  _CapturingAdapter(this.onFetch);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      onFetch(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonBody(Object data) => ResponseBody.fromString(
      jsonEncode(data),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json; charset=utf-8'],
      },
    );

void main() {
  group('defaultPaymentDocumentsSortOrder & formatLastPaymentDateRu', () {
    test('числовые и датные сортировки по умолчанию desc, текстовые — asc', () {
      expect(defaultPaymentDocumentsSortOrder('last_payment'), 'desc');
      expect(defaultPaymentDocumentsSortOrder('total_paid'), 'desc');
      expect(defaultPaymentDocumentsSortOrder('debt_end'), 'desc');
      expect(defaultPaymentDocumentsSortOrder('total_charged'), 'desc');
      expect(defaultPaymentDocumentsSortOrder('period'), 'desc');
      expect(defaultPaymentDocumentsSortOrder('address'), 'asc');
      expect(defaultPaymentDocumentsSortOrder('apartment'), 'asc');
      expect(defaultPaymentDocumentsSortOrder('fio'), 'asc');
      expect(defaultPaymentDocumentsSortOrder('account_number'), 'asc');
    });

    test('форматирует ISO-дату последней оплаты в dd.MM.yyyy', () {
      expect(formatLastPaymentDateRu('2026-12-04'), '04.12.2026');
      expect(formatLastPaymentDateRu('2026-11-30T10:15:00+00:00'), '30.11.2026');
      expect(formatLastPaymentDateRu(null), isNull);
      expect(formatLastPaymentDateRu(''), isNull);
      expect(formatLastPaymentDateRu('invalid'), isNull);
    });
  });

  group('buildPaymentDocumentsQueryParams', () {
    test('без поиска передаёт выбранную сортировку', () {
      final params = buildPaymentDocumentsQueryParams(
        sortBy: 'address',
        sortOrder: 'asc',
      );
      expect(params['sort_by'], 'address');
      expect(params['sort_order'], 'asc');
      expect(params.containsKey('search'), isFalse);
    });

    test('поиск по номеру дома («150а») сохраняет сортировку по адресу от малого к большому', () {
      final params = buildPaymentDocumentsQueryParams(
        search: ' 150а ',
        sortBy: 'address',
        sortOrder: 'asc',
      );
      expect(params['search'], '150а');
      expect(params['sort_by'], 'address');
      expect(params['sort_order'], 'asc');
    });

    test('поиск по ФИО или дому уважает выбранную пользователем сортировку', () {
      final params = buildPaymentDocumentsQueryParams(
        search: '150а',
        sortBy: 'debt_end',
        sortOrder: 'desc',
      );
      expect(params['search'], '150а');
      expect(params['sort_by'], 'debt_end');
      expect(params['sort_order'], 'desc');
    });

    test('поиск «дом,кв» (включая литеры и точку) включает сортировку по квартире', () {
      for (final query in ['25,10', '25.10', '150а,10', '150А, 4А', '25 , 5']) {
        final params = buildPaymentDocumentsQueryParams(
          search: query,
          sortBy: 'debt_end',
          sortOrder: 'desc',
        );
        expect(params['search'], query);
        expect(params['sort_by'], 'apartment', reason: 'query=$query');
        expect(params['sort_order'], 'asc', reason: 'query=$query');
      }
    });

    test('фильтры передаются только когда заданы', () {
      final params = buildPaymentDocumentsQueryParams(
        accountId: 7,
        periodDate: '2026-10-01',
        locationId: 40207,
        sortBy: 'address',
        sortOrder: 'asc',
        hasDebt: true,
        minDebt: 100,
        maxDebt: 5000,
      );
      expect(params['account_id'], 7);
      expect(params['period_date'], '2026-10-01');
      expect(params['location_id'], 40207);
      expect(params['has_debt'], isTrue);
      expect(params.containsKey('has_overpayment'), isFalse);
      expect(params['min_debt'], 100);
      expect(params['max_debt'], 5000);
    });

    test('передаёт sort_by=last_payment и sort_order=desc', () {
      final params = buildPaymentDocumentsQueryParams(
        sortBy: 'last_payment',
        sortOrder: 'desc',
      );
      expect(params['sort_by'], 'last_payment');
      expect(params['sort_order'], 'desc');
    });
  });

  testWidgets(
      'PaymentDocumentsScreen: выбор «Последние оплаты» ставит desc, показывает даты и перезагружает при WS-оплате',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final listRequests = <Map<String, dynamic>>[];
    final bus = RealtimeEventBus();
    addTearDown(bus.dispose);

    final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'));
    dio.httpClientAdapter = _CapturingAdapter((opts) async {
      if (opts.path.endsWith('/payment-documents/periods')) {
        return _jsonBody(['2026-12-01']);
      }
      if (opts.path.endsWith('/payment-documents/locations')) {
        return _jsonBody([]);
      }
      if (opts.path.endsWith('/payment-documents/statistics')) {
        return _jsonBody({
          'count': 2,
          'total_debt': 5000.0,
          'total_charged': 6000.0,
          'total_paid': 5297.8,
          'debtors_count': 1,
          'overpaid_count': 0,
        });
      }
      if (opts.path.endsWith('/payment-documents/')) {
        listRequests.add(Map<String, dynamic>.from(opts.queryParameters));
        return _jsonBody({
          'items': [
            {
              'id': 101,
              'account_id': 501,
              'account_number': '236128B0010',
              'fio': 'Магомедов Свежий Плательщик',
              'address': 'ул. Ирчи Казака, д. 128В, кв. 1',
              'period_date': '2026-12-01',
              'total_charged': 3000.0,
              'total_paid': 5297.8,
              'total_debt_start': 2297.8,
              'total_debt_end': 0.0,
              'total_recalc': 0.0,
              'last_payment_date': '2026-12-04',
              'last_payment_at': '2026-12-04T10:10:46+00:00',
            },
            {
              'id': 102,
              'account_id': 502,
              'account_number': '236128B0020',
              'fio': 'Алиев Без Оплат',
              'address': 'ул. Ирчи Казака, д. 128В, кв. 2',
              'period_date': '2026-12-01',
              'total_charged': 3000.0,
              'total_paid': 0.0,
              'total_debt_start': 2000.0,
              'total_debt_end': 5000.0,
              'total_recalc': 0.0,
              'last_payment_date': null,
              'last_payment_at': null,
            },
          ],
          'total': 2,
          'skip': 0,
          'limit': 100,
        });
      }
      return _jsonBody({});
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          realtimeEventBusProvider.overrideWithValue(bus),
          permissionStateProvider.overrideWith(
            () => _StaticPermNotifier(
              const PermissionSnapshot(
                permissions: {PermissionKey.accountRead: true},
                isLoaded: true,
              ),
            ),
          ),
          serverReachabilityProvider.overrideWith(_StaticReachNotifier.new),
          outboxSummaryProvider.overrideWith((_) => Stream.value(const OutboxSummary())),
          outboxActiveItemsProvider.overrideWith((_) => Stream.value(const [])),
          outboxSyncActivityProvider.overrideWith((_) => const Stream.empty()),
        ],
        child: const MaterialApp(home: PaymentDocumentsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    // Начальная загрузка — по адресу asc, и дата оплаты уже видна на карточке.
    expect(listRequests.isNotEmpty, isTrue);
    expect(listRequests.last['sort_by'], 'address');
    expect(listRequests.last['sort_order'], 'asc');
    expect(find.text('Опл. 04.12.2026'), findsOneWidget);

    // Открываем Dropdown и выбираем «Последние оплаты» -> автоматически sort_order=desc!
    await tester.tap(find.byKey(const ValueKey('payment_docs_sort_dropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Последние оплаты').last);
    await tester.pumpAndSettle();

    expect(listRequests.last['sort_by'], 'last_payment');
    expect(listRequests.last['sort_order'], 'desc');
    expect(find.text('Опл. 04.12.2026'), findsOneWidget);

    // WS-событие новой оплаты в режиме last_payment триггерит перезагрузку списка.
    final beforeWsCount = listRequests.length;
    bus.publish(
      RealtimeDomainEvent(
        entityType: 'cashier_operation',
        action: RealtimeAction.create,
        rawAction: 'create',
        entityId: '999',
        parentType: 'payment_document',
        parentId: 102,
        receivedAt: DateTime.now(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();

    expect(listRequests.length, greaterThan(beforeWsCount));
    expect(listRequests.last['sort_by'], 'last_payment');
    expect(listRequests.last['sort_order'], 'desc');

    // Кнопка стрелки переворачивает направление на asc.
    await tester.tap(find.byKey(const ValueKey('payment_docs_sort_order_btn')));
    await tester.pumpAndSettle();
    expect(listRequests.last['sort_by'], 'last_payment');
    expect(listRequests.last['sort_order'], 'asc');
  });

  testWidgets(
      'PaymentDocumentsScreen: умная пагинация подгружает все >200 документов до конца, дедуплицирует и восстанавливается после ошибки',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const totalDocs = 250;
    final allDocs = List<Map<String, dynamic>>.generate(
      totalDocs,
      (i) => {
        'id': i + 1,
        'account_id': 1000 + i + 1,
        'account_number': 'LS-${(i + 1).toString().padLeft(4, '0')}',
        'fio': 'Абонент №${i + 1}',
        'address': 'ул. Ленина, д. 1, кв. ${i + 1}',
        'period_date': '2026-12-01',
        'total_charged': 1000.0,
        'total_paid': 0.0,
        'total_debt_start': 500.0,
        'total_debt_end': 1500.0,
        'total_recalc': 0.0,
      },
    );

    final listRequests = <Map<String, dynamic>>[];
    var failThirdPageOnce = true;
    final bus = RealtimeEventBus();
    addTearDown(bus.dispose);

    final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'));
    dio.httpClientAdapter = _CapturingAdapter((opts) async {
      if (opts.path.endsWith('/payment-documents/periods')) {
        return _jsonBody(['2026-12-01']);
      }
      if (opts.path.endsWith('/payment-documents/locations')) {
        return _jsonBody([]);
      }
      if (opts.path.endsWith('/payment-documents/statistics')) {
        return _jsonBody({
          'count': totalDocs,
          'total_debt': totalDocs * 1500.0,
          'total_charged': totalDocs * 1000.0,
          'total_paid': 0.0,
          'debtors_count': totalDocs,
          'overpaid_count': 0,
        });
      }
      if (opts.path.endsWith('/payment-documents/')) {
        final q = Map<String, dynamic>.from(opts.queryParameters);
        listRequests.add(q);
        final skip = (q['skip'] as num?)?.toInt() ?? 0;
        final limit = (q['limit'] as num?)?.toInt() ?? 100;

        // Имитируем разовую ошибку сети на 3-й странице (skip == 200)
        if (skip == 200 && failThirdPageOnce) {
          failThirdPageOnce = false;
          return ResponseBody.fromString(
            jsonEncode({'detail': 'Temporary error'}),
            500,
            headers: {
              Headers.contentTypeHeader: ['application/json; charset=utf-8'],
            },
          );
        }

        final pageItems = allDocs.skip(skip).take(limit).toList();
        return _jsonBody({
          'items': pageItems,
          'total': totalDocs,
          'skip': skip,
          'limit': limit,
        });
      }
      return _jsonBody({});
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          realtimeEventBusProvider.overrideWithValue(bus),
          permissionStateProvider.overrideWith(
            () => _StaticPermNotifier(
              const PermissionSnapshot(
                permissions: {PermissionKey.accountRead: true},
                isLoaded: true,
              ),
            ),
          ),
          serverReachabilityProvider.overrideWith(_StaticReachNotifier.new),
          outboxSummaryProvider.overrideWith((_) => Stream.value(const OutboxSummary())),
          outboxActiveItemsProvider.overrideWith((_) => Stream.value(const [])),
          outboxSyncActivityProvider.overrideWith((_) => const Stream.empty()),
        ],
        child: const MaterialApp(home: PaymentDocumentsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    // 1) Первая страница: skip=0, limit=100, счётчик «Показано 100 из 250 док.»
    expect(listRequests.length, 1);
    expect(listRequests.last['skip'], 0);
    expect(listRequests.last['limit'], 100);
    expect(find.text('Показано 100 из 250 док.'), findsOneWidget);

    final listFinder = find.byKey(const Key('payment_docs_list'));
    final listView = tester.widget<ListView>(listFinder);
    final ctrl = listView.controller!;

    // 2) Прокрутка к низу 1-й страницы автоматически подгружает 2-ю (skip=100)
    ctrl.jumpTo(ctrl.position.maxScrollExtent - 200);
    await tester.pumpAndSettle();
    expect(listRequests.any((r) => r['skip'] == 100 && r['limit'] == 100), isTrue);
    expect(find.text('Показано 200 из 250 док.'), findsOneWidget);

    // 3) Прокрутка к низу 2-й страницы пытается подгрузить 3-ю (skip=200),
    //    получает 500 -> сохраняет 200 строк и показывает кнопку «Повторить»
    ctrl.jumpTo(ctrl.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('pd_pagination_retry_btn')), findsOneWidget);
    expect(find.text('Показано 200 из 250 док.'), findsOneWidget);

    // 4) Повтор загружает оставшиеся 50 строк (до Абонент №250) без ограничений!
    await tester.tap(find.byKey(const Key('pd_pagination_retry_btn')));
    await tester.pumpAndSettle();
    ctrl.jumpTo(ctrl.position.maxScrollExtent);
    await tester.pumpAndSettle();

    expect(find.text('250 док.'), findsOneWidget);
    expect(find.text('Абонент №250'), findsOneWidget);
    expect(find.byKey(const Key('pd_pagination_end')), findsOneWidget);
    expect(find.byKey(const Key('pd_pagination_scroll_top_btn')), findsOneWidget);

    // 5) Смена направления сортировки сбрасывает пагинацию на skip=0
    await tester.tap(find.byKey(const ValueKey('payment_docs_sort_order_btn')));
    await tester.pumpAndSettle();
    expect(listRequests.last['skip'], 0);
    expect(listRequests.last['limit'], 100);
  });
}
