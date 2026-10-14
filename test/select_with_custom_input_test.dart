import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/widgets/select_with_custom_input.dart';

/// Поле «выбор из справочника ГИС + свой вариант».
///
/// Главное, что здесь проверяется, — ОБРАТНАЯ СОВМЕСТИМОСТЬ: значение,
/// которого в справочнике нет (его мог записать импорт из портала),
/// обязано остаться видимым и не сброситься. Молча потерянное значение
/// оператор не заметит, а в портал уедет пустая ячейка.
void main() {
  group('splitMulti / joinMulti', () {
    test('разбор и склейка множественных значений', () {
      expect(splitMulti('Ленточный; Свайный'), ['Ленточный', 'Свайный']);
      expect(splitMulti(null), isEmpty);
      expect(splitMulti('   '), isEmpty);
      // Пустые части отбрасываются: «a;;b» — это два значения.
      expect(splitMulti('a;;b'), ['a', 'b']);
    });

    test('повторы убираются, порядок сохраняется', () {
      // Портал запрещает повторяющиеся значения одного параметра.
      expect(joinMulti(['Рулонная', 'Рулонная', 'Металлическая']),
          'Рулонная; Металлическая');
    });

    test('пустой список даёт null, а не пустую строку', () {
      // Для портала «не заполнено» и пустая строка — разные вещи.
      expect(joinMulti(const []), isNull);
      expect(joinMulti(['', '   ']), isNull);
    });
  });

  group('SelectWithCustomInput', () {
    const values = ['Исправный', 'Аварийный', 'Ветхий'];

    Widget wrap(Widget child) =>
        MaterialApp(home: Scaffold(body: SingleChildScrollView(child: child)));

    testWidgets('значение из справочника показывается как выбранное',
        (tester) async {
      await tester.pumpWidget(wrap(SelectWithCustomInput(
        label: 'Состояние',
        value: 'Аварийный',
        values: values,
        onChanged: (_) {},
      )));

      expect(find.text('Аварийный'), findsOneWidget);
      // Режим ручного ввода не включается: значение известно.
      expect(find.byType(TextFormField), findsNothing);
    });

    testWidgets('пустое значение показывает подпись «не заполнено»',
        (tester) async {
      await tester.pumpWidget(wrap(SelectWithCustomInput(
        label: 'Состояние',
        value: null,
        values: values,
        emptyLabel: 'не заполнено',
        onChanged: (_) {},
      )));

      expect(find.text('не заполнено'), findsOneWidget);
    });

    testWidgets('значение вне справочника включает ручной ввод и не теряется',
        (tester) async {
      await tester.pumpWidget(wrap(SelectWithCustomInput(
        label: 'Состояние',
        value: 'Требует обследования',
        values: values,
        onChanged: (_) {},
      )));

      // Поле сразу в режиме «Свой вариант», значение в нём.
      final field = tester.widget<TextFormField>(find.byType(TextFormField));
      expect(field.controller?.text, 'Требует обследования');
      expect(find.text('Требует обследования'), findsOneWidget);
      // И есть возврат к выбору из списка.
      expect(find.text('Из списка'), findsOneWidget);
    });

    testWidgets('у множественного значения достаточно одной чужой части',
        (tester) async {
      await tester.pumpWidget(wrap(SelectWithCustomInput(
        label: 'Тип фундамента',
        value: 'Исправный; Особый',
        values: values,
        multiple: true,
        onChanged: (_) {},
      )));

      final field = tester.widget<TextFormField>(find.byType(TextFormField));
      expect(field.controller?.text, 'Исправный; Особый');
    });

    testWidgets('выбор значения из списка возвращается через onChanged',
        (tester) async {
      String? picked;
      await tester.pumpWidget(wrap(SelectWithCustomInput(
        label: 'Состояние',
        value: null,
        values: values,
        onChanged: (v) => picked = v,
      )));

      await tester.tap(find.text('Не указано'));
      await tester.pumpAndSettle();
      // Доскроливаем до пункта внутри ЛИСТА выбора: на экране есть и
      // внешний скролл формы, поэтому скроллер указываем явно.
      await tester.dragUntilVisible(
        find.text('Ветхий').last,
        find.byType(ListView).last,
        const Offset(0, -80),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ветхий').last);
      await tester.pumpAndSettle();

      expect(picked, 'Ветхий');
    });

    testWidgets('«Свой вариант» открывает поле, не стирая значение',
        (tester) async {
      var changes = 0;
      await tester.pumpWidget(wrap(SelectWithCustomInput(
        label: 'Состояние',
        value: 'Ветхий',
        values: values,
        onChanged: (_) => changes++,
      )));

      await tester.tap(find.text('Ветхий'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Свой вариант'));
      await tester.pumpAndSettle();

      expect(find.byType(TextFormField), findsOneWidget);
      // Значение не сброшено: оператор ещё ничего не ввёл, и стирать
      // сохранённое до ввода означало бы потерю данных.
      expect(changes, 0);
    });

    testWidgets('readOnly не даёт открыть справочник', (tester) async {
      var changes = 0;
      await tester.pumpWidget(wrap(SelectWithCustomInput(
        label: 'Статус в ГИС',
        value: 'Исправный',
        values: values,
        readOnly: true,
        onChanged: (_) => changes++,
      )));

      await tester.tap(find.text('Исправный'));
      await tester.pumpAndSettle();

      expect(find.text('Свой вариант'), findsNothing);
      expect(changes, 0);
    });
  });

  group('GisValueField', () {
    Widget wrap(Widget child) =>
        MaterialApp(home: Scaffold(body: child));

    testWidgets('в целочисленном поле буквы не вводятся', (tester) async {
      String? value;
      await tester.pumpWidget(wrap(GisValueField(
        label: 'Количество балконов',
        value: null,
        valueType: 'integer',
        unit: 'шт',
        onChanged: (v) => value = v,
      )));

      await tester.enterText(find.byType(TextFormField), '12шт');
      expect(value, '12');
    });

    testWidgets('в дробном поле запятая разрешена', (tester) async {
      // Запятая — обычный разделитель в русской раскладке; сервер сам
      // приводит её к точке.
      String? value;
      await tester.pumpWidget(wrap(GisValueField(
        label: 'Износ',
        value: null,
        valueType: 'number',
        unit: '%',
        onChanged: (v) => value = v,
      )));

      await tester.enterText(find.byType(TextFormField), '12,5');
      expect(value, '12,5');
    });

    testWidgets('год ограничен четырьмя цифрами', (tester) async {
      String? value;
      await tester.pumpWidget(wrap(GisValueField(
        label: 'Год капремонта',
        value: null,
        valueType: 'year',
        onChanged: (v) => value = v,
      )));

      await tester.enterText(find.byType(TextFormField), '20011');
      expect(value, '2001');
    });

    testWidgets('очищенное поле отдаёт null, а не пустую строку',
        (tester) async {
      String? value = 'было';
      await tester.pumpWidget(wrap(GisValueField(
        label: 'Износ',
        value: '30',
        valueType: 'number',
        onChanged: (v) => value = v,
      )));

      await tester.enterText(find.byType(TextFormField), '');
      expect(value, isNull);
    });
  });
}
