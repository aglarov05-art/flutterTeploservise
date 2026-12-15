import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/widgets/copyable_reasons.dart';

void main() {
  testWidgets('Поиск и копирование замечаний помещаются в карточку импорта', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 32),
              child: CopyableReasons(
                title: 'Замечания',
                initiallyExpanded: true,
                items: [
                  'Строка 3, дом не найден',
                  'Строка 4, адрес отсутствует',
                ],
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.text('Замечания (2)'), findsOneWidget);
    final field = find.byType(TextField);
    expect(tester.getSize(field).width, greaterThan(200));
    await tester.enterText(field, 'дОМ');
    await tester.pumpAndSettle();
    expect(find.text('Копировать найденные (1)'), findsOneWidget);
    expect(find.textContaining('Строка 4'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
