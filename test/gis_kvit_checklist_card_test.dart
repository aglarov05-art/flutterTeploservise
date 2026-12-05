import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/widgets/gis_kvit_checklist_card.dart';

void main() {
  testWidgets(
    'GisKvitChecklistCard displays all 4 mandatory steps and SRV012008 warning',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: GisKvitChecklistCard(),
            ),
          ),
        ),
      );

      expect(find.byKey(const ValueKey('gis_kvit_checklist_card')), findsOneWidget);
      expect(gisKvitSteps.length, 4);
      for (final step in gisKvitSteps) {
        expect(find.text(step.title), findsOneWidget);
        expect(find.text(step.detail), findsOneWidget);
      }
      expect(find.textContaining('…_Результат.xlsx'), findsWidgets);
      expect(find.text(gisKvitStep2Warning), findsOneWidget);
      expect(find.textContaining('SRV012008'), findsOneWidget);
    },
  );
}
