import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/gis_service.dart';
import 'package:teploservice_flutter/utils/gis_work_values.dart';
import 'package:teploservice_flutter/widgets/house_work_plans_screen.dart';
import 'package:teploservice_flutter/widgets/house_work_reports_screen.dart';
import 'package:teploservice_flutter/widgets/house_works_screen.dart';

Dio _fake(List<RequestOptions> requests, {Map<String, dynamic>? item}) {
  final dio = Dio();
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (r, h) {
        requests.add(r);
        final data = <String, dynamic>{
          'template_months': [9, 10, 11, 12],
          'items': [
            if (item != null && !r.path.endsWith('catalog'))
              {
                'work_uuid': 'test',
                'code': '1.1.',
                'title': 'Проверка',
                ...item,
              },
          ],
        };
        h.resolve(Response(requestOptions: r, statusCode: 200, data: data));
      },
    ),
  );
  return dio;
}

Future<void> _open(WidgetTester tester, Widget screen, Dio dio) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [dioProvider.overrideWithValue(dio)],
      child: MaterialApp(home: screen),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  test(
    'Ввод сохраняет дробную часть, повторный разделитель не удаляет цифры',
    () {
      for (final (number, raw) in [
        (GisWorkNumber.price, '12,5001'),
        (GisWorkNumber.volume, '0,125'),
        (GisWorkNumber.total, '15,01'),
      ]) {
        final editor = number.formatter;
        final valid = editor.formatEditUpdate(
          TextEditingValue.empty,
          TextEditingValue(text: raw),
        );
        expect(valid.text, raw.replaceAll(',', '.'));
        expect(
          editor.formatEditUpdate(valid, TextEditingValue(text: '$raw,1')),
          valid,
        );
        expect(
          editor.formatEditUpdate(valid, TextEditingValue(text: '${raw}1')),
          valid,
        );
        expect(number.valid('0'), isFalse);
      }
      expect(GisWorkNumber.factQuantity.valid('100'), isFalse);
      expect(GisWorkNumber.quantity.valid('9999'), isTrue);
    },
  );

  test('Период передаётся вместе с GUID и домом', () async {
    final requests = <RequestOptions>[];
    await GisService(
      _fake(requests),
    ).bindReportTemplate('period', 7, period: DateTime(2026, 11));
    expect(requests.single.data, {
      'reporting_period_guid': 'period',
      'location_id': 7,
      'year': 2026,
      'month': 11,
    });
  });

  testWidgets('В перечне 12,50 уходит на сервер как 12.5', (tester) async {
    final requests = <RequestOptions>[];
    await _open(
      tester,
      const HouseWorksScreen(locationId: 7, houseName: 'Дом'),
      _fake(requests, item: {'volume': 1, 'quantity': 1}),
    );
    await tester.tap(find.text('Проверка'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '12,50');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    final body = requests.singleWhere((r) => r.method == 'PUT').data;
    expect(body['items'][0]['price'], 12.5);
  });

  testWidgets('Количества недостаточно для сохранения факта', (tester) async {
    final requests = <RequestOptions>[];
    await _open(
      tester,
      const HouseWorkReportsScreen(locationId: 7, houseName: 'Дом'),
      _fake(requests, item: {}),
    );
    await tester.enterText(find.byType(TextField).at(2), '1');
    await tester.pumpAndSettle();
    expect(find.text('0 заполнены'), findsOneWidget);
    await tester.tap(find.text('Сохранить'));
    await tester.pump();
    expect(requests.where((r) => r.method == 'PUT'), isEmpty);
    await tester.enterText(find.byType(TextField).at(3), '991,29');
    await tester.pumpAndSettle();
    expect(find.text('1 заполнены'), findsOneWidget);
  });

  testWidgets('Автозаполнение ограничено месяцами привязанного плана', (
    tester,
  ) async {
    final requests = <RequestOptions>[];
    await _open(
      tester,
      const HouseWorkPlansScreen(locationId: 7, houseName: 'Дом'),
      _fake(requests),
    );
    await tester.tap(find.byTooltip('Автозаполнение'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(requests.singleWhere((r) => r.method == 'POST').data['months'], [
      9,
      10,
      11,
      12,
    ]);
  });
}
