import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/widgets/deferred_page.dart';

void main() {
  testWidgets(
    'a failed chunk can retry, the page is built only after success',
    (tester) async {
      final retry = Completer<void>();
      var count = 0;
      Widget page() => MaterialApp(
        home: DeferredPage(
          title: 'Отчёты',
          load: () async {
            if (++count == 1) throw StateError('sensitive trace');
            await retry.future;
          },
          builder: (_) => const Text('Готово'),
        ),
      );
      await tester.pumpWidget(page());
      await tester.pumpAndSettle();
      expect(find.text('Готово'), findsNothing);
      expect(find.textContaining('sensitive'), findsNothing);
      await tester.tap(find.text('Повторить'));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('Повторить'), findsNothing);
      retry.complete();
      await tester.pumpAndSettle();
      await tester.pumpWidget(page());
      expect(find.text('Готово'), findsOneWidget);
      expect(count, 2);
    },
  );
}
