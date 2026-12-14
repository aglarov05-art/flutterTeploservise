import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/widgets/ios_ui.dart';

void main() {
  testWidgets('Обновление данных сохраняет фон до смены темы или размера', (
    tester,
  ) async {
    Future<RawImage> show(
      Brightness brightness,
      double width,
      String text,
    ) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Theme(
            data: ThemeData(brightness: brightness),
            child: Center(
              child: SizedBox(
                width: width,
                height: 480,
                child: IosAmbientBackdrop(child: Text(text)),
              ),
            ),
          ),
        ),
      );
      expect(find.text(text), findsOneWidget);
      return tester.widget<RawImage>(find.byType(RawImage));
    }

    final first = await show(Brightness.light, 320, 'А');
    expect(first.image!.height, 384);
    final edited = await show(Brightness.light, 320, 'Б');
    expect(edited.image, same(first.image));
    final dark = await show(Brightness.dark, 320, 'В');
    expect(dark.image, isNot(same(first.image)));
    final wide = await show(Brightness.dark, 640, 'Г');
    expect(wide.image!.width, 384);
    expect(wide.image, isNot(same(dark.image)));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });
}
