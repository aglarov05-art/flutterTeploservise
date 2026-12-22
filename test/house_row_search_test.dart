import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/utils/house_row_search.dart';
import 'package:teploservice_flutter/widgets/document_house_options.dart';
import 'package:teploservice_flutter/widgets/house_kind_filter.dart';

const _rows = <Map<String, dynamic>>[
  {'id': 1, 'name': 'Мира, 10', 'gis_house_kind': ' mkd '},
  {'id': 2, 'name': 'Мира, 11', 'gis_house_kind': 'ZHD', 'boiler_house_id': 9},
  {'id': 3, 'name': 'Лесная, 1', 'gis_house_kind': 'ZHD'},
  {'id': 4, 'name': 'Мира, 10', 'gis_house_kind': 'BLOCK'},
  {'id': 5, 'name': 'Мира, 12'},
];

void main() {
  test('local house search combines type with address and boiler name', () {
    final search = HouseRowSearch(_rows);
    expect(search.kinds, HouseBuildingKind.values.toSet());
    expect(search.search('Мира, 10', HouseBuildingKind.mkd), [_rows[0]]);
    expect(search.search('Мира, 10', HouseBuildingKind.block), [_rows[3]]);
    expect(search.search('Мира', HouseBuildingKind.unknown), [_rows[4]]);
    expect(search.search('Лесная', HouseBuildingKind.mkd), isEmpty);
    expect(
      search.search(
        'Речная',
        HouseBuildingKind.privateHouse,
        boilers: {9: 'Котельная Речная'},
      ),
      [_rows[1]],
    );
    expect(search.search('  ', null), _rows);
  });

  for (final path in [documentHousePath, reportHousePath]) {
    testWidgets('Тип за первой страницей в выборе дома $path', (tester) async {
      final dio = Dio();
      addTearDown(dio.close);
      final report = path == reportHousePath;
      final calls = <Map<String, dynamic>>[];
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            expectSync(request.path, path);
            final query = request.queryParameters;
            calls.add(query);
            final rows = [_rows[3]];
            handler.resolve(
              Response(
                requestOptions: request,
                data: query['house_kinds_only'] == true
                    ? {
                        'house_kinds': ['MKD', 'BLOCK'],
                      }
                    : report
                    ? {'locations': rows}
                    : rows,
              ),
            );
          },
        ),
      );
      final initial = [
        for (int i = 1; i <= DocumentHouseOptions.pageSize; i++)
          {'id': i, 'name': 'Мира, $i', 'gis_house_kind': 'MKD'},
      ];
      final options = DocumentHouseOptions(dio, initial, report: report);
      addTearDown(options.dispose);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: ListenableBuilder(
                listenable: options,
                builder: (_, _) => options.kindFilter(),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();
      expect(calls.single['house_kinds_only'], isTrue);
      expect(
        tester.widget<HouseKindFilter>(find.byType(HouseKindFilter)).kinds,
        {HouseBuildingKind.mkd, HouseBuildingKind.block},
      );
      expect(find.text('ИЖС'), findsNothing);
      expect(find.text('Блок. застр.'), findsOneWidget);
      await tester.tap(find.text('Блок. застр.'));
      await tester.pumpAndSettle();
      expect(options.rows, [_rows[3]]);
      expect(calls.last['gis_house_kind'], 'BLOCK');
      options.search('Мира');
      await tester.pump(const Duration(milliseconds: 310));
      expect(calls.last['q'], 'Мира');
      expect(calls.last['gis_house_kind'], 'BLOCK');
      expect(calls.last['skip'], 0);
      expect(calls.where((q) => q['house_kinds_only'] == true), hasLength(1));
      options.search('');
      await tester.tap(find.text('Все'));
      await tester.pumpAndSettle();
      expect(options.rows, initial);
    });
  }

  testWidgets('document picker keeps address when changing and clearing type', (
    tester,
  ) async {
    final dio = Dio();
    addTearDown(dio.close);
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: Scaffold())),
    );
    final selected = pickDocumentHouse(
      tester.element(find.byType(Scaffold)),
      dio,
      _rows.take(3).toList(),
      allowAll: true,
    );
    await tester.pumpAndSettle();
    Finder option(String label) => find.descendant(
      of: find.byType(HouseKindFilter),
      matching: find.text(label),
    );
    expect(option('Блок. застр.'), findsNothing);
    await tester.enterText(find.byType(TextField), 'Мира');
    await tester.pumpAndSettle();
    await tester.tap(option('ИЖС'));
    await tester.pumpAndSettle();
    expect(find.text('Все дома'), findsNothing);
    expect(find.text('Мира, 10'), findsNothing);
    expect(find.text('Лесная, 1'), findsNothing);
    expect(find.text('Мира, 11'), findsOneWidget);
    await tester.tap(option('Все'));
    await tester.pumpAndSettle();
    expect(find.text('Лесная, 1'), findsNothing);
    expect(find.text('Мира, 11'), findsOneWidget);
    await tester.tap(find.text('Мира, 10'));
    await tester.pumpAndSettle();
    expect(await selected, _rows[0]);
  });
}
