import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/screens/reports/payments_register_screen.dart';
import 'package:teploservice_flutter/screens/reports_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';

class _StubAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = [];
  final dynamic Function(RequestOptions options) handler;

  _StubAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final payload = handler(options);
    return ResponseBody.fromString(
      jsonEncode(payload),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  testWidgets(
      'PaymentsRegisterScreen: месяц / период, котельная / конкретный дом, детали оплаты',
      (tester) async {
    final adapter = _StubAdapter((opts) {
      if (opts.path.contains('/boiler-houses/')) {
        return [
          {
            'id': 10,
            'address': 'Котельная Центральная',
            'site_number': 1,
          },
          {
            'id': 20,
            'address': 'Котельная Южная',
            'site_number': 2,
          },
        ];
      }
      if (opts.path.contains('/locations/')) {
        return [
          {
            'id': 101,
            'name': 'ул. Ирчи Казака, д. 128В',
            'boiler_house_id': 10,
          },
          {
            'id': 102,
            'name': 'ул. Красноярская, д. 35',
            'boiler_house_id': 10,
          },
          {
            'id': 201,
            'name': 'ул. Южная, д. 9',
            'boiler_house_id': 20,
          },
        ];
      }
      if (opts.path.contains('/reports/payments-register')) {
        final bhId = opts.queryParameters['boiler_house_id'];
        final locId = opts.queryParameters['location_id'];
        final pm = opts.queryParameters['payment_method']?.toString() ?? 'all';
        final rows = <Map<String, dynamic>>[
          {
            'id': 600079,
            'doc_id': 423059,
            'doc_period': '2026-12-01',
            'account_id': 36073,
            'location_id': 101,
            'location_name': 'ул. Ирчи Казака, д. 128В',
            'boiler_house_id': 10,
            'boiler_house_name': 'Уч. 1 · Котельная Центральная',
            'channel': 'cashier',
            'channel_label': 'Касса',
            'payment_method': 'cashier',
            'payment_method_label': 'Касса',
            'date': '2026-12-09',
            'time': '19:34',
            'account_number': '236128В1020',
            'fio': 'Юсупова Фатима Идрисовна',
            'address': 'ул. Ирчи Казака, д. 128В, кв. 102',
            'amount': 9044.68,
            'service': 'Техобслуживание, ОДН Электричество',
            'services': [
              {'service': 'Техобслуживание', 'amount': 8573.48},
              {'service': 'ОДН Электричество', 'amount': 471.20},
            ],
            'period_from': '2026-10-01',
            'period_to': '2026-11-30',
            'period_label': 'Октябрь — Ноябрь 2026',
            'period_is_doc_fallback': false,
            'cashier': 'Бадахов Бахтияр',
            'note': 'Сверка по чеку №91617463',
          },
          {
            'id': 600081,
            'doc_id': 423060,
            'doc_period': '2026-12-01',
            'account_id': 36074,
            'location_id': 101,
            'location_name': 'ул. Ирчи Казака, д. 128В',
            'boiler_house_id': 10,
            'boiler_house_name': 'Уч. 1 · Котельная Центральная',
            'channel': 'cashier',
            'channel_label': 'Банк',
            'payment_method': 'bank',
            'payment_method_label': 'Банк',
            'date': '2026-12-09',
            'time': '20:10',
            'account_number': '236128В1030',
            'fio': 'Магомедов М.М.',
            'address': 'ул. Ирчи Казака, д. 128В, кв. 103',
            'amount': 4500.00,
            'service': 'Техобслуживание',
            'services': [
              {'service': 'Техобслуживание', 'amount': 4500.00},
            ],
            'period_from': '2026-12-01',
            'period_to': '2026-12-01',
            'period_label': 'Декабрь 2026',
            'period_is_doc_fallback': false,
            'cashier': 'Бадахов Бахтияр',
            'note': 'Сбербанк',
          },
        ];
        final filtered = rows.where((r) {
          if (bhId != null && r['boiler_house_id'] != bhId) return false;
          if (locId != null && r['location_id'] != locId) return false;
          if (pm != 'all' && r['payment_method'] != pm) return false;
          return true;
        }).toList();
        final sum = filtered.fold<double>(
            0, (a, r) => a + ((r['amount'] as num).toDouble()));
        final cashRows =
            filtered.where((r) => r['payment_method'] == 'cashier').toList();
        final bankRows =
            filtered.where((r) => r['payment_method'] == 'bank').toList();
        return {
          'source': 'all',
          'payment_method': pm,
          'grouped': true,
          'rows': filtered,
          'total': sum,
          'count': filtered.length,
          'skip': 0,
          'limit': 200,
          'shown': filtered.length,
          'truncated': false,
          'has_more': false,
          'by_channel': {
            'cashier': {
              'label': 'Касса',
              'amount': sum,
              'count': filtered.length,
              'operations_count': filtered.length,
            },
            'xls_registry': {
              'label': 'Реестр XLS/банк',
              'amount': 0.0,
              'count': 0,
            },
          },
          'by_payment_method': {
            'cashier': {
              'label': 'Касса',
              'amount': cashRows.fold<double>(
                  0, (a, r) => a + ((r['amount'] as num).toDouble())),
              'count': cashRows.length,
            },
            'bank': {
              'label': 'Банк',
              'amount': bankRows.fold<double>(
                  0, (a, r) => a + ((r['amount'] as num).toDouble())),
              'count': bankRows.length,
            },
          },
        };
      }
      return [];
    });

    final dio = Dio(BaseOptions(baseUrl: 'https://example.test/api/v1'))
      ..httpClientAdapter = adapter;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [dioProvider.overrideWithValue(dio)],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const PaymentsRegisterScreen(
            initialPeriod: '2026-12-01',
            availablePeriods: ['2026-12-01', '2026-11-01'],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. Первичная загрузка: месяц Декабрь 2026 по дате оплаты + группировка по tx
    final initReq = adapter.requests
        .firstWhere((r) => r.path.contains('/reports/payments-register'));
    expect(initReq.queryParameters['date_from'], '2026-12-01');
    expect(initReq.queryParameters['date_to'], '2026-12-31');
    expect(initReq.queryParameters['group_by_tx'], true);

    // Отображаются кто оплатил, за какой период и итого
    expect(find.text('Юсупова Фатима Идрисовна'), findsOneWidget);
    expect(find.text('За Октябрь — Ноябрь 2026'), findsOneWidget);
    expect(find.text('ИТОГО ПОСТУПЛЕНИЙ'), findsOneWidget);

    // 2. Тап на оплату -> открывается шторка «Детали оплаты» с разбивкой по услугам
    await tester.tap(find.text('Юсупова Фатима Идрисовна'));
    await tester.pumpAndSettle();
    expect(find.text('Детали оплаты'), findsOneWidget);
    expect(find.text('За период: Октябрь — Ноябрь 2026'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Открыть карточку лицевого счёта'),
      250,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('Открыть карточку лицевого счёта'), findsOneWidget);

    // Закрываем шторку
    await tester.tap(find.byTooltip('Закрыть'));
    await tester.pumpAndSettle();

    // 3. Выбор котельной и конкретного дома котельной
    await tester.tap(find.text('Все дома'));
    await tester.pumpAndSettle();
    expect(find.text('Объект отчёта'), findsOneWidget);
    expect(find.textContaining('Котельная Центральная'), findsWidgets);

    // Выбираем конкретный дом котельной «ул. Ирчи Казака, д. 128В»
    await tester.tap(find.text('ул. Ирчи Казака, д. 128В'));
    await tester.pumpAndSettle();

    final scopedReq = adapter.requests
        .lastWhere((r) => r.path.contains('/reports/payments-register'));
    expect(scopedReq.queryParameters['boiler_house_id'], 10);
    expect(scopedReq.queryParameters['location_id'], 101);

    // 4. Фильтр способа оплаты «Банк»
    await tester.tap(find.text('Банк').first);
    await tester.pumpAndSettle();
    final bankReq = adapter.requests
        .lastWhere((r) => r.path.contains('/reports/payments-register'));
    expect(bankReq.queryParameters['payment_method'], 'bank');
    expect(find.text('Магомедов М.М.'), findsOneWidget);
    expect(find.text('Юсупова Фатима Идрисовна'), findsNothing);

    // 5. Переключение в режим «Период (от — до)»
    await tester.tap(find.text('Период (от — до)'));
    await tester.pumpAndSettle();
    expect(find.text('Сегодня'), findsOneWidget);
    expect(find.text('7 дней'), findsOneWidget);
  });

  testWidgets('ReportsScreen показывает пункт «Реестр оплат» в категории «Реестры»',
      (tester) async {
    final adapter = _StubAdapter((opts) {
      if (opts.path.contains('/tariffs/billing-periods')) {
        return {
          'periods': [
            {'period': '2026-12-01', 'is_closed': true, 'total_paid': 10000.0},
          ],
        };
      }
      return [];
    });
    final dio = Dio(BaseOptions(baseUrl: 'https://example.test/api/v1'))
      ..httpClientAdapter = adapter;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [dioProvider.overrideWithValue(dio)],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const ReportsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('Реестр оплат'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Реестр оплат'), findsOneWidget);
  });
}
