import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/widgets/incident_text_editor.dart';

const _original = 'Здравствуйте!\n\nПроверим заявку.';
final _expand = find.byKey(const Key('incident_composer_expand'));
final _copy = find.byKey(const Key('incident_composer_copy'));
final _editor = find.byKey(const Key('incident_text_expanded_field'));
final _editorCopy = find.byKey(const Key('incident_text_expanded_copy'));

Widget _host(TextEditingController controller, {bool enabled = true}) =>
    MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            TextField(controller: controller, maxLines: 3),
            IncidentComposerBar(
              controller: controller,
              enabled: enabled,
              characterLimit: 4000,
              child: const Text('Сформировать ответ (ИИ)'),
            ),
          ],
        ),
      ),
    );

Future<TextEditingController> _open(
  WidgetTester tester, {
  double width = 320,
}) async {
  tester.view.physicalSize = Size(width, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final controller = TextEditingController(text: _original);
  addTearDown(controller.dispose);
  await tester.pumpWidget(_host(controller));
  return controller;
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('На широком экране только «Готово» меняет текст ответа', (
    tester,
  ) async {
    final source = await _open(tester, width: 1280);
    expect(find.text('Развернуть'), findsOneWidget);
    expect(find.text('Копировать всё'), findsOneWidget);
    source.selection = const TextSelection(baseOffset: 3, extentOffset: 7);
    final initial = source.value;
    await _tap(tester, _expand);
    expect(tester.widget<TextField>(_editor).controller!.value, initial);
    await tester.enterText(_editor, 'Отменённая правка');
    expect(source.value, initial);
    await _tap(tester, find.byType(CloseButton));
    expect(_editor, findsNothing);
    expect(source.value, initial);
    await _tap(tester, _expand);
    expect(tester.widget<TextField>(_editor).controller!.text, _original);
    const edited = 'Здравствуйте!\n\nЗаявка уже выполнена.';
    await tester.enterText(_editor, edited);
    await _tap(tester, find.text('Готово'));
    expect(source.text, edited);
    expect(
      source.selection,
      const TextSelection.collapsed(offset: edited.length),
    );
    expect(_editor, findsNothing);
  });

  testWidgets(
    'На 320 px над клавиатурой можно выделить и скопировать весь ответ',
    (tester) async {
      final source = await _open(tester);
      final copied = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add(call.arguments['text'] as String);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      source.selection = const TextSelection(baseOffset: 0, extentOffset: 4);
      await _tap(tester, _copy);
      expect(copied, [_original]);
      // Открываем редактор сразу, пока видно уведомление о копировании.
      await _tap(tester, _expand);
      final edited = 'Добрый день!\n\n${'Проверим обращение.\n' * 40}Спасибо!';
      await tester.enterText(_editor, edited);
      tester.view.viewInsets = const FakeViewPadding(bottom: 320);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(tester.getBottomRight(_editorCopy).dy, lessThanOrEqualTo(400));
      expect(find.text('${edited.length} / 4000'), findsOneWidget);
      final buffer = tester.widget<TextField>(_editor).controller!;
      await _tap(tester, find.byTooltip('Выделить всё'));
      expect(buffer.selection.textInside(buffer.text), edited);
      buffer.selection = const TextSelection(baseOffset: 2, extentOffset: 5);
      await _tap(tester, _editorCopy);
      expect(copied, [_original, edited]);
      expect(_editorCopy.hitTestable(), findsOneWidget);
      expect(source.text, _original);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Удаление всего ответа можно отменить, повторить и применить', (
    tester,
  ) async {
    final source = await _open(tester);
    await _tap(tester, _expand);
    await tester.showKeyboard(_editor);
    await tester.pump(const Duration(seconds: 1));
    await tester.enterText(_editor, '');
    // UndoHistory группирует ввод в одно изменение с задержкой.
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    final buffer = tester.widget<TextField>(_editor).controller!;
    await _tap(tester, find.byTooltip('Отменить правку'));
    expect(buffer.text, _original);
    await _tap(tester, find.byTooltip('Повторить правку'));
    expect(buffer.text, isEmpty);
    expect(source.text, _original);
    await _tap(tester, find.text('Готово'));
    expect(source.text, isEmpty);
    expect(tester.widget<IconButton>(_copy).onPressed, isNull);
  });

  testWidgets(
    'Внешнее обновление сохраняет новую версию и позволяет забрать правки',
    (tester) async {
      final source = await _open(tester);
      await _tap(tester, _expand);
      await tester.enterText(_editor, 'Мой вариант');
      source.text = 'Ответ изменён другим сотрудником';
      await _tap(tester, find.text('Готово'));
      expect(find.textContaining('Исходный ответ изменился'), findsOneWidget);
      expect(tester.widget<TextField>(_editor).controller!.text, 'Мой вариант');
      expect(_editorCopy.hitTestable(), findsOneWidget);
      await _tap(tester, find.byType(CloseButton));
      expect(source.text, 'Ответ изменён другим сотрудником');
    },
  );

  testWidgets('Запрет редактирования закрывает окно и блокирует обе кнопки', (
    tester,
  ) async {
    final source = await _open(tester);
    await _tap(tester, _expand);
    await tester.enterText(_editor, 'Незавершённая правка');
    await tester.pumpWidget(_host(source, enabled: false));
    await tester.pumpAndSettle();
    expect(_editor, findsNothing);
    expect(source.text, _original);
    expect(tester.widget<IconButton>(_expand).onPressed, isNull);
    expect(tester.widget<IconButton>(_copy).onPressed, isNull);
    expect(tester.takeException(), isNull);
  });
}
