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

    // Живой бейдж длины текущего «резинового» отрезка (например, `42 м`)
    if (rubberPts.length == 2) {
      final segLen = editorState.trailingRubberSegmentLengthM;
      if (segLen >= 0.5) {
        final mid = LatLng(
          (rubberPts[0].latitude + rubberPts[1].latitude) / 2,
          (rubberPts[0].longitude + rubberPts[1].longitude) / 2,
        );
        final baseLenText = segLen >= 1000
            ? '${(segLen / 1000).toStringAsFixed(2)} км'
            : '${segLen.round()} м';
        final angleDeg = editorState.activeOrthoAngleDeg;
        final lenText = angleDeg != null ? '$baseLenText • $angleDeg°' : baseLenText;
        vertexMarkers.add(
          Marker(
            point: mid,
            width: angleDeg != null ? 108 : 74,
            height: 24,
            child: IgnorePointer(
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0F172A).withValues(alpha: 0.88),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: brushColor, width: 1.3),
                    boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 4)],
                  ),
                  child: Text(
                    lenText,
                    maxLines: 1,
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
  });

  String _stepHintText() {
    switch (state.tool) {
      case NetworkEditorTool.drawSegment:
        if (state.draftPoints.isEmpty) {
          return state.aimMode == AimInputMode.directTap
              ? 'Кликните по котельной, дому или узлу (ТК/стыку), чтобы начать участок'
              : 'Наведите прицел на котельную, дом или узел и нажмите «Начать трассу»';
        }
        return 'Кликайте повороты (Shift или 90°/45° — ровные углы). Клик по узлу/дому замкнёт линию или кольцо. «Стык (сменить трубу)» — сменить характеристики дальше';
      case NetworkEditorTool.placeChamber:
        return state.aimMode == AimInputMode.directTap
            ? 'Кликните на карте, чтобы поставить тепловую камеру (ТК)'
            : 'Наведите прицел на место камеры и нажмите «Поставить ТК»';
      case NetworkEditorTool.splitScissors:
        return state.editingSegment == null
            ? 'Кликните по участку теплотрассы на карте, чтобы разрезать его «Ножницами»'
            : 'Отметьте 1 или 2 точки разреза на выбранной трубе и нажмите «Разрезать»';
      case NetworkEditorTool.editVertices:
        return 'Двигайте жёлтые углы, «+» добавит поворот, долгое нажатие удалит угол';
      case NetworkEditorTool.idle:
        return 'Выберите инструмент «Участок», «ТК» или «Ножницы» на верхней панели';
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
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _ToolChip(
                          icon: Icons.timeline_rounded,
                          label: 'Участок',
                          selected: state.tool == NetworkEditorTool.drawSegment,
                          onTap: () => onSelectTool(NetworkEditorTool.drawSegment),
                        ),
                        const SizedBox(width: 6),
                        _ToolChip(
                          icon: Icons.crop_square_rounded,
                          label: 'ТК',
                          selected: state.tool == NetworkEditorTool.placeChamber,
                          onTap: () => onSelectTool(NetworkEditorTool.placeChamber),
                        ),
                        const SizedBox(width: 6),
                        _ToolChip(
                          icon: Icons.content_cut_rounded,
                          label: 'Ножницы',
                          selected: state.tool == NetworkEditorTool.splitScissors,
                          onTap: () => onSelectTool(NetworkEditorTool.splitScissors),
                        ),
                        const SizedBox(width: 6),
                        _ToolChip(
                          icon: state.aimMode == AimInputMode.directTap
                              ? Icons.mouse_rounded
                              : Icons.gps_fixed_rounded,
                          label: state.aimMode == AimInputMode.directTap ? 'Мышь' : 'Прицел',
                          selected: false,
                          onTap: onToggleAimMode,
                        ),
                        const SizedBox(width: 6),
                        _ToolChip(
                          key: const ValueKey('editor_ortho_snap_btn'),
                          icon: Icons.square_foot_rounded,
                          label: '90°/45°',
                          selected: state.orthoSnapEnabled,
                          onTap: onToggleOrthoSnap ?? () {},
                        ),
                        const SizedBox(width: 6),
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
                          const SizedBox(width: 6),
                          _ToolChip(
                            icon: Icons.undo_rounded,
                            label: 'Отмена',
                            selected: false,
                            onTap: onUndo,
                          ),
                        ],
                        const SizedBox(width: 8),
                        FilledButton.tonal(
                          onPressed: onExit,
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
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
              // Пошаговая строка-подсказка
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 680),
                  child: IosMapLiquidGlass(
                    borderRadius: BorderRadius.circular(14),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      child: Row(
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
                                fontSize: 11.8,
                                fontWeight: FontWeight.w600,
                                color: onSurface,
                                height: 1.25,
                              ),
                              textAlign: TextAlign.center,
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
        ),

        // 3. Нижняя панель действий текущего инструмента + селектор «Текущая труба»
        Positioned(
          left: 14,
          right: 14,
          bottom: MediaQuery.of(context).padding.bottom + 16,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 580),
              child: IosMapLiquidGlass(
                borderRadius: BorderRadius.circular(20),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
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
            // Строка «Текущая труба» (цветной индикатор + Ду + материал/изоляция) + длина L
            Wrap(
              spacing: 8,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                InkWell(
                  key: const ValueKey('editor_brush_selector_pill'),
                  borderRadius: BorderRadius.circular(12),
                  onTap: onToggleBrushPicker,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: brush.previewColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: brush.previewColor.withValues(alpha: 0.5),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 11,
                          height: 11,
                          decoration: BoxDecoration(
                            color: brush.previewColor,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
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
                        const SizedBox(width: 4),
                        Icon(
                          state.showBrushPicker
                              ? Icons.keyboard_arrow_down_rounded
                              : Icons.tune_rounded,
                          size: 15,
                          color: brush.previewColor,
                        ),
                      ],
                    ),
                  ),
                ),
                if (hasStart)
                  Text(
                    'L = ${lenM.toStringAsFixed(1)} м • Точек: $ptsCount',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: onSurface,
                    ),
                  ),
              ],
            ),

            // Раскрываемая мини-панель быстрого выбора трубы (Ду, Материал, Изоляция с цветными кружками)
            if (state.showBrushPicker) ...[
              const SizedBox(height: 8),
              _QuickPipeBrushPicker(
                brush: brush,
                onChanged: onSelectBrush,
              ),
            ],

            if (hasStart || state.aimMode == AimInputMode.centerCrosshair) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                alignment: WrapAlignment.center,
                children: [
                  if (state.aimMode == AimInputMode.centerCrosshair)
                    FilledButton.icon(
                      onPressed: onAddPointAtCrosshair,
                      icon: Icon(
                        hasStart ? Icons.turn_right_rounded : Icons.play_arrow_rounded,
                        size: 18,
                      ),
                      label: Text(hasStart ? 'Поворот' : 'Начать трассу'),
                    ),
                  if (hasStart)
                    FilledButton.icon(
                      key: const ValueKey('editor_junction_switch_btn'),
                      style: FilledButton.styleFrom(
                        backgroundColor: HeatingNetworkPalette.pexFlex,
                        foregroundColor: Colors.white,
                      ),
                      onPressed: (canCommitJunction && !state.isSaving)
                          ? onCommitJunctionAndSwitchPipe
                          : null,
                      icon: const Icon(Icons.swap_horiz_rounded, size: 18),
                      label: const Text('Стык (сменить трубу)'),
                    ),
                  if (hasStart)
                    FilledButton.icon(
                      key: const ValueKey('editor_finish_segment_btn'),
                      style: FilledButton.styleFrom(
                        backgroundColor: HeatingNetworkPalette.ageNew,
                        foregroundColor: Colors.white,
                      ),
                      onPressed: state.isSaving ? null : onFinishSegment,
                      icon: const Icon(Icons.check_rounded, size: 18),
                      label: const Text('Завершить участок'),
                    ),
                  if (hasStart)
                    OutlinedButton.icon(
                      onPressed: onCancelChain,
                      icon: const Icon(Icons.close_rounded, size: 16),
                      label: const Text('Сброс'),
                    ),
                ],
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

/// Компактная мини-панель быстрого выбора параметров следующей трубы (Ду, Материал, Изоляция).
class _QuickPipeBrushPicker extends StatelessWidget {
  final PipeBrushPreset brush;
  final ValueChanged<PipeBrushPreset> onChanged;

  const _QuickPipeBrushPicker({
    required this.brush,
    required this.onChanged,
  });

  static const _quickDns = [50, 80, 100, 125, 150, 200, 250, 300];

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
