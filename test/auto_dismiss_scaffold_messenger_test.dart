import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/widgets/auto_dismiss_scaffold_messenger.dart';

Widget _buildTestApp({
  required GlobalKey<ScaffoldMessengerState> messengerKey,
  required Widget home,
}) {
  return MaterialApp(
    builder: (context, child) => AutoDismissScaffoldMessenger(
      key: messengerKey,
      child: child ?? const SizedBox.shrink(),
    ),
    home: home,
  );
}

void main() {
  testWidgets(
      'Обычный SnackBar держится ~1.5с, плавно уезжает вниз и полностью исчезает',
      (tester) async {
    final key = GlobalKey<ScaffoldMessengerState>();
    await tester.pumpWidget(
      _buildTestApp(
        messengerKey: key,
        home: Scaffold(
          body: Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                onPressed: () {
                  ScaffoldMessenger.of(ctx).showSnackBar(
                    const SnackBar(
                      content: Text('Печать отменена'),
                      backgroundColor: Colors.orange,
                      duration: Duration(seconds: 6),
                    ),
                  );
                },
                child: const Text('Показать'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Показать'));
    await tester.pump(); // монтирует SnackBar
    await tester.pump(const Duration(milliseconds: 220)); // завершает вход (190 мс)
    await tester.pump(); // запускает 1.5с таймер

    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.text('Печать отменена'), findsOneWidget);

    final yAtRest = tester.getTopLeft(find.text('Печать отменена')).dy;

    // Через 1.3 с уведомление всё ещё на месте
    await tester.pump(const Duration(milliseconds: 1300));
    expect(find.text('Печать отменена'), findsOneWidget);

    // Через +220 мс срабатывает таймер 1.5 с и стартует уход вниз
    await tester.pump(const Duration(milliseconds: 220));
    // Продвигаем кадр анимации ухода вниз (+120 мс) — элемент реально сместился вниз
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('Печать отменена'), findsOneWidget);
    final yExiting = tester.getTopLeft(find.text('Печать отменена')).dy;
    expect(yExiting, greaterThan(yAtRest));

    // Завершаем анимацию ухода (оставшиеся ~130 мс) — SnackBar полностью удалён
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text('Печать отменена'), findsNothing);
  });

  testWidgets('Быстрые повторные вызовы не копятся в очередь, а заменяют текущий',
      (tester) async {
    final key = GlobalKey<ScaffoldMessengerState>();
    await tester.pumpWidget(
      _buildTestApp(
        messengerKey: key,
        home: const Scaffold(body: SizedBox.shrink()),
      ),
    );

    key.currentState!.showSnackBar(const SnackBar(content: Text('Первое')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.text('Первое'), findsOneWidget);

    key.currentState!.showSnackBar(const SnackBar(content: Text('Второе')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.text('Первое'), findsNothing);
    expect(find.text('Второе'), findsOneWidget);

    // Очищаем таймеры до конца теста
    await tester.pump(const Duration(milliseconds: 2200));
    await tester.pumpAndSettle();
    expect(find.text('Второе'), findsNothing);
  });

  testWidgets(
      'SnackBar с SnackBarAction тоже сам исчезает (persist: false) и поддерживает Row+Expanded',
      (tester) async {
    final key = GlobalKey<ScaffoldMessengerState>();
    var actionTapped = false;
    await tester.pumpWidget(
      _buildTestApp(
        messengerKey: key,
        home: const Scaffold(body: SizedBox.shrink()),
      ),
    );

    key.currentState!.showSnackBar(
      SnackBar(
        content: const Row(
          children: [
            Icon(Icons.check, color: Colors.white),
            SizedBox(width: 8),
            Expanded(child: Text('Изменение сохранено')),
          ],
        ),
        action: SnackBarAction(
          label: 'Отменить',
          onPressed: () => actionTapped = true,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    await tester.pump();
    expect(find.text('Изменение сохранено'), findsOneWidget);
    expect(find.text('Отменить'), findsOneWidget);

    // Через 2.5 с + анимация ухода (250 мс) даже с SnackBarAction уведомление само исчезает
    await tester.pump(const Duration(milliseconds: 2600));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text('Изменение сохранено'), findsNothing);
    expect(actionTapped, isFalse);

    // Проверяем, что нажатие на кнопку действия всё ещё работает
    key.currentState!.showSnackBar(
      SnackBar(
        content: const Text('Удалено'),
        action: SnackBarAction(
          label: 'Вернуть',
          onPressed: () => actionTapped = true,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    await tester.tap(find.text('Вернуть'));
    await tester.pumpAndSettle();
    expect(actionTapped, isTrue);
    expect(find.text('Удалено'), findsNothing);
  });

  testWidgets('Тап по обычному уведомлению скрывает его досрочно', (tester) async {
    final key = GlobalKey<ScaffoldMessengerState>();
    await tester.pumpWidget(
      _buildTestApp(
        messengerKey: key,
        home: const Scaffold(body: SizedBox.shrink()),
      ),
    );

    key.currentState!.showSnackBar(const SnackBar(content: Text('Готово')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.text('Готово'), findsOneWidget);

    await tester.tap(find.text('Готово'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text('Готово'), findsNothing);
  });
}
