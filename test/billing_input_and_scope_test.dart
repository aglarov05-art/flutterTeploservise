import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/benefits_screen.dart';
import 'package:teploservice_flutter/screens/billing_screen.dart';
import 'package:teploservice_flutter/screens/extra_services_screen.dart';
import 'package:teploservice_flutter/screens/receipt_generation_screen.dart';
import 'package:teploservice_flutter/screens/subsidies_screen.dart';
import 'package:teploservice_flutter/screens/tariffs_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/utils/billing_input.dart';
import 'package:teploservice_flutter/utils/money_format.dart';

import 'offline/fake_adapter.dart';

void main() {
  late FakeAdapter api;
  void get(String path, Object body) =>
      api.on('GET', '/api/v1$path', (_) => FakeReply(200, body));

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    api = FakeAdapter();
    get('/locations/', [
      {
        'id': 42,
        'name': 'Дом 42',
        'address': 'Улица Длинная, 42',
        'accounts_count': 17,
      },
    ]);
    get('/subsidies/', {'items': []});
    get('/subsidies/sources', {'budget': 'Бюджет'});
    get('/subsidies/statuses', {'assigned': 'Назначена'});
    get('/subsidies/stats', {'total_count': 0});
    get('/extra-services/', {'items': []});
    get('/extra-services/portal-catalog', {'items': []});
    get('/tariffs/', []);
    get('/benefits/categories', [
      {'code': 'veteran', 'label': 'Ветеран'},
    ]);
    get('/payment-documents/periods', ['2026-01-01']);
    get('/org-requisites/', [
      {'id': 1, 'org_name': 'Очень длинное название управляющей компании'},
    ]);
    get('/receipts/templates', [
      {'key': 'standard', 'label': 'Подробная'},
      {'key': 'compact', 'label': 'Компактная'},
    ]);
    get('/receipts/stats', {
      'total_accounts': 100,
      'with_debt': 51,
      'total_debt': 1234567.89,
    });
    get('/receipts/batch-data', {
      'items': List.generate(24, (i) => {'account_number': 'ЛС$i'}),
    });
  });

  Future<void> start(
    WidgetTester tester,
    Widget screen, {
    Size size = const Size(800, 900),
    bool? offline,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final dio = fakeDio(api);
    addTearDown(dio.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          if (offline != null) isOfflineProvider.overrideWithValue(offline),
        ],
        child: MaterialApp(home: screen),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder field(String label) => find.byWidgetPredicate(
    (w) => w is TextField && w.decoration?.labelText == label,
    description: label,
  );

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  test('Только корректные суммы, проценты, сроки и целые значения', () {
    for (final valid in ['1 234,56', '1\u00a0234.56', '1234,56', ' 1234.56 ']) {
      expect(billingDecimal(valid), 1234.56);
    }
    for (final invalid in [
      '',
      ' ',
      '-1',
      'Infinity',
      'NaN',
      '12,3,4',
      '1 2,5',
      '12.',
      '1e4',
      '0x10',
    ]) {
      expect(billingDecimal(invalid), isNull, reason: invalid);
    }
    expect(validateBillingPercent('100'), isNull);
    expect(validateBillingPercent('100,01'), isNotNull);
    expect(validateBillingPercent('0'), isNull);
    for (final invalid in ['0', '-1', '1,5', '1.0', '', '0x4']) {
      expect(billingPositiveInt(invalid), isNull);
    }
    expect(validateBillingDates('2026-01-01', '2025-12-31'), isNotNull);
    expect(validateBillingDates('2026-01-01', '2026-01-01'), isNull);
  });

  testWidgets('Редактор льготы сохраняет дробный процент без подстановок', (
    tester,
  ) async {
    get('/benefits/', [
      {
        'id': 1,
        'category': 'veteran',
        'category_label': 'Льгота ветерана',
        'discount_percent': 12.5,
        'beneficiaries_count': 1,
        'effective_from': '2026-01-01',
      },
    ]);
    api.on('PUT', '/api/v1/benefits/1', (_) => const FakeReply(200, {}));
    await start(tester, const BenefitsScreen(), size: const Size(320, 640));
    expect(find.text('12,5%'), findsOneWidget);
    await tap(tester, find.text('Льгота ветерана'));
    expect(
      tester.getTopLeft(field('С')).dy,
      lessThan(tester.getTopLeft(field('По')).dy),
    );
    await tester.enterText(field('Процент льготы (%)'), '101');
    await tester.enterText(field('Кол-во льготников'), '');
    await tap(tester, find.text('Сохранить'));
    expect(api.calls.where((e) => e.startsWith('PUT')), isEmpty);
    expect(find.text('Введите процент от 0 до 100'), findsOneWidget);
    await tester.enterText(field('Процент льготы (%)'), '15,75');
    await tester.enterText(field('Кол-во льготников'), '2');
    await tap(tester, find.text('Сохранить'));
    final body = api.requests.singleWhere((r) => r.method == 'PUT').data;
    expect(body['discount_percent'], 15.75);
    expect(body['beneficiaries_count'], 2);
  });

  testWidgets(
    'Новая субсидия проверяет даже скрытые услуги и сохраняет копейки',
    (tester) async {
      api.on('POST', '/api/v1/subsidies/', (_) => const FakeReply(201, {}));
      await start(tester, const SubsidiesScreen());
      expect(find.byType(FloatingActionButton), findsNothing);
      await tap(tester, find.text('Новая субсидия'));
      await tester.enterText(field('ID лицевого счёта'), '7');
      await tester.enterText(field('Общая сумма (₽)'), '123,45');
      await tester.enterText(field('Канализация'), '7,8,9');
      await tap(tester, find.text('Сохранить'));
      expect(api.calls.where((e) => e.startsWith('POST')), isEmpty);
      expect(find.textContaining('Введите сумму'), findsOneWidget);
      await tester.enterText(field('Канализация'), '7,89');
      await tester.enterText(field('Доход семьи (₽)'), '10 000,55');
      await tap(tester, find.text('Сохранить'));
      final body = api.requests.singleWhere((r) => r.method == 'POST').data;
      expect(body['amount_total'], 123.45);
      expect(body['amount_sewerage'], 7.89);
      expect(body['family_income'], 10000.55);
    },
  );

  testWidgets('Все статусы сбрасывает установленный фильтр', (tester) async {
    await start(tester, const SubsidiesScreen(), size: const Size(320, 568));
    await tap(tester, find.byTooltip('Фильтр по статусу'));
    await tap(tester, find.text('Назначена'));
    expect(find.text('Сбросить фильтры'), findsOneWidget);
    await tap(tester, find.byTooltip('Фильтр по статусу'));
    await tap(tester, find.text('Все статусы'));
    expect(
      api.requests
          .lastWhere((r) => r.path == '/subsidies/')
          .queryParameters
          .containsKey('status'),
      isFalse,
    );
    expect(find.text('Новая субсидия'), findsOneWidget);
  });

  testWidgets('Массовое назначение требует дом и подтверждение', (
    tester,
  ) async {
    await start(tester, const SubsidiesScreen());
    await tap(tester, find.byTooltip('Массовое назначение по дому'));
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Проверить'))
          .onPressed,
      isNull,
    );
    await tap(tester, find.byType(DropdownButtonFormField<int>));
    await tap(tester, find.textContaining('Улица Длинная').last);
    await tester.enterText(field('Ставка (₽/м²)'), '0');
    await tap(tester, find.text('Проверить'));
    expect(find.text('Введите ставку больше 0'), findsOneWidget);
    await tester.enterText(field('Ставка (₽/м²)'), '3,25');
    await tap(tester, find.text('Проверить'));
    expect(find.textContaining('в доме — 17'), findsOneWidget);
    await tap(tester, find.text('Отмена').last);
    expect(api.calls.where((e) => e.startsWith('POST')), isEmpty);
  });

  testWidgets(
    'Смена дома сбрасывает выбор удаления, без итогов удаление недоступно',
    (tester) async {
      api.on(
        'GET',
        '/api/v1/tariffs/billing-periods',
        (r) => FakeReply(200, [
          {
            'period': '2026-01-01',
            'docs_count': 7,
            'total_charged': 300.01,
            if (r.queryParameters['location_id'] == null) 'total_paid': 0,
            'hidden_backfill_periods_count': 5,
          },
        ]),
      );
      await start(tester, const BillingScreen(), size: const Size(360, 2500));
      expect(
        tester.getSize(find.text('ДОСТУПНЫЕ ПЕРИОДЫ')).height,
        lessThan(35),
      );
      await tap(tester, find.text('Удалить месяцы'));
      await tap(tester, find.text('Выбрать все'));
      expect(find.text('Удалить выбранные месяцы (1)'), findsOneWidget);
      await tap(tester, find.text('Удалить выбранные месяцы (1)'));
      expect(find.text('Было 7 ПД → Станет 0 ПД'), findsOneWidget);
      await tap(tester, find.descendant(of:find.byType(AlertDialog), matching:find.text('Отмена')));
      await tap(tester, find.text('Все дома'));
      await tap(tester, find.text('Дом 42'));
      expect(find.text('Итоги недоступны'), findsOneWidget);
      expect(find.text('Удалить месяцы'), findsNothing);
      expect(find.text('Удалить выбранные месяцы (1)'), findsNothing);
      await tap(tester, find.text('Дом 42'));
      await tap(tester, find.text('Все дома'));
      await tap(tester, find.text('Удалить месяцы'));
      expect(find.text('Отметьте месяцы для удаления'), findsOneWidget);
    },
  );
  for (final offline in [false, true]) {
    testWidgets(
      'Неполные итоги сохраняют закрытые и расчётные месяцы, офлайн $offline',
      (tester) async {
        get('/tariffs/billing-periods', [
          {
            'period': '2025-02-01',
            'docs_count': 3,
            'closed_docs_count': 3,
            'total_charged': 200,
            'total_paid': 200,
            'is_closed': true,
          },
          {
            'period': '2025-01-01',
            'docs_count': 1,
            'total_charged': 125,
            'is_backfill_only': true,
          },
        ]);
        await start(
          tester,
          const BillingScreen(),
          size: const Size(800, 2500),
          offline: offline,
        );
        expect(find.text('Итоги недоступны'), findsOneWidget);
        expect(find.text('Удалить месяцы'), findsNothing);
        expect(find.text('Закрыт'), findsOneWidget);
        expect(find.text('Расчётный'), findsOneWidget);
        await tap(tester, find.text('Февраль 2025'));
        expect(find.textContaining('Закрыть период ('), findsNothing);
        expect(find.text('Запланировать закрытие периода'), findsNothing);
        await tap(tester, find.text('Январь 2025'));
        expect(
          find.byKey(const Key('billing_backfill_debt_btn')),
          findsNothing,
        );
        expect(api.calls.where((c) => c.startsWith('POST')), isEmpty);
      },
    );
  }

  testWidgets('На 320 даты тарифа занимают разные строки', (tester) async {
    await start(tester, const TariffsScreen(), size: const Size(320, 640));
    await tap(tester, find.byTooltip('Новый тариф'));
    expect(
      tester.getTopLeft(field('Действует с')).dy,
      lessThan(tester.getTopLeft(field('Действует до')).dy),
    );
  });

  testWidgets('На 320 при отсутствии услуг доступна одна кнопка создания', (
    tester,
  ) async {
    await start(
      tester,
      const ExtraServicesScreen(),
      size: const Size(320, 300),
    );
    expect(find.byType(FloatingActionButton), findsNothing);
    await tester.scrollUntilVisible(find.text('Добавить услугу'), 100);
    await tester.pumpAndSettle();
    expect(find.text('Добавить услугу').hitTestable(), findsOneWidget);
  });

  testWidgets(
    'Изменение ЛС сбрасывает предпросмотр и исключает печать другого номера',
    (tester) async {
      await start(
        tester,
        const ReceiptGenerationScreen(),
        size: const Size(320, 740),
      );
      expect(
        tester.getTopLeft(find.text(formatRub(1234567.89))).dy,
        greaterThan(tester.getTopLeft(find.text('Всего Л/С')).dy),
      );
      await tap(tester, find.text('По Л/С'));
      final account = find.byKey(const Key('receipts_account_field'));
      await tester.enterText(account, '123');
      await tester.pumpAndSettle();
      await tap(tester, find.text('Показать'));
      expect(find.textContaining('Л/С 123 ·'), findsOneWidget);
      await tester.enterText(account, '456');
      await tester.pumpAndSettle();
      expect(find.textContaining('Л/С 123 ·'), findsNothing);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('receipts_print_btn')))
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<OutlinedButton>(
              find.byKey(const Key('receipts_download_pdf_btn')),
            )
            .onPressed,
        isNull,
      );
    },
  );

  testWidgets(
    'Смена шаблона сохраняет ручной диапазон и отражает фактическую раскладку',
    (tester) async {
      await start(tester, const ReceiptGenerationScreen());
      await tap(tester, find.byKey(const Key('receipts_select_house_btn')));
      final house = find.text('ул. Длинная, 42');
      expect(tester.widget<Text>(house).semanticsLabel, 'Улица Длинная, 42');
      await tap(tester, house);
      expect(find.text('Улица Длинная, 42'), findsOneWidget);
      await tap(tester, find.byKey(const Key('receipts_nup_1')));
      await tap(tester, find.byKey(const Key('receipts_page_range_switch')));
      final from = find.byKey(const Key('receipts_page_from_field'));
      final to = find.byKey(const Key('receipts_page_to_field'));
      await tester.enterText(from, '2');
      await tester.enterText(to, '3');
      await tap(tester, find.text('Подробная'));
      await tap(tester, find.text('Компактная').last);
      expect(tester.widget<TextField>(from).controller!.text, '2');
      expect(tester.widget<TextField>(to).controller!.text, '3');
      expect(
        tester
            .widget<ChoiceChip>(find.byKey(const Key('receipts_nup_2')))
            .selected,
        isTrue,
      );
      expect(
        api.requests
            .lastWhere((r) => r.path == '/receipts/batch-data')
            .queryParameters['per_page'],
        2,
      );
    },
  );

  testWidgets('Редактирование тарифа не предлагает сменить дом', (
    tester,
  ) async {
    get('/tariffs/', [
      {
        'id': 3,
        'service': 'heating',
        'location_id': 42,
        'location_name': 'Дом 42',
        'effective_from': '2026-01-01',
        'rate': 50.35,
      },
    ]);
    await start(tester, const TariffsScreen());
    await tap(tester, find.text('Дом 42'));
    await tap(tester, find.text('Дом 42').last);
    expect(find.textContaining('Дом можно выбрать только'), findsOneWidget);
    expect(api.requests.where((r) => r.path == '/locations/'), isEmpty);
  });

  testWidgets('Оба изменения услуги требуют подтверждение и позволяют отмену', (
    tester,
  ) async {
    get('/extra-services/', {
      'items': [
        {'id': 11, 'name': 'Домофон', 'code': 'intercom', 'is_active': true},
      ],
    });
    get('/extra-services/11/subscribers', {
      'items': [
        {
          'account_id': 1,
          'is_active': true,
          'account_number': '12345',
          'fio': 'Иван Иванов',
          'address': 'Улица Длинная, 42, кв. 6',
        },
      ],
    });
    await start(
      tester,
      const ExtraServicesScreen(),
      size: const Size(667, 375),
    );
    await tester.scrollUntilVisible(find.text('Домофон'), 100);
    await tap(tester, find.text('Домофон'));
    await tap(tester, find.byTooltip('Отключить'));
    expect(find.textContaining('ЛС 12345\nИван Иванов'), findsOneWidget);
    await tap(tester, find.text('Отмена'));
    await tap(tester, find.text('Всему дому'));
    await tap(tester, find.text('Дом 42 · ул. Длинная, 42'));
    expect(find.textContaining('Дом 42 · Улица Длинная, 42'), findsOneWidget);
    expect(find.textContaining('в доме — 17'), findsOneWidget);
    await tap(tester, find.text('Отмена'));
    expect(api.requests.where((r) => r.method != 'GET'), isEmpty);
  });

  testWidgets('Субсидия при редактировании требует сумму и сохраняет запятую', (
    tester,
  ) async {
    get('/subsidies/', {
      'items': [
        {
          'id': 2,
          'resident': 'Иван Иванов',
          'account_number': '12345',
          'source_label': 'Бюджет',
          'amount_total': 10,
        },
      ],
    });
    api.on('PUT', '/api/v1/subsidies/2', (_) => const FakeReply(200, {}));
    await start(tester, const SubsidiesScreen());
    await tap(tester, find.text('Иван Иванов'));
    await tester.enterText(field('Сумма (₽)'), '');
    await tap(tester, find.text('Сохранить'));
    expect(api.requests.where((r) => r.method == 'PUT'), isEmpty);
    await tester.enterText(field('Сумма (₽)'), '123,45');
    await tap(tester, find.text('Сохранить'));
    expect(
      api.requests.singleWhere((r) => r.method == 'PUT').data['amount_total'],
      123.45,
    );
  });

  testWidgets('Мобильный предпросмотр показывает ошибку и повторяет запрос', (
    tester,
  ) async {
    api.on(
      'GET',
      '/api/v1/receipts/batch-data',
      (_) => const FakeReply.offline(),
    );
    await start(
      tester,
      const ReceiptGenerationScreen(),
      size: const Size(360, 740),
    );
    await tap(tester, find.byKey(const Key('receipts_select_house_btn')));
    await tap(tester, find.text('ул. Длинная, 42'));
    expect(find.text('Улица Длинная, 42'), findsOneWidget);
    expect(find.text('Не удалось загрузить предпросмотр'), findsOneWidget);
    get('/receipts/batch-data', {
      'items': [
        {'account_number': '123'},
      ],
    });
    await tap(tester, find.text('Повторить'));
    expect(
      find.byKey(const Key('receipts_mobile_preview_btn')),
      findsOneWidget,
    );
  });
}
