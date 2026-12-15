import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
  // AppKit может запустить VoiceOver без accessibleNavigation. При этом
  // включённая семантика сама по себе не означает, что диктор запущен.
  const macChannel = MethodChannel('pulse/accessibility');
  void voiceOver(WidgetTester tester, bool enabled) {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(macChannel, (call) async {
      expect(call.method, 'isVoiceOverEnabled');
      return enabled;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(macChannel, null));
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(supportsAnnounce: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  }

  const longMessage =
      'Не удалось сохранить данные. Проверьте сумму, номер счёта и дату. '
      'После восстановления связи повторите ввод или отмените действие. '
      'Конец уведомления.';

  testWidgets('S21 macOS сообщает весь текст и сохраняет отмену для VoiceOver',
      (tester) async {
    voiceOver(tester, true);
    var taps = 0;
    final key = GlobalKey<ScaffoldMessengerState>();
    await tester.pumpWidget(_buildTestApp(messengerKey: key, home: const Scaffold()));
    key.currentState!.showSnackBar(SnackBar(
      content: const Text(longMessage),
      action: SnackBarAction(label: 'Отменить', onPressed: () => taps++),
    ));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 30));
    await tester.pumpAndSettle();
    final announcement = tester.takeAnnouncements().single.message;
    expect(announcement, startsWith(longMessage));
    expect(announcement, contains('Отменить'));
    expect(find.semantics.byLabel('Закрыть уведомление'), findsOne);
    tester.semantics.tap(find.semantics.byLabel('Отменить'));
    await tester.pumpAndSettle();
    expect(taps, 1);
    expect(find.byType(SnackBar), findsNothing);
    expect(tester.takeAnnouncements(), isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: kIsWeb);

  testWidgets('S21 macOS даёт дочитать ошибку без действия и закрыть её',
      (tester) async {
    voiceOver(tester, true);
    final key = GlobalKey<ScaffoldMessengerState>();
    await tester.pumpWidget(_buildTestApp(messengerKey: key, home: const Scaffold()));
    key.currentState!.showSnackBar(const SnackBar(content: Text(longMessage)));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 20));
    await tester.pumpAndSettle();
    expect(tester.takeAnnouncements().single.message, longMessage);
    tester.semantics.tap(find.semantics.byLabel('Закрыть уведомление'));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: kIsWeb);

  testWidgets('S21 macOS без диктора оставляет прежний таймер',
      (tester) async {
    voiceOver(tester, false);
    final key = GlobalKey<ScaffoldMessengerState>();
    await tester.pumpWidget(_buildTestApp(messengerKey: key, home: const Scaffold()));
    key.currentState!.showSnackBar(const SnackBar(content: Text(longMessage)));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    expect(tester.takeAnnouncements(), isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS), skip: kIsWeb);

  testWidgets('S21 текст внутри прокрутки имеет собственную живую область',
      (tester) async {
    final key = GlobalKey<ScaffoldMessengerState>();
    await tester.pumpWidget(_buildTestApp(messengerKey: key, home: const Scaffold()));
    key.currentState!.showSnackBar(const SnackBar(content: Text(longMessage)));
    await tester.pumpAndSettle();
    final node = find.semantics.byLabel(longMessage).evaluate().single;
    expect(node.getSemanticsData().flagsCollection.isLiveRegion, isTrue);
    key.currentState!.removeCurrentSnackBar();
    await tester.pumpAndSettle();
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Экранный диктор оставляет отмену до явного выбора', (tester) async {
    final messenger = GlobalKey<ScaffoldMessengerState>();
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(accessibleNavigation: true),
        child: AutoDismissScaffoldMessenger(key: messenger, child: child!),
      ),
      home: const Scaffold(),
    ));
    messenger.currentState!.showSnackBar(SnackBar(
      content: const Text('Завершена проверка'),
      action: SnackBarAction(label: 'Отменить', onPressed: () => taps++),
    ));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 30));
    await tester.pumpAndSettle();
    expect(find.text('Отменить'), findsOneWidget);
    expect(find.byTooltip('Закрыть уведомление'), findsOneWidget);
    await tester.tap(find.text('Отменить'));
    await tester.pumpAndSettle();
    expect(taps, 1);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets(
      'Явная длительность SnackBar (6с) соблюдается, после чего плавно уезжает вниз (S21)',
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
    await tester.pump(); // запускает 6с таймер

    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.text('Печать отменена'), findsOneWidget);

    final yAtRest = tester.getTopLeft(find.text('Печать отменена')).dy;

    // Через 5.5 с уведомление всё ещё на месте (старое обрезание 1.5с убрано)
    await tester.pump(const Duration(milliseconds: 5500));
    expect(find.text('Печать отменена'), findsOneWidget);

    // Через +550 мс срабатывает таймер 6 с и стартует уход вниз
    await tester.pump(const Duration(milliseconds: 550));
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('Печать отменена'), findsOneWidget);
    final yExiting = tester.getTopLeft(find.text('Печать отменена')).dy;
    expect(yExiting, greaterThan(yAtRest));

    // Завершаем анимацию ухода — SnackBar полностью удалён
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

    // Очищаем таймеры до конца теста (по умолчанию 3с + анимация ухода)
    await tester.pump(const Duration(milliseconds: 3500));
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

    // Через 3 с уведомление с кнопкой действия ещё остаётся доступным (6 с по умолчанию)
    await tester.pump(const Duration(milliseconds: 3000));
    expect(find.text('Изменение сохранено'), findsOneWidget);
    expect(find.text('Отменить'), findsOneWidget);

    // Через оставшиеся +3.1 с + анимация ухода (250 мс) даже с SnackBarAction исчезает
    await tester.pump(const Duration(milliseconds: 3100));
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
