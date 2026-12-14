/// Визуальные слои и UI-оверлеи «Режима конструктора тепловых сетей»:
/// - поддержка мыши (Web/Desktop directTap с живой «резиновой» линией + бейджем длины `42 м`)
///   и центрального прицела (Mobile);
/// - пульсирующее кольцо магнитного прилипания (Snapping 20 pt) + контекстный бейдж действия
///   («Начать от Котельной», «Замкнуть кольцо к ТК-2», «Врезать тройник / замкнуть кольцо»);
/// - пошаговая строка-подсказка вверху экрана и тумблер «Скрыть пунктиры»;
/// - быстрый выбор текущей трубы (Ду / Материал / Изоляция) и кнопка «Стык (сменить трубу)».
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../../models/heating_network_models.dart';
import '../../models/location_models.dart';
import '../../providers/network_editor_controller.dart';
import '../../utils/app_theme.dart';
import '../../utils/heating_network_geometry.dart';
import '../../utils/heating_network_styles.dart';
import '../ios_ui.dart';

/// Слои конструктора, монтируемые ВНУТРИ `FlutterMap.children`
/// (preview рисуемой трассы + rubber-band + бейдж длины, кольцо магнита с подсказкой,
/// перетаскиваемые вершины, маркеры «Ножниц»).
List<Widget> buildNetworkEditorMapLayers({
  required NetworkEditorState editorState,
  required MapController mapController,
  NetworkEditorController? editorController,
  required void Function(int index, LatLng pos) onMoveVertex,
  required void Function(int afterIndex, LatLng pos) onInsertVertex,
  required void Function(int index) onRemoveVertex,
  void Function(int index, LatLng pos)? onMoveBuildingVertex,
  void Function(int afterIndex, LatLng pos)? onInsertBuildingVertex,
  void Function(int index)? onRemoveBuildingVertex,
  void Function(double dLat, double dLon)? onTranslateBuilding,
  ValueChanged<bool>? onHandleInteractionChanged,
}) {
  if (!editorState.isActive) return const [];
  final layers = <Widget>[];

  Marker vertexHandle(List<LatLng> points, int index, {bool draft = false}) {
    final id = draft ? 'draft' : 'pipe';
    return Marker(
      key: ValueKey('${id}_v_$index'),
      point: points[index],
      width: 44,
      height: 44,
      child: _Interactive3DHandle(
        key: ValueKey('${id}_vh_$index'),
        editorController: editorController,
        tooltip: 'Потяните поворот • Удержание удалит',
        normalDiameter: 26,
        hoverDiameter: 34,
        dragDiameter: 36,
        normalColor: HeatingNetworkPalette.selectionGlowLight,
        hoverColor: const Color(0xFFFDE047),
        dragColor: const Color(0xFF2DD4BF),
        borderColor: const Color(0xFF0F172A),
        glowColor: const Color(0xFF2DD4BF),
        onDragDelta: (delta) {
          final camera = mapController.camera;
          final p = camera.latLngToScreenPoint(points[index]);
          onMoveVertex(index, camera.offsetToCrs(Offset(p.x, p.y) + delta));
        },
        onLongPressAction: () {
          HapticFeedback.mediumImpact();
          onRemoveVertex(index);
        },
        onInteractionChanged: onHandleInteractionChanged,
        child: draft
            ? Text(
                '${index + 1}',
                style: const TextStyle(
                  color: Color(0xFF0F172A),
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                ),
              )
            : const Icon(Icons.open_with_rounded, size: 15, color: Color(0xFF0F172A)),
      ),
    );
  }

  // Угол — изменение направления трассы, в отличие от азимута в бейдже длины.
  List<Marker> turnLabels(List<LatLng> points) {
    final labels = <Marker>[];
    for (var i = 1; i + 1 < points.length; i++) {
      final angle = pipeTurnAngleDeg(points[i - 1], points[i], points[i + 1]);
      if (angle == null || angle < 0.5) continue;
      labels.add(
        Marker(
          point: points[i],
          width: 52,
          height: 82,
          rotate: true,
          child: IgnorePointer(
            child: Align(
              alignment: Alignment.topCenter,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xE60F172A),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '${angle.round()}°',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return labels;
  }

  final brushColor = editorState.activeBrush.previewColor;
  final brushWidth = editorState.activeBrush.previewStrokeWidth;

  // 1. Preview рисуемого участка (проложенные точки + живая «резиновая» линия к курсору/прицелу)
  if (editorState.tool == NetworkEditorTool.drawSegment && editorState.draftPoints.isNotEmpty) {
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
      ...turnLabels([...committed, if (rubberPts.isNotEmpty) rubberPts.last]),
      Marker(
        point: committed.first,
        width: isPendingStartTee ? 28 : 24,
        height: isPendingStartTee ? 28 : 24,
        child: Container(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: isPendingStartTee ? HeatingNetworkPalette.pexFlex : HeatingNetworkPalette.ageNew,
            border: Border.all(color: Colors.white, width: 2.2),
            boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 4)],
          ),
          child: Center(
            child: isPendingStartTee
                ? const Icon(Icons.call_split_rounded, size: 14, color: Colors.white)
                : const Text(
                    '1',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
          ),
        ),
      ),
      for (int i = 1; i < committed.length; i++) vertexHandle(committed, i, draft: true),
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

    handles.addAll(turnLabels(verts));
    for (int i = 0; i < verts.length; i++) {
      if (i > 0 && i < verts.length - 1) {
        handles.add(vertexHandle(verts, i));
        continue;
      }
      handles.add(
        Marker(
          key: ValueKey('pipe_v_$i'),
          point: verts[i],
          width: 22,
          height: 22,
          child: Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: const Color(0xFF0F172A),
              border: Border.all(color: Colors.white, width: 2),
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

  // 3b. Интерактивная подгонка 3D-здания (котельной или дома) 1-в-1:
  // перетаскиваемые углы + «+» на стенах + центральная ручка сдвига всего здания целиком.
  if (editorState.isDrawingAny3DBuilding &&
      editorState.isBuildingContourClosed &&
      editorState.draftBuildingPoints.length >= 3 &&
      onMoveBuildingVertex != null) {
    final pts = editorState.draftBuildingPoints;
    final handles = <Marker>[];

    // Плюсики в середине каждой стены для добавления углов (Г-образные / сложные дома)
    if (onInsertBuildingVertex != null) {
      for (int i = 0; i < pts.length; i++) {
        final next = (i + 1) % pts.length;
        final mid = LatLng(
          (pts[i].latitude + pts[next].latitude) / 2,
          (pts[i].longitude + pts[next].longitude) / 2,
        );
        handles.add(
          Marker(
            key: ValueKey('b3d_mid_$i'),
            point: mid,
            width: 34,
            height: 34,
            child: _Interactive3DHandle(
              key: ValueKey('b3d_mid_h_$i'),
              editorController: editorController,
              tooltip: 'Потяните для сдвига стены • Нажмите для вставки угла',
              normalDiameter: 22,
              hoverDiameter: 28,
              dragDiameter: 32,
              normalColor: Colors.white,
              hoverColor: const Color(0xFFA7F3D0),
              dragColor: const Color(0xFF2DD4BF),
              borderColor: HeatingNetworkPalette.boiler3dNormal,
              glowColor: const Color(0xFF2DD4BF),
              onDragDelta: (delta) {
                final camera = mapController.camera;
                final start = camera.latLngToScreenPoint(mid);
                final end = camera.offsetToCrs(Offset(start.x, start.y) + delta);
                editorController?.slideWall(
                  i,
                  end.latitude - mid.latitude,
                  end.longitude - mid.longitude,
                );
              },
              onTap: () {
                HapticFeedback.selectionClick();
                onInsertBuildingVertex(i, mid);
              },
              onInteractionChanged: onHandleInteractionChanged,
              child: const Icon(Icons.add, size: 15, color: Color(0xFF0F172A)),
            ),
          ),
        );
      }
    }

    // Центральная ручка сдвига всего здания целиком без потери угла поворота
    if (onTranslateBuilding != null) {
      final centroid = polygonCentroid(pts);
      handles.add(
        Marker(
          key: const ValueKey('b3d_move'),
          point: centroid,
          width: 48,
          height: 48,
          child: _Interactive3DHandle(
            key: const ValueKey('b3d_move_h'),
            editorController: editorController,
            incremental: true,
            tooltip: 'Зажмите и потяните, чтобы сдвинуть здание целиком',
            normalDiameter: 34,
            hoverDiameter: 42,
            dragDiameter: 44,
            normalColor: const Color(0xFF0F172A).withValues(alpha: 0.90),
            hoverColor: const Color(0xFF0D9488),
            dragColor: const Color(0xFF14B8A6),
            borderColor: const Color(0xFF2DD4BF),
            glowColor: const Color(0xFF2DD4BF),
            onDragDelta: (delta) {
              final camera = mapController.camera;
              final curPt = camera.latLngToScreenPoint(centroid);
              final moved = camera.offsetToCrs(Offset(curPt.x + delta.dx, curPt.y + delta.dy));
              onTranslateBuilding(
                moved.latitude - centroid.latitude,
                moved.longitude - centroid.longitude,
              );
            },
            onInteractionChanged: onHandleInteractionChanged,
            child: const Icon(Icons.open_with_rounded, size: 17, color: Colors.white),
          ),
        ),
      );
    }

    // Перетаскиваемые ручки углов основания (1..N) — с подсветкой при наведении,
    // захватом курсора grab/grabbing и блокировкой сдвига карты на время перетаскивания.
    for (int i = 0; i < pts.length; i++) {
      handles.add(
        Marker(
          key: ValueKey('b3d_v_$i'),
          point: pts[i],
          width: 44,
          height: 44,
          child: _Interactive3DHandle(
            key: ValueKey('b3d_vh_$i'),
            editorController: editorController,
            tooltip: pts.length > 3
                ? 'Угол ${i + 1}: потяните для правки • Удержание удалит'
                : 'Угол ${i + 1}: зажмите и потяните для правки',
            normalDiameter: 26,
            hoverDiameter: 34,
            dragDiameter: 36,
            normalColor: HeatingNetworkPalette.selectionGlowLight,
            hoverColor: const Color(0xFFFDE047),
            dragColor: const Color(0xFF2DD4BF),
            borderColor: const Color(0xFF0F172A),
            glowColor: const Color(0xFF2DD4BF),
            onDragDelta: (delta) {
              final camera = mapController.camera;
              final curPt = camera.latLngToScreenPoint(pts[i]);
              final moved = camera.offsetToCrs(Offset(curPt.x + delta.dx, curPt.y + delta.dy));
              onMoveBuildingVertex(i, moved);
            },
            onLongPressAction: onRemoveBuildingVertex != null && pts.length > 3
                ? () {
                    HapticFeedback.mediumImpact();
                    onRemoveBuildingVertex(i);
                  }
                : null,
            onInteractionChanged: onHandleInteractionChanged,
            child: Center(
              child: Text(
                '${i + 1}',
                style: const TextStyle(
                  color: Color(0xFF0F172A),
                  fontSize: 11.0,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
        ),
      );
    }

    layers.add(MarkerLayer(markers: handles));
    if (editorController != null) {
      layers.add(
        Builder(
          builder: (context) {
            final camera = MapCamera.of(context);
            Offset screen(LatLng p) {
              final point = camera.latLngToScreenPoint(p);
              return Offset(point.x, point.y);
            }

            final corners = pts.map(screen).toList();
            final wall = longestBuildingWallIndex(pts);
            final a = corners[wall];
            final b = corners[(wall + 1) % corners.length];
            if ((b - a).distance < 1) return const SizedBox.shrink();
            var signed = 0.0;
            for (var i = 0; i < corners.length; i++) {
              final p = corners[i];
              final q = corners[(i + 1) % corners.length];
              signed += p.dx * q.dy - p.dy * q.dx;
            }
            final normal = Offset(b.dy - a.dy, a.dx - b.dx) / (b - a).distance;
            final mid = (a + b) / 2;
            final handle = mid + normal * (signed >= 0 ? 68 : -68);
            final vector = handle - screen(polygonCentroid(pts));
            return Stack(
              children: [
                IgnorePointer(
                  child: PolylineLayer(
                    polylines: [
                      Polyline(
                        points: [camera.offsetToCrs(mid), camera.offsetToCrs(handle)],
                        strokeWidth: 1.5,
                        color: const Color(0xCF0D9488),
                        pattern: StrokePattern.dashed(segments: const [3, 4]),
                      ),
                    ],
                  ),
                ),
                MarkerLayer(
                  markers: [
                    Marker(
                      point: camera.offsetToCrs(handle),
                      width: 44,
                      height: 44,
                      rotate: true,
                      child: _Interactive3DHandle(
                        key: const ValueKey('b3d_rotate_h'),
                        editorController: editorController,
                        tooltip: 'Потяните для поворота здания',
                        normalDiameter: 31,
                        hoverDiameter: 36,
                        dragDiameter: 40,
                        normalColor: const Color(0xFF0D9488),
                        hoverColor: const Color(0xFF0F766E),
                        dragColor: const Color(0xFF0F766E),
                        borderColor: Colors.white,
                        glowColor: const Color(0xFF2DD4BF),
                        onDragDelta: (delta) {
                          // На экране ось Y направлена вниз, в локальной плоскости — на север.
                          if ((vector + delta).distance < 2) return;
                          editorController.rotateBuilding(
                            vector.direction - (vector + delta).direction,
                          );
                        },
                        onInteractionChanged: onHandleInteractionChanged,
                        child: const Icon(
                          Icons.rotate_right_rounded,
                          size: 19,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            );
          },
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
  final NetworkEditorController? editorController;
  final bool canEditNetwork;
  final bool canEditHouses;
  final bool canEditBoilers;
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
  final ValueChanged<double>? onSelectBuildingHeight;
  final ValueChanged<HouseBuildingKind>? onSelectHouseKind;
  final VoidCallback? onFinishBoilerBuilding;
  final VoidCallback? onAutoDetectBuilding;
  final bool isAutoDetectingBuilding;
  final Widget? floatingActionAbovePanel;

  const NetworkEditorOverlay({
    super.key,
    required this.state,
    this.editorController,
    this.canEditNetwork = true,
    this.canEditHouses = true,
    this.canEditBoilers = true,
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
    this.onSelectBuildingHeight,
    this.onSelectHouseKind,
    this.onFinishBoilerBuilding,
    this.onAutoDetectBuilding,
    this.isAutoDetectingBuilding = false,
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
              ? 'Нажмите на котельную, дом, ТК или трубу, чтобы начать'
              : 'Наведите прицел на котельную, дом или ТК → «Начать»';
        }
        if (state.draftPoints.length == 1) {
          return 'Ставьте повороты до дома/ТК • «Стык (сменить трубу)» — сменить диаметр';
        }
        return 'Нажмите на дом/ТК, «Готово» или «Стык (сменить трубу)»';
      case NetworkEditorTool.placeChamber:
        return state.aimMode == AimInputMode.directTap
            ? 'Нажмите на карте, чтобы поставить тепловую камеру (ТК)'
            : 'Наведите прицел на место камеры и нажмите «Поставить ТК»';
      case NetworkEditorTool.splitScissors:
        return state.editingSegment == null
            ? 'Нажмите по трубе на карте, чтобы разрезать её «Ножницами»'
            : 'Отметьте 1–2 места разреза на трубе и нажмите «Разрезать»';
      case NetworkEditorTool.editVertices:
        return 'Тяните жёлтые углы • «+» добавит поворот • Удержание удалит угол';
      case NetworkEditorTool.drawBoilerBuilding:
      case NetworkEditorTool.drawHouseBuilding:
        final isHouse = state.tool == NetworkEditorTool.drawHouseBuilding;
        final targetTitle = isHouse
            ? state.editingBuildingHouseTitle
            : state.editingBuildingBoilerHouseTitle;
        final pts = state.draftBuildingPoints.length;
        if (pts > NetworkEditorState.maxBuildingWalls) {
          return 'Удалите лишние углы. Максимум ${NetworkEditorState.maxBuildingWalls} стен.';
        }
        if (state.hasInvalidBuildingEdges) {
          return 'Стены пересекаются или совпадают. Исправьте отмеченные рёбра.';
        }
        if (state.isBuildingContourClosed) {
          return 'Тяните «+» для сдвига стены, нажмите для вставки угла. Крест перемещает здание.';
        }
        final target = targetTitle == null ? '' : '«$targetTitle» · ';
        if (state.isDraftRectangle) {
          return switch (pts) {
            0 => '$targetОтметьте первый угол фасада',
            1 => 'Укажите второй угол фасада вдоль улицы',
            _ => 'Третья точка задаёт глубину здания перпендикулярно фасаду',
          };
        }
        return pts < 3
            ? '$targetОтмечайте углы по контуру здания · $pts из 3'
            : 'Добавьте углы или замкните контур для подгонки стен';
      case NetworkEditorTool.idle:
        return 'Выберите «Участок», «ТК», «Ножницы» или «3D-котельная» в верхней панели';
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!state.isActive) return const SizedBox.shrink();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final accent = AppTheme.accent(context);
    final showCrosshair = state.aimMode == AimInputMode.centerCrosshair &&
        (state.tool == NetworkEditorTool.drawSegment ||
            state.tool == NetworkEditorTool.placeChamber ||
            state.tool == NetworkEditorTool.splitScissors ||
            (state.isDrawingAny3DBuilding && !state.isBuildingContourClosed));
    final isNarrow = MediaQuery.sizeOf(context).width < 560;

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

        // 2. Верхняя iOS Liquid Glass навигация: [Сегмент инструментов] [?] [✕ Выйти] + опции + тонкая подсказка
        Positioned(
          top: MediaQuery.of(context).padding.top + 8,
          left: 12,
          right: 12,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Строка 1: Сегмент 3 инструментов + круглый «?» + отдельная стеклянная пилюля «Выйти»
                  Row(
                    children: [
                      Expanded(
                        child: Align(
                          alignment: isNarrow ? Alignment.centerLeft : Alignment.center,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: isNarrow ? Alignment.centerLeft : Alignment.center,
                            child: IosMapLiquidGlass(
                              borderRadius: BorderRadius.circular(20),
                              child: Padding(
                                padding: const EdgeInsets.all(3),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (canEditNetwork) ...[
                                      _IosSegmentTab(
                                        icon: Icons.timeline_rounded,
                                        label: 'Участок',
                                        selected: state.tool == NetworkEditorTool.drawSegment,
                                        isDark: isDark,
                                        compact: isNarrow,
                                        onTap: () => onSelectTool(NetworkEditorTool.drawSegment),
                                      ),
                                      _IosSegmentTab(
                                        icon: Icons.crop_square_rounded,
                                        label: 'ТК',
                                        selected: state.tool == NetworkEditorTool.placeChamber,
                                        isDark: isDark,
                                        compact: isNarrow,
                                        onTap: () => onSelectTool(NetworkEditorTool.placeChamber),
                                      ),
                                      _IosSegmentTab(
                                        icon: Icons.content_cut_rounded,
                                        label: 'Ножницы',
                                        selected: state.tool == NetworkEditorTool.splitScissors,
                                        isDark: isDark,
                                        compact: isNarrow,
                                        onTap: () => onSelectTool(NetworkEditorTool.splitScissors),
                                      ),
                                    ],
                                    if (canEditBoilers)
                                      _IosSegmentTab(
                                        key: const ValueKey('editor_tool_3d_boiler_tab'),
                                        icon: Icons.view_in_ar_rounded,
                                        label: '3D-котельная',
                                        selected:
                                            state.tool == NetworkEditorTool.drawBoilerBuilding,
                                        isDark: isDark,
                                        compact: isNarrow,
                                        onTap: () =>
                                            onSelectTool(NetworkEditorTool.drawBoilerBuilding),
                                      ),
                                    if (canEditHouses)
                                      _IosSegmentTab(
                                        key: const ValueKey('editor_tool_3d_house_tab'),
                                        icon: Icons.home_work_rounded,
                                        label: '3D-дом',
                                        selected: state.tool == NetworkEditorTool.drawHouseBuilding,
                                        isDark: isDark,
                                        compact: isNarrow,
                                        onTap: () =>
                                            onSelectTool(NetworkEditorTool.drawHouseBuilding),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Tooltip(
                        message: 'Как работать с трассами и 3D-зданиями',
                        child: IosMapLiquidGlass(
                          borderRadius: BorderRadius.circular(19),
                          inkWellKey: const ValueKey('editor_help_btn'),
                          onTap: () {
                            HapticFeedback.selectionClick();
                            showNetworkDrawingHelpSheet(context);
                          },
                          child: SizedBox(
                            width: 36,
                            height: 36,
                            child: Icon(
                              Icons.help_outline_rounded,
                              size: 18,
                              color: onSurface.withValues(alpha: 0.85),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      IosMapLiquidGlass(
                        borderRadius: BorderRadius.circular(19),
                        inkWellKey: const ValueKey('editor_exit_btn'),
                        onTap: () {
                          HapticFeedback.selectionClick();
                          onExit();
                        },
                        child: SizedBox(
                          height: 36,
                          child: Padding(
                            padding: EdgeInsets.symmetric(horizontal: isNarrow ? 10 : 13),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.close_rounded,
                                  size: 15.5,
                                  color: onSurface.withValues(alpha: 0.85),
                                ),
                                const SizedBox(width: 3.5),
                                Text(
                                  'Выйти',
                                  style: TextStyle(
                                    fontSize: isNarrow ? 12.2 : 13,
                                    fontWeight: FontWeight.w600,
                                    color: onSurface,
                                    letterSpacing: -0.15,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),

                  // Строка 2: Тонкий стеклянный бар вспомогательных переключателей (без скролла и обрезки)
                  Center(
                    child: IosMapLiquidGlass(
                      borderRadius: BorderRadius.circular(16),
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3.5),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _IosMiniToggle(
                              key: const ValueKey('editor_ortho_snap_btn'),
                              icon: Icons.square_foot_rounded,
                              label: '90°/45°',
                              active: state.orthoSnapEnabled,
                              accent: accent,
                              onTap: onToggleOrthoSnap ?? () {},
                            ),
                            _HairlineDivider(onSurface: onSurface),
                            if (canEditNetwork) ...[
                              _IosMiniToggle(
                                key: const ValueKey('editor_hide_schematic_btn'),
                                icon: state.hideSchematicLines
                                    ? Icons.visibility_off_rounded
                                    : Icons.visibility_outlined,
                                label: state.hideSchematicLines
                                    ? 'Пунктиры скрыты'
                                    : 'Скрыть пунктиры',
                                active: state.hideSchematicLines,
                                accent: accent,
                                onTap: onToggleHideSchematicLines,
                              ),
                              _HairlineDivider(onSurface: onSurface),
                            ],
                            _IosMiniToggle(
                              icon: state.aimMode == AimInputMode.directTap
                                  ? Icons.mouse_rounded
                                  : Icons.gps_fixed_rounded,
                              label: state.aimMode == AimInputMode.directTap ? 'Мышь' : 'Прицел',
                              active: false,
                              accent: accent,
                              onTap: onToggleAimMode,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 5),

                  // Строка 3: Воздушная 2-строчная подсказка + типографический степпер (без кричащих плашек)
                  Center(
                    child: IosMapLiquidGlass(
                      borderRadius: BorderRadius.circular(14),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5.5),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (state.tool == NetworkEditorTool.drawSegment) ...[
                              _VisualDrawStepper(
                                key: const ValueKey('editor_visual_stepper'),
                                activeStep: _activeDrawStep(),
                                accentColor: accent,
                              ),
                              const SizedBox(height: 2.5),
                            ],
                            Text(
                              _stepHintText(),
                              key: const ValueKey('network_editor_step_hint'),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w500,
                                color: onSurface.withValues(alpha: 0.78),
                                height: 1.25,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),

        // 3. Нижняя iOS Liquid Glass карточка инструмента + кнопка геолокации строго НАД ней (+10 px)
        Positioned(
          left: 12,
          right: 12,
          bottom: MediaQuery.of(context).padding.bottom + 12,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (floatingActionAbovePanel != null) ...[
                    Align(
                      alignment: Alignment.centerRight,
                      child: floatingActionAbovePanel!,
                    ),
                    const SizedBox(height: 10),
                  ],
                  IosMapLiquidGlass(
                    key: const ValueKey('editor_bottom_panel_card'),
                    borderRadius: BorderRadius.circular(22),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (state.errorMessage != null)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 6),
                              child: Text(
                                state.errorMessage!,
                                style: TextStyle(
                                  color: AppTheme.orange(context),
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
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _historyButtons() {
    final scope = state.isDrawingAny3DBuilding ? '3d' : 'bottom';
    return [
      if (state.canUndo) ...[
        const SizedBox(width: 6),
        _IosDockIconButton(
          key: ValueKey('editor_${scope}_undo_btn'),
          tooltip: 'Отменить (Ctrl/⌘ + Z)',
          icon: Icons.undo_rounded,
          onTap: onUndo,
        ),
      ],
      if (state.canRedo && editorController != null) ...[
        const SizedBox(width: 6),
        _IosDockIconButton(
          key: ValueKey('editor_${scope}_redo_btn'),
          tooltip: 'Повторить (Ctrl/⌘ + Shift + Z)',
          icon: Icons.redo_rounded,
          onTap: editorController!.redoLastStep,
        ),
      ],
    ];
  }

  Widget _buildingTools(BuildContext context) {
    final ctrl = editorController!;
    final points = state.draftBuildingPoints;
    final canRepair = points.length == 4 && state.hasInvalidBuildingEdges &&
        detectPolygonSelfIntersections(normalizePolygonWinding(points)).isEmpty &&
        points.toSet().length == 4;
    final canClose = !state.isBuildingContourClosed && state.draftBuildingPoints.length >= 3;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = canRepair ? AppTheme.orange(context) : AppTheme.accent(context);
    return Row(
      children: [
        if (state.isBuildingContourClosed || canRepair || canClose)
          Expanded(
            child: Tooltip(
              message: canRepair
                  ? 'Развернуть перекрещённые стены'
                  : canClose
                  ? 'Перейти к подгонке стен'
                  : 'Выровнять по самой длинной стене (Q)',
              child: _IosDockButton(
                key: ValueKey(
                  canRepair
                      ? 'editor_3d_repair'
                      : canClose
                      ? 'editor_3d_close'
                      : 'editor_3d_square',
                ),
                icon: canRepair
                    ? Icons.auto_fix_high_rounded
                    : canClose
                    ? Icons.polyline_outlined
                    : Icons.crop_rotate_rounded,
                label: canRepair
                    ? 'Исправить контур'
                    : canClose
                    ? 'Замкнуть'
                    : 'Выровнять 90°',
                backgroundColor: accent.withValues(alpha: 0.14),
                foregroundColor: accent,
                onTap: canRepair
                    ? ctrl.repairCrossedQuadrilateral
                    : canClose
                    ? ctrl.closeBuildingContour
                    : ctrl.orthogonalizeBuilding,
              ),
            ),
          )
        else
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final mode in BuildingDrawingMode.values)
                    _IosSegmentTab(
                      key: ValueKey('editor_3d_mode_${mode.name}'),
                      icon: mode == BuildingDrawingMode.rectangle
                          ? Icons.crop_landscape_rounded
                          : Icons.polyline_outlined,
                      label: mode == BuildingDrawingMode.rectangle
                          ? 'Прямоугольник (3 клика)'
                          : 'Многоугольник',
                      selected: state.buildingMode == mode,
                      isDark: isDark,
                      compact: true,
                      onTap: () => ctrl.setBuildingMode(mode),
                    ),
                ],
              ),
            ),
          ),
        ..._historyButtons(),
        if (state.draftBuildingPoints.isNotEmpty) ...[
          const SizedBox(width: 6),
          _IosDockIconButton(
            tooltip: 'Сбросить контур',
            icon: Icons.close_rounded,
            onTap: onCancelChain,
          ),
        ],
      ],
    );
  }

  Widget _floorStepper(BuildContext context) {
    final count = state.draftHouseFloors;
    Widget step(int delta) => IconButton(
      key: ValueKey(delta > 0 ? 'editor_floor_plus' : 'editor_floor_minus'),
      tooltip: delta > 0 ? 'Добавить этаж' : 'Убрать этаж',
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 34, height: 36),
      iconSize: 18,
      icon: Icon(delta > 0 ? Icons.add_rounded : Icons.remove_rounded),
      onPressed: count + delta < 1 || count + delta > 25
          ? null
          : () => editorController!.setHouseFloors(count + delta),
    );
    return SizedBox(
      width: 148,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: AppTheme.accent(context).withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            SizedBox(width: 36, child: step(-1)),
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  'Этажей $count',
                  style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                ),
              ),
            ),
            SizedBox(width: 36, child: step(1)),
          ],
        ),
      ),
    );
  }

  Widget _buildBottomActions(BuildContext context, Color onSurface) {
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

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
        final isNarrow = MediaQuery.sizeOf(context).width < 520;

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Строка 1: Селектор трубы + метрика длины в одну ровную линию (iOS Inset Bar)
            Row(
              children: [
                Expanded(
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      key: const ValueKey('editor_brush_selector_pill'),
                      borderRadius: BorderRadius.circular(13),
                      onTap: () {
                        HapticFeedback.selectionClick();
                        onToggleBrushPicker();
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                        decoration: BoxDecoration(
                          color: onSurface.withValues(alpha: isDark ? 0.08 : 0.055),
                          borderRadius: BorderRadius.circular(13),
                        ),
                        child: Row(
                          children: [
                            PipeLineSampleSwatch(
                              color: brush.previewColor,
                              layingMethod: brush.layingMethod,
                              strokeWidth: brush.previewStrokeWidth,
                              width: 22,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                brush.shortLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: onSurface,
                                  letterSpacing: -0.15,
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            Icon(
                              state.showBrushPicker
                                  ? Icons.keyboard_arrow_up_rounded
                                  : Icons.tune_rounded,
                              size: 16,
                              color: onSurface.withValues(alpha: 0.55),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                if (hasStart) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6.5),
                    decoration: BoxDecoration(
                      color: onSurface.withValues(alpha: isDark ? 0.08 : 0.055),
                      borderRadius: BorderRadius.circular(13),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          PipeSegmentModel.formatLengthCompact(lenM),
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: onSurface,
                            height: 1.05,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        Text(
                          'Точек: $ptsCount',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w500,
                            color: onSurface.withValues(alpha: 0.58),
                            height: 1.15,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),

            // Тихая 1-строчная подсказка старта до первой точки
            if (!hasStart && !state.showBrushPicker) ...[
              const SizedBox(height: 6),
              Text(
                'Начните от котельной, камеры (ТК) или середины любой трубы',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11.2,
                  color: onSurface.withValues(alpha: 0.58),
                ),
              ),
            ],

            if (!hasStart && state.canRedo)
              Row(mainAxisAlignment: MainAxisAlignment.end, children: _historyButtons()),

            // Раскрываемая iOS-панель быстрого выбора трубы
            if (state.showBrushPicker) ...[
              const SizedBox(height: 8),
              _QuickPipeBrushPicker(
                brush: brush,
                onChanged: onSelectBrush,
              ),
            ],

            // Кнопки действий (единый iOS-стиль: 1 главный акцент + мягкий glass + круглые утилиты)
            if (hasStart || state.aimMode == AimInputMode.centerCrosshair) ...[
              const SizedBox(height: 8),
              if (state.aimMode == AimInputMode.centerCrosshair && !hasStart)
                _IosDockButton(
                  icon: Icons.play_arrow_rounded,
                  label: 'Начать трассу',
                  backgroundColor: accent,
                  foregroundColor: Colors.white,
                  onTap: onAddPointAtCrosshair,
                )
              else if (state.aimMode == AimInputMode.centerCrosshair && hasStart)
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: _IosDockButton(
                            icon: Icons.add_location_alt_outlined,
                            label: 'Поставить поворот',
                            backgroundColor: accent,
                            foregroundColor: Colors.white,
                            onTap: onAddPointAtCrosshair,
                          ),
                        ),
                        ..._historyButtons(),
                        const SizedBox(width: 6),
                        _IosDockIconButton(
                          tooltip: 'Сбросить линию',
                          icon: Icons.close_rounded,
                          onTap: onCancelChain,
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
                                'Поставить стык и дальше вести трубу другого диаметра или материала',
                            child: _IosDockButton(
                              key: const ValueKey('editor_junction_switch_btn'),
                              icon: Icons.swap_horiz_rounded,
                              label: 'Стык (сменить трубу)',
                              backgroundColor: HeatingNetworkPalette.pexFlex
                                  .withValues(alpha: isDark ? 0.22 : 0.12),
                              foregroundColor: isDark
                                  ? const Color(0xFFC4B5FD)
                                  : HeatingNetworkPalette.pexFlex,
                              borderColor: HeatingNetworkPalette.pexFlex.withValues(alpha: 0.28),
                              onTap: (canCommitJunction && !state.isSaving)
                                  ? onCommitJunctionAndSwitchPipe
                                  : null,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          flex: 4,
                          child: Tooltip(
                            message: 'Закончить участок и открыть его параметры',
                            child: _IosDockButton(
                              key: const ValueKey('editor_finish_segment_btn'),
                              icon: Icons.check_rounded,
                              label: isNarrow ? 'Готово' : 'Завершить',
                              backgroundColor: green,
                              foregroundColor: Colors.white,
                              onTap: state.isSaving ? null : onFinishSegment,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                )
              else
                Row(
                  children: [
                    Expanded(
                      flex: 5,
                      child: Tooltip(
                        message:
                            'Поставить стык и дальше вести трубу другого диаметра или материала',
                        child: _IosDockButton(
                          key: const ValueKey('editor_junction_switch_btn'),
                          icon: Icons.swap_horiz_rounded,
                          label: 'Стык (сменить трубу)',
                          backgroundColor: HeatingNetworkPalette.pexFlex
                              .withValues(alpha: isDark ? 0.22 : 0.12),
                          foregroundColor: isDark
                              ? const Color(0xFFC4B5FD)
                              : HeatingNetworkPalette.pexFlex,
                          borderColor: HeatingNetworkPalette.pexFlex.withValues(alpha: 0.28),
                          onTap: (canCommitJunction && !state.isSaving)
                              ? onCommitJunctionAndSwitchPipe
                              : null,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      flex: 4,
                      child: Tooltip(
                        message: 'Закончить участок и открыть карточку свойств и точной длины',
                        child: _IosDockButton(
                          key: const ValueKey('editor_finish_segment_btn'),
                          icon: Icons.check_rounded,
                          label: isNarrow ? 'Готово' : 'Завершить участок',
                          backgroundColor: green,
                          foregroundColor: Colors.white,
                          onTap: state.isSaving ? null : onFinishSegment,
                        ),
                      ),
                    ),
                    ..._historyButtons(),
                    const SizedBox(width: 6),
                    _IosDockIconButton(
                      tooltip: 'Сбросить линию',
                      icon: Icons.close_rounded,
                      onTap: onCancelChain,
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
                    ? 'Наведите прицел на место камеры (ТК)'
                    : 'Нажмите на карте, чтобы поставить ТК',
                style: TextStyle(fontSize: 12.5, color: onSurface, fontWeight: FontWeight.w500),
              ),
            ),
            if (state.aimMode == AimInputMode.centerCrosshair) ...[
              const SizedBox(width: 8),
              _IosDockButton(
                icon: Icons.add_box_outlined,
                label: 'Поставить ТК',
                backgroundColor: accent,
                foregroundColor: Colors.white,
                onTap: onPlaceChamberAtCrosshair,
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
                '${PipeSegmentModel.formatLengthCompact(len)} • Точек: ${state.editingVertices.length}',
                style: TextStyle(
                  fontSize: 13,
                  color: onSurface,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            ..._historyButtons(),
            const SizedBox(width: 8),
            _IosDockButton(
              icon: Icons.check_rounded,
              label: 'Сохранить',
              backgroundColor: green,
              foregroundColor: Colors.white,
              onTap: state.isSaving ? null : onCommitVertices,
            ),
          ],
        );

      case NetworkEditorTool.splitScissors:
        final seg = state.editingSegment;
        if (seg == null) {
          return Text(
            'Нажмите по участку теплотрассы на карте, чтобы разрезать его «Ножницами»',
            style: TextStyle(fontSize: 12.5, color: onSurface.withValues(alpha: 0.8), fontWeight: FontWeight.w500),
            textAlign: TextAlign.center,
          );
        }
        final cutsCount = state.scissorsCuts.length;
        final preview = state.scissorsPreview;
        String infoText =
            'Отметьте 1–2 точки разреза на «${seg.name ?? seg.shortMapLabel}» ($cutsCount/2)';
        if (preview != null && preview.pieces.length == 3) {
          final midLen = calculatePolylineLengthM(preview.pieces[1]);
          infoText = 'Разрез на 3 участка • Врезка: ${PipeSegmentModel.formatLengthCompact(midLen)}';
        } else if (preview != null && preview.pieces.length == 2) {
          final l1 = calculatePolylineLengthM(preview.pieces[0]);
          final l2 = calculatePolylineLengthM(preview.pieces[1]);
          infoText =
              'Разрез на 2 участка: ${PipeSegmentModel.formatLengthCompact(l1)} + ${PipeSegmentModel.formatLengthCompact(l2)}';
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
                    child: _IosDockButton(
                      icon: Icons.content_cut_rounded,
                      label: 'Точка разреза ${cutsCount + 1}',
                      backgroundColor: onSurface.withValues(alpha: isDark ? 0.12 : 0.08),
                      foregroundColor: onSurface,
                      onTap: onAddPointAtCrosshair,
                    ),
                  ),
                if (state.aimMode == AimInputMode.centerCrosshair && cutsCount > 0 && cutsCount < 2)
                  const SizedBox(width: 8),
                if (cutsCount > 0)
                  Expanded(
                    child: _IosDockButton(
                      icon: Icons.check_rounded,
                      label: 'Разрезать на ${cutsCount + 1}',
                      backgroundColor: HeatingNetworkPalette.pexFlex,
                      foregroundColor: Colors.white,
                      onTap: state.isSaving ? null : onExecuteScissorsSplit,
                    ),
                  ),
                ..._historyButtons(),
              ],
            ),
          ],
        );

      case NetworkEditorTool.drawBoilerBuilding:
      case NetworkEditorTool.drawHouseBuilding:
        final isHouse = state.tool == NetworkEditorTool.drawHouseBuilding;
        final pts = state.draftBuildingPoints;
        final areaM2 = state.liveDraftBuildingAreaM2;
        final isUpdatingExisting = isHouse
            ? state.editingBuildingHouseId != null
            : state.editingBuildingBoilerHouseId != null;
        final isNarrow = MediaQuery.sizeOf(context).width < 520;
        final heightOptions = isHouse && state.draftHouseKind == HouseBuildingKind.privateHouse
            ? const <double>[4.0, 6.0, 8.0, 10.0]
            : const <double>[6.0, 9.0, 12.0, 16.0];
        final rectangle = state.previewRectangle;
        final dimensions = rectangle == null
            ? null
            : '${rectangle.widthM.toStringAsFixed(1)} × ${rectangle.depthM.toStringAsFixed(1)} м · ${areaM2.round()} м²';
        final clampedH = state.draftBuildingHeightM.clamp(3.0, state.maxBuildingHeightM);
        final hLabel = clampedH % 1 == 0
            ? '${clampedH.toStringAsFixed(0)} м'
            : '${clampedH.toStringAsFixed(1)} м';

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (editorController != null) ...[_buildingTools(context), const SizedBox(height: 6)],
            if (isHouse) ...[
              Row(
                children: [
                  for (final kind in HouseBuildingKind.values) ...[
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(
                          right: kind == HouseBuildingKind.mkd ? 4 : 0,
                          left: kind == HouseBuildingKind.privateHouse ? 4 : 0,
                        ),
                        child: InkWell(
                          key: ValueKey('editor_3d_house_kind_${kind.additionalDataKey}'),
                          borderRadius: BorderRadius.circular(12),
                          onTap: () {
                            HapticFeedback.selectionClick();
                            onSelectHouseKind?.call(kind);
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                            decoration: BoxDecoration(
                              color: state.draftHouseKind == kind
                                  ? (kind == HouseBuildingKind.privateHouse
                                        ? const Color(0xFFD97706)
                                        : const Color(0xFF059669))
                                  : onSurface.withValues(alpha: isDark ? 0.08 : 0.055),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  kind == HouseBuildingKind.privateHouse
                                      ? Icons.cottage_rounded
                                      : Icons.apartment_rounded,
                                  size: 15,
                                  color: state.draftHouseKind == kind
                                      ? Colors.white
                                      : onSurface.withValues(alpha: 0.78),
                                ),
                                const SizedBox(width: 5),
                                Flexible(
                                  child: Text(
                                    kind.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12.0,
                                      fontWeight: FontWeight.w700,
                                      color: state.draftHouseKind == kind
                                          ? Colors.white
                                          : onSurface.withValues(alpha: 0.85),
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
                ],
              ),
              const SizedBox(height: 6),
            ],
            Row(
              children: [
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6.5),
                    decoration: BoxDecoration(
                      color: onSurface.withValues(alpha: isDark ? 0.08 : 0.055),
                      borderRadius: BorderRadius.circular(13),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          isHouse
                              ? (state.draftHouseKind == HouseBuildingKind.privateHouse
                                    ? Icons.cottage_rounded
                                    : Icons.apartment_rounded)
                              : Icons.view_in_ar_rounded,
                          size: 16,
                          color: isHouse
                              ? (state.draftHouseKind == HouseBuildingKind.privateHouse
                                    ? const Color(0xFFD97706)
                                    : const Color(0xFF059669))
                              : HeatingNetworkPalette.boiler3dNormal,
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            dimensions ??
                                (pts.isEmpty
                                    ? (isUpdatingExisting
                                          ? 'Обведите 3D-контур здания'
                                          : (isHouse
                                                ? 'Нажмите на дом или расставьте углы'
                                                : 'Нажмите на котельную или расставьте углы'))
                                    : 'Углов: ${pts.length}${areaM2 >= 1 ? ' · ${areaM2.round()} м²' : ''}'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.2,
                              fontWeight: FontWeight.w600,
                              color: onSurface,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                if (dimensions == null)
                  for (final h in heightOptions) ...[
                    Padding(
                      padding: const EdgeInsets.only(left: 2.5),
                      child: InkWell(
                        key: ValueKey('editor_3d_height_${h.round()}'),
                        borderRadius: BorderRadius.circular(10),
                        onTap: () {
                          HapticFeedback.selectionClick();
                          onSelectBuildingHeight?.call(h);
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 6),
                          decoration: BoxDecoration(
                            color: (state.draftBuildingHeightM - h).abs() < 0.75
                                ? HeatingNetworkPalette.boiler3dNormal
                                : onSurface.withValues(alpha: isDark ? 0.09 : 0.06),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            '${h.round()}м',
                            style: TextStyle(
                              fontSize: 11.0,
                              fontWeight: FontWeight.w700,
                              color: (state.draftBuildingHeightM - h).abs() < 0.75
                                  ? Colors.white
                                  : onSurface.withValues(alpha: 0.78),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
              ],
            ),
            if (pts.length >= 3 || isHouse) ...[
              const SizedBox(height: 4),
              Row(
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: isNarrow && isHouse ? 54 : 128),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        isNarrow && isHouse ? hLabel : 'Высота: $hLabel',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: onSurface.withValues(alpha: 0.8),
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 3.5,
                        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7.5),
                        overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                      ),
                      child: Slider(
                        key: const ValueKey('editor_3d_height_slider'),
                        value: clampedH,
                        min: 3.0,
                        max: state.maxBuildingHeightM,
                        divisions: ((state.maxBuildingHeightM - 3) * 2).round(),
                        onChangeStart: (_) => editorController?.beginInteractiveDrag(),
                        onChangeEnd: (_) => editorController?.endInteractiveDrag(),
                        activeColor: HeatingNetworkPalette.boiler3dNormal,
                        onChanged: (v) => onSelectBuildingHeight?.call(v),
                      ),
                    ),
                  ),
                  if (isHouse && editorController != null) _floorStepper(context),
                ],
              ),
            ],
            const SizedBox(height: 8),
            Row(
              children: [
                if (onAutoDetectBuilding != null) ...[
                  Expanded(
                    flex: 4,
                    child: Tooltip(
                      message:
                          'Подобрать точный контур дома с карты (OSM) в точке прицела / котельной',
                      child: _IosDockButton(
                        key: const ValueKey('editor_auto_detect_3d_btn'),
                        icon: isAutoDetectingBuilding
                            ? Icons.hourglass_top_rounded
                            : Icons.auto_fix_high_rounded,
                        label: isAutoDetectingBuilding
                            ? 'Поиск…'
                            : (isNarrow ? 'Авто' : 'По контуру дома'),
                        backgroundColor: HeatingNetworkPalette.boiler3dNormal.withValues(
                          alpha: isDark ? 0.24 : 0.14,
                        ),
                        foregroundColor: isDark
                            ? const Color(0xFF5EEAD4)
                            : HeatingNetworkPalette.boiler3dNormal,
                        borderColor: HeatingNetworkPalette.boiler3dNormal.withValues(alpha: 0.32),
                        onTap: isAutoDetectingBuilding ? null : onAutoDetectBuilding,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                if (state.aimMode == AimInputMode.centerCrosshair &&
                    !state.isBuildingContourClosed) ...[
                  Expanded(
                    flex: 4,
                    child: _IosDockButton(
                      key: const ValueKey('editor_add_building_point'),
                      icon: Icons.add_location_alt_outlined,
                      label: state.isDraftRectangle && pts.length == 2
                          ? 'Глубина'
                          : 'Угол ${pts.length + 1}',
                      backgroundColor: accent,
                      foregroundColor: Colors.white,
                      onTap: onAddPointAtCrosshair,
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                Expanded(
                  flex: 5,
                  child: _IosDockButton(
                    key: const ValueKey('editor_finish_3d_boiler_btn'),
                    icon: Icons.check_rounded,
                    label: isUpdatingExisting
                        ? (isNarrow ? 'Сохранить' : 'Сохранить 3D-контур')
                        : (isHouse
                              ? (isNarrow ? 'Создать' : 'Создать 3D-дом')
                              : (isNarrow ? 'Создать' : 'Создать 3D-котельную')),
                    backgroundColor: green,
                    foregroundColor: Colors.white,
                    onTap: state.canSaveBuilding ? onFinishBoilerBuilding : null,
                  ),
                ),
                if (editorController == null) ..._historyButtons(),
              ],
            ),
          ],
        );

      case NetworkEditorTool.idle:
        return Text(
          'Выберите участок или ТК на карте для правки, либо «Участок» для прокладки',
          style: TextStyle(fontSize: 12.5, color: onSurface.withValues(alpha: 0.8), fontWeight: FontWeight.w500),
          textAlign: TextAlign.center,
        );
    }
  }
}

/// Компактная iOS-панель быстрого выбора параметров следующей трубы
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
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppTheme.accent(context);

    Widget sectionLabel(String text) => Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Text(
            text.toUpperCase(),
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.45,
              color: onSurface.withValues(alpha: 0.5),
            ),
          ),
        );

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: onSurface.withValues(alpha: isDark ? 0.06 : 0.045),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          sectionLabel('Типовые трубы'),
          SingleChildScrollView(
            key: const ValueKey('quick_brush_presets_row'),
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final item in _presets) ...[
                  _IosBrushChip(
                    label: item.title,
                    dotColor: item.preset.previewColor,
                    selected: _matchesPreset(item.preset),
                    accent: item.preset.previewColor,
                    onTap: () => onChanged(item.preset),
                  ),
                  const SizedBox(width: 5),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
          sectionLabel('Диаметр (Ду, мм)'),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final dn in _quickDns) ...[
                  _IosBrushChip(
                    label: 'Ду$dn',
                    selected: brush.dnSupplyMm == dn,
                    accent: accent,
                    onTap: () => onChanged(brush.copyWith(dnSupplyMm: dn)),
                  ),
                  const SizedBox(width: 5),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
          sectionLabel('Материал'),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final mat in PipeMaterial.values) ...[
                  _IosBrushChip(
                    label: mat.shortTitle,
                    selected: brush.material == mat,
                    accent: accent,
                    onTap: () => onChanged(brush.copyWith(material: mat)),
                  ),
                  const SizedBox(width: 5),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
          sectionLabel('Изоляция (цвет)'),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final ins in InsulationType.values) ...[
                  _IosBrushChip(
                    label: ins.shortTitle,
                    dotColor: brush.copyWith(insulationType: ins).previewColor,
                    selected: brush.insulationType == ins,
                    accent: brush.copyWith(insulationType: ins).previewColor,
                    onTap: () => onChanged(brush.copyWith(insulationType: ins)),
                  ),
                  const SizedBox(width: 5),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
          sectionLabel('Прокладка'),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final lm in LayingMethod.values) ...[
                  _IosBrushChip(
                    label: lm.shortTitle,
                    selected: brush.layingMethod == lm,
                    accent: accent,
                    onTap: () => onChanged(brush.copyWith(layingMethod: lm)),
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
    final green = AppTheme.green(context);
    const steps = [
      (1, '1. Старт'),
      (2, '2. Повороты'),
      (3, '3. Дом / Стык'),
    ];

    return Wrap(
      spacing: 4,
      runSpacing: 2,
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (int i = 0; i < steps.length; i++) ...[
          if (i > 0)
            Icon(
              Icons.chevron_right_rounded,
              size: 13,
              color: onSurface.withValues(alpha: 0.3),
            ),
          Builder(
            builder: (context) {
              final num = steps[i].$1;
              final title = steps[i].$2;
              final isCurrent = activeStep == num;
              final isDone = activeStep > num;
              final color = isCurrent
                  ? accentColor
                  : isDone
                      ? green
                      : onSurface.withValues(alpha: 0.45);
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isDone) ...[
                    Icon(Icons.check_rounded, size: 11.5, color: color),
                    const SizedBox(width: 2),
                  ],
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500,
                      color: color,
                      letterSpacing: -0.1,
                    ),
                  ),
                ],
              );
            },
          ),
        ],
      ],
    );
  }
}

/// Открывает простую и наглядную памятку инженера в стиле iOS Liquid Glass (4 карточки).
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
          borderRadius: const BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius)),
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
                    color: cs.onSurface.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 10, 10),
                child: Row(
                  children: [
                    IosSquircleIcon(
                      icon: Icons.route_rounded,
                      color: AppTheme.accent(ctx),
                      size: 34,
                    ),
                    const SizedBox(width: 11),
                    Expanded(
                      child: Text(
                        'Как легко проложить теплотрассу',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.2,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 20),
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
                      color: HeatingNetworkPalette.steelPpuPe,
                      icon: Icons.route_rounded,
                      title: '1. От котельной до дома',
                      body:
                          'Нажмите на Котельную → отмечайте повороты вдоль проездов → в конце нажмите на Дом или ТК. Откроется карточка параметров участка.',
                    ),
                    SizedBox(height: 10),
                    _HelpStepCard(
                      color: HeatingNetworkPalette.pexFlex,
                      icon: Icons.swap_horiz_rounded,
                      title: '2. Смена трубы по пути',
                      body:
                          'Доведите участок до места перехода и нажмите «Стык (сменить трубу)». Выберите новую трубу — дальше линия пойдёт другим цветом и толщиной.',
                    ),
                    SizedBox(height: 10),
                    _HelpStepCard(
                      color: HeatingNetworkPalette.steelPpm,
                      icon: Icons.call_split_rounded,
                      title: '3. Тройник и замыкание кольца',
                      body:
                          'Наведите на середину любой трубы — появится «Врезать тройник». Нажмите и ведите ответвление к дому или замкните кольцо на другую ТК.',
                    ),
                    SizedBox(height: 10),
                    _HelpStepCard(
                      color: HeatingNetworkPalette.ageNew,
                      icon: Icons.straighten_rounded,
                      title: '4. Точная длина (150 → 152 м)',
                      body:
                          'В карточке любого участка сразу наверху можно поправить длину вручную (кнопками ±м или с клавиатуры), а также подвинуть углы или разрезать трубу «Ножницами».',
                    ),
                    SizedBox(height: 10),
                    _HelpStepCard(
                      color: HeatingNetworkPalette.boiler3dNormal,
                      icon: Icons.view_in_ar_rounded,
                      title: '5. Контуры домов и котельных',
                      body: 'Отметьте концы фасада и глубину или обведите многоугольник. '
                          'Тяните «+» для сдвига стены, нажмите для вставки угла. '
                          'Круговая стрелка поворачивает здание, Q выравнивает углы. '
                          'Трасса привязывается к ближайшей стене.',
                    ),
                    SizedBox(height: 10),
                    _HelpStepCard(
                      color: HeatingNetworkPalette.pexFlex,
                      icon: Icons.undo_rounded,
                      title: '6. Отмена и повтор',
                      body: 'Тяните повороты трассы даже до сохранения. '
                          'Ctrl или ⌘ + Z отменяет действие, с Shift повторяет его.',
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                child: SizedBox(
                  width: double.infinity,
                  height: 46,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.accent(ctx),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text(
                      'Понятно, начать работу',
                      style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
                    ),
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
  final Color color;
  final IconData icon;
  final String title;
  final String body;

  const _HelpStepCard({
    required this.color,
    required this.icon,
    required this.title,
    required this.body,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return IosGlassCard(
      padding: const EdgeInsets.all(13),
      borderRadius: 16,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IosSquircleIcon(icon: icon, color: color, size: 32, soft: true),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: onSurface,
                    letterSpacing: -0.15,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  body,
                  style: TextStyle(
                    fontSize: 12.2,
                    height: 1.35,
                    color: onSurface.withValues(alpha: 0.72),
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

class _IosSegmentTab extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final bool isDark;
  final bool compact;
  final VoidCallback onTap;

  const _IosSegmentTab({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.isDark,
    required this.compact,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final activeBg = isDark ? Colors.white.withValues(alpha: 0.16) : Colors.white;
    final fg = selected ? onSurface : onSurface.withValues(alpha: 0.62);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(17),
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          height: 30,
          padding: EdgeInsets.symmetric(horizontal: compact ? 7.5 : 11),
          decoration: BoxDecoration(
            color: selected ? activeBg : Colors.transparent,
            borderRadius: BorderRadius.circular(16),
            boxShadow: selected && !isDark
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.08),
                      blurRadius: 6,
                      offset: const Offset(0, 1.5),
                    ),
                  ]
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: compact ? 14 : 15,
                color: selected ? AppTheme.accent(context) : fg,
              ),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: compact ? 11.5 : 12.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: fg,
                  letterSpacing: -0.15,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _IosMiniToggle extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final Color accent;
  final VoidCallback onTap;

  const _IosMiniToggle({
    super.key,
    required this.icon,
    required this.label,
    required this.active,
    required this.accent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final fg = active ? accent : onSurface.withValues(alpha: 0.78);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
          decoration: BoxDecoration(
            color: active ? accent.withValues(alpha: 0.14) : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: fg),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  color: fg,
                  letterSpacing: -0.1,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HairlineDivider extends StatelessWidget {
  final Color onSurface;
  const _HairlineDivider({required this.onSurface});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 0.8,
      height: 14,
      margin: const EdgeInsets.symmetric(horizontal: 2),
      color: onSurface.withValues(alpha: 0.14),
    );
  }
}

class _IosDockButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color backgroundColor;
  final Color foregroundColor;
  final Color? borderColor;
  final VoidCallback? onTap;

  const _IosDockButton({
    super.key,
    required this.icon,
    required this.label,
    required this.backgroundColor,
    required this.foregroundColor,
    this.borderColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return Opacity(
      opacity: enabled ? 1.0 : 0.42,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(13),
          onTap: enabled
              ? () {
                  HapticFeedback.selectionClick();
                  onTap!();
                }
              : null,
          child: Container(
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 11),
            decoration: BoxDecoration(
              color: backgroundColor,
              borderRadius: BorderRadius.circular(13),
              border: borderColor != null ? Border.all(color: borderColor!, width: 0.9) : null,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 17, color: foregroundColor),
                const SizedBox(width: 5.5),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.8,
                      fontWeight: FontWeight.w600,
                      color: foregroundColor,
                      letterSpacing: -0.15,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _IosDockIconButton extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final VoidCallback onTap;

  const _IosDockIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(13),
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          child: Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: onSurface.withValues(alpha: isDark ? 0.11 : 0.07),
              borderRadius: BorderRadius.circular(13),
            ),
            child: Icon(icon, size: 18, color: onSurface.withValues(alpha: 0.85)),
          ),
        ),
      ),
    );
  }
}

class _IosBrushChip extends StatelessWidget {
  final String label;
  final Color? dotColor;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  const _IosBrushChip({
    required this.label,
    this.dotColor,
    required this.selected,
    required this.accent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          height: 29,
          padding: const EdgeInsets.symmetric(horizontal: 9),
          decoration: BoxDecoration(
            color: selected
                ? accent.withValues(alpha: isDark ? 0.28 : 0.15)
                : (isDark ? Colors.white.withValues(alpha: 0.06) : Colors.white.withValues(alpha: 0.78)),
            borderRadius: BorderRadius.circular(9),
            border: Border.all(
              color: selected
                  ? accent.withValues(alpha: 0.55)
                  : onSurface.withValues(alpha: isDark ? 0.10 : 0.09),
              width: selected ? 1.1 : 0.7,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (dotColor != null) ...[
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
                ),
                const SizedBox(width: 5),
              ],
              Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected
                      ? (isDark ? Colors.white : accent)
                      : onSurface.withValues(alpha: 0.85),
                ),
              ),
            ],
          ),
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

/// Интерактивная перетаскиваемая ручка угла / сдвига 3D-здания и вершин трубы:
/// - подсвечивается, увеличивается и меняет курсор на `grab` при наведении;
/// - использует `Listener` (прямые события указателя без борьбы в Gesture Arena с `FlutterMap`);
/// - сообщает карте через `onInteractionChanged`, чтобы на время захвата отключить pan карты.
class _Interactive3DHandle extends StatefulWidget {
  final String tooltip;
  final double normalDiameter;
  final double hoverDiameter;
  final double dragDiameter;
  final Color normalColor;
  final Color hoverColor;
  final Color dragColor;
  final Color borderColor;
  final Color glowColor;
  final ValueChanged<Offset> onDragDelta;
  final NetworkEditorController? editorController;
  final VoidCallback? onTap;
  final bool incremental;
  final VoidCallback? onLongPressAction;
  final ValueChanged<bool>? onInteractionChanged;
  final Widget child;

  const _Interactive3DHandle({
    super.key,
    required this.tooltip,
    required this.normalDiameter,
    required this.hoverDiameter,
    required this.dragDiameter,
    required this.normalColor,
    required this.hoverColor,
    required this.dragColor,
    required this.borderColor,
    required this.glowColor,
    required this.onDragDelta,
    this.editorController,
    this.onTap,
    this.incremental = false,
    this.onLongPressAction,
    this.onInteractionChanged,
    required this.child,
  });

  @override
  State<_Interactive3DHandle> createState() => _Interactive3DHandleState();
}

class _Interactive3DHandleState extends State<_Interactive3DHandle> {
  bool _hovered = false;
  bool _dragging = false;
  int? _activePointerId;
  Offset _dragOffset = Offset.zero;
  ValueChanged<Offset>? _initialMove;
  bool _moved = false;
  Timer? _longPressTimer;

  void _notifyInteraction() {
    widget.onInteractionChanged?.call(_hovered || _dragging);
  }

  void _cancelLongPress() {
    _longPressTimer?.cancel();
    _longPressTimer = null;
  }

  @override
  void dispose() {
    _cancelLongPress();
    if (_dragging) widget.editorController?.endInteractiveDrag();
    if (_hovered || _dragging) {
      final cb = widget.onInteractionChanged;
      WidgetsBinding.instance.addPostFrameCallback((_) => cb?.call(false));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active = _hovered || _dragging;
    final diameter = _dragging
        ? widget.dragDiameter
        : (_hovered ? widget.hoverDiameter : widget.normalDiameter);
    final fill = _dragging ? widget.dragColor : (_hovered ? widget.hoverColor : widget.normalColor);

    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 450),
      child: MouseRegion(
        cursor: _dragging ? SystemMouseCursors.grabbing : SystemMouseCursors.grab,
        onEnter: (_) {
          if (!_hovered) {
            setState(() => _hovered = true);
            _notifyInteraction();
          }
        },
        onExit: (_) {
          if (_hovered) {
            setState(() => _hovered = false);
            _notifyInteraction();
          }
        },
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (event) {
            if (_activePointerId != null) return;
            _activePointerId = event.pointer;
            _dragOffset = Offset.zero;
            _moved = false;
            _initialMove = widget.onDragDelta;
            widget.editorController?.beginInteractiveDrag();
            HapticFeedback.selectionClick();
            setState(() => _dragging = true);
            _notifyInteraction();
            _cancelLongPress();
            if (widget.onLongPressAction != null) {
              _longPressTimer = Timer(const Duration(milliseconds: 550), () {
                if (mounted && _dragging && !_moved) {
                  _activePointerId = null;
                  setState(() => _dragging = false);
                  _notifyInteraction();
                  widget.onLongPressAction?.call();
                  widget.editorController?.endInteractiveDrag();
                }
              });
            }
          },
          onPointerMove: (event) {
            if (event.pointer != _activePointerId) return;
            final delta = event.delta;
            if (delta == Offset.zero) return;
            _dragOffset += delta;
            if (!_moved && _dragOffset.distance < 3.0) return;
            _cancelLongPress();
            // На высокой частоте указателя несколько событий приходят до
            // следующего build. Считаем сдвиг от захвата, без потери событий.
            _initialMove?.call(widget.incremental && _moved ? delta : _dragOffset);
            _moved = true;
          },
          onPointerUp: (event) {
            if (event.pointer != _activePointerId) return;
            _cancelLongPress();
            _activePointerId = null;
            if (!_moved) widget.onTap?.call();
            widget.editorController?.endInteractiveDrag();
            if (_dragging) {
              setState(() => _dragging = false);
              _notifyInteraction();
            }
          },
          onPointerCancel: (event) {
            if (event.pointer != _activePointerId) return;
            _cancelLongPress();
            _activePointerId = null;
            widget.editorController?.endInteractiveDrag();
            if (_dragging) {
              setState(() => _dragging = false);
              _notifyInteraction();
            }
          },
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 110),
              curve: Curves.easeOutCubic,
              width: diameter,
              height: diameter,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: fill,
                border: Border.all(
                  color: active ? Colors.white : widget.borderColor,
                  width: active ? 2.6 : 2.0,
                ),
                boxShadow: [
                  BoxShadow(
                    color: active ? widget.glowColor.withValues(alpha: 0.72) : Colors.black38,
                    blurRadius: active ? 12 : 5,
                    spreadRadius: active ? 2.5 : 0,
                  ),
                ],
              ),
              child: Center(child: widget.child),
            ),
          ),
        ),
      ),
    );
  }
}
