/// Визуальные слои и UI-оверлеи «Режима конструктора тепловых сетей»:
/// - поддержка мыши (Web/Desktop directTap с живой «резиновой» линией + бейджем длины `42 м`)
///   и центрального прицела (Mobile);
/// - пульсирующее кольцо магнитного прилипания (Snapping 20 pt) + контекстный бейдж действия
///   («Начать от Котельной», «Замкнуть кольцо к ТК-2», «Врезать тройник / замкнуть кольцо»);
/// - пошаговая строка-подсказка вверху экрана и тумблер «Скрыть пунктиры»;
/// - быстрый выбор текущей трубы (Ду / Материал / Изоляция) и кнопка «Стык (сменить трубу)».
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../../models/heating_network_models.dart';
import '../../providers/network_editor_controller.dart';
import '../../utils/heating_network_geometry.dart';
import '../../utils/heating_network_styles.dart';
import '../ios_ui.dart';

/// Слои конструктора, монтируемые ВНУТРИ `FlutterMap.children`
/// (preview рисуемой трассы + rubber-band + бейдж длины, кольцо магнита с подсказкой,
/// перетаскиваемые вершины, маркеры «Ножниц»).
List<Widget> buildNetworkEditorMapLayers({
  required NetworkEditorState editorState,
  required MapController mapController,
  required void Function(int index, LatLng pos) onMoveVertex,
  required void Function(int afterIndex, LatLng pos) onInsertVertex,
  required void Function(int index) onRemoveVertex,
}) {
  if (!editorState.isActive) return const [];
  final layers = <Widget>[];
  final brushColor = editorState.activeBrush.previewColor;
  final brushWidth = editorState.activeBrush.previewStrokeWidth;

  // 1. Preview рисуемого участка (проложенные точки + живая «резиновая» линия к курсору/прицелу)
  if (editorState.tool == NetworkEditorTool.drawSegment &&
      editorState.draftPoints.isNotEmpty) {
    final committed = editorState.draftPoints;
    final rubberPts = <LatLng>[];
    if (editorState.aimCoordinate != null &&
        haversineDistanceM(committed.last, editorState.aimCoordinate!) >= 0.3) {
      rubberPts.addAll([committed.last, editorState.aimCoordinate!]);
    }

    layers.add(
      PolylineLayer(
        polylines: [
          if (committed.length >= 2)
            Polyline(
              points: committed,
              color: brushColor,
              strokeWidth: brushWidth + 0.5,
              borderStrokeWidth: 2.0,
              borderColor: Colors.white,
            ),
          if (rubberPts.length == 2)
            Polyline(
              points: rubberPts,
              color: brushColor.withValues(alpha: 0.78),
              strokeWidth: (brushWidth - 0.5).clamp(2.5, 5.5),
              pattern: StrokePattern.dashed(segments: const [9, 6]),
            ),
        ],
      ),
    );

    final isPendingStartTee =
        editorState.startNode == null && editorState.startSnap?.kind == SnapTargetKind.segmentEdge;
    final vertexMarkers = <Marker>[
      for (int i = 0; i < committed.length; i++)
        Marker(
          point: committed[i],
          width: i == 0 && isPendingStartTee ? 28 : 24,
          height: i == 0 && isPendingStartTee ? 28 : 24,
          child: Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: i == 0
                  ? (isPendingStartTee
                      ? HeatingNetworkPalette.pexFlex
                      : HeatingNetworkPalette.ageNew)
                  : brushColor,
              border: Border.all(color: Colors.white, width: 2.2),
              boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 4)],
            ),
            child: Center(
              child: i == 0 && isPendingStartTee
                  ? const Icon(Icons.call_split_rounded, size: 14, color: Colors.white)
                  : Text(
                      '${i + 1}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
            ),
          ),
        ),
    ];

    // Живой бейдж длины текущего «резинового» отрезка + суммарной длины участка
    if (rubberPts.length == 2) {
      final segLen = editorState.trailingRubberSegmentLengthM;
      if (segLen >= 0.5) {
        final mid = LatLng(
          (rubberPts[0].latitude + rubberPts[1].latitude) / 2,
          (rubberPts[0].longitude + rubberPts[1].longitude) / 2,
        );
        final baseLenText = PipeSegmentModel.formatLengthCompact(segLen);
        final totalLen = editorState.liveDraftLengthM;
        final hasPriorSegments = committed.length >= 2 && (totalLen - segLen) >= 0.5;
        final angleDeg = editorState.activeOrthoAngleDeg;
        final parts = <String>[
          hasPriorSegments ? '+$baseLenText' : baseLenText,
          if (hasPriorSegments) 'всего ${PipeSegmentModel.formatLengthCompact(totalLen)}',
          if (angleDeg != null) '$angleDeg°',
        ];
        final lenText = parts.join(' • ');
        final estWidth = (lenText.length * 7.2 + 22).clamp(78.0, 220.0);
        vertexMarkers.add(
          Marker(
            point: mid,
            width: estWidth,
            height: 26,
            child: IgnorePointer(
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0F172A).withValues(alpha: 0.9),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: brushColor, width: 1.4),
                    boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 4)],
                  ),
                  child: Text(
                    lenText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      height: 1.1,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      }
    }

    layers.add(MarkerLayer(markers: vertexMarkers));
  }

  // 2. Режим правки вершин (editVertices): перетаскиваемые маркеры углов + плюсики на рёбрах
  if (editorState.tool == NetworkEditorTool.editVertices &&
      editorState.editingVertices.length >= 2) {
    final verts = editorState.editingVertices;
    layers.add(
      PolylineLayer(
        polylines: [
          Polyline(
            points: verts,
            color: HeatingNetworkPalette.selectionGlowLight,
            strokeWidth: 7.0,
          ),
          Polyline(
            points: verts,
            color: HeatingNetworkPalette.steelPpuPe,
            strokeWidth: 4.0,
          ),
        ],
      ),
    );

    final handles = <Marker>[];
    for (int i = 0; i < verts.length - 1; i++) {
      final mid = LatLng(
        (verts[i].latitude + verts[i + 1].latitude) / 2,
        (verts[i].longitude + verts[i + 1].longitude) / 2,
      );
      handles.add(
        Marker(
          point: mid,
          width: 24,
          height: 24,
          child: GestureDetector(
            onTap: () {
              HapticFeedback.selectionClick();
              onInsertVertex(i, mid);
            },
            child: Container(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white.withValues(alpha: 0.9),
                border: Border.all(color: HeatingNetworkPalette.steelPpuPe, width: 1.5),
              ),
              child: const Icon(Icons.add, size: 14, color: HeatingNetworkPalette.steelPpuPe),
            ),
          ),
        ),
      );
    }

    for (int i = 0; i < verts.length; i++) {
      final isEndpoint = i == 0 || i == verts.length - 1;
      handles.add(
        Marker(
          point: verts[i],
          width: isEndpoint ? 22 : 34,
          height: isEndpoint ? 22 : 34,
          child: isEndpoint
              ? Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: const Color(0xFF0F172A),
                    border: Border.all(color: Colors.white, width: 2),
                  ),
                )
              : GestureDetector(
                  onPanUpdate: (details) {
                    final camera = mapController.camera;
                    final curPt = camera.latLngToScreenPoint(verts[i]);
                    final moved = camera.offsetToCrs(
                      Offset(curPt.x + details.delta.dx, curPt.y + details.delta.dy),
                    );
                    onMoveVertex(i, moved);
                  },
                  onLongPress: () {
                    HapticFeedback.mediumImpact();
                    onRemoveVertex(i);
                  },
                  child: Container(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: HeatingNetworkPalette.selectionGlowLight,
                      border: Border.all(color: const Color(0xFF0F172A), width: 2.2),
                      boxShadow: const [BoxShadow(color: Colors.black38, blurRadius: 5)],
                    ),
                    child: const Icon(Icons.open_with_rounded, size: 16, color: Color(0xFF0F172A)),
                  ),
                ),
        ),
      );
    }
    layers.add(MarkerLayer(markers: handles));
  }

  // 3. Режим «Ножницы» (splitScissors): подсветка вырезаемого куска и маркеры разрезов
  if (editorState.tool == NetworkEditorTool.splitScissors &&
      editorState.editingSegment != null) {
    final preview = editorState.scissorsPreview;
    if (preview != null && preview.pieces.length == 3) {
      layers.add(
        PolylineLayer(
          polylines: [
            Polyline(
              points: preview.pieces[1],
              color: HeatingNetworkPalette.pexFlex,
              strokeWidth: 7.5,
              borderStrokeWidth: 2.0,
              borderColor: Colors.white,
            ),
          ],
        ),
      );
    }

    if (editorState.scissorsCuts.isNotEmpty) {
      layers.add(
        MarkerLayer(
          markers: [
            for (int i = 0; i < editorState.scissorsCuts.length; i++)
              Marker(
                point: editorState.scissorsCuts[i],
                width: 34,
                height: 34,
                child: Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white,
                    border: Border.all(color: HeatingNetworkPalette.pexFlex, width: 2.5),
                    boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 6)],
                  ),
                  child: const Icon(
                    Icons.content_cut_rounded,
                    size: 16,
                    color: HeatingNetworkPalette.pexFlex,
                  ),
                ),
              ),
          ],
        ),
      );
    }
  }

  // 4. Пульсирующее кольцо магнитного прилипания (Snapping 20 pt) + контекстный бейдж действия
  if (editorState.currentSnap != null) {
    final snap = editorState.currentSnap!;
    final hintText = editorState.snapActionHint ?? snap.label;
    final isRingOrTee = snap.kind == SnapTargetKind.segmentEdge ||
        hintText.toLowerCase().contains('кольцо');
    final snapColor = isRingOrTee
        ? HeatingNetworkPalette.pexFlex
        : HeatingNetworkPalette.ageNew;

    layers.add(
      MarkerLayer(
        markers: [
          Marker(
            point: snap.point,
            width: 48,
            height: 48,
            child: IgnorePointer(child: _SnapPulseRing(color: snapColor)),
          ),
          // Текстовый бейдж-подсказка прямо над точкой магнита/курсора
          Marker(
            point: snap.point,
            width: 260,
            height: 92,
            child: IgnorePointer(
              child: Align(
                alignment: Alignment.topCenter,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: snapColor,
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: const [
                      BoxShadow(color: Colors.black38, blurRadius: 8, offset: Offset(0, 2)),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        isRingOrTee ? Icons.loop_rounded : Icons.my_location_rounded,
                        size: 13.5,
                        color: Colors.white,
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          hintText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  return layers;
}

class _SnapPulseRing extends StatefulWidget {
  final Color color;
  const _SnapPulseRing({required this.color});

  @override
  State<_SnapPulseRing> createState() => _SnapPulseRingState();
}

class _SnapPulseRingState extends State<_SnapPulseRing> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 800),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, _) {
        final scale = 0.8 + 0.3 * _ctrl.value;
        return Transform.scale(
          scale: scale,
          child: Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: widget.color.withValues(alpha: 0.18),
              border: Border.all(
                color: widget.color,
                width: 2.5,
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Верхняя панель конструктора, пошаговая строка-подсказка, опциональный мобильный прицел
/// и нижняя панель с селектором текущей трубы и кнопкой «Стык (сменить трубу)».
class NetworkEditorOverlay extends StatelessWidget {
  final NetworkEditorState state;
  final VoidCallback onExit;
  final ValueChanged<NetworkEditorTool> onSelectTool;
  final VoidCallback onToggleAimMode;
  final VoidCallback onToggleHideSchematicLines;
  final VoidCallback? onToggleOrthoSnap;
  final VoidCallback onUndo;
  final VoidCallback onCancelChain;
  final VoidCallback onAddPointAtCrosshair;
  final VoidCallback onCommitJunctionAndSwitchPipe;
  final VoidCallback onFinishSegment;
  final VoidCallback onPlaceChamberAtCrosshair;
  final VoidCallback onCommitVertices;
  final VoidCallback onExecuteScissorsSplit;
  final ValueChanged<PipeBrushPreset> onSelectBrush;
  final VoidCallback onToggleBrushPicker;
  final Widget? floatingActionAbovePanel;

  const NetworkEditorOverlay({
    super.key,
    required this.state,
    required this.onExit,
    required this.onSelectTool,
    required this.onToggleAimMode,
    required this.onToggleHideSchematicLines,
    this.onToggleOrthoSnap,
    required this.onUndo,
    required this.onCancelChain,
    required this.onAddPointAtCrosshair,
    required this.onCommitJunctionAndSwitchPipe,
    required this.onFinishSegment,
    required this.onPlaceChamberAtCrosshair,
    required this.onCommitVertices,
    required this.onExecuteScissorsSplit,
    required this.onSelectBrush,
    required this.onToggleBrushPicker,
    this.floatingActionAbovePanel,
  });

  int _activeDrawStep() {
    if (state.draftPoints.isEmpty) return 1;
    if (state.draftPoints.length == 1) return 2;
    return 3;
  }

  String _stepHintText() {
    switch (state.tool) {
      case NetworkEditorTool.drawSegment:
        if (state.draftPoints.isEmpty) {
          return state.aimMode == AimInputMode.directTap
              ? 'Шаг 1: Нажмите на Котельную, Дом, ТК или трубу на карте — оттуда начнётся участок'
              : 'Шаг 1: Наведите прицел на Котельную, Дом или ТК и нажмите «Начать трассу»';
        }
        if (state.draftPoints.length == 1) {
          return 'Шаг 2: Ведите трубу вдоль улицы — нажимайте повороты или сразу нажмите на Дом / ТК. «Стык (сменить трубу)» — переход на другой диаметр';
        }
        return 'Шаг 3: Продолжайте повороты, нажмите на Дом/ТК для подключения, «Завершить участок» или «Стык (сменить трубу)»';
      case NetworkEditorTool.placeChamber:
        return state.aimMode == AimInputMode.directTap
            ? 'Нажмите на карте в том месте, где расположена тепловая камера (ТК)'
            : 'Наведите прицел на место камеры и нажмите «Поставить ТК»';
      case NetworkEditorTool.splitScissors:
        return state.editingSegment == null
            ? 'Шаг 1: Нажмите по участку трубы на карте, который нужно разрезать «Ножницами»'
            : 'Шаг 2: Отметьте 1 или 2 места разреза на выбранной трубе и нажмите «Разрезать»';
      case NetworkEditorTool.editVertices:
        return 'Перетаскивайте жёлтые точки углов • Кнопка «+» добавит новый поворот • Долгое нажатие удалит угол';
      case NetworkEditorTool.idle:
        return 'Выберите «Участок» (рисовать трубу), «ТК» (поставить камеру) или «Ножницы» (разрезать трубу)';
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!state.isActive) return const SizedBox.shrink();
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final showCrosshair = state.aimMode == AimInputMode.centerCrosshair &&
        (state.tool == NetworkEditorTool.drawSegment ||
            state.tool == NetworkEditorTool.placeChamber ||
            state.tool == NetworkEditorTool.splitScissors);

    return Stack(
      children: [
        // 1. Центральный прицел — показывается ТОЛЬКО в режиме centerCrosshair (на мобильных)
        if (showCrosshair)
          IgnorePointer(
            child: Center(
              child: SizedBox(
                width: 44,
                height: 44,
                child: CustomPaint(
                  painter: _CrosshairPainter(
                    color: state.currentSnap != null
                        ? HeatingNetworkPalette.ageNew
                        : state.activeBrush.previewColor,
                  ),
                ),
              ),
            ),
          ),

        // 2. Верхняя панель инструментов + пошаговая подсказка
        Positioned(
          top: MediaQuery.of(context).padding.top + 8,
          left: 12,
          right: 12,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Center(
                child: IosMapLiquidGlass(
                  borderRadius: BorderRadius.circular(18),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _ToolChip(
                                  icon: Icons.timeline_rounded,
                                  label: 'Участок',
                                  selected: state.tool == NetworkEditorTool.drawSegment,
                                  onTap: () => onSelectTool(NetworkEditorTool.drawSegment),
                                ),
                                const SizedBox(width: 5),
                                _ToolChip(
                                  icon: Icons.crop_square_rounded,
                                  label: 'ТК',
                                  selected: state.tool == NetworkEditorTool.placeChamber,
                                  onTap: () => onSelectTool(NetworkEditorTool.placeChamber),
                                ),
                                const SizedBox(width: 5),
                                _ToolChip(
                                  icon: Icons.content_cut_rounded,
                                  label: 'Ножницы',
                                  selected: state.tool == NetworkEditorTool.splitScissors,
                                  onTap: () => onSelectTool(NetworkEditorTool.splitScissors),
                                ),
                                const SizedBox(width: 5),
                                _ToolChip(
                                  key: const ValueKey('editor_help_btn'),
                                  icon: Icons.help_outline_rounded,
                                  label: 'Помощь',
                                  selected: false,
                                  onTap: () => showNetworkDrawingHelpSheet(context),
                                ),
                                const SizedBox(width: 5),
                                _ToolChip(
                                  icon: state.aimMode == AimInputMode.directTap
                                      ? Icons.mouse_rounded
                                      : Icons.gps_fixed_rounded,
                                  label: state.aimMode == AimInputMode.directTap ? 'Мышь' : 'Прицел',
                                  selected: false,
                                  onTap: onToggleAimMode,
                                ),
                                const SizedBox(width: 5),
                                _ToolChip(
                                  key: const ValueKey('editor_ortho_snap_btn'),
                                  icon: Icons.square_foot_rounded,
                                  label: '90°/45°',
                                  selected: state.orthoSnapEnabled,
                                  onTap: onToggleOrthoSnap ?? () {},
                                ),
                                const SizedBox(width: 5),
                                _ToolChip(
                                  key: const ValueKey('editor_hide_schematic_btn'),
                                  icon: state.hideSchematicLines
                                      ? Icons.visibility_off_rounded
                                      : Icons.visibility_outlined,
                                  label: 'Скрыть пунктиры',
                                  selected: state.hideSchematicLines,
                                  onTap: onToggleHideSchematicLines,
                                ),
                                if (state.canUndo) ...[
                                  const SizedBox(width: 5),
                                  _ToolChip(
                                    icon: Icons.undo_rounded,
                                    label: 'Отмена',
                                    selected: false,
                                    onTap: onUndo,
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                        Container(
                          width: 1,
                          height: 22,
                          margin: const EdgeInsets.symmetric(horizontal: 6),
                          color: onSurface.withValues(alpha: 0.16),
                        ),
                        FilledButton.tonal(
                          key: const ValueKey('editor_exit_btn'),
                          onPressed: onExit,
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          child: const Text('Выйти', style: TextStyle(fontSize: 12.5)),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              // Пошаговый навигатор (1 -> 2 -> 3) + строка-подсказка простым языком
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 700),
                  child: IosMapLiquidGlass(
                    borderRadius: BorderRadius.circular(14),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (state.tool == NetworkEditorTool.drawSegment) ...[
                            _VisualDrawStepper(
                              key: const ValueKey('editor_visual_stepper'),
                              activeStep: _activeDrawStep(),
                              accentColor: state.activeBrush.previewColor,
                            ),
                            const SizedBox(height: 5),
                          ],
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.tips_and_updates_outlined,
                                size: 15,
                                color: state.activeBrush.previewColor,
                              ),
                              const SizedBox(width: 7),
                              Flexible(
                                child: Text(
                                  _stepHintText(),
                                  key: const ValueKey('network_editor_step_hint'),
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: onSurface,
                                    height: 1.25,
                                  ),
                                  textAlign: TextAlign.center,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),

        // 3. Нижняя панель действий текущего инструмента + селектор «Текущая труба»
        // Кнопка «Моё местоположение» (floatingActionAbovePanel) всегда в этом же Column
        // строго НАД карточкой (+8 px), поэтому перекрытие невозможно ни при какой высоте панели.
        Positioned(
          left: 12,
          right: 12,
          bottom: MediaQuery.of(context).padding.bottom + 12,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (floatingActionAbovePanel != null) ...[
                Align(
                  alignment: Alignment.centerRight,
                  child: floatingActionAbovePanel!,
                ),
                const SizedBox(height: 8),
              ],
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 580),
                  child: IosMapLiquidGlass(
                    key: const ValueKey('editor_bottom_panel_card'),
                    borderRadius: BorderRadius.circular(18),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (state.errorMessage != null)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 6),
                              child: Text(
                                state.errorMessage!,
                                style: const TextStyle(
                                  color: Color(0xFFD97706),
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                                textAlign: TextAlign.center,
                              ),
                            ),
                          _buildBottomActions(context, onSurface),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildBottomActions(BuildContext context, Color onSurface) {
    switch (state.tool) {
      case NetworkEditorTool.drawSegment:
        final ptsCount = state.draftPoints.length;
        final lenM = state.liveDraftLengthM;
        final hasStart = ptsCount > 0;
        final canCommitJunction = ptsCount >= 2 ||
            (ptsCount >= 1 &&
                state.aimCoordinate != null &&
                state.trailingRubberSegmentLengthM >= 0.5 &&
                state.aimMode == AimInputMode.centerCrosshair);
        final brush = state.activeBrush;

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Строка «Какую трубу сейчас тянем» (живой образец линии + Ду + материал/изоляция) + длина
            Wrap(
              spacing: 8,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Труба:',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: onSurface.withValues(alpha: 0.72),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: InkWell(
                        key: const ValueKey('editor_brush_selector_pill'),
                        borderRadius: BorderRadius.circular(12),
                        onTap: onToggleBrushPicker,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: brush.previewColor.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: brush.previewColor.withValues(alpha: 0.55),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              PipeLineSampleSwatch(
                                color: brush.previewColor,
                                layingMethod: brush.layingMethod,
                                strokeWidth: brush.previewStrokeWidth,
                                width: 24,
                              ),
                              const SizedBox(width: 7),
                              Flexible(
                                child: Text(
                                  brush.shortLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: onSurface,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 5),
                              Text(
                                state.showBrushPicker ? 'Свернуть' : 'Изменить',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: brush.previewColor,
                                ),
                              ),
                              const SizedBox(width: 2),
                              Icon(
                                state.showBrushPicker
                                    ? Icons.keyboard_arrow_up_rounded
                                    : Icons.tune_rounded,
                                size: 15,
                                color: brush.previewColor,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                if (hasStart)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                    decoration: BoxDecoration(
                      color: onSurface.withValues(alpha: 0.07),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      'По карте: ${PipeSegmentModel.formatLengthCompact(lenM)} • Точек: $ptsCount',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: onSurface,
                      ),
                    ),
                  ),
              ],
            ),

            // Наглядная шпаргалка «Откуда начать», пока первая точка ещё не поставлена
            if (!hasStart && !state.showBrushPicker) ...[
              const SizedBox(height: 7),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                alignment: WrapAlignment.center,
                children: const [
                  _StartTargetHintPill(
                    icon: Icons.local_fire_department_rounded,
                    label: 'От котельной',
                    color: HeatingNetworkPalette.steelPpuPe,
                  ),
                  _StartTargetHintPill(
                    icon: Icons.crop_square_rounded,
                    label: 'От камеры (ТК) / стыка',
                    color: HeatingNetworkPalette.steelPpm,
                  ),
                  _StartTargetHintPill(
                    icon: Icons.call_split_rounded,
                    label: 'От середины трубы (тройник)',
                    color: HeatingNetworkPalette.pexFlex,
                  ),
                ],
              ),
            ],

            // Раскрываемая мини-панель быстрого выбора трубы (типовые пресеты + Ду, Материал, Изоляция, Прокладка)
            if (state.showBrushPicker) ...[
              const SizedBox(height: 8),
              _QuickPipeBrushPicker(
                brush: brush,
                onChanged: onSelectBrush,
              ),
            ],

            if (hasStart || state.aimMode == AimInputMode.centerCrosshair) ...[
              const SizedBox(height: 7),
              Builder(
                builder: (context) {
                  final isNarrow = MediaQuery.sizeOf(context).width < 520;
                  ButtonStyle compactFilled({Color? bg, Color? fg}) => FilledButton.styleFrom(
                        backgroundColor: bg,
                        foregroundColor: fg,
                        padding: EdgeInsets.symmetric(
                          horizontal: isNarrow ? 10 : 12,
                          vertical: 8,
                        ),
                        minimumSize: const Size(0, 38),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                      );
                  final compactOutlinedStyle = OutlinedButton.styleFrom(
                    padding: EdgeInsets.symmetric(
                      horizontal: isNarrow ? 10 : 12,
                      vertical: 8,
                    ),
                    minimumSize: const Size(0, 38),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                  );

                  // Компактная 2-рядная раскладка в режиме мобильного прицела (в 2 раза ниже на телефоне)
                  if (state.aimMode == AimInputMode.centerCrosshair && hasStart) {
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: FilledButton.icon(
                                style: compactFilled(),
                                onPressed: onAddPointAtCrosshair,
                                icon: const Icon(Icons.turn_right_rounded, size: 17),
                                label: const Text(
                                  'Поворот',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                            if (state.canUndo) ...[
                              const SizedBox(width: 6),
                              Tooltip(
                                message: 'Шаг назад: убрать последнюю точку',
                                child: OutlinedButton.icon(
                                  key: const ValueKey('editor_bottom_undo_btn'),
                                  style: compactOutlinedStyle,
                                  onPressed: onUndo,
                                  icon: const Icon(Icons.undo_rounded, size: 16),
                                  label: Text(isNarrow ? 'Назад' : 'Шаг назад'),
                                ),
                              ),
                            ],
                            const SizedBox(width: 6),
                            Tooltip(
                              message: 'Сбросить текущую линию',
                              child: OutlinedButton(
                                style: compactOutlinedStyle.copyWith(
                                  padding: const WidgetStatePropertyAll(
                                    EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                  ),
                                ),
                                onPressed: onCancelChain,
                                child: const Icon(Icons.close_rounded, size: 17),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Expanded(
                              flex: 6,
                              child: Tooltip(
                                message:
                                    'Зафиксировать кусок, поставить стык и вести дальше другую трубу',
                                child: FilledButton.icon(
                                  key: const ValueKey('editor_junction_switch_btn'),
                                  style: compactFilled(
                                    bg: HeatingNetworkPalette.pexFlex,
                                    fg: Colors.white,
                                  ),
                                  onPressed: (canCommitJunction && !state.isSaving)
                                      ? onCommitJunctionAndSwitchPipe
                                      : null,
                                  icon: const Icon(Icons.swap_horiz_rounded, size: 17),
                                  label: const Text(
                                    'Стык (сменить трубу)',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              flex: 4,
                              child: Tooltip(
                                message: 'Закончить участок и открыть его настройки',
                                child: FilledButton.icon(
                                  key: const ValueKey('editor_finish_segment_btn'),
                                  style: compactFilled(
                                    bg: HeatingNetworkPalette.ageNew,
                                    fg: Colors.white,
                                  ),
                                  onPressed: state.isSaving ? null : onFinishSegment,
                                  icon: const Icon(Icons.check_rounded, size: 17),
                                  label: Text(
                                    isNarrow ? 'Готово' : 'Завершить',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    );
                  }

                  return Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    alignment: WrapAlignment.center,
                    children: [
                      if (state.aimMode == AimInputMode.centerCrosshair)
                        FilledButton.icon(
                          style: compactFilled(),
                          onPressed: onAddPointAtCrosshair,
                          icon: const Icon(Icons.play_arrow_rounded, size: 18),
                          label: const Text('Начать трассу'),
                        ),
                      if (hasStart && state.canUndo)
                        Tooltip(
                          message: 'Убрать последнюю поставленную точку поворота',
                          child: OutlinedButton.icon(
                            key: const ValueKey('editor_bottom_undo_btn'),
                            style: compactOutlinedStyle,
                            onPressed: onUndo,
                            icon: const Icon(Icons.undo_rounded, size: 16),
                            label: Text(isNarrow ? 'Назад' : 'Шаг назад'),
                          ),
                        ),
                      if (hasStart)
                        Tooltip(
                          message:
                              'Зафиксировать этот кусок трубы, поставить стык и дальше вести трубу другого диаметра/материала',
                          child: FilledButton.icon(
                            key: const ValueKey('editor_junction_switch_btn'),
                            style: compactFilled(
                              bg: HeatingNetworkPalette.pexFlex,
                              fg: Colors.white,
                            ),
                            onPressed: (canCommitJunction && !state.isSaving)
                                ? onCommitJunctionAndSwitchPipe
                                : null,
                            icon: const Icon(Icons.swap_horiz_rounded, size: 17),
                            label: const Text('Стык (сменить трубу)'),
                          ),
                        ),
                      if (hasStart)
                        Tooltip(
                          message: 'Закончить участок и открыть карточку его свойств и точной длины',
                          child: FilledButton.icon(
                            key: const ValueKey('editor_finish_segment_btn'),
                            style: compactFilled(
                              bg: HeatingNetworkPalette.ageNew,
                              fg: Colors.white,
                            ),
                            onPressed: state.isSaving ? null : onFinishSegment,
                            icon: const Icon(Icons.check_rounded, size: 17),
                            label: const Text('Завершить участок'),
                          ),
                        ),
                      if (hasStart)
                        Tooltip(
                          message: 'Отменить текущую недорисованную линию',
                          child: OutlinedButton.icon(
                            style: compactOutlinedStyle,
                            onPressed: onCancelChain,
                            icon: const Icon(Icons.close_rounded, size: 16),
                            label: const Text('Сброс'),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ],
          ],
        );

      case NetworkEditorTool.placeChamber:
        return Row(
          children: [
            Expanded(
              child: Text(
                state.aimMode == AimInputMode.centerCrosshair
                    ? 'Наведите прицел на место тепловой камеры'
                    : 'Кликните на карте в месте тепловой камеры',
                style: TextStyle(fontSize: 12.5, color: onSurface, fontWeight: FontWeight.w600),
              ),
            ),
            if (state.aimMode == AimInputMode.centerCrosshair) ...[
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: onPlaceChamberAtCrosshair,
                icon: const Icon(Icons.add_box_outlined, size: 18),
                label: const Text('Поставить ТК'),
              ),
            ],
          ],
        );

      case NetworkEditorTool.editVertices:
        final len = calculatePolylineLengthM(state.editingVertices);
        return Row(
          children: [
            Expanded(
              child: Text(
                'L = ${len.toStringAsFixed(1)} м • Точек: ${state.editingVertices.length}',
                style: TextStyle(fontSize: 12.5, color: onSurface, fontWeight: FontWeight.w700),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: state.isSaving ? null : onCommitVertices,
              icon: const Icon(Icons.save_rounded, size: 18),
              label: const Text('Сохранить'),
            ),
          ],
        );

      case NetworkEditorTool.splitScissors:
        final seg = state.editingSegment;
        if (seg == null) {
          return Text(
            'Кликните по участку теплотрассы на карте, чтобы разрезать его «Ножницами»',
            style: TextStyle(fontSize: 12.5, color: onSurface, fontWeight: FontWeight.w600),
            textAlign: TextAlign.center,
          );
        }
        final cutsCount = state.scissorsCuts.length;
        final preview = state.scissorsPreview;
        String infoText =
            '«Ножницы»: поставьте 1 или 2 точки разреза на «${seg.name ?? seg.shortMapLabel}» ($cutsCount/2)';
        if (preview != null && preview.pieces.length == 3) {
          final midLen = calculatePolylineLengthM(preview.pieces[1]);
          infoText = 'Разрез на 3 участка • Вырезаемая врезка: ${midLen.toStringAsFixed(1)} м';
        } else if (preview != null && preview.pieces.length == 2) {
          final l1 = calculatePolylineLengthM(preview.pieces[0]);
          final l2 = calculatePolylineLengthM(preview.pieces[1]);
          infoText = 'Разрез на 2 участка: ${l1.toStringAsFixed(1)} м + ${l2.toStringAsFixed(1)} м';
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              infoText,
              style: TextStyle(fontSize: 12.5, color: onSurface, fontWeight: FontWeight.w600),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                if (state.aimMode == AimInputMode.centerCrosshair && cutsCount < 2)
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: onAddPointAtCrosshair,
                      icon: const Icon(Icons.content_cut_rounded, size: 16),
                      label: Text('Точка разреза ${cutsCount + 1}'),
                    ),
                  ),
                if (state.aimMode == AimInputMode.centerCrosshair && cutsCount > 0 && cutsCount < 2)
                  const SizedBox(width: 8),
                if (cutsCount > 0)
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: HeatingNetworkPalette.pexFlex,
                        foregroundColor: Colors.white,
                      ),
                      onPressed: state.isSaving ? null : onExecuteScissorsSplit,
                      icon: const Icon(Icons.check_rounded, size: 18),
                      label: Text('Разрезать на ${cutsCount + 1}'),
                    ),
                  ),
              ],
            ),
          ],
        );

      case NetworkEditorTool.idle:
        return Text(
          'Выберите участок или ТК на карте для правки, либо нажмите «Участок» для прокладки трассы',
          style: TextStyle(fontSize: 12.5, color: onSurface, fontWeight: FontWeight.w600),
          textAlign: TextAlign.center,
        );
    }
  }
}

/// Компактная мини-панель быстрого выбора параметров следующей трубы
/// (готовые типовые пресеты в 1 клик + Ду, Материал, Изоляция, Прокладка).
class _QuickPipeBrushPicker extends StatelessWidget {
  final PipeBrushPreset brush;
  final ValueChanged<PipeBrushPreset> onChanged;

  const _QuickPipeBrushPicker({
    required this.brush,
    required this.onChanged,
  });

  static const _quickDns = [32, 50, 65, 80, 100, 125, 150, 200, 250, 300];

  static const List<({String title, PipeBrushPreset preset})> _presets = [
    (
      title: 'Магистраль Ду200 ППУ-ПЭ',
      preset: PipeBrushPreset(
        dnSupplyMm: 200,
        material: PipeMaterial.steelWelded,
        insulationType: InsulationType.ppuPe,
        layingMethod: LayingMethod.channelless,
      ),
    ),
    (
      title: 'Квартальная Ду100 ППУ-ПЭ',
      preset: PipeBrushPreset(
        dnSupplyMm: 100,
        material: PipeMaterial.steelWelded,
        insulationType: InsulationType.ppuPe,
        layingMethod: LayingMethod.channelless,
      ),
    ),
    (
      title: 'В канале Ду150 Минвата',
      preset: PipeBrushPreset(
        dnSupplyMm: 150,
        material: PipeMaterial.steelWelded,
        insulationType: InsulationType.mineralWool,
        layingMethod: LayingMethod.channel,
      ),
    ),
    (
      title: 'Ввод в дом Ду65 PEX',
      preset: PipeBrushPreset(
        dnSupplyMm: 65,
        material: PipeMaterial.pexFlex,
        insulationType: InsulationType.ppuPe,
        layingMethod: LayingMethod.channelless,
      ),
    ),
  ];

  bool _matchesPreset(PipeBrushPreset p) =>
      brush.dnSupplyMm == p.dnSupplyMm &&
      brush.material == p.material &&
      brush.insulationType == p.insulationType &&
      brush.layingMethod == p.layingMethod;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'Типовые трубы (1 нажатие)',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 4),
          SingleChildScrollView(
            key: const ValueKey('quick_brush_presets_row'),
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final item in _presets) ...[
                  ChoiceChip(
                    avatar: Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: item.preset.previewColor,
                      ),
                    ),
                    label: Text(item.title, style: const TextStyle(fontSize: 11.5)),
                    selected: _matchesPreset(item.preset),
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onSelected: (_) => onChanged(item.preset),
                  ),
                  const SizedBox(width: 5),
                ],
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Диаметр (Ду, мм)',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 4),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final dn in _quickDns) ...[
                  ChoiceChip(
                    label: Text('Ду$dn', style: const TextStyle(fontSize: 11.5)),
                    selected: brush.dnSupplyMm == dn,
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onSelected: (_) => onChanged(brush.copyWith(dnSupplyMm: dn)),
                  ),
                  const SizedBox(width: 5),
                ],
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Материал',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 4),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final mat in PipeMaterial.values) ...[
                  ChoiceChip(
                    label: Text(mat.shortTitle, style: const TextStyle(fontSize: 11.5)),
                    selected: brush.material == mat,
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onSelected: (_) => onChanged(brush.copyWith(material: mat)),
                  ),
                  const SizedBox(width: 5),
                ],
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Изоляция (цвет на карте)',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 4),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final ins in InsulationType.values) ...[
                  ChoiceChip(
                    avatar: Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: brush.copyWith(insulationType: ins).previewColor,
                      ),
                    ),
                    label: Text(ins.shortTitle, style: const TextStyle(fontSize: 11.5)),
                    selected: brush.insulationType == ins,
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onSelected: (_) => onChanged(brush.copyWith(insulationType: ins)),
                  ),
                  const SizedBox(width: 5),
                ],
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Способ прокладки (рисунок линии)',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 4),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final lm in LayingMethod.values) ...[
                  ChoiceChip(
                    label: Text(lm.shortTitle, style: const TextStyle(fontSize: 11.5)),
                    selected: brush.layingMethod == lm,
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onSelected: (_) => onChanged(brush.copyWith(layingMethod: lm)),
                  ),
                  const SizedBox(width: 5),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Наглядный образец линии трубы (цвет + толщина + сплошная / ж/б канал / пунктир).
class PipeLineSampleSwatch extends StatelessWidget {
  final Color color;
  final LayingMethod layingMethod;
  final double strokeWidth;
  final double width;
  final bool isDraft;

  const PipeLineSampleSwatch({
    super.key,
    required this.color,
    this.layingMethod = LayingMethod.channelless,
    this.strokeWidth = 4.5,
    this.width = 32,
    this.isDraft = false,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      height: 14,
      child: CustomPaint(
        painter: _PipeLineSamplePainter(
          color: color,
          layingMethod: layingMethod,
          strokeWidth: strokeWidth,
          isDraft: isDraft,
        ),
      ),
    );
  }
}

class _PipeLineSamplePainter extends CustomPainter {
  final Color color;
  final LayingMethod layingMethod;
  final double strokeWidth;
  final bool isDraft;

  const _PipeLineSamplePainter({
    required this.color,
    required this.layingMethod,
    required this.strokeWidth,
    required this.isDraft,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    final w = strokeWidth.clamp(2.5, 6.5);
    final isChannel =
        !isDraft && (layingMethod == LayingMethod.channel || layingMethod == LayingMethod.tunnel);
    final isDashed = isDraft ||
        layingMethod == LayingMethod.aboveground ||
        layingMethod == LayingMethod.basement;

    if (isChannel) {
      final borderPaint = Paint()
        ..color = HeatingNetworkPalette.channelBorder
        ..strokeWidth = w + 3.2
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(Offset(2, y), Offset(size.width - 2, y), borderPaint);
    }

    final mainPaint = Paint()
      ..color = isDraft ? HeatingNetworkPalette.draft : color
      ..strokeWidth = w
      ..strokeCap = StrokeCap.round;

    if (!isDashed) {
      canvas.drawLine(Offset(2, y), Offset(size.width - 2, y), mainPaint);
      return;
    }

    final dashLen = layingMethod == LayingMethod.basement ? 3.5 : 6.5;
    final gapLen = layingMethod == LayingMethod.basement ? 3.5 : 4.5;
    double x = 2;
    final maxX = size.width - 2;
    while (x < maxX) {
      final end = (x + dashLen).clamp(2.0, maxX);
      canvas.drawLine(Offset(x, y), Offset(end, y), mainPaint);
      x += dashLen + gapLen;
    }
  }

  @override
  bool shouldRepaint(covariant _PipeLineSamplePainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.layingMethod != layingMethod ||
      oldDelegate.strokeWidth != strokeWidth ||
      oldDelegate.isDraft != isDraft;
}

class _VisualDrawStepper extends StatelessWidget {
  final int activeStep;
  final Color accentColor;

  const _VisualDrawStepper({
    super.key,
    required this.activeStep,
    required this.accentColor,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    const steps = [
      (1, '1. Старт'),
      (2, '2. Повороты'),
      (3, '3. Дом / Стык'),
    ];

    return Wrap(
      spacing: 6,
      runSpacing: 4,
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (int i = 0; i < steps.length; i++) ...[
          if (i > 0)
            Icon(
              Icons.chevron_right_rounded,
              size: 14,
              color: onSurface.withValues(alpha: 0.4),
            ),
          Builder(
            builder: (context) {
              final num = steps[i].$1;
              final title = steps[i].$2;
              final isCurrent = activeStep == num;
              final isDone = activeStep > num;
              final bg = isCurrent
                  ? accentColor
                  : isDone
                      ? HeatingNetworkPalette.ageNew.withValues(alpha: 0.16)
                      : onSurface.withValues(alpha: 0.07);
              final fg = isCurrent
                  ? Colors.white
                  : isDone
                      ? HeatingNetworkPalette.ageNew
                      : onSurface.withValues(alpha: 0.72);
              return Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (isDone) ...[
                      Icon(Icons.check_rounded, size: 12, color: fg),
                      const SizedBox(width: 3),
                    ],
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: isCurrent ? FontWeight.w800 : FontWeight.w600,
                        color: fg,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ],
      ],
    );
  }
}

class _StartTargetHintPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;

  const _StartTargetHintPill({
    required this.icon,
    required this.label,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12.5, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: onSurface.withValues(alpha: 0.85),
            ),
          ),
        ],
      ),
    );
  }
}

/// Открывает простую и наглядную памятку инженера по рисованию теплотрасс (4 карточки без сложных терминов).
Future<void> showNetworkDrawingHelpSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) {
      final theme = Theme.of(ctx);
      final cs = theme.colorScheme;
      return Container(
        key: const ValueKey('network_drawing_help_sheet'),
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(ctx).height * 0.84,
        ),
        decoration: BoxDecoration(
          color: theme.scaffoldBackgroundColor,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 10, bottom: 6),
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: cs.onSurface.withValues(alpha: 0.22),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 12, 8),
                child: Row(
                  children: [
                    const Icon(
                      Icons.school_rounded,
                      color: HeatingNetworkPalette.steelPpuPe,
                      size: 22,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Как легко проложить теплотрассу',
                        style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  children: const [
                    _HelpStepCard(
                      stepNumber: '1',
                      color: HeatingNetworkPalette.steelPpuPe,
                      icon: Icons.route_rounded,
                      title: 'От котельной до дома с обходом зданий',
                      body:
                          'Нажмите на Котельную → кликайте по карте в местах поворотов вдоль проездов → в конце нажмите на Дом или ТК. Откроется карточка параметров участка.',
                    ),
                    SizedBox(height: 10),
                    _HelpStepCard(
                      stepNumber: '2',
                      color: HeatingNetworkPalette.pexFlex,
                      icon: Icons.swap_horiz_rounded,
                      title: 'Если по пути меняется труба (диаметр / материал)',
                      body:
                          'Доведите первый участок до места перехода и нажмите фиолетовую кнопку «Стык (сменить трубу)». Поставится ромб-стык, выберите новую трубу (например PEX или Минвату) — дальше линия пойдёт уже другим цветом и толщиной.',
                    ),
                    SizedBox(height: 10),
                    _HelpStepCard(
                      stepNumber: '3',
                      color: HeatingNetworkPalette.steelPpm,
                      icon: Icons.call_split_rounded,
                      title: 'Ответвление к соседнему дому (тройник) и кольца',
                      body:
                          'Наведите курсор на середину любой уже проложенной трубы — появится подсветка «Врезать тройник». Нажмите и ведите ответвление к дому или замкните кольцо на другую ТК.',
                    ),
                    SizedBox(height: 10),
                    _HelpStepCard(
                      stepNumber: '4',
                      color: HeatingNetworkPalette.ageNew,
                      icon: Icons.straighten_rounded,
                      title: 'Точная длина вручную (150 → 152 м) и правка',
                      body:
                          'В карточке любого участка сразу наверху можно поправить длину вручную (например 152 м вместо 150 м по карте), а также подвинуть углы («Правка углов») или вырезать кусок («Ножницы»).',
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Понятно, начать работу'),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _HelpStepCard extends StatelessWidget {
  final String stepNumber;
  final Color color;
  final IconData icon;
  final String title;
  final String body;

  const _HelpStepCard({
    required this.stepNumber,
    required this.color,
    required this.icon,
    required this.title,
    required this.body,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.32)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
            ),
            child: Text(
              stepNumber,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w800,
                fontSize: 14,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(icon, size: 16, color: color),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        title,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: cs.onSurface,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  body,
                  style: TextStyle(
                    fontSize: 12.2,
                    height: 1.35,
                    color: cs.onSurface.withValues(alpha: 0.82),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ToolChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _ToolChip({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: selected
              ? HeatingNetworkPalette.steelPpuPe
              : onSurface.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: selected ? Colors.white : onSurface),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: selected ? Colors.white : onSurface,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CrosshairPainter extends CustomPainter {
  final Color color;
  const _CrosshairPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final outline = Paint()
      ..color = Colors.white
      ..strokeWidth = 4.0
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    final line = Paint()
      ..color = color
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    for (final p in [outline, line]) {
      canvas.drawLine(Offset(c.dx - 16, c.dy), Offset(c.dx - 5, c.dy), p);
      canvas.drawLine(Offset(c.dx + 5, c.dy), Offset(c.dx + 16, c.dy), p);
      canvas.drawLine(Offset(c.dx, c.dy - 16), Offset(c.dx, c.dy - 5), p);
      canvas.drawLine(Offset(c.dx, c.dy + 5), Offset(c.dx, c.dy + 16), p);
      canvas.drawCircle(c, 3.0, p);
    }
  }

  @override
  bool shouldRepaint(covariant _CrosshairPainter oldDelegate) => oldDelegate.color != color;
}
