import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/widgets/ios_ui.dart';

void main() {
  for (final platform in [
    TargetPlatform.windows,
    TargetPlatform.android,
    TargetPlatform.iOS,
  ]) {
    testWidgets('Map control rendering and interaction on $platform', (
      tester,
    ) async {
      var taps = 0;
      for (final brightness in Brightness.values) {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: platform, brightness: brightness),
            home: Scaffold(
              body: Center(
                child: IosMapLiquidGlass(
                  borderRadius: BorderRadius.circular(20),
                  onTap: () => taps++,
                  child: const Icon(Icons.map),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final filter = find.descendant(
          of: find.byType(IosMapLiquidGlass),
          matching: find.byType(BackdropFilter),
        );
        expect(
          tester.widget<BackdropFilter>(filter).enabled,
          platform == TargetPlatform.iOS,
        );
        await tester.tap(find.byIcon(Icons.map));
        await tester.pumpAndSettle();
      }
      expect(taps, Brightness.values.length);
    });
  }
}
