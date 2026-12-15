import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/screens/server_list_screen.dart';
import 'package:teploservice_flutter/services/server_manager.dart';

void main() {
  for (final size in [
    const Size(568, 320),
    const Size(320, 568),
    const Size(667, 300),
    const Size(390, 844),
  ]) {
    testWidgets(
      'R09. Первую запись можно прочитать, до последней можно прокрутить $size',
      (tester) async {
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final servers = List.generate(
          7,
          (i) => ServerEntry(
            id: '$i',
            name: 'Стенд QA1512 №$i',
            url: 'http://127.0.0.1:${18791 + i}',
            addedAt: DateTime(2026),
          ),
        );
        final manager = ServerManagerNotifier(
          read: (_) async => null,
          write: (_, _) async {},
          onServerSwitch: () async {},
        );
        addTearDown(manager.dispose);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              serverManagerProvider.overrideWithValue(manager),
              serverStateProvider.overrideWith(
                (ref) => Stream.value(
                  ServerManagerState(servers: servers, activeServerId: '0'),
                ),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () => showModalBottomSheet<void>(
                      context: context,
                      isScrollControlled: true,
                      builder: (_) => const ServerPickerSheet(),
                    ),
                    child: const Text('Выбор'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Выбор'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final port = tester.getRect(find.byType(ListView));
        expect(port.height, greaterThanOrEqualTo(112));
        for (final label in [
          servers.first.name,
          servers.first.displayURL,
          'Активен',
        ]) {
          final t = find.text(label);
          expect(t, findsOneWidget);
          expect(
            tester.renderObject<RenderParagraph>(t).didExceedMaxLines,
            isFalse,
            reason: label,
          );
          expect(port.contains(tester.getCenter(t)), isTrue, reason: label);
        }
        final last = find.byKey(const ValueKey('server_actions_6'));
        await tester.scrollUntilVisible(
          last,
          100,
          scrollable: find
              .descendant(
                of: find.byType(ListView),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(last.hitTestable(), findsOneWidget);
        expect(find.text('Добавить сервер').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
