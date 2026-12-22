import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/providers/house_directory_providers.dart';
import 'package:teploservice_flutter/widgets/address_directory_controls.dart';
import 'package:teploservice_flutter/widgets/house_kind_filter.dart';

typedef _Sort = HouseDirectorySort;
typedef _Kind = HouseBuildingKind;

class _Selection {
  final search = TextEditingController();
  final focus = FocusNode();
  _Kind? kind;
  _Sort? sort;
  int resets = 0;
}

Future<_Selection> _open(
  WidgetTester tester, {
  _Sort? sort,
  _Kind? kind,
  String query = '',
  double width = 393,
  double scale = 1,
  bool keyboard = false,
  int count = 8,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 568);
  if (keyboard) tester.view.viewInsets = const FakeViewPadding(bottom: 270);
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final selection = _Selection()
    ..sort = sort
    ..kind = kind
    ..search.text = query;
  addTearDown(selection.search.dispose);
  addTearDown(selection.focus.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        houseKindCountsProvider.overrideWith(
          (ref, scope) async => {
            _Kind.mkd: 234,
            _Kind.privateHouse: 345,
            _Kind.block: 86,
          },
        ),
      ],
      child: MaterialApp(
        home: Scaffold(
          appBar: AppBar(),
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Column(
              children: [
                StatefulBuilder(
                  builder: (context, update) => AddressDirectoryControls(
                    controller: selection.search,
                    focus: selection.focus,
                    kind: selection.kind,
                    sort: selection.sort,
                    count: count,
                    partial: false,
                    wide: width >= 860,
                    compact: keyboard,
                    onSearch: (_) => update(() {}),
                    onSubmit: () {},
                    onKind: (value) => update(() => selection.kind = value),
                    onSort: (value) => update(() => selection.sort = value),
                    onReset: () => update(() {
                      selection.resets++;
                      selection.search.clear();
                      selection.sort = null;
                      selection.kind = null;
                    }),
                  ),
                ),
                const Expanded(child: Center(child: Text('Результаты'))),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return selection;
}

void main() {
  testWidgets('Крестик снимает только сортировку и оставляет поиск и тип', (
    tester,
  ) async {
    final selection = await _open(
      tester,
      kind: _Kind.privateHouse,
      query: 'Мира',
    );
    expect(find.text('8 домов'), findsOneWidget);
    expect(find.text('Сбросить'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(HouseKindFilter),
        matching: find.text('345'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('Сортировка'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.ancestor(
        of: find.text('Сначала большая площадь'),
        matching: find.byWidgetPredicate((w) => w is CheckedPopupMenuItem),
      ),
    );
    await tester.pumpAndSettle();
    expect(selection.sort, _Sort.areaDesc);
    expect(find.text('Площадь'), findsOneWidget);
    expect(find.byIcon(Icons.arrow_downward_rounded), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    expect(selection.sort, isNull);
    expect(selection.search.text, 'Мира');
    expect(selection.kind, _Kind.privateHouse);
    expect(selection.resets, 0);
    expect(find.text('Площадь'), findsNothing);
    await tester.tap(find.text('Сбросить'));
    await tester.pumpAndSettle();
    expect(selection.kind, isNull);
    expect(selection.search.text, isEmpty);
    expect(selection.resets, 1);
    expect(find.text('Сбросить'), findsNothing);
  });

  testWidgets(
    'При одной сортировке достаточно крестика, поиск доступен на широком экране',
    (tester) async {
      final selection = await _open(tester, sort: _Sort.nameAsc, width: 1280);
      expect(find.text('Адрес'), findsOneWidget);
      expect(find.byIcon(Icons.arrow_upward_rounded), findsOneWidget);
      expect(find.text('Сбросить'), findsNothing);
      expect(find.byTooltip('Сбросить'), findsNothing);
      expect(tester.getSize(find.byType(TextField)).width, greaterThan(420));
      await tester.tap(find.byTooltip('Сбросить сортировку'));
      await tester.pumpAndSettle();
      expect(selection.resets, 0);
      expect(selection.sort, isNull);
      expect(find.byTooltip('Сортировка'), findsOneWidget);
    },
  );

  testWidgets('Поле поиска поддерживает отдельный сброс без второго запроса', (
    tester,
  ) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    final queries = <String>[];
    int clears = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AddressHouseSearchField(
            controller: controller,
            wide: false,
            onSearch: queries.add,
            onSubmit: () {},
            clearTooltip: 'Очистить поиск',
            onClear: () => clears++,
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'Мира');
    await tester.pump();
    await tester.tap(find.byTooltip('Очистить поиск'));
    await tester.pump();
    expect(controller.text, isEmpty);
    expect(queries, ['Мира']);
    expect(clears, 1);
  });

  testWidgets(
    'Узкий экран с крупным шрифтом оставляет доступным меню сортировки',
    (tester) async {
      final selection = await _open(
        tester,
        width: 320,
        scale: 2,
        keyboard: true,
        query: 'Мира',
      );
      await tester.tap(find.byTooltip('Сортировка'));
      await tester.pumpAndSettle();
      expect(find.text('По совпадению'), findsOneWidget);
      final address = find.ancestor(
        of: find.text('Адрес от Я до А'),
        matching: find.byWidgetPredicate((w) => w is CheckedPopupMenuItem),
      );
      await tester.ensureVisible(address);
      await tester.pumpAndSettle();
      await tester.tap(address);
      await tester.pumpAndSettle();
      expect(selection.sort, _Sort.nameDesc);
      expect(find.byTooltip('Сбросить сортировку'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final scale in [1.0, 1.5, 2.0]) {
    testWidgets(
      'При ширине 320, клавиатуре и шрифте $scale доступны чип и общий сброс',
      (tester) async {
        final selection = await _open(
          tester,
          sort: _Sort.floorsAsc,
          query: 'Мира',
          kind: _Kind.mkd,
          width: 320,
          keyboard: true,
          scale: scale,
          count: 92715,
        );
        expect(tester.takeException(), isNull);
        expect(find.text('Этажи'), findsOneWidget);
        expect(find.byIcon(Icons.arrow_upward_rounded), findsOneWidget);
        expect(find.textContaining(RegExp(r'92\s715 домов')), findsOneWidget);
        expect(
          tester.getBottomLeft(find.byType(AddressDirectoryControls)).dy,
          lessThan(258),
        );
        await tester.tap(find.byTooltip('Сбросить сортировку'));
        await tester.pumpAndSettle();
        expect(selection.sort, isNull);
        expect(selection.search.text, 'Мира');
        expect(selection.kind, _Kind.mkd);
        final reset = find.text('Сбросить');
        await tester.tap(
          reset.evaluate().isNotEmpty ? reset : find.byTooltip('Сбросить'),
        );
        await tester.pumpAndSettle();
        expect(selection.resets, 1);
        expect(selection.kind, isNull);
        expect(selection.search.text, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
