import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/screens/reports/payments_register_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/utils/money_format.dart';

const _payer = 'Учебный плательщик';

Future<void> _open(WidgetTester tester, Map<String, dynamic> fields) async {
  tester.view.physicalSize = const Size(1000, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final dio = Dio();
  addTearDown(() => dio.close(force: true));
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        final data = options.path.endsWith('/payments-register')
            ? {
                'rows': [
                  {
                    'id': 42,
                    'date': '2026-12-15',
                    'doc_period': '2026-11-01',
                    'channel': 'cashier',
                    'payment_method': 'cashier',
                    'fio': _payer,
                    'cashier': 'Кассир',
                    'amount': 100,
                    ...fields,
                  },
                ],
                'count': 1,
                'total': 100,
              }
            : {'boiler_houses': [], 'locations': []};
        handler.resolve(
          Response(requestOptions: options, data: data, statusCode: 200),
        );
      },
    ),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [dioProvider.overrideWithValue(dio)],
      child: const MaterialApp(
        home: PaymentsRegisterScreen(initialPeriod: '2026-12-01'),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(find.text(_payer), findsOneWidget);
}

Future<void> _checkDetails(WidgetTester tester, String when) async {
  await tester.tap(find.text(_payer));
  await tester.pumpAndSettle();
  expect(find.text('Детали оплаты'), findsOneWidget);
  expect(find.text(when), findsWidgets);
  expect(find.text('Ноябрь 2026'), findsOneWidget);
}

void main() {
  for (final stamp in [
    '2026-12-15T13:50:00+00:00',
    '2026-12-15T16:50:00+03:00',
  ]) {
    testWidgets('Список и детали совпадают с журналом по $stamp', (
      tester,
    ) async {
      await _open(tester, {
        'created_at': stamp,
        'time': stamp.substring(11, 16),
      });
      final journal = formatDateTimeRu(stamp);
      final time = journal.substring(11);
      final sameDay = journal.startsWith('15.12.2026');
      expect(
        find.text(sameDay ? '$time · Кассир' : 'Запись $journal · Кассир'),
        findsOneWidget,
      );
      await _checkDetails(
        tester,
        sameDay ? '15.12.2026 в $time' : '15.12.2026 · запись $journal',
      );
    });
  }

  testWidgets(
    'После местной полуночи дата оплаты и месяц документа сохраняются',
    (tester) async {
      final instant = DateTime(2026, 12, 16, 0, 15).toUtc().toIso8601String();
      await _open(tester, {'created_at': instant});
      expect(find.text('Запись 16.12.2026 00:15 · Кассир'), findsOneWidget);
      expect(find.text('15 ДЕКАБРЯ 2026'), findsOneWidget);
      await _checkDetails(tester, '15.12.2026 · запись 16.12.2026 00:15');
    },
  );

  for (final stamp in [null, '2026-12-15T13:50:00']) {
    testWidgets('Серверное время без зоны сохраняется при created_at=$stamp', (
      tester,
    ) async {
      await _open(tester, {'created_at': stamp, 'time': '13:50'});
      const time = '13:50 (сервер, часовой пояс не указан)';
      expect(find.text('$time · Кассир'), findsOneWidget);
      await _checkDetails(tester, '15.12.2026 · $time');
    });
  }

  testWidgets('Время импорта XLS не подставляется в платёж', (tester) async {
    await _open(tester, {
      'channel': 'xls_registry',
      'payment_method': 'bank',
      'created_at': '2026-12-20T13:50:00Z',
    });
    expect(find.text('Кассир'), findsOneWidget);
    await _checkDetails(tester, '15.12.2026');
  });
}
