import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/widgets/bulk_fields_sheet.dart';

const residents = BulkField(
  'residents_count',
  'Количество проживающих',
  number: true,
);
const area = BulkField('living_area', 'Жилая площадь', number: true);
const share = BulkField('gis_payment_share', 'Доля', number: true);
const status = BulkField('status', 'Статус', options: ['Активный', 'Закрыт']);
const preview = 'Предпросмотр — ничего не сохранено';

void main() {
  test(
    'Числа отличают пустое поле от ошибки, допускают ноль и десятичную запятую',
    () {
      expect(residents.encode(''), isNull);
      expect(residents.encode('0'), 0);
      expect(area.encode('15,7'), 15.7);
      expect(share.encode('100'), 100);
      for (final value in ['1,5', '2.3', '-1', 'Да', '1e3', '0xff']) {
        expect(() => residents.encode(value), throwsFormatException);
      }
      for (final value in ['-2', 'NaN', 'Infinity', '1e9999', '2,5.1', 'Нет']) {
        expect(() => area.encode(value), throwsFormatException);
      }
      expect(() => share.encode('100,1'), throwsFormatException);
    },
  );

  final requests =
      <({Map<String, dynamic> fields, bool overwrite, bool dryRun})>[];
  Future<void> open(
    WidgetTester tester, {
    List<BulkField> fields = const [residents],
    Size screen = const Size(360, 900),
    Future<Map<String, dynamic>>? delayed,
  }) async {
    requests.clear();
    tester.view.physicalSize = screen;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showBulkFieldsSheet(
                context: context,
                title: 'Заполнить поля у счетов',
                count: 3,
                fields: fields,
                onSubmit:
                    (payload, {required overwrite, required dryRun}) async {
                      requests.add((
                        fields: payload,
                        overwrite: overwrite,
                        dryRun: dryRun,
                      ));
                      if (delayed != null) return delayed;
                      return {
                        'updated': 2,
                        'skipped': 1,
                        'total': 3,
                        if (overwrite && payload.containsValue(null))
                          'warnings': [
                            'Без сети очистка полей не сохраняется.',
                          ],
                      };
                    },
              ),
              child: const Text('Открыть'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Открыть'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
  }

  bool canApply(WidgetTester tester) =>
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed != null;

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'Дробное число проживающих не отправляется. Явная очистка видна до записи',
    (tester) async {
      await open(tester);
      expect(canApply(tester), isFalse);
      await tester.enterText(find.byType(TextField), '1,5');
      await tap(tester, find.text('Проверить'));
      expect(find.textContaining('целое число'), findsOneWidget);
      expect(canApply(tester), isFalse);
      expect(requests, isEmpty);
      await tester.enterText(find.byType(TextField), '');
      await tap(tester, find.text('Проверить'));
      expect(
        find.textContaining('Отмечены для очистки: Количество проживающих'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Без сети очистка полей не сохраняется.'),
        findsOneWidget,
      );
      expect(requests.single.fields, {'residents_count': null});
      expect(requests.single.dryRun, isTrue);
      await tap(tester, find.text('Применить'));
      expect(requests.last.dryRun, isFalse);
      expect(requests.last.fields, {'residents_count': null});
      expect(find.text('Готово'), findsOneWidget);
      expect(canApply(tester), isFalse);
    },
  );

  testWidgets(
    'Офлайн-проверка показывает пропуски и устаревает при изменении значения, режима, выбора',
    (tester) async {
      await open(tester, fields: [area]);
      await tester.enterText(find.byType(TextField), '24,5');
      await tap(tester, find.text('Проверить'));
      expect(find.text(preview), findsOneWidget);
      expect(find.textContaining('Без изменений: 1.'), findsOneWidget);
      expect(find.text('Готово'), findsNothing);
      expect(requests.single.fields, {'living_area': 24.5});
      expect(requests.single.overwrite, isTrue);
      await tester.enterText(find.byType(TextField), '25');
      await tester.pumpAndSettle();
      expect(find.text(preview), findsNothing);
      expect(canApply(tester), isFalse);
      await tap(tester, find.text('Проверить'));
      await tap(tester, find.text('Только там, где пусто'));
      expect(find.text(preview), findsNothing);
      expect(canApply(tester), isFalse);
      await tap(tester, find.text('Проверить'));
      expect(requests.last.overwrite, isFalse);
      expect(requests.last.fields, {'living_area': 25.0});
      await tap(tester, find.byType(Checkbox));
      expect(find.text(preview), findsNothing);
      expect(canApply(tester), isFalse);
      expect(requests.every((r) => r.dryRun), isTrue);
    },
  );

  testWidgets('Смена значения справочника требует повторной проверки', (
    tester,
  ) async {
    await open(tester, fields: [status]);
    await tap(tester, find.byType(DropdownButton<String>));
    await tap(tester, find.text('Активный').last);
    await tap(tester, find.text('Проверить'));
    expect(canApply(tester), isTrue);
    await tap(tester, find.byType(DropdownButton<String>));
    await tap(tester, find.text('Закрыт').last);
    expect(canApply(tester), isFalse);
    expect(find.text(preview), findsNothing);
  });

  testWidgets('До ответа ввод заблокирован, закрытый лист не обновляется', (
    tester,
  ) async {
    final pending = Completer<Map<String, dynamic>>();
    await open(tester, delayed: pending.future);
    await tester.enterText(find.byType(TextField), '2');
    await tap(tester, find.text('Проверить'));
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isFalse);
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).onChanged, isNull);
    await tap(tester, find.byTooltip('Закрыть'));
    pending.complete({'updated': 1, 'kept': 2, 'dry_run': true});
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'На 320 px можно проверить и применить данные с серверной сводкой',
    (tester) async {
      await open(
        tester,
        screen: const Size(320, 568),
        delayed: Future.value({
          'updated': 1,
          'kept': 2,
          'by_field': [
            {'field': 'residents_count', 'count': 1},
          ],
        }),
      );
      await tester.enterText(find.byType(TextField), '3');
      await tap(tester, find.text('Проверить'));
      expect(find.textContaining('Без изменений: 2.'), findsOneWidget);
      expect(canApply(tester), isTrue);
      await tap(tester, find.text('Применить'));
      expect(find.textContaining('Изменено записей: 1.'), findsOneWidget);
      expect(requests.length, 2);
      expect(requests.first.fields, requests.last.fields);
      expect(requests.first.dryRun, isTrue);
      expect(requests.last.dryRun, isFalse);
      expect(tester.takeException(), isNull);
    },
  );
}
