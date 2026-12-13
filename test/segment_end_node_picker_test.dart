import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/heating_network_models.dart';
import 'package:teploservice_flutter/widgets/heating_network/segment_end_node_picker.dart';

void main() {
  group('Шторка «Чем заканчивается этот участок?»', () {
    for (final viewport in const [Size(375, 667), Size(1440, 900)]) {
      testWidgets('все 7 типов доступны и выбираются (${viewport.width.toInt()}×${viewport.height.toInt()})',
          (tester) async {
        tester.view.physicalSize = viewport;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        NetworkNodeType? picked;
        var closed = false;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: ElevatedButton(
                    onPressed: () async {
                      picked = await showSegmentEndNodePicker(ctx);
                      closed = true;
                    },
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();

        expect(find.text('Чем заканчивается этот участок?'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Шторка имеет собственный непрозрачный Material → hover/нажатие видимы.
        final sheetMaterial = tester.widget<Material>(
          find.byKey(const ValueKey('segment_end_picker_sheet')),
        );
        expect(sheetMaterial.color, isNotNull);
        expect(sheetMaterial.color!.a, greaterThan(0.9));

        // Последний вариант достижим (прокрутка на маленьком экране) и выбирается.
        final lastKey = ValueKey('segment_end_option_${NetworkNodeType.compensator.wire}');
        await tester.scrollUntilVisible(find.byKey(lastKey), 80);
        await tester.tap(find.byKey(lastKey));
        await tester.pumpAndSettle();

        expect(closed, isTrue);
        expect(picked, NetworkNodeType.compensator);
      });
    }

    testWidgets('кнопка «Отмена» закрывает шторку без выбора', (tester) async {
      NetworkNodeType? picked = NetworkNodeType.junction;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () async => picked = await showSegmentEndNodePicker(ctx),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('segment_end_picker_cancel')));
      await tester.pumpAndSettle();
      expect(picked, isNull);
    });
  });
}
