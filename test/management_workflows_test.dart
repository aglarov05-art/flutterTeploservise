import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/archives_screen.dart';
import 'package:teploservice_flutter/screens/billing_screen.dart';
import 'package:teploservice_flutter/screens/receipt_generation_screen.dart';
import 'package:teploservice_flutter/screens/reports_screen.dart';
import 'package:teploservice_flutter/screens/tariffs_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';

typedef _Row = Map<String, dynamic>;

class _Api {
  final dio = Dio();
  final requests = <RequestOptions>[];
  final routes = <String, FutureOr<Object> Function(RequestOptions)>{};

  _Api() {
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (r, h) async {
          requests.add(r);
          final reply = routes[r.path];
          if (reply == null) {
            h.reject(
              DioException(
                requestOptions: r,
                type: DioExceptionType.connectionError,
              ),
            );
            return;
          }
          final data = await reply(r);
          if (data is DioExceptionType) {
            h.reject(DioException(requestOptions: r, type: data));
          } else {
            h.resolve(Response(requestOptions: r, data: data, statusCode: 200));
          }
        },
      ),
    );
    routes['/locations/'] = (_) => [
      {'id': 42, 'name': 'Мира 42', 'address': 'Мира 42'},
    ];
    routes['/tariffs/billing-periods'] = (_) => [
      {
        'period': '2026-11-01',
        'is_closed': true,
        'total_charged': 230.5,
        'total_paid': 200,
        'docs_count': 2,
      },
    ];
  }

  Future<void> start(
    WidgetTester t,
    Widget page, {
    Size size = const Size(800, 900),
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.reset);
    addTearDown(dio.close);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          isOfflineProvider.overrideWithValue(false),
        ],
        child: MaterialApp(home: page),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> house(
    WidgetTester t,
    FutureOr<Object> Function(RequestOptions) handler,
  ) async {
    routes['/payment-documents/collection-analytics'] = (_) => {
      'houses': [
        {'location_id': 42, 'name': 'Мира 42', 'total_accounts': 2},
      ],
      'totals': {'total_accounts': 2},
    };
    routes['/payment-documents/collection-analytics/42'] = handler;
    routes['/payment-documents/filters'] = (_) => {
      'locations': <_Row>[],
      'boiler_houses': <_Row>[],
    };
    await start(t, const ReportsScreen(initialReportType: 'house_summary'));
    await _tap(t, find.text('Мира 42'));
  }

  Future<void> archive(
    WidgetTester t,
    FutureOr<Object> Function(RequestOptions) handler,
  ) async {
    routes['/archives/periods'] = (_) => [
      {
        'period': '2026-11-01',
        'period_label': 'Ноябрь 2026',
        'total_paid': 302.25,
      },
    ];
    routes['/archives/summary'] = (_) => {
      'earliest_period': '2026-11-01',
      'latest_period': '2026-11-01',
    };
    routes['/archives/by-period'] = handler;
    await start(t, const ArchivesScreen(), size: const Size(390, 844));
    await _tap(t, find.text('Ноябрь 2026'));
  }
}

Future<void> _tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

Finder _search() => find.byWidgetPredicate(
  (w) =>
      w is TextField &&
      w.decoration?.hintText == 'Поиск ЛС, ФИО или квартиры...',
);

_Row _accounts(String name) => {
  'summary': {'total_accounts': 2, 'paid_accounts': 1, 'unpaid_accounts': 1},
  'accounts': [
    {'account_number': '100', 'fio': '$name 100', 'is_paid': true},
    {
      'account_number': '200',
      'fio': '$name 200',
      'is_paid': false,
      'total_debt': 25.35,
    },
  ],
};

_Row _archivePage(int start, int count, {int total = 201}) => {
  'total': total,
  'items': List<_Row>.generate(
    count,
    (i) => {
      'id': start + i + 1,
      'resident': 'Абонент №${start + i + 1}',
      'account_number': '${start + i + 1}',
      'charged_total': 150.25,
      'debt_end': 16.20,
    },
  ),
};

void main() {
  late _Api api;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    api = _Api();
  });

  testWidgets(
    'Отчёт руководителя открывается после повтора сбоя загрузки периодов',
    (t) async {
      final periods = api.routes['/tariffs/billing-periods']!;
      api.routes['/tariffs/billing-periods'] = (_) =>
          DioExceptionType.connectionError;
      api.routes['/payment-documents/periods'] = (_) =>
          DioExceptionType.connectionError;
      api.routes['/payment-documents/collection-analytics'] = (_) => {
        'houses': [
          {'location_id': 42, 'name': 'Мира 42', 'total_accounts': 2},
        ],
        'totals': {'total_accounts': 2},
      };
      await api.start(
        t,
        const ReportsScreen(initialReportType: 'house_summary'),
      );
      expect(find.text('Не удалось загрузить периоды'), findsOneWidget);
      api.routes['/tariffs/billing-periods'] = periods;
      await _tap(t, find.text('Повторить'));
      expect(find.text('Мира 42'), findsOneWidget);
      expect(api.requests.last.queryParameters['period_from'], '2026-11-01');
      expect(api.requests.last.queryParameters['period_to'], '2026-11-01');
    },
  );

  testWidgets('Онлайн-сбой отчёта предлагает повтор с исходными фильтрами', (
    t,
  ) async {
    const path = '/payment-documents/collection-analytics';
    api.routes[path] = (_) => DioExceptionType.connectionError;
    await api.start(t, const ReportsScreen(initialReportType: 'house_summary'));
    expect(find.textContaining('Завершите синхронизацию'), findsNothing);
    expect(find.text('Повторить'), findsOneWidget);
    api.routes[path] = (_) => {
      'houses': [
        {'location_id': 42, 'name': 'Мира 42', 'total_accounts': 2},
      ],
      'totals': {'total_accounts': 2},
    };
    await _tap(t, find.text('Повторить'));
    expect(find.text('Мира 42'), findsOneWidget);
    final calls = api.requests.where((r) => r.path == path).toList();
    expect(calls, hasLength(2));
    expect(calls.first.queryParameters, calls.last.queryParameters);
  });

  testWidgets('На 320 экран отмены начислений доступен до подтверждения', (
    t,
  ) async {
    await api.start(t, const BillingScreen(), size: const Size(320, 568));
    await _tap(t, find.textContaining('Отменить начисление ('));
    expect(find.text('Нет').hitTestable(), findsOneWidget);
    await _tap(t, find.text('Нет'));
    expect(api.requests.where((r) => r.method == 'POST'), isEmpty);
  });

  testWidgets(
    'Ф17 поиск ЛС сохраняет фокус, поздний ответ не заменяет свежий',
    (t) async {
      final old = Completer<Object>();
      await api.house(t, (r) {
        final query = r.queryParameters['search'];
        if (query == 'Пе') return old.future;
        return _accounts(query ?? 'Все');
      });
      final field = _search();
      await t.enterText(field, 'П');
      await t.pump(const Duration(milliseconds: 100));
      expect(field, findsOneWidget);
      expect(
        api.requests.where((r) => r.queryParameters.containsKey('search')),
        isEmpty,
      );
      await t.enterText(field, 'Пе');
      await t.pump(const Duration(milliseconds: 350));
      await t.pump();
      expect(field, findsOneWidget);
      expect(
        t
            .widget<EditableText>(
              find.descendant(of: field, matching: find.byType(EditableText)),
            )
            .focusNode
            .hasFocus,
        isTrue,
      );
      expect(find.text('Все 200'), findsNothing);
      await t.enterText(field, 'Петров');
      await t.pump(const Duration(milliseconds: 350));
      await t.pumpAndSettle();
      old.complete(_accounts('Старое'));
      await t.pumpAndSettle();
      expect(find.text('Петров 100'), findsOneWidget);
      expect(find.text('Старое 100'), findsNothing);
      await _tap(t, find.text('Долг'));
      expect(find.text('Петров 200'), findsOneWidget);
      expect(find.text('Петров 100'), findsNothing);
      final calls = api.requests.where((r) => r.path.endsWith('/42')).toList();
      expect(calls.map((r) => r.queryParameters['search']), [
        null,
        'Пе',
        'Петров',
      ]);
      expect(calls.last.queryParameters['off_balance'], 'exclude');
      expect(calls.last.queryParameters['period_date'], '2026-11-01');
    },
  );

  testWidgets(
    'Ф17 ошибка поиска не теряет запрос, повтор и очистка учитывают фильтр',
    (t) async {
      var failed = false;
      await api.house(t, (r) {
        final query = r.queryParameters['search'];
        if (query != null && !failed) {
          failed = true;
          return DioExceptionType.connectionError;
        }
        return _accounts(query ?? 'Все');
      });
      await _tap(t, find.text('Опл'));
      await t.enterText(_search(), ' Иванов ');
      await t.pump(const Duration(milliseconds: 350));
      await t.pumpAndSettle();
      expect(_search(), findsOneWidget);
      expect(find.text('Все 100'), findsNothing);
      expect(find.text(' Иванов '), findsOneWidget);
      await _tap(t, find.text('Повторить'));
      expect(find.text('Иванов 100'), findsOneWidget);
      expect(find.text('Иванов 200'), findsNothing);
      await _tap(t, find.byTooltip('Очистить'));
      await t.pump(const Duration(milliseconds: 350));
      await t.pumpAndSettle();
      expect(find.text('Все 100'), findsOneWidget);
      expect(find.text('Все 200'), findsNothing);
      expect(api.requests.last.queryParameters.containsKey('search'), isFalse);
    },
  );

  testWidgets(
    'Ф28 архив 201 запись, сбой второй страницы и повтор с тем же смещением',
    (t) async {
      var failed = false;
      await api.archive(t, (r) {
        if ((r.queryParameters['skip'] ?? 0) == 0) return _archivePage(0, 200);
        if (!failed) {
          failed = true;
          return DioExceptionType.connectionError;
        }
        return _archivePage(200, 1);
      });
      expect(find.text('Показано 200 из 201').hitTestable(), findsWidgets);
      final list = find.byType(Scrollable).last;
      await t.scrollUntilVisible(
        find.text('Загрузить ещё'),
        1000,
        scrollable: list,
      );
      await _tap(t, find.text('Загрузить ещё'));
      expect(find.text('Абонент №200'), findsOneWidget);
      expect(find.text('Показано 200 из 201').hitTestable(), findsWidgets);
      await _tap(t, find.byKey(const Key('archive_period_load_more')));
      expect(find.text('Абонент №201'), findsOneWidget);
      expect(find.text('Записей в архиве: 201'), findsOneWidget);
      expect(find.text('Загрузить ещё'), findsNothing);
      final requests = api.requests.where((r) => r.path.endsWith('by-period'));
      expect(requests.map((r) => r.queryParameters['skip'] ?? 0), [
        0,
        200,
        200,
      ]);
      expect(
        requests.every(
          (r) =>
              r.queryParameters['period'] == '2026-11' &&
              r.queryParameters['limit'] == 200,
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'Квитанции не показывают сумму другого дома при сбое статистики',
    (t) async {
      api.routes['/payment-documents/periods'] = (_) => ['2026-11-01'];
      api.routes['/org-requisites/'] = (_) => [];
      api.routes['/receipts/templates'] = (_) => [];
      api.routes['/receipts/batch-data'] = (_) => {'items': []};
      var failed = false;
      api.routes['/receipts/stats'] = (r) {
        if (r.queryParameters['location_id'] == null) {
          return {'total_accounts': 500, 'with_debt': 93, 'total_debt': 9000.5};
        }
        if (!failed) {
          failed = true;
          return DioExceptionType.connectionError;
        }
        return {'total_accounts': 17, 'with_debt': 2, 'total_debt': 205.25};
      };
      await api.start(t, const ReceiptGenerationScreen());
      expect(find.text('500'), findsOneWidget);
      await _tap(t, find.byKey(const Key('receipts_select_house_btn')));
      await _tap(t, find.text('Мира 42'));
      expect(find.text('500'), findsNothing);
      expect(find.text('Не удалось обновить статистику'), findsOneWidget);
      await _tap(t, find.text('Повторить'));
      expect(find.text('17'), findsOneWidget);
      final last = api.requests.lastWhere((r) => r.path.endsWith('/stats'));
      expect(last.queryParameters, {'period': '2026-11', 'location_id': 42});
    },
  );

  testWidgets('Тарифы — повтор сбоя использует текущие фильтры', (t) async {
    var failed = false;
    api.routes['/tariffs/'] = (r) {
      if (!failed && r.queryParameters['service'] == 'heating') {
        failed = true;
        return DioExceptionType.connectionError;
      }
      return [
        {
          'id': 1,
          'location_name': 'Мира 42',
          'location_id': 42,
          'service': 'heating',
          'effective_from': '2026-11-01',
          'rate': 50.35,
        },
      ];
    };
    api.routes['/extra-services/'] = (_) => {'items': []};
    await api.start(t, const TariffsScreen());
    await _tap(t, find.byTooltip('Показать неактивные'));
    await _tap(
      t,
      find.descendant(
        of: find.byType(FilterChip),
        matching: find.text('Отопление'),
      ),
    );
    expect(find.text('Ошибка загрузки'), findsOneWidget);
    await _tap(t, find.text('Повторить'));
    expect(find.text('Мира 42'), findsOneWidget);
    final calls = api.requests.where((r) => r.path == '/tariffs/').toList();
    expect(calls.last.queryParameters, {
      'active_only': false,
      'service': 'heating',
    });
    expect(calls.last.queryParameters, calls[calls.length - 2].queryParameters);
  });

  testWidgets('Подтверждение начисления показывает суммы и отправляет проверенную ревизию', (t) async {
    final revision = 'a' * 64;
    api.routes['/tariffs/mass-charge/summary'] = (_) => {
      'prior_total_exact': '85.00',
      'total_exact': '200.35',
      'charges_made': 2,
      'requires_review': false,
      'revision': revision,
    };
    api.routes['/tariffs/mass-charge'] = (_) => {'charged': 2, 'total_amount': 200.35};
    await api.start(t, const BillingScreen());
    await _tap(t, find.textContaining('Запустить начисление'));
    expect(find.textContaining('Было 85,00 ₽ → Станет 200,35 ₽'), findsOneWidget);
    expect(api.requests.where((r) => r.method == 'POST'), isEmpty);
    await _tap(t, find.text('Начислить'));
    final post = api.requests.singleWhere((r) => r.method == 'POST');
    expect(post.path, '/tariffs/mass-charge');
    expect(post.data['preview_revision'], revision);
  });

  testWidgets(
    'Начисление в одном доме можно отменить без записи и подтвердить с верным домом',
    (t) async {
      api.routes['/tariffs/mass-charge'] = (_) => {
        'charged': 2,
        'total_amount': 200.35,
      };
      await api.start(t, const BillingScreen(), size: const Size(320, 568));
      await _tap(t, find.text('Все дома'));
      await _tap(t, find.text('Мира 42'));
      await _tap(t, find.textContaining('Запустить начисление'));
      await _tap(t, find.text('Отмена'));
      expect(api.requests.where((r) => r.method == 'POST'), isEmpty);
      await _tap(t, find.textContaining('Запустить начисление'));
      await _tap(t, find.text('Начислить'));
      final post = api.requests.singleWhere((r) => r.method == 'POST');
      expect(post.path, '/tariffs/mass-charge');
      expect(post.data['location_id'], 42);
    },
  );
}
