import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/widgets/incident_detail/incident_header_card.dart';

void main() {
  for (final size in [
    const Size(320, 568),
    const Size(390, 844),
    const Size(568, 300),
    const Size(1100, 768),
  ]) {
    for (final scale in [1.0, 1.4]) {
      testWidgets('Действия в карточке $size, шрифт $scale читаются и работают', (
        tester,
      ) async {
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        int edits = 0, toggles = 0;
        Future<void> show(IncidentStatus status, {bool busy = false}) async {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                usersMapProvider.overrideWithValue(const AsyncData({})),
              ],
              child: MaterialApp(
                home: MediaQuery(
                  data: MediaQueryData(
                    size: size,
                    textScaler: TextScaler.linear(scale),
                  ),
                  child: Scaffold(
                    body: SingleChildScrollView(
                      child: IncidentHeaderCard(
                        incident: IncidentResponse(
                          id: 2395,
                          title:
                              'Учебный инцидент. Проверка длинного заголовка в мобильной карточке',
                          status: status,
                        ),
                        onEdit: () => edits++,
                        onStatusToggle: () => toggles++,
                        isTogglingStatus: busy,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
        }

        Future<void> activate(String title) async {
          final finder = find.text(title);
          await tester.ensureVisible(finder);
          await tester.pump();
          final text = tester.renderObject<RenderParagraph>(finder);
          expect(text.didExceedMaxLines, isFalse, reason: title);
          expect(finder.hitTestable(), findsOneWidget);
          await tester.tap(finder);
          await tester.pump();
        }

        await show(IncidentStatus.open);
        await activate('Редактировать');
        await activate('Закрыть инцидент');
        expect(edits, 1);
        expect(toggles, 1);
        await show(IncidentStatus.inProgress, busy: true);
        await activate('Закрыть инцидент');
        expect(toggles, 1);
        await show(IncidentStatus.resolved);
        await activate('Открыть повторно');
        expect(toggles, 2);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
