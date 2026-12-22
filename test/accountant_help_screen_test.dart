import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/help/accountant_guide.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/accountant_help_screen.dart';
import 'package:teploservice_flutter/screens/billing_screen.dart';
import 'package:teploservice_flutter/screens/gis_screen.dart';
import 'package:teploservice_flutter/screens/meters/meter_bulk_readings_screen.dart';
import 'package:teploservice_flutter/screens/receipt_generation_screen.dart';
import 'package:teploservice_flutter/screens/resource_rules_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';

Finder key(String name) => find.byKey(ValueKey('accountant_$name'));

Future<void> tap(WidgetTester t, Finder target) async {
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target);
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
}

Future<void> mount(
  WidgetTester t, {
  double width = 320,
  double scale = 1,
  AccountantTopic topic = AccountantTopic.start,
  bool dark = false,
  bool? grant,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = Size(width, 568);
  addTearDown(t.view.reset);
  Widget page = MaterialApp(
    theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(textScaler: TextScaler.linear(scale)),
      child: child!,
    ),
    home: AccountantHelpScreen(initialTopic: topic),
  );
  if (grant != null) {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            handler.resolve(
              Response(
                requestOptions: request,
                statusCode: 200,
                data:
                    request.path.contains('resource-rules') ||
                        request.path.contains('extra-services')
                    ? {'items': []}
                    : [],
              ),
            );
          },
        ),
      );
    addTearDown(dio.close);
    page = ProviderScope(
      overrides: [
        isOfflineProvider.overrideWithValue(true),
        dioProvider.overrideWithValue(dio),
        permissionStateProvider.overrideWithBuild(
          (_, _) => PermissionSnapshot(
            permissions: {
              PermissionKey.accountRead: grant,
              PermissionKey.meterRead: grant,
              PermissionKey.dataExport: grant,
            },
            isLoaded: true,
          ),
        ),
        gisTemplatesProvider.overrideWith((_) async => []),
      ],
      child: page,
    );
  }
  await t.pumpWidget(page);
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await (FontLoader('Roboto')
          ..addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'))
          ..addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf')))
        .load();
  });

  test('Материалы идут по темам и доступны по фрагментам, кодам и цифрам', () {
    expect(accountantGuide.keys, orderedEquals(AccountantTopic.values));
    expect(
      billingArticles.map((a) => a.step).nonNulls,
      orderedEquals([1, 2, 3, 4, 5, 6, 7]),
    );
    for (final item in errorArticles) {
      expect(item.fix, isNotEmpty);
      expect(findAccountantHelp(item.title).first.article, same(item));
    }
    for (final (raw, topic) in [
      ('ИЖКУ=00АА000007-01 · PD_COMPONENT_MAPPING', AccountantTopic.errors),
      ('ПУ № 12845 · Аномальный скачок расхода', AccountantTopic.errors),
      ('INT008051', AccountantTopic.errors),
      (
        'Платёжные документы, соответствующие параметрам запроса, не найдены',
        AccountantTopic.errors,
      ),
      ('Платёж № 5200 · SRV012008', AccountantTopic.errors),
      ('carry_out', AccountantTopic.house),
      ('т1 t2 т3', AccountantTopic.tariffs),
      ('зачет СРЕДНЕГО', AccountantTopic.account),
      ('6\u202f507,84', AccountantTopic.account),
      ('zero_or_unknown', AccountantTopic.account),
      ('PD IMPv9', AccountantTopic.gis),
      ('сои перенос', AccountantTopic.house),
      ('без QR', AccountantTopic.receipts),
    ]) {
      expect(
        findAccountantHelp(raw).map((match) => match.topic),
        contains(topic),
        reason: raw,
      );
    }
    expect(findAccountantHelp('  %   '), isEmpty);
    expect(findAccountantHelp('почтовый индекс zxqw123'), isEmpty);
  });

  testWidgets('Шит и все темы без сессии, 320 px и крупный шрифт', (t) async {
    await mount(t, scale: 1.55, dark: true);
    for (final topic in AccountantTopic.values) {
      await tap(t, key('contents'));
      expect(find.byType(BottomSheet), findsOneWidget);
      await tap(t, key('topic_${topic.name}'));
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text(topic.title), findsOneWidget);
      await t.ensureVisible(find.text(accountantGuide[topic]!.last.title));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    }
  });

  testWidgets('Живой поиск, переход к сообщению и сброс на телефоне', (
    t,
  ) async {
    await mount(t);
    await t.enterText(key('search'), 'ЛС 753 · PD_COMPONENT_MAPPING');
    await t.pumpAndSettle();
    expect(find.text('Причина'), findsOneWidget);
    expect(find.text('Что сделать'), findsOneWidget);
    await tap(t, find.text('В раздел «Частые ошибки»'));
    expect(find.text('PD_COMPONENT_MAPPING').hitTestable(), findsOneWidget);
    expect(t.widget<TextField>(key('search')).controller!.text, isEmpty);
    await t.enterText(key('search'), 'водаZZZZ');
    await t.pumpAndSettle();
    expect(find.text('Совпадений нет'), findsOneWidget);
    await tap(t, find.byTooltip('Очистить поиск'));
    expect(
      find.text(AccountantTopic.errors.title).hitTestable(),
      findsOneWidget,
    );
    await t.enterText(key('search'), 'Отрицательный ОДН');
    await t.pumpAndSettle();
    expect(find.text('В раздел «ОДПУ и СОИ»'), findsWidgets);
  });

  testWidgets('Поиск по одной букве строит только ближайшие карточки', (
    t,
  ) async {
    await mount(t);
    final matches = findAccountantHelp('а');
    await t.enterText(key('search'), 'а');
    await t.pumpAndSettle();
    expect(find.text('НАЙДЕНО МАТЕРИАЛОВ · ${matches.length}'), findsOneWidget);
    final built = find.textContaining('В раздел «').evaluate().length;
    expect(built, greaterThan(0));
    expect(built, lessThan(matches.length));
    await t.enterText(key('search'), 'SRV012007');
    await t.pumpAndSettle();
    expect(find.textContaining('Извещение могло быть'), findsOneWidget);
  });

  testWidgets('Поиск сохраняет фокус при появлении экранной клавиатуры', (
    t,
  ) async {
    await mount(t, width: 568);
    t.view.physicalSize = const Size(568, 320);
    await t.pumpAndSettle();
    await t.enterText(key('search'), 'SRV');
    await t.pumpAndSettle();
    t.view.viewInsets = const FakeViewPadding(bottom: 170);
    await t.pumpAndSettle();
    expect(t.testTextInput.isVisible, isTrue);
    t.testTextInput.enterText('SRV012032');
    await t.pumpAndSettle();
    expect(find.textContaining('По документу нет остатка'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('Чеклист из семи шагов живёт только внутри инструкции', (
    t,
  ) async {
    await mount(t, width: 960, topic: AccountantTopic.billing);
    expect(find.byType(CheckboxListTile), findsNWidgets(7));
    expect(find.text('Выполнено 0 из 7'), findsOneWidget);
    for (var n = 1; n <= 7; n++) {
      await tap(t, key('step_$n'));
    }
    expect(find.text('Выполнено 7 из 7'), findsOneWidget);
    await tap(t, key('topic_house'));
    await tap(t, key('topic_billing'));
    expect(find.text('Выполнено 7 из 7'), findsOneWidget);
    await tap(t, find.text('Сбросить отметки'));
    expect(find.text('Выполнено 0 из 7'), findsOneWidget);
  });

  testWidgets('Проверка ГВС без сети от трёх кубов до нуля', (t) async {
    await mount(t, topic: AccountantTopic.tariffs);
    expect(find.text('ГВС · 716,25 ₽'), findsOneWidget);
    for (final total in ['477,50', '238,75', '0,00']) {
      await tap(t, find.byTooltip('Уменьшить расход на 1 м³'));
      expect(find.text('ГВС · $total ₽'), findsOneWidget);
    }
    await tap(t, find.byTooltip('Увеличить расход на 1 м³'));
    expect(find.text('ГВС · 238,75 ₽'), findsOneWidget);
    expect(find.textContaining('0,058 Гкал'), findsWidgets);
  });

  testWidgets(
    'Без права на ПУ можно читать справку, но нельзя перейти в ведомость',
    (t) async {
      await mount(t, grant: false);
      await tap(t, key('contents'));
      await tap(t, key('open_readings'));
      expect(find.textContaining('Нет доступа к разделу'), findsOneWidget);
      expect(find.byType(MeterBulkReadingsScreen), findsNothing);
      expect(find.byType(AccountantHelpScreen), findsOneWidget);
    },
  );

  for (final (destination, screen) in [
    (GuideDestination.rules, ResourceRulesScreen),
    (GuideDestination.readings, MeterBulkReadingsScreen),
    (GuideDestination.billing, BillingScreen),
    (GuideDestination.receipts, ReceiptGenerationScreen),
    (GuideDestination.gis, GisScreen),
  ]) {
    testWidgets('Быстрый переход «${destination.label}» и возврат', (t) async {
      await mount(t, width: 1280, grant: true, topic: AccountantTopic.house);
      expect(key('contents'), findsNothing);
      await tap(t, key('open_${destination.name}'));
      expect(find.byType(screen), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text(AccountantTopic.house.title), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }
}
