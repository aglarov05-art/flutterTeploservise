import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/pending_count_provider.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/accounts_list_screen.dart';
import 'package:teploservice_flutter/screens/archives_screen.dart';
import 'package:teploservice_flutter/screens/benefits_screen.dart';
import 'package:teploservice_flutter/screens/cashier_detail/cashier_unified_history.dart';
import 'package:teploservice_flutter/screens/cashier_detail_screen.dart';
import 'package:teploservice_flutter/widgets/ios_ui.dart';
import 'package:teploservice_flutter/screens/debt_notices_screen.dart';
import 'package:teploservice_flutter/screens/extra_services_screen.dart';
import 'package:teploservice_flutter/screens/off_balance_screen.dart';
import 'package:teploservice_flutter/screens/org_requisites_screen.dart';
import 'package:teploservice_flutter/screens/receipt_generation_screen.dart';
import 'package:teploservice_flutter/screens/subsidies_screen.dart';
import 'package:teploservice_flutter/screens/tariffs_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/server_reachability_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';

const _period = '2026-11-01';
const _phone = Size(360, 740);
const _small = Size(320, 568);
const _wide = Size(960, 720);
const _service =
    'Техническое обслуживание и ремонт автоматизированных систем учёта потребления тепловой энергии и горячего водоснабжения многоквартирного дома';
const _company =
    'Общество с ограниченной ответственностью «Объединённая управляющая компания систем теплоснабжения жилого фонда';
typedef _Row = Map<String, dynamic>;

_Row _account(int n) => {
  'id': n,
  'account_id': n,
  'account_number': '$n'.padLeft(10, '0'),
  'fio': 'Абонент №$n',
  'address': 'Улица Длинная, 42, кв. $n',
  'is_active': true,
};

Future<void> _tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

void _visibleText(WidgetTester t, Finder f) {
  final p = t.renderObject<RenderParagraph>(f);
  expect(p.didExceedMaxLines, isFalse, reason: f.toString());
  final scale = p.getTransformTo(null).entry(0, 0);
  // Сравниваем конечный размер текста. У заголовка и суммы разный кегль.
  expect(
    p.textScaler.scale(p.text.style!.fontSize!) * scale,
    greaterThanOrEqualTo(12),
    reason: f.toString(),
  );
  final origin = p.localToGlobal(Offset.zero);
  expect(origin.dx, greaterThanOrEqualTo(0));
  expect(
    origin.dx + p.size.width * scale,
    lessThanOrEqualTo(t.view.physicalSize.width + .01),
  );
}

Future<void> _scrollToEnd(WidgetTester t) async {
  final list = t
      .stateList<ScrollableState>(find.byType(Scrollable))
      .lastWhere(
        (s) =>
            s.position.axis == Axis.vertical && s.position.maxScrollExtent > 0,
      );
  // ListView уточняет длину после построения строк у нижнего края.
  for (var i = 0; i < 6 && list.position.extentAfter > .01; i++) {
    list.position.jumpTo(list.position.maxScrollExtent);
    await t.pumpAndSettle();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    // Проверяем ширину сумм шрифтом приложения.
    await (FontLoader('Roboto')
          ..addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'))
          ..addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf')))
        .load();
  });

  late Dio dio;
  late List<RequestOptions> requests;
  late Map<String, Object Function(RequestOptions)> routes;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    requests = [];
    routes = {};
    dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            requests.add(request);
            final data = routes[request.path]?.call(request) ?? [];
            handler.resolve(
              Response(requestOptions: request, data: data, statusCode: 200),
            );
          },
        ),
      );
    addTearDown(dio.close);
  });

  Future<void> start(
    WidgetTester t,
    Widget screen, {
    Size size = _phone,
    bool dark = false,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          isOfflineProvider.overrideWithValue(false),
          permissionStateProvider.overrideWithBuild(
            (_, _) => const PermissionSnapshot(
              isLoaded: true,
              permissions: {
                PermissionKey.accountRead: true,
                PermissionKey.accountCreate: true,
                PermissionKey.accountUpdate: true,
              },
            ),
          ),
          serverReachabilityProvider.overrideWithBuild(
            (_, _) => ServerReachability.reachable,
          ),
          syncActivityProvider.overrideWith((_) => const Stream.empty()),
          outboxSyncActivityProvider.overrideWith((_) => const Stream.empty()),
          outboxSummaryProvider.overrideWith(
            (_) => Stream.value(const OutboxSummary()),
          ),
          outboxActiveItemsProvider.overrideWith((_) => Stream.value(const [])),
          outboxDocItemsProvider(1).overrideWith((_) => Stream.value(const [])),
        ],
        child: MaterialApp(
          theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
          home: screen,
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  }

  for (final size in [
    _small,
    _phone,
    const Size(390, 844),
    const Size(568, 320),
    _wide,
  ]) {
    testWidgets('Квитанции — общий долг с копейками при ${size.width}', (
      t,
    ) async {
      routes['/payment-documents/periods'] = (_) => [_period];
      routes['/receipts/stats'] = (_) => {
        'total_accounts': 500,
        'with_debt': 72,
        'total_debt': 1234567.89,
      };
      routes['/receipts/batch-data'] = (_) => {'items': []};
      await start(t, const ReceiptGenerationScreen(), size: size);
      final debt = find.text('1 234 567,89 ₽');
      expect(debt.hitTestable(), findsOneWidget);
      _visibleText(t, debt);
    });
  }
  Future<void> startCashier(WidgetTester t, Size size, {bool dark = false}) {
    routes['/payment-documents/1/details'] = (_) => {
      ..._account(1),
      'period_date': _period,
      'totals': {
        'debt_start': -1234567.89,
        'charged': 7654321.98,
        'paid': 2345678.45,
        'recalc': -1111111.25,
        'debt_end': 2962964.39,
      },
      'services': [
        {'key': 'heating', 'label': 'Отопление', 'debt_end': 2962964.39},
      ],
    };
    routes['/payment-documents/1/operations'] = (_) => {'items': []};
    return start(
      t,
      const CashierDetailScreen(docId: 1),
      size: size,
      dark: dark,
    );
  }

  for (final size in [_small, _wide]) {
    testWidgets('Касса — аванс и копейки в сводке при ${size.width}', (
      t,
    ) async {
      await startCashier(t, size);
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      for (final scale in [1.0, 1.5]) {
        t.platformDispatcher.textScaleFactorTestValue = scale;
        await t.pumpAndSettle();
        for (final label in [
          'Аванс на начало',
          '1\u00A0234\u00A0567,89\u00A0₽',
          '7\u00A0654\u00A0321,98\u00A0₽',
          '2\u00A0345\u00A0678,45\u00A0₽',
          '−1\u00A0111\u00A0111,25\u00A0₽',
        ]) {
          _visibleText(t, find.text(label).first);
        }
        final total = find.byKey(const Key('cashier_debt_badge_amount'));
        expect(t.widget<Text>(total).data, '2\u00A0962\u00A0964,39\u00A0₽');
        _visibleText(t, total);
        final first = t.getTopLeft(find.text('Аванс на начало'));
        final last = t.getBottomRight(find.text('−1\u00A0111\u00A0111,25\u00A0₽').first);
        expect(last.dy - first.dy, lessThan(size.height * .4));
      }
    });
  }
  for (final dark in [false, true]) {
    testWidgets('Касса — справка, PDF, чек и край списка, тёмная тема $dark', (
      t,
    ) async {
      t.view.padding = const FakeViewPadding(bottom: 34);
      await startCashier(t, const Size(375, 700), dark: dark);
      final guide = find.byKey(const ValueKey('accountant_help_button'));
      final pdf = find.byKey(const Key('cashier_appbar_pdf_btn'));
      for (final finder in [guide, pdf]) {
        expect(t.widget(finder), isA<IosCircleIconButton>());
        expect(t.getSize(finder), const Size(34, 34));
      }
      expect(t.getRect(guide).overlaps(t.getRect(pdf)), isFalse);
      final bar = find.byKey(const Key('cashier_mobile_bottom_bar'));
      final receipt = find.byKey(const Key('cashier_mobile_receipt_btn'));
      expect(
        find.descendant(of: receipt, matching: find.text('Чек')),
        findsOneWidget,
      );
      expect(find.byTooltip('Выдать чек об оплате'), findsOneWidget);
      expect(find.byTooltip('Квитанция PDF'), findsOneWidget);
      expect(t.getRect(receipt).height, greaterThanOrEqualTo(44));
      expect(t.getRect(receipt).bottom, lessThanOrEqualTo(700 - 34));
      final decoration =
          t.widget<DecoratedBox>(bar).decoration as BoxDecoration;
      expect(decoration.border!.top.width, greaterThanOrEqualTo(1));
      expect(decoration.boxShadow, isNotEmpty);
      await _scrollToEnd(t);
      final bottom = t.getBottomLeft(find.byType(CashierUnifiedHistory)).dy;
      expect(t.getTopLeft(bar).dy - bottom, greaterThanOrEqualTo(47.9));
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
    'Ошибка обновления скрывает оплату и блокирует PDF устаревшего ПД',
    (t) async {
      await startCashier(t, _phone);
      expect(find.text('Принять оплату'), findsOneWidget);
      routes['/payment-documents/1/details'] = (_) => 'unexpected response';
      await t.tap(find.byTooltip('Обновить'));
      await t.pumpAndSettle();
      expect(find.text('Повторить'), findsOneWidget);
      expect(find.byKey(const Key('cashier_mobile_bottom_bar')), findsNothing);
      final pdf = find.byKey(const Key('cashier_appbar_pdf_btn'));
      expect(t.widget<IosCircleIconButton>(pdf).onPressed, isNull);
      routes['/payment-documents/1/details'] = (_) => {
        ..._account(1),
        'period_date': _period,
        'totals': {'paid': 100},
        'services': [],
      };
      await t.tap(find.text('Повторить'));
      await t.pumpAndSettle();
      expect(find.text('Принять оплату'), findsOneWidget);
      expect(t.widget<IosCircleIconButton>(pdf).onPressed, isNotNull);
    },
  );

  for (final (label, key) in [
    ('Принять оплату', 'cashier_smart_amount_field'),
    ('Оплата по услуге', 'cashier_service_amount_field'),
  ]) {
    testWidgets('Касса 320×568 — кнопка «$label» целиком открывает форму', (
      t,
    ) async {
      await startCashier(t, _small);
      final button = find.text(label);
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      for (final scale in [1.0, 1.5]) {
        t.platformDispatcher.textScaleFactorTestValue = scale;
        await t.pumpAndSettle();
        expect(button.hitTestable(), findsOneWidget);
        _visibleText(t, button);
        final paragraph = t.renderObject<RenderParagraph>(button);
        for (final word in RegExp(r'\S+').allMatches(label)) {
          final selection = TextSelection(
            baseOffset: word.start,
            extentOffset: word.end,
          );
          expect(
            paragraph.getBoxesForSelection(selection),
            hasLength(1),
            reason: 'Перенос внутри «${word.group(0)}» при масштабе $scale',
          );
        }
      }
      t.platformDispatcher.textScaleFactorTestValue = 1;
      await t.pumpAndSettle();
      await t.tap(button);
      await t.pumpAndSettle();
      expect(find.byKey(Key(key)), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }

  for (final dark in [false, true]) {
    testWidgets(
      'Касса 960×442 — контраст выбранного режима, тёмная тема $dark',
      (t) async {
        await startCashier(t, const Size(960, 442), dark: dark);
        final total = find.byKey(const Key('cashier_debt_badge_amount'));
        expect(t.widget<Text>(total).data, '2\u00A0962\u00A0964,39\u00A0₽');
        _visibleText(t, total);
        for (final label in ['Одной суммой', 'По услуге', 'Вручную']) {
          final selected = find.text(label);
          if (label != 'Одной суммой') await _tap(t, selected);
          expect(selected.hitTestable(), findsOneWidget);
          final material = find
              .ancestor(of: selected, matching: find.byType(Material))
              .first;
          final bg = t.widget<Material>(material).color!;
          final fg = t
              .renderObject<RenderParagraph>(selected)
              .text
              .style!
              .color!;
          expect(bg.a, 1);
          final luminance = [fg.computeLuminance(), bg.computeLuminance()]
            ..sort();
          expect(
            (luminance.last + .05) / (luminance.first + .05),
            greaterThanOrEqualTo(4.5),
            reason: '$label, текст $fg, фон $bg',
          );
        }
        expect(t.takeException(), isNull);
      },
    );
  }

  for (final size in [_small, _phone]) {
    testWidgets('Реквизиты — различимы окончания названий при ${size.width}', (
      t,
    ) async {
      routes['/org-requisites/'] = (_) => [
        {
          'id': 1,
          'org_name': '$_company — Север»',
          'is_default': true,
          'inn': '1234567890',
        },
        {
          'id': 2,
          'org_name': '$_company — Юг»',
          'is_default': false,
          'inn': '1234567891',
        },
      ];
      await start(t, const OrgRequisitesScreen(), size: size);
      for (final label in ['$_company — Север»', '$_company — Юг»']) {
        final name = find.text(label);
        await t.ensureVisible(name);
        await t.pumpAndSettle();
        _visibleText(t, name);
      }
    });
    testWidgets(
      'Архив — сгруппированные суммы в отдельных строках при ${size.width}',
      (t) async {
        routes['/archives/periods'] = (_) => [
          {
            'period': _period,
            'period_label': 'Ноябрь 2026',
            'count': 201,
            'total_charged': 12345678.91,
            'total_paid': 9876543.21,
            'total_debt': 2469135.70,
          },
        ];
        routes['/archives/summary'] = (_) => {
          'total_documents': 201,
          'total_periods': 1,
        };
        await start(t, const ArchivesScreen(), size: size);
        expect(find.text('201 документ'), findsOneWidget);
        expect(find.text('1 период'), findsOneWidget);
        double lastY = 0;
        for (final label in [
          '12 345 678,91 ₽',
          '9 876 543,21 ₽',
          '2 469 135,70 ₽',
        ]) {
          final amount = find.text(label);
          _visibleText(t, amount);
          final y = t.getTopLeft(amount).dy;
          expect(y, greaterThan(lastY));
          lastY = y;
        }
      },
    );
  }

  for (final (screen, path, count) in const <(Widget, String, int)>[
    (ArchivesScreen(), '/archives/by-period', 201),
    (SubsidiesScreen(), '/subsidies/', 101),
    (BenefitsScreen(), '/benefits/', 501),
    (DebtNoticesScreen(), '/debt-notices/', 501),
    (OffBalanceScreen(initialTab: 'documents'), '/payment-documents/', 501),
  ]) {
    testWidgets('Загрузка записи №$count — $path', (t) async {
      routes['/archives/periods'] = (_) => [
        {'period': _period, 'period_label': 'Ноябрь 2026'},
      ];
      routes['/archives/summary'] = (_) => {
        'total_documents': 201,
        'total_periods': 1,
      };
      routes['/subsidies/stats'] = (_) => {'total_count': 101};
      routes['/subsidies/sources'] = (_) => {'budget': 'Бюджет'};
      routes['/subsidies/statuses'] = (_) => {'assigned': 'Назначена'};
      routes['/locations/off-balance/summary'] = (_) => {'houses': []};
      routes[path] = (r) {
        final skip = r.queryParameters['skip'] as int? ?? 0;
        final limit = r.queryParameters['limit'] as int;
        final page = <_Row>[
          for (int i = skip + 1; i <= count && i <= skip + limit; i++)
            {
              ..._account(i),
              'resident': 'Абонент №$i',
              'period_date': _period,
              'period_start': _period,
              'amount_total': 255.34,
              'category_label': 'Ветеран',
              'discount_percent': 25,
              'effective_from': _period,
              'notice_type': 'warning',
              'notice_type_label': 'Предупреждение',
              'status_label': 'Черновик',
              'issued_date': _period,
              'debt_amount': 1234.56,
            },
        ];
        return screen is BenefitsScreen || screen is DebtNoticesScreen
            ? page
            : {'items': page, 'total': count};
      };
      await start(t, screen);
      if (screen is ArchivesScreen) await _tap(t, find.text('Ноябрь 2026'));
      await _scrollToEnd(t);
      await _tap(t, find.text('Загрузить ещё'));
      await _scrollToEnd(t);
      final last = find.textContaining('Абонент №$count');
      expect(last.hitTestable(), findsOneWidget);
      expect(find.text('Загрузить ещё'), findsNothing);
      final calls = requests.where((r) => r.path == path);
      expect(calls.map((r) => r.queryParameters['skip'] ?? 0), [0, count - 1]);
      if (screen is DebtNoticesScreen) {
        _visibleText(t, last);
        await t.longPress(last);
        await t.pumpAndSettle();
        await _tap(t, find.byTooltip('Выбрать все'));
        expect(find.text('501 выбрано'), findsOneWidget);
      }
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('Помещения без ЛС показывают номер и источник вместо ACC-id', (
    t,
  ) async {
    routes['/accounts/'] = (_) => [
      {
        'id': 42,
        'account_number': 'ACC-42',
        'gis_premises_number': '004Б/2',
        'gis_premises_type': 'Жилое помещение',
        'gis_registry_source': 'public',
        'gis_registry_date': '2026-12-13',
      },
      {
        'id': 43,
        'account_number': null,
        'gis_premises_number': '15А',
        'gis_premises_type': 'Нежилое помещение',
        'gis_registry_source': 'export',
        'gis_registry_date': '2026-12-21',
      },
    ];
    await start(t, const AccountsListScreen(), size: _small);
    expect(find.text('Квартира № 004Б/2'), findsOneWidget);
    expect(find.text('Открытый реестр ГИС ЖКХ · 13.12.2026'), findsOneWidget);
    expect(find.text('Нежилое помещение № 15А'), findsOneWidget);
    expect(find.text('Выгрузка ГИС ЖКХ · 21.12.2026'), findsOneWidget);
    expect(find.textContaining('ACC-'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('Помещение без платёжных реквизитов видно по номеру ГИС', (
    t,
  ) async {
    routes['/accounts/'] = (_) => [
      for (final id in [42, 43])
        {
          'id': id,
          'account_number': id == 42 ? 'ACC-42' : null,
          'address': 'Улица Длинная, 42, кв. 8',
          'gis_premises_number': '8',
          'gis_premise_unique_number': '05-001-$id',
        },
    ];
    await start(t, const AccountsListScreen());
    for (final id in [42, 43]) {
      expect(find.text('ГИС № помещения 05-001-$id'), findsOneWidget);
    }
    expect(t.takeException(), isNull);
  });

  testWidgets('Лицевые счета — дозагрузка и массовый выбор всех 10001 строк', (
    t,
  ) async {
    routes['/accounts/'] = (r) {
      final skip = r.queryParameters['skip'] as int? ?? 0;
      final limit = r.queryParameters['limit'] as int;
      return [
        for (int i = skip + 1; i <= 10001 && i <= skip + limit; i++)
          _account(i),
      ];
    };
    await start(t, const AccountsListScreen());
    await _tap(t, find.byTooltip('Действия со счетами'));
    await _tap(t, find.text('Выбрать несколько'));
    await _tap(t, find.byTooltip('Выбрать загруженные (10000)'));
    expect(find.text('Выбрано: 10000'), findsOneWidget);
    await _tap(t, find.byTooltip('Загрузить ещё лицевые счета'));
    expect(find.text('Выбрано: 10000'), findsOneWidget);
    await _tap(t, find.byTooltip('Выбрать всё найденное'));
    final selected = find.text('Выбрано: 10001');
    expect(selected, findsOneWidget);
    _visibleText(t, selected);
    expect(requests.last.queryParameters['skip'], 10000);
    expect(t.takeException(), isNull);
  });

  testWidgets('Подключения 844×390 — последняя строка и кнопка закрытия', (
    t,
  ) async {
    routes['/extra-services/'] = (_) => {
      'items': [
        {'id': 11, 'name': 'Домофон', 'code': 'intercom', 'is_active': true},
      ],
    };
    routes['/extra-services/portal-catalog'] = (_) => {'items': []};
    routes['/extra-services/11/subscribers'] = (_) => {
      'items': List.generate(101, (i) => _account(i + 1)),
    };
    await start(t, const ExtraServicesScreen(), size: const Size(844, 390));
    await _tap(t, find.text('Домофон'));
    await _scrollToEnd(t);
    expect(find.textContaining('Абонент №101').hitTestable(), findsOneWidget);
    await _tap(t, find.byTooltip('Закрыть'));
    expect(find.textContaining('Абонент №101'), findsNothing);
  });
  for (final size in [_small, const Size(568, 320)]) {
    testWidgets('Новый тариф — длинная услуга и дата окончания при $size', (
      t,
    ) async {
      routes['/extra-services/'] = (_) => {
        'items': [
          {'id': 11, 'name': _service, 'code': 'intercom', 'is_active': true},
        ],
      };
      await start(t, const TariffsScreen(), size: size);
      await _tap(t, find.byTooltip('Новый тариф'));
      await _tap(t, find.text('Отопление').last);
      final menu = find.text(_service).last;
      await _scrollToEnd(t);
      await _tap(t, menu);
      _visibleText(t, find.text(_service).last);
      final date = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == 'Действует до',
      );
      await _tap(t, date);
      await _tap(t, find.text('OK'));
      final input = t.widget<TextField>(date);
      expect(input.controller!.text, matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')));
      final editable = find.descendant(
        of: date,
        matching: find.byType(EditableText),
      );
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      for (final scale in [1.0, 1.5]) {
        t.platformDispatcher.textScaleFactorTestValue = scale;
        await t.pumpAndSettle();
        await t.ensureVisible(date);
        await t.pumpAndSettle();
        final render = t.state<EditableTextState>(editable).renderEditable;
        final end = TextPosition(offset: input.controller!.text.length);
        expect(
          render.getLocalRectForCaret(end).right,
          lessThanOrEqualTo(render.size.width + 1),
          reason: 'Масштаб текста $scale',
        );
        expect(render.offset.pixels, 0);
      }
      expect(t.takeException(), isNull);
    });
  }
}
