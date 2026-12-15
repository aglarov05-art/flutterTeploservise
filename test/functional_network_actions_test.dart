import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:teploservice_flutter/providers/network_editor_controller.dart';
import 'package:teploservice_flutter/widgets/heating_network/network_editor_overlay.dart';

void main() {
  const segment = NetworkEditorState(
    isActive: true,
    tool: NetworkEditorTool.drawSegment,
    aimMode: AimInputMode.directTap,
    draftPoints: [LatLng(42.98, 47.5), LatLng(42.981, 47.5)],
  );
  for (final mode in [AimInputMode.directTap, AimInputMode.centerCrosshair]) {
    final draft = segment.copyWith(aimMode: mode);
    for (final width in [320, 390, 525, 960]) {
      for (final scale in [1.0, 1.4]) {
        testWidgets(
          'Редактор $mode $width × $scale. Отмена не сдвигает кнопки и не обрезает текст',
          (tester) async {
            await tester.binding.setSurfaceSize(Size(width.toDouble(), 875));
            addTearDown(() => tester.binding.setSurfaceSize(null));
            final ctrl = NetworkEditorController();
            var finished = 0;
            Future<void> show(bool redo) async {
              await tester.pumpWidget(
                MaterialApp(
                  home: MediaQuery(
                    data: MediaQueryData(
                      size: Size(width.toDouble(), 875),
                      textScaler: TextScaler.linear(scale),
                    ),
                    child: Scaffold(
                      body: NetworkEditorOverlay(
                        state: redo
                            ? draft.copyWith(
                                vertexRedoStack: [draft.vertexSnapshot],
                              )
                            : draft,
                        editorController: ctrl,
                        onExit: () {},
                        onSelectTool: (_) {},
                        onToggleAimMode: () {},
                        onToggleHideSchematicLines: () {},
                        onUndo: () {},
                        onCancelChain: () {},
                        onAddPointAtCrosshair: () {},
                        onCommitJunctionAndSwitchPipe: () {},
                        onFinishSegment: () => finished++,
                        onPlaceChamberAtCrosshair: () {},
                        onCommitVertices: () {},
                        onExecuteScissorsSplit: () {},
                        onSelectBrush: (_) {},
                        onToggleBrushPicker: () {},
                      ),
                    ),
                  ),
                ),
              );
              await tester.pumpAndSettle();
              expect(tester.takeException(), isNull);
            }

            final undo = find.byKey(const ValueKey('editor_bottom_undo_btn'));
            final done = find.byKey(
              const ValueKey('editor_finish_segment_btn'),
            );
            final join = find.byKey(
              const ValueKey('editor_junction_switch_btn'),
            );
            await show(false);
            final oldUndo = tester.getCenter(undo);
            final oldDone = tester.getRect(done);
            await show(true);
            expect(
              find.byKey(const ValueKey('editor_bottom_redo_btn')),
              findsOneWidget,
            );
            for (final button in [
              join,
              done,
              if (mode == AimInputMode.centerCrosshair)
                find.byKey(const ValueKey('editor_turn_btn')),
            ]) {
              final text = find.descendant(
                of: button,
                matching: find.byType(Text),
              );
              final render = tester.renderObject<RenderParagraph>(text);
              expect(
                render.didExceedMaxLines,
                isFalse,
                reason: render.text.toPlainText(),
              );
            }
            expect(tester.getCenter(undo), oldUndo);
            expect(tester.getRect(done), oldDone);
            await tester.tap(done);
            expect(finished, 1);
          },
        );
      }
    }
  }
}
